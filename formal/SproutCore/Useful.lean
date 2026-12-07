import SproutCore.Value

/-!
# The full usefulness check and T4 (docs/lean-model-v0.md §5 T4, §9 2b)

`covers` (spec §5.5) reads a match one column at a time. `useful` is Maranget's `U_rec`
(*Warnings for pattern matching*, JFP 2007, §3.1) on the whole matrix, without or-patterns,
written over typed columns: whether a vector of patterns `q` matches some value vector that no
row of `P` matches. `full` asks that of `_`, so it holds when every value matches a branch.
`gap` is what the per-column rule accepts and `full` does not.

`useful_false_sound` and `full_sound` are the soundness half: a check that finds nothing useful
leaves no value unmatched. The converse needs every type inhabited, which Sprout does not give
(`type T = | C(T)` has no value), so it is not claimed.
-/

namespace SproutCore

/-- What a pattern fixes about the value at its position: a literal, `()`, a tuple of `k`
elements, or a constructor with `k` fields. A catch-all has none. -/
inductive Head where
  | int (n : Nat)
  | bool (b : Bool)
  | str (s : String)
  | unit
  | tup (k : Nat)
  | ctor (c : String) (k : Nat)
  deriving DecidableEq, Repr

def Head.arity : Head → Nat
  | .tup k | .ctor _ k => k
  | _ => 0

def Pat.head? : Pat → Option Head
  | .int n => some (.int n)
  | .bool b => some (.bool b)
  | .str s => some (.str s)
  | .unit => some .unit
  | .tup ps => some (.tup ps.length)
  | .ctor c ps => some (.ctor c ps.length)
  | _ => none

/-- The sub-patterns under the head. -/
def Pat.args : Pat → List Pat
  | .tup ps | .ctor _ ps => ps
  | _ => []

/-- The value with head `h` and sub-values `vs`. -/
def Head.mk : Head → List Val → Val
  | .int n, _ => .int n
  | .bool b, _ => .bool b
  | .str s, _ => .str s
  | .unit, _ => .unit
  | .tup _, vs => .tup vs
  | .ctor c _, vs => .ctor c vs

/-- The sub-patterns `p` leaves under head `h`: its own, when its head is `h`; `_` for each of
the `h.arity` fields, when it is a catch-all; none when it names another head. -/
def Pat.spec (h : Head) (p : Pat) : Option (List Pat) :=
  match p.head? with
  | none => some (List.replicate h.arity .wild)
  | some h' => if h' = h then some p.args else none

/-- The row `p :: rest` specialised by `h`: Maranget's `S(h, P)` row. -/
def specRow (h : Head) : List Pat → Option (List Pat)
  | [] => none
  | p :: rest => (p.spec h).map (· ++ rest)

def specRows (h : Head) (P : List (List Pat)) : List (List Pat) := P.filterMap (specRow h)

/-- The row `p :: rest` for the default matrix `D(P)`: kept, without its first column, when `p` is
a catch-all. -/
def defRow : List Pat → Option (List Pat)
  | p :: rest => if p.isCatchAll then some rest else none
  | [] => none

def defRows (P : List (List Pat)) : List (List Pat) := P.filterMap defRow

/-- The heads of the first column. -/
def heads (P : List (List Pat)) : List Head :=
  (P.filterMap fun r => r.head?.bind Pat.head?).eraseDups

/-- The column types a value with head `h` leaves, when `h` fits `t`: the field types of a
constructor at the arguments of `t` (the lookups `covers` and `ValTy` make), the elements of a
tuple type, none for a literal. `none` when `h` does not fit `t`. -/
def specTys (tab : Table) (t : Ty) (h : Head) : Option (List Ty) :=
  match h, t with
  | .bool _, .bool => some []
  | .unit, .unit => some []
  | .int _, .int => some []
  | .str _, .str => some []
  | .tup k, .tup ts => if ts.length = k then some ts else none
  | .ctor c k, .adt n args =>
    match tab.type? n, tab.ctor? c with
    | some ti, some ci =>
      if c ∈ ti.ctors ∧ ci.fields.length = k then some (ci.fields.map (instTy args.toArray))
      else none
    | _, _ => none
  | _, _ => none

/-- The heads `hs` name every value of `t`: both `Bool` literals, `()`, a tuple, every
constructor of a declared type. `Int`, `String`, a type variable and an arrow are never complete:
no finite set of heads names every value. -/
def complete (tab : Table) (t : Ty) (hs : List Head) : Bool :=
  match t with
  | .bool => hs.contains (.bool true) && hs.contains (.bool false)
  | .unit => hs.contains .unit
  | .tup ts => hs.contains (.tup ts.length)
  | .adt n _ =>
    match tab.type? n with
    | none => false
    | some ti => ti.ctors.all fun c =>
      match tab.ctor? c with
      | none => false
      | some ci => hs.contains (.ctor c ci.fields.length)
  | _ => false

mutual
/-- The measure of the recursion: constructor-like patterns, each with its arguments. A catch-all
has none, so specialising by a head of the column drops one. -/
def Pat.cnt : Pat → Nat
  | .wild | .var _ => 0
  | .tup ps | .ctor _ ps => 1 + Pat.cntList ps
  | _ => 1

def Pat.cntList : List Pat → Nat
  | [] => 0
  | p :: ps => p.cnt + Pat.cntList ps
end

def rowsCnt : List (List Pat) → Nat
  | [] => 0
  | r :: P => Pat.cntList r + rowsCnt P

theorem Pat.cntList_append : ∀ (a b : List Pat), Pat.cntList (a ++ b) = Pat.cntList a + Pat.cntList b
  | [], b => by simp [Pat.cntList]
  | p :: a, b => by
    have := Pat.cntList_append a b
    simp only [List.cons_append, Pat.cntList]; omega

theorem Pat.cntList_replicate_wild (k : Nat) : Pat.cntList (List.replicate k .wild) = 0 := by
  induction k with
  | zero => simp [Pat.cntList]
  | succ k ih => simp [List.replicate_succ, Pat.cntList, Pat.cnt, ih]

theorem Pat.cnt_of_head {p : Pat} {h : Head} (hp : p.head? = some h) :
    p.cnt = 1 + Pat.cntList p.args := by
  cases p <;> simp_all [Pat.head?, Pat.cnt, Pat.args, Pat.cntList]

theorem Pat.cnt_of_head_none {p : Pat} (hp : p.head? = none) : p.cnt = 0 := by
  cases p <;> simp_all [Pat.head?, Pat.cnt]

theorem specRow_of_head {p : Pat} {h : Head} (rest : List Pat) (hp : p.head? = some h) :
    specRow h (p :: rest) = some (p.args ++ rest) := by
  simp [specRow, Pat.spec, hp]

/-- Specialising a row never adds constructors; it removes one when its first pattern has head
`h`. -/
theorem specRow_cnt {h : Head} {r r' : List Pat} (hr : specRow h r = some r') :
    Pat.cntList r' ≤ Pat.cntList r := by
  cases r with
  | nil => simp [specRow] at hr
  | cons p rest =>
    simp only [specRow, Option.map_eq_some_iff] at hr
    obtain ⟨a, ha, rfl⟩ := hr
    simp only [Pat.spec] at ha
    simp only [Pat.cntList_append, Pat.cntList]
    cases hp : p.head? with
    | none =>
      rw [hp] at ha
      simp only [Option.some.injEq] at ha
      subst ha
      rw [Pat.cntList_replicate_wild, Pat.cnt_of_head_none hp]
      omega
    | some h' =>
      rw [hp] at ha
      by_cases hh : h' = h
      · simp only [hh, ite_true, Option.some.injEq] at ha
        subst ha
        rw [Pat.cnt_of_head hp]
        omega
      · simp [hh] at ha

theorem specRows_cnt (h : Head) :
    ∀ P : List (List Pat), rowsCnt (specRows h P) ≤ rowsCnt P ∧
      ((∃ p rest, (p :: rest) ∈ P ∧ p.head? = some h) → rowsCnt (specRows h P) < rowsCnt P)
  | [] => by simp [specRows, rowsCnt]
  | r :: P => by
    have ih := specRows_cnt h P
    simp only [specRows, List.filterMap_cons] at ih ⊢
    cases r with
    | nil =>
      simp only [specRow, rowsCnt, Pat.cntList]
      refine ⟨by omega, ?_⟩
      rintro ⟨p, rest, hmem, hp⟩
      rcases List.mem_cons.mp hmem with h0 | hmem
      · simp at h0
      · have := ih.2 ⟨p, rest, hmem, hp⟩
        omega
    | cons p rest =>
      cases hr : specRow h (p :: rest) with
      | none =>
        simp only [rowsCnt]
        refine ⟨by omega, ?_⟩
        rintro ⟨p', rest', hmem, hp'⟩
        rcases List.mem_cons.mp hmem with h0 | hmem
        · simp only [List.cons.injEq] at h0
          obtain ⟨rfl, rfl⟩ := h0
          rw [specRow_of_head _ hp'] at hr
          simp at hr
        · have := ih.2 ⟨p', rest', hmem, hp'⟩
          omega
      | some r' =>
        have h1 := specRow_cnt hr
        simp only [rowsCnt]
        refine ⟨by omega, ?_⟩
        rintro ⟨p', rest', hmem, hp'⟩
        rcases List.mem_cons.mp hmem with h0 | hmem
        · simp only [List.cons.injEq] at h0
          obtain ⟨rfl, rfl⟩ := h0
          rw [specRow_of_head _ hp', Option.some.injEq] at hr
          subst hr
          simp only [Pat.cntList_append, Pat.cntList, Pat.cnt_of_head hp'] at h1 ⊢
          omega
        · have := ih.2 ⟨p', rest', hmem, hp'⟩
          omega

theorem defRows_cnt : ∀ P : List (List Pat), rowsCnt (defRows P) ≤ rowsCnt P
  | [] => by simp [defRows, rowsCnt]
  | r :: P => by
    have ih := defRows_cnt P
    simp only [defRows, List.filterMap_cons] at ih ⊢
    cases r with
    | nil => simp [defRow, rowsCnt, Pat.cntList]; omega
    | cons p rest =>
      by_cases hc : p.isCatchAll = true
      · have : p.cnt = 0 := by cases p <;> simp_all [Pat.isCatchAll, Pat.cnt]
        simp [defRow, hc, rowsCnt, Pat.cntList, this]; omega
      · simp [defRow, hc, rowsCnt, Pat.cntList]; omega

theorem mem_heads {P : List (List Pat)} {h : Head} :
    h ∈ heads P ↔ ∃ p rest, (p :: rest) ∈ P ∧ p.head? = some h := by
  simp only [heads, List.mem_eraseDups, List.mem_filterMap]
  constructor
  · rintro ⟨r, hr, hh⟩
    cases r with
    | nil => simp at hh
    | cons p rest => exact ⟨p, rest, hr, by simpa using hh⟩
  · rintro ⟨p, rest, hr, hp⟩
    exact ⟨p :: rest, hr, by simpa using hp⟩

theorem Pat.sizes_args_lt {p : Pat} {h : Head} (hp : p.head? = some h) (qs : List Pat) :
    Pat.sizes (p.args ++ qs) < Pat.sizes (p :: qs) := by
  have : ∀ a b : List Pat, Pat.sizes (a ++ b) = Pat.sizes a + Pat.sizes b := by
    intro a
    induction a with
    | nil => intro b; simp [Pat.sizes]
    | cons x a ih => intro b; simp [Pat.sizes, ih]; omega
  rw [this]
  cases p <;> simp_all [Pat.head?, Pat.args, Pat.sizes, Pat.size]

theorem Pat.sizes_replicate_wild (k : Nat) : Pat.sizes (List.replicate k .wild) = k := by
  induction k with
  | zero => simp [Pat.sizes]
  | succ k ih => simp [List.replicate_succ, Pat.sizes, Pat.size, ih]; omega

theorem lex_of_le_lt {a b c d : Nat} (h1 : a ≤ c) (h2 : b < d) :
    Prod.Lex (fun a₁ a₂ : Nat => a₁ < a₂) (fun a₁ a₂ : Nat => a₁ < a₂) (a, b) (c, d) := by
  rcases Nat.lt_or_eq_of_le h1 with h | h
  · exact Prod.Lex.left _ _ h
  · subst h; exact Prod.Lex.right _ h2

theorem lex_of_lt {a b c d : Nat} (h1 : a < c) :
    Prod.Lex (fun a₁ a₂ : Nat => a₁ < a₂) (fun a₁ a₂ : Nat => a₁ < a₂) (a, b) (c, d) :=
  Prod.Lex.left _ _ h1

/-- Maranget's `U_rec`: is `q` useful against the rows `P`, all of the column types `ts`? A
head of `q` that names a constructor, a tuple, `()` or a literal specialises the matrix by it. A
`_` is tried against every head of the first column when those heads are complete for the type,
else against the default matrix. A head of `q` that `specTys` refuses, or a `q` of another
width than `ts`, matches no value of the column types, so it is useless (`false`).

It terminates on the lexicographic pair (constructor-like patterns in `P`, size of `q`).
Specialising by a head of `q` never adds constructors to `P` and shrinks `q`. Specialising by a
head of the column drops the constructor that supplied it. The default matrix keeps only
catch-all rows, and `q` loses its `_`. -/
def useful (tab : Table) : List Ty → List (List Pat) → List Pat → Bool
  | [], P, [] => P.isEmpty
  | t :: ts, P, p :: qs =>
    match _hph : p.head? with
    | some h =>
      match specTys tab t h with
      | some tys => useful tab (tys ++ ts) (specRows h P) (p.args ++ qs)
      | none => false
    | none =>
      let hs := heads P
      if complete tab t hs then
        hs.attach.any fun ⟨h, _hh⟩ =>
          match specTys tab t h with
          | some tys =>
            useful tab (tys ++ ts) (specRows h P) (List.replicate h.arity .wild ++ qs)
          | none => false
      else useful tab ts (defRows P) qs
  | _, _, _ => false
termination_by _ P q => (rowsCnt P, Pat.sizes q)
decreasing_by
  · exact lex_of_le_lt (specRows_cnt h P).1 (Pat.sizes_args_lt _hph qs)
  · obtain ⟨p', rest, hmem, hp'⟩ := mem_heads.mp _hh
    exact lex_of_lt ((specRows_cnt h P).2 ⟨p', rest, hmem, hp'⟩)
  · have := Pat.size_pos p
    exact lex_of_le_lt (defRows_cnt P) (by simp [Pat.sizes]; omega)

/-- T4's check: no value of `t` is left unmatched by the branches `ps`, none of them guarded
(spec §5.5 has no guards). -/
def full (tab : Table) (t : Ty) (ps : List Pat) : Bool :=
  !useful tab [t] (ps.map ([·])) [.wild]

/-- What the spec's per-column rule accepts and the full check does not: each column is
covered, some combination of values is not. -/
def gap (tab : Table) (t : Ty) (ps : List Pat) : Bool :=
  covers tab t ps && !full tab t ps

/-! ### Soundness -/

theorem Pat.matchesList_length : ∀ (ps : List Pat) (vs : List Val),
    Pat.matchesList ps vs = true → ps.length = vs.length
  | [], [], _ => rfl
  | [], _ :: _, h => by simp [Pat.matchesList] at h
  | _ :: _, [], h => by simp [Pat.matchesList] at h
  | p :: ps, v :: vs, h => by
    simp only [Pat.matchesList, Bool.and_eq_true] at h
    simp [Pat.matchesList_length ps vs h.2]

theorem Pat.matchesList_append : ∀ (ps qs : List Pat) (vs ws : List Val),
    ps.length = vs.length →
    Pat.matchesList (ps ++ qs) (vs ++ ws) = (Pat.matchesList ps vs && Pat.matchesList qs ws)
  | [], qs, [], ws, _ => by simp [Pat.matchesList]
  | [], _, _ :: _, _, h => by simp at h
  | _ :: _, _, [], _, h => by simp at h
  | p :: ps, qs, v :: vs, ws, h => by
    have ih := Pat.matchesList_append ps qs vs ws (by simpa using h)
    simp only [List.cons_append, Pat.matchesList, ih, Bool.and_assoc]

theorem Pat.matchesList_replicate_wild : ∀ (vs : List Val),
    Pat.matchesList (List.replicate vs.length .wild) vs = true
  | [] => by simp [Pat.matchesList]
  | v :: vs => by
    simp [List.replicate_succ, Pat.matchesList, Pat.matches, Pat.matchesList_replicate_wild vs]

theorem ValsTy_length (tab : Table) : ∀ (vs : List Val) (ts : List Ty),
    ValsTy tab vs ts → vs.length = ts.length
  | [], [], _ => rfl
  | [], _ :: _, h => by simp [ValsTy] at h
  | _ :: _, [], h => by simp [ValsTy] at h
  | v :: vs, t :: ts, h => by
    simp only [ValsTy] at h
    simp [ValsTy_length tab vs ts h.2]

theorem ValsTy_append (tab : Table) : ∀ (as bs : List Val) (cs ds : List Ty),
    ValsTy tab as cs → ValsTy tab bs ds → ValsTy tab (as ++ bs) (cs ++ ds)
  | [], bs, [], ds, _, h => by simpa [ValsTy] using h
  | [], _, _ :: _, _, h, _ => by simp [ValsTy] at h
  | _ :: _, _, [], _, h, _ => by simp [ValsTy] at h
  | a :: as, bs, c :: cs, ds, h1, h2 => by
    simp only [ValsTy] at h1 ⊢
    exact ⟨h1.1, ValsTy_append tab as bs cs ds h1.2 h2⟩

theorem Pat.args_length_of_head {p : Pat} {h : Head} (hp : p.head? = some h) :
    p.args.length = h.arity := by
  cases p <;> simp only [Pat.head?, Option.some.injEq, reduceCtorEq] at hp <;> subst hp <;>
    simp [Pat.args, Head.arity]

theorem Pat.spec_length {p : Pat} {h : Head} {a : List Pat} (hs : p.spec h = some a) :
    a.length = h.arity := by
  simp only [Pat.spec] at hs
  cases hp : p.head? with
  | none => rw [hp] at hs; simp at hs; subst hs; simp
  | some h' =>
    rw [hp] at hs
    by_cases hh : h' = h
    · simp only [hh, ite_true, Option.some.injEq] at hs
      subst hs
      exact Pat.args_length_of_head (hh ▸ hp)
    · simp [hh] at hs

theorem specTys_length {tab : Table} {t : Ty} {h : Head} {tys : List Ty}
    (hs : specTys tab t h = some tys) : tys.length = h.arity := by
  cases h <;> cases t <;> simp only [specTys, reduceCtorEq] at hs <;>
    first
    | (cases hs; simp [Head.arity]; done)
    | skip
  · rename_i k ts
    split at hs
    · cases hs; simp_all [Head.arity]
    · simp at hs
  · rename_i c k n args
    split at hs
    · rename_i ti ci _ _
      split at hs
      · rename_i hh
        cases hs
        simp [Head.arity, hh.2]
      · simp at hs
    · simp at hs

/-- A pattern with head `h` matches a value exactly when the value has head `h` and the
sub-patterns match its sub-values. -/
theorem Pat.matches_head {p : Pat} {h : Head} (hp : p.head? = some h) {v : Val}
    (hm : p.matches v = true) :
    ∃ vs0, v = h.mk vs0 ∧ vs0.length = h.arity ∧ Pat.matchesList p.args vs0 = true := by
  cases p <;> simp only [Pat.head?, Option.some.injEq, reduceCtorEq] at hp <;> subst hp <;>
    cases v <;> simp only [Pat.matches, reduceCtorEq, beq_iff_eq, Bool.and_eq_true] at hm
  · subst hm; exact ⟨[], rfl, rfl, rfl⟩
  · subst hm; exact ⟨[], rfl, rfl, rfl⟩
  · subst hm; exact ⟨[], rfl, rfl, rfl⟩
  · exact ⟨[], rfl, rfl, rfl⟩
  · exact ⟨_, rfl, by simpa [Head.arity] using (Pat.matchesList_length _ _ hm).symm, hm⟩
  · obtain ⟨rfl, hm⟩ := hm
    exact ⟨_, rfl, by simpa [Head.arity] using (Pat.matchesList_length _ _ hm).symm, hm⟩

theorem Pat.spec_matches {p : Pat} {h : Head} {a : List Pat} (hs : p.spec h = some a)
    {vs0 : List Val} (hl : vs0.length = h.arity) (hm : Pat.matchesList a vs0 = true) :
    p.matches (h.mk vs0) = true := by
  simp only [Pat.spec] at hs
  cases hp : p.head? with
  | none => cases p <;> simp_all [Pat.head?, Pat.matches]
  | some h' =>
    rw [hp] at hs
    by_cases hh : h' = h
    · simp only [hh, ite_true, Option.some.injEq] at hs
      subst hs
      subst hh
      cases p <;> simp only [Pat.head?, Option.some.injEq, reduceCtorEq] at hp <;> subst hp <;>
        simp_all [Pat.matches, Pat.args, Head.mk, Head.arity]
    · simp [hh] at hs

theorem specTys_valsTy {tab : Table} {t : Ty} {h : Head} {tys : List Ty}
    (hs : specTys tab t h = some tys) {vs0 : List Val} (hv : ValTy tab (h.mk vs0) t)
    (hl : vs0.length = h.arity) : ValsTy tab vs0 tys := by
  cases h <;> cases t <;> simp only [specTys, reduceCtorEq] at hs <;>
    first
    | (cases hs; simp [Head.arity] at hl; subst hl; trivial)
    | skip
  · rename_i k ts
    split at hs
    · cases hs; simpa [Head.mk, ValTy] using hv
    · simp at hs
  · rename_i c k n args
    split at hs
    · rename_i ti ci h1 h2
      split at hs
      · cases hs
        simp only [Head.mk, ValTy] at hv
        obtain ⟨ti', ci', e1, e2, e3, _, _, e4⟩ := hv
        rw [h1] at e1; rw [h2] at e3
        cases e1; cases e3
        exact e4
      · simp at hs
    · simp at hs

/-- A value with head `h` of the right number of sub-values has a type `h` fits. -/
theorem specTys_of_valTy {tab : Table} {t : Ty} {h : Head} {vs0 : List Val}
    (hv : ValTy tab (h.mk vs0) t) (hl : vs0.length = h.arity) :
    ∃ tys, specTys tab t h = some tys := by
  cases h <;> cases t <;> simp only [Head.mk, ValTy, Head.arity] at hv hl <;>
    first
    | exact ⟨[], rfl⟩
    | skip
  · rename_i k ts
    refine ⟨ts, ?_⟩
    have := ValsTy_length tab _ _ hv
    simp [specTys, ← this, hl]
  · rename_i c k n args
    obtain ⟨ti, ci, e1, e2, e3, _, _, e4⟩ := hv
    have := ValsTy_length tab _ _ e4
    simp only [List.length_map] at this
    exact ⟨ci.fields.map (instTy args.toArray), by simp [specTys, e1, e3, e2, ← this, hl]⟩

/-- A value of a type whose heads are complete has one of them. -/
theorem complete_head {tab : Table} {t : Ty} {hs : List Head} (hc : complete tab t hs = true)
    {v : Val} (hv : ValTy tab v t) :
    ∃ h ∈ hs, ∃ vs0 tys, v = h.mk vs0 ∧ vs0.length = h.arity ∧ specTys tab t h = some tys ∧
      ValsTy tab vs0 tys := by
  cases t <;> simp only [complete, Bool.false_eq_true] at hc
  case bool =>
    cases v <;> simp only [ValTy, Ty.isOpaque] at hv <;> try contradiction
    rename_i b
    simp only [Bool.and_eq_true, List.contains_iff_mem] at hc
    cases b
    · exact ⟨.bool false, hc.2, [], [], rfl, rfl, rfl, trivial⟩
    · exact ⟨.bool true, hc.1, [], [], rfl, rfl, rfl, trivial⟩
  case unit =>
    cases v <;> simp only [ValTy, Ty.isOpaque] at hv <;> try contradiction
    exact ⟨.unit, List.contains_iff_mem.mp hc, [], [], rfl, rfl, rfl, trivial⟩
  case tup ts =>
    cases v <;> simp only [ValTy, Ty.isOpaque] at hv <;> try contradiction
    rename_i vs0
    refine ⟨.tup ts.length, List.contains_iff_mem.mp hc, vs0, ts, rfl, ?_, ?_, hv⟩
    · simpa [Head.arity] using ValsTy_length tab vs0 ts hv
    · simp [specTys]
  case adt n args =>
    cases v <;> simp only [ValTy, Ty.isOpaque] at hv <;> try contradiction
    rename_i c vs0
    obtain ⟨ti, ci, h1, h2, h3, _, _, h4⟩ := hv
    rw [h1] at hc
    simp only [List.all_eq_true] at hc
    have := hc c h2
    rw [h3] at this
    have hl : vs0.length = ci.fields.length := by
      simpa using ValsTy_length tab _ _ h4
    refine ⟨.ctor c ci.fields.length, List.contains_iff_mem.mp this, vs0,
      ci.fields.map (instTy args.toArray), rfl, hl, ?_, h4⟩
    simp [specTys, h1, h3, h2]

theorem Pat.matches_of_catchAll {p : Pat} (hp : p.isCatchAll = true) (v : Val) :
    p.matches v = true := by
  cases p <;> simp_all [Pat.isCatchAll, Pat.matches]

/-- A row of `S(h, P)` that matches the sub-values `vs0 ++ vs'` comes from a row of `P` that
matches `h.mk vs0 :: vs'`. -/
theorem specRows_sound {h : Head} {P : List (List Pat)} {vs0 vs' : List Val}
    (hl : vs0.length = h.arity) {r' : List Pat} (hr' : r' ∈ specRows h P)
    (hm : Pat.matchesList r' (vs0 ++ vs') = true) :
    ∃ r ∈ P, Pat.matchesList r (h.mk vs0 :: vs') = true := by
  simp only [specRows, List.mem_filterMap] at hr'
  obtain ⟨r, hr, hs⟩ := hr'
  refine ⟨r, hr, ?_⟩
  cases r with
  | nil => simp [specRow] at hs
  | cons p rest =>
    simp only [specRow, Option.map_eq_some_iff] at hs
    obtain ⟨a, ha, rfl⟩ := hs
    rw [Pat.matchesList_append _ _ _ _ (by rw [Pat.spec_length ha, hl])] at hm
    simp only [Bool.and_eq_true] at hm
    simp only [Pat.matchesList, Bool.and_eq_true]
    exact ⟨Pat.spec_matches ha hl hm.1, hm.2⟩

theorem specRows_len {h : Head} {P : List (List Pat)} {n : Nat}
    (hP : ∀ r ∈ P, r.length = n + 1) : ∀ r' ∈ specRows h P, r'.length = h.arity + n := by
  intro r' hr'
  simp only [specRows, List.mem_filterMap] at hr'
  obtain ⟨r, hr, hs⟩ := hr'
  have := hP r hr
  cases r with
  | nil => simp [specRow] at hs
  | cons p rest =>
    simp only [specRow, Option.map_eq_some_iff] at hs
    obtain ⟨a, ha, rfl⟩ := hs
    simp only [List.length_cons] at this
    have h2 : rest.length = n := by omega
    simp [Pat.spec_length ha, h2]

/-- A row of `D(P)` that matches `vs'` comes from a row of `P` that matches `v :: vs'`. -/
theorem defRows_sound {P : List (List Pat)} {v : Val} {vs' : List Val} {r' : List Pat}
    (hr' : r' ∈ defRows P) (hm : Pat.matchesList r' vs' = true) :
    ∃ r ∈ P, Pat.matchesList r (v :: vs') = true := by
  simp only [defRows, List.mem_filterMap] at hr'
  obtain ⟨r, hr, hs⟩ := hr'
  refine ⟨r, hr, ?_⟩
  cases r with
  | nil => simp [defRow] at hs
  | cons p rest =>
    simp only [defRow] at hs
    split at hs
    · rename_i hc
      cases hs
      simp [Pat.matchesList, Pat.matches_of_catchAll hc, hm]
    · simp at hs

theorem defRows_len {P : List (List Pat)} {n : Nat}
    (hP : ∀ r ∈ P, r.length = n + 1) : ∀ r' ∈ defRows P, r'.length = n := by
  intro r' hr'
  simp only [defRows, List.mem_filterMap] at hr'
  obtain ⟨r, hr, hs⟩ := hr'
  have := hP r hr
  cases r with
  | nil => simp [defRow] at hs
  | cons p rest =>
    simp only [defRow] at hs
    split at hs
    · cases hs; simpa using this
    · simp at hs

/-- T4's engine. If `q` is not useful against `P`, every value vector of the column types that
`q` matches is matched by a row of `P`. The rows need to be as wide as the columns, and nothing
else: no pattern of `P` or `q` need fit its column's type, since a pattern of the wrong shape
matches no value of it (a head `specTys` refuses is skipped in the complete case; a `q` with
such a head, or of the wrong width, matches no value, so those cases are vacuous). -/
theorem useful_false_sound (tab : Table) (ts : List Ty) (P : List (List Pat)) (q : List Pat)
    (hP : ∀ r ∈ P, r.length = ts.length) (hu : useful tab ts P q = false) :
    ∀ vs, ValsTy tab vs ts → Pat.matchesList q vs = true →
      ∃ r ∈ P, Pat.matchesList r vs = true := by
  fun_induction useful tab ts P q
  · -- no columns left: a row of width 0 is `[]`, and `P` is not empty
    rename_i P
    intro vs _ _
    cases P with
    | nil => simp at hu
    | cons r P =>
      have := hP r (List.mem_cons_self ..)
      simp only [List.length_nil, List.length_eq_zero_iff] at this
      subst this
      cases vs with
      | nil => exact ⟨[], List.mem_cons_self .., rfl⟩
      | cons v vs => simp [ValsTy] at *
  · -- `q` starts with a head the column type admits
    rename_i t ts P p qs h hph tys hspec ih
    intro vs hv hm
    cases vs with
    | nil => simp [ValsTy] at hv
    | cons v vs' =>
      simp only [ValsTy] at hv
      simp only [Pat.matchesList, Bool.and_eq_true] at hm
      obtain ⟨vs0, rfl, hl, hargs⟩ := Pat.matches_head hph hm.1
      have hvs0 := specTys_valsTy hspec hv.1 hl
      have hP' : ∀ r ∈ specRows h P, r.length = (tys ++ ts).length := by
        intro r hr
        have := specRows_len (h := h) (n := ts.length) (fun r hr => by simpa using hP r hr) r hr
        simp [this, specTys_length hspec]
      have hlen : p.args.length = vs0.length := by rw [Pat.args_length_of_head hph, hl]
      obtain ⟨r', hr', hm'⟩ := ih hP' hu (vs0 ++ vs') (ValsTy_append tab _ _ _ _ hvs0 hv.2)
        (by rw [Pat.matchesList_append _ _ _ _ hlen]; simp [hargs, hm.2])
      exact specRows_sound hl hr' hm'
  · -- `q` starts with a head the column type refuses: no value of the type has it
    rename_i t ts P p qs h hph hnone
    intro vs hv hm
    cases vs with
    | nil => simp [ValsTy] at hv
    | cons v vs' =>
      simp only [ValsTy] at hv
      simp only [Pat.matchesList, Bool.and_eq_true] at hm
      obtain ⟨vs0, rfl, hl, _⟩ := Pat.matches_head hph hm.1
      obtain ⟨tys, hs⟩ := specTys_of_valTy hv.1 hl
      rw [hs] at hnone
      cases hnone
  · -- `q` starts with `_`, and the heads of the column are complete
    rename_i t ts P p qs hph hs hc ih
    intro vs hv hm
    cases vs with
    | nil => simp [ValsTy] at hv
    | cons v vs' =>
      simp only [ValsTy] at hv
      simp only [Pat.matchesList, Bool.and_eq_true] at hm
      obtain ⟨h, hmem, vs0, tys, rfl, hl, hspec, hvs0⟩ := complete_head hc hv.1
      have hfalse := List.any_eq_false.mp hu ⟨h, hmem⟩ (List.mem_attach _ _)
      simp only [hspec, Bool.not_eq_true] at hfalse
      have hP' : ∀ r ∈ specRows h P, r.length = (tys ++ ts).length := by
        intro r hr
        have := specRows_len (h := h) (n := ts.length) (fun r hr => by simpa using hP r hr) r hr
        simp [this, specTys_length hspec]
      have hwild : Pat.matchesList (List.replicate h.arity Pat.wild) vs0 = true := by
        rw [← hl]; exact Pat.matchesList_replicate_wild vs0
      obtain ⟨r', hr', hm'⟩ := ih h hmem tys hP' hfalse (vs0 ++ vs')
        (ValsTy_append tab _ _ _ _ hvs0 hv.2)
        (by rw [Pat.matchesList_append _ _ _ _ (by simp [hl])]; simp [hwild, hm.2])
      exact specRows_sound hl hr' hm'
  · -- `q` starts with `_`, and they are not: the default matrix
    rename_i t ts P p qs hph hs hc ih
    intro vs hv hm
    cases vs with
    | nil => simp [ValsTy] at hv
    | cons v vs' =>
      simp only [ValsTy] at hv
      simp only [Pat.matchesList, Bool.and_eq_true] at hm
      obtain ⟨r', hr', hm'⟩ := ih (defRows_len (n := ts.length) fun r hr => by simpa using hP r hr)
        hu vs' hv.2 hm.2
      exact defRows_sound hr' hm'
  · -- widths differ: `q` matches no value vector of the column types
    rename_i ts P q h1 h2
    intro vs hv hm
    have l1 := ValsTy_length tab _ _ hv
    have l2 := Pat.matchesList_length _ _ hm
    cases ts with
    | nil =>
      cases q with
      | nil => exact (h1 rfl rfl).elim
      | cons p qs => simp only [List.length_nil, List.length_cons] at l1 l2; omega
    | cons t ts =>
      cases q with
      | nil => simp only [List.length_nil, List.length_cons] at l1 l2; omega
      | cons p qs => exact (h2 t ts p qs rfl rfl).elim

/-- T4 (docs/lean-model-v0.md §5): if the full check accepts the branches `ps` of a match on `t`,
every value of `t` matches one of them. No branch needs to be well typed, and the table needs no
well-formedness condition: `ValTy` reads it by the lookups `covers` and `useful` make. -/
theorem full_sound (tab : Table) (t : Ty) (ps : List Pat) (hf : full tab t ps = true) :
    ∀ v, ValTy tab v t → ∃ p ∈ ps, p.matches v = true := by
  intro v hv
  have hu : useful tab [t] (ps.map ([·])) [.wild] = false := by
    simpa [full] using hf
  obtain ⟨r, hr, hm⟩ := useful_false_sound tab [t] _ _
    (by intro r hr; obtain ⟨p, _, rfl⟩ := List.mem_map.mp hr; rfl) hu [v]
    (by simpa [ValsTy] using hv) (by simp [Pat.matchesList, Pat.matches])
  obtain ⟨p, hp, rfl⟩ := List.mem_map.mp hr
  exact ⟨p, hp, by simpa [Pat.matchesList] using hm⟩

end SproutCore
