# Gates

`AGENTS.md` carries the rules. This file carries what each gate checks, how it has been defeated,
and the evidence — read a section when its gate fires, when you are about to override it, or when
you are changing it.

## Definition of Done — `just dod`

Runs the Definition of Done's gates sequentially, with `verify-bootstrap-fixed-point` first: it
compiles the current compiler sources with stage-1 and compares the result with the seed, so an
edit anywhere in the compiler's closure (the prelude and `stdlib/*.sprout` included) that the seed
does not reflect stops it before any gate runs the old compiler. `seed-stale` would not: it hashes
`stdlib/compiler/` only. Every gate is a `just` dependency, and `just` runs a
dependency once per call, so naming a gate that `gate-quick` or `test` already contains costs nothing. It does not
fan out, unlike `ci-fast-gates`, which also overlaps `test` (conformance, type errors, linear grid).

## Golden IR — `just ir-golden-diff`

The rule in `AGENTS.md` (Definition of Done #12): read a reported diff before regenerating.
Regenerating an unread diff launders a regression into an "expected" snapshot, which is the one way
this gate can be defeated. Everything below is why that is harder than it sounds.

### The output is truncated — do not mistake it for the diff

`report_diff` in `scripts/ir_golden_diff.sh` pipes each file's diff through `head -40`, so a change touching 16
files shows at most ~640 lines. One such change produced a 27,274-line real diff, i.e. the report
was a 2% sample — and the visible part contained only string-constant renumbering while the hidden
part contained three new function bodies and a rewritten `int_from_lexed`. "The report looks
harmless" is therefore not evidence of anything. To actually read it: run `just ir-golden-snapshot`,
then inspect `git diff tests/golden/ir` (which is complete and revertible) before staging. A useful
triage on the full diff is to classify every `-` line — additive changes show removals only in
`@.str.N` declarations and their `getelementptr` references, so any *other* removed line is existing
code that changed and needs explaining.

### `@.str.N` is not the only renumbered identifier, and a subtractive change produces insertions

Compiler-generated wrappers carry a sequential counter too — `__sprout_ir_eta_<target>_<N>`,
`__sprout_ir_lambda_<N>` — and unlike string constants those appear in `define` lines, so a
renumbered wrapper reads as a brand-new function to any check keyed on define names. Removing dead
code renumbers them: the 2026-08-27 DCE landing shed 874,281 lines and still showed **96,392
insertions**, and a subset check first flagged 24 goldens as having "added" defines before
normalising the counter (`06_tuple_param` kept the same two `ToString` wrappers, moved `_25`/`_26` →
`_0`/`_1`, while seven others vanished with their pruned targets). Classify by the *target* name
with the counter stripped, never by the full symbol. The counter is the trailing `_<N>` everywhere
but a handler branch, `__sprout_ir_branch_<N>_<op>`.

Every `__sprout_ir_*` function takes its number from one counter in `ast_to_ir`: lambdas, eta and
operation wrappers, handler branches, unresolved-dictionary thunks. A `$spec_` clone or `_worker` of
one takes none of its own. A check that must recognise them matches the prefix, not a list of
kinds. A list goes stale with the next construct the compiler lifts: handler branches renumbered
and failed `spec-corpus-check` before the rule took the prefix.

### When the diff is too large to read, say so and check a property instead

That DCE diff was 970k lines across 56 files; "I read it" would have been a lie, and regenerating
unread is the one way this gate is defeated. The substitute that carries real weight is a structural
invariant the change is supposed to have — for a pure deletion, *every `define` in each new golden
already exists in the old one* (verified 60/60), paired with a behavioural differential that
compiles **and runs** each corpus file under both compilers and compares stdout and exit status.
State which check you actually ran.

### A change to rooting itself: diff with the rooting stripped

A change that rewrites rooting rewrites nearly every function's roots, so no diff of the goldens
can be read, and "the property to check" is that **nothing else moved**. `scripts/golden_ir_root_strip.sh
<old.ll> <new.ll>` strips the rooting from both sides — the push, pop and scan-push calls, every
`alloca i64`, the frame's `alloca`, `getelementptr`s and memsets, the stores into any of them,
`llvm.stacksave`/`stackrestore`, and the `declare`s of all of these — renumbers `%t$N` by first
appearance per function, and prints the unified diff of what is left (exit 1 if any). Run it over
every `tests/golden/ir` file: old = the committed snapshot, new = the output of `just
ir-golden-snapshot` (copy the old ones out first). The residual must be empty. If it is not, read
it; do not regenerate. Frame-slot rooting (2026-10-26) was empty over all 75 goldens and over a
512k-line self-compile of the compiler, and the script reports a one-constant change in a copy
of the new module as a 9.8k-line residual, so it is not blind.

It does not see the stores into TCO slots or a missing slot store, which it strips with the rest:
`just verify-roots` is the check for those.

### A new example is a golden-corpus change

The final loop of `scripts/ir_golden_diff.sh` walks `examples/*.sprout` **and** `tests/smoke_shapes/*.spr`, so the
corpus is defined by what is *in those directories*, not by what you edited. Add a file there and
the gate fails with `MISSING GOLDEN: … -> expected tests/golden/ir/examples__<name>.sprout.ll` —
even though you touched no compiler source and no existing golden moved. This caught a two-file
examples-only PR on 2026-08-18: every other gate was green and only `ir-golden-diff` was red. Fix is
`just ir-golden-snapshot` + stage `tests/golden/ir/`; for a purely additive change the snapshot
writes only the new files, and *that* is the thing to verify — if it also modifies an existing
golden, your new file perturbed another file's IR and the "read the diff first" rule above applies
in full.

The inclusion rule has one asymmetry worth knowing (`process_file` in `ir_golden_diff.sh`): a corpus file is
required to have a golden only if it currently emits non-empty, `ERROR:`-free IR that passes `opt
--passes=verify`. One that does not is skipped **silently** — but only while no golden exists for
it. So the gate's silence about a non-compiling example is not a permanent exemption: it flips to
`MISSING GOLDEN` the moment that file starts compiling, and to `REGRESSION` if it ever stops. Adding
a deliberately-uncompilable fixture to `examples/` therefore passes today and can fail later for
reasons unrelated to the commit that breaks it.

### What the golden corpus does not cover

The one corpus entry that bundles compiler source, `tests/smoke_shapes/11_compiler_bundle.spr`,
reaches only the front end: `parser`, `layout`, `lexer`, `source`, `ast`, `token`, `types` and the
session facade. `infer`, `ast_to_ir`, `bundler` and the other back-end modules are in the seed:
`verify-bootstrap-fixed-point` pins it to the compiler's own output and `just test` runs the suite
through that compiler, so a miscompile there fails the tests that reach it. A codegen regression
that still passes shows only in the seed diff. The tooling modules (`formatter`, `lint_rules`,
`lint_pattern`, the `lsp`/`fmt`/`sproutd`/`analysis_service` drivers) are in neither: the seed holds
only what `compile_driver` reaches. So a typechecker edit that moves no golden changed no user
program's IR, and says nothing about the compiler's own code. Kind inference (2026-11; 1,613
diffstat lines in `infer.sprout` over two commits) moved none. BACKLOG.md tracks the gap as "No
golden shows codegen on the compiler's back end or its tooling".

### Reseed before you diff, or the gate answers a question you did not ask

`bootstrap-from-seed` decides whether to rebuild stage-1 by comparing the binary's mtime against
`bootstrap/compile_driver.ll` and `runtime/*.c` — and **nothing else** (the `bootstrap-from-seed` recipe in the `justfile`).
`stdlib/compiler/*.sprout` is not in that comparison. So after editing compiler source, every gate
that depends on `bootstrap-from-seed` — `ir-golden-diff` included — happily prints `==> Stage-1
binary is up-to-date with seed + runtime; skipping bootstrap.` and runs the **old** binary.
`ir-golden-diff` then compares goldens emitted by the pre-edit compiler against goldens committed by
the pre-edit compiler: guaranteed `0 differences`, proving nothing. This is worse than a red gate,
because a green one gets cited as evidence. Correct order for a compiler-source change is `just
refresh-seed` **first**, then `ir-golden-diff`. **`just seed-dep-check` does not relieve you of
this.** That gate (added 2026-08-25) closes a *different* staleness axis — it asserts every gate
recipe consuming `build/compile_driver_bin_stage1` also depends on `bootstrap-from-seed`, so no gate
runs a binary older than the seed. Seed-vs-**source** drift is exactly the case above and is still
ungated, because it is `refresh-seed`'s job and nothing can infer it from the recipe graph.

This also makes the pair a usable proof for a *deletion*. To show removed code was unreachable,
check **both** halves: (a) `git diff bootstrap/compile_driver.ll` is NON-empty — the edit reached
the binary; and (b) `ir-golden-diff` reports 0 differences — nothing in the corpus depended on it.
Either half alone is worthless: an empty seed diff means you never rebuilt, and a clean golden diff
without it is the vacuous case above. Used this way on 2026-08-23 to retire an unreachable `++` arm
in `ast_to_ir.translate_binary` (seed −324 lines net, 60/60 goldens byte-identical). Note the seed
diff is large even for a small deletion — IR temporaries and `@.str.N` constants are numbered
sequentially, so removing code from mid-function renumbers everything after it; the *goldens* are
the load-bearing half, not the seed diff's size.

### 0 differences is weak evidence for a purity change in `callee_is_pure`

Both halves of the 2026-09-08 nullary work reported 62 files, 0 differences: the arm that
*eliminated* more (a pure nullary call bound to an unused name, dead-let elimination, since
removed) and the arrow walk that *keeps* more (a curried `!{IO}` call that was being dropped — a
real dropped-effect miscompile). No golden program binds a call it then ignores, in either
direction, so the corpus cannot observe `is_pure_callee_type` at all. A change there needs a
synthetic test over `typed_ast.callee_is_pure` (`tests/stdlib/compiler/test_callee_purity.spr`) and
an executable fixture; the golden gate will report clean either way.

## Bootstrap seed — `scripts/seed_gate.sh`, `just refresh-seed`

Wired as a PreToolUse Bash hook. Intercepts `git commit` and blocks if `stdlib/compiler/*.sprout` or
`stdlib/*.sprout` is staged without a refreshed `bootstrap/compile_driver.ll`. Bypass (when IR is
genuinely unchanged): run `just verify-bootstrap-fixed-point` then `just seed-fp-ack`.

### `just seed-stale` and CI answer different questions, and a comment-only edit splits them

The checks below are easy to run together and are not the same thing:

| check | compares | run by |
|---|---|---|
| `scripts/seed_gate.sh` (commit hook) | staged tree hash vs `.git/seed-fp-ack` | local `git commit` |
| `just seed-stale` | `shasum` of `stdlib/compiler/*.sprout` vs the `; seed-fingerprint:` line at the top of the seed | `.githooks/pre-commit`, when `stdlib/compiler/` is staged |
| `just verify-bootstrap-fixed-point` | the re-emitted IR is byte-identical | **CI** (`.github/workflows/ci.yml`), and `.githooks/pre-push` when the pushed range touches `stdlib/` sources or the seed |

Edit only a comment in a compiler source, without adding or removing a line, and the source bytes
change while the emitted IR does not, so `seed-stale` reports STALE while the fixed point holds. (If
lines move, the IR changes too: panic messages embed `(line N, column N)`. Mask those numbers in the
old and new seed, and on those strings also the `[N x i8]` length and the `i64` header, which change
when a number gains or loses a digit. What is left, apart from the `; seed-fingerprint:` line, must
be identical.) **CI runs only the fixed-point check, so
a red `seed-stale` is not evidence CI will fail.** The git pre-commit hook does run it, so a commit
that stages `stdlib/compiler/` needs a reseed even then; if no line
moved, its diff is the fingerprint line alone, which confirms the IR did not change. The
verify-then-ack bypass above is for the seed gate, on an IR-unchanged edit to `stdlib/*.sprout` outside the compiler. Note the seed gate compares *tree hashes*,
not fingerprints: `just seed-fp-ack` must be its own step with nothing touching the index between it
and the commit, or the ack goes stale and the hook blocks for a reason unrelated to the seed.

### A new prelude `extern fn` is not an IR-unchanged edit

`ir_lowering.lower_extern_decls` emits a `declare` for *every* bundled prelude extern, and
`compile_driver` bundles the prelude, so adding one `extern fn` to `stdlib/prelude.sprout` adds one
`declare` line to `bootstrap/compile_driver.ll`. `verify-bootstrap-fixed-point` will break; use a
full `just refresh-seed` (delete the stale stage-1 binary first), **not** the `seed-fp-ack` bypass —
even though `stdlib/compiler/` was untouched. No 2-step bootstrap is needed (no
parser/compiler-source change; the seed diff is purely the additive declare line).

### Both commit-time seed checks miss a rebase; `.githooks/pre-push` does not

Two things check the seed at commit time, and a rebase defeats both:

| check | fires on | why a rebase misses it |
|---|---|---|
| `scripts/seed_gate.sh` (PreToolUse) | command text matching a literal `git … commit` | `rebase --continue`, `cherry-pick`, `revert`, `merge`, and any commit made inside a script are all different command text |
| `.githooks/pre-commit` | git's `pre-commit` hook | git does **not** run `pre-commit` for commits replayed by a rebase (verified: three `git commit`s fired it three times, a rebase of one of them fired it zero more) |

Rebase is the case that bites, because rebasing is exactly when the seed goes stale — `master`
moved, its compiler sources moved with it, and your replayed commit still carries the seed you
built against the old base. The gate had nothing to object to when that commit was first written,
and there is no second commit event for it to fire on. Observed 2026-09-20 on PR #317: master's
newer seed was overwritten by a rebase and the push went out stale.

`.githooks/pre-push` runs `just verify-bootstrap-fixed-point` on any push whose range touches
`stdlib/**.sprout` or `bootstrap/compile_driver.ll`. It fires however the push is made, and it
diffs trees from the remote tip (or the merge base with `<remote>/master` for a new branch), so
master's incoming changes in a rebase count. `just seed-stale` would miss about one seed change in
ten here, since it fingerprints `stdlib/compiler/` only; the fixed point is what CI runs. A push
of a delete, or of a range that touches neither, skips the check. The check costs about 10 s with
a current stage-1 and 25 s when stage-1 is rebuilt from the seed. On failure the hook says to run
`just pr-rebase` or `just refresh-seed`.

The fixed point reads the working tree, so the hook can verify a ref only when it is checked out
and `stdlib/` and `bootstrap/` have no uncommitted changes, untracked files included: a new module
left out of the commit would pass here and fail in CI. A tag is checked by the commit it names. For any other push touching
those paths it refuses and names the ref. Check out that ref and push again, or run `just
verify-bootstrap-fixed-point` there and push with `--no-verify`. `SPROUT_PRE_PUSH_CHECK` replaces
the check command; it exists for `just test-pre-push`.

Claude Code worktrees pin `core.hooksPath` to the main checkout's `.githooks`, so each hook first
hands off (`exec`) to the worktree's own copy when it differs. A hook edit on a branch therefore
runs before merge. The hand-off itself runs only once the branch the main checkout has checked out
has it. Each worktree's hooks are as strict as its own branch's copy; CI's
`verify-bootstrap-fixed-point` is the backstop. Tested by `just test-hook-handoff`.

`just pr-rebase` does this in one command (`scripts/pr_rebase.sh`; tested by `just test-pr-rebase`).
It rebases onto `origin/master`, reseeds each replayed commit that touches `stdlib/compiler/` or
the seed (a commit that carries a seed needs one even when only `stdlib/prelude.sprout` changed),
resolves a conflict confined to the seed by reseeding, and stops on any other conflict. The reseed
starts from the rebased seed (the base plus the commits replayed so far), which knows every feature
the base's compiler uses; if that fails it starts from the commit's own seed, for a commit whose
compiler uses a feature its branch adds. `reseed.log` marks each attempt. It then
checks that every commit touching `stdlib/compiler/` also touches the seed, and prints the
`--force-with-lease` push command, leased on `origin/<branch>` when it exists and on its absence
(`<branch>:`) when it does not. After a stop, fix the cause and run `just pr-rebase` again: it
resumes its own rebase and runs those checks. It never pushes. Logs are under the git dir
(`pr-rebase/`).

## Review gate — `scripts/review_gate.py`

Wired as a Stop hook in `.claude/settings.json`. Once per distinct working-tree state it blocks the
turn with one line naming a report file that holds a path-aware checklist: idiomatic Sprout for
`.sprout`/`.spr`, `docs/guidelines.md` for `stdlib/`, GC/rooting for `stdlib/compiler/` and
`runtime/`, docs+spec sync always. Stop is the only unconditional exit from a turn, so it is the
only event that can gate "the change is finished" — `PostToolUse` fires mid-edit and cannot block.
It cannot loop: the session's first Stop records the tree as a baseline, a state already shown is
never shown twice, and `MAX_BLOCKS_PER_TURN` caps any one user turn. Generated artifacts
(`bootstrap/compile_driver.ll`, `tests/golden/ir/`, `build/`, `.claude/` except `.claude/skills/`)
are invisible to it, so a reseed or a golden snapshot never trips it. Test with `just
test-review-gate`.

It blocks by printing `{"hookSpecificOutput": {"additionalContext": ...}}` and exiting 0, which
Claude Code shows as "Stop hook feedback", not as a hook error. `additionalContext` is printed to
the user's screen, so it is one line naming the report, `<git-dir>/claude-review-gate/<session>.md`,
which the agent reads. The report asks for one-line verdicts per item, groups the changed-file list
by directory (two or more paths in a directory print as `<dir>/ (N files)`), and shows each item's
instructions once per turn; later blocks in the same turn show only its title.

Re-fires on a changed tree are kept on purpose. Of 778 firings (2026-09-07 to 2026-10-31), the
agent's reply reported a real defect in 53 (classified per reply, a sample checked by hand).
Suppressing a re-fire when no new file appeared would have lost 18 of them: second looks at the
same files found defects at 8%, first looks at 7%.

### The budget is per user turn, and deliberately weaker than the loop safety it looks like

Terminating a runaway is not this hook's job: Claude Code force-ends a turn after
`CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` (default **8**) *consecutive* blocking Stops, resetting that count
on any non-blocking transition. `MAX_BLOCKS_PER_TURN = 3` only has to sit under 8, so a runaway is
released quietly by our `systemMessage` instead of by the platform's warning. Until 2026-09-07 this
was `MAX_BLOCKS = 5` counted over the whole **session**, which duplicated platform behaviour at the
wrong scope: the fuse blew a few changes in and the gate was then silently dead for the rest of the
session — worst in exactly the long sessions it matters most in. A turn is identified by the
payload's `prompt_id` ("UUID correlating a user prompt with all subsequent events"); it is optional,
and `stop_hook_active` is the fallback, being false exactly on a turn's first Stop.

### The baseline re-anchors on an accepted review, and a clean tree still baselines

`moved` is measured against the last state the agent was shown and then left alone — not against
session start. A frozen baseline grows the report *and the checklist filter* until all four items
fire on every block regardless of what changed, which is how the gate becomes noise. Two edges
follow from that. The baseline is now recorded even when the tree is clean: the early return for
"nothing changed" used to run first, so a session starting in a fresh worktree — the normal case
here — spent its baseline on its own first change and never reviewed it. And a tree that goes clean
again re-anchors too, or the files you just committed reappear as phantom `X` deletions in the next
report.

## Code-review redirect — `scripts/code_review_redirect.sh`

Wired as a `UserPromptExpansion` hook (matcher `code-review`) in `.claude/settings.json`. A typed
`/code-review`, with any args, is blocked with a message to run `/pr-tracker:sprout-review <args>`
instead, since a plain `/code-review` leaves no run in the review ledger that `/prs` reads. The
wrapper invokes `code-review` through the Skill tool, which does not fire this event. Empty or
unparsable input passes. Covered by `just test-shell-hooks`.

## Both hooks read one worktree — the one named by `cwd`

Until 2026-09-07 neither did. Each resolved a single root from `CLAUDE_PROJECT_DIR` (review gate) or
the hook's own cwd (seed gate), which is always the main checkout. A session doing its work in a
linked worktree — the normal case here, and the worktree-per-session workflow — was therefore
reviewed zero times and could commit compiler sources with a stale seed unopposed. Measured on a
real session: `blocks: 0`, with a 3645-path baseline holding nothing but the main checkout's
untracked dirt. Each gate now resolves the checkout the session is actually in: the review gate from
the Stop payload's `cwd`, the seed gate from the command's own `cd <dir>` or `git -C <dir>`. Covered
by `just test-shell-hooks` and case 12 of `just test-review-gate`; both run in `just ci-fast-gates`.

Corrected 2026-09-07, same day: the first repair unioned `git worktree list`, which is a different
bug, not a fix. This repo has 66 worktrees. Reading all of them makes every session's gate fire on
*other* sessions' concurrent edits — a review the blocked session cannot perform and did not cause.
Measured while writing this: a session with `git status` empty in its own worktree was blocked three
times in two minutes on another session's `fix/type-alias-expansion` work, spending 3 of its 5
lifetime blocks; its baseline held 3,678 paths, of which 3,645 were the main checkout's untracked
dirt. The right scope was never a union — it is the one worktree named by `cwd`, which also drops 66
`git status` invocations and 3,659 `stat()` calls per Stop.

## Hook authoring — inform on stdout, never stderr

Claude never sees stderr from a hook that exits 0 — it goes to the debug log only ([hooks
reference](https://code.claude.com/docs/en/hooks)). `scripts/guidelines_reminder.sh` printed its
checklist to stderr and exited 0 for its whole life, so the one gate that points at
`docs/guidelines.md` before a `.sprout` edit reached nobody. It now emits
`{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":…}}` on stdout. Only a hook that exits 2 may use stderr, and that text
becomes the blocking message.

A hook command names its script from the worktree root:
`"$(git rev-parse --show-toplevel)"/scripts/…`. The hook runs in the shell's current directory, so
a relative `scripts/seed_gate.sh` fails after a `cd` into a subdirectory, and the failure is
non-blocking: the gate is skipped, not refused. `$CLAUDE_PROJECT_DIR` would run the main checkout's
copy instead of the worktree's.

## Example canary — `just run-example-canary`

Emits IR, links and *runs* `examples/tuples.sprout`, `examples/factorial.sprout`,
`examples/maybe_map.sprout`, `examples/typeclass_collections_demo.sprout` and
`examples/fizzbuzz.sprout`, failing on a non-zero exit. `just compile-examples-stage1` only covers
compile, which is why this exists.

Corrected 2026-08-20: `AGENTS.md` used to call this "a manual gate until CI covers it", which had
stopped being true. The recipe is wired in as `example-canary` inside `just ci-fast-gates`, and CI
runs that aggregate (`.github/workflows/ci.yml`). Running `ci-fast-gates` satisfies the item; the
stale note was liable to send you hand-running five examples a gate you already ran had covered.

## Suite runner — `just test-harness-selftest`

`_test-stdlib` (and `_test-file`, `test-stress`, `test-freelist-verify`) pass a suite only if it
exits 0, prints at least one `^SUITE PASSED$` line and prints no `^SUITE FAILED` line. A suite that
prints no verdict fails as
`NO VERDICT`: it used to count as passed, so a `main` that never reached `summary`/`run_suite`, or
one DCE reduced to `()`, hid every defect behind it. A step that outlives `SPROUT_TEST_TIMEOUT`
seconds (a positive integer, else the runner exits with an error; default 300, 900 under
`sanitize=asan`) is killed by `limited` and reported as
`TIMEOUT after Ns (<step>)`; the emit-IR and test-binary steps each get the full budget. The verdict
rule, `limited` and the timeout check are shared helpers in `scripts/test_lib.sh`. The slowest
step measured on a 4-wide local run was 25-40s. `_test-reject` and `test-conformance-run` take the
same variable. `just test-harness-selftest` runs `tests/harness_selftest/` (no verdict, hang, pass)
through the runner and asserts each outcome; it is in `ci-fast-gates`.

## Optimized codegen — `just o2-codegen-smoke`

Emits IR for each `tests/codegen_o2/*.spr` and runs `clang -O2` on it, failing on a non-zero exit.
Every other test path links test IR with **no `-O` flag** (`_test-stdlib` in the justfile), so an
IR bug that only the `-O2` pass pipeline reaches is invisible to `just test` while every shipped
binary is built `-O2`.

Added 2026-09-11 for a specific class: LLVM passes that break the `musttail` invariant we emit.
`tailcallelim` does exactly that (docs/mutual-tco-v0.md §2.1), and the failure is a backend
`fatal error`, not a wrong answer — nothing softer would have caught it. Wired into
`just ci-fast-gates` as `o2-codegen-smoke`.

A fixture belongs here when its *shape* is what provokes the optimizer, not its output; assert
nothing about what it prints, and keep it small enough that the IR is readable when it fires.

**An `-O2` run of the effect tests.** The recipe also builds `tests/stdlib/test_effects.spr` with
`clang -O2` and **runs** it, judging the output as `just test` does (a `SUITE PASSED` line, no
`SUITE FAILED`). A handler frame is read through a loaded code pointer and the task's runtime
list, which the optimizer cannot see through, so a miscompile there is a wrong answer, not a
backend error, and compiling alone says nothing. It rides on this recipe, so `just dod` and
`just ci-fast-gates` reach it with no new entry. `tests/codegen_o2/handle_frames.spr` is the
compile-only fixture for the same shapes.

## LinVec — `just linvec-smoke`

`linvec_set`, `linvec_push` and `linvec_truncate` are pure to the checker and a C write underneath,
behind `unsafe_pure`, so their soundness rests on linearity (docs/persistent-array-v0.md §5.3,
docs/unsafe-primitives-v0.md). `just test` links at `-O0` and cannot see most of what could
go wrong, so `scripts/linvec_smoke.sh` checks, in `just ci-fast-gates`:

- `tests/stdlib/test_linvec.spr` at `-O2`, where an optimizer could move a borrowed read past a set.
- The same test against a copy of the stdlib root where the region of `linvec.sprout` between
  `# oracle-begin` and `# oracle-end` (`linvec_set`, `linvec_push` and `linvec_truncate`) copies
  (`vec_set`, `vector_append`, `vec_slice`). Both must print the same: a difference is a linearity
  hole seen as a wrong answer. The root is a command-line argument, so nothing in the compiler is
  involved. It finds only holes the test reaches.
- A set, scatter or accum out of range exits non-zero with its message (`vector_mutset: index out
  of bounds` for a set).
- Allocation counters (`SPROUT_DEBUG_ALLOC`) match between runs that differ only in the number of
  sets, so a set allocates nothing, and grow by one vector per `linvec.new`.
- A `linvec.get` matched with a binding compiles to a worker over `vector_get_unboxed`, and
  `linvec_set` calls `vector_mutset` and builds no closure.
- The two shape rules of `unsafe_pure` (a lambda literal; no use as a value), in a copy of the
  stdlib root with a case appended to `linvec.sprout`, since a user module cannot get past the
  reference gate.
- Every per-scalar copy of a `linvec` creator (`new$Int`, `from_list$Double`, `from_vec$Int_argw`, …;
  from `tests/linvec_smoke/creators.spr`, which calls each creator at `Int` and `Double`) is read
  against an allowlist. Each `store` must target a stack slot (an `alloca`, or a `getelementptr`
  off one) or be the NOSCAN flag write itself (the `or` with bit 63 stored back to the header).
  Each `call` must name a creating extern, a rooting helper, `sprout_abort_match`,
  `llvm.*` or `vector_concat` (`CALL_OK` in the script; a new entry needs judging, not appending).
  A blocklist of `vector_mutset`/`vector_push`/`linvec_set` calls missed a store lowered inline
  (`vector_mutset` on a scalar becomes a bare `store`) and the wrappers `linvec.set` and
  `linvec.push`. A copy's vector is flagged NOSCAN, so a store into it would skip the barrier's
  pointer check, and `bce` assumes the creators hold none (pointer-free-vectors-v0.md §4.3). A
  failure names the copy and prints the line. At least one copy must exist, so the recipe needs a
  binary that makes copies: a seed older than `scalar_copies` fails here.
- Bounds-check elimination (`SPROUT_TRACE_BCE=1`) versions no loop in a `stdlib.linvec.*` or
  `stdlib.linheap.*` declaration: the pass counts only `!{IO}` code as changing a length, which
  stays sound while a `LinVec`'s `Vector` never reaches an access that pass rewrites
  (`docs/bounds-check-elimination-v0.md`, condition 4). This checks their own loops, not the
  alias premise, which rests on linearity and the abstract type.

## In-place reuse — `just linear-reuse-smoke`

`ast_to_ir` writes a rebuilt linear value into the consumed cell (docs/linear-reuse-v0.md), which
is memory-unsafe if a premise of `linear_check` leaks. `just test` counts `reuse_ctor` in printed
IR (`test_linear_reuse_ir`) and checks values (`test_linear_reuse`); `scripts/linear_reuse_smoke.sh`
adds what only `-O2` and the runtime counters show, in `just ci-fast-gates`:

- The `Grid` sieve, a three-constructor CSV splitter and a linear binary search tree
  (`tests/linear_reuse_smoke/`) allocate the same number of objects (`SPROUT_DEBUG_ALLOC`) at two
  input sizes, so a step allocates nothing. The tree inserts keys `i * 37 mod 100`: once all 100
  are present, an insert rebuilds its whole path in place.
- All print the answer their input has.

`test_linear_reuse` is also a `SPROUT_GC_STRESS=1` workload: `tock` is entered by a tail call, so
only the token's rooting keeps its cell from being recycled under the rebuild.

## CPR declares — `just cpr-declare-check`

Compares each `declare … @<name>_unboxed(…)` in emitted IR with clang's `define` of that C
function, return and parameter types both. The registers agree even when the types do not, so a
mismatch passes every test, but LLVM will not inline a call whose type differs from the callee's,
and whole-program linking (`scripts/link_whole_program.sh`) silently keeps the call.

Added 2026-10-19, when the declares said `{ i64, i64 }` and clang compiled `SproutUnboxed2`, then
a two-word struct, to `[2 x i64]` on aarch64: a base64 loop kept every read as a call. x86_64
lowers that struct to `{ i64, i64 }`, so the gate runs on both: in `just ci-fast-gates` (Linux
x86_64) and as its own step in the macOS (arm64) CI job.

The declares now return `i128`, which aarch64 clang and x86_64 clang >= 22 both match. x86_64
clang <= 21 lowers `unsigned __int128` as `{ i64, i64 }`, so `scripts/check_clang_cpr.sh` probes
the lowering, not the version number (Apple clang 17 passes): LLVM discovery skips a clang that
fails it, `just bootstrap-from-seed` refuses one, and `just test-check-clang-cpr` tests the probe.
CI installs clang 22 from apt.llvm.org (`scripts/ci_install_llvm.sh`).

## Constructor tag fold — `just ctor-tag-fold-check`

Whole-program links `tests/ctor_tag_fold/reads.sprout` (a `Vec` loop, a `Bytes` loop, a `String`
loop and a channel send/recv loop) to optimised IR and checks four things:

- Each `@main.*` function calls neither `@find_ctor_tag_by_name` nor `@sprout_ctor_tag_lookup`
  and reads no tag-cache global (any `sprout_tag_cache` name).
  An inlined `_unboxed` read that still carries the lazy tag lookup grows its caller past
  LLVM's inline threshold, and hot loops such as nqueens slow down. The check also fails when a
  fixture function still calls `@vector_get_unboxed`, `@bytes_get_unboxed` or
  `@str_byte_at_unboxed`, or when no fixture function is found, because it proves nothing about
  a read that was never inlined.
- Only `@sprout_ctor_tag_lookup` calls `@find_ctor_tag_by_name`. Any other caller scans the
  constructor table by name on every call; the report names each function, capped at 15.
- `@sprout_chan_make_got` (builds `stdlib.chan.Got`) and `@string_concat_many` (reads `Cons` and
  `Nil`), runtime functions using constructors every program registers, have no lookup call and
  no cache reference. The check fails when either is missing from the linked IR.
  `find_ctor_tag_by_name` is `noinline, cold`, so a stray caller stays a visible call.
- Every `@"sprout_tag$..."` name in the fixture IR and in `bootstrap/compile_driver.ll` keeps `$`
  to the `.` separator and a leading `$entry$`; `$$` elsewhere would let two names collide.

`tests/c_runtime/ctor_tag_fallback.c` pins the other side: with no constant supplied, the
runtime returns the registered tags. The constants are emitted by
`ir_lowering.collect_ctor_globals` ([compiler-internals.md](compiler-internals.md) §CPR extern
ABI). The recipe runs the stage-1 binary, so an emitter change shows here only after
`just refresh-seed`.

## Bounds-check elimination — `just bce-gate`

Compiles each `tests/bce_fixtures/*.spr` twice, with the pass on and with `SPROUT_OPT_OFF=bce`,
and runs every case (the case name is `argv[0]`) against both. Three things must hold: the pass
fires (a `$fast` clone with it on, none with it off); on and off print the same text and exit with
the same status; both equal `tests/bce_fixtures/expected/<fixture>.<case>.out`. The cases break
one term of an entry test each (past the end, below zero, `Int` bounds that would overflow), so a
failing test that reached the unchecked clone would read out of range instead of printing the
original panic. `scripts/bce_gate.sh --snapshot` rewrites the goldens from the pass-off build;
read the diff before staging it, since the off build is the behaviour being preserved.

`closure_pure.spr` calls a local closure and a global function in a versioned loop, so a call that
read as effectful would show as a missing `$fast` clone.

The IR-shape half (what qualifies, what is left alone and why) is `tests/stdlib/compiler/test_bce.spr`.
Wired into `just ci-fast-gates` as `bce-gate`.

## NOSCAN emission — `just noscan-gate`

Reads the emitted IR of each function in `tests/noscan_fixtures/fixture_noscan.spr` (behaviour
cannot see a missing flag: the program prints the same either way). A direct call to
`vector_empty`, `vector_from_list` or `vec_make_filled` at `Vector Int/Bool/Char/Double` must be
followed by the header `or` with bit 63. At `Vector String`, a record, a `wrap` over `Int`,
`Vector (Vector Int)` and a type variable it must not: a flag on a vector that can hold a heap
pointer is a use-after-free that neither the mark nor GENCHECK can see. The flagged IR must also
assemble. Design: [pointer-free-vectors-v0.md](pointer-free-vectors-v0.md) §4.2. The recipe runs
the stage-1 binary, so an emitter change shows here only after `just refresh-seed`. The runtime
side is `tests/stdlib/test_vec_noscan.spr`, also in `test-stress`, as is
`tests/stdlib/test_vec_noscan_copies.spr`, which runs the premise tests of §4.5 through the copies
under `SPROUT_GC_STRESS=1` (`STRESS_FILES`).

Two more fixtures cover the scalar copies (§4.3); both read each function's own IR:
- `fixture_noscan_copies.spr` (no `main`, so dce drops nothing): a call to `vec_map`,
  `mutvec_new`, `mutvec_empty`, `vec_from_list` or a generic helper at `Int`/`Double` calls the
  `$Int`/`$Double` copy, and so does a value reference (`list_map(vec_from_list, xss)`; `fnspec`
  runs after the copies, so the reference sits in a `list_map$fn_0_vec_from_list_Int` copy, and
  the gate follows calls into `$fn_` copies to find the creator). Each copy
  has the header `or` after its creating call, and `vec_map$Int` reaches `vec_from_list$Int`
  through its helper's copy. `Vec String` and an unannotated helper keep the original and are not
  flagged; no `$String` copy is defined. The instance method at `Int` of a class whose method
  builds a vector, and `specialise`'s copy of a constrained creator (`eq_vec$spec_Int`), call
  `vec_from_list$Int`. The IR must assemble.
  The same fixture is emitted again with `SPROUT_OPT_OFF=spec`, where a constrained creator has
  no copy (§4.4): `through_eq_vec` keeps `main.eq_vec` and `through_dict` keeps `main.wrap_one`,
  with no `$Int`/`$Double` call and no flag, and no `main.eq_vec$…` or `main.wrap_one$…` is
  defined. `specialise` runs before `scalar_copies`, so with it on, `through_dict` calls
  `wrap_one$spec_Int`, which has no type variable and could never show a copy; only the
  spec-off run can fail here. (Dropping `eq_vec`'s constraint makes `scalar_copies` copy it and
  fails that run.)
- `fixture_noscan_dce.spr` (has a `main`): `build` and `vec_slice`, reached only at `Int`, are
  defined as `$Int` copies and the originals are dropped.

Wired into `just ci-fast-gates` as `noscan-gate`.

## Extern signatures — `just check-extern-signatures`

Three rules over every `extern fn` in `stdlib/`, `ide/`, `webhooks/` and `examples/` (the duplicate rule still
reads `stdlib/` only). **One symbol, one declaration**: externs are never module-scoped, so a
second declaration with another parameter order typechecks and silently wins at some call site
(the allowed exceptions are private copies kept for visibility, each an identical pair:
`stdlib/linvec.sprout`'s three redeclarations from `stdlib/mutable.sprout`, and `stdlib/net.sprout`'s
copies of the raw `tcp_*` externs `stdlib/net/raw.sprout` exports). **Vector allowlist**: an
extern whose signature names `Vector`, `Vec`, `MutVec` or `LinVec` must be listed in the script
by `file:name`. An entry claims the C side never stores a heap pointer into a vector whose
element type is a non-heap scalar, nor reinterprets one vector type as another. **Scalar
return**: an extern declared `-> Int|Double|Char|Bool` (effect row ignored) fails when its
`runtime/*.c` definition returns `sprout_ptr_word(...)` or `sprout_str_word(...)`. An extern with
no C definition there is skipped; `SPROUT_EXTERN_CHECK_VERBOSE=1` lists them. The last two guard
premise 1 of [pointer-free-vectors-v0.md](pointer-free-vectors-v0.md) §4.5: a NOSCAN vector's
elements are never scanned, so a lying extern type is an invisible use-after-free. The scalar rule
reads `return` statements, so a pointer held in a variable first is not seen. Fixtures:
`just test-check-extern-signatures` (`SPROUT_EXTERN_CHECK_ROOT` points the script at one).
Wired into `just ci-fast-gates` as `extern-signatures` and `test-check-extern-signatures`.

## Extern ABI — `just extern-abi-check`

Compares each `declare` in Sprout-emitted IR with clang's view of the same C symbol, compiled
`-O0 -S -emit-llvm` for the host. Design: [extern-c-abi-v0.md](extern-c-abi-v0.md) §4.5. The
registers often agree when the types do not (a `double` passed where C reads a `long long`, a
`uint8_t` argument the caller did not extend), so a mismatch passes every test.

`scripts/check_extern_abi.sh <emitted.ll> [--c FILE.c]... [--header FILE.h]... [--cflags "FLAGS"]
[--require NAMES.txt] [--verbose]`. For each declared name (not `llvm.*`) the C side is a `define`
from a `--c` file (not `internal`), else the `declare` clang emits when a `--header` declares it.
Header mode writes a C file that includes each header and takes `&name` of every name no `--c`
file defines; clang errors on a name no header declares ("use of undeclared identifier"), so those
names are dropped and the probe recompiled. A name with no C side is skipped and counted. Rules:

- parameter count equal, and parameter types equal with `ptr` read as `i64`;
- result type equal, `ptr` read as `i64`;
- Sprout `i8` matches clang `i1` (C `_Bool`), as a result or as a parameter written `zeroext`;
- on an `i8` or `i16` parameter where clang writes `signext` or `zeroext`, the Sprout declare
  writes the same one.
- a clang parameter with `byval`, `sret`, `inalloca`, `preallocated`, `byref` or `dead_on_return` is
  an aggregate through a hidden pointer, and always a mismatch;
- where clang writes `signext`/`zeroext` on an `i1`/`i8`/`i16` result, every Sprout call site of
  the name extends it with the matching `sext`/`zext` (the declare writes no result attribute, so
  the call sites are read from the IR); an unextended call fails. No clang attribute (aarch64-linux
  omits it for `int8_t`) or no call site: nothing to compare. No `void`-against-`i64` exception.

Attribute lists are read with balanced parentheses (`range(i64 0, 2)`, `sret({ i64, i64 })`), which
`cpr_declare_check.sh`'s regex cannot do. One line per mismatch, with both signatures. The run
fails when it checks nothing, and `--require` fails when a listed name is not checked, so a
dropped `--c` file cannot turn a check into a skip. It runs for the host only: a type whose width
differs by target is checked on the host's width, and clang's `signext`/`zeroext` choice differs
by architecture, so CI runs it on x86_64 (`ci-fast-gates`) and arm64 (the macOS job).

`just extern-abi-check` imports every stdlib module that declares an `extern fn` (the file list is
a `grep`, so a new module joins on its own), emits the IR, and runs the script against
`runtime/*.c`. It then runs the script a second time over the IR of `tests/smoke_shapes/16_c_callback.spr`,
requiring `sprout_callback_foreign_thread`: a module declares that symbol only when it has a
`c_callback`, so no stdlib import reaches it. A third run over `tests/smoke_shapes/17_c_handle.spr`
requires the four `sprout_chandle_*` symbols, which a module declares only when it has a handle op,
and a fourth over `tests/smoke_shapes/18_c_listener.spr` requires `sprout_listener_open`, `post` and
`take`, which a module declares only when it has a listener op (the other five `sprout_listener_*`
are stdlib externs, so the first pass has them).
`check-approved-builtins` joins all three IRs to its header IR for the same reason. Its `--require` list is every stdlib `extern fn` name that a runtime file defines
(`nm`, as `check-approved-builtins` does). That covers the compiler-emitted header declares too
(`ir_lowering.runtime_declares`). The skipped names are the intrinsics, which have no runtime
definition. Fixtures: `just test-check-extern-abi` (`tests/extern_abi_gate/`, each `reject_*` pair
must fail with the line named in its `; expect:` comment).

To run it on a project's own glue: emit the project's IR, then
`bash scripts/check_extern_abi.sh app.ll --c glue.c --header lib.h --cflags "-Iinclude"`. A
project whose C side is a library header (libm, `webgpu.h`) passes only `--header`.

Relation to the neighbours: `cpr-declare-check` checks `*_unboxed` declares only, and `check-extern-signatures`
checks Sprout-side duplicates and the NOSCAN allowlist; neither reads a C signature for a plain
extern. Wired into `just ci-fast-gates` as `extern-abi-check` and `test-check-extern-abi`.

### Extern ABI, by-value structs — `just extern-abi-struct-check`

`tests/extern_abi_struct/shapes.spr` declares 77 `extern type`s (one-byte-field structs of 1 to 24
bytes, aligned integer structs, one to five `float`s and `double`s, mixed and nested ones, pointer
structs, the three `webgpu.h` shapes) and 206 prototypes (each shape as parameter and as result,
and register-exhaustion cases), and `shapes.c` is the same list in C. For each of six triples
(x86-64 and arm64 Linux, macOS, Windows) `scripts/extern_abi_struct_gate.sh` emits the IR with
`--target <t> --declare-all-externs` and runs `check_extern_abi.sh --struct` against
`clang --target=<t> -ffreestanding`, with every `extern fn` of `shapes.spr` passed as `--require`, so a
prototype missing from `shapes.c` fails instead of being skipped. The struct mode compares each parameter and the result as the
same ABI argument, not the same text: named types resolved, nested braces flattened, `ptr` read as
`i64`, `byval` and `sret` by pointee size and `align`, an indirect parameter as indirect and nothing
more, `alignstack(n)`. The script also checks, per triple:

- `clang -c --target=<t>` at `-O0` and `-O2` accepts the module (no sysroot needed);
- `--emit-c-layouts` and a generated `_Static_assert` file match `sizeof`, `_Alignof` and `offsetof`;
- `nm` shows exactly the undefined marker symbol of the triple's ABI in the object;
- a nested HFA and its flat spelling compile to the same assembly at the three arm64 triples;
- on the host: IR classified for the host's ABI links with the runtime, IR classified for any other
  fails to link and the linker names the marker symbol (the mismatch guard);
- a declared struct extern with no `--target`, or an unsupported one, is an error naming it.

**The callee side (struct `c_callback`).** `tests/extern_abi_struct/callbacks.spr` is `shapes.spr` as
Sprout functions: each prototype of `shapes.c` is a function of the same name and signature (the body
is never run), and a `c_callback` of each is taken. Per triple the script emits it with `--target <t>`
and runs `check_extern_abi.sh --callbacks --require` over the 206 names against `shapes.c`. The Sprout
side of that mode is the thunks, not the `declare`s: each `define internal @<module>.<name>$cb(` is read
as C function `<name>` and compared with clang's `define` of it (`byval`, `sret`, `alignstack`, the
split, the coerced result). Two rules differ from the caller side. A thunk is a definition, so its
parameters carry no `signext` or `zeroext` by design (docs/extern-c-abi-v0.md §3.2) and neither is
compared; a result is compared one way: where clang writes `signext` or `zeroext`, the thunk must
write it too, and an extension the thunk adds where clang writes none is accepted. The module is also
compiled `clang -c` at `-O0` and `-O2` for each triple (this is the COFF compile a smoke shape would
have given: there is no smoke shape for a struct callback, since `smoke-shapes`, `verify-roots` and
`ir-golden-diff` compile without `--target`), its object has this triple's undefined marker and no
other though it declares no struct extern, and on the host a callback-only module classified for
another ABI fails to link naming that marker. The unit cases are `tests/extern_abi_gate/struct/callback_*`
(`just test-check-extern-abi`).

**The callee side, closure slots.** `tests/extern_abi_struct/closures.spr` is `callbacks.spr` with a closure
slot of the same name and signature for every prototype (`let p_Sz1: CClosureSlot (Sz1 -> Int !{IO}) =
c_closure_slot()`), and the same script runs the same checks over it: `check_extern_abi.sh --callbacks
--require` reads each quoted `define internal @"<module>.<name>$cl"(` as C function `<name>`, the module
compiles `clang -c` at `-O0` and `-O2` per triple, and its object has the triple's marker and no other.
A slot's thunk takes its ABI from `callback_thunk_text`'s parameter and result rules, so a change to
those is compared against clang for slots too.

Fixtures for the checker itself: `tests/extern_abi_gate/struct/` (`accept_*`, `reject_*`, with the
target in `<name>.target`), run by `just test-check-extern-abi`. The gate is in `just dod` and
`ci-fast-gates`. It was built against clang 23.1.1 and runs under clang 22, which CI installs. The
checker finds an indirect parameter by `align` or by `dead_on_return` / `byref`, so either spelling
reads as indirect. It does not compare that parameter's `align`: it is an optimiser fact about the
pointee, not part of how the argument is passed, and clang 22 omits it
(`ptr dead_on_return noundef`) where clang 23 writes it (`ptr noundef align 8 dead_on_return`).
`byval` and `sret` carry their `align` in the ABI, so it is still compared. A clang that changes a
rule fails the gate, which is the point.

### Extern ABI, end to end — `just extern-abi-e2e`

Each `tests/extern_abi/<name>.spr` is emitted, linked with `<name>.c` and `runtime/*.c` at `-O0` and
`-O2`, and run; its output must equal `<name>.out` byte for byte. The `-O2` binary runs again under
`SPROUT_GC_STRESS=1`. The check gate reads declarations and the IR tests read text; only a run shows a
C function receiving the argument it declares. A case is one C function per behaviour: a `double`
both ways with NaN payload, negative zero and subnormal bits compared, a `wrap` and an alias of
`Double`, an extern passed as a value, a `void` C function behind `-> Unit` (its result passed to a
polymorphic function), a heap value live across `double_to_string`, a `float` both ways, every
integer width and signedness at both ends of its range, and libm called with no C file. The `struct_*` fixtures
(`extern type`s passed by value, the C ABI of `--target`) are emitted with the host's `--target`, and their IR is
checked in struct mode (`check_extern_abi.sh --struct`).

The recipe also runs `scripts/check_extern_abi.sh` on each fixture's emitted IR, so the gate sees
what the compiler writes: against `<name>.c` (`--c`), and against `<name>.h` (`--header`) when one
exists, as `libm_header.spr` does with `<math.h>`. A fixture that disagrees with its C function on
purpose (`narrow_result_garbage`, `narrow_arg_extension`) has `# abi-check: skip — <reason>` as its
first line; the recipe prints the skip and its summary counts the skipped ones. Wired into
`just dod`, `just gate` and `just ci-fast-gates` as `extern-abi-e2e`, and in the `macos` CI job after
`extern-abi-check`: the Linux job executes the SysV struct lowering only, and the AAPCS64 one (HFA,
`DirectAgg`, `Indirect`, the Apple variant) runs nowhere else.

**No struct slot at -O2.** `struct_scalars`, `struct_routes`, `struct_tco_loop` and `struct_literals`
pass every struct in registers on the hosts the gate runs on, so the shim's `alloca [N x i8]` slot must be gone from their
`-O2` IR: SROA replaces it. `scripts/check_struct_sroa.sh` runs clang over the emitted IR and fails if
one is left (`docs/c-structs-v0.md` §4.6). It fails also when the input has no slot to begin with, so a
fixture that stops calling a struct extern cannot pass by having nothing to check, and the recipe
fails when a listed fixture name no longer exists. `struct_literals` is there for the flat shim (§4.5, a record literal argument); a literal call
in the others takes it too. `struct_shapes` is not listed: a `ByVal`, `sret` or
indirect argument is a real memory operand and keeps its slot. The script is skipped on a Windows
host (a Windows x64 struct of 16 bytes is passed by address). The three cases of the script itself
(slot removed, slot escaping, no slot) are in `just test-check-extern-abi`.

Premise 7 (a name in `ir_lowering.extern_skip_names` keeps its header `declare`) is structural:
`extern_header_conflict` makes the compile fail when such a name is an extern with a class other than
`i64` (`tests/stdlib/test_ir_codegen_extern_abi.spr`, X26 and X29).

## C callbacks — `just c-callback-traps`

What `just extern-abi-e2e` cannot show, because every case there exits 0 with its stdout the only
output: what a C callback must refuse or survive (docs/c-callbacks-v0.md §6.2, D3a, D4a). Each
`tests/c_callback_traps/<case>.spr` is a Sprout program that C calls back into, linked with
`helper.c`, at `-O0` and `-O2`. `scripts/c_callback_traps.sh` checks the exit status, stdout and
stderr of each run **separately**, byte for byte, against `<case>.out` and `<case>.err`: stderr is
unbuffered and stdout line-buffered, so a merged capture orders them by accident.

| case | what it pins |
|---|---|
| `chan_send_room` | `chan_send` into a channel with room traps: the check is on entry, not at the park |
| `task_sleep`, `task_yield`, `accept_parks` | those operations trap (``callback cannot park: `op` ``, status 1) |
| `park_ops` | one program run once per `CB_OP`: `chan_recv`, `chan_select`, `task_await`, `scope_join`, `await_deadline`, `tcp_connect`, `tcp_read_exact`, `tcp_write`, `tcp_write_all`, `http_request`, `proc_run_raw` each trap, named |
| `tcp_wait_modes`, `tcp_write_all_timeout_modes`, `term_read_avail_modes` | the three entries with a caller-chosen mode that never parks: the mode (`ms` or `idle_ms` at 0 or below) runs and the waiting one traps |
| `try_accept_ok` | `try_accept` (`tcp_accept` with `park` false) does not trap |
| `panic_partial`, `abort_match` | a panic and `sprout_abort_match` leave through `_Exit` after a flush: a `terminal.write` with no newline before them is still on stdout |
| `terminal_restore` | the same exit path puts the terminal back: the case forks, the child holds a pseudo-terminal in raw mode and panics in a callback, and the parent compares the terminal's modes with the ones it started with. Removing `term_restore_on_exit()` from `sprout_callback_exit` makes it print `terminal left raw` |
| `foreign_thread` | C calling from a pthread exits 70 with the message, which names `c_listener`, before any Sprout code runs |
| `listener_poll_parks`, `listener_wait_in_callback`, `listener_wait_queued` | a C listener inside a callback (`docs/c-listeners-v0.md` §6): `c_listener_poll` runs an `f` that parks and it traps; `c_listener_wait` traps on entry, with the queue empty or with a call queued |
| `closure_empty_scalar`, `closure_empty_struct`, `closure_empty_struct_result` | C calls the pointer of an empty closure slot (`docs/c-closures-v0.md` K3a): the thunk traps naming the slot, for a scalar signature, a struct parameter and a struct result |
| `closure_foreign_thread`, `closure_park` | a slot's thunk is a callback: a pthread call exits 70 before the closure runs, and a parking operation in the closure traps, named |
| `closure_arity_set`, `closure_arity_in_callback` | a curried closure held in a variable fails at `c_closure_set` with the arity message, outside a callback and on the callback exit path inside one (K4a) |
| `depth_restored` | two nested callbacks that return leave the depth at zero: a channel operation after them works |
| `nested_park` | the converse: an inner callback that returns lowers the depth by one, not to zero, so the outer callback, still running, traps on a channel operation after it. A thunk that stored 0 at its decrement passes `depth_restored` and fails this |

Covered: all 19 entries that carry `sprout_no_park_check`, each on its trap side, and the three
two-mode entries on their no-trap side too. **Not covered:** the backstop in `park_to_pump`, which
names the operation `park` and fires only for a parking entry the list misses; none is known, so no
case reaches it. A new may-park runtime entry needs `sprout_no_park_check("<op>")` at its top (before
any data-dependent fast path, guarded by the waiting mode when a caller-chosen mode never parks) and a
case here: a `park_ops` line when it can be reached with nothing to park on, a case of its own
otherwise. Wired into `just dod`, `just gate` and `just ci-fast-gates` as `c-callback-traps`, and in
the `macos` CI job after `extern-abi-e2e`.

## Specialisation — `just spec-gate`

Compiles each `tests/spec_fixtures/<name>.spr` twice, with `SPROUT_OPT_OFF=fnspec,fwd` and with
`SPROUT_OPT_OFF=spec,fnspec,fwd`, and runs both. `fnspec` is off in both: it copies a `$spec_` copy
that is handed a lambda, and the copy the sidecar names is then gone (`modes`). `fwd` is off in
both, and in `fnspec-gate` and in `noscan-gate`'s copy checks: a sidecar names the callee a copy
calls, and `fwd` calls past a callee that only forwards. They must print the same text and exit with the same
status, and both must equal `tests/spec_fixtures/expected/<name>.out`. The sidecar
`tests/spec_fixtures/<name>.ir` holds fixed-string assertions on the emitted IR (`on|off has`,
`lacks`, `count`, `on trace has` on the pass-on compile's `SPROUT_TRACE_SPEC=1` stderr, and
`body <fn> has|lacks`, scoped to one `define`; the header of `scripts/spec_gate.sh` has the
format). A sidecar line `stress` runs the fixture under
`SPROUT_GC_STRESS=1`. Each compile is bounded at 60 s, so a pass that fails to terminate on a
growing key is a FAIL, not a hang. `scripts/spec_gate.sh --snapshot` rewrites the goldens from
the pass-off build; read the diff before staging it. Wired into `just ci-fast-gates` as
`spec-gate`.

`just spec-corpus-check` runs the pass over the golden IR corpus (`examples/`, `tests/smoke_shapes/`),
on and off, with `fnspec` off in both builds (its budget reacts to the copies `spec` adds, so a
function it copied away can stay defined, and check B would flag a define that is not `spec`'s). Check A: the off output equals the golden at `--off-golden-ref <ref>`, so the change
that turns the pass on can show it left the off path alone. Check B: every added define is a
`$spec_` clone of an off define, a lifted `__sprout_ir_*` function (one counter numbers them
all), or a CPR worker `X_worker` (a clone's worker tail-calls `X`, and CPR follows tail calls) where `X` is defined off and on and
`X_worker` is called from a `$spec_` define or from another accepted worker; or an argument
worker `X_argw` (argument CPR routes a plain fn's call of `X` there when the argument comes from a
clone's worker) where `X` is defined off and on and a caller of `X_argw` is a copy, an accepted
worker or argw, or also calls a copy's `_worker`; and no removed define is still referenced. For
`fnspec` (below) the rule has two more arms: a `$fn_` copy and a
`$lam<k>` lifted lambda are allowed when the text before `$fn_` or `$lam` is an off define (the
entry point's `$entry.main` is emitted as `__sprout_user_main[_int]`), or a `$spec_` clone that is
an off define (`spec` is on in both builds) or an added define of one; a `<x>$lam<k>_worker` when
`<x>$lam<k>` is allowed; a scalar copy of a copy, `<g>$fn_<keys>$<scalars>`, as `<g>$<scalars>`;
and a `$fn_` or `$lam<k>` define counts as a caller for `X_worker`, as a `$spec_` define does.
Those arms run before the `$spec_` arm, so `g$spec_Int$lam0` is judged by the `$lam` arm and is
rejected when `g$spec_Int` is neither an off define nor an added one, though `g` is off-defined.
`just test-spec-corpus-rule` runs the rule on hand-written IR.
Check C: each program in `tests/spec_corpus_run.txt` prints the same and exits the same on and off.
That list leaves out timing benchmarks, servers and network clients, whose output differs run to
run. It fails when no file gets a copy: on and off were then the same compiler. In `just gate`;
CI runs it nightly (`spec-off-nightly`, ~2 min), beside the conformance suite with
`SPROUT_OPT_OFF=spec`, so the escape hatch from a miscompiling pass keeps working.

`just fnspec-corpus-check` (`spec-corpus-check --pass fnspec`) is the same check for `fnspec`: on
is the default, off is `SPROUT_OPT_OFF=fnspec`, and the sentinel is some `$fn_` define. In
`just gate`. `spec-off-nightly` runs it too, beside the conformance suite with
`SPROUT_OPT_OFF=fnspec`.

## Forwarder retargeting — `just fwd-gate`

`fwd` is on by default and `SPROUT_OPT_OFF=fwd` turns it off ([debugging.md](debugging.md)).
`just fwd-gate` runs `scripts/check_fwd_retarget.sh` on `tests/fwd_fixtures/retarget.spr`, emitted
twice with `--emit-ir`. On: a direct call of a pure forwarder calls the end of its chain with the
arguments mapped, a forwarder to a runtime builtin calls the builtin, a call through a closure is
left as it was, and the forwarders themselves are still defined. Off: no call is retargeted.
Design: [forwarder-retarget-v0.md](forwarder-retarget-v0.md).

## Function specialisation — `just fnspec-gate`

`fnspec` is on by default and `SPROUT_OPT_OFF=fnspec` turns it off ([debugging.md](debugging.md)).
`just fnspec-gate` is `scripts/spec_gate.sh fnspec`: each `tests/fnspec_fixtures/<name>.spr` is
compiled with `SPROUT_OPT_OFF=fwd` and with `SPROUT_OPT_OFF=fnspec,fwd`, and both builds run. The checks, the sidecar format and
`--snapshot` are those of `spec-gate`; `on trace has` reads `SPROUT_TRACE_FNSPEC` stderr.
`agree` is the pass's own: `--phase fn-keys` and the trace must name the same sites (every live
`ok` census row has a `site` or `declined` line), and with no declined line the census key count
equals the number of `copy` lines, so the census and the pass cannot drift apart. Most fixtures
carry `stress`. `decl_verdicts` and `decl_captures` pin what is not copied (`decl_captures`: a
`local` or `borrowing` capture, or an owned or borrowed linear value; a lambda that captures a
plain local is copied), and `reuse_borrowing` and `cap_borrowing` what the `borrowing` parameters
of a lifted lambda are for. The `cap_*` fixtures pin the copies of a capturing lambda: `cap_kinds`
one capture of each rooting kind and a zero-parameter lambda, `cap_chain` captures through a
pass-through chain and a self call, `cap_names` a capture named like a parameter or pattern
variable of the callee, `cap_renamed` a bundler-renamed local (`$l_<name>`) beside a local named
`_l_<name>`, and `cap_generic` a capture of a type-variable type. A capture of a type-variable or
function type stays unannotated (`[fnspec] unannotated`; `cap_generic`, and `k_fn` in
`cap_kinds`). `decl_budget` and
`decl_budget_p` pin the two budgets: a chain over `B_g` (200 nodes) is declined, and so is a call
that would take the program past `B_p`. `B_p` is 2.73% of a program's live nodes, never under
`B_g` (`fnspec.program_share`, [closure-specialisation-v0.md](closure-specialisation-v0.md) §4.4),
and fixtures are small programs, so for them it is `B_g`: keep a fixture that expects every copy
under 200 nodes in all. In `just gate` and `just ci-fast-gates`, on the stage-1 compiler, so it
needs a seed that holds the pass.

## fmt/lint batching — `just fmt-batch-smoke`

Asserts what the `fmt`, `fmt-check` and `lint` loops rely on: every path in a batch is processed, an
unreadable *and* an unwritable path each report on **stderr** and exit nonzero **without abandoning
the rest of the batch**, and a flag outside its recognised position is refused **without writing the
file**.

`just test` cannot reach the IO ones — they live in the exit-status fold, and a `.spr` suite has no
way to make a path unreadable or to observe which stream a line went to. It *does* reach the flag
case, because that half is the pure `fmt_cli.check_paths`, and
`tests/stdlib/compiler/test_fmt_cli.spr` asserts it directly. That overlap is deliberate: the unit
test gives the fast red signal on the parse, and the gate is the only thing that can check the
consequence — that the file on disk was left alone. Keep both; neither subsumes the other.

`fmt_cli` is a separate module because a module with `fn main` cannot be imported by a test at all —
the imported `main` becomes the entry point, so the suite silently runs the driver instead.

It runs against fixtures it writes into `$TMPD`, never against tracked sources. Both earlier versions
of this gate asserted on `stdlib/bytes.sprout` and `stdlib/string.sprout`, which is wrong twice over:
a new lint rule firing on either would fail this gate with a message about batching, and the flag
regression it guards would have had it **rewrite a tracked file** — while `ci-fast-gates` runs
`fmt-check` over the same file in parallel.

Added 2026-09-28 with `-n 100` batching. Before it, `run_lint_file` **panicked** on an unreadable
path: harmless at one file per process, but a batch would lose every later path in it. The flag case
guards a bug that was live — `fmt <path> --check` matched `["fmt", path | _]` and **wrote** the file
the caller asked to only check, because the trailing `| _` discarded the flag.

The no-write assertion is mutation-checked, not assumed: restoring the swallow (`is_flag` never
matching) makes the gate print the rewrite it caught, `fn  add_one( n: Int )` → `fn add_one(n: Int)`.
Its fixture is deliberately *unformatted*, since "the file is unchanged" holds trivially for a file
that was already formatted — which is what made the tracked-source version of this check vacuous.

Wired into `just ci-fast-gates` and `just gate`. It was briefly left standalone, on the reasoning
that `just lint` is not in CI (`.github/workflows/ci.yml`) so only `fmt-check` runs batched there —
and `just gate-audit` rejected that immediately, which is the right answer: `fmt-check` batching is
exactly what CI depends on, and a gate nobody runs reads as coverage it does not provide.

## Runtime line refs — `just runtime-line-refs`

Rejects `sprout_runtime.c:NNNN`-style citations of the C runtime anywhere but `docs/archive/`, which
is exempt because a retrospective records what was believed when it was written. Cite the identifier;
grep finds it wherever it moved.

Added 2026-09-26 with the sweep that made it green. The runtime is append-mostly, so a line number
drifts in one direction and never back: of the 47 refs then live, 25 named an identifier near the
citation and **15 of those 25 pointed at the wrong place**, by 14 to 75 lines — `VectorVal` cited at
`:91` and living at `:105`, `repl_eval_expr` cited at `:5114` and living at `:5189`. The other 22
named no identifier at all, so they were unverifiable by a gate *and* by a reader: there was nothing
to search for. Every wrong ref pointed earlier than the truth, which is the signature of a file that
only grows.

**Its blind spot is the bare continuation ref** — `:1052` a clause after a real citation. Same
defect, but the pattern cannot be matched without also matching times, ports and version numbers.
The sweep removed the ones sitting beside a named ref; thirteen survive in
`docs/gc-header-rewrite-handoff-2026-07-03.md`, whose subject layout (`ManagedNode`, the heap index)
was deleted, so there is no identifier left to name. `.sprout` line refs — several hundred — are out
of scope.

## Prelude private names — `just prelude-private-names`

Rejects a string literal in `stdlib/compiler/` that names an unexported prelude `fn` or `let`. The
bundler rejects such a name in source (spec §3.1), but a name the compiler writes itself after
bundling never meets that check, so it would reach a private helper silently. The rule holds only
while every generated name is exported; this keeps it so. Export the helper, or generate a name that
is exported. The one exempt text is the `source.prelude_internal_users` list, which names the
helpers it grants and writes none; the script drops that `export let` block before it looks.

## Stdlib reference — `just stdlib-reference`

Every top-level `stdlib/*.sprout` module but the prelude needs a `## stdlib.<name>` section in
`docs/stdlib-reference.md`. Added 2026-10-07 when that file was split out of
`builtins-reference.md`: 20 of 35 modules had a reference, and nothing had noticed the other 15.

They are listed in `UNDOCUMENTED` in the script so the gate was green on arrival, and the list only
shrinks — a listed module that gains a section fails until it is removed from the list, and so does
a listed name with no module file. Nested modules (`fs/path`, `math/int`) are out of scope, as for
the REPL's completion list. It checks that a section exists, not what it says.

## Runtime warnings — `just runtime-warnings`

Compiles each `runtime/*.c` with `clang -fsyntax-only -Wall -Wextra`
(`scripts/check_runtime_warnings.sh`), once per build variant: default, `-DSPROUT_GC_PROFILE`,
`-DSPROUT_GC_AGEPROF_STORES` and `-DSPROUT_GC_ALLOCTRACE` (the only compile-time switches the justfile passes). When the local clang major equals the one
`scripts/ci_install_llvm.sh` pins (`LLVM_VERSION`), it adds `-Werror` and any warning fails the
gate. On any other major it prints the warnings, says they are not enforced, and exits 0.

`-Werror` is gate-only. User builds (`stdlib/compiler/analysis_service_driver.sprout`) compile the
runtime themselves, and a warning a newer clang adds must not break them. The same rule keeps a
newer local clang from failing the gate: only CI's pinned major enforces. Under `CI` a major
mismatch fails, so a toolchain drift there cannot turn the gate warn-only. `just
test-runtime-warnings` plants an unused variable and checks all four outcomes, then runs the gate
on the real runtime. The `macos` CI job runs the gate pinned to its own clang major
(`--print-local-major`), so `__APPLE__` code is checked under `-Werror` too.

## Runtime word casts — `just runtime-word-casts`

Counts **sites** in `runtime/*.c` and `runtime/*.h` on clang's JSON AST
(`scripts/runtime_word_casts.py`), per enclosing top-level decl, and fails on any outside the exits,
the `runtime/ADDRESS_CASTS` functions. Only types tell `(long long)p` from `(long long)len`,
which is why it reads the AST. Rule 1 of
`docs/string-header-invariant-v0.md` §4.3 (rules 1 to 3). `uintptr_t` is the address type: a pointer
becomes one, and the gate watches where a `uintptr_t` or `intptr_t` value goes. Rule 1 counts
sites. A site is either

- a cast with castKind `PointerToIntegral`, or
- an `IntegralCast` (implicit or explicit) whose operand is spelled `uintptr_t` or `intptr_t` and
  whose destination is a signed integer of 64 bits or more after typedef resolution (`long`,
  `long long`, `int64_t`, `__int128`), unless the operand is itself a counted `PointerToIntegral`
  cast. So `(long long)(uintptr_t)p` outside a listed function is one site, and `long long x = u;`
  with a `uintptr_t u` is one. Conversions to unsigned or narrower types (`size_t`, `int`) are not
  sites. The operand's spelling is read from the child expression with parentheses skipped.

- **Exits** are `runtime/sprout_word.h:sprout_str_word_in` and `runtime/sprout_word.h:sprout_ptr_word`
  (`EXITS` in the script), keyed `file:name`: a same-named function in another file is not exempt.
  They are exempt from rule 1. `sprout_str_word` and `sprout_str_of_word` are macros over the
  `_in` functions, which take the caller's `__func__` for the HDRCHECK failure message.
- **Rule 2** (everywhere): a call to `sprout_ptr_word` fails when its argument, with
  pointer-to-pointer casts (`BitCast`, `NoOp`, implicit or explicit) and parentheses stripped, has
  at any layer the type pointer to `char`, `signed char` or `unsigned char`, whatever the
  qualifiers. So `"x"`, `(void*)"x"` and `s.hdr_p` all fail: a String leaves through
  `sprout_str_word`.
- **Rule 3** (outside `WRITERS` in the script, keyed `file:name`: `sprout_str_alloc`,
  `sprout_str_intern` in `sprout_runtime.c` and `sprout_str_of_word_in` in `sprout_word.h`): an
  `InitListExpr` or `CompoundLiteralExpr` of type `SproutStr` fails (`= {p}`, `= {0}`, designated,
  `(SproutStr){p}`), and so does any `MemberExpr` naming `hdr_p` on a `SproutStr` whose parent
  (parentheses skipped) is not an `LValueToRValue` cast (`s.hdr_p = p`, `&s.hdr_p`, `s.hdr_p++`,
  `+=`). A prvalue member passes, because it cannot be written: older clang (CI's Linux) puts no
  cast on `f().hdr_p`. A read passes: `s.hdr_p[i] = c`, `memcpy(s.hdr_p, …)`, `strlen(s.hdr_p)`.
  A pointer pun fails too: any `BitCast` (implicit or explicit), in either direction, between a
  pointer to `SproutStr` (typedefs resolved, any depth) and a pointer to a type other than
  `SproutStr` or `void`. `*(SproutStr*)&raw` builds a String from a `char*`; `*(char**)&s = raw`
  writes `hdr_p`. `void*` is exempt on both sides, so `malloc` into a `SproutStr*` and
  `memcpy(&a, &b, sizeof a)` pass.
- **`ADDRESS_CASTS`** lists functions whose casts are address arithmetic, address ordering or kernel
  tokens, one `# reason` each, keyed `file:name` (`runtime/sprout_runtime.c:region_find`), so a
  same-named static in another file is not exempt. A listed function is checked for:
  - **A1**: every `PointerToIntegral` cast in it has destination type spelled `uintptr_t`.
  - **A2**: it converts no `uintptr_t` or `intptr_t` value to a signed integer of 64 bits or more.
    A cast result that leaves through a field store, a call argument or a global has to pass
    through such a conversion, so this is what stops it.
  - It does not return an integer type of 64 bits or more (`long`, `long long`, `__int128`, or a
    typedef of one such as `uintptr_t` or `size_t`) and takes no pointer to one (an out-param like
    `long long* out_id`). A by-value 64-bit parameter is fine.
  - A listed name with no cast on the host, or no definition, fails.

  A name may carry one tag, `darwin` or `linux`: it is then read only on that host and ignored on
  the other, so a cast there fails rule 1. An unknown or second tag is malformed.
- Every `runtime/*.c` is scanned (a glob, like the justfile's `runtime_src`), so a new file is
  covered without editing the gate.
- `just test-runtime-word-casts` is the CI entry for this gate: its case (a) runs the checker on the
  real `runtime/`, and the other cases plant defects in copies of `runtime/` (a cast in an exported
  String producer, a cast in a function that has none, a stale entry, a function returning
  `long long`, `uintptr_t`, `long` or `intptr_t` or taking a `long long*`, a same-named static in
  another file, a cast in a new `runtime/*.c`, a stale or unknown platform tag, an A1 cast to
  `unsigned long`, A2 conversions through a field store, a call argument, an implicit local
  conversion and an `intptr_t`, a `sprout_ptr_word` outside `sprout_word.h`; for rule 2 a literal,
  a `(void*)` cast, `hdr_p` and an `unsigned char*`; for rule 3 an initializer list, `{0}`, a
  designated initializer, a compound literal, an assignment through `.` and `->`, `&s.hdr_p`, `++`,
  `+=` and a `sprout_str_intern` outside its file; a pun in each direction, through an alias and as
  `*(SproutStr*)&raw`) and check that each fails and names the decl; a
  `uintptr_t` to `size_t` or `int` conversion, a `sprout_ptr_word` of a non-char pointer, reading
  or filling through `s.hdr_p`, `malloc` into a `SproutStr*` (cast or implicit), `memcpy` between
  two `SproutStr` and the real writers must pass. It scans four
  trees (the real one, one with mutants, one with planted functions, one with rule 2 and 3
  functions) and re-reads each decl table
  through `--scan-cache` for the cases that vary only `ADDRESS_CASTS`. The cache is keyed on a hash
  of `runtime/*.c` and `*.h`. Case (a) passes `--scan-cache` with a file that does not exist yet, so
  it scans and writes and reads nothing, and its table serves the copy of the real tree. `just
  runtime-word-casts` passes no flag, so it never reads a cache. It is not listed in
  `ci-fast-gates` or `gate`; running it there too would scan the real tree a second time.

**What it does not check:** it stops the accidental cast, not an author who routes around it.
- Laundering through arithmetic into a non-address type. Example: a `uintptr_t` copied into an
  `unsigned long` or `size_t` variable (an allowed conversion) and converted to `long long` from
  there. The operand is no longer spelled `uintptr_t`.
- `memcpy` of a pointer into a word, and union punning: no cast node exists.
- A pointer reinterpreted through `void*` (`*(long long*)(void*)&p`): no `PointerToIntegral` node.
- A zero-initialised `static SproutStr` (`static SproutStr s;`): no initializer list exists.
- `memcpy` or a union into a `SproutStr`: no `hdr_p` member access or initializer is written.
- A `char*` laundered through a `void*` variable before `sprout_ptr_word` (`void* v = "x";
  sprout_ptr_word(v)`): rule 2 sees only the argument's own layers.
- A `char*` laundered through `void*` into a `SproutStr*` (`SproutStr* p = (void*)&raw;`): the
  pun rule exempts `void*` on both sides.

**It sees one platform.** The AST holds only the host's `#ifdef` branches, so a decl that casts under
`__APPLE__` or Linux only is counted on that host alone. Tag its `ADDRESS_CASTS` entry with that
host; an untagged entry is stale on the other. `just linux-run runtime-word-casts` checks Linux.

## Close-on-exec — `just cloexec-gate`

A program started by `proc_run`, or the analysis service, must not inherit the runtime's sockets,
pipes or files. Every descriptor the runtime creates is close-on-exec from creation, through the
`cloexec_*` wrappers in `runtime/sprout_runtime.c` (`cloexec_socket`, `cloexec_accept`,
`sprout_cloexec_pipe`, `cloexec_open`, `cloexec_fopen`), and `sprout_poll_init` uses `EPOLL_CLOEXEC`.
`fopen`'s `"e"` mode is not used: macOS accepts it and ignores it. Directories go through
`cloexec_open` plus `fdopendir`.

`scripts/cloexec_gate.sh` fails on a raw `socket`, `accept`, `pipe`, `open`, `fopen`, `opendir`,
`dup`, `dup2` and the like in `runtime/*.c`, whatever the first argument looks like (a name followed by
`(` is enough), on `epoll_create1` without `EPOLL_CLOEXEC` and on
`timerfd_create` without `TFD_CLOEXEC`. Comments and string contents are blanked first, so prose
such as `accept(2)` does not match, and `freopen` and `fdopen` are not matched.

- The wrapper bodies sit between `/* cloexec-gate: begin wrappers */` and
  `/* cloexec-gate: end wrappers */`; lines between them are not scanned.
- A line ending in `/* cloexec-gate: fork child */` is skipped. The `dup2` calls in the two fork
  children use it: `dup2` clears the flag on its target by design.
- The analysis-service child opens its log with `cloexec_open` (through `sprout_open_service_log`)
  and `dup2`s it onto fd 2, which stays inheritable by design so the exec'd daemon has it as its
  stderr. The `dup2` lines carry the fork-child marker. When the parent had fd 0, 1 or 2 closed, a
  pipe end or the log can be opened onto it; the child first moves each such descriptor above 2
  with `fcntl(F_DUPFD_CLOEXEC)` (`sprout_fd_above_stdio`), so no `dup2` is a no-op or overwrites
  another end. `tests/c_runtime/analysis_service_log.c` runs the service with each of fds 0, 1 and
  2 closed.

Known bypasses: a parenthesised name `(socket)(...)`, a macro or function pointer that hides the
name, and a call whose `(` is on the next line. kqueue is not inherited across fork and is not
checked.

`just test-cloexec-gate` plants one raw call at a time in copies of `runtime/` and runs lookalikes
that must pass. `tests/c_runtime/cloexec_fds.c` checks each wrapper and every open descriptor
after `tcp_listen`, and `tests/task_io_smoke/proc_run_fds.spr` counts what a child sees.

## GC safety linter — `just gc-safety-check --strict`

`scripts/gc_safety_check.sh` finds a function body by counting braces, so a miscount hides every
later function: the next definition is folded into the open body, and the linter reports "0 issues"
with fewer functions checked. A `'{'` in `json_parse_value`, part of the deleted C JSON parser,
hid ~118 functions that way (303 checked where 421 are). `strip_literals` drops char and string literals (with escapes) and
`//` and `/* */` comments, the latter across lines, before any brace is counted. As a backstop,
`drift` exits 2, with or without `--strict`, when a column-0 definition starts inside an open body,
when depth goes negative, or when the file ends inside a function. `GC_SAFETY_RUNTIME` overrides the
file checked. `just test-gc-safety-check` (in `ci-fast-gates`) lints fixtures where each decoy sits
before a defective function, and one per drift shape. Run it with `GC_SAFETY_SCRIPT=<old copy>`
`GC_SAFETY_KEEP_GOING=1` to see which cases an older linter fails.

## Render cost — `just render-cost-gate`

Paints 20 frames of a 200×50 screen through the real stack (`tests/cost/render_frame.sprout`) under
`SPROUT_DEBUG_ALLOC=1`, and fails when the run exceeds a budget of allocations **per painted cell**.
Every other gate asks whether the output is right; this one asks what it cost.

Added 2026-09-11, after a bug that every existing gate passed: three UCD table searches per painted
character, each slicing substrings per probe, ~100 ms a frame with a source file on screen. The
output was correct throughout. A person using `examples/tui_files.sprout` found it.

**It counts allocations, not time.** For a workload with no clock and no input the counters repeat
exactly — byte-identical across runs — which is what an absolute budget needs and what
`just bench-string-concat` cannot offer (its header says as much: a wall-clock number cannot carry a
fixed threshold).

Pick the shape from what you are pinning, because the repo now has both. A *complexity* claim — "the
cost must not depend on this input's size" — is a **ratio** of two timed arms, and
`tests/stdlib/test_byte_offset_cost.spr` shows how to make that non-flaky: vary only the size, take
the minimum of several rounds, allow an order of magnitude. A *constant-factor* claim — "one frame
must not cost more than this" — has no second arm to normalise against, so it needs a counter that
does not vary with the machine. Ratios catch a wrong exponent; budgets catch a bad constant. This
gate is the second kind, and today's bug was the second kind: correct complexity, 8× the constant.

**A ratio arm must not time a header-reading builtin.** CI sets `SPROUT_GC_HDRCHECK=1` for
every `test-*` shard, and under it `str_byte_len` validates the header with a `strlen` — so the O(1)
byte-length read that `string.byte_length` documents is O(n) exactly where the gate runs. A
`string.take` guard built on it measured 1.0x locally and 164x on CI (255x locally once the flag
was set); an earlier `sprout_cstr_byte_len` revision failed the same way at 389x. The comment on
that helper in `runtime/sprout_runtime.c` is the primary record. Run a new ratio gate under the flag
before trusting it — `SPROUT_GC_HDRCHECK=1 just test` reproduces CI.

The flag also makes the **sweep** costlier: since 2026-09-26 it checks every slot boundary against
the slotmap. Measured on `--emit-ir stdlib/compiler/ast_to_ir.sprout`, interleaved, min of 5:
2.18s with the flag off, 2.44s on without that check, 2.60s on with it — the walk check is +6% and
the flag as a whole +19%, most of it the older CSTR `strlen`. So a collection-heavy arm pays a
constant factor on CI it does not pay locally. Same rule, same reproduction command.

**`gc_swept` is the load-bearing counter, not `sprout_obj`.** Verified by building the probe against
the pre-fix `grapheme`: objects came out *identical* at 18 per cell, swept at 106 against 42.
`sprout_obj` does not count cstr allocations, and that bug was `str_slice` churn — an objects-only
budget would have passed it.

**The floor matters as much as the ceiling**, because "cheap" and "did nothing" are the same number
to a budget. A probe whose list renders no rows scores 5 and 6 against a ceiling of 26 and 60 — green,
measuring an empty screen, with nothing else in the repo exercising `tests/cost/`. Both bounds are
asserted, and both were verified to fire.

**Two properties of the fixture are load-bearing.** Every frame's content differs, because
`diff_to_ansi` emits only changed cells: a repeating screen emits nothing from frame 2 on, which
leaves the whole ANSI-emission half outside the budget at ~1% of the total while looking covered.
And one row in three is non-ASCII, because the ASCII fast path means Latin rows never reach a UCD
table, so an all-ASCII corpus cannot see a regression in the table path at all. Both were found by
review *after* the first version shipped with neither.

The budget is generous on purpose: it catches a 2× arriving unnoticed, not ordinary churn, and the
observed value prints on every run so drift is visible long before the ceiling. A legitimate change
that crosses it moves the ceiling in the same commit, with the new number in the message — the same
discipline as a golden, for the same reason. Exact values are deliberately **not** pinned: the gate
must also pass on CI's Linux x86_64.

## Json parse cost — `just json-cost-gate`

Prices `stdlib.json.parse` per input byte (`tests/cost/json_parse.sprout`, `scripts/json_cost_gate.sh`),
the render-cost gate's shape. The probe builds a ~4 MB glTF-shaped document in memory (six-key
accessor objects, nodes with escaped names, objects of 80 distinct keys so the Set regime past
`scan_limit` runs). Building the text with `++` chains allocates 75 MB of arena bytes, against
95 MB for the parse (objects: 0.12M against 2.66M), so the probe runs twice, with and without the
argument `parse`, and the budget is on the **difference** of the two `SPROUT_DEBUG_ALLOC` reports.

Budgeted: `arena_bytes` and `gc_swept`, never `sprout_obj` alone, which does not count cstrs (the
key and number slices). Swept is per KiB because per byte it rounds to 0 or 1. Observed on the
delta: 24 arena bytes and 852 swept per KiB (25 and 903 before key sharing); ceilings 34 and 1265,
floors 17 and 600. The floors guard against a probe whose parse stops early; a `values` count and
an `error=` line in the probe's output are checked for the same reason.

**Records arm.** Those ceilings sit above the pre-sharing figures, so they cannot see sibling
records stop sharing key strings. A second document (arguments `records` / `records-parse`)
repeats four ~200-byte keys around small ints, so keys dominate an unshared parse: 880 arena bytes
per KiB shared, 1959 unshared. Ceiling 1230, floor 440; it fails a parser without sharing.

Added with the #942 fix (75 MB in 4-5 s). On the pre-fix parser the same probe measures 43 arena
bytes and 1616 swept per KiB, so both ceilings fail it. The delta repeats exactly, but it is not a
pure parse-only count: the parse run sweeps some of the build's garbage at different points than
the build-only run does.

## Dict and Set tree — `just dict-invariant-gate`

Every `Dict` and `Set`, the compiler's own included, is the prelude's weight-balanced tree
(`dtree_*` in `stdlib/prelude.sprout`; ordmap-v0 stage 3). The deleted `stdlib.ordmap` had an
exported `valid`; the prelude exports nothing for it, and a wrong stored size feeds `dtree_balance`'s panic arms while a
degenerate tree only recurses to its height, so a test that compares entries sees neither.
`scripts/dict_invariant_gate.sh`, in `just test` (so `just dod`), `just gate` and `just ci-fast-gates`:

- **corpus.** A stand-in stdlib root, a copy of the real one whose prelude gets `dict_valid` and
  `set_valid` appended (`tests/dict_invariant/valid.fragment`; same device as the stand-in roots in
  `scripts/package_resolution_gate.sh`). `tests/dict_invariant/corpus.spr` runs a seeded model corpus
  against a sorted association list and checks, after every step, the order, every stored size and the
  balance bound (delta 3, ratio 2), `entries`, `keys`, `values`, `get`/`get_or` on every model key,
  `dict_size`, `dict_is_empty`, `dict_min_entry`/`max_entry`, and `dict_lookup_ge`, `dict_lookup_le` and
  `dict_range` (against a scan of the model) at probe keys: keys below and above the model, five sampled
  from it, and the key the step touched. A `Set` has the same checks with `set_min`/`max`/`is_empty`. The
  steps are random set/remove/update walks, ascending, descending and zigzag builds, each drained in two
  orders, `++`, `dict_union`, `dict_diff`, `dict_intersection` and `set_union`, `set_diff` and
  `set_intersection` over every pairing of empty, 1, 2, 5, 17, 40 and 90 entries,
  `from_list`, `fmap` and the `Filterable` functions, and the prefix scan. The model code is generic in the
  key: the walks, the `++` grid and the `Set` walks and grid run again on `Int` keys from `-space/2` up, so
  an order that compared keys as text would disagree with the model. It tests the shipped code, not a copy
  of it.
- **alloc.** `dict_remove` and `set_remove` of an absent key, and `dict_update` of an absent key that `f`
  leaves absent, return their input: the runtime's `SPROUT_DEBUG_ALLOC` counters (`sprout_obj`, `closure`,
  `vector`, `arena_bytes`) match across two runs of `tests/dict_invariant/absent_remove.spr` that differ
  only in 0 and 1000 calls. On the C-map prelude the same arm reads 2000 more objects (a box per call); a
  `dict_update` that path-copies on an unbound key reads 2000 more objects and 96000 more arena bytes.
  The fixture runs one update first: the runtime allocates a nullary constructor once, on first use, and
  that one object would show as a difference between 0 and 1000.

Red-verified 2026-12-06 with `SPROUT_DICT_GATE_PLANT`, which breaks the stand-in prelude on purpose:
`size` (`dtree_bin` stores `+ 2`) aborts the corpus in `dtree_balance`'s panic arm ("double_left without a
middle subtree"), `balance` (`6 * sl` for `3 * sl`) fails 2980 of 5256 steps, `rotation` (`9 * dtree_size(rr)`
for `2 *`) fails 564. A plant that matches nothing exits non-zero, so a prelude edit that moves the text it
breaks cannot turn the check vacuous silently. Never set in CI. Re-run on the generic tree (A2a, 8340
steps with the `Int` half): `size` aborts the corpus the same way, `balance` fails 4343 steps, `rotation`
fails 669. The A2b operations were red-verified by breaking a copy of the prelude: `dict_range`'s upper
bound (`>= 0` for `> 0`), `dict_lookup_ge`'s exact-match arm, `dict_intersection` dropping its key, and
`dict_max_entry` answering `Nothing` fail 5808, 5808, 284 and 8930 of its 9712 steps.

## Compiling one long block — `just rooting-cost-gate`

Prices the **compiler**, not a compiled program. Compiles three fixtures that differ only in the length
of one list literal (`tests/cost/rooting_block_{small,large,huge}.sprout`, 60, 120 and 240 elements) and
bounds the **difference per added element**, so the several hundred thousand allocations it takes to
compile the prelude cancel instead of entering the budget. An absolute number would drift as the
compiler grows until it guarded nothing. The third fixture exists so the per-element figure can be
computed twice and compared — see §A third quadratic below for what one measurement cannot see.

**It measures stage-2, not stage-1, and that is the whole gate.** §Reseed before you diff applies to
every `bootstrap-from-seed` gate, but it bites hardest here: for the others the subject is a compiled
*program*, so a stale seed degrades the measurement; here the compiler **is** the subject, so stage-1
would price the pre-edit pass and report "within budget" for a reintroduced quadratic — total vacuity,
not partial. `just gate` also runs this gate *before* `verify-bootstrap-fixed-point`, so a stale seed
would be caught only after it had reported green. Depending on `build-stage2` removes the trap instead
of documenting it: `_build-stage` has no no-op guard, so stage-2 is always relinked from the working
tree. Verified by reintroducing the quadratic without reseeding and confirming the rebuilt stage-2
carried it (RSS 88 MB → 1907 MB).

Added 2026-09-28, after two independent quadratics in the same shape — per-op cost in a single basic
block — made `tests/stdlib/test_bigint_vectors.spr` (330 assertions in one `run_suite` list) cost
1.5 GB to compile. `ir_rooting` materialised a live-set per op and asked `roots_across` for the whole
live set at every trigger; `ir_lowering` rendered IR text with right-nested `++`. A generated vector
suite is one 13k-instruction function, so both scaled with the literal while the emitted IR stayed
linear. **Every output-checking gate passed throughout** — golden IR was byte-identical before and
after the fix. It surfaced only as the OOM backstop SIGKILLing a parallel test worker, which reads as
`COMPILE FAILED` with empty stderr: indistinguishable from a real compile error, and nearly filed as
a regression in an unrelated PR.

**Three arms and a growth check.** The rooting pass had its own arm, `map`, sharp and stable: 4076 per
element before the rooting fix against 300–301 after, reproducing to ±0.3% across builds, and it *rose
with every element added*. It counted allocations in the C map, which is what `Dict` and `Set` were, so
it went when they became the prelude's tree (ordmap-v0 stage 3, PR A1): `map` read 0 there, and the
runtime stopped reporting the field when the C map was deleted (PR B). The
pass's allocations are `sprout_obj` now, and the objects arm and its growth bound price them.

*Premise test for dropping `map`* (2026-12-06, stage-2 on top of A1). The pass's old shape, a live
set materialised per trigger (`live_set_after`: every name of the block's last-use index with a last
use past op `i`, inserted into a `Set`, then `roots_across`, `push_pop_trigger` and `pop_dead_top` read that set in
place of `live_after_at`'s query on the index), put back in `ir_rooting.process_op`. Clean A1: objects
1124 per element, growth 101/100, arena bytes 66610, closure applications 100/100. With the live set
back: **23565** objects against the ceiling of 3000, growth **213/100** against 105, **1049866**
arena bytes against 250000 (growth 214/100), closure applications 191/100 against 125. The objects arm
fails on its ceiling *and* on its growth bound, so `map` was not the only arm that saw the quadratic;
the change was reverted, not committed. What the objects arm cannot tell apart is this from an op
accumulator copying itself: both move objects and bytes, and its failure message names both.

`arena_bytes` is the only arm that can **separate** `ir_lowering`'s two concatenation forms — though not
the only pass it sees, which §A third quadratic below corrects. The two concatenation forms
allocate the same *number* of objects and differ only in bytes copied, so no count separates them:
reintroducing right-nested `++` in `ir_lowering.lower_ops` moves peak RSS from 88 MB to 1907 MB while
`gc_swept` moves 7650 → **7628** and `map` 300 → **300**. `arena_bytes` moves 249,472 per element →
**1,475,716**, a 5.9× separation that grows with block size. Red-verified by reintroducing that
quadratic alone and confirming the gate fails on the byte arm while `map` and `gc_swept` stay inside
their budgets.

It is named for the allocator it covers, and the name is load-bearing. `arena_bytes` is what
`sprout_gc_alloc_block` hands out; Vector element arrays, `Bytes` payloads and Builder chunk arrays
are plain `malloc` behind `sprout_alloc_counted` and land in `offarena_bytes`, which this gate
REPORTS nothing about and does not budget — the compiler barely touches those paths (3.5 MB against
166 MB here), so there is no measured number to set a ceiling from. A `Bytes`/`Builder` workload
needs its own fixture before that arm means anything.

`gc_swept` is floored only, and that floor is a **fixture check, not a churn detector**. An earlier
revision of this entry claimed it separated the two by 1.7×. That was wrong, and the error is why the
byte arm above was verified the way it was: the 11707 figure it compared against came from *master's*
binary, which carried **both** quadratics, so all the movement was the rooting fix. A counter that
shifts when you fix two things at once has not been shown to see either — reintroduce the one
regression alone and re-measure. (`ulimit -v` is not settable on macOS, so a peak-RSS arm was never
available; the byte counter is what closed this, not a memory limit.)

Floors are asserted as well as ceilings, for the reason the render-cost entry gives: if an edit leaves
the two fixtures the same size, the delta collapses and the ceilings stay green over nothing.

### A third quadratic sat inside a green ceiling for as long as the ceiling existed

The three arms above each name a pass, and between them they missed one. `ast_to_ir` threaded the open
block's ops as a `List IROp` and appended one op at a time — `list_append(cur_ops, [op])` at 94 sites —
so every op copied the block emitted so far. Per-element `sprout_obj` measured **10454 / 19643 / 38002**
at block sizes 120 / 240 / 480: doubling as the block doubles, which is the signature of a quadratic
whatever the absolute figure is. `map` never moved (303 → 343, flat), because the rooting pass was
innocent (`map` is gone now; the objects arm prices the rooting pass too). `arena_bytes` *did* move, and was inside a ceiling of 550,000 the whole time at 397,637.

Two lessons, and the second is the one that cost the time.

**A ceiling measured at one size cannot tell a big constant from a growing one.** 397,637 against
550,000 reads as 28% of headroom used. It was really a number proportional to block length, so the
same gate would have gone red on a fixture twice as long and green again on half — a property of the
fixture, not of the compiler. This is why there is now a **third fixture**
(`tests/cost/rooting_block_huge.sprout`, 240 elements) and a **growth arm**: the per-element figure is
computed twice, over 60→120 and over 120→240, and their ratio is bounded. Flat is 1.0 and quadratic
2.0. The first bound was 15/10 on both counters, red-verified at **18/10** on the pre-conversion
compiler for both objects and bytes, green at 11/10 and 13/10 after. It is now in hundredths, with
objects at 105 and bytes at 106, and closures have their own arm at 125 — see the front-end,
rooting and fixture paragraphs below for why.

A shape arm can go vacuous the same way a ceiling can, and the first version of this one did: it only
tested `-gt`, so a truncated `huge` fixture collapsed its delta to zero, read as *perfectly* flat, and
passed. Review caught it. Three things close it, and they are the same three every other arm here
already had. The element counts are **counted from the fixtures** rather than declared in the script,
so the coupling is not a comment saying "change one, change all three". The doubling is **asserted**
before any compile, because the ratio only means "cost of doubling the block" while the sizes double.
And the second delta is **floored** like the first, since a ratio is only as meaningful as its
numerator. The floors also now run *before* the growth arm: the arm divides by the first-delta figure,
and a collapsed fixture pair used to reach it as a sentinel that reported the collapse as a quadratic —
the wrong cause, in the gate whose own entry is about wrong causes.

**An arm attributed to one pass can be driven by another.** This entry said `arena_bytes` "covers
`ir_lowering`, and it is the only arm that can", which was true of what it *separates* and false of
what it *sees*: moving the accumulator to `ListBuilder`, with `lower_ops` untouched, took it
397,637 → 108,996 per element. Objects and bytes both fall for an accumulator fix and only bytes fall
for a string fix, so the two arms read together are the diagnosis; the failure messages now say so,
because the byte arm's old advice pointed exclusively at string building and would have misdirected
anyone who hit it this way.

`sprout_obj` is now budgeted (3000 per element against 1434 observed), and `arena_bytes` retightened to
250,000 — the old 550,000 was set around a quadratic.

**The residual was the front end, and not where it was looked for.** The objects ratio stayed at 11/10
after the fix. Split by phase, `bundle` (lexing included) was flat to 1920 elements, and `check` was
quadratic. Varying the element showed it was only elements holding a `++`, which carries a
`Semigroup` dictionary. `verify_dispatch` gathered its per-call outcomes as
`list_append(collect_expr(h), collect_exprs(t))`, and `list_append` copies its left side. So each
nested `Cons` of a list literal copied every outcome below it. Threading one `ListBuilder` through
the walk took `check` to a flat 976 objects per element, and the ratio to 107/100.

That is also why the arm moved to **hundredths**: tenths floored 119 and 107 to 11 and 10, too close
to set a bound between. Objects were bounded at 112 and bytes at 150. The last 7 in the objects figure
was blamed on the fixtures' digits; it was the fixtures' headers (below).

**The rooting pass was cubic, and the gate read it as flat.** `--emit-ir` took 4.9 s at 480 elements
and 37 s at 960. At every trigger `roots_across` walked every value in scope and ran `list_member`
against the root stack for each one. This entry first said that scan allocates nothing. It does: each
`list_member` call builds its `Eq String` dictionary as a fresh closure. The report printed
`closure=` all along, and no arm read it. Per-element closures went 1212 → 2382 per doubling, and the
same closures were most of the byte growth, 130/100.

Only values defined since the last trigger can need a root. A value passed over at a trigger was dead
after it, and liveness only shrinks within a block; a value pushed is still rooted or was popped dead.
Scanning just those gives byte-identical IR, 36 closures per element at every size, and 0.34 s at
960 elements. The new **closure growth arm** bounds it at 125/100, and bytes tightened to 125. That
arm sees the comparisons, not the walk: a rewrite that drops `list_member` but still visits the
whole scope per trigger applies no closure and would pass.

**The closure arm counts applications, not allocations.** It first read `closure=`, which moved only
because each `list_member` call built its dictionary as a fresh closure. A capture-free closure is a
static constant now ([static-closures-v0.md](static-closures-v0.md)), so that count stops seeing the
comparisons. The arm reads `closure_apply=` instead, which `sprout_closure_arity_check` bumps under
`SPROUT_DEBUG_ALLOC`: the comparisons themselves. Measured on 2026-10-23 (stage-2): 211 → 212 per
element (100/100), floor 105, the growth bound unchanged at 125/100.

**The fixtures differed in more than element count.** Profiled by allocation site, the remaining
byte growth had two sources. `ir_lowering.walk_ops_for_globals` appended each string global to the
function's growing globals text, 8,550 → 17,088 bytes per element: one literal per element, so
quadratic. And `rooting_block_huge.sprout` had a three-line longer header comment than its siblings,
while `strip_headers` re-scanned from byte 0 at every header line, so those lines read as 901 bytes
per element of growth — and as the objects arm's 7, which this entry had put down to the digits.
Collecting the globals as parts and joining once, scanning the header once, and making the headers
identical took bytes to 102/100 and objects to 100/100. The gate now fails if the headers differ,
and the bounds are 105 (objects) and 106 (bytes).

The fix is `ListBuilder IROp` rather than a hand-kept reversed list, because the file was *already*
carrying both conventions under one type: `translate_expr` held `cur_ops` in source order while
`bind_ctor_field_args` held it reversed with the difference recorded only in a comment, and the boundary
between them reversed the list back and forth. A `wrap` makes the compiler enforce what the comment
asked for — and the whole conversion is verified by emitting byte-identical IR for all 73 compilable
fixtures under `examples/`, `tests/smoke_shapes/` and `tests/cost/`.

### `fnspec` was a fourth

With `fnspec` on, the growth arm read 140/100 (limit 105): objects per element 1565 over 60 to 120
elements and 2377 over 120 to 240, against 703 and 707 with the pass off. The fixtures hold no
site, so it was analysis. `fn_admit` numbered each lambda by counting the lambdas in the callee and
the earlier arguments at every call, a walk of each subtree. A list literal is a chain of nested
calls, so each element was counted by every call above it. The walk now reads the count off its
own traversal, and a unit test (`tests/stdlib/compiler/test_fn_admit_sites.spr`) pins the labels
and the order of the sites on chains 300 deep. Per element 770 then 774 (off: 703, 707), growth
101/100. The emitted IR, the trace and the census are byte-identical before and after.

### The push-count arm reads what the pass emits

Every arm above prices the compiler, on one block, where "pushes per block" and "pushes per
function" are the same number. None could see
[frame-slot-rooting-v0.md](frame-slot-rooting-v0.md)'s subject: a heap value that lives across many
blocks was pushed again in each block that held a trigger, so the emitted pushes grew with blocks ×
live values while compile cost stayed flat.

`tests/cost/rooting_frame_chain.sprout` is one self-tail-recursive function over a chain of 24
`if`s — 127 blocks, 25 `++` — with two carried heap parameters and a heap value live into each
next `if`. The gate compiles it, cuts out that function's `define`, and counts calls to the two
push functions. The ceiling is the count derived by hand in the fixture's header, not a budget:
**exactly one** `sprout_gc_push_scan_root` (the frame, which `tag` earns by being live across every
later `++`) and **23** `sprout_gc_push_i64_root`, one per stage but the last. Each stage's carried
value is dead after its `++`, so it takes no slot, and the `++` call exposes its operands, so the
stage pushes it once, in the one block that appends it. A push beyond that is a value rooted again
in a block it only passes through. The pre-frame compiler pushed **50** in this function
(2026-10-26, run through this gate: it fails the scan-root check and the ceiling). Floors on blocks
(100) and appends (24) keep the fixture from going vacuous.

It reads the emitted IR of a stage-2 compile, like the arms above, so it needs no reseed first.

### Effect-row arms

Five more fixture families price a call's row ([effect-handlers-v0.md §6.10](effect-handlers-v0.md)):
the roots walk in `unifier.effect_at_floor_unreached`, and variables kept in rows. All read objects
and arena bytes per counted line, with a growth ratio.

- `effect_rows_{small,large,huge}.sprout`: one list literal of 15, 30 and 60 groups of four
  effect-polymorphic calls. Stage-2, 2026-12-02: 5036 / 5040 objects and 302,530 / 306,608 bytes
  per group, growth 100/100 and 101/100 (budget 106).
- `effect_rows_nest_*`: 20, 40 and 80 nested lambdas calling `both` through the outermost
  parameter. 2186 / 2909 objects and 172,646 / 278,666 bytes, growth 133/100 and 161/100 (budget 180). Nesting alone, with
  `inc(a)` for `both(f, inc, a)`, reads 140/100 on the same compiler, so this arm sees a jump above
  that baseline, not a drift. The roots walk adds about 1% to its per-lambda objects.
- `effect_rows_field_*`: 15, 30 and 60 groups of two reads of a field of an untyped parameter, each
  followed by a call through the read (`r.step(i)`, `both(r.step, inc, i)`), receiver fixed at the
  end ([§6.12](effect-handlers-v0.md)). Reads of one field of one receiver share a variable, so the
  pending list stays one entry long: 1874 / 1875 objects and 117,872 / 119,297 bytes per group, growth
  100/100 and 101/100 (budget 106). Before sharing, each read added a row variable and an entry
  every `both` call walked: 4939 / 10026 objects, growth 202/100.
- `effect_rows_fields_*`: three fields read through two untyped parameters, four pending pairs, 15,
  30 and 60 groups of three reads. 2925 / 2924 objects and 186,436 / 190,060 bytes per group, growth
  99/100 and 101/100 (budget 106). It sees a cost per call that grows with the pending pairs.
- `effect_rows_cells_*`: a `do` block of 20, 40 and 80 stateful locals, each `r <- ref_new(\_ -> ())`
  read through a call inside a lambda ([§6.15 item 7](effect-handlers-v0.md)). Each local is a root,
  so a call walks every root bound before it. 2812 / 3353 objects and 172,409 / 222,639 bytes per
  local, growth 119/100 and 129/100 (budget 150). The same block without the roots is flat, 100/100
  and 102/100, so the arm sees the walk. A chain of `let`s in place of the `do` would add the
  superlinear baseline below.

### Handle arm

`handle_ops_{small,large,huge}.sprout` (`price_handle_ops`): one `handle` over an effect of 25, 50
and 100 operations. The entry function takes one parameter per five operations and each branch
captures `x` and its group's parameter, so the union of captures grows with the operations (6, 11
and 21 slots; [compiler-internals.md §Handler frames](compiler-internals.md)). Translation sorts
the branches into declaration order, builds capture slots over the union of all of them and lifts
a function per branch, so work that scans the operations or the captures per branch is quadratic
in their number.

It prices the **back half** (the full compile less `--phase lower`, which stops where translation
starts) and the **front end** (`--phase lower` alone) as separate arms, so neither buries the other;
per operation the back half is about 43% of the objects and 56% of the closure applications.
Three counters, because a scan shows in different ones: a lambda search applies a closure per
element and allocates nothing, a list rebuilt per branch allocates, a string built per branch is
bytes.

Stage-2, 2026-12-12, per operation over 25 -> 50 and 50 -> 100: 910 / 956 objects, 70,337 / 72,614
arena bytes, 284 / 284 closure applications; growth 105/100, 103/100 and 100/100, budgets 106 each.
The points above flat come from the entry function's own parameters: branches that capture only
`x` give 104/100 for objects. `ir_lowering.mk_slot_stores` joins the frame's code-pointer stores
once, so bytes are near flat. **Red-verified** with a pass in `translate_handle` that filters the
union of captures once per branch with a lambda: closure applications 109/100, over budget, while
objects and bytes stay at 105/100 and 103/100, so only the closure arm sees it. **Blind spot:** a
scan that is hand-recursive, allocates nothing and applies no closure moves none of the counters.

Front end, stage-2, 2026-12-19, same doubling: 1206 / 1234 objects, 46,265 / 47,612 arena bytes,
222 / 224 closure applications; growth 102/100, 102/100 and 100/100, budgets 105 each; ceilings
at twice the observed per-operation cost, floors at half, as for the back half.
**Red-verified** with the three per-branch scans back (`infer.handle_arms` searching the operations
with `find` and `list_member`, `handle_missing` filtering them against the covered list):
1263 / 1363 objects, 336 / 450 closure applications, growth 107/100, 109/100 and 133/100, over
budget. The arm's FAIL names `infer.handle_arms`, `handle_missing` and `unifier.solve_handles`,
and how to bisect: `--phase bundle`, then `--phase check`, on the same fixtures.

The `let` and `if` shapes live in the many-functions gate below: one block holding many of either
is already superlinear in the rooting pass (BACKLOG, "Chained `let`" and "A long `match`").

## Compiling many functions — `just scc-cost-gate`

The rooting gate's fixtures are one function, so it cannot see a cost that grows with the number of
functions. This one compiles a tail-call chain of 40, 80 and 160 top-level functions
(`tests/cost/scc_chain_{small,large,huge}.sprout`) and bounds objects and arena bytes per added link,
plus their growth when the chain doubles. Same method as the rooting gate: allocation counts, fixture
differences, link counts read from the files, identical headers asserted, stage-2.

It exists because mutual TCO's Phase B found its SCCs by asking "does f reach g, and g reach f?" for
every pair, one graph search per question. That is cubic in chain length: 400 links took 48 s and
33.6 GB of arena (2026-10-04). It was also 55% of the compiler's self-compile allocation, unseen,
because the IR was right. One Kosaraju pass (`scc.sccs_in_dependency_order`): 0.49 s and 362 MB.
On the gate's fixtures, pairwise read 231/100 objects and 264/100 bytes at 2x chain length; the
single pass reads 100/100 and 101/100.

**Each link passes an annotated lambda.** Inference turned the whole type environment into a list
for every lambda, twice, to pick out its `@qualalias:` and `@aliasty:` markers
(`infer.aliases_for_annotations`): 18% of self-compile allocation. `dict_entries_with_prefix` reads
only the run of keys with the prefix. Per link: 21464 objects and 797 KB before, 5404 and 258 KB
after (2026-10-05). Growth read only 109/100 and 108/100 — the environment is mostly the prelude, a
constant — so the ceilings caught it, not the growth arm. Annotated, so the fixture keeps pricing
alias resolution if unannotated lambdas ever skip it.

**`fnspec` is on in the numbers.** Each link's lambda is a call that passes a function, so the
pass copies `apply1` for it until the program budget `B_p` is spent and declines the rest
(`budget_p`): 33 copies and 12 declines at 40 links, 34 and 51 at 80, 40 and 125 at 160, 76 and 569
at 640. The pass's own analysis and admission cost about 550 objects per link at every size
(measured with the pass stopped before `build`).

The may-trigger summary used to cost more per link as the copies grew. It moved one call edge per
round (`fixpoint_iterate`), so a chain of k non-allocating functions took k rounds, and the admitted
copies make the chain long. Per link it read 7181, 7834, 8416 and 9827 objects at chains of 40 to
80, 80 to 160, 160 to 320 and 320 to 640 links (growth 109/100, against a limit of 110; 337,648
arena bytes per link at 40 to 80), and
`fixpoint_iterate` held 179 of 903 samples at 640 links with the pass on and 4 of 342 off. It is now
one reverse-edge walk from each local trigger (`ir_rooting.solve_may`, O(N + E)). Stage-2,
2026-12-27: 5951, 6065, 6151 and 6252 objects (off: 5373, 5390, 5464, 5550), growth 101/100 on
both counters. The gate's own run, between 40 and 80 links: 5970 objects and 278,370 arena bytes
per link with the pass on, 5392 and 252,691 off. Ceilings at twice the observation, floors at half, as for the other
families: 11,900 objects and 557,000 bytes, floors 2975 and 139,000.

**The arities alternate 1, 2, 1, 2.** Phase A once ran one search per same-arity tail edge, quadratic
on a same-arity chain, and alternating kept it out of the measurement. Phase A now reads the SCCs
(`ast_to_ir.mutual_scc_ids`), and the alternation no longer keeps anything out.

**A second family prices initialisation order** (`tests/cost/let_chain_{small,large,huge}.sprout`,
the same 40, 80 and 160 links). Link `i` is `let v_i = link_i(1)`, written above `fn link_i`,
which reads `v_(i+1)` and calls a class method: every `let` waits on a later one, so
`init_order.order_lets` walks the whole chain and permutes every `let` slot. Per link, stage-2
(2026-12-27, `fnspec` on, after `scalar_copies`): 5532 objects and 257,535 arena bytes, growth
103/100 and 103/100 (`SPROUT_OPT_OFF=fnspec`: 5504 and 256,228). A graph pass
that rebuilt a whole-program table per node, or re-searched per `let`, shows in the growth arm.
The pass costs about 3% of the objects of a compile.

**Two families price effect rows** ([effect-handlers-v0.md §6.10](effect-handlers-v0.md);
`tests/cost/effect_rows_fn_*` and `effect_rows_group_*`, 20, 40 and 80 links). Each link of the
first calls through a `let` local, an `if`-joined local and a parameter; the second is one group of
unannotated mutually recursive members that fold a list, so every call may walk 3N roots. Per link,
stage-2 (2026-12-27, `fnspec` on): 5716 objects and 231,839 bytes (growth 103/100, 103/100), and
7284 objects and 346,318 bytes (104/100, 103/100); with `SPROUT_OPT_OFF=fnspec`, 4937 and 196,836,
and 6350 and 302,570. The walk allocates nothing per root, so these arms see what
it or the rows it leaves make grow.

`ci-fast-gates` runs it in one `just` call with `rooting-cost-gate`: both depend on `build-stage2`,
which always relinks, and two parallel entries would write the same binary at once.

## Splitting record lets — `just rec-inline-cost-gate`

Prices `rec_inline` per record let in one block (`scripts/rec_inline_cost_gate.sh`,
`scripts/gen_rec_inline_cost.py`, `tests/cost/rec_inline_pass.sprout`). It exists because the pass
split a record let by scanning and copying the rest of the block, so N record lets cost N^2 and, with
a per-binder list copy, N^3: 1000 record lets in a `do` block took 48 s and 67 GB of arena, and
nothing that reads the output noticed ([record-sra-v0.md §10.7](record-sra-v0.md)).

**Method.** The probe is a compiled Sprout program that checks the file named by its first argument,
then runs `rec_inline.expand_program` on it, or, for `baseline`, does not. The budget is on the
difference of the two `SPROUT_DEBUG_ALLOC` reports, as in the Json gate, and for a stronger reason: the
front end and the passes after `rec_inline` are not linear in a long block (BACKLOG, "Chained `let`"),
so a gate on the whole compile would bound them, not this pass. It builds with stage-1: the pass is
in the probe's source, so the seed's age does not matter.

**Three families**, each N = 100, 200 and 400 record lets of `P(x, y)` read only by field: a `do` block
with a read after each let, a `let..in` chain read all at once at the bottom (every variable is read
beyond all the lets after it, the worst case for a rescan), and `special`, that chain with two record
lets named like callees, one at the top and one at the bottom. Per record let, between sizes: ceilings of
660 objects and 28,000 arena bytes (`do`), 600 and 26,000 (`let`), 800 and 36,000 (`special`); floors about a
quarter of the ceilings; growth at 2x length at most 110/100. The probe prints the nodes it ended with, and
the gate fails if the pass left no fewer than the baseline had, so it cannot price a pass that split nothing.

**Why `special` is its own probe.** A binder named like a callee is a name `Ctx.special` holds, and the
batched scans decide such a record let alone ([record-sra-v0.md §10.7](record-sra-v0.md)). The bundler
renames a local named like a prelude value or an extern and a program's own functions are dotted, so the
bundled probe cannot make one: `tests/cost/rec_inline_unbundled.sprout` runs the front end without it
(lexer, parser, `checker.typecheck_typed`, `lowering.lower_program`), as the tests of `test_rec_inline_pass.spr`
do, and the fixture's callees `scale` and `sum_p` are the names. That probe also counts the calls of those two
left in `main`: the gate fails unless the baseline has some and the pass leaves none, so a fixture whose
names stopped being callees (a size cap, a changed eligibility rule) cannot price a pass that never saw a
special binder.

**Evidence** (2026-12-26). Chain walk: 316 objects and 13,667 bytes per `do` let, growth 104/100 on
both counters; 287 and 12,339 per `let..in` let, growth 104/100 and 105/100 (the sets and dicts it reads
are trees). The one-let walk, on the same fixtures: 156,311 objects and 5.3 MB per `do` let at the
first size, growth 380/100 and 372/100; 83,320 objects, growth 369/100 and 358/100 for `let..in`. Both
fail the ceilings and the growth arm. The `special` chain: 398 objects and 18,205 bytes per let, growth
103/100. The same chain on the code before special lets were decided alone (a chain with any special
binder walked one let at a time): 25,148 objects and 1.24 MB per let at the first size, growth 205/100;
it fails all three arms.

`ci-fast-gates` runs it as its own entry: it builds its own probes (bundled and unbundled) and shares
nothing with the stage-2 entry.

## Root verifier — `just verify-roots`

`ir_verify.verify_rooting` checks one rooted `IRFunction`; `SPROUT_VERIFY_ROOTS=1` makes
`ir_pipeline` run it on every function right after `ir_rooting`, print each violation to stderr
(`fn`, block, op index, value) and fail the compile. Unset, it costs one env lookup per function.
The recipe compiles every `tests/smoke_shapes/*.spr`, every example and the compiler itself with
the variable set, on stage-2 so the verifier is the working tree's.

**Checks.** Liveness is recomputed here as a fixpoint over the whole CFG, so it holds with the
`IRTcoBack` back-edge; a phi operand is a use at the end of its predecessor. Then, per block: at
every GC trigger each heap value live after it (not its own result), and each heap operand of an
operand-exposing op, is rooted; `IRUnroot n` never pops more than is pushed; no SSA value is live
into a TCO loop header (the slots are not SSA values).

**Frame rules** ([frame-slot-rooting-v0.md](frame-slot-rooting-v0.md)). The frame is the bottom
entry of the root stack. The entry block starts with an empty stack and `IRFrameEnter` pushes the
frame; every other block of a function with a frame starts with the frame alone. A value is rooted
at a trigger if it is on the stack, **or** the frame is registered and the value either owns a slot
(some `IRFrameStore` names it) or is the `IRTcoLoad` result of a frame-backed TCO slot
(`IRFrameSlot`). Violations, one line each:

- a trigger while the frame is not registered (before `IRFrameEnter`, or after a pop);
- a slot owner defined and not stored before the next trigger, or never stored in its block;
- the terminator: a non-exit block must end with exactly the frame, an exit must have popped it
  (the exits are the blocks whose last op has no in-function successor, minus blocks that never
  return); without a frame the stack must be empty at either, as before;
- a slot with two owners (two values, a value and a TCO slot), a value in two slots, a slot
  outside the frame, a back-edge `IRFrameClear` covering a TCO slot or running past the frame;
- frame ops without an `IRFrameEnter`, a second `IRFrameEnter`, or one outside the entry block.

A block that never returns (`ir_rooting.ops_never_return`) is exempt from the terminator rules.

**Does not check.** What counts as a trigger, a heap value, a use or a def comes from `ir_rooting`
(`op_triggers_gc_summary`, `compute_heap_origin`, `op_uses`, `op_def`), so a wrong classification
there passes. `IRTScalar` needs a `type_kind` witness ([compiler-internals.md](compiler-internals.md)),
which limits who can claim a value is scalar, not whether the claim is right. Operands without a `%` (immediates such as
`0` or `-1`) are not uses. It does not look at the C runtime, and does not require a pop on a path
that never returns.

`ci-fast-gates` runs it in its `compile-cost` entry, which already builds stage-2.

## Object-age instrument — `just gc-ageprof-check`

Calibrates `SPROUT_GC_AGEPROF=1` against two workloads with known answers. Details and the
current bounds: [gc-generational-v0.md](gc-generational-v0.md) §4. It also checks the store
counters' build flag: a default runtime reports them as `off`, and one built with
`-DSPROUT_GC_AGEPROF_STORES` counts `test_mutvec_sort`'s stores. It pins `SPROUT_GC_MINOR=0`,
like the other gates that read whole-heap marks or exact cycle counts: a minor does not re-mark
old objects, so `marked_total` stops measuring the live set (rule:
[compiler-internals.md §Non-moving GC](compiler-internals.md)). `retain_none` needs more than 15
collections to reach age bucket 14, and its churn sets that against the budget base: 60,000 rounds
ran 15 at the 1 MiB default and the gate went red ("too few to reach age bucket 14"), so it runs
240,000 rounds (59 collections). `retain_all`'s count is calibrated to 6 and did not move: its live
chain, not the base, sizes the budget. It ran twice while the free-list
collector existed (arms `holes` and `freelist`), with the same bounds and the same numbers.

### An absolute ratio tracked the number of rooted globals, not what the gate measured

`retain_none` asserted `marked_age_ge1/marked_total ≤ 15%`. That workload keeps only ~6 objects
live per collection, so a single permanently rooted global — re-marked every cycle, one age≥1
mark per cycle — is worth ~12pp of it. The bound read **0%** when it was set, 12% once
`pow10_exact_unit` became a rooted global, and 24% when `list_builder_empty` was added, where it
failed. Nothing had regressed: same cycle count, same `freed_total`, 99% of the churn still dying
young, separation 49pp against a 40pp floor. The failure message said "objects are surviving
cycles that should not" about an object whose whole job is to survive.

The fix is to subtract the steady state rather than to raise the bound: a rooted object is marked
once at each age, so buckets 1..14 of `marked_by_age` each hold exactly the root count, and
`marked_age_ge1 - roots × (cycles-1)` is the churn that actually outlived a collection (0% on
both sides of this change, where the raw ratio read 12% and 24%). Raising 15% to 35% would have
worked for exactly one more root.

**Subtracting a floor needs the floor bounded, or a leak hides inside it.** The histogram cannot
tell a rooted global from an object retained for the whole run — both are flat steady state — so
a 500-object leak old enough to fill buckets 1..14 would be read as a 502-root floor and
subtracted away. Hence `roots ≤ 8` beside the flatness check: the count is small, known, and
changes only when someone adds a global, so bounding it costs nothing and is what keeps the
correction from absorbing the thing it exists to detect.

## Generational barrier — `just gc-gen-check`

Runs the write barrier under minor collections ([gc-generational-v0.md](gc-generational-v0.md)
§14.4, §14.5). One program per barrier site Sprout can drive (`tests/gc_gen/`: `ref_write`,
`vector_mutset`, `vector_push` growing out of an inline buffer while held by an old object,
`linear_reuse`) runs with `SPROUT_GC_MINOR=1 SPROUT_GC_GENCHECK=1 SPROUT_GC_STRESS=1`, plus
`SPROUT_FL_VERIFY=1` and `SPROUT_GC_HDRCHECK=1` ([gc-stage2-v0.md](gc-stage2-v0.md) §5.7). Each run's stdout
must equal its sidecar `tests/gc_gen/<name>.out` byte for byte (a missing sidecar is an error), it
must run at least 20 minor collections, and it must print the same output with
`SPROUT_GC_MINOR=0`, with and without STRESS. It also runs with `SPROUT_GC_LINEAGE=1` (same
switches, same output): a corpse is a `slotmap` start kept in `oldocc`, so GENCHECK's map walk must
accept it and every major must keep it.

**Byte totals** ([gc-byte-trigger-v0.md](gc-byte-trigger-v0.md) §4.2, §6). After every sweep,
`SPROUT_GC_GENCHECK=1` also runs `sprout_gc_check_totals`, which rebuilds the live scanned,
unscanned and corpse bytes and the free bytes from the headers (every large region, every
`slotmap` start, each owner's payload) and aborts on any difference from the totals the sweep set,
or from a region's old carry. It is read with minors off too, so the minors-off arms run it
(`SPROUT_GC_MINOR=0 SPROUT_GC_GENCHECK=1`). The `total_*` programs reach what it checks: an old
vector growing (`sprout_vec_grow` adds to the old carry), an old inline vector pushed out of its
slot, an old empty vector's first buffer, NOSCAN vectors born out of line by each creation path,
`Bytes` and `Builder` owners promoted, large CSTR, TUPLE and CLOSURE regions, and a failing
`crypto_base64_decode` that owns no buffer. A program names the payload it promotes in a
`# gc-gen-payload: <field>>=<bytes>` header; the gate then requires the cycle lines to show
`scanned=` or `unscanned=` at that size for four collections in a row (promotion takes three)
with a minor among them, so no case passes because no minor ran. Deleting the promotion add in
`sprout_holes_sweep_buffers`, the carry add in `sprout_vec_grow` or the large region's class makes
`total_*` abort; the C cases `bad_total_*` and `counter_charges` in `tests/c_runtime/holes_check.c`
pin the comparison and the charges.

The default arm is the shipped default, K=3, s=1, c=2 ([gc-stage2-v0.md](gc-stage2-v0.md)
§5), so it reaches young survivors, the remembered rule and the premise-3 check (an old,
unremembered object points at no young one; before a major the set is empty and no header has
bit 13). The nursery share is not varied: under `SPROUT_GC_STRESS` every allocation collects, so
the share is never read, and without it these programs run no minor at any share.
`gc-adapt-check` covers the share. K and c have no switch; `tests/c_runtime/promote_age.c`
sets them directly. A program named `*_nostress` (`cursor_lower_nostress`) is excluded from the
STRESS runs and runs with `SPROUT_GC_GENCHECK=1` only, plain and with `SPROUT_FL_VERIFY=1`. It
frees an inline tail after the hole cursors have moved past the lowest region and allocates its
class again, which a collection per allocation (resetting the cursors) cannot reach; the tail is
listed and keeps its `occ` bits, so the allocation must take it from the list, and with
`SPROUT_FL_VERIFY=1` a tail listed twice, taken unlisted, or an allocation over granules in `occ`
aborts (`FL_VERIFY ... holes: ...`).
Stdout only, no minor-count floor. The two static `sprout_analysis_*` helpers cannot be reached without a live
analysis service, so `tests/c_runtime/analysis_strings.c` covers them under the same switches and
the same 20-minor floor. `just c-runtime-test`
holds the verifier's own test (`tests/c_runtime/gen_check.c`): an unbarriered old-to-young store
must abort with the owner and field named. `doubling` checks the prediction, the chain after the
major, the old `Ref` old (colour persists and the `Ref` stays remembered).
`tests/c_runtime/holes_check.c` holds the collector's own cases: GENCHECK, FL_VERIFY and HDRCHECK
on a real heap, lineage (dead OBJs become corpses in a minor and stay through minors and majors,
nothing is allocated over one, a marker that reaches one leaves it alone, a region of corpses is
kept) and the corrupting cases, which must abort with their own message: a corrupted map, count or
list, a corpse missing from `oldocc`, a wrong poison count, a POISON header without lineage, a
zeroed (FREE) header inside a run of `occ`, and the remembered bit on a header outside the set when
a major starts.
`tests/c_runtime/promote_age.c` holds the stage-2 rules': a survivor
is young until its Kth collection (colour, youngmap bit, region counts, also for a large object),
a major's colour-keeping sweep promotes only at age K−1, a store into a young `Ref` whose parent is
then promoted keeps the child alive, the set is empty before a major, the 2× rule's two inputs and
the nursery sizing (share, survivor floor, its pinned exception, and the footprint floor as its
lower bound before a major and at it) are pinned, `SPROUT_GC_MINOR=0` ignores the nursery rule
(threshold `live × factor`), `SPROUT_GC_NURSERY_SHARE` is read with minors on and ignored with
them off. An unremembered old-to-young edge and a stray bit 13 must abort with their messages; each
retired switch (`SPROUT_GC_PROMOTE_AGE`, `SPROUT_GC_NURSERY`, `SPROUT_GC_NURSERY_SURVIVE`, also with
minors off, and `SPROUT_GC_HOLES` and `SPROUT_GC_REGION_LISTS`) and each bad share value must exit 1
with theirs.

**Each site test was confirmed to fail with its barrier removed**, and the fact is the only reason
to trust the gate: ref_write, vector_mutset, vector_push, each analysis helper, and the barrier
call `IRReuseCtor` emits (checked by turning `sprout_gc_write_barrier` into a no-op). The
`vector_push` program's inline-growth branch was checked by clearing the colour bit in
`sprout_vec_release_inline_tail`: the gate then aborts. It does so only for vectors whose growth is
followed by a minor, not a major, which is why the program grows eight.

**How it is defeated.**
- It checks only the paths these programs run. A new store site passes it until it gets its own
  program, and a store path with no Sprout driver and no C case is invisible.
- It needs `SPROUT_GC_STRESS=1`. At the default trigger a minor runs per 4096 or more allocations,
  and a young object that dies or stays rooted before the next minor is never checked. A test
  without allocation between the store and the read passes whether or not the barrier exists.
- The verifier can report a scalar that equals a young payload address as an edge (§14.5). The
  report names the owner kind and field index to triage that.

## Allocation trace — `just gc-alloctrace-check`

Builds the runtime with `-DSPROUT_GC_ALLOCTRACE` and runs `tests/gc_gen/inline_tail_reuse`
(default, `SPROUT_GC_MINOR=0`, `SPROUT_GC_STRESS=1`), `vector_push` and `region_empty_minor`
(STRESS), and `tests/stdlib/test_gc_large_object_arena` (default, minors off, STRESS), each with
`SPROUT_GC_ALLOCTRACE=<path>` (arms `holes`, `holes_minor0`, `holes_stress`; the sweep writes
each `F` from `slotmap & ~live` before it clears them). Every trace goes through `bench/gc_place/replay --check`:
every `F`, `T` and `B` names an allocated object; no object is freed twice; `F` falls between a
`G` and its `E`; `allocs − frees` equals `heap_after` at each `E`; `T` hits a vector at most once.
The trace must end with the atexit collection's `E`, whose cycle is the last `cycle=` line of
`SPROUT_DEBUG_GC`, and stdout must match the program's expected output. The inline-tail program
must record `T` and `B`; the large-object one must record a large allocation, and in its default
run (`holes`) both majors and young-only minors. About 12 s. The format is in `bench/gc_place/replay.c`;
the recorder is described in [compiler-internals.md](compiler-internals.md) (Allocation trace).
Also built as a fourth variant by `just runtime-warnings`.

## Trigger footprint floor — `just gc-trigger-check`

Tests the floor [gc-trigger-v0.md](gc-trigger-v0.md) §6.2 adds to the budget, under the default
trigger, in bytes ([gc-byte-trigger-v0.md](gc-byte-trigger-v0.md) §4.4: `(slot_live + free_bytes) / 3`).
The known answer is `test_gc_trigger_adversary`'s footprint (`free_bytes=` plus `heap_bytes_after=` on
the cycle line), which grows by at most 2% over the second half of the run, with minor collections
on and off; `free_bytes=` is the slot granules below the bump marks that no object holds:

| footprint bytes, middle → end | minors default | minors off | `SPROUT_GC_NURSERY_SHARE=0.5` |
|---|---|---|---|
| occupancy maps | 18,874,352 → 18,874,352 | 9,437,168 → 9,437,168 | 14,156,592 → 14,156,592 |

The floor is also checked to be ON. `test_gc_walk_sparse` (7 regions held by ~1,560 survivors, a
free pool of ~7.3 MB behind them, and 2,720,000 Links of churn, about 87 MB) runs with minors off,
once under the default trigger and once with `SPROUT_GC_THRESHOLD=1MiB` (the `pinned` mode, the
default base), which turns the floor off. The churn is long because the budget set while the 100,000
Wides were live (twice their 4.7 MB) covers the first part of it. Collections before the exit one,
measured:

| `test_gc_walk_sparse`, minors off | floor on (default) | floor off (`pinned`) |
|---|---|---|
| collections | 37 | 87 |

The gate requires `2 × floor-on <= floor-off`, a ratio of 2.35 measured (12 when the trigger
counted objects, 4.75 at a 512 KiB base). The pool is 7.29 MB, so the floor is 2.33 MiB
(`budget_bytes=` 2,446,672) against the 1 MiB base: that ratio is the floor's whole gain, and with
the floor off the two runs are identical, ratio 1.0. The pinned arm uses the default base on purpose,
so only the floor differs between the arms; a pin at a different base moves both.
The adversary probe below did not turn red with the free term zeroed in the object version:
its footprint still settled, at 911 collections instead of 224.
The old walk bound (`gc-walk-check`) is gone, since `walked=` counts bitmap words.

The share probe is there because the nursery rule sizes every collection, so the floor must stay
its lower bound before a major and at the major, or the free pool grows there too.

**The probe is there to fail the floor that looks right.** Counting free slots only in
classes with allocation demand diverges on that fixture, and so does the floor without its `/ 3`.
With the divisor at 1, the footprint grew 9,538,256 → 9,802,032 over the second half with minors off
(2.8% against the 2% bound) and the gate went red; the default and `share` modes stayed flat at
20,019,152, so only the minors-off arm catches it.

**Footprint, not `free_bytes=` alone.** Under minors, dead old objects stay in the heap until a
major, which moves them to the free pool: on the free-list collector the adversary's `free=` stepped
139,623 → 175,944 slots at its first major after the build while free plus heap stayed at ~177,600. The
divisor-1 floor failed in both minor modes there (212,145 → 720,005).

### Deleting code can leave a check green and empty

Removing the free-list collector (#897) kept every gate green while two checks lost what they
tested. The walk bound was this gate's only "floor is ON" answer, and it went with the per-slot
walk, so nothing checked the floor binds until review found it; the `walk_sparse` probe above
replaced it. `tests/c_runtime/nullary_ctor_interning.c`'s `case_weak` read a stale singleton back
and passed because the old sweep wrote a FREE header into the dead slot; with no header written, it
passed for the wrong reason until it was made to require a live slot. After deleting code, list the
checks whose answer depended on it, restate each in the new units, and break the runtime to see each
one fail.

## Adaptive budget — `just gc-adapt-check`

Pins the policy in [development.md](development.md) §Adaptive budget. The factor assertions
run with `SPROUT_GC_MINOR=0`, where the factor governs: on `test_gc_age_retain_all` the default
collects exactly as often as `SPROUT_GC_ADAPT_FACTOR=3` and less often than `2`, with under 70% of
the mark work (4 cycles against 6, 53% of the marking, at the 1 MiB base); on `test_gc_age_retain_none` (floor-pinned) `2` and `4` give identical cycle,
marked and freed counts. With minors on the factor only floors the nursery, so a third assertion
checks the kept knob on `test_gc_nursery_share` at `SPROUT_GC_NURSERY_SHARE=1` and `2`: a 3 MB
live list and a long run of garbage. After a minor the next cycle triggers after
`max(s × B, 2 × m, floors)` more bytes, so its `alloc_bytes` is `s ×` the `scanned=` bytes of the
minor before it, unless a floor binds. The gate takes that ratio over every pair of
consecutive `kind=minor` cycles where the second's `budget_bytes=` is above the base (the first
cycle's, so the base floor did not size the nursery; a line's `budget_bytes=` is the trigger that
cycle hit, printed before the collection sets the next, so it sized that cycle's nursery), and
requires the median to be `s` within 10% over at least 8 pairs. It reads 1.00 over 106 pairs at
`s=1` and 2.00 over 54 at `s=2`.

The adversary cannot be the workload any more: its live set is 50 KB, under the 1 MiB base, so
`base − B` sizes every nursery and the ratio reads 2.0 over 2 pairs at either share. The base has
to be under `s × B`, which `test_gc_nursery_share`'s 3 MB list gives. (With the object trigger the
base was 4,096 objects and the adversary's ~1,600 live objects were near it; most pairs then read
above 1 for the same reason, and a median over all pairs read 1.47.)

**It does not compare cycle counts.** The first form asserted that `s=2` collects less often than
`s=1`. That is false on this program for both collectors (the free-list one has since been removed): the share also moves where the majors
fall, which sets the steady heap, so the count is not monotone in s (IR -O0, runtime -O2, minors
on):

| share | 0.5 | 0.75 | 1 | 1.25 | 1.5 | 2 | 3 | 4 |
|---|---|---|---|---|---|---|---|---|
| free-list collector (removed) | 205 | 327 | 323 | 246 | 221 | 289 | 163 | 223 |
| occupancy maps | 164 | 265 | 225 | 206 | 185 | 243 | 142 | 193 |

The share is wired: on each steady minor the next `alloc_since_gc` equals `s ×` the heap it left
(`s=1`: 9,633 after a heap of 9,633; `s=2`: ~11,200 after ~5,600). Red-verified by fixing the share
at 1.0 in the runtime's nursery rule: `s=2` then reads 1.00 over 19 pairs and the gate fails. `test_gc_age_retain_all`'s count does not move with the share (4 and 4).

## GC setter lint — `just gc-setter-lint`

[gc-byte-trigger-v0.md](gc-byte-trigger-v0.md) §4.3, §6. A `Bytes`, `Builder` or `Vec` payload
pointer or size changes only through a setter (`sprout_bytes_set_data`,
`sprout_builder_set_chunks`, `sprout_vec_set_data`, `sprout_vec_grow`), so a byte charge placed in
the setter cannot be missed. `scripts/gc_setter_lint.sh` finds each assignment to `->data`,
`->chunks`, `->cap`, `->len` or `->count` in `runtime/*.c`, with its enclosing function, and fails
unless `function:field` is in the script's `ALLOW` list. The list names the setters, the
non-owner buffers (`ProcBuf`, the HTTP client's `ByteBuf`), the `VectorVal.len` fill writes, and
structs that share a field name (worklist, channel). A stale entry fails too. It also requires
`sprout_realloc_vector_data` to have one caller, `sprout_vec_grow`. A new payload write elsewhere
fails the lint; adding a pair is a reviewed change. `--self-test` plants a `->data` write in
`bytes_slice` and a second realloc caller in a copy of the runtime, and requires each to fail.

## GC vacuity — `just gc-vacuity-check`

[gc-byte-trigger-v0.md](gc-byte-trigger-v0.md) §6. A rooting or sweep test that never collects passes
for the wrong reason, and a change of trigger or budget base moves that without touching the test.
`tests/gc_vacuity.list` names the programs that need a collection (one path per line, `#` comments);
`scripts/gc_vacuity_check.sh` builds each at `-O2` against the runtime, runs it with the GC variables
cleared and `SPROUT_DEBUG_GC=1`, and fails unless it exits 0 with at least one cycle line whose
`reason=` is not `atexit`. `--self-test` runs a program that allocates almost nothing and requires
the gate to fail on it, and a collecting program and requires it to pass. In `ci-fast-gates` as
`gc-vacuity`. About 7 s.

Found by running all of `tests/stdlib`, `tests/stdlib/compiler`, `tests/gc_gen` and `tests/gc_bytes`
(686 programs) at the old object trigger and at the byte trigger with the new defaults and diffing
each program's count of collections before exit: 76 dropped to 0, 519 of 686 now collect only at exit.
Most of the 76 are compiler and TUI tests whose few collections were incidental. The ones whose
comments say they need collections were resized and listed: `test_gc_string_churn` (2 → 0 before
resizing, 7 now), `test_gc_vec_buffer_heap_elems` (11 → 0, 7), `test_gc_scalar_collision` (2 → 0, 6),
`test_gc_container_churn` (4 → 0, 5), `test_gc_dict_keys` (6 → 0, 8), `test_vec_noscan` (5 → 0, 5) and
`test_effect_tasks` (6 → 0, 7). `test_gc_freelist_reuse` kept one collection (13 before) and needs one
per churn round, so it was resized to 5. The gate on the pre-resize files was red for all seven that
had dropped to 0 and green for `test_gc_freelist_reuse` (1 collection) and `test_frame_slot_rooting`
(36). `test_stress_records_heap` (8 → 0) proves its property under `SPROUT_GC_STRESS=1`, as the other `test_stress_*` files do, and is
not listed.

**Add a program here when its comment says it needs collections**, and re-run the gate after any
change to the budget base or weight: a churn sized against a 512 KiB budget can stop outrunning a
1 MiB one and every assertion still passes. `test_frame_slot_rooting` says its 10,000 objects must
outrun the threshold.

## Byte trigger repros — `just gc-bytes-check`

[gc-byte-trigger-v0.md](gc-byte-trigger-v0.md) §6. Compiles and runs each program in
`tests/gc_bytes/` and bounds its peak memory, one metric per OS: macOS reads "peak memory footprint"
from `time -l` (bytes), Linux max RSS from `time -v` (KiB). macOS max RSS is not stable: libmalloc's
medium allocator returns freed pages lazily (`MADV_FREE`), and `test_gc_vec_churn` reads 19 to 97 MiB
run to run while its footprint stays near 11 MiB. The gate needs `/usr/bin/time`: CI and the
`linux-smoke` image install the `time` package. Bounds, at the default weight 0.1 and base 1 MiB: 64 MiB
for the five churn rows (4 to 17 MiB measured on macOS and 5 to 13 on Linux for the first four,
against 392 to 462 on macOS for master; `test_gc_buffer_churn`, 300 `Buffer`s of 1 MiB, reads 4.5
on macOS), live + 64 for the two
big-buffer rows (81 measured: the budget adds 0.1 × 64 = 6.4 MiB; weight 0.5 reads 136 and fails, so
the rows guard the default weight too), 2 × live + 64 for `test_gc_accumulate` (259 measured), and
192 MiB for `test_gc_buffer_window` = live 64 + one streak wait up to 64 (the first major sees the
live buffer promoted and frees nothing, so it is *bad* and the next waits for the bytes it promoted,
§4.4) + window 4 × 8 + 32 slack; 124 MiB measured on macOS, 123.4 on Linux. That row is a regression
guard, not a defect test: the object trigger reads 131 to 139 on it, under the bound, and the log
check below reads a field (`major=`) only the new runtime prints, so it checks the new rule's
property, not the defect. The same holds for `test_gc_accumulate` (256 MiB read in 4,096 chunks and
kept live; the object trigger runs 3 collections there). The gate checks its log:
`major=bad` appears, no livelock warning, and the majors stay at or under one in 19 collections plus
10 (8 in 47 measured, 6 of them bad; with no wait the promoted-bytes rule runs 16, over the limit of
12); and that the window sees at least three `major=good` (3 measured, with or without the wait: the
window's footprint reads 124 either way, so that row bounds the wait, it does not detect its
absence). Last come the unit cases
(§6 "Units"): `SPROUT_GC_THRESHOLD=4096` and `SPROUT_GC_ADAPT_CAP=4096` fail at startup with the
message naming the accepted forms, `4MiB` and `64MiB` run (the first collects), `0`, `off` and `0MiB`
collect only at exit, `SPROUT_GC_UNSCANNED_WEIGHT=2` fails and `0.5` runs. In `ci-fast-gates` as
`gc-bytes`. The repros that are not gates are in `bench/gc_bytes/`.

## Optimisation-pass harness — `just opt-harness-check`

Compiles `tests/opt_harness/specialise.spr` twice, once with every pass on and once with
`SPROUT_OPT_OFF=spec`, and asserts four things: the stats line appears in both modes, the pass
adds a non-zero number of nodes, the two IRs differ, and the two binaries print the same thing.
It then compiles twice more with names that must *not* take effect: `nosuchpass` requires a "no
such pass" warning plus unchanged output, and `cse` — declared in the switch's vocabulary but not
implemented — requires a "not implemented yet" warning.

The gate exists because every part of this can fail *quietly*. A switch that never reaches codegen,
a pass that silently stops firing, a typo'd pass name that disables nothing — each leaves a green
build and a compiler that is no longer doing what the flag says. Added 2026-09-11 with M0
(docs/opt-passes-v0.md); wired into `just ci-fast-gates` as `opt-harness-check`.

The harness runs on `spec` because it reports `[opt] <pass> on|off` stats and fires on a
four-line fixture (`print` is constrained). Dead-let elimination was the first pass here; it was
removed because a `let` must run even when its name is unused (docs/spec-v0.md §6 rule 4), and
it removed 0 nodes from the bench corpus (`bench/results-2026-09-11-opt.md`).

## Driven smokes — `just ide-smoke`, `just tui-files-smoke`

### A gate that pressed a key on an unspecified row

`tui-files-smoke` presses Right on tree row 0 and asserts the expanded directory's child appears.
Row 0 was whatever `fs.read_dir` answered first, and the builtin behind it documents that order as
the filesystem's — unspecified. So the gate was a coin flip on Linux: it went red on a runner, and
a re-run of the **same commit** went green. It had been green for months because the weighting is
per-machine, which also means `just ci-fast-gates` on a Mac says nothing about it.

Fixed at the root: `ide/filetree.sprout` and `examples/tui_files.sprout` now sort, directories
first then by name, with a unit test under the property. The lesson generalises — **a driven smoke
must not assert on anything the program leaves unspecified**; make the program specify it, rather
than making the gate press more keys until something works, which hides the regression the gate
exists to catch.

Both drive a real binary by writing keystrokes into its stdin, and both need the writer to **outlive**
the window they watch: a key stream that ENDS quits the app whatever the keys were (`TermEof` closes
the pump's channel), so only a writer still open makes the exit attributable to Escape. Hence the
trailing `sleep` well past the timeout.

### `wait` waits for the JOB, not the pid you hand it

The writer must outlive the window; it must not be *waited on*. For a backgrounded pipeline `$!` names
only the last process, but `wait $!` blocks until the whole job finishes — so waiting on the app also
waited out the writer's remaining sleep. That was **19.5 of every 27 seconds** in `ide-smoke` (three
runs: 81s of which 58.5s was a `wait` on a process with nothing left to say) and ~10s in
`tui-files-smoke`.

`kill -0 $pid` checks one process and `wait $pid` waits for one job, so the two lines disagree about
what they track. `tui_files_smoke.sh` already carried a comment reasoning about this exact hazard and
had fixed the *detection* loop with `exec`; `wait` two lines below re-coupled the teardown anyway.

The fix is a FIFO instead of an anonymous pipe, giving the writer its own pid to kill once the app has
gone. Two things to keep if you touch this again:

- **Do not shorten the sleeps instead.** They are what makes an exit attributable to Escape. Verify by
  deleting the `\x1b` from the key fragments — every run must then FAIL with "still running"; a pass
  means stdin is closing early and the runs prove nothing.
- **Give the writer neither stdin nor stderr.** Killing it orphans its trailing `sleep`, and an orphan
  holding the script's stderr open makes a caller reading to EOF wait out the delay just removed.

## Server smoke — `just webhooks-smoke`

`scripts/webhooks_smoke.sh` starts `webhooks/main.sprout` with `WEBHOOKS_PORT=0` and drives it with
curl: a capture, the pages, a changed response, the two security headers, and no target in the log.
The suites in `tests/webhooks/` call the handlers without sockets, so this is the only check of
`main` and of what goes over the wire. The port comes from the `listening port=N` log line, since
gates run in parallel. Changing that line fails the gate as "expected 'listening port=N'".

## Linear grid — `just test-linear-grid`, `just linear-grid-drift`

`scripts/gen_linear_grid.sh <out-root>` writes one program per reach path × misuse
(docs/linearity-bound-retro-2026-10-20.md §5 T2): reject cells in `tests/conformance/linear_grid/`
(`<path>__<misuse>.spr` + `.err` substring), accept cells in `tests/conformance/run/linear_grid_*`
(golden stdout, run by `test-conformance-run`); declarations that fail to parse go to
`parse_error/linear_grid_*` so the pre-commit lint skips them. The generator's header lists the
N/A cells.

- `test-linear-grid` runs `_test-reject` over the reject cells, with an empty xfail list. A cell
  the compiler does not yet reject goes on that list, and flips the gate RED (UNEXPECTED MATCH)
  once it is rejected.
- `linear-grid-drift` regenerates into a temp dir and diffs against the committed files. Edit the
  generator and rerun it with the repo root as out-root; never edit a cell by hand. Its output
  must already be what `just fmt` writes (e.g. `Ctor(x)` spacing): `fmt-check` fails otherwise.
- A review bug in linearity adds its neighbouring reach paths here (retro §6: the half of
  P2 that T2 keeps).
- A new linearity check gets a column, not only standalone fixtures. The `mode` column (§6.6)
  was first written as single-declaration fixtures; a group of one has one position, so an
  error reported at the group's first member instead of the member holding it passed, and
  only the `annsib`/`unannsib` cells catch it. Its cells mark the reported line with `#~^
  ERROR` (`scripts/error_line_marker.sh`, run by `_test-reject`; `just
  test-error-line-marker` tests it).
- A new way to declare a linear type gets a header, not a row. Every cell on the linear ADT
  header repeats as `w_<name>` on a `wrap linear` (docs/linear-wrap-v0.md §8).

## ASan gate — `just test-asan`

Builds the runtime and every test binary with `-fsanitize=address,undefined` and runs four things:
`c-runtime-test-asan` (`tests/c_runtime/run.sh` with `SPROUT_C_RUNTIME_SANITIZE=1`),
`asan-self-compile` (the sanitized and an unsanitized stage-2, both linked from one stage-1 IR, emit
the driver's IR, which must match byte for byte), and `test-stdlib-asan-core` / `test-stdlib-asan-compiler` (the `_test-stdlib` suites
with `sanitize=asan`). Runs use `halt_on_error=1`, so a UBSan report fails the test instead of
printing. CI runs it as four jobs, `asan-core-{1,2}` and `asan-compiler-{1,2}` (each suite split
with `SPROUT_TEST_SHARD`, so no job outlasts `test-gates`), in parallel with the shards and under
the required `test` check; `gate` runs it through `test-asan`.

A stray `payload-8` read on a headerless String lands in a malloc'd buffer's left redzone and is
reported at `sprout_hdr_of` with the allocation site (`docs/string-header-invariant-v0.md` §4.5).

**What it cannot see.**
- GC regions hold many slots in one block: arena chunks are `mmap`'d and untracked, an overflow
  region is one `malloc`. An overread between slots is invisible; only a String in a large object,
  `malloc`'d alone, is caught.
- A literal is caught only when an instrumented global happens to precede it (§4.5).
- Leaks are off (`detect_leaks=0`): the arena is never freed.
- Code no test reaches.

**How it could be defeated: a silent unsanitized fallback.** `run.sh` falls back to an unsanitized
build when the sanitizer link fails, which is what a runner without `libclang-rt` does. In
sanitize mode the fallback is an error, and `tests/c_runtime/asan_control.c` is the guard behind
it: it hands `str_eq` a `strdup`'d buffer, exits 0 unsanitized, and the case demands an ASan
`heap-buffer-overflow` report naming `sprout_hdr_of` or `str_eq`. A build that lost the flags
fails there. Do not drop the case.

**Linux.** The green-thread tests switch stacks with `swapcontext`, and `runtime/sprout_context.h`
has no `__sanitizer_start_switch_fiber` / `__sanitizer_finish_switch_fiber` annotations. If CI
shows ASan false positives in those tests, annotate `sprout_ctx_switch`; do not skip the tests.

## TSan gate — `just c-runtime-test-tsan`

`tests/c_runtime/listeners.c` (the C listener queues, `docs/c-listeners-v0.md`) is the one runtime
test with several threads on one structure: eight threads post while the runtime thread takes, stops
and closes. `c-runtime-test-tsan` builds it with `-fsanitize=thread` and runs its `queue` mode through
`tests/c_runtime/run.sh` (`SPROUT_C_RUNTIME_ONLY=listeners`, flags from `SPROUT_C_RUNTIME_SAN_FLAGS`).
It is in `dod` and `gate`, and CI runs it in `asan-core-1`, which already installs the sanitizer
runtime. The same case runs plain and under ASan in `c-runtime-test` and `c-runtime-test-asan`, with
its `park` mode, a task switching stacks, which TSan does not follow.

Every count is exact (a post is taken, refused, late, dropped at close or unheard), so a lost or
doubled call fails the plain run too; TSan adds the unlocked access no count shows. Checked once by
deleting the lock in `sprout_listener_post`: TSan reports the race.

## `just linux-smoke`

Every other local gate runs the kqueue backend; CI runs epoll + timerfd, and the two diverge in ways
that are *unreachable* on macOS — `task_sleep` needs a descriptor on Linux and none on macOS, and
`accept(2)` passes already-pending network errors through on Linux only. Two such failures reached
CI on locally-green branches on 2026-08-11.

It stays a recommendation rather than a Definition of Done item because it needs a container
runtime, and requires the repo to live under `$HOME` (the container sees it through the VM's `$HOME`
mount).

The image matches CI's distro and LLVM: `FROM ubuntu:26.04` against `runs-on: ubuntu-26.04`, with
LLVM installed by the same `scripts/ci_install_llvm.sh`. `just ci-image-pin` (run by
`just test-ci-image-pin` in `ci-fast-gates`) fails if an Ubuntu `runs-on` and the `FROM` version
diverge, including a return to `ubuntu-latest`. The image tag is a content hash of the Dockerfile
and that script, so editing either rebuilds it. Moving Ubuntu is a deliberate edit of both sides.
Minor package versions can still differ by build date.

## Debian 12 — `just runtime-debian12`

Compiles `runtime/*.c` with `clang-16 -fsyntax-only` in a `debian:12` container
(`scripts/check_runtime_debian12.sh`). A step of the `test-gates` CI job. It needs a container
runtime, so `just gate` leaves it out.

A libc can change what a feature-test macro hides, so a compile on one glibc says little about
another. glibc 2.36 defines `MAP_ANON` only under `__USE_MISC`, which `_XOPEN_SOURCE` alone turns
off; glibc 2.39 (Ubuntu 24.04) and 2.43 (CI's `ubuntu-26.04` runner) define it unconditionally.
So `sprout_context.h` broke every link on Debian 12 while all of CI stayed green.

The gating is in the libc headers, so the result does not depend on the compiler: clang-14, clang-16
and gcc agree. `clang-16` is what the failing deploy used, not a supported Sprout toolchain. The gate
only compiles: nothing is linked or run.

## Lean model — `just lean-model`, `just lean-oracle`, `just test-lean-oracle`

Design: `docs/lean-model-v0.md`. A separate CI job (`lean`), not part of `test`, `gate` or
`ci-fast-gates`, so a Lean breakage does not block compiler work. `gate-audit` lists the three
recipes as CI-only. Lean comes from mise, pinned in the justfile's `lake` variable and not in
`mise.toml`: its release ships a `clang` without system headers that would shadow the real one on
PATH. It installs on first use, so nothing changes for a contributor who never touches `formal/`.

- `just lean-model`: `lake -d formal build` (which also runs the `#guard` regressions of
  `formal/SproutCore/Tests.lean` and builds the typing judgment, `Judgment.lean`, with its proofs
  in `JudgmentLemmas.lean` and `JudgmentExamples.lean`, and the checker's table equal to the
  judgment's in `TableBridge.lean`, its invariants in `TableWF.lean`, and the constructor,
  pattern and `match` soundness lemmas in `MatchSound.lean`, variance soundness in
  `VarianceSound.lean`, `Flows` transitivity and `Peel` through a flow in `FlowsTrans.lean`,
  skolem substitution in `SkolemSubst.lean`, the run-time typing `HasTypeR` with weakening,
  renaming and regularity in `RtTyping.lean`, value and skolem substitution in
  `RtSubst.lean`, and the term-level lemmas for progress and preservation (inversion, canonical
  forms, values are pure, `match` binding) in `RtInversion.lean`, and progress and preservation
  under the invariant `RtEnv.Ok`, with typed runs, in `RtSafety.lean`, and T1 for a program the
  checker accepts, `runProgram_safe`, in `T1.lean`), then fails on a `sorry` in
  `formal/SproutCore`, then runs the axiom check, and first fails on a stale spec snapshot
  (below). The axiom check, `formal/AxiomCheck.lean` (`lake exe axiom-check --src formal`), imports
  `SproutCore` (constants only, `loadExts := false`: no imported `initialize` runs, which needs
  `supportInterpreter` on Linux), takes the package's modules from the environment, and traces
  every theorem and definition in them to its axioms with one shared walk (`Lean.collectAxioms`
  without the olean-cached sets, which under-report for mutual-recursion cycles). It fails on any
  axiom outside `propext`,
  `Classical.choice` and `Quot.sound`: a `sorry` is `sorryAx`, a `native_decide` is a
  `…native_decide.ax_*` axiom. It also fails on a source file under `formal/SproutCore` that no
  import reaches, and on a package with no theorem. A `--src` with no `<Root>` directory is a
  setup error (exit 2).
- `just lean-oracle [N]`: N programs (default 500, seed 20261117, override with `LEAN_ORACLE_SEED`)
  from the Lean generator, each printed to a `.spr` and checked by both the model and
  `build/compile_driver_bin_stage1 --phase check`. Fails on a disagreement whose shape is not in
  `formal/oracle/ALLOWLIST`, on a harness error (`bundle: …`, meaning the printer wrote code the
  parser refused, so fix the printer), and on an allowlist entry whose fixed witness program
  (`formal/SproutCore/Witnesses.lean`, keyed by the entry's id) no longer disagrees with its shape;
  an entry with no witness is an error, and an entry the random sample did not reach is not stale.
  The totals line also counts the accepted programs in the per-column gap (informational). An
  entry for `model-accepts/compiler-rejects: Unreachable match branch` is refereed: the compiler's
  message gives the flagged arm's `line:col`, which the oracle does not map back to an arm, so the
  entry applies only on a shrunk program (or witness) with exactly one match whose arm the full
  check finds useless, else the run fails with `REFEREE REFUSED`. A fuel cut-off there is a
  harness error. A
  disagreement is shrunk and written to `build/lean-oracle/`. Decide which side is wrong from the
  spec text and the compiler source: a compiler bug becomes a `type_error/` or `run/` fixture, a
  model bug is fixed in `formal/SproutCore`, a spec gap goes to `BACKLOG.md`. Do not bend the model
  to the compiler.
- `just test-lean-oracle`: a model with the local-`let` rule removed must disagree with the
  compiler, a printer with a planted bug must give a harness error and not a disagreement, small
  runs with other seeds must pass, an allowlist entry whose witness does not disagree must fail
  the run, a model with a fuel budget of 1 (`--plant low-fuel`) must give fuel harness errors and
  no verdict or disagreement from one, a compiler that flags every `match` as unreachable
  (`--plant compiler-unreachable`) must have its allowlisted flag refused by the referee, and its
  witnesses must go the right way under the plant (`useless-arm` allowed, `all-useful-arms` and
  `two-matches` refused), the axiom check must fail on a planted `sorry`,
  `native_decide`, declared axiom and unimported source file, exit 2 on a missing `--src`, and
  pass a clean theorem, and the
  snapshot check must fail on a doctored section and on a rule tag citing a section it does not
  hold.
- Fuel: the checker's walks over metavariable bindings (`shallow`, `zonk`, `flow`, `joinTy`,
  `peel`) take a depth budget (`defaultFuel`, 10000, a reader of the checker's monad; `--fuel N`
  on the oracle). Running out is `CErr.fuel`, never a verdict: `expectBool` re-throws it, the oracle
  reports it as a harness error (`HARNESS ERROR … fuel`), and `Tests.lean`'s `accepts` and
  `rejects` are both false on it. The oracle's `--dump-verdicts <file>` writes one line per
  program (`<seed> <model verdict> <compiler verdict>`), to diff verdicts, not counts, across a
  checker change. `formal/SproutCore/CheckFuel.lean` proves `checkProgram_fuel_mono`: a run that
  does not end in `CErr.fuel` at budget `n` gives the same result at every `m ≥ n`, so a
  verdict never depends on the budget once the run fits in it. `formal/SproutCore/CheckWF.lean`
  defines the state invariants (`CState.WF`: bindings in range and acyclic; `Env.WF`; and
  `Expr.Src`, the ADT-free premise of `infer_wp`, which T2 does not use) and proves that every
  state-touching function keeps them, which makes the checker's remaining `!` accessors (`instTy`,
  `bindMeta`'s `set!`) in-range; the plan code reads its arrays with total accessors, and `zonk`'s
  arrows are proved canonical there.
  `formal/SproutCore/InferSound.lean` proves `infer_sound_run`, T2 for expressions: every grounding
  that solves the final state turns a run of `infer` into a `HasType` derivation; its corollary
  `infer_sound_exists` adds `exists_solves` (`SolvesExists.lean`), so an accepted expression has
  some `θ` with a derivation. The start state and environment must be named-free (`CState.NF`,
  `Env.NF`), and `infer` keeps them so; the table must be well formed (`Table.WF`).
  `formal/SproutCore/ProgramSound.lean` proves `checkProgram_sound`
  (`p.Surf → checkProgram {} p fuel = .ok () → p.Typed`), T2 for programs, type declarations,
  constructors and `match` included; its layers are `PlanInv`, `Ground`, `MatchSound`, `LetSound`
  and `FnSound`, and `TableBridge` and `TableWF` for the table `checkTypes` builds.
- Spec snapshot: `formal/spec-snapshot/` holds spec §5.1–5.5, the intro of §5.6 (up to
  `### 5.6.1`), §5.8, §7, §8.5.1 (kinds, up to `### Instance rules`) and §10.10, cut by heading
  (`scripts/lean_spec_snapshot.py`). Any change to them fails `lean-model` until the
  model has been re-checked against the new text and `just lean-spec-snapshot` has refreshed the
  copy in the same commit. A `-- spec §…` rule tag in `formal/SproutCore/` citing a section
  outside the snapshot also fails it, so the list cannot fall behind the model; the match is
  exact, so §5.6.1 is not covered by §5.6. The `changes` job sets `run_lean` for it, since a
  spec-only change is `docs_only` and would skip every other job.

The oracle compares verdicts, not messages, so two sides can reject one program for different
reasons. An allowlist shape is the compiler message cut to its rule (`normMsg` in
`formal/Oracle.lean`); an effect-slot rejection keeps its prefix and its reason, so an allowlisted
`if`-join gap hides neither an unrelated `If branches` mismatch nor a call-site effect bug.
Stage 1's effect model has no effect variables, so it is faithful only where no type variable is
solved to arrows of differing effects. The generator aims to stay out of that region
(`formal/SproutCore/Gen.lean`): the one place it solves a variable to an arrow is an `if` joining
pure arrows. A program that leaves the region shows up as a disagreement, not a silent pass.

## CI — the `changes` job, and what a 30-second green `test` means

`test` is the only required check on `master`, and it is strict (branch must be up to date). A
docs-only PR used to pay its full ~20 min: `ci.yml`'s per-event detection only reached the
`tests/stdlib/compiler/` suites, after bootstrap and `ci-fast-gates` had already run.

The `changes` job now classifies the event once (~10 s) and every other job waits on it. `docs_only`
is a strict allowlist — `docs/**`, top-level `*.md`, and `LICENSE`/`NOTICE`, which are named
literally because they carry no extension. Nothing else: `examples/` is compiled by
`compile-examples-stage1`, `bench/` by `compile-bench`, and a `.github/` edit must run the workflow
it edits, so none of those three counts as docs. Fail open, as before: any non-`pull_request` event,
an unresolvable base, or a failed diff runs everything.

**A docs-only change still runs the gates that read prose.** `backlog-shape`,
`runtime-line-refs` and `stdlib-reference` read `BACKLOG.md` and `docs/`, and they ran only inside
`test-gates`, which a docs-only PR skips, so a malformed BACKLOG entry could merge green and turn
the next non-docs PR red. The `docs` job runs `docs-gates` (all three) when `docs_only` is true, and `test`
requires it then.

**`test` is never skipped; the shards are.** GitHub treats the two kinds of skip differently, and
both are traps for a required check. A workflow skipped by a path filter leaves its checks
*pending* forever, so a `paths-ignore` here would block every docs PR. A job skipped by `if:`
reports *success*, so a required job that could be skipped would pass with a red shard under it.
So the Linux suite runs as five shards — `test-gates`, `test-core-1`, `test-core-2`,
`test-compiler-1` and `test-compiler-2` — that skip as whole jobs, and `test` is a separate job
that gives the verdict. It runs under `if: !cancelled()`, so a failed shard does not skip it. It
accepts a skipped shard only where `changes` says that shard should skip. A split suite is named
jobs, not a matrix, because GitHub's docs do not say how a matrix's legs combine into
`needs.<job>.result`.
`macos`, `lsp`, `intellij-plugin` and `windows` skip as whole jobs too, which is safe because none
of them is required.

**Why shards.** One job ran the suite step by step on one 4-vCPU runner. Each step already
filled all four cores, so wall time was the sum: 18–23 min. Sharded, it is the slowest shard plus
the ~1 min of setup each shard repeats. Standard runners are free on a public repo, so the repeat
costs runner time, not money. The limit that matters is the free plan's 20 concurrent jobs: a run
has at most 14 running at once (15 on the nightly, which adds `spec-off-nightly`). Rebalance from the per-step times in a run's log: inside
`test-gates`, `ci-fast-gates` starts its longest gates first and prints each gate's seconds
beside its ✓. The core and compiler pairs split their suites with `SPROUT_TEST_SHARD=k/n`,
which `_test-stdlib` reads: every n-th file from the k-th. Unset runs all files; an empty shard
fails rather than passing.

So a `test` green in 30 seconds is not evidence the suite passed — only that nothing the suite can
observe changed. Check the `changes` job's log before citing a green.
