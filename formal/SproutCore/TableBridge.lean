import SproutCore.Judgment
import SproutCore.JudgmentLemmas

/-!
# The checker's table is the judgment's (docs/lean-model-v0.md §9 2c-2)

`checkTypes_table`: `checkTypes p = .ok tab → tab = p.table`. The checker (`Check.checkTypes`)
builds the table the typing rules read from the declarations by an algorithm; the judgment
(`Program.table`) builds its own from the spec text. This file proves they agree, so that
T2 over ADTs (2c-3, 2c-4b) states the judgment at `p.table` and runs the checker at its own.

The proof has four parts, in this order:

1. **Fields.** `fieldTy` reads a field type as `Ty.elab` does (`fieldTys_elab`), so the
   constructors' fields are `Program.ctorFields`'. Both reject a field that names `_`.
2. **Loops.** What a successful `checkTypes` says of the declarations: type names distinct,
   parameters distinct apart from `_`, every field read, and the constructors in the judgment's
   order (`checkTypes_inv`).
3. **Marks.** The checker marks `.gen i` over the elaborated fields, the judgment marks the name
   `ps[i]` over the written ones; they agree (`genMarks_fieldTy`) once a `Marks` is read as a
   pair (`Marks.toPair`), so one checker pass is one judgment pass (`Program.step_conv`).
4. **Fixed points.** Each pass only adds marks, so `2 × parameters` passes reach the fixed
   point. `MarkTab.fix` (fuel `2 × parameters + 1`, early exit) and `Program.marksFrom` (exactly
   `2 × parameters` passes) land on the same table (`fixG_eq_iterN`, `MarkTab.fix_eq_iterN`),
   in both phases of spec §7 rule 8; `Program.variance_eq` and `checkTypes_table` follow.
-/

namespace SproutCore

/-! ### Loops -/

/-- A `for` loop in `Except` that finishes: an invariant over the prefix consumed so far holds at
the end if each step keeps it. The loops below never end early (`.done`). -/
theorem forIn_inv {ε α β : Type} (f : α → β → Except ε (ForInStep β))
    (P : List α → β → Prop)
    (hstep : ∀ pre x b s, P pre b → f x b = .ok s →
      ∃ b', s = .yield b' ∧ P (pre ++ [x]) b') :
    ∀ (l pre : List α) (b r : β), P pre b → forIn l b f = .ok r → P (pre ++ l) r
  | [], pre, b, r, hP, h => by
    simp only [List.forIn_nil] at h
    cases h
    simpa using hP
  | x :: l, pre, b, r, hP, h => by
    simp only [List.forIn_cons] at h
    cases hf : f x b with
    | error e => rw [hf] at h; cases h
    | ok s =>
      rw [hf] at h
      obtain ⟨b', rfl, hb'⟩ := hstep pre x b s hP hf
      have := forIn_inv f P hstep l (pre ++ [x]) b' r hb' h
      simpa using this

/-! ### Fields: `fieldTy` and `Ty.elab` -/

theorem fieldTys_nil (tab : Table) (ps : List String) :
    fieldTys tab ps [] = .ok [] := by
  simp [fieldTys, pure, Except.pure]

theorem fieldTys_cons_ok {tab : Table} {ps : List String} {t : Ty} {ts rs : List Ty}
    (h : fieldTys tab ps (t :: ts) = .ok rs) :
    ∃ r rs', fieldTy tab ps t = .ok r ∧ fieldTys tab ps ts = .ok rs' ∧ rs = r :: rs' := by
  simp only [fieldTys] at h
  cases h1 : fieldTy tab ps t with
  | error e => simp [h1, bind, Except.bind] at h
  | ok r =>
    cases h2 : fieldTys tab ps ts with
    | error e => simp [h1, h2, bind, Except.bind] at h
    | ok rs' =>
      simp [h1, h2, bind, Except.bind, pure, Except.pure] at h
      exact ⟨r, rs', rfl, rfl, h.symm⟩

theorem fieldTy_named_ok {tab : Table} {ps : List String} {v : String} {r : Ty}
    (h : fieldTy tab ps (.named v) = .ok r) :
    v ≠ "_" ∧ ∃ i, ps.findIdx? (· == v) = some i ∧ r = .gen i := by
  simp only [fieldTy] at h
  by_cases hv : v = "_"
  · simp [hv] at h
  · simp only [hv, beq_iff_eq, ite_false] at h
    cases hf : ps.findIdx? (· == v) with
    | none => simp [hf] at h
    | some i =>
      simp [hf, pure, Except.pure] at h
      exact ⟨hv, i, rfl, h.symm⟩

theorem fieldTy_tup_ok {tab : Table} {ps : List String} {ts : List Ty} {r : Ty}
    (h : fieldTy tab ps (.tup ts) = .ok r) :
    ∃ rs, fieldTys tab ps ts = .ok rs ∧ r = .tup rs := by
  simp only [fieldTy] at h
  cases h1 : fieldTys tab ps ts with
  | error e => simp [h1, bind, Except.bind] at h
  | ok rs =>
    simp [h1, bind, Except.bind, pure, Except.pure] at h
    exact ⟨rs, rfl, h.symm⟩

theorem fieldTy_adt_ok {tab : Table} {ps : List String} {n : String} {ts : List Ty} {r : Ty}
    (h : fieldTy tab ps (.adt n ts) = .ok r) :
    ∃ ti rs, tab.type? n = some ti ∧ ts.length = ti.nparams ∧ fieldTys tab ps ts = .ok rs ∧
      r = .adt n rs := by
  simp only [fieldTy] at h
  cases h0 : adtArity tab n ts with
  | error e => simp [h0, bind, Except.bind] at h
  | ok u =>
    cases h1 : fieldTys tab ps ts with
    | error e => simp [h0, h1, bind, Except.bind] at h
    | ok rs =>
      simp [h0, h1, bind, Except.bind, pure, Except.pure] at h
      simp only [adtArity] at h0
      split at h0
      · simp at h0
      · rename_i ti hti
        split at h0
        · simp at h0
        · rename_i hlen
          exact ⟨ti, rs, hti, by simpa using hlen, rfl, h.symm⟩

theorem fieldTy_arr_ok {tab : Table} {ps : List String} {as : List Ty} {a : Ty} {e : Eff} {r : Ty}
    (h : fieldTy tab ps (.arr as a e) = .ok r) :
    ∃ as' a', fieldTys tab ps as = .ok as' ∧ fieldTy tab ps a = .ok a' ∧
      ¬ (a.isArr = true ∧ e = .io) ∧ r = mkArr as' a' e := by
  simp only [fieldTy] at h
  split at h
  · simp [throw, throwThe, MonadExcept.throw] at h
  · rename_i hne
    have hio : ¬ (a.isArr = true ∧ e = .io) := by
      rintro ⟨hA, rfl⟩
      cases a <;> simp [Ty.isArr] at hA
      exact hne _ _ _ rfl rfl
    cases h1 : fieldTys tab ps as with
    | error e' => simp [h1, bind, Except.bind] at h
    | ok as' =>
      cases h2 : fieldTy tab ps a with
      | error e' => simp [h1, h2, bind, Except.bind] at h
      | ok a' =>
        simp [h1, h2, bind, Except.bind, pure, Except.pure] at h
        exact ⟨as', a', rfl, rfl, hio, h.symm⟩

theorem fieldTy_prim_ok {tab : Table} {ps : List String} {t r : Ty}
    (h : fieldTy tab ps t = .ok r) (ht : t = .int ∨ t = .bool ∨ t = .str ∨ t = .unit) :
    r = t := by
  rcases ht with rfl | rfl | rfl | rfl <;>
    simp [fieldTy, pure, Except.pure] at h <;> exact h.symm

theorem fieldTy_bad {tab : Table} {ps : List String} {t r : Ty}
    (h : fieldTy tab ps t = .ok r) : ∀ n, t ≠ .mv n ∧ t ≠ .skolem n ∧ t ≠ .gen n := by
  intro n
  refine ⟨?_, ?_, ?_⟩ <;> rintro rfl <;> simp [fieldTy, throw, throwThe, MonadExcept.throw] at h

theorem idxOf_of_findIdx? {ps : List String} {v : String} {i : Nat}
    (h : ps.findIdx? (· == v) = some i) : ps.idxOf v = i := by
  rw [List.findIdx?_eq_some_iff_findIdx_eq] at h
  exact h.2

theorem mem_of_findIdx? {ps : List String} {v : String} {i : Nat}
    (h : ps.findIdx? (· == v) = some i) : v ∈ ps := by
  rw [List.findIdx?_eq_some_iff_getElem] at h
  obtain ⟨hi, hv, _⟩ := h
  have : ps[i] = v := by simpa using hv
  exact this ▸ List.getElem_mem hi

mutual
/-- What the checker reads, the judgment reads too: every variable of a written field type is a
parameter other than `_`, and `Ty.elab` at `.gen (idxOf v)` gives the same type. -/
theorem fieldTy_elab (tab : Table) (ps : List String) :
    ∀ (t r : Ty), fieldTy tab ps t = .ok r →
      (∀ v ∈ t.vars, v ≠ "_" ∧ v ∈ ps) ∧
        t.elab tab (fun v => .gen (ps.idxOf v)) = some r
  | .named v, r, h => by
    obtain ⟨hv, i, hi, rfl⟩ := fieldTy_named_ok h
    refine ⟨?_, ?_⟩
    · intro w hw
      simp only [Ty.vars, List.mem_singleton] at hw
      subst hw
      exact ⟨hv, mem_of_findIdx? hi⟩
    · simp [Ty.elab, hv, idxOf_of_findIdx? hi]
  | .int, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    simp [Ty.vars, Ty.elab]
  | .bool, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    simp [Ty.vars, Ty.elab]
  | .str, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    simp [Ty.vars, Ty.elab]
  | .unit, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    simp [Ty.vars, Ty.elab]
  | .mv n, r, h => absurd rfl (fieldTy_bad h n).1
  | .skolem n, r, h => absurd rfl (fieldTy_bad h n).2.1
  | .gen n, r, h => absurd rfl (fieldTy_bad h n).2.2
  | .tup ts, r, h => by
    obtain ⟨rs, hrs, rfl⟩ := fieldTy_tup_ok h
    obtain ⟨h1, h2⟩ := fieldTys_elab tab ps ts rs hrs
    refine ⟨by simpa [Ty.vars] using h1, ?_⟩
    simp [Ty.elab, h2]
  | .arr as a e, r, h => by
    obtain ⟨as', a', has, ha, hio, rfl⟩ := fieldTy_arr_ok h
    obtain ⟨h1, h2⟩ := fieldTys_elab tab ps as as' has
    obtain ⟨h3, h4⟩ := fieldTy_elab tab ps a a' ha
    refine ⟨?_, ?_⟩
    · intro v hv
      simp only [Ty.vars, List.mem_append] at hv
      rcases hv with hv | hv
      · exact h1 v hv
      · exact h3 v hv
    · have : (a.isArr && e == .io) = false := by
        cases e
        · cases a.isArr <;> rfl
        · cases hA : a.isArr
          · rfl
          · exact absurd ⟨hA, rfl⟩ hio
      simp only [Ty.elab, h2, h4, this]
      simp
  | .adt n ts, r, h => by
    obtain ⟨ti, rs, hti, hlen, hrs, rfl⟩ := fieldTy_adt_ok h
    obtain ⟨h1, h2⟩ := fieldTys_elab tab ps ts rs hrs
    refine ⟨by simpa [Ty.vars] using h1, ?_⟩
    simp [Ty.elab, hti, hlen, h2]

theorem fieldTys_elab (tab : Table) (ps : List String) :
    ∀ (ts rs : List Ty), fieldTys tab ps ts = .ok rs →
      (∀ v ∈ Ty.varsList ts, v ≠ "_" ∧ v ∈ ps) ∧
        Ty.elabList tab (fun v => .gen (ps.idxOf v)) ts = some rs
  | [], rs, h => by
    simp only [fieldTys_nil, Except.ok.injEq] at h
    subst h
    simp [Ty.varsList, Ty.elabList]
  | t :: ts, rs, h => by
    obtain ⟨r, rs', hr, hrs, rfl⟩ := fieldTys_cons_ok h
    obtain ⟨h1, h2⟩ := fieldTy_elab tab ps t r hr
    obtain ⟨h3, h4⟩ := fieldTys_elab tab ps ts rs' hrs
    refine ⟨?_, ?_⟩
    · intro v hv
      simp only [Ty.varsList, List.mem_append] at hv
      rcases hv with hv | hv
      · exact h1 v hv
      · exact h3 v hv
    · simp [Ty.elabList, h2, h4]
end

/-- What the checker reads as a constructor's fields, the judgment reads as the same. -/
theorem Program.ctorFields_of_fieldTys (p : Program) (ps : List String) (fs fs' : List Ty)
    (h : fieldTys p.kinds ps fs = .ok fs') : p.ctorFields ps fs = some fs' := by
  obtain ⟨h1, h2⟩ := fieldTys_elab p.kinds ps fs fs' h
  unfold Program.ctorFields
  have hall : (Ty.varsList fs).all (ps.contains ·) = true := by
    simp only [List.all_eq_true]
    intro v hv
    obtain ⟨_, b⟩ := h1 v hv
    simp [b]
  rw [hall, h2]
  simp

/-! ### What a successful `checkTypes` says -/

/-- A constructor of the type `n` with parameters `ps`, in the judgment's table. -/
def Program.ctorOf (p : Program) (n : String) (ps : List String) : String × List Ty → CtorInfo :=
  fun (c, fs) =>
    { name := c, ty := n, nparams := ps.length, fields := (p.ctorFields ps fs).getD [] }

/-- One declaration's constructors in the judgment's table. -/
def Program.declCtors (p : Program) :
    String × List String × List (String × List Ty) → List CtorInfo :=
  fun (n, ps, cs) => cs.map (p.ctorOf n ps)

theorem Program.table_ctors (p : Program) : p.table.ctors = p.typeDecls.flatMap p.declCtors := rfl

theorem Program.kinds_names (p : Program) :
    p.kinds.types.map (·.name) = p.typeDecls.map (·.1) := by
  simp only [Program.kinds, List.map_map]
  rfl

theorem nodup_of_zipIdx_any {names : List String}
    (h : ∀ x ∈ names.zipIdx, (names.zipIdx.any fun y => y.1 == x.1 && y.2 != x.2) = false) :
    names.Nodup := by
  refine List.pairwise_iff_getElem.mpr fun i j hi hj hij heq => ?_
  have hx : (names[i], i) ∈ names.zipIdx := List.mem_zipIdx_iff_getElem?.mpr (by simp [hi])
  have hy : (names[j], j) ∈ names.zipIdx := List.mem_zipIdx_iff_getElem?.mpr (by simp [hj])
  have := List.any_eq_false.mp (h _ hx) _ hy
  simp [heq, Nat.ne_of_gt hij] at this

/-- A run of `checkTypes` that succeeds: the type names are distinct, the parameters are
distinct apart from `_`, every field is read, the constructor names are distinct, and the table is
built from the constructors the judgment lists (`Program.table_ctors`), the variances read from
them by `withVariance`. -/
theorem checkTypes_inv {p : Program} {tab : Table} (h : checkTypes p = .ok tab) :
    (p.typeDecls.map (·.1)).Nodup ∧
    (∀ d ∈ p.typeDecls, (d.2.1.filter (· != "_")).Nodup) ∧
    (∀ d ∈ p.typeDecls, ∀ c ∈ d.2.2, ∃ fs', fieldTys p.kinds d.2.1 c.2 = .ok fs') ∧
    tab = { types := withVariance p.kinds.types p.table.ctors, ctors := p.table.ctors } ∧
    (p.typeDecls.flatMap fun d => d.2.2.map (·.1)).Nodup := by
  unfold checkTypes at h
  simp only [bind, Except.bind] at h
  split at h
  · cases h
  rename_i u1 he1
  have k1 := forIn_inv _ (fun pre (_ : PUnit) => ∀ x ∈ pre,
    ((p.kinds.types.map (·.name)).zipIdx.any fun y => y.1 == x.1 && y.2 != x.2) = false) ?_ _ []
    PUnit.unit u1 (by simp) he1
  rotate_left
  · intro pre x b s hP hf
    split at hf
    · simp [throw, throwThe, MonadExcept.throw] at hf
    · rename_i hc
      simp only [pure, Except.pure, Except.ok.injEq] at hf
      subst hf
      refine ⟨_, rfl, ?_⟩
      intro y hy
      rcases List.mem_append.mp hy with hy | hy
      · exact hP y hy
      · simp only [List.mem_singleton] at hy
        subst hy
        simpa [Program.kinds] using hc
  split at h
  · cases h
  rename_i u2 he2
  have k2 := forIn_inv _ (fun pre (_ : PUnit) => ∀ x ∈ pre,
    (((p.typeDecls.flatMap fun d => d.2.2.map (·.1))).zipIdx.any
      fun y => y.1 == x.1 && y.2 != x.2) = false) ?_ _ []
    PUnit.unit u2 (by simp) he2
  rotate_left
  · intro pre x b s hP hf
    split at hf
    · simp [throw, throwThe, MonadExcept.throw] at hf
    · rename_i hc
      simp only [pure, Except.pure, Except.ok.injEq] at hf
      subst hf
      refine ⟨_, rfl, ?_⟩
      intro y hy
      rcases List.mem_append.mp hy with hy | hy
      · exact hP y hy
      · simp only [List.mem_singleton] at hy
        subst hy
        simp only [Bool.or_eq_true, not_or, Bool.not_eq_true] at hc
        exact hc.1
  split at h
  · cases h
  rename_i u3 he3
  have k3 := forIn_inv _
    (fun pre (_ : PUnit) => ∀ d ∈ pre, (d.2.1.filter (· != "_")).Nodup) ?_ _ []
    PUnit.unit u3 (by simp) he3
  rotate_left
  · intro pre x b s hP hf
    split at hf
    · rename_i hc
      simp only [pure, Except.pure, Except.ok.injEq] at hf
      subst hf
      refine ⟨_, rfl, ?_⟩
      intro y hy
      rcases List.mem_append.mp hy with hy | hy
      · exact hP y hy
      · simp only [List.mem_singleton] at hy
        subst hy
        exact hc
    · simp [throw, throwThe, MonadExcept.throw] at hf
  split at h
  · cases h
  rename_i ctors he4
  simp only [pure, Except.pure, Except.ok.injEq] at h
  have k4 := forIn_inv _ (fun pre (b : List CtorInfo) =>
    b = pre.flatMap p.declCtors ∧ ∀ d ∈ pre, d.2.2.isEmpty = false ∧
      ∀ c ∈ d.2.2, ∃ fs', fieldTys p.kinds d.2.1 c.2 = .ok fs') ?_
    _ [] [] ctors ⟨rfl, by simp⟩ he4
  · refine ⟨?_, by simpa using k3, fun d hd c hc => (k4.2 d (by simpa using hd)).2 c hc, ?_,
      nodup_of_zipIdx_any (fun x hx => k2 x (by rw [List.nil_append]; exact hx))⟩
    · have := nodup_of_zipIdx_any (names := p.kinds.types.map (·.name))
        (fun x hx => k1 x (by rw [List.nil_append]; exact hx))
      rwa [Program.kinds_names] at this
    · rw [← h, k4.1, Program.table_ctors, List.nil_append]
      rfl
  · intro pre x b s ⟨hb, hP⟩ hf
    obtain ⟨n, ps, cs⟩ := x
    clear he1 he2 he3 he4 h
    simp only at hf
    have hne : cs.isEmpty = false := by
      cases hc : cs.isEmpty
      · rfl
      · simp only [hc, ↓reduceIte] at hf
        simp [throw, throwThe, MonadExcept.throw] at hf
    rw [ite_eq_right_of_eq_false _ _ (eq_false (by simp [hne]))] at hf
    rcases cs with _ | ⟨⟨c, d⟩, _ | ⟨e, rest⟩⟩
    · simp at hne
    · simp only at hf
      by_cases hct : (c != n && ((p.kinds.types.map (·.name)).contains c ||
          builtinTypeNames.contains c)) = true
      · rw [ite_eq_left_of_eq_true _ _ (eq_true (by simpa [Program.kinds] using hct))] at hf
        simp [throw, throwThe, MonadExcept.throw] at hf
      · rw [ite_eq_right_of_eq_false _ _ (eq_false (by simpa [Program.kinds] using hct))] at hf
        split at hf
        · cases hf
        · rename_i v hv
          simp only [pure, Except.pure, Except.ok.injEq] at hf
          subst hf
          have k := forIn_inv _ (fun pre' (b' : List CtorInfo) =>
            b' = b ++ pre'.map (p.ctorOf n ps) ∧
            ∀ c ∈ pre', ∃ fs', fieldTys p.kinds ps c.2 = .ok fs') ?_ _ [] b v
            ⟨by simp, by simp⟩ hv
          · refine ⟨v, rfl, ?_, ?_⟩
            · rw [List.flatMap_append, ← hb, k.1]
              simp [Program.declCtors]
            · intro d hd
              rcases List.mem_append.mp hd with hd | hd
              · exact hP d hd
              · simp only [List.mem_singleton] at hd
                subst hd
                exact ⟨by simp, by simpa using k.2⟩
          · intro pre' y b' s' ⟨hb', hP'⟩ hf'
            split at hf'
            · simp [throw, throwThe, MonadExcept.throw] at hf'
            · split at hf'
              · cases hf'
              · rename_i fs' hfs
                simp only [pure, Except.pure, Except.ok.injEq] at hf'
                subst hf'
                have hcf := Program.ctorFields_of_fieldTys p ps _ _ hfs
                refine ⟨_, rfl, ?_, ?_⟩
                · rw [hb']
                  simp [hcf, Program.ctorOf]
                · intro c hc
                  rcases List.mem_append.mp hc with hc | hc
                  · exact hP' c hc
                  · simp only [List.mem_singleton] at hc
                    subst hc
                    exact ⟨fs', hfs⟩

    · simp only at hf
      split at hf
      · cases hf
      · rename_i v hv
        simp only [pure, Except.pure, Except.ok.injEq] at hf
        subst hf
        have k := forIn_inv _ (fun pre' (b' : List CtorInfo) =>
          b' = b ++ pre'.map (p.ctorOf n ps) ∧
          ∀ c ∈ pre', ∃ fs', fieldTys p.kinds ps c.2 = .ok fs') ?_ _ [] b v
          ⟨by simp, by simp⟩ hv
        · refine ⟨v, rfl, ?_, ?_⟩
          · rw [List.flatMap_append, ← hb, k.1]
            simp [Program.declCtors]
          · intro d hd
            rcases List.mem_append.mp hd with hd | hd
            · exact hP d hd
            · simp only [List.mem_singleton] at hd
              subst hd
              exact ⟨by simp, by simpa using k.2⟩
        · intro pre' y b' s' ⟨hb', hP'⟩ hf'
          split at hf'
          · simp [throw, throwThe, MonadExcept.throw] at hf'
          · split at hf'
            · cases hf'
            · rename_i fs' hfs
              simp only [pure, Except.pure, Except.ok.injEq] at hf'
              subst hf'
              have hcf := Program.ctorFields_of_fieldTys p ps _ _ hfs
              refine ⟨_, rfl, ?_, ?_⟩
              · rw [hb']
                simp [hcf, Program.ctorOf]
              · intro c hc
                rcases List.mem_append.mp hc with hc | hc
                · exact hP' c hc
                · simp only [List.mem_singleton] at hc
                  subst hc
                  exact ⟨fs', hfs⟩

/-! ### Marks: the checker's and the judgment's, side by side -/

def Marks.toPair (m : Marks) : Judgment.Marks := (m.pos, m.neg)

theorem Marks.toPair_join (a b : Marks) : (a.join b).toPair = a.toPair.or b.toPair := rfl

theorem Marks.toPair_variance (m : Marks) : m.toPair.variance = m.variance := by
  rcases m with ⟨p, n⟩
  cases p <;> cases n <;> rfl

theorem Marks.join_assoc (a b c : Marks) : (a.join b).join c = a.join (b.join c) := by
  rcases a with ⟨a1, a2⟩; rcases b with ⟨b1, b2⟩; rcases c with ⟨c1, c2⟩
  simp [Marks.join, Bool.or_assoc]

theorem Judgment.Marks.or_assoc (a b c : Judgment.Marks) : (a.or b).or c = a.or (b.or c) := by
  rcases a with ⟨a1, a2⟩; rcases b with ⟨b1, b2⟩; rcases c with ⟨c1, c2⟩
  simp [Judgment.Marks.or, Bool.or_assoc]

theorem Judgment.Marks.or_false (a : Judgment.Marks) : a.or (false, false) = a := by
  rcases a with ⟨a1, a2⟩
  simp [Judgment.Marks.or]

theorem Judgment.Marks.false_or (a : Judgment.Marks) :
    Judgment.Marks.or (false, false) a = a := by
  rcases a with ⟨a1, a2⟩
  simp [Judgment.Marks.or]

/-- The parameters other than `_` are distinct: a name found at two positions is `_`. -/
def Params.Distinct (ps : List String) : Prop :=
  ∀ (a b : Nat) (ha : a < ps.length) (hb : b < ps.length),
    ps[a] = ps[b] → ps[a] ≠ "_" → a = b

theorem genMarksList_append (M : String → Nat → Marks) (i : Nat) (pos : Bool) :
    ∀ as bs : List Ty, genMarksList M i pos (as ++ bs) =
      (genMarksList M i pos as).join (genMarksList M i pos bs)
  | [], bs => by
    simp only [List.nil_append, genMarksList]
    rfl
  | a :: as, bs => by
    simp only [List.cons_append, genMarksList, genMarksList_append M i pos as bs,
      Marks.join_assoc]

theorem genMarks_mkArr (M : String → Nat → Marks) (i : Nat) (pos : Bool) (ps : List Ty) (r : Ty)
    (e : Eff) : genMarks M i pos (mkArr ps r e) =
      (genMarksList M i (!pos) ps).join (genMarks M i pos r) := by
  unfold mkArr
  split
  · rename_i ps' r' e'
    split
    · simp only [genMarks]
    · simp only [genMarks, genMarksList_append, Marks.join_assoc]
  · simp only [genMarks]

theorem Params.distinct {ps : List String} (h : (ps.filter (· != "_")).Nodup) :
    Params.Distinct ps := by
  have hp := List.pairwise_filter.mp h
  have hp := List.pairwise_iff_getElem.mp hp
  intro a b ha hb hab hne
  rcases Nat.lt_trichotomy a b with h1 | h1 | h1
  · exact absurd hab (hp a b ha hb h1 (by simpa using hne) (by simpa [← hab] using hne))
  · exact h1
  · exact absurd hab.symm (hp b a hb ha h1 (by simpa [← hab] using hne) (by simpa using hne))

-- The checker's marks on the elaborated field are the judgment's on the written one: `.gen i`
-- there, the name `ps[i]` here, and `M` against `M'` as functions.
section Link

variable (tab : Table) (ps : List String) (hps : Params.Distinct ps)
  (M : String → Nat → Marks) (M' : String → Nat → Judgment.Marks)
  (hM : ∀ n j, M' n j = (M n j).toPair) (i : Nat) (hi : i < ps.length)

include hps hM hi

set_option linter.unusedSectionVars false in
mutual
theorem genMarks_fieldTy :
    ∀ (t r : Ty) (pos : Bool), fieldTy tab ps t = .ok r →
      (genMarks M i pos r).toPair = t.marks M' ps[i] pos
  | .named v, r, pos, h => by
    obtain ⟨hv, j, hj, rfl⟩ := fieldTy_named_ok h
    have hj' := List.findIdx?_eq_some_iff_getElem.mp hj
    obtain ⟨hjl, hjv, _⟩ := hj'
    have hjv' : ps[j] = v := by simpa using hjv
    simp only [genMarks, Ty.marks]
    by_cases hji : j = i
    · subst hji
      simp [hjv', Marks.toPair]
    · have : ¬ (v = ps[i]) := by
        intro hvi
        apply hji
        refine hps j i hjl hi ?_ ?_
        · rw [hjv', hvi]
        · rw [hjv']; exact hv
      simp [hji, this, Marks.toPair]
  | .int, r, pos, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    simp [genMarks, Ty.marks, Marks.toPair]
  | .bool, r, pos, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    simp [genMarks, Ty.marks, Marks.toPair]
  | .str, r, pos, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    simp [genMarks, Ty.marks, Marks.toPair]
  | .unit, r, pos, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    simp [genMarks, Ty.marks, Marks.toPair]
  | .mv n, r, pos, h => absurd rfl (fieldTy_bad h n).1
  | .skolem n, r, pos, h => absurd rfl (fieldTy_bad h n).2.1
  | .gen n, r, pos, h => absurd rfl (fieldTy_bad h n).2.2
  | .tup ts, r, pos, h => by
    obtain ⟨rs, hrs, rfl⟩ := fieldTy_tup_ok h
    simp only [genMarks, Ty.marks]
    exact genMarks_fieldTys ts rs pos hrs
  | .arr as a e, r, pos, h => by
    obtain ⟨as', a', has, ha, hio, rfl⟩ := fieldTy_arr_ok h
    rw [genMarks_mkArr, Marks.toPair_join]
    simp only [Ty.marks]
    rw [genMarks_fieldTys as as' (!pos) has, genMarks_fieldTy a a' pos ha]
  | .adt n ts, r, pos, h => by
    obtain ⟨ti, rs, hti, hlen, hrs, rfl⟩ := fieldTy_adt_ok h
    simp only [genMarks, Ty.marks]
    exact genMarks_fieldTys_args n 0 ts rs pos hrs

theorem genMarks_fieldTys :
    ∀ (ts rs : List Ty) (pos : Bool), fieldTys tab ps ts = .ok rs →
      (genMarksList M i pos rs).toPair = Ty.marksList M' ps[i] pos ts
  | [], rs, pos, h => by
    simp only [fieldTys_nil, Except.ok.injEq] at h
    subst h
    simp [genMarksList, Ty.marksList, Marks.toPair]
  | t :: ts, rs, pos, h => by
    obtain ⟨r, rs', hr, hrs, rfl⟩ := fieldTys_cons_ok h
    simp only [genMarksList, Ty.marksList, Marks.toPair_join]
    rw [genMarks_fieldTy t r pos hr, genMarks_fieldTys ts rs' pos hrs]

theorem genMarks_fieldTys_args (n : String) :
    ∀ (j : Nat) (ts rs : List Ty) (pos : Bool), fieldTys tab ps ts = .ok rs →
      (genMarksArgs M i pos n j rs).toPair = Ty.marksArgs M' ps[i] pos n j ts
  | j, [], rs, pos, h => by
    simp only [fieldTys_nil, Except.ok.injEq] at h
    subst h
    simp [genMarksArgs, Ty.marksArgs, Marks.toPair]
  | j, t :: ts, rs, pos, h => by
    obtain ⟨r, rs', hr, hrs, rfl⟩ := fieldTys_cons_ok h
    simp only [genMarksArgs, Ty.marksArgs, Marks.toPair_join]
    rw [genMarks_fieldTys_args n (j + 1) ts rs' pos hrs]
    have h1 := genMarks_fieldTy t r pos hr
    have h2 := genMarks_fieldTy t r (!pos) hr
    have e1 : (if (M n j).pos = true then genMarks M i pos r else ({} : Marks)).toPair =
        if (M' n j).1 = true then Ty.marks M' ps[i] pos t else (false, false) := by
      rw [hM n j]
      show _ = if (M n j).pos = true then _ else _
      by_cases hp : (M n j).pos = true
      · simp only [hp, ↓reduceIte]; exact h1
      · simp [hp, Marks.toPair]
    have e2 : (if (M n j).neg = true then genMarks M i (!pos) r else ({} : Marks)).toPair =
        if (M' n j).2 = true then Ty.marks M' ps[i] (!pos) t else (false, false) := by
      rw [hM n j]
      show _ = if (M n j).neg = true then _ else _
      by_cases hp : (M n j).neg = true
      · simp only [hp, ↓reduceIte]; exact h2
      · simp [hp, Marks.toPair]
    rw [e1, e2]
end

end Link

/-! ### The two tables' marks, side by side -/

def MarkTab.conv (mt : MarkTab) : List (String × List Judgment.Marks) :=
  mt.map fun (n, ms) => (n, ms.map Marks.toPair)

theorem MarkTab.conv_lookup (mt : MarkTab) (n : String) :
    mt.conv.lookup n = (mt.lookup n).map (List.map Marks.toPair) :=
  lookup_relabel Marks.toPair n mt

theorem marksAt_conv (mt : MarkTab) (n : String) (i : Nat) :
    Judgment.marksAt mt.conv n i = (mt.get n i).toPair := by
  unfold Judgment.marksAt MarkTab.get
  rw [MarkTab.conv_lookup]
  cases mt.lookup n with
  | none => rfl
  | some l =>
    simp only [Option.map_some, Option.bind_some, List.getElem?_map]
    cases l[i]? <;> rfl

/-- `f` applied `k` times. -/
def iterN {α : Type} (f : α → α) : Nat → α → α
  | 0, x => x
  | k + 1, x => iterN f k (f x)

theorem iterN_add {α : Type} (f : α → α) : ∀ (a b : Nat) (x : α),
    iterN f (a + b) x = iterN f b (iterN f a x)
  | 0, b, x => by simp [iterN]
  | a + 1, b, x => by
    rw [Nat.add_right_comm]
    show iterN f (a + b) (f x) = iterN f b (iterN f a (f x))
    exact iterN_add f a b (f x)

theorem iterN_succ' {α : Type} (f : α → α) (k : Nat) (x : α) :
    iterN f (k + 1) x = f (iterN f k x) := by
  rw [iterN_add]
  rfl

theorem iterN_fixed {α : Type} (f : α → α) (x : α) (h : f x = x) : ∀ k, iterN f k x = x
  | 0 => rfl
  | k + 1 => by simp only [iterN, h]; exact iterN_fixed f x h k

/-- The judgment's pass over the marks: `Program.marksFrom` is its iterate. -/
def Program.markPass (p : Program) (M : List (String × List Judgment.Marks)) :
    List (String × List Judgment.Marks) :=
  p.typeDecls.map fun (n, ps, cs) => (n, ps.zipIdx.map fun (v, i) =>
    (cs.flatMap (·.2)).foldl (fun m t => m.or (t.marks (Judgment.marksAt M) v true))
      (Judgment.marksAt M n i))

theorem Program.marksFrom_eq_iter (p : Program) (M0 : List (String × List Judgment.Marks))
    (k : Nat) : p.marksFrom M0 k = iterN p.markPass k M0 := by
  induction k with
  | zero => rfl
  | succ k ih => rw [iterN_succ']; exact congrArg p.markPass ih

theorem foldl_marks (M : String → Nat → Judgment.Marks) (v : String) (pos : Bool) :
    ∀ (l : List Ty) (a : Judgment.Marks),
      l.foldl (fun m t => m.or (t.marks M v pos)) a = a.or (Ty.marksList M v pos l)
  | [], a => by simp [Ty.marksList, Judgment.Marks.or_false]
  | t :: l, a => by
    simp only [List.foldl_cons, Ty.marksList]
    rw [foldl_marks M v pos l, Judgment.Marks.or_assoc]

theorem marksList_append (M : String → Nat → Judgment.Marks) (v : String) (pos : Bool) :
    ∀ as bs : List Ty, Ty.marksList M v pos (as ++ bs) =
      (Ty.marksList M v pos as).or (Ty.marksList M v pos bs)
  | [], bs => by
    simp only [List.nil_append, Ty.marksList]
    exact (Judgment.Marks.false_or _).symm
  | a :: as, bs => by
    simp only [List.cons_append, Ty.marksList, marksList_append M v pos as bs,
      Judgment.Marks.or_assoc]

theorem Program.declCtors_mk (p : Program) (n : String) (ps : List String)
    (cs : List (String × List Ty)) : p.declCtors (n, ps, cs) = cs.map (p.ctorOf n ps) := rfl

theorem Program.declCtors_ty (p : Program) (d : String × List String × List (String × List Ty)) :
    ∀ c ∈ p.declCtors d, c.ty = d.1 := by
  obtain ⟨n, ps, cs⟩ := d
  intro c hc
  rw [Program.declCtors_mk] at hc
  obtain ⟨x, _, rfl⟩ := List.mem_map.mp hc
  rfl

theorem Program.ctors_filter_nil (p : Program) (m : String) :
    ∀ D : List (String × List String × List (String × List Ty)), m ∉ D.map (·.1) →
      (D.flatMap p.declCtors).filter (·.ty == m) = []
  | [], _ => rfl
  | e :: D, h => by
    simp only [List.map_cons, List.mem_cons, not_or] at h
    rw [List.flatMap_cons, List.filter_append, Program.ctors_filter_nil p m D (by simpa using h.2),
      List.append_nil, List.filter_eq_nil_iff]
    intro c hc
    rw [Program.declCtors_ty p e c hc]
    simpa using Ne.symm h.1

theorem Program.flds_eq (p : Program) :
    ∀ D : List (String × List String × List (String × List Ty)), (D.map (·.1)).Nodup →
      ∀ d ∈ D, ((D.flatMap p.declCtors).filter (·.ty == d.1)).flatMap (·.fields) =
        d.2.2.flatMap (fun c => (p.ctorFields d.2.1 c.2).getD [])
  | [], _, d, hd => nomatch hd
  | e :: D, hnd, d, hd => by
    rw [List.map_cons, List.nodup_cons] at hnd
    rw [List.flatMap_cons, List.filter_append, List.flatMap_append]
    rcases List.mem_cons.mp hd with rfl | hd
    · rw [Program.ctors_filter_nil p _ D hnd.1, List.filter_eq_self.mpr]
      · obtain ⟨n, ps, cs⟩ := d
        simp only [List.flatMap_nil, List.append_nil, Program.declCtors_mk, List.flatMap_map]
        rfl
      · intro c hc
        rw [Program.declCtors_ty p _ c hc]
        exact beq_self_eq_true _
    · have hne : e.1 ≠ d.1 := fun h => hnd.1 (h ▸ List.mem_map_of_mem hd)
      rw [List.filter_eq_nil_iff.mpr, Program.flds_eq p D hnd.2 d hd]
      · simp
      · intro c hc
        rw [Program.declCtors_ty p e c hc]
        simpa using hne

theorem Program.link_ctors (p : Program) (ps : List String)
    (hps : Params.Distinct ps)
    (M : String → Nat → Marks) (M' : String → Nat → Judgment.Marks)
    (hM : ∀ n j, M' n j = (M n j).toPair) (i : Nat) (hi : i < ps.length) :
    ∀ cs : List (String × List Ty),
      (∀ c ∈ cs, ∃ fs', fieldTys p.kinds ps c.2 = .ok fs') →
      (genMarksList M i true (cs.flatMap fun c => (p.ctorFields ps c.2).getD [])).toPair =
        Ty.marksList M' ps[i] true (cs.flatMap (·.2))
  | [], _ => by simp [genMarksList, Ty.marksList, Marks.toPair]
  | c :: cs, h => by
    obtain ⟨fs', hfs'⟩ := h c (List.mem_cons_self ..)
    rw [List.flatMap_cons, List.flatMap_cons, genMarksList_append, marksList_append,
      Marks.toPair_join, Program.link_ctors p ps hps M M' hM i hi cs
        (fun c' hc' => h c' (List.mem_cons_of_mem _ hc')),
      Program.ctorFields_of_fieldTys p ps _ _ hfs', Option.getD_some]
    rw [genMarks_fieldTys p.kinds ps hps M M' hM i hi c.2 fs' true hfs']

theorem Program.step_conv (p : Program) (hnd : (p.typeDecls.map (·.1)).Nodup)
    (hpar : ∀ d ∈ p.typeDecls, (d.2.1.filter (· != "_")).Nodup)
    (hfs : ∀ d ∈ p.typeDecls, ∀ c ∈ d.2.2, ∃ fs', fieldTys p.kinds d.2.1 c.2 = .ok fs')
    (mt : MarkTab) :
    (MarkTab.step p.kinds.types p.table.ctors mt).conv = p.markPass mt.conv := by
  unfold MarkTab.conv MarkTab.step Program.markPass Program.kinds
  simp only [List.map_map]
  apply List.map_congr_left
  intro d hd
  obtain ⟨n, ps, cs⟩ := d
  simp only [Function.comp_apply]
  have hflds := Program.flds_eq p p.typeDecls hnd (n, ps, cs) hd
  dsimp only at hflds
  have hctors : p.table.ctors = p.typeDecls.flatMap p.declCtors := rfl
  have hc : ∀ n j, Judgment.marksAt (List.map (fun x => (x.fst, List.map Marks.toPair x.snd)) mt)
      n j = (mt.get n j).toPair := marksAt_conv mt
  unfold TypeInfo.fieldsOf
  rw [hctors, hflds]
  congr 1
  apply List.ext_getElem (by simp)
  intro i h1 h2
  have hi : i < ps.length := by simpa using h2
  simp only [List.getElem_map, List.getElem_range, List.getElem_zipIdx, hc, foldl_marks,
    Marks.toPair_join, Nat.zero_add]
  have hl := Program.link_ctors p ps (Params.distinct (hpar _ hd)) mt.get
    (Judgment.marksAt (List.map (fun x => (x.fst, List.map Marks.toPair x.snd)) mt)) (hc) i hi cs
    (hfs _ hd)
  rw [hl]

/-! ### A bounded fixed point: stopping early gives the last of the passes -/

/-- `MarkTab.fix`'s shape for any pass `F`: stop at the first pass that changes nothing. -/
def fixG {α : Type} [BEq α] (F : α → α) : Nat → α → α
  | 0, x => x
  | k + 1, x => if F x == x then x else fixG F k (F x)

/-- A pass that climbs a measure bounded by `N` stops within `N - c x` passes: the bounded fixed
point is some iterate that `F` leaves fixed. `P` says where `F` climbs strictly. -/
theorem fixG_reaches {α : Type} [BEq α] [LawfulBEq α] (F : α → α) (P : α → Prop)
    (c : α → Nat) (N : Nat) (hP : ∀ x, P x → P (F x)) (hb : ∀ x, c x ≤ N)
    (hstep : ∀ x, P x → F x ≠ x → c x < c (F x)) :
    ∀ (d : Nat) (x : α), P x → N - c x ≤ d → ∀ f, d ≤ f →
      ∃ t, t ≤ d ∧ F (iterN F t x) = iterN F t x ∧ fixG F (f + 1) x = iterN F t x := by
  intro d
  induction d with
  | zero =>
    intro x hx hd f _
    by_cases hFx : F x = x
    · refine ⟨0, Nat.le_refl _, hFx, ?_⟩
      simp [fixG, hFx, iterN]
    · have := hstep x hx hFx
      have := hb (F x)
      have := hb x
      omega
  | succ d ih =>
    intro x hx hd f hf
    by_cases hFx : F x = x
    · refine ⟨0, Nat.zero_le _, hFx, ?_⟩
      simp [fixG, hFx, iterN]
    · have h1 := hstep x hx hFx
      have h2 := hb (F x)
      obtain ⟨f', rfl⟩ : ∃ f', f = f' + 1 := ⟨f - 1, by omega⟩
      obtain ⟨t, ht, hfix, heq⟩ := ih (F x) (hP x hx) (by omega) f' (by omega)
      refine ⟨t + 1, by omega, hfix, ?_⟩
      have hne : ¬ (F x == x) = true := by simpa using hFx
      show fixG F (f' + 1 + 1) x = iterN F t (F x)
      simp only [fixG, hne]
      exact heq

/-- A pass that only climbs a measure bounded by `N` reaches a fixed point within `N` passes, so
`N + 1` passes with early exit give exactly `N` passes. `P` says where `F` climbs strictly. -/
theorem fixG_eq_iterN {α : Type} [BEq α] [LawfulBEq α] (F : α → α) (P : α → Prop)
    (c : α → Nat) (N : Nat) (hP : ∀ x, P x → P (F x)) (hb : ∀ x, c x ≤ N)
    (hstep : ∀ x, P x → F x ≠ x → c x < c (F x)) :
    ∀ x, P x → fixG F (N + 1) x = iterN F N x := by
  intro x hx
  obtain ⟨t, ht, hfix, heq⟩ := fixG_reaches F P c N hP hb hstep N x hx (Nat.sub_le _ _) N
    (Nat.le_refl _)
  have hN : iterN F N x = iterN F t x := by
    have h := iterN_add F t (N - t) x
    rw [Nat.add_sub_of_le ht] at h
    rw [h, iterN_fixed F _ hfix]
  rw [heq, hN]

/-- `fixG_eq_iterN`'s companion: the result of the bounded fixed point is a fixed point. -/
theorem fixG_fixed {α : Type} [BEq α] [LawfulBEq α] (F : α → α) (P : α → Prop)
    (c : α → Nat) (N : Nat) (hP : ∀ x, P x → P (F x)) (hb : ∀ x, c x ≤ N)
    (hstep : ∀ x, P x → F x ≠ x → c x < c (F x)) :
    ∀ x, P x → F (fixG F (N + 1) x) = fixG F (N + 1) x := by
  intro x hx
  obtain ⟨t, -, hfix, heq⟩ := fixG_reaches F P c N hP hb hstep N x hx (Nat.sub_le _ _) N
    (Nat.le_refl _)
  rw [heq]
  exact hfix

theorem MarkTab.fix_eq (types : List TypeInfo) (ctors : List CtorInfo) :
    ∀ (k : Nat) (mt : MarkTab),
      MarkTab.fix types ctors k mt = fixG (MarkTab.step types ctors) k mt
  | 0, mt => rfl
  | k + 1, mt => by
    simp only [MarkTab.fix, fixG]
    split
    · rfl
    · exact MarkTab.fix_eq types ctors k _

/-! ### The measure: how many marks are set -/

def Marks.cnt (m : Marks) : Nat := m.pos.toNat + m.neg.toNat

theorem Marks.cnt_le_two (m : Marks) : m.cnt ≤ 2 := by
  rcases m with ⟨p, n⟩
  cases p <;> cases n <;> simp [Marks.cnt]

theorem Marks.cnt_le_join (a b : Marks) : a.cnt ≤ (a.join b).cnt := by
  rcases a with ⟨a1, a2⟩; rcases b with ⟨b1, b2⟩
  cases a1 <;> cases a2 <;> cases b1 <;> cases b2 <;> simp [Marks.cnt, Marks.join]

theorem Marks.join_eq_of_cnt {a b : Marks} (h : (a.join b).cnt ≤ a.cnt) : a.join b = a := by
  rcases a with ⟨a1, a2⟩; rcases b with ⟨b1, b2⟩
  revert h
  cases a1 <;> cases a2 <;> cases b1 <;> cases b2 <;> simp [Marks.cnt, Marks.join]

theorem sum_map_le {α : Type} {f g : α → Nat} :
    ∀ {l : List α}, (∀ a ∈ l, f a ≤ g a) →
      (l.map f).sum ≤ (l.map g).sum ∧ ((l.map f).sum = (l.map g).sum → ∀ a ∈ l, f a = g a)
  | [], _ => by simp
  | a :: l, h => by
    have h1 := h a (List.mem_cons_self ..)
    have h2 := sum_map_le (f := f) (g := g) (l := l) (fun b hb => h b (List.mem_cons_of_mem _ hb))
    simp only [List.map_cons, List.sum_cons]
    refine ⟨by omega, fun heq b hb => ?_⟩
    rcases List.mem_cons.mp hb with rfl | hb
    · omega
    · exact h2.2 (by omega) b hb

theorem sum_map_le_two {α : Type} {f : α → Nat} :
    ∀ {l : List α}, (∀ a ∈ l, f a ≤ 2) → (l.map f).sum ≤ 2 * l.length
  | [], _ => by simp
  | a :: l, h => by
    have h1 := h a (List.mem_cons_self ..)
    have h2 := sum_map_le_two (f := f) (l := l) (fun b hb => h b (List.mem_cons_of_mem _ hb))
    simp only [List.map_cons, List.sum_cons, List.length_cons]
    omega

theorem sum_map_two_mul {α : Type} (f : α → Nat) :
    ∀ l : List α, (l.map fun a => 2 * f a).sum = 2 * (l.map f).sum
  | [] => by simp
  | a :: l => by
    simp only [List.map_cons, List.sum_cons, sum_map_two_mul f l]
    omega

/-- The marks set in the table, over the declared types' parameters. -/
def MarkTab.cnt (types : List TypeInfo) (x : MarkTab) : Nat :=
  (types.map fun ti => ((List.range ti.nparams).map fun i => (x.get ti.name i).cnt).sum).sum

theorem MarkTab.cnt_le (types : List TypeInfo) (x : MarkTab) :
    x.cnt types ≤ 2 * (types.map (·.nparams)).sum := by
  unfold MarkTab.cnt
  have h1 := (sum_map_le (l := types)
    (f := fun ti => ((List.range ti.nparams).map fun i => (x.get ti.name i).cnt).sum)
    (g := fun ti => 2 * ti.nparams) (fun ti _ => by
      have := sum_map_le_two (l := List.range ti.nparams)
        (f := fun i => (x.get ti.name i).cnt) (fun i _ => Marks.cnt_le_two _)
      simpa using this)).1
  rw [sum_map_two_mul (·.nparams) types] at h1
  exact h1

/-! ### The table, read back from its entries (it holds each declared type once) -/

theorem find_name_eq : ∀ (types : List TypeInfo), (types.map (·.name)).Nodup →
    ∀ ti ∈ types, types.find? (·.name == ti.name) = some ti
  | [], _, ti, h => nomatch h
  | t :: ts, hnd, ti, h => by
    rw [List.map_cons, List.nodup_cons] at hnd
    rcases List.mem_cons.mp h with rfl | h
    · simp
    · have : t.name ≠ ti.name := fun e => hnd.1 (e ▸ List.mem_map_of_mem h)
      simp [this, find_name_eq ts hnd.2 ti h]

theorem lookup_of_mapPair {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (f : TypeInfo → List Marks) {ti : TypeInfo} (hti : ti ∈ types) :
    (types.map fun ti => (ti.name, f ti)).lookup ti.name = some (f ti) := by
  rw [lookup_map_pair (fun ti : TypeInfo => ti.name) f ti.name types, find_name_eq types hnd ti hti]
  rfl

theorem MarkTab.get_mapPair {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (f : TypeInfo → List Marks) {ti : TypeInfo} (hti : ti ∈ types) (i : Nat)
    (hi : i < (f ti).length) :
    MarkTab.get (types.map fun ti => (ti.name, f ti)) ti.name i = (f ti)[i] := by
  unfold MarkTab.get
  rw [lookup_of_mapPair hnd f hti]
  simp [hi]

/-- `x` is what its own entries for the declared types make: one list per type, as long as its
parameters. Every table `MarkTab.fix` meets is. -/
def MarkTab.Canon (types : List TypeInfo) (x : MarkTab) : Prop :=
  x = types.map fun ti => (ti.name, (List.range ti.nparams).map fun i => x.get ti.name i)

theorem MarkTab.step_eq (types : List TypeInfo) (ctors : List CtorInfo) (x : MarkTab) :
    MarkTab.step types ctors x = types.map fun ti => (ti.name, (List.range ti.nparams).map fun i =>
      (x.get ti.name i).join (genMarksList x.get i true (TypeInfo.fieldsOf ctors ti))) := rfl

theorem MarkTab.get_step {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) (x : MarkTab) {ti : TypeInfo} (hti : ti ∈ types) {i : Nat}
    (hi : i < ti.nparams) :
    (MarkTab.step types ctors x).get ti.name i =
      (x.get ti.name i).join (genMarksList x.get i true (TypeInfo.fieldsOf ctors ti)) := by
  rw [MarkTab.step_eq]
  rw [MarkTab.get_mapPair hnd (fun ti => (List.range ti.nparams).map fun i =>
      (x.get ti.name i).join (genMarksList x.get i true (TypeInfo.fieldsOf ctors ti))) hti i
    (by simpa using hi)]
  simp

theorem MarkTab.canon_step {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) (x : MarkTab) : MarkTab.Canon types (MarkTab.step types ctors x) := by
  unfold MarkTab.Canon
  refine (MarkTab.step_eq types ctors x).trans ?_
  apply List.map_congr_left
  intro ti hti
  congr 1
  apply List.map_congr_left
  intro i hi
  exact (MarkTab.get_step hnd ctors x hti (by simpa using hi)).symm

/-- A pass that changes a canonical table sets a mark. -/
theorem MarkTab.step_climb {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) (x : MarkTab) (hx : MarkTab.Canon types x)
    (hne : MarkTab.step types ctors x ≠ x) :
    x.cnt types < (MarkTab.step types ctors x).cnt types := by
  have hpt : ∀ ti ∈ types, ∀ i ∈ List.range ti.nparams,
      (x.get ti.name i).cnt ≤ ((MarkTab.step types ctors x).get ti.name i).cnt := by
    intro ti hti i hi
    rw [MarkTab.get_step hnd ctors x hti (by simpa using hi)]
    exact Marks.cnt_le_join _ _
  have hin := fun ti (hti : ti ∈ types) => sum_map_le (hpt ti hti)
  have hout := sum_map_le (l := types)
    (f := fun ti => ((List.range ti.nparams).map fun i => (x.get ti.name i).cnt).sum)
    (g := fun ti => ((List.range ti.nparams).map fun i =>
      ((MarkTab.step types ctors x).get ti.name i).cnt).sum) (fun ti hti => (hin ti hti).1)
  unfold MarkTab.cnt
  refine Nat.lt_of_le_of_ne hout.1 fun heq => ?_
  apply hne
  have h1 := hout.2 heq
  refine (MarkTab.step_eq types ctors x).trans ?_
  refine Eq.trans ?_ hx.symm
  apply List.map_congr_left
  intro ti hti
  congr 1
  apply List.map_congr_left
  intro i hi
  have h2 := (hin ti hti).2 (h1 ti hti) i hi
  apply Marks.join_eq_of_cnt
  rw [← MarkTab.get_step hnd ctors x hti (by simpa using hi)]
  omega

/-- `MarkTab.fix` with its fuel is the pass iterated `2 × parameters` times, on a canonical
table. -/
theorem MarkTab.fix_eq_iterN {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) (x : MarkTab) (hx : MarkTab.Canon types x) :
    MarkTab.fix types ctors (2 * (types.map (·.nparams)).sum + 1) x =
      iterN (MarkTab.step types ctors) (2 * (types.map (·.nparams)).sum) x := by
  rw [MarkTab.fix_eq]
  exact fixG_eq_iterN (MarkTab.step types ctors) (MarkTab.Canon types) (MarkTab.cnt types)
    (2 * (types.map (·.nparams)).sum) (fun y _ => MarkTab.canon_step hnd ctors y)
    (fun y => MarkTab.cnt_le types y)
    (fun y hy hne => MarkTab.step_climb hnd ctors y hy hne) x hx

/-- A canonical table's entry for a declared type is its parameters' marks. -/
theorem MarkTab.Canon.lookup {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    {x : MarkTab} (hx : MarkTab.Canon types x) {ti : TypeInfo} (hti : ti ∈ types) :
    x.lookup ti.name = some ((List.range ti.nparams).map fun i => x.get ti.name i) :=
  (congrArg (fun y : MarkTab => y.lookup ti.name) hx).trans
    (lookup_of_mapPair hnd (fun ti => (List.range ti.nparams).map fun i => x.get ti.name i) hti)

/-- Relabelling a canonical table's marks relabels each one `get` reads. -/
theorem MarkTab.get_relabel {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (h : Marks → Marks) {x : MarkTab} (hx : MarkTab.Canon types x) {ti : TypeInfo}
    (hti : ti ∈ types) {i : Nat} (hi : i < ti.nparams) :
    MarkTab.get (x.map fun (n, ms) => (n, ms.map h)) ti.name i = h (x.get ti.name i) := by
  unfold MarkTab.get
  rw [lookup_relabel h ti.name x, hx.lookup hnd hti]
  simp [hi]

theorem MarkTab.canon_relabel {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (h : Marks → Marks) (x : MarkTab) (hx : MarkTab.Canon types x) :
    MarkTab.Canon types (x.map fun (n, ms) => (n, ms.map h)) := by
  have e := congrArg (fun y : MarkTab => y.map fun (n, ms) => (n, ms.map h)) hx
  simp only [List.map_map] at e
  refine e.trans ?_
  apply List.map_congr_left
  intro ti hti
  simp only [Function.comp_apply]
  congr 1
  rw [List.map_map]
  apply List.map_congr_left
  intro i hi
  exact (MarkTab.get_relabel hnd h hx hti (by simpa using hi)).symm

/-- `withVariance`'s start: no parameter marked. -/
def MarkTab.start (types : List TypeInfo) : MarkTab :=
  types.map fun ti => (ti.name, List.replicate ti.nparams ({} : Marks))

/-- `withVariance`'s second phase: every parameter still unmarked is marked both ways. -/
def MarkTab.fill (mt : MarkTab) : MarkTab :=
  mt.map fun (n, ms) => (n, ms.map fun m => if m == {} then ⟨true, true⟩ else m)

theorem MarkTab.canon_fill {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    {x : MarkTab} (hx : MarkTab.Canon types x) : MarkTab.Canon types (MarkTab.fill x) :=
  MarkTab.canon_relabel hnd _ x hx

theorem MarkTab.canon_start {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup) :
    MarkTab.Canon types (MarkTab.start types) := by
  unfold MarkTab.Canon MarkTab.start
  apply List.map_congr_left
  intro ti hti
  congr 1
  apply List.ext_getElem (by simp)
  intro i h1 h2
  have hi : i < ti.nparams := by simpa using h1
  rw [List.getElem_map, List.getElem_range,
    MarkTab.get_mapPair hnd (fun ti => List.replicate ti.nparams ({} : Marks)) hti i
      (by simpa using hi)]

/-! ### The variances -/

/-- The marks `withVariance` ends with. -/
def MarkTab.final (types : List TypeInfo) (ctors : List CtorInfo) : MarkTab :=
  let fuel := 2 * (types.map (·.nparams)).sum + 1
  MarkTab.fix types ctors fuel (MarkTab.fill (MarkTab.fix types ctors fuel (MarkTab.start types)))

theorem withVariance_eq (types : List TypeInfo) (ctors : List CtorInfo) :
    withVariance types ctors = types.map fun ti => { ti with
      vars := (List.range ti.nparams).map fun i =>
        ((MarkTab.final types ctors).get ti.name i).variance } :=
  rfl

theorem MarkTab.canon_iterN {types : List TypeInfo} (hnd : (types.map (·.name)).Nodup)
    (ctors : List CtorInfo) (x : MarkTab) (hx : MarkTab.Canon types x) :
    ∀ k, MarkTab.Canon types (iterN (MarkTab.step types ctors) k x)
  | 0 => hx
  | k + 1 => by
    rw [iterN_succ']
    exact MarkTab.canon_step hnd ctors _

theorem MarkTab.conv_iterN (p : Program) (hnd : (p.typeDecls.map (·.1)).Nodup)
    (hpar : ∀ d ∈ p.typeDecls, (d.2.1.filter (· != "_")).Nodup)
    (hfs : ∀ d ∈ p.typeDecls, ∀ c ∈ d.2.2, ∃ fs', fieldTys p.kinds d.2.1 c.2 = .ok fs')
    (x : MarkTab) : ∀ k, (iterN (MarkTab.step p.kinds.types p.table.ctors) k x).conv =
      iterN p.markPass k x.conv
  | 0 => rfl
  | k + 1 => by
    rw [iterN_succ', iterN_succ', Program.step_conv p hnd hpar hfs,
      MarkTab.conv_iterN p hnd hpar hfs x k]

theorem MarkTab.conv_fill (mt : MarkTab) : mt.fill.conv =
    mt.conv.map fun (n, ms) =>
      (n, ms.map fun m => if m == (false, false) then (true, true) else m) := by
  unfold MarkTab.fill MarkTab.conv
  simp only [List.map_map]
  apply List.map_congr_left
  intro e _
  obtain ⟨n, ms⟩ := e
  simp only [Function.comp_apply, List.map_map]
  congr 1
  apply List.map_congr_left
  intro m _
  rcases m with ⟨a, b⟩
  cases a <;> cases b <;> rfl

theorem MarkTab.conv_start (p : Program) :
    (MarkTab.start p.kinds.types).conv =
      p.typeDecls.map fun (n, ps, _) => (n, ps.map fun _ => (false, false)) := by
  unfold MarkTab.start MarkTab.conv Program.kinds
  simp only [List.map_map]
  apply List.map_congr_left
  intro d _
  obtain ⟨n, ps, cs⟩ := d
  simp only [Function.comp_apply, List.map_replicate, List.map_const']
  rfl

theorem MarkTab.variance_conv (mt : MarkTab) (n : String) (i : Nat) :
    (match (mt.conv.lookup n).bind (·[i]?) with | some m => m.variance | none => Variance.inv) =
      (mt.get n i).variance := by
  rw [MarkTab.conv_lookup]
  unfold MarkTab.get
  cases mt.lookup n with
  | none => rfl
  | some l =>
    simp only [Option.map_some, Option.bind_some, List.getElem?_map]
    cases l[i]? with
    | none => rfl
    | some m => exact Marks.toPair_variance m

/-- The judgment's variance is the checker's: `Program.variance` reads each parameter's marks
from the written fields, `withVariance` from the elaborated ones, and both pass the same marks
the same number of times (`2 × parameters`, which `MarkTab.fix` reaches by stopping early). -/
theorem Program.variance_eq (p : Program) (hnd : (p.typeDecls.map (·.1)).Nodup)
    (hpar : ∀ d ∈ p.typeDecls, (d.2.1.filter (· != "_")).Nodup)
    (hfs : ∀ d ∈ p.typeDecls, ∀ c ∈ d.2.2, ∃ fs', fieldTys p.kinds d.2.1 c.2 = .ok fs')
    (n : String) (i : Nat) :
    p.variance n i = ((MarkTab.final p.kinds.types p.table.ctors).get n i).variance := by
  have hn : (p.kinds.types.map (·.name)).Nodup := by rw [Program.kinds_names]; exact hnd
  have hk : 2 * (p.kinds.types.map (·.nparams)).sum =
      2 * (p.typeDecls.map (·.2.1.length)).sum := by
    simp only [Program.kinds, List.map_map]
    rfl
  have e1 := MarkTab.fix_eq_iterN hn p.table.ctors _ (MarkTab.canon_start hn)
  have c1 := MarkTab.canon_iterN hn p.table.ctors _ (MarkTab.canon_start hn)
    (2 * (p.kinds.types.map (·.nparams)).sum)
  have e2 := MarkTab.fix_eq_iterN hn p.table.ctors _ (MarkTab.canon_fill hn c1)
  have hfinal : MarkTab.final p.kinds.types p.table.ctors =
      iterN (MarkTab.step p.kinds.types p.table.ctors) (2 * (p.kinds.types.map (·.nparams)).sum)
        (MarkTab.fill (iterN (MarkTab.step p.kinds.types p.table.ctors)
          (2 * (p.kinds.types.map (·.nparams)).sum) (MarkTab.start p.kinds.types))) := by
    unfold MarkTab.final
    dsimp only
    rw [e1, e2]
  rw [hfinal, ← MarkTab.variance_conv, MarkTab.conv_iterN p hnd hpar hfs, MarkTab.conv_fill,
    MarkTab.conv_iterN p hnd hpar hfs, MarkTab.conv_start, hk]
  unfold Program.variance
  dsimp only
  simp only [← Program.marksFrom_eq_iter]
  rfl

theorem Program.table_types (p : Program) : p.table.types =
    p.typeDecls.map fun (n, ps, cs) =>
      { name := n, nparams := ps.length, ctors := cs.map (·.1),
        vars := (List.range ps.length).map (p.variance n) } := rfl

/-- **The checker's table is the judgment's** (docs/lean-model-v0.md §9, 2c-2). -/
theorem checkTypes_table (p : Program) (tab : Table) (h : checkTypes p = .ok tab) :
    tab = p.table := by
  obtain ⟨hnd, hpar, hfs, htab, -⟩ := checkTypes_inv h
  have hty : withVariance p.kinds.types p.table.ctors = p.table.types := by
    rw [withVariance_eq, Program.table_types]
    show List.map _ (List.map _ p.typeDecls) = _
    rw [List.map_map]
    apply List.map_congr_left
    intro d _
    obtain ⟨n, ps, cs⟩ := d
    simp only [Function.comp_apply]
    congr 1
    apply List.map_congr_left
    intro i _
    exact (Program.variance_eq p hnd hpar hfs n i).symm
  rw [htab, hty]

/-- What `checkTypes` accepts reads every constructor's fields. -/
theorem checkTypes_fieldsOk {p : Program} {tab : Table} (h : checkTypes p = .ok tab) :
    p.FieldsOk := by
  obtain ⟨_, _, hfs, _⟩ := checkTypes_inv h
  intro n ps cs hd c fs hc
  obtain ⟨fs', hfs'⟩ := hfs (n, ps, cs) hd (c, fs) hc
  rw [Program.ctorFields_of_fieldTys p ps fs fs' hfs']
  rfl

end SproutCore
