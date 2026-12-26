import SproutCore.Check

/-!
# Build-time regression checks

`#guard` fails `lake build` if a verdict changes. Each case is a program the compiler's check
phase gave the verdict named here (`compile_driver_bin_stage1 --phase check`), so a regression
in the model breaks `just lean-model` without a compiler or an oracle run.
-/

namespace SproutCore.Tests

/-- Running out of fuel is no verdict: `accepts` and `rejects` are both false on it, so a
`#guard` of either fails. Write `rejects p`, never `!accepts p`. -/
def accepts (p : Program) (fuel : Nat := defaultFuel) : Bool :=
  match checkProgram {} p fuel with
  | .ok _ => true
  | .error _ => false

def rejects (p : Program) (fuel : Nat := defaultFuel) : Bool :=
  match checkProgram {} p fuel with
  | .error (.reject ..) => true
  | _ => false

/-- The rejection key, `""` for an accept, `"<fuel>"` when the run was cut off (no test names
it, so a `#guard` on a key fails). -/
def rejectKey (p : Program) : String :=
  match checkProgram {} p with
  | .ok _ => ""
  | .error e => e.key?.getD "<fuel>"

private def printStr (s : String) : Expr := .app (.var "print_str") [.str s]

-- A budget of 1 cuts the run off (`.fuel`), and neither `accepts` nor `rejects` calls it a verdict.
private def fuelProg : Program := ⟨[.mainFn (some (.unit, .io)) (printStr "a")]⟩
#guard match checkProgram {} fuelProg 1 with | .error .fuel => true | _ => false
#guard !accepts fuelProg 1 && !rejects fuelProg 1
#guard accepts fuelProg

/-- `fn ap(f: a -> b, x: a) -> b = f(x)`. -/
private def apDecl : Decl :=
  .fn "ap" [("f", some (.arr [.named "a"] (.named "b") .pure)), ("x", some (.named "a"))]
    (some (.named "b", .pure)) (.app (.var "f") [.var "x"])

/-- `fn g(a: String, b: String) -> Unit !{IO} = print_str(a)`. -/
private def gDecl : Decl :=
  .fn "g" [("a", some .str), ("b", some .str)] (some (.unit, .io)) (printStr "a")

-- An n-ary `!{IO}` arrow has a pure outer arrow (effect on the innermost one, spec §7 rule 9),
-- so `ap(g, "a")` passes `g` where `String -> (String -> Unit !{IO})` is expected. Accepted.
-- `fn m() -> String -> Unit !{IO} = ap(g, "a")`
#guard accepts ⟨[apDecl, gDecl,
  .fn "m" [] (some (.arr [.str] .unit .io, .pure)) (.app (.var "ap") [.var "g", .str "a"])]⟩

-- The effect still counts at the innermost arrow: a pure slot refuses the same `g`.
-- `fn m() -> String -> Unit = ap(g, "a")`
#guard rejectKey ⟨[apDecl, gDecl,
  .fn "m" [] (some (.arr [.str] .unit .pure, .pure)) (.app (.var "ap") [.var "g", .str "a"])]⟩
  == "effect-slot"

-- Declaration order is not significant for a `let` (spec §7 rule 16): `main` may use a `let`
-- declared below it. `fn main() -> Unit !{IO} = print_str(l)` above `let l = "a"`. Accepted.
#guard accepts ⟨[.mainFn (some (.unit, .io)) (.app (.var "print_str") [.var "l"]),
  .letD "l" none (.str "a")]⟩

-- ... as is a `let` above it.
#guard accepts ⟨[.letD "l" none (.str "a"),
  .mainFn (some (.unit, .io)) (.app (.var "print_str") [.var "l"])]⟩

-- A `main` declaration is a declaration of the name `main` (spec §5.1): a node of that name
-- beside it is a duplicate. `let main = 1` with `fn main() -> Unit !{IO} = print_str("a")`.
#guard rejectKey ⟨[.letD "main" none (.int 1), .mainFn (some (.unit, .io)) (printStr "a")]⟩
  == "duplicate"
#guard rejectKey ⟨[.mainFn (some (.unit, .io)) (printStr "a"), .letD "main" none (.int 1)]⟩
  == "duplicate"
#guard rejectKey ⟨[.fn "main" [("x", some .int)] (some (.int, .pure)) (.var "x"),
  .mainFn (some (.unit, .io)) (printStr "a")]⟩ == "duplicate"

-- Without a `main` declaration a `let main` is an ordinary binding. Accepted.
#guard accepts ⟨[.letD "main" none (.int 1)]⟩

-- A `fn` may read a `let` below it, and a `let` a later one. `fn f() -> Int = a`,
-- `let a = b`, `let b = 1`. Accepted.
#guard accepts ⟨[.fn "f" [] (some (.int, .pure)) (.var "a"), .letD "a" none (.var "b"),
  .letD "b" none (.int 1)]⟩

-- A `let` in a recursive group with a `fn` is a cycle, in either order. `let l = f(1)` and
-- `fn f(x: Int) -> Int = l`. Rejected.
#guard rejectKey ⟨[.letD "l" none (.app (.var "f") [.int 1]),
  .fn "f" [("x", some .int)] (some (.int, .pure)) (.var "l")]⟩ == "let-in-group"
#guard rejectKey ⟨[.fn "f" [("x", some .int)] (some (.int, .pure)) (.var "l"),
  .letD "l" none (.app (.var "f") [.int 1])]⟩ == "let-in-group"

-- A `let` that reads itself. `let l = l`. Rejected.
#guard rejectKey ⟨[.letD "l" none (.var "l")]⟩ == "unknown-var"

/-! ### A zero-parameter function has an arrow (spec §7 rule 9) -/

/-- `fn k() -> Int -> Int = \x -> x`: type `() -> Int -> Int`, not `Int -> Int`. -/
private def kDecl : Decl :=
  .fn "k" [] (some (.arr [.int] .int .pure, .pure)) (.lam "x" none (.var "x"))

private def fnY (body : Expr) : Decl :=
  .fn "f" [("y", some .int)] (some (.int, .pure)) body

-- `fn f(y: Int) -> Int = let g = k in g(y)`: `g` takes no argument. Rejected.
#guard rejectKey ⟨[kDecl, fnY (.letIn "g" (.var "k") (.app (.var "g") [.var "y"]))]⟩ == "mismatch"

-- `fn f(y: Int) -> Int = k()(y)`. Accepted.
#guard accepts ⟨[kDecl, fnY (.app (.app (.var "k") []) [.var "y"])]⟩

-- `fn ap0(h: () -> Int -> Int, y: Int) -> Int = h()(y)` and `ap0(k, y)`. Accepted.
private def ap0Decl : Decl :=
  .fn "ap0" [("h", some (.arr [] (.arr [.int] .int .pure) .pure)), ("y", some .int)]
    (some (.int, .pure)) (.app (.app (.var "h") []) [.var "y"])

#guard accepts ⟨[kDecl, ap0Decl, fnY (.app (.var "ap0") [.var "k", .var "y"])]⟩

-- `fn ap1(h: Int -> Int, y: Int) -> Int = h(y)` and `ap1(k, y)`: `() -> Int -> Int` is no
-- `Int -> Int`. Rejected.
#guard rejectKey ⟨[kDecl,
  .fn "ap1" [("h", some (.arr [.int] .int .pure)), ("y", some .int)] (some (.int, .pure))
    (.app (.var "h") [.var "y"]),
  fnY (.app (.var "ap1") [.var "k", .var "y"])]⟩ == "mismatch"

-- `Int -> () -> Int` keeps its inner empty arrow: `fn k0() -> Int = 1`,
-- `fn k2(x: Int) -> () -> Int = k0`, `ap2(h: Int -> () -> Int, y: Int) -> Int = h(y)()`.
-- Accepted.
#guard accepts ⟨[
  .fn "k0" [] (some (.int, .pure)) (.int 1),
  .fn "k2" [("x", some .int)] (some (.arr [] .int .pure, .pure)) (.var "k0"),
  .fn "ap2" [("h", some (.arr [.int] (.arr [] .int .pure) .pure)), ("y", some .int)]
    (some (.int, .pure)) (.app (.app (.var "h") [.var "y"]) []),
  fnY (.app (.var "ap2") [.var "k2", .var "y"])]⟩

/-! ### A call with no arguments needs a `() -> T` (spec §5.3, §7 rule 9) -/

-- `fn g(h: Int -> Int) -> Int = h()`: a parameter, called with none. Rejected.
#guard rejectKey ⟨[.fn "g" [("h", some (.arr [.int] .int .pure))] (some (.int, .pure))
  (.app (.var "h") [])]⟩ == "arity"

-- `fn g() -> Int = let p = print_str in p()`: an alias of `print_str`, called with none. Rejected.
#guard rejectKey ⟨[.fn "g" [] (some (.int, .io))
  (.letIn "p" (.var "print_str") (.doB [.exprS (.app (.var "p") [])] (.int 0)))]⟩ == "arity"

-- ... and `print_str()` itself.
#guard rejectKey ⟨[.mainFn (some (.unit, .io)) (.doB [.exprS (.app (.var "print_str") [])] .unit)]⟩
  == "arity"

/-! ### `print_str` takes one parameter (`preludeEnv` holds it as `.fnPoly 1 0`) -/

-- `print_str("a", "b")`: two arguments to a one-parameter prelude function. Rejected.
#guard rejectKey ⟨[.mainFn (some (.unit, .io))
  (.doB [.exprS (.app (.var "print_str") [.str "a", .str "b"])] .unit)]⟩ == "arity"

-- `print_str("a")`: one argument. Accepted.
#guard accepts ⟨[.mainFn (some (.unit, .io)) (.doB [.exprS (printStr "a")] .unit)]⟩

-- A bare `print_str` is a value of type `String -> Unit !{IO}`, whatever its arity.
-- `fn g() -> Unit !{IO} = let p = print_str in p("a")`. Accepted.
#guard accepts ⟨[.fn "g" [] (some (.unit, .io))
  (.letIn "p" (.var "print_str") (.app (.var "p") [.str "a"]))]⟩

-- `fn ap(f: String -> Unit !{IO}) -> String -> Unit !{IO} = f` and
-- `fn g() -> String -> Unit !{IO} = ap(print_str)`. Accepted.
#guard accepts ⟨[
  .fn "ap" [("f", some (.arr [.str] .unit .io))] (some (.arr [.str] .unit .io, .pure)) (.var "f"),
  .fn "g" [] (some (.arr [.str] .unit .io, .pure)) (.app (.var "ap") [.var "print_str"])]⟩

/-! ### A peer join of arrows of different stored arity (spec §7 rule 8) -/

private def lam2 (b : Expr) : Expr := .lam "x" none (.lam "y" none b)

-- `let id = \x -> x`, `fn h(c: Bool) = if c then id else (\x -> \y -> 1)`. Accepted: `id`'s result
-- variable is solved to the other branch's rest.
#guard accepts ⟨[.letD "id" none (.lam "x" none (.var "x")),
  .fn "h" [("c", some .bool)] none (.ite (.var "c") (.var "id") (lam2 (.int 1)))]⟩

-- A result variable solved to an arrow later keeps its short stored arrow. Accepted:
-- `let g = \y -> y in let u = g(\a -> \b -> a) in let h = if true then g else
-- (\p -> \q -> \r -> q) in n`.
#guard accepts ⟨[.fn "k" [("n", some .int)] (some (.int, .pure))
  (.letIn "g" (.lam "y" none (.var "y"))
    (.letIn "u" (.app (.var "g") [.lam "a" none (.lam "b" none (.var "a"))])
      (.letIn "h" (.ite (.bool true) (.var "g")
          (.lam "p" none (.lam "q" none (.lam "r" none (.var "q")))))
        (.var "n"))))]⟩

-- Arrows that really differ in arity still clash:
-- `fn h(c: Bool) = if c then (\x -> 1) else (\x -> \y -> 1)`. Rejected.
#guard rejectKey ⟨[.fn "h" [("c", some .bool)] none
  (.ite (.var "c") (.lam "x" none (.int 1)) (lam2 (.int 1)))]⟩ == "mismatch"

-- `() -> T` and `Unit -> T` do not join:
-- `fn k0() -> Int = 1`, `fn h(c: Bool) = if c then k0 else (\x -> 1)`. Rejected.
#guard rejectKey ⟨[.fn "k0" [] (some (.int, .pure)) (.int 1),
  .fn "h" [("c", some .bool)] none (.ite (.var "c") (.var "k0") (.lam "x" none (.int 1)))]⟩
  == "mismatch"

/-! ### `!{IO}` after a function-typed result sits on the innermost arrow (spec §7 rule 9) -/

/-- `fn f(x: Int) -> Int -> Int !{IO} = \y -> y`: type `Int -> Int -> Int !{IO}`, `f` itself pure. -/
private def retIOf : Decl :=
  .fn "f" [("x", some .int)] (some (.arr [.int] .int .pure, .io)) (.lam "y" none (.var "y"))

-- Accepted.
#guard accepts ⟨[retIOf]⟩

-- `f`'s own body may not print: `fn f(x: Int) -> Int -> Int !{IO} = do print_str("a"); \y -> y`.
-- Rejected (the compiler: "`f` performs IO but is declared pure").
#guard rejectKey ⟨[.fn "f" [("x", some .int)] (some (.arr [.int] .int .pure, .io))
  (.doB [.exprS (printStr "a")] (.lam "y" none (.var "y")))]⟩ == "io-in-pure"

-- `f(z)` is pure: `fn g(z: Int) -> Int -> Int !{IO} = f(z)`. Accepted.
#guard accepts ⟨[retIOf,
  .fn "g" [("z", some .int)] (some (.arr [.int] .int .pure, .io)) (.app (.var "f") [.var "z"])]⟩

-- ... but calling the result performs IO: `fn g(z: Int) -> Int = f(z)(z)`. Rejected.
#guard rejectKey ⟨[retIOf,
  .fn "g" [("z", some .int)] (some (.int, .pure)) (.app (.app (.var "f") [.var "z"]) [.var "z"])]⟩
  == "io-in-pure"

-- The type is `Int -> Int -> Int !{IO}`: an `!{IO}` slot takes it, a pure one refuses it.
-- `fn ap(h: Int -> Int -> Int !{IO}) -> Int !{IO} = h(1)(2)` and `fn z() -> Int !{IO} = ap(f)`.
private def apIO (hty : Ty) : Decl :=
  .fn "ap" [("h", some hty)] (some (.int, .io)) (.app (.app (.var "h") [.int 1]) [.int 2])
private def zAp : Decl := .fn "z" [] (some (.int, .io)) (.app (.var "ap") [.var "f"])

#guard accepts ⟨[retIOf, apIO (.arr [.int] (.arr [.int] .int .io) .pure), zAp]⟩
#guard rejectKey ⟨[retIOf, apIO (.arr [.int] (.arr [.int] .int .pure) .pure), zAp]⟩ == "effect-slot"

-- Deeper: `fn f3(x: Int) -> Int -> Int -> Int !{IO}` puts it on the last arrow, so `f3(x)(x)` is
-- pure: `fn k3(x: Int) -> Int -> Int !{IO} = f3(x)(x)`. Accepted.
#guard accepts ⟨[.fn "f3" [("x", some .int)]
    (some (.arr [.int] (.arr [.int] .int .pure) .pure, .io)) (.lam "y" none (.lam "w" none (.var "w"))),
  .fn "k3" [("x", some .int)] (some (.arr [.int] .int .pure, .io))
    (.app (.app (.var "f3") [.var "x"]) [.var "x"])]⟩

/-! ### A declaration with no return type has the row its body performs (spec §7 rule 8) -/

/-- `fn helper(x: String) = print_str(x)`. -/
private def helperDecl : Decl :=
  .fn "helper" [("x", some .str)] none (.app (.var "print_str") [.var "x"])

-- `fn main() -> Unit !{IO} = helper("a")`. Accepted: `helper` performs IO.
#guard accepts ⟨[helperDecl,
  .mainFn (some (.unit, .io)) (.app (.var "helper") [.str "a"])]⟩

-- `fn p() -> Unit = helper("a")`. Rejected: the caller is declared pure.
#guard rejectKey ⟨[helperDecl,
  .fn "p" [] (some (.unit, .pure)) (.app (.var "helper") [.str "a"])]⟩ == "io-in-pure"

-- A written return type with no row is pure: `fn h(x: String) -> Unit = print_str(x)`. Rejected.
#guard rejectKey ⟨[.fn "h" [("x", some .str)] (some (.unit, .pure))
  (.app (.var "print_str") [.var "x"])]⟩ == "io-in-pure"

-- A body that performs nothing leaves the row pure: `fn id2(x: Int) = x` under a pure caller.
#guard accepts ⟨[.fn "id2" [("x", some .int)] none (.var "x"),
  .fn "p" [] (some (.int, .pure)) (.app (.var "id2") [.int 1])]⟩

/-- `fn a(n: Int) = b(n)` and `fn b(n: Int) = do print_str("x"); a(n)`: one group, and the row
reaches `a` through `b`. -/
private def pairA : Decl := .fn "a" [("n", some .int)] none (.app (.var "b") [.var "n"])
private def pairB : Decl :=
  .fn "b" [("n", some .int)] none (.doB [.exprS (printStr "x")] (.app (.var "a") [.var "n"]))
private def callA : Decl := .fn "p" [] (some (.int, .pure)) (.app (.var "a") [.int 1])

-- Rejected from a pure caller, in both member orders: the row is the group's, not `a`'s alone.
#guard rejectKey ⟨[pairA, pairB, callA]⟩ == "io-in-pure"
#guard rejectKey ⟨[pairB, pairA, callA]⟩ == "io-in-pure"

-- ... and accepted from `main`.
#guard accepts ⟨[pairA, pairB, .mainFn (some (.unit, .io)) (.app (.var "a") [.int 1])]⟩
#guard accepts ⟨[pairB, pairA, .mainFn (some (.unit, .io)) (.app (.var "a") [.int 1])]⟩

-- A group that performs nothing stays pure: `fn a(n: Int) = b(n)`, `fn b(n: Int) = a(n)`.
#guard accepts ⟨[.fn "a" [("n", some .int)] none (.app (.var "b") [.var "n"]),
  .fn "b" [("n", some .int)] none (.app (.var "a") [.var "n"]), callA]⟩

-- A written pure member of the group caps its sibling: `fn a(n: Int) -> Int = b(n)` and
-- `fn b(n: Int) = do print_str("x"); a(n)`. Rejected at `a`, which performs b's IO.
#guard rejectKey ⟨[.fn "a" [("n", some .int)] (some (.int, .pure)) (.app (.var "b") [.var "n"]),
  pairB]⟩ == "io-in-pure"

end SproutCore.Tests
