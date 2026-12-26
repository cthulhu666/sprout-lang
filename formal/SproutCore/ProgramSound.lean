import SproutCore.FnSound
import SproutCore.PlanInv

/-!
# `checkProgram` is sound (docs/lean-model-v0.md §9, 1b step 3b, part 5; T2 for whole programs)

```
theorem checkProgram_sound : p.Surf → checkProgram {} p fuel = .ok () → p.Typed
theorem checkProgram_plan_sound : p.Surf → checkProgram {} p fuel = .ok () →
  ∃ pl, checkTypes p = .ok p.table ∧ … ∧ Plan.Inv p pl ∧ p.FieldsOk ∧
    ∃ Γ, GroupsAlong p.table Ctx.prelude pl.declGroups Γ ∧ …
```
`checkProgram_plan_sound` is T2 at the checker's order: the groups come in `pl.order`, each `fn`
group as `runPlan` types it (a group's members in reverse order, see `Plan.declGroups`), and the
plan has distinct names, at most one `main` and no node named `main` beside it. That is what
the program-level `T1` needs and `Program.Typed` forgets; `checkProgram_sound` follows from it.

`p.Surf`: every written type of a `fn` signature or a top-level `let` annotation, and every lambda
annotation, is a surface type (`Ty.surf`: no `.mv`, `.skolem`, `.gen`), and every term is a surface
term (`Expr.Surf`). The parser builds nothing else. A type declaration's fields are not
constrained. Type declarations, constructors and `match` are covered: the table is the program's
own (`checkTypes_table`, `checkTypes_wf`, `checkTypes_fieldsOk`).

`runPlan_sound` walks the plan's groups in order. After each group the environment holds only
closed schemes, so `Env.app θ` of it does not depend on `θ` (`Env.app_closed`); the loop keeps one
context `Γ` and a `GroupsAlong` derivation, and each group picks its own grounding
(`pick_grounding`) to turn `inferLet_sound` / `inferFnGroupFix_sound` into a `GroupTy`. Then each
`main` is checked against §10.10's signature. `checkProgram_sound` weakens the derivation to
`Groups` via `Plan.along_groups`. `preludeEnv` holds `print_str` as an `fnPoly` of arity 1, so
`Env.app θ` of it is `Ctx.prelude`.
-/

namespace SproutCore

open Judgment

set_option linter.unusedVariables false

/-! ### Source conditions -/

/-- A declaration's signature and annotations are surface types and its terms are surface terms
(the parser builds no metavariable, skolem or `gen`). A type declaration's fields are not
constrained: `checkTypes` reads them, and `checkTypes_wf` covers what it accepts. -/
def Decl.Surf : Decl → Prop
  | .fn n ps sg b => FnInfo.Surf { name := n, params := ps, sig := sg, body := b }
  | .letD _ a i => (∀ t, a = some t → t.surf = true) ∧ i.Surf
  | .mainFn _ b => b.Surf
  | .typeD .. => True

def Program.Surf (p : Program) : Prop := ∀ d ∈ p.decls, Decl.Surf d


/-! ### The prelude -/

theorem Env.app_prelude (θ : Nat → Ty) : Env.app θ preludeEnv = Ctx.prelude := by
  simp only [Env.app, preludeEnv, Ctx.prelude, List.map_cons, List.map_nil, Bind.app]
  rfl

/-! ### Building `GroupsAlong` -/

theorem GroupsAlong.snoc {T : Table} {Γ0 Γ1 Γ2 : Ctx} {gs : List (List Decl)} {g : List Decl}
    (h : GroupsAlong T Γ0 gs Γ1) (hg : GroupTy T Γ1 g Γ2) : GroupsAlong T Γ0 (gs ++ [g]) Γ2 := by
  induction h with
  | nil Γ => exact GroupsAlong.cons Γ Γ2 Γ2 g [] hg (GroupsAlong.nil _)
  | cons Γ Γ₁ Γ₂' g' gs' hg' _ ih => exact GroupsAlong.cons Γ Γ₁ Γ2 g' (gs' ++ [g]) hg' (ih hg)

/-- Pick the grounding: some `θ` solves the state and sends each unsolved variable of the zonked
types to its own skolem above `B`. -/
theorem pick_grounding {s : CState} (hs : s.WF) (hnf : s.NF) {zts : List Ty}
    (hu : ∀ zt ∈ zts, ∀ m ∈ metasOf zt, s.Unbound m) {P : (Nat → Ty) → Prop}
    (hz : ∀ B, (∀ zt ∈ zts, zt.SkLt B) → ∀ θ, Solves θ s →
      (∀ zt ∈ zts, ∀ m ∈ metasOf zt, θ m = .skolem (B + m)) → P θ) : ∃ θ, P θ := by
  obtain ⟨B, hB0⟩ := Ty.exists_skLt_list (Ty.skOfList zts)
  have hB : ∀ zt ∈ zts, zt.SkLt B := fun zt hzt k hk => hB0 k (mem_skOfList.mpr ⟨zt, hzt, hk⟩)
  obtain ⟨θ, hθ, hfresh⟩ := exists_solves_with hs hnf (fun m => .skolem (B + m)) (fun _ => rfl)
  exact ⟨θ, hz B hB θ hθ (fun zt hzt m hm => hfresh m (hu zt hzt m hm))⟩


/-- The declaration node `i` stands for. -/
def Plan.declAt (pl : Plan) (i : Nat) : Decl := (pl.nodes[i]?.getD default).toDecl

theorem Plan.declAt_mem {p : Program} {pl : Plan} (hinv : Plan.Inv p pl) {i : Nat}
    (hi : i < pl.nodes.size) : pl.declAt i ∈ p.decls := by
  have hmem : pl.declAt i ∈ pl.nodes.toList.map Node.toDecl := by
    refine List.mem_map.mpr ⟨pl.nodes[i], Array.mem_toList_iff.mpr (Array.getElem_mem hi), ?_⟩
    simp [Plan.declAt, hi]
  rw [hinv.nodes_eq] at hmem
  exact (List.mem_filter.mp hmem).1

/-- A node list whose `fn` nodes are all of it is a list of `fnN`. -/
theorem exists_fnN : ∀ ms : List Node,
    (ms.filterMap (fun nd => match nd with | Node.fnN f => some f | _ => none)).length =
      ms.length → ∃ fs : List FnInfo, ms = fs.map Node.fnN
  | [], _ => ⟨[], rfl⟩
  | nd0 :: rest, hl => by
    cases nd0 with
    | letN nm a i =>
      simp only [List.filterMap_cons, List.length_cons] at hl
      have := List.length_filterMap_le (fun nd => match nd with | Node.fnN f => some f | _ => none) rest
      omega
    | fnN f =>
      simp only [List.filterMap_cons, List.length_cons, Nat.add_right_cancel_iff] at hl
      obtain ⟨fs, rfl⟩ := exists_fnN rest hl
      exact ⟨f :: fs, rfl⟩

theorem Judgment.Groups.perm {T : Table} {Γ Γ' : Ctx} {ds ds' : List Decl} (h : Groups T Γ ds Γ')
    (hp : ds.Perm ds') : Groups T Γ ds' Γ' := by
  induction h generalizing ds' with
  | nil Γ =>
    have : ds' = [] := (List.Perm.eq_nil hp.symm)
    subst this
    exact Groups.nil _
  | step Γ Γ₁ Γ₂ ds'' g rest hperm hg hrest ih =>
    exact Groups.step Γ Γ₁ Γ₂ ds' g rest (hp.symm.trans hperm) hg hrest

theorem flatMap_map_decl (h : Nat → Decl) :
    ∀ L : List (List Nat), L.flatMap (fun g => g.map h) = L.flatten.map h
  | [] => rfl
  | g :: L => by simp [List.flatMap_cons, List.flatten_cons, List.map_append, flatMap_map_decl h L]

/-- Each group's declarations in the order `runPlan` types them. A `fn` group's members are in
reverse of source order: `inferFnGroupFix_sound` states its `GroupTy` over `fns.reverse`, because
the checker conses the group's environment and `out`, and restating it over source order needs a
context-exchange lemma for `HasType`/`MemberOk` that does not exist. A `let` group has one
member. -/
def Plan.declGroups (pl : Plan) : List (List Decl) :=
  pl.order.map fun g => (g.map pl.declAt).reverse

theorem flatten_map_reverse_perm :
    ∀ L : List (List Decl), (L.map List.reverse).flatten.Perm L.flatten
  | [] => List.Perm.refl _
  | g :: L => by
    simp only [List.map_cons, List.flatten_cons]
    exact (List.reverse_perm g).append (flatten_map_reverse_perm L)

theorem declAt_range {p : Program} {pl : Plan} (hinv : Plan.Inv p pl) :
    (List.range pl.nodes.size).map pl.declAt = p.nodes := by
  rw [← hinv.nodes_eq]
  apply List.ext_getElem
  · simp
  · intro i h1 h2
    simp only [List.getElem_map, List.getElem_range, Plan.declAt]
    have hi : i < pl.nodes.size := by simpa using h2
    simp [hi]

/-- Following the checker's groups in order types the program's declarations. -/
theorem Plan.along_groups {p : Program} {pl : Plan} (hinv : Plan.Inv p pl) {T : Table}
    {Γ Γ' : Ctx} (h : GroupsAlong T Γ pl.declGroups Γ') : Groups T Γ p.nodes Γ' := by
  refine h.groups.perm ?_
  have e : pl.declGroups = (pl.order.map fun g => g.map pl.declAt).map List.reverse := by
    simp [Plan.declGroups, Function.comp_def]
  rw [e, ← declAt_range hinv]
  refine (flatten_map_reverse_perm _).trans ?_
  rw [← List.flatMap_def, flatMap_map_decl]
  exact hinv.order_perm.map _

theorem runPlan_sound {rules : Rules} (hr : rules.localLetMono = true) (htab : rules.tab.WF)
    {p : Program} {pl : Plan} (hinv : Plan.Inv p pl) (hp : p.Surf) :
    Wp (runPlan rules pl) (fun _ _ => ∃ Γ, GroupsAlong rules.tab Ctx.prelude pl.declGroups Γ ∧
      ∀ pos sg body, (pos, sg, body) ∈ pl.mains → MainOk rules.tab Γ sg body) {} := by
  have hord : ∀ g ∈ pl.order, ∀ i ∈ g, Decl.Surf (pl.declAt i) := fun g hg i hi =>
    hp _ (Plan.declAt_mem hinv (hinv.order_lt g hg i hi))
  unfold runPlan
  dsimp only
  refine Wp.bind (Wp.forIn_prefix
    (fun (pre : List (List Nat)) (env : Env) s1 => Ext {} s1 ∧ s1.WF ∧ Env.Closed env ∧
      ∃ Γ, (∀ θ, Env.app θ env = Γ) ∧
        GroupsAlong rules.tab Ctx.prelude (pre.map fun g => (g.map pl.declAt).reverse) Γ)
    pl.order preludeEnv ⟨Ext.refl _, CState.WF.init, Env.Closed.prelude, Ctx.prelude,
      Env.app_prelude, GroupsAlong.nil _⟩ ?_ ?_)
  · intro pre g post env s1 hpre ⟨e1, h1, hcl, Γ, hΓ, hgr⟩
    have hgm : g ∈ pl.order := by rw [← hpre]; simp
    have hnf1 : s1.NF := e1.nf CState.NF.init
    split
    · rename_i nm a i heq
      split
      · exact Wp.bind (Wp.reject' _ _)
      · obtain ⟨i0, hg0⟩ : ∃ i0, g = [i0] := by
          cases g with
          | nil => simp at heq
          | cons i0 rest =>
            cases rest with
            | nil => exact ⟨i0, rfl⟩
            | cons j rest' => simp at heq
        subst hg0
        have hnode : pl.nodes[i0]?.getD default = Node.letN nm a i := by simpa using heq
        have hsurf : Decl.Surf (Decl.letD nm a i) := by
          have := hord [i0] hgm i0 (by simp)
          simpa [Plan.declAt, hnode, Node.toDecl] using this
        refine Wp.bind (inferLet_sound hr htab h1 hnf1 hcl hsurf.1 hsurf.2 ?_)
        intro env' s' ex w hcl' ⟨zt, hu, hz⟩
        refine Wp.pure' ⟨_, rfl, e1.trans ex, w, hcl', ?_⟩
        have hnf' : s'.NF := ex.nf hnf1
        obtain ⟨θ, hθg⟩ := pick_grounding (zts := [zt]) w hnf' (by simpa using hu)
          (P := fun θ => GroupTy rules.tab (Env.app θ env) [Decl.letD nm a i] (Env.app θ env'))
          (fun B hB θ hθ hm => hz B (hB zt (by simp)) θ hθ (hm zt (by simp)))
        refine ⟨Env.app θ env', fun θ' => Env.app_closed hcl' θ' θ, ?_⟩
        rw [hΓ θ] at hθg
        have := GroupsAlong.snoc hgr hθg
        simpa [Plan.declAt, hnode, Node.toDecl] using this
    · rename_i hnotlet
      split
      · exact Wp.bind (Wp.reject' _ _)
      · rename_i hlen'
        simp only [bne_iff_ne, ne_eq, Decidable.not_not] at hlen'
        have hlen := hlen'
        have hne : (List.filterMap (fun nd => match nd with | Node.fnN f => some f | _ => none)
            (List.map (fun i => pl.nodes[i]?.getD default) g)) ≠ [] := by
          intro h0
          have h3 := congrArg List.length h0
          have hpos : (List.map (fun i => pl.nodes[i]?.getD default) g).length ≠ 0 := by
            intro h
            exact hinv.order_ne g hgm (List.length_eq_zero_iff.mp (by simpa using h))
          exact hpos (hlen.symm.trans h3)
        have hfsurf : ∀ f ∈ (List.filterMap (fun nd => match nd with | Node.fnN f => some f | _ => none)
            (List.map (fun i => pl.nodes[i]?.getD default) g)), f.Surf := by
          intro f hf
          obtain ⟨nd, hnd, hfe⟩ := List.mem_filterMap.mp hf
          obtain ⟨i1, hi1, rfl⟩ := List.mem_map.mp hnd
          have hs1 := hord g hgm i1 hi1
          cases hnd' : pl.nodes[i1]?.getD default with
          | letN nm a i => rw [hnd'] at hfe; simp at hfe
          | fnN f' =>
            rw [hnd'] at hfe
            simp only [Option.some.injEq] at hfe
            subst hfe
            have h2 : Decl.Surf (Node.toDecl (Node.fnN f')) := by
              simpa [Plan.declAt, hnd'] using hs1
            exact h2
        refine Wp.bind (inferFnGroupFix_sound hr htab h1 hnf1 hcl hne hfsurf ?_)
        intro env' s' ex w hcl' ⟨zts, hu, hz⟩
        refine Wp.pure' ⟨_, rfl, e1.trans ex, w, hcl', ?_⟩
        have hnf' : s'.NF := ex.nf hnf1
        obtain ⟨θ, hθg⟩ := pick_grounding (zts := zts) w hnf' hu
          (P := fun θ => GroupTy rules.tab (Env.app θ env) _ (Env.app θ env')) hz
        refine ⟨Env.app θ env', fun θ' => Env.app_closed hcl' θ' θ, ?_⟩
        rw [hΓ θ] at hθg
        have heq : (g.map pl.declAt).reverse = List.map FnInfo.toDecl (List.filterMap
            (fun nd => match nd with | Node.fnN f => some f | _ => none)
            (List.map (fun i => pl.nodes[i]?.getD default) g)).reverse := by
          rw [List.map_reverse]
          congr 1
          obtain ⟨fs, hfs⟩ := exists_fnN _ hlen
          have hd : g.map pl.declAt =
              (List.map (fun i => pl.nodes[i]?.getD default) g).map Node.toDecl := by
            rw [List.map_map]; rfl
          rw [hd, hfs]
          simp only [List.filterMap_map, Function.comp_def, List.filterMap_some, List.map_map]
          rfl
        rw [List.map_append, List.map_singleton, heq]
        exact GroupsAlong.snoc hgr hθg
  · intro env s1 ⟨e1, h1, hcl, Γ, hΓ, hgr⟩
    have hnf1 : s1.NF := e1.nf CState.NF.init
    have hmsurf : ∀ m ∈ pl.mains, m.2.2.Surf := by
      intro m hm
      obtain ⟨pos, sg, body⟩ := m
      have := hp _ ((hinv.mains_eq sg body).mpr ⟨pos, hm⟩)
      exact this
    refine Wp.bind (Wp.forIn_prefix
      (fun (pre2 : List (Nat × Option (Ty × Eff) × Expr)) (_ : PUnit) s2 => Ext s1 s2 ∧ s2.WF ∧
        ∀ m ∈ pre2, MainOk rules.tab Γ m.2.1 m.2.2) pl.mains PUnit.unit ⟨Ext.refl _, h1, by simp⟩
        ?_ ?_)
    · intro pre2 m post u s2 hpre2 ⟨e2, h2, hdone⟩
      have hmm : m ∈ pl.mains := by rw [← hpre2]; simp
      obtain ⟨pos, sg, body⟩ := m
      have hbs := hmsurf _ hmm
      have hnf2 : s2.NF := e2.nf hnf1
      cases sg with
      | none => exact Wp.bind (Wp.reject' _ _)
      | some re =>
        obtain ⟨r, e⟩ := re
        dsimp only
        split
        · rename_i hrty
          split
          · rename_i he
            have hr' : r = Ty.unit ∨ r = Ty.int := by
              simp only [Bool.or_eq_true] at hrty
              rcases hrty with h | h
              · exact Or.inl (eq_of_beq h)
              · exact Or.inr (eq_of_beq h)
            have he' : e = Eff.io := Eff.eq_of_beq he
            refine Wp.bind (checkBody_sound (params := []) hr htab h2 hnf2 (hcl.wf _) hcl.nf
              (fun p hp => by cases hp) (fun p hp => by cases hp) ?_ ?_
              hbs ?_)
            · rcases hr' with rfl | rfl <;> simp
            · rcases hr' with rfl | rfl <;> simp
            · intro s' ex w hty
              obtain ⟨θ, hθ⟩ := exists_solves w (ex.nf hnf2)
              obtain ⟨tb, eb, h1', h2', _⟩ := hty θ hθ
              refine Wp.pure' ⟨_, rfl, e2.trans ex, w, ?_⟩
              intro m hm
              rcases List.mem_append.mp hm with hm | hm
              · exact hdone m hm
              · have : m = (pos, some (r, e), body) := by simpa using hm
                subst this
                have hrapp : Ty.app θ r = r := by rcases hr' with rfl | rfl <;> rfl
                refine ⟨r, by rw [he'], hr', tb, eb, ?_, ?_⟩
                · have : bindParams (Env.app θ env) (([] : List (String × Ty)).map
                      fun p => (p.1, Ty.app θ p.2)) = Γ := by
                    simp [bindParams, hΓ θ]
                  rw [this] at h1'
                  exact h1'
                · rw [hrapp] at h2'; exact h2'
          · exact Wp.bind (Wp.reject' _ _)
        · exact Wp.bind (Wp.reject' _ _)
    · intro u s2 ⟨e2, h2, hdone⟩
      exact Wp.pure' ⟨Γ, hgr, fun pos sg body hm => hdone _ hm⟩

/-- **T2 at the checker's order.** If the checker accepts a program whose signatures and annotations
are surface types and whose terms are surface terms, then its plan has the shape `Plan.Inv` states
(distinct names, at most one `main`), its field types are read, and the declarative judgment types
the declarations group by group in exactly the order `pl.order` gives, and each `main` against the
context that results. `Program.Typed` forgets what `T1` needs: the order, which the run-time
semantics follows, the unique names and the single `main`. -/
theorem checkProgram_plan_sound {p : Program} {fuel : Nat} (hp : p.Surf)
    (h : checkProgram {} p fuel = .ok ()) :
    ∃ pl, checkTypes p = .ok p.table ∧ checkPlan p = .ok pl ∧
      Plan.Inv p pl ∧ -- repeats `checkPlan_inv`, kept for consumers
      p.FieldsOk ∧ ∃ Γ, GroupsAlong p.table Ctx.prelude pl.declGroups Γ ∧
        ∀ pos sg body, (pos, sg, body) ∈ pl.mains → MainOk p.table Γ sg body := by
  unfold checkProgram at h
  rw [bind_ok_iff] at h
  obtain ⟨tab, htc, h⟩ := h
  have hwf := checkTypes_wf htc
  have htp := checkTypes_table p tab htc
  change (do
      let pl ← checkPlan p
      match ((runPlan { ({} : Rules) with tab := tab } pl).run fuel).run {} with
      | .ok _ => pure ()
      | .error e => throw e) = Except.ok () at h
  rw [bind_ok_iff] at h
  obtain ⟨pl, hpl, h⟩ := h
  have hinv := checkPlan_inv hpl
  cases hrun : ((runPlan { ({} : Rules) with tab := tab } pl).run fuel).run {} with
  | error e => simp [hrun] at h
  | ok a =>
    obtain ⟨u, s'⟩ := a
    have hrp := runPlan_sound (rules := { ({} : Rules) with tab := tab }) rfl hwf hinv hp
      fuel u s' hrun
    refine ⟨pl, htp ▸ htc, hpl, hinv, checkTypes_fieldsOk htc, ?_⟩
    rw [← htp]
    exact hrp

/-- **T2 for whole programs.** If the checker accepts a program whose signatures and annotations
are surface types and whose terms are surface terms (what the parser builds: no metavariable,
skolem or `gen`), the declarative judgment types it. Type declarations are unconstrained. -/
theorem checkProgram_sound {p : Program} {fuel : Nat} (hp : p.Surf)
    (h : checkProgram {} p fuel = .ok ()) : p.Typed := by
  obtain ⟨pl, -, -, hinv, hfo, Γ, hgr, hmain⟩ := checkProgram_plan_sound hp h
  refine ⟨hfo, Γ, Plan.along_groups hinv hgr, fun sg body hm => ?_⟩
  obtain ⟨pos, hpos⟩ := (hinv.mains_eq sg body).mp hm
  exact hmain pos sg body hpos

end SproutCore
