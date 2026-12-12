import SproutCore.TestsUseful
import SproutCore.FullMatch
import SproutCore.Witnesses

/-!
# Build-time checks: the oracle's two match hooks (docs/lean-model-v0.md §6, §9 2b-3)

`gapCheck` and `uselessCheck` fill `Rules.fullMatch`; `inGap` and `hasUselessArm` run a program
with each. Both only add rejects, so the default rules are unchanged.
-/

namespace SproutCore.TestsFullMatch

open SproutCore.Tests SproutCore.TestsAdt SproutCore.TestsUseful

/-- `fn f(b: Bool, c: Bool) -> Int = match (b, c) with arms`. -/
def pairFn (arms : List (Pat × Expr)) : Program :=
  ⟨[.fn "f" [("b", some .bool), ("c", some .bool)] (some (.int, .pure))
    (.matchE (.tup [.var "b", .var "c"]) arms)]⟩

/-! ### An arm the full check finds useless -/

#guard accepts witnessUselessArm
#guard hasUselessArm {} witnessUselessArm defaultFuel
#guard !inGap {} witnessUselessArm defaultFuel

/-- The witness without arm 3. -/
def uselessTwin : Program :=
  pairFn [(tup2 (pb true) .wild, .int 1), (tup2 .wild (pb true), .int 2),
    (tup2 (pb false) (pb false), .int 4)]

#guard accepts uselessTwin
#guard !hasUselessArm {} uselessTwin defaultFuel

/-! ### The per-column gap -/

#guard accepts (pairFn [(tup2 (pb true) (pb true), .int 1), (tup2 (pb false) (pb false), .int 2)])
#guard inGap {} (pairFn [(tup2 (pb true) (pb true), .int 1), (tup2 (pb false) (pb false), .int 2)])
  defaultFuel
#guard !inGap {} (pairFn [(tup2 (pb true) .wild, .int 1), (tup2 (pb false) .wild, .int 2)])
  defaultFuel

/-! ### The hooks on a full match -/

#guard (gapCheck tab (.tup [.bool, .bool]) boolProduct).isNone
#guard (uselessCheck tab (.tup [.bool, .bool]) boolProduct).isNone
#guard (gapCheck tab (.tup [.bool, .bool]) boolPair).isSome
#guard (uselessCheck tab (.tup [.bool, .bool])
  [tup2 (pb true) .wild, tup2 (pb true) (pb true)]).isSome

end SproutCore.TestsFullMatch
