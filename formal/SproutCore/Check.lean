import SproutCore.Syntax

/-!
# The Sprout Core checker (stages 1 and 2a)

Implements the spec's rules, not textbook HM. Every rule carries a tag
`-- spec §<heading>: <keyword>`; `formal/spec-snapshot/` pins the spec text those tags cite
(docs/lean-model-v0.md §7).

Scope of the effect model (stage 1, no effect variables): an arrow's effect is `pure` or `IO`.
A type variable solved to an arrow keeps that arrow's effect, so the checker is faithful where no
variable is solved to arrows of differing effects. The generator aims to stay out of that region
(`Gen.lean`), and the oracle reports a program that leaves it as a disagreement; stage 4 replaces
the model with effect variables and bounds.

ADTs (stage 2a): `checkTypes` reads the type declarations into a `Table` before inference, with
each parameter's variance read from the fields (`withVariance`, spec §7 rule 8), and `infer` reads
it through `Rules.tab`; `flow` and `joinTy` take the variances as `Table.variance`.
Exhaustiveness (`covers`) and the unreachable-branch rule (`branchUnreachable`) are functions of
the patterns and the resolved scrutinee type only. `branchUnreachable` also uses `covers` on one
pattern at a time: `Bool`, `Unit` and tuples count, as for the compiler's `pattern_covers`.
-/

namespace SproutCore

/-- A constructor of a declared type: the type it builds, that type's parameter count, and its
field types with the type's parameters written `.gen i`. -/
structure CtorInfo where
  name : String
  ty : String
  nparams : Nat
  fields : List Ty
  deriving Repr, Inhabited

/-- A declared type: its parameter count, its constructors in declaration order and its parameters'
variances (spec §7 rule 8, read from the fields by `checkTypes`). -/
structure TypeInfo where
  name : String
  nparams : Nat
  ctors : List String
  vars : List Variance := []
  deriving Repr, Inhabited

/-- The program's type declarations, read once before inference (`checkTypes`). -/
structure Table where
  types : List TypeInfo := []
  ctors : List CtorInfo := []
  deriving Repr, Inhabited

def Table.type? (tab : Table) (n : String) : Option TypeInfo := tab.types.find? (·.name == n)

def Table.ctor? (tab : Table) (c : String) : Option CtorInfo := tab.ctors.find? (·.name == c)

/-- The variance of each declared type's parameters; invariant where the table says nothing, which
fails towards a reject (docs/effect-subsumption-v0.md §6.4). -/
def Table.variance (tab : Table) : VTab := fun n i =>
  ((tab.type? n).bind fun ti => ti.vars[i]?).getD .inv

/-- Rule switches. All on is the model; the oracle self-test plants a model with one off. `tab` is
not a switch: `checkProgram` fills it from the program, and `infer` only reads it. -/
structure Rules where
  /-- spec §5.6 existentials: "a local `let` is monomorphic". -/
  localLetMono : Bool := true
  /-- spec §7 rule 8: "A type ARGUMENT is judged by its parameter's variance". Off, every argument
  is covariant, as the compiler still judges it; the oracle uses that to name a disagreement that
  variance alone causes. -/
  variance : Bool := true
  tab : Table := {}
  /-- An extra match check the oracle switches on: given the table, the scrutinee type and the
  arms' patterns, a key and a detail to reject with. Off by default (never rejects), and every
  theorem is about the default (docs/lean-model-v0.md §6). `FullMatch` fills it. -/
  fullMatch : Table → Ty → List Pat → Option (String × String) := fun _ _ _ => none

structure CState where
  subst : Array (Option Ty) := #[]
  nextSk : Nat := 0

/-- A checker failure. `fuel` is not a verdict: it means a run was cut off, and every consumer
reports it as a harness error. `expectBool` is the only handler and it re-throws `fuel`. -/
inductive CErr where
  /-- A rejection; `key` is what the oracle's allowlist names. -/
  | reject (key detail : String)
  | fuel
  deriving Repr, Inhabited

/-- The message of a rejection, `<key>: <detail>`. -/
def CErr.render : CErr → String
  | .reject key detail => s!"{key}: {detail}"
  | .fuel => "fuel exhausted"

/-- The rejection key, or `none` for running out of fuel. -/
def CErr.key? : CErr → Option String
  | .reject key _ => some key
  | .fuel => none

/-- The depth budget of one `shallow`/`zonk`/`flow`/`joinTy`/`peel` call. It is read from the
reader, not kept in `CState`, which `try` rolls back; each such call starts afresh from it. -/
def defaultFuel : Nat := 10000

/-- The budget is the reader; the state rolls back under `try`, the error is `CErr`. -/
abbrev M := ReaderT Nat (StateT CState (Except CErr))

/-- Reject with `<key>: <detail>`; the key is what the oracle's allowlist names. -/
def reject {α : Type} (key detail : String) : M α := throw (CErr.reject key detail)

def fresh : M Ty := do
  let s ← get
  set { s with subst := s.subst.push none }
  return .mv s.subst.size

def freshSkolem : M Ty := do
  let s ← get
  set { s with nextSk := s.nextSk + 1 }
  return .skolem s.nextSk

/-- A function type. The effect sits on the innermost arrow, so a pure arrow whose result is an
arrow is one longer arrow (spec §7 rule 9: "an annotation attaches to the innermost arrow").
An empty parameter list is an arrow of its own, never merged (spec §7 rule 9: "`fn f() -> T` has
type `() -> T`", and `() -> T` is not `Unit -> T`). -/
def mkArr (ps : List Ty) (r : Ty) (e : Eff) : Ty :=
  match r, e with
  | .arr ps' r' e', .pure => if ps.isEmpty || ps'.isEmpty then .arr ps r e else .arr (ps ++ ps') r' e'
  | _, _ => .arr ps r e

/-- Follow metavariable bindings. Each step spends one unit of fuel; `0` throws `.fuel`. -/
def shallowF : Nat → Ty → M Ty
  | 0, _ => throw .fuel
  | k + 1, .mv n => do
    match (← get).subst[n]? with
    | some (some t) => shallowF k t
    | _ => pure (.mv n)
  | _ + 1, t => pure t

def shallow (t : Ty) : M Ty := do shallowF (← read) t

/-- Substitute under the type. Fuel bounds the depth, binding chains included. -/
def zonkF : Nat → Ty → M Ty
  | 0, _ => throw .fuel
  | k + 1, t => do
    match ← shallowF k t with
    | .tup ts => return .tup (← ts.mapM (zonkF k))
    | .arr ps r e => return mkArr (← ps.mapM (zonkF k)) (← zonkF k r) e
    | .adt n ts => return .adt n (← ts.mapM (zonkF k))
    | t => return t

def zonk (t : Ty) : M Ty := do zonkF (← read) t

mutual
def metasOf : Ty → List Nat
  | .mv n => [n]
  | .tup ts => metasOfList ts
  | .arr ps r _ => metasOfList ps ++ metasOf r
  | .adt _ ts => metasOfList ts
  | _ => []

def metasOfList : List Ty → List Nat
  | [] => []
  | t :: ts => metasOf t ++ metasOfList ts
end

def occursIn (n : Nat) (t : Ty) : Bool := (metasOf t).contains n

def bindMeta (n : Nat) (t : Ty) : M Unit := do
  let t ← zonk t
  if occursIn n t then reject "occurs" "infinite type"
  modify fun s => { s with subst := s.subst.set! n (some t) }

/-- One type argument of a flow (spec §7 rule 8), given the flow one level down: a covariant
argument flows as is, a contravariant one reversed, an invariant one both ways. A failure keeps the
key of the comparison that failed; the oracle names one that only variance causes (`shapeOf`). -/
def flowArg (flow : Ty → Ty → M Unit) : Variance → Ty → Ty → M Unit
  | .co, x, y => flow x y
  | .contra, x, y => flow y x
  | .inv, x, y => do flow x y; flow y x

/-- `flow actual expected`: shape unification plus the directional effect comparison of
spec §7 rule 8. The direction reverses under an arrow's parameter, and under a type argument as
`V` says. -/
def flowF (V : VTab) : Nat → Ty → Ty → M Unit
  | 0, _, _ => throw .fuel
  | k + 1, a, e => do
  let a ← shallowF k a
  let e ← shallowF k e
  match a, e with
  | .mv n, .mv m => if n == m then pure () else bindMeta n (.mv m)
  | .mv n, t => bindMeta n t
  | t, .mv m => bindMeta m t
  | .int, .int => pure ()
  | .bool, .bool => pure ()
  | .str, .str => pure ()
  | .unit, .unit => pure ()
  | .skolem n, .skolem m =>
    -- spec §7 rule 15: a written type variable is rigid
    if n == m then pure () else reject "rigid" "two written type variables merged"
  | .tup as, .tup es =>
    if as.length == es.length then
      for (x, y) in as.zip es do flowF V k x y
    else reject "mismatch" "tuple arity"
  | .arr aps ar ae, .arr eps er ee =>
    -- spec §7 rule 9: `() -> T` and `Unit -> T` are distinct, and neither is assignable to the other
    if aps.isEmpty != eps.isEmpty then reject "mismatch" "arrow arity" else
    let m := min aps.length eps.length
    for (ap, ep) in (aps.take m).zip (eps.take m) do flowF V k ep ap
    if aps.length == eps.length then
      flowF V k ar er
      -- spec §7 rule 8: a function VALUE may not enter a slot that permits less effect
      unless ae.le ee do reject "effect-slot" "IO function where a pure one is required"
    else if aps.length > eps.length then
      -- the expected arrow's result is itself the rest of the actual arrow; the effect sits on
      -- the innermost arrow, so the outer one is pure and this inner `flow` compares the effect
      flowF V k (.arr (aps.drop m) ar ae) er
    else
      unless ae.le .pure do reject "effect-slot" "IO function where a pure one is required"
      flowF V k ar (.arr (eps.drop m) er ee)
  | .adt n as, .adt m es =>
    -- spec §7 rule 8: "A type ARGUMENT is judged by its parameter's variance" (`flowArg`)
    if n == m && as.length == es.length then
      for q in argVars V n 0 as es do flowArg (flowF V k) q.1 q.2.1 q.2.2
    else reject "mismatch" "type mismatch"
  | _, _ => reject "mismatch" "type mismatch"

def flow (V : VTab) (a e : Ty) : M Unit := do flowF V (← read) a e

/-- One argument of a peer join (spec §7 rule 8), given the join and the flow one level down: a
covariant argument joins at the same polarity, a contravariant one at the reversed one, and an
invariant one must agree, each flowing into the other. -/
def joinArg (join : Bool → Ty → Ty → M Ty) (flow : Ty → Ty → M Unit) (pos : Bool) :
    Variance → Ty → Ty → M Ty
  | .co, x, y => join pos x y
  | .contra, x, y => join (!pos) x y
  | .inv, x, y => do flow x y; flow y x; pure x

/-- Peer join, with the polarity that reverses under a parameter: the least upper bound at
positive depth, the greatest lower bound at negative depth (spec §7 rule 8, "A peer join is
covered too"). A type argument joins by its parameter's variance in `V`. -/
def joinTyF (V : VTab) : Nat → Bool → Ty → Ty → M Ty
  | 0, _, _, _ => throw .fuel
  | k + 1, pos, a, b => do
  let a ← shallowF k a
  let b ← shallowF k b
  match a, b with
  | .mv n, .mv m => if n == m then pure a else do bindMeta n b; pure b
  | .mv n, t => do bindMeta n t; pure t
  | t, .mv n => do bindMeta n t; pure t
  | .int, .int => pure a
  | .bool, .bool => pure a
  | .str, .str => pure a
  | .unit, .unit => pure a
  | .skolem n, .skolem m =>
    if n == m then pure a else reject "rigid" "two written type variables merged"
  | .tup as, .tup bs =>
    if as.length == bs.length then
      return .tup (← (as.zip bs).mapM fun (x, y) => joinTyF V k pos x y)
    else reject "mismatch" "tuple arity"
  | .arr aps ar ae, .arr bps br be =>
    if aps.length == bps.length then
      let ps ← (aps.zip bps).mapM fun (x, y) => joinTyF V k (!pos) x y
      let r ← joinTyF V k pos ar br
      return mkArr ps r (if pos then ae.join be else ae.meet be)
    else if aps.isEmpty || bps.isEmpty then
      -- spec §7 rule 9: `() -> T` is not `Unit -> T`
      reject "mismatch" "arrow arity"
    else
      -- the stored arities differ when a result variable was later solved to an arrow: split the
      -- longer arrow, as `flow` does. The shorter one's result joins the longer one's rest, which
      -- is an arrow whose outer effect is pure.
      let m := min aps.length bps.length
      let ps ← ((aps.take m).zip (bps.take m)).mapM fun (x, y) => joinTyF V k (!pos) x y
      if aps.length > bps.length then
        let r ← joinTyF V k pos (.arr (aps.drop m) ar ae) br
        return mkArr ps r (if pos then be else .pure)
      else
        let r ← joinTyF V k pos ar (.arr (bps.drop m) br be)
        return mkArr ps r (if pos then ae else .pure)
  | .adt n as, .adt m bs =>
    -- spec §7 rule 8: each argument by its parameter's variance (`joinArg`)
    if n == m && as.length == bs.length then
      return .adt n (← (argVars V n 0 as bs).mapM fun q =>
        joinArg (joinTyF V k) (flowF V k) pos q.1 q.2.1 q.2.2)
    else reject "mismatch" "branch types differ"
  | _, _ => reject "mismatch" "branch types differ"

def joinTy (V : VTab) (pos : Bool) (a b : Ty) : M Ty := do joinTyF V (← read) pos a b

/-! ### Environments and schemes -/

inductive Bind where
  /-- A local, or a group member's own type inside its group (monomorphic). -/
  | mono (t : Ty)
  /-- A generalised top-level binding: `gen 0 .. n-1` are its quantified variables. -/
  | poly (n : Nat) (t : Ty)
  /-- A top-level `fn` inside its own group, monomorphic; `arity` is its parameter count. -/
  | fnMono (arity : Nat) (t : Ty)
  | fnPoly (arity : Nat) (n : Nat) (t : Ty)

abbrev Env := List (String × Bind)

mutual
def instTy (ms : Array Ty) : Ty → Ty
  | .gen i => ms[i]!
  | .tup ts => .tup (instTyList ms ts)
  | .arr ps r e => .arr (instTyList ms ps) (instTy ms r) e
  | .adt n ts => .adt n (instTyList ms ts)
  | t => t

def instTyList (ms : Array Ty) : List Ty → List Ty
  | [] => []
  | t :: ts => instTy ms t :: instTyList ms ts
end

def instantiate (n : Nat) (t : Ty) : M Ty := do
  let mut ms : Array Ty := #[]
  for _ in [0:n] do ms := ms.push (← fresh)
  return instTy ms t

/-- The `gen` index of `t` in `tab`, adding it when new. -/
def genSlot (tab : Array Ty) (t : Ty) : Array Ty × Ty :=
  match tab.findIdx? (· == t) with
  | some i => (tab, .gen i)
  | none => (tab.push t, .gen tab.size)

mutual
/-- Replace the metas not in `keep` and every skolem by `gen` variables. -/
def genGo (keep : List Nat) (tab : Array Ty) : Ty → Array Ty × Ty
  | t@(.mv n) => if keep.contains n then (tab, t) else genSlot tab t
  | t@(.skolem _) => genSlot tab t
  | .tup ts =>
    let (tab, ts') := genGoList keep tab ts
    (tab, .tup ts')
  | .arr ps r e =>
    let (tab, ps') := genGoList keep tab ps
    let (tab, r') := genGo keep tab r
    (tab, .arr ps' r' e)
  | .adt n ts =>
    let (tab, ts') := genGoList keep tab ts
    (tab, .adt n ts')
  | t => (tab, t)

def genGoList (keep : List Nat) (tab : Array Ty) : List Ty → Array Ty × List Ty
  | [] => (tab, [])
  | t :: ts =>
    let (tab, t') := genGo keep tab t
    let (tab, ts') := genGoList keep tab ts
    (tab, t' :: ts')
end

def generalize (keep : List Nat) (t : Ty) : M (Nat × Ty) := do
  let t ← zonk t
  let (tab, t') := genGo keep #[] t
  return (tab.size, t')

def envMetas (env : Env) : M (List Nat) := do
  let mut acc := []
  for (_, b) in env do
    match b with
    | .mono t | .fnMono _ t => acc := acc ++ metasOf (← zonk t)
    | _ => pure ()
  return acc

/-! ### Written types -/

mutual
def namedIn : Ty → List String
  | .named s => [s]
  | .tup ts => namedInList ts
  | .arr ps r _ => namedInList ps ++ namedIn r
  | .adt _ ts => namedInList ts
  | _ => []

def namedInList : List Ty → List String
  | [] => []
  | t :: ts => namedIn t ++ namedInList ts
end

def hasNamed (t : Ty) : Bool := !(namedIn t).isEmpty

/-- A written `n ts`: `n` is a declared type and `ts` gives each of its parameters. Core has no
aliases, classes, externs or higher-kinded parameters, so a kind here is a parameter count. -/
def adtArity (tab : Table) (n : String) (ts : List Ty) : Except CErr Unit :=
  match tab.type? n with
  -- spec §5.6: "Referencing an undeclared uppercase type name is a compile error"; in a
  -- signature the bundler refuses it, though §5.6 calls that position unvalidated
  | none => throw (.reject "unknown-type" s!"unknown type {n}")
  | some ti =>
    -- spec §8.5.1: every written type has kind `Type`
    if ts.length != ti.nparams then
      throw (.reject "type-arity" s!"{n} takes {ti.nparams} arguments")
    else pure ()

mutual
/-- Read a written type, mapping each type variable through `f`, and normalise arrows. Every
written type outside a field goes through here, so each is kind-checked against `tab`. -/
def elabTy (tab : Table) (f : String → Ty) : Ty → M Ty
  | .named s =>
    -- `_` is not a type in any position (spec §5.6; compiler: "unknown type `_`")
    if s == "_" then reject "unknown-type" "`_` is not a type" else pure (f s)
  | .tup ts => return .tup (← elabTyList tab f ts)
  | .arr ps r e => do
    let r' ← elabTy tab f r
    -- spec §7 rule 9: the annotation attaches to the innermost arrow; an `!{IO}` outer arrow
    -- with a WRITTEN arrow result has no spelling. The test is on `r`, as `Ty.elab` does: a
    -- variable that `f` maps to an arrow does not trip it.
    match r, e with
    | .arr .., .io => reject "ill-formed" "effect on an arrow whose result is an arrow"
    | _, _ => pure (mkArr (← elabTyList tab f ps) r' e)
  | .adt n ts => do
    -- spec §8.5.1: "Every type the program writes is judged"
    match adtArity tab n ts with
    | .error e => throw e
    | .ok _ => return .adt n (← elabTyList tab f ts)
  | t => pure t

def elabTyList (tab : Table) (f : String → Ty) : List Ty → M (List Ty)
  | [] => pure []
  | t :: ts => do
    let t' ← elabTy tab f t
    return t' :: (← elabTyList tab f ts)
end

/-! ### Free variables -/

/-- The names a `do` block's steps bind, added to `bound` (the scope of its final expression). -/
def stepBound : List String → List Step → List String
  | bound, [] => bound
  | bound, .letS x _ :: rest => stepBound (x :: bound) rest
  | bound, .exprS _ :: rest => stepBound bound rest

mutual
/-- The variables a pattern binds, left to right. -/
def Pat.vars : Pat → List String
  | .var x => [x]
  | .tup ps => Pat.varsList ps
  | .ctor _ ps => Pat.varsList ps
  | _ => []

def Pat.varsList : List Pat → List String
  | [] => []
  | p :: ps => p.vars ++ Pat.varsList ps
end

mutual
def fvStep (bound : List String) : List Step → List String
  | [] => []
  | .letS x rhs :: rest => fv bound rhs ++ fvStep (x :: bound) rest
  | .exprS e :: rest => fv bound e ++ fvStep bound rest

def fvList (bound : List String) : List Expr → List String
  | [] => []
  | e :: es => fv bound e ++ fvList bound es

def fv (bound : List String) : Expr → List String
  | .var x => if bound.contains x then [] else [x]
  | .lam x _ b => fv (x :: bound) b
  | .app f as => fv bound f ++ fvList bound as
  | .letIn x r b => fv bound r ++ fv (x :: bound) b
  | .ite c t e => fv bound c ++ fv bound t ++ fv bound e
  | .tup es => fvList bound es
  | .notE e => fv bound e
  | .doB steps final => fvStep bound steps ++ fv (stepBound bound steps) final
  | .matchE scrut arms => fv bound scrut ++ fvArms bound arms
  | _ => []

def fvArms (bound : List String) : List (Pat × Expr) → List String
  | [] => []
  | (p, e) :: arms => fv (p.vars ++ bound) e ++ fvArms bound arms
end

/-! ### Patterns -/

/-- `n` fresh variables. -/
def freshN (n : Nat) : M (List Ty) := do
  let mut ms := []
  for _ in [0:n] do ms := ms ++ [← fresh]
  return ms

def CtorInfo.result (c : CtorInfo) : Ty := .adt c.ty ((List.range c.nparams).map .gen)

/-- A constructor named in value position: nullary, a value of its type; else a pure function of
its fields (spec §5.3). -/
def CtorInfo.scheme (c : CtorInfo) : Ty :=
  if c.fields.isEmpty then c.result else .arr c.fields c.result .pure

mutual
/-- Check a pattern against the type `t` of the value it matches; the variables it binds, left to
right. The value flows into the pattern. -/
def checkPat (tab : Table) : Pat → Ty → M (List (String × Ty))
  | .wild, _ => pure []
  | .var x, t => pure [(x, t)]
  | .int _, t => do flow tab.variance t .int; pure []
  | .bool _, t => do flow tab.variance t .bool; pure []
  | .str _, t => do flow tab.variance t .str; pure []
  -- spec §5.5: "`()` is the unit pattern and matches only the `Unit` value"
  | .unit, t => do flow tab.variance t .unit; pure []
  | .tup ps, t => do
    -- spec §5.5: "Tuple patterns are positional and arity-sensitive"
    let ms ← freshN ps.length
    flow tab.variance t (.tup ms)
    checkPats tab ps ms
  | .ctor c ps, t => do
    let some ci := tab.ctor? c | reject "unknown-ctor" s!"unknown constructor {c}"
    -- spec §5.3: a constructor is saturated by its declared fields
    unless ps.length == ci.fields.length do
      reject "ctor-arity" s!"{c} has {ci.fields.length} fields"
    let ms ← freshN ci.nparams
    -- spec §7 rule 7: a constructor pattern matches values of its declared type
    flow tab.variance t (.adt ci.ty ms)
    checkPats tab ps (ci.fields.map (instTy ms.toArray))

def checkPats (tab : Table) : List Pat → List Ty → M (List (String × Ty))
  | p :: ps, t :: ts => do
    let b ← checkPat tab p t
    let rest ← checkPats tab ps ts
    -- spec §5.5: "A pattern binds each name at most once"; the repeat is reported where the
    -- two halves meet, and every composite pattern reaches here through its element list
    if let some (x, _) := b.find? fun (x, _) => rest.any fun (y, _) => y == x then
      reject "dup-binder" s!"{x} is bound more than once in this pattern"
    return b ++ rest
  | _, _ => pure []
end

def Pat.isCatchAll : Pat → Bool
  | .wild | .var _ => true
  | _ => false

def Pat.isLit : Pat → Bool
  | .int _ | .bool _ | .str _ | .unit => true
  | _ => false

mutual
def Pat.size : Pat → Nat
  | .tup ps => 1 + Pat.sizes ps
  | .ctor _ ps => 1 + Pat.sizes ps
  | _ => 1

def Pat.sizes : List Pat → Nat
  | [] => 0
  | p :: ps => p.size + Pat.sizes ps
end

/-- The sub-pattern lists of the patterns `c q1 … qk`, in order. -/
def ctorArgs (c : String) (k : Nat) : List Pat → List (List Pat)
  | [] => []
  | .ctor d qs :: ps => if d == c && qs.length == k then qs :: ctorArgs c k ps else ctorArgs c k ps
  | _ :: ps => ctorArgs c k ps

/-- The element lists of the tuple patterns of arity `k`, in order. -/
def tupArgs (k : Nat) : List Pat → List (List Pat)
  | [] => []
  | .tup qs :: ps => if qs.length == k then qs :: tupArgs k ps else tupArgs k ps
  | _ :: ps => tupArgs k ps

/-- Column `i` of the rows: the sub-patterns at field position `i`. -/
def column (i : Nat) (rows : List (List Pat)) : List Pat := rows.filterMap (·[i]?)

def rowsSize (rows : List (List Pat)) : Nat := (rows.map Pat.sizes).sum

theorem Pat.size_pos (p : Pat) : 1 ≤ p.size := by
  cases p <;> simp [Pat.size] <;> omega

theorem ctorArgs_size (c : String) (k : Nat) :
    ∀ ps : List Pat, rowsSize (ctorArgs c k ps) + ps.length ≤ Pat.sizes ps
  | [] => by simp [ctorArgs, rowsSize]
  | p :: ps => by
    have ih := ctorArgs_size c k ps
    have hp := Pat.size_pos p
    cases p with
    | ctor d qs =>
      simp only [ctorArgs]
      split <;> simp_all [rowsSize, Pat.sizes, Pat.size] <;> omega
    | _ => simp_all [ctorArgs, rowsSize, Pat.sizes] <;> omega

theorem tupArgs_size (k : Nat) :
    ∀ ps : List Pat, rowsSize (tupArgs k ps) + ps.length ≤ Pat.sizes ps
  | [] => by simp [tupArgs, rowsSize]
  | p :: ps => by
    have ih := tupArgs_size k ps
    have hp := Pat.size_pos p
    cases p with
    | tup qs =>
      simp only [tupArgs]
      split <;> simp_all [rowsSize, Pat.sizes, Pat.size] <;> omega
    | _ => simp_all [tupArgs, rowsSize, Pat.sizes] <;> omega

theorem Pat.size_le_of_getElem? : ∀ (qs : List Pat) (i : Nat) (p : Pat), qs[i]? = some p →
    p.size ≤ Pat.sizes qs
  | [], _, _, h => by simp at h
  | q :: qs, 0, p, h => by simp at h; subst h; simp [Pat.sizes]
  | q :: qs, i + 1, p, h => by
    simp at h
    have := Pat.size_le_of_getElem? qs i p h
    simp [Pat.sizes]; omega

theorem column_size (i : Nat) :
    ∀ rows : List (List Pat), Pat.sizes (column i rows) ≤ rowsSize rows
  | [] => by simp [column, rowsSize, Pat.sizes]
  | q :: rows => by
    have ih := column_size i rows
    simp only [column, rowsSize] at ih ⊢
    rw [List.filterMap_cons]
    split
    · simp; omega
    · rename_i p hp
      have := Pat.size_le_of_getElem? q i p hp
      simp [Pat.sizes]; omega

/-- spec §5.5: the patterns `ps` cover the type `t`, one column at a time. A catch-all covers
anything; `Bool` needs `true` and `false`, `Unit` needs `()`; a constructor is covered when some
pattern names it and, for each of its fields, the union of the sub-patterns at that position
covers the field's type; an ADT when every constructor is. `Int`, `String`, a type variable and an
arrow are covered only by a catch-all. A tuple is read as a type with one constructor whose fields
are its elements (§5.5 names only constructors, `Bool`, `Unit` and scalars; its own example of the
per-column gap is a tuple). No pattern covers nothing. `t` is resolved: no bound variable in it. -/
def covers (tab : Table) (t : Ty) (ps : List Pat) : Bool :=
  if _h : ps = [] then false
  else if ps.any Pat.isCatchAll then true
  else match t with
  | .bool => ps.contains (.bool true) && ps.contains (.bool false)
  | .unit => ps.contains .unit
  | .tup ts =>
    let rows := tupArgs ts.length ps
    !rows.isEmpty && ts.zipIdx.all fun (f, i) => covers tab f (column i rows)
  | .adt n args =>
    match tab.type? n with
    | none => false
    | some ti => ti.ctors.all fun c =>
      match tab.ctor? c with
      | none => false
      | some ci =>
        let rows := ctorArgs c ci.fields.length ps
        !rows.isEmpty && (ci.fields.map (instTy args.toArray)).zipIdx.all fun (f, i) =>
          covers tab f (column i rows)
  | _ => false
termination_by Pat.sizes ps
decreasing_by
  all_goals
    have h1 := column_size i rows
    have h2 : ps.length ≥ 1 := List.length_pos_iff.mpr _h
  · have := tupArgs_size ts.length ps; simp only [rows] at h1; omega
  · have := ctorArgs_size c ci.fields.length ps; simp only [rows] at h1; omega

/-- The patterns `c qs` cover the constructor `c` of `t` on their own. -/
def ctorComplete (tab : Table) (t : Ty) (c : String) (qs : List Pat) : Bool :=
  match t, tab.ctor? c with
  | .adt _ args, some ci =>
    qs.length == ci.fields.length &&
      ((ci.fields.map (instTy args.toArray)).zip qs).all fun (f, q) => covers tab f [q]
  | _, _ => false

/-- spec §5.5: a top-level branch `p` after the branches `prev` is unreachable when one earlier
branch `q` covers the scrutinee type on its own (`covers tab t [q]`: a catch-all, `()` on `Unit`, a
tuple pattern whose elements each cover on their own, the only constructor of an ADT with
sub-patterns that each cover their field), repeats an earlier top-level literal pattern, repeats an
earlier constructor branch that covers that constructor completely, comes after both `true` and
`false` on a `Bool`, or comes after all constructors of an ADT are covered. "Covered" in the
constructor cases is one earlier branch covering the constructor on its own, and `covers` on one
pattern is likewise one branch: §5.5's per-column notion over several branches would flag a
reachable `_` (`| P(Nothing, _) | P(_, Nothing) | _`, `| (true, _) | (false, _) | _`). -/
def branchUnreachable (tab : Table) (t : Ty) (prev : List Pat) (p : Pat) : Bool :=
  let done (c : String) := prev.any fun q =>
    match q with
    | .ctor d qs => d == c && ctorComplete tab t d qs
    | _ => false
  prev.any (fun q => covers tab t [q]) ||
  (p.isLit && prev.contains p) ||
  (match p with
    | .ctor c _ => done c
    | _ => false) ||
  (match t with
    | .bool => prev.contains (.bool true) && prev.contains (.bool false)
    | .adt n _ => match tab.type? n with
      | some ti => ti.ctors.all done
      | none => false
    | _ => false)

/-- The index of the first unreachable top-level branch, if any. -/
def unreachableAt (tab : Table) (t : Ty) : List Pat → List Pat → Nat → Option Nat
  | _, [], _ => none
  | prev, p :: ps, i =>
    if branchUnreachable tab t prev p then some i else unreachableAt tab t (prev ++ [p]) ps (i + 1)

/-! ### Expressions -/

def isLam : Expr → Bool
  | .lam .. => true
  | _ => false

/-- The prelude name the stage-1 fragment can reach. -/
def preludeEnv : Env := [("print_str", .fnPoly 1 0 (.arr [.str] .unit .io))]

/-- Bind a local `let`. -/
def bindLocal (rules : Rules) (env : Env) (x : String) (t : Ty) : M Env := do
  if rules.localLetMono then
    -- spec §5.6 existentials: "a local `let` is monomorphic"
    return (x, .mono t) :: env
  else
    let keep ← envMetas env
    let (n, t') ← generalize keep t
    return (x, .poly n t') :: env

/-- `t` flows into `Bool`, or reject with `key`. A flow into `Bool` reaches no type argument, so
it reads no variance. -/
def expectBool (t : Ty) (key detail : String) : M Unit := do
  let ok ← try flow VTab.co t .bool; pure true catch
    | .reject .. => pure false
    | .fuel => throw .fuel
  unless ok do reject key detail

/-- The slots of a call, its result type and the effect the call itself performs. -/
def peelF : Nat → Ty → Nat → M (List Ty × Ty × Eff)
  | 0, _, _ => throw .fuel
  | k + 1, t, n => do
  match ← shallowF k t with
  | .arr ps r e =>
    if n == ps.length then pure (ps, r, e)
    -- spec §7 rule 9: calling a `() -> T` requires the empty argument list
    else if ps.isEmpty then reject "mismatch" "call of a function taking no arguments with some"
    -- spec §5.3, §7 rule 9: no arrow but `() -> T` takes zero arguments, so the run-time count
    -- check of a value call can never pass (the compiler: "requires arguments but was called with
    -- none")
    else if n == 0 then reject "arity" "call of a function requiring arguments with none"
    else if n < ps.length then
      -- spec §5.3: applying a function-typed value is checked at run time; typed as the rest
      pure (ps.take n, mkArr (ps.drop n) r e, .pure)
    else
      let (s2, r2, e2) ← peelF k r (n - ps.length)
      pure (ps ++ s2, r2, e.join e2)
  | .mv m => do
    let ps ← freshN n
    let r ← fresh
    bindMeta m (.arr ps r .pure)
    pure (ps, r, .pure)
  | _ => reject "mismatch" "call of a non-function"

def peel (t : Ty) (n : Nat) : M (List Ty × Ty × Eff) := do peelF (← read) t n

/-- A call of a known `fn` passes exactly its parameter count (spec §5.3). -/
def arityCheck (env : Env) (f : Expr) (n : Nat) : M Unit :=
  match f with
  | .var x =>
    match env.lookup x with
    | some (.fnMono k _) | some (.fnPoly k _ _) =>
      if k != n then reject "arity" s!"{x} expects {k} arguments" else pure ()
    | _ => pure ()
  | _ => pure ()

/-- A call of a constructor passes exactly its field count (spec §5.3: "under-applying one is the
same compile error as under-applying a function"). An unknown one is left to `infer`. -/
def ctorArity (tab : Table) (f : Expr) (n : Nat) : M Unit :=
  match f with
  | .ctor c =>
    match tab.ctor? c with
    | some ci =>
      if ci.fields.length != n then reject "arity" s!"{c} expects {ci.fields.length} arguments"
      else pure ()
    | none => pure ()
  | _ => pure ()

/-- Bind a pattern's variables or a function's parameters, the later over the earlier. -/
def bindPat (env : Env) (bs : List (String × Ty)) : Env :=
  bs.foldl (fun env (x, t) => (x, Bind.mono t) :: env) env

/-- A lambda's parameter type: the annotation, else fresh. In argument position it is then tied
to the callee's slot. -/
def lamParam (tab : Table) (slot : Option Ty) (ann : Option Ty) : M Ty := do
  let pt ← match ann with
    | some t =>
      -- spec §5.3: a type variable in a lambda parameter annotation is rejected in v0
      if hasNamed t then reject "lam-ann-var" "type variable in a lambda parameter annotation"
      elabTy tab (fun _ => .unit) t
    | none => fresh
  -- spec §7 rule 4: in argument position the parameter type comes from the callee's slot
  if let some s := slot then
    match ← shallow s with
    | .arr (p :: _) _ _ => flow tab.variance p pt
    | _ => pure ()
  pure pt

mutual
def infer (rules : Rules) (env : Env) : Expr → M (Ty × Eff)
  | .var x =>
    match env.lookup x with
    | none => reject "unknown-var" s!"unknown variable {x}"
    | some (.mono t) => pure (t, .pure)
    | some (.fnMono _ t) => pure (t, .pure)
    | some (.poly n t) => return (← instantiate n t, .pure)
    | some (.fnPoly _ n t) => return (← instantiate n t, .pure)
  | .int _ => pure (.int, .pure)
  | .bool _ => pure (.bool, .pure)
  | .str _ => pure (.str, .pure)
  | .unit => pure (.unit, .pure)
  | .lam x ann body => do
    let pt ← lamParam rules.tab none ann
    let (tb, eb) ← infer rules ((x, .mono pt) :: env) body
    -- a lambda is a value: it is pure, and its arrow carries the body's effect
    pure (mkArr [pt] tb eb, .pure)
  | .app f args => do
    -- spec §5.3: a call saturates a known function; under- and over-application is an error
    arityCheck env f args.length
    ctorArity rules.tab f args.length
    let (tf, ef) ← infer rules env f
    let (slots, res, callEff) ← peel tf args.length
    -- spec §7 rule 3: non-lambda arguments are unified against their slots first
    let eff ← inferPlainArgs rules env args slots (ef.join callEff)
    -- spec §7 rule 3: then each lambda is inferred with its parameter type from the slot
    let eff ← inferLamArgs rules env args slots eff
    pure (res, eff)
  | .letIn x rhs body => do
    let (t, e) ← infer rules env rhs
    -- spec §5.2.1: the right-hand side of a `let … in` must be pure
    unless e == .pure do reject "let-rhs-io" "effectful right-hand side"
    let env' ← bindLocal rules env x t
    infer rules env' body
  | .ite c t e => do
    -- spec §7 rule 2: `if` condition must be Bool
    let (tc, ec) ← infer rules env c
    expectBool tc "if-cond" "condition is not Bool"
    let (tt, et) ← infer rules env t
    let (te, ee) ← infer rules env e
    -- spec §5.4: both branches have a common type neither owns; spec §7 rule 8: peer join
    let ty ← joinTy rules.tab.variance true tt te
    pure (ty, ec.join (et.join ee))
  | .tup es => do
    -- spec §7 rule 12: tuples are structural, exact arity
    let (ts, eff) ← inferTuple rules env es
    pure (.tup ts, eff)
  | .notE e => do
    -- spec §5.3b: the operand of `!` must be Bool
    let (t, eff) ← infer rules env e
    expectBool t "not-bool" "operand of ! is not Bool"
    pure (.bool, eff)
  | .doB steps final => do
    let (env', eff) ← inferSteps rules env steps
    let (t, ef) ← infer rules env' final
    pure (t, eff.join ef)
  | .ctor c => do
    let some ci := rules.tab.ctor? c | reject "unknown-ctor" s!"unknown constructor {c}"
    -- spec §7 rule 7: a constructor produces values of its declared type; spec §5.3: a nullary
    -- one is a value, any other one named bare is a function value
    return (← instantiate ci.nparams ci.scheme, .pure)
  | .matchE scrut arms => do
    let (ts, es) ← infer rules env scrut
    let (rt, eff) ← inferArms rules env ts arms none .pure
    let st ← zonk ts
    let pats := arms.map (·.1)
    if let some i := unreachableAt rules.tab st [] pats 0 then
      -- spec §5.5: "Unreachable top-level branches are a compile error"
      reject "unreachable" s!"branch {i + 1} is unreachable"
    -- spec §5.5: "A `match` must be exhaustive"
    unless covers rules.tab st pats do reject "non-exhaustive" "the branches do not cover the type"
    -- not a spec rule: the oracle's switch, off by default (docs/lean-model-v0.md §6)
    if let some (k, d) := rules.fullMatch rules.tab st pats then reject k d
    let rt ← match rt with
      | some t => pure t
      | none => fresh
    pure (rt, es.join eff)

/-- The arms of a `match` on a value of type `st`: the join of their types so far and their
joined effect. -/
def inferArms (rules : Rules) (env : Env) (st : Ty) :
    List (Pat × Expr) → Option Ty → Eff → M (Option Ty × Eff)
  | [], acc, eff => pure (acc, eff)
  | (p, e) :: arms, acc, eff => do
    let bs ← checkPat rules.tab p st
    -- spec §7 rule 6: pattern-bound variables are scoped to their branch
    let (t, ef) ← infer rules (bindPat env bs) e
    -- spec §7 rule 5: branches have a unified result type; spec §7 rule 8: joined as peers, the
    -- same treatment as `if`
    let acc' ← match acc with
      | none => pure t
      | some a => joinTy rules.tab.variance true a t
    inferArms rules env st arms (some acc') (eff.join ef)

/-- The non-lambda arguments against their slots, in order, joining their effects into `eff`. -/
def inferPlainArgs (rules : Rules) (env : Env) : List Expr → List Ty → Eff → M Eff
  | a :: as, s :: ss, eff => do
    if isLam a then inferPlainArgs rules env as ss eff else
    let (ta, ea) ← infer rules env a
    flow rules.tab.variance ta s
    inferPlainArgs rules env as ss (eff.join ea)
  | _, _, eff => pure eff

/-- The lambda arguments, in order, each inferred with its slot. -/
def inferLamArgs (rules : Rules) (env : Env) : List Expr → List Ty → Eff → M Eff
  | .lam x ann body :: as, s :: ss, eff => do
    let pt ← lamParam rules.tab (some s) ann
    let (tb, eb) ← infer rules ((x, .mono pt) :: env) body
    flow rules.tab.variance (mkArr [pt] tb eb) s
    inferLamArgs rules env as ss eff
  | _ :: as, _ :: ss, eff => inferLamArgs rules env as ss eff
  | _, _, eff => pure eff

/-- The element types of a tuple, left to right, and their joined effect. -/
def inferTuple (rules : Rules) (env : Env) : List Expr → M (List Ty × Eff)
  | [] => pure ([], .pure)
  | e :: es => do
    let (t, ef) ← infer rules env e
    let (ts, eff) ← inferTuple rules env es
    pure (t :: ts, ef.join eff)

/-- The steps of a `do` block: the environment for its final expression, and the effect of its
bare expressions. -/
def inferSteps (rules : Rules) (env : Env) : List Step → M (Env × Eff)
  | [] => pure (env, .pure)
  | .letS x rhs :: rest => do
    let (t, e) ← infer rules env rhs
    -- spec §5.2.1a: a `do` let binds like `let … in`; its right-hand side must be pure
    unless e == .pure do reject "let-rhs-io" "effectful right-hand side"
    let env' ← bindLocal rules env x t
    inferSteps rules env' rest
  | .exprS e :: rest => do
    let (_, ef) ← infer rules env e
    let (env', eff) ← inferSteps rules env rest
    pure (env', ef.join eff)
end

/-! ### Declarations -/

/-- The parameter names a list binds: `_` names nothing, so it is left out (spec §5.1). -/
def paramNames (ps : List (String × Option Ty)) : List String :=
  (ps.map (·.1)).filter (· != "_")

structure FnInfo where
  name : String
  params : List (String × Option Ty)
  sig : Option (Ty × Eff)
  body : Expr
  /-- The effect a call of the member performs when `sig` is omitted: spec §7 rule 8, a
  declaration with no return type has the row its body performs. `inferFnGroupFix` sets it; it is
  read only where `sig` is `none`. -/
  eo : Eff := .pure
  deriving Inhabited

def FnInfo.complete (f : FnInfo) : Bool :=
  f.sig.isSome && f.params.all (·.2.isSome)

def FnInfo.writtenVars (f : FnInfo) : List String :=
  let vs := (f.params.flatMap fun (_, t) => match t with | some t => namedIn t | none => []) ++
    (match f.sig with | some (t, _) => namedIn t | none => [])
  vs.eraseDups

/-- Put `!{IO}` on the innermost arrow of a WRITTEN function type (spec §7 rule 9: "An annotation
attaches to the innermost arrow, and parentheses do not move it"). `none` when that arrow already
carries an effect, or the type is no arrow: two annotations on one arrow are no form the spec
defines. Done on the written type, before `elabTy`, so a variable that is later an arrow stays
the result of the innermost arrow and is never merged into it. -/
def Ty.attachIO : Ty → Option Ty
  | .arr ps r e =>
    match r with
    | .arr .. => (Ty.attachIO r).map fun r' => .arr ps r' e
    | _ => if e == .pure then some (.arr ps r .io) else none
  | _ => none

/-- A signature's written result type and effect, as the member's own result and effect (spec §7
rule 9). The effect after an arrow result belongs to the innermost arrow of that result, so the
member itself is pure: `fn f(x: Int) -> Int -> Int !{IO}` has type `Int -> Int -> Int !{IO}`. -/
def Ty.retSig (t : Ty) (e : Eff) : Option (Ty × Eff) :=
  match t, e with
  | .arr .., .io => (t.attachIO).map fun t' => (t', .pure)
  | _, _ => some (t, e)

/-- The member's type under `f`: written variables map through `m`; omitted types are fresh. -/
def FnInfo.build (f : FnInfo) (tab : Table) (m : String → Ty) :
    M (List Ty × Ty × Eff × Ty) := do
  -- spec §5.1: "A parameter list names each parameter at most once", `_` excepted
  unless (paramNames f.params).Nodup do
    reject "dup-param" "a parameter is declared more than once"
  let mut ps := []
  for (_, t) in f.params do
    match t with
    | some t => ps := ps ++ [← elabTy tab m t]
    | none => ps := ps ++ [← fresh]
  let (r, e) ← match f.sig with
    | some (t, e) =>
      match t.retSig e with
      | some (t', e') => do pure (← elabTy tab m t', e')
      | none => reject "ill-formed" "two effects on one arrow"
    | none => do pure (← fresh, f.eo)
  pure (ps, r, e, mkArr ps r e)

/-- A body is checked against the declared return type and effect. -/
def checkBody (rules : Rules) (env : Env) (params : List (String × Ty)) (ret : Ty) (eff : Eff)
    (body : Expr) : M Unit := do
  let (tb, eb) ← infer rules (bindPat env params) body
  flow rules.tab.variance tb ret
  -- spec §7 rule 8, rule 11: a pure body may not call `!{IO}` functions
  unless eb.le eff do reject "io-in-pure" "performs IO but is declared pure"

/-- The scheme of a complete signature: written variables become `gen`. -/
def FnInfo.scheme (f : FnInfo) (tab : Table) : M (Nat × Ty) := do
  let vs := f.writtenVars
  let m := fun s => match vs.findIdx? (· == s) with | some i => Ty.gen i | none => Ty.unit
  let (_, _, _, t) ← f.build tab m
  pure (vs.length, t)

/-- A body's effect, with its type flowed into the declared result as `checkBody` does, and no
check against the declared effect. -/
def bodyEff (rules : Rules) (env : Env) (params : List (String × Ty)) (ret : Ty) (body : Expr) :
    M Eff := do
  let (tb, eb) ← infer rules (bindPat env params) body
  flow rules.tab.variance tb ret
  pure eb

def inferFnGroup (rules : Rules) (base : Env) (fns : List FnInfo) : M Env := do
  -- spec §7 rule 16: a group is typed monomorphically, then generalised at the boundary.
  -- Members with a complete signature are visible to peers already quantified (rule 16).
  let mut groupEnv : Env := []
  -- the scheme is `some` for a complete signature, computed once
  let mut built : List (FnInfo × List Ty × Ty × Eff × Ty × Option (Nat × Ty)) := []
  for f in fns do
    let vs := f.writtenVars
    let mut sks := []
    for v in vs do sks := sks ++ [(v, ← freshSkolem)]
    let m := fun s => (sks.lookup s).getD .unit
    let (ps, r, e, t) ← f.build rules.tab m
    let sch ← if f.complete then some <$> f.scheme rules.tab else pure none
    built := built ++ [(f, ps, r, e, t, sch)]
    match sch with
    | some (n, sc) => groupEnv := (f.name, .fnPoly f.params.length n sc) :: groupEnv
    | none => groupEnv := (f.name, .fnMono f.params.length t) :: groupEnv
  let env := groupEnv ++ base
  for (f, ps, r, e, _, _) in built do
    let params := (f.params.map (·.1)).zip ps
    checkBody rules env params r e f.body
  let mut out : Env := []
  for (f, _, _, _, t, sch) in built do
    match sch with
    | some (n, sc) => out := (f.name, .fnPoly f.params.length n sc) :: out
    | none =>
      let (n, t') ← generalize [] t
      out := (f.name, .fnPoly f.params.length n t') :: out
  return out ++ base

/-- The first two loops of `inferFnGroup`, reporting what each member's body performs instead of
checking it: the effect for a member with no return type, `pure` for a written one. -/
def probeGroup (rules : Rules) (base : Env) (fns : List FnInfo) : M (List Eff) := do
  let mut groupEnv : Env := []
  let mut built : List (FnInfo × List Ty × Ty × Eff × Ty × Option (Nat × Ty)) := []
  for f in fns do
    let vs := f.writtenVars
    let mut sks := []
    for v in vs do sks := sks ++ [(v, ← freshSkolem)]
    let m := fun s => (sks.lookup s).getD .unit
    let (ps, r, e, t) ← f.build rules.tab m
    let sch ← if f.complete then some <$> f.scheme rules.tab else pure none
    built := built ++ [(f, ps, r, e, t, sch)]
    match sch with
    | some (n, sc) => groupEnv := (f.name, .fnPoly f.params.length n sc) :: groupEnv
    | none => groupEnv := (f.name, .fnMono f.params.length t) :: groupEnv
  let env := groupEnv ++ base
  let mut needs : List Eff := []
  for (f, ps, r, _, _, _) in built do
    let params := (f.params.map (·.1)).zip ps
    let eb ← bodyEff rules env params r f.body
    needs := needs ++ [if f.sig.isNone then eb else Eff.pure]
  return needs

/-- `probeGroup` from the current state, which it leaves as it was. A rejection ends the probe
with nothing performed, and `inferFnGroup` then reports it; running out of fuel is passed on. -/
def probeAt (rules : Rules) (base : Env) (fns : List FnInfo) : M (List Eff) := do
  let s ← get
  let needs ← try probeGroup rules base fns catch
    | .reject .. => pure (fns.map fun _ => Eff.pure)
    | .fuel => throw .fuel
  set s
  pure needs

/-- `fns` with the effects `effs` assumed for omitted return types, in order. A short list leaves
the rest as they are. -/
def FnInfo.withEos : List FnInfo → List Eff → List FnInfo
  | [], _ => []
  | f :: fs, [] => f :: FnInfo.withEos fs []
  | f :: fs, e :: es => { f with eo := e } :: FnInfo.withEos fs es

/-- spec §7 rule 8: the effects of a group's members with no return type, the least fixpoint of
what their bodies perform on `pure ≤ io`. Each round assumes `effs`, probes the bodies and joins
what they perform into `effs`; a body only performs more when a callee does, so it ends within
one round per member. -/
def groupEffs (rules : Rules) (base : Env) (fns : List FnInfo) : Nat → List Eff → M (List Eff)
  | 0, effs => pure effs
  | k + 1, effs => do
    let needs ← probeAt rules base (FnInfo.withEos fns effs)
    let effs' := List.zipWith Eff.join effs needs
    if effs' == effs then pure effs else groupEffs rules base fns k effs'

/-- `inferFnGroup`, with each member's omitted return type given the effect its body performs. The
group is checked once against the effects found, so a wrong probe can only reject, never accept. -/
def inferFnGroupFix (rules : Rules) (base : Env) (fns : List FnInfo) : M Env := do
  let effs ← groupEffs rules base fns (fns.length + 1) (fns.map (·.eo))
  inferFnGroup rules base (FnInfo.withEos fns effs)

/-- A top-level `let`: pure initialiser, generalised when it is a syntactic value; any other
initialiser whose type keeps a free variable is an error (spec §5.2). -/
def inferLet (rules : Rules) (base : Env) (name : String) (ann : Option Ty) (init : Expr) :
    M Env := do
  let (t, e) ← infer rules base init
  -- spec §5.2: top-level `let` initialisers must be pure
  unless e == .pure do reject "let-io" "top-level `let` performs IO"
  if let some a := ann then
    -- spec §5.2: the annotation is unified with the initialiser; its variables are ordinary
    let mut sks : List (String × Ty) := []
    for v in (namedIn a).eraseDups do
      sks := sks ++ [(v, ← fresh)]
    let a' ← elabTy rules.tab (fun s => (sks.lookup s).getD .unit) a
    flow rules.tab.variance t a'
  let (n, t') ← generalize [] t
  -- spec §5.2: only a syntactic value generalises
  unless init.isValue || n == 0 do
    reject "value-restriction" "non-value `let` has a type with a free variable"
  return (name, .poly n t') :: base

inductive Node where
  | fnN (f : FnInfo)
  | letN (name : String) (ann : Option Ty) (init : Expr)
  deriving Inhabited

def Node.name : Node → String
  | .fnN f => f.name
  | .letN n _ _ => n

def Node.refs (names : List String) : Node → List String
  | .fnN f => (fv (f.params.map (·.1)) f.body).filter names.contains
  | .letN _ _ i => (fv [] i).filter names.contains

/-- Group order, dependencies first: repeatedly take the first group whose references are its own
members or already placed. The last argument bounds the recursion: a group goes in per step,
so `#groups + 1` never runs out with groups pending. A member with no `edges` entry is an
internal error, not a node without references: it would look ready too early. -/
def orderGroups (edges : Array (List Nat)) (pending order : List (List Nat)) :
    Nat → Except CErr (List (List Nat))
  | 0 => if pending.isEmpty then pure order else throw (.reject "internal" "no group order")
  | b + 1 =>
    if pending.isEmpty then pure order else
    if pending.any (·.any (· ≥ edges.size)) then
      throw (.reject "internal" "no edges for a node")
    else
    let ready := pending.filter fun g =>
      g.all fun i => (edges[i]?.getD []).all fun j => g.contains j || order.any (·.contains j)
    match ready with
    | [] => throw (.reject "internal" "no group order")
    | g :: _ => orderGroups edges (pending.filter (· != g)) (order ++ [g]) b

/-- What `checkPlan` hands to the type-checking run: the nodes, their reference edges, each `main`
with the number of nodes declared above it, and the group order. -/
structure Plan where
  nodes : Array Node
  edges : Array (List Nat)
  mains : List (Nat × Option (Ty × Eff) × Expr)
  order : List (List Nat)

/-- `reach[i][j]`; `false` when either index is out of range. -/
def reachAt (reach : Array (Array Bool)) (i j : Nat) : Bool :=
  (reach[i]?.bind (·[j]?)).getD false

/-- Set `reach[i][j]`; out of range, nothing changes. -/
def reachSet (reach : Array (Array Bool)) (i j : Nat) : Array (Array Bool) :=
  reach.set! i ((reach[i]?.getD #[]).set! j true)

/-- The part of the checker that spends no fuel: the duplicate rules, the reference graph and the
binding groups in dependency order. Declaration order is not significant, for a `let` as for a
`fn`. A read that selects a node or an edge list is checked, and an index out of range is an
`internal` rejection, never a default node. The `reach` matrix reads (`reachAt`,
`reachSet`) stay total: every index is a loop bound over `[0:n]` or an edge target that was
checked as a node index when the edge was made. -/
def checkPlan (p : Program) : Except CErr Plan := do
  let mut nodes : Array Node := #[]
  -- each `main` with the number of nodes declared above it
  let mut mains : List (Nat × Option (Ty × Eff) × Expr) := []
  for d in p.decls do
    match d with
    | .fn n ps sg b => nodes := nodes.push (.fnN { name := n, params := ps, sig := sg, body := b })
    | .letD n a i => nodes := nodes.push (.letN n a i)
    | .mainFn sg b => mains := mains ++ [(nodes.size, sg, b)]
    | .typeD .. => pure ()
  let names := nodes.toList.map Node.name
  -- spec §5.1: a name may be declared at most once at a module's top level
  for (n, i) in names.zipIdx do
    if names.zipIdx.any (fun (m, j) => m == n && j != i) then
      throw (.reject "duplicate" s!"{n} is defined more than once")
  -- a `main` declaration counts as a declaration of the name `main`
  if mains.length > 1 || (!mains.isEmpty && names.contains "main") then
    throw (.reject "duplicate" "main is defined more than once")
  let idx (n : String) : Option Nat := names.findIdx? (· == n)
  -- reference edges; a `let` is a node like a `fn`, so declaration order is not significant
  let mut edges : Array (List Nat) := #[]
  for nd in nodes.toList do
    let rs := nd.refs names
    let mut es := []
    for r in rs do
      let some j := idx r | throw (.reject "internal" s!"no node named {r}")
      let some _ := nodes[j]? | throw (.reject "internal" s!"no node {j}")
      es := es ++ [j]
    edges := edges.push es
  -- reachability, to find binding groups (minimal mutually dependent sets)
  let n := nodes.size
  let mut reach : Array (Array Bool) := Array.replicate n (Array.replicate n false)
  for i in [0:n] do
    let some es := edges[i]? | throw (.reject "internal" s!"no edges for node {i}")
    for j in es do
      reach := reachSet reach i j
  for k in [0:n] do
    for i in [0:n] do
      for j in [0:n] do
        if reachAt reach i k && reachAt reach k j then
          reach := reachSet reach i j
  let mut groups : List (List Nat) := []
  let mut seen : List Nat := []
  for i in [0:n] do
    unless seen.contains i do
      let g := (List.range n).filter fun j => j == i || (reachAt reach i j && reachAt reach j i)
      seen := seen ++ g
      groups := groups ++ [g]
  -- groups in dependency order: a group runs after every group it reaches
  let order ← orderGroups edges groups [] (n + 1)
  return { nodes, edges, mains, order }

/-- The part of the checker that runs the inference, group by group, then each `main`. -/
def runPlan (rules : Rules) (pl : Plan) : M Unit := do
  let mut env := preludeEnv
  for g in pl.order do
    let members := g.map fun i => pl.nodes[i]?.getD default
    let fnMembers := members.filterMap fun nd => match nd with | .fnN f => some f | _ => none
    match members with
    | [Node.letN nm a i] =>
      if (pl.edges[g.headD 0]?.getD []).contains (g.headD 0) then
        reject "unknown-var" s!"let {nm} refers to itself"
      env ← inferLet rules env nm a i
    | _ =>
      if fnMembers.length != members.length then
        reject "let-in-group" "a top-level `let` in a recursive group"
      env ← inferFnGroupFix rules env fnMembers
  for (_, sg, body) in pl.mains do
    -- spec §10.10 / §7 rule 10: `main` is `fn main() -> Unit !{IO}` (or `Int !{IO}`), written out
    -- (not elaborated: `Unit` and `Int` are the only types it may write, and neither is ill-kinded)
    match sg with
    | none => reject "main-sig" "main must declare its return type and effect"
    | some (r, e) =>
      unless r == .unit || r == .int do reject "main-sig" "main must return Unit or Int"
      unless e == .io do reject "main-sig" "main must declare the IO effect"
      checkBody rules env [] r e body

/-! ### Type declarations -/

/-- The `type` and `wrap` names `stdlib/prelude.sprout` exports. Core cannot use them, but they
are in scope in every Sprout program. -/
def preludeTypeNames : List String :=
  ["Maybe", "TemplatePart", "StringTemplate", "List", "Result", "DivByZero", "Vec", "Dict", "Set",
   "IntRange", "ListBuilder", "ControlFlow"]

/-- spec §5.6: the built-in primitive types, the runtime types and the prelude's types; a
one-constructor type may not name its constructor after one. Most are outside Core, but each is a
type in scope. -/
def builtinTypeNames : List String :=
  ["Int", "Double", "Bool", "String", "Char", "Unit", "Bytes", "Vector", "Ref", "Builder"] ++
    preludeTypeNames

mutual
/-- A constructor field's written type, its parameters read as `.gen i`. `tab` holds every type
the program declares, so references may go forward and be mutual. -/
def fieldTy (tab : Table) (params : List String) : Ty → Except CErr Ty
  | .named v =>
    -- `_` is not a type in any position (spec §5.6; compiler: "unknown type `_`")
    if v == "_" then throw (.reject "unbound-tyvar" "`_` is not a type")
    else
    match params.findIdx? (· == v) with
    | some i => pure (.gen i)
    -- spec §5.6: a type variable must be bound by the declaration's parameter list
    | none => throw (.reject "unbound-tyvar" s!"type variable {v} is not a parameter")
  | .adt n ts => do
    adtArity tab n ts
    return .adt n (← fieldTys tab params ts)
  | .tup ts => return .tup (← fieldTys tab params ts)
  | .arr ps r e => do
    -- spec §7 rule 9: no spelling puts an effect on an arrow whose written result is an arrow
    match r, e with
    | .arr .., .io => throw (.reject "ill-formed" "effect on an arrow whose result is an arrow")
    | _, _ => return mkArr (← fieldTys tab params ps) (← fieldTy tab params r) e
  | .mv _ | .skolem _ | .gen _ => throw (.reject "ill-formed" "not a written type")
  | t => pure t

def fieldTys (tab : Table) (params : List String) :
    List Ty → Except CErr (List Ty)
  | [] => pure []
  | t :: ts => return (← fieldTy tab params t) :: (← fieldTys tab params ts)
end

/-- The type declarations, in source order. -/
def Program.typeDecls (p : Program) : List (String × List String × List (String × List Ty)) :=
  p.decls.filterMap fun d => match d with
    | .typeD n ps cs => some (n, ps, cs)
    | _ => none

/-! ### Variance (spec §7 rule 8) -/

/-- The marks a parameter has: positive, negative. -/
structure Marks where
  pos : Bool := false
  neg : Bool := false
  deriving DecidableEq, Repr, Inhabited

def Marks.join (a b : Marks) : Marks := ⟨a.pos || b.pos, a.neg || b.neg⟩

/-- spec §7 rule 8: only positive is covariant, only negative contravariant, both invariant.
`withVariance` leaves no parameter unmarked; none reads as invariant too, which fails towards a
reject. -/
def Marks.variance : Marks → Variance
  | ⟨true, false⟩ => .co
  | ⟨false, true⟩ => .contra
  | ⟨true, true⟩ => .inv
  | ⟨false, false⟩ => .inv

mutual
/-- The marks `.gen i` gets in a field type at polarity `pos` (`true` is positive): an arrow's
parameter reverses, its result and a tuple element keep, and an argument of a declared type passes
on what that type's parameter has so far in `M`: a positive mark keeps, a negative one reverses,
both give both, and none (yet) gives none. -/
def genMarks (M : String → Nat → Marks) (i : Nat) (pos : Bool) : Ty → Marks
  | .gen j => if j == i then ⟨pos, !pos⟩ else {}
  | .tup ts => genMarksList M i pos ts
  | .arr ps r _ => (genMarksList M i (!pos) ps).join (genMarks M i pos r)
  | .adt n ts => genMarksArgs M i pos n 0 ts
  | _ => {}

def genMarksList (M : String → Nat → Marks) (i : Nat) (pos : Bool) : List Ty → Marks
  | [] => {}
  | t :: ts => (genMarks M i pos t).join (genMarksList M i pos ts)

def genMarksArgs (M : String → Nat → Marks) (i : Nat) (pos : Bool) (n : String) (j : Nat) :
    List Ty → Marks
  | [] => {}
  | t :: ts =>
    let here := (if (M n j).pos then genMarks M i pos t else {}).join
      (if (M n j).neg then genMarks M i (!pos) t else {})
    here.join (genMarksArgs M i pos n (j + 1) ts)
end

/-- Each declared type's parameters' marks, in declaration order. -/
abbrev MarkTab := List (String × List Marks)

/-- The marks of parameter `i` of `n`; none for a type the table does not hold. -/
def MarkTab.get (mt : MarkTab) (n : String) (i : Nat) : Marks :=
  ((mt.lookup n).bind (·[i]?)).getD {}

/-- The fields of the type `ti`, over all its constructors: what a pass reads. -/
def TypeInfo.fieldsOf (ctors : List CtorInfo) (ti : TypeInfo) : List Ty :=
  (ctors.filter (·.ty == ti.name)).flatMap (·.fields)

/-- One pass: every parameter keeps its marks and adds those its constructors' fields give, the
types they name read at the marks so far. A mark once set stays. -/
def MarkTab.step (types : List TypeInfo) (ctors : List CtorInfo) (mt : MarkTab) : MarkTab :=
  types.map fun ti => (ti.name, (List.range ti.nparams).map fun i =>
    (mt.get ti.name i).join (genMarksList mt.get i true (TypeInfo.fieldsOf ctors ti)))

/-- spec §7 rule 8: "repeat until no mark changes". A pass that changes something sets at least
one of the `2 × parameters` marks, so `2 × parameters + 1` passes reach the fixed point. -/
def MarkTab.fix (types : List TypeInfo) (ctors : List CtorInfo) : Nat → MarkTab → MarkTab
  | 0, mt => mt
  | k + 1, mt =>
    let mt' := MarkTab.step types ctors mt
    if mt' == mt then mt else MarkTab.fix types ctors k mt'

/-- Each declared type with its parameters' variances. spec §7 rule 8: "Start with no marks and
repeat until no mark changes; then mark every parameter still unmarked both ways, and repeat again
until no mark changes." After that no parameter is unmarked. -/
def withVariance (types : List TypeInfo) (ctors : List CtorInfo) : List TypeInfo :=
  let start : MarkTab := types.map fun ti => (ti.name, List.replicate ti.nparams {})
  let fuel := 2 * (types.map (·.nparams)).sum + 1
  let mt := MarkTab.fix types ctors fuel start
  let mt := mt.map fun (n, ms) => (n, ms.map fun m => if m == {} then ⟨true, true⟩ else m)
  let mt := MarkTab.fix types ctors fuel mt
  types.map fun ti =>
    { ti with vars := (List.range ti.nparams).map fun i => (mt.get ti.name i).variance }

/-- The declaration checks, and the table `infer` reads. -/
def checkTypes (p : Program) : Except CErr Table := do
  let decls := p.typeDecls
  let tinfo := decls.map fun (n, ps, cs) =>
    ({ name := n, nparams := ps.length, ctors := cs.map (·.1) } : TypeInfo)
  let tnames := tinfo.map (·.name)
  for (n, i) in tnames.zipIdx do
    -- spec §5.1: a name may be declared at most once at a module's top level
    if tnames.zipIdx.any (fun (m, j) => m == n && j != i) then
      throw (.reject "duplicate" s!"type {n} is declared more than once")
  let cnames := decls.flatMap fun (_, _, cs) => cs.map (·.1)
  let values := p.decls.filterMap fun d => match d with
    | .fn n .. | .letD n .. => some n
    | _ => none
  for (c, i) in cnames.zipIdx do
    -- spec §5.1: constructors share the one namespace with each other and with `fn` and `let`
    if cnames.zipIdx.any (fun (d, j) => d == c && j != i) || values.contains c then
      throw (.reject "dup-ctor" s!"{c} is defined more than once")
  for (n, ps, _) in decls do
    -- spec §5.6: "A type declaration's binders are distinct names", `_` excepted. Core has no
    -- `exists`, so the parameters are all a declaration binds here.
    unless (ps.filter (· != "_")).Nodup do
      throw (.reject "dup-param" s!"type {n} declares a parameter more than once")
  let mut ctors : List CtorInfo := []
  for (n, ps, cs) in decls do
    -- spec §5.6: the declaration lists its constructors after `=`
    if cs.isEmpty then throw (.reject "ill-formed" s!"type {n} has no constructor")
    if let [(c, _)] := cs then
      -- spec §5.6: "A one-constructor type may not name its constructor after another type in
      -- scope"
      if c != n && (tnames.contains c || builtinTypeNames.contains c) then
        throw (.reject "ctor-is-type" s!"{n}'s one constructor {c} is the name of a type")
    for (c, fs) in cs do
      -- spec §5.6: "A constructor carries at most **255 fields**"
      if fs.length > 255 then throw (.reject "ill-formed" s!"{c} has more than 255 fields")
      let fs ← fieldTys { types := tinfo } ps fs
      ctors := ctors ++ [{ name := c, ty := n, nparams := ps.length, fields := fs }]
  return { types := withVariance tinfo ctors, ctors := ctors }

/-- The table with every parameter covariant (`Rules.variance` off). -/
def Table.covariant (tab : Table) : Table :=
  { tab with types := tab.types.map fun ti => { ti with vars := List.replicate ti.nparams .co } }

/-- The checker. `accept` is `ok ()`; a rejection carries `<key>: <detail>`, and `fuel` means a
run was cut off at `fuel` (never a verdict). -/
def checkProgram (rules : Rules := {}) (p : Program) (fuel : Nat := defaultFuel) :
    Except CErr Unit := do
  let tab ← checkTypes p
  let tab := if rules.variance then tab else tab.covariant
  let pl ← checkPlan p
  match ((runPlan { rules with tab := tab } pl).run fuel).run {} with
  | .ok _ => pure ()
  | .error e => throw e

end SproutCore
