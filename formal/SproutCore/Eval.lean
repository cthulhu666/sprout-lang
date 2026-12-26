import SproutCore.Judgment

/-!
# Run-time semantics of Core (docs/lean-model-v0.md §5 T1, §9 2d-2)

Definitions and an interpreter; the progress and preservation proofs are later steps. Call by
value, in the order of spec §6.

* **Renaming.** A top-level name is written `@f` after `Expr.resolve`, so a local binder named `f`
  cannot capture it when a body is substituted (a local may shadow a top-level name).
* **Values.** `Expr.isVal` is the run-time notion; `Expr.isValue` (`Syntax.lean`) is the
  compiler's syntactic one for the value restriction and is not reused.
* **Substitution.** `Expr.subst` is simultaneous. The values it puts in are closed (only `@`
  names are free), so it needs no renaming; it drops a name a binder rebinds.
* **One step.** `Expr.step` returns a `StepRes Expr`: the semantics is a function, so a relation is
  `step E e = .next e' out`. A stuck match (`sprout_abort_match`) and a call of a function value
  with the wrong number of arguments (spec §6 rule 1) are results, as T1 states.
-/

namespace SproutCore

/-! ### Run-time environment -/

/-- What a run reads: the type table, the `fn`s (parameter names, resolved body) and the top-level
`let`s computed so far (closed values). Both are keyed by the resolved name `@f`. -/
structure RtEnv where
  tab : Table := {}
  fns : List (String × List String × Expr) := []
  lets : List (String × Expr) := []
  deriving Inhabited

/-- The `fn` a resolved name `@f` names. -/
def RtEnv.fn? (E : RtEnv) (x : String) : Option (List String × Expr) :=
  (E.fns.find? fun p => p.1 == x).map (·.2)

/-- The computed top-level `let` a resolved name names. -/
def RtEnv.let? (E : RtEnv) (x : String) : Option Expr :=
  (E.lets.find? fun p => p.1 == x).map (·.2)

/-- The prelude's `print_str`, unless the program declares a `fn` or `let` of that name: the
checker does not reserve it, and a user declaration wins. -/
def RtEnv.isPrint (E : RtEnv) (x : String) : Bool :=
  x == "@print_str" && (E.fn? x).isNone && (E.let? x).isNone

/-! ### Values and arity -/

mutual
/-- Run-time values: literals, lambdas, tuples of values, constructors (a nullary one is data,
one with fields a function value), a constructor applied to exactly its fields' worth of values,
and a function named by `@f`. A `@x` for a top-level `let` is not a value: it steps to its
value. -/
def Expr.isVal (E : RtEnv) : Expr → Bool
  | .int _ | .bool _ | .str _ | .unit | .lam .. | .ctor _ => true
  | .tup es => Expr.isValList E es
  | .app (.ctor c) vs =>
    match E.tab.ctor? c with
    | some ci => !ci.fields.isEmpty && ci.fields.length == vs.length && Expr.isValList E vs
    | none => false
  | .var x => (E.fn? x).isSome || E.isPrint x
  | _ => false

def Expr.isValList (E : RtEnv) : List Expr → Bool
  | [] => true
  | e :: es => e.isVal E && Expr.isValList E es
end

/-- The number of arguments a function value takes; `none` for a non-function. -/
def Expr.arity? (E : RtEnv) : Expr → Option Nat
  | .lam .. => some 1
  | .ctor c =>
    match E.tab.ctor? c with
    | some ci => if ci.fields.isEmpty then none else some ci.fields.length
    | none => none
  | .var x =>
    match E.fn? x with
    | some (ps, _) => some ps.length
    | none => if E.isPrint x then some 1 else none
  | _ => none

/-! ### Substitution -/

/-- `σ` without the names a binder rebinds. -/
def dropNames (σ : List (String × Expr)) (xs : List String) : List (String × Expr) :=
  σ.filter fun p => !xs.contains p.1

mutual
/-- Simultaneous substitution, the first entry for a name winning. -/
def Expr.subst (σ : List (String × Expr)) : Expr → Expr
  | .var x => (σ.lookup x).getD (.var x)
  | .lam x a b => .lam x a (b.subst (dropNames σ [x]))
  | .app f as => .app (f.subst σ) (Expr.substList σ as)
  | .letIn x r b => .letIn x (r.subst σ) (b.subst (dropNames σ [x]))
  | .ite c t e => .ite (c.subst σ) (t.subst σ) (e.subst σ)
  | .tup es => .tup (Expr.substList σ es)
  | .notE e => .notE (e.subst σ)
  | .doB steps final =>
    .doB (Expr.substSteps σ steps) (final.subst (dropNames σ (stepBound [] steps)))
  | .matchE s arms => .matchE (s.subst σ) (Expr.substArms σ arms)
  | .int n => .int n
  | .bool b => .bool b
  | .str s => .str s
  | .unit => .unit
  | .ctor c => .ctor c

def Expr.substList (σ : List (String × Expr)) : List Expr → List Expr
  | [] => []
  | e :: es => e.subst σ :: Expr.substList σ es

def Expr.substSteps (σ : List (String × Expr)) : List Step → List Step
  | [] => []
  | .letS x r :: rest => .letS x (r.subst σ) :: Expr.substSteps (dropNames σ [x]) rest
  | .exprS e :: rest => .exprS (e.subst σ) :: Expr.substSteps σ rest

def Expr.substArms (σ : List (String × Expr)) : List (Pat × Expr) → List (Pat × Expr)
  | [] => []
  | (p, e) :: arms => (p, e.subst (dropNames σ p.vars)) :: Expr.substArms σ arms
end

/-! ### Renaming -/

/-- A top-level name a local binder does not rebind becomes `@name`. `gs` are the program's
top-level names, `bd` the names bound at this point. -/
def Expr.resolve (gs bd : List String) (e : Expr) : Expr :=
  e.subst (dropNames (gs.map fun g => (g, .var ("@" ++ g))) bd)

/-! ### No `@` in the source -/

/-- A name that does not start with `@`. -/
def noAtName (x : String) : Bool := !x.startsWith "@"

mutual
/-- No variable and no binder (`lam`, `letIn`, `letS`, a pattern variable) of the term starts
with `@`. Sprout source cannot write such a name, but `Expr` can, and `Expr.resolve` would
confuse it with a top-level `g`: in `(\@g -> g(()))(\u -> 7)` the binder `@g` captures the
resolved `g`. T1 (steps 2d-4, 2d-5) takes `Program.NoAt` as a premise. -/
def Expr.NoAt : Expr → Bool
  | .var x => noAtName x
  | .lam x _ b => noAtName x && b.NoAt
  | .app f as => f.NoAt && Expr.NoAtList as
  | .letIn x r b => noAtName x && r.NoAt && b.NoAt
  | .ite c t e => c.NoAt && t.NoAt && e.NoAt
  | .tup es => Expr.NoAtList es
  | .notE e => e.NoAt
  | .doB steps final => Expr.NoAtSteps steps && final.NoAt
  | .matchE s arms => s.NoAt && Expr.NoAtArms arms
  | .int _ | .bool _ | .str _ | .unit | .ctor _ => true

def Expr.NoAtList : List Expr → Bool
  | [] => true
  | e :: es => e.NoAt && Expr.NoAtList es

def Expr.NoAtSteps : List Step → Bool
  | [] => true
  | .letS x r :: rest => noAtName x && r.NoAt && Expr.NoAtSteps rest
  | .exprS e :: rest => e.NoAt && Expr.NoAtSteps rest

def Expr.NoAtArms : List (Pat × Expr) → Bool
  | [] => true
  | (p, e) :: arms => p.vars.all noAtName && e.NoAt && Expr.NoAtArms arms
end

/-- No name the program declares or uses starts with `@`: `fn`, `let` and parameter names, and
every body and initializer, `main`'s included. -/
def Program.NoAt (p : Program) : Bool :=
  p.decls.all fun
    | .fn n ps _ b => noAtName n && ps.all (noAtName ·.1) && b.NoAt
    | .letD n _ i => noAtName n && i.NoAt
    | .mainFn _ b => b.NoAt
    | .typeD .. => true

/-! ### Pattern binding -/

mutual
/-- Match a pattern against a value; the variables it binds, left to right. -/
def Pat.bind : Pat → Expr → Option (List (String × Expr))
  | .wild, _ => some []
  | .var x, v => some [(x, v)]
  | .int n, .int m => if n == m then some [] else none
  | .bool a, .bool b => if a == b then some [] else none
  | .str s, .str t => if s == t then some [] else none
  | .unit, .unit => some []
  | .tup ps, .tup vs => Pat.bindList ps vs
  | .ctor c [], .ctor d => if c == d then some [] else none
  | .ctor c ps, .app (.ctor d) vs => if c == d && !ps.isEmpty then Pat.bindList ps vs else none
  | _, _ => none

def Pat.bindList : List Pat → List Expr → Option (List (String × Expr))
  | [], [] => some []
  | p :: ps, v :: vs =>
    match p.bind v with
    | some b => (Pat.bindList ps vs).map (b ++ ·)
    | none => none
  | _, _ => none
end

/-! ### One step -/

/-- The outcome of one step of a term (`α = Expr`) or of the first non-value of a list
(`α = List Expr`). `next x out` is a step to `x` that printed `out`; `val` says the term is a
value. -/
inductive StepRes (α : Type) where
  | val
  | next (x : α) (out : Option String)
  | stuckMatch
  | stuckArity
  | wrong
  deriving BEq, Repr, Inhabited

/-- Rewrite the term a step reached; every other outcome stays. -/
def StepRes.map {α β : Type} (f : α → β) : StepRes α → StepRes β
  | .val => .val
  | .next x o => .next (f x) o
  | .stuckMatch => .stuckMatch
  | .stuckArity => .stuckArity
  | .wrong => .wrong

/-- Call a function value on values (spec §6 rule 1): the count is checked after the arguments
are values. A constructor callee with exactly its fields' worth of values is the built value;
any other count is a mismatch, and a nullary one is no function. -/
def RtEnv.apply (E : RtEnv) (f : Expr) (vs : List Expr) : StepRes Expr :=
  -- spec §6 rule 1: a count other than the value's arity stops the run
  match f.arity? E with
  | none => .wrong
  | some n =>
    if vs.length != n then .stuckArity else
    match f, vs with
    | .ctor _, _ => .val
    | .lam x _ b, [v] => .next (b.subst [(x, v)]) none
    | .var g, vs =>
      match E.fn? g with
      -- `Judgment.bindParams` binds a repeated name last-wins; `lookup` takes the first
      | some (ps, b) => .next (b.subst (ps.zip vs).reverse) none
      | none =>
        match vs with
        | [.str s] => .next .unit (some s)
        | _ => .wrong
    | _, _ => .wrong

mutual
/-- One step of call by value, in the order of spec §6. -/
def Expr.step (E : RtEnv) : Expr → StepRes Expr
  | .var x =>
    if (E.fn? x).isSome || E.isPrint x then .val else
    match E.let? x with
    | some v => .next v none
    | none => .wrong
  | .app f args =>
    -- spec §6 rule 1: the callee, then the arguments left to right, then the count
    match f.step E with
    | .val =>
      match Expr.stepList E args with
      | .val => E.apply f args
      | r => r.map (.app f ·)
    | r => r.map (.app · args)
  | .letIn x rhs body =>
    -- spec §6 rule 4: the right-hand side to a value, then bind
    match rhs.step E with
    | .val => .next (body.subst [(x, rhs)]) none
    | r => r.map (.letIn x · body)
  | .ite c t f =>
    -- spec §6 rule 7: the condition, then exactly one branch
    match c.step E with
    | .val =>
      match c with
      | .bool true => .next t none
      | .bool false => .next f none
      | _ => .wrong
    | r => r.map (.ite · t f)
  | .notE a =>
    match a.step E with
    | .val =>
      match a with
      | .bool b => .next (.bool (!b)) none
      | _ => .wrong
    | r => r.map .notE
  | .tup es =>
    -- spec §6 rule 9: the fields left to right
    (Expr.stepList E es).map .tup
  | .doB steps final =>
    -- spec §6 rule 11: the statements top to bottom, a binding in scope below it
    match steps with
    | [] => .next final none
    | .letS x rhs :: rest =>
      match rhs.step E with
      | .val => .next ((Expr.doB rest final).subst [(x, rhs)]) none
      | r => r.map fun r' => .doB (.letS x r' :: rest) final
    | .exprS a :: rest =>
      match a.step E with
      | .val => .next (.doB rest final) none
      | r => r.map fun a' => .doB (.exprS a' :: rest) final
  | .matchE s arms =>
    -- spec §6 rule 8: the scrutinee once, then the first arm that matches
    match s.step E with
    | .val =>
      match arms.findSome? fun (p, b) => (p.bind s).map b.subst with
      | some e' => .next e' none
      | none => .stuckMatch
    | r => r.map (.matchE · arms)
  | .int _ | .bool _ | .str _ | .unit | .lam .. | .ctor _ => .val

/-- The first non-value of a list steps, the values before it staying. -/
def Expr.stepList (E : RtEnv) : List Expr → StepRes (List Expr)
  | [] => .val
  | e :: es =>
    -- spec §6 rule 9: left to right; rule 1 for the arguments of a call
    match e.step E with
    | .val => (Expr.stepList E es).map (e :: ·)
    | r => r.map (· :: es)
end

/-! ### The interpreter -/

/-- How a run ends. -/
inductive RunRes where
  | value (v : Expr)
  | stuckMatch
  | stuckArity
  | wrong
  | fuel
  deriving BEq, Repr, Inhabited

/-- `run` with the output so far, newest first: a tail call per step. -/
def runAcc (E : RtEnv) (acc : List String) : Nat → Expr → RunRes × List String
  | 0, e => (if e.isVal E then .value e else .fuel, acc.reverse)
  | n + 1, e =>
    match e.step E with
    | .val => (.value e, acc.reverse)
    | .next e' none => runAcc E acc n e'
    | .next e' (some s) => runAcc E (s :: acc) n e'
    | .stuckMatch => (.stuckMatch, acc.reverse)
    | .stuckArity => (.stuckArity, acc.reverse)
    | .wrong => (.wrong, acc.reverse)

/-- Run `e` for at most `fuel` steps; the result and the output in order. -/
def run (E : RtEnv) (fuel : Nat) (e : Expr) : RunRes × List String := runAcc E [] fuel e

/-- The top-level `let`s in order, each run to a value and stored. A run that does not end in a
value ends the whole run. `E.lets` is keyed by `@name`. -/
def runLets (gs : List String) (fuel : Nat) :
    RtEnv × List String → List Node → Except (RunRes × List String) (RtEnv × List String)
  | st, [] => .ok st
  | (E, out), .letN n _ init :: rest =>
    match run E fuel (init.resolve gs []) with
    | (.value v, o) => runLets gs fuel ({ E with lets := E.lets ++ [("@" ++ n, v)] }, out ++ o) rest
    | (r, o) => .error (r, out ++ o)
  | st, .fnN _ :: rest => runLets gs fuel st rest

/-- Run a program: its `fn`s become the environment, the top-level `let`s are computed in the
checker's group order (spec §6 rule 10), then `main`'s body runs. A program with no `main` runs
nothing and gives `()`. Each phase gets `fuel` steps per term. A program the plan rejects
(`checkPlan`) does not run: `wrong`. -/
def runProgram (p : Program) (fuel : Nat) : RunRes × List String :=
  match checkPlan p with
  | .error _ => (.wrong, [])
  | .ok pl =>
    let nodes := pl.nodes.toList
    let gs := nodes.map Node.name ++ ["print_str"]
    let fns := nodes.filterMap fun nd => match nd with
      | .fnN f =>
        let ps := f.params.map (·.1)
        some ("@" ++ f.name, ps, f.body.resolve gs ps)
      | _ => none
    -- spec §6 rule 10: the top-level `let`s in dependency order
    let order := pl.order.flatten.filterMap fun i => pl.nodes[i]?
    match runLets gs fuel ({ tab := p.table, fns := fns }, []) order with
    | .error r => r
    | .ok (E, out) =>
      match pl.mains with
      | [] => (.value .unit, out)
      | (_, _, body) :: _ =>
        let r := run E fuel (body.resolve gs [])
        (r.1, out ++ r.2)

end SproutCore
