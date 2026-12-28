import SproutCore.RtSubst
import SproutCore.VarianceSound

/-!
# Term-level lemmas for progress and preservation (docs/lean-model-v0.md §9 2d-5a)

What 2d-5b (progress and preservation under `RtEnv.Ok`) needs of single terms, with no
environment invariant. A premise that invariant will supply is a small named predicate:
`ValVarsArr` (a `fn` or `print_str` variable is bound at arrow instances) and
`Table.FieldsFlow` (variance soundness of the table, 2d-1; `checkTypes_fieldsFlow`).

* **Semantics.** `Expr.step_val_iff`: a step is `val` exactly when `Expr.isVal` says so.
* **Inversion through `sub`.** `HasTypeR.inv_var`, `inv_app`, … : a derivation of a term of a
  given shape is a chain of `sub`s over the shape's rule, so each rule's premises hold at a type
  that flows into the derivation's, with an effect below it. One lemma per rule, by recursion on
  the derivation (`inv_*_aux` takes the term as a variable: structural recursion needs variable
  indices). `HasTypeR.inv_ctorApp` is `inv_app` through the constructor's arrow: a constructor
  applied to its fields' worth of terms has the declared type at some arguments.
* **Canonical forms.** `HasTypeR.canon_bool`, `canon_str`: a value of that type is a literal;
  `canon_fun`: a callee value has an arity, so `RtEnv.apply` does not end `wrong` for want of
  one (`print_str` on a non-literal still does; `canon_str` rules that out).
* **Values are pure.** `HasTypeR.val_pure`: a value typed at an effect is typed pure, so the
  arguments of a call are pure when `HasTypeR.substParams` needs them.
* **Match.** `ArmsTyR.arm_inv`: each branch is typed on its own. `PatOk.bind_typed`: the values a
  pattern binds are pure at the types it gives its variables. `Pat.bind_bindOk`: they keep the
  scrutinee's binders. `HasTypeR.substPat`: a branch's body typed under the pattern's bindings is
  typed with the values in.
-/

namespace SproutCore

open Judgment

/-! ### A step is a value exactly when the term is one -/

/-- A mapped step is a `val` exactly when the step was. -/
theorem StepRes.map_eq_val {α β : Type} (f : α → β) (r : StepRes α) :
    r.map f = .val ↔ r = .val := by
  cases r <;> simp [StepRes.map]

/-- A call is `val` only for a constructor with exactly its fields' worth of values. -/
theorem RtEnv.apply_val_iff (E : RtEnv) (f : Expr) (vs : List Expr) :
    E.apply f vs = .val ↔
      ∃ c ci, f = .ctor c ∧ E.tab.ctor? c = some ci ∧ ci.fields.isEmpty = false ∧
        ci.fields.length = vs.length := by
  cases f with
  | ctor c =>
    simp only [RtEnv.apply, Expr.arity?]
    cases hc : E.tab.ctor? c with
    | none => simp [hc]
    | some ci =>
      by_cases he : ci.fields.isEmpty = true
      · have he' := List.isEmpty_iff.mp he
        simp [hc, he']
      · simp only [Bool.not_eq_true] at he
        have he' := List.isEmpty_eq_false_iff.mp he
        by_cases hl : vs.length = ci.fields.length
        · simp [hc, hl, he, he']
        · simp [hc, hl, he, he', Ne.symm hl]
  | lam x a b =>
    simp only [RtEnv.apply, Expr.arity?]
    cases vs with
    | nil => simp
    | cons v vs => cases vs <;> simp
  | var g =>
    simp only [RtEnv.apply, Expr.arity?]
    cases hg : E.fn? g with
    | some pb =>
      obtain ⟨ps, b⟩ := pb
      by_cases hl : vs.length = ps.length <;> simp [hl]
    | none =>
      by_cases hp : E.isPrint g = true
      · simp only [hp, ite_true]
        cases vs with
        | nil => simp
        | cons v vs =>
          cases vs with
          | nil => cases v <;> simp
          | cons _ _ => simp
      · simp [hp]
  | _ => simp [RtEnv.apply, Expr.arity?]

/-- A call is a value only when a constructor is given exactly its fields' worth of values. -/
theorem Expr.isVal_app (E : RtEnv) (f : Expr) (args : List Expr) :
    (Expr.app f args).isVal E = true ↔
      ∃ c ci, f = .ctor c ∧ E.tab.ctor? c = some ci ∧ ci.fields.isEmpty = false ∧
        ci.fields.length = args.length ∧ Expr.isValList E args = true := by
  cases f with
  | ctor c =>
    cases hc : E.tab.ctor? c with
    | none => simp [Expr.isVal, hc]
    | some ci =>
      simp only [Expr.isVal, hc, Bool.and_eq_true, Bool.not_eq_true', beq_iff_eq]
      constructor
      · rintro ⟨⟨he, hl⟩, hv⟩
        exact ⟨c, ci, rfl, hc, he, hl, hv⟩
      · rintro ⟨c', ci', hcc, hci, he, hl, hv⟩
        cases hcc
        rw [hc] at hci
        cases hci
        exact ⟨⟨he, hl⟩, hv⟩
  | _ => simp [Expr.isVal]

mutual
/-- `Expr.step` ends in `val` exactly on the terms `Expr.isVal` accepts. -/
theorem Expr.step_val_iff (E : RtEnv) : ∀ e : Expr, e.step E = .val ↔ e.isVal E = true
  | .var x => by
    simp only [Expr.step, Expr.isVal]
    by_cases h : ((E.fn? x).isSome || E.isPrint x) = true
    · simp [h]
    · simp only [h]
      cases E.let? x <;> simp
  | .int _ => by simp [Expr.step, Expr.isVal]
  | .bool _ => by simp [Expr.step, Expr.isVal]
  | .str _ => by simp [Expr.step, Expr.isVal]
  | .unit => by simp [Expr.step, Expr.isVal]
  | .lam .. => by simp [Expr.step, Expr.isVal]
  | .ctor _ => by simp [Expr.step, Expr.isVal]
  | .tup es => by
    simp only [Expr.step, Expr.isVal, StepRes.map_eq_val]
    exact Expr.stepList_val_iff E es
  | .notE a => by
    simp only [Expr.step, Expr.isVal, Bool.false_eq_true, iff_false]
    cases h : a.step E with
    | val => cases a <;> simp
    | _ => simp [StepRes.map]
  | .ite c t f => by
    simp only [Expr.step, Expr.isVal, Bool.false_eq_true, iff_false]
    cases h : c.step E with
    | val =>
      cases c with
      | bool b => cases b <;> simp
      | _ => simp
    | _ => simp [StepRes.map]
  | .letIn x r b => by
    simp only [Expr.step, Expr.isVal, Bool.false_eq_true, iff_false]
    cases h : r.step E <;> simp [StepRes.map]
  | .doB steps final => by
    cases steps with
    | nil => simp [Expr.step, Expr.isVal]
    | cons s rest =>
      cases s with
      | letS x rhs =>
        simp only [Expr.step, Expr.isVal, Bool.false_eq_true, iff_false]
        cases h : rhs.step E <;> simp [StepRes.map]
      | exprS a =>
        simp only [Expr.step, Expr.isVal, Bool.false_eq_true, iff_false]
        cases h : a.step E <;> simp [StepRes.map]
  | .matchE s arms => by
    simp only [Expr.step, Expr.isVal, Bool.false_eq_true, iff_false]
    cases h : s.step E with
    | val =>
      simp only
      cases arms.findSome? fun (p, b) => (p.bind s).map b.subst <;> simp
    | _ => simp [StepRes.map]
  | .app f args => by
    have key : (Expr.app f args).step E = .val ↔
        f.step E = .val ∧ Expr.stepList E args = .val ∧ E.apply f args = .val := by
      simp only [Expr.step]
      cases hf : f.step E <;> simp [StepRes.map]
      cases hl : Expr.stepList E args <;> simp
    rw [key, Expr.step_val_iff E f, Expr.stepList_val_iff E args, RtEnv.apply_val_iff,
      Expr.isVal_app]
    constructor
    · rintro ⟨-, hv, c, ci, hf, hc, he, hl⟩
      exact ⟨c, ci, hf, hc, he, hl, hv⟩
    · rintro ⟨c, ci, rfl, hc, he, hl, hv⟩
      exact ⟨rfl, hv, c, ci, rfl, hc, he, hl⟩

/-- `Expr.step_val_iff` for a list: the first non-value steps, so it is `val` exactly when
every term is a value. -/
theorem Expr.stepList_val_iff (E : RtEnv) :
    ∀ es : List Expr, Expr.stepList E es = .val ↔ Expr.isValList E es = true
  | [] => by simp [Expr.stepList, Expr.isValList]
  | e :: es => by
    have ih := Expr.step_val_iff E e
    have ih2 := Expr.stepList_val_iff E es
    simp only [Expr.stepList, Expr.isValList, Bool.and_eq_true]
    cases h : e.step E with
    | val =>
      have := ih.mp h
      simp [StepRes.map_eq_val, ih2, this]
    | _ =>
      have : e.isVal E = false := by
        cases hv : e.isVal E
        · rfl
        · exact absurd (ih.mpr hv) (by simp [h])
      simp [StepRes.map, this]
end

/-! ### A constructor at arguments -/

/-- A constructor's result type, at arguments the parameter count long, is the declared type at
them. -/
theorem CtorInfo.result_inst (ci : CtorInfo) {ms : List Ty} (hl : ms.length = ci.nparams) :
    ci.result.inst ms = .adt ci.ty ms := by
  simp only [CtorInfo.result, Ty.inst, Ty.instList_eq_map, List.map_map]
  congr 1
  refine List.ext_getElem (by simp [hl]) fun i h1 h2 => ?_
  simp [Ty.inst, List.getD_eq_getElem?_getD, h2]

/-- A constructor with no fields has the declared type itself as its scheme. -/
theorem CtorInfo.scheme_inst_adt (ci : CtorInfo) {ms : List Ty} (hl : ms.length = ci.nparams)
    (he : ci.fields.isEmpty = true) : ci.scheme.inst ms = .adt ci.ty ms := by
  simp [CtorInfo.scheme, he, ci.result_inst hl]

/-- A constructor with fields has the arrow from the fields at the arguments to the declared type
as its scheme, pure; `mkArr` does not merge it (the result is not an arrow). -/
theorem CtorInfo.scheme_inst_arr (ci : CtorInfo) {ms : List Ty} (hl : ms.length = ci.nparams)
    (he : ci.fields.isEmpty = false) :
    ci.scheme.inst ms = .arr (ci.fields.map (·.inst ms)) (.adt ci.ty ms) .pure := by
  simp only [CtorInfo.scheme, he, Bool.false_eq_true, ite_false, Ty.inst, Ty.instList_eq_map,
    ci.result_inst hl, mkArr]

/-! ### Pattern matching: names and binders -/

/-- Related lists append. -/
theorem All2.append {α β : Type} {R : α → β → Prop} :
    ∀ {as as' : List α} {bs bs' : List β}, All2 R as bs → All2 R as' bs' →
      All2 R (as ++ as') (bs ++ bs')
  | _, _, _, _, .nil, h => by simpa using h
  | _, _, _, _, .cons h1 h2, h => .cons h1 (All2.append h2 h)

mutual
/-- The names a match binds are the pattern's variables, in order. -/
theorem Pat.bind_names : ∀ (p : Pat) (v : Expr) (σ : List (String × Expr)),
    p.bind v = some σ → σ.map (·.1) = p.vars
  | .wild, v, σ, h => by
    simp only [Pat.bind, Option.some.injEq] at h
    subst h; rfl
  | .var x, v, σ, h => by
    simp only [Pat.bind, Option.some.injEq] at h
    subst h; rfl
  | .int n, v, σ, h => by
    cases v <;> simp [Pat.bind] at h
    obtain ⟨-, rfl⟩ := h; rfl
  | .bool a, v, σ, h => by
    cases v <;> simp [Pat.bind] at h
    obtain ⟨-, rfl⟩ := h; rfl
  | .str a, v, σ, h => by
    cases v <;> simp [Pat.bind] at h
    obtain ⟨-, rfl⟩ := h; rfl
  | .unit, v, σ, h => by
    cases v <;> simp [Pat.bind] at h
    subst h; rfl
  | .tup ps, v, σ, h => by
    cases v <;> simp [Pat.bind] at h
    exact Pat.bindList_names ps _ σ h
  | .ctor c [], v, σ, h => by
    cases v with
    | ctor d =>
      simp [Pat.bind] at h
      obtain ⟨-, rfl⟩ := h; rfl
    | app f vs =>
      cases f <;> simp [Pat.bind] at h
    | _ => simp [Pat.bind] at h
  | .ctor c (p :: ps), v, σ, h => by
    cases v with
    | app f vs =>
      cases f with
      | ctor d =>
        simp [Pat.bind] at h
        exact Pat.bindList_names (p :: ps) vs σ h.2
      | _ => simp [Pat.bind] at h
    | _ => simp [Pat.bind] at h

/-- `Pat.bind_names` for a list of patterns. -/
theorem Pat.bindList_names : ∀ (ps : List Pat) (vs : List Expr) (σ : List (String × Expr)),
    Pat.bindList ps vs = some σ → σ.map (·.1) = Pat.varsList ps
  | [], vs, σ, h => by
    cases vs <;> simp [Pat.bindList] at h
    subst h; rfl
  | p :: ps, vs, σ, h => by
    cases vs with
    | nil => simp [Pat.bindList] at h
    | cons v vs =>
      simp only [Pat.bindList] at h
      cases hb : p.bind v with
      | none => simp [hb] at h
      | some b =>
        simp only [hb, Option.map_eq_some_iff] at h
        obtain ⟨σ2, h2, rfl⟩ := h
        simp [Pat.varsList, Pat.bind_names p v b hb, Pat.bindList_names ps vs σ2 h2]
end

mutual
/-- A value a match binds is part of the scrutinee, so it keeps the scrutinee's `BindOk`. -/
theorem Pat.bind_bindOk {P : String → Bool} : ∀ (p : Pat) (v : Expr) (σ : List (String × Expr)),
    p.bind v = some σ → v.BindOk P = true → ∀ q ∈ σ, q.2.BindOk P = true
  | .wild, v, σ, h, hv => by
    simp only [Pat.bind, Option.some.injEq] at h
    subst h; simp
  | .var x, v, σ, h, hv => by
    simp only [Pat.bind, Option.some.injEq] at h
    subst h; simpa using hv
  | .int n, v, σ, h, hv => by
    cases v <;> simp [Pat.bind] at h
    obtain ⟨-, rfl⟩ := h; simp
  | .bool a, v, σ, h, hv => by
    cases v <;> simp [Pat.bind] at h
    obtain ⟨-, rfl⟩ := h; simp
  | .str a, v, σ, h, hv => by
    cases v <;> simp [Pat.bind] at h
    obtain ⟨-, rfl⟩ := h; simp
  | .unit, v, σ, h, hv => by
    cases v <;> simp [Pat.bind] at h
    subst h; simp
  | .tup ps, v, σ, h, hv => by
    cases v <;> simp [Pat.bind] at h
    exact Pat.bindList_bindOk ps _ σ h (by simpa [Expr.BindOk] using hv)
  | .ctor c [], v, σ, h, hv => by
    cases v with
    | ctor d =>
      simp [Pat.bind] at h
      obtain ⟨-, rfl⟩ := h; simp
    | app f vs =>
      cases f <;> simp [Pat.bind] at h
    | _ => simp [Pat.bind] at h
  | .ctor c (p :: ps), v, σ, h, hv => by
    cases v with
    | app f vs =>
      cases f with
      | ctor d =>
        simp [Pat.bind] at h
        exact Pat.bindList_bindOk (p :: ps) vs σ h.2 (by simpa [Expr.BindOk] using hv)
      | _ => simp [Pat.bind] at h
    | _ => simp [Pat.bind] at h

/-- `Pat.bind_bindOk` for a list of patterns. -/
theorem Pat.bindList_bindOk {P : String → Bool} :
    ∀ (ps : List Pat) (vs : List Expr) (σ : List (String × Expr)),
    Pat.bindList ps vs = some σ → Expr.BindOkList P vs = true → ∀ q ∈ σ, q.2.BindOk P = true
  | [], vs, σ, h, hv => by
    cases vs <;> simp [Pat.bindList] at h
    subst h; simp
  | p :: ps, vs, σ, h, hv => by
    cases vs with
    | nil => simp [Pat.bindList] at h
    | cons v vs =>
      simp only [Pat.bindList] at h
      simp only [Expr.BindOkList, Bool.and_eq_true] at hv
      cases hb : p.bind v with
      | none => simp [hb] at h
      | some b =>
        simp only [hb, Option.map_eq_some_iff] at h
        obtain ⟨σ2, h2, rfl⟩ := h
        intro q hq
        rcases List.mem_append.mp hq with hq | hq
        · exact Pat.bind_bindOk p v b hb hv.1 q hq
        · exact Pat.bindList_bindOk ps vs σ2 h2 hv.2 q hq
end
/-! ### The table's variances are sound for fields -/

/-- 2d-1's variance soundness, as a table property: a flow between two instances of a declared
type gives a flow between each constructor field at them. `checkTypes_fieldsFlow` supplies it for
the checker's table. -/
def Table.FieldsFlow (T : Table) : Prop :=
  ∀ c ci, T.ctor? c = some ci → ∀ as bs, as.length = ci.nparams →
    Flows T.variance (.adt ci.ty as) (.adt ci.ty bs) →
    ∀ f ∈ ci.fields, Flows T.variance (f.inst as) (f.inst bs)

/-- The table `checkTypes` builds has sound variances (`checkTypes_flows_field`). -/
theorem checkTypes_fieldsFlow {p : Program} {tab : Table} (h : checkTypes p = .ok tab) :
    tab.FieldsFlow := fun _ _ hc _ _ hlen hf =>
  checkTypes_flows_ctor_field h hc hlen hf

namespace Judgment

variable {T : Table} {Γ : Ctx}

/-! ### Inversion through `sub` -/

/-- `HasTypeR.inv_var` with the term a variable: structural recursion through `sub` needs
variable indices. -/
theorem HasTypeR.inv_var_aux (hT : T.WF) (hΓ : CtxOk Γ) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hs : t.Solved) :
    ∀ x, e = .var x → ∃ b t0, Γ.lookup x = some b ∧ b.Inst t0 ∧ Flows T.variance t0 t :=
  match h with
  | .var _ _ b _ hl hi => fun x hx => by
    cases hx
    exact ⟨b, _, hl, hi, Flows.refl_of_ok _ hs⟩
  | .sub _ _ t0 t' ε0 ε' he hf hs' hε => fun x hx => by
    obtain ⟨b, u, hl, hi, hfl⟩ := HasTypeR.inv_var_aux hT hΓ he (he.solved hT hΓ) x hx
    exact ⟨b, u, hl, hi, Flows.trans hfl hf⟩
  | .int .. | .bool .. | .str .. | .unit .. | .lam .. | .app .. | .letIn .. | .ite .. | .tup ..
    | .notE .. | .doB .. | .ctor .. | .matchE .. => fun _ hx => by cases hx

/-- spec §7 rule 16: a variable's type flows from one of its binding's instances. -/
theorem HasTypeR.inv_var (hT : T.WF) (hΓ : CtxOk Γ) {x : String} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ (.var x) t ε) :
    ∃ b t0, Γ.lookup x = some b ∧ b.Inst t0 ∧ Flows T.variance t0 t :=
  HasTypeR.inv_var_aux hT hΓ h (h.solved hT hΓ) x rfl

/-- `HasTypeR.inv_int` with the term a variable. -/
theorem HasTypeR.inv_int_aux {e : Expr} {t : Ty} {ε : Eff} (h : HasTypeR T Γ e t ε) :
    ∀ n', e = .int n' → t = .int :=
  match h with
  | .int _ _ => fun n' hx => rfl
  | .sub _ _ t0 t' ε0 ε' he hf hs hε => fun n' hx => by
    have := HasTypeR.inv_int_aux he n' hx
    subst this
    exact Flows.int_inv hf
  | .var .. | .bool .. | .str .. | .unit .. | .lam .. | .app .. | .letIn .. | .ite .. | .tup ..
    | .notE .. | .doB .. | .ctor .. | .matchE .. => fun _ hx => by cases hx

/-- spec §7 rule 1: a literal's type is its own, through any `sub`. -/
theorem HasTypeR.inv_int {n : Nat} {t : Ty} {ε : Eff} (h : HasTypeR T Γ (.int n) t ε) :
    t = .int :=
  HasTypeR.inv_int_aux h n rfl

/-- `HasTypeR.inv_bool` with the term a variable. -/
theorem HasTypeR.inv_bool_aux {e : Expr} {t : Ty} {ε : Eff} (h : HasTypeR T Γ e t ε) :
    ∀ b', e = .bool b' → t = .bool :=
  match h with
  | .bool _ _ => fun b' hx => rfl
  | .sub _ _ t0 t' ε0 ε' he hf hs hε => fun b' hx => by
    have := HasTypeR.inv_bool_aux he b' hx
    subst this
    exact Flows.bool_inv hf
  | .var .. | .int .. | .str .. | .unit .. | .lam .. | .app .. | .letIn .. | .ite .. | .tup ..
    | .notE .. | .doB .. | .ctor .. | .matchE .. => fun _ hx => by cases hx

/-- spec §7 rule 1: a literal's type is its own, through any `sub`. -/
theorem HasTypeR.inv_bool {b : Bool} {t : Ty} {ε : Eff} (h : HasTypeR T Γ (.bool b) t ε) :
    t = .bool :=
  HasTypeR.inv_bool_aux h b rfl

/-- `HasTypeR.inv_str` with the term a variable. -/
theorem HasTypeR.inv_str_aux {e : Expr} {t : Ty} {ε : Eff} (h : HasTypeR T Γ e t ε) :
    ∀ s', e = .str s' → t = .str :=
  match h with
  | .str _ _ => fun s' hx => rfl
  | .sub _ _ t0 t' ε0 ε' he hf hs hε => fun s' hx => by
    have := HasTypeR.inv_str_aux he s' hx
    subst this
    exact Flows.str_inv hf
  | .var .. | .int .. | .bool .. | .unit .. | .lam .. | .app .. | .letIn .. | .ite .. | .tup ..
    | .notE .. | .doB .. | .ctor .. | .matchE .. => fun _ hx => by cases hx

/-- spec §7 rule 1: a literal's type is its own, through any `sub`. -/
theorem HasTypeR.inv_str {s : String} {t : Ty} {ε : Eff} (h : HasTypeR T Γ (.str s) t ε) :
    t = .str :=
  HasTypeR.inv_str_aux h s rfl

/-- `HasTypeR.inv_unit` with the term a variable. -/
theorem HasTypeR.inv_unit_aux {e : Expr} {t : Ty} {ε : Eff} (h : HasTypeR T Γ e t ε) :
    e = .unit → t = .unit :=
  match h with
  | .unit _ => fun hx => rfl
  | .sub _ _ t0 t' ε0 ε' he hf hs hε => fun hx => by
    have := HasTypeR.inv_unit_aux he hx
    subst this
    exact Flows.unit_inv hf
  | .var .. | .int .. | .bool .. | .str .. | .lam .. | .app .. | .letIn .. | .ite .. | .tup ..
    | .notE .. | .doB .. | .ctor .. | .matchE .. => fun hx => by cases hx

/-- spec §7 rule 1: a literal's type is its own, through any `sub`. -/
theorem HasTypeR.inv_unit {t : Ty} {ε : Eff} (h : HasTypeR T Γ .unit t ε) :
    t = .unit :=
  HasTypeR.inv_unit_aux h rfl

/-- `HasTypeR.inv_lam` with the term a variable. -/
theorem HasTypeR.inv_lam_aux (hT : T.WF) (hΓ : CtxOk Γ) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hsol : t.Solved) :
    ∀ x ann body, e = .lam x ann body →
      ∃ pt tb eb, LamParam T ann pt ∧ HasTypeR T ((x, .local pt) :: Γ) body tb eb ∧
        Flows T.variance (mkArr [pt] tb eb) t :=
  match h with
  | .lam _ _ _ _ pt tb eb hp hb => fun x ann body hx => by
    cases hx
    exact ⟨pt, tb, eb, hp, hb, Flows.refl_of_ok _ hsol⟩
  | .sub _ _ t0 t' ε0 ε' he hf hs' hε => fun x ann body hx => by
    obtain ⟨pt, tb, eb, hp, hb, hfl⟩ :=
      HasTypeR.inv_lam_aux hT hΓ he (he.solved hT hΓ) x ann body hx
    exact ⟨pt, tb, eb, hp, hb, Flows.trans hfl hf⟩
  | .var .. | .int .. | .bool .. | .str .. | .unit .. | .app .. | .letIn .. | .ite .. | .tup ..
    | .notE .. | .doB .. | .ctor .. | .matchE .. => fun _ _ _ hx => by cases hx

/-- spec §7 rule 4: a lambda is typed by its body, under its parameter, and its arrow flows into the
type. -/
theorem HasTypeR.inv_lam (hT : T.WF) (hΓ : CtxOk Γ)
    {x : String} {ann : Option Ty} {body : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ (.lam x ann body) t ε) :
    ∃ pt tb eb, LamParam T ann pt ∧ HasTypeR T ((x, .local pt) :: Γ) body tb eb ∧
        Flows T.variance (mkArr [pt] tb eb) t :=
  HasTypeR.inv_lam_aux hT hΓ h (h.solved hT hΓ) x ann body rfl

/-- `HasTypeR.inv_app` with the term a variable. -/
theorem HasTypeR.inv_app_aux (hT : T.WF) (hΓ : CtxOk Γ) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hsol : t.Solved) :
    ∀ f args, e = .app f args →
      ∃ tf ef ts ss res ce εa, HasTypeR T Γ f tf ef ∧ Peel tf args.length ss res ce ∧
        HasExprsR T Γ args ts εa ∧ FlowsAll T.variance ts ss ∧ Flows T.variance res t ∧
        (ef.join (ce.join εa)).le ε = true :=
  match h with
  | .app _ _ _ tf ef ts ss res ce εa hf hp ha hfl => fun f args hx => by
    cases hx
    exact ⟨tf, ef, ts, ss, res, ce, εa, hf, hp, ha, hfl, Flows.refl_of_ok _ hsol, Eff.le_refl _⟩
  | .sub _ _ t0 t' ε0 ε' he hf hs' hε => fun f args hx => by
    obtain ⟨tf, ef, ts, ss, res, ce, εa, h1, h2, h3, h4, h5, h6⟩ :=
      HasTypeR.inv_app_aux hT hΓ he (he.solved hT hΓ) f args hx
    exact ⟨tf, ef, ts, ss, res, ce, εa, h1, h2, h3, h4, Flows.trans h5 hf,
      Eff.le_trans h6 hε⟩
  | .var .. | .int .. | .bool .. | .str .. | .unit .. | .lam .. | .letIn .. | .ite .. | .tup ..
    | .notE .. | .doB .. | .ctor .. | .matchE .. => fun _ _ hx => by cases hx

/-- spec §5.3, §7 rule 3: a call is typed by its callee, a `Peel` of the callee's type, and
arguments that flow into the slots. -/
theorem HasTypeR.inv_app (hT : T.WF) (hΓ : CtxOk Γ) {f : Expr} {args : List Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ (.app f args) t ε) :
    ∃ tf ef ts ss res ce εa, HasTypeR T Γ f tf ef ∧ Peel tf args.length ss res ce ∧
        HasExprsR T Γ args ts εa ∧ FlowsAll T.variance ts ss ∧ Flows T.variance res t ∧
        (ef.join (ce.join εa)).le ε = true :=
  HasTypeR.inv_app_aux hT hΓ h (h.solved hT hΓ) f args rfl

/-- `HasTypeR.inv_letIn` with the term a variable. -/
theorem HasTypeR.inv_letIn_aux (hT : T.WF) (hΓ : CtxOk Γ) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hsol : t.Solved) :
    ∀ x rhs body, e = .letIn x rhs body →
      ∃ t1 tb eb, HasTypeR T Γ rhs t1 .pure ∧ HasTypeR T ((x, .local t1) :: Γ) body tb eb ∧
        Flows T.variance tb t ∧ eb.le ε = true :=
  match h with
  | .letIn _ _ _ _ t1 tb eb hr hb => fun x rhs body hx => by
    cases hx
    exact ⟨t1, tb, eb, hr, hb, Flows.refl_of_ok _ hsol, Eff.le_refl _⟩
  | .sub _ _ t0 t' ε0 ε' he hf hs' hε => fun x rhs body hx => by
    obtain ⟨t1, tb, eb, hr, hb, hfl, hle⟩ :=
      HasTypeR.inv_letIn_aux hT hΓ he (he.solved hT hΓ) x rhs body hx
    exact ⟨t1, tb, eb, hr, hb, Flows.trans hfl hf, Eff.le_trans hle hε⟩
  | .var .. | .int .. | .bool .. | .str .. | .unit .. | .lam .. | .app .. | .ite .. | .tup ..
    | .notE .. | .doB .. | .ctor .. | .matchE .. => fun _ _ _ hx => by cases hx

/-- spec §5.2.1: the right-hand side of a `let … in` is pure, the body sees the variable at its
type. -/
theorem HasTypeR.inv_letIn (hT : T.WF) (hΓ : CtxOk Γ)
    {x : String} {rhs body : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ (.letIn x rhs body) t ε) :
    ∃ t1 tb eb, HasTypeR T Γ rhs t1 .pure ∧ HasTypeR T ((x, .local t1) :: Γ) body tb eb ∧
        Flows T.variance tb t ∧ eb.le ε = true :=
  HasTypeR.inv_letIn_aux hT hΓ h (h.solved hT hΓ) x rhs body rfl

/-- `HasTypeR.inv_ite` with the term a variable. -/
theorem HasTypeR.inv_ite_aux (hT : T.WF) (hΓ : CtxOk Γ) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hsol : t.Solved) :
    ∀ c a b, e = .ite c a b →
      ∃ ec ea eb ta tb r, HasTypeR T Γ c .bool ec ∧ HasTypeR T Γ a ta ea ∧ HasTypeR T Γ b tb eb ∧
        r.Solved ∧ Join T.variance ta tb r ∧ Flows T.variance r t ∧
        (ec.join (ea.join eb)).le ε = true :=
  match h with
  | .ite _ _ _ _ ec ea eb ta tb r hc ha hb hr hj => fun c a b hx => by
    cases hx
    exact ⟨ec, ea, eb, ta, tb, r, hc, ha, hb, hr, hj, Flows.refl_of_ok _ hsol, Eff.le_refl _⟩
  | .sub _ _ t0 t' ε0 ε' he hf hs' hε => fun c a b hx => by
    obtain ⟨ec, ea, eb, ta, tb, r, h1, h2, h3, h4, h5, h6, h7⟩ :=
      HasTypeR.inv_ite_aux hT hΓ he (he.solved hT hΓ) c a b hx
    exact ⟨ec, ea, eb, ta, tb, r, h1, h2, h3, h4, h5, Flows.trans h6 hf,
      Eff.le_trans h7 hε⟩
  | .var .. | .int .. | .bool .. | .str .. | .unit .. | .lam .. | .app .. | .letIn .. | .tup ..
    | .notE .. | .doB .. | .ctor .. | .matchE .. => fun _ _ _ hx => by cases hx

/-- spec §7 rules 2, 5: a `Bool` condition and two branches joined at a solved type. -/
theorem HasTypeR.inv_ite (hT : T.WF) (hΓ : CtxOk Γ) {c a b : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ (.ite c a b) t ε) :
    ∃ ec ea eb ta tb r, HasTypeR T Γ c .bool ec ∧ HasTypeR T Γ a ta ea ∧ HasTypeR T Γ b tb eb ∧
        r.Solved ∧ Join T.variance ta tb r ∧ Flows T.variance r t ∧
        (ec.join (ea.join eb)).le ε = true :=
  HasTypeR.inv_ite_aux hT hΓ h (h.solved hT hΓ) c a b rfl

/-- `HasTypeR.inv_tup` with the term a variable. -/
theorem HasTypeR.inv_tup_aux (hT : T.WF) (hΓ : CtxOk Γ) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hsol : t.Solved) :
    ∀ es, e = .tup es →
      ∃ ts ε0, HasExprsR T Γ es ts ε0 ∧ Flows T.variance (.tup ts) t ∧ ε0.le ε = true :=
  match h with
  | .tup _ _ ts ε0 hes => fun es hx => by
    cases hx
    exact ⟨ts, ε0, hes, Flows.refl_of_ok _ hsol, Eff.le_refl _⟩
  | .sub _ _ t0 t' ε0 ε' he hf hs' hε => fun es hx => by
    obtain ⟨ts, ε1, h1, h2, h3⟩ := HasTypeR.inv_tup_aux hT hΓ he (he.solved hT hΓ) es hx
    exact ⟨ts, ε1, h1, Flows.trans h2 hf, Eff.le_trans h3 hε⟩
  | .var .. | .int .. | .bool .. | .str .. | .unit .. | .lam .. | .app .. | .letIn .. | .ite ..
    | .notE .. | .doB .. | .ctor .. | .matchE .. => fun _ hx => by cases hx

/-- spec §7 rule 12: a tuple is typed pointwise and its tuple type flows into the type. -/
theorem HasTypeR.inv_tup (hT : T.WF) (hΓ : CtxOk Γ) {es : List Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ (.tup es) t ε) :
    ∃ ts ε0, HasExprsR T Γ es ts ε0 ∧ Flows T.variance (.tup ts) t ∧ ε0.le ε = true :=
  HasTypeR.inv_tup_aux hT hΓ h (h.solved hT hΓ) es rfl

/-- `HasTypeR.inv_notE` with the term a variable. -/
theorem HasTypeR.inv_notE_aux (hT : T.WF) (hΓ : CtxOk Γ) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hsol : t.Solved) :
    ∀ a, e = .notE a →
      ∃ ε0, HasTypeR T Γ a .bool ε0 ∧ t = .bool ∧ ε0.le ε = true :=
  match h with
  | .notE _ _ ε0 ha => fun a hx => by
    cases hx
    exact ⟨ε0, ha, rfl, Eff.le_refl _⟩
  | .sub _ _ t0 t' ε0 ε' he hf hs' hε => fun a hx => by
    obtain ⟨ε1, h1, h2, h3⟩ := HasTypeR.inv_notE_aux hT hΓ he (he.solved hT hΓ) a hx
    exact by
      subst h2
      exact ⟨ε1, h1, Flows.bool_inv hf, Eff.le_trans h3 hε⟩
  | .var .. | .int .. | .bool .. | .str .. | .unit .. | .lam .. | .app .. | .letIn .. | .ite ..
    | .tup .. | .doB .. | .ctor .. | .matchE .. => fun _ hx => by cases hx

/-- spec §5.3b: the operand of `!` is a `Bool` and so is the result, through any `sub`. -/
theorem HasTypeR.inv_notE (hT : T.WF) (hΓ : CtxOk Γ) {a : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ (.notE a) t ε) :
    ∃ ε0, HasTypeR T Γ a .bool ε0 ∧ t = .bool ∧ ε0.le ε = true :=
  HasTypeR.inv_notE_aux hT hΓ h (h.solved hT hΓ) a rfl

/-- `HasTypeR.inv_doB` with the term a variable. -/
theorem HasTypeR.inv_doB_aux (hT : T.WF) (hΓ : CtxOk Γ) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hsol : t.Solved) :
    ∀ steps final, e = .doB steps final →
      ∃ Γ' t1 ε₁ ε₂, HasStepsR T Γ steps Γ' ε₁ ∧ HasTypeR T Γ' final t1 ε₂ ∧ Flows T.variance t1 t ∧
        (ε₁.join ε₂).le ε = true :=
  match h with
  | .doB _ Γ' _ _ t1 ε₁ ε₂ hst hfin => fun steps final hx => by
    cases hx
    exact ⟨Γ', t1, ε₁, ε₂, hst, hfin, Flows.refl_of_ok _ hsol, Eff.le_refl _⟩
  | .sub _ _ t0 t' ε0 ε' he hf hs' hε => fun steps final hx => by
    obtain ⟨Γ', t1, ε₁, ε₂, h1, h2, h3, h4⟩ :=
      HasTypeR.inv_doB_aux hT hΓ he (he.solved hT hΓ) steps final hx
    exact ⟨Γ', t1, ε₁, ε₂, h1, h2, Flows.trans h3 hf, Eff.le_trans h4 hε⟩
  | .var .. | .int .. | .bool .. | .str .. | .unit .. | .lam .. | .app .. | .letIn .. | .ite ..
    | .tup .. | .notE .. | .ctor .. | .matchE .. => fun _ _ hx => by cases hx

/-- spec §5.2.1a: the steps are typed in order and the final term under the context they leave. -/
theorem HasTypeR.inv_doB (hT : T.WF) (hΓ : CtxOk Γ)
    {steps : List Step} {final : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ (.doB steps final) t ε) :
    ∃ Γ' t1 ε₁ ε₂, HasStepsR T Γ steps Γ' ε₁ ∧ HasTypeR T Γ' final t1 ε₂ ∧ Flows T.variance t1 t ∧
        (ε₁.join ε₂).le ε = true :=
  HasTypeR.inv_doB_aux hT hΓ h (h.solved hT hΓ) steps final rfl

/-- `HasTypeR.inv_ctor` with the term a variable. -/
theorem HasTypeR.inv_ctor_aux (hT : T.WF) (hΓ : CtxOk Γ) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hsol : t.Solved) :
    ∀ c, e = .ctor c →
      ∃ ci ms, T.ctor? c = some ci ∧ ms.length = ci.nparams ∧ (∀ u ∈ ms, u.Solved) ∧
        Flows T.variance (ci.scheme.inst ms) t :=
  match h with
  | .ctor _ _ ci ms hc hl hms => fun c hx => by
    cases hx
    exact ⟨ci, ms, hc, hl, hms, Flows.refl_of_ok _ hsol⟩
  | .sub _ _ t0 t' ε0 ε' he hf hs' hε => fun c hx => by
    obtain ⟨ci, ms, h1, h2, h3, h4⟩ := HasTypeR.inv_ctor_aux hT hΓ he (he.solved hT hΓ) c hx
    exact ⟨ci, ms, h1, h2, h3, Flows.trans h4 hf⟩
  | .var .. | .int .. | .bool .. | .str .. | .unit .. | .lam .. | .app .. | .letIn .. | .ite ..
    | .tup .. | .notE .. | .doB .. | .matchE .. => fun _ hx => by cases hx

/-- spec §7 rule 7: a constructor is typed at its scheme at some solved arguments, which flows into
the type. -/
theorem HasTypeR.inv_ctor (hT : T.WF) (hΓ : CtxOk Γ) {c : String} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ (.ctor c) t ε) :
    ∃ ci ms, T.ctor? c = some ci ∧ ms.length = ci.nparams ∧ (∀ u ∈ ms, u.Solved) ∧
        Flows T.variance (ci.scheme.inst ms) t :=
  HasTypeR.inv_ctor_aux hT hΓ h (h.solved hT hΓ) c rfl

/-- `HasTypeR.inv_matchE` with the term a variable. -/
theorem HasTypeR.inv_matchE_aux (hT : T.WF) (hΓ : CtxOk Γ) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hsol : t.Solved) :
    ∀ scrut arms, e = .matchE scrut arms →
      ∃ ts es r ea, HasTypeR T Γ scrut ts es ∧ arms ≠ [] ∧ r.Solved ∧
        ArmsTyR T Γ ts arms none .pure r ea ∧ Flows T.variance r t ∧ (es.join ea).le ε = true :=
  match h with
  | .matchE _ _ _ ts es r ea hsc hne hr ha => fun scrut arms hx => by
    cases hx
    exact ⟨ts, es, r, ea, hsc, hne, hr, ha, Flows.refl_of_ok _ hsol, Eff.le_refl _⟩
  | .sub _ _ t0 t' ε0 ε' he hf hs' hε => fun scrut arms hx => by
    obtain ⟨ts, es, r, ea, h1, h2, h3, h4, h5, h6⟩ :=
      HasTypeR.inv_matchE_aux hT hΓ he (he.solved hT hΓ) scrut arms hx
    exact ⟨ts, es, r, ea, h1, h2, h3, h4, Flows.trans h5 hf, Eff.le_trans h6 hε⟩
  | .var .. | .int .. | .bool .. | .str .. | .unit .. | .lam .. | .app .. | .letIn .. | .ite ..
    | .tup .. | .notE .. | .doB .. | .ctor .. => fun _ _ hx => by cases hx

/-- spec §5.5, §7 rules 5, 8: a `match` is typed by its scrutinee and its fold of branches. -/
theorem HasTypeR.inv_matchE (hT : T.WF) (hΓ : CtxOk Γ)
    {scrut : Expr} {arms : List (Pat × Expr)} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ (.matchE scrut arms) t ε) :
    ∃ ts es r ea, HasTypeR T Γ scrut ts es ∧ arms ≠ [] ∧ r.Solved ∧
        ArmsTyR T Γ ts arms none .pure r ea ∧ Flows T.variance r t ∧ (es.join ea).le ε = true :=
  HasTypeR.inv_matchE_aux hT hΓ h (h.solved hT hΓ) scrut arms rfl

/-! ### Constructor applications -/

/-- A constructor applied to exactly its fields' worth of terms is typed as the declared type at
some solved arguments, with the terms flowing into the fields at them. -/
theorem HasTypeR.inv_ctorApp (hT : T.WF) (hΓ : CtxOk Γ) {c : String} {vs : List Expr}
    {ci : CtorInfo} {t : Ty} {ε : Eff} (h : HasTypeR T Γ (.app (.ctor c) vs) t ε)
    (hc : T.ctor? c = some ci) (hne : ci.fields.isEmpty = false)
    (hl : ci.fields.length = vs.length) :
    ∃ ms us εa, ms.length = ci.nparams ∧ (∀ m ∈ ms, m.Solved) ∧ HasExprsR T Γ vs us εa ∧
      FlowsAll T.variance us (ci.fields.map (·.inst ms)) ∧
      Flows T.variance (.adt ci.ty ms) t ∧ εa.le ε = true := by
  obtain ⟨tf, ef, us, ss, res, ce, εa, hf, hp, ha, hfl, hres, hle⟩ := h.inv_app hT hΓ
  obtain ⟨ci', ms, hc', hlen, hms, hflow⟩ := hf.inv_ctor hT hΓ
  rw [hc] at hc'
  cases hc'
  have hA : (ci.scheme.inst ms).Solved := Ty.inst_ok hlen hms _ (hT.ctor_scheme hc).ok
  have hsh := ci.scheme_inst_arr hlen hne
  rw [hsh] at hflow hA
  obtain ⟨ss', r', ε', hpeel, hfa, hfr, hfe⟩ :=
    Peel.of_flows hflow hA (hf.solved hT hΓ) hp
  have hex := Peel.exact (ci.fields.map (·.inst ms)) (.adt ci.ty ms) .pure
  rw [List.length_map, hl] at hex
  obtain ⟨h1, h2, -⟩ := Peel.det hex hpeel
  subst h1 h2
  refine ⟨ms, us, εa, hlen, hms, ha, FlowsAll.trans hfl hfa, Flows.trans hfr hres, ?_⟩
  exact Eff.le_trans (Eff.le_trans (Eff.le_join_right ce εa) (Eff.le_join_right ef _)) hle

/-! ### Canonical forms -/

/-- Every value variable (a `fn`, or the prelude's `print_str`) is bound at arrow instances: the
premise of a canonical-form lemma that excludes a function from a base type. `RtEnv.Ok` (2d-5b)
supplies it. -/
def ValVarsArr (E : RtEnv) (Γ : Ctx) : Prop :=
  ∀ x, ((E.fn? x).isSome || E.isPrint x) = true →
    ∀ b t, Γ.lookup x = some b → b.Inst t → t.isArr = true

variable {E : RtEnv}

/-- A value of type `Bool` is a boolean literal. -/
theorem HasTypeR.canon_bool (hT : T.WF) (hΓ : CtxOk Γ) (hE : E.tab = T) (hV : ValVarsArr E Γ)
    {v : Expr} {ε : Eff} (hv : v.isVal E = true) (h : HasTypeR T Γ v .bool ε) :
    ∃ b, v = .bool b := by
  cases v with
  | var x =>
    obtain ⟨b, t0, hl, hi, hfl⟩ := h.inv_var hT hΓ
    obtain rfl := Flows.to_bool hfl
    have hx : ((E.fn? x).isSome || E.isPrint x) = true := by simpa [Expr.isVal] using hv
    have := hV x hx b _ hl hi
    simp [Ty.isArr] at this
  | int n => cases h.inv_int
  | bool b => exact ⟨b, rfl⟩
  | str s => cases h.inv_str
  | unit => cases h.inv_unit
  | lam x ann body =>
    obtain ⟨pt, tb, eb, -, -, hfl⟩ := h.inv_lam hT hΓ
    obtain ⟨ps, r, e, hm⟩ := mkArr_arr [pt] tb eb
    rw [hm] at hfl
    cases Flows.to_bool hfl
  | ctor c =>
    obtain ⟨ci, ms, hc, hl, hms, hfl⟩ := h.inv_ctor hT hΓ
    have := Flows.to_bool hfl
    by_cases he : ci.fields.isEmpty = true
    · rw [ci.scheme_inst_adt hl he] at this
      cases this
    · rw [ci.scheme_inst_arr hl (by simpa using he)] at this
      cases this
  | tup es =>
    obtain ⟨ts, ε0, -, hfl, -⟩ := h.inv_tup hT hΓ
    cases Flows.to_bool hfl
  | app f args =>
    obtain ⟨c, ci, rfl, hc, he, hl, hvs⟩ := (Expr.isVal_app E f args).mp hv
    rw [hE] at hc
    obtain ⟨ms, us, εa, -, -, -, -, hfl, -⟩ := h.inv_ctorApp hT hΓ hc he hl
    cases Flows.to_bool hfl
  | _ => simp [Expr.isVal] at hv

/-- A value of type `String` is a string literal. -/
theorem HasTypeR.canon_str (hT : T.WF) (hΓ : CtxOk Γ) (hE : E.tab = T) (hV : ValVarsArr E Γ)
    {v : Expr} {ε : Eff} (hv : v.isVal E = true) (h : HasTypeR T Γ v .str ε) :
    ∃ s, v = .str s := by
  cases v with
  | var x =>
    obtain ⟨b, t0, hl, hi, hfl⟩ := h.inv_var hT hΓ
    obtain rfl := Flows.to_str hfl
    have hx : ((E.fn? x).isSome || E.isPrint x) = true := by simpa [Expr.isVal] using hv
    have := hV x hx b _ hl hi
    simp [Ty.isArr] at this
  | int n => cases h.inv_int
  | bool b => cases h.inv_bool
  | str s => exact ⟨s, rfl⟩
  | unit => cases h.inv_unit
  | lam x ann body =>
    obtain ⟨pt, tb, eb, -, -, hfl⟩ := h.inv_lam hT hΓ
    obtain ⟨ps, r, e, hm⟩ := mkArr_arr [pt] tb eb
    rw [hm] at hfl
    cases Flows.to_str hfl
  | ctor c =>
    obtain ⟨ci, ms, hc, hl, hms, hfl⟩ := h.inv_ctor hT hΓ
    have := Flows.to_str hfl
    by_cases he : ci.fields.isEmpty = true
    · rw [ci.scheme_inst_adt hl he] at this
      cases this
    · rw [ci.scheme_inst_arr hl (by simpa using he)] at this
      cases this
  | tup es =>
    obtain ⟨ts, ε0, -, hfl, -⟩ := h.inv_tup hT hΓ
    cases Flows.to_str hfl
  | app f args =>
    obtain ⟨c, ci, rfl, hc, he, hl, hvs⟩ := (Expr.isVal_app E f args).mp hv
    rw [hE] at hc
    obtain ⟨ms, us, εa, -, -, -, -, hfl, -⟩ := h.inv_ctorApp hT hΓ hc he hl
    cases Flows.to_str hfl
  | _ => simp [Expr.isVal] at hv

/-- A callee value, one whose type takes `n` arguments, is a function value: `Expr.arity?` finds
its arity. (A nullary constructor's type is a declared type, which `Peel` rejects.) -/
theorem HasTypeR.canon_fun (hT : T.WF) (hΓ : CtxOk Γ) (hE : E.tab = T) {v : Expr} {t : Ty}
    {ε : Eff} (hv : v.isVal E = true) (h : HasTypeR T Γ v t ε) {n : Nat} {ss : List Ty} {r : Ty}
    {e' : Eff} (hp : Peel t n ss r e') : (v.arity? E).isSome = true := by
  cases v with
  | var x =>
    have hx : ((E.fn? x).isSome || E.isPrint x) = true := by simpa [Expr.isVal] using hv
    simp only [Expr.arity?]
    cases hf : E.fn? x with
    | some pb => rfl
    | none =>
      simp [hf] at hx
      simp [hx]
  | int n => cases h.inv_int; cases hp
  | bool b => cases h.inv_bool; cases hp
  | str s => cases h.inv_str; cases hp
  | unit => cases h.inv_unit; cases hp
  | lam x ann body => rfl
  | ctor c =>
    obtain ⟨ci, ms, hc, hl, hms, hfl⟩ := h.inv_ctor hT hΓ
    rw [← hE] at hc
    simp only [Expr.arity?, hc]
    by_cases he : ci.fields.isEmpty = true
    · rw [ci.scheme_inst_adt hl he] at hfl
      obtain ⟨bs, rfl, -⟩ := Flows.adt_inv hfl
      cases hp
    · simp [he]
  | tup es =>
    obtain ⟨ts, ε0, -, hfl, -⟩ := h.inv_tup hT hΓ
    obtain ⟨bs, rfl, -⟩ := Flows.tup_inv hfl
    cases hp
  | app f args =>
    obtain ⟨c, ci, rfl, hc, he, hl, hvs⟩ := (Expr.isVal_app E f args).mp hv
    rw [hE] at hc
    obtain ⟨ms, us, εa, -, -, -, -, hfl, -⟩ := h.inv_ctorApp hT hΓ hc he hl
    obtain ⟨bs, rfl, -⟩ := Flows.adt_inv hfl
    cases hp
  | _ => simp [Expr.isVal] at hv

/-! ### Values are pure -/

mutual
/-- A value typed at an effect is typed pure at the same type. (The effect is not an accident of
the term: `P(1, 2)` through a constructor arrow `sub`'d to `!{IO}` has effect `io`, though it is a
value.) A constructor applied to values is rebuilt from the constructor's own pure arrow. -/
theorem HasTypeR.val_pure (hT : T.WF) (hΓ : CtxOk Γ) (hE : E.tab = T) :
    ∀ (v : Expr) {t : Ty} {ε : Eff}, v.isVal E = true → HasTypeR T Γ v t ε →
      HasTypeR T Γ v t .pure
  | .var x, t, ε, hv, h => by
    obtain ⟨b, t0, hl, hi, hfl⟩ := h.inv_var hT hΓ
    exact .sub _ _ t0 t .pure .pure (.var _ x b t0 hl hi) hfl (h.solved hT hΓ) (Eff.le_refl _)
  | .int n, t, ε, hv, h => by
    obtain rfl := h.inv_int
    exact .int _ n
  | .bool b, t, ε, hv, h => by
    obtain rfl := h.inv_bool
    exact .bool _ b
  | .str s, t, ε, hv, h => by
    obtain rfl := h.inv_str
    exact .str _ s
  | .unit, t, ε, hv, h => by
    obtain rfl := h.inv_unit
    exact .unit _
  | .lam x ann body, t, ε, hv, h => by
    obtain ⟨pt, tb, eb, hp, hb, hfl⟩ := h.inv_lam hT hΓ
    exact .sub _ _ _ t .pure .pure (.lam _ x ann body pt tb eb hp hb) hfl (h.solved hT hΓ)
      (Eff.le_refl _)
  | .ctor c, t, ε, hv, h => by
    obtain ⟨ci, ms, hc, hl, hms, hfl⟩ := h.inv_ctor hT hΓ
    exact .sub _ _ _ t .pure .pure (.ctor _ c ci ms hc hl hms) hfl (h.solved hT hΓ)
      (Eff.le_refl _)
  | .tup es, t, ε, hv, h => by
    obtain ⟨ts, ε0, hes, hfl, -⟩ := h.inv_tup hT hΓ
    exact .sub _ _ _ t .pure .pure
      (.tup _ es ts .pure (HasExprsR.vals_pure hT hΓ hE es (by simpa [Expr.isVal] using hv) hes))
      hfl (h.solved hT hΓ) (Eff.le_refl _)
  | .app f args, t, ε, hv, h => by
    obtain ⟨c, ci, rfl, hc, he, hl, hvs⟩ := (Expr.isVal_app E f args).mp hv
    rw [hE] at hc
    obtain ⟨ms, us, εa, hlen, hms, ha, hfa, hfl, -⟩ := h.inv_ctorApp hT hΓ hc he hl
    have hpeel : Peel (ci.scheme.inst ms) args.length (ci.fields.map (·.inst ms))
        (.adt ci.ty ms) .pure := by
      rw [ci.scheme_inst_arr hlen he, ← hl, ← List.length_map (f := fun x => x.inst ms)]
      exact Peel.exact _ _ _
    exact .sub _ _ _ t .pure .pure
      (.app _ (.ctor c) args (ci.scheme.inst ms) .pure us _ (.adt ci.ty ms) .pure .pure
        (.ctor _ c ci ms hc hlen hms) hpeel (HasExprsR.vals_pure hT hΓ hE args hvs ha) hfa)
      hfl (h.solved hT hΓ) (Eff.le_refl _)
  | .letIn .., _, _, hv, _ => by simp [Expr.isVal] at hv
  | .ite .., _, _, hv, _ => by simp [Expr.isVal] at hv
  | .notE .., _, _, hv, _ => by simp [Expr.isVal] at hv
  | .doB .., _, _, hv, _ => by simp [Expr.isVal] at hv
  | .matchE .., _, _, hv, _ => by simp [Expr.isVal] at hv

/-- `HasTypeR.val_pure` for a list of values. -/
theorem HasExprsR.vals_pure (hT : T.WF) (hΓ : CtxOk Γ) (hE : E.tab = T) :
    ∀ (es : List Expr) {ts : List Ty} {ε : Eff}, Expr.isValList E es = true →
      HasExprsR T Γ es ts ε → HasExprsR T Γ es ts .pure
  | [], ts, ε, hv, h => by
    cases h
    exact .nil _
  | e :: es, ts, ε, hv, h => by
    simp only [Expr.isValList, Bool.and_eq_true] at hv
    cases h with
    | cons _ _ _ t ts' ε₁ ε₂ he hes =>
      exact .cons _ _ _ t ts' .pure .pure (HasTypeR.val_pure hT hΓ hE e hv.1 he)
        (HasExprsR.vals_pure hT hΓ hE es hv.2 hes)
end

/-! ### Arms -/

/-- The fold of a `match`'s branches gives each branch its own typing: its pattern, its body under
the pattern's bindings, with a type that flows into the result and an effect below the match's.
(`acc` is the type so far, which flows into the result too; none before the first branch.) -/
theorem ArmsTyR.arm_inv (hT : T.WF) (hΓ : CtxOk Γ) {ts : Ty} {arms : List (Pat × Expr)}
    {acc : Option Ty} {eff : Eff} {r : Ty} {ε : Eff} (h : ArmsTyR T Γ ts arms acc eff r ε)
    (hts : ts.Solved) (hacc : ∀ a, acc = some a → a.Solved) :
    (∀ a, acc = some a → Flows T.variance a r) ∧ eff.le ε = true ∧
      ∀ pe ∈ arms, ∃ bs t ef, PatOk T pe.1 ts bs ∧ pe.1.vars.Nodup ∧
        HasTypeR T (bindParams Γ bs) pe.2 t ef ∧ Flows T.variance t r ∧ ef.le ε = true :=
  match h with
  | .nil _ ts r ε => by
    refine ⟨fun a ha => ?_, Eff.le_refl _, fun pe hpe => by simp at hpe⟩
    cases ha
    exact Flows.refl_of_ok _ (hacc _ rfl)
  | .first _ ts p e arms eff r ε bs t ef hp hnd hb ha => by
    obtain ⟨hfl, hle, harms⟩ := ha.arm_inv hT hΓ hts (fun a ha' => by
      cases ha'
      exact hb.solved hT (hΓ.bindParams bs (hp.solved hT hts)))
    refine ⟨fun a ha => (by cases ha), Eff.le_trans (Eff.le_join_left eff ef) hle, ?_⟩
    intro pe hpe
    rcases List.mem_cons.mp hpe with rfl | hpe
    · exact ⟨bs, t, ef, hp, hnd, hb, hfl t rfl, Eff.le_trans (Eff.le_join_right eff ef) hle⟩
    · exact harms pe hpe
  | .next _ ts p e arms a eff r ε bs t a' ef hp hnd hb hs hj ha => by
    obtain ⟨hfl, hle, harms⟩ := ha.arm_inv hT hΓ hts (fun x hx => by cases hx; exact hs)
    obtain ⟨hl1, hl2⟩ : Flows T.variance a a' ∧ Flows T.variance t a' := by
      cases hj with
      | mk h1 h2 => exact ⟨h1, h2⟩
    refine ⟨fun x hx => (by cases hx; exact Flows.trans hl1 (hfl a' rfl)),
      Eff.le_trans (Eff.le_join_left eff ef) hle, ?_⟩
    intro pe hpe
    rcases List.mem_cons.mp hpe with rfl | hpe
    · exact ⟨bs, t, ef, hp, hnd, hb, Flows.trans hl2 (hfl a' rfl),
        Eff.le_trans (Eff.le_join_right eff ef) hle⟩
    · exact harms pe hpe

/-- The branch a `match` step picks is one of the arms, and its pattern matches; the bindings.
That no earlier arm matches is not stated. -/
theorem Expr.arm_of_findSome {s : Expr} {arms : List (Pat × Expr)} {e' : Expr}
    (h : (arms.findSome? fun (p, b) => (p.bind s).map b.subst) = some e') :
    ∃ p b σ, (p, b) ∈ arms ∧ p.bind s = some σ ∧ e' = b.subst σ := by
  obtain ⟨⟨p, b⟩, hm, hs⟩ := List.exists_of_findSome?_eq_some h
  obtain ⟨σ, hσ, rfl⟩ := Option.map_eq_some_iff.mp hs
  exact ⟨p, b, σ, hm, hσ, rfl⟩

/-! ### A match binds typed values -/

/-- Flowing pointwise into the fields at two arguments, from a flow of the declared types. -/
theorem FlowsAll.of_forall_map {V : VTab} {g g' : Ty → Ty} :
    ∀ (fs : List Ty), (∀ f ∈ fs, Flows V (g f) (g' f)) → FlowsAll V (fs.map g) (fs.map g')
  | [], _ => .nil
  | f :: fs, h =>
    .cons _ _ _ _ (h f (List.mem_cons_self ..))
      (FlowsAll.of_forall_map fs fun f hf => h f (List.mem_cons_of_mem _ hf))

mutual
/-- A pattern that binds a value binds a pure value at each type the pattern gives its variable:
the value is typed at a type that flows into the pattern's, and a constructor's fields flow by the
table's variances (`Table.FieldsFlow`). -/
theorem PatOk.bind_all2 (hT : T.WF) (hΓ : CtxOk Γ) (hFF : T.FieldsFlow) (hE : E.tab = T)
    {p : Pat} {t : Ty} {bs : List (String × Ty)} (h : PatOk T p t bs) :
    ∀ (v : Expr) (σ : List (String × Expr)) (ε : Eff), v.isVal E = true → HasTypeR T Γ v t ε →
      p.bind v = some σ → All2 (fun q u => HasTypeR T Γ q.2 u.2 .pure) σ bs :=
  match h with
  | .wild _ => fun v σ ε hv hty hb => by
    simp only [Pat.bind, Option.some.injEq] at hb
    subst hb
    exact .nil
  | .var x _ => fun v σ ε hv hty hb => by
    simp only [Pat.bind, Option.some.injEq] at hb
    subst hb
    exact .cons (HasTypeR.val_pure hT hΓ hE v hv hty) .nil
  | .int n _ _ => fun v σ ε hv hty hb => by
    cases v <;> simp [Pat.bind] at hb
    obtain ⟨-, rfl⟩ := hb
    exact .nil
  | .bool b _ _ => fun v σ ε hv hty hb => by
    cases v <;> simp [Pat.bind] at hb
    obtain ⟨-, rfl⟩ := hb
    exact .nil
  | .str s _ _ => fun v σ ε hv hty hb => by
    cases v <;> simp [Pat.bind] at hb
    obtain ⟨-, rfl⟩ := hb
    exact .nil
  | .unit _ _ => fun v σ ε hv hty hb => by
    cases v <;> simp [Pat.bind] at hb
    subst hb
    exact .nil
  | .tup ps _ ms bs hms hf hps => fun v σ ε hv hty hb => by
    cases v <;> simp [Pat.bind] at hb
    rename_i vs
    obtain ⟨us, ε0, hes, hfl, -⟩ := hty.inv_tup hT hΓ
    obtain ⟨bs', hbs, hfa⟩ := Flows.tup_inv (Flows.trans hfl hf)
    cases hbs
    exact hps.bindList_all2 hT hΓ hFF hE hms _ _ σ ε0 (by simpa [Expr.isVal] using hv) hes hfa hb
  | .ctor c ps _ ci ms bs hc hl hl2 hms hf hps => fun v σ ε hv hty hb => by
    cases ps with
    | nil =>
      cases v with
      | ctor d =>
        simp [Pat.bind] at hb
        obtain ⟨-, rfl⟩ := hb
        have hbs : bs = [] := List.map_eq_nil_iff (f := fun q : String × Ty => q.1) |>.mp
          (by simpa [Pat.varsList] using hps.vars_eq)
        subst hbs
        exact .nil
      | app f vs => cases f <;> simp [Pat.bind] at hb
      | _ => simp [Pat.bind] at hb
    | cons p0 ps0 =>
      cases v with
      | app f vs =>
        cases f with
        | ctor d =>
          simp [Pat.bind] at hb
          obtain ⟨rfl, hb⟩ := hb
          obtain ⟨d', ci0, hd, hc0, he, hl0, hvs⟩ := (Expr.isVal_app E _ _).mp hv
          cases hd
          rw [hE, hc] at hc0
          have hci : ci0 = ci := (Option.some.inj hc0).symm
          rw [hci] at he hl0
          obtain ⟨ms', us, εa, hlen', hms', ha, hfa, hfl, -⟩ :=
            hty.inv_ctorApp hT hΓ hc he hl0
          have hfl2 := Flows.trans hfl hf
          have hfa2 : FlowsAll T.variance (ci.fields.map (·.inst ms'))
              (ci.fields.map (·.inst ms)) :=
            FlowsAll.of_forall_map _ (hFF _ _ hc ms' ms hlen' hfl2)
          refine hps.bindList_all2 hT hΓ hFF hE ?_ _ _ σ εa hvs ha (FlowsAll.trans hfa hfa2) hb
          intro u hu
          obtain ⟨f, hf', rfl⟩ := List.mem_map.mp hu
          exact Ty.inst_ok hl2 hms _
            (hT.fields ci (List.mem_of_find?_eq_some hc) f hf').ok
        | _ => simp [Pat.bind] at hb
      | _ => simp [Pat.bind] at hb

/-- `PatOk.bind_all2` for a list of patterns and the values matched against their types. -/
theorem PatsOk.bindList_all2 (hT : T.WF) (hΓ : CtxOk Γ) (hFF : T.FieldsFlow) (hE : E.tab = T)
    {ps : List Pat} {ts : List Ty} {bs : List (String × Ty)} (h : PatsOk T ps ts bs)
    (hts : ∀ u ∈ ts, u.Solved) :
    ∀ (vs : List Expr) (us : List Ty) (σ : List (String × Expr)) (ε : Eff),
      Expr.isValList E vs = true → HasExprsR T Γ vs us ε → FlowsAll T.variance us ts →
      Pat.bindList ps vs = some σ → All2 (fun q u => HasTypeR T Γ q.2 u.2 .pure) σ bs :=
  match h with
  | .nil => fun vs us σ ε hv hes hfa hb => by
    cases vs <;> simp [Pat.bindList] at hb
    subst hb
    exact .nil
  | .cons p ps t ts b bs hp hps => fun vs us σ ε hv hes hfa hb => by
    cases vs with
    | nil => simp [Pat.bindList] at hb
    | cons v vs =>
      simp only [Pat.bindList] at hb
      simp only [Expr.isValList, Bool.and_eq_true] at hv
      cases hpb : p.bind v with
      | none => simp [hpb] at hb
      | some b' =>
        simp only [hpb, Option.map_eq_some_iff] at hb
        obtain ⟨σ2, h2, rfl⟩ := hb
        cases hes with
        | cons _ _ _ u us' ε₁ ε₂ he hes' =>
          cases hfa with
          | cons _ _ _ _ hu hfa' =>
            have hpure := HasTypeR.val_pure hT hΓ hE v hv.1 he
            have hpt : HasTypeR T Γ v t .pure :=
              .sub _ _ u t .pure .pure hpure hu (hts t (List.mem_cons_self ..)) (Eff.le_refl _)
            exact All2.append (hp.bind_all2 hT hΓ hFF hE v b' .pure hv.1 hpt hpb)
              (hps.bindList_all2 hT hΓ hFF hE (fun w hw => hts w (List.mem_cons_of_mem _ hw))
                vs us' σ2 ε₂ hv.2 hes' hfa' h2)
end

/-- A pattern that binds a value binds the pattern's variables, in order, to pure values at the
types the pattern gives them. -/
theorem PatOk.bind_typed (hT : T.WF) (hΓ : CtxOk Γ) (hFF : T.FieldsFlow) (hE : E.tab = T)
    {p : Pat} {t : Ty} {bs : List (String × Ty)} (h : PatOk T p t bs) {v : Expr}
    {σ : List (String × Expr)} {ε : Eff} (hv : v.isVal E = true) (hty : HasTypeR T Γ v t ε)
    (hb : p.bind v = some σ) :
    σ.map (·.1) = bs.map (·.1) ∧ All2 (fun q u => HasTypeR T Γ q.2 u.2 .pure) σ bs :=
  ⟨by rw [Pat.bind_names p v σ hb, h.vars_eq], h.bind_all2 hT hΓ hFF hE v σ ε hv hty hb⟩

/-- `PatOk.bind_typed` for a list of patterns. -/
theorem PatsOk.bindList_typed (hT : T.WF) (hΓ : CtxOk Γ) (hFF : T.FieldsFlow) (hE : E.tab = T)
    {ps : List Pat} {ts : List Ty} {bs : List (String × Ty)} (h : PatsOk T ps ts bs)
    (hts : ∀ u ∈ ts, u.Solved) {vs : List Expr} {us : List Ty} {σ : List (String × Expr)}
    {ε : Eff} (hv : Expr.isValList E vs = true) (hes : HasExprsR T Γ vs us ε)
    (hfa : FlowsAll T.variance us ts) (hb : Pat.bindList ps vs = some σ) :
    σ.map (·.1) = bs.map (·.1) ∧ All2 (fun q u => HasTypeR T Γ q.2 u.2 .pure) σ bs :=
  ⟨by rw [Pat.bindList_names ps vs σ hb, h.vars_eq],
    h.bindList_all2 hT hΓ hFF hE hts vs us σ ε hv hes hfa hb⟩

/-! ### Substituting a match's bindings -/

/-- A name that no entry has is not found. -/
theorem lookup_eq_none_of_forall {β : Type} :
    ∀ (l : List (String × β)) (y : String), (∀ p ∈ l, p.1 ≠ y) → l.lookup y = none
  | [], _, _ => rfl
  | p :: l, y, h => by
    rw [List.lookup_cons, show (y == p.1) = false by
      simpa using fun e => h p (List.mem_cons_self ..) e.symm]
    exact lookup_eq_none_of_forall l y fun q hq => h q (List.mem_cons_of_mem _ hq)

/-- Values and types related pointwise under the same distinct names: `Pat.bind` makes `σ` and
`bindParams` binds the reversed `bs`, and with no name twice the two lookups agree: a name found
in one is found in the other, at related entries; a name missing from one is missing from the
other. -/
theorem lookup_all2_reverse {R : String × Expr → String × Ty → Prop} :
    ∀ {σ : List (String × Expr)} {bs : List (String × Ty)}, All2 R σ bs →
      σ.map (·.1) = bs.map (·.1) → (bs.map (·.1)).Nodup → ∀ y,
      (σ.lookup y = none ∧ bs.reverse.lookup y = none) ∨
      ∃ q u, σ.lookup y = some q.2 ∧ bs.reverse.lookup y = some u.2 ∧ R q u
  | _, _, .nil, _, _, y => Or.inl ⟨rfl, rfl⟩
  | _, _, .cons (a := q) (b := u) (as := σ') (bs := bs') h hs, hn, hnd, y => by
    simp only [List.map_cons, List.cons.injEq] at hn
    obtain ⟨hq, hn'⟩ := hn
    rw [List.map_cons, List.nodup_cons] at hnd
    have e2 : (u :: bs').reverse.lookup y = (bs'.reverse.lookup y).or ([u].lookup y) := by
      rw [List.reverse_cons, List.lookup_append]
    have e1 : ((q :: σ').lookup y) = if y == q.1 then some q.2 else σ'.lookup y := by
      rw [List.lookup_cons]
      cases y == q.1 <;> rfl
    by_cases hy : y = q.1
    · subst hy
      right
      have hnone : bs'.reverse.lookup q.1 = none :=
        lookup_eq_none_of_forall _ _ fun r hr hrq => hnd.1 (hq ▸ hrq ▸
          List.mem_map_of_mem (List.mem_reverse.mp hr))
      refine ⟨q, u, by rw [e1]; simp, ?_, h⟩
      rw [e2, hnone, hq, lookup_single_eq]
      rfl
    · have hyb : y ≠ u.1 := hq ▸ hy
      have hq' : (y == q.1) = false := by simpa using hy
      have hu : [u].lookup y = none := lookup_single_ne hyb
      rcases lookup_all2_reverse hs hn' hnd.2 y with ⟨h1, h2⟩ | ⟨q', u', h1, h2, hR⟩
      · left
        exact ⟨by rw [e1, hq']; simpa using h1, by rw [e2, h2, hu]; rfl⟩
      · right
        exact ⟨q', u', by rw [e1, hq']; simpa using h1, by rw [e2, h2]; rfl, hR⟩

/-- A branch's body typed under the pattern's bindings is typed with the matched values in: the
values are pure at the types the pattern gives them, the pattern binds each name once (so the
last-wins binding of `bindParams` and the first-wins lookup of `Expr.subst` agree), and the body's
binders do not start with `@`. -/
theorem HasTypeR.substPat {Γg : Ctx} (hg : ∀ p ∈ Γg, noAtName p.1 = false)
    {bs : List (String × Ty)} {σ : List (String × Expr)} {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T (bindParams Γg bs) e t ε) (hσ : σ.map (·.1) = bs.map (·.1))
    (hv : All2 (fun q u => HasTypeR T Γg q.2 u.2 .pure) σ bs) (hnd : (bs.map (·.1)).Nodup)
    (hn : e.BindNoAt = true) : HasTypeR T Γg (e.subst σ) t ε := by
  refine h.subst (P := noAtName) (Γg := Γg)
    ⟨fun y hy b hb => ?_, fun y w hy b u hlk hi => ?_, fun y b hb => ⟨b, hb, Binding.Le.refl b⟩,
      hg⟩ hn
  · rcases lookup_all2_reverse hv hσ hnd y with ⟨-, h2⟩ | ⟨q, u, h1, -, -⟩
    · rw [(lookup_bindParams bs Γg y).2 h2] at hb
      exact ⟨b, hb, Binding.Le.refl _⟩
    · rw [h1] at hy
      cases hy
  · rcases lookup_all2_reverse hv hσ hnd y with ⟨h1, -⟩ | ⟨q, u', h1, h2, hR⟩
    · rw [h1] at hy
      cases hy
    · rw [h1] at hy
      cases hy
      rw [(lookup_bindParams bs Γg y).1 u'.2 h2] at hlk
      cases hlk
      cases hi
      exact hR

/-! ### Examples -/

/-- The constructor `P` of two `Int` fields, at the empty argument list: its scheme is the pure
arrow `Int -> Int -> P`. -/
theorem ex_P_scheme (ci : CtorInfo) (hn : ci.nparams = 0) (hf : ci.fields = [.int, .int])
    (hty : ci.ty = "P") : ci.scheme.inst [] = .arr [.int, .int] (.adt "P" []) .pure := by
  have := ci.scheme_inst_arr (ms := []) (by simp [hn]) (by simp [hf])
  rw [this, hf, hty]
  rfl

/-- A value that is not pure by its derivation: `P(1, 2)`, the constructor `sub`'d to the arrow
`Int -> Int -> P !{IO}`, has effect `io`; `HasTypeR.val_pure` re-derives it pure, and
`Expr.step_val_iff` says a step on it is `val`. -/
example (T : Table) (hT : T.WF) (ci : CtorInfo) (hc : T.ctor? "P" = some ci)
    (hn : ci.nparams = 0) (hf : ci.fields = [.int, .int]) (hty : ci.ty = "P") (E : RtEnv)
    (hE : E.tab = T) :
    HasTypeR T [] (.app (.ctor "P") [.int 1, .int 2]) (.adt "P" []) .io ∧
    HasTypeR T [] (.app (.ctor "P") [.int 1, .int 2]) (.adt "P" []) .pure ∧
    (Expr.app (.ctor "P") [.int 1, .int 2]).step E = .val := by
  have hctor : HasTypeR T [] (.ctor "P") (.arr [.int, .int] (.adt "P" []) .pure) .pure :=
    ex_P_scheme ci hn hf hty ▸ .ctor [] "P" ci [] hc hn.symm (by simp)
  have hflow : Flows T.variance (.arr [.int, .int] (.adt "P" []) .pure)
      (.arr [.int, .int] (.adt "P" []) .io) :=
    flows_arr_arr _ _ .pure .io (Flows.refl_of_ok _ rfl) rfl [.int, .int] [.int, .int] rfl
      (FlowsAll.refl_of_ok _ rfl)
  have hio : HasTypeR T [] (.ctor "P") (.arr [.int, .int] (.adt "P" []) .io) .pure :=
    .sub _ _ _ _ .pure .pure hctor hflow rfl rfl
  have hint : HasExprsR T [] [.int 1, .int 2] [.int, .int] .pure :=
    .cons _ _ _ _ _ _ _ (.int _ 1) (.cons _ _ _ _ _ _ _ (.int _ 2) (.nil _))
  have happ : HasTypeR T [] (.app (.ctor "P") [.int 1, .int 2]) (.adt "P" []) .io :=
    .app _ _ _ _ _ [.int, .int] [.int, .int] _ _ _ hio (Peel.exact [.int, .int] _ .io) hint
      (FlowsAll.refl_of_ok _ rfl)
  have hv : (Expr.app (.ctor "P") [.int 1, .int 2]).isVal E = true :=
    (Expr.isVal_app E _ _).mpr ⟨"P", ci, rfl, hE ▸ hc, by simp [hf], by simp [hf], rfl⟩
  exact ⟨happ, HasTypeR.val_pure hT (fun x b hb => by simp [List.lookup] at hb) hE _ hv happ,
    (Expr.step_val_iff E _).mpr hv⟩

/-- A `match` on `Some(1)` against `Some(x)`: the pattern binds `x` to the pure value `1` at
`Int` (`PatOk.bind_typed`), and the arm's body `x`, typed under `x : Int`, becomes the typed `1`
(`HasTypeR.substPat`). -/
example (T : Table) (hT : T.WF) (hFF : T.FieldsFlow) (ci : CtorInfo)
    (hc : T.ctor? "Some" = some ci) (hn : ci.nparams = 1) (hf : ci.fields = [.gen 0])
    (hty : ci.ty = "Maybe") (E : RtEnv) (hE : E.tab = T) :
    HasTypeR T [] ((Expr.var "x").subst [("x", .int 1)]) .int .pure := by
  have hΓ : CtxOk ([] : Ctx) := fun x b hb => by simp [List.lookup] at hb
  have hsch : ci.scheme.inst [.int] = .arr [.int] (.adt "Maybe" [.int]) .pure := by
    have := ci.scheme_inst_arr (ms := [.int]) (by simp [hn]) (by simp [hf])
    rw [this, hf, hty]
    rfl
  have hctor : HasTypeR T [] (.ctor "Some") (.arr [.int] (.adt "Maybe" [.int]) .pure) .pure :=
    hsch ▸ .ctor [] "Some" ci [.int] hc (by simp [hn]) (by simp [Ty.Solved, Ty.ok])
  have hv : HasTypeR T [] (.app (.ctor "Some") [.int 1]) (.adt "Maybe" [.int]) .pure :=
    .app _ _ _ _ _ [.int] [.int] _ _ _ hctor (Peel.exact [.int] _ .pure)
      (.cons _ _ _ _ _ _ _ (.int _ 1) (.nil _)) (.cons _ _ _ _ .int .nil)
  have hval : (Expr.app (.ctor "Some") [.int 1]).isVal E = true :=
    (Expr.isVal_app E _ _).mpr ⟨"Some", ci, rfl, hE ▸ hc, by simp [hf], by simp [hf], rfl⟩
  have hp : PatOk T (.ctor "Some" [.var "x"]) (.adt "Maybe" [.int]) [("x", .int)] := by
    refine .ctor "Some" [.var "x"] _ ci [.int] [("x", .int)] hc (by simp [hf]) (by simp [hn])
      (by simp [Ty.Solved, Ty.ok]) ?_ ?_
    · rw [hty]
      exact Flows.refl_of_ok _ rfl
    · have : ci.fields.map (·.inst [.int]) = [.int] := by simp [hf, Ty.inst]
      rw [this]
      exact .cons _ _ _ _ _ _ (.var "x" .int) .nil
  have hb : (Pat.ctor "Some" [.var "x"]).bind (.app (.ctor "Some") [.int 1]) =
      some [("x", .int 1)] := by simp [Pat.bind, Pat.bindList]
  obtain ⟨hnames, hall⟩ := hp.bind_typed hT hΓ hFF hE hval hv hb
  have hbody : HasTypeR T (bindParams [] [("x", .int)]) (.var "x") .int .pure :=
    .var _ "x" (.local .int) _ rfl rfl
  exact hbody.substPat (fun p hp => by simp at hp) hnames hall (by simp) rfl

/-- A canonical form through `sub`: a `Bool` value, derived at a wider effect, is a literal. -/
example (T : Table) (hT : T.WF) (E : RtEnv) (hE : E.tab = T) (Γ : Ctx) (hΓ : CtxOk Γ)
    (hV : ValVarsArr E Γ) (b : Bool) :
    ∃ b', (Expr.bool b) = .bool b' :=
  HasTypeR.canon_bool hT hΓ hE hV (v := .bool b) rfl
    (.sub _ _ .bool .bool .pure .io (.bool _ b) Flows.bool rfl rfl)

end Judgment

end SproutCore
