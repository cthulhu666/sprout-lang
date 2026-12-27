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

* `Binding.Le` and `LookupLe` compare contexts: `LookupLe Γ Γ' x y` says `Γ'` binds `y` at least
  as generally as `Γ` binds `x`. `LookupLe.append_noAt` (2d-4c) and `FnWit.entryIn_le_entryOut`
  (2d-5) are stated for the steps that use them.
* `RenLk P` is the invariant of a substitution that renames variables to names `P` rejects, under
  a term whose binders `P` accepts (`Expr.BindOk`); `HasTypeR.rename` is the typing under it.
  `HasTypeR.weaken` is the empty substitution (nothing to capture, so no condition on binders).
  `HasTypeR.resolve` is the bridge from a checked source term to the run-time term
  `Expr.resolve` makes (`RenOk`), under `Expr.BindNoAt`; `HasTypeR.resolve_noAt` takes `Expr.NoAt`.
* Regularity: a derivation assigns only solved types (`HasTypeR.solved`).
-/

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

/-- `Γ'` binds `y` at least as generally as `Γ` binds `x`: every instance of `Γ`'s binding of `x`
is one of `Γ'`'s binding of `y`. -/
def LookupLe (Γ Γ' : Ctx) (x y : String) : Prop :=
  ∀ b, Γ.lookup x = some b → ∃ b', Γ'.lookup y = some b' ∧ b.Le b'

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
shape of a run-time context (top-level names `@g`, then locals). Step 2d-4c uses it to move a
closed value typed in the `@`-keyed global context under the locals. -/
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

/-- A group member is used at least as generally after its group as inside it. Step 2d-5 uses it:
a group member's monomorphic entry is covered by its generalised scheme. -/
theorem FnWit.entryIn_le_entryOut (w : FnWit) (hg : Generalises w.τ w.s) (hs : w.τ.Solved) :
    w.entryIn.2.Le w.entryOut.2 := by
  intro t ht
  simp only [FnWit.entryIn, FnWit.entryOut, Binding.Inst] at ht ⊢
  split at ht
  · exact ht
  · obtain ⟨ts, _, _, rfl⟩ := ht
    rw [Ty.inst_of_ok ts _ hs]
    exact hg.inst_self

/-! ### Renaming -/

/-- `σ` only renames, to names `P` rejects, under binders `P` accepts: a name it leaves alone is
bound as well in `Γ'` as in `Γ`; a name it maps is a variable `z` that `P` rejects (so no binder
captures it) and that `Γ'` binds at least as generally as `Γ` binds the name. -/
def RenLk (P : String → Bool) (σ : List (String × Expr)) (Γ Γ' : Ctx) : Prop :=
  (∀ x, σ.lookup x = none → LookupLe Γ Γ' x x) ∧
  (∀ x e, σ.lookup x = some e → ∃ z, e = .var z ∧ P z = false ∧ LookupLe Γ Γ' x z)

/-- A substitution with the same lookup renames alike. -/
theorem RenLk.congr {P : String → Bool} {σ σ' : List (String × Expr)} {Γ Γ' : Ctx}
    (h : RenLk P σ Γ Γ') (he : ∀ y, σ.lookup y = σ'.lookup y) : RenLk P σ' Γ Γ' := by
  obtain ⟨h1, h2⟩ := h
  exact ⟨fun x hx => h1 x (by rw [he]; exact hx), fun x e hx => h2 x e (by rw [he]; exact hx)⟩

/-- A binder `P` accepts keeps the renaming; the name it binds is no longer renamed. -/
theorem RenLk.bind {P : String → Bool} {σ : List (String × Expr)} {Γ Γ' : Ctx}
    (h : RenLk P σ Γ Γ') {x : String} (hx : P x = true) (b : Binding) :
    RenLk P (dropNames σ [x]) ((x, b) :: Γ) ((x, b) :: Γ') := by
  obtain ⟨h1, h2⟩ := h
  refine ⟨fun y hy => ?_, fun y e hy => ?_⟩
  · by_cases hyx : y = x
    · subst hyx; exact LookupLe.cons_eq Γ Γ' y b
    · rw [lookup_dropNames] at hy
      simp only [List.mem_singleton, hyx, ite_false] at hy
      exact LookupLe.cons_ne b (h1 y hy) hyx hyx
  · rw [lookup_dropNames] at hy
    by_cases hyx : y = x
    · simp [hyx] at hy
    · simp only [List.mem_singleton, hyx, ite_false] at hy
      obtain ⟨z, rfl, hz, hle⟩ := h2 y e hy
      refine ⟨z, rfl, hz, LookupLe.cons_ne b hle hyx ?_⟩
      intro e
      subst e
      rw [hx] at hz
      cases hz

/-- Binders `P` accepts, bound one after another by `bindParams`. -/
theorem RenLk.bindParams {P : String → Bool} {σ : List (String × Expr)} {Γ Γ' : Ctx}
    (h : RenLk P σ Γ Γ') (bs : List (String × Ty)) (hn : ∀ p ∈ bs, P p.1 = true) :
    RenLk P (dropNames σ (bs.map (·.1))) (bindParams Γ bs) (bindParams Γ' bs) := by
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

/-- The renaming under a branch: its pattern's variables, which `P` accepts, shadow it. -/
theorem RenLk.arm {T : Table} {P : String → Bool} {σ : List (String × Expr)} {Γ Γ' : Ctx}
    (h : RenLk P σ Γ Γ') {p : Pat} {t : Ty} {bs : List (String × Ty)} (hp : PatOk T p t bs)
    (hn : p.vars.all P = true) :
    RenLk P (dropNames σ p.vars) (Judgment.bindParams Γ bs) (Judgment.bindParams Γ' bs) := by
  have hr := h.bindParams bs fun q hq =>
    List.all_eq_true.mp hn q.1 (hp.vars_eq ▸ List.mem_map_of_mem hq)
  rwa [hp.vars_eq] at hr

mutual
/-- Typing survives a substitution that only renames variables, under binders `P` accepts. -/
theorem HasTypeR.rename {T : Table} {Γ Γ₂ : Ctx} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) {P : String → Bool} {σ : List (String × Expr)}
    (hσ : RenLk P σ Γ Γ₂) (hn : e.BindOk P = true) : HasTypeR T Γ₂ (e.subst σ) t ε :=
  match h with
  | .var Γ x b t hl hi => by
    show HasTypeR T Γ₂ ((σ.lookup x).getD (.var x)) t .pure
    cases hlk : σ.lookup x with
    | none =>
      obtain ⟨b', hb', hle⟩ := hσ.1 x hlk b hl
      exact .var Γ₂ x b' t hb' (hle t hi)
    | some e' =>
      obtain ⟨z, rfl, _, hz⟩ := hσ.2 x e' hlk
      obtain ⟨b', hb', hle⟩ := hz b hl
      exact .var Γ₂ z b' t hb' (hle t hi)
  | .int _ n => .int _ n
  | .bool _ b => .bool _ b
  | .str _ s => .str _ s
  | .unit _ => .unit _
  | .lam _ x ann body pt tb eb hp hb => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    exact .lam _ x ann _ pt tb eb hp (hb.rename (hσ.bind hn.1 (.local pt)) hn.2)
  | .app _ f args tf ef ts ss res ce εa hf hp ha hfl => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    exact .app _ _ _ tf ef ts ss res ce εa (hf.rename hσ hn.1)
      (by rw [Expr.substList_length]; exact hp) (ha.rename hσ hn.2) hfl
  | .letIn _ x rhs body t tb eb hr hb => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    exact .letIn _ x _ _ t tb eb (hr.rename hσ hn.1.2) (hb.rename (hσ.bind hn.1.1 (.local t)) hn.2)
  | .ite _ c a b ec ea eb ta tb r hc ha hb hr hj => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    exact .ite _ _ _ _ ec ea eb ta tb r (hc.rename hσ hn.1.1) (ha.rename hσ hn.1.2)
      (hb.rename hσ hn.2) hr hj
  | .tup _ es ts ε hes => .tup _ _ ts ε (hes.rename hσ hn)
  | .notE _ e ε he => .notE _ _ ε (he.rename hσ hn)
  | .doB _ Δ steps final t ε₁ ε₂ hs hf => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    obtain ⟨Δ₂, hs', hΔ⟩ := hs.rename hσ hn.1
    exact .doB Γ₂ Δ₂ _ _ t ε₁ ε₂ hs' (hf.rename hΔ hn.2)
  | .ctor _ c ci ts hc hl hs => .ctor _ c ci ts hc hl hs
  | .matchE _ scrut arms ts es r ea hs hne hr ha => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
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
    (h : ArmsTyR T Γ ts arms acc eff r ε) {P : String → Bool} {σ : List (String × Expr)}
    (hσ : RenLk P σ Γ Γ₂) (hn : Expr.BindOkArms P arms = true) :
    ArmsTyR T Γ₂ ts (Expr.substArms σ arms) acc eff r ε :=
  match h with
  | .nil _ ts r ε => .nil _ ts r ε
  | .first _ ts p e arms eff r ε bs t ef hp hnd hb ha => by
    simp only [Expr.BindOkArms, Bool.and_eq_true] at hn
    exact .first _ ts p _ _ eff r ε bs t ef hp hnd (hb.rename (hσ.arm hp hn.1.1) hn.1.2)
      (ha.rename hσ hn.2)
  | .next _ ts p e arms a eff r ε bs t a' ef hp hnd hb hs hj ha => by
    simp only [Expr.BindOkArms, Bool.and_eq_true] at hn
    exact .next _ ts p _ _ a eff r ε bs t a' ef hp hnd (hb.rename (hσ.arm hp hn.1.1) hn.1.2) hs hj
      (ha.rename hσ hn.2)

/-- Renaming for a list of typings. -/
theorem HasExprsR.rename {T : Table} {Γ Γ₂ : Ctx} {es : List Expr} {ts : List Ty} {ε : Eff}
    (h : HasExprsR T Γ es ts ε) {P : String → Bool} {σ : List (String × Expr)}
    (hσ : RenLk P σ Γ Γ₂) (hn : Expr.BindOkList P es = true) :
    HasExprsR T Γ₂ (Expr.substList σ es) ts ε :=
  match h with
  | .nil _ => .nil _
  | .cons _ e es t ts ε₁ ε₂ he hes => by
    simp only [Expr.BindOkList, Bool.and_eq_true] at hn
    exact .cons _ _ _ t ts ε₁ ε₂ (he.rename hσ hn.1) (hes.rename hσ hn.2)

/-- Renaming for `do` steps: the output context is renamed along, and the names the steps bind
shadow the substitution for what follows. -/
theorem HasStepsR.rename {T : Table} {Γ Δ Γ₂ : Ctx} {steps : List Step} {ε : Eff}
    (h : HasStepsR T Γ steps Δ ε) {P : String → Bool} {σ : List (String × Expr)}
    (hσ : RenLk P σ Γ Γ₂) (hn : Expr.BindOkSteps P steps = true) :
    ∃ Δ₂, HasStepsR T Γ₂ (Expr.substSteps σ steps) Δ₂ ε ∧
      RenLk P (dropNames σ (stepBound [] steps)) Δ Δ₂ :=
  match h with
  | .nil _ => ⟨Γ₂, .nil _, hσ.congr fun y => by simp [lookup_dropNames, stepBound]⟩
  | .letS _ Δ x rhs rest t ε hr hs => by
    simp only [Expr.BindOkSteps, Bool.and_eq_true] at hn
    obtain ⟨Δ₂, hs', hΔ⟩ := hs.rename (hσ.bind hn.1.1 (.local t)) hn.2
    refine ⟨Δ₂, .letS _ Δ₂ x _ _ t ε (hr.rename hσ hn.1.2) hs', hΔ.congr fun y => ?_⟩
    simp only [lookup_dropNames, stepBound, mem_stepBound y rest [x], List.mem_singleton]
    by_cases hyx : y = x <;> by_cases hy : y ∈ stepBound [] rest <;> simp [hyx, hy]
  | .exprS _ Δ e rest t ε₁ ε₂ he hs => by
    simp only [Expr.BindOkSteps, Bool.and_eq_true] at hn
    obtain ⟨Δ₂, hs', hΔ⟩ := hs.rename hσ hn.2
    exact ⟨Δ₂, .exprS _ Δ₂ _ _ t ε₁ ε₂ (he.rename hσ hn.1) hs', hΔ⟩
end

/-! ### Weakening -/

/-- A term typed under `Γ` is typed under a context that binds every name at least as generally:
renaming by the empty substitution, which has no target for a binder to capture. -/
theorem HasTypeR.weaken {T : Table} {Γ Γ' : Ctx} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hw : ∀ x, LookupLe Γ Γ' x x) : HasTypeR T Γ' e t ε := by
  have := h.rename (P := fun _ => true) (σ := [])
    ⟨fun x _ => hw x, fun x e he => by simp [List.lookup] at he⟩ (Expr.bindOk_true e)
  rwa [Expr.subst_nil] at this

/-! ### Resolving top-level names -/

/-- `Expr.resolve gs bd` between `Γ` and `Γ'`: a name of `gs` that `bd` does not bind is read at
`@name` in `Γ'` (its top-level binding), every other name where it was. `gs` are the program's
top-level names, `bd` the names bound at this point. -/
def RenOk (gs bd : List String) (Γ Γ' : Ctx) : Prop :=
  (∀ x, (x ∈ bd ∨ x ∉ gs) → LookupLe Γ Γ' x x) ∧
  (∀ x, x ∉ bd → x ∈ gs → LookupLe Γ Γ' x ("@" ++ x))

theorem noAtName_at (x : String) : noAtName ("@" ++ x) = false := by
  simp [noAtName]

/-- `RenOk` makes `Expr.resolve`'s substitution a renaming to `@` names. -/
theorem RenOk.renLk {gs bd : List String} {Γ Γ' : Ctx} (h : RenOk gs bd Γ Γ') :
    RenLk noAtName (dropNames (gs.map fun g => (g, Expr.var ("@" ++ g))) bd) Γ Γ' := by
  generalize hσ : dropNames (gs.map fun g => (g, Expr.var ("@" ++ g))) bd = σ
  have key : ∀ x, ((x ∈ bd ∨ x ∉ gs) ∧ σ.lookup x = none) ∨
      ((x ∉ bd ∧ x ∈ gs) ∧ σ.lookup x = some (.var ("@" ++ x))) := fun x => by
    rw [← hσ, lookup_dropNames, lookup_map_self]
    by_cases hb : x ∈ bd <;> by_cases hg : x ∈ gs <;> simp [hb, hg]
  refine ⟨fun x hx => ?_, fun x e hx => ?_⟩
  · rcases key x with ⟨hc, _⟩ | ⟨_, hs⟩
    · exact h.1 x hc
    · rw [hs] at hx
      cases hx
  · rcases key x with ⟨_, hn⟩ | ⟨⟨hb, hg⟩, hs⟩
    · rw [hn] at hx
      cases hx
    · rw [hs] at hx
      cases hx
      exact ⟨_, rfl, noAtName_at x, h.2 x hb hg⟩

/-- The bridge from a checked source term to the run-time term: a typing under `Γ` gives one of
`Expr.resolve gs bd e` under `Γ'`, where `Γ'` reads each top-level name at its `@` key. The term's
binders must not start with `@`; its variables are unrestricted. -/
theorem HasTypeR.resolve {T : Table} {Γ Γ' : Ctx} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) {gs bd : List String} (hr : RenOk gs bd Γ Γ')
    (hn : e.BindNoAt = true) : HasTypeR T Γ' (e.resolve gs bd) t ε :=
  h.rename hr.renLk hn

/-- `HasTypeR.resolve` for a term with no `@` at all, the case of a checked program. -/
theorem HasTypeR.resolve_noAt {T : Table} {Γ Γ' : Ctx} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) {gs bd : List String} (hr : RenOk gs bd Γ Γ')
    (hn : e.NoAt = true) : HasTypeR T Γ' (e.resolve gs bd) t ε :=
  h.resolve hr (Expr.bindOk_of_noAt e hn)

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

/-- `HasType.toR`: a source derivation, here of `!true`, is a run-time one. -/
example (T : Table) (Γ : Ctx) : HasTypeR T Γ (.notE (.bool true)) .bool .pure :=
  (HasType.notE Γ _ .pure (.bool Γ true)).toR

/-- A named `fn` of arity 2 given one argument: no `ArityOk`, typed as the rest of its arrow. -/
example (T : Table) :
    HasTypeR T [("@f", .fn 2 ⟨0, .arr [.int, .int] .int .pure⟩)] (.app (.var "@f") [.int 1])
      (.arr [.int] .int .pure) .pure := by
  have hv : HasTypeR T [("@f", .fn 2 ⟨0, .arr [.int, .int] .int .pure⟩)] (.var "@f")
      (.arr [.int, .int] .int .pure) .pure :=
    .var _ _ _ _ rfl ⟨[], rfl, by simp, by simp [Ty.inst, mkArr, Ty.instList]⟩
  exact .app _ _ _ _ _ [.int] [.int] _ _ _ hv (Peel.rest _ _ _ 1 (by decide) (by decide))
    (.cons _ _ _ _ _ _ _ (.int _ 1) (.nil _)) (.cons _ _ _ _ (.int) (.nil))

/-- A constructor in callee position, `P` of two fields given one: `HasType` refuses it
(`ArityOk`), `HasTypeR` types it as the rest of the constructor's arrow. -/
example (T : Table) (ci : CtorInfo) (hc : T.ctor? "P" = some ci) (hn : ci.nparams = 0)
    (hs : ci.scheme.inst [] = .arr [.int, .int] (.adt "P" []) .pure) :
    HasTypeR T [] (.app (.ctor "P") [.int 1]) (.arr [.int] (.adt "P" []) .pure) .pure := by
  have hv : HasTypeR T [] (.ctor "P") (.arr [.int, .int] (.adt "P" []) .pure) .pure :=
    hs ▸ .ctor [] "P" ci [] hc hn.symm (by simp)
  exact .app _ _ _ _ _ [.int] [.int] _ _ _ hv (Peel.rest _ _ _ 1 (by decide) (by decide))
    (.cons _ _ _ _ _ _ _ (.int _ 1) (.nil _)) (.cons _ _ _ _ (.int) (.nil))

/-- `resolve`: the top-level name `g` becomes `@g`, and the term stays typed, now under the
context that keys `g`'s binding at `@g`. -/
example (T : Table) :
    Expr.resolve ["g"] [] (.app (.var "g") [.int 1]) = .app (.var "@g") [.int 1] ∧
    HasTypeR T [("@g", .fn 1 ⟨0, .arr [.int] .int .pure⟩)]
      (Expr.resolve ["g"] [] (.app (.var "g") [.int 1])) .int .pure := by
  refine ⟨rfl, ?_⟩
  have hv : HasTypeR T [("g", .fn 1 ⟨0, .arr [.int] .int .pure⟩)] (.var "g")
      (.arr [.int] .int .pure) .pure :=
    .var _ _ _ _ rfl ⟨[], rfl, by simp, by simp [Ty.inst, mkArr, Ty.instList]⟩
  have h : HasTypeR T [("g", .fn 1 ⟨0, .arr [.int] .int .pure⟩)] (.app (.var "g") [.int 1])
      .int .pure :=
    .app _ _ _ _ _ [.int] [.int] _ _ _ hv (Peel.exact [.int] .int .pure)
      (.cons _ _ _ _ _ _ _ (.int _ 1) (.nil _)) (.cons _ _ _ _ (.int) (.nil))
  refine h.resolve (gs := ["g"]) (bd := []) ⟨fun x hx b hb => ?_, fun x _ hg => ?_⟩ rfl
  · by_cases hxg : x = "g"
    · subst hxg
      simp at hx
    · have : (x == "g") = false := by simpa using hxg
      simp [List.lookup, this] at hb
  · obtain rfl : x = "g" := by simpa using hg
    intro b hb
    exact ⟨b, hb, Binding.Le.refl _⟩

/-- `sub`: a pure value is used where an `!{IO}` slot of the same shape is wanted. -/
example (T : Table) (Γ : Ctx) :
    HasTypeR T Γ (.lam "x" none (.var "x")) (.arr [.int] .int .io) .pure := by
  refine .sub _ _ (mkArr [.int] .int .pure) _ .pure .pure
    (.lam _ _ _ _ .int .int .pure (by simp [LamParam, Ty.Solved, Ty.ok])
      (.var _ _ (.local .int) _ (by simp [List.lookup]) rfl)) ?_ rfl rfl
  refine .arr _ _ _ _ _ _ .pure .io (by simp [mkArr, Ty.uncons]) (by simp [Ty.uncons])
    .int (by decide) .int

/-- What `sub` cannot do: an effect is never lowered (`ε.le ε' = true` is its premise), so an
`!{IO}` effect is not below pure, and a callback that performs `IO` does not flow into a slot
that wants a pure one. -/
example (V : VTab) :
    Eff.le .io .pure = false ∧ ¬ Flows V (.arr [.int] .int .io) (.arr [.int] .int .pure) := by
  refine ⟨rfl, fun h => ?_⟩
  cases h with
  | arr _ _ pa pe ra re ea ee h1 h2 _ hle _ =>
    simp [Ty.uncons] at h1 h2
    obtain ⟨-, rfl, -⟩ := h1
    obtain ⟨-, rfl, -⟩ := h2
    simp [Eff.le] at hle

end SproutCore.Judgment
