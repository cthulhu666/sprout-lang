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
#guard hasUselessArm {} witnessUselessArm defaultFuel == some true
#guard inGap {} witnessUselessArm defaultFuel == some false

#guard accepts witnessAllUsefulArms
#guard hasUselessArm {} witnessAllUsefulArms defaultFuel == some false

#guard accepts witnessTwoMatches
#guard hasUselessArm {} witnessTwoMatches defaultFuel == some true

/-! ### A fuel cut-off is no verdict -/

#guard hasUselessArm {} witnessUselessArm 0 == none
#guard inGap {} witnessUselessArm 0 == none

/-! ### The per-column gap -/

#guard accepts (pairFn [(tup2 (pb true) (pb true), .int 1), (tup2 (pb false) (pb false), .int 2)])
#guard inGap {} (pairFn [(tup2 (pb true) (pb true), .int 1), (tup2 (pb false) (pb false), .int 2)])
  defaultFuel == some true
#guard inGap {} (pairFn [(tup2 (pb true) .wild, .int 1), (tup2 (pb false) .wild, .int 2)])
  defaultFuel == some false

/-! ### The hooks on a full match -/

#guard (gapCheck tab (.tup [.bool, .bool]) boolProduct).isNone
#guard (uselessCheck tab (.tup [.bool, .bool]) boolProduct).isNone
#guard (gapCheck tab (.tup [.bool, .bool]) boolPair).isSome
#guard (uselessCheck tab (.tup [.bool, .bool])
  [tup2 (pb true) .wild, tup2 (pb true) (pb true)]).isSome

end SproutCore.TestsFullMatch
