import SproutCore.Tests
import SproutCore.Judgment

/-!
# Build-time regression checks: ADTs and `match` (docs/lean-model-v0.md §9, 2a)

Each case pins the model's verdict and rejection key. A `-- compiler:` line, or the case's doc
comment where the two differ, gives the compiler's verdict on the printed program
(`compile_driver_bin_stage1 --phase check`). Where they differ the model keeps the spec's reading;
the oracle's part of stage 2a triages those.
-/

namespace SproutCore.TestsAdt

open SproutCore.Tests

/-- `type Maybe a = | Nothing | Just a`. -/
def maybeD : Decl := .typeD "Maybe" ["a"] [("Nothing", []), ("Just", [.named "a"])]

def maybeOf (t : Ty) : Ty := .adt "Maybe" [t]

/-- `type OZ = | O | Z`. -/
def ozD : Decl := .typeD "OZ" [] [("O", []), ("Z", [])]

def oz : Ty := .adt "OZ" []

/-- `type Color = | Red | Green | Blue`. -/
def colorD : Decl := .typeD "Color" [] [("Red", []), ("Green", []), ("Blue", [])]

/-- `fn f(x: t) -> Int = match x with arms`. -/
def matchFn (t : Ty) (arms : List (Pat × Expr)) : Decl :=
  .fn "f" [("x", some t)] (some (.int, .pure)) (.matchE (.var "x") arms)

def pJust (p : Pat) : Pat := .ctor "Just" [p]
def pNothing : Pat := .ctor "Nothing" []

/-! ### The spec's examples (§10.5, §10.6, §10.11, §10.12) -/

/-- §10.5: `fn with_default(m: Maybe Int, d: Int) -> Int = match m with | Just x -> x |
Nothing -> d`. -/
def ex10_5 : Program := ⟨[maybeD,
  .fn "with_default" [("m", some (maybeOf .int)), ("d", some .int)] (some (.int, .pure))
    (.matchE (.var "m") [(pJust (.var "x"), .var "x"), (pNothing, .var "d")])]⟩

-- compiler: accepts
#guard accepts ex10_5

/-- §10.6: `fn swap(pair: (Int, Bool)) -> (Bool, Int) = match pair with | (x, y) -> (y, x)`. -/
def ex10_6 : Program := ⟨[
  .fn "swap" [("pair", some (.tup [.int, .bool]))] (some (.tup [.bool, .int], .pure))
    (.matchE (.var "pair") [(.tup [.var "x", .var "y"], .tup [.var "y", .var "x"])])]⟩

-- compiler: accepts
#guard accepts ex10_6

/-- §10.6 (the second one): `fn map(f: a -> b, m: Maybe a) -> Maybe b = match m with
| Just x -> Just(f(x)) | Nothing -> Nothing`. -/
def ex10_6map : Program := ⟨[maybeD,
  .fn "map" [("f", some (.arr [.named "a"] (.named "b") .pure)), ("m", some (maybeOf (.named "a")))]
    (some (maybeOf (.named "b"), .pure))
    (.matchE (.var "m") [
      (pJust (.var "x"), .app (.ctor "Just") [.app (.var "f") [.var "x"]]),
      (pNothing, .ctor "Nothing")])]⟩

-- compiler: accepts
#guard accepts ex10_6map

/-- §10.11: `fn bad(m: Maybe Int) -> Int = match m with | Just x -> x`. -/
def ex10_11 : Program := ⟨[maybeD, matchFn (maybeOf .int) [(pJust (.var "x"), .var "x")]]⟩

-- compiler: rejects
#guard rejectKey ex10_11 == "non-exhaustive"

/-- §10.12: `| Just x -> x | Nothing -> 0 | _ -> 1`: the `_` comes after every constructor. -/
def ex10_12 : Program := ⟨[maybeD, matchFn (maybeOf .int)
  [(pJust (.var "x"), .var "x"), (pNothing, .int 0), (.wild, .int 1)]]⟩

-- compiler: rejects
#guard rejectKey ex10_12 == "unreachable"

/-! ### Exhaustiveness (spec §5.5) -/

/-- A constructor missing: `match x with | Red -> 1 | Green -> 2`. -/
def missingCtor : Program := ⟨[colorD, matchFn (.adt "Color" [])
  [(.ctor "Red" [], .int 1), (.ctor "Green" [], .int 2)]]⟩

-- compiler: rejects
#guard rejectKey missingCtor == "non-exhaustive"

/-- `Bool` without `false`: `match x with | true -> 1`. -/
def boolNoFalse : Program := ⟨[matchFn .bool [(.bool true, .int 1)]]⟩

-- compiler: rejects
#guard rejectKey boolNoFalse == "non-exhaustive"

/-- An `Int` column with no catch-all: `match x with | Just 1 -> 1 | Nothing -> 0`. -/
def intColumn : Program := ⟨[maybeD, matchFn (maybeOf .int)
  [(pJust (.int 1), .int 1), (pNothing, .int 0)]]⟩

-- compiler: rejects
#guard rejectKey intColumn == "non-exhaustive"

/-- Nested: `type W = | W OZ`, `match x with | W O -> 1 | W Z -> 2`. -/
def nestedOZ : Program := ⟨[ozD, .typeD "W" [] [("W", [oz])],
  matchFn (.adt "W" []) [(.ctor "W" [.ctor "O" []], .int 1), (.ctor "W" [.ctor "Z" []], .int 2)]]⟩

-- compiler: accepts
#guard accepts nestedOZ

/-- `match x with | (O, O) -> 1 | (Z, Z) -> 2 | _ -> 3` on `(OZ, OZ)`: a tuple is not an ADT, so
the trailing `_` is not flagged. -/
def tupleTrailingWild : Program := ⟨[ozD, matchFn (.tup [oz, oz])
  [(.tup [.ctor "O" [], .ctor "O" []], .int 1), (.tup [.ctor "Z" [], .ctor "Z" []], .int 2),
    (.wild, .int 3)]]⟩

-- compiler: accepts
#guard accepts tupleTrailingWild

/-- The per-column gap (spec §5.5): `(true, true) | (false, false)` on `(Bool, Bool)`. -/
def boolPairGap : Program := ⟨[matchFn (.tup [.bool, .bool])
  [(.tup [.bool true, .bool true], .int 1), (.tup [.bool false, .bool false], .int 2)]]⟩

-- compiler: accepts
#guard accepts boolPairGap

/-- F9 (type-system-review-2026-08-13): `(Nothing, _) | (_, Nothing)` on
`(Maybe Int, Maybe Int)`. -/
def maybePairGap : Program := ⟨[maybeD, matchFn (.tup [maybeOf .int, maybeOf .int])
  [(.tup [pNothing, .wild], .int 1), (.tup [.wild, pNothing], .int 2)]]⟩

-- compiler: accepts
#guard accepts maybePairGap

/-- Uninhabited: `type T = | C T`, `match x with | C _ -> 1`. -/
def uninhabited : Program := ⟨[.typeD "T" [] [("C", [.adt "T" []])],
  matchFn (.adt "T" []) [(.ctor "C" [.wild], .int 1)]]⟩

-- compiler: accepts
#guard accepts uninhabited

/-- `Unit`: `match x with | () -> 1`. -/
def unitMatch : Program := ⟨[matchFn .unit [(.unit, .int 1)]]⟩

-- compiler: accepts
#guard accepts unitMatch

/-! ### Unreachable branches (spec §5.5) -/

/-- After `_`: `match x with | _ -> 1 | Nothing -> 2`. -/
def afterWild : Program :=
  ⟨[maybeD, matchFn (maybeOf .int) [(.wild, .int 1), (pNothing, .int 2)]]⟩

-- compiler: rejects
#guard rejectKey afterWild == "unreachable"

/-- After a variable: `match x with | y -> 1 | 2 -> 2`. -/
def afterVar : Program := ⟨[matchFn .int [(.var "y", .int 1), (.int 2, .int 2)]]⟩

-- compiler: rejects
#guard rejectKey afterVar == "unreachable"

/-- After every constructor: `match x with | Red -> 1 | Green -> 2 | Blue -> 3 | c -> 4`. -/
def afterAllCtors : Program := ⟨[colorD, matchFn (.adt "Color" [])
  [(.ctor "Red" [], .int 1), (.ctor "Green" [], .int 2), (.ctor "Blue" [], .int 3),
    (.var "c", .int 4)]]⟩

-- compiler: rejects
#guard rejectKey afterAllCtors == "unreachable"

/-- A repeated literal: `match x with | 1 -> 1 | 1 -> 2 | _ -> 3`. -/
def repeatedLit : Program :=
  ⟨[matchFn .int [(.int 1, .int 1), (.int 1, .int 2), (.wild, .int 3)]]⟩

-- compiler: rejects
#guard rejectKey repeatedLit == "unreachable"

/-- A repeated unit pattern: `match x with | () -> 1 | () -> 2`. -/
def repeatedUnit : Program := ⟨[matchFn .unit [(.unit, .int 1), (.unit, .int 2)]]⟩

-- compiler: rejects
#guard rejectKey repeatedUnit == "unreachable"

/-- A constructor an earlier branch covers completely: `| Just _ -> 1 | Just 2 -> 2 |
Nothing -> 0`. -/
def repeatedCtor : Program := ⟨[maybeD, matchFn (maybeOf .int)
  [(pJust .wild, .int 1), (pJust (.int 2), .int 2), (pNothing, .int 0)]]⟩

-- compiler: rejects
#guard rejectKey repeatedCtor == "unreachable"

/-- A repeat of a constructor the earlier branch does not cover completely is reachable:
`| Just 1 -> 1 | Just _ -> 2 | Nothing -> 0`. -/
def partialCtor : Program := ⟨[maybeD, matchFn (maybeOf .int)
  [(pJust (.int 1), .int 1), (pJust .wild, .int 2), (pNothing, .int 0)]]⟩

-- compiler: accepts
#guard accepts partialCtor

/-- `true | false | _`: `_` follows both `Bool` literals (spec §5.5). Compiler: rejects too. -/
def boolThenWild : Program := ⟨[matchFn .bool
  [(.bool true, .int 1), (.bool false, .int 2), (.wild, .int 3)]]⟩

-- compiler: rejects
#guard rejectKey boolThenWild == "unreachable"

/-- `true | false` is exhaustive and has no repeat: both literals are reachable. -/
def boolBoth : Program := ⟨[matchFn .bool [(.bool true, .int 1), (.bool false, .int 2)]]⟩

-- compiler: accepts
#guard accepts boolBoth

/-- `(a, b) | (c, d)`: the first tuple pattern covers `(Int, Int)` on its own (spec §5.5).
Compiler: rejects too. -/
def tupleRepeat : Program := ⟨[matchFn (.tup [.int, .int])
  [(.tup [.var "a", .var "b"], .int 1), (.tup [.var "c", .var "d"], .int 2)]]⟩

-- compiler: rejects
#guard rejectKey tupleRepeat == "unreachable"

/-- `(a, (b, c)) | _` on `(Int, (Int, Int))`: coverage recurses into a nested tuple.
Compiler: rejects too (`type_error/unreachable_after_nested_tuple`). -/
def nestedTupleThenWild : Program := ⟨[matchFn (.tup [.int, .tup [.int, .int]])
  [(.tup [.var "a", .tup [.var "b", .var "c"]], .int 1), (.wild, .int 0)]]⟩

-- compiler: rejects
#guard rejectKey nestedTupleThenWild == "unreachable"

/-- `(true, _) | (false, _) | _` on `(Bool, Int)`: no one branch covers the type, and the union
does not count, so the `_` is reachable (spec §5.5). Compiler: accepts
(`run/unreachable_one_branch_not_union`). -/
def tupleUnionNotOne : Program := ⟨[matchFn (.tup [.bool, .int])
  [(.tup [.bool true, .wild], .int 1), (.tup [.bool false, .wild], .int 2), (.wild, .int 3)]]⟩

-- compiler: accepts
#guard accepts tupleUnionNotOne

/-- `(1, x) | _` on `(Int, Int)`: `1` covers no `Int` on its own, so the tuple pattern does not
cover the type and the `_` is reachable. Compiler: accepts. -/
def tupleLitThenWild : Program := ⟨[matchFn (.tup [.int, .int])
  [(.tup [.int 1, .var "x"], .int 1), (.wild, .int 2)]]⟩

-- compiler: accepts
#guard accepts tupleLitThenWild

/-- `() | _`: `()` covers `Unit` on its own. Compiler: rejects too. -/
def unitThenWild : Program := ⟨[matchFn .unit [(.unit, .int 1), (.wild, .int 2)]]⟩

-- compiler: rejects
#guard rejectKey unitThenWild == "unreachable"

/-- `type U = | C Unit | D`, `| C () -> 1 | C _ -> 2 | D -> 3`: `C ()` covers `C` completely, so
`C _` repeats it. Compiler: rejects too (`type_error/unreachable_ctor_repeat_unit_field`). -/
def ctorRepeatUnit : Program := ⟨[.typeD "U" [] [("C", [.unit]), ("D", [])],
  matchFn (.adt "U" []) [(.ctor "C" [.unit], .int 1), (.ctor "C" [.wild], .int 2),
    (.ctor "D" [], .int 3)]]⟩

#guard rejectKey ctorRepeatUnit == "unreachable"

/-- `(a, a)` binds `a` twice: spec §5.5 allows a name once per pattern.
Compiler: rejects (`type_error/dup_binder_match`). -/
def patBindsTwice : Program :=
  ⟨[matchFn (.tup [.int, .int]) [(.tup [.var "a", .var "a"], .var "a")]]⟩

#guard rejectKey patBindsTwice == "dup-binder"

/-- `fn f(a: Int, a: Int) -> Int = a`: spec §5.1 names a parameter once per list.
Compiler: rejects (`type_error/dup_param_fn`). -/
def fnParamsTwice : Program :=
  ⟨[.fn "f" [("a", some .int), ("a", some .int)] (some (.int, .pure)) (.var "a")]⟩

#guard rejectKey fnParamsTwice == "dup-param"

/-- `fn f(a: Int, _: Int, _: Int) -> Int = a`: `_` names nothing, so it may repeat (spec §5.1).
Compiler: accepts (`run/dup_binder_legal`). -/
def fnWildParamsTwice : Program :=
  ⟨[.fn "f" [("a", some .int), ("_", some .int), ("_", some .int)] (some (.int, .pure))
    (.var "a")]⟩

#guard accepts fnWildParamsTwice

/-- A reachable `_` after a per-column-covered constructor is not flagged:
`type P = | P (Maybe Int) (Maybe Int)`, `| P Nothing _ | P _ Nothing | _` (`P (Just 1) (Just 2)`
reaches the `_`). Compiler: accepts. -/
def pairCtorGap : Program := ⟨[maybeD, .typeD "P" [] [("P", [maybeOf .int, maybeOf .int])],
  matchFn (.adt "P" []) [(.ctor "P" [pNothing, .wild], .int 1),
    (.ctor "P" [.wild, pNothing], .int 2), (.wild, .int 3)]]⟩

#guard accepts pairCtorGap

/-! ### Constructors (spec §5.3, §7 rule 7) -/

/-- An unknown constructor in a pattern: `| Jus x -> x | Nothing -> 0`. -/
def unknownCtorPat : Program := ⟨[maybeD, matchFn (maybeOf .int)
  [(.ctor "Jus" [.var "y"], .var "y"), (pNothing, .int 0)]]⟩

-- compiler: rejects
#guard rejectKey unknownCtorPat == "unknown-ctor"

/-- An unknown constructor in an expression: `fn g() -> Maybe Int = Jus(1)`. -/
def unknownCtorExpr : Program := ⟨[maybeD,
  .fn "g" [] (some (maybeOf .int, .pure)) (.app (.ctor "Jus") [.int 1])]⟩

-- compiler: rejects
#guard rejectKey unknownCtorExpr == "unknown-ctor"

/-- A constructor call with too many arguments: `Just(1, 2)`. -/
def ctorCallArity : Program := ⟨[maybeD,
  .fn "g" [] (some (maybeOf .int, .pure)) (.app (.ctor "Just") [.int 1, .int 2])]⟩

-- compiler: rejects
#guard rejectKey ctorCallArity == "arity"

/-- A constructor pattern with too many sub-patterns: `| Just a b -> a | Nothing -> 0`. The
compiler's message is "Tuple pattern arity mismatch". -/
def ctorPatArity : Program := ⟨[maybeD, matchFn (maybeOf .int)
  [(.ctor "Just" [.var "a", .var "b"], .var "a"), (pNothing, .int 0)]]⟩

-- compiler: rejects
#guard rejectKey ctorPatArity == "ctor-arity"

/-- A saturated call types as the declared result, a bare constructor is a function value:
`fn g(h: Int -> Maybe Int) -> Maybe Int = h(1)`, `fn k() -> Maybe Int = g(Just)`. -/
def bareCtor : Program := ⟨[maybeD,
  .fn "g" [("h", some (.arr [.int] (maybeOf .int) .pure))] (some (maybeOf .int, .pure))
    (.app (.var "h") [.int 1]),
  .fn "k" [] (some (maybeOf .int, .pure)) (.app (.var "g") [.ctor "Just"])]⟩

-- compiler: accepts
#guard accepts bareCtor

/-- A nullary constructor is a plain value, not a function: `Nothing()`. -/
def nullaryCall : Program := ⟨[maybeD,
  .fn "g" [] (some (maybeOf .int, .pure)) (.app (.ctor "Nothing") [])]⟩

-- compiler: rejects
#guard rejectKey nullaryCall == "mismatch"

/-- A nullary constructor is a value of the declared type: `fn g() -> Maybe Int = Nothing`. -/
def nullaryValue : Program :=
  ⟨[maybeD, .fn "g" [] (some (maybeOf .int, .pure)) (.ctor "Nothing")]⟩

-- compiler: accepts
#guard accepts nullaryValue

/-- A constructor builds its declared type only: `fn g() -> Maybe Int = Just(true)`. -/
def ctorArgMismatch : Program := ⟨[maybeD,
  .fn "g" [] (some (maybeOf .int, .pure)) (.app (.ctor "Just") [.bool true])]⟩

-- compiler: rejects
#guard rejectKey ctorArgMismatch == "mismatch"

/-! ### Patterns and match typing (spec §7 rules 5, 6, 12) -/

/-- A pattern of the wrong type: `match x with | 1 -> 1 | _ -> 2` on `Maybe Int`. -/
def patMismatch : Program :=
  ⟨[maybeD, matchFn (maybeOf .int) [(.int 1, .int 1), (.wild, .int 2)]]⟩

-- compiler: rejects
#guard rejectKey patMismatch == "mismatch"

/-- Arms of different types: `match x with | true -> 1 | false -> "a"`. -/
def armMismatch : Program := ⟨[.fn "f" [("x", some .bool)] none
  (.matchE (.var "x") [(.bool true, .int 1), (.bool false, .str "a")])]⟩

-- compiler: rejects
#guard rejectKey armMismatch == "mismatch"

/-- A pattern variable is scoped to its arm: `| Just y -> y | Nothing -> y`. -/
def patScope : Program := ⟨[maybeD, matchFn (maybeOf .int)
  [(pJust (.var "y"), .var "y"), (pNothing, .var "y")]]⟩

-- compiler: rejects
#guard rejectKey patScope == "unknown-var"

/-- An arm's effect is the match's: a pure `fn` whose arm prints. -/
def armIO : Program := ⟨[.fn "f" [("x", some .bool)] (some (.unit, .pure))
  (.matchE (.var "x") [(.bool true, .app (.var "print_str") [.str "a"]), (.bool false, .unit)])]⟩

-- compiler: rejects
#guard rejectKey armIO == "io-in-pure"

/-- An inferred scrutinee: `fn f(x) = match x with | Just 1 -> 1 | _ -> 0`. -/
def inferredScrut : Program := ⟨[maybeD, .fn "f" [("x", none)] none
  (.matchE (.var "x") [(pJust (.int 1), .int 1), (.wild, .int 0)])]⟩

-- compiler: accepts
#guard accepts inferredScrut

/-- A recursive, parameterised type: `type L a = | N | C a (L a)`, `fn len(l: L a) -> Int =
match l with | N -> 0 | C _ t -> len(t)`. -/
def listLen : Program := ⟨[
  .typeD "L" ["a"] [("N", []), ("C", [.named "a", .adt "L" [.named "a"]])],
  .fn "len" [("l", some (.adt "L" [.named "a"]))] (some (.int, .pure))
    (.matchE (.var "l") [(.ctor "N" [], .int 0),
      (.ctor "C" [.wild, .var "t"], .app (.var "len") [.var "t"])])]⟩

-- compiler: accepts
#guard accepts listLen

/-! ### Declarations (spec §5.1, §5.6) -/

/-- A constructor name declared twice: `type A = | C | D`, `type B = | C`. -/
def dupCtor : Program := ⟨[.typeD "A" [] [("C", []), ("D", [])], .typeD "B" [] [("C", [])]]⟩

-- compiler: rejects
#guard rejectKey dupCtor == "dup-ctor"

/-- `type T a a = | C(a)`: spec §5.6 names a type parameter once per declaration.
Compiler: rejects (`type_error/dup_type_param_adt`). -/
def typeParamsTwice : Program := ⟨[.typeD "T" ["a", "a"] [("C", [.named "a"])]]⟩

#guard rejectKey typeParamsTwice == "dup-param"

/-- `type T _ _ = | C(Int)`: `_` binds nothing, so it may repeat (spec §5.6).
Compiler: accepts (`run/type_param_underscore_repeats`). -/
def typeWildParamsTwice : Program := ⟨[.typeD "T" ["_", "_"] [("C", [.int])]]⟩

#guard accepts typeWildParamsTwice

/-- `type T _ = | C (_)`: `_` binds nothing, so a field cannot name it (spec §5.6). Compiler:
rejects in the bundler (`bundle:`, "unknown type `_`"), which the oracle counts a harness
error. -/
def wildField : Program := ⟨[.typeD "T" ["_"] [("C", [.named "_"])]]⟩

#guard rejectKey wildField == "unbound-tyvar"

/-- `type T a = | C (_)`: no parameter is `_` to bind. Compiler: rejects in the bundler, as
`wildField`. -/
def wildFieldNoParam : Program := ⟨[.typeD "T" ["a"] [("C", [.named "_"])]]⟩

#guard rejectKey wildFieldNoParam == "unbound-tyvar"

/-- `fn f(x: _) -> Int = 1`: `_` is not a type in a signature either. Compiler: rejects in the
bundler, as `wildField`. -/
def wildParamTy : Program :=
  ⟨[.fn "f" [("x", some (.named "_"))] (some (.int, .pure)) (.int 1)]⟩

#guard rejectKey wildParamTy == "unknown-type"

/-- `fn f() -> _ = 1`: the same, in the return type. Compiler: rejects in the bundler. -/
def wildRetTy : Program := ⟨[.fn "f" [] (some (.named "_", .pure)) (.int 1)]⟩

#guard rejectKey wildRetTy == "unknown-type"

/-- `type T a b = | C(a)`: distinct parameters are fine.
Compiler: accepts (`type_error/dup_type_param_adt.fixed`). -/
def typeParamsDistinct : Program := ⟨[.typeD "T" ["a", "b"] [("C", [.named "a"])]]⟩

#guard accepts typeParamsDistinct

/-- A function named like a constructor: `type A = | C | D`, `fn C() -> Int = 1`. -/
def fnNamedCtor : Program := ⟨[.typeD "A" [] [("C", []), ("D", [])],
  .fn "C" [] (some (.int, .pure)) (.int 1)]⟩

-- compiler: rejects
#guard rejectKey fnNamedCtor == "dup-ctor"

/-- An unknown type in a field: `type T = | C Foo`. -/
def unknownField : Program := ⟨[.typeD "T" [] [("C", [.adt "Foo" []])]]⟩

-- compiler: rejects, in the bundler (`bundle:`), which the oracle counts a harness error
#guard rejectKey unknownField == "unknown-type"

/-- A type variable the declaration does not bind: `type T = | C a`. Compiler: rejects. Spec
§5.6 allows only "a lowercase type variable … bound by the enclosing type declaration's parameter
list"; the model follows it. -/
def freeVarField : Program := ⟨[.typeD "T" [] [("C", [.named "a"])]]⟩

#guard rejectKey freeVarField == "unbound-tyvar"

/-- A field applies a type to the wrong number of arguments: `type T = | C (Maybe Int Int)`.
Spec §8.5.1 (kinds): every constructor field has kind `Type`. -/
def fieldArity : Program := ⟨[maybeD, .typeD "T" [] [("C", [.adt "Maybe" [.int, .int]])]]⟩

-- compiler: rejects ("the type `Maybe Int` has kind `Type` and takes no argument")
#guard rejectKey fieldArity == "type-arity"

/-! Written types outside a field are kind-checked too (spec §8.5.1): a signature, a top-level
`let` annotation and a lambda parameter annotation. Compiler verdicts are on the printed program. -/

/-- `fn f(x: t) -> Int = 1` after `type Maybe a`. -/
def sigWith (t : Ty) : Program :=
  ⟨[maybeD, .fn "f" [("x", some t)] (some (.int, .pure)) (.int 1)]⟩

-- compiler: rejects ("in the signature of `f` the type `Maybe Int` … takes no argument")
#guard rejectKey (sigWith (.adt "Maybe" [.int, .int])) == "type-arity"
-- compiler: rejects ("the type `Maybe` has kind `Type -> Type`")
#guard rejectKey (sigWith (.adt "Maybe" [])) == "type-arity"
-- compiler: rejects, inside a tuple and an arrow
#guard rejectKey (sigWith (.tup [.int, .adt "Maybe" [.int, .int]])) == "type-arity"
#guard rejectKey (sigWith (.arr [.int] (.adt "Maybe" []) .pure)) == "type-arity"
-- compiler: rejects ("the type `OZ` has kind `Type` and takes no argument")
#guard rejectKey ⟨[ozD, .fn "f" [("x", some (.adt "OZ" [.int]))] (some (.int, .pure)) (.int 1)]⟩
  == "type-arity"
-- compiler: accepts
#guard accepts (sigWith (maybeOf .int))

/-- `fn f(x: Int) -> t = Nothing`. -/
def retWith (t : Ty) : Program :=
  ⟨[maybeD, .fn "f" [("x", some .int)] (some (t, .pure)) (.ctor "Nothing")]⟩

-- compiler: rejects ("in the signature of `f` …"); accepts `Maybe Int`
#guard rejectKey (retWith (.adt "Maybe" [.int, .int])) == "type-arity"
#guard accepts (retWith (maybeOf .int))

/-- `let l: t = Nothing`. -/
def letWith (t : Ty) : Program := ⟨[maybeD, .letD "l" (some t) (.ctor "Nothing")]⟩

-- compiler: rejects both ("in the annotation of `l` …"); accepts `Maybe Int`
#guard rejectKey (letWith (.adt "Maybe" [.int, .int])) == "type-arity"
#guard rejectKey (letWith (.adt "Maybe" [])) == "type-arity"
#guard accepts (letWith (maybeOf .int))

/-- `fn f() -> Int = (\(x: t) -> 1)(Nothing)`. -/
def lamWith (t : Ty) : Program := ⟨[maybeD, .fn "f" [] (some (.int, .pure))
  (.app (.lam "x" (some t) (.int 1)) [.ctor "Nothing"])]⟩

-- compiler: rejects both ("in a lambda parameter annotation …"); accepts `Maybe Int`
#guard rejectKey (lamWith (.adt "Maybe" [.int, .int])) == "type-arity"
#guard rejectKey (lamWith (.adt "Maybe" [])) == "type-arity"
#guard accepts (lamWith (maybeOf .int))

/-- Forward and mutual references: `type A = | A0 | A1 B`, `type B = | B0 A`. -/
def mutualTypes : Program := ⟨[.typeD "A" [] [("A0", []), ("A1", [.adt "B" []])],
  .typeD "B" [] [("B0", [.adt "A" []])]]⟩

-- compiler: accepts
#guard accepts mutualTypes

/-- One constructor named after another type of the module: `type Bar = | B`,
`type Box = | Bar Int`. -/
def ctorIsType : Program := ⟨[.typeD "Bar" [] [("B", [])], .typeD "Box" [] [("Bar", [.int])]]⟩

-- compiler: rejects, in the bundler (`bundle:`), which the oracle counts a harness error
#guard rejectKey ctorIsType == "ctor-is-type"

/-- ... and one named after its own type is fine: `type Box = | Box Int`. -/
def ctorOwnName : Program := ⟨[.typeD "Box" [] [("Box", [.int])]]⟩

-- compiler: accepts
#guard accepts ctorOwnName

/-- One constructor named after a prelude type: `type Box = | List Int`. -/
def ctorIsPreludeType : Program := ⟨[.typeD "Box" [] [("List", [.int])]]⟩

-- compiler: rejects, in the bundler (`bundle:`), which the oracle counts a harness error
#guard rejectKey ctorIsPreludeType == "ctor-is-type"

/-! ### Variance (spec §7 rule 8) -/

/-- The variances the checker reads from the fields of `p`'s type `n`, and those the judgment
reads (`Program.variance`, written separately from the spec text). -/
def checkerVars (p : Program) (n : String) : List Variance :=
  match checkTypes p with
  | .ok tab => ((tab.type? n).map (·.vars)).getD []
  | .error _ => []

def judgmentVars (p : Program) (n : String) : List Variance :=
  match p.typeDecls.find? (·.1 == n) with
  | some (_, ps, _) => (List.range ps.length).map (p.variance n)
  | none => []

/-- Both readings give `vs` for `n`. -/
def varsAre (p : Program) (n : String) (vs : List Variance) : Bool :=
  checkerVars p n == vs && judgmentVars p n == vs

/-- The model with every type argument covariant (`Rules.variance` off), as the compiler judges. -/
def coAccepts (p : Program) : Bool := (checkProgram { variance := false } p).toBool

/-- Only variance rejects `p`: the oracle's `variance: ` shape on a model reject. A failed effect
comparison keeps its `effect-slot` key under a type argument. -/
def varianceRejects (p : Program) : Bool := rejectKey p == "effect-slot" && coAccepts p

/-- Only variance accepts `p`: the oracle's `variance: ` shape on a model accept. -/
def varianceAccepts (p : Program) : Bool := accepts p && !coAccepts p

def cbPure : Ty := .arr [.int] .unit .pure
def cbIO : Ty := .arr [.int] .unit .io

/-- `fn up(s: n a) -> n b = s`, after the declarations `ds`. -/
def passAs (ds : List Decl) (n : String) (a b : Ty) : Program :=
  ⟨ds ++ [.fn "up" [("s", some (.adt n [a]))] (some (.adt n [b], .pure)) (.var "s")]⟩

/-- `type S a = | S (a -> Unit)`: `a` is marked only in an arrow's parameter, so contravariant. -/
def contraD : Decl := .typeD "S" ["a"] [("S", [.arr [.named "a"] .unit .pure])]

#guard varsAre ⟨[contraD]⟩ "S" [.contra]

/-- `type S a = | S (a -> Unit)`, `fn mk() -> S (Int -> Unit) = S(\g -> g(1))`,
`fn up(s: S (Int -> Unit)) -> S (Int -> Unit !{IO}) = s`,
`fn run(s: S (Int -> Unit !{IO})) -> Unit = (match s with | S f -> f(\x -> print_str("hi")))`,
`fn main() -> Unit !{IO} = run(up(mk()))`. Judged covariantly, `up` would be accepted and the pure
`run` would print; `S` is contravariant, so `up` passes an argument against its direction and is rejected. -/
def covField : Program := ⟨[contraD,
  .fn "mk" [] (some (.adt "S" [cbPure], .pure))
    (.app (.ctor "S") [.lam "g" none (.app (.var "g") [.int 1])]),
  .fn "up" [("s", some (.adt "S" [cbPure]))] (some (.adt "S" [cbIO], .pure)) (.var "s"),
  .fn "run" [("s", some (.adt "S" [cbIO]))] (some (.unit, .pure))
    (.matchE (.var "s") [(.ctor "S" [.var "f"],
      .app (.var "f") [.lam "x" none (.app (.var "print_str") [.str "hi"])])]),
  .mainFn (some (.unit, .io)) (.app (.var "run") [.app (.var "up") [.app (.var "mk") []]])]⟩

-- compiler: rejects `up` too (`type_error/variance_contra_arg`)
#guard varianceRejects covField

/-- The contravariant direction: an `S (Int -> Unit !{IO})` passes as an `S (Int -> Unit)`. -/
def contraUp : Program := passAs [contraD] "S" cbIO cbPure

-- compiler: agrees (`run/variance_contra_ok`, `type_error/variance_contra_arg`)
#guard varianceAccepts contraUp
#guard varianceRejects (passAs [contraD] "S" cbPure cbIO)

/-- `type I a = | I (a -> Unit) a`: `a` is marked both ways, so invariant. -/
def invD : Decl := .typeD "I" ["a"] [("I", [.arr [.named "a"] .unit .pure, .named "a"])]

#guard varsAre ⟨[invD]⟩ "I" [.inv]

-- compiler: agrees (`type_error/variance_inv_up`, `type_error/variance_inv_down`)
#guard varianceRejects (passAs [invD] "I" cbPure cbIO)
#guard rejectKey (passAs [invD] "I" cbIO cbPure) == "effect-slot"
#guard accepts (passAs [invD] "I" cbIO cbIO)

/-- `type Box a = | Box a`: covariant. -/
def boxD : Decl := .typeD "Box" ["a"] [("Box", [.named "a"])]

#guard varsAre ⟨[boxD]⟩ "Box" [.co]

-- compiler: accepts the first, rejects the second
#guard accepts (passAs [boxD] "Box" cbPure cbIO)
#guard rejectKey (passAs [boxD] "Box" cbIO cbPure) == "effect-slot"

/-- `type P a = | P Int`: a phantom parameter has no marks, so invariant. Its fields cannot show
what hidden operations write: `stdlib/chan.sprout`'s `Chan a = | Chan Int` writes an `a`. -/
def phantomD : Decl := .typeD "P" ["a"] [("P", [.int])]

#guard varsAre ⟨[phantomD]⟩ "P" [.inv]

-- compiler: accepts the first, rejects the second
#guard varianceRejects (passAs [phantomD] "P" cbPure cbIO)
#guard rejectKey (passAs [phantomD] "P" cbIO cbPure) == "effect-slot"
#guard accepts (passAs [phantomD] "P" cbPure cbPure)

/-- `type S a = | S (P a) a`: the first round marks `a` only positive, from the plain field, since
`P`'s `a` has no marks to pass on. The second marks `P`'s `a` both ways, and `P a` passes both on,
so `S` is invariant, as strict as `P`. Read as covariant, an `S` could carry a `Chan` against the
direction its hidden operations need. -/
def holdsPhantomD : Decl := .typeD "S" ["a"] [("S", [.adt "P" [.named "a"], .named "a"])]

#guard varsAre ⟨[phantomD, holdsPhantomD]⟩ "S" [.inv]

-- compiler: agrees (`type_error/variance_second_round`)
#guard varianceRejects (passAs [phantomD, holdsPhantomD] "S" cbPure cbIO)
#guard rejectKey (passAs [phantomD, holdsPhantomD] "S" cbIO cbPure) == "effect-slot"

/-- `type Q b = | Q (S b)`, `S` as above: the second round reaches `Q` through `S b`. -/
def holdsHoldsD : Decl := .typeD "Q" ["b"] [("Q", [.adt "S" [.named "b"]])]

#guard varsAre ⟨[phantomD, holdsPhantomD, holdsHoldsD]⟩ "Q" [.inv]
#guard varianceRejects (passAs [phantomD, holdsPhantomD, holdsHoldsD] "Q" cbPure cbIO)

/-- `type R a b = | R (a -> Unit) (R a b)`: `b` has no marks after the first round, so the second
marks it both ways; `a` keeps the only-negative marks the first round gave it. -/
def recPhantomD : Decl := .typeD "R" ["a", "b"]
  [("R", [.arr [.named "a"] .unit .pure, .adt "R" [.named "a", .named "b"]])]

#guard varsAre ⟨[recPhantomD]⟩ "R" [.contra, .inv]

/-- `type L a = | Nil | Cons (a -> Unit) (L a)`: the recursive `L a` passes on what `a` has so
far, starting from none, so `a` stays contravariant. Reading a parameter with no marks yet as
covariant would mark it positive and make `L` invariant. That is why the first round starts from
no marks rather than from the second round's both. -/
def listD : Decl := .typeD "L" ["a"]
  [("Nil", []), ("Cons", [.arr [.named "a"] .unit .pure, .adt "L" [.named "a"]])]

#guard varsAre ⟨[listD]⟩ "L" [.contra]

-- compiler: agrees
#guard varianceAccepts (passAs [listD] "L" cbIO cbPure)
#guard varianceRejects (passAs [listD] "L" cbPure cbIO)

/-- Mutual: `type A a = | A (B a) | AN`, `type B a = | B (a -> Unit) (A a)`. The first pass marks
only `B`'s `a`; the second reaches `A` through `B a`. Both are contravariant. -/
def mutualAD : Decl := .typeD "A" ["a"] [("A", [.adt "B" [.named "a"]]), ("AN", [])]
def mutualBD : Decl :=
  .typeD "B" ["a"] [("B", [.arr [.named "a"] .unit .pure, .adt "A" [.named "a"]])]

#guard varsAre ⟨[mutualAD, mutualBD]⟩ "A" [.contra]
#guard varsAre ⟨[mutualAD, mutualBD]⟩ "B" [.contra]

-- compiler: agrees
#guard varianceAccepts (passAs [mutualAD, mutualBD] "A" cbIO cbPure)
#guard varianceRejects (passAs [mutualAD, mutualBD] "A" cbPure cbIO)

/-- Mutual, invariant after four passes: `type C a = | C (D a)`,
`type D a = | D (C a -> Unit) | DX (a -> Unit)`. `D`'s `a` is negative; through `C a -> Unit`
that comes back positive, so both end invariant. -/
def mutualCD : Decl := .typeD "C" ["a"] [("C", [.adt "D" [.named "a"]])]
def mutualDD : Decl := .typeD "D" ["a"]
  [("D", [.arr [.adt "C" [.named "a"]] .unit .pure]), ("DX", [.arr [.named "a"] .unit .pure])]

#guard varsAre ⟨[mutualCD, mutualDD]⟩ "C" [.inv]
#guard varsAre ⟨[mutualCD, mutualDD]⟩ "D" [.inv]

-- compiler: agrees
#guard varianceRejects (passAs [mutualCD, mutualDD] "C" cbPure cbIO)
#guard rejectKey (passAs [mutualCD, mutualDD] "C" cbIO cbPure) == "effect-slot"

/-- `fn j(c: Bool, x: n a, y: n b) -> n r = if c then x else y` (or `else` first when `swap`). -/
def joinIf (ds : List Decl) (n : String) (a b r : Ty) (swap : Bool) : Program :=
  ⟨ds ++ [.fn "j" [("c", some .bool), ("x", some (.adt n [a])), ("y", some (.adt n [b]))]
    (some (.adt n [r], .pure))
    (if swap then .ite (.var "c") (.var "y") (.var "x")
      else .ite (.var "c") (.var "x") (.var "y"))]⟩

/-- The same as a `match` on `c`. -/
def joinMatch (ds : List Decl) (n : String) (a b r : Ty) (swap : Bool) : Program :=
  ⟨ds ++ [.fn "j" [("c", some .bool), ("x", some (.adt n [a])), ("y", some (.adt n [b]))]
    (some (.adt n [r], .pure))
    (.matchE (.var "c") (if swap then [(.bool true, .var "y"), (.bool false, .var "x")]
      else [(.bool true, .var "x"), (.bool false, .var "y")]))]⟩

-- A contravariant argument joins at the reversed polarity: an `S (Int -> Unit)` and an
-- `S (Int -> Unit !{IO})` join to `S (Int -> Unit)`, whichever comes first.
-- compiler: agrees
#guard [false, true].all fun sw => varianceAccepts (joinIf [contraD] "S" cbPure cbIO cbPure sw)
#guard [false, true].all fun sw =>
  varianceAccepts (joinMatch [contraD] "S" cbPure cbIO cbPure sw)
-- compiler: agrees
#guard [false, true].all fun sw => varianceRejects (joinIf [contraD] "S" cbPure cbIO cbIO sw)
#guard [false, true].all fun sw =>
  varianceRejects (joinMatch [contraD] "S" cbPure cbIO cbIO sw)

-- An invariant argument must agree: no result type joins an `I (Int -> Unit)` with an
-- `I (Int -> Unit !{IO})`, whichever comes first.
-- compiler: agrees
#guard [false, true].all fun sw =>
  [cbPure, cbIO].all fun r => rejectKey (joinIf [invD] "I" cbPure cbIO r sw) == "effect-slot"
#guard [false, true].all fun sw =>
  [cbPure, cbIO].all fun r => rejectKey (joinMatch [invD] "I" cbPure cbIO r sw) == "effect-slot"
#guard [false, true].all fun sw => accepts (joinIf [invD] "I" cbIO cbIO cbIO sw)

/-- The programs above, for printing and the compiler run. -/
def all : List (String × Program) := [
  ("ex10_5", ex10_5), ("ex10_6", ex10_6), ("ex10_6map", ex10_6map), ("ex10_11", ex10_11),
  ("ex10_12", ex10_12), ("missingCtor", missingCtor), ("boolNoFalse", boolNoFalse),
  ("intColumn", intColumn), ("nestedOZ", nestedOZ), ("tupleTrailingWild", tupleTrailingWild),
  ("boolPairGap", boolPairGap), ("maybePairGap", maybePairGap), ("uninhabited", uninhabited),
  ("unitMatch", unitMatch), ("afterWild", afterWild), ("afterVar", afterVar),
  ("afterAllCtors", afterAllCtors), ("repeatedLit", repeatedLit), ("repeatedUnit", repeatedUnit),
  ("repeatedCtor", repeatedCtor), ("partialCtor", partialCtor), ("boolThenWild", boolThenWild),
  ("tupleRepeat", tupleRepeat), ("unitThenWild", unitThenWild),
  ("ctorRepeatUnit", ctorRepeatUnit), ("patBindsTwice", patBindsTwice),
  ("pairCtorGap", pairCtorGap), ("unknownCtorPat", unknownCtorPat),
  ("unknownCtorExpr", unknownCtorExpr), ("ctorCallArity", ctorCallArity),
  ("ctorPatArity", ctorPatArity), ("bareCtor", bareCtor), ("nullaryCall", nullaryCall),
  ("nullaryValue", nullaryValue), ("ctorArgMismatch", ctorArgMismatch),
  ("patMismatch", patMismatch), ("armMismatch", armMismatch), ("patScope", patScope),
  ("armIO", armIO), ("inferredScrut", inferredScrut), ("listLen", listLen), ("dupCtor", dupCtor),
  ("typeParamsTwice", typeParamsTwice), ("typeWildParamsTwice", typeWildParamsTwice),
  ("wildField", wildField), ("wildFieldNoParam", wildFieldNoParam),
  ("wildParamTy", wildParamTy), ("wildRetTy", wildRetTy),
  ("typeParamsDistinct", typeParamsDistinct),
  ("fnNamedCtor", fnNamedCtor), ("unknownField", unknownField), ("freeVarField", freeVarField),
  ("fieldArity", fieldArity), ("sigMany", sigWith (.adt "Maybe" [.int, .int])),
  ("sigFew", sigWith (.adt "Maybe" [])), ("sigOk", sigWith (maybeOf .int)),
  ("sigTup", sigWith (.tup [.int, .adt "Maybe" [.int, .int]])),
  ("sigArr", sigWith (.arr [.int] (.adt "Maybe" []) .pure)),
  ("sigZero", ⟨[ozD, .fn "f" [("x", some (.adt "OZ" [.int]))] (some (.int, .pure)) (.int 1)]⟩),
  ("retMany", retWith (.adt "Maybe" [.int, .int])), ("retOk", retWith (maybeOf .int)),
  ("letMany", letWith (.adt "Maybe" [.int, .int])), ("letFew", letWith (.adt "Maybe" [])),
  ("letOk", letWith (maybeOf .int)), ("lamMany", lamWith (.adt "Maybe" [.int, .int])),
  ("lamFew", lamWith (.adt "Maybe" [])), ("lamOk", lamWith (maybeOf .int)),
  ("mutualTypes", mutualTypes), ("ctorIsType", ctorIsType),
  ("ctorOwnName", ctorOwnName), ("ctorIsPreludeType", ctorIsPreludeType),
  ("covField", covField), ("contraUp", contraUp),
  ("contraDown", passAs [contraD] "S" cbPure cbIO), ("invUp", passAs [invD] "I" cbPure cbIO),
  ("invDown", passAs [invD] "I" cbIO cbPure), ("boxUp", passAs [boxD] "Box" cbPure cbIO),
  ("boxDown", passAs [boxD] "Box" cbIO cbPure), ("phantomUp", passAs [phantomD] "P" cbPure cbIO),
  ("phantomDown", passAs [phantomD] "P" cbIO cbPure),
  ("holdsPhantomDown", passAs [phantomD, holdsPhantomD] "S" cbPure cbIO),
  ("holdsHoldsDown", passAs [phantomD, holdsPhantomD, holdsHoldsD] "Q" cbPure cbIO),
  ("listUp", passAs [listD] "L" cbIO cbPure),
  ("listDown", passAs [listD] "L" cbPure cbIO),
  ("mutualUp", passAs [mutualAD, mutualBD] "A" cbIO cbPure),
  ("mutualDown", passAs [mutualAD, mutualBD] "A" cbPure cbIO),
  ("mutualInvUp", passAs [mutualCD, mutualDD] "C" cbPure cbIO),
  ("mutualInvDown", passAs [mutualCD, mutualDD] "C" cbIO cbPure),
  ("joinContra", joinIf [contraD] "S" cbPure cbIO cbPure false),
  ("joinContraSwap", joinIf [contraD] "S" cbPure cbIO cbPure true),
  ("joinContraIO", joinIf [contraD] "S" cbPure cbIO cbIO false),
  ("matchContra", joinMatch [contraD] "S" cbPure cbIO cbPure false),
  ("matchContraIO", joinMatch [contraD] "S" cbPure cbIO cbIO true),
  ("joinInv", joinIf [invD] "I" cbPure cbIO cbIO false),
  ("joinInvSwap", joinIf [invD] "I" cbPure cbIO cbIO true),
  ("matchInv", joinMatch [invD] "I" cbPure cbIO cbIO false),
  ("joinInvPure", joinIf [invD] "I" cbPure cbIO cbPure false)]

/-! ### The value restriction on a top-level `let` (spec §5.2) -/

/-- `let l = e` after `type Maybe a = | Nothing | Just a`. -/
def vrLet (e : Expr) : Program := ⟨[maybeD, .letD "l" none e]⟩

-- A syntactic value generalises: a lambda, a nullary constructor, a tuple of values, a
-- constructor applied to values. compiler: accepts all four.
#guard accepts (vrLet (.lam "x" none (.var "x")))
#guard accepts (vrLet (.ctor "Nothing"))
#guard accepts (vrLet (.tup [.ctor "Nothing", .lam "x" none (.var "x")]))
#guard accepts (vrLet (.app (.ctor "Just") [.ctor "Nothing"]))

-- Values generalise: `let n = Nothing` is used at two types. `let a: Maybe Int = n`,
-- `let b: Maybe Bool = n`. compiler: accepts.
#guard accepts ⟨[maybeD, .letD "n" none (.ctor "Nothing"),
  .letD "a" (some (maybeOf .int)) (.var "n"), .letD "b" (some (maybeOf .bool)) (.var "n")]⟩

-- A non-value does not, and its free variable is an error. compiler: rejects all three
-- ("value restriction: non-value binding …").
-- `let l = if false then (\x -> "") else (\y -> "")`
#guard rejectKey (vrLet (.ite (.bool false) (.lam "x" none (.str "")) (.lam "y" none (.str ""))))
  == "value-restriction"
-- `let l = let v = "" in \x -> x`
#guard rejectKey (vrLet (.letIn "v" (.str "") (.lam "x" none (.var "x")))) == "value-restriction"
-- `let l = if true then Nothing else Nothing`
#guard rejectKey (vrLet (.ite (.bool true) (.ctor "Nothing") (.ctor "Nothing"))) == "value-restriction"

-- A constructor applied to a non-value is a non-value:
-- `let l = Just(if true then Nothing else Nothing)`. compiler: rejects.
#guard rejectKey (vrLet (.app (.ctor "Just") [.ite (.bool true) (.ctor "Nothing") (.ctor "Nothing")]))
  == "value-restriction"

-- A tuple with one non-value item is a non-value: `let l = (Nothing, if true then 1 else 2)`.
-- The type keeps a free variable. compiler: rejects.
#guard rejectKey (vrLet (.tup [.ctor "Nothing", .ite (.bool true) (.int 1) (.int 2)]))
  == "value-restriction"

-- A non-value whose type is closed is bound monomorphically: `let l = if true then 1 else 2`.
-- compiler: accepts.
#guard accepts (vrLet (.ite (.bool true) (.int 1) (.int 2)))

-- An annotation that closes the type admits a non-value: `let l: Maybe Int = if true then Nothing
-- else Nothing`. compiler: accepts.
#guard accepts ⟨[maybeD, .letD "l" (some (maybeOf .int))
  (.ite (.bool true) (.ctor "Nothing") (.ctor "Nothing"))]⟩

-- A type variable written in the annotation is an ordinary variable and does not help:
-- `let l: Maybe a = if true then Nothing else Nothing`. compiler: rejects.
#guard rejectKey ⟨[maybeD, .letD "l" (some (maybeOf (.named "a")))
  (.ite (.bool true) (.ctor "Nothing") (.ctor "Nothing"))]⟩ == "value-restriction"

end SproutCore.TestsAdt
