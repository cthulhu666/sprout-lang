import SproutCore.TableWF
import SproutCore.SolvesExists
import SproutCore.InferHelpers

/-!
# Constructors, patterns and `match`: the soundness lemmas (docs/lean-model-v0.md §9, 2c-4a)

What `infer_sound`'s constructor, constructor-call and `match` cases (2c-4b) need, proved as
standalone lemmas so that `Expr.Src`, `Expr.Surf`, `Ty.surf`, `Decl.Surf` and `infer_sound` stay
as they are. This file sits below `InferSound.lean`; 2c-4b makes each case a call into it.

* `InferOkAt rules e`: `infer_sound`'s conclusion at `e`, without the `Src` and `Surf` premises.
  `inferArms_sound` and `matchE_sound` take it for the
  scrutinee and each branch body; 2c-4b discharges it from the widened induction.
* `Table.WF.empty`, `Ty.app_of_field`, `infer_ctor_sound`: the empty table is well formed, a closed
  canonical type is fixed by every grounding, and the constructor case gives `HasType.ctor`.
* `ctorArity_good` (`InferHelpers.lean`), `arityOk_full`: a constructor call's arity, and the full
  `ArityOk` (`arityOk_of_good` of `InferSound.lean` is vacuous on a constructor).
* `checkPat_sound`, `checkPats_sound`: every `θ` that solves the state after a pattern gives
  `PatOk`/`PatsOk` at the grounded types, with the bindings grounded; the binder names are
  distinct. `Env.app_bindPat`: `bindPat` under `θ` is `bindParams` of the grounded bindings.
* `inferArms_sound`: the fold gives `ArmsTy` at the grounded types, and each pattern is `PatOk`.
* `matchE_sound`: the whole `match` case, `HasType.matchE`.

## Grounding stability

The checker decides `covers` and `unreachableAt` on `st = zonk ts`, which may hold metavariables
the state leaves unbound. The judgment reads them at `Ty.app θ ts` for any `θ` solving the state,
and such a `θ` may bind them, which can change either answer: `covers` of `[true, false]` is
false at a metavariable and true at `Bool`, and a metavariable grounded to `Bool` can turn on
`unreachableAt`'s `prev.contains (.bool true) && …` clause. So `matchE_sound` first shows every
pattern *fits* `st`, which rules both out:

* `Pat.Fits tab p t`: the shape of `p` is one `t` has (a literal its base type, a tuple pattern a
  tuple of its arity, a constructor pattern `ci.ty` at `ci.nparams` arguments with the
  sub-patterns fitting the fields). A catch-all fits anything.
* `fits_of_patOk`: a derivable `PatOk` fits. `Flows` keeps heads (`flows_ref`).
* `fits_zonk`: a pattern that fits `Ty.app θ t` for every `θ` solving a state fits `t`, when the
  state leaves the metavariables of `t` unbound: `exists_solves_with` grounds one to a type the
  pattern refuses.
* `covers_ref`, `unreachableAt_ref`: if every pattern fits `t` and `u` refines `t`, `covers` and
  `unreachableAt` agree at `t` and `u`. `Table.CtorsNe` (from `Table.WF`) closes the one case a
  catch-all alone reaches: `ti.ctors.all done` on an ADT with no branch before it.

**The arrow gap.** `Ty.app` and `Ty.inst` rebuild arrows through `mkArr`; the checker's `instTy`
does not. So `Ty.app θ (instTy args f)` and `instTy (args.map (Ty.app θ)) f` differ inside arrows.
A relation bridges it, not a second substitution: `Ty.Ref t u` says `u` is `t` with metavariables
replaced and arrows replaced by any arrow. `covers`, `ctorComplete`, `branchUnreachable` and
`unreachableAt` never look inside an arrow (a pattern
meets one only as a catch-all), so they respect `Ty.Ref`, and so does `Pat.Fits` (`Pat.fits_ref`).
`Ty.ref_app`: `Ty.app θ t` refines `t`, for every `θ`; no premise that `θ`'s images are solved.
-/

namespace SproutCore

open Judgment

set_option linter.unusedVariables false

/-! ### The body premise -/

/-- `infer_sound`'s conclusion at the subterm `e`, with the environment, the continuation and the
state left open, and without the `Src` and `Surf` premises: `inferArms_sound` and `matchE_sound`
take this for the scrutinee and for each branch body. -/
abbrev InferOkAt (rules : Rules) (e : Expr) : Prop :=
  ∀ {env : Env} {Q : Ty × Eff → CState → Prop} {s : CState}, s.WF → s.NF → Env.WF s.sz env →
    Env.NF env →
    (∀ t ε s', Ext s s' → s'.WF → Ty.WF s'.sz 0 t → t.NF →
      (∀ θ, Solves θ s' → HasType rules.tab (Env.app θ env) e (Ty.app θ t) ε) → Q (t, ε) s') →
    Wp (infer rules env e) Q s

/-! ### The empty table -/

/-- The table of a program with no `type` declaration, and `Rules`' default. -/
theorem Table.WF.empty : ({} : Table).WF := by
  refine ⟨?_, ?_, ?_, ?_, ?_⟩
  · intro n ti h; simp [Table.type?] at h
  · intro ci h; simp at h
  · intro ci h; simp at h
  · intro n ti h; simp [Table.type?] at h
  · intro n ti h; simp [Table.type?] at h

/-! ### Constructors -/

mutual
/-- A canonical type with no metavariable is fixed by any grounding; `.gen`, `.skolem` and
`.named` are left alone. -/
theorem Ty.app_of_field (θ : Nat → Ty) :
    ∀ t : Ty, metasOf t = [] → t.Canon → Ty.app θ t = t
  | .mv n, h, _ => by simp [metasOf] at h
  | .named _, _, _ => rfl
  | .skolem _, _, _ => rfl
  | .gen _, _, _ => rfl
  | .int, _, _ => rfl
  | .bool, _, _ => rfl
  | .str, _, _ => rfl
  | .unit, _, _ => rfl
  | .tup ts, h, hc => by
    simp only [metasOf] at h
    simp only [Ty.Canon] at hc
    simp only [Ty.app, Ty.appList_of_field θ ts h hc]
  | .arr ps r e, h, hc => by
    simp only [metasOf, List.append_eq_nil_iff] at h
    obtain ⟨hps, hr, hmg⟩ := hc
    simp only [Ty.app, Ty.appList_of_field θ ps h.1 hps, Ty.app_of_field θ r h.2 hr]
    exact mkArr_keep hmg
  | .adt _ ts, h, hc => by
    simp only [metasOf] at h
    simp only [Ty.Canon] at hc
    simp only [Ty.app, Ty.appList_of_field θ ts h hc]

theorem Ty.appList_of_field (θ : Nat → Ty) :
    ∀ ts : List Ty, metasOfList ts = [] → Ty.CanonList ts → Ty.appList θ ts = ts
  | [], _, _ => rfl
  | t :: ts, h, hc => by
    simp only [metasOfList, List.append_eq_nil_iff] at h
    simp only [Ty.appList, Ty.app_of_field θ t h.1 hc.1, Ty.appList_of_field θ ts h.2 hc.2]
end


/-- A table type is fixed by every grounding. -/
theorem Ty.Field.app {g : Nat} {t : Ty} (h : Ty.Field g t) (θ : Nat → Ty) : Ty.app θ t = t :=
  Ty.app_of_field θ t (List.eq_nil_iff_forall_not_mem.mpr fun m hm => absurd (h.wf.1 m hm) (by omega))
    h.canon

/-- The constructor case of `infer` in the form `infer_sound` uses. -/
theorem infer_ctor_sound {rules : Rules} (htab : rules.tab.WF) (env : Env) (c : String)
    {Q : Ty × Eff → CState → Prop} {s : CState} (hs : s.WF)
    (h : ∀ t s', Ext s s' → s'.WF → Ty.WF s'.sz 0 t → t.NF →
      (∀ θ, Solves θ s' → HasType rules.tab (Env.app θ env) (.ctor c) (Ty.app θ t) .pure) →
        Q (t, .pure) s') :
    Wp (infer rules env (.ctor c)) Q s := by
  refine infer_ctor_wf env c hs htab ?_
  intro t s' e hs' hw hn hc hk ⟨ci, ms, hci, hsz, hmv, ht⟩
  refine h t s' e hs' hw hn ?_
  intro θ hθ
  have hf := htab.ctor_scheme hci
  subst ht
  rw [app_instTy θ hθ.solved ms ci.scheme (fun i hi => hsz ▸ hf.wf.2 i hi), hf.app θ]
  refine HasType.ctor _ c ci (ms.toList.map (Ty.app θ)) hci (by simp [hsz]) ?_
  intro u hu
  obtain ⟨v, hv, rfl⟩ := List.mem_map.mp hu
  obtain ⟨j, rfl⟩ := hmv v (Array.mem_toList_iff.mp hv)
  exact hθ.solved j


/-! ### A constructor call's arity -/

/-- The two arity checks give the judgment's `ArityOk`, constructor half included: the `fn` half
is `arityOk_fn_half` (`InferHelpers.lean`). 2c-4b replaces `arityOk_of_good` (`InferSound.lean`),
which leaves the constructor half vacuous, by this. -/
theorem arityOk_full (T : Table) (θ : Nat → Ty) {env : Env} {f : Expr} {n : Nat}
    (h : ArityGood env f n) (hc : CtorArityGood T f n) : ArityOk T (Env.app θ env) f n :=
  ⟨arityOk_fn_half θ h, hc⟩

/-! ### Patterns -/

/-- `bindPat` under a grounding is `bindParams` of the grounded bindings. -/
theorem Env.app_bindPat (θ : Nat → Ty) (bs : List (String × Ty)) (env : Env) :
    Env.app θ (bindPat env bs) = bindParams (Env.app θ env) (bs.map fun b => (b.1, Ty.app θ b.2)) := by
  unfold bindPat
  induction bs generalizing env with
  | nil => rfl
  | cons b bs ih =>
    obtain ⟨x, t⟩ := b
    simp only [List.foldl_cons, List.map_cons]
    rw [ih]
    simp [bindParams, Env.app_cons, Bind.app]

/-- When `checkPats`'s duplicate test finds nothing, the binder names of the first pattern miss
those of the rest, so the two lists of names join into one without repeats. -/
theorem nodup_of_find_none {b rest : List (String × Ty)} (hb : (b.map (·.1)).Nodup)
    (hr : (rest.map (·.1)).Nodup)
    (hn : b.find? (fun (x, _) => rest.any fun (y, _) => y == x) = none) :
    ((b ++ rest).map (·.1)).Nodup := by
  rw [List.map_append, List.nodup_append]
  refine ⟨hb, hr, ?_⟩
  intro x hx y hy hxy
  subst hxy
  obtain ⟨⟨x', u⟩, hxu, rfl⟩ := List.mem_map.mp hx
  obtain ⟨⟨y', u'⟩, hyu, hy'⟩ := List.mem_map.mp hy
  have := List.find?_eq_none.mp hn (x', u) hxu
  apply this
  simp only [List.any_eq_true]
  exact ⟨(y', u'), hyu, by simpa using hy'⟩

mutual
/-- A pattern checked against a type in range and named-free binds types in range and named-free,
and exactly the names of `Pat.vars p`, in order and distinct. Every grounding that solves the
final state gives `PatOk` at the grounded types (the bindings grounded too). -/
theorem checkPat_sound (tab : Table) (htab : tab.WF) :
    ∀ (p : Pat) (t : Ty) (Q : List (String × Ty) → CState → Prop) (s : CState), s.WF → s.NF →
    Ty.WF s.sz 0 t → t.NF →
    (∀ bs s', Ext s s' → s'.WF → (∀ b ∈ bs, Ty.WF s'.sz 0 b.2) → (∀ b ∈ bs, b.2.NF) →
      bs.map (·.1) = p.vars → p.vars.Nodup →
      (∀ θ, Solves θ s' →
        PatOk tab p (Ty.app θ t) (bs.map fun b => (b.1, Ty.app θ b.2))) → Q bs s') →
    Wp (checkPat tab p t) Q s
  | .wild, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    exact Wp.pure' (h [] s (Ext.refl _) hs (by simp) (by simp) (by simp [Pat.vars])
      (by simp [Pat.vars]) fun θ _ => by simpa using PatOk.wild _)
  | .var x, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.pure' (h [(x, t)] s (Ext.refl _) hs ?_ ?_ (by simp [Pat.vars])
      (by simp [Pat.vars]) fun θ _ => by simpa using PatOk.var x _)
    · simpa using ht
    · simpa using htn
  | .int n, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.bind (flow_sound hs hnf ht htn Ty.WF_int Ty.NF_int ?_)
    intro s1 e1 hs1 hfl
    exact Wp.pure' (h [] s1 e1 hs1 (by simp) (by simp) (by simp [Pat.vars]) (by simp [Pat.vars])
      fun θ hθ => by simpa using PatOk.int n _ (hfl θ hθ))
  | .bool b, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.bind (flow_sound hs hnf ht htn Ty.WF_bool Ty.NF_bool ?_)
    intro s1 e1 hs1 hfl
    exact Wp.pure' (h [] s1 e1 hs1 (by simp) (by simp) (by simp [Pat.vars]) (by simp [Pat.vars])
      fun θ hθ => by simpa using PatOk.bool b _ (hfl θ hθ))
  | .str x, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.bind (flow_sound hs hnf ht htn Ty.WF_str Ty.NF_str ?_)
    intro s1 e1 hs1 hfl
    exact Wp.pure' (h [] s1 e1 hs1 (by simp) (by simp) (by simp [Pat.vars]) (by simp [Pat.vars])
      fun θ hθ => by simpa using PatOk.str x _ (hfl θ hθ))
  | .unit, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.bind (flow_sound hs hnf ht htn Ty.WF_unit Ty.NF_unit ?_)
    intro s1 e1 hs1 hfl
    exact Wp.pure' (h [] s1 e1 hs1 (by simp) (by simp) (by simp [Pat.vars]) (by simp [Pat.vars])
      fun θ hθ => by simpa using PatOk.unit _ (hfl θ hθ))
  | .tup ps, t, Q, s, hs, hnf, ht, htn, h => by
    unfold checkPat
    refine Wp.bind (freshN_wp ps.length hs ?_)
    intro ms s1 e1 hs1 hlen hwf hmv _
    have hnm : ∀ u ∈ ms, u.NF := fun u hu => by
      obtain ⟨j, rfl⟩ := hmv u hu
      exact Ty.NF_mv
    refine Wp.bind (flow_sound hs1 (e1.nf hnf) (ht.mono e1.sz (Nat.le_refl _)) htn
      (Ty.WF_tup.mpr hwf) (Ty.NF_tup.mpr hnm) ?_)
    intro s2 e2 hs2 hfl
    refine checkPats_sound tab htab ps ms _ s2 hlen.symm hs2 ((e1.trans e2).nf hnf)
      (fun u hu => (hwf u hu).mono e2.sz (Nat.le_refl _)) hnm ?_
    intro bs s3 e3 hs3 hw hn hv hnd hps
    refine h bs s3 ((e1.trans e2).trans e3) hs3 hw hn (by simpa [Pat.vars] using hv)
      (by simpa [Pat.vars] using hnd) ?_
    intro θ hθ
    have hms : ∀ u ∈ ms.map (Ty.app θ), u.Solved := fun u hu => by
      obtain ⟨v, hv, rfl⟩ := List.mem_map.mp hu
      obtain ⟨j, rfl⟩ := hmv v hv
      exact hθ.solved j
    have hf := hfl θ (hθ.back e3)
    rw [Ty.app_tup] at hf
    exact PatOk.tup ps _ _ _ hms hf (hps θ hθ)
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
        intro s2 e2 hs2 hfl
        have hms : ∀ u ∈ ms.toArray, ∃ j, u = .mv j ∧ j < s1.sz := fun u hu => by
          obtain ⟨j, rfl⟩ := hmv u (by simpa using hu)
          exact ⟨j, rfl, Ty.WF_mv.mp (hwf _ (by simpa using hu))⟩
        have hfs : ∀ f ∈ ci.fields, Ty.Field ci.nparams f :=
          htab.fields ci (List.mem_of_find?_eq_some hci)
        have hlen2 : ps.length = (ci.fields.map (instTy ms.toArray)).length := by
          simpa using hlen
        refine checkPats_sound tab htab ps _ _ s2 hlen2 hs2 ((e1.trans e2).nf hnf) ?_ ?_ ?_
        · intro u hu
          obtain ⟨f, hf, rfl⟩ := List.mem_map.mp hu
          exact ((hfs f hf).inst (by simp [hlen']) hms).1.mono e2.sz (Nat.le_refl _)
        · intro u hu
          obtain ⟨f, hf, rfl⟩ := List.mem_map.mp hu
          exact ((hfs f hf).inst (by simp [hlen']) hms).2.1
        · intro bs s3 e3 hs3 hw hn hv hnd hps
          refine h bs s3 ((e1.trans e2).trans e3) hs3 hw hn (by simpa [Pat.vars] using hv)
            (by simpa [Pat.vars] using hnd) ?_
          intro θ hθ
          have hmsol : ∀ u ∈ ms.map (Ty.app θ), u.Solved := fun u hu => by
            obtain ⟨v, hv, rfl⟩ := List.mem_map.mp hu
            obtain ⟨j, rfl⟩ := hmv v hv
            exact hθ.solved j
          have hf := hfl θ (hθ.back e3)
          rw [Ty.app_adt] at hf
          have hfld : (ci.fields.map (instTy ms.toArray)).map (Ty.app θ) =
              ci.fields.map (·.inst (ms.map (Ty.app θ))) := by
            rw [List.map_map]
            refine List.map_congr_left fun f hf' => ?_
            simp only [Function.comp]
            rw [app_instTy θ hθ.solved ms.toArray f (fun i hi => by
                simpa [hlen'] using (hfs f hf').wf.2 i hi), (hfs f hf').app θ]
          have hps' := hps θ hθ
          rw [hfld] at hps'
          exact PatOk.ctor c ps _ ci _ _ hci (by simpa using hlen) (by simp [hlen'])
            hmsol hf hps'
      · exact Wp.reject' _ _
    · exact Wp.reject' _ _

/-- `checkPat_sound` for a list of patterns against a list of types; the duplicate test of
`checkPats` gives the distinct names. -/
theorem checkPats_sound (tab : Table) (htab : tab.WF) :
    ∀ (ps : List Pat) (ts : List Ty) (Q : List (String × Ty) → CState → Prop) (s : CState),
    ps.length = ts.length → s.WF → s.NF → (∀ t ∈ ts, Ty.WF s.sz 0 t) → (∀ t ∈ ts, t.NF) →
    (∀ bs s', Ext s s' → s'.WF → (∀ b ∈ bs, Ty.WF s'.sz 0 b.2) → (∀ b ∈ bs, b.2.NF) →
      bs.map (·.1) = Pat.varsList ps → (Pat.varsList ps).Nodup →
      (∀ θ, Solves θ s' →
        PatsOk tab ps (ts.map (Ty.app θ)) (bs.map fun b => (b.1, Ty.app θ b.2))) → Q bs s') →
    Wp (checkPats tab ps ts) Q s
  | [], [], Q, s, _, hs, hnf, hw, hn, h => by
    unfold checkPats
    exact Wp.pure' (h [] s (Ext.refl _) hs (by simp) (by simp) (by simp [Pat.varsList])
      (by simp [Pat.varsList]) fun θ _ => by simpa using PatsOk.nil)
  | [], _ :: _, _, _, hl, _, _, _, _, _ => by simp at hl
  | _ :: _, [], _, _, hl, _, _, _, _, _ => by simp at hl
  | p :: ps, t :: ts, Q, s, hl, hs, hnf, hw, hn, h => by
    unfold checkPats
    refine Wp.bind (checkPat_sound tab htab p t _ s hs hnf (hw t (List.mem_cons_self ..))
      (hn t (List.mem_cons_self ..)) ?_)
    intro b s1 e1 hs1 hbw hbn hbv hbd hbp
    refine Wp.bind (checkPats_sound tab htab ps ts _ s1 (by simpa using hl) hs1 (e1.nf hnf)
      (fun u hu => (hw u (List.mem_cons_of_mem _ hu)).mono e1.sz (Nat.le_refl _))
      (fun u hu => hn u (List.mem_cons_of_mem _ hu)) ?_)
    intro rest s2 e2 hs2 hrw hrn hrv hrd hrp
    split
    · exact Wp.reject' _ _
    · rename_i hfind
      have hnone : b.find? (fun (x, _) => rest.any fun (y, _) => y == x) = none := by
        cases hh : b.find? (fun (x, _) => rest.any fun (y, _) => y == x) with
        | none => rfl
        | some r => exact absurd hh (hfind r.1 r.2)
      have hnd : ((b ++ rest).map (·.1)).Nodup :=
        nodup_of_find_none (by rw [hbv]; exact hbd) (by rw [hrv]; exact hrd) hnone
      refine Wp.pure' (h (b ++ rest) s2 (e1.trans e2) hs2 ?_ ?_ ?_ ?_ ?_)
      · intro x hx
        rcases List.mem_append.mp hx with hx | hx
        · exact (hbw x hx).mono e2.sz (Nat.le_refl _)
        · exact hrw x hx
      · intro x hx
        rcases List.mem_append.mp hx with hx | hx
        · exact hbn x hx
        · exact hrn x hx
      · simp [List.map_append, hbv, hrv, Pat.varsList]
      · rw [Pat.varsList, ← hbv, ← hrv, ← List.map_append]
        exact hnd
      · intro θ hθ
        have h1 := hbp θ (hθ.back e2)
        have h2 := hrp θ hθ
        simp only [List.map_cons, List.map_append]
        exact PatsOk.cons p ps _ _ _ _ h1 h2
end

/-! ### Refining a type (the arrow gap, above) -/

mutual
/-- `Ty.Ref t u`: `u` is `t` with metavariables replaced by any type and arrows by any arrow. -/
def Ty.Ref : Ty → Ty → Prop
  | .mv _, _ => True
  | .named s, u => u = .named s
  | .skolem n, u => u = .skolem n
  | .gen n, u => u = .gen n
  | .int, u => u = .int
  | .bool, u => u = .bool
  | .str, u => u = .str
  | .unit, u => u = .unit
  | .tup ts, u => ∃ us, u = .tup us ∧ Ty.RefList ts us
  | .arr .., u => ∃ ps r e, u = .arr ps r e
  | .adt n ts, u => ∃ us, u = .adt n us ∧ Ty.RefList ts us

def Ty.RefList : List Ty → List Ty → Prop
  | [], [] => True
  | t :: ts, u :: us => Ty.Ref t u ∧ Ty.RefList ts us
  | _, _ => False
end

theorem Ty.RefList.length : ∀ {ts us : List Ty}, Ty.RefList ts us → ts.length = us.length
  | [], [], _ => rfl
  | _ :: ts, _ :: us, h => by simp [Ty.RefList.length (ts := ts) (us := us) h.2]
  | [], _ :: _, h => by simp [Ty.RefList] at h
  | _ :: _, [], h => by simp [Ty.RefList] at h

mutual
theorem Ty.Ref.refl : ∀ t : Ty, Ty.Ref t t
  | .mv _ => trivial
  | .named _ => rfl
  | .skolem _ => rfl
  | .gen _ => rfl
  | .int => rfl
  | .bool => rfl
  | .str => rfl
  | .unit => rfl
  | .tup ts => ⟨ts, rfl, Ty.RefList.refl ts⟩
  | .arr ps r e => ⟨ps, r, e, rfl⟩
  | .adt n ts => ⟨ts, rfl, Ty.RefList.refl ts⟩

theorem Ty.RefList.refl : ∀ ts : List Ty, Ty.RefList ts ts
  | [] => trivial
  | t :: ts => ⟨Ty.Ref.refl t, Ty.RefList.refl ts⟩
end

theorem Ty.RefList.getElem : ∀ {ts us : List Ty}, Ty.RefList ts us →
    ∀ i (h1 : i < ts.length) (h2 : i < us.length), Ty.Ref ts[i] us[i]
  | [], [], _, i, h1, _ => by simp at h1
  | [], _ :: _, h, _, _, _ => by simp [Ty.RefList] at h
  | _ :: _, [], h, _, _, _ => by simp [Ty.RefList] at h
  | t :: ts, u :: us, h, 0, _, _ => by simpa using h.1
  | t :: ts, u :: us, h, i + 1, h1, h2 => by
    simpa using Ty.RefList.getElem (ts := ts) (us := us) h.2 i (by simpa using h1) (by simpa using h2)

theorem mkArr_arr (ps : List Ty) (r : Ty) (e : Eff) : ∃ ps' r' e', mkArr ps r e = .arr ps' r' e' := by
  unfold mkArr
  split
  · split
    · exact ⟨_, _, _, rfl⟩
    · exact ⟨_, _, _, rfl⟩
  · exact ⟨_, _, _, rfl⟩

mutual
theorem Ty.ref_app (θ : Nat → Ty) : ∀ t : Ty, Ty.Ref t (Ty.app θ t)
  | .mv _ => trivial
  | .named _ => rfl
  | .skolem _ => rfl
  | .gen _ => rfl
  | .int => rfl
  | .bool => rfl
  | .str => rfl
  | .unit => rfl
  | .tup ts => ⟨_, rfl, Ty.refList_app θ ts⟩
  | .arr ps r e => mkArr_arr (Ty.appList θ ps) (Ty.app θ r) e
  | .adt n ts => ⟨_, rfl, Ty.refList_app θ ts⟩

theorem Ty.refList_app (θ : Nat → Ty) : ∀ ts : List Ty, Ty.RefList ts (Ty.appList θ ts)
  | [] => trivial
  | t :: ts => ⟨Ty.ref_app θ t, Ty.refList_app θ ts⟩
end

mutual
/-- Instantiating at refining arguments refines. -/
theorem Ty.ref_instTy {args args' : List Ty} (hr : Ty.RefList args args') :
    ∀ f : Ty, (∀ i ∈ gensOf f, i < args.length) →
      Ty.Ref (instTy args.toArray f) (instTy args'.toArray f)
  | .gen i, h => by
    have hi : i < args.length := h i (by simp [gensOf])
    have hi' : i < args'.length := hr.length ▸ hi
    rw [instTy_gen_eq _ i (by simpa using hi), instTy_gen_eq _ i (by simpa using hi')]
    simpa using Ty.RefList.getElem hr i hi hi'
  | .mv n, _ => by simp only [instTy]; trivial
  | .named s, _ => by simp only [instTy]; rfl
  | .skolem n, _ => by simp only [instTy]; rfl
  | .int, _ => by simp only [instTy]; rfl
  | .bool, _ => by simp only [instTy]; rfl
  | .str, _ => by simp only [instTy]; rfl
  | .unit, _ => by simp only [instTy]; rfl
  | .tup fs, h => by
    simp only [instTy]
    exact ⟨_, rfl, Ty.refList_instTy hr fs (by simpa [gensOf] using h)⟩
  | .arr ps r e, _ => by simp only [instTy]; exact ⟨_, _, _, rfl⟩
  | .adt n fs, h => by
    simp only [instTy]
    exact ⟨_, rfl, Ty.refList_instTy hr fs (by simpa [gensOf] using h)⟩

theorem Ty.refList_instTy {args args' : List Ty} (hr : Ty.RefList args args') :
    ∀ fs : List Ty, (∀ i ∈ gensOfList fs, i < args.length) →
      Ty.RefList (instTyList args.toArray fs) (instTyList args'.toArray fs)
  | [], _ => trivial
  | f :: fs, h => by
    simp only [gensOfList, List.mem_append] at h
    exact ⟨Ty.ref_instTy hr f fun i hi => h i (Or.inl hi),
      Ty.refList_instTy hr fs fun i hi => h i (Or.inr hi)⟩
end

mutual
/-- Instantiating at grounded arguments, against grounding the instance. -/
theorem Ty.ref_instTy_app (θ : Nat → Ty) (args : List Ty) :
    ∀ f : Ty, (∀ i ∈ gensOf f, i < args.length) →
      Ty.Ref (instTy (args.map (Ty.app θ)).toArray f) (Ty.app θ (instTy args.toArray f))
  | .gen i, h => by
    have hi : i < args.length := h i (by simp [gensOf])
    rw [instTy_gen_eq _ i (by simpa using hi), instTy_gen_eq _ i (by simpa using hi)]
    simpa using Ty.Ref.refl _
  | .mv n, _ => by simp only [instTy, Ty.app, Ty.Ref]
  | .named s, _ => by simp only [instTy, Ty.app]; rfl
  | .skolem n, _ => by simp only [instTy, Ty.app]; rfl
  | .int, _ => by simp only [instTy, Ty.app]; rfl
  | .bool, _ => by simp only [instTy, Ty.app]; rfl
  | .str, _ => by simp only [instTy, Ty.app]; rfl
  | .unit, _ => by simp only [instTy, Ty.app]; rfl
  | .tup fs, h => by
    simp only [instTy, Ty.app]
    exact ⟨_, rfl, Ty.refList_instTy_app θ args fs (by simpa [gensOf] using h)⟩
  | .arr ps r e, _ => by
    simp only [instTy, Ty.app]
    obtain ⟨a, b, c, h⟩ := mkArr_arr (Ty.appList θ (instTyList args.toArray ps))
      (Ty.app θ (instTy args.toArray r)) e
    rw [h]
    exact ⟨_, _, _, rfl⟩
  | .adt n fs, h => by
    simp only [instTy, Ty.app]
    exact ⟨_, rfl, Ty.refList_instTy_app θ args fs (by simpa [gensOf] using h)⟩

theorem Ty.refList_instTy_app (θ : Nat → Ty) (args : List Ty) :
    ∀ fs : List Ty, (∀ i ∈ gensOfList fs, i < args.length) →
      Ty.RefList (instTyList (args.map (Ty.app θ)).toArray fs)
        (Ty.appList θ (instTyList args.toArray fs))
  | [], _ => trivial
  | f :: fs, h => by
    simp only [gensOfList, List.mem_append] at h
    exact ⟨Ty.ref_instTy_app θ args f fun i hi => h i (Or.inl hi),
      Ty.refList_instTy_app θ args fs fun i hi => h i (Or.inr hi)⟩
end

mutual
/-- The judgment's instance against the checker's, at refining arguments. -/
theorem Ty.ref_inst_instTy {ms args : List Ty} (hr : Ty.RefList ms args) :
    ∀ f : Ty, (∀ i ∈ gensOf f, i < ms.length) →
      Ty.Ref (Ty.inst ms f) (instTy args.toArray f)
  | .gen i, h => by
    have hi : i < ms.length := h i (by simp [gensOf])
    have hi' : i < args.length := hr.length ▸ hi
    rw [instTy_gen_eq _ i (by simpa using hi')]
    simpa [Ty.inst, List.getD_eq_getElem?_getD, hi] using Ty.RefList.getElem hr i hi hi'
  | .mv n, _ => by simp only [instTy, Ty.inst]; trivial
  | .named s, _ => by simp only [instTy, Ty.inst]; rfl
  | .skolem n, _ => by simp only [instTy, Ty.inst]; rfl
  | .int, _ => by simp only [instTy, Ty.inst]; rfl
  | .bool, _ => by simp only [instTy, Ty.inst]; rfl
  | .str, _ => by simp only [instTy, Ty.inst]; rfl
  | .unit, _ => by simp only [instTy, Ty.inst]; rfl
  | .tup fs, h => by
    simp only [instTy, Ty.inst]
    exact ⟨_, rfl, Ty.refList_inst_instTy hr fs (by simpa [gensOf] using h)⟩
  | .arr ps r e, _ => by
    simp only [instTy, Ty.inst]
    obtain ⟨a, b, c, h⟩ := mkArr_arr (Ty.instList ms ps) (Ty.inst ms r) e
    rw [h]
    exact ⟨_, _, _, rfl⟩
  | .adt n fs, h => by
    simp only [instTy, Ty.inst]
    exact ⟨_, rfl, Ty.refList_inst_instTy hr fs (by simpa [gensOf] using h)⟩

theorem Ty.refList_inst_instTy {ms args : List Ty} (hr : Ty.RefList ms args) :
    ∀ fs : List Ty, (∀ i ∈ gensOfList fs, i < ms.length) →
      Ty.RefList (Ty.instList ms fs) (instTyList args.toArray fs)
  | [], _ => trivial
  | f :: fs, h => by
    simp only [gensOfList, List.mem_append] at h
    exact ⟨Ty.ref_inst_instTy hr f fun i hi => h i (Or.inl hi),
      Ty.refList_inst_instTy hr fs fun i hi => h i (Or.inr hi)⟩
end

mutual
/-- The shape of a pattern is one `t` has (`covers` reads no more of `t`). -/
def Pat.Fits (tab : Table) : Pat → Ty → Prop
  | .wild, _ => True
  | .var _, _ => True
  | .int _, t => t = .int
  | .bool _, t => t = .bool
  | .str _, t => t = .str
  | .unit, t => t = .unit
  | .tup ps, t => ∃ ts, t = .tup ts ∧ Pat.FitsList tab ps ts
  | .ctor c ps, t => ∃ ci args, tab.ctor? c = some ci ∧ t = .adt ci.ty args ∧
      args.length = ci.nparams ∧ Pat.FitsList tab ps (ci.fields.map (instTy args.toArray))

/-- Patterns against types, pairwise, of one length. -/
def Pat.FitsList (tab : Table) : List Pat → List Ty → Prop
  | [], [] => True
  | p :: ps, t :: ts => Pat.Fits tab p t ∧ Pat.FitsList tab ps ts
  | _, _ => False
end

theorem Pat.FitsList.getElem {tab : Table} : ∀ {ps : List Pat} {ts : List Ty},
    Pat.FitsList tab ps ts → ∀ i (h1 : i < ps.length) (h2 : i < ts.length),
      Pat.Fits tab ps[i] ts[i]
  | [], [], _, i, h1, _ => by simp at h1
  | [], _ :: _, h, _, _, _ => by simp [Pat.FitsList] at h
  | _ :: _, [], h, _, _, _ => by simp [Pat.FitsList] at h
  | p :: ps, t :: ts, h, 0, _, _ => by simpa using h.1
  | p :: ps, t :: ts, h, i + 1, h1, h2 => by
    simpa using Pat.FitsList.getElem (ps := ps) (ts := ts) h.2 i (by simpa using h1)
      (by simpa using h2)

/-- A premise over each of a list's types is one over the list's `gen`s. -/
theorem gensOfList_of_forall {fs : List Ty} {P : Nat → Prop} (h : ∀ f ∈ fs, ∀ i ∈ gensOf f, P i) :
    ∀ i ∈ gensOfList fs, P i := fun i hi => by
  obtain ⟨f, hf, hi'⟩ := mem_gensOfList.mp hi
  exact h f hf i hi'

/-- The instances of a constructor's fields at refining arguments refine. -/
theorem refList_fields {args us : List Ty} (hr : Ty.RefList args us) {fs : List Ty}
    (h : ∀ f ∈ fs, ∀ i ∈ gensOf f, i < args.length) :
    Ty.RefList (fs.map (instTy args.toArray)) (fs.map (instTy us.toArray)) := by
  simpa only [instTyList_eq_map] using Ty.refList_instTy hr fs (gensOfList_of_forall h)

mutual
/-- `Pat.Fits` is stable under `Ty.Ref`: a pattern that fits `t` fits whatever refines it. -/
theorem Pat.fits_ref (tab : Table) (htab : tab.WF) :
    ∀ (p : Pat) (t u : Ty), Ty.Ref t u → Pat.Fits tab p t → Pat.Fits tab p u
  | .wild, _, _, _, _ => trivial
  | .var _, _, _, _, _ => trivial
  | .int _, t, u, hr, h => by
    simp only [Pat.Fits] at h ⊢
    subst h
    simpa [Ty.Ref] using hr
  | .bool _, t, u, hr, h => by
    simp only [Pat.Fits] at h ⊢
    subst h
    simpa [Ty.Ref] using hr
  | .str _, t, u, hr, h => by
    simp only [Pat.Fits] at h ⊢
    subst h
    simpa [Ty.Ref] using hr
  | .unit, t, u, hr, h => by
    simp only [Pat.Fits] at h ⊢
    subst h
    simpa [Ty.Ref] using hr
  | .tup ps, t, u, hr, h => by
    obtain ⟨ts, rfl, hl⟩ := h
    obtain ⟨us, rfl, hrl⟩ := hr
    exact ⟨us, rfl, Pat.fitsList_ref tab htab ps ts us hrl hl⟩
  | .ctor c ps, t, u, hr, h => by
    obtain ⟨ci, args, hci, rfl, hlen, hl⟩ := h
    obtain ⟨us, rfl, hrl⟩ := hr
    refine ⟨ci, us, hci, rfl, hrl.length ▸ hlen, ?_⟩
    refine Pat.fitsList_ref tab htab ps _ _ (refList_fields hrl fun f hf i hi => ?_) hl
    rw [hlen]
    exact (htab.fields ci (List.mem_of_find?_eq_some hci) f hf).wf.2 i hi

theorem Pat.fitsList_ref (tab : Table) (htab : tab.WF) :
    ∀ (ps : List Pat) (ts us : List Ty), Ty.RefList ts us → Pat.FitsList tab ps ts →
      Pat.FitsList tab ps us
  | [], [], [], _, _ => trivial
  | [], [], _ :: _, hr, _ => by simp [Ty.RefList] at hr
  | [], _ :: _, _, _, h => by simp [Pat.FitsList] at h
  | _ :: _, [], _, _, h => by simp [Pat.FitsList] at h
  | _ :: _, _ :: _, [], hr, _ => by simp [Ty.RefList] at hr
  | p :: ps, t :: ts, u :: us, hr, h =>
    ⟨Pat.fits_ref tab htab p t u hr.1 h.1, Pat.fitsList_ref tab htab ps ts us hr.2 h.2⟩
end

theorem uncons_arr {a : Ty} {p : Ty} {e : Eff} {r : Ty} (h : a.uncons = some (p, e, r)) :
    ∃ ps r' e', a = .arr ps r' e' := by
  cases a <;> simp [Ty.uncons] at h
  exact ⟨_, _, _, rfl⟩

/-- The pairs `argPairs` lists for one argument, each side one way or the other. -/
theorem refList_of_pairs {V : VTab} {n : String} :
    ∀ (k : Nat) (as bs : List Ty), as.length = bs.length →
      (∀ q ∈ argVars V n k as bs, ∀ p ∈ q.1.pairs q.2.1 q.2.2,
        Ty.Ref p.1 p.2 ∧ Ty.Ref p.2 p.1) →
      Ty.RefList as bs ∧ Ty.RefList bs as
  | _, [], [], _, _ => ⟨trivial, trivial⟩
  | _, [], _ :: _, hl, _ => by simp at hl
  | _, _ :: _, [], hl, _ => by simp at hl
  | k, a :: as, b :: bs, hl, h => by
    have hrest := refList_of_pairs (V := V) (n := n) (k + 1) as bs (by simpa using hl)
      (fun q hq p hp => h q (by simp [argVars, hq]) p hp)
    have hab : Ty.Ref a b ∧ Ty.Ref b a := by
      have := h (V n k, a, b) (by simp [argVars])
      cases hv : V n k <;> simp only [hv, Variance.pairs, List.mem_cons, List.not_mem_nil,
        or_false, forall_eq_or_imp, forall_eq] at this
      · exact this
      · exact ⟨this.2, this.1⟩
      · exact this.1
    exact ⟨⟨hab.1, hrest.1⟩, ⟨hab.2, hrest.2⟩⟩

mutual
/-- `Flows` keeps heads: the two types refine each other (an arrow flows into an arrow). -/
theorem flows_ref {V : VTab} : ∀ {a b : Ty}, Flows V a b → Ty.Ref a b ∧ Ty.Ref b a
  | _, _, .int => ⟨rfl, rfl⟩
  | _, _, .bool => ⟨rfl, rfl⟩
  | _, _, .str => ⟨rfl, rfl⟩
  | _, _, .unit => ⟨rfl, rfl⟩
  | _, _, .skolem n => ⟨rfl, rfl⟩
  | _, _, .tup as bs h =>
    ⟨⟨bs, rfl, (flowsAll_ref h).1⟩, ⟨as, rfl, (flowsAll_ref h).2⟩⟩
  | _, _, .arr a e pa pe ra re ea ee h1 h2 _ _ _ => by
    obtain ⟨ps, r, e', rfl⟩ := uncons_arr h1
    obtain ⟨qs, r', e'', rfl⟩ := uncons_arr h2
    exact ⟨⟨_, _, _, rfl⟩, ⟨_, _, _, rfl⟩⟩
  | _, _, .nullary ra re ea ee _ _ => ⟨⟨_, _, _, rfl⟩, ⟨_, _, _, rfl⟩⟩
  | _, _, .adt n as bs hl hp => by
    have := refList_of_pairs (V := V) (n := n) 0 as bs hl fun q hq p hp' =>
      flows_ref (hp p (by simp only [argPairs, List.mem_flatMap]; exact ⟨q, hq, hp'⟩))
    exact ⟨⟨bs, rfl, this.1⟩, ⟨as, rfl, this.2⟩⟩

theorem flowsAll_ref {V : VTab} :
    ∀ {as bs : List Ty}, FlowsAll V as bs → Ty.RefList as bs ∧ Ty.RefList bs as
  | _, _, .nil => ⟨trivial, trivial⟩
  | _, _, .cons a b as bs h hs =>
    ⟨⟨(flows_ref h).1, (flowsAll_ref hs).1⟩, ⟨(flows_ref h).2, (flowsAll_ref hs).2⟩⟩
end

theorem refList_fields_inst {ms us : List Ty} (hr : Ty.RefList ms us) {fs : List Ty}
    (h : ∀ f ∈ fs, ∀ i ∈ gensOf f, i < ms.length) :
    Ty.RefList (fs.map (·.inst ms)) (fs.map (instTy us.toArray)) := by
  simpa only [instTyList_eq_map, Ty.instList_eq_map] using
    Ty.refList_inst_instTy hr fs (gensOfList_of_forall h)

mutual
/-- A derivable `PatOk` fits: the judgment's pattern rule flows the scrutinee type into the
pattern's, and `Flows` keeps heads. -/
theorem fits_of_patOk (tab : Table) (htab : tab.WF) :
    ∀ {p : Pat} {t : Ty} {bs : List (String × Ty)}, PatOk tab p t bs → Pat.Fits tab p t
  | _, _, _, .wild _ => trivial
  | _, _, _, .var _ _ => trivial
  | _, _, _, .int _ _ hf => (flows_ref hf).2
  | _, _, _, .bool _ _ hf => (flows_ref hf).2
  | _, _, _, .str _ _ hf => (flows_ref hf).2
  | _, _, _, .unit _ hf => (flows_ref hf).2
  | _, _, _, .tup ps t ms bs _ hf hs => by
    obtain ⟨us, rfl, hr⟩ := (flows_ref hf).2
    exact ⟨us, rfl, Pat.fitsList_ref tab htab ps ms us hr (fitsList_of_patsOk tab htab hs)⟩
  | _, _, _, .ctor c ps t ci ms bs hc hlen hms _ hf hs => by
    obtain ⟨us, rfl, hr⟩ := (flows_ref hf).2
    refine ⟨ci, us, hc, rfl, hr.length ▸ hms, ?_⟩
    refine Pat.fitsList_ref tab htab ps _ _ (refList_fields_inst hr fun f hf' i hi => ?_)
      (fitsList_of_patsOk tab htab hs)
    rw [hms]
    exact (htab.fields ci (List.mem_of_find?_eq_some hc) f hf').wf.2 i hi

theorem fitsList_of_patsOk (tab : Table) (htab : tab.WF) :
    ∀ {ps : List Pat} {ts : List Ty} {bs : List (String × Ty)}, PatsOk tab ps ts bs →
      Pat.FitsList tab ps ts
  | _, _, _, .nil => trivial
  | _, _, _, .cons p ps t ts b bs h hs =>
    ⟨fits_of_patOk tab htab h, fitsList_of_patsOk tab htab hs⟩
end

theorem mem_tupArgs (k : Nat) : ∀ {ps : List Pat} {qs : List Pat},
    qs ∈ tupArgs k ps → Pat.tup qs ∈ ps ∧ qs.length = k
  | [], _, h => by simp [tupArgs] at h
  | p :: ps, qs, h => by
    have ih := mem_tupArgs k (ps := ps) (qs := qs)
    rcases p with _ | _ | _ | _ | _ | _ | ⟨qs'⟩ | ⟨d, qs'⟩
    case tup =>
      simp only [tupArgs] at h
      split at h
      · rename_i hk
        rcases List.mem_cons.mp h with rfl | h
        · exact ⟨List.mem_cons_self .., by simpa using hk⟩
        · exact ⟨List.mem_cons_of_mem _ (ih h).1, (ih h).2⟩
      · exact ⟨List.mem_cons_of_mem _ (ih h).1, (ih h).2⟩
    all_goals
      simp only [tupArgs] at h
      exact ⟨List.mem_cons_of_mem _ (ih h).1, (ih h).2⟩

theorem mem_ctorArgs (c : String) (k : Nat) : ∀ {ps : List Pat} {qs : List Pat},
    qs ∈ ctorArgs c k ps → Pat.ctor c qs ∈ ps ∧ qs.length = k
  | [], _, h => by simp [ctorArgs] at h
  | p :: ps, qs, h => by
    have ih := mem_ctorArgs c k (ps := ps) (qs := qs)
    rcases p with _ | _ | _ | _ | _ | _ | ⟨qs'⟩ | ⟨d, qs'⟩
    case ctor =>
      simp only [ctorArgs] at h
      split at h
      · rename_i hk
        simp only [Bool.and_eq_true, beq_iff_eq] at hk
        rcases List.mem_cons.mp h with rfl | h
        · obtain ⟨rfl, hl⟩ := hk
          exact ⟨List.mem_cons_self .., by simpa using hl⟩
        · exact ⟨List.mem_cons_of_mem _ (ih h).1, (ih h).2⟩
      · exact ⟨List.mem_cons_of_mem _ (ih h).1, (ih h).2⟩
    all_goals
      simp only [ctorArgs] at h
      exact ⟨List.mem_cons_of_mem _ (ih h).1, (ih h).2⟩

theorem mem_column {i : Nat} {rows : List (List Pat)} {q : Pat} (h : q ∈ column i rows) :
    ∃ qs ∈ rows, qs[i]? = some q := by
  simp only [column, List.mem_filterMap] at h
  exact h

/-- The tuple-pattern columns of patterns that fit a tuple type fit its elements. -/
theorem fits_column_tup {tab : Table} {ps : List Pat} {ts : List Ty}
    (h : ∀ p ∈ ps, Pat.Fits tab p (.tup ts)) :
    ∀ i (hi : i < ts.length), ∀ q ∈ column i (tupArgs ts.length ps), Pat.Fits tab q ts[i] := by
  intro i hi q hq
  obtain ⟨qs, hqs, hq'⟩ := mem_column hq
  obtain ⟨hmem, hlen⟩ := mem_tupArgs _ hqs
  obtain ⟨us, hus, hl⟩ := h _ hmem
  cases hus
  have hi' : i < qs.length := by omega
  rw [List.getElem?_eq_getElem hi'] at hq'
  cases hq'
  exact hl.getElem i hi' hi

/-- The constructor columns of patterns that fit an ADT fit the fields. -/
theorem fits_column_ctor {tab : Table} {ps : List Pat} {n : String} {args : List Ty} {c : String}
    {ci : CtorInfo} (hci : tab.ctor? c = some ci) (h : ∀ p ∈ ps, Pat.Fits tab p (.adt n args)) :
    ∀ i (hi : i < (ci.fields.map (instTy args.toArray)).length),
      ∀ q ∈ column i (ctorArgs c ci.fields.length ps),
        Pat.Fits tab q (ci.fields.map (instTy args.toArray))[i] := by
  intro i hi q hq
  obtain ⟨qs, hqs, hq'⟩ := mem_column hq
  obtain ⟨hmem, hlen⟩ := mem_ctorArgs _ _ hqs
  obtain ⟨ci', args', hc', heq, hal, hl⟩ := h _ hmem
  rw [hci] at hc'
  cases hc'
  simp only [Ty.adt.injEq] at heq
  obtain ⟨_, rfl⟩ := heq
  have hi' : i < qs.length := by simp at hi; omega
  rw [List.getElem?_eq_getElem hi'] at hq'
  cases hq'
  exact hl.getElem i hi' hi

theorem fits_ctor_len {tab : Table} (htab : tab.WF) {d : String} {qs : List Pat} {n : String}
    {args : List Ty} {ti : TypeInfo} (h : Pat.Fits tab (.ctor d qs) (.adt n args))
    (hti : tab.type? n = some ti) : args.length = ti.nparams := by
  obtain ⟨ci, args', hci, heq, hal, _⟩ := h
  simp only [Ty.adt.injEq] at heq
  obtain ⟨rfl, rfl⟩ := heq
  obtain ⟨ti', hti', hnp, _⟩ := htab.ctorTy ci (List.mem_of_find?_eq_some hci)
  rw [hti] at hti'
  cases hti'
  exact hal.trans hnp.symm

/-- Patterns that fit an ADT, one of them no catch-all, fix its argument count. -/
theorem adt_args_len {tab : Table} (htab : tab.WF) {ps : List Pat} {n : String} {args : List Ty}
    {ti : TypeInfo} (hne : ps ≠ []) (hnc : ¬ ps.any Pat.isCatchAll = true)
    (hf : ∀ p ∈ ps, Pat.Fits tab p (.adt n args)) (hti : tab.type? n = some ti) :
    args.length = ti.nparams := by
  obtain ⟨p0, hp0⟩ := List.exists_mem_of_ne_nil ps hne
  have hf0 := hf p0 hp0
  have hc0 : p0.isCatchAll = false := by
    cases h : p0.isCatchAll
    · rfl
    · exact absurd (List.any_eq_true.mpr ⟨p0, hp0, h⟩) hnc
  rcases p0 with _ | _ | _ | _ | _ | _ | _ | ⟨d, qs⟩
  · simp [Pat.isCatchAll] at hc0
  · simp [Pat.isCatchAll] at hc0
  all_goals first | exact fits_ctor_len htab hf0 hti | (exfalso; simp [Pat.Fits] at hf0)

theorem all_congr' {α : Type} {l : List α} {f g : α → Bool} (h : ∀ x ∈ l, f x = g x) :
    l.all f = l.all g := by
  rw [Bool.eq_iff_iff]
  simp only [List.all_eq_true]
  exact ⟨fun h1 x hx => (h x hx) ▸ h1 x hx, fun h1 x hx => (h x hx).symm ▸ h1 x hx⟩

theorem zipIdx_all_eq {fs gs : List Ty} (hl : fs.length = gs.length) {g1 g2 : Ty → Nat → Bool}
    (h : ∀ i (h1 : i < fs.length) (h2 : i < gs.length), g1 fs[i] i = g2 gs[i] i) :
    (fs.zipIdx.all fun x => g1 x.1 x.2) = (gs.zipIdx.all fun x => g2 x.1 x.2) := by
  rw [Bool.eq_iff_iff]
  constructor
  · intro h1
    exact all_zipIdx_of_get fun i hi => by
      rw [← h i (hl ▸ hi) hi]
      exact all_zipIdx_get h1 i (hl ▸ hi)
  · intro h1
    exact all_zipIdx_of_get fun i hi => by
      rw [h i hi (hl ▸ hi)]
      exact all_zipIdx_get h1 i (hl ▸ hi)

/-- `covers` at `t` and at a refinement `u` agree, when every pattern fits `t`. -/
theorem covers_ref (tab : Table) (htab : tab.WF) (t : Ty) (ps : List Pat) :
    ∀ u : Ty, Ty.Ref t u → (∀ p ∈ ps, Pat.Fits tab p t) → covers tab t ps = covers tab u ps := by
  fun_induction covers tab t ps
  · intro u _ _
    rw [covers.eq_def]; simp
  · rename_i ps hne hany
    intro u _ _
    exact (covers_of_catchAll tab u (by simpa using hany)).symm
  · rename_i ps hne hnc
    intro u hr _
    have : u = .bool := hr
    subst this
    conv => rhs; rw [covers.eq_def]
    simp only [hne, hnc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte]
  · rename_i ps hne hnc
    intro u hr _
    have : u = .unit := hr
    subst this
    conv => rhs; rw [covers.eq_def]
    simp only [hne, hnc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte]
  · rename_i ps hne hnc ts rows ih1
    intro u hr hf
    obtain ⟨us, rfl, hrl⟩ := hr
    conv => rhs; rw [covers.eq_def]
    simp only [hne, hnc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte]
    rw [← hrl.length]
    congr 1
    refine zipIdx_all_eq hrl.length (g1 := fun f i => covers tab f (column i rows))
      (g2 := fun f i => covers tab f (column i rows)) fun i h1 h2 => ?_
    exact ih1 ts[i] i us[i] (hrl.getElem i h1 h2) (fits_column_tup hf i h1)
  · rename_i ps hne hnc n args hti
    intro u hr hf
    obtain ⟨us, rfl, hrl⟩ := hr
    conv => rhs; rw [covers.eq_def]
    simp only [hne, hnc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte, hti]
  · rename_i ps hne hnc n args ti hti ih1
    intro u hr hf
    obtain ⟨us, rfl, hrl⟩ := hr
    conv => rhs; rw [covers.eq_def]
    simp only [hne, hnc, Bool.false_eq_true, ↓reduceDIte, ↓reduceIte, hti]
    have hlen := adt_args_len htab hne hnc hf hti
    refine all_congr' fun c hc => ?_
    cases hci : tab.ctor? c with
    | none => rfl
    | some ci =>
      simp only []
      congr 1
      obtain ⟨ci', hci', _, hnp⟩ := htab.tyCtors n ti hti c hc
      rw [hci] at hci'
      cases hci'
      have hrf := refList_fields hrl (fs := ci.fields) fun f hf' i hi => by
        rw [hlen, ← hnp]
        exact (htab.fields ci (List.mem_of_find?_eq_some hci) f hf').wf.2 i hi
      refine zipIdx_all_eq (by simp)
        (g1 := fun f i => covers tab f (column i (ctorArgs c ci.fields.length ps)))
        (g2 := fun f i => covers tab f (column i (ctorArgs c ci.fields.length ps)))
        fun i h1 h2 => ?_
      have h1' : i < (ci.fields.map (instTy args.toArray)).length := h1
      have hr' := Ty.RefList.getElem hrf i h1 h2
      simp only [List.getElem_map] at hr' ⊢
      exact ih1 c ci _ i _ hr' fun q hq => by
        have := fits_column_ctor hci hf i h1' q hq
        simpa only [List.getElem_map] using this
  · rename_i t ps hne hnc hb hu ht ha
    intro u hr hf
    obtain ⟨p0, hp0⟩ := List.exists_mem_of_ne_nil ps hne
    have hf0 := hf p0 hp0
    have hc0 : p0.isCatchAll = false := by
      cases h : p0.isCatchAll
      · rfl
      · exact absurd (List.any_eq_true.mpr ⟨p0, hp0, h⟩) hnc
    rcases p0 with _ | _ | _ | _ | _ | _ | ⟨qs⟩ | ⟨d, qs⟩
    · simp [Pat.isCatchAll] at hc0
    · simp [Pat.isCatchAll] at hc0
    · have : t = .int := hf0
      subst this
      have : u = .int := hr
      subst this
      conv => rhs; rw [covers.eq_def]
      simp [hne, hnc]
    · exact absurd hf0 hb
    · have : t = .str := hf0
      subst this
      have : u = .str := hr
      subst this
      conv => rhs; rw [covers.eq_def]
      simp [hne, hnc]
    · exact absurd hf0 hu
    · obtain ⟨ts, rfl, _⟩ := hf0
      exact absurd rfl (ht ts)
    · obtain ⟨ci, args, _, rfl, _⟩ := hf0
      exact absurd rfl (ha _ args)

theorem any_congr' {α : Type} {l : List α} {f g : α → Bool} (h : ∀ x ∈ l, f x = g x) :
    l.any f = l.any g := by
  rw [Bool.eq_iff_iff]
  simp only [List.any_eq_true]
  exact ⟨fun ⟨x, hx, h1⟩ => ⟨x, hx, (h x hx) ▸ h1⟩, fun ⟨x, hx, h1⟩ => ⟨x, hx, (h x hx).symm ▸ h1⟩⟩

theorem zip_all_covers_ref (tab : Table) (htab : tab.WF) :
    ∀ (qs : List Pat) (fs gs : List Ty), Ty.RefList fs gs → Pat.FitsList tab qs fs →
      ((fs.zip qs).all fun x => covers tab x.1 [x.2]) =
        ((gs.zip qs).all fun x => covers tab x.1 [x.2])
  | [], [], [], _, _ => rfl
  | [], [], _ :: _, hr, _ => by simp [Ty.RefList] at hr
  | [], _ :: _, _, _, h => by simp [Pat.FitsList] at h
  | _ :: _, [], _, _, h => by simp [Pat.FitsList] at h
  | _ :: _, _ :: _, [], hr, _ => by simp [Ty.RefList] at hr
  | q :: qs, f :: fs, g :: gs, hr, hf => by
    simp only [List.zip_cons_cons, List.all_cons]
    rw [covers_ref tab htab f [q] g hr.1 (fun p hp => by
      rw [List.mem_singleton] at hp; subst hp; exact hf.1),
      zip_all_covers_ref tab htab qs fs gs hr.2 hf.2]

/-- `ctorComplete` at `t` and at a refinement `u` agree, for a constructor pattern that fits `t`. -/
theorem ctorComplete_ref (tab : Table) (htab : tab.WF) {t u : Ty} {d : String} {qs : List Pat}
    (hr : Ty.Ref t u) (hf : Pat.Fits tab (.ctor d qs) t) :
    ctorComplete tab t d qs = ctorComplete tab u d qs := by
  obtain ⟨ci, args, hci, rfl, hlen, hl⟩ := hf
  obtain ⟨us, rfl, hrl⟩ := hr
  simp only [ctorComplete, hci]
  have hrf := refList_fields hrl (fs := ci.fields) fun f hf' i hi => by
    rw [hlen]
    exact (htab.fields ci (List.mem_of_find?_eq_some hci) f hf').wf.2 i hi
  rw [zip_all_covers_ref tab htab qs _ _ hrf hl]

/-- Only a catch-all fits a metavariable. -/
theorem fits_mv_catchAll {tab : Table} {q : Pat} {m : Nat} (h : Pat.Fits tab q (.mv m)) :
    q.isCatchAll = true := by
  rcases q with _ | _ | _ | _ | _ | _ | _ | ⟨d, qs⟩
  · rfl
  · rfl
  all_goals (exfalso; simp [Pat.Fits] at h)

/-- The constructors `c` an earlier branch of `prev` completes (`branchUnreachable`'s `done`). -/
def doneAt (tab : Table) (t : Ty) (prev : List Pat) (c : String) : Bool :=
  prev.any fun q => match q with
    | .ctor d qs => d == c && ctorComplete tab t d qs
    | _ => false

theorem branchUnreachable_eq (tab : Table) (t : Ty) (prev : List Pat) (p : Pat) :
    branchUnreachable tab t prev p =
      (prev.any (fun q => covers tab t [q]) ||
      (p.isLit && prev.contains p) ||
      (match p with
        | .ctor c _ => doneAt tab t prev c
        | _ => false) ||
      (match t with
        | .bool => prev.contains (.bool true) && prev.contains (.bool false)
        | .adt n _ => match tab.type? n with
          | some ti => ti.ctors.all (doneAt tab t prev)
          | none => false
        | _ => false)) := rfl

/-- `branchUnreachable` at `t` (not a metavariable) and at a refinement `u` agree, when the earlier
branches fit `t`. -/
theorem branchUnreachable_ref (tab : Table) (htab : tab.WF) {t u : Ty} (hr : Ty.Ref t u)
    (hnmv : ∀ m, t ≠ .mv m) {prev : List Pat} (p : Pat)
    (hprev : ∀ q ∈ prev, Pat.Fits tab q t) :
    branchUnreachable tab t prev p = branchUnreachable tab u prev p := by
  have hA : prev.any (fun q => covers tab t [q]) = prev.any (fun q => covers tab u [q]) :=
    any_congr' fun q hq => covers_ref tab htab t [q] u hr (fun p' hp' => by
      rw [List.mem_singleton] at hp'; subst hp'; exact hprev _ hq)
  have hdone : doneAt tab t prev = doneAt tab u prev := by
    funext c
    refine any_congr' fun q hq => ?_
    cases q with
    | ctor d qs => simp only [ctorComplete_ref tab htab hr (hprev _ hq)]
    | _ => rfl
  rw [branchUnreachable_eq, branchUnreachable_eq, hA, hdone]
  cases t with
  | mv m => exact absurd rfl (hnmv m)
  | tup ts => obtain ⟨us, rfl, _⟩ := hr; rfl
  | arr ps r e => obtain ⟨a, b, c, rfl⟩ := hr; rfl
  | adt n args => obtain ⟨us, rfl, _⟩ := hr; rfl
  | _ => rcases hr with rfl; rfl

/-- At a metavariable the earlier branches are all catch-alls. With none, `Table.CtorsNe` keeps
`ti.ctors.all done` false at an ADT, so the two agree. -/
theorem branchUnreachable_mv (tab : Table) (hne : tab.CtorsNe) {m : Nat} {u : Ty}
    {prev : List Pat} (p : Pat) (hprev : ∀ q ∈ prev, Pat.Fits tab q (.mv m)) :
    branchUnreachable tab (.mv m) prev p = branchUnreachable tab u prev p := by
  cases prev with
  | nil =>
    cases u with
    | adt n args =>
      cases hti : tab.type? n with
      | none => simp [branchUnreachable, hti]
      | some ti =>
        cases hc : ti.ctors with
        | nil => exact absurd hc (hne n ti hti)
        | cons c cs => simp [branchUnreachable, hti, hc]
    | _ => simp [branchUnreachable]
  | cons q prev =>
    have hq : q.isCatchAll = true := fits_mv_catchAll (hprev q (List.mem_cons_self ..))
    have h1 := covers_of_catchAll tab (.mv m) (ps := [q]) (by simp [hq])
    have h2 := covers_of_catchAll tab u (ps := [q]) (by simp [hq])
    simp only [branchUnreachable, List.any_cons, h1, h2, Bool.true_or]

/-- `unreachableAt` at `t` and at a refinement `u` agree, when every pattern fits `t`. -/
theorem unreachableAt_ref (tab : Table) (htab : tab.WF) {t u : Ty}
    (hr : Ty.Ref t u) :
    ∀ (ps prev : List Pat) (i : Nat), (∀ q ∈ prev, Pat.Fits tab q t) →
      (∀ p ∈ ps, Pat.Fits tab p t) →
      unreachableAt tab t prev ps i = unreachableAt tab u prev ps i
  | [], prev, i, _, _ => by simp [unreachableAt]
  | p :: ps, prev, i, hprev, hps => by
    simp only [unreachableAt]
    have hb : branchUnreachable tab t prev p = branchUnreachable tab u prev p := by
      by_cases hm : ∃ m, t = .mv m
      · obtain ⟨m, rfl⟩ := hm
        exact branchUnreachable_mv tab htab.ctorsNe p hprev
      · exact branchUnreachable_ref tab htab hr (fun m h => hm ⟨m, h⟩) p hprev
    rw [hb]
    split
    · rfl
    · exact unreachableAt_ref tab htab hr ps (prev ++ [p]) (i + 1)
        (fun q hq => by
          rcases List.mem_append.mp hq with hq | hq
          · exact hprev q hq
          · rw [List.mem_singleton] at hq; subst hq; exact hps _ (List.mem_cons_self ..))
        (fun q hq => hps q (List.mem_cons_of_mem _ hq))

mutual
/-- The metavariables of an instance come from the type or the arguments. -/
theorem metasOf_instTy (args : List Ty) :
    ∀ f : Ty, (∀ i ∈ gensOf f, i < args.length) → ∀ m ∈ metasOf (instTy args.toArray f),
      m ∈ metasOf f ∨ m ∈ metasOfList args
  | .gen i, h, m, hm => by
    have hi : i < args.length := h i (by simp [gensOf])
    rw [instTy_gen_eq _ i (by simpa using hi)] at hm
    exact Or.inr (mem_metasOfList.mpr ⟨args[i], by simp, by simpa using hm⟩)
  | .mv n, _, m, hm => Or.inl (by simpa [instTy] using hm)
  | .named _, _, m, hm => by simp [instTy, metasOf] at hm
  | .skolem _, _, m, hm => by simp [instTy, metasOf] at hm
  | .int, _, m, hm => by simp [instTy, metasOf] at hm
  | .bool, _, m, hm => by simp [instTy, metasOf] at hm
  | .str, _, m, hm => by simp [instTy, metasOf] at hm
  | .unit, _, m, hm => by simp [instTy, metasOf] at hm
  | .tup fs, h, m, hm => by
    simp only [instTy, metasOf] at hm ⊢
    exact metasOfList_instTy args fs (by simpa [gensOf] using h) m hm
  | .arr ps r e, h, m, hm => by
    simp only [gensOf, List.mem_append] at h
    simp only [instTy, metasOf, List.mem_append] at hm ⊢
    rcases hm with hm | hm
    · rcases metasOfList_instTy args ps (fun i hi => h i (Or.inl hi)) m hm with h1 | h1
      · exact Or.inl (Or.inl h1)
      · exact Or.inr h1
    · rcases metasOf_instTy args r (fun i hi => h i (Or.inr hi)) m hm with h1 | h1
      · exact Or.inl (Or.inr h1)
      · exact Or.inr h1
  | .adt n fs, h, m, hm => by
    simp only [instTy, metasOf] at hm ⊢
    exact metasOfList_instTy args fs (by simpa [gensOf] using h) m hm

theorem metasOfList_instTy (args : List Ty) :
    ∀ fs : List Ty, (∀ i ∈ gensOfList fs, i < args.length) →
      ∀ m ∈ metasOfList (instTyList args.toArray fs), m ∈ metasOfList fs ∨ m ∈ metasOfList args
  | [], _, m, hm => by simp [instTyList, metasOfList] at hm
  | f :: fs, h, m, hm => by
    simp only [gensOfList, List.mem_append] at h
    simp only [instTyList, metasOfList, List.mem_append] at hm ⊢
    rcases hm with hm | hm
    · rcases metasOf_instTy args f (fun i hi => h i (Or.inl hi)) m hm with h1 | h1
      · exact Or.inl (Or.inl h1)
      · exact Or.inr h1
    · rcases metasOfList_instTy args fs (fun i hi => h i (Or.inr hi)) m hm with h1 | h1
      · exact Or.inl (Or.inr h1)
      · exact Or.inr h1
end

theorem refList_fields_app (θ : Nat → Ty) (args : List Ty) {fs : List Ty}
    (h : ∀ f ∈ fs, ∀ i ∈ gensOf f, i < args.length) :
    Ty.RefList (fs.map (instTy (args.map (Ty.app θ)).toArray))
      ((fs.map (instTy args.toArray)).map (Ty.app θ)) := by
  simpa only [instTyList_eq_map, Ty.appList_eq_map] using
    Ty.refList_instTy_app θ args fs (gensOfList_of_forall h)

/-- Each pattern but a catch-all refuses some solved type. -/
theorem exists_refuter (tab : Table) {p : Pat} (h : p.isCatchAll = false) :
    ∃ X : Ty, X.ok 0 = true ∧ ¬ Pat.Fits tab p X := by
  rcases p with _ | _ | _ | _ | _ | _ | _ | ⟨d, qs⟩
  · simp [Pat.isCatchAll] at h
  · simp [Pat.isCatchAll] at h
  · exact ⟨.bool, rfl, by simp [Pat.Fits]⟩
  all_goals exact ⟨.int, rfl, by simp [Pat.Fits]⟩

/-- A pattern that fits a type grounded to a non-catch-all shape does not fit a metavariable
the state leaves unbound: some grounding makes the metavariable a type the pattern refuses. -/
theorem fits_mv_false {tab : Table} {s : CState} (hs : s.WF) (hnf : s.NF) {p : Pat} {m : Nat}
    (hp : p.isCatchAll = false) (hu : s.Unbound m)
    (hf : ∀ θ, Solves θ s → Pat.Fits tab p (Ty.app θ (.mv m))) : False := by
  obtain ⟨X, hX, hnX⟩ := exists_refuter tab hp
  obtain ⟨θ, hθ, hθu⟩ := exists_solves_with hs hnf (fun _ => X) (fun _ => hX)
  have := hf θ hθ
  simp only [Ty.app, hθu m hu] at this
  exact hnX this

/-- A literal pattern fits `t` when it fits `Ty.app θ t` for every `θ` solving the state, `t`'s
metavariables being unbound there: `B` is the literal's base type, the one type it fits. -/
theorem fits_zonk_base (tab : Table) {s : CState} (hs : s.WF) (hnf : s.NF) {p : Pat} {B : Ty}
    (hp : p.isCatchAll = false) (hB : B = .int ∨ B = .bool ∨ B = .str ∨ B = .unit)
    (hfit : ∀ u, Pat.Fits tab p u ↔ u = B) {t : Ty} (hu : ∀ m ∈ metasOf t, s.Unbound m)
    (hf : ∀ θ, Solves θ s → Pat.Fits tab p (Ty.app θ t)) : Pat.Fits tab p t := by
  obtain ⟨θ0, hθ0⟩ := exists_solves hs hnf
  have h0 := (hfit _).mp (hf θ0 hθ0)
  rw [hfit]
  cases t with
  | mv m => exact (fits_mv_false (tab := tab) hs hnf hp (hu m (by simp [metasOf])) hf).elim
  | arr ps r e =>
    obtain ⟨a, b, c, h⟩ := Ty.ref_app θ0 (.arr ps r e)
    rw [h] at h0
    rcases hB with rfl | rfl | rfl | rfl <;> cases h0
  | _ => rcases hB with rfl | rfl | rfl | rfl <;> first | rfl | (exfalso; simp [Ty.app] at h0)

mutual
/-- A pattern that fits `Ty.app θ t` for every `θ` solving the state fits `t`, when the state
leaves the metavariables of `t` unbound. -/
theorem fits_zonk (tab : Table) (htab : tab.WF) {s : CState} (hs : s.WF) (hnf : s.NF) :
    ∀ (p : Pat) (t : Ty), (∀ m ∈ metasOf t, s.Unbound m) →
      (∀ θ, Solves θ s → Pat.Fits tab p (Ty.app θ t)) → Pat.Fits tab p t
  | .wild, _, _, _ => trivial
  | .var _, _, _, _ => trivial
  | .int n, _, hu, hf => fits_zonk_base tab hs hnf rfl (Or.inl rfl) (fun _ => Iff.rfl) hu hf
  | .bool n, _, hu, hf =>
    fits_zonk_base tab hs hnf rfl (Or.inr (Or.inl rfl)) (fun _ => Iff.rfl) hu hf
  | .str n, _, hu, hf =>
    fits_zonk_base tab hs hnf rfl (Or.inr (Or.inr (Or.inl rfl))) (fun _ => Iff.rfl) hu hf
  | .unit, _, hu, hf =>
    fits_zonk_base tab hs hnf rfl (Or.inr (Or.inr (Or.inr rfl))) (fun _ => Iff.rfl) hu hf
  | .tup ps, t, hu, hf => by
    obtain ⟨θ0, hθ0⟩ := exists_solves hs hnf
    have h0 := hf θ0 hθ0
    cases t with
    | tup ts =>
      refine ⟨ts, rfl, fitsList_zonk tab htab hs hnf ps ts (by simpa [metasOf] using hu) ?_⟩
      intro θ hθ
      obtain ⟨us, hus, hl⟩ := hf θ hθ
      simp only [Ty.app_tup, Ty.tup.injEq] at hus
      subst hus
      exact hl
    | mv m => exact (fits_mv_false (tab := tab) hs hnf (p := .tup ps) rfl (hu m (by simp [metasOf])) hf).elim
    | arr ps r e =>
      obtain ⟨a, b, c, h⟩ := Ty.ref_app θ0 (.arr ps r e)
      rw [h] at h0; simp [Pat.Fits] at h0
    | _ => simp [Ty.app, Pat.Fits] at h0
  | .ctor c ps, t, hu, hf => by
    obtain ⟨θ0, hθ0⟩ := exists_solves hs hnf
    have h0 := hf θ0 hθ0
    cases t with
    | adt n args =>
      obtain ⟨ci, args', hci, heq, hlen, hl⟩ := h0
      simp only [Ty.app_adt, Ty.adt.injEq] at heq
      obtain ⟨rfl, rfl⟩ := heq
      have hlen' : args.length = ci.nparams := by simpa using hlen
      have hgen : ∀ f ∈ ci.fields, ∀ i ∈ gensOf f, i < args.length := fun f hf' i hi => by
        rw [hlen']
        exact (htab.fields ci (List.mem_of_find?_eq_some hci) f hf').wf.2 i hi
      refine ⟨ci, args, hci, rfl, hlen', fitsList_zonk tab htab hs hnf ps _ ?_ ?_⟩
      · intro m hm
        obtain ⟨u, hu', hm'⟩ := mem_metasOfList.mp hm
        obtain ⟨f, hf', rfl⟩ := List.mem_map.mp hu'
        rcases metasOf_instTy args f (hgen f hf') m hm' with h1 | h1
        · exact absurd ((htab.fields ci (List.mem_of_find?_eq_some hci) f hf').wf.1 m h1) (Nat.not_lt_zero _)
        · exact hu m (by simpa [metasOf] using h1)
      · intro θ hθ
        obtain ⟨ci', args'', hci', heq', hlen'', hl'⟩ := hf θ hθ
        rw [hci] at hci'
        cases hci'
        simp only [Ty.app_adt, Ty.adt.injEq] at heq'
        obtain ⟨_, rfl⟩ := heq'
        exact Pat.fitsList_ref tab htab ps _ _ (refList_fields_app θ args hgen) hl'
    | mv m => exact (fits_mv_false (tab := tab) hs hnf (p := .ctor c ps) rfl (hu m (by simp [metasOf])) hf).elim
    | arr ps r e =>
      obtain ⟨a, b, c', h⟩ := Ty.ref_app θ0 (.arr ps r e)
      rw [h] at h0; simp [Pat.Fits] at h0
    | _ => simp [Ty.app, Pat.Fits] at h0

theorem fitsList_zonk (tab : Table) (htab : tab.WF) {s : CState} (hs : s.WF) (hnf : s.NF) :
    ∀ (ps : List Pat) (ts : List Ty), (∀ m ∈ metasOfList ts, s.Unbound m) →
      (∀ θ, Solves θ s → Pat.FitsList tab ps (ts.map (Ty.app θ))) → Pat.FitsList tab ps ts
  | [], [], _, _ => trivial
  | [], _ :: _, _, hf => by
    obtain ⟨θ, hθ⟩ := exists_solves hs hnf
    have := hf θ hθ
    simp [Pat.FitsList] at this
  | _ :: _, [], _, hf => by
    obtain ⟨θ, hθ⟩ := exists_solves hs hnf
    have := hf θ hθ
    simp [Pat.FitsList] at this
  | p :: ps, t :: ts, hu, hf => by
    refine ⟨fits_zonk tab htab hs hnf p t (fun m hm => hu m (by simp [metasOfList, hm]))
      fun θ hθ => (hf θ hθ).1,
      fitsList_zonk tab htab hs hnf ps ts (fun m hm => hu m (by simp [metasOfList, hm]))
        fun θ hθ => (hf θ hθ).2⟩
end

/-- The fold over a `match`'s branches, with the judgment. Each branch body is `InferOkAt`. A
grounding that solves the final state gives `ArmsTy` at the grounded types, and `PatOk` for
each branch's pattern. -/
theorem inferArms_sound (rules : Rules) (htab : rules.tab.WF) (env : Env) (st : Ty) :
    ∀ (arms : List (Pat × Expr)) (acc : Option Ty) (eff : Eff)
      (Q : Option Ty × Eff → CState → Prop) (s : CState),
    (∀ a ∈ arms, InferOkAt rules a.2) → s.WF → s.NF → Env.WF s.sz env → Env.NF env →
    Ty.WF s.sz 0 st → st.NF → (∀ a, acc = some a → Ty.WF s.sz 0 a ∧ a.NF) →
    (∀ r eff' s', Ext s s' → s'.WF → (∀ a, r = some a → Ty.WF s'.sz 0 a ∧ a.NF) →
      (acc.isSome = true ∨ arms ≠ [] → r.isSome = true) →
      (∀ θ, Solves θ s' → ∀ a, r = some a →
        ArmsTy rules.tab (Env.app θ env) (Ty.app θ st) arms (acc.map (Ty.app θ)) eff
          (Ty.app θ a) eff') →
      (∀ a ∈ arms, ∀ θ, Solves θ s' → ∃ bs, PatOk rules.tab a.1 (Ty.app θ st) bs) →
      Q (r, eff') s') →
    Wp (inferArms rules env st arms acc eff) Q s
  | [], acc, eff, Q, s, _, hs, hnf, he, hen, hst, hstn, hacc, h => by
    unfold inferArms
    refine Wp.pure' (h acc eff s (Ext.refl _) hs hacc (fun h' => h'.resolve_right (by simp)) ?_
      (by simp))
    intro θ hθ a ha
    subst ha
    exact ArmsTy.nil _ _ _ _
  | (p, e) :: arms, acc, eff, Q, s, hb, hs, hnf, he, hen, hst, hstn, hacc, h => by
    unfold inferArms
    refine Wp.bind (checkPat_sound rules.tab htab p st _ s hs hnf hst hstn ?_)
    intro bs s1 e1 hs1 hbw hbn _ hnd hpat
    refine Wp.bind (hb (p, e) (List.mem_cons_self ..) hs1 (e1.nf hnf)
      (bindPat_wf (he.mono e1.sz) hbw) (bindPat_nf hen hbn) ?_)
    intro t ef s2 e2 hs2 ht htn hty
    dsimp only
    have hst2 : Ty.WF s2.sz 0 st := hst.mono (Nat.le_trans e1.sz e2.sz) (Nat.le_refl _)
    have hsz : s.sz ≤ s2.sz := Nat.le_trans e1.sz e2.sz
    have he2 : Env.WF s2.sz env := he.mono hsz
    have hnf2 : s2.NF := (e1.trans e2).nf hnf
    have hbody : ∀ θ, Solves θ s2 →
        HasType rules.tab (bindParams (Env.app θ env) (bs.map fun b => (b.1, Ty.app θ b.2))) e
          (Ty.app θ t) ef := by
      intro θ hθ
      have := hty θ hθ
      rwa [Env.app_bindPat] at this
    rcases acc with _ | a
    · refine Wp.bind (Wp.pure' ?_)
      refine inferArms_sound rules htab env st arms (some t) (eff.join ef) Q s2
        (fun a ha => hb a (List.mem_cons_of_mem _ ha)) hs2 hnf2 he2 hen hst2 hstn ?_ ?_
      · intro a' ha
        cases ha
        exact ⟨ht, htn⟩
      intro r eff' s4 e4 hs4 hr hsome htail hpats
      refine h r eff' s4 ((e1.trans e2).trans e4) hs4 hr (fun _ => hsome (Or.inl rfl)) ?_ ?_
      · intro θ hθ a' ha'
        exact ArmsTy.first _ _ p e arms eff _ _ _ _ ef (hpat θ (hθ.back (e2.trans e4))) hnd
          (hbody θ (hθ.back e4)) (htail θ hθ a' ha')
      · intro a' ha' θ hθ
        rcases List.mem_cons.mp ha' with rfl | ha'
        · exact ⟨_, hpat θ (hθ.back (e2.trans e4))⟩
        · exact hpats a' ha' θ hθ
    · obtain ⟨hawf, hanf⟩ := hacc a rfl
      refine Wp.bind (joinTy_sound hs2 hnf2 (hawf.mono hsz (Nat.le_refl _)) hanf ht htn ?_)
      intro r s3 e3 hs3 hr hrn hj
      refine inferArms_sound rules htab env st arms (some r) (eff.join ef) Q s3
        (fun a ha => hb a (List.mem_cons_of_mem _ ha)) hs3 (((e1.trans e2).trans e3).nf hnf)
        (he2.mono e3.sz) hen (hst2.mono e3.sz (Nat.le_refl _)) hstn ?_ ?_
      · intro a' ha
        cases ha
        exact ⟨hr, hrn⟩
      intro r' eff' s4 e4 hs4 hr' hsome htail hpats
      refine h r' eff' s4 (((e1.trans e2).trans e3).trans e4) hs4 hr' (fun _ => hsome (Or.inl rfl))
        ?_ ?_
      · intro θ hθ a' ha'
        have hj' := hj θ (hθ.back e4)
        simp only [JoinR, ite_true] at hj'
        exact ArmsTy.next _ _ p e arms (Ty.app θ a) eff _ _ _ (Ty.app θ t) (Ty.app θ r) ef
          (hpat θ (hθ.back (e2.trans (e3.trans e4)))) hnd (hbody θ (hθ.back (e3.trans e4)))
          (Ty.app_solved hθ.solved hr hrn) (Join.mk _ _ _ hj'.1 hj'.2) (htail θ hθ a' ha')
      · intro a' ha' θ hθ
        rcases List.mem_cons.mp ha' with rfl | ha'
        · exact ⟨_, hpat θ (hθ.back (e2.trans (e3.trans e4)))⟩
        · exact hpats a' ha' θ hθ

/-- No pattern covers nothing. -/
theorem covers_nil (tab : Table) (t : Ty) : covers tab t [] = false := by
  rw [covers.eq_def]; simp

/-- A `match` with no branches covers nothing. -/
theorem ne_nil_of_covers {tab : Table} {t : Ty} {arms : List (Pat × Expr)}
    (h : covers tab t (arms.map (·.1)) = true) : arms ≠ [] := by
  rintro rfl
  rw [List.map_nil, covers_nil] at h
  cases h

/-- The `match` case of `infer` in the form `infer_sound` uses: the scrutinee and each branch body
are `InferOkAt`; every grounding that solves the final state gives `HasType.matchE`. The
exhaustiveness and reachability checks ran at the zonked type `st`, and the judgment reads them at
`Ty.app θ ts`: every pattern fits `st` (`fits_zonk`), so they agree (`covers_ref`,
`unreachableAt_ref`). `arms ≠ []` since `covers _ _ [] = false`. `rules.fullMatch` only rejects. -/
theorem matchE_sound (rules : Rules) (htab : rules.tab.WF) (env : Env) (scrut : Expr)
    (arms : List (Pat × Expr)) {Q : Ty × Eff → CState → Prop} {s : CState}
    (hscrut : InferOkAt rules scrut) (harms : ∀ a ∈ arms, InferOkAt rules a.2)
    (hs : s.WF) (hnf : s.NF) (he : Env.WF s.sz env) (hen : Env.NF env)
    (h : ∀ t ε s', Ext s s' → s'.WF → Ty.WF s'.sz 0 t → t.NF →
      (∀ θ, Solves θ s' →
        HasType rules.tab (Env.app θ env) (.matchE scrut arms) (Ty.app θ t) ε) → Q (t, ε) s') :
    Wp (infer rules env (.matchE scrut arms)) Q s := by
  unfold infer
  refine Wp.bind (hscrut hs hnf he hen ?_)
  intro ts es s1 e1 hs1 hts htsn hscr
  dsimp only
  refine Wp.bind (inferArms_sound rules htab env ts arms none .pure _ s1 harms hs1 (e1.nf hnf)
    (he.mono e1.sz) hen hts htsn (by simp) ?_)
  intro rt eff s2 e2 hs2 hrt hsome harmsty hpats
  dsimp only
  refine Wp.bind (zonk_leaf hs2 ((e1.trans e2).nf hnf) (hts.mono e2.sz (Nat.le_refl _)) htsn ?_)
  intro st s3 e3 hst hstn hunb hz
  subst e3
  split
  · exact Wp.reject' _ _
  · rename_i hunr
    split
    · rename_i hcov
      split
      · exact Wp.bind (Wp.reject' _ _)
      · have hne : arms ≠ [] := ne_nil_of_covers hcov
        rcases rt with _ | t'
        · exfalso
          have := hsome (Or.inr hne)
          simp at this
        · refine Wp.bind (Wp.pure' ?_)
          obtain ⟨hw, hn⟩ := hrt t' rfl
          have hfits : ∀ p ∈ arms.map (·.1), Pat.Fits rules.tab p st := by
            intro p hp
            obtain ⟨a, ha, rfl⟩ := List.mem_map.mp hp
            refine fits_zonk rules.tab htab hs2 (((e1.trans e2).nf hnf)) a.1 st hunb ?_
            intro θ' hθ'
            obtain ⟨bs, hbs⟩ := hpats a ha θ' hθ'
            rw [hz θ' hθ']
            exact fits_of_patOk rules.tab htab hbs
          refine Wp.pure' (h t' (es.join eff) _ (e1.trans e2) hs2 hw hn ?_)
          intro θ hθ
          have hr := Ty.ref_app θ st
          have hcov' : covers rules.tab (Ty.app θ ts) (arms.map (·.1)) = true := by
            rw [← hz θ hθ, ← covers_ref rules.tab htab st _ _ hr hfits]
            exact hcov
          have hunr' : unreachableAt rules.tab (Ty.app θ ts) [] (arms.map (·.1)) 0 = none := by
            rw [← hz θ hθ, ← unreachableAt_ref rules.tab htab hr _ [] 0
              (by simp) hfits]
            cases hh : unreachableAt rules.tab st [] (List.map (fun x => x.fst) arms) 0 with
            | none => rfl
            | some i => exact absurd hh (hunr i)
          exact HasType.matchE _ scrut arms _ es _ eff (hscr θ (hθ.back e2)) hne hcov' hunr'
            (Ty.app_solved hθ.solved hw hn) (harmsty θ hθ t' rfl)
    · exact Wp.bind (Wp.reject' _ _)

end SproutCore
