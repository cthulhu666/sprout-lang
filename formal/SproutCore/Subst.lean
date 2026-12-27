import SproutCore.CheckWF

/-!
# Applying a grounding to checker types (docs/lean-model-v0.md §9, 1b step 3a, part 1)

The soundness theorem (`InferSound.lean`) says: every grounding `θ` that solves the final state
types the expression. This file is the substitution layer under it.

* `Ty.app θ t` replaces each metavariable `?n` by `θ n` and rebuilds each arrow through `mkArr`,
  as `zonk` does, so the result is canonical. `.gen`, `.skolem` and `.named` are left alone. A
  `.named` has no solved grounding (`Ty.ok` rejects it), so `app θ t` is solved only for a
  named-free `t` (`Ty.NF`, `CheckWF.lean`): the soundness theorem takes the start state and
  environment named-free and proves `infer` keeps them so. Mapping `.named _` to `.unit` instead
  would let two distinct written names ground alike.
* `Solves θ s`: every bound `?n := t` of `s` has `θ n = app θ t`, and every `θ n` is solved.
  Unbound metavariables may be grounded to any solved type.
* `Ext s s'` (`CheckWF.lean`): the state only grows. Its size does not shrink, no binding is changed
  or removed, and a named-free substitution stays so. `Solves θ s' → Ext s s' → Solves θ s`.
* `Ty.inst_ok`, `Ty.inst_solved`: a scheme body instantiated at solved types is solved
  (`Ty.inst_of_ok`: instantiating a solved type changes nothing). `Ty.ok_of_parts`: a range-checked,
  named-free, canonical type is `Ty.ok`.

Every checker function that touches the state keeps `Ext`. The leaf lemmas for the primitive ones
(`fresh`, `freshSkolem`, `bindMeta`, `shallow`, `zonk`, `instantiate`) are here; the recursive
ones (`flow`, `joinTy`, `peel`, `infer` and its helpers) prove `Ext` together with their
soundness in `InferSound.lean`, since each step's soundness needs the facts of the steps before it.
-/

namespace SproutCore

/-! ### Applying a grounding -/

mutual
def Ty.app (θ : Nat → Ty) : Ty → Ty
  | .mv n => θ n
  | .named s => .named s
  | .skolem n => .skolem n
  | .gen n => .gen n
  | .int => .int
  | .bool => .bool
  | .str => .str
  | .unit => .unit
  | .tup ts => .tup (Ty.appList θ ts)
  | .arr ps r e => mkArr (Ty.appList θ ps) (Ty.app θ r) e
  | .adt n ts => .adt n (Ty.appList θ ts)

def Ty.appList (θ : Nat → Ty) : List Ty → List Ty
  | [] => []
  | t :: ts => Ty.app θ t :: Ty.appList θ ts
end

/-- Distinct written names stay distinct under any grounding. -/
theorem Ty.app_named_inj (θ : Nat → Ty) {a b : String}
    (h : Ty.app θ (.named a) = Ty.app θ (.named b)) : a = b := by
  simpa [Ty.app] using h

theorem Ty.appList_eq_map (θ : Nat → Ty) (ts : List Ty) : Ty.appList θ ts = ts.map (Ty.app θ) := by
  induction ts with
  | nil => rfl
  | cons t ts ih => simp [Ty.appList, ih]

theorem Ty.instList_eq_map (us : List Ty) (ts : List Ty) :
    Ty.instList us ts = ts.map (Ty.inst us) := by
  induction ts with
  | nil => rfl
  | cons t ts ih => simp [Ty.instList, ih]

theorem Ty.instList_length (X ts : List Ty) : (Ty.instList X ts).length = ts.length := by
  rw [Ty.instList_eq_map, List.length_map]

theorem Ty.instList_getElem (X ts : List Ty) (k : Nat) (hk : k < (Ty.instList X ts).length) :
    (Ty.instList X ts)[k] = (ts[k]'(by simpa [Ty.instList_length] using hk)).inst X := by
  simp [Ty.instList_eq_map]

theorem Ty.app_arr (θ : Nat → Ty) (ps : List Ty) (r : Ty) (e : Eff) :
    Ty.app θ (.arr ps r e) = mkArr (ps.map (Ty.app θ)) (Ty.app θ r) e := by
  simp [Ty.app, Ty.appList_eq_map]

theorem Ty.app_tup (θ : Nat → Ty) (ts : List Ty) :
    Ty.app θ (.tup ts) = .tup (ts.map (Ty.app θ)) := by
  simp [Ty.app, Ty.appList_eq_map]

theorem Ty.app_adt (θ : Nat → Ty) (n : String) (ts : List Ty) :
    Ty.app θ (.adt n ts) = .adt n (ts.map (Ty.app θ)) := by
  simp [Ty.app, Ty.appList_eq_map]

theorem Ty.inst_arr (us : List Ty) (ps : List Ty) (r : Ty) (e : Eff) :
    Ty.inst us (.arr ps r e) = mkArr (ps.map (Ty.inst us)) (Ty.inst us r) e := by
  simp [Ty.inst, Ty.instList_eq_map]

/-! ### `mkArr` -/

@[simp] theorem Eff.pure_beq_pure : (Eff.pure == Eff.pure) = true := rfl
@[simp] theorem Eff.io_beq_pure : (Eff.io == Eff.pure) = false := rfl
@[simp] theorem Eff.pure_beq_io : (Eff.pure == Eff.io) = false := rfl
@[simp] theorem Eff.io_beq_io : (Eff.io == Eff.io) = true := rfl

theorem mergeable_iff {ps : List Ty} {r : Ty} {e : Eff} :
    Ty.mergeable ps r e = true ↔
      ∃ q qs r' e', e = .pure ∧ ps ≠ [] ∧ r = .arr (q :: qs) r' e' := by
  cases e <;> cases ps <;> cases r <;> simp [Ty.mergeable]
  rename_i ps' r' e'
  cases ps' <;> simp

/-- A mergeable arrow is one longer arrow. -/
theorem mkArr_merge {ps : List Ty} {r : Ty} {e : Eff} (h : Ty.mergeable ps r e = true) :
    ∃ q qs r' e', r = .arr (q :: qs) r' e' ∧ e = .pure ∧ ps ≠ [] ∧
      mkArr ps r e = .arr (ps ++ q :: qs) r' e' := by
  obtain ⟨q, qs, r', e', rfl, hp, rfl⟩ := mergeable_iff.mp h
  refine ⟨q, qs, r', e', rfl, rfl, hp, ?_⟩
  cases ps with
  | nil => exact absurd rfl hp
  | cons p ps => simp [mkArr]

theorem mkArr_keep {ps : List Ty} {r : Ty} {e : Eff} (h : Ty.mergeable ps r e = false) :
    mkArr ps r e = .arr ps r e := by
  unfold mkArr
  split
  · rename_i ps' r' e'
    split
    · rfl
    · rename_i hne
      exfalso
      have hP : ps ≠ [] := by intro h'; subst h'; simp at hne
      have hP' : ps' ≠ [] := by intro h'; subst h'; simp at hne
      obtain ⟨q, qs, rfl⟩ := List.exists_cons_of_ne_nil hP'
      have : Ty.mergeable ps (.arr (q :: qs) r' e') .pure = true :=
        mergeable_iff.mpr ⟨q, qs, r', e', rfl, hP, rfl⟩
      rw [this] at h
      cases h
  · rfl

/-- Merging commutes with a result that is an arrow: the two ways to join `P`, `P'` and `R`. -/
theorem mkArr_assoc (P P' : List Ty) (R : Ty) (e : Eff) (hP : P ≠ []) (hP' : P' ≠ []) :
    mkArr (P ++ P') R e = mkArr P (mkArr P' R e) .pure := by
  obtain ⟨p, P0, rfl⟩ := List.exists_cons_of_ne_nil hP
  obtain ⟨q, Q0, rfl⟩ := List.exists_cons_of_ne_nil hP'
  cases R with
  | arr Q R2 e2 =>
    cases e with
    | pure => rcases Q with _ | ⟨x, Q0⟩ <;> simp [mkArr]
    | io => simp [mkArr]
  | _ => cases e <;> simp [mkArr]

/-- A map over types that sends an arrow to `mkArr` of the images commutes with `mkArr`. -/
theorem mkArr_hom (F : Ty → Ty) (hF : ∀ ps r e, F (.arr ps r e) = mkArr (ps.map F) (F r) e)
    (ps : List Ty) (r : Ty) (e : Eff) : F (mkArr ps r e) = mkArr (ps.map F) (F r) e := by
  by_cases hm : Ty.mergeable ps r e = true
  · obtain ⟨q, qs, r', e', rfl, rfl, hP, hmk⟩ := mkArr_merge hm
    rw [hmk, hF (ps ++ q :: qs) r' e', hF (q :: qs) r' e', List.map_append,
      mkArr_assoc _ _ _ _ (by simpa using hP) (by simp)]
  · rw [mkArr_keep (by simpa using hm)]
    exact hF _ _ _

theorem Ty.app_mkArr (θ : Nat → Ty) (ps : List Ty) (r : Ty) (e : Eff) :
    Ty.app θ (mkArr ps r e) = mkArr (ps.map (Ty.app θ)) (Ty.app θ r) e :=
  mkArr_hom (Ty.app θ) (Ty.app_arr θ) ps r e

theorem Ty.inst_mkArr (us : List Ty) (ps : List Ty) (r : Ty) (e : Eff) :
    Ty.inst us (mkArr ps r e) = mkArr (ps.map (Ty.inst us)) (Ty.inst us r) e :=
  mkArr_hom (Ty.inst us) (Ty.inst_arr us) ps r e

/-! ### Solved types -/

theorem Ty.okList_iff {n : Nat} {ts : List Ty} :
    Ty.okList n ts = true ↔ ∀ t ∈ ts, t.ok n = true := by
  induction ts with
  | nil => simp [Ty.okList]
  | cons t ts ih => simp [Ty.okList, ih]

mutual
theorem Ty.ok_mono {n m : Nat} (h : n ≤ m) : ∀ t : Ty, t.ok n = true → t.ok m = true
  | .named _, h' => h'
  | .mv _, h' => h'
  | .gen i, h' => by simp [Ty.ok] at *; omega
  | .skolem _, h' => h'
  | .int, h' => h'
  | .bool, h' => h'
  | .str, h' => h'
  | .unit, h' => h'
  | .tup ts, h' => by
    simp only [Ty.ok] at *
    exact Ty.okList_mono h ts h'
  | .arr ps r e, h' => by
    simp only [Ty.ok, Bool.and_eq_true] at *
    exact ⟨⟨Ty.okList_mono h ps h'.1.1, Ty.ok_mono h r h'.1.2⟩, h'.2⟩
  | .adt _ ts, h' => by
    simp only [Ty.ok] at *
    exact Ty.okList_mono h ts h'

theorem Ty.okList_mono {n m : Nat} (h : n ≤ m) :
    ∀ ts : List Ty, Ty.okList n ts = true → Ty.okList m ts = true
  | [], _ => rfl
  | t :: ts, h' => by
    simp only [Ty.okList, Bool.and_eq_true] at *
    exact ⟨Ty.ok_mono h t h'.1, Ty.okList_mono h ts h'.2⟩
end

theorem Ty.okList_append {n : Nat} {ps qs : List Ty} (h1 : Ty.okList n ps = true)
    (h2 : Ty.okList n qs = true) : Ty.okList n (ps ++ qs) = true := by
  rw [Ty.okList_iff] at *
  intro t ht
  rcases List.mem_append.mp ht with ht | ht
  · exact h1 t ht
  · exact h2 t ht

theorem Ty.ok_mkArr {n : Nat} {ps : List Ty} {r : Ty} {e : Eff} (hps : Ty.okList n ps = true)
    (hr : r.ok n = true) : (mkArr ps r e).ok n = true := by
  by_cases hm : Ty.mergeable ps r e = true
  · obtain ⟨q, qs, r', e', rfl, rfl, hp, hmk⟩ := mkArr_merge hm
    rw [hmk]
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true'] at hr ⊢
    have hmg : Ty.mergeable (ps ++ q :: qs) r' e' = Ty.mergeable (q :: qs) r' e' := by
      obtain ⟨p, ps0, rfl⟩ := List.exists_cons_of_ne_nil hp
      simp [Ty.mergeable]
    refine ⟨⟨Ty.okList_append hps hr.1.1, hr.1.2⟩, ?_⟩
    rw [hmg]; exact hr.2
  · rw [mkArr_keep (by simpa using hm)]
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true']
    refine ⟨⟨hps, hr⟩, ?_⟩
    simpa using hm

-- The grounding of a named-free type with no `gen` above `g` is `ok g` when the grounding is.
mutual
theorem Ty.app_ok (θ : Nat → Ty) (g : Nat) (hθ : ∀ n, (θ n).ok g = true) :
    ∀ t : Ty, Ty.NF t → (∀ i ∈ gensOf t, i < g) → (Ty.app θ t).ok g = true
  | .mv n, _, _ => hθ n
  | .named _, hn, _ => by simp at hn
  | .skolem _, _, _ => rfl
  | .gen i, _, h => by simpa [Ty.app, Ty.ok, gensOf] using h i (by simp [gensOf])
  | .int, _, _ => rfl
  | .bool, _, _ => rfl
  | .str, _, _ => rfl
  | .unit, _, _ => rfl
  | .tup ts, hn, h => by
    simp only [Ty.app, Ty.ok]
    exact Ty.appList_ok θ g hθ ts (Ty.NF_tup.mp hn) (by simpa [gensOf] using h)
  | .arr ps r e, hn, h => by
    simp only [Ty.app]
    simp only [gensOf, List.mem_append] at h
    exact Ty.ok_mkArr (Ty.appList_ok θ g hθ ps (Ty.NF_arr.mp hn).1 (fun i hi => h i (Or.inl hi)))
      (Ty.app_ok θ g hθ r (Ty.NF_arr.mp hn).2 (fun i hi => h i (Or.inr hi)))
  | .adt _ ts, hn, h => by
    simp only [Ty.app, Ty.ok]
    exact Ty.appList_ok θ g hθ ts (Ty.NF_adt.mp hn) (by simpa [gensOf] using h)

theorem Ty.appList_ok (θ : Nat → Ty) (g : Nat) (hθ : ∀ n, (θ n).ok g = true) :
    ∀ ts : List Ty, (∀ t ∈ ts, Ty.NF t) → (∀ i ∈ gensOfList ts, i < g) →
      Ty.okList g (Ty.appList θ ts) = true
  | [], _, _ => rfl
  | t :: ts, hn, h => by
    simp only [Ty.appList, Ty.okList, Bool.and_eq_true]
    simp only [gensOfList, List.mem_append] at h
    exact ⟨Ty.app_ok θ g hθ t (hn t (List.mem_cons_self ..)) (fun i hi => h i (Or.inl hi)),
      Ty.appList_ok θ g hθ ts (fun u hu => hn u (List.mem_cons_of_mem _ hu))
        (fun i hi => h i (Or.inr hi))⟩
end

theorem Ty.app_solved {θ : Nat → Ty} (hθ : ∀ n, (θ n).Solved) {sz g : Nat} {t : Ty}
    (ht : Ty.WF sz g t) (hn : Ty.NF t) : (Ty.app θ t).ok g = true :=
  Ty.app_ok θ g (fun n => Ty.ok_mono (Nat.zero_le g) _ (hθ n)) t hn ht.2

/-! ### Instantiation commutes with grounding -/

theorem instTyList_eq_map (ms : Array Ty) (ts : List Ty) :
    instTyList ms ts = ts.map (instTy ms) := by
  induction ts with
  | nil => rfl
  | cons t ts ih => simp [instTyList, ih]

mutual
theorem Ty.inst_of_ok (ts : List Ty) : ∀ t : Ty, t.ok 0 = true → t.inst ts = t
  | .named _, _ => rfl
  | .mv _, _ => rfl
  | .gen i, h => by simp [Ty.ok] at h
  | .skolem _, _ => rfl
  | .int, _ => rfl
  | .bool, _ => rfl
  | .str, _ => rfl
  | .unit, _ => rfl
  | .tup us, h => by
    simp only [Ty.ok] at h
    simp only [Ty.inst]
    rw [Ty.instList_of_ok ts us h]
  | .arr ps r e, h => by
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true'] at h
    simp only [Ty.inst]
    rw [Ty.instList_of_ok ts ps h.1.1, Ty.inst_of_ok ts r h.1.2]
    exact mkArr_keep (by simpa using h.2)
  | .adt _ us, h => by
    simp only [Ty.ok] at h
    simp only [Ty.inst]
    rw [Ty.instList_of_ok ts us h]

theorem Ty.instList_of_ok (ts : List Ty) : ∀ us : List Ty, Ty.okList 0 us = true →
    Ty.instList ts us = us
  | [], _ => rfl
  | t :: us, h => by
    simp only [Ty.okList, Bool.and_eq_true] at h
    simp only [Ty.instList]
    rw [Ty.inst_of_ok ts t h.1, Ty.instList_of_ok ts us h.2]
end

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

-- `instTy` of the checker (fresh variables for the quantified ones), then grounded, is the
-- scheme's grounding instantiated at the images of those variables.
mutual
theorem app_instTy (θ : Nat → Ty) (hθ : ∀ n, (θ n).ok 0 = true) (ms : Array Ty) :
    ∀ t : Ty, (∀ i ∈ gensOf t, i < ms.size) →
      Ty.app θ (instTy ms t) = Ty.inst (ms.toList.map (Ty.app θ)) (Ty.app θ t)
  | .mv n, _ => by
    simp only [instTy, Ty.app]
    exact (Ty.inst_of_ok _ _ (hθ n)).symm
  | .named _, _ => rfl
  | .skolem _, _ => rfl
  | .gen i, h => by
    have hi : i < ms.size := h i (by simp [gensOf])
    rw [instTy_gen_eq ms i hi]
    simp [Ty.app, Ty.inst, hi]
  | .int, _ => rfl
  | .bool, _ => rfl
  | .str, _ => rfl
  | .unit, _ => rfl
  | .tup ts, h => by
    have := app_instTyList θ hθ ms ts (by simpa [gensOf] using h)
    rw [Ty.appList_eq_map, Ty.instList_eq_map, Ty.appList_eq_map] at this
    simp only [instTy, Ty.app_tup, Ty.inst, Ty.instList_eq_map, Ty.tup.injEq]
    simpa [instTyList_eq_map] using this
  | .arr ps r e, h => by
    simp only [gensOf, List.mem_append] at h
    have h1 := app_instTyList θ hθ ms ps (fun i hi => h i (Or.inl hi))
    have h2 := app_instTy θ hθ ms r (fun i hi => h i (Or.inr hi))
    rw [Ty.appList_eq_map, Ty.instList_eq_map, Ty.appList_eq_map] at h1
    simp only [instTyList_eq_map, List.map_map] at h1
    simp only [instTy, Ty.app_arr, Ty.inst_mkArr, instTyList_eq_map, List.map_map]
    rw [h2, h1]
  | .adt n ts, h => by
    have := app_instTyList θ hθ ms ts (by simpa [gensOf] using h)
    rw [Ty.appList_eq_map, Ty.instList_eq_map, Ty.appList_eq_map] at this
    simp only [instTy, Ty.app_adt, Ty.inst, Ty.instList_eq_map, Ty.adt.injEq, true_and]
    simpa [instTyList_eq_map] using this

theorem app_instTyList (θ : Nat → Ty) (hθ : ∀ n, (θ n).ok 0 = true) (ms : Array Ty) :
    ∀ ts : List Ty, (∀ i ∈ gensOfList ts, i < ms.size) →
      Ty.appList θ (instTyList ms ts) =
        Ty.instList (ms.toList.map (Ty.app θ)) (Ty.appList θ ts)
  | [], _ => rfl
  | t :: ts, h => by
    simp only [gensOfList, List.mem_append] at h
    simp only [instTyList, Ty.appList, Ty.instList]
    rw [app_instTy θ hθ ms t (fun i hi => h i (Or.inl hi)),
      app_instTyList θ hθ ms ts (fun i hi => h i (Or.inr hi))]
end

/-! ### Solving groundings and growing states -/

/-- `θ` solves `s`: it grounds every binding of `s` consistently, and to solved types. An unbound
metavariable is grounded to any solved type. -/
structure Solves (θ : Nat → Ty) (s : CState) : Prop where
  bound : ∀ (n : Nat) (t : Ty), s.subst[n]? = some (some t) → θ n = Ty.app θ t
  solved : ∀ n, Ty.Solved (θ n)

/-- A grounding that solves the later state solves the earlier one. -/
theorem Solves.back {θ : Nat → Ty} {s1 s2 : CState} (h : Solves θ s2) (e : Ext s1 s2) :
    Solves θ s1 :=
  ⟨fun n t hn => h.bound n t (e.bound hn), h.solved⟩

/-- Close a goal `Solves θ s_i` from `Solves θ s_n` and the chain of `Ext` facts in context. -/
syntax "solves_close" : tactic
macro_rules
  | `(tactic| solves_close) =>
    `(tactic| repeat' (first | assumption | (refine Solves.back ?_ ‹Ext _ _›)))

/-! ### Proof automation for the soundness layer

`wp_step` (`CheckWF.lean`) has one rule per checker function, each a leaf lemma that proves only
well-formedness. This layer's leaf lemmas also carry `Ext` and `Solves` facts, so it has its own
`sound_step`, with the generic rules and its own leaf rules. A rule of one tactic is never tried by
the other, so a failing leaf here cannot fall back to a lemma that says less. `leaf` and `wf_close`
are shared: they close well-formedness goals and know no checker function. -/

syntax "sound_step" : tactic

/-- Close a goal about named-freeness: from a hypothesis, from the pieces of one, or along the chain
of `Ext` facts in context (`Ext` carries the preservation of a named-free substitution). -/
syntax "nf_close" : tactic
syntax "nf_rule" : tactic

macro_rules
  | `(tactic| nf_rule) => `(tactic| assumption)
macro_rules
  | `(tactic| nf_rule) => `(tactic| (refine Ext.nf ‹Ext _ _› ?_; nf_close))
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF_bool)
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF_int)
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF_str)
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF_unit)
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF_mv)
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF_skolem)
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF.of_mv ‹_›)
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF.arr_res ‹_›)
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF.arr_params ‹_›)
macro_rules
  | `(tactic| nf_rule) =>
    `(tactic| exact Ty.NF.arr_params ‹_› _ (List.mem_cons_self ..))
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF.arr_take ‹_› _)
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF.arr_drop ‹_› _)
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF.tup_params ‹_›)
macro_rules
  | `(tactic| nf_rule) => `(tactic| (apply Ty.NF_tup.mpr; nf_close))
macro_rules
  | `(tactic| nf_rule) => `(tactic| exact Ty.NF.adt_params ‹_›)
macro_rules
  | `(tactic| nf_rule) => `(tactic| (refine Ty.NF_adt.mpr ?_; nf_close))
macro_rules
  | `(tactic| nf_rule) => `(tactic| (rw [Ty.NF_mkArr]; constructor <;> nf_close))
macro_rules
  | `(tactic| nf_rule) => `(tactic| (refine Ty.NF.list_cons ?_ ?_ <;> nf_close))
macro_rules
  | `(tactic| nf_rule) =>
    `(tactic| (intro t ht; have h1 := List.mem_singleton.mp ht; subst h1; nf_close))

/-- Run the rules with errors thrown, not logged, so a failing rule falls back to the next. -/
macro_rules
  | `(tactic| nf_close) => `(tactic| first | nf_rule | fail "nf_close")

/-- `leaf`, with `nf_close` for the named-freeness preconditions. -/
macro "sleaf " lem:term : tactic =>
  `(tactic| ((with_reducible apply $lem);
             (all_goals first | wf_close | nf_close | (case' h => (intro _ _; intros; try subst_vars)))))

macro_rules
  | `(tactic| sound_step) => `(tactic| split)
macro_rules
  | `(tactic| sound_step) => `(tactic| dsimp only)
macro_rules
  | `(tactic| sound_step) => `(tactic| exact Wp.reject' _ _)
macro_rules
  | `(tactic| sound_step) => `(tactic| exact Wp.fuel')
macro_rules
  | `(tactic| sound_step) => `(tactic| with_reducible refine Wp.pure' ?_)
macro_rules
  | `(tactic| sound_step) => `(tactic| with_reducible refine Wp.modify' ?_)
macro_rules
  | `(tactic| sound_step) => `(tactic| with_reducible refine Wp.bind ?_)
macro_rules
  | `(tactic| sound_step) => `(tactic| with_reducible refine Wp.map' _ ?_)
macro_rules
  | `(tactic| sound_step) => `(tactic| sleaf fresh_leaf)
macro_rules
  | `(tactic| sound_step) => `(tactic| sleaf freshSkolem_leaf)
macro_rules
  | `(tactic| sound_step) => `(tactic| sleaf freshN_wp)

theorem Wp.and' {α : Type} {x : M α} {Q1 Q2 : α → CState → Prop} {s : CState} (h1 : Wp x Q1 s)
    (h2 : Wp x Q2 s) : Wp x (fun a s' => Q1 a s' ∧ Q2 a s') s :=
  fun n a s' hr => ⟨h1 n a s' hr, h2 n a s' hr⟩

/-- `shallow`'s result grounds like its argument. -/
theorem shallowF_app : ∀ (k : Nat) (t : Ty) (s : CState),
    Wp (shallowF k t) (fun r s' => s' = s ∧ ∀ θ, Solves θ s → Ty.app θ r = Ty.app θ t) s := by
  intro k
  induction k with
  | zero => intro t s; exact Wp.fuel'
  | succ k ih =>
    intro t s
    cases t with
    | mv n =>
      simp only [shallowF]
      refine Wp.bind (Wp.get' ?_)
      split
      · rename_i t' hb
        refine Wp.mono (ih t' s) ?_
        intro r s' ⟨e, h⟩
        refine ⟨e, fun θ hθ => ?_⟩
        rw [h θ hθ]
        simp only [Ty.app]
        exact (hθ.bound n t' hb).symm
      · exact Wp.pure' ⟨rfl, fun _ _ => rfl⟩
    | _ => simp only [shallowF]; exact Wp.pure' ⟨rfl, fun _ _ => rfl⟩

/-- `shallow`'s result is named-free when its argument and the state are. -/
theorem shallowF_nf : ∀ (k : Nat) (t : Ty) (s : CState), s.NF → t.NF →
    Wp (shallowF k t) (fun r s' => s' = s ∧ r.NF) s := by
  intro k
  induction k with
  | zero => intro t s _ _; exact Wp.fuel'
  | succ k ih =>
    intro t s hn ht
    cases t with
    | mv n =>
      simp only [shallowF]
      refine Wp.bind (Wp.get' ?_)
      split
      · rename_i t' hb
        exact ih t' s hn (hn n t' hb)
      · exact Wp.pure' ⟨rfl, ht⟩
    | _ => simp only [shallowF]; exact Wp.pure' ⟨rfl, ht⟩

theorem shallow_leaf {Q : Ty → CState → Prop} {s : CState} {t : Ty} (hs : s.WF) (hnf : s.NF)
    (ht : Ty.WF s.sz 0 t) (htn : t.NF)
    (h : ∀ r s', s' = s → Ty.WF s.sz 0 r → r.NF → (∀ m, r = .mv m → s.Unbound m) →
      (∀ θ, Solves θ s → Ty.app θ r = Ty.app θ t) → Q r s') : Wp (shallow t) Q s := by
  have h1 := shallow_wp
    (Q := fun r s' => s' = s ∧ Ty.WF s.sz 0 r ∧ (∀ m, r = .mv m → s.Unbound m))
    hs ht (fun r s' e hr hu => ⟨e, hr, hu⟩)
  have h2 : Wp (shallow t) (fun r s' => s' = s ∧ ∀ θ, Solves θ s → Ty.app θ r = Ty.app θ t) s := by
    unfold shallow
    exact Wp.bind (Wp.read' fun n => shallowF_app n t s)
  have h3 : Wp (shallow t) (fun r s' => s' = s ∧ r.NF) s := by
    unfold shallow
    exact Wp.bind (Wp.read' fun n => shallowF_nf n t s hnf htn)
  exact Wp.mono (Wp.and' (Wp.and' h1 h2) h3)
    fun r s' ⟨⟨⟨e, hr, hu⟩, _, hf⟩, _, hrn⟩ => h r s' e hr hrn hu hf

/-! ### Grounding a mapped list -/

theorem appList_of_forall₂ {θ : Nat → Ty} :
    ∀ {as bs : List Ty}, All2 (fun a b => Ty.app θ b = Ty.app θ a) as bs →
      Ty.appList θ bs = Ty.appList θ as
  | _, _, All2.nil => rfl
  | _, _, All2.cons h hs => by
    simp only [Ty.appList]
    rw [h, appList_of_forall₂ hs]

/-! ### `zonk` -/

theorem zonkF_app : ∀ (k : Nat) (t : Ty) (s : CState),
    Wp (zonkF k t) (fun r s' => s' = s ∧ ∀ θ, Solves θ s → Ty.app θ r = Ty.app θ t) s := by
  intro k
  induction k with
  | zero => intro t s; exact Wp.fuel'
  | succ k ih =>
    intro t s
    simp only [zonkF]
    refine Wp.bind (Wp.mono (Wp.and' (shallowF_eq k t s) (shallowF_app k t s)) ?_)
    intro t' s1 ⟨e1, e1', h1⟩
    subst e1
    have hlist : ∀ ts : List Ty, Wp (ts.mapM (zonkF k)) (fun bs s2 => s2 = s1 ∧
        ∀ θ, Solves θ s1 → Ty.appList θ bs = Ty.appList θ ts) s1 := by
      intro ts
      refine Wp.mono (Wp.mapM_ext (f := zonkF k) (l := ts) (s := s1) (fun s2 => s2 = s1)
        (fun s2 a b => ∀ θ, Solves θ s2 → Ty.app θ b = Ty.app θ a) ?_ rfl ?_) ?_
      · intro s2 s3 a b e h θ hθ; exact h θ (hθ.back e)
      · intro a ha s2 hs2 _
        subst hs2
        refine Wp.mono (ih a s2) ?_
        intro r s' ⟨hs', h⟩
        subst hs'
        exact ⟨rfl, Ext.refl _, h⟩
      · intro bs s2 ⟨i2, _, hr⟩
        subst i2
        exact ⟨rfl, fun θ hθ => appList_of_forall₂ (All2.imp (fun a b h => h θ hθ) hr)⟩
    cases t' with
    | tup ts =>
      dsimp only
      refine Wp.bind (Wp.mono (hlist ts) ?_)
      intro bs s2 ⟨e2, hb⟩
      subst e2
      refine Wp.pure' ⟨rfl, fun θ hθ => ?_⟩
      rw [← h1 θ hθ]
      simp only [Ty.app_tup, ← Ty.appList_eq_map]
      rw [hb θ hθ]
    | arr ps r e =>
      dsimp only
      refine Wp.bind (Wp.mono (hlist ps) ?_)
      intro bs s2 ⟨e2, hb⟩
      subst e2
      refine Wp.bind (Wp.mono (ih r s2) ?_)
      intro r' s3 ⟨e3, hr'⟩
      subst e3
      refine Wp.pure' ⟨rfl, fun θ hθ => ?_⟩
      rw [Ty.app_mkArr, ← Ty.appList_eq_map, hb θ hθ, hr' θ hθ]
      have := h1 θ hθ
      rw [Ty.app_arr, ← Ty.appList_eq_map] at this
      exact this
    | adt n ts =>
      dsimp only
      refine Wp.bind (Wp.mono (hlist ts) ?_)
      intro bs s2 ⟨e2, hb⟩
      subst e2
      refine Wp.pure' ⟨rfl, fun θ hθ => ?_⟩
      rw [← h1 θ hθ]
      simp only [Ty.app_adt, ← Ty.appList_eq_map]
      rw [hb θ hθ]
    | _ => dsimp only; exact Wp.pure' ⟨rfl, h1⟩

theorem zonk_app (t : Ty) (s : CState) :
    Wp (zonk t) (fun r s' => s' = s ∧ ∀ θ, Solves θ s → Ty.app θ r = Ty.app θ t) s := by
  unfold zonk
  exact Wp.bind (Wp.read' fun n => zonkF_app n t s)

/-- `zonk`'s result is named-free when its argument and the state are. -/
theorem zonkF_nf : ∀ (k : Nat) (t : Ty) (s : CState), s.NF → t.NF →
    Wp (zonkF k t) (fun r s' => s' = s ∧ r.NF) s := by
  intro k
  induction k with
  | zero => intro t s _ _; exact Wp.fuel'
  | succ k ih =>
    intro t s hn ht
    simp only [zonkF]
    refine Wp.bind (Wp.mono (Wp.and' (shallowF_eq k t s) (shallowF_nf k t s hn ht)) ?_)
    intro t' s1 ⟨e1, e1', ht'⟩
    subst e1
    have hlist : ∀ ts : List Ty, (∀ t ∈ ts, t.NF) →
        Wp (ts.mapM (zonkF k)) (fun bs s2 => s2 = s1 ∧ ∀ b ∈ bs, b.NF) s1 := by
      intro ts hts
      refine Wp.mono (Wp.mapM (f := zonkF k) (l := ts) (s := s1) (fun s2 => s2 = s1)
        (fun _ b => b.NF) (fun _ _ _ _ hb => hb) rfl ?_) fun _ s2 ⟨i, _, hb⟩ => ⟨i, hb⟩
      intro a ha s2 hs2 _
      subst hs2
      refine Wp.mono (ih a s2 hn (hts a ha)) ?_
      intro r s' ⟨hs', hr⟩
      subst hs'
      exact ⟨rfl, Nat.le_refl _, hr⟩
    cases t' with
    | tup ts =>
      dsimp only
      refine Wp.bind (Wp.mono (hlist ts (Ty.NF_tup.mp ht')) ?_)
      intro bs s2 ⟨e2, hb⟩
      subst e2
      exact Wp.pure' ⟨rfl, Ty.NF_tup.mpr hb⟩
    | arr ps r e =>
      dsimp only
      refine Wp.bind (Wp.mono (hlist ps (Ty.NF_arr.mp ht').1) ?_)
      intro bs s2 ⟨e2, hb⟩
      subst e2
      refine Wp.bind (Wp.mono (ih r s2 hn (Ty.NF_arr.mp ht').2) ?_)
      intro r' s3 ⟨e3, hr'⟩
      subst e3
      exact Wp.pure' ⟨rfl, Ty.NF_mkArr.mpr ⟨hb, hr'⟩⟩
    | adt n ts =>
      dsimp only
      refine Wp.bind (Wp.mono (hlist ts (Ty.NF_adt.mp ht')) ?_)
      intro bs s2 ⟨e2, hb⟩
      subst e2
      exact Wp.pure' ⟨rfl, Ty.NF_adt.mpr hb⟩
    | _ => dsimp only; exact Wp.pure' ⟨rfl, ht'⟩

theorem zonk_nf (t : Ty) (s : CState) (hnf : s.NF) (htn : t.NF) :
    Wp (zonk t) (fun r s' => s' = s ∧ r.NF) s := by
  unfold zonk
  exact Wp.bind (Wp.read' fun n => zonkF_nf n t s hnf htn)

theorem zonk_leaf {Q : Ty → CState → Prop} {s : CState} {t : Ty} (hs : s.WF) (hnf : s.NF)
    (ht : Ty.WF s.sz 0 t) (htn : t.NF)
    (h : ∀ r s', s' = s → Ty.WF s.sz 0 r → r.NF → (∀ m ∈ metasOf r, s.Unbound m) →
      (∀ θ, Solves θ s → Ty.app θ r = Ty.app θ t) → Q r s') : Wp (zonk t) Q s := by
  have h1 := zonk_wp
    (Q := fun r s' => s' = s ∧ Ty.WF s.sz 0 r ∧ (∀ m ∈ metasOf r, s.Unbound m))
    hs ht (fun r s' e hr hu => ⟨e, hr, hu⟩)
  exact Wp.mono (Wp.and' (Wp.and' h1 (zonk_app t s)) (zonk_nf t s hnf htn))
    fun r s' ⟨⟨⟨e, hr, hu⟩, _, hf⟩, _, hrn⟩ => h r s' e hr hrn hu hf

theorem bindMeta_leaf {Q : PUnit → CState → Prop} {s : CState} {n : Nat} {t : Ty} (hs : s.WF)
    (hnf : s.NF) (hn : n < s.sz) (hu : s.Unbound n) (ht : Ty.WF s.sz 0 t) (htn : t.NF)
    (h : ∀ s', s'.sz = s.sz → Ext s s' → s'.WF → (∀ θ, Solves θ s' → θ n = Ty.app θ t) →
      Q ⟨⟩ s') : Wp (bindMeta n t) Q s := by
  unfold bindMeta
  refine Wp.bind (zonk_leaf hs hnf ht htn ?_)
  intro t' s1 e1 ht' htn' hu' hz
  subst e1
  repeat' sound_step
  rename_i hocc
  have hn' : n < s1.subst.size := hn
  have hv : s1.NF → ∀ t0, some t' = some t0 → Ty.NF t0 := fun _ t0 e => by cases e; exact htn'
  have hext : Ext s1 { s1 with subst := s1.subst.set! n (some t') } := Ext.set hu hv rfl
  refine h _ ?_ hext ?_ ?_
  · simp [CState.sz]
  · exact hs.bind hn ht' hu' (by simpa [occursIn] using hocc) rfl
  · intro θ hθ
    have hb := hθ.bound n t' (by simp [Array.set!_eq_setIfInBounds, hn'])
    rw [hb, hz θ (hθ.back hext)]

/-! ### Instantiation -/

mutual
/-- Instantiating a named-free type with named-free types is named-free. -/
theorem instTy_nf {ms : Array Ty} (hms : ∀ u ∈ ms, Ty.NF u) :
    ∀ t : Ty, Ty.NF t → (∀ i ∈ gensOf t, i < ms.size) → Ty.NF (instTy ms t)
  | .gen i, _, h => by
    have hi : i < ms.size := h i (by simp [gensOf])
    rw [instTy_gen_eq ms i hi]
    exact hms _ (Array.getElem_mem hi)
  | .tup ts, hn, h => by
    simp only [instTy]
    exact Ty.NF_tup.mpr (instTyList_nf hms ts (Ty.NF_tup.mp hn) (by simpa [gensOf] using h))
  | .arr ps r e, hn, h => by
    simp only [instTy]
    simp only [gensOf, List.mem_append] at h
    exact Ty.NF_arr.mpr ⟨instTyList_nf hms ps (Ty.NF_arr.mp hn).1 (fun i hi => h i (Or.inl hi)),
      instTy_nf hms r (Ty.NF_arr.mp hn).2 (fun i hi => h i (Or.inr hi))⟩
  | .mv _, _, _ => by simp [instTy]
  | .named _, hn, _ => by simp at hn
  | .skolem _, _, _ => by simp [instTy]
  | .int, _, _ => by simp [instTy]
  | .bool, _, _ => by simp [instTy]
  | .str, _, _ => by simp [instTy]
  | .unit, _, _ => by simp [instTy]
  | .adt _ ts, hn, h => by
    simp only [instTy]
    exact Ty.NF_adt.mpr (instTyList_nf hms ts (Ty.NF_adt.mp hn) (by simpa [gensOf] using h))

theorem instTyList_nf {ms : Array Ty} (hms : ∀ u ∈ ms, Ty.NF u) :
    ∀ ts : List Ty, (∀ t ∈ ts, Ty.NF t) → (∀ i ∈ gensOfList ts, i < ms.size) →
      ∀ t ∈ instTyList ms ts, Ty.NF t
  | [], _, _ => by simp [instTyList]
  | t :: ts, hn, h => by
    simp only [gensOfList, List.mem_append] at h
    simp only [instTyList, List.mem_cons]
    rintro u (rfl | hu)
    · exact instTy_nf hms t (hn t (List.mem_cons_self ..)) (fun i hi => h i (Or.inl hi))
    · exact instTyList_nf hms ts (fun t ht => hn t (List.mem_cons_of_mem _ ht))
        (fun i hi => h i (Or.inr hi)) u hu
end

theorem instantiate_leaf {Q : Ty → CState → Prop} {s : CState} {n : Nat} {t : Ty} (hs : s.WF)
    (ht : Ty.WF s.sz n t) (htn : t.NF)
    (h : ∀ r s', Ext s s' → s'.WF → Ty.WF s'.sz 0 r → r.NF →
      (∃ ms : Array Ty, ms.size = n ∧ (∀ u ∈ ms, ∃ j, u = .mv j) ∧ r = instTy ms t) →
      Q r s') : Wp (instantiate n t) Q s := by
  unfold instantiate
  dsimp only
  simp only [Std.Legacy.Range.forIn_eq_forIn_range']
  refine Wp.bind (fresh_push_loop_sound _ #[] hs (by simp) (by simp) ?_)
  intro ms s1 e1 h1 hsz hm hms
  have hsz' : ms.size = n := by simpa using hsz
  refine Wp.pure' (h _ s1 e1 h1 ?_ ?_ ⟨ms, hsz', hm, rfl⟩)
  · exact instTy_wf (n := n) hsz' hms t (ht.mono e1.sz (Nat.le_refl _))
  · refine instTy_nf (fun u hu => ?_) t htn (hsz' ▸ ht.2)
    obtain ⟨j, rfl⟩ := hm u hu
    exact Ty.NF_mv

end SproutCore
