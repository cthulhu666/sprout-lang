import SproutCore.RtSafety
import SproutCore.ProgramSound
import SproutCore.TableWF
import SproutCore.Tests

/-!
# T1: type safety for a program the checker accepts (docs/lean-model-v0.md §5, §9 2d-5c)

`runProgram_safe`: the run of a program `checkProgram {}` accepts never ends `wrong`. It builds on
2d-5b (`run_typed`: a run of a typed term is not `wrong`) by carrying the invariant `RtEnv.Ok`
through the run's phases: the `fn`s become the environment, each top-level `let` is run in the
checker's group order and stored (`RtEnv.Ok.cons_val`), then `main` runs.

* **Context.** The source is typed in `Γ`, keyed by the written names; the run reads `@name`.
  `Ctx.at Γ` is `Γ` with every key prefixed `@`.
* **Resolution.** A source term typed in `Γ` resolves to a term typed in `Γ.at`
  (`HasTypeR.resolve`); a `fn` body does it under its parameters (`HasTypeR.resolve_params`),
  and its context is the group's monomorphic entries, which the generalised entries cover
  (`FnWit.entryIn_le_entryOut`).
* **One group.** `RunInv` is the state after some groups: `RtEnv.Ok` at `Γ.at`, the keys of `Γ`
  (the prelude's `print_str` and the groups run), and the `let`s computed. A `fn` group extends
  it by `RtEnv.Ok.append_fns` (`RunInv.fnGroup`), a `let` group by `run_typed` and
  `RtEnv.Ok.cons_val` (`RunInv.letGroup`).
* **The premises.** Surface terms (`Program.Surf`, for T2's plan), no `@` names
  (`Program.NoAt`, so resolution cannot capture), and no `print_str` of its own
  (`Program.declaresPrint`): the run then reads the prelude's, which `Ctx.prelude` types. A
  program that declares one is typed in the source with the prelude's `print_str` in an earlier
  group's use and run with the user's; that is safe only because `orderGroups` places referenced
  groups first, which `Plan.Inv` does not state (BACKLOG.md).
-/

namespace SproutCore

open Judgment

namespace Judgment

/-! ### The run-time context -/

/-- The run-time context: every key read at its `@` name. -/
def Ctx.at (Γ : Ctx) : Ctx := Γ.map fun p => ("@" ++ p.1, p.2)

theorem Ctx.at_cons (x : String) (b : Binding) (Γ : Ctx) :
    Ctx.at ((x, b) :: Γ) = ("@" ++ x, b) :: Ctx.at Γ := rfl

theorem Ctx.at_append (Γ Δ : Ctx) : Ctx.at (Γ ++ Δ) = Ctx.at Γ ++ Ctx.at Δ := by
  simp [Ctx.at]

/-- `@` is a prefix, so it does not change which key a name finds. -/
theorem Ctx.at_lookup (Γ : Ctx) (x : String) : Γ.at.lookup ("@" ++ x) = Γ.lookup x := by
  induction Γ with
  | nil => rfl
  | cons p Γ ih =>
    obtain ⟨k, b⟩ := p
    simp only [Ctx.at_cons, List.lookup_cons]
    by_cases hxk : x = k
    · subst hxk
      simp
    · have h1 : ("@" ++ x == "@" ++ k) = false := by simpa using hxk
      have h2 : (x == k) = false := by simpa using hxk
      simp only [h1, h2, ih]

theorem Ctx.mem_at {Γ : Ctx} {q : String × Binding} (h : q ∈ Γ.at) :
    ∃ k, q.1 = "@" ++ k ∧ (k, q.2) ∈ Γ := by
  obtain ⟨⟨k, b⟩, hk, rfl⟩ := List.mem_map.mp h
  exact ⟨k, rfl, hk⟩

/-! ### Types -/

/-- The converse of `Ty.ok_mkArr`: an arrow made by `mkArr` is in range only if its parts are. -/
theorem Ty.ok_of_mkArr {n : Nat} {ps : List Ty} {r : Ty} {e : Eff}
    (h : (mkArr ps r e).ok n = true) : Ty.okList n ps = true ∧ r.ok n = true := by
  by_cases hm : Ty.mergeable ps r e = true
  · obtain ⟨q, qs, r', e', rfl, rfl, hp, hmk⟩ := mkArr_merge hm
    rw [hmk] at h
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true'] at h
    have hmg : Ty.mergeable (ps ++ q :: qs) r' e' = Ty.mergeable (q :: qs) r' e' := by
      obtain ⟨p, ps0, rfl⟩ := List.exists_cons_of_ne_nil hp
      simp [Ty.mergeable]
    rw [hmg] at h
    have hl := Ty.okList_iff.mp h.1.1
    refine ⟨Ty.okList_iff.mpr fun t ht => hl t (List.mem_append_left _ ht), ?_⟩
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true']
    exact ⟨⟨Ty.okList_iff.mpr fun t ht => hl t (List.mem_append_right _ ht), h.1.2⟩, h.2⟩
  · rw [mkArr_keep (by simpa using hm)] at h
    simp only [Ty.ok, Bool.and_eq_true, Bool.not_eq_true'] at h
    exact h.1

/-- A type a scheme generalises is solved: it is the scheme's body at skolems. -/
theorem Generalises.solved {t : Ty} {s : Scheme} (h : Generalises t s) : t.Solved := by
  obtain ⟨hok, -, ids, hl, -, rfl⟩ := h
  exact Ty.inst_ok (by simpa using hl) (fun u hu => by
    obtain ⟨k, -, rfl⟩ := List.mem_map.mp hu
    rfl) s.t hok

/-! ### Resolution -/

/-- `Γ` read at `Γ'`: every name `Γ` binds in `gs` is bound as well at its `@` key. If every key of
`Γ` is in `gs`, the other half of `RenOk` is empty. -/
theorem RenOk.of_le {gs : List String} {Γ Γ' : Ctx} (hk : ∀ p ∈ Γ, p.1 ∈ gs)
    (hle : ∀ x, LookupLe Γ Γ' x x) : RenOk gs [] Γ Γ'.at := by
  refine ⟨fun x hx b hb => ?_, fun x _ _ b hb => ?_⟩
  · exfalso
    have hxg : x ∈ gs := hk _ (mem_of_lookup_eq_some hb)
    rcases hx with hx | hx
    · simp at hx
    · exact hx hxg
  · obtain ⟨b', hb', hle'⟩ := hle x b hb
    exact ⟨b', by rw [Ctx.at_lookup]; exact hb', hle'⟩

/-- A context read at its own `@` keys. -/
theorem RenOk.self {gs : List String} {Γ : Ctx} (hk : ∀ p ∈ Γ, p.1 ∈ gs) : RenOk gs [] Γ Γ.at :=
  RenOk.of_le hk fun _ b hb => ⟨b, hb, Binding.Le.refl _⟩

variable {T : Table}

/-- A term typed under the context of a `fn`'s parameters resolves under their `@`-reading, the
parameters being the names `bs` binds (which `Expr.resolve` leaves alone). -/
theorem HasTypeR.resolve_params {gs : List String} {Δ Δ' : Ctx} (hr : RenOk gs [] Δ Δ')
    {bs : List (String × Ty)} (hbs : ∀ q ∈ bs, noAtName q.1 = true) {e : Expr} {t : Ty} {ε : Eff}
    (h : HasTypeR T (bindParams Δ bs) e t ε) (hn : e.BindNoAt = true) :
    HasTypeR T (bindParams Δ' bs) (e.resolve gs (bs.map (·.1))) t ε := by
  have h1 := hr.renLk.bindParams bs hbs
  have hd : dropNames (dropNames (gs.map fun g => (g, Expr.var ("@" ++ g))) []) (bs.map (·.1)) =
      dropNames (gs.map fun g => (g, Expr.var ("@" ++ g))) (bs.map (·.1)) := by
    simp [dropNames]
  rw [hd] at h1
  exact h.rename h1 hn

/-- Resolving keeps the binders: the substituted values are variables. -/
theorem Expr.bindOk_resolve {P : String → Bool} (gs bd : List String) {e : Expr}
    (h : e.BindOk P = true) : (e.resolve gs bd).BindOk P = true := by
  refine Expr.bindOk_subst e (fun x v hx => ?_) h
  rw [lookup_dropNames, lookup_map_self] at hx
  by_cases hb : x ∈ bd <;> by_cases hg : x ∈ gs <;> simp [hb, hg] at hx
  rw [← hx]
  rfl

/-- A member's body, typed in the group's context, resolved and typed in the run-time context. The
group's entries inside the group are monomorphic and the run-time context holds the generalised
ones (`FnWit.entryIn_le_entryOut`), which `RenOk` takes. -/
theorem FnWit.bodyOk {gs : List String} {Δ Δ' : Ctx} {w : FnWit}
    (hg : Generalises w.τ w.s) (hm : MemberOk T Δ w) (hr : RenOk gs [] Δ Δ')
    (hps : ∀ q ∈ w.f.params, noAtName q.1 = true) (hn : w.f.body.BindNoAt = true) :
    FnBodyOk T Δ' (w.f.params.map (·.1)) (w.f.body.resolve gs (w.f.params.map (·.1))) w.s := by
  obtain ⟨-, pts, r, e, tb, eb, hpar, hret, hτ, hbody, hfl, hle⟩ := hm
  have hlen : pts.length = w.f.params.length := ParamsTy.length_eq hpar
  have hsol := hg.solved
  rw [hτ] at hsol
  obtain ⟨hps', hr'⟩ := Ty.ok_of_mkArr hsol
  have hpts : ∀ u ∈ pts, u.Solved := Ty.okList_iff.mp hps'
  have hb : HasTypeR T (bindParams Δ ((w.f.params.map (·.1)).zip pts)) w.f.body r e :=
    .sub _ _ tb r eb e hbody.toR hfl hr' hle
  have hbs : ∀ q ∈ (w.f.params.map (·.1)).zip pts, noAtName q.1 = true := fun q hq => by
    obtain ⟨a, ha, hx⟩ := List.mem_map.mp (List.of_mem_zip hq).1
    rw [← hx]
    exact hps a ha
  have hb' := HasTypeR.resolve_params hr hbs hb hn
  have hz : List.map (·.1) ((w.f.params.map (·.1)).zip pts) = w.f.params.map (·.1) :=
    List.map_fst_zip (by simp [hlen])
  rw [hz] at hb'
  refine ⟨pts, r, e, hτ ▸ hg, by simp [hlen], hpts, hr', hb', ?_⟩
  exact Expr.bindOk_resolve _ _ hn

/-! ### The `fn`s the run builds -/

/-- A `fn` node's entry in `RtEnv.fns`: its parameter names and its resolved body, keyed `@name`. -/
def fnEntry (gs : List String) (f : FnInfo) : String × List String × Expr :=
  ("@" ++ f.name, f.params.map (·.1), f.body.resolve gs (f.params.map (·.1)))

/-- The `fn`s of a node list, as `runProgram` builds them. -/
def fnsOf (gs : List String) (ns : List Node) : List (String × List String × Expr) :=
  ns.filterMap fun nd => match nd with
    | .fnN f => some (fnEntry gs f)
    | _ => none

/-- With distinct names, a `fn` node finds its own entry. -/
theorem fnsOf_find (gs : List String) : ∀ (ns : List Node), (ns.map Node.name).Nodup →
    ∀ f, Node.fnN f ∈ ns →
      (fnsOf gs ns).find? (fun q => q.1 == "@" ++ f.name) = some (fnEntry gs f)
  | [], _, f, h => by simp at h
  | nd :: rest, hnd, f, hm => by
    rw [List.map_cons, List.nodup_cons] at hnd
    cases nd with
    | fnN f' =>
      rcases List.mem_cons.mp hm with h | h
      · have : f = f' := by injection h
        subst this
        simp [fnsOf, fnEntry]
      · have hne : ("@" ++ f'.name == "@" ++ f.name) = false := by
          have : f'.name ≠ f.name := fun he =>
            hnd.1 (by
              show f'.name ∈ rest.map Node.name
              rw [he]
              exact List.mem_map_of_mem (f := Node.name) h)
          simpa using this
        simp only [fnsOf, List.filterMap_cons, List.find?_cons, fnEntry] at hne ⊢
        rw [hne]
        exact fnsOf_find gs rest hnd.2 f h
    | letN n a i =>
      rcases List.mem_cons.mp hm with h | h
      · cases h
      · simp only [fnsOf, List.filterMap_cons] at ⊢
        exact fnsOf_find gs rest hnd.2 f h

/-- A name no `fn` node has is no `fn` entry. -/
theorem fnsOf_find_none (gs : List String) (ns : List Node) (x : String)
    (h : ∀ f, Node.fnN f ∈ ns → f.name ≠ x) :
    (fnsOf gs ns).find? (fun q => q.1 == "@" ++ x) = none := by
  rw [List.find?_eq_none]
  intro e he
  obtain ⟨nd, hnd, hf⟩ := List.mem_filterMap.mp he
  cases nd with
  | fnN f =>
    simp only [Option.some.injEq] at hf
    subst hf
    simpa [fnEntry] using h f hnd
  | letN _ _ _ => simp at hf

end Judgment

/-! ### The plan, read at run time -/

/-- Distinct images: two elements with one image are one element. -/
theorem eq_of_nodup_map {α β : Type} {f : α → β} :
    ∀ {l : List α}, (l.map f).Nodup → ∀ {a b : α}, a ∈ l → b ∈ l → f a = f b → a = b
  | [], _, a, b, ha, _, _ => by simp at ha
  | x :: l, h, a, b, ha, hb, hab => by
    rw [List.map_cons, List.nodup_cons] at h
    rcases List.mem_cons.mp ha with h1 | h1 <;> rcases List.mem_cons.mp hb with h2 | h2
    · rw [h1, h2]
    · subst h1
      exact absurd (hab ▸ List.mem_map_of_mem (f := f) h2) h.1
    · subst h2
      exact absurd (hab.symm ▸ List.mem_map_of_mem (f := f) h1) h.1
    · exact eq_of_nodup_map h.2 h1 h2 hab

/-- The names the run resolves: every node's, and the prelude's `print_str`. -/
def Plan.gs (pl : Plan) : List String := pl.nodes.toList.map Node.name ++ ["print_str"]

/-- The `fn`s of the plan, as `runProgram` builds them. -/
def Plan.fns (pl : Plan) : List (String × List String × Expr) := fnsOf pl.gs pl.nodes.toList

/-- The name of node `i`. -/
def Plan.nameAt (pl : Plan) (i : Nat) : String := (pl.nodes[i]?.getD default).name

theorem Plan.nameAt_eq {pl : Plan} {j : Nat} {nd : Node} (h : pl.nodes[j]? = some nd) :
    pl.nameAt j = nd.name := by
  simp [Plan.nameAt, h]

theorem Plan.declAt_eq {pl : Plan} {j : Nat} {nd : Node} (h : pl.nodes[j]? = some nd) :
    pl.declAt j = nd.toDecl := by
  simp [Plan.declAt, h]

theorem Plan.exists_node {pl : Plan} {j : Nat} (h : j < pl.nodes.size) :
    ∃ nd, pl.nodes[j]? = some nd := ⟨pl.nodes[j], by simp [h]⟩

theorem Plan.mem_of_nodes {pl : Plan} {j : Nat} {nd : Node} (h : pl.nodes[j]? = some nd) :
    nd ∈ pl.nodes.toList := by
  obtain ⟨hj, rfl⟩ := Array.getElem?_eq_some_iff.mp h
  exact Array.mem_toList_iff.mpr (Array.getElem_mem hj)

theorem Plan.name_mem_gs {pl : Plan} {nd : Node} (h : nd ∈ pl.nodes.toList) :
    nd.name ∈ pl.gs := by
  simp only [Plan.gs, List.mem_append]
  exact Or.inl (List.mem_map_of_mem h)

theorem Plan.print_mem_gs (pl : Plan) : "print_str" ∈ pl.gs := by
  simp [Plan.gs]

section PlanFacts

variable {p : Program} {pl : Plan}

/-- A node stands for a declaration of the program. -/
theorem Plan.node_decl_mem (hinv : Plan.Inv p pl) {nd : Node} (h : nd ∈ pl.nodes.toList) :
    nd.toDecl ∈ p.decls := by
  have hm : nd.toDecl ∈ pl.nodes.toList.map Node.toDecl := List.mem_map_of_mem h
  rw [hinv.nodes_eq] at hm
  exact (List.mem_filter.mp hm).1

/-- No node is named `print_str` when the program declares none. -/
theorem Plan.name_ne_print (hinv : Plan.Inv p pl) (hp : p.declaresPrint = false) {nd : Node}
    (h : nd ∈ pl.nodes.toList) : nd.name ≠ "print_str" := by
  intro he
  have hd := Plan.node_decl_mem hinv h
  simp only [Program.declaresPrint, Bool.eq_false_iff, ne_eq, List.any_eq_true, not_exists,
    not_and] at hp
  apply hp _ hd
  cases nd <;> simpa [Node.toDecl, Node.name] using he

/-- The `fn`s of a program with no `@` names have none in a name, a parameter or the body. -/
theorem Plan.fn_noAt (hinv : Plan.Inv p pl) (hn : p.NoAt = true) {f : FnInfo}
    (h : Node.fnN f ∈ pl.nodes.toList) :
    noAtName f.name = true ∧ f.params.all (noAtName ·.1) = true ∧ f.body.NoAt = true := by
  have hd := Plan.node_decl_mem hinv h
  simp only [Program.NoAt, List.all_eq_true] at hn
  have := hn _ hd
  simpa [Node.toDecl, Bool.and_eq_true, and_assoc] using this

theorem Plan.let_noAt (hinv : Plan.Inv p pl) (hn : p.NoAt = true) {n : String} {a : Option Ty}
    {i : Expr} (h : Node.letN n a i ∈ pl.nodes.toList) :
    noAtName n = true ∧ i.NoAt = true := by
  have hd := Plan.node_decl_mem hinv h
  simp only [Program.NoAt, List.all_eq_true] at hn
  have := hn _ hd
  simpa [Node.toDecl, Bool.and_eq_true] using this

/-- A `main` of the plan has a body with no `@` names. -/
theorem Plan.main_noAt (hinv : Plan.Inv p pl) (hn : p.NoAt = true) {pos : Nat}
    {sg : Option (Ty × Eff)} {body : Expr} (h : (pos, sg, body) ∈ pl.mains) :
    body.NoAt = true := by
  have hd := (hinv.mains_eq sg body).mpr ⟨pos, h⟩
  simp only [Program.NoAt, List.all_eq_true] at hn
  simpa using hn _ hd

/-- The run's environment finds a `fn` node's entry. -/
theorem Plan.fn?_node (hinv : Plan.Inv p pl) {E : RtEnv} (hE : E.fns = pl.fns) {f : FnInfo}
    (h : Node.fnN f ∈ pl.nodes.toList) :
    E.fn? ("@" ++ f.name) =
      some (f.params.map (·.1), f.body.resolve pl.gs (f.params.map (·.1))) := by
  have := fnsOf_find pl.gs pl.nodes.toList hinv.names_nodup f h
  simp only [RtEnv.fn?, hE, Plan.fns, this, Option.map_some]
  rfl

/-- A `let` node's name is no `fn` of the environment. -/
theorem Plan.fn?_let (hinv : Plan.Inv p pl) {E : RtEnv} (hE : E.fns = pl.fns) {n : String}
    {a : Option Ty} {i : Expr} (h : Node.letN n a i ∈ pl.nodes.toList) :
    E.fn? ("@" ++ n) = none := by
  have := fnsOf_find_none pl.gs pl.nodes.toList n fun f hf he =>
    absurd (eq_of_nodup_map hinv.names_nodup hf h he) (by simp)
  simp only [RtEnv.fn?, hE, Plan.fns, this, Option.map_none]

/-- The prelude's `print_str` is no `fn` of the environment when the program declares none. -/
theorem Plan.fn?_print (hinv : Plan.Inv p pl) (hp : p.declaresPrint = false) {E : RtEnv}
    (hE : E.fns = pl.fns) : E.fn? "@print_str" = none := by
  have := fnsOf_find_none pl.gs pl.nodes.toList "print_str" fun f hf =>
    Plan.name_ne_print hinv hp hf
  have h2 : (fnsOf pl.gs pl.nodes.toList).find? (fun q => q.1 == "@print_str") = none := by
    simpa using this
  simp only [RtEnv.fn?, hE, Plan.fns, h2, Option.map_none]

/-- The names of the order's nodes are distinct. -/
theorem Plan.nameAt_nodup (hinv : Plan.Inv p pl) : (pl.order.flatten.map pl.nameAt).Nodup := by
  have h1 : (List.range pl.nodes.size).map pl.nameAt = pl.nodes.toList.map Node.name := by
    apply List.ext_getElem
    · simp
    · intro i h1 h2
      have hi : i < pl.nodes.size := by simpa using h2
      simp [Plan.nameAt, hi]
  have h2 := hinv.order_perm.map pl.nameAt
  rw [h1] at h2
  exact h2.nodup_iff.mpr hinv.names_nodup

end PlanFacts

namespace Judgment

/-! ### Groups of `fn`s -/

/-- Replacing a group's monomorphic entries by their generalised ones leaves every name read at
least as generally. -/
theorem LookupLe.map_append {Γ : Ctx} (ws : List FnWit)
    (hle : ∀ w ∈ ws, w.entryIn.2.Le w.entryOut.2) :
    ∀ x, LookupLe (ws.map FnWit.entryIn ++ Γ) (ws.map FnWit.entryOut ++ Γ) x x := by
  induction ws with
  | nil => exact fun x b hb => ⟨b, hb, Binding.Le.refl _⟩
  | cons w ws ih =>
    intro x b hb
    by_cases hx : x = w.f.name
    · subst hx
      simp only [List.map_cons, List.cons_append, FnWit.entryIn, FnWit.entryOut,
        List.lookup_cons_self, Option.some.injEq] at hb ⊢
      subst hb
      exact ⟨_, rfl, hle w (List.mem_cons_self ..)⟩
    · have hx' : (x == w.f.name) = false := by simpa using hx
      simp only [List.map_cons, List.cons_append, FnWit.entryIn, FnWit.entryOut,
        List.lookup_cons, hx'] at hb ⊢
      exact ih (fun w' hw' => hle w' (List.mem_cons_of_mem _ hw')) x b hb

/-! ### The run state -/

/-- The state after some of the groups: `E` reads `T`, the context `Γ` is `E`'s (`RtEnv.Ok`), and
`E.fns` are the plan's. A key of `Γ` is the prelude's `print_str` or the name of a node of an
earlier group (`done`); a computed `let` has a binding in `Γ`. -/
structure RunInv (pl : Plan) (T : Table) (Γ : Ctx) (E : RtEnv) (done : List String) : Prop where
  ok : RtEnv.Ok T Γ.at E
  fns : E.fns = pl.fns
  keys : ∀ p ∈ Γ, p.1 = "print_str" ∨ p.1 ∈ done
  done_gs : ∀ d ∈ done, d ∈ pl.gs
  lets : ∀ x v, E.let? x = some v → Γ.at.lookup x ≠ none

variable {p : Program} {pl : Plan} {T : Table} {Γ : Ctx} {E : RtEnv} {done : List String}

/-- Every key of the context is a name the run resolves. -/
theorem RunInv.keys_gs (h : RunInv pl T Γ E done) : ∀ q ∈ Γ, q.1 ∈ pl.gs := fun q hq =>
  (h.keys q hq).elim (fun e => by rw [e]; exact pl.print_mem_gs) (h.done_gs _)

/-- A name no earlier group has and the prelude does not is not in the context. -/
theorem RunInv.lookup_none (h : RunInv pl T Γ E done) {n : String} (hn : n ≠ "print_str")
    (hd : n ∉ done) : Γ.lookup n = none := by
  cases hl : Γ.lookup n with
  | none => rfl
  | some b =>
    rcases h.keys _ (mem_of_lookup_eq_some hl) with h1 | h1
    · exact absurd h1 hn
    · exact absurd h1 hd

/-- A term typed in the context is read at its `@` keys. -/
theorem RunInv.renOk (h : RunInv pl T Γ E done) : RenOk pl.gs [] Γ Γ.at :=
  RenOk.self h.keys_gs

/-- A member of a `fn` group stands for a `fn` node of the group. -/
theorem FnWit.exists_node {ws : List FnWit} {g : List Nat}
    (hws : ws.map (fun w => w.f.toDecl) = (g.map pl.declAt).reverse)
    (hlt : ∀ i ∈ g, i < pl.nodes.size) {w : FnWit} (hw : w ∈ ws) :
    ∃ j ∈ g, ∃ f, pl.nodes[j]? = some (Node.fnN f) ∧ f.name = w.f.name ∧
      f.params = w.f.params ∧ f.body = w.f.body := by
  have h1 : w.f.toDecl ∈ (g.map pl.declAt).reverse := by
    rw [← hws]
    exact List.mem_map_of_mem hw
  rw [List.mem_reverse, List.mem_map] at h1
  obtain ⟨j, hj, hd⟩ := h1
  obtain ⟨nd, hnd⟩ := Plan.exists_node (hlt j hj)
  rw [Plan.declAt_eq hnd] at hd
  cases nd with
  | fnN f =>
    simp only [Node.toDecl, FnD.toDecl, Decl.fn.injEq] at hd
    exact ⟨j, hj, f, hnd, hd.1, hd.2.1, hd.2.2.2⟩
  | letN n a i => simp [Node.toDecl, FnD.toDecl] at hd

/-- A group of `fn`s, run: the environment is already built (`E.fns`), so the state only grows its
context by the group's generalised entries (`RtEnv.Ok.append_fns`). -/
theorem RunInv.fnGroup (hinv : Plan.Inv p pl) (hn : p.NoAt = true) (hp : p.declaresPrint = false)
    (hI : RunInv pl T Γ E done) {ws : List FnWit} {g : List Nat}
    (hws : ws.map (fun w => w.f.toDecl) = (g.map pl.declAt).reverse)
    (hg : ∀ w ∈ ws, Generalises w.τ w.s)
    (hm : ∀ w ∈ ws, MemberOk T (ws.map FnWit.entryIn ++ Γ) w)
    (hlt : ∀ i ∈ g, i < pl.nodes.size) (hfresh : ∀ i ∈ g, pl.nameAt i ∉ done) :
    RunInv pl T (ws.map FnWit.entryOut ++ Γ) E (done ++ g.map pl.nameAt) := by
  have hnodes : ∀ w ∈ ws, ∃ j ∈ g, ∃ f, pl.nodes[j]? = some (Node.fnN f) ∧ f.name = w.f.name ∧
      f.params = w.f.params ∧ f.body = w.f.body := fun w hw => FnWit.exists_node hws hlt hw
  -- a member's name is the name of a node of the group
  have hname : ∀ w ∈ ws, w.f.name ∈ g.map pl.nameAt ∧ w.f.name ∈ pl.gs ∧
      w.f.name ≠ "print_str" ∧ w.f.name ∉ done := fun w hw => by
    obtain ⟨j, hj, f, hjf, hnm, -⟩ := hnodes w hw
    have hmem := Plan.mem_of_nodes hjf
    have hnj : pl.nameAt j = f.name := Plan.nameAt_eq hjf
    rw [← hnm]
    refine ⟨?_, Plan.name_mem_gs hmem, Plan.name_ne_print hinv hp hmem, ?_⟩
    · rw [← hnj]
      exact List.mem_map_of_mem hj
    · rw [← hnj]
      exact hfresh j hj
  have hkeysΔ : ∀ q ∈ ws.map FnWit.entryIn ++ Γ, q.1 ∈ pl.gs := fun q hq => by
    rcases List.mem_append.mp hq with hq | hq
    · obtain ⟨w, hw, rfl⟩ := List.mem_map.mp hq
      exact (hname w hw).2.1
    · exact hI.keys_gs q hq
  have hle := LookupLe.map_append (Γ := Γ) ws fun w hw =>
    FnWit.entryIn_le_entryOut w (hg w hw) (hg w hw).solved
  have hren : RenOk pl.gs [] (ws.map FnWit.entryIn ++ Γ) (Ctx.at (ws.map FnWit.entryOut ++ Γ)) :=
    RenOk.of_le hkeysΔ hle
  have hok : RtEnv.Ok T (Ctx.at (ws.map FnWit.entryOut ++ Γ)) E := by
    rw [Ctx.at_append]
    refine hI.ok.append_fns ?_
    intro q hq
    obtain ⟨k, hk, hkq⟩ := Ctx.mem_at hq
    obtain ⟨w, hw, hwq⟩ := List.mem_map.mp hkq
    simp only [FnWit.entryOut, Prod.mk.injEq] at hwq
    obtain ⟨hwk, hwb⟩ := hwq
    obtain ⟨j, hj, f, hjf, hnm, hpar, hbody⟩ := hnodes w hw
    have hmem := Plan.mem_of_nodes hjf
    obtain ⟨-, hps, hbn⟩ := Plan.fn_noAt hinv hn hmem
    obtain ⟨hnA, hnG, hnP, hnD⟩ := hname w hw
    have hfn := Plan.fn?_node hinv hI.fns hmem
    rw [hnm, hpar, hbody] at hfn
    have hbo := FnWit.bodyOk (gs := pl.gs) (hg w hw) (hm w hw) hren
      (by rw [← hpar]; exact List.all_eq_true.mp hps)
      (by rw [← hbody]; exact Expr.bindOk_of_noAt _ hbn)
    rw [Ctx.at_append] at hbo
    refine ⟨w.f.params.length, w.s, by rw [← hwb], by rw [hk]; exact noAtName_at _, ?_,
      ⟨_, _, by rw [hk, ← hwk]; exact hfn, hbo⟩, (hg w hw).2.1, (hg w hw).1⟩
    rw [hk, Ctx.at_lookup, ← hwk]
    exact hI.lookup_none hnP hnD
  refine ⟨hok, hI.fns, fun q hq => ?_, fun d hd => ?_, fun x v hx => ?_⟩
  · rcases List.mem_append.mp hq with hq | hq
    · obtain ⟨w, hw, rfl⟩ := List.mem_map.mp hq
      exact Or.inr (List.mem_append_right _ (hname w hw).1)
    · rcases hI.keys q hq with h | h
      · exact Or.inl h
      · exact Or.inr (List.mem_append_left _ h)
  · rcases List.mem_append.mp hd with hd | hd
    · exact hI.done_gs d hd
    · obtain ⟨i, hi, rfl⟩ := List.mem_map.mp hd
      obtain ⟨nd, hnd⟩ := Plan.exists_node (hlt i hi)
      rw [Plan.nameAt_eq hnd]
      exact Plan.name_mem_gs (Plan.mem_of_nodes hnd)
  · have h1 := hI.lets x v hx
    rw [Ctx.at_append, List.lookup_append]
    cases hl : (Ctx.at (ws.map FnWit.entryOut)).lookup x with
    | none => simpa [hl] using h1
    | some b => simp

/-! ### `runLets` -/

/-- A `runLets` over `fn` nodes does nothing. -/
theorem runLets_fns (gs : List String) (fuel : Nat) (st : RtEnv × List String) :
    ∀ l : List Node, (∀ nd ∈ l, ∃ f, nd = Node.fnN f) → runLets gs fuel st l = .ok st
  | [], _ => by simp [runLets]
  | nd :: l, h => by
    obtain ⟨f, rfl⟩ := h nd (List.mem_cons_self ..)
    simp only [runLets]
    exact runLets_fns gs fuel st l fun nd' h' => h nd' (List.mem_cons_of_mem _ h')

/-- `runLets` over a concatenation is `runLets` over the first, then the second. -/
theorem runLets_append (gs : List String) (fuel : Nat) :
    ∀ (l₁ l₂ : List Node) (st : RtEnv × List String), runLets gs fuel st (l₁ ++ l₂) =
      (runLets gs fuel st l₁).bind fun st' => runLets gs fuel st' l₂
  | [], l₂, st => rfl
  | nd :: l₁, l₂, st => by
    cases nd with
    | fnN f =>
      simp only [List.cons_append, runLets]
      exact runLets_append gs fuel l₁ l₂ st
    | letN n a i =>
      obtain ⟨E, out⟩ := st
      simp only [List.cons_append, runLets]
      rcases hr : run E fuel (i.resolve gs []) with ⟨r, o⟩
      cases r <;> first | rfl | simp [runLets_append]

/-- What a `runLets` run gives: an ended run is not `wrong`, a state satisfies `P`. -/
def LetsOk (P : RtEnv → Prop) : Except (RunRes × List String) (RtEnv × List String) → Prop
  | .error r => r.1 ≠ .wrong
  | .ok st => P st.1

/-- A computed `let` is the first of the environment's `lets` for its name, or it is not there. -/
theorem RtEnv.let?_snoc {E : RtEnv} {y x : String} {v w : Expr}
    (h : ({ E with lets := E.lets ++ [(y, v)] } : RtEnv).let? x = some w) :
    E.let? x = some w ∨ (E.let? x = none ∧ x = y) := by
  simp only [RtEnv.let?, List.find?_append] at h ⊢
  cases hf : E.lets.find? (fun q => q.1 == x) with
  | some q =>
    rw [hf] at h
    refine Or.inl ?_
    simpa using h
  | none =>
    rw [hf] at h
    simp only [Option.none_or, List.find?_cons, List.find?_nil] at h
    split at h
    · rename_i hb
      refine Or.inr ⟨rfl, ?_⟩
      exact (by simpa using hb : y = x).symm
    · simp at h

/-- A top-level `let`, run: the initialiser is typed in the run-time context, so its run is not
`wrong`, and a value it ends in extends the context (`RtEnv.Ok.cons_val`). -/
theorem RunInv.letGroup (hinv : Plan.Inv p pl) (hn : p.NoAt = true) (hp : p.declaresPrint = false)
    (hI : RunInv pl T Γ E done) {j : Nat} {n : String} {ann : Option Ty} {init : Expr}
    (hj : pl.nodes[j]? = some (Node.letN n ann init)) {t : Ty} {s : Scheme}
    (hty : HasType T Γ init t .pure) (hgen : Generalises t s) (hfresh : n ∉ done) (fuel : Nat)
    (out : List String) :
    LetsOk (fun E' => RunInv pl T ((n, .val s) :: Γ) E' (done ++ [n]))
      (runLets pl.gs fuel (E, out) [Node.letN n ann init]) := by
  have hmem := Plan.mem_of_nodes hj
  obtain ⟨-, hinit⟩ := Plan.let_noAt hinv hn hmem
  have hnP : n ≠ "print_str" := Plan.name_ne_print hinv hp hmem
  have hng : n ∈ pl.gs := Plan.name_mem_gs hmem
  have hbn : init.BindNoAt = true := Expr.bindOk_of_noAt _ hinit
  have hr0 : HasTypeR T Γ.at (init.resolve pl.gs []) t .pure := hty.toR.resolve hI.renOk hbn
  obtain ⟨hnw, hval⟩ := run_typed hI.ok hr0 (Expr.bindOk_resolve _ _ hbn) fuel
  simp only [runLets]
  rcases hrun : run E fuel (init.resolve pl.gs []) with ⟨r, o⟩
  rw [hrun] at hnw hval
  simp only [] at hnw hval
  cases r with
  | value v =>
    obtain ⟨-, hvn, hv⟩ := hval v rfl
    have hlx : Γ.at.lookup ("@" ++ n) = none := by
      rw [Ctx.at_lookup]
      exact hI.lookup_none hnP hfresh
    have hfx := Plan.fn?_let hinv hI.fns hmem
    have hlet : E.let? ("@" ++ n) = none := by
      cases h : E.let? ("@" ++ n) with
      | none => rfl
      | some v' => exact absurd hlx (hI.lets _ v' h)
    have hok := hI.ok.cons_val (noAtName_at n) hlx hfx hlet hgen.2.1 hgen.1 hvn hgen hv
    refine ⟨hok, hI.fns, fun q hq => ?_, fun d hd => ?_, fun x w hx => ?_⟩
    · rcases List.mem_cons.mp hq with rfl | hq
      · exact Or.inr (List.mem_append_right _ (List.mem_singleton_self _))
      · rcases hI.keys q hq with h | h
        · exact Or.inl h
        · exact Or.inr (List.mem_append_left _ h)
    · rcases List.mem_append.mp hd with hd | hd
      · exact hI.done_gs d hd
      · rw [List.mem_singleton.mp hd]
        exact hng
    · rw [Ctx.at_cons, List.lookup_cons]
      rcases RtEnv.let?_snoc hx with h | ⟨-, rfl⟩
      · have := hI.lets x w h
        split <;> simp [this]
      · simp
  | stuckMatch => exact hnw
  | stuckArity => exact hnw
  | wrong => exact absurd rfl hnw
  | fuel => exact hnw

/-- A `LetsOk` for a weaker state. -/
theorem LetsOk.mono {P Q : RtEnv → Prop} (h : ∀ E, P E → Q E)
    {R : Except (RunRes × List String) (RtEnv × List String)} (hR : LetsOk P R) : LetsOk Q R := by
  cases R with
  | error r => exact hR
  | ok st => exact h _ hR

/-! ### Over the groups -/

/-- A `let` group is one `let` node. -/
theorem let_group_node {g : List Nat} {name : String} {ann : Option Ty} {init : Expr}
    (hlt : ∀ i ∈ g, i < pl.nodes.size)
    (hd : (g.map pl.declAt).reverse = [Decl.letD name ann init]) :
    ∃ j, g = [j] ∧ pl.nodes[j]? = some (Node.letN name ann init) := by
  have h' : g.map pl.declAt = [Decl.letD name ann init] := by
    have := congrArg List.reverse hd
    simpa using this
  cases g with
  | nil => simp at h'
  | cons j g' =>
    simp only [List.map_cons, List.cons_eq_cons, List.map_eq_nil_iff] at h'
    obtain ⟨h1, rfl⟩ := h'
    obtain ⟨nd, hnd⟩ := Plan.exists_node (hlt j (List.mem_cons_self ..))
    rw [Plan.declAt_eq hnd] at h1
    cases nd with
    | fnN f => simp [Node.toDecl] at h1
    | letN n a i =>
      simp only [Node.toDecl, Decl.letD.injEq] at h1
      obtain ⟨rfl, rfl, rfl⟩ := h1
      exact ⟨j, rfl, hnd⟩

/-- A `fn` group is `fn` nodes. -/
theorem fn_group_nodes {g : List Nat} {ws : List FnWit}
    (hws : ws.map (fun w => w.f.toDecl) = (g.map pl.declAt).reverse) :
    ∀ nd ∈ g.filterMap (fun i => pl.nodes[i]?), ∃ f, nd = Node.fnN f := by
  intro nd hnd
  obtain ⟨i, hi, hnd⟩ := List.mem_filterMap.mp hnd
  have h1 : pl.declAt i ∈ ws.map (fun w => w.f.toDecl) := by
    rw [hws, List.mem_reverse]
    exact List.mem_map_of_mem hi
  rw [Plan.declAt_eq hnd] at h1
  obtain ⟨w, -, hw⟩ := List.mem_map.mp h1
  cases nd with
  | fnN f => exact ⟨f, rfl⟩
  | letN n a i => simp [Node.toDecl, FnD.toDecl] at hw

/-- The `runLets` of the groups the checker gives never ends `wrong`, and a state it ends in is
the invariant at the end of the groups. -/
theorem runLets_groups (hinv : Plan.Inv p pl) (hn : p.NoAt = true) (hp : p.declaresPrint = false)
    (fuel : Nat) :
    ∀ (gps : List (List Nat)) (Γ Γ' : Ctx) (E : RtEnv) (out done : List String),
      (∀ g ∈ gps, ∀ i ∈ g, i < pl.nodes.size) →
      (done ++ gps.flatten.map pl.nameAt).Nodup →
      GroupsAlong T Γ (gps.map fun g => (g.map pl.declAt).reverse) Γ' →
      RunInv pl T Γ E done →
      LetsOk (fun E' => RunInv pl T Γ' E' (done ++ gps.flatten.map pl.nameAt))
        (runLets pl.gs fuel (E, out) (gps.flatten.filterMap fun i => pl.nodes[i]?))
  | [], Γ, Γ', E, out, done, _, _, hga, hI => by
    simp only [List.map_nil] at hga
    cases hga
    simpa [runLets, LetsOk] using hI
  | g :: gps, Γ, Γ', E, out, done, hlt, hnd, hga, hI => by
    simp only [List.map_cons] at hga
    cases hga with
    | cons _ Γ₁ _ _ _ hg hrest =>
    have hltg : ∀ i ∈ g, i < pl.nodes.size := hlt g (List.mem_cons_self ..)
    have hltr : ∀ g' ∈ gps, ∀ i ∈ g', i < pl.nodes.size := fun g' hg' =>
      hlt g' (List.mem_cons_of_mem _ hg')
    have hnd' : (done ++ g.map pl.nameAt ++ gps.flatten.map pl.nameAt).Nodup := by
      have : done ++ (g :: gps).flatten.map pl.nameAt =
          done ++ g.map pl.nameAt ++ gps.flatten.map pl.nameAt := by
        simp [List.flatten_cons, List.map_append, List.append_assoc]
      rwa [this] at hnd
    have hfresh : ∀ i ∈ g, pl.nameAt i ∉ done := fun i hi hd => by
      have h1 := (List.nodup_append.mp hnd').1
      exact (List.nodup_append.mp h1).2.2 _ hd _ (List.mem_map_of_mem hi) rfl
    have hsplit : (g :: gps).flatten.filterMap (fun i => pl.nodes[i]?) =
        g.filterMap (fun i => pl.nodes[i]?) ++ gps.flatten.filterMap (fun i => pl.nodes[i]?) := by
      simp [List.flatten_cons, List.filterMap_append]
    have hdone : done ++ (g :: gps).flatten.map pl.nameAt =
        done ++ g.map pl.nameAt ++ gps.flatten.map pl.nameAt := by
      simp [List.flatten_cons, List.map_append, List.append_assoc]
    rw [hsplit, runLets_append, hdone]
    generalize hd : (g.map pl.declAt).reverse = ds at hg
    cases hg with
    | letG name ann init t s hty _ hgen _ =>
      obtain ⟨j, rfl, hj⟩ := let_group_node hltg hd
      have hnj : pl.nameAt j = name := Plan.nameAt_eq hj
      have hstep := RunInv.letGroup hinv hn hp hI hj hty hgen
        (by rw [← hnj]; exact hfresh j (List.mem_singleton_self _)) fuel out
      have hfm : [j].filterMap (fun i => pl.nodes[i]?) = [Node.letN name ann init] := by
        simp [hj]
      rw [hfm]
      cases hR : runLets pl.gs fuel (E, out) [Node.letN name ann init] with
      | error r =>
        rw [hR] at hstep
        exact hstep
      | ok st =>
        rw [hR] at hstep
        have hnd'' : (done ++ [name] ++ gps.flatten.map pl.nameAt).Nodup := by
          simpa [hnj] using hnd'
        have := runLets_groups hinv hn hp fuel gps _ Γ' st.1 st.2 _ hltr hnd'' hrest hstep
        refine this.mono fun E' h => ?_
        simpa [hnj] using h
    | fnG ws hne _ _ hgen hmem =>
      have hws : ws.map (fun w => w.f.toDecl) = (g.map pl.declAt).reverse := hd.symm
      rw [runLets_fns pl.gs fuel (E, out) _ (fn_group_nodes hws)]
      have hstep := RunInv.fnGroup hinv hn hp hI hws hgen hmem hltg hfresh
      exact runLets_groups hinv hn hp fuel gps _ Γ' E out _ hltr hnd' hrest hstep

/-- `main`, run: its body is typed in the context after every group. -/
theorem RunInv.main (hn : body.NoAt = true) (hI : RunInv pl T Γ E done) {sg : Option (Ty × Eff)}
    (hm : MainOk T Γ sg body) (fuel : Nat) :
    (run E fuel (body.resolve pl.gs [])).1 ≠ .wrong := by
  obtain ⟨-, -, -, tb, eb, hb, -⟩ := hm
  have hbn := Expr.bindOk_of_noAt _ hn
  exact (run_typed hI.ok (hb.toR.resolve hI.renOk hbn) (Expr.bindOk_resolve _ _ hbn) fuel).1

/-- Before the first group: the prelude's `print_str` only, and the `fn`s of the plan. -/
theorem RunInv.init (hinv : Plan.Inv p pl) (hp : p.declaresPrint = false) (hwf : T.WF)
    (hff : T.FieldsFlow) : RunInv pl T Ctx.prelude { tab := T, fns := pl.fns } [] := by
  have hat : Ctx.at Ctx.prelude = [("@print_str", .fn 1 printScheme)] := by
    simp [Ctx.at, Ctx.prelude, printScheme]
  have hfn := Plan.fn?_print hinv hp (E := { tab := T, fns := pl.fns }) rfl
  have hlk : ∀ x b, (Ctx.at Ctx.prelude).lookup x = some b →
      x = "@print_str" ∧ b = .fn 1 printScheme := fun x b h => by
    rw [hat] at h
    by_cases hx : x = "@print_str"
    · subst hx
      simp only [List.lookup_cons_self, Option.some.injEq] at h
      exact ⟨rfl, h.symm⟩
    · have : (x == "@print_str") = false := by simpa using hx
      simp [List.lookup, this] at h
  refine ⟨⟨rfl, hwf, hff, ?_, ?_, ?_, ?_⟩, rfl, fun q hq => ?_, fun d hd => by simp at hd,
    fun x v hx => by simp [RtEnv.let?] at hx⟩
  · intro x b h
    obtain ⟨-, rfl⟩ := hlk x b h
    exact ⟨1, printScheme, Or.inr rfl, rfl, rfl⟩
  · intro q hq
    rw [hat] at hq
    simp only [List.mem_singleton] at hq
    subst hq
    simp [noAtName]
  · intro x n s h
    obtain ⟨rfl, hb⟩ := hlk x _ h
    cases hb
    refine Or.inr ⟨?_, rfl⟩
    simp [RtEnv.isPrint, hfn, RtEnv.let?]
  · intro x s h
    obtain ⟨-, hb⟩ := hlk x _ h
    cases hb
  · simp only [Ctx.prelude, List.mem_singleton] at hq
    exact Or.inl (by rw [hq])

end Judgment

/-! ### T1 -/

open Judgment in
/-- **T1** (docs/lean-model-v0.md §5). A run of a program `checkProgram {}` accepts never ends
`wrong`: it ends in a value, a stuck `match`, an arity mismatch, or out of fuel. The program has
surface terms (`Program.Surf`) and no `@` names (`Program.NoAt`), and declares no `print_str` of
its own (`Program.declaresPrint`). -/
theorem runProgram_safe {p : Program} {fuel : Nat} (hs : p.Surf)
    (hc : checkProgram {} p fuel = .ok ()) (hn : p.NoAt = true)
    (hp : p.declaresPrint = false) (fuel' : Nat) : (runProgram p fuel').1 ≠ .wrong := by
  obtain ⟨pl, htc, hpl, hinv, -, Γ, hgr, hmain⟩ := checkProgram_plan_sound hs hc
  have hI0 := RunInv.init hinv hp (checkTypes_wf htc) (checkTypes_fieldsFlow htc)
  have hgl := runLets_groups hinv hn hp fuel' pl.order Ctx.prelude Γ
    { tab := p.table, fns := pl.fns } [] [] hinv.order_lt
    (by simpa using Plan.nameAt_nodup hinv) hgr hI0
  have key : (runProgram p fuel').1 = (match runLets pl.gs fuel'
      ({ tab := p.table, fns := pl.fns }, []) (pl.order.flatten.filterMap fun i => pl.nodes[i]?)
      with
      | .error r => r
      | .ok (E, out) =>
        match pl.mains with
        | [] => (.value .unit, out)
        | (_, _, body) :: _ =>
          let r := run E fuel' (body.resolve pl.gs [])
          (r.1, out ++ r.2)).1 := by
    simp only [runProgram, hpl]
    rfl
  rw [key]
  cases hR : runLets pl.gs fuel' ({ tab := p.table, fns := pl.fns }, [])
      (pl.order.flatten.filterMap fun i => pl.nodes[i]?) with
  | error r =>
    rw [hR] at hgl
    exact hgl
  | ok st =>
    obtain ⟨E, out⟩ := st
    rw [hR] at hgl
    simp only []
    cases hm : pl.mains with
    | nil => simp
    | cons m ms =>
      obtain ⟨pos, sg, body⟩ := m
      have hmem : (pos, sg, body) ∈ pl.mains := by rw [hm]; exact List.mem_cons_self ..
      exact RunInv.main (Plan.main_noAt hinv hn hmem) hgl (hmain pos sg body hmem) fuel'

/-! ### Example -/

namespace T1Example

open SproutCore.Tests

/-- The checker's verdict `accepts` is `checkProgram {} p n = .ok ()`. -/
theorem accepts_ok {p : Program} {n : Nat} (h : accepts p n = true) :
    checkProgram {} p n = .ok () := by
  unfold accepts at h
  cases hc : checkProgram {} p n with
  | ok u => cases u; rfl
  | error e => simp [hc] at h

/-- `let v = 1`, `fn id(x: Int) -> Int = x`, `main = id(v)`. -/
def prog : Program := ⟨[.letD "v" none (.int 1),
  .fn "id" [("x", some .int)] (some (.int, .pure)) (.var "x"),
  .mainFn (some (.int, .io)) (.app (.var "id") [.var "v"])]⟩

/-- `prog` passes T1's premises, so its run is not `wrong` (it ends in `1`). The checker's verdict
and the two `Bool` premises are closed by the kernel: `decide` fails on `CErr` (no `DecidableEq`),
and `native_decide` is not an axiom the axiom check admits. -/
example : (runProgram prog 100).1 ≠ .wrong :=
  runProgram_safe (p := prog) (fuel := defaultFuel)
    (by simp [Program.Surf, prog, Decl.Surf, FnInfo.Surf, Expr.Surf, Expr.SurfList, Ty.surf])
    (accepts_ok (by decide +kernel)) (by decide +kernel) (by decide +kernel) 100

#guard (runProgram prog 100).1 == .value (.int 1)

end T1Example

end SproutCore
