import SproutCore.Eval
import SproutCore.MatchSound
import SproutCore.SkolemSubst

/-!
# Run-time typing (docs/lean-model-v0.md §9 2d-4b)

`HasTypeR` types the terms a run produces, which the source judgment `HasType` cannot: reduction
puts a named `fn` or a constructor in a callee position and a value where a wider type is wanted.
It copies `HasType` rule for rule (`HasType.toR`) except for three differences:

* `app` has no `ArityOk`: how many arguments a function value takes is a run-time outcome
  (`stuckArity`), not a type error, once a `fn` or a constructor is reached through a value.
* `matchE` has no `covers` and no `unreachableAt`: a match may be stuck at run time (T1 allows it;
  2d-6 closes it under the full check). It keeps a non-empty arm list, a solved result type and
  the fold of `ArmsTyR` with `PatOk` and `Nodup`.
* One more rule, `sub`: a value may be used at a wider type (`Flows`) and with a larger effect.
  Reduction needs it: a value typed at its own type is substituted where a wider one was assumed.

Contexts are the same `Ctx`. A top-level name is keyed `"@g"` after `Expr.resolve`; no new
context type.

Then:

* `Binding.Le` and `LookupLe` compare contexts; `HasTypeR.weaken` follows.
* `RenLk` is the invariant of a substitution that renames variables; `HasTypeR.rename` is the
  typing under it, and `HasTypeR.resolve` is the bridge from a checked source term to the
  run-time term `Expr.resolve` makes (`RenOk`).
* Regularity: a derivation assigns only solved types (`HasTypeR.solved`).
-/

namespace SproutCore

/-! ### Helpers over types -/

mutual
/-- An instance of a scheme body at solved types is solved. -/
theorem Ty.inst_ok {n : Nat} {ts : List Ty} (hl : ts.length = n)
    (hts : ∀ u ∈ ts, u.ok 0 = true) : ∀ t : Ty, t.ok n = true → (t.inst ts).ok 0 = true
  | .named _, h => by simp [Ty.ok] at h
  | .mv _, h => by simp [Ty.ok] at h
  | .gen i, h => by
    simp only [Ty.ok, decide_eq_true_eq] at h
    have hi : i < ts.length := by omega
    simp only [Ty.inst, List.getD_eq_getElem?_getD, List.getElem?_eq_getElem hi,
      Option.getD_some]
    exact hts _ (List.getElem_mem hi)
  | .skolem _, _ => rfl
  | .int, _ => rfl
  | .bool, _ => rfl
  | .str, _ => rfl
  | .unit, _ => rfl
  | .tup us, h => by
    simp only [Ty.ok] at h
    simp only [Ty.inst, Ty.ok]
    exact Ty.instList_ok hl hts us h
  | .arr ps r e, h => by
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true'] at h
    simp only [Ty.inst]
    exact Ty.ok_mkArr (Ty.instList_ok hl hts ps h.1.1) (Ty.inst_ok hl hts r h.1.2)
  | .adt _ us, h => by
    simp only [Ty.ok] at h
    simp only [Ty.inst, Ty.ok]
    exact Ty.instList_ok hl hts us h

theorem Ty.instList_ok {n : Nat} {ts : List Ty} (hl : ts.length = n)
    (hts : ∀ u ∈ ts, u.ok 0 = true) :
    ∀ us : List Ty, Ty.okList n us = true → Ty.okList 0 (Ty.instList ts us) = true
  | [], _ => rfl
  | u :: us, h => by
    simp only [Ty.okList, Bool.and_eq_true] at h
    simp only [Ty.instList, Ty.okList, Bool.and_eq_true]
    exact ⟨Ty.inst_ok hl hts u h.1, Ty.instList_ok hl hts us h.2⟩
end

/-- An instance of a scheme at solved types is solved. -/
theorem Ty.inst_solved {n : Nat} {t : Ty} {ts : List Ty} (ht : t.ok n = true)
    (hl : ts.length = n) (hts : ∀ u ∈ ts, u.Solved) : (t.inst ts).Solved :=
  Ty.inst_ok hl hts t ht

mutual
/-- A range-checked, named-free, canonical type is `ok`. -/
theorem Ty.ok_of_parts {g : Nat} : ∀ t : Ty, Ty.WF 0 g t → Ty.NF t → Ty.Canon t → t.ok g = true
  | .named _, _, hn, _ => absurd hn Ty.not_NF_named
  | .mv n, hw, _, _ => absurd (Ty.WF_mv.mp hw) (by omega)
  | .gen i, hw, _, _ => by simpa [Ty.ok] using Ty.WF_gen.mp hw
  | .skolem _, _, _, _ => rfl
  | .int, _, _, _ => rfl
  | .bool, _, _, _ => rfl
  | .str, _, _, _ => rfl
  | .unit, _, _, _ => rfl
  | .tup ts, hw, hn, hc => by
    simp only [Ty.ok]
    exact Ty.okList_of_parts ts (Ty.WF_tup.mp hw) (Ty.NF_tup.mp hn) hc
  | .arr ps r e, hw, hn, hc => by
    obtain ⟨hw1, hw2⟩ := Ty.WF_arr.mp hw
    obtain ⟨hn1, hn2⟩ := Ty.NF_arr.mp hn
    simp only [Ty.Canon] at hc
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true']
    exact ⟨⟨Ty.okList_of_parts ps hw1 hn1 hc.1, Ty.ok_of_parts r hw2 hn2 hc.2.1⟩, hc.2.2⟩
  | .adt _ ts, hw, hn, hc => by
    simp only [Ty.ok]
    exact Ty.okList_of_parts ts (Ty.WF_adt.mp hw) (Ty.NF_adt.mp hn) hc

theorem Ty.okList_of_parts {g : Nat} : ∀ ts : List Ty, (∀ t ∈ ts, Ty.WF 0 g t) →
    (∀ t ∈ ts, Ty.NF t) → Ty.CanonList ts → Ty.okList g ts = true
  | [], _, _, _ => rfl
  | t :: ts, hw, hn, hc => by
    simp only [Ty.okList, Bool.and_eq_true]
    exact ⟨Ty.ok_of_parts t (hw t (List.mem_cons_self ..)) (hn t (List.mem_cons_self ..)) hc.1,
      Ty.okList_of_parts ts (fun u hu => hw u (List.mem_cons_of_mem _ hu))
        (fun u hu => hn u (List.mem_cons_of_mem _ hu)) hc.2⟩
end

/-- A type the table holds is `ok` at its parameter count. -/
theorem Ty.Field.ok {g : Nat} {t : Ty} (h : Ty.Field g t) : t.ok g = true :=
  Ty.ok_of_parts t h.wf h.nf h.canon

/-! ### Substitution -/

/-- `dropNames` on a lookup: a dropped name is not found, the others as before. -/
theorem lookup_dropNames (σ : List (String × Expr)) (xs : List String) (y : String) :
    (dropNames σ xs).lookup y = if y ∈ xs then none else σ.lookup y := by
  induction σ with
  | nil => simp [dropNames, List.lookup]
  | cons p σ ih =>
    by_cases hp : p.1 ∈ xs
    · have h1 : dropNames (p :: σ) xs = dropNames σ xs := by simp [dropNames, hp]
      rw [h1, ih]
      by_cases hy : y = p.1
      · subst hy; simp [hp]
      · have : (y == p.1) = false := by simpa using hy
        simp [List.lookup, this]
    · have h1 : dropNames (p :: σ) xs = p :: dropNames σ xs := by simp [dropNames, hp]
      rw [h1]
      by_cases hy : y = p.1
      · subst hy; simp [hp, List.lookup]
      · have : (y == p.1) = false := by simpa using hy
        simp only [List.lookup, this]
        exact ih

/-- The lookup in a renaming of every name of a list. -/
theorem lookup_map_self {α : Type} (f : String → α) (gs : List String) (x : String) :
    (gs.map fun g => (g, f g)).lookup x = if x ∈ gs then some (f x) else none := by
  induction gs with
  | nil => simp
  | cons g gs ih =>
    by_cases hx : x = g
    · subst hx; simp
    · have : (x == g) = false := by simpa using hx
      simp [List.lookup, this, ih, hx]

mutual
theorem Expr.substList_length (σ : List (String × Expr)) :
    ∀ es : List Expr, (Expr.substList σ es).length = es.length
  | [] => rfl
  | e :: es => by simp [Expr.substList, Expr.substList_length σ es]
end

theorem Expr.substArms_length (σ : List (String × Expr)) :
    ∀ arms : List (Pat × Expr), (Expr.substArms σ arms).length = arms.length
  | [] => rfl
  | (p, e) :: arms => by simp [Expr.substArms, Expr.substArms_length σ arms]

/-- What `stepBound` adds to its accumulator. -/
theorem mem_stepBound (y : String) :
    ∀ (steps : List Step) (b : List String),
      y ∈ stepBound b steps ↔ y ∈ b ∨ y ∈ stepBound [] steps
  | [], b => by simp [stepBound]
  | .letS x _ :: rest, b => by
    simp only [stepBound]
    rw [mem_stepBound y rest (x :: b), mem_stepBound y rest [x]]
    simp only [List.mem_cons, List.not_mem_nil, or_false]
    grind
  | .exprS _ :: rest, b => by
    simp only [stepBound]
    exact mem_stepBound y rest b

end SproutCore

namespace SproutCore.Judgment

/-! ### The judgment -/

mutual
/-- `HasTypeR T Γ e t ε`: `HasType` for run-time terms (see the module header). -/
inductive HasTypeR (T : Table) : Ctx → Expr → Ty → Eff → Prop
  /-- spec §7 rule 16: a generalised declaration "is usable at any type thereafter"; a local is
  used at its one type. Naming a function performs nothing. -/
  | var (Γ : Ctx) (x : String) (b : Binding) (t : Ty) :
      Γ.lookup x = some b → b.Inst t → HasTypeR T Γ (.var x) t .pure
  -- spec §7 rule 1: each literal has one type
  | int (Γ : Ctx) (n : Nat) : HasTypeR T Γ (.int n) .int .pure
  | bool (Γ : Ctx) (b : Bool) : HasTypeR T Γ (.bool b) .bool .pure
  | str (Γ : Ctx) (s : String) : HasTypeR T Γ (.str s) .str .pure
  | unit (Γ : Ctx) : HasTypeR T Γ .unit .unit .pure
  /-- spec §7 rule 4 and §5.3: a lambda has an arrow from its parameter to its body. -/
  | lam (Γ : Ctx) (x : String) (ann : Option Ty) (body : Expr) (pt tb : Ty) (eb : Eff) :
      LamParam T ann pt → HasTypeR T ((x, .local pt) :: Γ) body tb eb →
      HasTypeR T Γ (.lam x ann body) (mkArr [pt] tb eb) .pure
  /-- spec §5.3: a call; spec §7 rule 3: each argument flows into its slot. No `ArityOk`: the
  count is checked at run time. -/
  | app (Γ : Ctx) (f : Expr) (args : List Expr) (tf : Ty) (ef : Eff) (ts ss : List Ty)
      (res : Ty) (ce εa : Eff) :
      HasTypeR T Γ f tf ef → Peel tf args.length ss res ce →
      HasExprsR T Γ args ts εa → FlowsAll T.variance ts ss →
      HasTypeR T Γ (.app f args) res (ef.join (ce.join εa))
  /-- spec §5.2.1: the right-hand side of `let … in` is pure; spec §5.6: a local `let` is
  monomorphic. -/
  | letIn (Γ : Ctx) (x : String) (rhs body : Expr) (t tb : Ty) (eb : Eff) :
      HasTypeR T Γ rhs t .pure → HasTypeR T ((x, .local t) :: Γ) body tb eb →
      HasTypeR T Γ (.letIn x rhs body) tb eb
  /-- spec §7 rule 2: the condition is `Bool`; spec §5.4: the branches have a common type;
  spec §7 rule 8: that join compares effects. -/
  | ite (Γ : Ctx) (c a b : Expr) (ec ea eb : Eff) (ta tb r : Ty) :
      HasTypeR T Γ c .bool ec → HasTypeR T Γ a ta ea → HasTypeR T Γ b tb eb →
      r.Solved → Join T.variance ta tb r → HasTypeR T Γ (.ite c a b) r (ec.join (ea.join eb))
  /-- spec §7 rule 12: tuples are structural, exact arity. -/
  | tup (Γ : Ctx) (es : List Expr) (ts : List Ty) (ε : Eff) :
      HasExprsR T Γ es ts ε → HasTypeR T Γ (.tup es) (.tup ts) ε
  /-- spec §5.3b: the operand of `!` is `Bool`, and so is the result. -/
  | notE (Γ : Ctx) (e : Expr) (ε : Eff) : HasTypeR T Γ e .bool ε → HasTypeR T Γ (.notE e) .bool ε
  /-- spec §5.2.1a: the steps run in order, each `let` scopes over the rest. -/
  | doB (Γ Γ' : Ctx) (steps : List Step) (final : Expr) (t : Ty) (ε₁ ε₂ : Eff) :
      HasStepsR T Γ steps Γ' ε₁ → HasTypeR T Γ' final t ε₂ →
      HasTypeR T Γ (.doB steps final) t (ε₁.join ε₂)
  /-- spec §7 rule 7: "ADT constructors produce values of their declared type", at some type
  arguments; spec §5.3: a nullary constructor is a value, any other one named bare is a pure
  function of its fields. -/
  | ctor (Γ : Ctx) (c : String) (ci : CtorInfo) (ts : List Ty) :
      T.ctor? c = some ci → ts.length = ci.nparams → (∀ u ∈ ts, u.Solved) →
      HasTypeR T Γ (.ctor c) (ci.scheme.inst ts) .pure
  /-- spec §5.5: no `covers` and no `unreachableAt` (a match may be stuck at run time); spec §7
  rule 5: the branches have a unified result type; spec §7 rule 8: the effect is the scrutinee's
  and the branches'. -/
  | matchE (Γ : Ctx) (scrut : Expr) (arms : List (Pat × Expr)) (ts : Ty) (es : Eff) (r : Ty)
      (ea : Eff) :
      HasTypeR T Γ scrut ts es → arms ≠ [] → r.Solved →
      ArmsTyR T Γ ts arms none .pure r ea →
      HasTypeR T Γ (.matchE scrut arms) r (es.join ea)
  /-- spec §7 rule 8: a value flows into a wider slot, and an effect may be weakened. -/
  | sub (Γ : Ctx) (e : Expr) (t t' : Ty) (ε ε' : Eff) :
      HasTypeR T Γ e t ε → Flows T.variance t t' → t'.Solved → ε.le ε' = true →
      HasTypeR T Γ e t' ε'

/-- `ArmsTy` for run-time terms. -/
inductive ArmsTyR (T : Table) :
    Ctx → Ty → List (Pat × Expr) → Option Ty → Eff → Ty → Eff → Prop
  -- structural: no branches left, the fold's result
  | nil (Γ : Ctx) (ts : Ty) (r : Ty) (ε : Eff) : ArmsTyR T Γ ts [] (some r) ε r ε
  /-- The first branch: spec §7 rule 6: its variables are scoped to it, and bound at most once
  (spec §5.5, "A pattern binds each name at most once"). -/
  | first (Γ : Ctx) (ts : Ty) (p : Pat) (e : Expr) (arms : List (Pat × Expr)) (eff : Eff)
      (r : Ty) (ε : Eff) (bs : List (String × Ty)) (t : Ty) (ef : Eff) :
      PatOk T p ts bs → (Pat.vars p).Nodup → HasTypeR T (bindParams Γ bs) e t ef →
      ArmsTyR T Γ ts arms (some t) (eff.join ef) r ε →
      ArmsTyR T Γ ts ((p, e) :: arms) none eff r ε
  /-- A later branch: as the first, and spec §7 rule 5: its type is joined to the type so far. -/
  | next (Γ : Ctx) (ts : Ty) (p : Pat) (e : Expr) (arms : List (Pat × Expr)) (a : Ty)
      (eff : Eff) (r : Ty) (ε : Eff) (bs : List (String × Ty)) (t a' : Ty) (ef : Eff) :
      PatOk T p ts bs → (Pat.vars p).Nodup → HasTypeR T (bindParams Γ bs) e t ef →
      a'.Solved → Join T.variance a t a' →
      ArmsTyR T Γ ts arms (some a') (eff.join ef) r ε →
      ArmsTyR T Γ ts ((p, e) :: arms) (some a) eff r ε

/-- `HasExprs` for run-time terms. -/
inductive HasExprsR (T : Table) : Ctx → List Expr → List Ty → Eff → Prop
  -- structural: no expressions, no effect
  | nil (Γ : Ctx) : HasExprsR T Γ [] [] .pure
  -- structural: one typing per expression; the effect is the join
  | cons (Γ : Ctx) (e : Expr) (es : List Expr) (t : Ty) (ts : List Ty) (ε₁ ε₂ : Eff) :
      HasTypeR T Γ e t ε₁ → HasExprsR T Γ es ts ε₂ →
      HasExprsR T Γ (e :: es) (t :: ts) (ε₁.join ε₂)

/-- `HasSteps` for run-time terms. -/
inductive HasStepsR (T : Table) : Ctx → List Step → Ctx → Eff → Prop
  -- structural: no steps, no effect
  | nil (Γ : Ctx) : HasStepsR T Γ [] Γ .pure
  /-- spec §5.2.1a: a `do` `let` binds like `let … in`: pure right-hand side, monomorphic. -/
  | letS (Γ Γ' : Ctx) (x : String) (rhs : Expr) (rest : List Step) (t : Ty) (ε : Eff) :
      HasTypeR T Γ rhs t .pure → HasStepsR T ((x, .local t) :: Γ) rest Γ' ε →
      HasStepsR T Γ (.letS x rhs :: rest) Γ' ε
  /-- spec §5.8: a non-final `do` statement's value is dropped; its effect is not. -/
  | exprS (Γ Γ' : Ctx) (e : Expr) (rest : List Step) (t : Ty) (ε₁ ε₂ : Eff) :
      HasTypeR T Γ e t ε₁ → HasStepsR T Γ rest Γ' ε₂ →
      HasStepsR T Γ (.exprS e :: rest) Γ' (ε₁.join ε₂)
end

/-! ### The source judgment is a run-time one -/

mutual
/-- A source derivation is a run-time one: drop `ArityOk`, `covers` and `unreachableAt`. -/
theorem HasType.toR {T : Table} {Γ : Ctx} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasType T Γ e t ε) : HasTypeR T Γ e t ε :=
  match h with
  | .var Γ x b t hl hi => .var Γ x b t hl hi
  | .int Γ n => .int Γ n
  | .bool Γ b => .bool Γ b
  | .str Γ s => .str Γ s
  | .unit Γ => .unit Γ
  | .lam Γ x ann body pt tb eb hp hb => .lam Γ x ann body pt tb eb hp hb.toR
  | .app Γ f args tf ef ts ss res ce εa hf _ hp ha hfl =>
    .app Γ f args tf ef ts ss res ce εa hf.toR hp ha.toR hfl
  | .letIn Γ x rhs body t tb eb hr hb => .letIn Γ x rhs body t tb eb hr.toR hb.toR
  | .ite Γ c a b ec ea eb ta tb r hc ha hb hr hj =>
    .ite Γ c a b ec ea eb ta tb r hc.toR ha.toR hb.toR hr hj
  | .tup Γ es ts ε hes => .tup Γ es ts ε hes.toR
  | .notE Γ e ε he => .notE Γ e ε he.toR
  | .doB Γ Γ' steps final t ε₁ ε₂ hs hf => .doB Γ Γ' steps final t ε₁ ε₂ hs.toR hf.toR
  | .ctor Γ c ci ts hc hl hs => .ctor Γ c ci ts hc hl hs
  | .matchE Γ scrut arms ts es r ea hs hne _ _ hr ha =>
    .matchE Γ scrut arms ts es r ea hs.toR hne hr ha.toR

/-- A source branch fold is a run-time one. -/
theorem ArmsTy.toR {T : Table} {Γ : Ctx} {ts : Ty} {arms : List (Pat × Expr)}
    {acc : Option Ty} {eff : Eff} {r : Ty} {ε : Eff}
    (h : ArmsTy T Γ ts arms acc eff r ε) : ArmsTyR T Γ ts arms acc eff r ε :=
  match h with
  | .nil Γ ts r ε => .nil Γ ts r ε
  | .first Γ ts p e arms eff r ε bs t ef hp hnd hb ha =>
    .first Γ ts p e arms eff r ε bs t ef hp hnd hb.toR ha.toR
  | .next Γ ts p e arms a eff r ε bs t a' ef hp hnd hb hs hj ha =>
    .next Γ ts p e arms a eff r ε bs t a' ef hp hnd hb.toR hs hj ha.toR

/-- A source list of typings is a run-time one. -/
theorem HasExprs.toR {T : Table} {Γ : Ctx} {es : List Expr} {ts : List Ty} {ε : Eff}
    (h : HasExprs T Γ es ts ε) : HasExprsR T Γ es ts ε :=
  match h with
  | .nil Γ => .nil Γ
  | .cons Γ e es t ts ε₁ ε₂ he hes => .cons Γ e es t ts ε₁ ε₂ he.toR hes.toR

/-- Source `do` steps are run-time ones. -/
theorem HasSteps.toR {T : Table} {Γ Γ' : Ctx} {steps : List Step} {ε : Eff}
    (h : HasSteps T Γ steps Γ' ε) : HasStepsR T Γ steps Γ' ε :=
  match h with
  | .nil Γ => .nil Γ
  | .letS Γ Γ' x rhs rest t ε hr hs => .letS Γ Γ' x rhs rest t ε hr.toR hs.toR
  | .exprS Γ Γ' e rest t ε₁ ε₂ he hs => .exprS Γ Γ' e rest t ε₁ ε₂ he.toR hs.toR
end

/-! ### Comparing contexts -/

/-- Everything `b` is used at, `b'` is used at. -/
def Binding.Le (b b' : Binding) : Prop := ∀ t, b.Inst t → b'.Inst t

theorem Binding.Le.refl (b : Binding) : b.Le b := fun _ h => h

/-- `Γ'` binds `y` at least as generally as `Γ` binds `x`. -/
def LookupLe (Γ Γ' : Ctx) (x y : String) : Prop :=
  ∀ b, Γ.lookup x = some b → ∃ b', Γ'.lookup y = some b' ∧ b.Le b'

theorem Ctx.lookup_cons_eq (Γ : Ctx) (x : String) (b : Binding) :
    ((x, b) :: Γ).lookup x = some b := by
  simp [List.lookup]

theorem Ctx.lookup_cons_ne (Γ : Ctx) {x y : String} (b : Binding) (h : y ≠ x) :
    ((x, b) :: Γ).lookup y = Γ.lookup y := by
  have : (y == x) = false := by simpa using h
  simp [List.lookup, this]

/-- A binder both contexts share is looked up alike. -/
theorem LookupLe.cons_eq (Γ Γ' : Ctx) (x : String) (b : Binding) :
    LookupLe ((x, b) :: Γ) ((x, b) :: Γ') x x := fun b' h => by
  rw [Ctx.lookup_cons_eq] at h
  cases h
  exact ⟨b, Ctx.lookup_cons_eq Γ' x b, Binding.Le.refl _⟩

/-- A name the binder does not hide keeps its comparison. -/
theorem LookupLe.cons_ne {Γ Γ' : Ctx} {x y z : String} (b : Binding) (h : LookupLe Γ Γ' x z)
    (hx : x ≠ y) (hz : z ≠ y) : LookupLe ((y, b) :: Γ) ((y, b) :: Γ') x z := fun b' hb => by
  rw [Ctx.lookup_cons_ne Γ b hx] at hb
  obtain ⟨b'', hb'', hle⟩ := h b' hb
  exact ⟨b'', by rw [Ctx.lookup_cons_ne Γ' b hz]; exact hb'', hle⟩

/-- Binders named without `@` in front of a context keyed only by `@` names hide none of them: the
shape of a run-time context (top-level names `@g`, then locals). -/
theorem LookupLe.append_noAt {Γ Δ : Ctx} (hΓ : ∀ p ∈ Γ, noAtName p.1 = false)
    (hΔ : ∀ p ∈ Δ, noAtName p.1 = true) : ∀ x, LookupLe Γ (Δ ++ Γ) x x := by
  have hfind : ∀ (Γ : Ctx) (x : String) (b : Binding), Γ.lookup x = some b →
      ∃ p ∈ Γ, p.1 = x := by
    intro Γ x b
    induction Γ with
    | nil => simp [List.lookup]
    | cons q Γ ih =>
      intro h
      by_cases hq : x = q.1
      · exact ⟨q, List.mem_cons_self .., hq.symm⟩
      · have : (x == q.1) = false := by simpa using hq
        simp only [List.lookup, this] at h
        obtain ⟨p, hp, hpx⟩ := ih h
        exact ⟨p, List.mem_cons_of_mem _ hp, hpx⟩
  have hnone : ∀ (Δ : Ctx) (x : String), (∀ p ∈ Δ, p.1 ≠ x) → (Δ ++ Γ).lookup x = Γ.lookup x := by
    intro Δ x
    induction Δ with
    | nil => intro _; rfl
    | cons q Δ ih =>
      intro h
      have hq : x ≠ q.1 := fun e => h q (List.mem_cons_self ..) e.symm
      have : (x == q.1) = false := by simpa using hq
      simp only [List.cons_append, List.lookup, this]
      exact ih fun p hp => h p (List.mem_cons_of_mem _ hp)
  intro x b hb
  obtain ⟨p, hp, rfl⟩ := hfind Γ x b hb
  refine ⟨b, ?_, Binding.Le.refl _⟩
  rw [hnone Δ p.1 fun q hq e => ?_]
  · exact hb
  · have h1 := hΔ q hq
    have h2 := hΓ p hp
    rw [e] at h1
    rw [h1] at h2
    cases h2

/-- A binder keeps the identity comparison. -/
theorem LookupLe.bind {Γ Γ' : Ctx} (h : ∀ x, LookupLe Γ Γ' x x) (y : String) (b : Binding) :
    ∀ x, LookupLe ((y, b) :: Γ) ((y, b) :: Γ') x x := fun x => by
  by_cases hx : x = y
  · subst hx; exact LookupLe.cons_eq Γ Γ' x b
  · exact LookupLe.cons_ne b (h x) hx hx

/-- `bindParams` keeps the identity comparison. -/
theorem LookupLe.bindParams {Γ Γ' : Ctx} (h : ∀ x, LookupLe Γ Γ' x x) (bs : List (String × Ty)) :
    ∀ x, LookupLe (bindParams Γ bs) (bindParams Γ' bs) x x := by
  induction bs generalizing Γ Γ' with
  | nil => exact h
  | cons p bs ih => exact ih (LookupLe.bind h p.1 (.local p.2))

/-- `s` is inhabited at the type a scheme it generalises came from. -/
theorem Generalises.inst_self {t : Ty} {s : Scheme} (h : Generalises t s) : s.Inst t := by
  obtain ⟨_, _, ids, hl, _, hi⟩ := h
  exact ⟨ids.map Ty.skolem, by simpa using hl, fun u hu => by
    obtain ⟨k, _, rfl⟩ := List.mem_map.mp hu
    rfl, hi.symm⟩

/-- A group member is used at least as generally after its group as inside it. -/
theorem FnWit.entryIn_le_entryOut (w : FnWit) (hg : Generalises w.τ w.s) (hs : w.τ.Solved) :
    w.entryIn.2.Le w.entryOut.2 := by
  intro t ht
  simp only [FnWit.entryIn, FnWit.entryOut, Binding.Inst] at ht ⊢
  split at ht
  · exact ht
  · obtain ⟨ts, _, _, rfl⟩ := ht
    rw [Ty.inst_of_ok ts _ hs]
    exact hg.inst_self

/-! ### Weakening -/

mutual
/-- A term typed under `Γ` is typed under a context that binds every name at least as generally. -/
theorem HasTypeR.weaken {T : Table} {Γ Γ' : Ctx} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hw : ∀ x, LookupLe Γ Γ' x x) : HasTypeR T Γ' e t ε :=
  match h with
  | .var Γ x b t hl hi => by
    obtain ⟨b', hb', hle⟩ := hw x b hl
    exact .var Γ' x b' t hb' (hle t hi)
  | .int _ n => .int _ n
  | .bool _ b => .bool _ b
  | .str _ s => .str _ s
  | .unit _ => .unit _
  | .lam _ x ann body pt tb eb hp hb =>
    .lam _ x ann body pt tb eb hp (hb.weaken (LookupLe.bind hw x _))
  | .app _ f args tf ef ts ss res ce εa hf hp ha hfl =>
    .app _ f args tf ef ts ss res ce εa (hf.weaken hw) hp (ha.weaken hw) hfl
  | .letIn _ x rhs body t tb eb hr hb =>
    .letIn _ x rhs body t tb eb (hr.weaken hw) (hb.weaken (LookupLe.bind hw x _))
  | .ite _ c a b ec ea eb ta tb r hc ha hb hr hj =>
    .ite _ c a b ec ea eb ta tb r (hc.weaken hw) (ha.weaken hw) (hb.weaken hw) hr hj
  | .tup _ es ts ε hes => .tup _ es ts ε (hes.weaken hw)
  | .notE _ e ε he => .notE _ e ε (he.weaken hw)
  | .doB _ Δ steps final t ε₁ ε₂ hs hf => by
    obtain ⟨Δ', hs', hΔ⟩ := hs.weaken hw
    exact .doB Γ' Δ' steps final t ε₁ ε₂ hs' (hf.weaken hΔ)
  | .ctor _ c ci ts hc hl hs => .ctor _ c ci ts hc hl hs
  | .matchE _ scrut arms ts es r ea hs hne hr ha =>
    .matchE _ scrut arms ts es r ea (hs.weaken hw) hne hr (ha.weaken hw)
  | .sub _ e t t' ε ε' he hf hs hε => .sub _ e t t' ε ε' (he.weaken hw) hf hs hε

/-- Weakening for the branch fold. -/
theorem ArmsTyR.weaken {T : Table} {Γ Γ' : Ctx} {ts : Ty} {arms : List (Pat × Expr)}
    {acc : Option Ty} {eff : Eff} {r : Ty} {ε : Eff}
    (h : ArmsTyR T Γ ts arms acc eff r ε) (hw : ∀ x, LookupLe Γ Γ' x x) :
    ArmsTyR T Γ' ts arms acc eff r ε :=
  match h with
  | .nil _ ts r ε => .nil _ ts r ε
  | .first _ ts p e arms eff r ε bs t ef hp hnd hb ha =>
    .first _ ts p e arms eff r ε bs t ef hp hnd (hb.weaken (LookupLe.bindParams hw bs))
      (ha.weaken hw)
  | .next _ ts p e arms a eff r ε bs t a' ef hp hnd hb hs hj ha =>
    .next _ ts p e arms a eff r ε bs t a' ef hp hnd (hb.weaken (LookupLe.bindParams hw bs)) hs hj
      (ha.weaken hw)

/-- Weakening for a list of typings. -/
theorem HasExprsR.weaken {T : Table} {Γ Γ' : Ctx} {es : List Expr} {ts : List Ty} {ε : Eff}
    (h : HasExprsR T Γ es ts ε) (hw : ∀ x, LookupLe Γ Γ' x x) : HasExprsR T Γ' es ts ε :=
  match h with
  | .nil _ => .nil _
  | .cons _ e es t ts ε₁ ε₂ he hes => .cons _ e es t ts ε₁ ε₂ (he.weaken hw) (hes.weaken hw)

/-- Weakening for `do` steps; the output context is weakened too. -/
theorem HasStepsR.weaken {T : Table} {Γ Δ Γ' : Ctx} {steps : List Step} {ε : Eff}
    (h : HasStepsR T Γ steps Δ ε) (hw : ∀ x, LookupLe Γ Γ' x x) :
    ∃ Δ', HasStepsR T Γ' steps Δ' ε ∧ ∀ x, LookupLe Δ Δ' x x :=
  match h with
  | .nil _ => ⟨Γ', .nil _, hw⟩
  | .letS _ Δ x rhs rest t ε hr hs => by
    obtain ⟨Δ', hs', hΔ⟩ := hs.weaken (LookupLe.bind hw x (.local t))
    exact ⟨Δ', .letS _ Δ' x rhs rest t ε (hr.weaken hw) hs', hΔ⟩
  | .exprS _ Δ e rest t ε₁ ε₂ he hs => by
    obtain ⟨Δ', hs', hΔ⟩ := hs.weaken hw
    exact ⟨Δ', .exprS _ Δ' e rest t ε₁ ε₂ (he.weaken hw) hs', hΔ⟩
end

/-! ### Renaming -/

/-- `σ` only renames: a name it leaves alone is bound as well in `Γ'` as in `Γ`, a name it maps
to `z` is, and every `z` starts with `@` (no binder, which `noAtName` says, captures it). -/
def RenLk (σ : List (String × Expr)) (Γ Γ' : Ctx) : Prop :=
  (∀ x, σ.lookup x = none → LookupLe Γ Γ' x x) ∧
  (∀ x z, σ.lookup x = some (.var z) → noAtName z = false ∧ LookupLe Γ Γ' x z) ∧
  (∀ x e, σ.lookup x = some e → ∃ z, e = .var z)

/-- A substitution with the same lookup renames alike. -/
theorem RenLk.congr {σ σ' : List (String × Expr)} {Γ Γ' : Ctx} (h : RenLk σ Γ Γ')
    (he : ∀ y, σ.lookup y = σ'.lookup y) : RenLk σ' Γ Γ' := by
  obtain ⟨h1, h2, h3⟩ := h
  exact ⟨fun x hx => h1 x (by rw [he]; exact hx), fun x z hx => h2 x z (by rw [he]; exact hx),
    fun x e hx => h3 x e (by rw [he]; exact hx)⟩

/-- A binder named without `@` keeps the renaming; the name it binds is no longer renamed. -/
theorem RenLk.bind {σ : List (String × Expr)} {Γ Γ' : Ctx} (h : RenLk σ Γ Γ') {x : String}
    (hx : noAtName x = true) (b : Binding) :
    RenLk (dropNames σ [x]) ((x, b) :: Γ) ((x, b) :: Γ') := by
  obtain ⟨h1, h2, h3⟩ := h
  refine ⟨fun y hy => ?_, fun y z hy => ?_, fun y e hy => ?_⟩
  · by_cases hyx : y = x
    · subst hyx; exact LookupLe.cons_eq Γ Γ' y b
    · rw [lookup_dropNames] at hy
      simp only [List.mem_singleton, hyx, ite_false] at hy
      exact LookupLe.cons_ne b (h1 y hy) hyx hyx
  · rw [lookup_dropNames] at hy
    by_cases hyx : y = x
    · simp [hyx] at hy
    · simp only [List.mem_singleton, hyx, ite_false] at hy
      obtain ⟨hz, hle⟩ := h2 y z hy
      refine ⟨hz, LookupLe.cons_ne b hle hyx ?_⟩
      intro e
      subst e
      rw [hx] at hz
      cases hz
  · rw [lookup_dropNames] at hy
    by_cases hyx : y = x
    · simp [hyx] at hy
    · simp only [List.mem_singleton, hyx, ite_false] at hy
      exact h3 y e hy

/-- Binders named without `@`, bound one after another by `bindParams`. -/
theorem RenLk.bindParams {σ : List (String × Expr)} {Γ Γ' : Ctx} (h : RenLk σ Γ Γ')
    (bs : List (String × Ty)) (hn : ∀ p ∈ bs, noAtName p.1 = true) :
    RenLk (dropNames σ (bs.map (·.1))) (bindParams Γ bs) (bindParams Γ' bs) := by
  induction bs generalizing σ Γ Γ' with
  | nil =>
    refine RenLk.congr h fun y => ?_
    simp [lookup_dropNames]
  | cons p bs ih =>
    obtain ⟨x, t⟩ := p
    have h1 := ih (h.bind (hn (x, t) (List.mem_cons_self ..)) (.local t))
      (fun q hq => hn q (List.mem_cons_of_mem _ hq))
    refine RenLk.congr h1 fun y => ?_
    simp only [lookup_dropNames, List.map_cons, List.mem_cons]
    by_cases hyx : y = x <;> by_cases hy : y ∈ bs.map (·.1) <;> simp [hyx, hy]

mutual
theorem PatOk.vars_eq {T : Table} {p : Pat} {t : Ty} {bs : List (String × Ty)}
    (h : PatOk T p t bs) : bs.map (·.1) = p.vars :=
  match h with
  | .wild _ => rfl
  | .var _ _ => rfl
  | .int _ _ _ => rfl
  | .bool _ _ _ => rfl
  | .str _ _ _ => rfl
  | .unit _ _ => rfl
  | .tup ps _ _ _ _ _ hps => hps.vars_eq
  | .ctor _ ps _ _ _ _ _ _ _ _ _ hps => hps.vars_eq

theorem PatsOk.vars_eq {T : Table} {ps : List Pat} {ts : List Ty} {bs : List (String × Ty)}
    (h : PatsOk T ps ts bs) : bs.map (·.1) = Pat.varsList ps :=
  match h with
  | .nil => rfl
  | .cons p ps _ ts b bs hp hps => by
    simp [Pat.varsList, hp.vars_eq, hps.vars_eq]
end

mutual
/-- Typing survives a substitution that only renames variables. -/
theorem HasTypeR.rename {T : Table} {Γ Γ₂ : Ctx} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) {σ : List (String × Expr)} (hσ : RenLk σ Γ Γ₂)
    (hn : e.NoAt = true) : HasTypeR T Γ₂ (e.subst σ) t ε :=
  match h with
  | .var Γ x b t hl hi => by
    show HasTypeR T Γ₂ ((σ.lookup x).getD (.var x)) t .pure
    cases hlk : σ.lookup x with
    | none =>
      obtain ⟨b', hb', hle⟩ := hσ.1 x hlk b hl
      exact .var Γ₂ x b' t hb' (hle t hi)
    | some e' =>
      obtain ⟨z, rfl⟩ := hσ.2.2 x e' hlk
      obtain ⟨b', hb', hle⟩ := (hσ.2.1 x z hlk).2 b hl
      exact .var Γ₂ z b' t hb' (hle t hi)
  | .int _ n => .int _ n
  | .bool _ b => .bool _ b
  | .str _ s => .str _ s
  | .unit _ => .unit _
  | .lam _ x ann body pt tb eb hp hb => by
    simp only [Expr.NoAt, Bool.and_eq_true] at hn
    exact .lam _ x ann _ pt tb eb hp (hb.rename (hσ.bind hn.1 (.local pt)) hn.2)
  | .app _ f args tf ef ts ss res ce εa hf hp ha hfl => by
    simp only [Expr.NoAt, Bool.and_eq_true] at hn
    exact .app _ _ _ tf ef ts ss res ce εa (hf.rename hσ hn.1)
      (by rw [Expr.substList_length]; exact hp) (ha.rename hσ hn.2) hfl
  | .letIn _ x rhs body t tb eb hr hb => by
    simp only [Expr.NoAt, Bool.and_eq_true] at hn
    exact .letIn _ x _ _ t tb eb (hr.rename hσ hn.1.2) (hb.rename (hσ.bind hn.1.1 (.local t)) hn.2)
  | .ite _ c a b ec ea eb ta tb r hc ha hb hr hj => by
    simp only [Expr.NoAt, Bool.and_eq_true] at hn
    exact .ite _ _ _ _ ec ea eb ta tb r (hc.rename hσ hn.1.1) (ha.rename hσ hn.1.2)
      (hb.rename hσ hn.2) hr hj
  | .tup _ es ts ε hes => .tup _ _ ts ε (hes.rename hσ hn)
  | .notE _ e ε he => .notE _ _ ε (he.rename hσ hn)
  | .doB _ Δ steps final t ε₁ ε₂ hs hf => by
    simp only [Expr.NoAt, Bool.and_eq_true] at hn
    obtain ⟨Δ₂, hs', hΔ⟩ := hs.rename hσ hn.1
    exact .doB Γ₂ Δ₂ _ _ t ε₁ ε₂ hs' (hf.rename hΔ hn.2)
  | .ctor _ c ci ts hc hl hs => .ctor _ c ci ts hc hl hs
  | .matchE _ scrut arms ts es r ea hs hne hr ha => by
    simp only [Expr.NoAt, Bool.and_eq_true] at hn
    refine .matchE _ _ _ ts es r ea (hs.rename hσ hn.1) ?_ hr (ha.rename hσ hn.2)
    intro hnil
    apply hne
    cases arms with
    | nil => rfl
    | cons a arms => simp [Expr.substArms] at hnil
  | .sub _ e t t' ε ε' he hf hs hε => .sub _ _ t t' ε ε' (he.rename hσ hn) hf hs hε

/-- Renaming for the branch fold: a branch's names shadow the substitution. -/
theorem ArmsTyR.rename {T : Table} {Γ Γ₂ : Ctx} {ts : Ty} {arms : List (Pat × Expr)}
    {acc : Option Ty} {eff : Eff} {r : Ty} {ε : Eff}
    (h : ArmsTyR T Γ ts arms acc eff r ε) {σ : List (String × Expr)} (hσ : RenLk σ Γ Γ₂)
    (hn : Expr.NoAtArms arms = true) :
    ArmsTyR T Γ₂ ts (Expr.substArms σ arms) acc eff r ε :=
  match h with
  | .nil _ ts r ε => .nil _ ts r ε
  | .first _ ts p e arms eff r ε bs t ef hp hnd hb ha => by
    simp only [Expr.NoAtArms, Bool.and_eq_true, List.all_eq_true] at hn
    have hnb : ∀ q ∈ bs, noAtName q.1 = true := fun q hq =>
      hn.1.1 q.1 (hp.vars_eq ▸ List.mem_map_of_mem hq)
    have hr := hσ.bindParams bs hnb
    rw [hp.vars_eq] at hr
    exact .first _ ts p _ _ eff r ε bs t ef hp hnd (hb.rename hr hn.1.2) (ha.rename hσ hn.2)
  | .next _ ts p e arms a eff r ε bs t a' ef hp hnd hb hs hj ha => by
    simp only [Expr.NoAtArms, Bool.and_eq_true, List.all_eq_true] at hn
    have hnb : ∀ q ∈ bs, noAtName q.1 = true := fun q hq =>
      hn.1.1 q.1 (hp.vars_eq ▸ List.mem_map_of_mem hq)
    have hr := hσ.bindParams bs hnb
    rw [hp.vars_eq] at hr
    exact .next _ ts p _ _ a eff r ε bs t a' ef hp hnd (hb.rename hr hn.1.2) hs hj
      (ha.rename hσ hn.2)

/-- Renaming for a list of typings. -/
theorem HasExprsR.rename {T : Table} {Γ Γ₂ : Ctx} {es : List Expr} {ts : List Ty} {ε : Eff}
    (h : HasExprsR T Γ es ts ε) {σ : List (String × Expr)} (hσ : RenLk σ Γ Γ₂)
    (hn : Expr.NoAtList es = true) : HasExprsR T Γ₂ (Expr.substList σ es) ts ε :=
  match h with
  | .nil _ => .nil _
  | .cons _ e es t ts ε₁ ε₂ he hes => by
    simp only [Expr.NoAtList, Bool.and_eq_true] at hn
    exact .cons _ _ _ t ts ε₁ ε₂ (he.rename hσ hn.1) (hes.rename hσ hn.2)

/-- Renaming for `do` steps: the output context is renamed along, and the names the steps bind
shadow the substitution for what follows. -/
theorem HasStepsR.rename {T : Table} {Γ Δ Γ₂ : Ctx} {steps : List Step} {ε : Eff}
    (h : HasStepsR T Γ steps Δ ε) {σ : List (String × Expr)} (hσ : RenLk σ Γ Γ₂)
    (hn : Expr.NoAtSteps steps = true) :
    ∃ Δ₂, HasStepsR T Γ₂ (Expr.substSteps σ steps) Δ₂ ε ∧
      RenLk (dropNames σ (stepBound [] steps)) Δ Δ₂ :=
  match h with
  | .nil _ => ⟨Γ₂, .nil _, hσ.congr fun y => by simp [lookup_dropNames, stepBound]⟩
  | .letS _ Δ x rhs rest t ε hr hs => by
    simp only [Expr.NoAtSteps, Bool.and_eq_true] at hn
    obtain ⟨Δ₂, hs', hΔ⟩ := hs.rename (hσ.bind hn.1.1 (.local t)) hn.2
    refine ⟨Δ₂, .letS _ Δ₂ x _ _ t ε (hr.rename hσ hn.1.2) hs', hΔ.congr fun y => ?_⟩
    simp only [lookup_dropNames, stepBound, mem_stepBound y rest [x], List.mem_singleton]
    by_cases hyx : y = x <;> by_cases hy : y ∈ stepBound [] rest <;> simp [hyx, hy]
  | .exprS _ Δ e rest t ε₁ ε₂ he hs => by
    simp only [Expr.NoAtSteps, Bool.and_eq_true] at hn
    obtain ⟨Δ₂, hs', hΔ⟩ := hs.rename hσ hn.2
    exact ⟨Δ₂, .exprS _ Δ₂ _ _ t ε₁ ε₂ (he.rename hσ hn.1) hs', hΔ⟩
end

/-- `Expr.resolve gs bd` between `Γ` and `Γ'`: a name of `gs` that `bd` does not bind is read at
`@name` in `Γ'` (its top-level binding), every other name where it was. `gs` are the program's
top-level names, `bd` the names bound at this point. -/
def RenOk (gs bd : List String) (Γ Γ' : Ctx) : Prop :=
  (∀ x, (x ∈ bd ∨ x ∉ gs) → LookupLe Γ Γ' x x) ∧
  (∀ x, x ∉ bd → x ∈ gs → LookupLe Γ Γ' x ("@" ++ x))

theorem noAtName_at (x : String) : noAtName ("@" ++ x) = false := by
  simp [noAtName]

/-- Under a binder named without `@`, `RenOk` holds for the extended contexts: `"@" ++ x` is
never the binder. -/
theorem RenOk.cons {gs bd : List String} {Γ Γ' : Ctx} (h : RenOk gs bd Γ Γ') {y : String}
    (hy : noAtName y = true) (b : Binding) :
    RenOk gs (y :: bd) ((y, b) :: Γ) ((y, b) :: Γ') := by
  refine ⟨fun x hx => ?_, fun x hx hg => ?_⟩
  · by_cases hxy : x = y
    · subst hxy; exact LookupLe.cons_eq Γ Γ' x b
    · have : x ∈ bd ∨ x ∉ gs := by
        rcases hx with hx | hx
        · exact (List.mem_cons.mp hx).elim (fun e => absurd e hxy) Or.inl
        · exact Or.inr hx
      exact LookupLe.cons_ne b (h.1 x this) hxy hxy
  · have hxy : x ≠ y := fun e => hx (e ▸ List.mem_cons_self ..)
    have hxb : x ∉ bd := fun e => hx (List.mem_cons_of_mem _ e)
    refine LookupLe.cons_ne b (h.2 x hxb hg) hxy ?_
    intro e
    have := noAtName_at x
    rw [e, hy] at this
    cases this

/-- `RenOk` makes `Expr.resolve`'s substitution a renaming. -/
theorem RenOk.renLk {gs bd : List String} {Γ Γ' : Ctx} (h : RenOk gs bd Γ Γ') :
    RenLk (dropNames (gs.map fun g => (g, Expr.var ("@" ++ g))) bd) Γ Γ' := by
  have hlk : ∀ x, (dropNames (gs.map fun g => (g, Expr.var ("@" ++ g))) bd).lookup x =
      if x ∈ bd then none else if x ∈ gs then some (Expr.var ("@" ++ x)) else none := by
    intro x
    rw [lookup_dropNames, lookup_map_self]
  refine ⟨fun x hx => ?_, fun x z hx => ?_, fun x e hx => ?_⟩
  · rw [hlk] at hx
    by_cases hb : x ∈ bd
    · exact h.1 x (Or.inl hb)
    · by_cases hg : x ∈ gs
      · simp [hb, hg] at hx
      · exact h.1 x (Or.inr hg)
  · rw [hlk] at hx
    by_cases hb : x ∈ bd
    · simp [hb] at hx
    · by_cases hg : x ∈ gs
      · simp only [hb, hg, ite_true, ite_false, Option.some.injEq, Expr.var.injEq] at hx
        subst hx
        exact ⟨noAtName_at x, h.2 x hb hg⟩
      · simp [hb, hg] at hx
  · rw [hlk] at hx
    by_cases hb : x ∈ bd
    · simp [hb] at hx
    · by_cases hg : x ∈ gs
      · simp only [hb, hg, ite_true, ite_false, Option.some.injEq] at hx
        exact ⟨_, hx.symm⟩
      · simp [hb, hg] at hx

/-- The bridge from a checked source term to the run-time term: a typing under `Γ` gives one of
`Expr.resolve gs bd e` under `Γ'`, where `Γ'` reads each top-level name at its `@` key. -/
theorem HasTypeR.resolve {T : Table} {Γ Γ' : Ctx} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) {gs bd : List String} (hr : RenOk gs bd Γ Γ')
    (hn : e.NoAt = true) : HasTypeR T Γ' (e.resolve gs bd) t ε :=
  h.rename hr.renLk hn

/-! ### Regularity -/

/-- A binding whose types are solved: a local's, a scheme's body at its parameter count. -/
def Binding.Ok : Binding → Prop
  | .local t => t.Solved
  | .val s => s.t.ok s.n = true
  | .fn _ s => s.t.ok s.n = true

/-- Every binding of the context is `Binding.Ok`. -/
def CtxOk (Γ : Ctx) : Prop := ∀ x b, Γ.lookup x = some b → b.Ok

theorem CtxOk.cons {Γ : Ctx} (h : CtxOk Γ) (x : String) {b : Binding} (hb : b.Ok) :
    CtxOk ((x, b) :: Γ) := fun y b' hy => by
  by_cases hyx : y = x
  · subst hyx
    rw [Ctx.lookup_cons_eq] at hy
    cases hy
    exact hb
  · rw [Ctx.lookup_cons_ne Γ b hyx] at hy
    exact h y b' hy

theorem CtxOk.bindParams {Γ : Ctx} (h : CtxOk Γ) (bs : List (String × Ty))
    (hs : ∀ p ∈ bs, p.2.Solved) : CtxOk (bindParams Γ bs) := by
  induction bs generalizing Γ with
  | nil => exact h
  | cons p bs ih =>
    obtain ⟨x, t⟩ := p
    exact ih (h.cons x (b := .local t) (hs (x, t) (List.mem_cons_self ..)))
      (fun q hq => hs q (List.mem_cons_of_mem _ hq))

/-- What a solved binding is used at is solved. -/
theorem Binding.Ok.inst {b : Binding} (h : b.Ok) {t : Ty} (hi : b.Inst t) : t.Solved := by
  cases b with
  | «local» u => cases hi; exact h
  | val s =>
    obtain ⟨ts, hl, hts, rfl⟩ := hi
    exact Ty.inst_solved h hl hts
  | fn k s =>
    obtain ⟨ts, hl, hts, rfl⟩ := hi
    exact Ty.inst_solved h hl hts

/-- A call of a solved type has solved slots and a solved result. -/
theorem Peel.solved {t : Ty} {n : Nat} {ss : List Ty} {r : Ty} {e : Eff}
    (h : Peel t n ss r e) (ht : t.Solved) : (∀ s ∈ ss, s.Solved) ∧ r.Solved := by
  induction h with
  | exact ps r e =>
    simp only [Ty.Solved, Ty.ok, Bool.and_eq_true] at ht
    exact ⟨Ty.okList_iff.mp ht.1.1, ht.1.2⟩
  | rest ps r e n _ hn =>
    simp only [Ty.Solved, Ty.ok, Bool.and_eq_true] at ht
    have hps := Ty.okList_iff.mp ht.1.1
    exact ⟨fun s hs => hps s (List.mem_of_mem_take hs),
      Ty.ok_mkArr (Ty.okList_iff.mpr fun s hs => hps s (List.mem_of_mem_drop hs)) ht.1.2⟩
  | over ps r e n s2 r2 e2 hps hlt _ ih =>
    simp only [Ty.Solved, Ty.ok, Bool.and_eq_true] at ht
    obtain ⟨h1, h2⟩ := ih ht.1.2
    refine ⟨fun s hs => ?_, h2⟩
    rcases List.mem_append.mp hs with hs | hs
    · exact Ty.okList_iff.mp ht.1.1 s hs
    · exact h1 s hs

mutual
/-- The bindings a pattern makes are solved when the scrutinee's type is. -/
theorem PatOk.solved {T : Table} (hT : T.WF) {p : Pat} {t : Ty} {bs : List (String × Ty)}
    (h : PatOk T p t bs) (ht : t.Solved) : ∀ b ∈ bs, b.2.Solved :=
  match h with
  | .wild _ => by simp
  | .var x _ => by
    intro b hb
    cases List.mem_singleton.mp hb
    exact ht
  | .int _ _ _ => by simp
  | .bool _ _ _ => by simp
  | .str _ _ _ => by simp
  | .unit _ _ => by simp
  | .tup ps _ ms bs hms _ hps => hps.solved hT hms
  | .ctor c ps _ ci ms bs hc hl hl2 hms _ hps => by
    refine hps.solved hT fun u hu => ?_
    obtain ⟨f, hf, rfl⟩ := List.mem_map.mp hu
    have hfl := (hT.fields ci (List.mem_of_find?_eq_some hc) f hf).ok
    exact Ty.inst_solved hfl hl2 hms

/-- The bindings a list of patterns makes are solved when the types are. -/
theorem PatsOk.solved {T : Table} (hT : T.WF) {ps : List Pat} {ts : List Ty}
    {bs : List (String × Ty)} (h : PatsOk T ps ts bs) (hts : ∀ t ∈ ts, t.Solved) :
    ∀ b ∈ bs, b.2.Solved :=
  match h with
  | .nil => by simp
  | .cons p ps t ts b bs hp hps => by
    intro q hq
    rcases List.mem_append.mp hq with hq | hq
    · exact hp.solved hT (hts t (List.mem_cons_self ..)) q hq
    · exact hps.solved hT (fun u hu => hts u (List.mem_cons_of_mem _ hu)) q hq
end

mutual
/-- Regularity: every type a derivation assigns is solved. -/
theorem HasTypeR.solved {T : Table} (hT : T.WF) {Γ : Ctx} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hΓ : CtxOk Γ) : t.Solved :=
  match h with
  | .var _ x b t hl hi => (hΓ x b hl).inst hi
  | .int _ _ => rfl
  | .bool _ _ => rfl
  | .str _ _ => rfl
  | .unit _ => rfl
  | .lam _ x ann body pt tb eb hp hb => by
    have hpt : pt.Solved := by
      cases ann with
      | none => exact hp
      | some a => exact Ty.elab_ok (σ := fun _ => .unit) (fun _ => rfl) a pt hp.2
    have htb := hb.solved hT (hΓ.cons x (b := .local pt) hpt)
    refine Ty.ok_mkArr ?_ htb
    simp only [Ty.okList, Bool.and_true]
    exact hpt
  | .app _ f args tf ef ts ss res ce εa hf hp ha hfl => (hp.solved (hf.solved hT hΓ)).2
  | .letIn _ x rhs body t tb eb hr hb =>
    hb.solved hT (hΓ.cons x (b := .local t) (hr.solved hT hΓ))
  | .ite _ c a b ec ea eb ta tb r hc ha hb hr hj => hr
  | .tup _ es ts ε hes => by
    have := hes.solved hT hΓ
    exact Ty.okList_iff.mpr this
  | .notE _ e ε he => rfl
  | .doB _ Δ steps final t ε₁ ε₂ hs hf => hf.solved hT (hs.solved hT hΓ)
  | .ctor _ c ci ts hc hl hs =>
    Ty.inst_solved (hT.ctor_scheme hc).ok hl hs
  | .matchE _ scrut arms ts es r ea hs hne hr ha => hr
  | .sub _ e t t' ε ε' he hf hs hε => hs

/-- Regularity for a list of typings. -/
theorem HasExprsR.solved {T : Table} (hT : T.WF) {Γ : Ctx} {es : List Expr} {ts : List Ty}
    {ε : Eff} (h : HasExprsR T Γ es ts ε) (hΓ : CtxOk Γ) : ∀ u ∈ ts, u.Solved :=
  match h with
  | .nil _ => by simp
  | .cons _ e es t ts ε₁ ε₂ he hes => by
    intro u hu
    rcases List.mem_cons.mp hu with rfl | hu
    · exact he.solved hT hΓ
    · exact hes.solved hT hΓ u hu

/-- Regularity for `do` steps: the output context is `CtxOk`. -/
theorem HasStepsR.solved {T : Table} (hT : T.WF) {Γ Δ : Ctx} {steps : List Step} {ε : Eff}
    (h : HasStepsR T Γ steps Δ ε) (hΓ : CtxOk Γ) : CtxOk Δ :=
  match h with
  | .nil _ => hΓ
  | .letS _ Δ x rhs rest t ε hr hs =>
    hs.solved hT (hΓ.cons x (b := .local t) (hr.solved hT hΓ))
  | .exprS _ Δ e rest _ ε₁ ε₂ he hs => hs.solved hT hΓ

/-- Regularity for the branch fold: the result is solved when the scrutinee's type and the type
so far are. -/
theorem ArmsTyR.solved {T : Table} (hT : T.WF) {Γ : Ctx} {ts : Ty} {arms : List (Pat × Expr)}
    {acc : Option Ty} {eff : Eff} {r : Ty} {ε : Eff}
    (h : ArmsTyR T Γ ts arms acc eff r ε) (hΓ : CtxOk Γ) (hts : ts.Solved)
    (hacc : ∀ a, acc = some a → a.Solved) : r.Solved :=
  match h with
  | .nil _ ts r ε => hacc r rfl
  | .first _ ts p e arms eff r ε bs t ef hp hnd hb ha =>
    ha.solved hT hΓ hts (fun a ha' => by
      cases ha'
      exact hb.solved hT (hΓ.bindParams bs (hp.solved hT hts)))
  | .next _ ts p e arms a eff r ε bs t a' ef hp hnd hb hs hj ha =>
    ha.solved hT hΓ hts (fun x hx => by cases hx; exact hs)
end

/-! ### Examples -/

/-- A named `fn` of arity 2 given one argument: no `ArityOk`, typed as the rest of its arrow. -/
example (T : Table) :
    HasTypeR T [("@f", .fn 2 ⟨0, .arr [.int, .int] .int .pure⟩)] (.app (.var "@f") [.int 1])
      (.arr [.int] .int .pure) .pure := by
  have hv : HasTypeR T [("@f", .fn 2 ⟨0, .arr [.int, .int] .int .pure⟩)] (.var "@f")
      (.arr [.int, .int] .int .pure) .pure :=
    .var _ _ _ _ rfl ⟨[], rfl, by simp, by simp [Ty.inst, mkArr, Ty.instList]⟩
  exact .app _ _ _ _ _ [.int] [.int] _ _ _ hv (Peel.rest _ _ _ 1 (by decide) (by decide))
    (.cons _ _ _ _ _ _ _ (.int _ 1) (.nil _)) (.cons _ _ _ _ (.int) (.nil))

/-- `sub`: a pure value is used where an `!{IO}` slot of the same shape is wanted. -/
example (T : Table) (Γ : Ctx) :
    HasTypeR T Γ (.lam "x" none (.var "x")) (.arr [.int] .int .io) .pure := by
  refine .sub _ _ (mkArr [.int] .int .pure) _ .pure .pure
    (.lam _ _ _ _ .int .int .pure (by simp [LamParam, Ty.Solved, Ty.ok])
      (.var _ _ (.local .int) _ (by simp [List.lookup]) rfl)) ?_ rfl rfl
  refine .arr _ _ _ _ _ _ .pure .io (by simp [mkArr, Ty.uncons]) (by simp [Ty.uncons])
    .int (by decide) .int

end SproutCore.Judgment
