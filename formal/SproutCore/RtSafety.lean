import SproutCore.RtInversion

/-!
# Progress and preservation under `RtEnv.Ok` (docs/lean-model-v0.md §9 2d-5b)

One fixed state, a run-time context `Γ` and an environment `E`, with an invariant tying them
together. How the state grows over a program's `let`s and groups is 2d-5c; here are the two
extension lemmas it uses, to check that the invariant can be extended.

* **The invariant.** `RtEnv.Ok T Γ E`: `E` reads the table `T`, which is well formed and has sound
  variances; `Γ` is closed and keyed by `@` names; a `fn` binding of `Γ` is an entry of `E.fns`
  whose body is typed at the scheme's skolem instance (`FnBodyOk`), or the prelude's `print_str`;
  a `val` binding is a computed `let` of `E`, its value pure at the scheme's skolem instance
  (`Generalises`).
  `RtEnv.Ok.ctxOk` and `RtEnv.Ok.valVarsArr` are what 2d-5a's lemmas take.
* **A call.** `RtEnv.Ok.apply_typed`: `RtEnv.apply` on a typed callee and typed argument values never
  ends `wrong`, and a step it takes is typed at the call's type and effect and keeps
  `Expr.BindNoAt`. A `fn` body is typed at skolems, so a call picks the skolem substitution that
  sends the scheme's skolems to the instance (`exists_skSubst_of_nodup`), then
  `HasTypeR.skSubst_closed` and `HasTypeR.substParams`. `Peel.of_flows_mkArr` fixes the slots.
* **Progress and preservation.** By recursion on the term, as `Expr.step` recurses, with the
  inversions of 2d-5a. A reduct is typed at its own, narrower type and effect, which `sub` widens
  back, so a step keeps the type and the effect exactly.
* **Runs.** `runAcc_typed`: a run of a typed term never ends `wrong`, and a value it ends in is
  typed at the term's type and effect (2d-5c stores a `let`'s value with it).
* **Extension.** `RtEnv.Ok.cons_val` (what `runLets` does after a `let`) and
  `RtEnv.Ok.append_fns` (what `GroupTy.fnG` does to the context).
* **Examples.** A state with an `id`, the prelude's `print_str` and a `let` (`exSafe_ok`), typed
  runs of calls of each, a typed run that ends `stuckArity` (not `wrong`), and a variable with no
  entry, which is not typed.
-/

namespace SproutCore

open Judgment

/-! ### The invariant -/

namespace Judgment

/-- A `fn` body is typed at its scheme's skolem instance: the parameters at solved types, the body
at the declared result and effect (a `Generalises` instance of the scheme at distinct skolems),
with no binder in the body named `@…` (the parameters are not checked). 2d-5c applies `sub`
once, from `MemberOk`. -/
def FnBodyOk (T : Table) (Γ : Ctx) (ps : List String) (body : Expr) (s : Scheme) : Prop :=
  ∃ (pts : List Ty) (r : Ty) (e : Eff),
    Generalises (mkArr pts r e) s ∧ pts.length = ps.length ∧ (∀ u ∈ pts, u.Solved) ∧
    r.Solved ∧ HasTypeR T (bindParams Γ (ps.zip pts)) body r e ∧ body.BindNoAt = true

/-- The prelude's `print_str`. -/
def printScheme : Scheme := ⟨0, .arr [.str] .unit .io⟩

end Judgment

/-- What a run reads agrees with the run-time context `Γ` (keys `@g`): the table, closed schemes,
a `fn` binding is an entry of `E.fns` typed at its scheme or the prelude's `print_str`, a `val`
binding is a computed `let`, its value typed in `Γ` (it may name `@` functions), pure at the
scheme's skolem instance (`Generalises`). -/
structure RtEnv.Ok (T : Table) (Γ : Ctx) (E : RtEnv) : Prop where
  tab : E.tab = T
  wf : T.WF
  fieldsFlow : T.FieldsFlow
  closed : Γ.Closed
  keys : ∀ p ∈ Γ, noAtName p.1 = false
  fn : ∀ x n s, Γ.lookup x = some (.fn n s) →
    (∃ ps body, E.fn? x = some (ps, body) ∧ FnBodyOk T Γ ps body s) ∨
    (E.isPrint x = true ∧ s = printScheme)
  val : ∀ x s, Γ.lookup x = some (.val s) →
    E.fn? x = none ∧ ∃ v, E.let? x = some v ∧ v.BindNoAt = true ∧
      ∃ t, Generalises t s ∧ HasTypeR T Γ v t .pure

namespace Judgment

variable {T : Table} {Γ : Ctx} {E : RtEnv}

/-! ### Small helpers -/

/-- A lookup hit is a member. -/
theorem mem_of_lookup_eq_some {α β : Type} [BEq α] [LawfulBEq α] {l : List (α × β)} {x : α}
    {b : β} (h : l.lookup x = some b) : (x, b) ∈ l := by
  obtain ⟨l₁, l₂, hl, -⟩ := List.lookup_eq_some_iff.mp h
  rw [hl]
  simp

/-- In a list of distinct keys, the `i`-th key finds the `i`-th value. -/
theorem lookup_zip_getElem : ∀ (ids : List Nat) (us : List Ty), ids.Nodup →
    ∀ (i : Nat) (hi : i < ids.length) (hu : i < us.length),
      (ids.zip us).lookup ids[i] = some us[i]
  | [], _, _, i, hi, _ => absurd hi (by simp)
  | _ :: _, [], _, _, _, hu => absurd hu (by simp)
  | a :: ids, u :: us, _, 0, _, _ => by simp
  | a :: ids, u :: us, hnd, i + 1, hi, hu => by
    rw [List.nodup_cons] at hnd
    have hne : (ids[i]'(by simpa using hi) == a) = false := by
      simp only [beq_eq_false_iff_ne, ne_eq]
      intro h
      exact hnd.1 (h ▸ List.getElem_mem _)
    simp only [List.getElem_cons_succ, List.zip_cons_cons, List.lookup_cons, hne]
    exact lookup_zip_getElem ids us hnd.2 i (by simpa using hi) (by simpa using hu)

/-- Distinct skolems and solved types for them: a substitution that sends the `i`-th skolem to the
`i`-th type and every other one to a solved type. -/
theorem exists_skSubst_of_nodup {ids : List Nat} {us : List Ty} (hnd : ids.Nodup)
    (hl : ids.length = us.length) (hus : ∀ u ∈ us, u.Solved) :
    ∃ θ : Nat → Ty, (∀ k, (θ k).Solved) ∧
      ∀ i (h : i < ids.length), θ ids[i] = us[i]'(hl ▸ h) := by
  refine ⟨fun k => ((ids.zip us).lookup k).getD .unit, fun k => ?_, fun i h => ?_⟩
  · show (((ids.zip us).lookup k).getD .unit).Solved
    cases hk : (ids.zip us).lookup k with
    | none => exact rfl
    | some u =>
      have := mem_of_lookup_eq_some hk
      exact hus u (List.of_mem_zip this).2
  · simp [lookup_zip_getElem ids us hnd i h (hl ▸ h)]

/-! ### Step results -/

/-- A mapped step is a `next` only when the step was. -/
theorem StepRes.map_eq_next {α β : Type} {f : α → β} {r : StepRes α} {y : β} {o : Option String}
    (h : r.map f = .next y o) : ∃ x, r = .next x o ∧ f x = y := by
  cases r <;> simp_all [StepRes.map]

/-- A mapped step is not `wrong` when the step was not. -/
theorem StepRes.map_ne_wrong {α β : Type} {f : α → β} {r : StepRes α} (h : r ≠ .wrong) :
    r.map f ≠ .wrong := by
  cases r <;> simp_all [StepRes.map]

/-! ### Typed lists, calls -/

/-- A typed list has as many types as terms. -/
theorem HasExprsR.length : ∀ {es : List Expr} {ts : List Ty} {ε : Eff},
    HasExprsR T Γ es ts ε → es.length = ts.length
  | _, _, _, .nil _ => rfl
  | _, _, _, .cons _ _ _ _ _ _ _ _ hes => by simp [HasExprsR.length hes]

/-- Argument values flow into the slots of a call: each is pure at its slot. -/
theorem HasExprsR.all2_pure (hT : T.WF) (hΓ : CtxOk Γ) (hE : E.tab = T) :
    ∀ {vs : List Expr} {ts ss : List Ty} {εa : Eff}, Expr.isValList E vs = true →
      HasExprsR T Γ vs ts εa → FlowsAll T.variance ts ss → (∀ u ∈ ss, u.Solved) →
      All2 (fun v u => HasTypeR T Γ v u .pure) vs ss
  | [], _, _, _, _, h, hf, _ => by
    cases h
    cases hf
    exact .nil
  | v :: vs, _, _, _, hv, h, hf, hss => by
    simp only [Expr.isValList, Bool.and_eq_true] at hv
    cases h with
    | cons _ _ _ t ts' ε₁ ε₂ he hes =>
      cases hf with
      | cons _ _ _ _ hfl hfa =>
        exact .cons (.sub _ _ t _ .pure .pure (HasTypeR.val_pure hT hΓ hE v hv.1 he) hfl
            (hss _ (List.mem_cons_self ..)) (Eff.le_refl _))
          (HasExprsR.all2_pure hT hΓ hE hv.2 hes hfa
            (fun u hu => hss u (List.mem_cons_of_mem _ hu)))

/-- `Peel` through a flow from an arrow that `mkArr` made: the slots of the target accept what the
arrow's parameters accept, its result flows into the target's, and its effect is below. -/
theorem Peel.of_flows_mkArr {a b : Ty} (hf : Flows T.variance a b) (ha : a.Solved)
    (hb : b.Solved) {pts : List Ty} {r : Ty} {e : Eff} (hmk : a = mkArr pts r e)
    (hr : r.Solved) {ss : List Ty} {res : Ty} {ce : Eff} (hp : Peel b pts.length ss res ce) :
    FlowsAll T.variance ss pts ∧ Flows T.variance r res ∧ e.le ce = true := by
  obtain ⟨ss', r', ε', hpeel, hfa, hfr, hle⟩ := Peel.of_flows hf ha hb hp
  subst hmk
  obtain ⟨h1, h2, h3⟩ := Peel.det (peel_mkArr_exact hr) hpeel
  subst h1 h2 h3
  exact ⟨hfa, hfr, hle⟩

/-- The prelude's `print_str` is used at its own arrow only. -/
theorem printScheme_inst {t : Ty} (h : printScheme.Inst t) : t = mkArr [.str] .unit .io := by
  obtain ⟨us, -, -, rfl⟩ := h
  rfl

/-- An instance of a scheme at skolems being an arrow, every instance is. -/
theorem Ty.isArr_inst_of_skolem {t : Ty} {ids : List Nat}
    (h : (t.inst (ids.map Ty.skolem)).isArr = true) (us : List Ty) : (t.inst us).isArr = true := by
  cases t with
  | arr ps r e =>
    obtain ⟨ps', r', e', hm⟩ := mkArr_arr (Ty.instList us ps) (r.inst us) e
    simp [Ty.inst, hm, Ty.isArr]
  | gen i =>
    exfalso
    simp only [Ty.inst, List.getD_eq_getElem?_getD, List.getElem?_map] at h
    cases hi : ids[i]? <;> simp [hi, Ty.isArr] at h
  | _ => simp [Ty.inst, Ty.isArr] at h

end Judgment

/-! ### What the invariant gives -/

/-- The context is solved. -/
theorem RtEnv.Ok.ctxOk {T : Table} {Γ : Ctx} {E : RtEnv} (hE : RtEnv.Ok T Γ E) : CtxOk Γ :=
  hE.closed.ctxOk

/-- A `fn` or `print_str` variable is bound at arrow instances: the premise of the canonical
forms of 2d-5a. -/
theorem RtEnv.Ok.valVarsArr {T : Table} {Γ : Ctx} {E : RtEnv} (hE : RtEnv.Ok T Γ E) :
    ValVarsArr E Γ := by
  intro x hx b t hl hi
  rcases hE.closed x b hl with ⟨k, s, hb, -, -⟩
  rcases hb with rfl | rfl
  · obtain ⟨hfn, v, hlet, -⟩ := hE.val x s hl
    simp [RtEnv.isPrint, hfn, hlet] at hx
  · rcases hE.fn x k s hl with ⟨ps, body, hf, pts, r, e, hgen, -⟩ | ⟨hp, rfl⟩
    · obtain ⟨-, -, ids, -, -, hinst⟩ := hgen
      obtain ⟨us, -, -, rfl⟩ := hi
      refine Ty.isArr_inst_of_skolem (ids := ids) ?_ us
      rw [hinst]
      obtain ⟨ps', r', e', hm⟩ := mkArr_arr pts r e
      simp [hm, Ty.isArr]
    · rw [printScheme_inst hi]
      rfl

/-! ### Calls -/

section Calls

variable {T : Table} {Γ : Ctx} {E : RtEnv}

/-- A term of a list whose binders are accepted has them accepted. -/
theorem Expr.bindOkList_mem {P : String → Bool} :
    ∀ {es : List Expr}, Expr.BindOkList P es = true → ∀ e ∈ es, e.BindOk P = true
  | [], _, e, he => by simp at he
  | e' :: es, h, e, he => by
    simp only [Expr.BindOkList, Bool.and_eq_true] at h
    rcases List.mem_cons.mp he with rfl | he
    · exact h.1
    · exact Expr.bindOkList_mem h.2 e he

/-- The values a `fn` call substitutes are the arguments, so they keep their binders. -/
theorem subst_zip_bindOk {P : String → Bool} {ps : List String} {vs : List Expr}
    (hvn : Expr.BindOkList P vs = true) :
    ∀ x v, (ps.zip vs).reverse.lookup x = some v → v.BindOk P = true := fun x v h => by
  have := mem_of_lookup_eq_some h
  rw [List.mem_reverse] at this
  exact Expr.bindOkList_mem hvn v (List.of_mem_zip this).2

/-- A variable the environment holds a `fn` for is bound to a `fn` scheme whose body is typed. -/
theorem RtEnv.Ok.fn_entry (hE : RtEnv.Ok T Γ E) {g : String} {ps : List String} {body : Expr}
    (hg : E.fn? g = some (ps, body)) {b : Binding} (hl : Γ.lookup g = some b) :
    ∃ n s, b = .fn n s ∧ FnBodyOk T Γ ps body s := by
  rcases hE.closed g b hl with ⟨k, s, hb, -, -⟩
  rcases hb with rfl | rfl
  · obtain ⟨hfn, -⟩ := hE.val g s hl
    rw [hg] at hfn
    cases hfn
  · rcases hE.fn g k s hl with ⟨ps', body', hg', hbody⟩ | ⟨hp, -⟩
    · rw [hg] at hg'
      cases hg'
      exact ⟨k, s, rfl, hbody⟩
    · simp [RtEnv.isPrint, hg] at hp

/-- A variable the prelude's `print_str` names is bound to its scheme. -/
theorem RtEnv.Ok.print_entry (hE : RtEnv.Ok T Γ E) {g : String} (hg : E.fn? g = none)
    (hpr : E.isPrint g = true) {b : Binding} (hl : Γ.lookup g = some b) :
    ∃ n, b = .fn n printScheme := by
  rcases hE.closed g b hl with ⟨k, s, hb, -, -⟩
  rcases hb with rfl | rfl
  · obtain ⟨-, v, hlet, -⟩ := hE.val g s hl
    simp [RtEnv.isPrint, hlet] at hpr
  · rcases hE.fn g k s hl with ⟨ps', body', hg', -⟩ | ⟨-, rfl⟩
    · rw [hg] at hg'
      cases hg'
    · exact ⟨k, rfl⟩

/-- A call of a `fn` by name, on argument values: the body, with the arguments in, is typed at the
call's result and effect. The body is typed at skolems; the callee's type is the scheme at some
types, and the skolem substitution that sends the scheme's skolems to them takes the body there
(`HasTypeR.skSubst_closed`), where the arguments go in (`HasTypeR.substParams`). -/
theorem RtEnv.Ok.fn_call (hE : RtEnv.Ok T Γ E) {g : String} {ps : List String} {body : Expr}
    (hg : E.fn? g = some (ps, body)) {tf : Ty} {ef : Eff} (hf : HasTypeR T Γ (.var g) tf ef)
    {vs : List Expr} {ts ss : List Ty} {res : Ty} {ce εa : Eff} (hlen : vs.length = ps.length)
    (hp : Peel tf vs.length ss res ce) (hvs : HasExprsR T Γ vs ts εa)
    (hvv : Expr.isValList E vs = true) (hvn : Expr.BindOkList noAtName vs = true)
    (hfa : FlowsAll T.variance ts ss) :
    HasTypeR T Γ (body.subst (ps.zip vs).reverse) res ce ∧
      (body.subst (ps.zip vs).reverse).BindNoAt = true := by
  have hT := hE.wf
  have hΓ := hE.ctxOk
  obtain ⟨b, t0, hl, hi, hfl⟩ := hf.inv_var hT hΓ
  obtain ⟨n, s, rfl, pts, r, e, hgen, hptl, hpts, hr, hbody, hbn⟩ := hE.fn_entry hg hl
  have hsol0 : t0.Solved := (hΓ g _ hl).inst hi
  obtain ⟨us, hus_len, hus, rfl⟩ := hi
  obtain ⟨-, hsk, ids, hidl, hnd, hinst⟩ := hgen
  obtain ⟨θ, hθ, hθi⟩ := exists_skSubst_of_nodup hnd (hidl.trans hus_len.symm) hus
  have hsub : (mkArr pts r e).skSubst θ = s.t.inst us := by
    rw [← hinst]
    exact skSubst_generalises θ hsk (hidl.trans hus_len.symm) hθi
  rw [Ty.skSubst_mkArr] at hsub
  have hlenp : (pts.map (Ty.skSubst θ)).length = vs.length := by simp [hptl, hlen]
  have hr' : (r.skSubst θ).Solved := Ty.skSubst_solved hθ hr
  rw [← hlenp] at hp
  obtain ⟨hfa2, hfr, hle⟩ :=
    Peel.of_flows_mkArr hfl hsol0 (hf.solved hT hΓ) hsub.symm hr' hp
  have hpts' : ∀ u ∈ pts.map (Ty.skSubst θ), u.Solved := fun u hu => by
    obtain ⟨w, hw, rfl⟩ := List.mem_map.mp hu
    exact Ty.skSubst_solved hθ (hpts w hw)
  have hall := HasExprsR.all2_pure hT hΓ hE.tab hvv hvs (FlowsAll.trans hfa hfa2) hpts'
  have hbody' := hbody.skSubst_closed hT hθ hE.closed
    (fun q hq => hpts q.2 (List.of_mem_zip hq).2)
  rw [zip_map_snd] at hbody'
  have hres := HasTypeR.substParams hE.keys hbody' hall (by simp [hptl]) hbn
  exact ⟨.sub _ _ _ _ _ _ hres hfr (hp.solved (hf.solved hT hΓ)).2 hle,
    Expr.bindOk_subst body (subst_zip_bindOk hvn) hbn⟩

/-- A call of a lambda on one argument value: the body with the argument in. -/
theorem RtEnv.Ok.lam_call (hE : RtEnv.Ok T Γ E) {x : String} {ann : Option Ty} {b v : Expr}
    {tf : Ty} {ef : Eff} (hf : HasTypeR T Γ (.lam x ann b) tf ef)
    (hfn : (Expr.lam x ann b).BindNoAt = true) {ts ss : List Ty} {res : Ty} {ce εa : Eff}
    (hp : Peel tf [v].length ss res ce) (hvs : HasExprsR T Γ [v] ts εa)
    (hvv : Expr.isValList E [v] = true) (hvn : v.BindNoAt = true)
    (hfa : FlowsAll T.variance ts ss) :
    HasTypeR T Γ (b.subst [(x, v)]) res ce ∧ (b.subst [(x, v)]).BindNoAt = true := by
  have hT := hE.wf
  have hΓ := hE.ctxOk
  obtain ⟨pt, tb, eb, hpt, hb, hfl⟩ := hf.inv_lam hT hΓ
  have hlam : HasTypeR T Γ (.lam x ann b) (mkArr [pt] tb eb) .pure := .lam _ x ann b pt tb eb hpt hb
  have hsol0 := hlam.solved hT hΓ
  have htb := hb.solved hT (hΓ.cons x (b := .local pt) hpt.solved)
  obtain ⟨hfa2, hfr, hle⟩ := Peel.of_flows_mkArr hfl hsol0 (hf.solved hT hΓ) rfl htb hp
  have hall := HasExprsR.all2_pure hT hΓ hE.tab hvv hvs (FlowsAll.trans hfa hfa2)
    (by intro u hu; simp at hu; subst hu; exact hpt.solved)
  cases hall with
  | cons hv _ =>
    simp only [Expr.BindOk, Bool.and_eq_true] at hfn
    refine ⟨.sub _ _ _ _ _ _ (HasTypeR.subst1 hE.keys hb hv hfn.2) hfr
      (hp.solved (hf.solved hT hΓ)).2 hle, Expr.bindOk_subst b (fun y w hy => ?_) hfn.2⟩
    have := mem_of_lookup_eq_some hy
    simp at this
    rw [this.2]
    exact hvn

/-- A call of the prelude's `print_str` on one argument value: the argument is a string literal and
the result `()`. -/
theorem RtEnv.Ok.print_call (hE : RtEnv.Ok T Γ E) {g : String} (hg : E.fn? g = none)
    (hpr : E.isPrint g = true) {tf : Ty} {ef : Eff} (hf : HasTypeR T Γ (.var g) tf ef)
    {vs : List Expr} {ts ss : List Ty} {res : Ty} {ce εa : Eff} (hlen : vs.length = 1)
    (hp : Peel tf vs.length ss res ce) (hvs : HasExprsR T Γ vs ts εa)
    (hvv : Expr.isValList E vs = true) (hfa : FlowsAll T.variance ts ss) :
    ∃ s, vs = [.str s] ∧ HasTypeR T Γ .unit res ce := by
  have hT := hE.wf
  have hΓ := hE.ctxOk
  obtain ⟨b, t0, hl, hi, hfl⟩ := hf.inv_var hT hΓ
  obtain ⟨n, rfl⟩ := hE.print_entry hg hpr hl
  have hsol0 : t0.Solved := (hΓ g _ hl).inst hi
  have ht0 := printScheme_inst hi
  rw [hlen] at hp
  obtain ⟨hfa2, hfr, hle⟩ := Peel.of_flows_mkArr hfl hsol0 (hf.solved hT hΓ) ht0 (pts := [.str])
    (r := .unit) (e := .io) rfl hp
  obtain ⟨v, rfl⟩ := List.length_eq_one_iff.mp hlen
  cases hvs with
  | cons _ _ _ t ts' ε₁ ε₂ he hes =>
    cases FlowsAll.trans hfa hfa2 with
    | cons _ _ _ _ hf1 _ =>
      have hts := Flows.to_str hf1
      subst hts
      simp only [Expr.isValList, Bool.and_eq_true] at hvv
      obtain ⟨s, rfl⟩ := HasTypeR.canon_str hT hΓ hE.tab hE.valVarsArr hvv.1 he
      exact ⟨s, rfl, .sub _ _ _ _ .pure _ (.unit Γ) hfr (hp.solved (hf.solved hT hΓ)).2
        (Eff.pure_le _)⟩

/-- A call of a function value on argument values never ends `wrong`, and a step it takes is typed
at the call's result and effect and keeps `Expr.BindNoAt`. -/
theorem RtEnv.Ok.apply_typed (hE : RtEnv.Ok T Γ E) {f : Expr} {vs : List Expr} {tf : Ty}
    {ef : Eff} {ts ss : List Ty} {res : Ty} {ce εa : Eff} (hf : HasTypeR T Γ f tf ef)
    (hfv : f.isVal E = true) (hp : Peel tf vs.length ss res ce)
    (hvs : HasExprsR T Γ vs ts εa) (hvv : Expr.isValList E vs = true)
    (hfa : FlowsAll T.variance ts ss) :
    E.apply f vs ≠ .wrong ∧
      (f.BindNoAt = true → Expr.BindOkList noAtName vs = true →
        ∀ e' o, E.apply f vs = .next e' o → HasTypeR T Γ e' res ce ∧ e'.BindNoAt = true) := by
  have hT := hE.wf
  have hΓ := hE.ctxOk
  have harity := HasTypeR.canon_fun hT hΓ hE.tab hfv hf hp
  obtain ⟨n, hn⟩ := Option.isSome_iff_exists.mp harity
  cases f with
  | ctor c =>
    have h : E.apply (.ctor c) vs = .val ∨ E.apply (.ctor c) vs = .stuckArity := by
      simp only [RtEnv.apply, hn]
      by_cases hl : (vs.length != n) = true <;> simp [hl]
    rcases h with h | h <;> simp [h]
  | lam x ann b =>
    by_cases hl : vs.length = 1
    · obtain ⟨v, rfl⟩ := List.length_eq_one_iff.mp hl
      have happ : E.apply (.lam x ann b) [v] = .next (b.subst [(x, v)]) none := by
        simp [RtEnv.apply, Expr.arity?]
      rw [happ]
      refine ⟨by simp, fun hfn hvn e' o h => ?_⟩
      simp only [StepRes.next.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      simp only [Expr.BindOkList, Bool.and_true] at hvn
      exact hE.lam_call hf hfn hp hvs hvv hvn hfa
    · have happ : E.apply (.lam x ann b) vs = .stuckArity := by
        simp [RtEnv.apply, Expr.arity?, hl]
      simp [happ]
  | var g =>
    cases hg : E.fn? g with
    | some pb =>
      obtain ⟨ps, body⟩ := pb
      by_cases hl : vs.length = ps.length
      · have happ : E.apply (.var g) vs = .next (body.subst (ps.zip vs).reverse) none := by
          simp [RtEnv.apply, Expr.arity?, hg, hl]
        rw [happ]
        refine ⟨by simp, fun hfn hvn e' o h => ?_⟩
        simp only [StepRes.next.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        exact hE.fn_call hg hf hl hp hvs hvv hvn hfa
      · have happ : E.apply (.var g) vs = .stuckArity := by
          simp [RtEnv.apply, Expr.arity?, hg, hl]
        simp [happ]
    | none =>
      have hpr : E.isPrint g = true := by
        cases hc : E.isPrint g
        · simp [Expr.arity?, hg, hc] at hn
        · rfl
      by_cases hl : vs.length = 1
      · obtain ⟨s, rfl, hty⟩ := hE.print_call hg hpr hf hl hp hvs hvv hfa
        have happ : E.apply (.var g) [.str s] = .next .unit (some s) := by
          simp [RtEnv.apply, Expr.arity?, hg, hpr]
        rw [happ]
        refine ⟨by simp, fun hfn hvn e' o h => ?_⟩
        simp only [StepRes.next.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        exact ⟨hty, rfl⟩
      · have happ : E.apply (.var g) vs = .stuckArity := by
          simp [RtEnv.apply, Expr.arity?, hg, hpr, hl]
        simp [happ]
  | _ => simp [Expr.arity?] at hn

end Calls

/-! ### Progress -/

namespace Judgment

variable {T : Table} {Γ : Ctx} {E : RtEnv}

mutual
/-- Progress: a typed term's step is never `wrong`. -/
theorem HasTypeR.progress_aux (hE : RtEnv.Ok T Γ E) :
    ∀ (e : Expr) {t : Ty} {ε : Eff}, HasTypeR T Γ e t ε → e.step E ≠ .wrong
  | .var x, t, ε, h => by
    obtain ⟨b, t0, hl, hi, hfl⟩ := h.inv_var hE.wf hE.ctxOk
    simp only [Expr.step]
    by_cases hv : ((E.fn? x).isSome || E.isPrint x) = true
    · simp [hv]
    · simp only [hv, Bool.false_eq_true, ↓reduceIte]
      rcases hE.closed x b hl with ⟨k, s, hb, -, -⟩
      rcases hb with rfl | rfl
      · obtain ⟨-, v, hlet, -⟩ := hE.val x s hl
        simp [hlet]
      · rcases hE.fn x k s hl with ⟨ps, body, hg, -⟩ | ⟨hp, -⟩
        · simp [hg] at hv
        · simp [hp] at hv
  | .app f args, t, ε, h => by
    obtain ⟨tf, ef, ts, ss, res, ce, εa, hf, hp, ha, hfa, hres, hle⟩ :=
      h.inv_app hE.wf hE.ctxOk
    have ihf := HasTypeR.progress_aux hE f hf
    have ihs := HasExprsR.progress_aux hE args ha
    simp only [Expr.step]
    cases hfs : f.step E with
    | val =>
      cases has : Expr.stepList E args with
      | val =>
        exact (hE.apply_typed hf ((Expr.step_val_iff E f).mp hfs) hp ha
          ((Expr.stepList_val_iff E args).mp has) hfa).1
      | wrong => exact absurd has ihs
      | next x o => simp [StepRes.map]
      | stuckMatch => simp [StepRes.map]
      | stuckArity => simp [StepRes.map]
    | wrong => exact absurd hfs ihf
    | next x o => simp [StepRes.map]
    | stuckMatch => simp [StepRes.map]
    | stuckArity => simp [StepRes.map]
  | .letIn x rhs body, t, ε, h => by
    obtain ⟨t1, tb, eb, hr, hb, hfl, hle⟩ := h.inv_letIn hE.wf hE.ctxOk
    have ihr := HasTypeR.progress_aux hE rhs hr
    simp only [Expr.step]
    cases hrs : rhs.step E with
    | val => simp
    | wrong => exact absurd hrs ihr
    | next x o => simp [StepRes.map]
    | stuckMatch => simp [StepRes.map]
    | stuckArity => simp [StepRes.map]
  | .ite c a b, t, ε, h => by
    obtain ⟨ec, ea, eb, ta, tb, r, hc, ha, hb, hr, hj, hrt, hle⟩ := h.inv_ite hE.wf hE.ctxOk
    have ihc := HasTypeR.progress_aux hE c hc
    simp only [Expr.step]
    cases hcs : c.step E with
    | val =>
      obtain ⟨bv, rfl⟩ := HasTypeR.canon_bool hE.wf hE.ctxOk hE.tab hE.valVarsArr
        ((Expr.step_val_iff E c).mp hcs) hc
      cases bv <;> simp
    | wrong => exact absurd hcs ihc
    | next x o => simp [StepRes.map]
    | stuckMatch => simp [StepRes.map]
    | stuckArity => simp [StepRes.map]
  | .notE a, t, ε, h => by
    obtain ⟨ε0, ha, rfl, hle⟩ := h.inv_notE hE.wf hE.ctxOk
    have iha := HasTypeR.progress_aux hE a ha
    simp only [Expr.step]
    cases has : a.step E with
    | val =>
      obtain ⟨bv, rfl⟩ := HasTypeR.canon_bool hE.wf hE.ctxOk hE.tab hE.valVarsArr
        ((Expr.step_val_iff E a).mp has) ha
      simp
    | wrong => exact absurd has iha
    | next x o => simp [StepRes.map]
    | stuckMatch => simp [StepRes.map]
    | stuckArity => simp [StepRes.map]
  | .tup es, t, ε, h => by
    obtain ⟨ts, ε0, hes, hfl, hle⟩ := h.inv_tup hE.wf hE.ctxOk
    exact StepRes.map_ne_wrong (HasExprsR.progress_aux hE es hes)
  | .doB steps final, t, ε, h => by
    obtain ⟨Γ', t1, ε₁, ε₂, hst, hfin, hfl, hle⟩ := h.inv_doB hE.wf hE.ctxOk
    cases steps with
    | nil => simp [Expr.step]
    | cons st rest =>
      cases st with
      | letS x rhs =>
        cases hst with
        | letS _ _ _ _ _ t' ε' hr hs =>
          have ihr := HasTypeR.progress_aux hE rhs hr
          simp only [Expr.step]
          cases hrs : rhs.step E with
          | val => simp
          | wrong => exact absurd hrs ihr
          | next x o => simp [StepRes.map]
          | stuckMatch => simp [StepRes.map]
          | stuckArity => simp [StepRes.map]
      | exprS a =>
        cases hst with
        | exprS _ _ _ _ t' ε₁a ε₁b ha hs =>
          have iha := HasTypeR.progress_aux hE a ha
          simp only [Expr.step]
          cases has : a.step E with
          | val => simp
          | wrong => exact absurd has iha
          | next x o => simp [StepRes.map]
          | stuckMatch => simp [StepRes.map]
          | stuckArity => simp [StepRes.map]
  | .matchE s arms, t, ε, h => by
    obtain ⟨ts, es, r, ea, hsc, hne, hr, ha, hfl, hle⟩ := h.inv_matchE hE.wf hE.ctxOk
    have ihs := HasTypeR.progress_aux hE s hsc
    simp only [Expr.step]
    cases hss : s.step E with
    | val =>
      cases arms.findSome? fun (p, b) => (p.bind s).map b.subst <;> simp
    | wrong => exact absurd hss ihs
    | next x o => simp [StepRes.map]
    | stuckMatch => simp [StepRes.map]
    | stuckArity => simp [StepRes.map]
  | .int _, _, _, _ => by simp [Expr.step]
  | .bool _, _, _, _ => by simp [Expr.step]
  | .str _, _, _, _ => by simp [Expr.step]
  | .unit, _, _, _ => by simp [Expr.step]
  | .lam .., _, _, _ => by simp [Expr.step]
  | .ctor _, _, _, _ => by simp [Expr.step]

/-- `HasTypeR.progress` for a list: the first non-value steps. -/
theorem HasExprsR.progress_aux (hE : RtEnv.Ok T Γ E) :
    ∀ (es : List Expr) {ts : List Ty} {ε : Eff}, HasExprsR T Γ es ts ε →
      Expr.stepList E es ≠ .wrong
  | [], _, _, _ => by simp [Expr.stepList]
  | e :: es, ts, ε, h => by
    cases h with
    | cons _ _ _ t ts' ε₁ ε₂ he hes =>
      have ihe := HasTypeR.progress_aux hE e he
      have ihes := HasExprsR.progress_aux hE es hes
      simp only [Expr.stepList]
      cases hs : e.step E with
      | val => exact StepRes.map_ne_wrong ihes
      | wrong => exact absurd hs ihe
      | next x o => simp [StepRes.map]
      | stuckMatch => simp [StepRes.map]
      | stuckArity => simp [StepRes.map]
end

/-- Progress: a typed term's step is never `wrong`. A `fn` or a `let` the context binds is in the
environment, a callee value has an arity, a condition is a literal, and a `match` is a step or
stuck. -/
theorem HasTypeR.progress (hE : RtEnv.Ok T Γ E) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) : e.step E ≠ .wrong :=
  HasTypeR.progress_aux hE e h

/-- `HasTypeR.progress` for a list of terms. -/
theorem HasExprsR.progress (hE : RtEnv.Ok T Γ E) {es : List Expr} {ts : List Ty} {ε : Eff}
    (h : HasExprsR T Γ es ts ε) : Expr.stepList E es ≠ .wrong :=
  HasExprsR.progress_aux hE es h

/-! ### Preservation -/

/-- A branch of an accepted `match` has its pattern's variables and body accepted. -/
theorem Expr.bindOkArms_mem {P : String → Bool} :
    ∀ {arms : List (Pat × Expr)}, Expr.BindOkArms P arms = true →
      ∀ pe ∈ arms, pe.1.vars.all P = true ∧ pe.2.BindOk P = true
  | [], _, pe, he => by simp at he
  | (p, e) :: arms, h, pe, he => by
    simp only [Expr.BindOkArms, Bool.and_eq_true] at h
    rcases List.mem_cons.mp he with rfl | he
    · exact ⟨h.1.1, h.1.2⟩
    · exact Expr.bindOkArms_mem h.2 pe he

/-- One term substituted for one name keeps its binders. -/
theorem bindOk_single {P : String → Bool} {x : String} {v : Expr} (hv : v.BindOk P = true) :
    ∀ y w, [(x, v)].lookup y = some w → w.BindOk P = true := fun y w hy => by
  have := mem_of_lookup_eq_some hy
  simp only [List.mem_singleton, Prod.mk.injEq] at this
  rw [this.2]
  exact hv

mutual
/-- Preservation: a step of a typed term, with no binder named `@…`, is typed at the same type and
effect and keeps that. -/
theorem HasTypeR.preserve_aux (hE : RtEnv.Ok T Γ E) :
    ∀ (e : Expr) {t : Ty} {ε : Eff}, HasTypeR T Γ e t ε → e.BindNoAt = true →
      ∀ (e' : Expr) (o : Option String), e.step E = .next e' o →
        HasTypeR T Γ e' t ε ∧ e'.BindNoAt = true
  | .var x, t, ε, h, hn, e', o, hs => by
    have hT := hE.wf
    have hΓ := hE.ctxOk
    obtain ⟨b, t0, hl, hi, hfl⟩ := h.inv_var hT hΓ
    simp only [Expr.step] at hs
    by_cases hv : ((E.fn? x).isSome || E.isPrint x) = true
    · simp [hv] at hs
    · simp only [hv, Bool.false_eq_true, ↓reduceIte] at hs
      cases hlet : E.let? x with
      | none => simp [hlet] at hs
      | some v =>
        simp only [hlet, StepRes.next.injEq] at hs
        obtain ⟨rfl, rfl⟩ := hs
        rcases hE.closed x b hl with ⟨k, s, hb, -, -⟩
        rcases hb with rfl | rfl
        · obtain ⟨-, v', hlet', hbn, t', hgen, hv'⟩ := hE.val x s hl
          rw [hlet] at hlet'
          cases hlet'
          obtain ⟨us, hus_len, hus, rfl⟩ := hi
          obtain ⟨-, hsk, ids, hidl, hnd, hinst⟩ := hgen
          obtain ⟨θ, hθ, hθi⟩ := exists_skSubst_of_nodup hnd (hidl.trans hus_len.symm) hus
          have hsub : t'.skSubst θ = s.t.inst us := by
            rw [← hinst]
            exact skSubst_generalises θ hsk (hidl.trans hus_len.symm) hθi
          have hv'' := HasTypeR.skSubst_closed (bs := []) hT hθ hE.closed (by simp) hv'
          refine ⟨.sub _ _ _ _ _ _ hv'' ?_ (h.solved hT hΓ) (Eff.pure_le _), hbn⟩
          rw [hsub]
          exact hfl
        · rcases hE.fn x k s hl with ⟨ps, body, hg, -⟩ | ⟨hp, -⟩
          · simp [hg] at hv
          · simp [hp] at hv
  | .app f args, t, ε, h, hn, e', o, hs => by
    have hT := hE.wf
    have hΓ := hE.ctxOk
    obtain ⟨tf, ef, ts, ss, res, ce, εa, hf, hp, ha, hfa, hres, hle⟩ := h.inv_app hT hΓ
    have hsolt := h.solved hT hΓ
    have hleo : ce.le ε = true :=
      Eff.le_trans (Eff.le_join_left ce εa) (Eff.le_trans (Eff.le_join_right ef _) hle)
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    simp only [Expr.step] at hs
    cases hfs : f.step E with
    | val =>
      simp only [hfs] at hs
      cases has : Expr.stepList E args with
      | val =>
        simp only [has] at hs
        obtain ⟨-, hnext⟩ := hE.apply_typed hf ((Expr.step_val_iff E f).mp hfs) hp ha
          ((Expr.stepList_val_iff E args).mp has) hfa
        obtain ⟨hty, hbn⟩ := hnext hn.1 hn.2 e' o hs
        exact ⟨.sub _ _ _ _ _ _ hty hres hsolt hleo, hbn⟩
      | next es' o' =>
        simp only [has, StepRes.map, StepRes.next.injEq] at hs
        obtain ⟨rfl, rfl⟩ := hs
        obtain ⟨ha', hbn'⟩ := HasExprsR.preserve_aux hE args ha hn.2 es' o' has
        have hl : es'.length = args.length := ha'.length.trans ha.length.symm
        have hp' : Peel tf es'.length ss res ce := by rw [hl]; exact hp
        refine ⟨.sub _ _ _ _ _ _ (.app _ f es' tf ef ts ss res ce εa hf hp' ha' hfa) hres hsolt hle,
          ?_⟩
        simp [Expr.BindOk, hn.1, hbn']
      | stuckMatch => simp [has, StepRes.map] at hs
      | stuckArity => simp [has, StepRes.map] at hs
      | wrong => simp [has, StepRes.map] at hs
    | next x o' =>
      simp only [hfs, StepRes.map, StepRes.next.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      obtain ⟨hf', hbn'⟩ := HasTypeR.preserve_aux hE f hf hn.1 x o' hfs
      refine ⟨.sub _ _ _ _ _ _ (.app _ x args tf ef ts ss res ce εa hf' hp ha hfa) hres hsolt hle,
        ?_⟩
      simp [Expr.BindOk, hn.2, hbn']
    | stuckMatch => simp [hfs, StepRes.map] at hs
    | stuckArity => simp [hfs, StepRes.map] at hs
    | wrong => simp [hfs, StepRes.map] at hs
  | .letIn x rhs body, t, ε, h, hn, e', o, hs => by
    have hT := hE.wf
    have hΓ := hE.ctxOk
    obtain ⟨t1, tb, eb, hr, hb, hfl, hle⟩ := h.inv_letIn hT hΓ
    have hsolt := h.solved hT hΓ
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    simp only [Expr.step] at hs
    cases hrs : rhs.step E with
    | val =>
      simp only [hrs, StepRes.next.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      exact ⟨.sub _ _ _ _ _ _ (HasTypeR.subst1 hE.keys hb hr hn.2) hfl hsolt hle,
        Expr.bindOk_subst body (bindOk_single hn.1.2) hn.2⟩
    | next r' o' =>
      simp only [hrs, StepRes.map, StepRes.next.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      obtain ⟨hr', hbn'⟩ := HasTypeR.preserve_aux hE rhs hr hn.1.2 r' o' hrs
      refine ⟨.sub _ _ _ _ _ _ (.letIn _ x r' body t1 tb eb hr' hb) hfl hsolt hle, ?_⟩
      simp [Expr.BindOk, hn.1.1, hbn', hn.2]
    | stuckMatch => simp [hrs, StepRes.map] at hs
    | stuckArity => simp [hrs, StepRes.map] at hs
    | wrong => simp [hrs, StepRes.map] at hs
  | .ite c a b, t, ε, h, hn, e', o, hs => by
    have hT := hE.wf
    have hΓ := hE.ctxOk
    obtain ⟨ec, ea, eb, ta, tb, r, hc, ha, hb, hr, hj, hrt, hle⟩ := h.inv_ite hT hΓ
    have hsolt := h.solved hT hΓ
    obtain ⟨hja, hjb⟩ : Flows T.variance ta r ∧ Flows T.variance tb r := by
      cases hj with
      | mk h1 h2 => exact ⟨h1, h2⟩
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    simp only [Expr.step] at hs
    cases hcs : c.step E with
    | val =>
      simp only [hcs] at hs
      cases c with
      | bool bv =>
        cases bv
        · simp only [StepRes.next.injEq] at hs
          obtain ⟨rfl, rfl⟩ := hs
          exact ⟨.sub _ _ _ _ _ _ hb (Flows.trans hjb hrt) hsolt
            (Eff.le_trans (Eff.le_trans (Eff.le_join_right ea eb) (Eff.le_join_right ec _)) hle),
            hn.2⟩
        · simp only [StepRes.next.injEq] at hs
          obtain ⟨rfl, rfl⟩ := hs
          exact ⟨.sub _ _ _ _ _ _ ha (Flows.trans hja hrt) hsolt
            (Eff.le_trans (Eff.le_trans (Eff.le_join_left ea eb) (Eff.le_join_right ec _)) hle),
            hn.1.2⟩
      | _ => simp at hs
    | next c' o' =>
      simp only [hcs, StepRes.map, StepRes.next.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      obtain ⟨hc', hbn'⟩ := HasTypeR.preserve_aux hE c hc hn.1.1 c' o' hcs
      refine ⟨.sub _ _ _ _ _ _ (.ite _ c' a b ec ea eb ta tb r hc' ha hb hr hj) hrt hsolt hle, ?_⟩
      simp [Expr.BindOk, hbn', hn.1.2, hn.2]
    | stuckMatch => simp [hcs, StepRes.map] at hs
    | stuckArity => simp [hcs, StepRes.map] at hs
    | wrong => simp [hcs, StepRes.map] at hs
  | .notE a, t, ε, h, hn, e', o, hs => by
    have hT := hE.wf
    have hΓ := hE.ctxOk
    obtain ⟨ε0, ha, rfl, hle⟩ := h.inv_notE hT hΓ
    have hsolt := h.solved hT hΓ
    simp only [Expr.BindOk] at hn
    simp only [Expr.step] at hs
    cases has : a.step E with
    | val =>
      simp only [has] at hs
      cases a with
      | bool bv =>
        simp only [StepRes.next.injEq] at hs
        obtain ⟨rfl, rfl⟩ := hs
        exact ⟨.sub _ _ _ _ _ _ (.bool Γ _) Flows.bool hsolt (Eff.pure_le _), rfl⟩
      | _ => simp at hs
    | next a' o' =>
      simp only [has, StepRes.map, StepRes.next.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      obtain ⟨ha', hbn'⟩ := HasTypeR.preserve_aux hE a ha hn a' o' has
      exact ⟨.sub _ _ _ _ _ _ (.notE _ a' ε0 ha') Flows.bool hsolt hle, by
        simpa [Expr.BindOk] using hbn'⟩
    | stuckMatch => simp [has, StepRes.map] at hs
    | stuckArity => simp [has, StepRes.map] at hs
    | wrong => simp [has, StepRes.map] at hs
  | .tup es, t, ε, h, hn, e', o, hs => by
    have hT := hE.wf
    have hΓ := hE.ctxOk
    obtain ⟨ts, ε0, hes, hfl, hle⟩ := h.inv_tup hT hΓ
    have hsolt := h.solved hT hΓ
    simp only [Expr.BindOk] at hn
    simp only [Expr.step] at hs
    obtain ⟨es', hes', rfl⟩ := StepRes.map_eq_next hs
    obtain ⟨hes2, hbn'⟩ := HasExprsR.preserve_aux hE es hes hn es' o hes'
    exact ⟨.sub _ _ _ _ _ _ (.tup _ es' ts ε0 hes2) hfl hsolt hle,
      by simpa [Expr.BindOk] using hbn'⟩
  | .doB steps final, t, ε, h, hn, e', o, hs => by
    have hT := hE.wf
    have hΓ := hE.ctxOk
    obtain ⟨Γ', t1, ε₁, ε₂, hst, hfin, hfl, hle⟩ := h.inv_doB hT hΓ
    have hsolt := h.solved hT hΓ
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    cases steps with
    | nil =>
      simp only [Expr.step, StepRes.next.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      cases hst
      exact ⟨.sub _ _ _ _ _ _ hfin hfl hsolt
        (Eff.le_trans (Eff.le_join_right _ _) hle), hn.2⟩
    | cons st rest =>
      cases st with
      | letS x rhs =>
        cases hst with
        | letS _ _ _ _ _ t' _ hr hs' =>
          simp only [Expr.BindOkSteps, Bool.and_eq_true] at hn
          simp only [Expr.step] at hs
          cases hrs : rhs.step E with
          | val =>
            simp only [hrs, StepRes.next.injEq] at hs
            obtain ⟨rfl, rfl⟩ := hs
            have hrest : HasTypeR T ((x, .local t') :: Γ) (.doB rest final) t1 (ε₁.join ε₂) :=
              .doB _ Γ' rest final t1 ε₁ ε₂ hs' hfin
            have hrn : (Expr.doB rest final).BindNoAt = true := by
              simp [Expr.BindOk, hn.1.2, hn.2]
            exact ⟨.sub _ _ _ _ _ _ (HasTypeR.subst1 hE.keys hrest hr hrn) hfl hsolt hle,
              Expr.bindOk_subst _ (bindOk_single hn.1.1.2) hrn⟩
          | next r' o' =>
            simp only [hrs, StepRes.map, StepRes.next.injEq] at hs
            obtain ⟨rfl, rfl⟩ := hs
            obtain ⟨hr', hbn'⟩ := HasTypeR.preserve_aux hE rhs hr hn.1.1.2 r' o' hrs
            refine ⟨.sub _ _ _ _ _ _ (.doB _ Γ' _ final t1 ε₁ ε₂
              (.letS _ _ x r' rest t' ε₁ hr' hs') hfin) hfl hsolt hle, ?_⟩
            simp [Expr.BindOk, Expr.BindOkSteps, hn.1.1.1, hbn', hn.1.2, hn.2]
          | stuckMatch => simp [hrs, StepRes.map] at hs
          | stuckArity => simp [hrs, StepRes.map] at hs
          | wrong => simp [hrs, StepRes.map] at hs
      | exprS a =>
        cases hst with
        | exprS _ _ _ _ t' ε₁a ε₁b ha hs' =>
          simp only [Expr.BindOkSteps, Bool.and_eq_true] at hn
          simp only [Expr.step] at hs
          cases has : a.step E with
          | val =>
            simp only [has, StepRes.next.injEq] at hs
            obtain ⟨rfl, rfl⟩ := hs
            refine ⟨.sub _ _ _ _ _ _ (.doB _ Γ' rest final t1 ε₁b ε₂ hs' hfin) hfl hsolt
              (Eff.le_trans (Eff.join_le_join (Eff.le_join_right ε₁a ε₁b) (Eff.le_refl ε₂)) hle),
              ?_⟩
            simp [Expr.BindOk, hn.1.2, hn.2]
          | next a' o' =>
            simp only [has, StepRes.map, StepRes.next.injEq] at hs
            obtain ⟨rfl, rfl⟩ := hs
            obtain ⟨ha', hbn'⟩ := HasTypeR.preserve_aux hE a ha hn.1.1 a' o' has
            refine ⟨.sub _ _ _ _ _ _ (.doB _ Γ' _ final t1 _ ε₂
              (.exprS _ _ a' rest t' ε₁a ε₁b ha' hs') hfin) hfl hsolt hle, ?_⟩
            simp [Expr.BindOk, Expr.BindOkSteps, hbn', hn.1.2, hn.2]
          | stuckMatch => simp [has, StepRes.map] at hs
          | stuckArity => simp [has, StepRes.map] at hs
          | wrong => simp [has, StepRes.map] at hs
  | .matchE s arms, t, ε, h, hn, e', o, hs => by
    have hT := hE.wf
    have hΓ := hE.ctxOk
    obtain ⟨ts, es, r, ea, hsc, hne, hr, ha, hfl, hle⟩ := h.inv_matchE hT hΓ
    have hsolt := h.solved hT hΓ
    simp only [Expr.BindOk, Bool.and_eq_true] at hn
    simp only [Expr.step] at hs
    cases hss : s.step E with
    | val =>
      simp only [hss] at hs
      cases hf : arms.findSome? fun (p, b) => (p.bind s).map b.subst with
      | none => simp [hf] at hs
      | some e'' =>
        simp only [hf, StepRes.next.injEq] at hs
        obtain ⟨rfl, rfl⟩ := hs
        obtain ⟨p, b, σ, hmem, hbind, rfl⟩ := Expr.arm_of_findSome hf
        have hsv := (Expr.step_val_iff E s).mp hss
        obtain ⟨-, -, harms⟩ := ha.arm_inv hT hΓ (hsc.solved hT hΓ) (fun a ha' => by cases ha')
        obtain ⟨bs, t', ef, hp, hnd, hb, hflt, hef⟩ := harms (p, b) hmem
        obtain ⟨hσ, hall⟩ := hp.bind_typed hT hΓ hE.fieldsFlow hE.tab hsv hsc hbind
        have hbo := Expr.bindOkArms_mem hn.2 (p, b) hmem
        have hty := HasTypeR.substPat hE.keys hb hσ hall (by rw [hp.vars_eq]; exact hnd) hbo.2
        refine ⟨.sub _ _ _ _ _ _ hty (Flows.trans hflt hfl) hsolt
          (Eff.le_trans hef (Eff.le_trans (Eff.le_join_right es ea) hle)), ?_⟩
        refine Expr.bindOk_subst b (fun y w hy => ?_) hbo.2
        exact Pat.bind_bindOk p s σ hbind hn.1 (y, w) (mem_of_lookup_eq_some hy)
    | next s' o' =>
      simp only [hss, StepRes.map, StepRes.next.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      obtain ⟨hs', hbn'⟩ := HasTypeR.preserve_aux hE s hsc hn.1 s' o' hss
      refine ⟨.sub _ _ _ _ _ _ (.matchE _ s' arms ts es r ea hs' hne hr ha) hfl hsolt hle, ?_⟩
      simp [Expr.BindOk, hbn', hn.2]
    | stuckMatch => simp [hss, StepRes.map] at hs
    | stuckArity => simp [hss, StepRes.map] at hs
    | wrong => simp [hss, StepRes.map] at hs
  | .int _, _, _, _, _, _, _, hs => by simp [Expr.step] at hs
  | .bool _, _, _, _, _, _, _, hs => by simp [Expr.step] at hs
  | .str _, _, _, _, _, _, _, hs => by simp [Expr.step] at hs
  | .unit, _, _, _, _, _, _, hs => by simp [Expr.step] at hs
  | .lam .., _, _, _, _, _, _, hs => by simp [Expr.step] at hs
  | .ctor _, _, _, _, _, _, _, hs => by simp [Expr.step] at hs

/-- `HasTypeR.preserve` for a list: the first non-value steps, the others stay. -/
theorem HasExprsR.preserve_aux (hE : RtEnv.Ok T Γ E) :
    ∀ (es : List Expr) {ts : List Ty} {ε : Eff}, HasExprsR T Γ es ts ε →
      Expr.BindOkList noAtName es = true → ∀ (es' : List Expr) (o : Option String),
        Expr.stepList E es = .next es' o →
        HasExprsR T Γ es' ts ε ∧ Expr.BindOkList noAtName es' = true
  | [], _, _, _, _, es', o, hs => by simp [Expr.stepList] at hs
  | e :: es, ts, ε, h, hn, es', o, hs => by
    cases h with
    | cons _ _ _ t ts' ε₁ ε₂ he hes =>
      simp only [Expr.BindOkList, Bool.and_eq_true] at hn
      simp only [Expr.stepList] at hs
      cases hs0 : e.step E with
      | val =>
        simp only [hs0] at hs
        obtain ⟨xs, hxs, rfl⟩ := StepRes.map_eq_next hs
        obtain ⟨hes', hbn'⟩ := HasExprsR.preserve_aux hE es hes hn.2 xs o hxs
        exact ⟨.cons _ _ _ t ts' ε₁ ε₂ he hes', by simp [Expr.BindOkList, hn.1, hbn']⟩
      | next x o' =>
        simp only [hs0, StepRes.map, StepRes.next.injEq] at hs
        obtain ⟨rfl, rfl⟩ := hs
        obtain ⟨he', hbn'⟩ := HasTypeR.preserve_aux hE e he hn.1 x o' hs0
        exact ⟨.cons _ _ _ t ts' ε₁ ε₂ he' hes, by simp [Expr.BindOkList, hbn', hn.2]⟩
      | stuckMatch => simp [hs0, StepRes.map] at hs
      | stuckArity => simp [hs0, StepRes.map] at hs
      | wrong => simp [hs0, StepRes.map] at hs
end

/-- Preservation: a step of a typed term with no binder named `@…` is typed at the same type and
effect and keeps that. The reduct is typed at its own, narrower type and effect, and `sub` widens
it back. -/
theorem HasTypeR.preserve (hE : RtEnv.Ok T Γ E) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hn : e.BindNoAt = true) {e' : Expr} {o : Option String}
    (hs : e.step E = .next e' o) : HasTypeR T Γ e' t ε ∧ e'.BindNoAt = true :=
  HasTypeR.preserve_aux hE e h hn e' o hs

/-- `HasTypeR.preserve` for a list of terms. -/
theorem HasExprsR.preserve (hE : RtEnv.Ok T Γ E) {es : List Expr} {ts : List Ty} {ε : Eff}
    (h : HasExprsR T Γ es ts ε) (hn : Expr.BindOkList noAtName es = true) {es' : List Expr}
    {o : Option String} (hs : Expr.stepList E es = .next es' o) :
    HasExprsR T Γ es' ts ε ∧ Expr.BindOkList noAtName es' = true :=
  HasExprsR.preserve_aux hE es h hn es' o hs

/-! ### Runs -/

/-- `runAcc_typed`, by induction on the fuel. (Fuel running out, or a stuck `match` or call, are not
`wrong`: T1 allows them, and 2d-6 closes the match.) -/
theorem runAcc_typed_aux (hE : RtEnv.Ok T Γ E) :
    ∀ (n : Nat) (e : Expr) {t : Ty} {ε : Eff}, HasTypeR T Γ e t ε → e.BindNoAt = true →
      ∀ acc : List String, (runAcc E acc n e).1 ≠ .wrong ∧
        ∀ v, (runAcc E acc n e).1 = .value v →
          v.isVal E = true ∧ v.BindNoAt = true ∧ HasTypeR T Γ v t ε
  | 0, e, t, ε, h, hn, acc => by
    simp only [runAcc]
    by_cases hv : e.isVal E = true
    · simp only [hv, ite_true, ne_eq, reduceCtorEq, not_false_eq_true, RunRes.value.injEq,
        forall_eq', true_and]
      exact ⟨hn, h⟩
    · simp [hv]
  | n + 1, e, t, ε, h, hn, acc => by
    have hprog := h.progress hE
    simp only [runAcc]
    cases hs : e.step E with
    | val =>
      simp only [ne_eq, reduceCtorEq, not_false_eq_true, RunRes.value.injEq, forall_eq', true_and]
      exact ⟨(Expr.step_val_iff E e).mp hs, hn, h⟩
    | next e' o =>
      obtain ⟨h', hn'⟩ := h.preserve hE hn hs
      cases o with
      | none => exact runAcc_typed_aux hE n e' h' hn' acc
      | some str => exact runAcc_typed_aux hE n e' h' hn' (str :: acc)
    | stuckMatch => simp
    | stuckArity => simp
    | wrong => exact absurd hs hprog

/-- A run of a typed term never ends `wrong`, and a value it ends in is a value of the term's type
and effect with no binder named `@…`, whatever the fuel and the output so far. -/
theorem runAcc_typed (hE : RtEnv.Ok T Γ E) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T Γ e t ε) (hn : e.BindNoAt = true) :
    ∀ (n : Nat) (acc : List String), (runAcc E acc n e).1 ≠ .wrong ∧
      ∀ v, (runAcc E acc n e).1 = .value v →
        v.isVal E = true ∧ v.BindNoAt = true ∧ HasTypeR T Γ v t ε :=
  fun n acc => runAcc_typed_aux hE n e h hn acc

/-- `runAcc_typed` for `run`: what 2d-5c stores a `let`'s value with (at `ε = .pure`). -/
theorem run_typed (hE : RtEnv.Ok T Γ E) {e : Expr} {t : Ty} {ε : Eff} (h : HasTypeR T Γ e t ε)
    (hn : e.BindNoAt = true) (fuel : Nat) :
    (run E fuel e).1 ≠ .wrong ∧ ∀ v, (run E fuel e).1 = .value v →
      v.isVal E = true ∧ v.BindNoAt = true ∧ HasTypeR T Γ v t ε :=
  runAcc_typed hE h hn fuel []

end Judgment

/-! ### Extending the invariant -/

namespace Judgment

variable {T : Table} {Γ : Ctx}

/-- A fresh name gives a context that binds every name as well as before. -/
theorem LookupLe.cons_fresh {Γ : Ctx} {x : String} (b : Binding) (h : Γ.lookup x = none) :
    ∀ y, LookupLe Γ ((x, b) :: Γ) y y := fun y b' hb => by
  by_cases hyx : y = x
  · subst hyx
    rw [h] at hb
    cases hb
  · exact ⟨b', by rw [List.lookup_cons, show (y == x) = false by simpa using hyx]; exact hb,
      Binding.Le.refl _⟩

/-- Names fresh in `Γ` put in front of it: every name `Γ` binds is still bound as before. -/
theorem LookupLe.append_fresh {Γ new : Ctx} (h : ∀ p ∈ new, Γ.lookup p.1 = none) :
    ∀ y, LookupLe Γ (new ++ Γ) y y := fun y b hb => by
  have hn : new.lookup y = none := by
    cases hl : new.lookup y with
    | none => rfl
    | some b' =>
      have := h _ (mem_of_lookup_eq_some hl)
      simp only at this
      rw [this] at hb
      cases hb
  exact ⟨b, by rw [List.lookup_append, hn]; exact hb, Binding.Le.refl _⟩

/-- A `fn` body typed in `Γ` is typed in a context that binds every name as well. -/
theorem FnBodyOk.weaken {Γ' : Ctx} {ps : List String} {body : Expr} {s : Scheme}
    (h : FnBodyOk T Γ ps body s) (hw : ∀ y, LookupLe Γ Γ' y y) : FnBodyOk T Γ' ps body s := by
  obtain ⟨pts, r, e, hgen, hl, hpts, hr, hb, hn⟩ := h
  exact ⟨pts, r, e, hgen, hl, hpts, hr, hb.weaken (LookupLe.bindParams hw _), hn⟩

end Judgment

section Extend

variable {T : Table} {Γ : Ctx} {E : RtEnv}

/-- A top-level `let` computed to `v`: what `runLets` does. -/
theorem RtEnv.Ok.cons_val (hE : RtEnv.Ok T Γ E) {x : String} (hx : noAtName x = false)
    (hlx : Γ.lookup x = none) (hfx : E.fn? x = none) (hlet : E.let? x = none) {s : Scheme}
    (hsk : s.t.noSk = true) (hsok : s.t.ok s.n = true) {t : Ty} {v : Expr}
    (hvn : v.BindNoAt = true) (hgen : Generalises t s) (hv : HasTypeR T Γ v t .pure) :
    RtEnv.Ok T ((x, .val s) :: Γ) { E with lets := E.lets ++ [(x, v)] } := by
  have hw := LookupLe.cons_fresh (.val s) hlx
  -- the new environment finds the same `fn`s, the same `let`s but `x`, and `x` at `v`
  have hfn : ∀ y, ({ E with lets := E.lets ++ [(x, v)] } : RtEnv).fn? y = E.fn? y := fun y => rfl
  have hlet' : ∀ y, y ≠ x → ({ E with lets := E.lets ++ [(x, v)] } : RtEnv).let? y = E.let? y :=
    fun y hy => by
      have hxy : ¬ x = y := fun h => hy h.symm
      simp [RtEnv.let?, List.find?_append, hxy]
  have hlx' : ({ E with lets := E.lets ++ [(x, v)] } : RtEnv).let? x = some v := by
    have : E.lets.find? (fun p => p.1 == x) = none := by
      simpa [RtEnv.let?] using hlet
    simp [RtEnv.let?, List.find?_append, this]
  have hpr : ∀ y, y ≠ x → ({ E with lets := E.lets ++ [(x, v)] } : RtEnv).isPrint y = E.isPrint y :=
    fun y hy => by simp [RtEnv.isPrint, hfn, hlet' y hy]
  refine ⟨hE.tab, hE.wf, hE.fieldsFlow, ?_, ?_, ?_, ?_⟩
  · intro y b hb
    by_cases hyx : y = x
    · subst hyx
      rw [List.lookup_cons_self] at hb
      cases hb
      exact ⟨0, s, Or.inl rfl, hsk, hsok⟩
    · rw [List.lookup_cons, show (y == x) = false by simpa using hyx] at hb
      exact hE.closed y b hb
  · intro p hp
    rcases List.mem_cons.mp hp with rfl | hp
    · exact hx
    · exact hE.keys p hp
  · intro y n s' hl
    by_cases hyx : y = x
    · subst hyx
      rw [List.lookup_cons_self] at hl
      cases hl
    · rw [List.lookup_cons, show (y == x) = false by simpa using hyx] at hl
      rcases hE.fn y n s' hl with ⟨ps, body, hg, hbody⟩ | ⟨hp, hs⟩
      · exact Or.inl ⟨ps, body, by rw [hfn]; exact hg, hbody.weaken hw⟩
      · exact Or.inr ⟨by rw [hpr y hyx]; exact hp, hs⟩
  · intro y s' hl
    by_cases hyx : y = x
    · subst hyx
      rw [List.lookup_cons_self] at hl
      cases hl
      exact ⟨hfx, v, hlx', hvn, t, hgen, hv.weaken hw⟩
    · rw [List.lookup_cons, show (y == x) = false by simpa using hyx] at hl
      obtain ⟨hf, v', hl', hbn, t', hg, hv'⟩ := hE.val y s' hl
      exact ⟨hf, v', by rw [hlet' y hyx]; exact hl', hbn, t', hg, hv'.weaken hw⟩

/-- A group of top-level `fn`s: what `GroupTy.fnG` does to the context. The new names are fresh `@`
names with closed schemes, each has an entry in `E.fns` whose body is typed in the extended
context. -/
theorem RtEnv.Ok.append_fns (hE : RtEnv.Ok T Γ E) {new : Ctx}
    (hnew : ∀ p ∈ new, ∃ n s, p.2 = .fn n s ∧ noAtName p.1 = false ∧ Γ.lookup p.1 = none ∧
      (∃ ps body, E.fn? p.1 = some (ps, body) ∧ FnBodyOk T (new ++ Γ) ps body s) ∧
      s.t.noSk = true ∧ s.t.ok s.n = true) :
    RtEnv.Ok T (new ++ Γ) E := by
  have hw := LookupLe.append_fresh (Γ := Γ) (new := new) fun p hp => by
    obtain ⟨-, -, -, -, h, -⟩ := hnew p hp
    exact h
  refine ⟨hE.tab, hE.wf, hE.fieldsFlow, ?_, ?_, ?_, ?_⟩
  · intro y b hb
    rw [List.lookup_append] at hb
    cases hl : new.lookup y with
    | some b' =>
      rw [hl] at hb
      cases hb
      obtain ⟨n, s, h2, -, -, -, hsk, hsok⟩ := hnew _ (mem_of_lookup_eq_some hl)
      exact ⟨n, s, Or.inr h2, hsk, hsok⟩
    | none =>
      rw [hl] at hb
      exact hE.closed y b hb
  · intro p hp
    rcases List.mem_append.mp hp with hp | hp
    · obtain ⟨-, -, -, h, -⟩ := hnew p hp
      exact h
    · exact hE.keys p hp
  · intro y n s' hl
    rw [List.lookup_append] at hl
    cases hnl : new.lookup y with
    | some b' =>
      rw [hnl] at hl
      cases hl
      obtain ⟨n0, s0, h2, -, -, ⟨ps, body, hg, hbody⟩, -⟩ := hnew _ (mem_of_lookup_eq_some hnl)
      simp only at h2
      cases h2
      exact Or.inl ⟨ps, body, hg, hbody⟩
    | none =>
      rw [hnl] at hl
      rcases hE.fn y n s' hl with ⟨ps, body, hg, hbody⟩ | h
      · exact Or.inl ⟨ps, body, hg, hbody.weaken hw⟩
      · exact Or.inr h
  · intro y s' hl
    rw [List.lookup_append] at hl
    cases hnl : new.lookup y with
    | some b' =>
      rw [hnl] at hl
      cases hl
      obtain ⟨n0, s0, h2, -⟩ := hnew _ (mem_of_lookup_eq_some hnl)
      simp only at h2
      cases h2
    | none =>
      rw [hnl] at hl
      obtain ⟨hf, v', hl', hbn, t', hg, hv'⟩ := hE.val y s' hl
      exact ⟨hf, v', hl', hbn, t', hg, hv'.weaken hw⟩

end Extend

/-! ### Examples -/

/-- The empty table is well formed. -/
theorem Table.WF.empty : ({} : Table).WF where
  ctorsNe := fun n ti h => by simp [Table.type?] at h
  fields := fun ci hci => by cases hci
  ctorTy := fun ci hci => by cases hci
  tyCtors := fun n ti h => by simp [Table.type?] at h
  tyVars := fun n ti h => by simp [Table.type?] at h

/-- The empty table has sound variances. -/
theorem Table.FieldsFlow.empty : ({} : Table).FieldsFlow := fun c ci h => by
  simp [Table.ctor?] at h

namespace Judgment

/-- A state: `fn id(x) = x` (scheme `∀ a. a -> a`), the prelude's `print_str` and `let k = 1`. -/
def exSafeCtx : Ctx :=
  [("@k", .val ⟨0, .int⟩), ("@id", .fn 1 ⟨1, .arr [.gen 0] (.gen 0) .pure⟩),
    ("@print_str", .fn 1 printScheme)]

/-- The environment of `exSafeCtx`. -/
def exSafeEnv : RtEnv :=
  { fns := [("@id", ["x"], .var "x")], lets := [("@k", .int 1)] }

/-- `exSafeEnv` fits `exSafeCtx`. -/
theorem exSafe_ok : RtEnv.Ok {} exSafeCtx exSafeEnv where
  tab := rfl
  wf := Table.WF.empty
  fieldsFlow := Table.FieldsFlow.empty
  closed := by
    intro x b hb
    by_cases h1 : x = "@k"
    · subst h1
      simp only [exSafeCtx, List.lookup_cons_self, Option.some.injEq] at hb
      subst hb
      exact ⟨0, ⟨0, .int⟩, Or.inl rfl, rfl, rfl⟩
    by_cases h2 : x = "@id"
    · subst h2
      simp [exSafeCtx, List.lookup] at hb
      subst hb
      exact ⟨1, ⟨1, .arr [.gen 0] (.gen 0) .pure⟩, Or.inr rfl, rfl, rfl⟩
    by_cases h3 : x = "@print_str"
    · subst h3
      simp [exSafeCtx, List.lookup] at hb
      subst hb
      exact ⟨1, printScheme, Or.inr rfl, rfl, rfl⟩
    · have e1 : (x == "@k") = false := by simpa using h1
      have e2 : (x == "@id") = false := by simpa using h2
      have e3 : (x == "@print_str") = false := by simpa using h3
      simp [exSafeCtx, List.lookup, e1, e2, e3] at hb
  keys := by
    intro p hp
    simp only [exSafeCtx, List.mem_cons, List.not_mem_nil, or_false] at hp
    rcases hp with rfl | rfl | rfl <;> simp [noAtName]
  fn := by
    intro x n s hl
    by_cases h1 : x = "@k"
    · subst h1
      simp [exSafeCtx] at hl
    by_cases h2 : x = "@id"
    · subst h2
      simp [exSafeCtx, List.lookup] at hl
      obtain ⟨-, rfl⟩ := hl
      refine Or.inl ⟨["x"], .var "x", rfl, [.skolem 0], .skolem 0, .pure, ?_, rfl, ?_, rfl, ?_, rfl⟩
      · exact ⟨rfl, rfl, [0], rfl, by decide, rfl⟩
      · intro u hu
        simp at hu
        subst hu
        rfl
      · exact .var _ "x" (.local (.skolem 0)) _ rfl rfl
    by_cases h3 : x = "@print_str"
    · subst h3
      simp [exSafeCtx, List.lookup] at hl
      obtain ⟨-, rfl⟩ := hl
      exact Or.inr ⟨rfl, rfl⟩
    · have e1 : (x == "@k") = false := by simpa using h1
      have e2 : (x == "@id") = false := by simpa using h2
      have e3 : (x == "@print_str") = false := by simpa using h3
      simp [exSafeCtx, List.lookup, e1, e2, e3] at hl
  val := by
    intro x s hl
    by_cases h1 : x = "@k"
    · subst h1
      simp [exSafeCtx] at hl
      subst hl
      exact ⟨rfl, .int 1, rfl, rfl, .int, ⟨rfl, rfl, [], rfl, by decide, rfl⟩, .int _ 1⟩
    by_cases h2 : x = "@id"
    · subst h2
      simp [exSafeCtx, List.lookup] at hl
    by_cases h3 : x = "@print_str"
    · subst h3
      simp [exSafeCtx, List.lookup] at hl
    · have e1 : (x == "@k") = false := by simpa using h1
      have e2 : (x == "@id") = false := by simpa using h2
      have e3 : (x == "@print_str") = false := by simpa using h3
      simp [exSafeCtx, List.lookup, e1, e2, e3] at hl

/-- `id(k)`: typed `Int`, so its run is not `wrong` (`run_typed`); it ends in `1`. -/
example : (run exSafeEnv 10 (.app (.var "@id") [.var "@k"])).1 ≠ .wrong :=
  (run_typed exSafe_ok (t := .int) (ε := .pure)
    (.app _ (.var "@id") [.var "@k"] (.arr [.int] .int .pure) .pure [.int] [.int] .int .pure .pure
      (.var _ "@id" (.fn 1 ⟨1, .arr [.gen 0] (.gen 0) .pure⟩) _ rfl
        ⟨[.int], rfl, fun u hu => by simp at hu; subst hu; rfl, rfl⟩)
      (Peel.exact [.int] .int .pure)
      (.cons _ _ _ _ _ _ _ (.var _ "@k" (.val ⟨0, .int⟩) .int rfl
        ⟨[], rfl, fun u hu => by simp at hu, rfl⟩) (.nil _))
      (.cons _ _ _ _ .int .nil)) rfl 10).1

#guard (run exSafeEnv 10 (.app (.var "@id") [.var "@k"])).1 == .value (.int 1)

/-- `print_str("hi")`: typed `Unit !{IO}`, not `wrong`; it prints `hi`. -/
example : (run exSafeEnv 10 (.app (.var "@print_str") [.str "hi"])).1 ≠ .wrong :=
  (run_typed exSafe_ok (t := .unit) (ε := .io)
    (.app _ (.var "@print_str") [.str "hi"] (.arr [.str] .unit .io) .pure [.str] [.str] .unit .io
      .pure
      (.var _ "@print_str" (.fn 1 printScheme) _ rfl ⟨[], rfl, fun u hu => by simp at hu, rfl⟩)
      (Peel.exact [.str] .unit .io)
      (.cons _ _ _ _ _ _ _ (.str _ "hi") (.nil _))
      (.cons _ _ _ _ .str .nil)) rfl 10).1

#guard run exSafeEnv 10 (.app (.var "@print_str") [.str "hi"]) == (.value .unit, ["hi"])

/-- `id` at `(Int -> Int)` is the two-parameter arrow `(Int -> Int) -> Int -> Int`, so a call with
two arguments is typed, and the run is not `wrong` but `stuckArity`: `id` takes one (spec §6 rule
1, which T1 allows to get stuck). -/
example : (run exSafeEnv 10
    (.app (.var "@id") [.lam "y" none (.var "y"), .int 3])).1 ≠ .wrong :=
  (run_typed exSafe_ok (t := .int) (ε := .pure)
    (.app _ (.var "@id") [.lam "y" none (.var "y"), .int 3]
      (.arr [.arr [.int] .int .pure, .int] .int .pure) .pure [.arr [.int] .int .pure, .int]
      [.arr [.int] .int .pure, .int] .int .pure .pure
      (.var _ "@id" (.fn 1 ⟨1, .arr [.gen 0] (.gen 0) .pure⟩) _ rfl
        ⟨[.arr [.int] .int .pure], rfl, fun u hu => by simp at hu; subst hu; rfl, rfl⟩)
      (Peel.exact [.arr [.int] .int .pure, .int] .int .pure)
      (.cons _ _ _ _ _ _ _ (.lam _ "y" none (.var "y") .int .int .pure rfl
        (.var _ "y" (.local .int) _ rfl rfl))
        (.cons _ _ _ _ _ _ _ (.int _ 3) (.nil _)))
      (.cons _ _ _ _ (Flows.refl_of_ok _ rfl) (.cons _ _ _ _ .int .nil)))
    (by simp [Expr.BindNoAt, Expr.BindOk, Expr.BindOkList, noAtName]) 10).1

#guard (run exSafeEnv 10 (.app (.var "@id") [.lam "y" none (.var "y"), .int 3])).1 == .stuckArity

/-- No `fn` or `let` of that name: the step is `wrong`, and no typing exists, since the context has
no entry (`HasTypeR.inv_var`). -/
example (t : Ty) (ε : Eff) : ¬ HasTypeR {} exSafeCtx (.var "@f") t ε := fun h => by
  obtain ⟨b, -, hl, -⟩ := h.inv_var Table.WF.empty exSafe_ok.ctxOk
  simp [exSafeCtx, List.lookup] at hl

#guard (Expr.var "@f").step {} == .wrong

end Judgment

end SproutCore
