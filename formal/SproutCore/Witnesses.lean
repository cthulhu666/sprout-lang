import SproutCore.Syntax

/-!
# Witnesses for the oracle's allowlist

Each allowlisted gap (`formal/oracle/ALLOWLIST`, keyed by id) has one fixed program that shows it.
The oracle runs every witness through both sides on every run and calls an entry stale exactly
when its witness no longer disagrees with the entry's shape, so a random sample that happens to
miss a gap never makes its entry stale.

`useless-arm`, `all-useful-arms` and `two-matches` are the referee's self-test witnesses
(`just test-lean-oracle`): none has an ALLOWLIST entry. The oracle runs them under
`--plant compiler-unreachable`, where the compiler flags every `match`. The referee must allow the
flag on `useless-arm` and refuse it on the other two.
-/

namespace SproutCore

/-- `fn f() -> Unit !{IO} = let y = print_str("m") in ()`: an effectful `let … in` right-hand
side (spec §5.2.1). -/
def witnessLetRhsIO : Program :=
  ⟨[.fn "f" [] (some (.unit, .io))
    (.letIn "y" (.app (.var "print_str") [.str "m"]) .unit)]⟩

/-- `fn f(b: Bool, c: Bool) -> Int = match (b, c) with | (true, _) -> 1 | (_, true) -> 2
| (true, true) -> 3 | (false, false) -> 4`: arm 3 is useless under the full check, since
`(true, _)` already matches `(true, true)`. The per-column rule accepts the match: no single
earlier arm covers `(Bool, Bool)`. -/
def witnessUselessArm : Program :=
  ⟨[.fn "f" [("b", some .bool), ("c", some .bool)] (some (.int, .pure))
    (.matchE (.tup [.var "b", .var "c"])
      [(.tup [.bool true, .wild], .int 1), (.tup [.wild, .bool true], .int 2),
       (.tup [.bool true, .bool true], .int 3), (.tup [.bool false, .bool false], .int 4)])]⟩

/-- `useless-arm` without arm 3: every arm is useful under the full check. One match, so the
referee refuses a flag on it because no arm is useless. -/
def witnessAllUsefulArms : Program :=
  ⟨[.fn "f" [("b", some .bool), ("c", some .bool)] (some (.int, .pure))
    (.matchE (.tup [.var "b", .var "c"])
      [(.tup [.bool true, .wild], .int 1), (.tup [.wild, .bool true], .int 2),
       (.tup [.bool false, .bool false], .int 4)])]⟩

/-- `useless-arm` after a one-arm-per-case match on `b`: two matches, with the useless arm in the
second. A flag cannot be traced to an arm, so the referee refuses it. -/
def witnessTwoMatches : Program :=
  ⟨[.fn "f" [("b", some .bool), ("c", some .bool)] (some (.int, .pure))
    (.letIn "y" (.matchE (.var "b") [(.bool true, .int 1), (.bool false, .int 2)])
      (.matchE (.tup [.var "b", .var "c"])
        [(.tup [.bool true, .wild], .int 1), (.tup [.wild, .bool true], .int 2),
         (.tup [.bool true, .bool true], .int 3), (.tup [.bool false, .bool false], .int 4)]))]⟩

/-- Witness by allowlist id, and the referee's self-test witnesses. -/
def witnesses : List (String × Program) :=
  [("let-rhs-io", witnessLetRhsIO), ("useless-arm", witnessUselessArm),
   ("all-useful-arms", witnessAllUsefulArms), ("two-matches", witnessTwoMatches)]

end SproutCore
