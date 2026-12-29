import SproutCore.Eval
import SproutCore.Tests

/-!
# Build-time checks: the run-time semantics (docs/lean-model-v0.md §9, 2d-2)

Each program is accepted by the checker (`accepts`) and then run: `runProgram p fuel` gives the
result and the output. A run that ends `stuckMatch` or `stuckArity` is a well-typed program T1
(step 2d-5) allows to get stuck.
-/

namespace SproutCore.TestsEval

open SproutCore.Tests

private def ps (s : String) : Expr := .app (.var "print_str") [.str s]

private def fuel : Nat := 10000

/-- `type L a = | Nil | Cons a (L a)`. -/
private def listD : Decl :=
  .typeD "L" ["a"] [("Nil", []), ("Cons", [.named "a", .adt "L" [.named "a"]])]

private def mainU (body : Expr) : Decl := .mainFn (some (.unit, .io)) body
private def mainI (body : Expr) : Decl := .mainFn (some (.int, .io)) body

/-! ### Happy path -/

/-- `fn show(l: L String) -> Unit !{IO} = match l with | Nil -> () | Cons(s, r) -> do print_str(s);
show(r)`, two top-level `let`s with the first one using the second (declared after it), and
`main = show(names)`. -/
private def showProg : Program := ⟨[listD,
  .fn "show" [("l", some (.adt "L" [.str]))] (some (.unit, .io))
    (.matchE (.var "l") [
      (.ctor "Nil" [], .unit),
      (.ctor "Cons" [.var "s", .var "r"],
        .doB [.exprS (.app (.var "print_str") [.var "s"])] (.app (.var "show") [.var "r"]))]),
  .letD "names" none (.app (.ctor "Cons") [.str "a", .var "rest"]),
  .letD "rest" none (.app (.ctor "Cons") [.str "b", .ctor "Nil"]),
  mainU (.app (.var "show") [.var "names"])]⟩

#guard accepts showProg
#guard runProgram showProg fuel == (.value .unit, ["a", "b"])
-- Fuel counts steps per phase: each top-level `let` and `main` get their own. `main` needs 13
-- steps; with 6 it has passed the first `print_str` and not reached the second, so the run
-- reports `fuel` with the output so far.
#guard (runProgram showProg 6).1 == .fuel
#guard (runProgram showProg 6).2 == ["a"]

/-- `main = if !false then print_str("yes") else print_str("no")`. -/
private def iteProg : Program := ⟨[
  mainU (.ite (.notE (.bool false)) (ps "yes") (ps "no"))]⟩

#guard accepts iteProg
#guard runProgram iteProg fuel == (.value .unit, ["yes"])

/-! ### Function-value arity (spec §6 rule 1) -/

private def pairTy : Ty := .tup [.int, .int]
private def f2Ty : Ty := .arr [.int, .int] pairTy .pure

/-- `fn apply2(f: Int -> Int -> (Int, Int)) -> (Int, Int) = f(1, 2)`. -/
private def apply2D : Decl :=
  .fn "apply2" [("f", some f2Ty)] (some (pairTy, .pure)) (.app (.var "f") [.int 1, .int 2])

/-- `fn apply1(f: Int -> Int -> (Int, Int)) -> (Int, Int) = f(1)(2)`. -/
private def apply1D : Decl :=
  .fn "apply1" [("f", some f2Ty)] (some (pairTy, .pure))
    (.app (.app (.var "f") [.int 1]) [.int 2])

/-- `fn pair(x: Int, y: Int) -> (Int, Int) = (x, y)`. -/
private def pairD : Decl :=
  .fn "pair" [("x", some .int), ("y", some .int)] (some (pairTy, .pure))
    (.tup [.var "x", .var "y"])

/-- `main = match e with | (x, y) -> y`. -/
private def snd (e : Expr) : Decl :=
  mainI (.matchE e [(.tup [.var "x", .var "y"], .var "y")])

/-- Too many arguments for the value: `apply2(\x -> \y -> (x, y))`. -/
private def tooMany : Program := ⟨[apply2D,
  snd (.app (.var "apply2")
    [.lam "x" none (.lam "y" none (.tup [.var "x", .var "y"]))])]⟩

#guard accepts tooMany
#guard runProgram tooMany fuel == (.stuckArity, [])

/-- Too few: `apply1(pair)`, a 2-parameter `fn` called with one argument. -/
private def tooFew : Program := ⟨[pairD, apply1D, snd (.app (.var "apply1") [.var "pair"])]⟩

#guard accepts tooFew
#guard runProgram tooFew fuel == (.stuckArity, [])

/-- The count matches: `apply2(pair)` is `(1, 2)`. -/
private def exact : Program := ⟨[pairD, apply2D, snd (.app (.var "apply2") [.var "pair"])]⟩

#guard accepts exact
#guard runProgram exact fuel == (.value (.int 2), [])

/-- The whole pair, matched against literals. -/
private def exactPair : Program := ⟨[pairD, apply2D,
  mainU (.matchE (.app (.var "apply2") [.var "pair"])
    [(.tup [.int 1, .int 2], ps "ok"), (.wild, ps "bad")])]⟩

#guard accepts exactPair
#guard runProgram exactPair fuel == (.value .unit, ["ok"])

/-- A one-parameter lambda taking one argument at a time works: `apply1(\x -> \y -> (x, y))`. -/
private def curried : Program := ⟨[apply1D,
  snd (.app (.var "apply1")
    [.lam "x" none (.lam "y" none (.tup [.var "x", .var "y"]))])]⟩

#guard accepts curried
#guard runProgram curried fuel == (.value (.int 2), [])

/-- `type P = | MkP Int Int`. -/
private def pD : Decl := .typeD "P" [] [("MkP", [.int, .int])]

private def pTy : Ty := .adt "P" []
private def mkTy : Ty := .arr [.int, .int] pTy .pure

/-- `fn apply2P(f: Int -> Int -> P) -> P = f(1, 2)`. -/
private def apply2PD : Decl :=
  .fn "apply2P" [("f", some mkTy)] (some (pTy, .pure)) (.app (.var "f") [.int 1, .int 2])

/-- `fn apply1P(f: Int -> Int -> P) -> P = f(1)(2)`. -/
private def apply1PD : Decl :=
  .fn "apply1P" [("f", some mkTy)] (some (pTy, .pure))
    (.app (.app (.var "f") [.int 1]) [.int 2])

/-- `main = match e with | MkP(a, b) -> b`. -/
private def sndP (e : Expr) : Decl :=
  mainI (.matchE e [(.ctor "MkP" [.var "a", .var "b"], .var "b")])

/-- A 2-field constructor is a function value of arity 2: `apply1P(MkP)` is a count mismatch. -/
private def ctorFew : Program := ⟨[pD, apply1PD, sndP (.app (.var "apply1P") [.ctor "MkP"])]⟩

#guard accepts ctorFew
#guard runProgram ctorFew fuel == (.stuckArity, [])

/-- `apply2P(MkP)` is `MkP(1, 2)`. -/
private def ctorExact : Program := ⟨[pD, apply2PD, sndP (.app (.var "apply2P") [.ctor "MkP"])]⟩

#guard accepts ctorExact
#guard runProgram ctorExact fuel == (.value (.int 2), [])

/-! ### A match the per-column check accepts and the full check rejects -/

/-- `(true, true) | (false, false)` on `(Bool, Bool)`, run on `(true, false)`. -/
private def stuck : Program := ⟨[
  .fn "f" [("b", some .bool), ("c", some .bool)] (some (.int, .pure))
    (.matchE (.tup [.var "b", .var "c"])
      [(.tup [.bool true, .bool true], .int 1), (.tup [.bool false, .bool false], .int 2)]),
  mainI (.app (.var "f") [.bool true, .bool false])]⟩

#guard accepts stuck
#guard runProgram stuck fuel == (.stuckMatch, [])

/-- The same on a case it covers. -/
private def notStuck : Program := ⟨[
  .fn "f" [("b", some .bool), ("c", some .bool)] (some (.int, .pure))
    (.matchE (.tup [.var "b", .var "c"])
      [(.tup [.bool true, .bool true], .int 1), (.tup [.bool false, .bool false], .int 2)]),
  mainI (.app (.var "f") [.bool false, .bool false])]⟩

#guard accepts notStuck
#guard runProgram notStuck fuel == (.value (.int 2), [])

/-! ### Capture -/

/-- `fn g() -> Int = 1`, `fn k(x: () -> Int) -> Int = let g = 7 in x()`, `main = k(g)`. The `g`
passed in is the top-level one (`@g`) and stays so under `k`'s local `g`: 1, not 7. -/
private def capture : Program := ⟨[
  .fn "g" [] (some (.int, .pure)) (.int 1),
  .fn "k" [("x", some (.arr [] .int .pure))] (some (.int, .pure))
    (.letIn "g" (.int 7) (.app (.var "x") [])),
  mainI (.app (.var "k") [.var "g"])]⟩

#guard accepts capture
#guard runProgram capture fuel == (.value (.int 1), [])

/-- A local of the same name as a top-level `let`: the local is the one the body sees. -/
private def captureLet : Program := ⟨[
  .letD "v" none (.int 1),
  .fn "h" [("v", some .int)] (some (.int, .pure)) (.var "v"),
  mainI (.app (.var "h") [.int 5])]⟩

#guard accepts captureLet
#guard runProgram captureLet fuel == (.value (.int 5), [])

/-- The top-level `let` where nothing shadows it. -/
private def useLet : Program := ⟨[
  .letD "v" none (.int 1),
  mainI (.var "v")]⟩

#guard accepts useLet
#guard runProgram useLet fuel == (.value (.int 1), [])

/-- A callee reached through a top-level `let` holding a lambda: `let inc = \x -> x`,
`main = inc(5)`. `@inc` steps to the lambda, then the call runs. -/
private def letLam : Program := ⟨[
  .letD "inc" none (.lam "x" (some .int) (.var "x")),
  mainI (.app (.var "inc") [.int 5])]⟩

#guard accepts letLam
#guard runProgram letLam fuel == (.value (.int 5), [])

/-! ### `print_str` -/

/-- A user `fn print_str` wins over the prelude's: this one prints nothing. -/
private def userPrint : Program := ⟨[
  .fn "print_str" [("s", some .str)] (some (.unit, .pure)) .unit,
  mainU (.app (.var "print_str") [.str "x"])]⟩

#guard accepts userPrint
#guard runProgram userPrint fuel == (.value .unit, [])

/-- A user top-level `let print_str` wins too: `let print_str = \s -> ()`. -/
private def userPrintLet : Program := ⟨[
  .letD "print_str" none (.lam "s" (some .str) .unit),
  mainU (.app (.var "print_str") [.str "x"])]⟩

#guard accepts userPrintLet
#guard runProgram userPrintLet fuel == (.value .unit, [])

/-- `print_str` as a value, passed to a higher-order `fn`: `twice(print_str, "hi")`. -/
private def printValue : Program := ⟨[
  .fn "twice" [("f", some (.arr [.str] .unit .io)), ("s", some .str)] (some (.unit, .io))
    (.doB [.exprS (.app (.var "f") [.var "s"])] (.app (.var "f") [.var "s"])),
  mainU (.app (.var "twice") [.var "print_str", .str "hi"])]⟩

#guard accepts printValue
#guard runProgram printValue fuel == (.value .unit, ["hi", "hi"])

/-- Output comes out in source order: `do` steps top to bottom, tuple elements left to right,
a call's arguments before its body. -/
private def order : Program := ⟨[
  .fn "two" [("a", some .unit), ("b", some .unit)] (some (.unit, .io)) (ps "body"),
  mainU (.doB [
    .exprS (ps "a"),
    .exprS (ps "b"),
    .exprS (.tup [ps "c", ps "d"]),
    .exprS (.app (.var "two") [ps "e", ps "f"])]
    (ps "g"))]⟩

#guard accepts order
#guard runProgram order fuel
  == (.value .unit, ["a", "b", "c", "d", "e", "f", "body", "g"])

/-! ### Repeated `_` parameters: the last binds, as `Judgment.bindParams` does -/

-- `Expr.subst` takes the first entry, so β reverses the zip.
#guard Expr.subst (([("_", Expr.int 1), ("_", Expr.int 2)]).reverse) (.var "_") == .int 2
#guard (RtEnv.apply { fns := [("@f", ["_", "_"], .var "_")] } (.var "@f") [.int 1, .int 2])
  == .next (.int 2) none

/-- `fn f(_: Int, _: Bool) -> Bool = _`, the checker's reading: the second `_` is the one the body
sees. -/
private def dupWild : Program := ⟨[
  .fn "f" [("_", some .int), ("_", some .bool)] (some (.bool, .pure)) (.var "_"),
  mainU (.ite (.app (.var "f") [.int 1, .bool true]) (ps "second") (ps "first"))]⟩

#guard accepts dupWild
#guard runProgram dupWild fuel == (.value .unit, ["second"])

/-! ### Names starting with `@` -/

/-- `fn g(u: Unit) -> Int = 1`, `main = (\@g -> g(()))(\u -> 7)`. Sprout cannot write the binder
`@g`, but `Expr` can: `resolve` turns the free `g` into `@g`, which the binder then captures, so
the run gives 7, not 1. `Program.NoAt` rules the program out. -/
private def atCapture : Program := ⟨[
  .fn "g" [("u", some .unit)] (some (.int, .pure)) (.int 1),
  mainI (.app (.lam "@g" none (.app (.var "g") [.unit])) [.lam "u" none (.int 7)])]⟩

#guard accepts atCapture
#guard runProgram atCapture fuel == (.value (.int 7), [])
#guard !atCapture.NoAt

-- every binder form and a `@` in a name each fail on their own
#guard !(Program.mk [mainI (.letIn "@x" (.int 1) (.int 2))]).NoAt
#guard !(Program.mk [mainI (.doB [.letS "@x" (.int 1)] (.int 2))]).NoAt
#guard !(Program.mk [mainI (.matchE (.int 1) [(.var "@x", .int 2)])]).NoAt
#guard !(Program.mk [.fn "f" [("@p", some .int)] (some (.int, .pure)) (.int 1)]).NoAt
#guard !(Program.mk [.letD "@v" none (.int 1)]).NoAt
#guard !(Program.mk [mainI (.var "@g")]).NoAt

#guard [showProg, iteProg, tooMany, tooFew, exact, exactPair, curried, ctorFew, ctorExact,
    stuck, notStuck, capture, captureLet, useLet, letLam, userPrint, userPrintLet, printValue,
    order, dupWild].all Program.NoAt

/-! ### T1 (`runProgram_safe`, T1.lean) on the corpus -/

-- the programs that declare their own `print_str`, which T1 excludes
#guard userPrint.declaresPrint && userPrintLet.declaresPrint
#guard !(Program.mk [mainU (ps "x")]).declaresPrint
#guard [showProg, iteProg, tooMany, tooFew, exact, exactPair, curried, ctorFew, ctorExact,
    stuck, notStuck, capture, captureLet, useLet, letLam, printValue, order, dupWild,
    atCapture].all fun p => !p.declaresPrint

-- an accepted program with no `@` name and no `print_str` of its own never ends `wrong`: it ends
-- in a value, or (`tooMany`, `tooFew`, `ctorFew`, `stuck`) stuck, which T1 allows
#guard [showProg, iteProg, tooMany, tooFew, exact, exactPair, curried, ctorFew, ctorExact,
    stuck, notStuck, capture, captureLet, useLet, letLam, userPrint, userPrintLet, printValue,
    order, dupWild, atCapture].all fun p =>
  !(accepts p && p.NoAt && !p.declaresPrint) || (runProgram p fuel).1 != .wrong

/-! ### Pieces -/

#guard (Pat.bind (.ctor "Cons" [.var "a", .var "b"]) (.app (.ctor "Cons") [.int 1, .ctor "Nil"]))
  == some [("a", .int 1), ("b", .ctor "Nil")]
#guard (Pat.bind (.ctor "Nil" []) (.ctor "Nil")) == some []
#guard (Pat.bind (.ctor "Nil" []) (.ctor "Other")) == none
#guard (Pat.bind (.int 1) (.int 2)) == none
#guard (Pat.bind (.tup [.bool true, .wild]) (.tup [.bool true, .str "x"])) == some []

#guard Expr.subst [("x", .int 1)] (.lam "x" none (.var "x")) == .lam "x" none (.var "x")
#guard Expr.subst [("x", .int 1)] (.lam "y" none (.var "x")) == .lam "y" none (.int 1)
#guard Expr.subst [("x", .int 1)] (.doB [.letS "x" (.var "x")] (.var "x"))
  == .doB [.letS "x" (.int 1)] (.var "x")
#guard Expr.subst [("x", .int 1)] (.matchE (.var "x") [(.var "x", .var "x"), (.wild, .var "x")])
  == .matchE (.int 1) [(.var "x", .var "x"), (.wild, .int 1)]

#guard Expr.resolve ["g"] [] (.lam "g" none (.var "g")) == .lam "g" none (.var "g")
#guard Expr.resolve ["g"] [] (.app (.var "g") []) == .app (.var "@g") []

end SproutCore.TestsEval
