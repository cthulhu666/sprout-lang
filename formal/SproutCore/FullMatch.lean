import SproutCore.Useful

/-!
# The oracle's match hooks (docs/lean-model-v0.md §6, §9 2b-3)

`Check` cannot call `useful` (`Value` imports `Check`, `Useful` imports `Value`), so a `match`
check that needs it is a hook field, `Rules.fullMatch`, filled from here.

- `gapCheck` rejects a match the per-column rule accepts and the full check does not. `inGap`
  counts such programs among those the model accepts.
- `uselessCheck` rejects the first arm the full check finds useless. `hasUselessArm` refers the
  compiler's `Unreachable match branch` to it: the compiler's per-column rule flags an arm the
  model's does not, and the full check says whether the arm really is redundant.

Both hooks only add rejects, so a run with a hook off is the model. They run on one program: the
shrunk disagreement or the allowlist witness. The compiler's message gives the flagged arm's
`line:col`, which the oracle does not map back to an arm, so the referee accepts a flag only on a
program with exactly one match (`Oracle.lean`) and refuses otherwise.

A fuel cut-off is no verdict: `rejectsWith`, `inGap` and `hasUselessArm` give `none`, and the
oracle reports it as a harness error.
-/

namespace SproutCore

/-- `some ("gap", …)` when the per-column rule accepts the match and the full check does not. -/
def gapCheck (tab : Table) (t : Ty) (ps : List Pat) : Option (String × String) :=
  if gap tab t ps then some ("gap", "each column is covered, some combination is not") else none

/-- `some ("useless", …)` for the first arm that is not useful after the arms before it. -/
def uselessCheck (tab : Table) (t : Ty) (ps : List Pat) : Option (String × String) :=
  let rec go (prev : List Pat) : List Pat → Nat → Option (String × String)
    | [], _ => none
    | p :: rest, i =>
      if useful tab [t] (prev.map ([·])) [p] then go (prev ++ [p]) rest (i + 1)
      else some ("useless", s!"branch {i + 1} is useless")
  go [] ps 0

/-- Whether `checkProgram` with `hook` on rejects with `key`; `none` on a fuel cut-off. -/
def rejectsWith (rules : Rules) (hook : Table → Ty → List Pat → Option (String × String))
    (key : String) (p : Program) (fuel : Nat) : Option Bool :=
  match checkProgram { rules with fullMatch := hook } p fuel with
  | .error (.reject k _) => some (k == key)
  | .error .fuel => none
  | .ok _ => some false

/-- The model accepts `p`, and with `gapCheck` on it rejects: some match is in the gap. -/
def inGap (rules : Rules) (p : Program) (fuel : Nat) : Option Bool :=
  rejectsWith rules gapCheck "gap" p fuel

/-- With `uselessCheck` on, the model rejects `p` for a useless arm. -/
def hasUselessArm (rules : Rules) (p : Program) (fuel : Nat) : Option Bool :=
  rejectsWith rules uselessCheck "useless" p fuel

end SproutCore
