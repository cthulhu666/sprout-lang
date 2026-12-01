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

/-- `let l = if false then (\x -> "") else (\y -> "")`: a non-value top-level `let` whose type
keeps a free variable, which the compiler's value restriction rejects. -/
def witnessValueRestriction : Program :=
  ⟨[.letD "l" none (.ite (.bool false) (.lam "x" none (.str "")) (.lam "y" none (.str "")))]⟩

/-- `fn f(x: t) -> Int = match x with arms`. -/
def matchOn (t : Ty) (arms : List (Pat × Expr)) : Decl :=
  .fn "f" [("x", some t)] (some (.int, .pure)) (.matchE (.var "x") arms)

/-- `| true -> 1 | false -> 2 | _ -> 3`: a branch after both `Bool` literals. -/
def witnessUnreachableBool : Program :=
  ⟨[matchOn .bool [(.bool true, .int 1), (.bool false, .int 2), (.wild, .int 3)]]⟩

/-- `| () -> 1 | _ -> 2`: a branch after the unit pattern. -/
def witnessUnreachableUnit : Program := ⟨[matchOn .unit [(.unit, .int 1), (.wild, .int 2)]]⟩

/-- `| (a, b) -> 1 | (c, d) -> 2` on `(Int, Int)`: a branch after an all-catch-all tuple. -/
def witnessUnreachableTuple : Program := ⟨[matchOn (.tup [.int, .int])
  [(.tup [.var "a", .var "b"], .int 1), (.tup [.var "c", .var "d"], .int 2)]]⟩

/-- `type U = | C Unit | D`, `| C () -> 1 | C _ -> 2 | D -> 3`: `C ()` covers `C` completely. -/
def witnessCtorRepeat : Program := ⟨[.typeD "U" [] [("C", [.unit]), ("D", [])],
  matchOn (.adt "U" []) [(.ctor "C" [.unit], .int 1), (.ctor "C" [.wild], .int 2),
    (.ctor "D" [], .int 3)]]⟩

/-- `type U = | C (Int, Int) | D`, `| C (a, b) -> 1 | D -> 2 | _ -> 3`: the `_` comes after every
constructor is covered. -/
def witnessAfterCtors : Program := ⟨[.typeD "U" [] [("C", [.tup [.int, .int]]), ("D", [])],
  matchOn (.adt "U" []) [(.ctor "C" [.tup [.var "a", .var "b"]], .int 1), (.ctor "D" [], .int 2),
    (.wild, .int 3)]]⟩

/-- `type T = | C a`: a field names a type variable the declaration does not bind. -/
def witnessFreeTyVar : Program := ⟨[.typeD "T" [] [("C", [.named "a"])]]⟩

/-- Witness by allowlist id. -/
def witnesses : List (String × Program) :=
  [("let-rhs-io", witnessLetRhsIO),
   ("value-restriction", witnessValueRestriction),
   ("unreachable-bool", witnessUnreachableBool),
   ("unreachable-unit", witnessUnreachableUnit),
   ("unreachable-tuple", witnessUnreachableTuple),
   ("unreachable-ctor-repeat", witnessCtorRepeat),
   ("unreachable-after-ctors", witnessAfterCtors),
   ("free-tyvar", witnessFreeTyVar)]

end SproutCore
