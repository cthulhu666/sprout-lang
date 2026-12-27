import SproutCore.Judgment

/-!
# Inversion lemmas for the typing judgment

Small, general facts the proofs in `JudgmentExamples.lean` use: what a flow into or out of a base
type or a skolem must be, that a call's slot list has one slot per argument and is determined by
the callee's type, and what a typed one-declaration program says about its declaration. Also how
a context lookup sees a binder (`Ctx.lookup_cons_eq`, `Ctx.lookup_cons_ne`), that a scheme is
inhabited at the type it generalises (`Generalises.inst_self`), and that a pattern's bindings are
named by its variables (`PatOk.vars_eq`).
-/

namespace SproutCore.Judgment

variable {V : VTab} {T : Table}

theorem Flows.int_inv {s : Ty} (h : Flows V .int s) : s = .int := by
  cases h with
  | int => rfl
  | arr _ _ _ _ _ _ _ _ h1 => simp [Ty.uncons] at h1

theorem Flows.bool_inv {s : Ty} (h : Flows V .bool s) : s = .bool := by
  cases h with
  | bool => rfl
  | arr _ _ _ _ _ _ _ _ h1 => simp [Ty.uncons] at h1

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

theorem Flows.skolem_inv {n : Nat} {s : Ty} (h : Flows V (.skolem n) s) : s = .skolem n := by
  cases h with
  | skolem => rfl
  | arr _ _ _ _ _ _ _ _ h1 => simp [Ty.uncons] at h1

/-- Only a type variable flows into a type variable. -/
theorem Flows.to_skolem {n : Nat} {a : Ty} (h : Flows V a (.skolem n)) : a = .skolem n := by
  cases h with
  | skolem => rfl
  | arr _ _ _ _ _ _ _ _ _ h2 => simp [Ty.uncons] at h2

theorem Flows.to_int {a : Ty} (h : Flows V a .int) : a = .int := by
  cases h with
  | int => rfl
  | arr _ _ _ _ _ _ _ _ _ h2 => simp [Ty.uncons] at h2

theorem Flows.to_bool {a : Ty} (h : Flows V a .bool) : a = .bool := by
  cases h with
  | bool => rfl
  | arr _ _ _ _ _ _ _ _ _ h2 => simp [Ty.uncons] at h2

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

theorem Peel.length {t : Ty} {n : Nat} {ss : List Ty} {r : Ty} {e : Eff}
    (h : Peel t n ss r e) : ss.length = n := by
  induction h with
  | exact => rfl
  | rest ps r e n _ hn => simp; omega
  | over ps r e n s2 r2 e2 hps hlt _ ih => simp [ih]; omega

theorem Peel.det {t : Ty} {n : Nat} {ss : List Ty} {r : Ty} {e : Eff}
    (h : Peel t n ss r e) :
    ∀ {ss' r' e'}, Peel t n ss' r' e' → ss = ss' ∧ r = r' ∧ e = e' := by
  induction h with
  | exact ps r e =>
    intro ss' r' e' h'
    cases h' with
    | exact => simp
    | rest _ _ _ _ _ hn => omega
    | over _ _ _ _ _ _ _ _ hlt _ => omega
  | rest ps r e n _ hn =>
    intro ss' r' e' h'
    cases h' with
    | exact => omega
    | rest => simp
    | over _ _ _ _ _ _ _ _ hlt _ => omega
  | over ps r e n s2 r2 e2 hps hlt _ ih =>
    intro ss' r' e' h'
    cases h' with
    | exact => omega
    | rest _ _ _ _ _ hn => omega
    | over _ _ _ _ s2' r2' e2' _ _ h2' =>
      obtain ⟨h1, h2, h3⟩ := ih h2'
      subst h1 h2 h3
      simp

theorem GroupTy.ne_nil {Γ Γ' : Ctx} {g : List Decl} (h : GroupTy T Γ g Γ') : g ≠ [] := by
  cases h <;> simp_all

/-- No declarations, no groups. -/
theorem Groups.nil_inv {Γ Γ' : Ctx} (h : Groups T Γ [] Γ') : Γ' = Γ := by
  cases h
  · rfl
  · rename_i Γ₁ g rest hg hp hr
    have hl := hp.length_eq
    have hg0 := hg.ne_nil
    cases g with
    | nil => exact absurd rfl hg0
    | cons _ _ => simp at hl

/-- A group that types the only declaration is a group of it. -/
theorem Groups.single {Γ Γ' : Ctx} {d : Decl} (h : Groups T Γ [d] Γ') :
    ∃ Γ₁, GroupTy T Γ [d] Γ₁ := by
  cases h
  rename_i Γ₁ g rest hg hp hr
  have hl := hp.length_eq
  have hg0 := hg.ne_nil
  have hrest : rest = [] := by
    cases g with
    | nil => exact absurd rfl hg0
    | cons _ gs =>
      cases rest with
      | nil => rfl
      | cons _ _ => simp at hl
  subst hrest
  have hgd : g = [d] := by simpa using List.perm_singleton.mp hp.symm
  subst hgd
  exact ⟨Γ₁, hg⟩

/-! ### Inversion, one lemma per construct -/

theorem HasType.var_inv {Γ : Ctx} {x : String} {t : Ty} {ε : Eff} (h : HasType T Γ (.var x) t ε) :
    ∃ b, Γ.lookup x = some b ∧ b.Inst t ∧ ε = .pure := by
  cases h with
  | var _ _ b _ hl hi => exact ⟨b, hl, hi, rfl⟩

theorem HasType.app_inv {Γ : Ctx} {f : Expr} {args : List Expr} {t : Ty} {ε : Eff}
    (h : HasType T Γ (.app f args) t ε) :
    ∃ (tf : Ty) (ef : Eff) (ts ss : List Ty) (ce εa : Eff),
      HasType T Γ f tf ef ∧ ArityOk T Γ f args.length ∧ Peel tf args.length ss t ce ∧
      HasExprs T Γ args ts εa ∧ FlowsAll T.variance ts ss ∧ ε = ef.join (ce.join εa) := by
  cases h with
  | app _ _ _ tf ef ts ss _ ce εa h1 h2 h3 h4 h5 =>
    exact ⟨tf, ef, ts, ss, ce, εa, h1, h2, h3, h4, h5, rfl⟩

theorem HasType.ite_inv {Γ : Ctx} {c a b : Expr} {r : Ty} {ε : Eff}
    (h : HasType T Γ (.ite c a b) r ε) :
    ∃ (ec ea eb : Eff) (ta tb : Ty),
      HasType T Γ c .bool ec ∧ HasType T Γ a ta ea ∧ HasType T Γ b tb eb ∧ r.Solved ∧
      Join T.variance ta tb r ∧
      ε = ec.join (ea.join eb) := by
  cases h with
  | ite _ _ _ _ ec ea eb ta tb _ h1 h2 h3 h4 h5 =>
    exact ⟨ec, ea, eb, ta, tb, h1, h2, h3, h4, h5, rfl⟩

theorem HasType.letIn_inv {Γ : Ctx} {x : String} {rhs body : Expr} {t : Ty} {ε : Eff}
    (h : HasType T Γ (.letIn x rhs body) t ε) :
    ∃ tr, HasType T Γ rhs tr .pure ∧ HasType T ((x, .local tr) :: Γ) body t ε := by
  cases h with
  | letIn _ _ _ _ tr _ _ h1 h2 => exact ⟨tr, h1, h2⟩

theorem HasType.doB_inv {Γ : Ctx} {steps : List Step} {final : Expr} {t : Ty} {ε : Eff}
    (h : HasType T Γ (.doB steps final) t ε) :
    ∃ (Γ' : Ctx) (ε₁ ε₂ : Eff),
      HasSteps T Γ steps Γ' ε₁ ∧ HasType T Γ' final t ε₂ ∧ ε = ε₁.join ε₂ := by
  cases h with
  | doB _ Γ' _ _ _ ε₁ ε₂ h1 h2 => exact ⟨Γ', ε₁, ε₂, h1, h2, rfl⟩

theorem HasType.tup_inv {Γ : Ctx} {es : List Expr} {t : Ty} {ε : Eff}
    (h : HasType T Γ (.tup es) t ε) : ∃ ts, t = .tup ts ∧ HasExprs T Γ es ts ε := by
  cases h with
  | tup _ _ ts _ h1 => exact ⟨ts, rfl, h1⟩

/-- A program that declares no type has the empty table. -/
theorem Program.table_of_noTypes {p : Program} (h : p.typeDecls = []) : p.table = {} := by
  simp [Program.table, h]

theorem HasType.ctor_inv {Γ : Ctx} {c : String} {t : Ty} {ε : Eff} (h : HasType T Γ (.ctor c) t ε) :
    ∃ (ci : CtorInfo) (ts : List Ty), T.ctor? c = some ci ∧ ts.length = ci.nparams ∧
      (∀ u ∈ ts, u.Solved) ∧ t = ci.scheme.inst ts ∧ ε = .pure := by
  cases h with
  | ctor _ _ ci ts h1 h2 h3 => exact ⟨ci, ts, h1, h2, h3, rfl, rfl⟩

theorem HasType.matchE_inv {Γ : Ctx} {scrut : Expr} {arms : List (Pat × Expr)} {r : Ty} {ε : Eff}
    (h : HasType T Γ (.matchE scrut arms) r ε) :
    ∃ (ts : Ty) (es ea : Eff), HasType T Γ scrut ts es ∧ arms ≠ [] ∧
      covers T ts (arms.map (·.1)) = true ∧ unreachableAt T ts [] (arms.map (·.1)) 0 = none ∧
      r.Solved ∧ ArmsTy T Γ ts arms none .pure r ea ∧ ε = es.join ea := by
  cases h with
  | matchE _ _ _ ts es _ ea h1 h2 h3 h4 h5 h6 => exact ⟨ts, es, ea, h1, h2, h3, h4, h5, h6, rfl⟩

/-- What a typed program whose only `fn` or `let` is one `fn` says about it, at its table `T`: a
witness whose skolems for the written variables are distinct, and whose body checks in the context
holding itself and the prelude. -/
theorem single_fn_inv_in {p : Program} {T : Table} {name : String}
    {ps : List (String × Option Ty)} {sg : Option (Ty × Eff)} {b : Expr} (hT : p.table = T)
    (hn : p.nodes = [.fn name ps sg b]) (h : p.Typed) :
    ∃ (σ : String → Ty) (τ : Ty) (sc : Scheme),
      (∀ v ∈ (FnD.mk name ps sg b).vars, ∃ k, σ v = .skolem k) ∧
      ((FnD.mk name ps sg b).vars.map σ).Nodup ∧
      MemberOk T ([FnWit.entryIn ⟨⟨name, ps, sg, b⟩, σ, τ, sc⟩] ++ Ctx.prelude)
        ⟨⟨name, ps, sg, b⟩, σ, τ, sc⟩ := by
  obtain ⟨_, Γ, hg, _⟩ := h
  rw [hT, hn] at hg
  obtain ⟨Γ₁, hgt⟩ := Groups.single (d := .fn name ps sg b) hg
  generalize hd : [Decl.fn name ps sg b] = g at hgt
  cases hgt with
  | letG => simp at hd
  | fnG ws hne hsk hnd hgen hmem =>
    cases ws with
    | nil => exact absurd rfl hne
    | cons w ws' =>
      simp only [List.map_cons, List.cons.injEq] at hd
      obtain ⟨hw, hws'⟩ := hd
      have hws0 : ws' = [] := List.map_eq_nil_iff.mp hws'.symm
      subst hws0
      obtain ⟨⟨n', p', s', b'⟩, σ, τ, sc⟩ := w
      simp only [FnD.toDecl, Decl.fn.injEq] at hw
      obtain ⟨rfl, rfl, rfl, rfl⟩ := hw
      refine ⟨σ, τ, sc, ?_, ?_, ?_⟩
      · exact fun v hv => hsk _ (List.mem_singleton.mpr rfl) v hv
      · simpa using hnd
      · exact hmem _ (List.mem_singleton.mpr rfl)

/-- What a typed program of one `fn` says about it, when the program declares no type, so its table
is empty. -/
theorem single_fn_inv {name : String} {ps : List (String × Option Ty)} {sg : Option (Ty × Eff)}
    {b : Expr} (h : Program.Typed ⟨[.fn name ps sg b]⟩) :
    ∃ (σ : String → Ty) (τ : Ty) (sc : Scheme),
      (∀ v ∈ (FnD.mk name ps sg b).vars, ∃ k, σ v = .skolem k) ∧
      ((FnD.mk name ps sg b).vars.map σ).Nodup ∧
      MemberOk ({} : Table) ([FnWit.entryIn ⟨⟨name, ps, sg, b⟩, σ, τ, sc⟩] ++ Ctx.prelude)
        ⟨⟨name, ps, sg, b⟩, σ, τ, sc⟩ :=
  single_fn_inv_in (Program.table_of_noTypes (p := ⟨[.fn name ps sg b]⟩) rfl) rfl h

/-- What a typed program of one top-level `let` says about it. -/
theorem single_let_inv {name : String} {ann : Option Ty} {init : Expr}
    (h : Program.Typed ⟨[.letD name ann init]⟩) :
    ∃ (t : Ty) (s : Scheme),
      HasType ({} : Table) Ctx.prelude init t .pure ∧
        LetAnn ({} : Table) ann t ∧ Generalises t s := by
  obtain ⟨_, Γ, hg, _⟩ := h
  rw [Program.table_of_noTypes (p := ⟨[.letD name ann init]⟩) rfl] at hg
  obtain ⟨Γ₁, hgt⟩ := Groups.single (d := .letD name ann init) hg
  generalize hd : [Decl.letD name ann init] = g at hgt
  cases hgt with
  | letG name' ann' init' t s h1 h2 h3 =>
    simp only [List.cons.injEq, Decl.letD.injEq, and_true] at hd
    obtain ⟨rfl, rfl, rfl⟩ := hd
    exact ⟨t, s, h1, h2, h3⟩
  | fnG ws hne hsk hnd hgen hmem =>
    cases ws with
    | nil => exact absurd rfl hne
    | cons w ws' =>
      simp only [List.map_cons, List.cons.injEq] at hd
      obtain ⟨hw, _⟩ := hd
      simp [FnD.toDecl] at hw

/-! ### Building derivations -/

/-- A program of singleton groups, in the order written. -/
theorem Groups.cons1 {Γ Γ₁ Γ₂ : Ctx} {d : Decl} {rest : List Decl}
    (hg : GroupTy T Γ [d] Γ₁) (hr : Groups T Γ₁ rest Γ₂) : Groups T Γ (d :: rest) Γ₂ :=
  Groups.step Γ Γ₁ Γ₂ (d :: rest) [d] rest (List.Perm.refl _) hg hr

/-- A group of one `fn`. -/
theorem GroupTy.fn1 {Γ : Ctx} (w : FnWit)
    (hsk : ∀ v ∈ w.f.vars, ∃ n, w.σ v = .skolem n) (hnd : (w.f.vars.map w.σ).Nodup)
    (hgen : Generalises w.τ w.s) (hmem : MemberOk T ([w.entryIn] ++ Γ) w) :
    GroupTy T Γ [w.f.toDecl] ([w.entryOut] ++ Γ) := by
  refine GroupTy.fnG Γ [w] (by simp) ?_ ?_ ?_ ?_
  · intro w' hw' v hv
    simp at hw'
    subst hw'
    exact hsk v hv
  · simpa using hnd
  · intro w' hw'
    simp at hw'
    subst hw'
    exact hgen
  · intro w' hw'
    simp at hw'
    subst hw'
    simpa using hmem

/-- A group of one `fn` with no written type variable. -/
theorem GroupTy.fn1_novars {Γ : Ctx} (w : FnWit) (hv : w.f.vars = [])
    (hgen : Generalises w.τ w.s) (hmem : MemberOk T ([w.entryIn] ++ Γ) w) :
    GroupTy T Γ [w.f.toDecl] ([w.entryOut] ++ Γ) :=
  GroupTy.fn1 w (by simp [hv]) (by simp [hv]) hgen hmem

/-- A program that declares no type reads every constructor's fields. -/
theorem Program.fieldsOk_of_noTypes {p : Program} (h : p.typeDecls = []) : p.FieldsOk := by
  intro n ps cs hmem
  rw [h] at hmem
  exact absurd hmem (by simp)

/-- A program of one `fn` and no `main`, whose table is `T`: the witness's member check is all that
is left. -/
theorem Program.typed_single_fn_in {p : Program} {T : Table} (hT : p.table = T) (hf : p.FieldsOk)
    (w : FnWit) (hn : p.nodes = [w.f.toDecl]) (hm : ∀ sg body, Decl.mainFn sg body ∉ p.decls)
    (hsk : ∀ v ∈ w.f.vars, ∃ n, w.σ v = .skolem n) (hnd : (w.f.vars.map w.σ).Nodup)
    (hgen : Generalises w.τ w.s) (hmem : MemberOk T ([w.entryIn] ++ Ctx.prelude) w) :
    p.Typed := by
  refine ⟨hf, [w.entryOut] ++ Ctx.prelude, ?_, fun sg body h => absurd h (hm sg body)⟩
  rw [hT, hn]
  exact Groups.cons1 (GroupTy.fn1 (Γ := Ctx.prelude) w hsk hnd hgen hmem) (Groups.nil _)

/-- A program of one `fn` with no written type variable, no type declaration and no `main`: the
witness's member check is all that is left. -/
theorem Program.typed_single_fn {p : Program} (w : FnWit) (hn : p.nodes = [w.f.toDecl])
    (hm : ∀ sg body, Decl.mainFn sg body ∉ p.decls) (hv : w.f.vars = [])
    (ht : p.typeDecls = []) (hgen : Generalises w.τ w.s)
    (hmem : MemberOk ({} : Table) ([w.entryIn] ++ Ctx.prelude) w) : p.Typed :=
  Program.typed_single_fn_in (Program.table_of_noTypes ht) (Program.fieldsOk_of_noTypes ht) w hn hm
    (by simp [hv]) (by simp [hv]) hgen hmem

theorem Program.fieldsOk_of_check {p : Program} (h : p.fieldsOkB = true) : p.FieldsOk := by
  intro n ps cs hmem c fs hc
  simp only [Program.fieldsOkB, List.all_eq_true] at h
  have h1 := h _ hmem
  simp only at h1
  exact h1 _ hc

/-- No type declaration, no `main`, and every declaration in the groups: the program is typed. -/
theorem Program.typed_nomain {p : Program} {Γ : Ctx}
    (hg : Groups ({} : Table) Ctx.prelude p.nodes Γ)
    (ht : p.typeDecls = []) (hm : ∀ sg body, Decl.mainFn sg body ∉ p.decls) : p.Typed := by
  refine ⟨Program.fieldsOk_of_noTypes ht, Γ, ?_, fun sg body h => absurd h (hm sg body)⟩
  rw [Program.table_of_noTypes ht]
  exact hg

/-- A call of a declared constructor with its field count of arguments. -/
theorem ArityOk.ctor {Γ : Ctx} {c : String} {ci : CtorInfo} {n : Nat}
    (h : T.ctor? c = some ci) (hn : ci.fields.length = n) : ArityOk T Γ (.ctor c) n := by
  refine ⟨?_, ?_⟩
  · intro x k s hx _
    cases hx
  · intro c' ci' hc hc'
    injection hc with hc
    subst hc
    rw [h] at hc'
    injection hc' with hc'
    subst hc'
    exact hn

/-- A type without arguments flows into itself, at any variances. -/
theorem Flows.adt_nil (n : String) : Flows V (.adt n []) (.adt n []) :=
  Flows.adt n [] [] rfl (by simp [argPairs, argVars])

/-- A one-argument type whose parameter is covariant: the argument flows as is. -/
theorem Flows.adt_one_co {n : String} {a b : Ty} (hv : V n 0 = .co) (h : Flows V a b) :
    Flows V (.adt n [a]) (.adt n [b]) := by
  refine Flows.adt n [a] [b] rfl ?_
  intro p hp
  simp only [argPairs, argVars, hv, Variance.pairs, List.flatMap_cons, List.flatMap_nil,
    List.append_nil, List.mem_singleton] at hp
  subst hp
  exact h

/-- A binder finds itself. -/
theorem Ctx.lookup_cons_eq (Γ : Ctx) (x : String) (b : Binding) :
    ((x, b) :: Γ).lookup x = some b := by
  simp [List.lookup]

/-- A binder hides no other name. -/
theorem Ctx.lookup_cons_ne (Γ : Ctx) {x y : String} (b : Binding) (h : y ≠ x) :
    ((x, b) :: Γ).lookup y = Γ.lookup y := by
  have : (y == x) = false := by simpa using h
  simp [List.lookup, this]

/-- A scheme can be instantiated at the type it generalises (`Generalises t s → s.Inst t`). -/
theorem Generalises.inst_self {t : Ty} {s : Scheme} (h : Generalises t s) : s.Inst t := by
  obtain ⟨_, _, ids, hl, _, hi⟩ := h
  exact ⟨ids.map Ty.skolem, by simpa using hl, fun u hu => by
    obtain ⟨k, _, rfl⟩ := List.mem_map.mp hu
    rfl, hi.symm⟩

mutual
/-- The names a pattern's bindings carry are the pattern's variables, in order. -/
theorem PatOk.vars_eq {p : Pat} {t : Ty} {bs : List (String × Ty)}
    (h : PatOk T p t bs) : bs.map (·.1) = p.vars :=
  match h with
  | .wild _ => rfl
  | .var _ _ => rfl
  | .int _ _ _ => rfl
  | .bool _ _ _ => rfl
  | .str _ _ _ => rfl
  | .unit _ _ => rfl
  | .tup ps _ _ _ _ _ hps => hps.vars_eq
  | .ctor _ ps _ _ _ _ _ _ _ _ _ hps => hps.vars_eq

/-- As `PatOk.vars_eq`, for a list of patterns. -/
theorem PatsOk.vars_eq {ps : List Pat} {ts : List Ty} {bs : List (String × Ty)}
    (h : PatsOk T ps ts bs) : bs.map (·.1) = Pat.varsList ps :=
  match h with
  | .nil => rfl
  | .cons p ps _ ts b bs hp hps => by
    simp [Pat.varsList, hp.vars_eq, hps.vars_eq]
end

end SproutCore.Judgment

/-! ### The table's variances are the judgment's

`Program.table` reads each type's variances from `Program.variance`, so the two agree by
construction: for a type the table does not hold, or a parameter past its count, `Program.variance`
also reads `.inv` (`Program.variance_out`, from the shape of its marks table). -/

namespace SproutCore

open Judgment

/-- `lookup` over a list built from `l` by a key and a value function. -/
theorem lookup_map_pair {α β : Type} (k : α → String) (f : α → β) (n : String) :
    ∀ l : List α, (l.map fun a => (k a, f a)).lookup n = (l.find? fun a => k a == n).map f
  | [] => rfl
  | a :: l => by
    simp only [List.map_cons, List.lookup_cons, List.find?_cons]
    have hc : (n == k a) = (k a == n) := by
      cases h : (n == k a)
      · cases h' : (k a == n)
        · rfl
        · simp [beq_iff_eq] at h h'; exact absurd h'.symm h
      · simp [beq_iff_eq] at h
        simp [h]
    rw [hc]
    cases h : (k a == n)
    · simp [lookup_map_pair k f n l]
    · simp

/-- The lookup in a list that pairs each name of `gs` with a value computed from it. -/
theorem lookup_map_self {α : Type} (f : String → α) (gs : List String) (x : String) :
    (gs.map fun g => (g, f g)).lookup x = if x ∈ gs then some (f x) else none := by
  rw [lookup_map_pair (fun g => g) f x gs]
  by_cases hx : x ∈ gs
  · obtain ⟨a, ha⟩ := Option.isSome_iff_exists.mp
      (List.find?_isSome.mpr ⟨x, hx, by simp⟩ : (gs.find? fun g => g == x).isSome)
    have : a = x := by simpa using List.find?_some ha
    subst this
    simp [ha, hx]
  · have : (gs.find? fun g => g == x) = none :=
      List.find?_eq_none.mpr fun g hg h => hx (by simpa using (beq_iff_eq.mp h) ▸ hg)
    simp [this, hx]

/-- The marks tables of `p` hold one list per declared type, as long as the type's parameters. -/
def Program.MarkShape (p : Program) (M : List (String × List Judgment.Marks)) : Prop :=
  ∀ n, (M.lookup n).map List.length = (p.typeDecls.find? (·.1 == n)).map (·.2.1.length)

theorem Program.markShape_map (p : Program)
    (g : String × List String × List (String × List Ty) → List Judgment.Marks)
    (hg : ∀ d, (g d).length = d.2.1.length) :
    p.MarkShape (p.typeDecls.map fun d => (d.1, g d)) := by
  intro n
  have := lookup_map_pair (fun d : String × List String × List (String × List Ty) => d.1)
    g n p.typeDecls
  rw [this, Option.map_map]
  congr 1
  funext d
  exact hg _

theorem Program.markShape_marksFrom (p : Program) (M0 : List (String × List Judgment.Marks))
    (h0 : p.MarkShape M0) : ∀ k, p.MarkShape (p.marksFrom M0 k)
  | 0 => h0
  | k + 1 => by
    unfold Program.marksFrom
    dsimp only
    refine Program.markShape_map p _ ?_
    intro d
    simp

theorem lookup_relabel {β γ : Type} (g : β → γ) (n : String) :
    ∀ M : List (String × List β),
      (M.map fun (n, ms) => (n, ms.map g)).lookup n = (M.lookup n).map (List.map g)
  | [] => rfl
  | (m, ms) :: M => by
    simp only [List.map_cons, List.lookup_cons]
    cases h : (n == m)
    · simp [lookup_relabel g n M]
    · simp

theorem Program.markShape_relabel (p : Program) {M : List (String × List Judgment.Marks)}
    (h : p.MarkShape M) (g : Judgment.Marks → Judgment.Marks) :
    p.MarkShape (M.map fun (n, ms) => (n, ms.map g)) := by
  intro n
  rw [lookup_relabel, Option.map_map, ← h n]
  congr 1
  funext l
  simp

theorem Program.variance_out (p : Program) (n : String) (i : Nat)
    (h : ∀ d, p.typeDecls.find? (·.1 == n) = some d → d.2.1.length ≤ i) :
    p.variance n i = .inv := by
  have hsh : ∀ M : List (String × List Judgment.Marks), p.MarkShape M →
      (match (M.lookup n).bind (·[i]?) with | some m => m.variance | none => Variance.inv) =
        .inv := by
    intro M hM
    have hn := hM n
    cases hl : M.lookup n with
    | none => simp
    | some l =>
      rw [hl] at hn
      cases hf : p.typeDecls.find? (·.1 == n) with
      | none => rw [hf] at hn; simp at hn
      | some d =>
        rw [hf] at hn
        have hlen : l.length = d.2.1.length := by simpa using hn
        have := h d hf
        have : l[i]? = none := by simp; omega
        simp [this]
  unfold Program.variance
  dsimp only
  exact hsh _ (Program.markShape_marksFrom p _
    (Program.markShape_relabel p (Program.markShape_marksFrom p _
      (Program.markShape_map p (fun d => d.2.1.map fun _ => (false, false))
        (by intro d; simp)) _) _) _)

theorem Program.table_type? (p : Program) (n : String) :
    p.table.type? n = (p.typeDecls.find? (·.1 == n)).map fun d =>
      { name := d.1, nparams := d.2.1.length, ctors := d.2.2.map (·.1),
        vars := (List.range d.2.1.length).map (p.variance d.1) } := by
  unfold Table.type? Program.table
  rw [List.find?_map]
  rfl

theorem Program.table_variance (p : Program) : p.table.variance = p.variance := by
  funext n i
  unfold Table.variance
  rw [Program.table_type?]
  cases hf : p.typeDecls.find? (·.1 == n) with
  | none =>
    simp only [Option.map_none, Option.bind_none, Option.getD_none]
    exact (Program.variance_out p n i (by simp [hf])).symm
  | some d =>
    have hd : d.1 = n := by
      have := List.find?_some hf
      simpa using this
    by_cases hi : i < d.2.1.length
    · simp [hi, hd]
    · have hout := Program.variance_out p n i (by
        intro d' hd'
        rw [hf] at hd'
        cases hd'
        omega)
      rw [hout]
      simp [hi]

end SproutCore
