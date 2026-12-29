import SproutCore.T1
import SproutCore.Tests

/-!
# T1 on a concrete program (docs/lean-model-v0.md §5, §9 2d-5c)

`runProgram_safe` applied to a program the checker accepts, its premises closed by the kernel.
Kept apart from `T1.lean` so the proof does not depend on the test helpers.
-/

namespace SproutCore.T1Examples

open SproutCore.Tests

/-- The checker's verdict `accepts` is `checkProgram {} p n = .ok ()`. -/
theorem accepts_ok {p : Program} {n : Nat} (h : accepts p n = true) :
    checkProgram {} p n = .ok () := by
  unfold accepts at h
  cases hc : checkProgram {} p n with
  | ok u => cases u; rfl
  | error e => simp [hc] at h

/-- `let v = 1`, `fn id(x: Int) -> Int = x`, `main = id(v)`. -/
def prog : Program := ⟨[.letD "v" none (.int 1),
  .fn "id" [("x", some .int)] (some (.int, .pure)) (.var "x"),
  .mainFn (some (.int, .io)) (.app (.var "id") [.var "v"])]⟩

/-- `prog` passes T1's premises, so its run is not `wrong` (it ends in `1`). The checker's verdict
and the two `Bool` premises are closed by the kernel: `decide` fails on `CErr` (no `DecidableEq`),
and `native_decide` is not an axiom the axiom check admits. -/
example : (runProgram prog 100).1 ≠ .wrong :=
  runProgram_safe (p := prog) (fuel := defaultFuel)
    (by simp [Program.Surf, prog, Decl.Surf, FnInfo.Surf, Expr.Surf, Expr.SurfList, Ty.surf])
    (accepts_ok (by decide +kernel)) (by decide +kernel) (by decide +kernel) 100

#guard (runProgram prog 100).1 == .value (.int 1)

end SproutCore.T1Examples
