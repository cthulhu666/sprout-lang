import SproutCore.RtTyping

/-!
# Substitution under run-time typing (docs/lean-model-v0.md §9 2d-4c)

A call of a `fn` takes a body typed at its own skolems, once, to a term typed at the call's types
(preservation, 2d-5). Three substitutions do it, in this order: `Expr.resolve` on the source body,
at skolems (`HasTypeR.resolve`, `RtTyping.lean`; it needs `entryIn_le_entryOut`, a monomorphic
group entry against its scheme, which is why it comes first); then skolem substitution to the
types the call picks; then value substitution of the arguments. The run-time context `Γg` after
`resolve` is closed (every binding a skolem-free scheme), so skolem substitution leaves it alone.

* **Skolem substitution.** `Binding.skSubst` and `Ctx.skSubst` apply `Ty.skSubst`
  (`SkolemSubst.lean`) to a context, scheme bodies too, so the main lemma has no premise on the
  context but `CtxOk` (`Peel.skSubst` needs a solved callee). `Binding.Inst.skSubst`,
  `Ctx.lookup_skSubst`, `bindParams_skSubst`, `LamParam.skSubst`, `Join.skSubst` and
  `PatOk.skSubst` carry the pieces through; a constructor's fields have no skolem
  (`Ty.noSk_of_skLt_zero`), so they instantiate at the substituted arguments. `HasTypeR.skSubst`
  (with `ArmsTyR`, `HasExprsR`, `HasStepsR`) is the typing under it. `Ctx.Closed` and
  `HasTypeR.skSubst_closed` bring it back: a body typed at skolems under `bindParams Γg bs` is
  typed at the substituted types under `bindParams Γg (substituted bs)`, over the same `Γg`.
* **Value substitution.** `SubOk` is the invariant of `Expr.subst` of closed values: a name the
  substitution leaves is bound as well after it; a name it maps has a value pure at each type the
  name is used at, in the global context `Γg`; `Γg` is bound as well in the new context and holds
  only names the binder predicate `P` rejects, so no binder captures a name a value uses. It has
  the same four combinators as `RenLk` (`congr`, `bind`, `bindParams`, `arm`). `HasTypeR.subst`
  (with `ArmsTyR`, `HasExprsR`, `HasStepsR`) is the typing under it; `Expr.bindOk_subst` says a
  reduct keeps `Expr.BindNoAt`. `HasTypeR.subst1` is one variable (`lam`, `let`, `do` `let`);
  `HasTypeR.substParams` is a call of a `fn`, last name wins on both sides.
* Not here, in `RtInversion.lean` (2d-5a): that a value typed at an effect is typed pure at its
  type, and substitution into a `match` arm (`Pat.bind` against `PatOk`).
-/

namespace SproutCore

open Judgment

/-! ### Skolem-free types -/

mutual
/-- A type with no skolem in it (`SkLt 0`) is skolem-free: a table type is. -/
theorem Ty.noSk_of_skLt_zero : ∀ t : Ty, t.SkLt 0 → t.noSk = true
  | .named _, _ => rfl
  | .mv _, _ => rfl
  | .gen _, _ => rfl
  | .skolem k, h => absurd (Ty.SkLt_skolem.mp h) (Nat.not_lt_zero _)
  | .int, _ => rfl
  | .bool, _ => rfl
  | .str, _ => rfl
  | .unit, _ => rfl
  | .tup ts, h => Ty.noSkList_of_skLt_zero ts (Ty.SkLt_tup.mp h)
  | .arr ps r e, h => by
    obtain ⟨h1, h2⟩ := Ty.SkLt_arr.mp h
    simp only [Ty.noSk, Bool.and_eq_true]
    exact ⟨Ty.noSkList_of_skLt_zero ps h1, Ty.noSk_of_skLt_zero r h2⟩
  | .adt _ ts, h => Ty.noSkList_of_skLt_zero ts (Ty.SkLt_adt.mp h)

/-- `Ty.noSk_of_skLt_zero`, pointwise. -/
theorem Ty.noSkList_of_skLt_zero :
    ∀ ts : List Ty, (∀ t ∈ ts, t.SkLt 0) → Ty.noSkList ts = true
  | [], _ => rfl
  | t :: ts, h => by
    simp only [Ty.noSkList, Bool.and_eq_true]
    exact ⟨Ty.noSk_of_skLt_zero t (h t (List.mem_cons_self ..)),
      Ty.noSkList_of_skLt_zero ts fun u hu => h u (List.mem_cons_of_mem _ hu)⟩
end

/-! ### Substituting under instantiation -/

/-- Substituting into a tuple substitutes each component. -/
theorem Ty.skSubst_tup (θ : Nat → Ty) (ts : List Ty) :
    Ty.skSubst θ (.tup ts) = .tup (ts.map (Ty.skSubst θ)) := by
  simp [Ty.skSubst, Ty.skSubstList_eq_map]

/-- Substituting into a declared type substitutes each argument. -/
theorem Ty.skSubst_adt (θ : Nat → Ty) (n : String) (ts : List Ty) :
    Ty.skSubst θ (.adt n ts) = .adt n (ts.map (Ty.skSubst θ)) := by
  simp [Ty.skSubst, Ty.skSubstList_eq_map]

mutual
/-- Substituting solved types for skolems commutes with instantiating `gen`s, whether or not the
body has skolems: a skolem is replaced by a solved type, which instantiation leaves alone. (With
no skolem in the body this is `Ty.skSubst_inst`, which needs no `hθ`.) -/
theorem Ty.skSubst_inst_gen {θ : Nat → Ty} (hθ : ∀ k, (θ k).ok 0 = true) (ts : List Ty) :
    ∀ t : Ty, (t.inst ts).skSubst θ = (t.skSubst θ).inst (ts.map (Ty.skSubst θ))
  | .named _ => rfl
  | .mv _ => rfl
  | .gen i => by
    simp only [Ty.inst]
    by_cases hi : i < ts.length <;> simp [List.getD_eq_getElem?_getD, hi, Ty.skSubst, Ty.inst]
  | .skolem k => by
    simp only [Ty.inst, Ty.skSubst]
    exact (Ty.inst_of_ok _ _ (hθ k)).symm
  | .int => rfl
  | .bool => rfl
  | .str => rfl
  | .unit => rfl
  | .tup us => by
    simp only [Ty.inst, Ty.skSubst]
    rw [Ty.skSubstList_inst_gen hθ ts us]
  | .arr ps r e => by
    simp only [Ty.inst]
    have h := Ty.skSubstList_inst_gen hθ ts ps
    simp only [Ty.skSubstList_eq_map, Ty.instList_eq_map] at h
    simp only [Ty.skSubst_mkArr, Ty.skSubst_arr, Ty.inst_mkArr, Ty.instList_eq_map, h,
      Ty.skSubst_inst_gen hθ ts r]
  | .adt n us => by
    simp only [Ty.inst, Ty.skSubst]
    rw [Ty.skSubstList_inst_gen hθ ts us]

/-- `Ty.skSubst_inst_gen`, pointwise. -/
theorem Ty.skSubstList_inst_gen {θ : Nat → Ty} (hθ : ∀ k, (θ k).ok 0 = true) (ts : List Ty) :
    ∀ us : List Ty, Ty.skSubstList θ (Ty.instList ts us) =
      Ty.instList (ts.map (Ty.skSubst θ)) (Ty.skSubstList θ us)
  | [] => rfl
  | u :: us => by
    simp only [Ty.instList, Ty.skSubstList]
    rw [Ty.skSubst_inst_gen hθ ts u, Ty.skSubstList_inst_gen hθ ts us]
end

namespace Judgment

/-! ### Substituting in contexts -/

/-- A binding with its types substituted: a local's, a scheme's body (the parameter count stays). -/
def Binding.skSubst (θ : Nat → Ty) : Binding → Binding
  | .local t => .local (t.skSubst θ)
  | .val s => .val ⟨s.n, s.t.skSubst θ⟩
  | .fn k s => .fn k ⟨s.n, s.t.skSubst θ⟩

/-- A context with every binding's types substituted. -/
def Ctx.skSubst (θ : Nat → Ty) (Γ : Ctx) : Ctx :=
  Γ.map fun p => (p.1, p.2.skSubst θ)

/-- A binding's uses, substituted, are the substituted binding's uses. -/
theorem Binding.Inst.skSubst {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved) {b : Binding} {t : Ty}
    (h : b.Inst t) : (b.skSubst θ).Inst (t.skSubst θ) := by
  cases b with
  | «local» u =>
    cases h
    rfl
  | val s =>
    obtain ⟨ts, hl, hts, rfl⟩ := h
    refine ⟨ts.map (Ty.skSubst θ), by simpa using hl, fun u hu => ?_, ?_⟩
    · obtain ⟨v, hv, rfl⟩ := List.mem_map.mp hu
      exact Ty.skSubst_solved hθ (hts v hv)
    · exact Ty.skSubst_inst_gen hθ ts s.t
  | fn k s =>
    obtain ⟨ts, hl, hts, rfl⟩ := h
    refine ⟨ts.map (Ty.skSubst θ), by simpa using hl, fun u hu => ?_, ?_⟩
    · obtain ⟨v, hv, rfl⟩ := List.mem_map.mp hu
      exact Ty.skSubst_solved hθ (hts v hv)
    · exact Ty.skSubst_inst_gen hθ ts s.t

/-- Looking a name up after substituting is substituting the lookup. -/
theorem Ctx.lookup_skSubst (θ : Nat → Ty) (Γ : Ctx) (x : String) :
    (Γ.skSubst θ).lookup x = (Γ.lookup x).map (Binding.skSubst θ) := by
  induction Γ with
  | nil => rfl
  | cons p Γ ih =>
    simp only [Ctx.skSubst, List.map_cons] at ih ⊢
    rw [List.lookup_cons, List.lookup_cons]
    cases (x == p.1) <;> simp [ih]

/-- Binding names at once commutes with substituting. -/
theorem bindParams_skSubst (θ : Nat → Ty) (bs : List (String × Ty)) :
    ∀ Γ : Ctx, (bindParams Γ bs).skSubst θ =
      bindParams (Γ.skSubst θ) (bs.map fun p => (p.1, p.2.skSubst θ)) := by
  induction bs with
  | nil => intro Γ; rfl
  | cons p bs ih =>
    intro Γ
    exact ih ((p.1, .local p.2) :: Γ)

/-- Substituting solved types keeps a context solved. -/
theorem CtxOk.skSubst {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved) {Γ : Ctx} (h : CtxOk Γ) :
    CtxOk (Γ.skSubst θ) := fun x b hb => by
  rw [Ctx.lookup_skSubst] at hb
  obtain ⟨b0, hb0, rfl⟩ := Option.map_eq_some_iff.mp hb
  have := h x b0 hb0
  cases b0 with
  | «local» t => exact Ty.skSubst_solved hθ this
  | val s => exact Ty.skSubst_ok hθ _ this
  | fn k s => exact Ty.skSubst_ok hθ _ this

/-- A lambda parameter's type is solved. -/
theorem LamParam.solved {T : Table} {ann : Option Ty} {pt : Ty} (h : LamParam T ann pt) :
    pt.Solved := by
  cases ann with
  | none => exact h
  | some a => exact Ty.elab_ok (n := 0) (σ := fun _ => .unit) (fun _ => rfl) a pt h.2

/-- A lambda parameter's type survives substituting solved types: an annotation has no skolem. -/
theorem LamParam.skSubst {T : Table} {θ : Nat → Ty} {ann : Option Ty} {pt : Ty}
    (hθ : ∀ k, (θ k).Solved) (h : LamParam T ann pt) : LamParam T ann (pt.skSubst θ) := by
  cases ann with
  | none => exact Ty.skSubst_solved hθ h
  | some a =>
    obtain ⟨h1, h2⟩ := h
    have hok := Ty.elab_ok (n := 0) (σ := fun _ => .unit) (fun _ => rfl) a pt h2
    rw [Ty.elab_skSubst (fun _ => rfl) h2 θ hok]
    exact ⟨h1, h2⟩

/-- A join survives substituting solved types. -/
theorem Join.skSubst {V : VTab} {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved) {a b r : Ty}
    (h : Join V a b r) : Join V (a.skSubst θ) (b.skSubst θ) (r.skSubst θ) := by
  cases h with
  | mk h1 h2 => exact .mk _ _ _ (Flows.skSubst hθ h1) (Flows.skSubst hθ h2)

mutual
/-- A pattern's typing survives substituting solved types for skolems; the bindings are
substituted. A constructor's fields have no skolem, so they instantiate at the substituted
arguments. -/
theorem PatOk.skSubst {T : Table} (hT : T.WF) {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved)
    {p : Pat} {t : Ty} {bs : List (String × Ty)} (h : PatOk T p t bs) :
    PatOk T p (t.skSubst θ) (bs.map fun q => (q.1, q.2.skSubst θ)) :=
  match h with
  | .wild _ => .wild _
  | .var x _ => .var x _
  | .int n _ hf => .int n _ (Flows.skSubst hθ hf)
  | .bool b _ hf => .bool b _ (Flows.skSubst hθ hf)
  | .str s _ hf => .str s _ (Flows.skSubst hθ hf)
  | .unit _ hf => .unit _ (Flows.skSubst hθ hf)
  | .tup ps _ ms bs hms hf hps => by
    refine .tup ps _ (ms.map (Ty.skSubst θ)) _ (fun m hm => ?_) ?_ (hps.skSubst hT hθ)
    · obtain ⟨u, hu, rfl⟩ := List.mem_map.mp hm
      exact Ty.skSubst_solved hθ (hms u hu)
    · have := Flows.skSubst hθ hf
      rwa [Ty.skSubst_tup] at this
  | .ctor c ps _ ci ms bs hc hl hl2 hms hf hps => by
    refine .ctor c ps _ ci (ms.map (Ty.skSubst θ)) _ hc hl (by simpa using hl2)
      (fun m hm => ?_) ?_ ?_
    · obtain ⟨u, hu, rfl⟩ := List.mem_map.mp hm
      exact Ty.skSubst_solved hθ (hms u hu)
    · have := Flows.skSubst hθ hf
      rwa [Ty.skSubst_adt] at this
    · have := hps.skSubst hT hθ
      have heq : (ci.fields.map (·.inst ms)).map (Ty.skSubst θ) =
          ci.fields.map (·.inst (ms.map (Ty.skSubst θ))) := by
        rw [List.map_map]
        refine List.map_congr_left fun f hf => ?_
        exact Ty.skSubst_inst θ ms f (Ty.noSk_of_skLt_zero f
          (hT.fields ci (List.mem_of_find?_eq_some hc) f hf).sk)
      rwa [heq] at this

/-- `PatOk.skSubst`, for a list of patterns. -/
theorem PatsOk.skSubst {T : Table} (hT : T.WF) {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved)
    {ps : List Pat} {ts : List Ty} {bs : List (String × Ty)} (h : PatsOk T ps ts bs) :
    PatsOk T ps (ts.map (Ty.skSubst θ)) (bs.map fun q => (q.1, q.2.skSubst θ)) :=
  match h with
  | .nil => .nil
  | .cons p ps t ts b bs hp hps => by
    rw [List.map_append]
    exact .cons p ps _ _ _ _ (hp.skSubst hT hθ) (hps.skSubst hT hθ)
end

mutual
/-- Typing survives substituting solved types for skolems: through every rule, in a solved
context. The context is substituted along, its schemes too. -/
theorem HasTypeR.skSubst {T : Table} (hT : T.WF) {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved)
    {Γ : Ctx} {e : Expr} {t : Ty} {ε : Eff} (h : HasTypeR T Γ e t ε) (hΓ : CtxOk Γ) :
    HasTypeR T (Γ.skSubst θ) e (t.skSubst θ) ε :=
  match h with
  | .var _ x b t hl hi => by
    refine .var _ x (b.skSubst θ) _ ?_ (hi.skSubst hθ)
    rw [Ctx.lookup_skSubst, hl]
    rfl
  | .int _ n => .int _ n
  | .bool _ b => .bool _ b
  | .str _ s => .str _ s
  | .unit _ => .unit _
  | .lam _ x ann body pt tb eb hp hb => by
    have hpt := hp.solved
    have := hb.skSubst hT hθ (hΓ.cons x (b := .local pt) hpt)
    rw [Ty.skSubst_mkArr]
    exact .lam _ x ann body (pt.skSubst θ) (tb.skSubst θ) eb (hp.skSubst hθ) this
  | .app _ f args tf ef ts ss res ce εa hf hp ha hfl =>
    .app _ f args _ ef (ts.map (Ty.skSubst θ)) (ss.map (Ty.skSubst θ)) _ ce εa
      (hf.skSubst hT hθ hΓ) (Peel.skSubst hθ hp (hf.solved hT hΓ)) (ha.skSubst hT hθ hΓ)
      (FlowsAll.skSubst hθ hfl)
  | .letIn _ x rhs body t tb eb hr hb =>
    .letIn _ x rhs body _ _ eb (hr.skSubst hT hθ hΓ)
      (hb.skSubst hT hθ (hΓ.cons x (b := .local t) (hr.solved hT hΓ)))
  | .ite _ c a b ec ea eb ta tb r hc ha hb hr hj =>
    .ite _ c a b ec ea eb _ _ _ (hc.skSubst hT hθ hΓ) (ha.skSubst hT hθ hΓ)
      (hb.skSubst hT hθ hΓ) (Ty.skSubst_solved hθ hr) (hj.skSubst hθ)
  | .tup _ es ts ε hes => by
    rw [Ty.skSubst_tup]
    exact .tup _ es _ ε (hes.skSubst hT hθ hΓ)
  | .notE _ e ε he => .notE _ e ε (he.skSubst hT hθ hΓ)
  | .doB _ Δ steps final t ε₁ ε₂ hs hf =>
    .doB _ (Δ.skSubst θ) steps final _ ε₁ ε₂ (hs.skSubst hT hθ hΓ)
      (hf.skSubst hT hθ (hs.solved hT hΓ))
  | .ctor _ c ci ts hc hl hs => by
    have hns := Ty.noSk_of_skLt_zero _ (hT.ctor_scheme hc).sk
    rw [Ty.skSubst_inst θ ts _ hns]
    refine .ctor _ c ci (ts.map (Ty.skSubst θ)) hc (by simpa using hl) fun u hu => ?_
    obtain ⟨v, hv, rfl⟩ := List.mem_map.mp hu
    exact Ty.skSubst_solved hθ (hs v hv)
  | .matchE _ scrut arms ts es r ea hs hne hr ha =>
    .matchE _ scrut arms _ es _ ea (hs.skSubst hT hθ hΓ) hne (Ty.skSubst_solved hθ hr)
      (ha.skSubst hT hθ hΓ (hs.solved hT hΓ))
  | .sub _ e t t' ε ε' he hf hs hε =>
    .sub _ e _ _ ε ε' (he.skSubst hT hθ hΓ) (Flows.skSubst hθ hf) (Ty.skSubst_solved hθ hs) hε

/-- Substituting for the branch fold: each branch's bindings are substituted, and the type so far
and the result with them. -/
theorem ArmsTyR.skSubst {T : Table} (hT : T.WF) {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved)
    {Γ : Ctx} {ts : Ty} {arms : List (Pat × Expr)} {acc : Option Ty} {eff : Eff} {r : Ty}
    {ε : Eff} (h : ArmsTyR T Γ ts arms acc eff r ε) (hΓ : CtxOk Γ) (hts : ts.Solved) :
    ArmsTyR T (Γ.skSubst θ) (ts.skSubst θ) arms (acc.map (Ty.skSubst θ)) eff (r.skSubst θ) ε :=
  match h with
  | .nil _ ts r ε => .nil _ _ _ ε
  | .first _ ts p e arms eff r ε bs t ef hp hnd hb ha => by
    have hb' := hb.skSubst hT hθ (hΓ.bindParams bs (hp.solved hT hts))
    rw [bindParams_skSubst] at hb'
    exact .first _ _ p e arms eff _ ε _ _ ef (hp.skSubst hT hθ) hnd hb'
      (ha.skSubst hT hθ hΓ hts)
  | .next _ ts p e arms a eff r ε bs t a' ef hp hnd hb hs hj ha => by
    have hb' := hb.skSubst hT hθ (hΓ.bindParams bs (hp.solved hT hts))
    rw [bindParams_skSubst] at hb'
    exact .next _ _ p e arms _ eff _ ε _ _ _ ef (hp.skSubst hT hθ) hnd hb'
      (Ty.skSubst_solved hθ hs) (hj.skSubst hθ) (ha.skSubst hT hθ hΓ hts)

/-- Substituting for a list of typings. -/
theorem HasExprsR.skSubst {T : Table} (hT : T.WF) {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved)
    {Γ : Ctx} {es : List Expr} {ts : List Ty} {ε : Eff} (h : HasExprsR T Γ es ts ε)
    (hΓ : CtxOk Γ) : HasExprsR T (Γ.skSubst θ) es (ts.map (Ty.skSubst θ)) ε :=
  match h with
  | .nil _ => .nil _
  | .cons _ e es t ts ε₁ ε₂ he hes =>
    .cons _ e es _ _ ε₁ ε₂ (he.skSubst hT hθ hΓ) (hes.skSubst hT hθ hΓ)

/-- Substituting for `do` steps: the output context is substituted along. -/
theorem HasStepsR.skSubst {T : Table} (hT : T.WF) {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved)
    {Γ Δ : Ctx} {steps : List Step} {ε : Eff} (h : HasStepsR T Γ steps Δ ε) (hΓ : CtxOk Γ) :
    HasStepsR T (Γ.skSubst θ) steps (Δ.skSubst θ) ε :=
  match h with
  | .nil _ => .nil _
  | .letS _ Δ x rhs rest t ε hr hs =>
    .letS _ (Δ.skSubst θ) x rhs rest _ ε (hr.skSubst hT hθ hΓ)
      (hs.skSubst hT hθ (hΓ.cons x (b := .local t) (hr.solved hT hΓ)))
  | .exprS _ Δ e rest _ ε₁ ε₂ he hs =>
    .exprS _ (Δ.skSubst θ) e rest _ ε₁ ε₂ (he.skSubst hT hθ hΓ) (hs.skSubst hT hθ hΓ)
end

/-! ### Closed contexts -/

/-- Every binding is a skolem-free scheme in range (a `val` or a `fn`): the run-time context of a
program, top-level names only. Substituting leaves it alone. -/
def Ctx.Closed (Γ : Ctx) : Prop :=
  ∀ x b, Γ.lookup x = some b →
    ∃ k s, (b = .val s ∨ b = .fn k s) ∧ s.t.noSk = true ∧ s.t.ok s.n = true

/-- A closed context is solved. -/
theorem Ctx.Closed.ctxOk {Γ : Ctx} (h : Γ.Closed) : CtxOk Γ := fun x b hb => by
  obtain ⟨k, s, hb', -, hok⟩ := h x b hb
  rcases hb' with rfl | rfl <;> exact hok

/-- A closed scheme's binding is fixed by every substitution. -/
theorem Binding.skSubst_of_closed {θ : Nat → Ty} {b : Binding} {k : Nat} {s : Scheme}
    (hb : b = .val s ∨ b = .fn k s) (hs : s.t.noSk = true) (hok : s.t.ok s.n = true) :
    b.skSubst θ = b := by
  rcases hb with rfl | rfl <;> simp [Binding.skSubst, Ty.skSubst_of_noSk θ s.t hs hok]

/-- A closed context binds each name as well as its substituted self. -/
theorem Ctx.skSubst_closed {θ : Nat → Ty} {Γ : Ctx} (h : Γ.Closed) :
    ∀ x, LookupLe (Γ.skSubst θ) Γ x x := fun x b hb => by
  rw [Ctx.lookup_skSubst] at hb
  obtain ⟨b0, hb0, rfl⟩ := Option.map_eq_some_iff.mp hb
  obtain ⟨k, s, hb', hs, hok⟩ := h x b0 hb0
  rw [Binding.skSubst_of_closed hb' hs hok]
  exact ⟨b0, hb0, Binding.Le.refl _⟩

/-- A binder both contexts share keeps `LookupLe` at every name. -/
theorem LookupLe.cons_all {Γ Γ' : Ctx} (h : ∀ y, LookupLe Γ Γ' y y) (x : String) (b : Binding) :
    ∀ y, LookupLe ((x, b) :: Γ) ((x, b) :: Γ') y y := fun y => by
  by_cases hyx : y = x
  · subst hyx
    exact LookupLe.cons_eq Γ Γ' y b
  · exact LookupLe.cons_ne b (h y) hyx hyx

/-- Locals both contexts share, bound by `bindParams`, keep `LookupLe` at every name. -/
theorem LookupLe.bindParams {Γ Γ' : Ctx} (h : ∀ y, LookupLe Γ Γ' y y)
    (bs : List (String × Ty)) : ∀ y, LookupLe (bindParams Γ bs) (bindParams Γ' bs) y y := by
  induction bs generalizing Γ Γ' with
  | nil => exact h
  | cons p bs ih => exact ih (LookupLe.cons_all h p.1 (.local p.2))

/-- Over a closed context, substituting the locals bound on top of it is binding the substituted
locals: the context itself returns unchanged (`Ctx.skSubst_closed`). -/
theorem Ctx.skSubst_closed_bindParams {θ : Nat → Ty} {Γ : Ctx} (h : Γ.Closed)
    (bs : List (String × Ty)) :
    ∀ y, LookupLe ((bindParams Γ bs).skSubst θ)
      (bindParams Γ (bs.map fun p => (p.1, p.2.skSubst θ))) y y := by
  rw [bindParams_skSubst]
  exact LookupLe.bindParams (Ctx.skSubst_closed h) _

/-- A body typed at skolems under its parameters over a closed context is typed at the substituted
types under the substituted parameters, over the same context: what a polymorphic `fn` body needs
at a call (`HasTypeR.substParams` then puts the arguments in). -/
theorem HasTypeR.skSubst_closed {T : Table} (hT : T.WF) {θ : Nat → Ty}
    (hθ : ∀ k, (θ k).Solved) {Γg : Ctx} (hg : Γg.Closed) {bs : List (String × Ty)}
    (hbs : ∀ p ∈ bs, p.2.Solved) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T (bindParams Γg bs) e t ε) :
    HasTypeR T (bindParams Γg (bs.map fun p => (p.1, p.2.skSubst θ))) e (t.skSubst θ) ε :=
  (h.skSubst hT hθ (hg.ctxOk.bindParams bs hbs)).weaken (Ctx.skSubst_closed_bindParams hg bs)

/-! ### Substituting values -/

/-- The key of a binding the context holds is in the context. -/
theorem Ctx.mem_of_lookup {Γ : Ctx} {x : String} {b : Binding} (h : Γ.lookup x = some b) :
    (x, b) ∈ Γ := by
  obtain ⟨l₁, l₂, hΓ, -⟩ := List.lookup_eq_some_iff.mp h
  rw [hΓ]
  simp

/-- `σ` puts values in for names, under binders `P` accepts: a name it leaves alone is bound as
well in `Γ'` as in `Γ`; a name it maps has a value that is pure at each type `Γ` uses the name at,
in `Γg`; `Γ'` binds every name of `Γg` as well as `Γg` does, and `Γg` holds only names `P` rejects,
so no binder captures a name a value uses. -/
def SubOk (T : Table) (P : String → Bool) (Γg : Ctx) (σ : List (String × Expr)) (Γ Γ' : Ctx) :
    Prop :=
  (∀ x, σ.lookup x = none → LookupLe Γ Γ' x x) ∧
  (∀ x v, σ.lookup x = some v → ∀ b t, Γ.lookup x = some b → b.Inst t →
    HasTypeR T Γg v t .pure) ∧
  (∀ y, LookupLe Γg Γ' y y) ∧
  (∀ p ∈ Γg, P p.1 = false)

/-- A substitution with the same lookup substitutes alike. -/
theorem SubOk.congr {T : Table} {P : String → Bool} {Γg : Ctx} {σ σ' : List (String × Expr)}
    {Γ Γ' : Ctx} (h : SubOk T P Γg σ Γ Γ') (he : ∀ y, σ.lookup y = σ'.lookup y) :
    SubOk T P Γg σ' Γ Γ' :=
  ⟨fun x hx => h.1 x (by rw [he]; exact hx),
    fun x v hx => h.2.1 x v (by rw [he]; exact hx), h.2.2.1, h.2.2.2⟩

/-- A binder `P` accepts keeps the substitution; the name it binds is no longer substituted. -/
theorem SubOk.bind {T : Table} {P : String → Bool} {Γg : Ctx} {σ : List (String × Expr)}
    {Γ Γ' : Ctx} (h : SubOk T P Γg σ Γ Γ') {x : String} (hx : P x = true) (b : Binding) :
    SubOk T P Γg (dropNames σ [x]) ((x, b) :: Γ) ((x, b) :: Γ') := by
  obtain ⟨h1, h2, h3, h4⟩ := h
  refine ⟨fun y hy => ?_, fun y v hy b' t hl hi => ?_, fun y b' hb' => ?_, h4⟩
  · by_cases hyx : y = x
    · subst hyx
      exact LookupLe.cons_eq Γ Γ' y b
    · rw [lookup_dropNames] at hy
      simp only [List.mem_singleton, hyx, ite_false] at hy
      exact LookupLe.cons_ne b (h1 y hy) hyx hyx
  · rw [lookup_dropNames] at hy
    by_cases hyx : y = x
    · simp [hyx] at hy
    · simp only [List.mem_singleton, hyx, ite_false] at hy
      rw [List.lookup_cons, show (y == x) = false by simpa using hyx] at hl
      exact h2 y v hy b' t hl hi
  · have hyx : y ≠ x := by
      intro e
      have := h4 (y, b') (Ctx.mem_of_lookup hb')
      rw [e, hx] at this
      cases this
    obtain ⟨b'', hb'', hle⟩ := h3 y b' hb'
    exact ⟨b'', by rw [List.lookup_cons, show (y == x) = false by simpa using hyx]; exact hb'',
      hle⟩

/-- Binders `P` accepts, bound one after another by `bindParams`. -/
theorem SubOk.bindParams {T : Table} {P : String → Bool} {Γg : Ctx}
    {σ : List (String × Expr)} {Γ Γ' : Ctx} (h : SubOk T P Γg σ Γ Γ') (bs : List (String × Ty))
    (hn : ∀ p ∈ bs, P p.1 = true) :
    SubOk T P Γg (dropNames σ (bs.map (·.1))) (bindParams Γ bs) (bindParams Γ' bs) := by
  induction bs generalizing σ Γ Γ' with
  | nil =>
    refine SubOk.congr h fun y => ?_
    simp [lookup_dropNames]
  | cons p bs ih =>
    obtain ⟨x, t⟩ := p
    have h1 := ih (h.bind (hn (x, t) (List.mem_cons_self ..)) (.local t))
      (fun q hq => hn q (List.mem_cons_of_mem _ hq))
    refine SubOk.congr h1 fun y => ?_
    simp only [lookup_dropNames, List.map_cons, List.mem_cons]
    by_cases hyx : y = x <;> by_cases hy : y ∈ bs.map (·.1) <;> simp [hyx, hy]

/-- The substitution under a branch: its pattern's variables, which `P` accepts, shadow it. -/
theorem SubOk.arm {T : Table} {P : String → Bool} {Γg : Ctx} {σ : List (String × Expr)}
    {Γ Γ' : Ctx} (h : SubOk T P Γg σ Γ Γ') {p : Pat} {t : Ty} {bs : List (String × Ty)}
    (hp : PatOk T p t bs) (hn : p.vars.all P = true) :
    SubOk T P Γg (dropNames σ p.vars) (Judgment.bindParams Γ bs) (Judgment.bindParams Γ' bs) := by
  have hr := h.bindParams bs fun q hq =>
    List.all_eq_true.mp hn q.1 (hp.vars_eq ▸ List.mem_map_of_mem hq)
  rwa [hp.vars_eq] at hr

mutual
/-- Typing survives substituting values for variables: each value is pure at the types it is used
at, in the global context, and no binder of the term captures a name of that context. -/
theorem HasTypeR.subst {T : Table} {Γ Γ₂ Γg : Ctx} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) {P : String → Bool} {σ : List (String × Expr)}
    (hσ : SubOk T P Γg σ Γ Γ₂) (hn : e.BindOk P = true) : HasTypeR T Γ₂ (e.subst σ) t ε :=
  match h with
  | .var Γ x b t hl hi => by
    show HasTypeR T Γ₂ ((σ.lookup x).getD (.var x)) t .pure
    cases hlk : σ.lookup x with
    | none =>
      obtain ⟨b', hb', hle⟩ := hσ.1 x hlk b hl
      exact .var Γ₂ x b' t hb' (hle t hi)
    | some v => exact (hσ.2.1 x v hlk b t hl hi).weaken hσ.2.2.1
  | .int _ n => .int _ n
  | .bool _ b => .bool _ b
  | .str _ s => .str _ s
  | .unit _ => .unit _
  | .lam _ x ann body pt tb eb hp hb => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    exact .lam _ x ann _ pt tb eb hp (hb.subst (hσ.bind hn.1 (.local pt)) hn.2)
  | .app _ f args tf ef ts ss res ce εa hf hp ha hfl => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    exact .app _ _ _ tf ef ts ss res ce εa (hf.subst hσ hn.1)
      (by rw [Expr.substList_length]; exact hp) (ha.subst hσ hn.2) hfl
  | .letIn _ x rhs body t tb eb hr hb => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    exact .letIn _ x _ _ t tb eb (hr.subst hσ hn.1.2) (hb.subst (hσ.bind hn.1.1 (.local t)) hn.2)
  | .ite _ c a b ec ea eb ta tb r hc ha hb hr hj => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    exact .ite _ _ _ _ ec ea eb ta tb r (hc.subst hσ hn.1.1) (ha.subst hσ hn.1.2)
      (hb.subst hσ hn.2) hr hj
  | .tup _ es ts ε hes => .tup _ _ ts ε (hes.subst hσ hn)
  | .notE _ e ε he => .notE _ _ ε (he.subst hσ hn)
  | .doB _ Δ steps final t ε₁ ε₂ hs hf => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    obtain ⟨Δ₂, hs', hΔ⟩ := hs.subst hσ hn.1
    exact .doB Γ₂ Δ₂ _ _ t ε₁ ε₂ hs' (hf.subst hΔ hn.2)
  | .ctor _ c ci ts hc hl hs => .ctor _ c ci ts hc hl hs
  | .matchE _ scrut arms ts es r ea hs hne hr ha => by
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    refine .matchE _ _ _ ts es r ea (hs.subst hσ hn.1) ?_ hr (ha.subst hσ hn.2)
    intro hnil
    apply hne
    cases arms with
    | nil => rfl
    | cons a arms => simp [Expr.substArms] at hnil
  | .sub _ e t t' ε ε' he hf hs hε => .sub _ _ t t' ε ε' (he.subst hσ hn) hf hs hε

/-- Value substitution for the branch fold: a branch's names shadow the substitution. -/
theorem ArmsTyR.subst {T : Table} {Γ Γ₂ Γg : Ctx} {ts : Ty} {arms : List (Pat × Expr)}
    {acc : Option Ty} {eff : Eff} {r : Ty} {ε : Eff}
    (h : ArmsTyR T Γ ts arms acc eff r ε) {P : String → Bool} {σ : List (String × Expr)}
    (hσ : SubOk T P Γg σ Γ Γ₂) (hn : Expr.BindOkArms P arms = true) :
    ArmsTyR T Γ₂ ts (Expr.substArms σ arms) acc eff r ε :=
  match h with
  | .nil _ ts r ε => .nil _ ts r ε
  | .first _ ts p e arms eff r ε bs t ef hp hnd hb ha => by
    simp only [Expr.BindOkArms, Bool.and_eq_true] at hn
    exact .first _ ts p _ _ eff r ε bs t ef hp hnd (hb.subst (hσ.arm hp hn.1.1) hn.1.2)
      (ha.subst hσ hn.2)
  | .next _ ts p e arms a eff r ε bs t a' ef hp hnd hb hs hj ha => by
    simp only [Expr.BindOkArms, Bool.and_eq_true] at hn
    exact .next _ ts p _ _ a eff r ε bs t a' ef hp hnd (hb.subst (hσ.arm hp hn.1.1) hn.1.2) hs hj
      (ha.subst hσ hn.2)

/-- Value substitution for a list of typings. -/
theorem HasExprsR.subst {T : Table} {Γ Γ₂ Γg : Ctx} {es : List Expr} {ts : List Ty} {ε : Eff}
    (h : HasExprsR T Γ es ts ε) {P : String → Bool} {σ : List (String × Expr)}
    (hσ : SubOk T P Γg σ Γ Γ₂) (hn : Expr.BindOkList P es = true) :
    HasExprsR T Γ₂ (Expr.substList σ es) ts ε :=
  match h with
  | .nil _ => .nil _
  | .cons _ e es t ts ε₁ ε₂ he hes => by
    simp only [Expr.BindOkList, Bool.and_eq_true] at hn
    exact .cons _ _ _ t ts ε₁ ε₂ (he.subst hσ hn.1) (hes.subst hσ hn.2)

/-- Value substitution for `do` steps: the output context is carried along, and the names the
steps bind shadow the substitution for what follows. -/
theorem HasStepsR.subst {T : Table} {Γ Δ Γ₂ Γg : Ctx} {steps : List Step} {ε : Eff}
    (h : HasStepsR T Γ steps Δ ε) {P : String → Bool} {σ : List (String × Expr)}
    (hσ : SubOk T P Γg σ Γ Γ₂) (hn : Expr.BindOkSteps P steps = true) :
    ∃ Δ₂, HasStepsR T Γ₂ (Expr.substSteps σ steps) Δ₂ ε ∧
      SubOk T P Γg (dropNames σ (stepBound [] steps)) Δ Δ₂ :=
  match h with
  | .nil _ => ⟨Γ₂, .nil _, hσ.congr fun y => by simp [lookup_dropNames, stepBound]⟩
  | .letS _ Δ x rhs rest t ε hr hs => by
    simp only [Expr.BindOkSteps, Bool.and_eq_true] at hn
    obtain ⟨Δ₂, hs', hΔ⟩ := hs.subst (hσ.bind hn.1.1 (.local t)) hn.2
    refine ⟨Δ₂, .letS _ Δ₂ x _ _ t ε (hr.subst hσ hn.1.2) hs', hΔ.congr fun y => ?_⟩
    simp only [lookup_dropNames, stepBound, mem_stepBound y rest [x], List.mem_singleton]
    by_cases hyx : y = x <;> by_cases hy : y ∈ stepBound [] rest <;> simp [hyx, hy]
  | .exprS _ Δ e rest t ε₁ ε₂ he hs => by
    simp only [Expr.BindOkSteps, Bool.and_eq_true] at hn
    obtain ⟨Δ₂, hs', hΔ⟩ := hs.subst hσ hn.2
    exact ⟨Δ₂, .exprS _ Δ₂ _ _ t ε₁ ε₂ (he.subst hσ hn.1) hs', hΔ⟩
end

/-! ### Binders stay accepted -/

/-- Dropping names keeps what the substitution puts in. -/
theorem bindOk_dropNames {P : String → Bool} {σ : List (String × Expr)}
    (hσ : ∀ x v, σ.lookup x = some v → v.BindOk P = true) (xs : List String) :
    ∀ x v, (dropNames σ xs).lookup x = some v → v.BindOk P = true := fun x v h => by
  rw [lookup_dropNames] at h
  split at h
  · cases h
  · exact hσ x v h

mutual
/-- A substitution of terms whose binders `P` accepts, into one whose binders `P` accepts, makes
one whose binders `P` accepts: a reduct of a run-time term keeps `Expr.BindNoAt`. -/
theorem Expr.bindOk_subst {P : String → Bool} :
    ∀ (e : Expr) {σ : List (String × Expr)},
      (∀ x v, σ.lookup x = some v → v.BindOk P = true) → e.BindOk P = true →
      (e.subst σ).BindOk P = true
  | .var x, σ, hσ, _ => by
    simp only [Expr.subst]
    cases hl : σ.lookup x with
    | none => rfl
    | some v => exact hσ x v hl
  | .lam x a b, σ, hσ, h => by
    simp only [Expr.BindOk, Bool.and_eq_true] at h
    simp only [Expr.subst, Expr.BindOk, Bool.and_eq_true]
    exact ⟨h.1, Expr.bindOk_subst b (bindOk_dropNames hσ [x]) h.2⟩
  | .app f as, σ, hσ, h => by
    simp only [Expr.BindOk, Bool.and_eq_true] at h
    simp only [Expr.subst, Expr.BindOk, Bool.and_eq_true]
    exact ⟨Expr.bindOk_subst f hσ h.1, Expr.bindOkList_subst as hσ h.2⟩
  | .letIn x r b, σ, hσ, h => by
    simp only [Expr.BindOk, Bool.and_eq_true] at h
    simp only [Expr.subst, Expr.BindOk, Bool.and_eq_true]
    exact ⟨⟨h.1.1, Expr.bindOk_subst r hσ h.1.2⟩, Expr.bindOk_subst b (bindOk_dropNames hσ [x]) h.2⟩
  | .ite c t e, σ, hσ, h => by
    simp only [Expr.BindOk, Bool.and_eq_true] at h
    simp only [Expr.subst, Expr.BindOk, Bool.and_eq_true]
    exact ⟨⟨Expr.bindOk_subst c hσ h.1.1, Expr.bindOk_subst t hσ h.1.2⟩,
      Expr.bindOk_subst e hσ h.2⟩
  | .tup es, σ, hσ, h => by
    simp only [Expr.BindOk] at h
    simp only [Expr.subst, Expr.BindOk]
    exact Expr.bindOkList_subst es hσ h
  | .notE e, σ, hσ, h => by
    simp only [Expr.BindOk] at h
    simp only [Expr.subst, Expr.BindOk]
    exact Expr.bindOk_subst e hσ h
  | .doB steps final, σ, hσ, h => by
    simp only [Expr.BindOk, Bool.and_eq_true] at h
    simp only [Expr.subst, Expr.BindOk, Bool.and_eq_true]
    exact ⟨Expr.bindOkSteps_subst steps hσ h.1,
      Expr.bindOk_subst final (bindOk_dropNames hσ _) h.2⟩
  | .matchE s arms, σ, hσ, h => by
    simp only [Expr.BindOk, Bool.and_eq_true] at h
    simp only [Expr.subst, Expr.BindOk, Bool.and_eq_true]
    exact ⟨Expr.bindOk_subst s hσ h.1, Expr.bindOkArms_subst arms hσ h.2⟩
  | .int _, _, _, _ => rfl
  | .bool _, _, _, _ => rfl
  | .str _, _, _, _ => rfl
  | .unit, _, _, _ => rfl
  | .ctor _, _, _, _ => rfl

/-- `Expr.bindOk_subst`, for a list of terms. -/
theorem Expr.bindOkList_subst {P : String → Bool} :
    ∀ (es : List Expr) {σ : List (String × Expr)},
      (∀ x v, σ.lookup x = some v → v.BindOk P = true) → Expr.BindOkList P es = true →
      Expr.BindOkList P (Expr.substList σ es) = true
  | [], _, _, _ => rfl
  | e :: es, σ, hσ, h => by
    simp only [Expr.BindOkList, Bool.and_eq_true] at h
    simp only [Expr.substList, Expr.BindOkList, Bool.and_eq_true]
    exact ⟨Expr.bindOk_subst e hσ h.1, Expr.bindOkList_subst es hσ h.2⟩

/-- `Expr.bindOk_subst`, for `do` steps. -/
theorem Expr.bindOkSteps_subst {P : String → Bool} :
    ∀ (steps : List Step) {σ : List (String × Expr)},
      (∀ x v, σ.lookup x = some v → v.BindOk P = true) → Expr.BindOkSteps P steps = true →
      Expr.BindOkSteps P (Expr.substSteps σ steps) = true
  | [], _, _, _ => rfl
  | .letS x r :: rest, σ, hσ, h => by
    simp only [Expr.BindOkSteps, Bool.and_eq_true] at h
    simp only [Expr.substSteps, Expr.BindOkSteps, Bool.and_eq_true]
    exact ⟨⟨h.1.1, Expr.bindOk_subst r hσ h.1.2⟩,
      Expr.bindOkSteps_subst rest (bindOk_dropNames hσ [x]) h.2⟩
  | .exprS e :: rest, σ, hσ, h => by
    simp only [Expr.BindOkSteps, Bool.and_eq_true] at h
    simp only [Expr.substSteps, Expr.BindOkSteps, Bool.and_eq_true]
    exact ⟨Expr.bindOk_subst e hσ h.1, Expr.bindOkSteps_subst rest hσ h.2⟩

/-- `Expr.bindOk_subst`, for branches. -/
theorem Expr.bindOkArms_subst {P : String → Bool} :
    ∀ (arms : List (Pat × Expr)) {σ : List (String × Expr)},
      (∀ x v, σ.lookup x = some v → v.BindOk P = true) → Expr.BindOkArms P arms = true →
      Expr.BindOkArms P (Expr.substArms σ arms) = true
  | [], _, _, _ => rfl
  | (p, e) :: arms, σ, hσ, h => by
    simp only [Expr.BindOkArms, Bool.and_eq_true] at h
    simp only [Expr.substArms, Expr.BindOkArms, Bool.and_eq_true]
    exact ⟨⟨h.1.1, Expr.bindOk_subst e (bindOk_dropNames hσ _) h.1.2⟩,
      Expr.bindOkArms_subst arms hσ h.2⟩
end

/-! ### One value in, several values in -/

/-- A global context of `@` names (the keys `P := noAtName` rejects), `x` bound to a local over
it, and a pure value for `x` in the global context: the invariant `HasTypeR.subst1` uses. -/
theorem SubOk.single {T : Table} {Γg : Ctx} (hg : ∀ p ∈ Γg, noAtName p.1 = false) {x : String}
    {t : Ty} {v : Expr} (hv : HasTypeR T Γg v t .pure) :
    SubOk T noAtName Γg [(x, v)] ((x, .local t) :: Γg) Γg := by
  refine ⟨fun y hy b hb => ?_, fun y w hy b u hl hi => ?_,
    fun y b hb => ⟨b, hb, Binding.Le.refl b⟩, hg⟩
  · by_cases hyx : y = x
    · subst hyx
      simp [List.lookup] at hy
    · rw [List.lookup_cons, show (y == x) = false by simpa using hyx] at hb
      exact ⟨b, hb, Binding.Le.refl _⟩
  · by_cases hyx : y = x
    · subst hyx
      simp [List.lookup] at hy
      subst hy
      rw [List.lookup_cons_self] at hl
      cases hl
      cases hi
      exact hv
    · rw [List.lookup_cons, show (y == x) = false by simpa using hyx] at hy
      cases hy

/-- One value for the variable a `lam`, a `let` or a `do` `let` binds: the body, typed with the
variable a local over the global context, is typed with the value in. The body's own binders must
not start with `@`, and the global context holds only `@` names. (A `do` block's rest is
`.doB rest final`.) -/
theorem HasTypeR.subst1 {T : Table} {Γg : Ctx} (hg : ∀ p ∈ Γg, noAtName p.1 = false)
    {x : String} {t t' : Ty} {ε : Eff} {e v : Expr}
    (h : HasTypeR T ((x, .local t) :: Γg) e t' ε) (hv : HasTypeR T Γg v t .pure)
    (hn : e.BindNoAt = true) : HasTypeR T Γg (e.subst [(x, v)]) t' ε :=
  h.subst (SubOk.single hg hv) hn

/-- A one-entry association list finds its own name. -/
theorem lookup_single_eq {β : Type} {y : String} {b : β} : [(y, b)].lookup y = some b :=
  List.lookup_cons_self

/-- A one-entry association list does not find another name. -/
theorem lookup_single_ne {β : Type} {y a : String} {b : β} (h : y ≠ a) :
    [(a, b)].lookup y = none := by
  rw [List.lookup_cons, show (y == a) = false by simpa using h]
  rfl

/-- Looking a name up after `bindParams`: the last binder of the name, else the context's. -/
theorem lookup_bindParams (bs : List (String × Ty)) :
    ∀ (Γ : Ctx) (y : String),
      (∀ t, bs.reverse.lookup y = some t → (bindParams Γ bs).lookup y = some (.local t)) ∧
      (bs.reverse.lookup y = none → (bindParams Γ bs).lookup y = Γ.lookup y) := by
  induction bs with
  | nil =>
    intro Γ y
    exact ⟨fun t ht => by simp at ht, fun _ => rfl⟩
  | cons p bs ih =>
    obtain ⟨a, u⟩ := p
    intro Γ y
    obtain ⟨ih1, ih2⟩ := ih ((a, .local u) :: Γ) y
    have hrev : ((a, u) :: bs).reverse.lookup y = (bs.reverse.lookup y).or ([(a, u)].lookup y) := by
      rw [List.reverse_cons, List.lookup_append]
    show (∀ t, ((a, u) :: bs).reverse.lookup y = some t →
        (bindParams ((a, .local u) :: Γ) bs).lookup y = some (.local t)) ∧
      (((a, u) :: bs).reverse.lookup y = none →
        (bindParams ((a, .local u) :: Γ) bs).lookup y = Γ.lookup y)
    rw [hrev]
    constructor
    · intro t ht
      cases hb : bs.reverse.lookup y with
      | some t0 =>
        rw [hb] at ht
        injection ht with ht
        subst ht
        exact ih1 t0 hb
      | none =>
        rw [hb] at ht
        by_cases hyp : y = a
        · subst hyp
          rw [lookup_single_eq] at ht
          injection ht with ht
          subst ht
          rw [ih2 hb, List.lookup_cons_self]
        · rw [lookup_single_ne hyp] at ht
          cases ht
    · intro hn
      cases hb : bs.reverse.lookup y with
      | some t0 => rw [hb] at hn; cases hn
      | none =>
        rw [hb] at hn
        by_cases hyp : y = a
        · subst hyp
          rw [lookup_single_eq] at hn
          cases hn
        · rw [ih2 hb, List.lookup_cons, show (y == a) = false by simpa using hyp]

/-- Two lists related pointwise, zipped with the same names and then reversed (the order of
`Expr.step`'s substitution, last wins): a name found in one is found in the other, at related
entries; a name missing from one is missing from the other. -/
theorem lookup_zip_reverse {R : Expr → Ty → Prop} :
    ∀ {vs : List Expr} {ts : List Ty}, All2 R vs ts → ∀ (xs : List String),
      xs.length = ts.length → ∀ y,
      ((xs.zip vs).reverse.lookup y = none ∧ (xs.zip ts).reverse.lookup y = none) ∨
      ∃ v t, (xs.zip vs).reverse.lookup y = some v ∧ (xs.zip ts).reverse.lookup y = some t ∧
        R v t
  | _, _, .nil, xs, hl, y => by
    have : xs = [] := List.length_eq_zero_iff.mp (by simpa using hl)
    subst this
    left
    simp
  | _, _, .cons (a := v) (b := t) (as := vs) (bs := ts) h hs, xs, hl, y => by
    cases xs with
    | nil => simp at hl
    | cons x xs =>
      have hl' : xs.length = ts.length := by simpa using hl
      have e1 : ((x :: xs).zip (v :: vs)).reverse.lookup y =
          ((xs.zip vs).reverse.lookup y).or ([(x, v)].lookup y) := by
        rw [List.zip_cons_cons, List.reverse_cons, List.lookup_append]
      have e2 : ((x :: xs).zip (t :: ts)).reverse.lookup y =
          ((xs.zip ts).reverse.lookup y).or ([(x, t)].lookup y) := by
        rw [List.zip_cons_cons, List.reverse_cons, List.lookup_append]
      rcases lookup_zip_reverse hs xs hl' y with ⟨h1, h2⟩ | ⟨v', t', h1, h2, hR⟩
      · by_cases hyx : y = x
        · subst hyx
          right
          exact ⟨v, t, by rw [e1, h1, lookup_single_eq]; rfl, by rw [e2, h2, lookup_single_eq]; rfl,
            h⟩
        · left
          exact ⟨by rw [e1, h1, lookup_single_ne hyx]; rfl,
            by rw [e2, h2, lookup_single_ne hyx]; rfl⟩
      · right
        exact ⟨v', t', by rw [e1, h1]; rfl, by rw [e2, h2]; rfl, hR⟩

/-- Values for a function's parameters, in the global context: the parameters' names bound as
locals at the arguments' types, the body typed with the values in. `Expr.step` substitutes
`(ps.zip vs).reverse` and `bindParams` binds a repeated name last-wins, so both sides take the last
one. -/
theorem HasTypeR.substParams {T : Table} {Γg : Ctx} (hg : ∀ p ∈ Γg, noAtName p.1 = false)
    {xs : List String} {ts : List Ty} {vs : List Expr} {t' : Ty} {ε : Eff} {e : Expr}
    (h : HasTypeR T (bindParams Γg (xs.zip ts)) e t' ε)
    (hv : All2 (fun v u => HasTypeR T Γg v u .pure) vs ts) (hl : xs.length = ts.length)
    (hn : e.BindNoAt = true) : HasTypeR T Γg (e.subst (xs.zip vs).reverse) t' ε := by
  refine h.subst (P := noAtName) (Γg := Γg)
    ⟨fun y hy b hb => ?_, fun y w hy b u hlk hi => ?_, fun y b hb => ⟨b, hb, Binding.Le.refl b⟩,
      hg⟩ hn
  · rcases lookup_zip_reverse hv xs hl y with ⟨-, h2⟩ | ⟨v, t, h1, -, -⟩
    · rw [(lookup_bindParams (xs.zip ts) Γg y).2 h2] at hb
      exact ⟨b, hb, Binding.Le.refl _⟩
    · rw [h1] at hy
      cases hy
  · rcases lookup_zip_reverse hv xs hl y with ⟨h1, -⟩ | ⟨v, t, h1, h2, hR⟩
    · rw [h1] at hy
      cases hy
    · rw [h1] at hy
      cases hy
      rw [(lookup_bindParams (xs.zip ts) Γg y).1 t h2] at hlk
      cases hlk
      cases hi
      exact hR

/-! ### Examples -/

/-- The run-time context of `fn id(x: a) -> a = x`: `@id` is a closed scheme `∀ a. a -> a`. -/
def exIdCtx : Ctx := [("@id", .fn 1 ⟨1, .arr [.gen 0] (.gen 0) .pure⟩)]

/-- `exIdCtx` is closed. -/
theorem exIdCtx_closed : exIdCtx.Closed := by
  intro x b hb
  by_cases hx : x = "@id"
  · subst hx
    simp only [exIdCtx, List.lookup_cons_self, Option.some.injEq] at hb
    subst hb
    exact ⟨1, ⟨1, .arr [.gen 0] (.gen 0) .pure⟩, Or.inr rfl, rfl, rfl⟩
  · simp only [exIdCtx] at hb
    rw [List.lookup_cons, show (x == "@id") = false by simpa using hx] at hb
    cases hb

/-- `exIdCtx` is keyed by `@` names only. -/
theorem exIdCtx_noAt : ∀ p ∈ exIdCtx, noAtName p.1 = false := by
  intro p hp
  simp only [exIdCtx, List.mem_singleton] at hp
  subst hp
  simp [noAtName]

/-- A call `id(1)`. The body `x` is typed at the skolem `a` under its parameter; substituting
`a := Int` (`skSubst_closed`, over the closed global context) types it at `Int` under `x : Int`;
substituting the value `1` for `x` (`substParams`) types the reduct, `1`, in the global context. -/
example (T : Table) (hT : T.WF) : HasTypeR T exIdCtx (.int 1) .int .pure := by
  have hbody : HasTypeR T (bindParams exIdCtx [("x", .skolem 0)]) (.var "x") (.skolem 0) .pure :=
    .var _ "x" (.local (.skolem 0)) _ rfl rfl
  have hθ : ∀ k : Nat, ((fun _ : Nat => Ty.int) k).Solved := fun _ => rfl
  have hint := HasTypeR.skSubst_closed hT hθ exIdCtx_closed
    (fun p hp => by simp at hp; subst hp; rfl) hbody
  exact HasTypeR.substParams (e := .var "x") (xs := ["x"]) (ts := [.int])
    (vs := [.int 1]) exIdCtx_noAt hint
    (All2.cons (.int _ 1) All2.nil) rfl rfl

/-- A `do` `let` step: the rest of the block is typed with `x` a local; the reduct substitutes the
bound value (`.doB rest final` with `x := 3`) and is typed in the global context. -/
example (T : Table) :
    HasTypeR T exIdCtx (Expr.subst [("x", .int 3)] (.doB [.exprS (.var "x")] (.var "x")))
      .int .pure := by
  have hx : HasTypeR T (("x", .local .int) :: exIdCtx) (.var "x") .int .pure :=
    .var _ "x" (.local .int) _ rfl rfl
  have hrest : HasTypeR T (("x", .local .int) :: exIdCtx) (.doB [.exprS (.var "x")] (.var "x"))
      .int .pure :=
    .doB _ _ _ _ _ _ _ (.exprS _ _ _ _ _ _ _ hx (.nil _)) hx
  exact HasTypeR.subst1 exIdCtx_noAt hrest (.int _ 3) rfl

/-- A repeated parameter name, `_` twice at `Int` then `Bool`: the later binder wins in the context
(`bindParams`) and the later value wins in the substitution (`(ps.zip vs).reverse`), so the
body `_` becomes the `Bool` value. -/
example (T : Table) :
    HasTypeR T exIdCtx (Expr.subst (["_", "_"].zip [Expr.int 1, .bool true]).reverse (.var "_"))
      .bool .pure := by
  have hbody : HasTypeR T (bindParams exIdCtx (["_", "_"].zip [Ty.int, .bool])) (.var "_") .bool
      .pure :=
    .var _ "_" (.local .bool) _ rfl rfl
  exact HasTypeR.substParams exIdCtx_noAt hbody
    (All2.cons (.int _ 1) (All2.cons (.bool _ true) All2.nil)) rfl rfl

/-- A body that binds `@g` is refused by the premise `e.BindNoAt`, not by typing: the lemma would
let `@g` capture a global name. -/
example : (Expr.lam "@g" none (.var "x")).BindNoAt = false := by
  simp [Expr.BindNoAt, Expr.BindOk, noAtName]

end Judgment

end SproutCore
