import SproutCore.FlowsLemmas
import SproutCore.FnSound

/-!
# Substituting for skolems (docs/lean-model-v0.md §9, 2d-4a)

A polymorphic `fn` is typed at skolems (spec §7 rule 16), and a call site uses it at solved types:
the run-time typing (2d-4c) substitutes the one for the other through every judgment in the body.
`Ty.skSubst θ` replaces `skolem k` by `θ k` and re-forms every arrow through `mkArr`, as `Ty.inst`
does, so substituting an arrow for a skolem in a result position merges canonically. Here, at the
level of types:

* `skSubst_mkArr`, `skSubst_ok`, `skSubst_of_noSk`: it commutes with `mkArr`, keeps a type solved
  and fixes a skolem-free one;
* `skSubst_inst`, `skSubst_generalises`: it commutes with instantiating a skolem-free scheme body,
  so a generalised `fn` body instantiated at its skolems and then substituted is the scheme
  instantiated at the substituted types;
* `Flows.skSubst`, `FlowsAll.skSubst`, `Peel.skSubst`: it preserves a flow and a `Peel`;
* `Ty.elab_skSubst`: a written type read at skolem-free types is fixed by it. (`Ty.elab_noSk` is in
  `FnSound.lean`.)
-/

namespace SproutCore

open Judgment

variable {V : VTab}

mutual
/-- Replace `skolem k` by `θ k`, re-forming every arrow through `mkArr`. -/
def Ty.skSubst (θ : Nat → Ty) : Ty → Ty
  | .skolem k => θ k
  | .tup us => .tup (Ty.skSubstList θ us)
  | .arr ps r e => mkArr (Ty.skSubstList θ ps) (r.skSubst θ) e
  | .adt n us => .adt n (Ty.skSubstList θ us)
  | t => t
def Ty.skSubstList (θ : Nat → Ty) : List Ty → List Ty
  | [] => []
  | t :: us => t.skSubst θ :: Ty.skSubstList θ us
end

/-- The list form is `map`. -/
theorem Ty.skSubstList_eq_map (θ : Nat → Ty) (ts : List Ty) :
    Ty.skSubstList θ ts = ts.map (Ty.skSubst θ) := by
  induction ts with
  | nil => rfl
  | cons t ts ih => simp [Ty.skSubstList, ih]

/-- Substituting into an arrow re-forms it with `mkArr`. -/
theorem Ty.skSubst_arr (θ : Nat → Ty) (ps : List Ty) (r : Ty) (e : Eff) :
    Ty.skSubst θ (.arr ps r e) = mkArr (ps.map (Ty.skSubst θ)) (Ty.skSubst θ r) e := by
  simp [Ty.skSubst, Ty.skSubstList_eq_map]

/-- Substitution commutes with the arrow constructor, through its merge. -/
theorem Ty.skSubst_mkArr (θ : Nat → Ty) (ps : List Ty) (r : Ty) (e : Eff) :
    Ty.skSubst θ (mkArr ps r e) = mkArr (ps.map (Ty.skSubst θ)) (Ty.skSubst θ r) e :=
  mkArr_hom (Ty.skSubst θ) (Ty.skSubst_arr θ) ps r e

/-! ### Solved and skolem-free types -/

mutual
/-- Substituting solved types keeps a type solved (and `gen i < n`). -/
theorem Ty.skSubst_ok {θ : Nat → Ty} (hθ : ∀ k, (θ k).ok 0 = true) {n : Nat} :
    ∀ t : Ty, t.ok n = true → (t.skSubst θ).ok n = true
  | .named _, h => h
  | .mv _, h => h
  | .gen _, h => h
  | .skolem k, _ => Ty.ok_mono (Nat.zero_le n) _ (hθ k)
  | .int, h => h
  | .bool, h => h
  | .str, h => h
  | .unit, h => h
  | .tup ts, h => by
    simp only [Ty.ok] at h
    simp only [Ty.skSubst, Ty.ok]
    exact Ty.skSubstList_ok hθ ts h
  | .arr ps r e, h => by
    simp only [Ty.ok, Bool.and_eq_true] at h
    simp only [Ty.skSubst]
    exact Ty.ok_mkArr (Ty.skSubstList_ok hθ ps h.1.1) (Ty.skSubst_ok hθ r h.1.2)
  | .adt _ ts, h => by
    simp only [Ty.ok] at h
    simp only [Ty.skSubst, Ty.ok]
    exact Ty.skSubstList_ok hθ ts h

/-- `Ty.skSubst_ok`, pointwise. -/
theorem Ty.skSubstList_ok {θ : Nat → Ty} (hθ : ∀ k, (θ k).ok 0 = true) {n : Nat} :
    ∀ ts : List Ty, Ty.okList n ts = true → Ty.okList n (Ty.skSubstList θ ts) = true
  | [], _ => rfl
  | t :: ts, h => by
    simp only [Ty.okList, Bool.and_eq_true] at h
    simp only [Ty.skSubstList, Ty.okList, Bool.and_eq_true]
    exact ⟨Ty.skSubst_ok hθ t h.1, Ty.skSubstList_ok hθ ts h.2⟩
end

/-- Substituting solved types keeps a type solved. -/
theorem Ty.skSubst_solved {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved) {t : Ty} (h : t.Solved) :
    (t.skSubst θ).Solved :=
  Ty.skSubst_ok hθ t h

mutual
/-- A skolem-free canonical type is fixed by any substitution. -/
theorem Ty.skSubst_of_noSk (θ : Nat → Ty) {n : Nat} :
    ∀ t : Ty, t.noSk = true → t.ok n = true → t.skSubst θ = t
  | .named _, _, _ => rfl
  | .mv _, _, _ => rfl
  | .gen _, _, _ => rfl
  | .skolem _, h, _ => by simp [Ty.noSk] at h
  | .int, _, _ => rfl
  | .bool, _, _ => rfl
  | .str, _, _ => rfl
  | .unit, _, _ => rfl
  | .tup ts, h1, h2 => by
    simp only [Ty.noSk] at h1
    simp only [Ty.ok] at h2
    simp only [Ty.skSubst]
    rw [Ty.skSubstList_of_noSk θ ts h1 h2]
  | .arr ps r e, h1, h2 => by
    simp only [Ty.noSk, Bool.and_eq_true] at h1
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true'] at h2
    simp only [Ty.skSubst]
    rw [Ty.skSubstList_of_noSk θ ps h1.1 h2.1.1, Ty.skSubst_of_noSk θ r h1.2 h2.1.2]
    exact mkArr_keep (by simpa using h2.2)
  | .adt _ ts, h1, h2 => by
    simp only [Ty.noSk] at h1
    simp only [Ty.ok] at h2
    simp only [Ty.skSubst]
    rw [Ty.skSubstList_of_noSk θ ts h1 h2]

/-- `Ty.skSubst_of_noSk`, pointwise. -/
theorem Ty.skSubstList_of_noSk (θ : Nat → Ty) {n : Nat} :
    ∀ ts : List Ty, Ty.noSkList ts = true → Ty.okList n ts = true → Ty.skSubstList θ ts = ts
  | [], _, _ => rfl
  | t :: ts, h1, h2 => by
    simp only [Ty.noSkList, Bool.and_eq_true] at h1
    simp only [Ty.okList, Bool.and_eq_true] at h2
    simp only [Ty.skSubstList]
    rw [Ty.skSubst_of_noSk θ t h1.1 h2.1, Ty.skSubstList_of_noSk θ ts h1.2 h2.2]
end

/-! ### Instantiation -/

mutual
/-- Substituting for skolems commutes with instantiating a skolem-free type's `gen`s. -/
theorem Ty.skSubst_inst (θ : Nat → Ty) (ts : List Ty) :
    ∀ t : Ty, t.noSk = true → (t.inst ts).skSubst θ = t.inst (ts.map (Ty.skSubst θ))
  | .named _, _ => rfl
  | .mv _, _ => rfl
  | .gen i, _ => by
    simp only [Ty.inst]
    by_cases hi : i < ts.length
    · simp [List.getD_eq_getElem?_getD, hi]
    · simp [List.getD_eq_getElem?_getD, hi, Ty.skSubst]
  | .skolem _, h => by simp [Ty.noSk] at h
  | .int, _ => rfl
  | .bool, _ => rfl
  | .str, _ => rfl
  | .unit, _ => rfl
  | .tup us, h => by
    simp only [Ty.noSk] at h
    simp only [Ty.inst, Ty.skSubst]
    rw [Ty.skSubstList_inst θ ts us h]
  | .arr ps r e, h => by
    simp only [Ty.noSk, Bool.and_eq_true] at h
    simp only [Ty.inst]
    rw [Ty.skSubst_mkArr, ← Ty.skSubstList_eq_map, Ty.skSubstList_inst θ ts ps h.1,
      Ty.skSubst_inst θ ts r h.2]
  | .adt n us, h => by
    simp only [Ty.noSk] at h
    simp only [Ty.inst, Ty.skSubst]
    rw [Ty.skSubstList_inst θ ts us h]

/-- `Ty.skSubst_inst`, pointwise. -/
theorem Ty.skSubstList_inst (θ : Nat → Ty) (ts : List Ty) :
    ∀ us : List Ty, Ty.noSkList us = true →
      Ty.skSubstList θ (Ty.instList ts us) = Ty.instList (ts.map (Ty.skSubst θ)) us
  | [], _ => rfl
  | u :: us, h => by
    simp only [Ty.noSkList, Bool.and_eq_true] at h
    simp only [Ty.instList, Ty.skSubstList]
    rw [Ty.skSubst_inst θ ts u h.1, Ty.skSubstList_inst θ ts us h.2]
end

/-- A generalised declaration's body, instantiated at distinct skolems and then substituted, is
the scheme instantiated at the substituted types: what a call site of a polymorphic `fn` uses.
Distinctness of the skolems is not needed. -/
theorem skSubst_generalises (θ : Nat → Ty) {t : Ty} (ht : t.noSk = true) {ids : List Nat}
    {us : List Ty} (hl : ids.length = us.length)
    (hθ : ∀ i (h : i < ids.length), θ ids[i] = us[i]'(hl ▸ h)) :
    (t.inst (ids.map Ty.skolem)).skSubst θ = t.inst us := by
  rw [Ty.skSubst_inst θ _ t ht]
  congr 1
  refine List.ext_getElem (by simp [hl]) ?_
  intro i h1 h2
  simp [Ty.skSubst]
  exact hθ i (by simpa using h1)

/-- `skSubst_generalises` for a `Generalises` witness: the skolems it picks are the ones to send to
the scheme's arguments. -/
theorem Generalises.skSubst_eq {t : Ty} {s : Scheme} (h : Generalises t s) (θ : Nat → Ty) :
    ∃ ids : List Nat, ids.length = s.n ∧ ids.Nodup ∧
      ∀ (us : List Ty) (hl : ids.length = us.length),
        (∀ i (hi : i < ids.length), θ ids[i] = us[i]'(hl ▸ hi)) →
        t.skSubst θ = s.t.inst us := by
  obtain ⟨_, hsk, ids, hl, hnd, rfl⟩ := h
  exact ⟨ids, hl, hnd, fun us hl' hθ => skSubst_generalises θ hsk hl' hθ⟩

/-! ### Flows -/

/-- Substituting into `() -> T` keeps it an arrow with no parameter. -/
theorem Ty.skSubst_nullary (θ : Nat → Ty) (r : Ty) (e : Eff) :
    Ty.skSubst θ (.arr [] r e) = .arr [] (Ty.skSubst θ r) e := by
  rw [Ty.skSubst_arr]
  generalize Ty.skSubst θ r = R
  cases R <;> cases e <;> simp [mkArr]

/-- The first curried level of an arrow survives a substitution: its parameter and rest are the
substituted ones, the effect is the same. -/
theorem Ty.skSubst_uncons (θ : Nat → Ty) {a pa ra : Ty} {ea : Eff}
    (h : a.uncons = some (pa, ea, ra)) :
    (a.skSubst θ).uncons = some (pa.skSubst θ, ea, ra.skSubst θ) := by
  cases a with
  | arr ps r e =>
    cases ps with
    | nil => simp [Ty.uncons] at h
    | cons p0 ps0 =>
      cases ps0 with
      | nil =>
        simp only [Ty.uncons, Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl, rfl⟩ := h
        rw [Ty.skSubst_arr]
        generalize Ty.skSubst θ r = R
        rcases R with _ | _ | _ | _ | _ | _ | _ | _ | _ | ⟨ps', r', e'⟩ | _ <;> cases e <;>
          first | (cases ps' <;> simp [mkArr, Ty.uncons]; done) | simp [mkArr, Ty.uncons]
      | cons q qs =>
        simp only [Ty.uncons, Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl, rfl⟩ := h
        rw [Ty.skSubst_arr, Ty.skSubst_arr]
        generalize Ty.skSubst θ r = R
        rcases R with _ | _ | _ | _ | _ | _ | _ | _ | _ | ⟨ps', r', e'⟩ | _ <;> cases e <;>
          first | (cases ps' <;> simp [mkArr, Ty.uncons]; done) | simp [mkArr, Ty.uncons]
  | _ => simp [Ty.uncons] at h

/-- A declared type's argument pairs after mapping both argument lists are the images of the
original pairs. -/
theorem argPairs_map (n : String) (f : Ty → Ty) (as bs : List Ty) :
    argPairs V n (as.map f) (bs.map f) = (argPairs V n as bs).map (fun p => (f p.1, f p.2)) := by
  have hp : ∀ (v : Variance) (a b : Ty),
      v.pairs (f a) (f b) = (v.pairs a b).map (fun p => (f p.1, f p.2)) := by
    intro v a b; cases v <;> rfl
  simp only [argPairs, argVars_map f n, List.flatMap_map, hp, List.map_flatMap]

mutual
/-- A flow survives substituting solved types for skolems. -/
theorem Flows.skSubst {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved) :
    ∀ {a b : Ty}, Flows V a b → Flows V (a.skSubst θ) (b.skSubst θ)
  | _, _, .int => Flows.int
  | _, _, .bool => Flows.bool
  | _, _, .str => Flows.str
  | _, _, .unit => Flows.unit
  | _, _, .skolem k => Flows.refl_of_ok _ (hθ k)
  | _, _, .tup as bs h => by
    simp only [Ty.skSubst]
    exact Flows.tup _ _ (by
      rw [Ty.skSubstList_eq_map, Ty.skSubstList_eq_map]
      exact FlowsAll.skSubst hθ h)
  | _, _, .arr a e pa pe ra re ea ee h1 h2 h3 h4 h5 =>
    Flows.arr _ _ _ _ _ _ _ _ (Ty.skSubst_uncons θ h1) (Ty.skSubst_uncons θ h2)
      (Flows.skSubst hθ h3) h4 (Flows.skSubst hθ h5)
  | _, _, .nullary ra re ea ee h1 h2 => by
    rw [Ty.skSubst_nullary, Ty.skSubst_nullary]
    exact Flows.nullary _ _ _ _ (Flows.skSubst hθ h1) h2
  | _, _, .adt n as bs hl hp => by
    simp only [Ty.skSubst, Ty.skSubstList_eq_map]
    refine Flows.adt n _ _ (by simp [hl]) fun p hp' => ?_
    rw [argPairs_map] at hp'
    obtain ⟨p0, hp0, rfl⟩ := List.mem_map.mp hp'
    exact Flows.skSubst hθ (hp p0 hp0)

/-- `Flows.skSubst`, pointwise. -/
theorem FlowsAll.skSubst {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved) :
    ∀ {as bs : List Ty}, FlowsAll V as bs →
      FlowsAll V (as.map (Ty.skSubst θ)) (bs.map (Ty.skSubst θ))
  | _, _, .nil => FlowsAll.nil
  | _, _, .cons a b as bs h1 h2 =>
    FlowsAll.cons _ _ _ _ (Flows.skSubst hθ h1) (FlowsAll.skSubst hθ h2)
end

/-! ### Peel -/

/-- A call's typing survives substituting solved types for skolems, for a solved callee. -/
theorem Peel.skSubst {θ : Nat → Ty} (hθ : ∀ k, (θ k).Solved) {t : Ty} {n : Nat}
    {ss : List Ty} {r : Ty} {e : Eff} (h : Peel t n ss r e) :
    t.ok 0 = true → Peel (t.skSubst θ) n (ss.map (Ty.skSubst θ)) (r.skSubst θ) e := by
  induction h with
  | exact ps r e =>
    intro hok
    simp only [Ty.ok, Bool.and_eq_true] at hok
    rw [Ty.skSubst_arr]
    have := peel_mkArr_exact (ps := ps.map (Ty.skSubst θ)) (e := e) (Ty.skSubst_ok hθ r hok.1.2)
    simpa using this
  | rest ps r e n h0 hn =>
    intro hok
    simp only [Ty.ok, Bool.and_eq_true] at hok
    rw [Ty.skSubst_arr, Ty.skSubst_mkArr]
    have := peel_mkArr_rest (ps := ps.map (Ty.skSubst θ)) (e := e) (n := n)
      (Ty.skSubst_ok hθ r hok.1.2) h0 (by simpa using hn)
    simpa [List.map_take, List.map_drop] using this
  | over ps r e n s2 r2 e2 hps hlt hp ih =>
    intro hok
    simp only [Ty.ok, Bool.and_eq_true] at hok
    rw [Ty.skSubst_arr]
    have := peel_over_mkArr (ps := ps.map (Ty.skSubst θ)) (e := e) (n := n)
      (Ty.skSubst_ok hθ r hok.1.2) (by simpa using hps) (by simpa using hlt)
      (by simpa using ih hok.1.2)
    simpa using this

/-! ### Written types -/

/-- A written type read at skolem-free types is skolem-free and, when canonical, fixed by every
substitution: a lambda annotation (read at `fun _ => .unit`) is not touched by one. -/
theorem Ty.elab_skSubst {T : Table} {σ : String → Ty} (hσ : ∀ s, (σ s).noSk = true)
    {a t : Ty} (h : a.elab T σ = some t) (θ : Nat → Ty) {n : Nat} (hok : t.ok n = true) :
    t.skSubst θ = t :=
  Ty.skSubst_of_noSk θ t (Ty.elab_noSk hσ a t h) hok

end SproutCore
