import SproutCore.FlowSound
import SproutCore.TableBridge
import SproutCore.Covers

/-!
# The table's invariants and their preservation (docs/lean-model-v0.md §9, 2c-3)

What `infer_sound`'s constructor and `match` cases (2c-4) need from the checker's state and table,
proved without widening `Expr.Src`, `Expr.Surf`, `Ty.surf` or `Decl.Surf`.

* `Table.WF tab`: the table `checkTypes` builds is well formed. Every field of every constructor
  is a `Ty.Field`, a type with `gen`s below the type's parameter count and nothing else open:
  no metavariable, no `.named`, no mergeable arrow (`Ty.Canon`), no skolem. A constructor's type is
  declared with its parameter count and lists the constructor; a declared type's constructors
  resolve to constructors of it. `checkTypes_wf` and `Table.WF.covariant` (`checkProgram` reads
  the covariant table when `Rules.variance` is off).
* `Ty.Field.inst`, `instantiate_field_leaf`: a field instantiated at fresh metavariables is in
  range, named-free, canonical and skolem-free. Canon does not survive substituting an arbitrary
  arrow, but the checker instantiates at fresh variables only.
* `infer_ctor_wf`: the constructor case of `infer`, complete (it does not recurse).
* `checkPat_wf`, `checkPats_wf`: the types a pattern binds are in range and named-free, and the
  binder names are `Pat.vars p`, in order. `bindPat_wf`, `bindPat_nf` keep the environment.
* `inferArms_wf`, `matchE_wf`: the `match` case and its fold over the branches, taking the
  induction hypothesis of `infer` for the scrutinee and for each branch body as a premise
  (`InferWfAt`), since the bodies are not `Src`. 2c-4 discharges it from the widened induction.
* `elabTy_nf`: `elabTy` returns a named-free type, on `.adt` too.

`Ty.skOf` and `Ty.SkLt` live here, not in `Ground.lean` where they were first needed: this file
sits below `InferSound.lean`, so 2c-4's new cases of `infer_sound` may use it.
-/

namespace SproutCore

open Judgment

set_option linter.unusedVariables false

/-! ### Skolems of a type -/

mutual
def Ty.skOf : Ty → List Nat
  | .skolem k => [k]
  | .tup ts => Ty.skOfList ts
  | .arr ps r _ => Ty.skOfList ps ++ Ty.skOf r
  | .adt _ ts => Ty.skOfList ts
  | _ => []

def Ty.skOfList : List Ty → List Nat
  | [] => []
  | t :: ts => Ty.skOf t ++ Ty.skOfList ts
end

theorem mem_skOfList {k : Nat} {ts : List Ty} : k ∈ Ty.skOfList ts ↔ ∃ t ∈ ts, k ∈ Ty.skOf t := by
  induction ts with
  | nil => simp [Ty.skOfList]
  | cons t ts ih => simp [Ty.skOfList, ih]

/-- Every skolem of `t` is below `B`. -/
def Ty.SkLt (B : Nat) (t : Ty) : Prop := ∀ k ∈ t.skOf, k < B

theorem Ty.exists_skLt_list (l : List Nat) : ∃ B, ∀ k ∈ l, k < B := by
  induction l with
  | nil => exact ⟨0, by simp⟩
  | cons a l ih =>
    obtain ⟨B, hB⟩ := ih
    refine ⟨max (a + 1) B, fun k hk => ?_⟩
    rcases List.mem_cons.mp hk with rfl | hk
    · exact Nat.lt_of_lt_of_le (Nat.lt_succ_self _) (Nat.le_max_left _ _)
    · exact Nat.lt_of_lt_of_le (hB k hk) (Nat.le_max_right _ _)

theorem Ty.exists_skLt (t : Ty) : ∃ B, t.SkLt B := Ty.exists_skLt_list t.skOf

theorem Ty.SkLt.mono {B B' : Nat} {t : Ty} (h : t.SkLt B) (hB : B ≤ B') : t.SkLt B' :=
  fun k hk => Nat.lt_of_lt_of_le (h k hk) hB

@[simp] theorem Ty.SkLt_skolem {B k : Nat} : (Ty.skolem k).SkLt B ↔ k < B := by
  simp [Ty.SkLt, Ty.skOf]

theorem Ty.SkLt_tup {B : Nat} {ts : List Ty} :
    (Ty.tup ts).SkLt B ↔ ∀ t ∈ ts, t.SkLt B := by
  simp only [Ty.SkLt, Ty.skOf, mem_skOfList]
  constructor
  · intro h t ht k hk; exact h k ⟨t, ht, hk⟩
  · rintro h k ⟨t, ht, hk⟩; exact h t ht k hk

theorem Ty.SkLt_adt {B : Nat} {n : String} {ts : List Ty} :
    (Ty.adt n ts).SkLt B ↔ ∀ t ∈ ts, t.SkLt B := by
  simp only [Ty.SkLt, Ty.skOf, mem_skOfList]
  constructor
  · intro h t ht k hk; exact h k ⟨t, ht, hk⟩
  · rintro h k ⟨t, ht, hk⟩; exact h t ht k hk

theorem Ty.SkLt_arr {B : Nat} {ps : List Ty} {r : Ty} {e : Eff} :
    (Ty.arr ps r e).SkLt B ↔ (∀ t ∈ ps, t.SkLt B) ∧ r.SkLt B := by
  simp only [Ty.SkLt, Ty.skOf, mem_skOfList, List.mem_append]
  constructor
  · intro h
    exact ⟨fun t ht k hk => h k (Or.inl ⟨t, ht, hk⟩), fun k hk => h k (Or.inr hk)⟩
  · rintro ⟨h1, h2⟩ k (⟨t, ht, hk⟩ | hk)
    · exact h1 t ht k hk
    · exact h2 k hk

/-! ### What a table holds -/

/-- A type the table holds, with `g` parameters: every `gen` below `g`, no metavariable, no
`.named`, no mergeable arrow, no skolem. -/
structure Ty.Field (g : Nat) (t : Ty) : Prop where
  wf : Ty.WF 0 g t
  nf : t.NF
  canon : t.Canon
  sk : t.SkLt 0

theorem Ty.Field.gen {g i : Nat} (h : i < g) : Ty.Field g (.gen i) :=
  ⟨Ty.WF_gen.mpr h, rfl, by simp [Ty.Canon], by simp [Ty.SkLt, Ty.skOf]⟩

theorem Ty.Field.int {g : Nat} : Ty.Field g .int :=
  ⟨Ty.WF_int, rfl, by simp [Ty.Canon], by simp [Ty.SkLt, Ty.skOf]⟩

theorem Ty.Field.bool {g : Nat} : Ty.Field g .bool :=
  ⟨Ty.WF_bool, rfl, by simp [Ty.Canon], by simp [Ty.SkLt, Ty.skOf]⟩

theorem Ty.Field.str {g : Nat} : Ty.Field g .str :=
  ⟨Ty.WF_str, rfl, by simp [Ty.Canon], by simp [Ty.SkLt, Ty.skOf]⟩

theorem Ty.Field.unit {g : Nat} : Ty.Field g .unit :=
  ⟨Ty.WF_unit, rfl, by simp [Ty.Canon], by simp [Ty.SkLt, Ty.skOf]⟩

theorem Ty.Field.tup {g : Nat} {ts : List Ty} (h : ∀ t ∈ ts, Ty.Field g t) :
    Ty.Field g (.tup ts) :=
  ⟨Ty.WF_tup.mpr fun t ht => (h t ht).wf, Ty.NF_tup.mpr fun t ht => (h t ht).nf,
    by simp only [Ty.Canon]; exact Ty.CanonList.of_mem fun t ht => (h t ht).canon,
    Ty.SkLt_tup.mpr fun t ht => (h t ht).sk⟩

theorem Ty.Field.adt {g : Nat} (n : String) {ts : List Ty} (h : ∀ t ∈ ts, Ty.Field g t) :
    Ty.Field g (.adt n ts) :=
  ⟨Ty.WF_adt.mpr fun t ht => (h t ht).wf, Ty.NF_adt.mpr fun t ht => (h t ht).nf,
    by simp only [Ty.Canon]; exact Ty.CanonList.of_mem fun t ht => (h t ht).canon,
    Ty.SkLt_adt.mpr fun t ht => (h t ht).sk⟩

theorem Ty.SkLt_mkArr {B : Nat} {ps : List Ty} {r : Ty} {e : Eff} (hp : ∀ p ∈ ps, p.SkLt B)
    (hr : r.SkLt B) : (mkArr ps r e).SkLt B := by
  unfold mkArr
  split
  · rename_i ps' r' e'
    obtain ⟨hps', hr'⟩ := Ty.SkLt_arr.mp hr
    split
    · exact Ty.SkLt_arr.mpr ⟨hp, hr⟩
    · refine Ty.SkLt_arr.mpr ⟨fun t ht => ?_, hr'⟩
      rcases List.mem_append.mp ht with ht | ht
      · exact hp t ht
      · exact hps' t ht
  · exact Ty.SkLt_arr.mpr ⟨hp, hr⟩

theorem Ty.Field.arr {g : Nat} {ps : List Ty} {r : Ty} {e : Eff} (hp : ∀ p ∈ ps, Ty.Field g p)
    (hr : Ty.Field g r) : Ty.Field g (mkArr ps r e) :=
  ⟨Ty.WF_mkArr.mpr (Ty.WF_arr.mpr ⟨fun t ht => (hp t ht).wf, hr.wf⟩),
    Ty.NF_mkArr.mpr ⟨fun t ht => (hp t ht).nf, hr.nf⟩,
    mkArr_canon (Ty.CanonList.of_mem fun t ht => (hp t ht).canon) hr.canon,
    Ty.SkLt_mkArr (fun t ht => (hp t ht).sk) hr.sk⟩

mutual
/-- A field type the checker reads is a `Ty.Field` at the declaration's parameter count. -/
theorem fieldTy_field (tab : Table) (ps : List String) :
    ∀ (t r : Ty), fieldTy tab ps t = .ok r → Ty.Field ps.length r
  | .named v, r, h => by
    obtain ⟨_, i, hi, rfl⟩ := fieldTy_named_ok h
    exact Ty.Field.gen (List.findIdx?_eq_some_iff_getElem.mp hi).1
  | .int, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    exact Ty.Field.int
  | .bool, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    exact Ty.Field.bool
  | .str, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    exact Ty.Field.str
  | .unit, r, h => by
    have := fieldTy_prim_ok h (by simp)
    subst this
    exact Ty.Field.unit
  | .mv n, r, h => absurd rfl (fieldTy_bad h n).1
  | .skolem n, r, h => absurd rfl (fieldTy_bad h n).2.1
  | .gen n, r, h => absurd rfl (fieldTy_bad h n).2.2
  | .tup ts, r, h => by
    obtain ⟨rs, hrs, rfl⟩ := fieldTy_tup_ok h
    exact Ty.Field.tup (fieldTys_field tab ps ts rs hrs)
  | .arr as a e, r, h => by
    obtain ⟨as', a', has, ha, hio, rfl⟩ := fieldTy_arr_ok h
    exact Ty.Field.arr (fieldTys_field tab ps as as' has) (fieldTy_field tab ps a a' ha)
  | .adt n ts, r, h => by
    obtain ⟨ti, rs, hti, hlen, hrs, rfl⟩ := fieldTy_adt_ok h
    exact Ty.Field.adt n (fieldTys_field tab ps ts rs hrs)

theorem fieldTys_field (tab : Table) (ps : List String) :
    ∀ (ts rs : List Ty), fieldTys tab ps ts = .ok rs → ∀ r ∈ rs, Ty.Field ps.length r
  | [], rs, h => by
    simp only [fieldTys_nil, Except.ok.injEq] at h
    subst h
    simp
  | t :: ts, rs, h => by
    obtain ⟨r, rs', hr, hrs, rfl⟩ := fieldTys_cons_ok h
    intro u hu
    rcases List.mem_cons.mp hu with rfl | hu
    · exact fieldTy_field tab ps t _ hr
    · exact fieldTys_field tab ps ts rs' hrs u hu
end

/-! ### `Table.WF` -/

/-- A well-formed table (`checkTypes_wf`): every declared type has a constructor; every field is
a `Ty.Field` at its constructor's parameter count; a constructor's type is declared, with the
same parameter count, and lists the constructor; each constructor a declared type lists resolves
to a constructor of that type, with that parameter count. -/
structure Table.WF (tab : Table) : Prop where
  ctorsNe : tab.CtorsNe
  fields : ∀ ci ∈ tab.ctors, ∀ f ∈ ci.fields, Ty.Field ci.nparams f
  ctorTy : ∀ ci ∈ tab.ctors, ∃ ti, tab.type? ci.ty = some ti ∧ ti.nparams = ci.nparams ∧
    ci.name ∈ ti.ctors
  tyCtors : ∀ n ti, tab.type? n = some ti → ∀ c ∈ ti.ctors,
    ∃ ci, tab.ctor? c = some ci ∧ ci.ty = n ∧ ci.nparams = ti.nparams

/-- `find?` on a list whose keys are distinct finds the element a key names. -/
theorem find?_key_nodup {α : Type} (f : α → String) :
    ∀ (l : List α), (l.map f).Nodup → ∀ a ∈ l, l.find? (fun x => f x == f a) = some a
  | [], _, a, h => by simp at h
  | b :: l, hnd, a, h => by
    rw [List.map_cons, List.nodup_cons] at hnd
    rcases List.mem_cons.mp h with rfl | ha
    · simp
    · have hne : f b ≠ f a := fun e => hnd.1 (List.mem_map.mpr ⟨a, ha, e.symm⟩)
      simp [hne, find?_key_nodup f l hnd.2 a ha]

theorem Table.ctor?_of_mem {tab : Table} (hnd : (tab.ctors.map (·.name)).Nodup) {ci : CtorInfo}
    (h : ci ∈ tab.ctors) : tab.ctor? ci.name = some ci :=
  find?_key_nodup (fun x : CtorInfo => x.name) tab.ctors hnd ci h

theorem Table.type?_of_mem {tab : Table} (hnd : (tab.types.map (·.name)).Nodup) {ti : TypeInfo}
    (h : ti ∈ tab.types) : tab.type? ti.name = some ti :=
  find?_key_nodup (fun x : TypeInfo => x.name) tab.types hnd ti h

theorem Table.type?_name {tab : Table} {n : String} {ti : TypeInfo} (h : tab.type? n = some ti) :
    ti.name = n := by
  have := List.find?_some h
  simpa using this

theorem Table.ctor?_name {tab : Table} {n : String} {ci : CtorInfo} (h : tab.ctor? n = some ci) :
    ci.name = n := by
  have := List.find?_some h
  simpa using this

/-- A table whose type names and constructor names are distinct, read from the declarations. -/
theorem Program.table_wf (p : Program) (hne : p.table.CtorsNe)
    (hnd : (p.typeDecls.map (·.1)).Nodup)
    (hcn : (p.typeDecls.flatMap fun d => d.2.2.map (·.1)).Nodup)
    (hfs : ∀ d ∈ p.typeDecls, ∀ c ∈ d.2.2, ∃ fs', fieldTys p.kinds d.2.1 c.2 = .ok fs') :
    p.table.WF := by
  have hT : (p.table.types.map (·.name)).Nodup := by
    rw [Program.table_types, List.map_map]
    exact hnd
  have hC : (p.table.ctors.map (·.name)).Nodup := by
    simpa [Program.table_ctors, List.map_flatMap, Program.declCtors, Program.ctorOf,
      Function.comp_def, List.map_map] using hcn
  have hctor : ∀ ci ∈ p.table.ctors, ∃ d ∈ p.typeDecls, ∃ c ∈ d.2.2,
      ci = ⟨c.1, d.1, d.2.1.length, (p.ctorFields d.2.1 c.2).getD []⟩ := by
    intro ci hci
    rw [Program.table_ctors, List.mem_flatMap] at hci
    obtain ⟨d, hd, hci⟩ := hci
    obtain ⟨n, ps, cs⟩ := d
    obtain ⟨c, hc, rfl⟩ := List.mem_map.mp hci
    exact ⟨(n, ps, cs), hd, c, hc, rfl⟩
  have hdecl : ∀ ti ∈ p.table.types, ∃ d ∈ p.typeDecls, ti.name = d.1 ∧ ti.nparams = d.2.1.length ∧
      ti.ctors = d.2.2.map (·.1) := by
    intro ti hti
    rw [Program.table_types] at hti
    obtain ⟨d, hd, rfl⟩ := List.mem_map.mp hti
    obtain ⟨n, ps, cs⟩ := d
    exact ⟨(n, ps, cs), hd, rfl, rfl, rfl⟩
  refine ⟨hne, ?_, ?_, ?_⟩
  · intro ci hci f hf
    obtain ⟨d, hd, c, hc, rfl⟩ := hctor ci hci
    obtain ⟨fs', hfs'⟩ := hfs d hd c hc
    have hcf := Program.ctorFields_of_fieldTys p d.2.1 _ _ hfs'
    simp only [hcf, Option.getD_some] at hf
    exact fieldTys_field p.kinds d.2.1 c.2 fs' hfs' f hf
  · intro ci hci
    obtain ⟨d, hd, c, hc, rfl⟩ := hctor ci hci
    have hmem : (⟨d.1, d.2.1.length, d.2.2.map (·.1),
        (List.range d.2.1.length).map (p.variance d.1)⟩ : TypeInfo) ∈ p.table.types := by
      rw [Program.table_types]
      exact List.mem_map.mpr ⟨d, hd, rfl⟩
    refine ⟨_, Table.type?_of_mem hT hmem, rfl, ?_⟩
    exact List.mem_map.mpr ⟨c, hc, rfl⟩
  · intro n ti hti c hc
    have hmem := List.mem_of_find?_eq_some hti
    obtain ⟨d, hd, hname, hnp, hcs⟩ := hdecl ti hmem
    have hn := Table.type?_name hti
    rw [hcs] at hc
    obtain ⟨e, he, rfl⟩ := List.mem_map.mp hc
    have hci : (⟨e.1, d.1, d.2.1.length, (p.ctorFields d.2.1 e.2).getD []⟩ : CtorInfo) ∈
        p.table.ctors := by
      rw [Program.table_ctors, List.mem_flatMap]
      obtain ⟨n', ps', cs'⟩ := d
      exact ⟨(n', ps', cs'), hd, List.mem_map.mpr ⟨e, he, rfl⟩⟩
    exact ⟨_, Table.ctor?_of_mem hC hci, by rw [← hn, hname], hnp.symm⟩

/-- Distinct constructor names: `checkTypes` rejects a constructor defined twice. -/
theorem checkTypes_cnames_nodup {p : Program} {tab : Table} (h : checkTypes p = .ok tab) :
    (p.typeDecls.flatMap fun d => d.2.2.map (·.1)).Nodup := by
  unfold checkTypes at h
  simp only [bind, Except.bind] at h
  split at h
  · cases h
  rename_i u1 he1
  split at h
  · cases h
  rename_i u2 he2
  have k2 := forIn_inv _ (fun pre (_ : PUnit) => ∀ x ∈ pre,
    (((p.typeDecls.flatMap fun d => d.2.2.map (·.1))).zipIdx.any
      fun y => y.1 == x.1 && y.2 != x.2) = false) ?_ _ []
    PUnit.unit u2 (by simp) he2
  · exact nodup_of_zipIdx_any (fun x hx => k2 x (by rw [List.nil_append]; exact hx))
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

/-- **The checker's table is well formed.** -/
theorem checkTypes_wf {p : Program} {tab : Table} (h : checkTypes p = .ok tab) : tab.WF := by
  obtain ⟨hnd, hpar, hfs, htab⟩ := checkTypes_inv h
  have ht := checkTypes_table p tab h
  rw [ht]
  refine Program.table_wf p ?_ hnd (checkTypes_cnames_nodup h) hfs
  rw [← ht]
  exact checkTypes_ctorsNe h

theorem Table.covariant_type? (tab : Table) (n : String) :
    tab.covariant.type? n = (tab.type? n).map fun ti =>
      { ti with vars := List.replicate ti.nparams .co } := by
  simp [Table.type?, Table.covariant, List.find?_map, Function.comp_def]

/-- The covariant table `checkProgram` reads when `Rules.variance` is off. -/
theorem Table.WF.covariant {tab : Table} (h : tab.WF) : tab.covariant.WF := by
  refine ⟨covariant_ctorsNe h.ctorsNe, h.fields, ?_, ?_⟩
  · intro ci hci
    obtain ⟨ti, hti, hnp, hmem⟩ := h.ctorTy ci hci
    refine ⟨{ ti with vars := List.replicate ti.nparams .co }, ?_, hnp, hmem⟩
    rw [Table.covariant_type?, hti]
    rfl
  · intro n ti hti c hc
    rw [Table.covariant_type?] at hti
    obtain ⟨ti', hti', rfl⟩ := Option.map_eq_some_iff.mp hti
    exact h.tyCtors n ti' hti' c hc


/-! ### Fields instantiated at fresh variables -/

theorem mergeable_instTy {ms : Array Ty} {n : Nat} (hm : ms.size = n)
    (hmv : ∀ u ∈ ms, ∃ j, u = .mv j) (ps : List Ty) (r : Ty) (e : Eff)
    (hr : ∀ i ∈ gensOf r, i < n) :
    Ty.mergeable (instTyList ms ps) (instTy ms r) e = Ty.mergeable ps r e := by
  have hemp : (instTyList ms ps).isEmpty = ps.isEmpty := by cases ps <;> simp [instTyList]
  unfold Ty.mergeable
  rw [hemp]
  cases r with
  | gen i =>
    have hi : i < ms.size := hm ▸ hr i (by simp [gensOf])
    rw [instTy_gen_eq ms i hi]
    obtain ⟨j, hj⟩ := hmv _ (Array.getElem_mem hi)
    simp [hj]
  | arr qs r' e' =>
    cases qs <;> simp [instTy, instTyList]
  | _ => simp [instTy]

mutual
/-- Instantiating a table type at metavariables keeps its arrows canonical and adds no skolem. -/
theorem instTy_canon_sk {ms : Array Ty} {n : Nat} (hm : ms.size = n)
    (hmv : ∀ u ∈ ms, ∃ j, u = .mv j) :
    ∀ t : Ty, Ty.WF 0 n t → t.Canon → t.SkLt 0 → (instTy ms t).Canon ∧ (instTy ms t).SkLt 0
  | .gen i, hw, _, _ => by
    have hi : i < ms.size := hm ▸ Ty.WF_gen.mp hw
    rw [instTy_gen_eq ms i hi]
    obtain ⟨j, hj⟩ := hmv _ (Array.getElem_mem hi)
    rw [hj]
    exact ⟨by simp [Ty.Canon], by simp [Ty.SkLt, Ty.skOf]⟩
  | .mv j, hw, _, _ => absurd (Ty.WF_mv.mp hw) (Nat.not_lt_zero _)
  | .skolem k, _, _, hk => absurd (Ty.SkLt_skolem.mp hk) (Nat.not_lt_zero _)
  | .named _, _, _, _ => by simp [instTy, Ty.Canon, Ty.SkLt, Ty.skOf]
  | .int, _, _, _ => by simp [instTy, Ty.Canon, Ty.SkLt, Ty.skOf]
  | .bool, _, _, _ => by simp [instTy, Ty.Canon, Ty.SkLt, Ty.skOf]
  | .str, _, _, _ => by simp [instTy, Ty.Canon, Ty.SkLt, Ty.skOf]
  | .unit, _, _, _ => by simp [instTy, Ty.Canon, Ty.SkLt, Ty.skOf]
  | .tup ts, hw, hc, hk => by
    have := instTyList_canon_sk hm hmv ts (Ty.WF_tup.mp hw) (by simpa only [Ty.Canon] using hc)
      (Ty.SkLt_tup.mp hk)
    simp only [instTy, Ty.Canon]
    exact ⟨this.1, Ty.SkLt_tup.mpr this.2⟩
  | .adt a ts, hw, hc, hk => by
    have := instTyList_canon_sk hm hmv ts (Ty.WF_adt.mp hw) (by simpa only [Ty.Canon] using hc)
      (Ty.SkLt_adt.mp hk)
    simp only [instTy, Ty.Canon]
    exact ⟨this.1, Ty.SkLt_adt.mpr this.2⟩
  | .arr ps r e, hw, hc, hk => by
    simp only [Ty.Canon] at hc
    obtain ⟨hcps, hcr, hmg⟩ := hc
    have h1 := instTyList_canon_sk hm hmv ps (Ty.WF_arr.mp hw).1 hcps (Ty.SkLt_arr.mp hk).1
    have h2 := instTy_canon_sk hm hmv r (Ty.WF_arr.mp hw).2 hcr (Ty.SkLt_arr.mp hk).2
    have hr : ∀ i ∈ gensOf r, i < n := (Ty.WF_arr.mp hw).2.2
    simp only [instTy, Ty.Canon]
    exact ⟨⟨h1.1, h2.1, by rw [mergeable_instTy hm hmv ps r e hr]; exact hmg⟩,
      Ty.SkLt_arr.mpr ⟨h1.2, h2.2⟩⟩

theorem instTyList_canon_sk {ms : Array Ty} {n : Nat} (hm : ms.size = n)
    (hmv : ∀ u ∈ ms, ∃ j, u = .mv j) :
    ∀ ts : List Ty, (∀ t ∈ ts, Ty.WF 0 n t) → Ty.CanonList ts → (∀ t ∈ ts, t.SkLt 0) →
      Ty.CanonList (instTyList ms ts) ∧ ∀ u ∈ instTyList ms ts, u.SkLt 0
  | [], _, _, _ => by simp [instTyList, Ty.CanonList]
  | t :: ts, hw, hc, hk => by
    have h1 := instTy_canon_sk hm hmv t (hw t (List.mem_cons_self ..)) hc.1
      (hk t (List.mem_cons_self ..))
    have h2 := instTyList_canon_sk hm hmv ts (fun u hu => hw u (List.mem_cons_of_mem _ hu)) hc.2
      (fun u hu => hk u (List.mem_cons_of_mem _ hu))
    simp only [instTyList, Ty.CanonList, List.mem_cons]
    refine ⟨⟨h1.1, h2.1⟩, ?_⟩
    rintro u (rfl | hu)
    · exact h1.2
    · exact h2.2 u hu
end

/-- A table type at `ms`, fresh variables below `sz`: in range, named-free, canonical, and with no
skolem. -/
theorem Ty.Field.inst {n sz : Nat} {t : Ty} {ms : Array Ty} (hf : Ty.Field n t)
    (hm : ms.size = n) (hms : ∀ u ∈ ms, ∃ j, u = .mv j ∧ j < sz) :
    Ty.WF sz 0 (instTy ms t) ∧ (instTy ms t).NF ∧ (instTy ms t).Canon ∧
      (instTy ms t).SkLt 0 := by
  have hmv : ∀ u ∈ ms, ∃ j, u = .mv j := fun u hu => by
    obtain ⟨j, hj, _⟩ := hms u hu
    exact ⟨j, hj⟩
  have hwf : ∀ u ∈ ms, Ty.WF sz 0 u := fun u hu => by
    obtain ⟨j, rfl, hj⟩ := hms u hu
    exact Ty.WF_mv.mpr hj
  have hnf : ∀ u ∈ ms, Ty.NF u := fun u hu => by
    obtain ⟨j, rfl⟩ := hmv u hu
    exact Ty.NF_mv
  obtain ⟨hc, hk⟩ := instTy_canon_sk hm hmv t hf.wf hf.canon hf.sk
  exact ⟨instTy_wf hm hwf t (hf.wf.mono (Nat.zero_le _) (Nat.le_refl _)),
    instTy_nf hnf t hf.nf (hm ▸ hf.wf.2), hc, hk⟩

/-- `instantiate` on a table type: the result is in range, named-free, canonical and skolem-free,
and the state only grew. -/
theorem instantiate_field_leaf {Q : Ty → CState → Prop} {s : CState} {n : Nat} {t : Ty}
    (hs : s.WF) (ht : Ty.Field n t)
    (h : ∀ r s', Ext s s' → s'.WF → Ty.WF s'.sz 0 r → r.NF → r.Canon → r.SkLt 0 →
      (∃ ms : Array Ty, ms.size = n ∧ (∀ u ∈ ms, ∃ j, u = .mv j) ∧ r = instTy ms t) →
      Q r s') : Wp (instantiate n t) Q s := by
  refine instantiate_leaf hs (ht.wf.mono (Nat.zero_le _) (Nat.le_refl _)) ht.nf ?_
  intro r s' e hs' hw hn hex
  obtain ⟨ms, hsz, hmv, rfl⟩ := hex
  obtain ⟨hc, hk⟩ := instTy_canon_sk hsz hmv t ht.wf ht.canon ht.sk
  exact h _ s' e hs' hw hn hc hk ⟨ms, hsz, hmv, rfl⟩

/-! ### Constructors -/

theorem CtorInfo.result_field (ci : CtorInfo) : Ty.Field ci.nparams ci.result := by
  unfold CtorInfo.result
  refine Ty.Field.adt _ fun t ht => ?_
  obtain ⟨i, hi, rfl⟩ := List.mem_map.mp ht
  exact Ty.Field.gen (List.mem_range.mp hi)

theorem CtorInfo.scheme_field (ci : CtorInfo) (h : ∀ f ∈ ci.fields, Ty.Field ci.nparams f) :
    Ty.Field ci.nparams ci.scheme := by
  unfold CtorInfo.scheme
  split
  · exact ci.result_field
  · have hr := ci.result_field
    refine ⟨Ty.WF_arr.mpr ⟨fun t ht => (h t ht).wf, hr.wf⟩,
      Ty.NF_arr.mpr ⟨fun t ht => (h t ht).nf, hr.nf⟩, ?_,
      Ty.SkLt_arr.mpr ⟨fun t ht => (h t ht).sk, hr.sk⟩⟩
    simp only [Ty.Canon]
    refine ⟨Ty.CanonList.of_mem fun t ht => (h t ht).canon, hr.canon, ?_⟩
    simp [CtorInfo.result, Ty.mergeable]

/-- The scheme of a constructor the table names is a table type at its parameter count. -/
theorem Table.WF.ctor_scheme {tab : Table} (h : tab.WF) {c : String} {ci : CtorInfo}
    (hc : tab.ctor? c = some ci) : Ty.Field ci.nparams ci.scheme :=
  ci.scheme_field (h.fields ci (List.mem_of_find?_eq_some hc))

/-- The constructor case of `infer`: a constructor the table names has the scheme instantiated at
fresh variables, so the type is in range, named-free, canonical and skolem-free. Complete: the
case does not recurse. -/
theorem infer_ctor_wf {rules : Rules} (env : Env) (c : String) {Q : Ty × Eff → CState → Prop}
    {s : CState} (hs : s.WF) (htab : rules.tab.WF)
    (h : ∀ t s', Ext s s' → s'.WF → Ty.WF s'.sz 0 t → t.NF → t.Canon → t.SkLt 0 →
      (∃ ci : CtorInfo, ∃ ms : Array Ty, rules.tab.ctor? c = some ci ∧ ms.size = ci.nparams ∧
        (∀ u ∈ ms, ∃ j, u = .mv j) ∧ t = instTy ms ci.scheme) → Q (t, .pure) s') :
    Wp (infer rules env (.ctor c)) Q s := by
  unfold infer
  split
  · rename_i ci hci
    refine Wp.bind (instantiate_field_leaf hs (htab.ctor_scheme hci) ?_)
    intro r s' e hs' hw hn hc hk ⟨ms, hsz, hmv, hr⟩
    exact Wp.pure' (h r s' e hs' hw hn hc hk ⟨ci, ms, hci, hsz, hmv, hr⟩)
  · exact Wp.reject' _ _


/-! ### Patterns -/

theorem foldl_mono_nf : ∀ (bs : List (String × Ty)) (env : Env), Env.NF env →
    (∀ b ∈ bs, b.2.NF) →
    Env.NF (bs.foldl (fun env (x, t) => (x, Bind.mono t) :: env) env)
  | [], env, he, _ => he
  | (x, t) :: bs, env, he, hb => by
    simp only [List.foldl_cons]
    exact foldl_mono_nf bs _ (he.cons (x := x) (b := .mono t) (hb (x, t) (List.mem_cons_self ..)))
      (fun p hp => hb p (List.mem_cons_of_mem _ hp))

/-- `bindPat` keeps an environment in range. -/
theorem bindPat_wf {sz : Nat} {env : Env} {bs : List (String × Ty)} (he : Env.WF sz env)
    (hb : ∀ b ∈ bs, Ty.WF sz 0 b.2) : Env.WF sz (bindPat env bs) :=
  foldl_wf bs env he hb

/-- `bindPat` keeps an environment named-free. -/
theorem bindPat_nf {env : Env} {bs : List (String × Ty)} (he : Env.NF env)
    (hb : ∀ b ∈ bs, b.2.NF) : Env.NF (bindPat env bs) :=
  foldl_mono_nf bs env he hb

mutual
/-- A pattern checked against a type in range and named-free binds types in range and named-free,
and exactly the names of `Pat.vars p`, in order. The table is `Table.WF`, for the fields of a
constructor pattern. -/
theorem checkPat_wf (tab : Table) (htab : tab.WF) :
    ∀ (p : Pat) (t : Ty) (Q : List (String × Ty) → CState → Prop) (s : CState), s.WF → s.NF →
    Ty.WF s.sz 0 t → t.NF →
    (∀ bs s', Ext s s' → s'.WF → (∀ b ∈ bs, Ty.WF s'.sz 0 b.2) → (∀ b ∈ bs, b.2.NF) →
      bs.map (·.1) = p.vars → Q bs s') → Wp (checkPat tab p t) Q s
  | .wild, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    exact Wp.pure' (h [] s (Ext.refl _) hs (by simp) (by simp) (by simp [Pat.vars]))
  | .var x, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.pure' (h [(x, t)] s (Ext.refl _) hs ?_ ?_ (by simp [Pat.vars]))
    · simpa using ht
    · simpa using htn
  | .int _, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.bind (flow_sound hs hnf ht htn Ty.WF_int Ty.NF_int ?_)
    intro s1 e1 hs1 _
    exact Wp.pure' (h [] s1 e1 hs1 (by simp) (by simp) (by simp [Pat.vars]))
  | .bool _, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.bind (flow_sound hs hnf ht htn Ty.WF_bool Ty.NF_bool ?_)
    intro s1 e1 hs1 _
    exact Wp.pure' (h [] s1 e1 hs1 (by simp) (by simp) (by simp [Pat.vars]))
  | .str _, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.bind (flow_sound hs hnf ht htn Ty.WF_str Ty.NF_str ?_)
    intro s1 e1 hs1 _
    exact Wp.pure' (h [] s1 e1 hs1 (by simp) (by simp) (by simp [Pat.vars]))
  | .unit, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.bind (flow_sound hs hnf ht htn Ty.WF_unit Ty.NF_unit ?_)
    intro s1 e1 hs1 _
    exact Wp.pure' (h [] s1 e1 hs1 (by simp) (by simp) (by simp [Pat.vars]))
  | .tup ps, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.bind (freshN_wp ps.length hs ?_)
    intro ms s1 e1 hs1 hlen hwf hmv _
    have hnm : ∀ u ∈ ms, u.NF := fun u hu => by
      obtain ⟨j, rfl⟩ := hmv u hu
      exact Ty.NF_mv
    refine Wp.bind (flow_sound hs1 (e1.nf hnf) (ht.mono e1.sz (Nat.le_refl _)) htn
      (Ty.WF_tup.mpr hwf) (Ty.NF_tup.mpr hnm) ?_)
    intro s2 e2 hs2 _
    refine checkPats_wf tab htab ps ms _ s2 hlen.symm hs2 ((e1.trans e2).nf hnf)
      (fun u hu => (hwf u hu).mono e2.sz (Nat.le_refl _)) hnm ?_
    intro bs s3 e3 hs3 hw hn hv
    exact h bs s3 ((e1.trans e2).trans e3) hs3 hw hn (by simpa [Pat.vars] using hv)
  | .ctor c ps, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    split
    · rename_i ci hci
      split
      · rename_i hlen
        refine Wp.bind (freshN_wp ci.nparams hs ?_)
        intro ms s1 e1 hs1 hlen' hwf hmv _
        have hnm : ∀ u ∈ ms, u.NF := fun u hu => by
          obtain ⟨j, rfl⟩ := hmv u hu
          exact Ty.NF_mv
        refine Wp.bind (flow_sound hs1 (e1.nf hnf) (ht.mono e1.sz (Nat.le_refl _)) htn
          (Ty.WF_adt.mpr hwf) (Ty.NF_adt.mpr hnm) ?_)
        intro s2 e2 hs2 _
        have hms : ∀ u ∈ ms.toArray, ∃ j, u = .mv j ∧ j < s1.sz := fun u hu => by
          obtain ⟨j, rfl⟩ := hmv u (by simpa using hu)
          exact ⟨j, rfl, Ty.WF_mv.mp (hwf _ (by simpa using hu))⟩
        have hfs : ∀ f ∈ ci.fields, Ty.Field ci.nparams f :=
          htab.fields ci (List.mem_of_find?_eq_some hci)
        have hlen2 : ps.length = (ci.fields.map (instTy ms.toArray)).length := by
          simpa using hlen
        refine checkPats_wf tab htab ps _ _ s2 hlen2 hs2 ((e1.trans e2).nf hnf) ?_ ?_ ?_
        · intro u hu
          obtain ⟨f, hf, rfl⟩ := List.mem_map.mp hu
          exact ((hfs f hf).inst (by simp [hlen']) hms).1.mono e2.sz (Nat.le_refl _)
        · intro u hu
          obtain ⟨f, hf, rfl⟩ := List.mem_map.mp hu
          exact ((hfs f hf).inst (by simp [hlen']) hms).2.1
        · intro bs s3 e3 hs3 hw hn hv
          exact h bs s3 ((e1.trans e2).trans e3) hs3 hw hn (by simpa [Pat.vars] using hv)
      · exact Wp.reject' _ _
    · exact Wp.reject' _ _

theorem checkPats_wf (tab : Table) (htab : tab.WF) :
    ∀ (ps : List Pat) (ts : List Ty) (Q : List (String × Ty) → CState → Prop) (s : CState),
    ps.length = ts.length → s.WF → s.NF → (∀ t ∈ ts, Ty.WF s.sz 0 t) → (∀ t ∈ ts, t.NF) →
    (∀ bs s', Ext s s' → s'.WF → (∀ b ∈ bs, Ty.WF s'.sz 0 b.2) → (∀ b ∈ bs, b.2.NF) →
      bs.map (·.1) = Pat.varsList ps → Q bs s') → Wp (checkPats tab ps ts) Q s
  | [], [], Q, s, _, hs, hnf, hw, hn, h => by
    unfold checkPats
    exact Wp.pure' (h [] s (Ext.refl _) hs (by simp) (by simp) (by simp [Pat.varsList]))
  | [], _ :: _, _, _, hl, _, _, _, _, _ => by simp at hl
  | _ :: _, [], _, _, hl, _, _, _, _, _ => by simp at hl
  | p :: ps, t :: ts, Q, s, hl, hs, hnf, hw, hn, h => by
    unfold checkPats
    refine Wp.bind (checkPat_wf tab htab p t _ s hs hnf (hw t (List.mem_cons_self ..))
      (hn t (List.mem_cons_self ..)) ?_)
    intro b s1 e1 hs1 hbw hbn hbv
    refine Wp.bind (checkPats_wf tab htab ps ts _ s1 (by simpa using hl) hs1 (e1.nf hnf)
      (fun u hu => (hw u (List.mem_cons_of_mem _ hu)).mono e1.sz (Nat.le_refl _))
      (fun u hu => hn u (List.mem_cons_of_mem _ hu)) ?_)
    intro rest s2 e2 hs2 hrw hrn hrv
    split
    · exact Wp.reject' _ _
    · refine Wp.pure' (h (b ++ rest) s2 (e1.trans e2) hs2 ?_ ?_ ?_)
      · intro x hx
        rcases List.mem_append.mp hx with hx | hx
        · exact (hbw x hx).mono e2.sz (Nat.le_refl _)
        · exact hrw x hx
      · intro x hx
        rcases List.mem_append.mp hx with hx | hx
        · exact hbn x hx
        · exact hrn x hx
      · simp [List.map_append, hbv, hrv, Pat.varsList]
end

/-! ### Written types -/

mutual
/-- `elabTy` returns a named-free type, on `.adt` too, given that the variable map does. -/
theorem elabTy_nf (tab : Table) (f : String → Ty) (hf : ∀ x, (f x).NF) :
    ∀ (t : Ty) (Q : Ty → CState → Prop) (s : CState),
    (∀ r s', s' = s → r.NF → Q r s') → Wp (elabTy tab f t) Q s
  | .named x, Q, s, h => by
    unfold elabTy
    split
    · exact Wp.reject' _ _
    · exact Wp.pure' (h _ _ rfl (hf x))
  | .tup ts, Q, s, h => by
    unfold elabTy
    refine Wp.bind (elabTyList_nf tab f hf ts _ s ?_)
    intro bs s1 e hb
    subst e
    exact Wp.pure' (h _ _ rfl (Ty.NF_tup.mpr hb))
  | .arr ps r e, Q, s, h => by
    unfold elabTy
    refine Wp.bind (elabTy_nf tab f hf r _ s ?_)
    intro r' s1 e1 hr'
    subst e1
    split
    · exact Wp.reject' _ _
    · refine Wp.bind (elabTyList_nf tab f hf ps _ s1 ?_)
      intro bs s2 e2 hb
      subst e2
      exact Wp.pure' (h _ _ rfl (Ty.NF_mkArr.mpr ⟨hb, hr'⟩))
  | .mv _, Q, s, h => by unfold elabTy; exact Wp.pure' (h _ _ rfl Ty.NF_mv)
  | .skolem _, Q, s, h => by unfold elabTy; exact Wp.pure' (h _ _ rfl Ty.NF_skolem)
  | .gen _, Q, s, h => by unfold elabTy; exact Wp.pure' (h _ _ rfl rfl)
  | .int, Q, s, h => by unfold elabTy; exact Wp.pure' (h _ _ rfl Ty.NF_int)
  | .bool, Q, s, h => by unfold elabTy; exact Wp.pure' (h _ _ rfl Ty.NF_bool)
  | .str, Q, s, h => by unfold elabTy; exact Wp.pure' (h _ _ rfl Ty.NF_str)
  | .unit, Q, s, h => by unfold elabTy; exact Wp.pure' (h _ _ rfl Ty.NF_unit)
  | .adt _ ts, Q, s, h => by
    unfold elabTy
    split
    · exact Wp.throw' _
    refine Wp.bind (elabTyList_nf tab f hf ts _ s ?_)
    intro bs s1 e hb
    subst e
    exact Wp.pure' (h _ _ rfl (Ty.NF_adt.mpr hb))

theorem elabTyList_nf (tab : Table) (f : String → Ty) (hf : ∀ x, (f x).NF) :
    ∀ (ts : List Ty) (Q : List Ty → CState → Prop) (s : CState),
    (∀ rs s', s' = s → (∀ r ∈ rs, r.NF) → Q rs s') → Wp (elabTyList tab f ts) Q s
  | [], Q, s, h => by
    unfold elabTyList; exact Wp.pure' (h _ _ rfl (by simp))
  | t :: ts, Q, s, h => by
    unfold elabTyList
    refine Wp.bind (elabTy_nf tab f hf t _ s ?_)
    intro t' s1 e1 hr
    subst e1
    refine Wp.bind (elabTyList_nf tab f hf ts _ s1 ?_)
    intro rs s2 e2 hrs
    subst e2
    refine Wp.pure' (h _ _ rfl ?_)
    intro r hr'
    rcases List.mem_cons.mp hr' with rfl | hr'
    · exact hr
    · exact hrs r hr'
end

/-- `elabTy_wp` and `elabTy_nf` together: a written type, `.adt` included, reads as one in range
and named-free. -/
theorem elabTy_wf_nf (tab : Table) (f : String → Ty) (g : Nat) {t : Ty} {s : CState}
    {Q : Ty → CState → Prop} (hf : ∀ x, Ty.WF s.sz g (f x)) (hfn : ∀ x, (f x).NF)
    (ht : Ty.WF s.sz g t)
    (h : ∀ r s', s' = s → Ty.WF s.sz g r → r.NF → Q r s') : Wp (elabTy tab f t) Q s :=
  Wp.mono (Wp.and'
    (elabTy_wp tab f g t (fun r s' => s' = s ∧ Ty.WF s.sz g r) s hf ht
      (fun r s' e hr => ⟨e, hr⟩))
    (elabTy_nf tab f hfn t (fun r _ => r.NF) s (fun r s' _ hr => hr)))
    fun r s' ⟨⟨e, hr⟩, hn⟩ => h r s' e hr hn

/-! ### `match` -/

/-- `infer`'s result at `e` as far as well-formedness goes, with the environment, the
continuation and the state left open. The `Src`/`Surf` and `HasType` halves of `infer_sound`'s
induction hypothesis are dropped: `inferArms_wf` and `matchE_wf` take this for the scrutinee and
for each branch body, and 2c-4 derives it from the widened induction. -/
abbrev InferWfAt (rules : Rules) (e : Expr) : Prop :=
  ∀ {env : Env} {Q : Ty × Eff → CState → Prop} {s : CState}, s.WF → s.NF → Env.WF s.sz env →
    Env.NF env → (∀ t ε s', Ext s s' → s'.WF → Ty.WF s'.sz 0 t → t.NF → Q (t, ε) s') →
    Wp (infer rules env e) Q s

/-- The fold over a `match`'s branches: each pattern binds types in range and named-free, each
branch body is `InferWfAt`, and the joined type is in range and named-free. -/
theorem inferArms_wf (rules : Rules) (htab : rules.tab.WF) (env : Env) (st : Ty) :
    ∀ (arms : List (Pat × Expr)) (acc : Option Ty) (eff : Eff)
      (Q : Option Ty × Eff → CState → Prop) (s : CState),
    (∀ a ∈ arms, InferWfAt rules a.2) → s.WF → s.NF → Env.WF s.sz env → Env.NF env →
    Ty.WF s.sz 0 st → st.NF → (∀ a, acc = some a → Ty.WF s.sz 0 a ∧ a.NF) →
    (∀ r eff' s', Ext s s' → s'.WF → (∀ a, r = some a → Ty.WF s'.sz 0 a ∧ a.NF) →
      Q (r, eff') s') →
    Wp (inferArms rules env st arms acc eff) Q s
  | [], acc, eff, Q, s, _, hs, hnf, he, hen, hst, hstn, hacc, h => by
    unfold inferArms
    exact Wp.pure' (h acc eff s (Ext.refl _) hs hacc)
  | (p, e) :: arms, acc, eff, Q, s, hb, hs, hnf, he, hen, hst, hstn, hacc, h => by
    unfold inferArms
    refine Wp.bind (checkPat_wf rules.tab htab p st _ s hs hnf hst hstn ?_)
    intro bs s1 e1 hs1 hbw hbn _
    refine Wp.bind (hb (p, e) (List.mem_cons_self ..) hs1 (e1.nf hnf)
      (bindPat_wf (he.mono e1.sz) hbw) (bindPat_nf hen hbn) ?_)
    intro t ef s2 e2 hs2 ht htn
    dsimp only
    have hst2 : Ty.WF s2.sz 0 st := hst.mono (Nat.le_trans e1.sz e2.sz) (Nat.le_refl _)
    have hsz : s.sz ≤ s2.sz := Nat.le_trans e1.sz e2.sz
    have he2 : Env.WF s2.sz env := he.mono hsz
    have hnf2 : s2.NF := (e1.trans e2).nf hnf
    have rest : ∀ (acc' : Option Ty) (s3 : CState), Ext s s3 → s3.WF → s3.NF →
        Ty.WF s3.sz 0 st → (∀ a, acc' = some a → Ty.WF s3.sz 0 a ∧ a.NF) →
        Env.WF s3.sz env →
        Wp (inferArms rules env st arms acc' (eff.join ef)) Q s3 := by
      intro acc' s3 e3 hs3 hnf3 hst3 hacc3 he3
      refine inferArms_wf rules htab env st arms acc' _ Q s3
        (fun a ha => hb a (List.mem_cons_of_mem _ ha)) hs3 hnf3 he3 hen hst3 hstn hacc3 ?_
      intro r eff' s4 e4 hs4 hr
      exact h r eff' s4 (e3.trans e4) hs4 hr
    rcases acc with _ | a
    · refine Wp.bind (Wp.pure' ?_)
      refine rest (some t) s2 (e1.trans e2) hs2 hnf2 hst2 ?_ he2
      intro a' ha
      cases ha
      exact ⟨ht, htn⟩
    · obtain ⟨hawf, hanf⟩ := hacc a rfl
      refine Wp.bind (joinTy_sound hs2 hnf2 (hawf.mono hsz (Nat.le_refl _)) hanf ht htn ?_)
      intro r s3 e3 hs3 hr hrn _
      refine rest (some r) s3 (((e1.trans e2).trans e3)) hs3 (((e1.trans e2).trans e3).nf hnf)
        (hst2.mono e3.sz (Nat.le_refl _)) ?_ (he2.mono e3.sz)
      intro a' ha
      cases ha
      exact ⟨hr, hrn⟩

/-- The `match` case of `infer`: the scrutinee and each branch body are `InferWfAt`; the result is
in range and named-free. -/
theorem matchE_wf (rules : Rules) (htab : rules.tab.WF) (env : Env) (scrut : Expr)
    (arms : List (Pat × Expr)) {Q : Ty × Eff → CState → Prop} {s : CState}
    (hscrut : InferWfAt rules scrut) (harms : ∀ a ∈ arms, InferWfAt rules a.2)
    (hs : s.WF) (hnf : s.NF) (he : Env.WF s.sz env) (hen : Env.NF env)
    (h : ∀ t ε s', Ext s s' → s'.WF → Ty.WF s'.sz 0 t → t.NF → Q (t, ε) s') :
    Wp (infer rules env (.matchE scrut arms)) Q s := by
  unfold infer
  refine Wp.bind (hscrut hs hnf he hen ?_)
  intro ts es s1 e1 hs1 hts htsn
  dsimp only
  refine Wp.bind (inferArms_wf rules htab env ts arms none .pure _ s1 harms hs1 (e1.nf hnf)
    (he.mono e1.sz) hen hts htsn (by simp) ?_)
  intro rt eff s2 e2 hs2 hrt
  dsimp only
  refine Wp.bind (zonk_leaf hs2 ((e1.trans e2).nf hnf) (hts.mono e2.sz (Nat.le_refl _)) htsn ?_)
  intro st s3 e3 hst hstn _ _
  subst e3
  repeat' sound_step
  all_goals first
    | exact h _ _ _ (by ext_close) ‹CState.WF _› (by wf_close) (by nf_close)
    | (obtain ⟨hw, hn⟩ := hrt _ rfl
       exact h _ _ _ (by ext_close) ‹CState.WF _› hw hn)
end SproutCore
