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
* **One step.** `Expr.step` returns a `StepRes`: the semantics is a function, so a relation is
  `step E e = .next e' out`. A stuck match (`sprout_abort_match`) and a call of a function value
  with the wrong number of arguments (spec §6 rule 1) are results, as T1 states.
-/

namespace SproutCore

/-! ### Renaming -/

mutual
/-- A top-level name a local binder does not rebind becomes `@name`. `gs` are the
program's top-level names, `bd` the names bound at this point. -/
def Expr.resolve (gs bd : List String) : Expr → Expr
  | .var x => if !bd.contains x && gs.contains x then .var ("@" ++ x) else .var x
  | .lam x a b => .lam x a (b.resolve gs (x :: bd))
  | .app f as => .app (f.resolve gs bd) (Expr.resolveList gs bd as)
  | .letIn x r b => .letIn x (r.resolve gs bd) (b.resolve gs (x :: bd))
  | .ite c t e => .ite (c.resolve gs bd) (t.resolve gs bd) (e.resolve gs bd)
  | .tup es => .tup (Expr.resolveList gs bd es)
  | .notE e => .notE (e.resolve gs bd)
  | .doB steps final =>
    .doB (Expr.resolveSteps gs bd steps) (final.resolve gs (stepBound bd steps))
  | .matchE s arms => .matchE (s.resolve gs bd) (Expr.resolveArms gs bd arms)
  | .int n => .int n
  | .bool b => .bool b
  | .str s => .str s
  | .unit => .unit
  | .ctor c => .ctor c

def Expr.resolveList (gs bd : List String) : List Expr → List Expr
  | [] => []
  | e :: es => e.resolve gs bd :: Expr.resolveList gs bd es

def Expr.resolveSteps (gs bd : List String) : List Step → List Step
  | [] => []
  | .letS x r :: rest => .letS x (r.resolve gs bd) :: Expr.resolveSteps gs (x :: bd) rest
  | .exprS e :: rest => .exprS (e.resolve gs bd) :: Expr.resolveSteps gs bd rest

def Expr.resolveArms (gs bd : List String) : List (Pat × Expr) → List (Pat × Expr)
  | [] => []
  | (p, e) :: arms => (p, e.resolve gs (p.vars ++ bd)) :: Expr.resolveArms gs bd arms
end

/-! ### Run-time environment -/

/-- What a run reads: the type table, the `fn`s (parameter names, resolved body) and the top-level
`let`s computed so far (closed values). -/
structure RtEnv where
  tab : Table := {}
  fns : List (String × List String × Expr) := []
  lets : List (String × Expr) := []
  deriving Inhabited

/-- The `fn` a resolved name `@f` names. -/
def RtEnv.fn? (E : RtEnv) (x : String) : Option (List String × Expr) :=
  (E.fns.find? fun p => "@" ++ p.1 == x).map (·.2)

/-- The computed top-level `let` a resolved name names. -/
def RtEnv.let? (E : RtEnv) (x : String) : Option Expr :=
  (E.lets.find? fun p => "@" ++ p.1 == x).map (·.2)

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

/-- The outcome of one step. `next e' out` is a step to `e'` that printed `out`; `val` says the
term is a value. -/
inductive StepRes where
  | val
  | next (e : Expr) (out : Option String)
  | stuckMatch
  | stuckArity
  | wrong
  deriving BEq, Repr, Inhabited

/-- The same for the first non-value of a list. -/
inductive ListRes where
  | val
  | next (es : List Expr) (out : Option String)
  | stuckMatch
  | stuckArity
  | wrong
  deriving BEq, Repr, Inhabited

/-- Call a function value on values (spec §6 rule 1): the count is checked after the arguments
are values. A built constructor never reaches here (it is a value), so a constructor callee is
a count mismatch or a nullary one. -/
def RtEnv.apply (E : RtEnv) (f : Expr) (vs : List Expr) : StepRes :=
  match f.arity? E with
  | none => .wrong
  | some n =>
    if vs.length != n then .stuckArity else
    match f, vs with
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
def Expr.step (E : RtEnv) : Expr → StepRes
  | .var x =>
    if (Expr.var x).isVal E then .val else
    match E.let? x with
    | some v => .next v none
    | none => .wrong
  | .app f args =>
    if (Expr.app f args).isVal E then .val else
    match f.step E with
    | .next f' o => .next (.app f' args) o
    | .stuckMatch => .stuckMatch
    | .stuckArity => .stuckArity
    | .wrong => .wrong
    | .val =>
      match Expr.stepList E args with
      | .next args' o => .next (.app f args') o
      | .stuckMatch => .stuckMatch
      | .stuckArity => .stuckArity
      | .wrong => .wrong
      | .val => E.apply f args
  | .letIn x rhs body =>
    match rhs.step E with
    | .val => .next (body.subst [(x, rhs)]) none
    | .next r' o => .next (.letIn x r' body) o
    | .stuckMatch => .stuckMatch
    | .stuckArity => .stuckArity
    | .wrong => .wrong
  | .ite c t f =>
    match c.step E with
    | .val =>
      match c with
      | .bool true => .next t none
      | .bool false => .next f none
      | _ => .wrong
    | .next c' o => .next (.ite c' t f) o
    | .stuckMatch => .stuckMatch
    | .stuckArity => .stuckArity
    | .wrong => .wrong
  | .notE a =>
    match a.step E with
    | .val =>
      match a with
      | .bool b => .next (.bool (!b)) none
      | _ => .wrong
    | .next a' o => .next (.notE a') o
    | .stuckMatch => .stuckMatch
    | .stuckArity => .stuckArity
    | .wrong => .wrong
  | .tup es =>
    match Expr.stepList E es with
    | .next es' o => .next (.tup es') o
    | .stuckMatch => .stuckMatch
    | .stuckArity => .stuckArity
    | .wrong => .wrong
    | .val => .val
  | .doB steps final =>
    match steps with
    | [] => .next final none
    | .letS x rhs :: rest =>
      match rhs.step E with
      | .val => .next ((Expr.doB rest final).subst [(x, rhs)]) none
      | .next r' o => .next (.doB (.letS x r' :: rest) final) o
      | .stuckMatch => .stuckMatch
      | .stuckArity => .stuckArity
      | .wrong => .wrong
    | .exprS a :: rest =>
      match a.step E with
      | .val => .next (.doB rest final) none
      | .next a' o => .next (.doB (.exprS a' :: rest) final) o
      | .stuckMatch => .stuckMatch
      | .stuckArity => .stuckArity
      | .wrong => .wrong
  | .matchE s arms =>
    match s.step E with
    | .val =>
      match arms.findSome? fun (p, b) => (p.bind s).map b.subst with
      | some e' => .next e' none
      | none => .stuckMatch
    | .next s' o => .next (.matchE s' arms) o
    | .stuckMatch => .stuckMatch
    | .stuckArity => .stuckArity
    | .wrong => .wrong
  | .int _ | .bool _ | .str _ | .unit | .lam .. | .ctor _ => .val

/-- The first non-value of a list steps, the values before it staying. -/
def Expr.stepList (E : RtEnv) : List Expr → ListRes
  | [] => .val
  | e :: es =>
    match e.step E with
    | .next e' o => .next (e' :: es) o
    | .stuckMatch => .stuckMatch
    | .stuckArity => .stuckArity
    | .wrong => .wrong
    | .val =>
      match Expr.stepList E es with
      | .next es' o => .next (e :: es') o
      | .stuckMatch => .stuckMatch
      | .stuckArity => .stuckArity
      | .wrong => .wrong
      | .val => .val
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

/-- Run `e` for at most `fuel` steps; the result and the output in order. -/
def run (E : RtEnv) : Nat → Expr → RunRes × List String
  | 0, e => if e.isVal E then (.value e, []) else (.fuel, [])
  | n + 1, e =>
    match e.step E with
    | .val => (.value e, [])
    | .next e' o => let r := run E n e'; (r.1, o.toList ++ r.2)
    | .stuckMatch => (.stuckMatch, [])
    | .stuckArity => (.stuckArity, [])
    | .wrong => (.wrong, [])

/-- The top-level `let`s in order, each run to a value and stored. A run that does not end in a
value ends the whole run. -/
def runLets (gs : List String) (fuel : Nat) :
    RtEnv × List String → List Node → Except (RunRes × List String) (RtEnv × List String)
  | st, [] => .ok st
  | (E, out), .letN n _ init :: rest =>
    match run E fuel (init.resolve gs []) with
    | (.value v, o) => runLets gs fuel ({ E with lets := E.lets ++ [(n, v)] }, out ++ o) rest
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
        some (f.name, ps, f.body.resolve gs ps)
      | _ => none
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
