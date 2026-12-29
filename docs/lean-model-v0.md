# A Lean model of Sprout's core typing rules (v0)

Status: **approved 2026-11-17; stage 1 done, stage 2 in progress.** Non-normative. Proposes
tooling; changes no language rule.
`docs/spec-v0.md` stays the source of truth. The model is checked against it, never the reverse.

## 1. Problem

The type checker's soundness bugs are found by people writing misuse programs by hand.

- `docs/type-system-review-2026-08-13.md` lists 7 soundness findings in `infer.sprout` and
  `unifier.sprout`; 5 were untracked when it was written.
- `docs/linearity-bound-retro-2026-10-20.md`: two PRs took 8 review rounds, 7 of which confirmed
  at least one bug. Its §3 causes: a check removed before its premise held; binding groups never
  designed as a whole; `just test` green every round because "the tests could not see it"; most
  bugs found by "a reviewer writing a misuse program and checking that master rejects it".
- `scripts/gen_linear_grid.sh` made part of that search systematic, but each cell's expected
  verdict is still written by hand, and only for the reach paths someone thought of.

Two different failures hide here:

1. **The rules are wrong.** The spec accepts a bad program. No amount of testing the compiler
   against the spec finds this.
2. **The code does not follow the rules.** The spec rejects a program, the compiler accepts it, or
   the reverse. Today only a reviewer's misuse program finds this.

**What this would have caught.** Of the retro's 16 bugs (§2), 5 fall inside the calculus of §4:
the 4 binding-group bugs and 1 of the 2 premise removals. The other premise removal came through
an instance head; the 5 "uncovered surface" bugs came through externs, stdlib callers, class
methods and a spec example; 3 were diagnostics and 2 parser bugs. Those are outside §4 or are
non-goals. The model is a tool for one class of bug, not for all of them.

## 2. Goals and non-goals

Goals:

- **G1.** A Lean 4 model of a core calculus ("Sprout Core", §4) with the spec's rules for HM
  inference, effects, match exhaustiveness and linearity.
- **G2.** Machine-checked theorems that the model's rules are sound where the spec claims they are
  (§5). This targets failure 1.
- **G3.** The model's checker runs as an executable oracle. Generated programs go to both the
  oracle and `compile_driver_bin_stage1 --phase check`; a disagreement is a bug in the compiler,
  the model or the spec (§6). This targets failure 2.
- **G4.** A gate that fails when a modelled spec section changes and the model has not been
  checked against the change (§7).

Non-goals:

- Proving the compiler correct. `stdlib/compiler/` is ~57k lines of Sprout; Lean cannot reason
  about Sprout source without a formal semantics of all of Sprout. Out of reach (§3).
- Codegen, IR, rooting, the runtime, the GC, the scheduler. Lean does not read C or LLVM IR.
- Typeclasses, records, modules, externs, GADTs, existentials, borrowing and the `<-` bind in v0
  of the model (§9 says which come later).
- Effect variables before stage 4. Spec §7 rule 8 makes a declaration's own effect variable
  rigid in its body; the model has none until stage 4, which takes rigid variables with them. The
  spec closes the channel through an unannotated declaration by inferring its row
  (`docs/effect-handlers-v0.md` §6.13). The model has that row for the two effects `pure` and
  `IO`, not the variable it carries when a callback's effect is open, so T3 (§5) is stated around
  the variable channel.
- Completeness or principality of inference. The spec already admits non-principal cases
  (`type-system-review-2026-08-13.md`).
- Matching diagnostics. The oracle compares verdicts, not messages.

## 3. Prior art

| Project | Prover | What is proved | Model used as a test oracle? |
|---|---|---|---|
| Cedar (AWS) [1] | Lean 4 | Validator soundness, authorizer properties, termination | Yes: the Lean model and the Rust code get the same generated inputs and must agree ("validator parity", "authorizer parity") |
| Wasm, Watt CPP 2018 [2] | Isabelle/HOL | Type safety (progress, preservation); a verified checker and interpreter | Fuzzed the interpreter against engines; a later verified interpreter became a Wasmtime fuzzing oracle [3] |
| WasmCert-Coq [4] | Rocq | Type safety; a checker sound and complete against the rules | — |
| CakeML [5] | HOL4 | The whole compiler, source to machine code; inference sound and complete | — |
| CompCert [6] | Rocq | 16 passes preserve semantics; the parser and type checker are not verified | — |

What this says for Sprout:

- **Cedar is the template.** It uses the same toolchain, the same split (prove things about the
  model, diff the model against the real code) and the same target, a type checker. Its numbers
  [1, §3]: proofs found 4 validator bugs, and differential and property tests found 21 more. The
  Lean model was 1,673 lines and the proofs 5,714, against 15,693 lines of Rust; all proofs check
  in about 3 minutes. So most bugs came from the oracle, not the proofs.
- **Writing the rules down formally finds spec bugs.** Watt's model found unsound rules in the
  Wasm spec, for example `return` was well-typed outside a function [2]. That is failure 1 in §1.
- **CakeML and CompCert are the scale of option "verify the compiler".** CakeML is about 100k
  lines of HOL4 proof [5]. That is why it is a non-goal here.
- **Oracles decay.** Wasmtime removed its spec-interpreter differential fuzzer on 2026-11-03,
  citing the cost of a second toolchain, a stale spec version and no recent finds [7]. §7's drift
  gate and §11's upkeep cost exist because of this.
- **No small Lean 4 template for linear types was found.** Small Coq ones exist (dblib-linear [8],
  targeting Coq 8.4) and Agda ones (Rouvoet et al., CPP 2020 [9]). RustBelt is far too heavy.
  Stage 3 starts from scratch.

[1] Disselkoen et al., "How We Built Cedar: A Verification-Guided Approach", FSE Companion 2024,
<https://arxiv.org/abs/2407.01688>; <https://github.com/cedar-policy/cedar-spec>.
[2] Watt, "Mechanising and Verifying the WebAssembly Specification", CPP 2018,
<https://www.cl.cam.ac.uk/~caw77/papers/mechanising-and-verifying-the-webassembly-specification.pdf>.
[3] "WasmRef-Isabelle", PLDI 2023,
<https://pldi23.sigplan.org/details/pldi-2023-pldi/5/WasmRef-Isabelle-A-Verified-Monadic-Interpreter-and-Industrial-Fuzzing-Oracle-for-We>.
[4] <https://github.com/WasmCert/WasmCert-Coq>.
[5] <https://cakeml.org/>; <https://cakeml.org/icfp16.pdf>.
[6] <https://compcert.org/compcert-C.html>.
[7] <https://github.com/bytecodealliance/wasmtime/pull/15122>.
[8] <https://github.com/michaelsproul/dblib-linear>.
[9] <https://research.tudelft.nl/en/publications/intrinsically-typed-definitional-interpreters-for-linear-session->.
[10] <https://link.springer.com/article/10.1023/A:1006277616879>.
[11] Maranget, "Warnings for pattern matching", JFP 17(3), 2007,
<https://doi.org/10.1017/S0956796807006223>.
[12] <https://github.com/wasabi315/coverage-checking> (`src/CoverageCheck/Exhaustiveness.agda`).
[13] Cohen, "A Mechanized First-Order Theory of Algebraic Data Types with Pattern Matching",
ITP 2025, <https://doi.org/10.4230/LIPIcs.ITP.2025.5>.
[14] <https://github.com/CakeML/cakeml/tree/master/compiler/backend/pattern_matching>.
[15] Tan, Owens, Kumar, "A verified type system for CakeML", IFL 2015, <https://cakeml.org/ifl15.pdf>.

## 4. Sprout Core

A small calculus that covers the four areas and prints to valid Sprout surface syntax. Each rule
the model implements carries a tag naming the spec heading and paragraph it comes from (§7).

**Types.** Type variables, `Int`, `Bool`, `String`, `Unit`, tuples, user ADTs with parameters,
and arrows carrying one effect. Effects form a three-point order, pure < effect variable < `IO`
(spec §7 rule 8). A signature names at most one effect variable (rule 9).

**Terms.** Variables, literals, lambdas, application, local `let`, `if`, constructors, `match`
with nested constructor/tuple/literal/wildcard patterns, `do` blocks with `let` and non-final
statements, and one `!{IO}` primitive: `print_str(String)`, a prelude extern and so reachable
everywhere (spec §3). `print` is out: it needs `ToString`.

**Declarations.** ADTs (linear or not), top-level `fn` with or without annotations, top-level
`let`, and mutually recursive binding groups.

**Typing rules the model follows, and the ones easy to get wrong:**

- Only top-level `fn` and `let` generalise. A local `let` is monomorphic (spec §5.6, existentials:
  "a local `let` is monomorphic"), so `let id = \x -> x in (id(1), id(true))` is rejected.
- A written type variable is rigid (§7 rule 15). An omitted annotation is monomorphic until
  inferred (rule 16). Polymorphic recursion needs a full signature.
- A declaration with no return type has the effect row its body performs (§7 rule 8): the least
  fixpoint over its binding group on `pure ≤ IO`. A written return type with no row is pure.
- Arguments are checked in two passes, non-lambdas first (rule 3).
- A top-level `let` must be pure and may not hold a linear value (§5.2, §5.8). A `let` is a node
  of the binding-group graph, so declaration order is not significant for it; a `let` in a
  recursive group, or one that reads itself, is rejected (§7 rule 16). The printer still writes
  `let`s first.
- A top-level `let` generalises only when its initialiser is a syntactic value (§5.2, the value
  restriction; `Expr.isValue` in `Syntax.lean`, `is_syntactic_value` in `ast.sprout`). Any other
  initialiser whose type keeps a free variable is rejected (`value-restriction`), and
  `GroupTy.letG` carries the same premise. The model has no records, so `Expr.isValue` has no
  record-literal or field-read case; the compiler's predicate does.
- Exhaustiveness is per column (§5.5). Top-level unreachable branches are an error (§5.5,
  "Unreachable top-level branches").
- Linearity: a declared `linear` ADT; a type that contains one structurally, not through an arrow
  (§5.8); a type variable with or without `where linear`; exactly one use per binder on every path;
  a bare non-final `do` statement is a discard, not a use; **a lambda may not capture a linear
  value** (§5.8, Borrowing: "a captured linear value, owned or borrowed, is still rejected").

## 5. Theorems

Each theorem is stated over the model's typing judgment and a small-step semantics.

- **T1 Type safety.** A well-typed closed program either steps, is a value, is stuck on a
  non-exhaustive match (the `sprout_abort_match` v0 codegen emits), or is stuck on a call of a
  function value with a count other than its arity (spec §5.3: types do not carry arity, so
  the compiler checks it at run time). Progress and preservation are proved for a typed term
  (`HasTypeR.progress`, `HasTypeR.preserve`, `RtSafety.lean`). For a program the proved statement
  is narrower (`runProgram_safe`, `T1.lean`): a program `checkProgram {}` accepts, with surface
  terms (`Program.Surf`), no `@` names (`Program.NoAt`) and no `fn` or `let` named `print_str` of
  its own (`Program.declaresPrint`), has a run that never ends `wrong`. It says nothing of the type
  of `main`'s value. A user `print_str` is excluded; see §9 2d-5c.
- **T2 Inference soundness.** If the model's algorithm returns a type, the declarative judgment
  derives it. The judgment encodes rules 15 and 16, which the spec states as an algorithm ("first
  use commits"); writing them declaratively is part of the work and may show gaps in the text.
  T2 serves G3: it makes the model's accepts trustworthy, so an accept-side disagreement points at
  the compiler or the spec. It says nothing about the spec unless the judgment rejects what the
  spec rejects, so the judgment lands with proofs that it does (§9 1b). It covers the rules
  `checkProgram {}` runs (`localLetMono`, the program's own table); its effect half is rewritten
  when stage 4 adds effect variables.
- **T3 Effect soundness, outside the variable channel.** A term typed pure, from which no function
  with an effect variable in its signature is reachable through calls, takes no `print_str` step.
  Direct callees are not enough: a pure `f` may call `g : … !{e}` at purity, and `g` may print.
  Includes rule 8's directional comparison and peer joins. Not claimed: anything about effect
  variables, which the model does not have before stage 4 (§2 non-goals).
- **T4 Exhaustiveness.** A full usefulness check is correct: a match it accepts never gets stuck.
  The per-column rule is stated as its own function, and the model describes exactly what it
  accepts that the full check rejects. `(true, true) | (false, false)` is one case (spec §5.5);
  `type-system-review-2026-08-13.md` F9 lists more. `full_sound`: a match `full` accepts leaves no
  value unmatched. `full_covers`: the per-column rule accepts whatever `full` accepts, for every
  table `checkTypes` builds, and for its covariant variant (`Rules.variance` off). So `gap`
  (`covers && !full`) is exactly the difference.
- **T5 Linearity.** In a semantics that tags linear values, a well-typed program **that reaches a
  value** has used each linear value exactly once: never dropped, never used twice. Covers `where
  linear` bounds and binding groups. A program stuck on a match may have consumed some linear values
  and still hold others; the abort releases nothing. That is why the theorem covers only runs that
  reach a value.

No `sorry` merges. A theorem lands proved, or its statement waits on a branch. The gate (§7) fails
on any `sorry`, so a merged theorem is a proved one.

## 6. The oracle

```
generator ──► Sprout Core term ──┬──► Lean checker ──────────────► accept/reject
                                 └──► printer ──► .spr ──► --phase check ──► accept/reject/harness error
                                                                   compare ◄─┘
```

- **Generator.** Written in Lean, so one toolchain owns the term type, the printer and the
  checker. Plausible (§10) supplies generators and shrinking. Type-directed generation for
  accepting programs; mutation (duplicate a use, drop a use, capture in a lambda, swap a pure
  callee for an `!{IO}` one, remove a match arm, move an arm earlier) for rejecting ones.
- **Compiler side.** `--phase check` bundles and type-checks and prints `OK`
  (`docs/debugging.md` §Diagnostic Phases). No compiler change is needed.
- **Three verdicts, not two.** A failure prefixed `bundle:` (`stdlib/compiler/compiler.sprout`,
  `compile_phase_check_with_roots`'s `BundleErr` arm) means the printer wrote something the
  parser or bundler refused. That is a harness error, never a disagreement: it fails the run and
  points at the printer.
- **Disagreement.** The harness shrinks the program, writes it out, and fails. A human decides
  which side is wrong. A compiler bug becomes a `type_error/` or `run/` fixture. A model bug is
  fixed in Lean. A spec gap goes to `BACKLOG.md`.
- **Known gaps** go in an allowlist, one id, shape and reason per line, like `run/XFAIL`. Each id
  names a fixed witness program (`formal/SproutCore/Witnesses.lean`) that the run checks on both
  sides every time: a listed gap whose witness stops disagreeing fails the run so the list cannot
  rot, and a gap the random sample did not reach is not stale.
- **The exhaustiveness check's fallbacks.** `infer.sprout` accepts a column it cannot resolve
  (`coverage_gap_resolved`, `coverage_gap_adt`, `adt_gap`, `ctor_field_types`). Core reaches none
  of them, so none is allowlisted; the model's `covers` has no such case.
  - A column typed by a type variable (a written one too: the checker reads it as one) or an
    arrow: any pattern but `_` or a variable pins the column's type first, so the column holds
    only catch-alls, which cover it on both sides.
  - A type with no concrete head, or none in the constructor map (records, `Double`, `Char`,
    runtime types): Core has none of them, and the program declares every type it uses.
  - A constructor missing from the environment, or whose result does not unify with the column:
    each declared constructor is in both, and a pattern of another type is a mismatch first.
  - An empty constructor list: `type T =` does not parse, so the printer cannot reach it (the
    model rejects it, `ill-formed`).

  Stage 2a has no allowlist entries. `Bool`, `Unit` and tuples count for §5.5's unreachable-branch
  rule, in the spec and the model alike (a branch is unreachable after one earlier branch that
  covers the scrutinee on its own). A pattern binding a name twice (`dup-binder`) and a `fn`
  naming a parameter twice (`dup-param`, `_` excepted) are rejected on both sides (spec §5.5,
  §5.1), as is a `type` declaring a type parameter twice (`dup-param`, `_` excepted, spec §5.6;
  the model has no `exists`, so the rule's existential half is the compiler's alone). `_` is not a
  type: a field (`type T _ = | C (_)`) or a signature (`fn f(x: _) -> Int`) that writes it is
  rejected on both sides (spec §5.6; the compiler: "unknown type `_`"; the checker: `unbound-tyvar`
  in a field, `unknown-type` in a signature or annotation), by `fieldTy` and `elabTy` and by
  `Ty.elab`, which `Program.ctorFields` and every signature and annotation rule read through.
  Patterns, constructors and `match` have judgment rules (`PatOk`, `HasType.ctor`,
  `HasType.matchE` over `ArmsTy`; 2c-1), and the soundness proof T2 covers them (2c-4b), but a
  lambda takes one parameter in the model. An unknown type name in a signature is refused by the
  bundler, though §5.6 calls that position unvalidated, so the generator never writes one. It is
  a `BACKLOG.md` entry. Written types are kind-checked on both sides (spec §8.5.1): a field,
  signature, `let` or lambda annotation that applies a type to the wrong number of arguments is
  rejected.

  Variance shapes: spec §7 rule 8 reads each parameter's variance from the fields, and the compiler
  does the same (`stdlib/compiler/variance.sprout`), so the allowlist holds no `variance-*` entry
  and one that appears is a new disagreement. A mutation
  declares a type whose parameter sits under an arrow's parameter, or in a field of a second
  declared type (phantom, covariant or contravariant), and flows or joins two instantiations that
  differ only in a callback's effect. A disagreement is shaped `variance: <rest>` only when the
  model with every argument covariant (`Rules.variance` off) gives the compiler's verdict, so
  variance alone makes it; `<rest>` is the model's key on a model reject and the compiler's
  normalised message on a model accept (the compiler's invariance message, "`T`'s type argument
  must match exactly", normalises as the effect reason), so each message needs its own entry; there, both the
  message and the covariant model's key must be effect ones, so a compiler that reports another
  known gap first keeps that gap's shape. Any other
  disagreement in the same program keeps its plain shape. The covariant run happens only for a
  disagreement.

- **The per-column gap.** Spec §5.5 reads a match one column at a time, so a product whose columns
  are each covered but with some combination missing passes: `(true, true) | (false, false)` on
  `(Bool, Bool)`, `(Nothing, _) | (_, Nothing)` on `(Maybe Int, Maybe Int)`, and
  `Pr Nothing _ | Pr _ Nothing` on a two-field constructor
  (`formal/SproutCore/TestsUseful.lean` pins all three as `gap`). The compiler accepts them and
  aborts at run time with "non-exhaustive match". The model's checker follows the spec (`covers`),
  so the oracle sees no disagreement there. `full_covers` (§5, T4) says the full check never
  accepts what `covers` refuses.
- **The gap count and the referee** (`formal/SproutCore/FullMatch.lean`). The totals line counts
  the accepted programs whose match is in the per-column gap (`per-column gap g`); it is
  informational. An allowlist entry for `Unreachable match branch` applies only when the full
  check finds some arm of the shrunk program (or of the entry's witness) useless. The compiler's
  message gives the flagged arm's `line:col`, which the oracle does not map back to an arm, so
  the referee accepts a flag only on a program with exactly one match, and refuses otherwise. A
  fuel cut-off in either check is a harness error, never a count, an allow or a refusal.

## 7. Drift gate

- `just lean-model`: `lake build`, then fail on any `sorry`, and on any theorem whose axioms go
  beyond Lean's standard three (`propext`, `Classical.choice`, `Quot.sound`). The axiom check is
  an executable that walks every module in the package and collects the axioms of every theorem,
  so a theorem cannot escape it by sitting outside a hand-kept list. A `sorry` shows there as
  `sorryAx`, so the two checks agree.
- `just lean-oracle N`: N generated programs through both sides. Fixed seed in CI, so failures
  reproduce. A scheduled job runs a fresh seed.
- **Spec snapshot.** Every spec section a rule tag (§4) cites is copied into
  `formal/spec-snapshot/`, like `tests/golden/ir`. A tag citing a section that is not in the
  snapshot fails the gate (the heading number must match exactly: §5.6.1 is not covered by
  §5.6), so the list cannot fall behind the model. Any change to a snapshotted section fails the gate until the snapshot is refreshed in the same commit as the model change,
  or with a note that the model needs none. Rule numbers alone are not enough: §5.8 is
  unnumbered prose, rule 8 alone runs to 45 lines, and the retro's cause 1 was a premise change
  inside an existing rule, which adds no number.
- CI: a separate job, not part of `just test`, so a Lean breakage does not block compiler work
  until the model has proved its value. Promote it after stage 3.

## 8. Alternatives

- **More hand-written grid cells** (`gen_linear_grid.sh`). No new toolchain. But a human still
  writes each expected verdict, and only for paths they thought of — §1's problem, unchanged.
- **Compiler against itself** (stage-1 vs stage-2 checker). Catches a miscompiled checker. Both
  sides run the same rules, so a rule the code gets wrong is wrong on both sides. Does not touch
  failure 1 or 2.
- **Oracle without proofs.** A Lean (or Sprout) reference checker and the oracle, no theorems.
  Cedar's numbers say this finds most bugs. It loses failure 1: a reference checker that follows a
  wrong rule agrees with a compiler that follows it too. The stages below build the checker and
  oracle before the proofs in each area, so this is the first half of every stage anyway.

## 9. Stages

1. **Toolchain, HM and the effect order.** Pin Lean (§10). Types, terms, inference, T2, the
   printer, the oracle. Effects as pure < `IO` only; the effect-variable point comes in stage 4.
   Needed now, since the compiler enforces rule 8 on every program and `print_str` is `!{IO}`.
   Exit: oracle green in CI.
   - **1a (landed): everything but T2.** `formal/SproutCore/` holds the stage-1 fragment: Int, Bool,
     String, Unit, tuples and effect-carrying arrows; lambdas, application, local `let`, `if`, `!`,
     `do` blocks and `print_str`; top-level `fn` (annotated or not), `let` and mutually recursive
     groups; `main`. The checker follows the spec, one `-- spec §…` tag per rule. The printer,
     the Plausible generator with mutations, the shrinker and the `sprout-oracle` executable are in;
     so are the three recipes, the spec snapshot and the `lean` CI job (`docs/gates.md` §Lean
     model). No theorems, so the `sorry` count is 0. The `lean` CI job passes on Linux.
     The generator also builds `() -> T` arrows (a zero-parameter `fn`, spec §7 rule 9), n-ary
     arrows, a `fn` returning an arrow, and an `if` joining arrows of different stored arity.
     Review found two model bugs there, both now `#guard` regressions in `Tests.lean`: a
     zero-parameter `fn` returning an arrow lost its `()` arrow, and a join that rejected arrows whose
     stored arity differs (a result variable solved to an arrow later).
     The oracle's findings are in `formal/oracle/ALLOWLIST`, each with a witness: one compiler gap
     (an effectful `let` right-hand side, spec §5.2.1, already scheduled in `try-propagate-v0.md`),
     and four findings since closed with their allowlist entries. The spec did not state the
     compiler's value restriction on a top-level `let`; §5.2 now does, and the model follows it.
     A top-level `let` calling a non-generalised pure function value was rejected as impure, the
     same value passed to an `!{IO}` slot was read back as IO at its other uses, and a peer join
     of a nested join with an `!{IO}` function was order-dependent. A top-level `let`'s type is
     read at its floor (`run/effect_nongen_let_ok.spr`), and a join no longer depends on branch
     order (`run/effect_peer_join_nested_order_ok.spr`). The open spec gaps and compiler bugs are
     `BACKLOG.md` entries.
   - **1b (landed): T2**, inference soundness, and the axiom check of §7. One PR per step, in this
     order:
     - ~~**Judgment.**~~ Landed. `formal/SproutCore/Judgment.lean` is an inductive `HasType` over
       solved types (no metavariables; a scheme is `∀n.` over `.gen`; a written variable is
       rigid), one rule per construct, effect subsumption only where rule 8 puts it. The program
       level is existential: some partition into groups and some order, each group typed
       monomorphically and then generalised (rule 16). That is weaker than rule 16's *minimal*
       groups, and the plan's rejects (a `let` in a group or reading itself) stay outside it, since they
       only remove accepts.
       `JudgmentLemmas.lean` and `JudgmentExamples.lean` prove it **rejects** the spec's own bad
       examples (rule 15's three, a generalised local `let`, `() -> T` against `Unit -> T`, an
       `!{IO}` value in a pure slot), each with an accepted twin and the checker's verdict on
       both. Rule 15's `x + 1` example needs `+`, which Core lacks, so `fn f(x: a) -> Int = x`
       stands in. A signature's `!{IO}` on a function-typed result (rule 9) goes on that
       result's innermost arrow and leaves the function pure: `Ty.retSig` and `Ty.attachIO`
       (`Check.lean`) put it there on the written type, before `elabTy` reads it, and `RetTy`
       (`writtenInner`) says the same. `Tests.lean` and `okRetIO` guard it.
     - ~~**Provable checker.**~~ Landed. `SproutCore/Check.lean` is total: structural recursion
       or a fuel argument (a reader of the checker's monad, not in `CState`, which `try` rolls
       back) for `shallow`, `zonk`, `flow`, `joinTy` and `peel`; arrows have one canonical form;
       `CheckFuel.lean` proves `checkProgram_fuel_mono` (more fuel never changes a verdict);
       `CheckWF.lean` proves the invariants (`CState.WF`, `Env.WF`, `Expr.Src`), their
       preservation by every state-touching function, and `Ty.Canon`. Running out of fuel is
       never a verdict: `expectBool` passes it through, the oracle and `Tests.lean` report it as
       a harness error, `test-lean-oracle` plants it, and the oracle's per-program verdicts were
       diffed before and after, not its counts. The axiom check is `formal/AxiomCheck.lean`
       (§7). The plan code reads arrays by total functions; where `checkPlan` picks a node or an
       edge list, an index out of range is an `internal` rejection, not a default node. 3b proved
       the index invariants (`PlanInv.lean`). `runPlan` has no index guard.
     - ~~**3a.**~~ Landed. `infer_sound_run` (`formal/SproutCore/InferSound.lean`): a successful
       `infer rules env e` from a well-formed, named-free state and environment, on a source
       expression, gives a type and effect that every grounding `θ` solving the final state turns
       into `HasType (Env.app θ env) e (Ty.app θ t) ε`. The state stays well formed and
       named-free and the type is named-free. It was stated at `rules := {}` until 2c-4b. The
       layers: `Subst.lean` (`Ty.app`, `Solves`), `Ext` (`CheckWF.lean`), `FlowsLemmas.lean` and
       `FlowSound.lean` (the curried-level bridge, then `flow`, `joinTy`, `peel`, `expectBool`),
       `InferHelpers.lean`, `SolvesExists.lean` (a well-formed, named-free state has a solving
       `θ`, so the quantifier is not empty).
       `infer_sound_exists` combines the two: an accepted expression has some `θ` with a
       `HasType` derivation. No counterexample: every case derives. `Ty.app` keeps a `.named`,
       which has no solved grounding, so two distinct written names never ground alike. The side
       conditions were `CState.NF` and `Env.NF` of the start state and environment (3b proved
       them for `{}` and for every environment `runPlan` builds), `Expr.Surf` on every lambda
       annotation, and `rules.localLetMono = true`; 2c-4b added `rules.tab.WF`.
     - ~~**3b.**~~ Landed. `checkProgram_sound` (`formal/SproutCore/ProgramSound.lean`):
       `p.Surf → checkProgram {} p fuel = .ok () → p.Typed`. `p.Surf` says every written type of
       a `fn` signature or a top-level `let` annotation is a surface type (`Ty.surf`: no `.mv`,
       `.skolem`, `.gen`; the parser builds none) and every term is a surface term (`Expr.Surf`);
       `Expr.Src` followed until 2c-4b. No counterexample beyond the one below: every case
       derives. The layers: `PlanInv.lean` (`checkPlan` gives edges of the right size, `p.nodes`,
       the `main`s, and a group order that is a permutation; it proves the Warshall loop computes
       the transitive closure),
       `Ground.lean` (a grounding that sends each unsolved metavariable to its own fresh skolem makes
       `generalize`'s scheme `Generalises`; the bound `B` is picked after the run from the finitely
       many zonked types, so no skolem-range invariant on the state; closed environments do not
       depend on the grounding), `LetSound.lean` (`GroupTy.letG`), `FnSound.lean` (`GroupTy.fnG`,
       one `FnWit` per member in reverse member order, since `groupEnv` and `out` are consed),
       `ProgramSound.lean` (the `Groups` walk and `MainOk`). Three changes outside the proofs:
       `Ty`'s derived `BEq` is an opaque constant (a nested inductive), so `Syntax.lean` now
       writes it out and proves it lawful, which `genSlot` and the `main` signature test need;
       `preludeEnv` holds `print_str` as `.fnPoly 1 0 …`, so `Env.app` gives `Ctx.prelude` (the
       oracle's verdict dumps are byte-identical; a call of `print_str` with two or more
       arguments now rejects with key `arity`, not `mismatch`); and the judgment: `Ty.elab`
       refused an `!{IO}` arrow whose elaborated result is an arrow, but the checker and the
       compiler accept `let f : a -> a !{IO} = \(h: Int -> Int) -> h`, where the initialiser makes
       `a` an arrow. Spec §7 rule 9 is a rule about spelling, so `Ty.elab` now refuses on the
       written result (`okLetAnnIO_typed` is the regression test), and `Check.elabTy` tests the
       written result too, so the two agree for every map, with no premise on the map. A `fn`
       signature reads the same way: `Check.FnInfo.build` and `RetTy` (`written`,
       `writtenInner`) split on the written result. Stage 1b is complete.
     Prior art: Algorithm W's soundness in Isabelle (Naraschewski and Nipkow, JAR 1999 [10]). Its
     hard part was the fresh-variable invariant, which is what the well-formedness invariants are
     for.
   - **1c (landed): inferred rows.** A `fn` with no return type has the row its body performs
     (spec §7 rule 8, `docs/effect-handlers-v0.md` §6.13), on the two effects `pure` and `IO`.
     `Judgment.RetTy.omitted` takes the effect as a free choice. The checker finds the least one:
     `FnInfo.eo` holds the effect assumed for an omitted return type, `Check.groupEffs` iterates
     `Check.probeAt` (the bodies' effects, from a state it restores) until the effects stop
     growing, and `Check.inferFnGroupFix` runs `inferFnGroup` once on the result, so a wrong probe
     can only reject. `CheckFuel.lean` (`inferFnGroupFix_le`), `CheckWF.lean` (`groupEffs_wp`,
     `inferFnGroupFix_wp`: the probe leaves the state as it was) and `FnSound.lean`
     (`inferFnGroupFix_sound`) carry the proofs. No theorem about the fixpoint is stated: the
     check at the end makes it unnecessary for soundness. The generator omits the return type of
     an `IO` function, and `Tests.lean` pins `helper`, a pure caller of it, and a mutually
     recursive pair whose row arrives through the second member.
2. **ADTs and match.** T1, T4, the unreachable-branch rule. Exit: the per-column gap and the
   fallbacks are written up in this doc.
   Core gains `type` declarations (parameters, positional fields, recursive and mutually
   recursive; not `linear`, records, `wrap` or existentials), the type `.adt n args`, saturated
   constructor calls, a nullary constructor as a value and a bare one as a function value (§5.3),
   and `match` with `_`, variable, Int, Bool, String, `()`, tuple and nested constructor patterns.
   The checker follows the spec: exhaustiveness per column, as §5.5 words it, and §5.5's
   unreachable-branch cases. One PR per step:
   - **2a: checker and oracle.** Syntax, checker, printer, generator (with the "remove an arm" and
     "move an arm earlier" mutations), shrinker. Each compiler fallback the oracle reaches is an
     allowlist entry with a witness or a `BACKLOG.md` entry. `checkProgram_fuel_mono` covers the new
     code. T2 covered programs without ADTs until 2c-4b; the well-formedness invariants
     (`infer_wp`, `Expr.Src`) still do.
     One judgment rule lands early: `Flows.adt` (a type argument flows by its parameter's
     variance, spec §7 rule 8), so the soundness of `flow` and `joinTy` stays a lemma over all
     types. The variances are read from the fields (`Program.variance` in the judgment,
     `withVariance` in the checker, each from the spec text) and reach `Flows` as a table `V`. A
     type neither table holds reads as invariant, so T2 over ADT-free programs took the empty
     `Table` (all-`inv`, `Table.variance_empty`), which no derivation of such a program reads.
     Landed. Half the programs declare 1-3 types (recursive, mutual, now and then uninhabited);
     values come from constructor calls, nullary constructors and bare constructors in slots; a
     `match` on any non-arrow type takes full, partial-plus-catch-all, split and diagonal pattern
     sets. Every written type, in a field, a signature or an annotation, names a declared type
     applied to its parameter count (spec §8.5.1's kind rules; Core has no higher kinds).
     Mutations: remove, move earlier or repeat an arm, a pattern or call of the wrong arity,
     an ill-formed field, a type applied to the wrong number of arguments in a signature or an
     annotation. About 54% of programs are accepted. Findings and fallbacks: §6.
   - **2b: T4.** Typed values. A full usefulness check (Maranget's `U_rec` [11], no or-patterns):
     if it accepts, every value of the column types matches a row. Maranget's proof assumes no
     type is empty [11, 12]; Sprout accepts `type T = | C(T)`, which has no values. The direction
     T4 needs, an accepted match leaves no value unmatched, does not use that assumption; its
     converse does. Three PRs:
     - ~~**2b-1.**~~ Landed. `Value.lean` (`Val`, `ValTy`, `Pat.matches`, `PatTy`), `Useful.lean`
       (`useful`, `full`, `gap`; `useful_false_sound`, `full_sound`) and `TestsUseful.lean` (the
       gap witnesses `(true, true) | (false, false)`, `(Nothing, _) | (_, Nothing)`).
     - ~~**2b-2.**~~ Landed. `Covers.lean`: `full_covers` (`full` implies `covers`, under
       `Table.CtorsNe`, which `checkTypes_ctorsNe` gives: on a type with no constructor `complete`
       holds vacuously and `full` accepts what `covers` refuses), so the per-column rule accepts
       whatever the full check accepts; `covers_one_sound` (a pattern that covers its type alone
       matches every value of it) and `unreachable_useless` (every value of the type that a
       flagged branch matches, some earlier branch matches; a claim about values, not `useful`).
       The gap, a decidable predicate, is written up in §6. `Pat` gets a written-out, lawful
       `BEq`, as `Ty` has, because the derived one is opaque to proofs.
     - ~~**2b-3.**~~ Landed. `Rules.fullMatch`, an off-by-default hook in the checker's `match`
       case, filled from `FullMatch.lean` (`gapCheck`, `uselessCheck`; `inGap`, `hasUselessArm`).
       The oracle's totals count the accepted programs in the per-column gap, and a referee
       allows an allowlist entry for `model-accepts/compiler-rejects: Unreachable match branch`
       only on a shrunk program with exactly one match, where the full check finds some arm
       useless (the flag's `line:col` is not mapped to an arm). Self-test:
       `--plant compiler-unreachable`, with witnesses `useless-arm`, `all-useful-arms` and
       `two-matches`. Stage 2b is complete.
   - **2c: T2 over ADTs and match.** Judgment rules for constructors, patterns and `match`, then
     the proof that a program the checker accepts has a derivation. Five PRs:
     - ~~**2c-1.**~~ Landed. The judgment takes the program's `Table` (`Program.table`) where it
       took the variances; `Flows` still takes a `VTab`, read at `Table.variance`, and
       `Table.variance_empty` ties the old all-`inv` table to `{}`, at which every T2 theorem was
       then stated. `Ty.elab` checks kinds against the table (spec §5.6, §8.5.1). New rules:
       `HasType.ctor`, `PatOk` (directional, as `checkPat`), `HasType.matchE` over the fold
       `ArmsTy` (as `inferArms`; `covers` and `unreachableAt` are premises, so the rule rests on
       2b's lemmas, not on independence), and the constructor half of `ArityOk`.
       `Program.table_variance` is `p.table.variance = p.variance`. Examples: seven accepts (three
       of them controls) and six proved rejects in `JudgmentExamples.lean`. `Expr.Surf` and
       `Decl.Surf` still excluded ADTs, so T2 was unchanged.
     - ~~**2c-2.**~~ Landed. `checkTypes_table` (`TableBridge.lean`): `checkTypes p = .ok tab →
       tab = p.table`. A field is read alike on both sides (`fieldTys_elab`); the marks agree
       under `Marks.toPair` (`genMarks_fieldTy`), so a checker pass is a judgment pass
       (`Program.step_conv`); `MarkTab.fix` with its fuel and early exit is `2 × parameters`
       passes (`fixG_eq_iterN`), as `Program.marksFrom` is. It rests on distinct type parameters
       (`type T a a` is rejected, spec §5.6); that `_` is not a type is in `Ty.elab` and
       `fieldTy`, not a premise.
     - ~~**2c-3.**~~ Landed (`TableWF.lean`, below `InferSound`; `Ty.SkLt` moved there from
       `Ground.lean`). `Table.WF`: each type has a constructor, each field is a `Ty.Field`
       (`gen`s below the parameter count, named-free, canonical, skolem-free), constructors and
       types point at each other with one parameter count, each type has one variance per
       parameter. `checkTypes_wf`, `Table.WF.covariant`. `instantiate_field_leaf` (fresh
       variables only: an arbitrary arrow breaks canon), `infer_ctor_wf`, `bindPat_wf`/`_nf`,
       `elabTy_nf`. Its pattern and `match` lemmas (`checkPat_wf`, `inferArms_wf`, `matchE_wf`)
       gave way to 2c-4a's `_sound` versions, which prove the same and the judgment. `Src` and
       `Surf` are unchanged.
     - ~~**2c-4a.**~~ Landed (`MatchSound.lean`, below `InferSound`; `Src`, `Surf` and
       `infer_sound` unchanged). `InferOkAt` (`infer_sound`'s conclusion without the `Src` and
       `Surf` premises), `Table.WF.empty`, `Ty.app_of_field`, `infer_ctor_sound`,
       `ctorArity_good` and `arityOk_full`, `checkPat_sound` (`PatOk` at every solving `θ`,
       distinct binder names), `inferArms_sound` (`ArmsTy`), `matchE_sound` (`HasType.matchE`).
       Grounding stability: `covers` and `unreachableAt` run on the zonked scrutinee type `st`,
       whose unbound metavariables the judgment grounds. Every pattern fits `st` (`Pat.Fits`: the
       shape of the pattern is one `st` has; `fits_of_patOk`, and `fits_zonk`, where
       `exists_solves_with` grounds a metavariable to a type the pattern refuses), and then both
       checks agree at `st` and `Ty.app θ st` (`covers_ref`, `unreachableAt_ref`; `CtorsNe` for a
       leading catch-all). The arrow gap (`Ty.app` merges arrows through `mkArr`, `instTy` does
       not) is a relation, `Ty.Ref`: an arrow refines to any arrow, and the checks never look
       inside one.
     - ~~**2c-4b.**~~ Landed. T2 covers type declarations, constructors and `match`:
       `Ty.surf`, `Expr.Surf` (with `Expr.SurfArms`) and `Decl.Surf` admit them, and
       `elabTy_elab` has a real `.adt` case. `infer_sound` and its helpers (and `infer_sound_run`/
       `_exists`, `checkBody_sound`) drop the `Src` premise and take `rules.tab.WF`; the `.ctor`
       and `.matchE` cases call `infer_ctor_sound` and `matchE_sound`, the `.app` case
       `arityOk_full` (`arityOk_of_good` is gone), and `inferArms_ok` gives the branch bodies'
       `InferOkAt` by recursion on the arms. `FnSound.lean`, `LetSound.lean` and
       `ProgramSound.lean` take any `rules` with that premise instead of fixing the table to
       `{}`. `checkProgram_sound` runs at `p.table`: `checkTypes_table` gives `tab = p.table`,
       `checkTypes_wf` `tab.WF`, and `checkTypes_fieldsOk` (`TableBridge.lean`, from
       `checkTypes_inv` and `Program.ctorFields_of_fieldTys`) `p.FieldsOk`. `Expr.src_of_surf` and
       its siblings, the four `_of_surf` "no types" lemmas and 2c-4a's `Table.WF.empty`, which
       nothing used, are deleted. `Expr.Src` stays the ADT-free premise of `infer_wp`. Stage 2c
       is complete.
   - **2d: T1.** A small-step semantics for Core, with progress and preservation. The checker's
     per-column rule lets a run get stuck on a match; the full check of 2b rules it out. CakeML's
     type soundness also keeps a failed match as an allowed outcome [15]. Spec §7 rule 8 now reads
     variance from the fields and the model follows it, so an effect carried through a
     contravariant parameter (`covField`) is rejected and is no obstacle to T1 or T3.
     A function value applied to a count other than its run-time arity aborts (spec §5.3), and
     types do not carry that arity: `mkArr` flattens, so `\x -> \y -> e` and a two-parameter
     `fn` have one type, and `Peel` types both `f(a, b)` and `f(a)`. T1 allows this abort too.
     The semantics runs on `Expr`. A pass renames each free top-level name `g` to `@g`, which no
     binder may take (`Program.NoAt`), so the values substitution inserts are closed and
     nothing is captured (a local may shadow a top-level `fn`). The runtime typing drops `ArityOk` (substituting a
     named `fn` into a callee position must stay typed), `covers` and `unreachableAt` (T1 allows
     a stuck match), and adds one subsumption rule. One PR per step:
     - ~~**2d-1: variance soundness.**~~ Landed. A flow between two instances of a declared type
       gives a flow between each constructor field at those instances. It checks the variances
       `checkTypes` reads from the fields (`withVariance`; `p.table`'s, by `checkTypes_table`),
       so it came before the rest: `checkTypes_flows_field` (`VarianceSound.lean`), with the
       type's parameter count as its one premise. It needed
       two facts `TableBridge.lean` lacked: the final marks are a fixed point of one pass
       (`MarkTab.final_fixed`), and no declared parameter is left unmarked (`MarkTab.final_set`).
     - ~~**2d-2: semantics.**~~ Landed (`Eval.lean`, tests in `TestsEval.lean`). `Expr.resolve`
       renames; `Expr.isVal` and `Expr.arity?` read the run-time environment (`RtEnv`: the
       table, the `fn`s, the computed `let`s). The step is a function, `Expr.step`, since the
       semantics is deterministic: call by value in spec §6's order, a `print_str` step labelled
       with its output, and `stuckMatch` and `stuckArity` as results beside `wrong`. A `fn` call
       substitutes all parameters at once, a repeated `_` last-wins as `bindParams` binds.
       `runProgram` runs the `let`s in the checker's group order, then `main`. Each test program
       is accepted by the checker and runs as expected; none ends `wrong`. T1 (§5) and spec §6
       rule 1 and §5.3 are restated: the spec said too many arguments to a function value is a
       type error, and also that a mismatch in either direction aborts. The compiler accepts
       `f(1, 2)` on `\x -> \y -> …` and aborts, and rejects more arguments than the type's
       arrows take. A §6 snapshot joins `formal/spec-snapshot/`. Sprout source cannot name
       anything `@…`, but `Expr` can, and a binder `@g` would capture a renamed `g`:
       `Program.NoAt` rules that out, a premise of T1.
     - ~~**2d-3: program premises.**~~ Landed. `Program.Typed` allows duplicate names, any
       number of `main`s and any group order. `checkProgram_plan_sound` (`ProgramSound.lean`)
       gives what the checker checks: `Plan.Inv` gains unique `fn` and `let` names
       (`names_nodup`), at most one `main` (`mains_le`) and no `fn` or `let` named `main` beside
       it (`main_fresh`; spec §5.1). The checker had accepted `let main = 1` beside `main`,
       which the compiler rejects; it rejects it now. `GroupsAlong` (`Judgment.lean`) types the
       groups in the checker's order, `Plan.declGroups`. Inside a `fn` group that order is
       reversed, as `runPlan` types it; a `let` group has one member, and the run reads `fn`s
       by name. `checkProgram_sound` follows from it. The checker accepts a user `print_str`,
       which shadows the prelude's; the semantics follows (`RtEnv.isPrint`).
     - ~~**2d-4: runtime typing.**~~ Landed, in three PRs:
       - ~~**2d-4a: type lemmas.**~~ Landed (`FlowsTrans.lean`, `SkolemSubst.lean`).
         `Flows.trans` (induction on the size of the middle type: a parameter and a contravariant
         argument reverse direction; no `Solved` premise), the inversions of `Flows`, `Peel`
         through a flow (`Peel.of_flows`; both types `Solved`, `b` for the `rest` case's `mkArr`),
         and `Ty.skSubst`, which keeps a type `Solved` and preserves `Flows` and `Peel`.
       - ~~**2d-4b: run-time judgment.**~~ Landed (`RtTyping.lean`). `HasTypeR` is `HasType`
         without `ArityOk`, `covers` and `unreachableAt`, plus `sub`: any term (not only a value)
         may be used at a wider type and a larger effect, since a reduct is typed at its own,
         narrower type. `HasType.toR` embeds the source judgment. Contexts compare by
         `LookupLe Γ Γ' x y`: every instance of `Γ`'s binding of `x` is one of `Γ'`'s binding of
         `y`. `HasTypeR.rename` types `e.subst σ`
         for a `σ` that only renames, under `Expr.BindOk P`: every binder satisfies `P` and every
         target of `σ` fails it, so no binder captures a target. `HasTypeR.weaken` is the case
         `σ = []`, with no condition on binders. `HasTypeR.resolve` is the case `Expr.resolve`
         (`RenOk`), under `Expr.BindNoAt`: no binder starts with `@`, so a binder `@g` cannot
         capture; variables may, so resolved terms qualify. `HasTypeR.resolve_noAt` takes
         `Expr.NoAt`. Regularity, `HasTypeR.solved`, takes `T.WF` (`checkTypes_wf`) and `CtxOk Γ`
         (every binding of the context solved); that a program's top-level context is `CtxOk` is
         left to 2d-5.
       - ~~**2d-4c: value and skolem substitution.**~~ Landed (`RtSubst.lean`). The order 2d-5
         uses is resolve, then skolem substitution, then value substitution: `resolve` runs on the
         source body at skolems (`entryIn_le_entryOut` applies there), the run-time context `Γg`
         is then closed, so skolem substitution leaves it alone, and the arguments go in last.
         `HasTypeR.skSubst` takes a derivation at skolems to one at solved types, through every
         rule, in a `CtxOk` context (`Ctx.skSubst` substitutes scheme bodies too; `Peel.skSubst`
         needs a solved callee); a constructor's fields have no skolem, so `PatOk` and `ctor`
         instantiate at the substituted arguments. `Ctx.Closed` (every binding a skolem-free
         scheme) and `HasTypeR.skSubst_closed` return to `Γg` under the substituted parameters.
         `SubOk` is the invariant of `Expr.subst` of closed values: a mapped name's value is pure
         at each type the name is used at, in `Γg`, and `Γg` holds only names the binder
         predicate rejects. `HasTypeR.subst` is the typing under it, `Expr.bindOk_subst` says a
         reduct keeps `Expr.BindNoAt`, `HasTypeR.subst1` is `lam`, `let` and `do` `let`, and
         `HasTypeR.substParams` is a call of a `fn` (last name wins on both sides). Resolved
         terms hold `@g` variables and fail `Expr.NoAt`, so the premise on run-time terms is
         `Expr.BindNoAt`; `Program.NoAt` provides it at the source.
     - ~~**2d-5: progress and preservation, and T1 for a program.**~~ Landed, in three PRs:
       - ~~**2d-5a: term-level lemmas.**~~ Landed (`RtInversion.lean`). `Expr.step_val_iff`: a
         step is `val` exactly on `Expr.isVal` terms. One inversion lemma per rule through a chain
         of `sub` (`HasTypeR.inv_var`, `inv_app`, …), and `inv_ctorApp` for a constructor applied
         to its fields. Canonical forms: `canon_bool` and `canon_str` (premise `ValVarsArr E Γ`:
         a `fn` or `print_str` variable is bound at arrow instances) and `canon_fun` (a callee
         value has an arity). `HasTypeR.val_pure`: a value typed at any effect is typed pure;
         `P(1, 2)` through a `sub`'d constructor arrow gets `io`, kept as an example. For a
         `match`: `ArmsTyR.arm_inv` types each branch alone, `PatOk.bind_typed` types the values
         `Pat.bind` binds (a constructor's fields flow by `Table.FieldsFlow`, which
         `checkTypes_fieldsFlow` takes from `checkTypes_flows_field`), `Pat.bind_bindOk` keeps
         binders, and `HasTypeR.substPat` types the branch body with the values in (a pattern
         binds each name once, so `bindParams`' last-wins and `lookup`'s first-wins agree).
       - ~~**2d-5b: progress and preservation under `RtEnv.Ok`.**~~ Landed (`RtSafety.lean`).
         `RtEnv.Ok T Γ E`: `E.tab = T`, with `T.WF` and `T.FieldsFlow`; `Γ.Closed` (it gives
         `CtxOk Γ`), keyed by `@` names; a `fn` binding is an `E.fns` entry whose body is typed at
         the scheme's skolem instance (`FnBodyOk`) or the prelude's `print_str`; a `val` binding is
         a computed `let` of `E`, its value pure at the scheme's skolem instance
         (`Generalises`). `ValVarsArr E Γ` is derived.
         `HasTypeR.progress`: a typed term's step is not `wrong`. `HasTypeR.preserve`: a step
         keeps type, effect and `Expr.BindNoAt`, the reduct's narrower type widened back by `sub`.
         Both are recursion on the term with 2d-5a's inversions. A call is `RtEnv.Ok.apply_typed`:
         a `fn` body is typed at skolems, so a skolem substitution that sends the scheme's skolems
         to the callee's instance (`exists_skSubst_of_nodup`, `HasTypeR.skSubst_closed`) moves it
         there, then the arguments go in (`HasTypeR.substParams`); `Peel.of_flows_mkArr` fixes the
         slots. `runAcc_typed`: a run of a typed term never ends `wrong`, and a value it ends in
         is typed at the term's type and effect; 2d-5c stores a `let`'s value with it.
         `RtEnv.Ok.cons_val` and `RtEnv.Ok.append_fns` extend the invariant as `runLets` and
         `GroupTy.fnG` extend `E` and `Γ`. One fixed state: how it grows is 2d-5c.
       - ~~**2d-5c: T1 for a program.**~~ Landed (`T1.lean`). `runProgram_safe`: if
         `checkProgram {}` accepts `p`, `p.Surf`, `p.NoAt` and `p.declaresPrint = false`, then
         `(runProgram p fuel).1 ≠ .wrong` for every fuel. It follows the run: `RunInv pl T Γ E
         done` is the state after some groups, `RtEnv.Ok T Γ.at E` (`Ctx.at` reads every key as
         `@key`) with the keys of `Γ` (`print_str`, the nodes already run) and the computed
         `let`s. `FnWit.bodyOk` types a member's resolved body from `MemberOk`
         (`HasTypeR.resolve_params`; the monomorphic entries are covered by the generalised ones,
         `LookupLe.map_append`), `RunInv.fnGroup` extends the state by `RtEnv.Ok.append_fns`,
         `RunInv.letGroup` by `run_typed` and `RtEnv.Ok.cons_val`, `runLets_groups` follows the
         groups by induction (`GroupTy` inverted: a `let` group is one node, a `fn` group is
         `fn` nodes, which `runLets` skips), and `RunInv.main` runs `main`. Unique names
         (`names_nodup`) give the run-time `fn` lookup and fresh keys. A kernel-checked example
         (`T1Examples.lean`) closes the `Bool` premises with `decide +kernel`.
         Not covered: a user `print_str` shadows the prelude's (`RtEnv.isPrint`), so a term typed
         against the prelude's would run the user's; only the checker's dependency order
         (`orderGroups`) prevents it, and `Plan.Inv` does not state that order. T1 excludes it by
         `declaresPrint = false`, which keeps the prelude entry in every `Γ`. Lifting it needs the
         order in `Plan.Inv` and `RenOk`/`weaken` relative to a term's free variables (BACKLOG).
     - **2d-6:** under the full check of 2b no run is stuck on a match.
   Prior art: an Agda proof of `U_rec`'s correctness and termination, with non-emptiness as a
   module parameter [12]; a Rocq-verified Maranget-style match compiler with sound exhaustiveness
   checking [13]; CakeML's HOL4 checker, which reads constructor sets from the patterns, not the
   types [14]. No Lean formalisation of usefulness was found.
3. **Linearity.** T5 over linear ADTs, containment, `where linear`, binding groups, top-level
   `let`, lambda capture, discards. Exit: every grid cell Core can express is generated and
   agrees. That is about half the grid: the `inst`, `instb`, `method`, `mbound`, `ext` and `exist`
   rows and the `mode`, `lend`, `comp` and `wild` columns need classes, externs, existentials,
   borrowing or `<-`. The exact list is written here when the stage starts.
4. **Effect variables.** Rule 9's singleton limit, bounds on variables, rigid declared variables
   (spec §7 rule 8), T3 over the variable channel, which the spec closes for unannotated
   declarations (`docs/effect-handlers-v0.md` §6.13).
4b. **Effect labels**, after stage 4. Core gains `effect` declarations and a perform, `Eff`
   becomes a sorted label list without duplicates (a `Row` module, since there is no Mathlib),
   and join, meet and `le` become union, intersection and inclusion. T3 generalises to "a term
   typed with row `E` performs only labels in `E`". The compiler has labels from S3 of
   `docs/effect-handlers-v0.md`; the model follows after variables, so it models labels once.
5. **Later, each its own decision:** single-parameter classes (the retro's instance-head bug lives
   here), externs, `<-`, records, borrowing, existentials.

## 10. Toolchain

- Lean is not in the mise registry (checked 2026-11-17). It comes through mise's `github:`
  backend instead, which keeps AGENTS.md's "tools via mise" rule; elan is not needed. It installs
  `lean` and `lake`, Lake fetches Plausible from git and builds a native executable; checked on
  macOS arm64 and on CI's Linux x86_64.
- **Not in `mise.toml`.** The release ships its own `clang` 23 without system headers. Listed in
  `mise.toml`, it went on every job's PATH, shadowed the real `clang` on the macOS runner, and
  broke the runtime build (`stdio.h` not found). The justfile's `lake` variable runs
  `mise exec github:leanprover/lean4@4.35.0 -- lake`, so Lean is on PATH only for that command.
- Pin an exact release, not the newest: v4.36.0 came out 2026-11-16, v4.35.0 on 2026-10-12
  (Cedar pins v4.35.0).
- No Mathlib unless a proof needs it. It is large and slows CI. Plausible
  (`leanprover-community/plausible`) gives generators and shrinking without it; it is
  community-maintained, not part of Lean. Its `plausible` tactic closes a goal with `sorry`
  (checked), so it belongs in tests and the oracle, never in `formal/`'s proof modules — the
  `sorry` count (§7) would see it.
- The model lives in `formal/` with its own `lakefile`. Nothing in `stdlib/` or `runtime/`
  depends on it.

## 11. Costs and risks

- **Upkeep.** Every rule change in a modelled section now has a Lean side. That is the point, but
  it slows spec changes there.
- **Model–spec gap.** A proof covers the model, not the spec text. The oracle and the snapshot
  gate are what tie them; without them the proofs are about a different language.
- **The oracle only sees the subset.** A bug reachable only through a class, an extern, a record
  or a module is invisible until stage 5. The `Ref` and `Vector` half of rule 8's variance is one:
  Core has no runtime types. The field half the oracle sees: the model reads variance from the
  fields as the spec does, and so does the compiler, so the oracle checks them against each other (§6).
  §1 puts the reach at 5 of the retro's 16 bugs.
- **Generator bias.** Random programs miss deep shapes. Mutating known-bad shapes is the
  mitigation.

## 12. Tests, docs and backlog

- **Tests.** `just test-lean-oracle`, as `test-review-gate` tests its gate: a planted model with
  one rule removed must produce a disagreement, and a planted printer bug must produce a harness
  error, not a disagreement.
- **Docs.** `docs/gates.md` gets an entry for both recipes when they land. No spec change. No
  Definition of Done change until the CI job is promoted (§7).
- **Backlog.** The retro's deferred T3 ("a review pass that writes linear misuse
  programs") is partly automated by stage 3, inside Core only; the entry stays for the rest. X3
  (compile the spec's `linear` examples) and C2 (one group-boundary check) are unaffected. One
  `BACKLOG.md` entry tracks the stages and links here.

## 13. Impact

No syntax, semantics, typing or diagnostic change. No spec change. No builtin or runtime change.
New: `formal/`, three `just` recipes, one CI job, a Lean toolchain pin.
