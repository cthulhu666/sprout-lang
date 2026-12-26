import SproutCore.FlowsLemmas

/-!
# `Flows` is transitive; `Peel` through a flow (docs/lean-model-v0.md §9, 2d-4a)

The run-time typing (2d-4b) has a subsumption rule, so its inversions go through chains of `Flows`,
and a call typed at a callee's expected type must be re-typed at the actual one:

* inversions of `Flows` for each form of its target and its source (`Flows.to_*`, `Flows.*_inv`);
* `Flows.trans` and `FlowsAll.trans`. A parameter and a contravariant argument reverse direction,
  so no induction on one derivation works; the induction is on the size of the MIDDLE type, which
  every step takes to a component. No `Solved` premise is needed (`Flows` itself never looks at
  one);
* `Peel.of_flows`: `Peel` through a flow. A solved type is the chain of its curried levels
  (`Levels`, by `Ty.uncons`); for a solved type `Peel` and `Levels` agree (`peel_of_levels`,
  `levels_of_peel`), and a flow compares the two chains level by level (`Levels.of_flows`).
-/

namespace SproutCore.Judgment

variable {V : VTab}

/-- The effect order is transitive. -/
theorem Eff.le_trans {a b c : Eff} (h1 : a.le b = true) (h2 : b.le c = true) : a.le c = true := by
  cases a <;> cases b <;> cases c <;> simp_all [Eff.le]

/-- Joining is monotone in both arguments. -/
theorem Eff.join_le_join {a b c d : Eff} (h1 : a.le b = true) (h2 : c.le d = true) :
    (a.join c).le (b.join d) = true := by
  cases a <;> cases b <;> cases c <;> cases d <;> simp_all [Eff.le, Eff.join]

/-! ### What a flow leaves of its source or target -/

/-- Only `String` flows out of `String`. -/
theorem Flows.str_inv {s : Ty} (h : Flows V .str s) : s = .str := by
  cases h with
  | str => rfl
  | arr _ _ _ _ _ _ _ _ h1 => simp [Ty.uncons] at h1

/-- Only `Unit` flows out of `Unit`. -/
theorem Flows.unit_inv {s : Ty} (h : Flows V .unit s) : s = .unit := by
  cases h with
  | unit => rfl
  | arr _ _ _ _ _ _ _ _ h1 => simp [Ty.uncons] at h1

/-- Only `String` flows into `String`. -/
theorem Flows.to_str {a : Ty} (h : Flows V a .str) : a = .str := by
  cases h with
  | str => rfl
  | arr _ _ _ _ _ _ _ _ _ h2 => simp [Ty.uncons] at h2

/-- Only `Unit` flows into `Unit`. -/
theorem Flows.to_unit {a : Ty} (h : Flows V a .unit) : a = .unit := by
  cases h with
  | unit => rfl
  | arr _ _ _ _ _ _ _ _ _ h2 => simp [Ty.uncons] at h2

/-- A tuple is the target of a tuple of flows. -/
theorem Flows.to_tup {a : Ty} {bs : List Ty} (h : Flows V a (.tup bs)) :
    ∃ as, a = .tup as ∧ FlowsAll V as bs := by
  cases h with
  | tup as _ h => exact ⟨as, rfl, h⟩
  | arr _ _ _ _ _ _ _ _ _ h2 => simp [Ty.uncons] at h2

/-- A tuple flows only into a tuple, pointwise. -/
theorem Flows.tup_inv {as : List Ty} {c : Ty} (h : Flows V (.tup as) c) :
    ∃ bs, c = .tup bs ∧ FlowsAll V as bs := by
  cases h with
  | tup _ bs h => exact ⟨bs, rfl, h⟩
  | arr _ _ _ _ _ _ _ _ h1 => simp [Ty.uncons] at h1

/-- A declared type is the target only of the same declared type, at flowing arguments. -/
theorem Flows.to_adt {a : Ty} {n : String} {bs : List Ty} (h : Flows V a (.adt n bs)) :
    ∃ as, a = .adt n as ∧ as.length = bs.length ∧
      ∀ p ∈ argPairs V n as bs, Flows V p.1 p.2 := by
  cases h with
  | adt _ as _ hl hp => exact ⟨as, rfl, hl, hp⟩
  | arr _ _ _ _ _ _ _ _ _ h2 => simp [Ty.uncons] at h2

/-- A declared type flows only into the same declared type, at flowing arguments. -/
theorem Flows.adt_inv {n : String} {as : List Ty} {c : Ty} (h : Flows V (.adt n as) c) :
    ∃ bs, c = .adt n bs ∧ as.length = bs.length ∧
      ∀ p ∈ argPairs V n as bs, Flows V p.1 p.2 := by
  cases h with
  | adt _ _ bs hl hp => exact ⟨bs, rfl, hl, hp⟩
  | arr _ _ _ _ _ _ _ _ h1 => simp [Ty.uncons] at h1

/-- What flows into an arrow with a first curried level: an arrow with one, whose parameter
accepts the target's, whose effect is below, and whose rest flows into the target's. -/
theorem Flows.to_arr {a b pb rb : Ty} {eb : Eff} (hb : b.uncons = some (pb, eb, rb))
    (h : Flows V a b) :
    ∃ pa ea ra, a.uncons = some (pa, ea, ra) ∧ Flows V pb pa ∧ ea.le eb = true ∧
      Flows V ra rb := by
  cases h with
  | arr a0 e0 pa0 pe0 ra0 re0 ea0 ee0 h1 h2 h3 h4 h5 =>
    rw [hb] at h2
    cases h2
    exact ⟨_, _, _, h1, h3, h4, h5⟩
  | _ => simp [Ty.uncons] at hb

/-- What an arrow with a first curried level flows into. -/
theorem Flows.arr_inv {a c pa ra : Ty} {ea : Eff} (ha : a.uncons = some (pa, ea, ra))
    (h : Flows V a c) :
    ∃ pc ec rc, c.uncons = some (pc, ec, rc) ∧ Flows V pc pa ∧ ea.le ec = true ∧
      Flows V ra rc := by
  cases h with
  | arr a0 e0 pa0 pe0 ra0 re0 ea0 ee0 h1 h2 h3 h4 h5 =>
    rw [ha] at h1
    cases h1
    exact ⟨_, _, _, h2, h3, h4, h5⟩
  | _ => simp [Ty.uncons] at ha

/-- What flows into `() -> T`: a `() -> U`. -/
theorem Flows.to_nullary {a rb : Ty} {eb : Eff} (h : Flows V a (.arr [] rb eb)) :
    ∃ ra ea, a = .arr [] ra ea ∧ Flows V ra rb ∧ ea.le eb = true := by
  cases h with
  | nullary ra _ ea _ h1 h2 => exact ⟨ra, ea, rfl, h1, h2⟩
  | arr _ _ _ _ _ _ _ _ _ h2 => simp [Ty.uncons] at h2

/-- What `() -> T` flows into: a `() -> U`. -/
theorem Flows.nullary_inv {ra : Ty} {ea : Eff} {c : Ty} (h : Flows V (.arr [] ra ea) c) :
    ∃ rc ec, c = .arr [] rc ec ∧ Flows V ra rc ∧ ea.le ec = true := by
  cases h with
  | nullary _ rc _ ec h1 h2 => exact ⟨rc, ec, rfl, h1, h2⟩
  | arr _ _ _ _ _ _ _ _ h1 => simp [Ty.uncons] at h1

/-! ### Transitivity -/

/-- A part of an arrow's first level is smaller than the arrow. -/
theorem Ty.sizeOf_uncons {b p r : Ty} {e : Eff} (h : b.uncons = some (p, e, r)) :
    sizeOf p < sizeOf b ∧ sizeOf r < sizeOf b := by
  cases b with
  | arr ps r0 e0 =>
    cases ps with
    | nil => simp [Ty.uncons] at h
    | cons p0 ps0 =>
      cases ps0 with
      | nil =>
        simp only [Ty.uncons, Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl, rfl⟩ := h
        simp; omega
      | cons q qs =>
        simp only [Ty.uncons, Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl, rfl⟩ := h
        simp; omega
  | _ => simp [Ty.uncons] at h

/-- Pointwise transitivity, given it for each middle element. -/
theorem FlowsAll.trans_gen : ∀ {as bs cs : List Ty},
    (∀ x y z, y ∈ bs → Flows V x y → Flows V y z → Flows V x z) →
    FlowsAll V as bs → FlowsAll V bs cs → FlowsAll V as cs
  | [], _, _, _, h1, h2 => by cases h1; cases h2; exact .nil
  | a :: as, _, _, H, h1, h2 => by
    cases h1 with
    | cons _ b _ bs' hab hrest =>
      cases h2 with
      | cons _ c _ cs' hbc hrest2 =>
        exact .cons _ _ _ _ (H a b c (List.mem_cons_self ..) hab hbc)
          (FlowsAll.trans_gen (fun x y z hy => H x y z (List.mem_cons_of_mem _ hy)) hrest hrest2)

/-- One type argument's pairs, through a middle argument. -/
theorem Variance.pairs_trans (v : Variance) {a b c : Ty}
    (T1 : Flows V a b → Flows V b c → Flows V a c)
    (T2 : Flows V c b → Flows V b a → Flows V c a)
    (h1 : ∀ p ∈ v.pairs a b, Flows V p.1 p.2) (h2 : ∀ p ∈ v.pairs b c, Flows V p.1 p.2) :
    ∀ p ∈ v.pairs a c, Flows V p.1 p.2 := by
  intro p hp
  cases v with
  | co =>
    simp only [Variance.pairs, List.mem_singleton] at hp h1 h2
    subst hp
    exact T1 (h1 _ rfl) (h2 _ rfl)
  | contra =>
    simp only [Variance.pairs, List.mem_singleton] at hp h1 h2
    subst hp
    exact T2 (h2 _ rfl) (h1 _ rfl)
  | inv =>
    simp only [Variance.pairs, List.mem_cons, List.not_mem_nil, or_false] at hp h1 h2
    rcases hp with rfl | rfl
    · exact T1 (h1 _ (Or.inl rfl)) (h2 _ (Or.inl rfl))
    · exact T2 (h2 _ (Or.inr rfl)) (h1 _ (Or.inr rfl))

/-- `argVars`, from any index on, through a middle list. -/
theorem argVars_trans (n : String) : ∀ (i : Nat) (as bs cs : List Ty),
    as.length = bs.length → bs.length = cs.length →
    (∀ x y z, y ∈ bs → Flows V x y → Flows V y z → Flows V x z) →
    (∀ q ∈ argVars V n i as bs, ∀ p ∈ q.1.pairs q.2.1 q.2.2, Flows V p.1 p.2) →
    (∀ q ∈ argVars V n i bs cs, ∀ p ∈ q.1.pairs q.2.1 q.2.2, Flows V p.1 p.2) →
    ∀ q ∈ argVars V n i as cs, ∀ p ∈ q.1.pairs q.2.1 q.2.2, Flows V p.1 p.2
  | _, [], [], [], _, _, _, _, _, q, hq => by simp [argVars] at hq
  | i, a :: as, b :: bs, c :: cs, hl1, hl2, H, h1, h2, q, hq => by
    simp only [argVars, List.mem_cons] at hq
    rcases hq with rfl | hq
    · exact Variance.pairs_trans _ (fun x y => H a b c (List.mem_cons_self ..) x y)
        (fun x y => H c b a (List.mem_cons_self ..) x y)
        (h1 (V n i, a, b) (by simp [argVars])) (h2 (V n i, b, c) (by simp [argVars]))
    · refine argVars_trans n (i + 1) as bs cs (by simpa using hl1) (by simpa using hl2)
        (fun x y z hy => H x y z (List.mem_cons_of_mem _ hy)) ?_ ?_ q hq
      · intro q' hq'
        exact h1 q' (by simp [argVars, hq'])
      · intro q' hq'
        exact h2 q' (by simp [argVars, hq'])
  | _, [], [], _ :: _, _, hl2, _, _, _, _, _ => by simp at hl2
  | _, [], _ :: _, _, hl1, _, _, _, _, _, _ => by simp at hl1
  | _, _ :: _, [], _, hl1, _, _, _, _, _, _ => by simp at hl1
  | _, _ :: _, _ :: _, [], _, hl2, _, _, _, _, _ => by simp at hl2

/-- A declared type's argument pairs, through a middle type's arguments. -/
theorem argPairs_trans (n : String) {as bs cs : List Ty} (hl1 : as.length = bs.length)
    (hl2 : bs.length = cs.length)
    (H : ∀ x y z, y ∈ bs → Flows V x y → Flows V y z → Flows V x z)
    (h1 : ∀ p ∈ argPairs V n as bs, Flows V p.1 p.2)
    (h2 : ∀ p ∈ argPairs V n bs cs, Flows V p.1 p.2) :
    ∀ p ∈ argPairs V n as cs, Flows V p.1 p.2 := by
  have key := argVars_trans (V := V) n 0 as bs cs hl1 hl2 H
    (fun q hq p hp => h1 p (by
      simp only [argPairs, List.mem_flatMap]
      exact ⟨q, hq, hp⟩))
    (fun q hq p hp => h2 p (by
      simp only [argPairs, List.mem_flatMap]
      exact ⟨q, hq, hp⟩))
  intro p hp
  simp only [argPairs, List.mem_flatMap] at hp
  obtain ⟨q, hq, hp⟩ := hp
  exact key q hq p hp

/-- Transitivity with a bound on the size of the middle type. -/
theorem Flows.trans_aux :
    ∀ (n : Nat) {a b c : Ty}, sizeOf b < n → Flows V a b → Flows V b c → Flows V a c
  | 0, _, _, _, hs, _, _ => by omega
  | n + 1, a, b, c, hs, h1, h2 => by
    cases h1 with
    | int => rw [Flows.int_inv h2]; exact .int
    | bool => rw [Flows.bool_inv h2]; exact .bool
    | str => rw [Flows.str_inv h2]; exact .str
    | unit => rw [Flows.unit_inv h2]; exact .unit
    | skolem k => rw [Flows.skolem_inv h2]; exact .skolem k
    | tup as bs hf =>
      obtain ⟨cs, rfl, h⟩ := Flows.tup_inv h2
      refine Flows.tup _ _ (FlowsAll.trans_gen ?_ hf h)
      intro x y z hy hxy hyz
      have := List.sizeOf_lt_of_mem hy
      simp at hs
      exact Flows.trans_aux n (by omega) hxy hyz
    | arr a e pa pe ra re ea ee ha he h3 h4 h5 =>
      obtain ⟨pc, ec, rc, hc, f1, f2, f3⟩ := Flows.arr_inv he h2
      obtain ⟨s1, s2⟩ := Ty.sizeOf_uncons he
      exact Flows.arr _ _ pa pc ra rc ea ec ha hc (Flows.trans_aux n (by omega) f1 h3)
        (Eff.le_trans h4 f2) (Flows.trans_aux n (by omega) h5 f3)
    | nullary ra re ea ee h3 h4 =>
      obtain ⟨rc, ec, rfl, f1, f2⟩ := Flows.nullary_inv h2
      simp at hs
      exact Flows.nullary _ _ _ _ (Flows.trans_aux n (by omega) h3 f1) (Eff.le_trans h4 f2)
    | adt k as bs hl hp =>
      obtain ⟨cs, rfl, hl2, hp2⟩ := Flows.adt_inv h2
      refine Flows.adt k as cs (hl.trans hl2) ?_
      refine argPairs_trans k hl hl2 ?_ hp hp2
      intro x y z hy hxy hyz
      have := List.sizeOf_lt_of_mem hy
      simp at hs
      exact Flows.trans_aux n (by omega) hxy hyz

/-- spec §7 rule 8: a value that flows into a slot, and a slot that flows into another, flow into
the second: what a chain of subsumptions reduces to. -/
theorem Flows.trans {a b c : Ty} (h1 : Flows V a b) (h2 : Flows V b c) : Flows V a c :=
  Flows.trans_aux (sizeOf b + 1) (Nat.lt_succ_self _) h1 h2

/-- `Flows.trans`, pointwise. -/
theorem FlowsAll.trans {as bs cs : List Ty} (h1 : FlowsAll V as bs) (h2 : FlowsAll V bs cs) :
    FlowsAll V as cs :=
  FlowsAll.trans_gen (fun _ _ _ _ a b => Flows.trans a b) h1 h2

/-! ### `Peel` through a flow -/

/-- The first curried level of an arrow is solved when the arrow is. -/
theorem Ty.ok_uncons {t p r : Ty} {e : Eff} (h : t.ok 0 = true) (hu : t.uncons = some (p, e, r)) :
    p.ok 0 = true ∧ r.ok 0 = true := by
  cases t with
  | arr ps r0 e0 =>
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true'] at h
    obtain ⟨⟨hps, hr0⟩, hm⟩ := h
    cases ps with
    | nil => simp [Ty.uncons] at hu
    | cons p0 ps0 =>
      simp only [Ty.okList, Bool.and_eq_true] at hps
      cases ps0 with
      | nil =>
        simp only [Ty.uncons, Option.some.injEq, Prod.mk.injEq] at hu
        obtain ⟨rfl, rfl, rfl⟩ := hu
        exact ⟨hps.1, hr0⟩
      | cons q qs =>
        simp only [Ty.uncons, Option.some.injEq, Prod.mk.injEq] at hu
        obtain ⟨rfl, rfl, rfl⟩ := hu
        refine ⟨hps.1, ?_⟩
        simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true']
        refine ⟨⟨hps.2, hr0⟩, ?_⟩
        simpa [Ty.mergeable] using hm
  | _ => simp [Ty.uncons] at hu

/-- A solved arrow's tail, after its first parameter, is a solved arrow. -/
theorem Ty.ok_arr_tail {p q : Ty} {qs : List Ty} {r : Ty} {e : Eff}
    (h : (Ty.arr (p :: q :: qs) r e).ok 0 = true) : (Ty.arr (q :: qs) r e).ok 0 = true :=
  (Ty.ok_uncons (p := p) (r := .arr (q :: qs) r e) (e := .pure) h (by simp [Ty.uncons])).2

/-- Dropping parameters from a solved arrow leaves a solved arrow, while some are left. -/
theorem Ty.ok_arr_drop {r : Ty} {e : Eff} : ∀ (ps : List Ty) (n : Nat), n < ps.length →
    (Ty.arr ps r e).ok 0 = true → (Ty.arr (ps.drop n) r e).ok 0 = true
  | [], n, h, _ => by simp at h
  | [p], n, h, hok => by
    simp at h
    subst h
    simpa using hok
  | p :: q :: qs, 0, _, hok => by simpa using hok
  | p :: q :: qs, n + 1, h, hok => by
    simpa using Ty.ok_arr_drop (q :: qs) n (by simp at h ⊢; omega) (Ty.ok_arr_tail hok)

/-- The curried levels of a type, by `Ty.uncons`: `Levels t n ss r e` is the first `n` of them,
with their parameters `ss`, what is left `r` and the join `e` of their effects. -/
inductive Levels : Ty → Nat → List Ty → Ty → Eff → Prop
  | one (t p r : Ty) (e : Eff) : t.uncons = some (p, e, r) → Levels t 1 [p] r e
  | step (t p t1 : Ty) (e1 : Eff) (k : Nat) (ss : List Ty) (r : Ty) (e2 : Eff) :
      t.uncons = some (p, e1, t1) → 0 < k → Levels t1 k ss r e2 →
      Levels t (k + 1) (p :: ss) r (e1.join e2)

/-- A solved type's levels are what `Peel` takes. -/
theorem peel_of_levels {t : Ty} {n : Nat} {ss : List Ty} {r : Ty} {e : Eff}
    (h : Levels t n ss r e) : t.ok 0 = true → Peel t n ss r e := by
  induction h with
  | one t p r e hu =>
    intro hok
    cases t with
    | arr ps R E =>
      cases ps with
      | nil => simp [Ty.uncons] at hu
      | cons p0 ps0 =>
        cases ps0 with
        | nil =>
          simp only [Ty.uncons, Option.some.injEq, Prod.mk.injEq] at hu
          obtain ⟨rfl, rfl, rfl⟩ := hu
          exact Peel.exact [p0] R E
        | cons q qs =>
          simp only [Ty.uncons, Option.some.injEq, Prod.mk.injEq] at hu
          obtain ⟨rfl, rfl, rfl⟩ := hu
          have h1 := Peel.rest (p0 :: q :: qs) R E 1 (by omega) (by simp)
          have hk := notMergeable_of_ok (Ty.ok_arr_tail hok)
          simpa [mkArr_keep hk] using h1
    | _ => simp [Ty.uncons] at hu
  | step t p t1 e1 k ss r e2 hu hk hl ih =>
    intro hok
    have ih := ih (Ty.ok_uncons hok hu).2
    cases t with
    | arr ps R E =>
      cases ps with
      | nil => simp [Ty.uncons] at hu
      | cons p0 ps0 =>
        cases ps0 with
        | nil =>
          simp only [Ty.uncons, Option.some.injEq, Prod.mk.injEq] at hu
          obtain ⟨rfl, rfl, rfl⟩ := hu
          have := Peel.over [p0] R E (k + 1) ss r e2 (by simp) (by simp; omega)
            (by simpa using ih)
          simpa using this
        | cons q qs =>
          simp only [Ty.uncons, Option.some.injEq, Prod.mk.injEq] at hu
          obtain ⟨rfl, rfl, rfl⟩ := hu
          have := peel_merge_arr (ps := [p0]) ih
          rw [Eff.join_pure_left, Nat.add_comm]
          simpa using this
    | _ => simp [Ty.uncons] at hu

/-- An arrow's stored parameters are that many levels, to its stored result. -/
theorem levels_exact (R : Ty) (E : Eff) : ∀ ps : List Ty, ps ≠ [] →
    Levels (.arr ps R E) ps.length ps R E
  | [], h => absurd rfl h
  | [p], _ => Levels.one _ p R E (by simp [Ty.uncons])
  | p :: q :: qs, _ => by
    have ih := levels_exact R E (q :: qs) (by simp)
    have := Levels.step (.arr (p :: q :: qs) R E) p (.arr (q :: qs) R E) .pure (q :: qs).length
      (q :: qs) R E (by simp [Ty.uncons]) (by simp) ih
    rw [Eff.join_pure_left] at this
    simpa using this

/-- Fewer levels than the stored parameters leave the solved tail arrow. -/
theorem levels_rest (R : Ty) (E : Eff) : ∀ (ps : List Ty) (n : Nat), 0 < n → n < ps.length →
    (Ty.arr ps R E).ok 0 = true →
    Levels (.arr ps R E) n (ps.take n) (.arr (ps.drop n) R E) .pure
  | [], n, h0, hn, _ => by simp at hn
  | [p], n, h0, hn, _ => by simp at hn; omega
  | p :: q :: qs, n, h0, hn, hok => by
    have hok' := Ty.ok_arr_tail hok
    by_cases h1 : n = 1
    · subst h1
      have := Levels.one (.arr (p :: q :: qs) R E) p (.arr (q :: qs) R E) .pure
        (by simp [Ty.uncons])
      simpa using this
    · obtain ⟨m, rfl⟩ : ∃ m, n = m + 1 := ⟨n - 1, by omega⟩
      have ih := levels_rest R E (q :: qs) m (by omega) (by simp at hn ⊢; omega) hok'
      have := Levels.step (.arr (p :: q :: qs) R E) p (.arr (q :: qs) R E) .pure m
        ((q :: qs).take m) (.arr ((q :: qs).drop m) R E) .pure (by simp [Ty.uncons]) (by omega) ih
      rw [Eff.join_pure_left] at this
      simpa using this

/-- More levels than the stored parameters continue into the result. -/
theorem levels_over (R : Ty) (E : Eff) (s2 : List Ty) (r2 : Ty) (e2 : Eff) :
    ∀ (ps : List Ty) (n : Nat), ps ≠ [] → ps.length < n →
      Levels R (n - ps.length) s2 r2 e2 → Levels (.arr ps R E) n (ps ++ s2) r2 (E.join e2)
  | [], _, h, _, _ => absurd rfl h
  | [p], n, _, hn, hl => by
    obtain ⟨m, rfl⟩ : ∃ m, n = m + 1 := ⟨n - 1, by omega⟩
    have := Levels.step (.arr [p] R E) p R E m s2 r2 e2 (by simp [Ty.uncons]) (by simpa using hn)
      (by simpa using hl)
    simpa using this
  | p :: q :: qs, n, _, hn, hl => by
    obtain ⟨m, rfl⟩ : ∃ m, n = m + 1 := ⟨n - 1, by omega⟩
    have ih := levels_over R E s2 r2 e2 (q :: qs) m (by simp) (by simp at hn ⊢; omega)
      (by simp at hl ⊢; simpa using hl)
    have := Levels.step (.arr (p :: q :: qs) R E) p (.arr (q :: qs) R E) .pure m
      ((q :: qs) ++ s2) r2 (E.join e2) (by simp [Ty.uncons]) (by simp at hn; omega) ih
    rw [Eff.join_pure_left] at this
    simpa using this

/-- For a solved type, what `Peel` takes with at least one argument is a run of its levels. -/
theorem levels_of_peel {t : Ty} {n : Nat} {ss : List Ty} {r : Ty} {e : Eff}
    (h : Peel t n ss r e) : t.ok 0 = true → 0 < n → Levels t n ss r e := by
  induction h with
  | exact ps r e =>
    intro _ hn
    exact levels_exact r e ps (by rintro rfl; simp at hn)
  | rest ps r e n h0 hn =>
    intro hok _
    have := levels_rest r e ps n h0 hn hok
    have hd : ps.drop n ≠ [] := by
      intro h'; have := congrArg List.length h'; simp at this; omega
    obtain ⟨x, xs, hx⟩ := List.exists_cons_of_ne_nil hd
    have hk := Ty.ok_arr_drop ps n hn hok
    rw [hx] at hk
    rw [hx] at this
    rw [hx, mkArr_keep (notMergeable_of_ok hk)]
    exact this
  | over ps r e n s2 r2 e2 hps hlt hp ih =>
    intro hok _
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true'] at hok
    have := levels_over r e s2 r2 e2 ps n hps hlt (ih hok.1.2 (by omega))
    exact this

/-- `Peel` at zero arguments is the `() -> T` arrow's own. -/
theorem peel_zero {t : Ty} {n : Nat} {ss : List Ty} {r : Ty} {e : Eff} (h : Peel t n ss r e)
    (hn : n = 0) : ∃ R, t = .arr [] R e ∧ ss = [] ∧ r = R := by
  induction h with
  | exact ps r e =>
    cases ps with
    | nil => exact ⟨r, rfl, rfl, rfl⟩
    | cons _ _ => simp at hn
  | rest => omega
  | over => omega

/-- A flow compares two chains of levels one by one: a flow into the levels of `b` is a flow into
the same number of levels of `a`, with the slots reversed and the effect below. -/
theorem Levels.of_flows {b : Ty} {n : Nat} {ss : List Ty} {r : Ty} {e : Eff}
    (hl : Levels b n ss r e) : ∀ {a : Ty}, Flows V a b →
      ∃ ss' r' e', Levels a n ss' r' e' ∧ FlowsAll V ss ss' ∧ Flows V r' r ∧
        e'.le e = true := by
  induction hl with
  | one t p r e hu =>
    intro a h
    obtain ⟨pa, ea, ra, ha, h1, h2, h3⟩ := Flows.to_arr hu h
    exact ⟨[pa], ra, ea, Levels.one a pa ra ea ha, FlowsAll.cons _ _ _ _ h1 FlowsAll.nil, h3,
      h2⟩
  | step t p t1 e1 k ss r e2 hu hk hl ih =>
    intro a h
    obtain ⟨pa, ea, ra, ha, h1, h2, h3⟩ := Flows.to_arr hu h
    obtain ⟨ss', r', e2', hL, hFA, hF, hle⟩ := ih h3
    exact ⟨pa :: ss', r', ea.join e2', Levels.step a pa ra ea k ss' r' e2' ha hk hL,
      FlowsAll.cons _ _ _ _ h1 hFA, hF, Eff.join_le_join h2 hle⟩

/-- spec §5.3: `Peel` through a flow. If `a` flows into `b`, both solved, and `b` takes `n`
arguments, then `a` takes `n` too: its slots accept `b`'s (the direction reverses under a
parameter), its result flows into `b`'s, and its call performs no more. `b` solved is needed for
the `rest` case: `mkArr` of the unmerged tail is the tail only when the arrow is canonical. -/
theorem Peel.of_flows {a b : Ty} (hf : Flows V a b) (ha : a.Solved) (hb : b.Solved) {n : Nat}
    {ss : List Ty} {r : Ty} {ε : Eff} (hp : Peel b n ss r ε) :
    ∃ ss' r' ε', Peel a n ss' r' ε' ∧ FlowsAll V ss ss' ∧ Flows V r' r ∧
      ε'.le ε = true := by
  by_cases hn : n = 0
  · obtain ⟨R, rfl, rfl, rfl⟩ := peel_zero hp hn
    obtain ⟨ra, ea, rfl, h1, h2⟩ := Flows.to_nullary hf
    subst hn
    exact ⟨[], ra, ea, Peel.exact [] ra ea, FlowsAll.nil, h1, h2⟩
  · have hl := levels_of_peel hp hb (by omega)
    obtain ⟨ss', r', e', hL, hFA, hF, hle⟩ := Levels.of_flows hl hf
    exact ⟨ss', r', e', peel_of_levels hL ha, hFA, hF, hle⟩

end SproutCore.Judgment
