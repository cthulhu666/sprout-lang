import SproutCore.Check

/-!
# A declarative typing judgment for Sprout Core (docs/lean-model-v0.md §9 1b, 2c-1)

Written from the spec text, not from `Check.lean`. `Check.lean` is the algorithm; this file says
what a program must satisfy for the spec to call it well-typed, so that T2 (soundness: whatever
the checker accepts is derivable here) and the rejection proofs at the end mean something. Every
rule carries a `-- spec §…` tag, or `-- structural` when it only builds a list or a derivation's
empty case and no spec clause says more; `formal/spec-snapshot/` pins the text the tags cite.

Nothing here changes `Check.lean`. The judgment takes these definitions from it, and no others:
`mkArr`, the one arrow constructor; `Table`, `TypeInfo` and `CtorInfo`, the declared types, read
once before any expression (`Program.table` builds the judgment's own, from the declarations);
`CtorInfo.scheme`, the type of a constructor named in value position; `Pat.vars`, the names a
pattern binds; `Table.type?` and `Table.ctor?`, the lookups of a declared type and constructor;
`Table.variance`, the table's variances as a `VTab` for `Flows` and `Join`; `Ty.attachIO`, the
`!{IO}` an arrow signature's innermost arrow carries; `Program.typeDecls`, the declarations a
program makes; `paramNames`, a function's parameter names; and `covers` and `unreachableAt`, the
per-column rules of spec §5.5 for a `match`.
The last two are premises, not copies (a copy drifts), so the `match` rule is spec §5.5 by way of
stage 2b's lemmas (`covers_one_sound`, `unreachable_useless`, `full_covers`), not by independence:
what an accepted `match` leaves unmatched is `Covers.lean`'s, and what the rule says about the
branches' types and bindings is this file's, from the spec text. Everything else here is
independent of the checker. `JudgmentExamples.lean` runs the checker on every program it proves
about, to show the two agree.

## Design

* **Solved types.** A derivation never mentions a metavariable. `Ty.Solved` excludes `.mv`,
  `.named` and `.gen`; a written type variable is a rigid `.skolem` (rule 15); a scheme is
  `∀ n. t` with `.gen i`, `i < n`, and no skolem. Where the algorithm solves a variable, the
  judgment *chooses* a solved type, so an omitted annotation is "some type", not a unification
  variable. (Written type variables inside an annotation of a top-level `let` are chosen too:
  they are ordinary variables there, spec §5.2.)
* **One arrow form.** Arrows are n-ary with the effect on the innermost one, as in `Check.lean`.
  Every rule that forms an arrow uses `mkArr`, and every type a derivation may choose must satisfy
  `Ty.Solved`, which includes "no mergeable arrow" (a pure arrow with a non-empty parameter list
  whose result is an arrow with a non-empty parameter list is one longer arrow; an empty
  parameter list never merges, spec §7 rule 9). So a derivation contains no non-canonical arrow.
  I chose `mkArr` plus a predicate, not a `Canon` wrapper: `mkArr` is what the checker's `zonk`
  applies, and the predicate keeps guessed types honest.
* **Syntax-directed.** One rule per `Expr` constructor, so `cases` on a derivation is inversion.
  Effect subsumption appears in exactly two relations, the places spec §7 rule 8 puts it:
  `Flows` (a value flowing into a written slot; the direction reverses under a parameter) and
  `Join` (the two branches of an `if`, spec: "A peer join is covered too"). A function body's
  effect is compared with the declared one (rule 11) and nowhere else.
* **`Flows` reads an n-ary arrow as curried.** Spec §5.1: `fn add(x: Int, y: Int) -> Int` has type
  `Int -> Int -> Int`. So one rule compares the first curried level of two arrows (`Ty.uncons`),
  whatever their stored parameter counts. `() -> T` is not a curried level: it flows only into
  `() -> U` (spec §7 rule 9). Because levels, not stored arrows, are compared, the three arity
  cases of the checker's `flow` are one rule here.
* **Variance.** `Flows` takes `V`, the variance of each declared type's parameters (spec §7 rule
  8). `Program.variance` reads it from the type declarations' written fields, as the rule says;
  `argPairs` (`Syntax.lean`) turns it into the pairs a type's arguments compare. A type the
  program does not declare reads as invariant. Every other relation takes the program's `Table`
  and calls `Flows` at `Table.variance`; `Program.table_variance` says `Program.table` reads the
  same variances.
* **The table.** `Program.table` is the judgment's reading of the `type` declarations, in source
  order: each type's parameter count, constructors and variances, each constructor's fields read
  through `Ty.elab` with the `i`-th parameter as `.gen i`. A field `Ty.elab` refuses (`_` among
  them: it is not a type), or one that names a variable the parameter list does not bind, leaves
  its constructor with no fields in the table, and `Program.FieldsOk` says none does;
  `Program.Typed` requires it (spec §5.6). `TableBridge.lean` proves the checker's table is this
  one (`checkTypes_table`).
* **Kinds.** `Ty.elab` reads a declared type only when the table declares it and the written
  arguments are its parameter count (spec §5.6, §8.5.1; Core has no higher kinds), so every written
  type, in a signature, an annotation or a field, is judged. A program without `type` declarations
  has the empty table, and `Table.variance_empty` is its all-invariant `VTab`.
* **Constructors and patterns.** A constructor is typed at its scheme `ci.scheme`, instantiated at
  chosen solved types (`HasType.ctor`); a call is saturated by the declared fields (`ArityOk`).
  `PatOk` is directional like `Check.checkPat`: the scrutinee's type flows INTO the pattern's, and
  the types a pattern splits it into (tuple elements, constructor arguments) are chosen, solved
  ones. A name is bound at most once in a pattern, a condition of the branch (`ArmsTy`).
* **`match`.** `HasType.matchE` has the branches as a fold, `ArmsTy`, in the order of
  `Check.inferArms`: the first branch's type seeds the result and each later one is joined to it
  (spec §7 rule 8), so the rule needs no transitivity of `Flows` (`Flows.trans`,
  `FlowsTrans.lean`, is for the run-time typing). A branch's body sees its
  pattern's names as locals, in `Check.bindPat`'s order (`bindParams`).
* **`Join a b r`** holds when `r` is an upper bound of both branch types: both flow into `r`
  ("judged against a fresh result type that neither branch owns, so both are compared as values").
  `r` is chosen, not computed; the checker's `joinTy` computes the least one. Every use of `r` is
  a `Flows` out of it, so I expect a larger `r` never helps and the choice adds no accepts. That
  is not proved here. T2 needs only the other direction: `joinTy`'s result is such an `r`.
* **Contexts.** A binding is a `local` (a lambda parameter, a local `let`, a `do` `let`, a
  function parameter: monomorphic, no declared arity), a `val` (a top-level `let`: a scheme, no
  declared arity) or a `fn` (a top-level `fn`: a scheme and a declared arity). Spec §5.3:
  *applying a function-typed value is checked at run time*, so a call to a `local` or a `val`
  is typed as the rest of the arrow when it supplies fewer arguments (`Peel.rest`); a call to a
  named `fn` must supply exactly its declared arity (`ArityOk`).
* **Local `let` is monomorphic.** `letIn` and a `do` `let` bind a `local`, whose type is used
  as is (spec §5.6: "a local `let` is monomorphic"). The judgment models `localLetMono = true`
  only, the checker's default.
* **Program level is existential** (spec §7 rule 16). A program is typed if *some* partition of
  its top-level `fn` and `let` declarations into groups, and *some* order of the groups, types
  each group with its members monomorphic, then generalises them. That is weaker than rule 16's
  *minimal* groups: nothing here says a group is minimal. I expect no extra accepts (mutual
  references force a cycle into one group, since a name must be bound before it is used, and a
  larger group is only more monomorphic); that is not proved. A member with a complete signature
  is visible to its group already quantified (polymorphic recursion); the others are monomorphic
  inside the group. A top-level `let` is pure and is a group of its own. `main` is typed last,
  in the final context, against §10.10's signature.
* **Not modelled**, because they steer the search (spec §7 rules 3 and 4): the two passes over
  a call's arguments, and fixing an argument lambda's parameter from the callee's slot. The
  judgment lets a lambda's parameter be any solved type from which the lambda flows into its slot.
  I expect that adds no accepts (a larger parameter type only makes the body's uses harder); not
  proved. `Ty.elab` rejects an `!{IO}` arrow whose WRITTEN result is an arrow, as `Check.elabTy`
  does: no surface syntax spells it. The refusal is on the written form, so a type variable that a
  grounding later solves to an arrow is fine (`let f : a -> a !{IO} = \(h: Int -> Int) -> h`), and
  `mkArr ps r' .io` with an arrow `r'` stays one unmerged arrow (`mkArr` merges only a pure one).
* **A signature's `!{IO}` on a function-typed result** (`fn f(x: Int) -> Int -> Int !{IO}`) goes on
  the innermost arrow, and the call itself is pure (spec §7 rule 9): `RetTy.writtenInner`, as in
  `Check.FnInfo.build`. The annotation goes on the written type before it is read.
* **Outside the judgment**, as in the checker, and only removing accepts: the plan's rejects (a
  duplicate name, a second `main`, a `let` in a recursive group, a `let` using itself) and the
  declaration checks (a type declared twice, a type with no constructor, a constructor name shared
  with another name, more than 255 fields, a one-constructor type named like another type). A
  judgment without them accepts a superset; T2 only needs the checker's accepts inside it.
-/

namespace SproutCore

/-! ### Helpers over types -/

mutual
/-- The written type variables of an annotation, in reading order, with repeats. -/
def Ty.vars : Ty → List String
  | .named s => [s]
  | .tup ts => Ty.varsList ts
  | .arr ps r _ => Ty.varsList ps ++ r.vars
  | .adt _ ts => Ty.varsList ts
  | _ => []
def Ty.varsList : List Ty → List String
  | [] => []
  | t :: ts => t.vars ++ Ty.varsList ts
end

def Ty.isArr : Ty → Bool
  | .arr .. => true
  | _ => false

/-- A pure arrow with parameters whose result is an arrow with parameters: `mkArr` merges these. -/
def Ty.mergeable (ps : List Ty) (r : Ty) (e : Eff) : Bool :=
  e == .pure && !ps.isEmpty && (match r with | .arr (_ :: _) _ _ => true | _ => false)

mutual
/-- Solved and canonical, with `gen i` allowed for `i < n`: no `.mv`, no `.named`, no mergeable
arrow. -/
def Ty.ok (n : Nat) : Ty → Bool
  | .named _ => false
  | .mv _ => false
  | .gen i => decide (i < n)
  | .skolem _ => true
  | .int => true
  | .bool => true
  | .str => true
  | .unit => true
  | .tup ts => Ty.okList n ts
  | .arr ps r e => Ty.okList n ps && r.ok n && !Ty.mergeable ps r e
  | .adt _ ts => Ty.okList n ts
def Ty.okList (n : Nat) : List Ty → Bool
  | [] => true
  | t :: ts => t.ok n && Ty.okList n ts
end

/-- A solved type: what a derivation may mention outside a scheme. -/
def Ty.Solved (t : Ty) : Prop := t.ok 0 = true

mutual
def Ty.noSk : Ty → Bool
  | .skolem _ => false
  | .tup ts => Ty.noSkList ts
  | .arr ps r _ => Ty.noSkList ps && r.noSk
  | .adt _ ts => Ty.noSkList ts
  | _ => true
def Ty.noSkList : List Ty → Bool
  | [] => true
  | t :: ts => t.noSk && Ty.noSkList ts
end

mutual
/-- Read a written type with its variables mapped through `σ`. An arrow goes through `mkArr`; an
`!{IO}` arrow whose WRITTEN result is an arrow has no spelling and is not read (spec §7 rule 9,
as in `Check.elabTy`); the test is on the written `r`, not on `σ`'s reading of it. A declared type
is read only when `T` declares it and the written arguments are its parameter count (spec §5.6:
"Referencing an undeclared uppercase type name is a compile error"; spec §8.5.1: a kind is a
parameter count in Core, as in `Check.adtArity`). A type a programmer cannot write (`.mv`,
`.skolem`, `.gen`) is not read, nor is `_`: it is not a type in any position (spec §5.6; compiler:
"unknown type `_`"). -/
def Ty.elab (T : Table) (σ : String → Ty) : Ty → Option Ty
  | .named s => if s == "_" then none else some (σ s)
  | .int => some .int
  | .bool => some .bool
  | .str => some .str
  | .unit => some .unit
  | .mv _ => none
  | .skolem _ => none
  | .gen _ => none
  | .tup ts => (Ty.elabList T σ ts).map .tup
  | .arr ps r e =>
    match Ty.elabList T σ ps, r.elab T σ with
    | some ps', some r' => if r.isArr && e == .io then none else some (mkArr ps' r' e)
    | _, _ => none
  | .adt n ts =>
    match T.type? n with
    | some ti => if ts.length == ti.nparams then (Ty.elabList T σ ts).map (.adt n) else none
    | none => none
def Ty.elabList (T : Table) (σ : String → Ty) : List Ty → Option (List Ty)
  | [] => some []
  | t :: ts =>
    match t.elab T σ, Ty.elabList T σ ts with
    | some t', some ts' => some (t' :: ts')
    | _, _ => none
end

/-- Inversion for a declared type: it is read only when `T` declares it, at its parameter count,
and its arguments are read. -/
theorem Ty.elab_adt_inv {T : Table} {σ : String → Ty} {n : String} {ts : List Ty} {r : Ty}
    (h : (Ty.adt n ts).elab T σ = some r) :
    ∃ ti rs, T.type? n = some ti ∧ ts.length = ti.nparams ∧ Ty.elabList T σ ts = some rs ∧
      r = .adt n rs := by
  simp only [Ty.elab] at h
  split at h
  · rename_i ti hti
    split at h
    · rename_i hlen
      simp only [Option.map_eq_some_iff] at h
      obtain ⟨rs, hrs, rfl⟩ := h
      exact ⟨ti, rs, hti, by simpa using hlen, hrs, rfl⟩
    · cases h
  · cases h

mutual
/-- Instantiate `gen i` with `ts[i]`, re-forming every arrow through `mkArr`, so instantiating a
variable with an arrow merges exactly as the canonical form says. -/
def Ty.inst (ts : List Ty) : Ty → Ty
  | .gen i => ts.getD i (.gen i)
  | .tup us => .tup (Ty.instList ts us)
  | .arr ps r e => mkArr (Ty.instList ts ps) (r.inst ts) e
  | .adt n us => .adt n (Ty.instList ts us)
  | t => t
def Ty.instList (ts : List Ty) : List Ty → List Ty
  | [] => []
  | t :: us => t.inst ts :: Ty.instList ts us
end

/-- The first curried level of an arrow, `(parameter, effect of this level, rest)`. Only the last
level carries the arrow's effect (spec §7 rule 9: "an annotation attaches to the innermost
arrow"). `() -> T` has no curried level. -/
def Ty.uncons : Ty → Option (Ty × Eff × Ty)
  | .arr [] _ _ => none
  | .arr [p] r e => some (p, e, r)
  | .arr (p :: q :: ps) r e => some (p, .pure, .arr (q :: ps) r e)
  | _ => none

namespace Judgment

/-! ### Contexts -/

/-- `∀ n. t`: `t` mentions `.gen i`, `i < n`, and no skolem. -/
structure Scheme where
  n : Nat
  t : Ty

inductive Binding where
  /-- A lambda or function parameter, a local `let`: monomorphic, no declared arity. -/
  | local (t : Ty)
  /-- A top-level `let`: a scheme, no declared arity. -/
  | val (s : Scheme)
  /-- A top-level `fn`: a scheme and the number of parameters it was declared with. -/
  | fn (arity : Nat) (s : Scheme)

abbrev Ctx := List (String × Binding)

/-- The only prelude name stage 1 reaches: an extern `fn print_str(s: String) -> Unit !{IO}`
(docs/lean-model-v0.md §4), so a named `fn` of arity 1. -/
def Ctx.prelude : Ctx := [("print_str", .fn 1 ⟨0, .arr [.str] .unit .io⟩)]

/-- `s` instantiated at some solved types. -/
def Scheme.Inst (s : Scheme) (t : Ty) : Prop :=
  ∃ ts : List Ty, ts.length = s.n ∧ (∀ u ∈ ts, u.Solved) ∧ t = s.t.inst ts

def Binding.Inst : Binding → Ty → Prop
  | .local t, u => u = t
  | .val s, u => s.Inst u
  | .fn _ s, u => s.Inst u

/-- spec §7 rule 16: `s` generalises the solved type `t` over all of its skolems: `t` is `s` at
distinct skolems ("the declaration generalizes over whatever remains free in its own type"). The
context at a top-level group holds only closed schemes, so nothing stays free. -/
def Generalises (t : Ty) (s : Scheme) : Prop :=
  s.t.ok s.n = true ∧ s.t.noSk = true ∧
    ∃ ids : List Nat, ids.length = s.n ∧ ids.Nodup ∧ s.t.inst (ids.map Ty.skolem) = t

/-- Names bound at once, as locals: the later over the earlier, as `Check.bindPat` binds a
pattern's variables and `Check.checkBody` a function's parameters. -/
def bindParams (Γ : Ctx) (ps : List (String × Ty)) : Ctx :=
  ps.foldl (fun Γ (x, t) => (x, Binding.local t) :: Γ) Γ

/-! ### Effect-aware comparison of types (spec §7 rule 8) -/

mutual
/-- spec §7 rule 8: `Flows V a e`: a value of type `a` may stand in a slot of type `e`.
Directional: an `!{IO}` arrow is refused where a pure one is required, and the direction reverses
under a parameter and under a contravariant type argument. `V` gives each declared type's
parameters' variances (`Program.variance`). -/
inductive Flows (V : VTab) : Ty → Ty → Prop
  -- spec §7 rule 1: a base type flows only into itself (`int`, `bool`, `str`, `unit`)
  | int : Flows V .int .int
  | bool : Flows V .bool .bool
  | str : Flows V .str .str
  | unit : Flows V .unit .unit
  /-- A written type variable is rigid: it flows only into itself (spec §7 rule 15). -/
  | skolem (n : Nat) : Flows V (.skolem n) (.skolem n)
  /-- Tuples are structural with exact arity (spec §7 rule 12). -/
  | tup (as bs : List Ty) : FlowsAll V as bs → Flows V (.tup as) (.tup bs)
  /-- One curried level: the parameter reverses, the effect of the level is compared, the rest
  flows (spec §7 rule 8: "the direction reverses when descending into an arrow's parameter"). -/
  | arr (a e pa pe ra re : Ty) (ea ee : Eff) :
      a.uncons = some (pa, ea, ra) → e.uncons = some (pe, ee, re) →
      Flows V pe pa → ea.le ee = true → Flows V ra re → Flows V a e
  /-- `() -> T` and `Unit -> T` are distinct and neither flows into the other (spec §7 rule 9). -/
  | nullary (ra re : Ty) (ea ee : Eff) :
      Flows V ra re → ea.le ee = true → Flows V (.arr [] ra ea) (.arr [] re ee)
  /-- spec §7 rule 8: "A type ARGUMENT is judged by its parameter's variance": a covariant one
  flows as is, a contravariant one reversed, an invariant one both ways (`argPairs`). -/
  | adt (n : String) (as bs : List Ty) : as.length = bs.length →
      (∀ p ∈ argPairs V n as bs, Flows V p.1 p.2) → Flows V (.adt n as) (.adt n bs)

inductive FlowsAll (V : VTab) : List Ty → List Ty → Prop
  -- spec §7 rules 3, 12: pointwise, so the two lists have one length
  | nil : FlowsAll V [] []
  | cons (a b : Ty) (as bs : List Ty) :
      Flows V a b → FlowsAll V as bs → FlowsAll V (a :: as) (b :: bs)
end

/-- spec §7 rule 8: `Join V a b r`: `r` is a result type neither branch owns, and both branches
flow into it ("A peer join is covered too"; "joining an `!{IO}` slot with a pure one leaves the
slot at the pure callback both branches accept" is the contravariant half of `Flows`). Through
`Flows`, a type argument joins by its variance: an invariant one requires the two to agree. -/
inductive Join (V : VTab) : Ty → Ty → Ty → Prop
  | mk (a b r : Ty) : Flows V a r → Flows V b r → Join V a b r

/-! ### Calls (spec §5.3, §7 rule 9) -/

/-- spec §5.3: `Peel t n ss r e`: applying a value of type `t` to `n` arguments has slots `ss`,
result `r` and the call itself performs `e`. A saturating call performs the arrow's effect. Fewer
arguments than parameters, but at least one, is typed as the rest of the arrow with no effect,
because the count is checked at run time (spec §5.3). More arguments continue into the result. A
`() -> T` takes exactly zero (spec §7 rule 9: "calling a `() -> T` requires the empty argument
list"). Zero arguments to any other arrow is no call: spec §7 rule 9 makes `() -> T` the only type
taking zero arguments, so the run-time count check of §5.3 can never pass. The spec does not say
this is a compile error; the compiler rejects it ("requires arguments but was called with none")
and so do the checker and this rule (BACKLOG, "The spec does not say a zero-argument call of a
non-`()` arrow value is an error"). -/
inductive Peel : Ty → Nat → List Ty → Ty → Eff → Prop
  -- spec §5.3: a call saturates the arrow and performs its effect
  | exact (ps : List Ty) (r : Ty) (e : Eff) : Peel (.arr ps r e) ps.length ps r e
  -- spec §5.3: a value applied to fewer, but some, arguments is typed as the rest (checked at
  -- run time); spec §7 rule 9: no arrow but `() -> T` takes none
  | rest (ps : List Ty) (r : Ty) (e : Eff) (n : Nat) :
      0 < n → n < ps.length → Peel (.arr ps r e) n (ps.take n) (mkArr (ps.drop n) r e) .pure
  -- spec §5.3: more arguments continue into the result, whose effect joins in
  | over (ps : List Ty) (r : Ty) (e : Eff) (n : Nat) (s2 : List Ty) (r2 : Ty) (e2 : Eff) :
      ps ≠ [] → ps.length < n → Peel r (n - ps.length) s2 r2 e2 →
      Peel (.arr ps r e) n (ps ++ s2) r2 (e.join e2)

/-- spec §5.3: a named `fn` must be called with exactly its declared number of arguments
("Under-application of a known function … is a compile error"), and a declared constructor with
exactly its field count (`Check.ctorArity`); a value has no declared arity. -/
def ArityOk (T : Table) (Γ : Ctx) (f : Expr) (n : Nat) : Prop :=
  (∀ x k s, f = .var x → Γ.lookup x = some (.fn k s) → k = n) ∧
  -- spec §5.3: "under-applying one is the same compile error as under-applying a function"
  (∀ c ci, f = .ctor c → T.ctor? c = some ci → ci.fields.length = n)

/-- spec §5.3: the type of a lambda parameter. Unannotated: any solved type. Annotated: the
annotation, with no type variable in it ("A type variable in a lambda parameter annotation is
rejected in v0"). Spec §5.3 / §7 rule 4 also fix an argument lambda's parameter to the callee's
slot; the judgment does not (see the header). -/
def LamParam (T : Table) (ann : Option Ty) (pt : Ty) : Prop :=
  match ann with
  | none => pt.Solved
  | some a => a.vars = [] ∧ a.elab T (fun _ => .unit) = some pt

/-! ### Patterns (spec §5.5) -/

mutual
/-- spec §5.5: `PatOk T p t bs`: the pattern `p` matches a value of type `t` and binds `bs`, left
to right. Directional, as `Check.checkPat`: the scrutinee's type flows INTO the pattern's, so the
two are compared with `Flows` and an `!{IO}` function type is refused where the pattern wants a
pure one. The types a pattern splits `t` into (tuple elements, constructor type arguments) are
chosen, solved ones. That a name is bound at most once is a condition of the arm (`ArmsTy`). -/
inductive PatOk (T : Table) : Pat → Ty → List (String × Ty) → Prop
  -- spec §5.5: `_` "binds nothing and may repeat"
  | wild (t : Ty) : PatOk T .wild t []
  -- spec §7 rule 6: a pattern-bound variable has the scrutinee's type
  | var (x : String) (t : Ty) : PatOk T (.var x) t [(x, t)]
  -- spec §5.5: a literal pattern matches a value of its own type; `()` "matches only the `Unit`
  -- value"
  | int (n : Nat) (t : Ty) : Flows T.variance t .int → PatOk T (.int n) t []
  | bool (b : Bool) (t : Ty) : Flows T.variance t .bool → PatOk T (.bool b) t []
  | str (s : String) (t : Ty) : Flows T.variance t .str → PatOk T (.str s) t []
  | unit (t : Ty) : Flows T.variance t .unit → PatOk T .unit t []
  /-- spec §5.5: "Tuple patterns are positional and arity-sensitive". -/
  | tup (ps : List Pat) (t : Ty) (ms : List Ty) (bs : List (String × Ty)) :
      (∀ m ∈ ms, m.Solved) → Flows T.variance t (.tup ms) → PatsOk T ps ms bs →
      PatOk T (.tup ps) t bs
  /-- spec §7 rule 7: a constructor pattern matches values of its declared type, at some type
  arguments; spec §5.3: it is saturated by the declared fields. Its sub-patterns match the
  fields at those arguments. -/
  | ctor (c : String) (ps : List Pat) (t : Ty) (ci : CtorInfo) (ms : List Ty)
      (bs : List (String × Ty)) :
      T.ctor? c = some ci → ps.length = ci.fields.length → ms.length = ci.nparams →
      (∀ m ∈ ms, m.Solved) → Flows T.variance t (.adt ci.ty ms) →
      PatsOk T ps (ci.fields.map (·.inst ms)) bs → PatOk T (.ctor c ps) t bs

/-- Patterns against types, pairwise; the bindings concatenate left to right. -/
inductive PatsOk (T : Table) : List Pat → List Ty → List (String × Ty) → Prop
  -- structural: no patterns, no bindings
  | nil : PatsOk T [] [] []
  -- structural: bindings of the first pattern, then the rest's
  | cons (p : Pat) (ps : List Pat) (t : Ty) (ts : List Ty) (b bs : List (String × Ty)) :
      PatOk T p t b → PatsOk T ps ts bs → PatsOk T (p :: ps) (t :: ts) (b ++ bs)
end

/-! ### Expressions -/

mutual
/-- `HasType T Γ e t ε`: under `Γ`, with the table `T` (variances read through `T.variance`), `e`
has type `t` and evaluating it performs effect `ε`. -/
inductive HasType (T : Table) : Ctx → Expr → Ty → Eff → Prop
  /-- spec §7 rule 16: a generalised declaration "is usable at any type thereafter"; a local is
  used at its one type. Naming a function performs nothing. -/
  | var (Γ : Ctx) (x : String) (b : Binding) (t : Ty) :
      Γ.lookup x = some b → b.Inst t → HasType T Γ (.var x) t .pure
  -- spec §7 rule 1: each literal has one type
  | int (Γ : Ctx) (n : Nat) : HasType T Γ (.int n) .int .pure
  | bool (Γ : Ctx) (b : Bool) : HasType T Γ (.bool b) .bool .pure
  | str (Γ : Ctx) (s : String) : HasType T Γ (.str s) .str .pure
  | unit (Γ : Ctx) : HasType T Γ .unit .unit .pure
  /-- spec §7 rule 4 and §5.3: a lambda has an arrow from its parameter to its body; it is a
  value, so evaluating it is pure and its arrow carries the body's effect. -/
  | lam (Γ : Ctx) (x : String) (ann : Option Ty) (body : Expr) (pt tb : Ty) (eb : Eff) :
      LamParam T ann pt → HasType T ((x, .local pt) :: Γ) body tb eb →
      HasType T Γ (.lam x ann body) (mkArr [pt] tb eb) .pure
  /-- spec §5.3: a call saturates a known function; spec §7 rule 3: each argument flows into its
  slot (the checker's two passes only choose the order of the search). The call performs the
  callee's evaluation, the arrow's effect and the arguments' effects. -/
  | app (Γ : Ctx) (f : Expr) (args : List Expr) (tf : Ty) (ef : Eff) (ts ss : List Ty)
      (res : Ty) (ce εa : Eff) :
      HasType T Γ f tf ef → ArityOk T Γ f args.length → Peel tf args.length ss res ce →
      HasExprs T Γ args ts εa → FlowsAll T.variance ts ss →
      HasType T Γ (.app f args) res (ef.join (ce.join εa))
  /-- spec §5.2.1: the right-hand side of `let … in` is pure; spec §5.6: "a local `let` is
  monomorphic", so the body sees `x` at the one type `t`. -/
  | letIn (Γ : Ctx) (x : String) (rhs body : Expr) (t tb : Ty) (eb : Eff) :
      HasType T Γ rhs t .pure → HasType T ((x, .local t) :: Γ) body tb eb →
      HasType T Γ (.letIn x rhs body) tb eb
  /-- spec §7 rule 2: the condition is `Bool`; spec §5.4: the branches have a common type neither
  owns; spec §7 rule 8: that join compares effects. -/
  | ite (Γ : Ctx) (c a b : Expr) (ec ea eb : Eff) (ta tb r : Ty) :
      HasType T Γ c .bool ec → HasType T Γ a ta ea → HasType T Γ b tb eb →
      r.Solved → Join T.variance ta tb r → HasType T Γ (.ite c a b) r (ec.join (ea.join eb))
  /-- spec §7 rule 12: tuples are structural, exact arity. -/
  | tup (Γ : Ctx) (es : List Expr) (ts : List Ty) (ε : Eff) :
      HasExprs T Γ es ts ε → HasType T Γ (.tup es) (.tup ts) ε
  /-- spec §5.3b: the operand of `!` is `Bool`, and so is the result. -/
  | notE (Γ : Ctx) (e : Expr) (ε : Eff) : HasType T Γ e .bool ε → HasType T Γ (.notE e) .bool ε
  /-- spec §5.2.1a: the steps run in order, each `let` scopes over the rest. -/
  | doB (Γ Γ' : Ctx) (steps : List Step) (final : Expr) (t : Ty) (ε₁ ε₂ : Eff) :
      HasSteps T Γ steps Γ' ε₁ → HasType T Γ' final t ε₂ →
      HasType T Γ (.doB steps final) t (ε₁.join ε₂)
  /-- spec §7 rule 7: "ADT constructors produce values of their declared type", at some type
  arguments. Spec §5.3: a nullary constructor is a value of its type, any other one named bare is
  a pure function of its fields (`CtorInfo.scheme`). -/
  | ctor (Γ : Ctx) (c : String) (ci : CtorInfo) (ts : List Ty) :
      T.ctor? c = some ci → ts.length = ci.nparams → (∀ u ∈ ts, u.Solved) →
      HasType T Γ (.ctor c) (ci.scheme.inst ts) .pure
  /-- spec §5.5: a `match` must be exhaustive and have no unreachable top-level branch (the
  per-column rules of `covers` and `unreachableAt`, `Check.lean`); spec §7 rule 5: the branches
  have a unified result type; spec §7 rule 8: the effect is the scrutinee's and the branches'. -/
  | matchE (Γ : Ctx) (scrut : Expr) (arms : List (Pat × Expr)) (ts : Ty) (es : Eff) (r : Ty)
      (ea : Eff) :
      HasType T Γ scrut ts es → arms ≠ [] → covers T ts (arms.map (·.1)) = true →
      unreachableAt T ts [] (arms.map (·.1)) 0 = none → r.Solved →
      ArmsTy T Γ ts arms none .pure r ea →
      HasType T Γ (.matchE scrut arms) r (es.join ea)

/-- The branches of a `match` on a value of type `ts`, as the fold of `Check.inferArms`:
`ArmsTy T Γ ts arms acc eff r ε`: the branches `arms`, after the branches before them gave the
type `acc` (none before the first) and the effect `eff`, end at the result type `r` and the effect
`ε`. The first branch's type seeds `acc`; each later one is joined to it as a peer (spec §7 rule 8:
"A peer join is covered too"). Folding keeps the rule free of transitivity of `Flows`
(`Flows.trans`, `FlowsTrans.lean`, is for the run-time typing). -/
inductive ArmsTy (T : Table) : Ctx → Ty → List (Pat × Expr) → Option Ty → Eff → Ty → Eff → Prop
  -- structural: no branches left, the fold's result
  | nil (Γ : Ctx) (ts : Ty) (r : Ty) (ε : Eff) : ArmsTy T Γ ts [] (some r) ε r ε
  /-- The first branch: spec §7 rule 6: its variables are scoped to it, and bound at most once
  (spec §5.5, "A pattern binds each name at most once"). -/
  | first (Γ : Ctx) (ts : Ty) (p : Pat) (e : Expr) (arms : List (Pat × Expr)) (eff : Eff)
      (r : Ty) (ε : Eff) (bs : List (String × Ty)) (t : Ty) (ef : Eff) :
      PatOk T p ts bs → (Pat.vars p).Nodup → HasType T (bindParams Γ bs) e t ef →
      ArmsTy T Γ ts arms (some t) (eff.join ef) r ε →
      ArmsTy T Γ ts ((p, e) :: arms) none eff r ε
  /-- A later branch: as the first, and spec §7 rule 5: its type is joined to the type so far. -/
  | next (Γ : Ctx) (ts : Ty) (p : Pat) (e : Expr) (arms : List (Pat × Expr)) (a : Ty)
      (eff : Eff) (r : Ty) (ε : Eff) (bs : List (String × Ty)) (t a' : Ty) (ef : Eff) :
      PatOk T p ts bs → (Pat.vars p).Nodup → HasType T (bindParams Γ bs) e t ef →
      a'.Solved → Join T.variance a t a' →
      ArmsTy T Γ ts arms (some a') (eff.join ef) r ε →
      ArmsTy T Γ ts ((p, e) :: arms) (some a) eff r ε

/-- Each expression of a list has the type at its position; the effect is the join. -/
inductive HasExprs (T : Table) : Ctx → List Expr → List Ty → Eff → Prop
  -- structural: no expressions, no effect
  | nil (Γ : Ctx) : HasExprs T Γ [] [] .pure
  -- structural: one typing per expression; the effect is the join
  | cons (Γ : Ctx) (e : Expr) (es : List Expr) (t : Ty) (ts : List Ty) (ε₁ ε₂ : Eff) :
      HasType T Γ e t ε₁ → HasExprs T Γ es ts ε₂ →
      HasExprs T Γ (e :: es) (t :: ts) (ε₁.join ε₂)

/-- The non-final steps of a `do` block, the context after them and their effect. -/
inductive HasSteps (T : Table) : Ctx → List Step → Ctx → Eff → Prop
  -- structural: no steps, no effect
  | nil (Γ : Ctx) : HasSteps T Γ [] Γ .pure
  /-- spec §5.2.1a: a `do` `let` binds like `let … in`: pure right-hand side, monomorphic. -/
  | letS (Γ Γ' : Ctx) (x : String) (rhs : Expr) (rest : List Step) (t : Ty) (ε : Eff) :
      HasType T Γ rhs t .pure → HasSteps T ((x, .local t) :: Γ) rest Γ' ε →
      HasSteps T Γ (.letS x rhs :: rest) Γ' ε
  /-- spec §5.8: a non-final `do` statement's value is dropped; only a linear one is refused, and
  stage 1 has none. It need not be `Unit`: the discard form of §5.9 drops a whole `Maybe` or
  `Result` and continues, and §6 rule 11 takes the block's value from its last statement. Its
  effect is not dropped. The checker accepts any type here. -/
  | exprS (Γ Γ' : Ctx) (e : Expr) (rest : List Step) (t : Ty) (ε₁ ε₂ : Eff) :
      HasType T Γ e t ε₁ → HasSteps T Γ rest Γ' ε₂ →
      HasSteps T Γ (.exprS e :: rest) Γ' (ε₁.join ε₂)
end

/-! ### Declarations -/

/-- A top-level `fn`. -/
structure FnD where
  name : String
  params : List (String × Option Ty)
  sig : Option (Ty × Eff)
  body : Expr

def FnD.toDecl (f : FnD) : Decl := .fn f.name f.params f.sig f.body

/-- The written type variables of a signature, each once. -/
def FnD.vars (f : FnD) : List String :=
  ((f.params.flatMap fun (_, t) => match t with | some t => t.vars | none => []) ++
    (match f.sig with | some (t, _) => t.vars | none => [])).eraseDups

/-- spec §7 rule 16: every parameter and the return type are written ("a complete … signature").
-/
def FnD.complete (f : FnD) : Bool := f.sig.isSome && f.params.all (·.2.isSome)

/-- spec §7 rule 16: parameter types. A written one is read through `σ`; an omitted one is "one
type", here any solved type. -/
inductive ParamsTy (T : Table) (σ : String → Ty) : List (String × Option Ty) → List Ty → Prop
  | nil : ParamsTy T σ [] []
  | written (x : String) (a p : Ty) (prs : List (String × Option Ty)) (ps : List Ty) :
      a.elab T σ = some p → ParamsTy T σ prs ps → ParamsTy T σ ((x, some a) :: prs) (p :: ps)
  | omitted (x : String) (p : Ty) (prs : List (String × Option Ty)) (ps : List Ty) :
      p.Solved → ParamsTy T σ prs ps → ParamsTy T σ ((x, none) :: prs) (p :: ps)

/-- spec §5.1, §7 rule 9: the declared return type `r` and the effect `e` the function itself
performs when called with its declared parameters. Omitted: the return type is "one type" (rule
16) and the effect is any one the body stays within (rule 8: a declaration with no return type has
the row its body performs; the checker finds the least one, `inferFnGroupFix`). Written
`-> R !{IO}`: `!{IO}` is the function's own effect, unless `R` is a function type; then spec §7
rule 9 puts it on `R`'s innermost arrow (`-> A -> B !{IO}` is `A -> B !{IO}` returned by a pure
call), and the call itself is pure. The two rules split on the WRITTEN `R` (`a.isArr`), as
`Ty.elab` and `Check.elabTy` do, not on `σ`'s reading of it. The annotation goes on `R` BEFORE it
is read (`Ty.attachIO`, as `Check.FnInfo.build` does), so a type variable the innermost arrow
returns is that arrow's result and is never merged into it. -/
inductive RetTy (T : Table) (σ : String → Ty) : Option (Ty × Eff) → Ty → Eff → Prop
  | written (a r : Ty) (e : Eff) :
      a.elab T σ = some r → ¬ (a.isArr = true ∧ e = .io) → RetTy T σ (some (a, e)) r e
  | writtenInner (a a' r : Ty) :
      a.isArr = true → a.attachIO = some a' → a'.elab T σ = some r →
      RetTy T σ (some (a, .io)) r .pure
  | omitted (r : Ty) (e : Eff) : r.Solved → RetTy T σ none r e

/-- What is chosen for one member of a `fn` group. -/
structure FnWit where
  f : FnD
  /-- Written variable ↦ its skolem. -/
  σ : String → Ty
  /-- The member's type inside the group (monomorphic). -/
  τ : Ty
  /-- Its generalisation. -/
  s : Scheme

def FnWit.entryIn (w : FnWit) : String × Binding :=
  (w.f.name, .fn w.f.params.length (if w.f.complete then w.s else ⟨0, w.τ⟩))

def FnWit.entryOut (w : FnWit) : String × Binding := (w.f.name, .fn w.f.params.length w.s)

/-- A member's body, in the group's context `Δ`. spec §7 rule 15: the written variables are
skolems, so the body leaves them abstract; rule 11 and rule 8: the body's effect is at most the
declared one, and its type flows into the declared return type; rule 16: `τ` is the arrow the
parameters and the return type make; spec §5.1: the parameters are named at most once. -/
def MemberOk (T : Table) (Δ : Ctx) (w : FnWit) : Prop :=
  (paramNames w.f.params).Nodup ∧
  ∃ (ps : List Ty) (r : Ty) (e : Eff) (tb : Ty) (eb : Eff),
    ParamsTy T w.σ w.f.params ps ∧ RetTy T w.σ w.f.sig r e ∧ w.τ = mkArr ps r e ∧
    HasType T (bindParams Δ ((w.f.params.map (·.1)).zip ps)) w.f.body tb eb ∧
    Flows T.variance tb r ∧ eb.le e = true

/-- spec §5.2: the annotation of a top-level `let`. Free lowercase names are ordinary type
variables, so they are chosen; the initialiser's type must flow into the written type. The binding
keeps the initialiser's type (the compiler agrees: `let f : Int -> Int !{IO} = \x -> x` stays
pure). -/
def LetAnn (T : Table) (ann : Option Ty) (t : Ty) : Prop :=
  match ann with
  | none => True
  | some a =>
    ∃ (σ : String → Ty) (a' : Ty),
      (∀ s, (σ s).Solved) ∧ a.elab T σ = some a' ∧ Flows T.variance t a'

/-- One binding group. A top-level `let` is a group of its own. -/
inductive GroupTy (T : Table) : Ctx → List Decl → Ctx → Prop
  /-- spec §5.2: a top-level `let` initialiser is pure; spec §7 rule 16: the binding generalises.
  Spec §5.2 (the value restriction): it quantifies a variable only when the initialiser is a
  syntactic value, so any other initialiser has a type with no free variable (`s.n = 0`). -/
  | letG (Γ : Ctx) (name : String) (ann : Option Ty) (init : Expr) (t : Ty) (s : Scheme) :
      HasType T Γ init t .pure → LetAnn T ann t → Generalises t s →
      (init.isValue = true ∨ s.n = 0) →
      GroupTy T Γ [.letD name ann init] ((name, .val s) :: Γ)
  /-- spec §7 rule 16: a group is typed monomorphically (a complete signature is visible to its
  group already quantified), then each member is generalised. Spec §7 rule 15: distinct written
  variables, in one member or across members, are distinct skolems. -/
  | fnG (Γ : Ctx) (ws : List FnWit) :
      ws ≠ [] →
      (∀ w ∈ ws, ∀ v ∈ w.f.vars, ∃ n, w.σ v = .skolem n) →
      (ws.flatMap fun w => w.f.vars.map w.σ).Nodup →
      (∀ w ∈ ws, Generalises w.τ w.s) →
      (∀ w ∈ ws, MemberOk T (ws.map FnWit.entryIn ++ Γ) w) →
      GroupTy T Γ (ws.map fun w => w.f.toDecl) (ws.map FnWit.entryOut ++ Γ)

/-- spec §7 rule 16: some order of some groups covering the declarations. The order is free;
`GroupsAlong` fixes it. -/
inductive Groups (T : Table) : Ctx → List Decl → Ctx → Prop
  -- structural: no declarations left
  | nil (Γ : Ctx) : Groups T Γ [] Γ
  | step (Γ Γ₁ Γ₂ : Ctx) (ds g rest : List Decl) :
      ds.Perm (g ++ rest) → GroupTy T Γ g Γ₁ → Groups T Γ₁ rest Γ₂ → Groups T Γ ds Γ₂

/-- `Groups` with the order fixed: the given groups, in the given order. `Program.Typed` leaves the
order free; the run-time semantics runs the top-level `let`s in the checker's order, so `T1` needs
a derivation that follows it. The groups are in the checker's order; the members of a `fn` group
are in reverse of source order (see `Plan.declGroups`). -/
inductive GroupsAlong (T : Table) : Ctx → List (List Decl) → Ctx → Prop
  | nil (Γ : Ctx) : GroupsAlong T Γ [] Γ
  | cons (Γ Γ₁ Γ₂ : Ctx) (g : List Decl) (gs : List (List Decl)) :
      GroupTy T Γ g Γ₁ → GroupsAlong T Γ₁ gs Γ₂ → GroupsAlong T Γ (g :: gs) Γ₂

/-- Following the groups in order is one way to type their concatenation. -/
theorem GroupsAlong.groups {T : Table} {Γ Γ' : Ctx} {gs : List (List Decl)}
    (h : GroupsAlong T Γ gs Γ') : Groups T Γ gs.flatten Γ' := by
  induction h with
  | nil Γ => exact Groups.nil Γ
  | cons Γ Γ₁ Γ₂ g gs hg _ ih =>
    exact Groups.step Γ Γ₁ Γ₂ _ g gs.flatten (by simp) hg ih

/-- spec §10.10: `main` is `fn main() -> Unit !{IO}` or `-> Int !{IO}`, written out, never
effect-polymorphic; its body is typed against that. -/
def MainOk (T : Table) (Γ : Ctx) (sg : Option (Ty × Eff)) (body : Expr) : Prop :=
  ∃ r, sg = some (r, .io) ∧ (r = .unit ∨ r = .int) ∧
    ∃ (tb : Ty) (eb : Eff), HasType T Γ body tb eb ∧ Flows T.variance tb r

end Judgment

open Judgment

/-- The `fn` and `let` declarations, in source order. -/
def Program.nodes (p : Program) : List Decl :=
  p.decls.filter fun d => match d with | .mainFn .. => false | .typeD .. => false | _ => true

/-! ### Variance (spec §7 rule 8) -/

/-- A parameter's marks, `(positive, negative)`. -/
abbrev Judgment.Marks := Bool × Bool

/-- spec §7 rule 8: "A parameter marked only positive is covariant. One marked only negative is
contravariant. One marked both ways is invariant." `Program.variance` leaves no parameter
unmarked; none reads as invariant too. -/
def Judgment.Marks.variance : Judgment.Marks → Variance
  | (true, false) => .co
  | (false, true) => .contra
  | (true, true) => .inv
  | (false, false) => .inv

def Judgment.Marks.or (a b : Judgment.Marks) : Judgment.Marks := (a.1 || b.1, a.2 || b.2)

mutual
/-- spec §7 rule 8: the marks the parameter `v` gets in the written field type `t` at polarity
`pos` (`true` is positive): "the field itself is positive, an arrow's parameter reverses the mark,
an arrow's result and a tuple element keep it, and an argument of another type keeps it, reverses
it, gives both or gives none, as that type's parameter is marked only positive, only negative,
both ways or not at all". `M` holds the marks found so far. -/
def Ty.marks (M : String → Nat → Judgment.Marks) (v : String) (pos : Bool) :
    Ty → Judgment.Marks
  | .named w => if w == v then (pos, !pos) else (false, false)
  | .tup ts => Ty.marksList M v pos ts
  | .arr ps r _ => (Ty.marksList M v (!pos) ps).or (r.marks M v pos)
  | .adt n ts => Ty.marksArgs M v pos n 0 ts
  | _ => (false, false)
def Ty.marksList (M : String → Nat → Judgment.Marks) (v : String) (pos : Bool) :
    List Ty → Judgment.Marks
  | [] => (false, false)
  | t :: ts => (t.marks M v pos).or (Ty.marksList M v pos ts)
def Ty.marksArgs (M : String → Nat → Judgment.Marks) (v : String) (pos : Bool) (n : String)
    (i : Nat) : List Ty → Judgment.Marks
  | [] => (false, false)
  | t :: ts =>
    let m := (if (M n i).1 then t.marks M v pos else (false, false)).or
      (if (M n i).2 then t.marks M v (!pos) else (false, false))
    m.or (Ty.marksArgs M v pos n (i + 1) ts)
end

/-- The marks of parameter `i` of `n` in a table; none for a type it does not hold. -/
def Judgment.marksAt (M : List (String × List Judgment.Marks)) (n : String) (i : Nat) :
    Judgment.Marks :=
  ((M.lookup n).bind (·[i]?)).getD (false, false)

/-- The marks of every declared type's parameters after `k` passes from `M0`. A pass reads the
types the fields name (the type itself too) at the marks so far, and a mark once set stays. -/
def Program.marksFrom (p : Program) (M0 : List (String × List Judgment.Marks)) :
    Nat → List (String × List Judgment.Marks)
  | 0 => M0
  | k + 1 =>
    let M := p.marksFrom M0 k
    p.typeDecls.map fun (n, ps, cs) => (n, ps.zipIdx.map fun (v, i) =>
      (cs.flatMap (·.2)).foldl (fun m t => m.or (t.marks (Judgment.marksAt M) v true))
        (Judgment.marksAt M n i))

/-- spec §7 rule 8: the variance of each declared type's parameters. "Start with no marks and
repeat until no mark changes; then mark every parameter still unmarked both ways, and repeat again
until no mark changes." Each pass that changes a mark sets one of the `2 × parameters` marks, so
that many passes reach each fixed point. A type the program does not declare reads as invariant,
which fails towards a reject. -/
def Program.variance (p : Program) : VTab :=
  let k := 2 * (p.typeDecls.map (·.2.1.length)).sum
  let M := p.marksFrom (p.typeDecls.map fun (n, ps, _) => (n, ps.map fun _ => (false, false))) k
  let M := p.marksFrom
    (M.map fun (n, ms) => (n, ms.map fun m => if m == (false, false) then (true, true) else m)) k
  fun n i => match (M.lookup n).bind (·[i]?) with
    | some m => m.variance
    | none => .inv

/-- spec §7 rule 8, as `VTab.inv`: a table that declares no type reads every type as invariant. -/
theorem Table.variance_empty : ({} : Table).variance = VTab.inv := by
  funext n i
  simp [Table.variance, Table.type?, VTab.inv]

/-! ### The program's table (spec §5.6) -/

/-- The declared types with their parameter counts and constructor names and no variances: the
kinds, which is all `Ty.elab` reads (`checkTypes` reads the fields at the same table, so a field
may name a type declared after it). -/
def Program.kinds (p : Program) : Table :=
  { types := p.typeDecls.map fun (n, ps, cs) =>
      ({ name := n, nparams := ps.length, ctors := cs.map (·.1) } : TypeInfo) }

/-- spec §5.6: the field types of a constructor of the type with parameters `ps`, as the declaration
writes them, read at the kinds `p.kinds` with the `i`-th parameter as `.gen i`. A type variable the
parameter list does not bind is no field ("A lowercase type variable the parameter list does not
bind … is a compile error"), nor is a type `Ty.elab` refuses (`_` is not a type). -/
def Program.ctorFields (p : Program) (ps : List String) (fs : List Ty) : Option (List Ty) :=
  if (Ty.varsList fs).all (ps.contains ·) then
    Ty.elabList p.kinds (fun v => .gen (ps.idxOf v)) fs
  else none

/-- The judgment's own reading of the type declarations, in source order: each type with its
parameter count, its constructors and its parameters' variances (`Program.variance`), each
constructor with its fields (`Program.ctorFields`). A field that is not read leaves the constructor
with no fields here; `Program.FieldsOk` is what says none is left out, and `Program.Typed` asks
for it. The checker builds the same table in the same order (`checkTypes`). -/
def Program.table (p : Program) : Table :=
  { types := p.typeDecls.map fun (n, ps, cs) =>
      { name := n, nparams := ps.length, ctors := cs.map (·.1),
        vars := (List.range ps.length).map (p.variance n) },
    ctors := p.typeDecls.flatMap fun (n, ps, cs) => cs.map fun (c, fs) =>
      { name := c, ty := n, nparams := ps.length, fields := (p.ctorFields ps fs).getD [] } }

/-- spec §5.6: every constructor's fields are read (`Program.ctorFields`). -/
def Program.FieldsOk (p : Program) : Prop :=
  ∀ n ps cs, (n, ps, cs) ∈ p.typeDecls → ∀ c fs, (c, fs) ∈ cs → (p.ctorFields ps fs).isSome

/-- The check `Program.FieldsOk` states, as a function: every constructor's fields are read. -/
def Program.fieldsOkB (p : Program) : Bool :=
  p.typeDecls.all fun (_, ps, cs) => cs.all fun (_, fs) => (p.ctorFields ps fs).isSome

/-- The program is well-typed: its declarations are read, and some grouping of its `fn`s and
`let`s and each `main` type against the table they make. -/
def Program.Typed (p : Program) : Prop :=
  p.FieldsOk ∧ ∃ Γ, Groups p.table Ctx.prelude p.nodes Γ ∧
    ∀ sg body, Decl.mainFn sg body ∈ p.decls → MainOk p.table Γ sg body

end SproutCore
