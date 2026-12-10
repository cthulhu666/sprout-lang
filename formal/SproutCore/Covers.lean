import SproutCore.Useful

/-!
# The full check and the per-column rule (docs/lean-model-v0.md §5 T4, §9 2b)

`covers` (spec §5.5) reads a match one column at a time; `full` (`SproutCore.Useful`) asks
Maranget's question of the whole matrix. Here they meet.

- `full_covers`: what `full` accepts, `covers` accepts, on every table `checkTypes` builds. So
  `gap` is exactly `covers && !full`.
- `covers_one_sound`, `unreachable_useless`: a pattern that covers its type on its own matches
  every value of it, and so a branch `branchUnreachable` flags is useless: every value it matches
  an earlier branch matches.
-/

namespace SproutCore

/-- Every declared type has a constructor; `checkTypes` gives it. -/
def Table.CtorsNe (tab : Table) : Prop := ∀ n ti, tab.type? n = some ti → ti.ctors ≠ []

/-! ### `checkTypes` gives `Table.CtorsNe` -/

/-- A loop in `Except` that finished visited every element, when no step stops early. -/
theorem forIn_ok_forall {α β ε : Type} (f : α → β → Except ε (ForInStep β)) (P : α → Prop) :
    ∀ (l : List α) (init : β) (r : β),
      (∀ x ∈ l, ∀ s r, f x s = .ok r → P x ∧ ∃ b, r = .yield b) →
      forIn l init f = .ok r → ∀ x ∈ l, P x
  | [], _, _, _, _ => by simp
  | y :: l, init, r, hf, h => by
    rw [List.forIn_cons] at h
    cases hy : f y init with
    | error e => simp [hy, bind, Except.bind] at h
    | ok st =>
      obtain ⟨hp, b, rfl⟩ := hf y (List.mem_cons_self ..) init st hy
      simp only [hy] at h
      intro x hx
      rcases List.mem_cons.mp hx with rfl | hx
      · exact hp
      · exact forIn_ok_forall f P l b r (fun x hx => hf x (List.mem_cons_of_mem _ hx)) h x hx

theorem withVariance_ctors {types : List TypeInfo} {ctors : List CtorInfo} {ti : TypeInfo}
    (h : ti ∈ withVariance types ctors) : ∃ ti' ∈ types, ti.ctors = ti'.ctors := by
  simp only [withVariance, List.mem_map] at h
  obtain ⟨ti', hti', rfl⟩ := h
  exact ⟨ti', hti', rfl⟩

/-- spec §5.6: the declaration lists its constructors; `checkTypes` rejects a type with none. -/
theorem checkTypes_ctorsNe {p : Program} {tab : Table} (h : checkTypes p = .ok tab) :
    tab.CtorsNe := by
  unfold checkTypes at h
  simp only [bind, Except.bind] at h
  split at h
  · simp at h
  split at h
  · simp at h
  split at h
  · simp at h
  rename_i hl
  have key := forIn_ok_forall _
    (fun x : String × List String × List (String × List Ty) => x.2.2 ≠ []) _ _ _ ?_ hl
  · simp only [pure, Except.pure, Except.ok.injEq] at h
    subst h
    intro n ti hti
    have hmem := List.mem_of_find?_eq_some hti
    obtain ⟨ti', hti', hc⟩ := withVariance_ctors hmem
    obtain ⟨x, hx, rfl⟩ := List.mem_map.mp hti'
    simp only [hc, ne_eq, List.map_eq_nil_iff]
    exact key x hx
  · intro x hx s r hr
    by_cases hc : x.2.2.isEmpty = true
    · simp [hc, throw, throwThe, MonadExceptOf.throw] at hr
    · refine ⟨by simpa using hc, ?_⟩
      simp only [hc, Bool.false_eq_true, ↓reduceIte] at hr
      repeat' split at hr
      all_goals first
        | (simp [pure, Except.pure] at hr; exact ⟨_, hr.symm⟩)
        | (simp at hr; done)

/-! ### `covers` is monotone in the branches -/

/-- The literal patterns are compared by `Pat.beq`, which unfolds. -/
theorem Pat.eq_of_beq {p q : Pat} (hp : p.isLit = true) (h : (p == q) = true) : p = q := by
  cases p <;> cases q <;> simp_all [Pat.isLit, BEq.beq, Pat.beq]

theorem Pat.mem_of_contains {p : Pat} (hp : p.isLit = true) :
    ∀ {ps : List Pat}, ps.contains p = true → p ∈ ps
  | [], h => by simp at h
  | q :: ps, h => by
    simp only [List.contains, List.elem] at h
    split at h
    · rename_i hb
      rw [← Pat.eq_of_beq hp hb]; exact List.mem_cons_self ..
    · exact List.mem_cons_of_mem _ (Pat.mem_of_contains hp h)

theorem Pat.contains_of_mem {p : Pat} (hp : p.isLit = true) :
    ∀ {ps : List Pat}, p ∈ ps → ps.contains p = true
  | [], h => by simp at h
  | q :: ps, h => by
    simp only [List.contains, List.elem]
    split
    · rfl
    · rename_i hb
      rcases List.mem_cons.mp h with rfl | h
      · cases p <;> simp_all [Pat.isLit, BEq.beq, Pat.beq]
      · exact Pat.contains_of_mem hp h

theorem tupArgs_sublist {k : Nat} {xs ys : List Pat} (h : xs.Sublist ys) :
    (tupArgs k xs).Sublist (tupArgs k ys) := by
  induction h with
  | slnil => exact .slnil
  | cons a h ih =>
    cases a <;> simp only [tupArgs] <;> (try split) <;>
      first | exact ih | exact ih.cons _
  | cons_cons a h ih =>
    cases a <;> simp only [tupArgs] <;> (try split) <;>
      first | exact ih | exact ih.cons _ | exact ih.cons_cons _

theorem ctorArgs_sublist {c : String} {k : Nat} {xs ys : List Pat} (h : xs.Sublist ys) :
    (ctorArgs c k xs).Sublist (ctorArgs c k ys) := by
  induction h with
  | slnil => exact .slnil
  | cons a h ih =>
    cases a <;> simp only [ctorArgs] <;> (try split) <;>
      first | exact ih | exact ih.cons _
  | cons_cons a h ih =>
    cases a <;> simp only [ctorArgs] <;> (try split) <;>
      first | exact ih | exact ih.cons _ | exact ih.cons_cons _

theorem column_sublist {i : Nat} {xs ys : List (List Pat)} (h : xs.Sublist ys) :
    (column i xs).Sublist (column i ys) :=
  h.filterMap _

theorem covers_of_catchAll (tab : Table) (t : Ty) {ps : List Pat}
    (h : ps.any Pat.isCatchAll = true) : covers tab t ps = true := by
  have : ps ≠ [] := by rintro rfl; simp at h
  rw [covers.eq_def]; simp only [this, h, ↓reduceDIte, ↓reduceIte]

theorem Pat.ne_nil_of_mem {ps : List Pat} {p : Pat} (h : p ∈ ps) : ps ≠ [] := by
  rintro rfl; simp at h

/-- More branches cover no less. -/
theorem covers_sublist (tab : Table) (t : Ty) (xs : List Pat) (hx : covers tab t xs = true) :
    ∀ ys, xs.Sublist ys → covers tab t ys = true := by
  revert hx
  fun_induction covers tab t xs
  · intro hx; simp at hx
  · rename_i ps hne hany
    intro _ ys hs
    obtain ⟨p, hp, hc⟩ := List.any_eq_true.mp hany
    exact covers_of_catchAll tab _ (List.any_eq_true.mpr ⟨p, hs.subset hp, hc⟩)
  · intro hx ys hs
    simp only [Bool.and_eq_true] at hx
    have h1 := hs.subset (Pat.mem_of_contains rfl hx.1)
    have h2 := hs.subset (Pat.mem_of_contains rfl hx.2)
    by_cases hc : ys.any Pat.isCatchAll = true
    · exact covers_of_catchAll tab _ hc
    · rw [covers]; simp only [Pat.ne_nil_of_mem h1, hc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte]
      simp [Pat.contains_of_mem rfl h1, Pat.contains_of_mem rfl h2]
  · intro hx ys hs
    have h1 := hs.subset (Pat.mem_of_contains rfl hx)
    by_cases hc : ys.any Pat.isCatchAll = true
    · exact covers_of_catchAll tab _ hc
    · rw [covers]; simp only [Pat.ne_nil_of_mem h1, hc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte]
      simpa using Pat.contains_of_mem rfl h1
  · rename_i ps hne hnc ts rows ih1
    intro hx ys hs
    by_cases hc : ys.any Pat.isCatchAll = true
    · exact covers_of_catchAll tab _ hc
    · have hne' : ys ≠ [] := by rintro rfl; simp at hs; exact hne hs
      rw [covers]; simp only [hne', hc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte]
      simp only [Bool.and_eq_true, List.all_eq_true, Bool.not_eq_true'] at hx ⊢
      have hsub := tupArgs_sublist (k := ts.length) hs
      refine ⟨?_, fun x hx' => ?_⟩
      · cases h : tupArgs ts.length ys with
        | nil => rw [h] at hsub; simp at hsub; simp [rows, hsub] at hx
        | cons => rfl
      · exact ih1 x.1 x.2 (hx.2 x hx') _ (column_sublist hsub)
  · intro hx; simp at hx
  · rename_i ps hne hnc n args ti hti ih1
    intro hx ys hs
    by_cases hc : ys.any Pat.isCatchAll = true
    · exact covers_of_catchAll tab _ hc
    · have hne' : ys ≠ [] := by rintro rfl; simp at hs; exact hne hs
      rw [covers]; simp only [hne', hc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte]
      simp only [hti]
      simp only [List.all_eq_true] at hx ⊢
      intro c hcm
      have hx := hx c hcm
      cases hci : tab.ctor? c with
      | none => simp [hci] at hx
      | some ci =>
        simp only [hci, Bool.and_eq_true, List.all_eq_true, Bool.not_eq_true'] at hx ⊢
        have hsub := ctorArgs_sublist (c := c) (k := ci.fields.length) hs
        refine ⟨?_, fun x hx' => ?_⟩
        · cases h : ctorArgs c ci.fields.length ys with
          | nil => rw [h] at hsub; simp at hsub; simp [hsub] at hx
          | cons => rfl
        · exact ih1 c ci x.1 x.2 (hx.2 x hx') _ (column_sublist hsub)
  · intro hx; simp at hx

/-! ### One pattern that covers its type matches every value of it

The induction is on the pattern: the sub-patterns of `p` are smaller, while the field types of a
recursive declared type are not smaller than the type. -/

theorem ValsTy_get (tab : Table) : ∀ (vs : List Val) (ts : List Ty), ValsTy tab vs ts →
    ∀ i (h1 : i < vs.length) (h2 : i < ts.length), ValTy tab vs[i] ts[i]
  | [], [], _, i, h1, _ => by simp at h1
  | [], _ :: _, h, _, _, _ => by simp [ValsTy] at h
  | _ :: _, [], h, _, _, _ => by simp [ValsTy] at h
  | v :: vs, t :: ts, h, 0, _, _ => by simpa using h.1
  | v :: vs, t :: ts, h, i + 1, h1, h2 => by
    simpa using ValsTy_get tab vs ts h.2 i (by simpa using h1) (by simpa using h2)

theorem matchesList_of_get : ∀ (qs : List Pat) (vs : List Val), qs.length = vs.length →
    (∀ i (h1 : i < qs.length) (h2 : i < vs.length), qs[i].matches vs[i] = true) →
    Pat.matchesList qs vs = true
  | [], [], _, _ => rfl
  | [], _ :: _, h, _ => by simp at h
  | _ :: _, [], h, _ => by simp at h
  | q :: qs, v :: vs, h, hg => by
    simp only [Pat.matchesList, Bool.and_eq_true]
    refine ⟨hg 0 (by simp) (by simp), ?_⟩
    exact matchesList_of_get qs vs (by simpa using h)
      fun i h1 h2 => hg (i + 1) (by simpa using h1) (by simpa using h2)

theorem Pat.size_lt_of_getElem {qs : List Pat} {i : Nat} (h : i < qs.length) :
    qs[i].size ≤ Pat.sizes qs :=
  Pat.size_le_of_getElem? qs i qs[i] (by simp)

theorem all_zipIdx_get {α : Type} {fs : List α} {g : α → Nat → Bool}
    (h : (fs.zipIdx.all fun x => g x.1 x.2) = true) :
    ∀ i (hi : i < fs.length), g fs[i] i = true := by
  intro i hi
  rw [List.all_eq_true] at h
  exact h (fs[i], i) (by simp [List.mem_zipIdx_iff_getElem?, hi])

theorem all_zipIdx_of_get {α : Type} {fs : List α} {g : α → Nat → Bool}
    (h : ∀ i (hi : i < fs.length), g fs[i] i = true) :
    (fs.zipIdx.all fun x => g x.1 x.2) = true := by
  rw [List.all_eq_true]
  rintro ⟨f, i⟩ hm
  obtain ⟨hi, hf⟩ := List.mem_zipIdx' hm
  show g f i = true
  rw [hf]
  exact h i hi

theorem column_single {i : Nat} {qs : List Pat} (h : i < qs.length) : column i [qs] = [qs[i]] := by
  simp [column, List.getElem?_eq_getElem h]

theorem covers_one_sound_aux (tab : Table) : ∀ (n : Nat) (p : Pat) (t : Ty), p.size ≤ n →
    covers tab t [p] = true → ∀ v, ValTy tab v t → p.matches v = true := by
  intro n
  induction n with
  | zero => intro p t hs; have := Pat.size_pos p; omega
  | succ n ih =>
    intro p t hs hc v hv
    by_cases hcp : p.isCatchAll = true
    · exact Pat.matches_of_catchAll hcp v
    · have hnc : [p].any Pat.isCatchAll = false := by simpa using hcp
      have hne : [p] ≠ [] := by simp
      cases t with
      | bool =>
        rw [covers.eq_def] at hc
        simp only [hne, hnc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte, Bool.and_eq_true] at hc
        have h1 := Pat.mem_of_contains (p := .bool true) rfl hc.1
        have h2 := Pat.mem_of_contains (p := .bool false) rfl hc.2
        simp at h1 h2
        subst h1
        simp at h2
      | unit =>
        rw [covers.eq_def] at hc
        simp only [hne, hnc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte] at hc
        have h1 := Pat.mem_of_contains (p := .unit) rfl hc
        simp at h1
        subst h1
        cases v <;> simp_all [ValTy, Ty.isOpaque, Pat.matches]
      | tup ts =>
        rw [covers.eq_def] at hc
        simp only [hne, hnc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte, Bool.and_eq_true,
          Bool.not_eq_true'] at hc
        obtain ⟨hrows, hall⟩ := hc
        cases p with
        | tup qs =>
          have hlen : qs.length = ts.length := Classical.byContradiction fun hl => by
            simp [tupArgs, hl] at hrows
          have hrow : tupArgs ts.length [.tup qs] = [qs] := by simp [tupArgs, hlen]
          rw [hrow] at hall
          cases v with
          | tup vs =>
            have hvs : ValsTy tab vs ts := hv
            have hl2 := ValsTy_length tab vs ts hvs
            simp only [Pat.matches]
            refine matchesList_of_get qs vs (by omega) fun i h1 h2 => ?_
            have hi := all_zipIdx_get (g := fun f i => covers tab f (column i [qs])) hall i
              (by omega)
            rw [column_single h1] at hi
            have hsz := Pat.size_lt_of_getElem h1
            simp only [Pat.size] at hs
            exact ih qs[i] ts[i] (by omega) hi vs[i] (ValsTy_get tab vs ts hvs i h2 (by omega))
          | _ => simp [ValTy, Ty.isOpaque] at hv
        | _ => simp [tupArgs] at hrows
      | adt m args =>
        cases v with
        | ctor c vs =>
          obtain ⟨ti, ci, h1, h2, h3, h4, h5, h6⟩ := hv
          rw [covers.eq_def] at hc
          simp only [hne, hnc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte, h1,
            List.all_eq_true] at hc
          have hc' := hc c h2
          rw [h3] at hc'
          simp only [Bool.and_eq_true, Bool.not_eq_true'] at hc'
          obtain ⟨hrows, hall⟩ := hc'
          cases p with
          | ctor d qs =>
            have hd : d = c ∧ qs.length = ci.fields.length := Classical.byContradiction fun hh => by
              simp [ctorArgs, hh] at hrows
            obtain ⟨rfl, hlen⟩ := hd
            have hrow : ctorArgs d ci.fields.length [.ctor d qs] = [qs] := by simp [ctorArgs, hlen]
            rw [hrow] at hall
            have hl2 := ValsTy_length tab vs _ h6
            simp only [List.length_map] at hl2
            simp only [Pat.matches, beq_self_eq_true, Bool.true_and]
            refine matchesList_of_get qs vs (by omega) fun i h1 h2 => ?_
            have hi := all_zipIdx_get (g := fun f i => covers tab f (column i [qs])) hall i
              (by simp; omega)
            rw [column_single h1] at hi
            have hsz := Pat.size_lt_of_getElem h1
            simp only [Pat.size] at hs
            simp only [List.getElem_map] at hi
            have hv' := ValsTy_get tab vs _ h6 i h2 (by simp; omega)
            rw [List.getElem_map] at hv'
            exact ih qs[i] _ (by omega) hi vs[i] hv'
          | _ => simp [ctorArgs] at hrows
        | _ => simp [ValTy, Ty.isOpaque] at hv
      | _ =>
        rw [covers.eq_def] at hc
        simp [hne, hnc] at hc

/-- spec §5.5, `covers` on one pattern: a pattern that covers its type on its own matches every
value of it. -/
theorem covers_one_sound {tab : Table} {t : Ty} {p : Pat} (hc : covers tab t [p] = true) :
    ∀ v, ValTy tab v t → p.matches v = true :=
  covers_one_sound_aux tab p.size p t (Nat.le_refl _) hc

/-! ### An unreachable branch is useless -/

/-- Patterns `c rs` after which the constructor `c` is `done`: some earlier branch of that
constructor covers each field on its own. It matches every value `c vs` of `t`. -/
theorem done_sound {tab : Table} {t : Ty} {prev : List Pat} {c : String}
    (hd : (prev.any fun q => match q with
      | .ctor d qs => d == c && ctorComplete tab t d qs
      | _ => false) = true)
    {vs : List Val} (hv : ValTy tab (.ctor c vs) t) :
    ∃ q ∈ prev, q.matches (.ctor c vs) = true := by
  obtain ⟨q, hq, hqd⟩ := List.any_eq_true.mp hd
  refine ⟨q, hq, ?_⟩
  cases q with
  | ctor d rs =>
    simp only [Bool.and_eq_true, beq_iff_eq] at hqd
    obtain ⟨rfl, hcc⟩ := hqd
    cases t with
    | adt n args =>
      obtain ⟨ti, ci, h1, h2, h3, h4, h5, h6⟩ := hv
      simp only [ctorComplete, h3, Bool.and_eq_true, beq_iff_eq] at hcc
      obtain ⟨hlen, hall⟩ := hcc
      have hl2 := ValsTy_length tab vs _ h6
      simp only [List.length_map] at hl2
      simp only [Pat.matches, beq_self_eq_true, Bool.true_and]
      refine matchesList_of_get rs vs (by omega) fun i h1' h2' => ?_
      rw [List.all_eq_true] at hall
      have hi : i < (List.map (instTy args.toArray) ci.fields).length := by simp; omega
      have hm := hall ((List.map (instTy args.toArray) ci.fields)[i], rs[i])
        (by
          have := List.getElem_mem (l := (List.map (instTy args.toArray) ci.fields).zip rs)
            (n := i) (by simp; omega)
          simpa using this)
      have hv' := ValsTy_get tab vs _ h6 i h2' (by simp; omega)
      exact covers_one_sound hm _ hv'
    | _ => simp [ValTy] at hv; all_goals simp [ctorComplete] at hcc
  | _ => simp at hqd

theorem unreachable_useless {tab : Table} {t : Ty} {prev : List Pat} {p : Pat}
    (h : branchUnreachable tab t prev p = true) :
    ∀ v, ValTy tab v t → p.matches v = true → ∃ q ∈ prev, q.matches v = true := by
  intro v hv hpm
  unfold branchUnreachable at h
  simp only [Bool.or_eq_true, Bool.and_eq_true] at h
  rcases h with ((hA | hB) | hC) | hD
  · obtain ⟨q, hq, hc⟩ := List.any_eq_true.mp hA
    exact ⟨q, hq, covers_one_sound hc v hv⟩
  · exact ⟨p, Pat.mem_of_contains hB.1 hB.2, hpm⟩
  · cases p with
    | ctor c qs =>
      cases v with
      | ctor c' vs =>
        simp only [Pat.matches, Bool.and_eq_true, beq_iff_eq] at hpm
        obtain ⟨rfl, _⟩ := hpm
        exact done_sound hC hv
      | _ => simp [Pat.matches] at hpm
    | _ => simp at hC
  · cases t with
    | bool =>
      simp only [Bool.and_eq_true] at hD
      cases v with
      | bool b =>
        cases b
        · exact ⟨.bool false, Pat.mem_of_contains rfl hD.2, rfl⟩
        · exact ⟨.bool true, Pat.mem_of_contains rfl hD.1, rfl⟩
      | _ => simp [ValTy, Ty.isOpaque] at hv
    | adt n args =>
      cases v with
      | ctor c vs =>
        obtain ⟨ti, ci, h1, h2, h3, h4, h5, h6⟩ := hv
        simp only [h1, List.all_eq_true] at hD
        exact done_sound (hD c h2) ⟨ti, ci, h1, h2, h3, h4, h5, h6⟩
      | _ => simp [ValTy, Ty.isOpaque] at hv
    | _ => simp at hD

/-! ### The full check implies the per-column rule -/

theorem column_cons (i : Nat) (r : List Pat) (rows : List (List Pat)) :
    column i (r :: rows) = match r[i]? with
      | some x => x :: column i rows
      | none => column i rows := by
  cases h : r[i]? <;> simp [column, h]

theorem column_defRows_sub (j : Nat) : ∀ P : List (List Pat),
    (column j (defRows P)).Sublist (column (j + 1) P)
  | [] => by simp [defRows, column]
  | r :: P => by
    have ih := column_defRows_sub j P
    simp only [defRows] at ih
    simp only [defRows, List.filterMap_cons]
    cases r with
    | nil => simpa [defRow, column_cons] using ih
    | cons p rest =>
      by_cases hc : p.isCatchAll = true
      · simp only [defRow, hc, ite_true, column_cons, List.getElem?_cons_succ]
        cases rest[j]? with
        | none => exact ih
        | some x => exact ih.cons_cons x
      · simp only [defRow, hc, Bool.false_eq_true, ite_false, column_cons, List.getElem?_cons_succ]
        cases rest[j]? with
        | none => exact ih
        | some x => exact ih.cons x

theorem column_specRows_sub (h : Head) (j : Nat) : ∀ P : List (List Pat),
    (column (h.arity + j) (specRows h P)).Sublist (column (j + 1) P)
  | [] => by simp [specRows, column]
  | r :: P => by
    have ih := column_specRows_sub h j P
    simp only [specRows] at ih
    simp only [specRows, List.filterMap_cons]
    cases r with
    | nil => simpa [specRow, column_cons] using ih
    | cons p rest =>
      cases hs : specRow h (p :: rest) with
      | none =>
        simp only [column_cons (j + 1), List.getElem?_cons_succ]
        cases rest[j]? with
        | none => exact ih
        | some x => exact ih.cons x
      | some r' =>
        simp only [specRow, Option.map_eq_some_iff] at hs
        obtain ⟨a, ha, rfl⟩ := hs
        have hl := Pat.spec_length ha
        have hg : (a ++ rest)[h.arity + j]? = rest[j]? := by
          rw [List.getElem?_append_right (by omega)]
          simp [hl]
        simp only [column_cons, hg, List.getElem?_cons_succ]
        cases rest[j]? with
        | none => exact ih
        | some x => exact ih.cons_cons x

/-- The sub-patterns of the patterns of head `h`. -/
def headArgs (h : Head) (ps : List Pat) : List (List Pat) :=
  ps.filterMap fun p => if p.head? = some h then some p.args else none

theorem headArgs_cons (h : Head) (p : Pat) (ps : List Pat) :
    headArgs h (p :: ps) =
      if p.head? = some h then p.args :: headArgs h ps else headArgs h ps := by
  unfold headArgs
  rw [List.filterMap_cons]
  split <;> simp_all

theorem tupArgs_eq (k : Nat) : ∀ ps : List Pat, tupArgs k ps = headArgs (.tup k) ps
  | [] => rfl
  | p :: ps => by
    rw [headArgs_cons, ← tupArgs_eq k ps]
    cases p <;> simp [tupArgs, Pat.head?, Pat.args]

theorem ctorArgs_eq (c : String) (k : Nat) : ∀ ps : List Pat,
    ctorArgs c k ps = headArgs (.ctor c k) ps
  | [] => rfl
  | p :: ps => by
    rw [headArgs_cons, ← ctorArgs_eq c k ps]
    cases p <;> simp [ctorArgs, Pat.head?, Pat.args]

theorem headArgs_ne_nil {h : Head} {ps : List Pat} {p : Pat} (hp : p ∈ ps)
    (hh : p.head? = some h) : headArgs h ps ≠ [] := by
  intro hnil
  rw [headArgs, List.filterMap_eq_nil_iff] at hnil
  have := hnil p hp
  simp [hh] at this

theorem Pat.spec_of_head {p : Pat} {h' h : Head} (hp : p.head? = some h') :
    p.spec h = if h' = h then some p.args else none := by
  simp [Pat.spec, hp]

/-- With no catch-all in the first column, the sub-pattern columns of `S(h, P)` are those of the
patterns of head `h` in it. -/
theorem column_specRows_headArgs (h : Head) : ∀ P : List (List Pat),
    (∀ p ∈ column 0 P, p.isCatchAll = false) → ∀ i, i < h.arity →
      column i (specRows h P) = column i (headArgs h (column 0 P))
  | [] => by intros; simp [specRows, column, headArgs]
  | r :: P => by
    intro hnc i hi
    have ih := column_specRows_headArgs h P
      (fun p hp => hnc p (by
        rw [column_cons]; cases r[0]? <;> simp [hp])) i hi
    simp only [specRows] at ih
    simp only [specRows, List.filterMap_cons]
    cases r with
    | nil => simpa [specRow, column_cons] using ih
    | cons p rest =>
      have hp := hnc p (by simp [column_cons])
      have hh : p.head?.isSome = true := by cases p <;> simp_all [Pat.head?, Pat.isCatchAll]
      obtain ⟨h', hh'⟩ := Option.isSome_iff_exists.mp hh
      have hcol : column 0 ((p :: rest) :: P) = p :: column 0 P := by simp [column_cons]
      rw [hcol]
      by_cases he : h' = h
      · subst he
        have hs : specRow h' (p :: rest) = some (p.args ++ rest) := specRow_of_head _ hh'
        have hl := Pat.args_length_of_head hh'
        have hx : headArgs h' (p :: column 0 P) = p.args :: headArgs h' (column 0 P) := by
          simp [headArgs, hh']
        rw [hs, hx]
        simp only [column_cons, List.getElem?_append_left (show i < p.args.length by omega), ih]
      · have hs : specRow h (p :: rest) = none := by
          simp [specRow, Pat.spec_of_head hh', he]
        have hx : headArgs h (p :: column 0 P) = headArgs h (column 0 P) := by
          simp [headArgs, hh', he]
        rw [hs, hx]
        exact ih

/-- No head completes a type that has a value, once every declared type has a constructor. -/
theorem complete_nil {tab : Table} (hne : tab.CtorsNe) (t : Ty) : complete tab t [] = false := by
  cases t <;> simp only [complete, List.contains, List.elem, Bool.and_self]
  rename_i n args
  cases hti : tab.type? n with
  | none => rfl
  | some ti =>
    simp only []
    obtain ⟨c, hc⟩ := List.exists_mem_of_ne_nil _ (hne n ti hti)
    rw [Bool.eq_false_iff]
    intro hall
    have := List.all_eq_true.mp hall c hc
    rcases hci : tab.ctor? c with _ | ci <;> simp [hci] at this

theorem useful_empty_wilds {tab : Table} (hne : tab.CtorsNe) :
    ∀ ts : List Ty, useful tab ts [] (List.replicate ts.length .wild) = true
  | [] => by simp [useful]
  | t :: ts => by
    have ih := useful_empty_wilds hne ts
    rw [List.length_cons, List.replicate_succ, useful]
    simp [Pat.head?, heads, complete_nil hne, defRows, ih]

theorem complete_fits {tab : Table} (hne : tab.CtorsNe) {t : Ty} {hs : List Head}
    (hc : complete tab t hs = true) : ∃ h ∈ hs, ∃ tys, specTys tab t h = some tys := by
  cases t <;> simp only [complete, Bool.false_eq_true] at hc
  case bool =>
    simp only [Bool.and_eq_true, List.contains_iff_mem] at hc
    exact ⟨.bool true, hc.1, [], rfl⟩
  case unit => exact ⟨.unit, List.contains_iff_mem.mp hc, [], rfl⟩
  case tup ts => exact ⟨.tup ts.length, List.contains_iff_mem.mp hc, ts, by simp [specTys]⟩
  case adt n args =>
    cases hti : tab.type? n with
    | none => simp [hti] at hc
    | some ti =>
      rw [hti] at hc
      obtain ⟨c, hcm⟩ := List.exists_mem_of_ne_nil _ (hne n ti hti)
      have hc' := List.all_eq_true.mp hc c hcm
      cases hci : tab.ctor? c with
      | none => simp [hci] at hc'
      | some ci =>
        rw [hci] at hc'
        exact ⟨.ctor c ci.fields.length, List.contains_iff_mem.mp hc',
          ci.fields.map (instTy args.toArray), by simp [specTys, hti, hci, hcm]⟩

theorem mem_column_zero {p : Pat} {rest : List Pat} {P : List (List Pat)}
    (h : (p :: rest) ∈ P) : p ∈ column 0 P := by
  simp only [column, List.mem_filterMap]
  exact ⟨p :: rest, h, by simp⟩

theorem Pat.eq_of_head_bool {p : Pat} {b : Bool} (h : p.head? = some (.bool b)) : p = .bool b := by
  cases p <;> simp_all [Pat.head?]

theorem Pat.eq_of_head_unit {p : Pat} (h : p.head? = some .unit) : p = .unit := by
  cases p <;> simp_all [Pat.head?]

/-- The first column of `P` is covered when its heads are complete and, for each head that fits
the type, `S(h, P)` covers the sub-pattern columns. -/
theorem covers_col0 {tab : Table} (hne : tab.CtorsNe) (t : Ty) (P : List (List Pat))
    (hc : complete tab t (heads P) = true)
    (hIH : ∀ h ∈ heads P, ∀ tys, specTys tab t h = some tys →
      ∀ i (hi : i < tys.length), covers tab tys[i] (column i (specRows h P)) = true) :
    covers tab t (column 0 P) = true := by
  by_cases hany : (column 0 P).any Pat.isCatchAll = true
  · exact covers_of_catchAll tab t hany
  · have hnc : ∀ p ∈ column 0 P, p.isCatchAll = false := fun p hp => by
      cases h : p.isCatchAll
      · rfl
      · exact absurd (List.any_eq_true.mpr ⟨p, hp, h⟩) hany
    have hmem : ∀ h ∈ heads P, ∃ p, p ∈ column 0 P ∧ p.head? = some h := fun h hh => by
      obtain ⟨p, rest, hp, hph⟩ := mem_heads.mp hh
      exact ⟨p, mem_column_zero hp, hph⟩
    cases t <;> simp only [complete, Bool.false_eq_true] at hc
    case bool =>
      simp only [Bool.and_eq_true, List.contains_iff_mem] at hc
      obtain ⟨p1, hp1, hh1⟩ := hmem _ hc.1
      obtain ⟨p2, hp2, hh2⟩ := hmem _ hc.2
      rw [Pat.eq_of_head_bool hh1] at hp1
      rw [Pat.eq_of_head_bool hh2] at hp2
      rw [covers]
      simp only [Pat.ne_nil_of_mem hp1, hany, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte,
        Bool.and_eq_true]
      exact ⟨Pat.contains_of_mem rfl hp1, Pat.contains_of_mem rfl hp2⟩
    case unit =>
      obtain ⟨p1, hp1, hh1⟩ := hmem _ (List.contains_iff_mem.mp hc)
      rw [Pat.eq_of_head_unit hh1] at hp1
      rw [covers]
      simp only [Pat.ne_nil_of_mem hp1, hany, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte]
      exact Pat.contains_of_mem rfl hp1
    case tup ts =>
      have hh := List.contains_iff_mem.mp hc
      obtain ⟨p1, hp1, hh1⟩ := hmem _ hh
      rw [covers]
      simp only [Pat.ne_nil_of_mem hp1, hany, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte,
        Bool.and_eq_true, Bool.not_eq_true']
      refine ⟨?_, all_zipIdx_of_get (g := fun f i => covers tab f
        (column i (tupArgs ts.length (column 0 P)))) fun i hi => ?_⟩
      · rw [tupArgs_eq]
        exact List.isEmpty_eq_false_iff.mpr (headArgs_ne_nil hp1 hh1)
      · rw [tupArgs_eq, ← column_specRows_headArgs (.tup ts.length) P hnc i (by simpa [Head.arity])]
        exact hIH _ hh ts (by simp [specTys]) i hi
    case adt n args =>
      cases hti : tab.type? n with
      | none => simp [hti] at hc
      | some ti =>
        rw [hti] at hc
        have hall := List.all_eq_true.mp hc
        obtain ⟨c0, hc0⟩ := List.exists_mem_of_ne_nil _ (hne n ti hti)
        have hp0 : column 0 P ≠ [] := by
          have := hall c0 hc0
          cases hci : tab.ctor? c0 with
          | none => simp [hci] at this
          | some ci =>
            rw [hci] at this
            obtain ⟨p, hp, _⟩ := hmem _ (List.contains_iff_mem.mp this)
            exact Pat.ne_nil_of_mem hp
        rw [covers]
        simp only [hp0, hany, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte]
        simp only [hti]
        refine List.all_eq_true.mpr fun c hcm => ?_
        have hc' := hall c hcm
        cases hci : tab.ctor? c with
        | none => simp [hci] at hc'
        | some ci =>
          rw [hci] at hc'
          have hh := List.contains_iff_mem.mp hc'
          obtain ⟨p1, hp1, hh1⟩ := hmem _ hh
          simp only [Bool.and_eq_true, Bool.not_eq_true']
          refine ⟨?_, all_zipIdx_of_get (g := fun f i => covers tab f
            (column i (ctorArgs c ci.fields.length (column 0 P)))) fun i hi => ?_⟩
          · rw [ctorArgs_eq]
            exact List.isEmpty_eq_false_iff.mpr (headArgs_ne_nil hp1 hh1)
          · rw [ctorArgs_eq, ← column_specRows_headArgs (.ctor c ci.fields.length) P hnc i
              (by simpa [Head.arity] using hi)]
            exact hIH _ hh _ (by simp [specTys, hti, hci, hcm]) i hi

/-- `useful` on the all-`_` vector, read column by column: if `_` is not useful, every column is
covered. The recursion is `useful`'s. In the complete case the first column is covered by
`covers_col0` and a later one by any head that fits, since a column of `S(h, P)` past the fields
is a sublist of the same column of `P`. In the default case a row of `D(P)` exists, so the first
column holds a catch-all, and the later columns come from `D(P)`. -/
theorem useful_wilds_aux (tab : Table) (hne : tab.CtorsNe) (ts : List Ty) (P : List (List Pat))
    (q : List Pat) :
    q = List.replicate ts.length .wild → (∀ r ∈ P, r.length = ts.length) →
    useful tab ts P q = false → ∀ i (hi : i < ts.length), covers tab ts[i] (column i P) = true := by
  fun_induction useful tab ts P q
  · intro _ _ _ i hi; simp at hi
  · rename_i t ts P p qs h hph tys hspec ih
    intro hq
    obtain ⟨rfl, _⟩ : p = .wild ∧ _ := by simpa [List.replicate_succ] using hq
    simp [Pat.head?] at hph
  · rename_i t ts P p qs h hph hnone
    intro hq
    obtain ⟨rfl, _⟩ : p = .wild ∧ _ := by simpa [List.replicate_succ] using hq
    simp [Pat.head?] at hph
  · rename_i t ts P p qs hph hs hc ih
    intro hq hP hany i hi
    have hq' : p = .wild ∧ qs = List.replicate ts.length .wild := by
      simpa [List.replicate_succ] using hq
    have hP' : ∀ r ∈ P, r.length = ts.length + 1 := fun r hr => by simpa using hP r hr
    have hIH : ∀ h ∈ heads P, ∀ tys, specTys tab t h = some tys →
        ∀ i (hi : i < (tys ++ ts).length),
          covers tab (tys ++ ts)[i] (column i (specRows h P)) = true := by
      intro h hh tys hspec
      have hfalse : useful tab (tys ++ ts) (specRows h P)
          (List.replicate h.arity .wild ++ qs) = false := by
        have := List.any_eq_false.mp hany ⟨h, hh⟩ (List.mem_attach _ _)
        simpa [hspec] using this
      have hlen := specTys_length hspec
      refine ih h hh tys ?_ ?_ hfalse
      · rw [hq'.2, List.replicate_append_replicate, List.length_append, hlen]
      · intro r hr
        have := specRows_len (h := h) (n := ts.length) hP' r hr
        simp [this, hlen]
    cases i with
    | zero =>
      refine covers_col0 hne t P hc fun h hh tys hspec j hj => ?_
      have := hIH h hh tys hspec j (by simp; omega)
      simpa [List.getElem_append_left hj] using this
    | succ j =>
      obtain ⟨h, hh, tys, hspec⟩ := complete_fits hne hc
      have hlen := specTys_length hspec
      have hj : j < ts.length := by simpa using hi
      have := hIH h hh tys hspec (tys.length + j) (by simp; omega)
      have hsub := column_specRows_sub h j P
      rw [← hlen] at hsub
      exact covers_sublist tab _ _ (by simpa [List.getElem_append_right] using this) _ hsub
  · rename_i t ts P p qs hph hs hc ih
    intro hq hP hfalse i hi
    have hq' : p = .wild ∧ qs = List.replicate ts.length .wild := by
      simpa [List.replicate_succ] using hq
    have hP' : ∀ r ∈ P, r.length = ts.length + 1 := fun r hr => by simpa using hP r hr
    have hD : defRows P ≠ [] := by
      intro hnil
      rw [hnil, hq'.2, useful_empty_wilds hne ts] at hfalse
      exact absurd hfalse (by simp)
    have hIH := ih hq'.2 (defRows_len hP') hfalse
    cases i with
    | zero =>
      obtain ⟨r', hr'⟩ := List.exists_mem_of_ne_nil _ hD
      simp only [defRows, List.mem_filterMap] at hr'
      obtain ⟨r, hr, hdr⟩ := hr'
      cases r with
      | nil => simp [defRow] at hdr
      | cons p0 rest =>
        simp only [defRow] at hdr
        split at hdr
        · rename_i hcp
          exact covers_of_catchAll tab t (List.any_eq_true.mpr ⟨p0, mem_column_zero hr, hcp⟩)
        · simp at hdr
    | succ j =>
      exact covers_sublist tab _ _ (hIH j (by simpa using hi)) _ (column_defRows_sub j P)
  · rename_i ts P q h1 h2
    intro hq
    exfalso
    cases ts with
    | nil => exact h1 rfl (by simpa using hq)
    | cons t ts' => exact h2 t ts' .wild _ rfl (by simpa [List.replicate_succ] using hq)

/-- If `_` is not useful against `P`, each column of `P` is covered. -/
theorem useful_wilds_covers {tab : Table} (hne : tab.CtorsNe) {ts : List Ty}
    {P : List (List Pat)} (hP : ∀ r ∈ P, r.length = ts.length)
    (hu : useful tab ts P (List.replicate ts.length .wild) = false) :
    ∀ i (hi : i < ts.length), covers tab ts[i] (column i P) = true :=
  useful_wilds_aux tab hne ts P _ rfl hP hu

theorem column_zero_singletons : ∀ ps : List Pat, column 0 (ps.map fun p => [p]) = ps
  | [] => rfl
  | p :: ps => by simp [column_cons, column_zero_singletons ps]

/-- T4 against the spec's rule (docs/lean-model-v0.md §5): if the full check accepts the branches
`ps`, so does the per-column rule `covers`. The converse is false (`gap`). The premise is that
every declared type has a constructor, which `checkTypes` rejects otherwise
(`checkTypes_ctorsNe`); on a type with none, `complete` holds of no heads yet vacuously, and `full`
accepts what `covers` refuses. -/
theorem full_covers {tab : Table} (hne : tab.CtorsNe) {t : Ty} {ps : List Pat}
    (hf : full tab t ps = true) : covers tab t ps = true := by
  have hu : useful tab [t] (ps.map ([·])) [.wild] = false := by simpa [full] using hf
  have := useful_wilds_aux tab hne [t] (ps.map ([·])) [.wild] rfl
    (by intro r hr; obtain ⟨p, _, rfl⟩ := List.mem_map.mp hr; rfl) hu 0 (by simp)
  simpa [column_zero_singletons] using this

end SproutCore
