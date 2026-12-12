import SproutCore.Syntax

/-!
# Witnesses for the oracle's allowlist

Each allowlisted gap (`formal/oracle/ALLOWLIST`, keyed by id) has one fixed program that shows it.
The oracle runs every witness through both sides on every run and calls an entry stale exactly
when its witness no longer disagrees with the entry's shape, so a random sample that happens to
miss a gap never makes its entry stale.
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

/-- Witness by allowlist id. -/
def witnesses : List (String × Program) :=
  [("let-rhs-io", witnessLetRhsIO), ("useless-arm", witnessUselessArm)]

end SproutCore
