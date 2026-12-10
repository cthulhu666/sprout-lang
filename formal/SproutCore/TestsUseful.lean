import SproutCore.TestsAdt
import SproutCore.Useful

/-!
# Build-time checks: the full usefulness check (docs/lean-model-v0.md §9, 2b)

`full` is Maranget's matrix check; `covers` is the spec's per-column one. `gap` is where they
differ: each column covered, some combination of values not.
-/

namespace SproutCore.TestsUseful

open SproutCore.TestsAdt

/-- The type table of a program's declarations; the `#guard` below fails the file when
`checkTypes` rejects them, so the empty table never stands in for a real one. -/
def tabOf (ds : List Decl) : Table :=
  match checkTypes ⟨ds⟩ with
  | .ok tab => tab
  | .error _ => {}

/-- `type Pr = | Pr (Maybe Int) (Maybe Int)`: two fields, no tuple. -/
def prD : Decl := .typeD "Pr" [] [("Pr", [.adt "Maybe" [.int], .adt "Maybe" [.int]])]

/-- `type T = | C T`: no value. -/
def tD : Decl := .typeD "T" [] [("C", [.adt "T" []])]

def tabDecls : List Decl := [maybeD, ozD, colorD, prD, tD]

#guard (checkTypes ⟨tabDecls⟩).toBool

def tab : Table := tabOf tabDecls

def tup2 (a b : Pat) : Pat := .tup [a, b]
def pb (b : Bool) : Pat := .bool b

/-! ### The gap: `covers` accepts, `full` rejects -/

/-- `(true, true) | (false, false)` on `(Bool, Bool)`. -/
def boolPair : List Pat := [tup2 (pb true) (pb true), tup2 (pb false) (pb false)]

#guard covers tab (.tup [.bool, .bool]) boolPair
#guard !full tab (.tup [.bool, .bool]) boolPair
#guard gap tab (.tup [.bool, .bool]) boolPair

/-- F9: `(Nothing, _) | (_, Nothing)` on `(Maybe Int, Maybe Int)`. -/
def maybePair : List Pat := [tup2 pNothing .wild, tup2 .wild pNothing]

#guard gap tab (.tup [maybeOf .int, maybeOf .int]) maybePair
#guard !full tab (.tup [maybeOf .int, maybeOf .int]) maybePair

/-- The same through one two-field constructor, no tuple: `Pr Nothing _ | Pr _ Nothing`. -/
def prGap : List Pat :=
  [.ctor "Pr" [pNothing, .wild], .ctor "Pr" [.wild, pNothing]]

#guard gap tab (.adt "Pr" []) prGap
#guard !full tab (.adt "Pr" []) prGap

/-! ### Accepted: `full` holds, so there is no gap -/

#guard full tab (.tup [.bool, .int]) [tup2 (pb true) .wild, tup2 (pb false) .wild]
#guard !gap tab (.tup [.bool, .int]) [tup2 (pb true) .wild, tup2 (pb false) .wild]

/-- The full `Bool` product. -/
def boolProduct : List Pat :=
  [tup2 (pb true) (pb true), tup2 (pb true) (pb false), tup2 (pb false) (pb true),
    tup2 (pb false) (pb false)]

#guard full tab (.tup [.bool, .bool]) boolProduct
#guard !gap tab (.tup [.bool, .bool]) boolProduct

#guard full tab (maybeOf .int) [pNothing, pJust .wild]
#guard full tab (maybeOf .int) [pNothing, pJust (.var "x")]
#guard full tab (maybeOf .int) [pJust .wild, pNothing]

-- Nested: `Just (Just _) | Just Nothing | Nothing`.
#guard full tab (maybeOf (maybeOf .int)) [pJust (pJust .wild), pJust pNothing, pNothing]

-- A catch-all, a variable and `()`.
#guard full tab .int [.wild]
#guard full tab .int [.var "x"]
#guard full tab .unit [.unit]
#guard full tab (.tup [.int, .str]) [tup2 (.var "a") .wild]

-- A constructor with a nested constructor column: `Pr Nothing _ | Pr (Just _) _`.
#guard full tab (.adt "Pr" []) [.ctor "Pr" [pNothing, .wild], .ctor "Pr" [pJust .wild, .wild]]

/-! ### Rejected: a value no branch matches -/

#guard !full tab (maybeOf .int) [pNothing]
#guard !full tab (maybeOf .int) [pJust .wild]
#guard !full tab (maybeOf .int) []
#guard !full tab (.adt "Color" []) [.ctor "Red" [], .ctor "Green" []]
#guard !full tab .bool [pb true]
#guard !full tab .unit []

-- `Int` and `String` literals never finish a column.
#guard !full tab .int [.int 0, .int 1]
#guard !full tab .str [.str "a"]
#guard full tab .int [.int 0, .wild]

-- A literal under a constructor: `Just 1 | Nothing`.
#guard !full tab (maybeOf .int) [pJust (.int 1), pNothing]
#guard full tab (maybeOf .int) [pJust (.int 1), pJust .wild, pNothing]

/-! ### An uninhabited type -/

-- `type T = | C T`: `C x` covers every value, of which there are none.
#guard full tab (.adt "T" []) [.ctor "C" [.var "x"]]
#guard full tab (.adt "T" []) [.ctor "C" [.wild]]
#guard !full tab (.adt "T" []) []

/-! ### `useful` itself: a row after full coverage is useless, a new constructor is useful -/

#guard !useful tab [maybeOf .int] [[pNothing], [pJust .wild]] [pJust (.int 3)]
#guard useful tab [maybeOf .int] [[pNothing]] [pJust (.int 3)]
#guard useful tab [.int] [[.int 1]] [.int 2]
#guard !useful tab [.int] [[.int 1]] [.int 1]

-- A `q` the column types refuse matches no value, so it is useless: a head of the wrong type or
-- arity, an unknown constructor, a width that is off.
#guard !useful tab [.int] [] [pb true]
#guard !useful tab [maybeOf .int] [] [.ctor "Just" []]
#guard !useful tab [maybeOf .int] [] [.ctor "Nope" []]
#guard !useful tab [.int] [] []
#guard !useful tab [] [] [.wild]

/-! ### `full` implies `covers`: no set below is accepted by `full` and refused by `covers` -/

def fullCases : List (Ty × List Pat) := [
  (.tup [.bool, .bool], boolPair),
  (.tup [maybeOf .int, maybeOf .int], maybePair),
  (.adt "Pr" [], prGap),
  (.tup [.bool, .int], [tup2 (pb true) .wild, tup2 (pb false) .wild]),
  (.tup [.bool, .bool], boolProduct),
  (maybeOf .int, [pNothing, pJust .wild]),
  (maybeOf .int, [pNothing, pJust (.var "x")]),
  (maybeOf .int, [pJust .wild, pNothing]),
  (maybeOf (maybeOf .int), [pJust (pJust .wild), pJust pNothing, pNothing]),
  (.int, [.wild]), (.int, [.var "x"]), (.unit, [.unit]),
  (.tup [.int, .str], [tup2 (.var "a") .wild]),
  (.adt "Pr" [], [.ctor "Pr" [pNothing, .wild], .ctor "Pr" [pJust .wild, .wild]]),
  (maybeOf .int, [pNothing]), (maybeOf .int, [pJust .wild]), (maybeOf .int, []),
  (.adt "Color" [], [.ctor "Red" [], .ctor "Green" []]),
  (.bool, [pb true]), (.unit, []),
  (.int, [.int 0, .int 1]), (.str, [.str "a"]), (.int, [.int 0, .wild]),
  (maybeOf .int, [pJust (.int 1), pNothing]),
  (maybeOf .int, [pJust (.int 1), pJust .wild, pNothing]),
  (.adt "T" [], [.ctor "C" [.var "x"]]), (.adt "T" [], [.ctor "C" [.wild]]), (.adt "T" [], [])]

#guard fullCases.all fun (t, ps) => !(full tab t ps && !covers tab t ps)

-- A type with no constructor, which `checkTypes` rejects. `complete` holds of it vacuously, so
-- `full` accepts what `covers` refuses: this is why `full_covers` assumes `Table.CtorsNe`.
#guard !(checkTypes ⟨[.typeD "V" [] []]⟩).toBool

def tabE : Table := { types := [{ name := "V", nparams := 0, ctors := [] }] }

#guard full tabE (.tup [.adt "V" [], .bool]) [tup2 .wild (pb true)]
#guard !covers tabE (.tup [.adt "V" [], .bool]) [tup2 .wild (pb true)]
#guard full tabE (.adt "V" []) []
#guard !covers tabE (.adt "V" []) []

/-! ### Values: `matches`, `ValTy`, `PatTy` -/

#guard Pat.matches (pJust (.int 1)) (.ctor "Just" [.int 1])
#guard !Pat.matches (pJust (.int 1)) (.ctor "Just" [.int 2])
#guard !Pat.matches (pJust .wild) (.ctor "Nothing" [])
#guard !Pat.matches (pJust .wild) (.ctor "Just" [])
#guard Pat.matches (tup2 (pb true) .wild) (.tup [.bool true, .opq])
#guard !Pat.matches (tup2 (pb true) .wild) (.tup [.bool true])
#guard Pat.matches (.var "x") .opq
#guard !Pat.matches (.int 0) (.str "0")
#guard Pat.matches .unit .unit

example : ValTy tab (.ctor "Just" [.int 1]) (maybeOf .int) :=
  ⟨_, _, rfl, by decide, rfl, rfl, rfl, by simp [ValsTy, ValTy, instTy, tab, tabOf, checkTypes]⟩

example : ValTy tab .opq (.arr [.int] .int .pure) := rfl
example : ¬ ValTy tab .opq .int := by simp [ValTy, Ty.isOpaque]
example : ¬ ValTy tab (.ctor "Nothing" []) .int := by simp [ValTy]

example : PatTy tab (pJust (.var "x")) (maybeOf .int) := by
  refine ⟨_, _, rfl, rfl, rfl, ?_⟩
  simp [PatsTy, PatTy, instTy]
example : ¬ PatTy tab (pJust .wild) .int := by simp [pJust, PatTy]
example : ¬ PatTy tab (tup2 .wild .wild) (.tup [.int]) := by simp [tup2, PatTy, PatsTy]

end SproutCore.TestsUseful
