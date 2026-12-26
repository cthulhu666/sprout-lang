import SproutCore.TableWF
import SproutCore.FlowsLemmas

/-!
# Variance is sound (docs/lean-model-v0.md §9, 2d-1)

spec §7 rule 8: a type argument is judged by its parameter's variance. `checkTypes` reads each
parameter's variance from the constructors' fields (`withVariance`). This file proves the reading
is sound: a flow between two instances of a declared type gives a flow between each constructor
field at those instances (`checkTypes_flows_field`), which is what type safety (T1) needs of a
`match` on a value that was passed through such a flow.

* `flows_inst_marks`: the structural half. If every `gen` of a field type has its mark set in the
  variance the table gives (a mark at positive polarity needs the arguments to flow as is, at
  negative the reverse), the field at the two argument lists flows, at the polarity.
* `MarkTab.final_fixed`: the marks `withVariance` ends with are a fixed point of one pass, so a
  parameter has every mark its type's fields give it (the fuel of `MarkTab.fix` suffices).
* `MarkTab.final_set`: no parameter is left unmarked, so `Marks.variance` reads every mark the
  fields set.
* `checkTypes_flows_field`: the two together, at the checker's table.

Arrows in a field carry one effect on both sides, so `Eff.le` is reflexive there. `Flows` does not
see `mkArr`'s merge (`flows_mkArr_left`), so a parameter instantiated by an arrow is no case.
-/

namespace SproutCore

open Judgment

/-! ### Marks as an order -/

/-- `a` sets no mark `b` does not. -/
def Marks.Sub (a b : Marks) : Prop :=
  (a.pos = true → b.pos = true) ∧ (a.neg = true → b.neg = true)

theorem Marks.Sub.trans {a b c : Marks} (h1 : a.Sub b) (h2 : b.Sub c) : a.Sub c :=
  ⟨fun h => h2.1 (h1.1 h), fun h => h2.2 (h1.2 h)⟩

theorem Marks.sub_join_left (a b : Marks) : a.Sub (a.join b) :=
  ⟨fun h => by simp [Marks.join, h], fun h => by simp [Marks.join, h]⟩

theorem Marks.sub_join_right (a b : Marks) : b.Sub (a.join b) :=
  ⟨fun h => by simp [Marks.join, h], fun h => by simp [Marks.join, h]⟩

theorem Marks.sub_empty (a : Marks) : Marks.Sub {} a := by
  simp [Marks.Sub]

theorem genMarks_sub_list (M : String → Nat → Marks) (i : Nat) (pos : Bool) :
    ∀ (ts : List Ty) (t : Ty), t ∈ ts → (genMarks M i pos t).Sub (genMarksList M i pos ts)
  | [], t, h => by simp at h
  | u :: ts, t, h => by
    rcases List.mem_cons.mp h with rfl | h
    · exact Marks.sub_join_left _ _
    · exact (genMarks_sub_list M i pos ts t h).trans (Marks.sub_join_right _ _)

/-- The `k`-th argument's marks are in the whole, at the polarity its parameter's marks give. -/
theorem genMarksArgs_sub (M : String → Nat → Marks) (i : Nat) (pos : Bool) (n : String) :
    ∀ (us : List Ty) (j0 k : Nat) (hk : k < us.length),
      ((M n (j0 + k)).pos = true → (genMarks M i pos us[k]).Sub (genMarksArgs M i pos n j0 us)) ∧
      ((M n (j0 + k)).neg = true → (genMarks M i (!pos) us[k]).Sub (genMarksArgs M i pos n j0 us))
  | [], _, k, hk => by simp at hk
  | u :: us, j0, 0, _ => by
    simp only [Nat.add_zero, List.getElem_cons_zero, genMarksArgs]
    refine ⟨fun h => ?_, fun h => ?_⟩
    · simp only [h, ite_true]
      exact (Marks.sub_join_left _ _).trans (Marks.sub_join_left _ _)
    · simp only [h, ite_true]
      exact (Marks.sub_join_right _ _).trans (Marks.sub_join_left _ _)
  | u :: us, j0, k + 1, hk => by
    have ih := genMarksArgs_sub M i pos n us (j0 + 1) k (by simpa using hk)
    have e : j0 + (k + 1) = j0 + 1 + k := by omega
    rw [e]
    simp only [List.getElem_cons_succ, genMarksArgs]
    exact ⟨fun h => (ih.1 h).trans (Marks.sub_join_right _ _),
      fun h => (ih.2 h).trans (Marks.sub_join_right _ _)⟩

/-! ### A flow at a polarity -/

/-- `x` then `y`, or `y` then `x`: the order a flow reads at polarity `pos`. -/
def orient : Bool → Ty → Ty → Ty × Ty
  | true, a, b => (a, b)
  | false, a, b => (b, a)

/-- A flow at polarity `pos` (`true` is positive): as is, or reversed. -/
def flowsAt (V : VTab) (pos : Bool) (a b : Ty) : Prop :=
  Flows V (orient pos a b).1 (orient pos a b).2

/-- The marks `m` of parameter `i` are met by `X` flowing into `Y`: a positive mark by `X i` into
`Y i`, a negative one by `Y i` into `X i`. -/
def Marks.Sat (V : VTab) (X Y : List Ty) (i : Nat) (m : Marks) : Prop :=
  (m.pos = true → Flows V (X.getD i (.gen i)) (Y.getD i (.gen i))) ∧
  (m.neg = true → Flows V (Y.getD i (.gen i)) (X.getD i (.gen i)))

theorem Marks.Sat.of_sub {V : VTab} {X Y : List Ty} {i : Nat} {a b : Marks}
    (h : a.Sub b) (hb : b.Sat V X Y i) : a.Sat V X Y i :=
  ⟨fun ha => hb.1 (h.1 ha), fun ha => hb.2 (h.2 ha)⟩

/-- A parameter's mark pair is read as its variance and the pairs `argPairs` lists. -/
theorem pairs_of_marks {V : VTab} {m : Marks} {v : Variance}
    (hset : m.pos = true ∨ m.neg = true) (hv : v = m.variance) (pos : Bool) (x y : Ty)
    (hp : m.pos = true → flowsAt V pos x y) (hn : m.neg = true → flowsAt V (!pos) x y) :
    ∀ q ∈ v.pairs (orient pos x y).1 (orient pos x y).2, Flows V q.1 q.2 := by
  subst hv
  cases pos <;> rcases m with ⟨a, b⟩ <;> cases a <;> cases b <;>
    simp_all [Marks.variance, Variance.pairs, flowsAt, orient]

/-! ### Arguments of a declared type, by index -/

theorem argVars_get {V : VTab} {n : String} :
    ∀ (as bs : List Ty) (j0 : Nat) (q : Variance × Ty × Ty), q ∈ argVars V n j0 as bs →
      ∃ (k : Nat) (hk : k < as.length) (hk' : k < bs.length),
        q = (V n (j0 + k), as[k], bs[k])
  | [], _, _, _, h => by simp [argVars] at h
  | _ :: _, [], _, _, h => by simp [argVars] at h
  | a :: as, b :: bs, j0, q, h => by
    simp only [argVars, List.mem_cons] at h
    rcases h with rfl | h
    · exact ⟨0, by simp, by simp, by simp⟩
    · obtain ⟨k, hk, hk', rfl⟩ := argVars_get as bs (j0 + 1) q h
      refine ⟨k + 1, by simpa using hk, by simpa using hk', ?_⟩
      have e : j0 + (k + 1) = j0 + 1 + k := by omega
      simp [e]

/-- spec §7 rule 8: a flow between two instances of a declared type, argument by argument. -/
theorem flows_adt_of_args {V : VTab} {n : String} {as bs : List Ty} (hl : as.length = bs.length)
    (h : ∀ (k : Nat) (hk : k < as.length) (hk' : k < bs.length),
      ∀ p ∈ (V n k).pairs as[k] bs[k], Flows V p.1 p.2) :
    Flows V (.adt n as) (.adt n bs) := by
  refine Flows.adt n as bs hl fun p hp => ?_
  simp only [argPairs, List.mem_flatMap] at hp
  obtain ⟨q, hq, hpq⟩ := hp
  obtain ⟨k, hk, hk', rfl⟩ := argVars_get as bs 0 q hq
  simp only [Nat.zero_add] at hpq
  exact h k hk hk' p hpq

/-- The converse of `flows_adt_of_args` at one index. -/
theorem flows_of_adt {V : VTab} {n : String} {as bs : List Ty}
    (h : Flows V (.adt n as) (.adt n bs)) (k : Nat) (hk : k < as.length) (hk' : k < bs.length) :
    ∀ p ∈ (V n k).pairs as[k] bs[k], Flows V p.1 p.2 := by
  cases h with
  | adt _ _ _ _ hp =>
    intro p hpm
    refine hp p ?_
    simp only [argPairs, List.mem_flatMap]
    refine ⟨(V n k, as[k], bs[k]), ?_, hpm⟩
    clear hp hpm
    have : ∀ (as bs : List Ty) (j0 k : Nat) (hk : k < as.length) (hk' : k < bs.length),
        (V n (j0 + k), as[k], bs[k]) ∈ argVars V n j0 as bs := by
      intro as
      induction as with
      | nil => intro bs j0 k hk; simp at hk
      | cons a as ih =>
        intro bs j0 k hk hk'
        cases bs with
        | nil => simp at hk'
        | cons b bs =>
          cases k with
          | zero => simp [argVars]
          | succ k =>
            have e : j0 + (k + 1) = j0 + 1 + k := by omega
            rw [e]
            simp only [argVars, List.getElem_cons_succ, List.mem_cons]
            exact Or.inr (ih bs (j0 + 1) k (by simpa using hk) (by simpa using hk'))
    simpa using this as bs 0 k hk hk'
  | _ => simp [Ty.uncons] at *

/-! ### A field instantiated at two argument lists -/

mutual
/-- What the structural half reads of a field type besides its marks: each declared type it names
has every argument's parameter marked, and the table's variance of that parameter is the one its
marks give. -/
def Ty.Varied (V : VTab) (M : String → Nat → Marks) : Ty → Prop
  | .tup ts => Ty.VariedList V M ts
  | .arr ps r _ => Ty.VariedList V M ps ∧ Ty.Varied V M r
  | .adt n ts =>
    (∀ j, j < ts.length → ((M n j).pos = true ∨ (M n j).neg = true) ∧
      V n j = (M n j).variance) ∧ Ty.VariedList V M ts
  | _ => True
def Ty.VariedList (V : VTab) (M : String → Nat → Marks) : List Ty → Prop
  | [] => True
  | t :: ts => Ty.Varied V M t ∧ Ty.VariedList V M ts
end

theorem Ty.VariedList_iff {V : VTab} {M : String → Nat → Marks} :
    ∀ {ts : List Ty}, Ty.VariedList V M ts ↔ ∀ t ∈ ts, Ty.Varied V M t
  | [] => by simp [Ty.VariedList]
  | _ :: ts => by simp [Ty.VariedList, Ty.VariedList_iff (ts := ts)]

theorem Ty.instList_length (X : List Ty) : ∀ ts : List Ty, (Ty.instList X ts).length = ts.length
  | [] => rfl
  | t :: ts => by simp [Ty.instList, Ty.instList_length X ts]

theorem Ty.instList_getElem (X ts : List Ty) (k : Nat) (hk : k < (Ty.instList X ts).length) :
    (Ty.instList X ts)[k] = (ts[k]'(by simpa [Ty.instList_length] using hk)).inst X := by
  simp [Ty.instList_eq_map]

theorem flowsAll_inst {V : VTab} {X Y : List Ty} :
    ∀ {ts : List Ty}, (∀ t ∈ ts, Flows V (t.inst X) (t.inst Y)) →
      FlowsAll V (Ty.instList X ts) (Ty.instList Y ts)
  | [], _ => FlowsAll.nil
  | t :: _, h =>
    FlowsAll.cons _ _ _ _ (h t (List.mem_cons_self ..))
      (flowsAll_inst fun u hu => h u (List.mem_cons_of_mem _ hu))

/-- A declared type applied to the argument lists: each argument flows as its parameter's marks
say. `IH` is the claim for one argument, at either polarity. -/
theorem flows_adt_inst {V : VTab} {M : String → Nat → Marks} {X Y : List Ty} {g : Nat}
    {n : String} {us : List Ty} (pos : Bool)
    (hvar : ∀ j, j < us.length → ((M n j).pos = true ∨ (M n j).neg = true) ∧
      V n j = (M n j).variance)
    (IH : ∀ u ∈ us, ∀ pos', (∀ i, i < g → (genMarks M i pos' u).Sat V X Y i) →
      flowsAt V pos' (u.inst X) (u.inst Y))
    (hs : ∀ i, i < g → (genMarksArgs M i pos n 0 us).Sat V X Y i) :
    flowsAt V pos (.adt n (Ty.instList X us)) (.adt n (Ty.instList Y us)) := by
  have key : ∀ (k : Nat) (hk : k < us.length),
      ∀ q ∈ (V n k).pairs (orient pos (us[k].inst X) (us[k].inst Y)).1
        (orient pos (us[k].inst X) (us[k].inst Y)).2, Flows V q.1 q.2 := by
    intro k hk
    have hu := List.getElem_mem hk
    obtain ⟨hset, hv⟩ := hvar k hk
    refine pairs_of_marks hset hv pos _ _ (fun hp => IH _ hu pos fun i hi => ?_)
      (fun hn => IH _ hu (!pos) fun i hi => ?_)
    · have := (genMarksArgs_sub M i pos n us 0 k hk).1 (by simpa using hp)
      exact Marks.Sat.of_sub this (hs i hi)
    · have := (genMarksArgs_sub M i pos n us 0 k hk).2 (by simpa using hn)
      exact Marks.Sat.of_sub this (hs i hi)
  cases pos
  · refine flows_adt_of_args (by simp [Ty.instList_length]) fun k hk hk' p hp => ?_
    have hk0 : k < us.length := by simpa [Ty.instList_length] using hk
    have := key k hk0
    simp only [orient] at this
    rw [Ty.instList_getElem, Ty.instList_getElem] at hp
    exact this p hp
  · refine flows_adt_of_args (by simp [Ty.instList_length]) fun k hk hk' p hp => ?_
    have hk0 : k < us.length := by simpa [Ty.instList_length] using hk
    have := key k hk0
    simp only [orient] at this
    rw [Ty.instList_getElem, Ty.instList_getElem] at hp
    exact this p hp

mutual
/-- **The structural half.** A field type `t` whose `gen`s are below `g`, at the argument lists
`X` and `Y` of length `g`, flows at polarity `pos` when each `gen i` it holds has its marks met
(`Marks.Sat`): a positive mark by `X i` into `Y i`, a negative one by `Y i` into `X i`. -/
theorem flows_inst_marks (V : VTab) (M : String → Nat → Marks) (X Y : List Ty) (g : Nat)
    (hX : X.length = g) (hY : Y.length = g) :
    ∀ (t : Ty) (pos : Bool), Ty.WF 0 g t → t.NF → Ty.Varied V M t →
      (∀ i, i < g → (genMarks M i pos t).Sat V X Y i) → flowsAt V pos (t.inst X) (t.inst Y)
  | .named s, _, _, hn, _, _ => absurd hn Ty.not_NF_named
  | .mv n, _, hw, _, _, _ => absurd (Ty.WF_mv.mp hw) (Nat.not_lt_zero _)
  | .gen j, pos, hw, _, _, hs => by
    have hj := Ty.WF_gen.mp hw
    have h := hs j hj
    simp only [genMarks, beq_self_eq_true, ite_true] at h
    cases pos <;> simp_all [Ty.inst, flowsAt, orient, Marks.Sat]
  | .skolem k, pos, _, _, _, _ => by cases pos <;> exact Flows.skolem k
  | .int, pos, _, _, _, _ => by cases pos <;> exact Flows.int
  | .bool, pos, _, _, _, _ => by cases pos <;> exact Flows.bool
  | .str, pos, _, _, _, _ => by cases pos <;> exact Flows.str
  | .unit, pos, _, _, _, _ => by cases pos <;> exact Flows.unit
  | .tup ts, pos, hw, hn, hv, hs => by
    have ih := fun t ht pos hw hn hv hs =>
      flows_inst_marks_list V M X Y g hX hY ts t ht pos hw hn hv hs
    have h1 : ∀ t ∈ ts, flowsAt V pos (t.inst X) (t.inst Y) := fun t ht =>
      ih t ht pos (Ty.WF_tup.mp hw t ht) (Ty.NF_tup.mp hn t ht)
        (Ty.VariedList_iff.mp hv t ht) fun i hi =>
          Marks.Sat.of_sub (genMarks_sub_list M i pos ts t ht) (hs i hi)
    cases pos
    · exact Flows.tup _ _ (flowsAll_inst h1)
    · exact Flows.tup _ _ (flowsAll_inst h1)
  | .arr ps r e, pos, hw, hn, hv, hs => by
    have ih := fun t ht pos hw hn hv hs =>
      flows_inst_marks_list V M X Y g hX hY ps t ht pos hw hn hv hs
    obtain ⟨hwp, hwr⟩ := Ty.WF_arr.mp hw
    obtain ⟨hnp, hnr⟩ := Ty.NF_arr.mp hn
    have hvp := Ty.VariedList_iff.mp hv.1
    have hp : ∀ p ∈ ps, flowsAt V (!pos) (p.inst X) (p.inst Y) := fun p hp =>
      ih p hp (!pos) (hwp p hp) (hnp p hp) (hvp p hp) fun i hi =>
        Marks.Sat.of_sub ((genMarks_sub_list M i (!pos) ps p hp).trans (Marks.sub_join_left _ _))
          (hs i hi)
    have hr : flowsAt V pos (r.inst X) (r.inst Y) :=
      flows_inst_marks V M X Y g hX hY r pos hwr hnr hv.2 fun i hi =>
        Marks.Sat.of_sub (Marks.sub_join_right _ _) (hs i hi)
    have hl : (Ty.instList X ps).length = (Ty.instList Y ps).length := by
      simp [Ty.instList_length]
    cases pos
    · simp only [flowsAt, orient, Ty.inst] at hr ⊢
      rw [flows_mkArr_left, flows_mkArr_right]
      exact flows_arr_arr _ _ e e hr (Eff.le_refl e) _ _ hl.symm
        (flowsAll_inst fun p hp' => hp p hp')
    · simp only [flowsAt, orient, Ty.inst] at hr ⊢
      rw [flows_mkArr_left, flows_mkArr_right]
      exact flows_arr_arr _ _ e e hr (Eff.le_refl e) _ _ hl
        (flowsAll_inst fun p hp' => by simpa [flowsAt, orient] using hp p hp')
  | .adt n us, pos, hw, hn, hv, hs => by
    have ih := fun t ht pos hw hn hv hs =>
      flows_inst_marks_list V M X Y g hX hY us t ht pos hw hn hv hs
    refine flows_adt_inst pos hv.1 (fun u hu pos' hs' => ih u hu pos' (Ty.WF_adt.mp hw u hu)
      (Ty.NF_adt.mp hn u hu) (Ty.VariedList_iff.mp hv.2 u hu) hs') hs

theorem flows_inst_marks_list (V : VTab) (M : String → Nat → Marks) (X Y : List Ty) (g : Nat)
    (hX : X.length = g) (hY : Y.length = g) :
    ∀ (ts : List Ty) (t : Ty), t ∈ ts → ∀ (pos : Bool), Ty.WF 0 g t → t.NF → Ty.Varied V M t →
      (∀ i, i < g → (genMarks M i pos t).Sat V X Y i) → flowsAt V pos (t.inst X) (t.inst Y)
  | [], t, h, _ => by simp at h
  | u :: ts, t, h, pos => by
    rcases List.mem_cons.mp h with he | h
    · subst t
      exact flows_inst_marks V M X Y g hX hY u pos
    · exact flows_inst_marks_list V M X Y g hX hY ts t h pos
end

/-! ### The marks `withVariance` ends with -/

theorem fixG_inv {α : Type} [BEq α] (F : α → α) (P : α → Prop) (hP : ∀ x, P x → P (F x)) :
    ∀ (k : Nat) (x : α), P x → P (fixG F k x)
  | 0, _, h => h
  | k + 1, x, h => by
    simp only [fixG]
    split
    · exact h
    · exact fixG_inv F P hP k (F x) (hP x h)

/-- `fixG_eq_iterN`'s companion: the result of the bounded fixed point is a fixed point, as long
as the pass climbs a measure bounded by `N` and gets `N + 1` passes. -/
theorem fixG_fixed {α : Type} [BEq α] [LawfulBEq α] (F : α → α) (P : α → Prop) (c : α → Nat)
    (N : Nat) (hP : ∀ x, P x → P (F x)) (hb : ∀ x, c x ≤ N)
    (hstep : ∀ x, P x → F x ≠ x → c x < c (F x)) :
    ∀ (d : Nat) (x : α), P x → N - c x ≤ d → ∀ f, d ≤ f →
      F (fixG F (f + 1) x) = fixG F (f + 1) x
  | 0, x, hx, hd, f, _ => by
    by_cases hFx : F x = x
    · simp [fixG, hFx]
    · have := hstep x hx hFx
      have := hb (F x)
      have := hb x
      omega
  | d + 1, x, hx, hd, f, hf => by
    by_cases hFx : F x = x
    · simp [fixG, hFx]
    · have h1 := hstep x hx hFx
      have h2 := hb (F x)
      obtain ⟨f', rfl⟩ : ∃ f', f = f' + 1 := ⟨f - 1, by omega⟩
      have hne : ¬ (F x == x) = true := by simpa using hFx
      have := fixG_fixed F P c N hP hb hstep d (F x) (hP x hx) (by omega) f' (by omega)
      have e : fixG F (f' + 1 + 1) x = fixG F (f' + 1) (F x) := by simp [fixG, hne]
      rw [e]
      exact this

theorem MarkTab.fix_fixed {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) (x : MarkTab) (hx : MarkTab.Canon types x) :
    MarkTab.step types ctors
        (MarkTab.fix types ctors (2 * (types.map (·.nparams)).sum + 1) x) =
      MarkTab.fix types ctors (2 * (types.map (·.nparams)).sum + 1) x := by
  rw [MarkTab.fix_eq]
  exact fixG_fixed (MarkTab.step types ctors) (MarkTab.Canon types) (MarkTab.cnt types)
    (2 * (types.map (·.nparams)).sum) (fun y _ => MarkTab.canon_step hnd ctors y)
    (fun y => MarkTab.cnt_le types y) (fun y hy hne => MarkTab.step_climb hnd ctors y hy hne)
    _ x hx (Nat.sub_le _ _) _ (Nat.le_refl _)

theorem MarkTab.canon_fix {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) (k : Nat) (x : MarkTab) (hx : MarkTab.Canon types x) :
    MarkTab.Canon types (MarkTab.fix types ctors k x) := by
  rw [MarkTab.fix_eq]
  exact fixG_inv _ _ (fun y _ => MarkTab.canon_step hnd ctors y) k x hx

/-- The table `final` runs its second phase from is canonical. -/
theorem MarkTab.canon_filled {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) :
    MarkTab.Canon types (MarkTab.fill (MarkTab.fix types ctors
      (2 * (types.map (·.nparams)).sum + 1) (MarkTab.start types))) :=
  MarkTab.canon_relabel hnd (fun m => if m == {} then ⟨true, true⟩ else m) _
    (MarkTab.canon_fix hnd ctors _ _ (MarkTab.canon_start hnd))

theorem MarkTab.canon_final {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) : MarkTab.Canon types (MarkTab.final types ctors) :=
  MarkTab.canon_fix hnd ctors _ _ (MarkTab.canon_filled hnd ctors)

/-- A pass over the marks `withVariance` ends with changes nothing: the fuel of `MarkTab.fix`
reaches the fixed point (spec §7 rule 8: "repeat until no mark changes"). -/
theorem MarkTab.final_fixed {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) :
    MarkTab.step types ctors (MarkTab.final types ctors) = MarkTab.final types ctors :=
  MarkTab.fix_fixed hnd ctors _ (MarkTab.canon_filled hnd ctors)

/-- The fields of the type `ti`, over all its constructors: what a pass reads. -/
def TypeInfo.fieldsOf (ctors : List CtorInfo) (ti : TypeInfo) : List Ty :=
  (ctors.filter (·.ty == ti.name)).flatMap (·.fields)

/-- Each parameter has every mark its type's fields give it, read at the final marks. -/
theorem MarkTab.final_genMarks {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) {ti : TypeInfo} (hti : ti ∈ types) {i : Nat} (hi : i < ti.nparams)
    {f : Ty} (hf : f ∈ TypeInfo.fieldsOf ctors ti) :
    (genMarks (MarkTab.final types ctors).get i true f).Sub
      ((MarkTab.final types ctors).get ti.name i) := by
  have h := MarkTab.get_step hnd ctors (MarkTab.final types ctors) hti hi
  rw [MarkTab.final_fixed hnd ctors] at h
  refine (genMarks_sub_list _ i true _ f hf).trans ?_
  rw [h]
  exact Marks.sub_join_right _ _

theorem MarkTab.get_fill {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (x : MarkTab) (hx : MarkTab.Canon types x) {ti : TypeInfo} (hti : ti ∈ types) {i : Nat}
    (hi : i < ti.nparams) :
    (MarkTab.fill x).get ti.name i =
      if x.get ti.name i == {} then ⟨true, true⟩ else x.get ti.name i := by
  have hl : x.lookup ti.name = some ((List.range ti.nparams).map fun i => x.get ti.name i) :=
    (congrArg (fun y : MarkTab => y.lookup ti.name) hx).trans
      (lookup_of_mapPair hnd (fun ti => (List.range ti.nparams).map fun i => x.get ti.name i) hti)
  unfold MarkTab.fill MarkTab.get
  rw [lookup_relabel _ ti.name x, hl]
  simp [hi]

/-- Every declared type's parameter is marked, at least one way, once `withVariance` is done:
the second phase marks every unmarked one both ways, and a mark once set stays. -/
theorem MarkTab.final_set {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) {ti : TypeInfo} (hti : ti ∈ types) {i : Nat} (hi : i < ti.nparams) :
    ((MarkTab.final types ctors).get ti.name i).pos = true ∨
      ((MarkTab.final types ctors).get ti.name i).neg = true := by
  let Q : MarkTab → Prop := fun x => ∀ ti ∈ types, ∀ i, i < ti.nparams →
    (x.get ti.name i).pos = true ∨ (x.get ti.name i).neg = true
  have hQ : ∀ x, Q x → Q (MarkTab.step types ctors x) := by
    intro x hx ti hti i hi
    rw [MarkTab.get_step hnd ctors x hti hi]
    rcases hx ti hti i hi with h | h <;> simp [Marks.join, h]
  have h0 : Q (MarkTab.fill (MarkTab.fix types ctors
      (2 * (types.map (·.nparams)).sum + 1) (MarkTab.start types))) := by
    intro ti hti i hi
    rw [MarkTab.get_fill hnd _ (MarkTab.canon_fix hnd ctors _ _ (MarkTab.canon_start hnd)) hti hi]
    split
    · simp
    · rename_i hne
      rcases h : (MarkTab.fix types ctors (2 * (types.map (·.nparams)).sum + 1)
        (MarkTab.start types)).get ti.name i with ⟨a, b⟩
      cases a <;> cases b <;> simp_all
  have : Q (MarkTab.final types ctors) := by
    unfold MarkTab.final
    rw [MarkTab.fix_eq]
    exact fixG_inv _ Q hQ _ _ h0
  exact this ti hti i hi

/-! ### The checker's table -/

/-- The variance the checker's table gives a parameter is its final marks' (`Marks.variance`). -/
theorem withVariance_variance {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors cs : List CtorInfo) {ti : TypeInfo} (hti : ti ∈ types) {j : Nat} (hj : j < ti.nparams) :
    ({ types := withVariance types ctors, ctors := cs } : Table).variance ti.name j =
      ((MarkTab.final types ctors).get ti.name j).variance := by
  have hnd' : ((withVariance types ctors).map (·.name)).Nodup := by
    rw [withVariance_eq, List.map_map]
    simpa [Function.comp_def] using hnd
  have hm := List.mem_map_of_mem (f := fun ti : TypeInfo => { ti with
    vars := (List.range ti.nparams).map fun i =>
      ((MarkTab.final types ctors).get ti.name i).variance }) hti
  rw [← withVariance_eq] at hm
  have := Table.type?_of_mem (tab := { types := withVariance types ctors, ctors := cs }) hnd' hm
  simp [Table.variance, this, hj]

theorem Ty.VariedList_append {V : VTab} {M : String → Nat → Marks} {ps qs : List Ty}
    (hp : Ty.VariedList V M ps) (hq : Ty.VariedList V M qs) : Ty.VariedList V M (ps ++ qs) := by
  rw [Ty.VariedList_iff] at *
  intro t ht
  rcases List.mem_append.mp ht with ht | ht
  · exact hp t ht
  · exact hq t ht

theorem Ty.Varied_mkArr {V : VTab} {M : String → Nat → Marks} {ps : List Ty} {r : Ty} {e : Eff}
    (hp : Ty.VariedList V M ps) (hr : Ty.Varied V M r) : Ty.Varied V M (mkArr ps r e) := by
  unfold mkArr
  split
  · rename_i ps' r' e'
    split
    · exact ⟨hp, hr⟩
    · exact ⟨Ty.VariedList_append hp hr.1, hr.2⟩
  · exact ⟨hp, hr⟩

theorem fieldTys_length (tab : Table) (ps : List String) :
    ∀ (ts rs : List Ty), fieldTys tab ps ts = .ok rs → rs.length = ts.length
  | [], rs, h => by
    simp only [fieldTys_nil, Except.ok.injEq] at h
    subst h
    rfl
  | t :: ts, rs, h => by
    obtain ⟨r, rs', _, hrs, rfl⟩ := fieldTys_cons_ok h
    simp [fieldTys_length tab ps ts rs' hrs]

mutual
/-- A field the checker reads is `Ty.Varied`, given that each declared type's parameters are
marked, and the table's variances are the marks'. -/
theorem fieldTy_varied (tab : Table) (ps : List String) (V : VTab) (M : String → Nat → Marks)
    (hty : ∀ n ti, tab.type? n = some ti → ∀ j, j < ti.nparams →
      ((M n j).pos = true ∨ (M n j).neg = true) ∧ V n j = (M n j).variance) :
    ∀ (t r : Ty), fieldTy tab ps t = .ok r → Ty.Varied V M r
  | .named v, r, h => by
    obtain ⟨_, i, _, rfl⟩ := fieldTy_named_ok h
    trivial
  | .int, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    trivial
  | .bool, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    trivial
  | .str, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    trivial
  | .unit, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    trivial
  | .mv n, r, h => absurd rfl (fieldTy_bad h n).1
  | .skolem n, r, h => absurd rfl (fieldTy_bad h n).2.1
  | .gen n, r, h => absurd rfl (fieldTy_bad h n).2.2
  | .tup ts, r, h => by
    obtain ⟨rs, hrs, rfl⟩ := fieldTy_tup_ok h
    exact Ty.VariedList_iff.mpr (fieldTys_varied tab ps V M hty ts rs hrs)
  | .arr as a e, r, h => by
    obtain ⟨as', a', has, ha, hio, rfl⟩ := fieldTy_arr_ok h
    exact Ty.Varied_mkArr (Ty.VariedList_iff.mpr (fieldTys_varied tab ps V M hty as as' has))
      (fieldTy_varied tab ps V M hty a a' ha)
  | .adt n ts, r, h => by
    obtain ⟨ti, rs, hti, hlen, hrs, rfl⟩ := fieldTy_adt_ok h
    refine ⟨fun j hj => hty n ti hti j ?_,
      Ty.VariedList_iff.mpr (fieldTys_varied tab ps V M hty ts rs hrs)⟩
    rw [fieldTys_length tab ps ts rs hrs] at hj
    omega

theorem fieldTys_varied (tab : Table) (ps : List String) (V : VTab) (M : String → Nat → Marks)
    (hty : ∀ n ti, tab.type? n = some ti → ∀ j, j < ti.nparams →
      ((M n j).pos = true ∨ (M n j).neg = true) ∧ V n j = (M n j).variance) :
    ∀ (ts rs : List Ty), fieldTys tab ps ts = .ok rs → ∀ r ∈ rs, Ty.Varied V M r
  | [], rs, h => by
    simp only [fieldTys_nil, Except.ok.injEq] at h
    subst h
    simp
  | t :: ts, rs, h => by
    obtain ⟨r, rs', hr, hrs, rfl⟩ := fieldTys_cons_ok h
    intro u hu
    rcases List.mem_cons.mp hu with rfl | hu
    · exact fieldTy_varied tab ps V M hty t _ hr
    · exact fieldTys_varied tab ps V M hty ts rs' hrs u hu
end

/-- A parameter's marks are met by the flow of its arguments when the variance they read as holds
of the pair. -/
theorem sat_of_flows {V : VTab} {m : Marks} {v : Variance} (hset : m.pos = true ∨ m.neg = true)
    (hv : v = m.variance) (a b : Ty) (h : ∀ q ∈ v.pairs a b, Flows V q.1 q.2) :
    (m.pos = true → Flows V a b) ∧ (m.neg = true → Flows V b a) := by
  subst hv
  rcases m with ⟨x, y⟩
  cases x <;> cases y <;> simp_all [Marks.variance, Variance.pairs]

theorem flows_adt_length {V : VTab} {n : String} {as bs : List Ty}
    (h : Flows V (.adt n as) (.adt n bs)) : as.length = bs.length := by
  cases h with
  | adt _ _ _ hl _ => exact hl
  | _ => simp [Ty.uncons] at *

/-- **Variance is sound** (spec §7 rule 8; docs/lean-model-v0.md §9, 2d-1). A flow between two
instances of a declared type, judged by the table's variances, gives a flow between each field of
each of its constructors at those instances. `as` has the type's parameter count, which
preservation supplies (a constructor's scheme instantiates at that many types). -/
theorem checkTypes_flows_field {p : Program} {tab : Table} (h : checkTypes p = .ok tab)
    {ci : CtorInfo} (hci : ci ∈ tab.ctors) {as bs : List Ty} (hlen : as.length = ci.nparams)
    (hf : Flows tab.variance (.adt ci.ty as) (.adt ci.ty bs)) :
    ∀ f ∈ ci.fields, Flows tab.variance (f.inst as) (f.inst bs) := by
  obtain ⟨hnd, hpar, hfs, htab, hcn⟩ := checkTypes_inv h
  have hn : (p.kinds.types.map (·.name)).Nodup := by rw [Program.kinds_names]; exact hnd
  have hci0 : ci ∈ p.table.ctors := by rw [htab] at hci; exact hci
  have hci' := hci0
  have hbl : as.length = bs.length := flows_adt_length hf
  rw [Program.table_ctors, List.mem_flatMap] at hci'
  obtain ⟨⟨n, ps, cs⟩, hd, hci2⟩ := hci'
  obtain ⟨c, hc, hcieq⟩ := List.mem_map.mp hci2
  obtain ⟨fs', hfs'⟩ := hfs (n, ps, cs) hd c hc
  have hcf := Program.ctorFields_of_fieldTys p ps c.2 fs' hfs'
  have hci3 : ci = ⟨c.1, n, ps.length, fs'⟩ := by
    rw [← hcieq]
    simp [Program.ctorOf, hcf]
  have hti : (⟨n, ps.length, cs.map (·.1), []⟩ : TypeInfo) ∈ p.kinds.types :=
    List.mem_map.mpr ⟨(n, ps, cs), hd, rfl⟩
  obtain ⟨M, hM⟩ : ∃ M : String → Nat → Marks,
      M = (MarkTab.final p.kinds.types p.table.ctors).get := ⟨_, rfl⟩
  obtain ⟨V, hV⟩ : ∃ V : VTab, V = tab.variance := ⟨_, rfl⟩
  have hty : ∀ m ti, p.kinds.type? m = some ti → ∀ j, j < ti.nparams →
      ((M m j).pos = true ∨ (M m j).neg = true) ∧ V m j = (M m j).variance := by
    intro m ti hm j hj
    have hmem := List.mem_of_find?_eq_some hm
    have hname := Table.type?_name hm
    subst hname hM hV
    rw [htab]
    exact ⟨MarkTab.final_set hn _ hmem hj, withVariance_variance hn _ _ hmem hj⟩
  rw [← hV] at hf ⊢
  subst hci3
  have hfF := fieldTys_field p.kinds ps c.2 fs' hfs'
  have hvar := fieldTys_varied p.kinds ps V M hty c.2 fs' hfs'
  intro f hfm
  have hlen' : as.length = ps.length := hlen
  have hbs : bs.length = ps.length := by omega
  refine flows_inst_marks V M as bs ps.length hlen' hbs f true (hfF f hfm).wf (hfF f hfm).nf
    (hvar f hfm) ?_
  intro i hi
  have hmem : f ∈ TypeInfo.fieldsOf p.table.ctors ⟨n, ps.length, cs.map (·.1), []⟩ := by
    unfold TypeInfo.fieldsOf
    rw [List.mem_flatMap]
    exact ⟨⟨c.1, n, ps.length, fs'⟩, List.mem_filter.mpr ⟨hci0, by simp⟩, hfm⟩
  have hsub := MarkTab.final_genMarks hn p.table.ctors hti hi hmem
  have hset := MarkTab.final_set hn p.table.ctors hti hi
  have hvr : V n i = ((MarkTab.final p.kinds.types p.table.ctors).get n i).variance := by
    rw [hV, htab]
    exact withVariance_variance hn _ _ hti hi
  rw [← hM] at hsub hset hvr
  have hfl := flows_of_adt hf i (by omega) (by omega)
  have hsat := sat_of_flows hset hvr as[i] bs[i] hfl
  have ha : as.getD i (.gen i) = as[i]'(by omega) := by simp [hlen', hi]
  have hb : bs.getD i (.gen i) = bs[i]'(by omega) := by simp [hbs, hi]
  exact Marks.Sat.of_sub hsub ⟨fun hp => by rw [ha, hb]; exact hsat.1 hp,
    fun hn' => by rw [ha, hb]; exact hsat.2 hn'⟩

/-- `checkTypes_flows_field`, the constructor named. -/
theorem checkTypes_flows_ctor_field {p : Program} {tab : Table} (h : checkTypes p = .ok tab)
    {c : String} {ci : CtorInfo} (hc : tab.ctor? c = some ci) {as bs : List Ty}
    (hlen : as.length = ci.nparams)
    (hf : Flows tab.variance (.adt ci.ty as) (.adt ci.ty bs)) :
    ∀ f ∈ ci.fields, Flows tab.variance (f.inst as) (f.inst bs) :=
  checkTypes_flows_field h (List.mem_of_find?_eq_some hc) hlen hf

end SproutCore
