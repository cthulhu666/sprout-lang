# Ranges v0 — a backwards range is empty

Status: **design for approval**. Do not implement before sign-off (AGENTS.md Collaboration Rule 5).
Date: 2026-08-19.
Scope: `stdlib/prelude.sprout`, one new diagnostic, docs. No runtime change, no new builtin, under
the recommended package.

**This is a design reversal, not a bug fix.** `docs/int-ranges-v1-draft.md` §2 goal 4 ("Support both
ascending and descending ranges without extra syntax") and §6 rule 3 ("If `lo > hi`, the range
enumerates downward") specify the behaviour this document removes. The draft's own §14 Open
Question 2 asks whether descending should instead "be rejected and deferred to a separate design".
This document answers that question: **defer**.

---

## 1. Problem statement

`range(a, b)` with `b < a` counts downward instead of being empty. Reported from the
uncharted-suns project 2026-08-18 and reproduced.

The mechanism is a single inference. `stdlib/prelude.sprout:76`:

```sprout
export fn range_step(value: IntRange) -> Int =
  if range_start(value) <= range_end(value) then 1 else -1
```

Direction is *fabricated from bound order*, so `range(0, -1)` becomes a two-element descending
range. `range_count` (`:85`) agrees, returning `|start - end| + 1`.

The deeper defect is that **an empty range is not representable at all**. All three walkers
terminate on `current == end_value` (`:91`, `:98`, `:111`), so every one of them emits at least one
element or applies its step at least once. `range_fold` cannot return `init`. Emptiness having no
encoding is *why* the backwards case had to become something, and descending was the something
available.

### Why this matters more than an ergonomic wrinkle

`IntRange` is inclusive at both ends, so the ordinary spelling of "walk n rows" is
`range_fold(f, acc, range(0, n - 1))` — which is wrong at `n == 0`. Two independent in-tree
workarounds already exist for exactly this:

- `bench/dispatch/dispatch_bench.sprout:35` — `fn upto(n: Int) -> IntRange = range(0, n - 1)`
- `examples/digit_recognizer/recognizer.sprout:44` — the same definition, whose comment at `:43`
  already *asserts* that "`upto(0)` is the empty range". In-tree code believes the fixed semantics
  today.

`README.md:205-209` documents a caller-side guard as the recommended workaround.

The failure mode is worse than "crashes at `n == 0`". Two shapes:

- A **bounds-checked read** fails loudly — `mutvec_at` routes through `vector_get_direct`, which
  "fails loudly out of range" (`stdlib/mutable.sprout:85-90`). Recoverable to diagnose.
- A **pure fold** returns a silently wrong answer. `BACKLOG.md:2448`'s measured repro:
  `range_fold` over `range(0, 0 - 1)` printed `visit 0` / `visit -1` and returned `count=2`.

The silent case is the hazard, and it is the one an author never writes a test for.

---

## 2. Goals and non-goals

**Goals.**

1. An **ascending** range whose end is below its start is empty: zero elements, `range_count == 0`,
   `range_fold` returns `init`, `range_each` is a no-op. Symmetrically for descending — see §4.1.
2. Make emptiness *representable* — restructure the three walkers so `init` can be returned.
   Today it cannot be.
3. **Symmetric construction.** Building a descending range must look like building an ascending one
   and work with every existing combinator unchanged: `range_up` / `range_down`, one marked pair,
   neither privileged (§3c).
4. Diagnose the one case that is unambiguously a mistake: a range with **literal** bounds that is
   empty for its own direction.
5. Leave every accessor that is passed as a first-class function intact.

**Non-goals (hard fence).**

1. **No arbitrary step** (`range_by`). See §4 for the concrete arithmetic reason, not taste. The
   step field this design adds makes it *possible* later; it does not make it wise now.
2. **No half-open constructor.** The fix makes `range_up(0, n - 1)` correct at `n == 0`, which
   demotes `BACKLOG.md:1804` (B5) from a correctness requirement to optional sugar. Separate
   decision.
3. ~~**`IntRange` does not become a native Sprout record.** Appendix B — C cannot construct
   one.~~ **Reversed 2026-08-19.** It is now a native Sprout ADT and all five `int_range*`
   builtins are gone. The refutation was about a *record* specifically (records get no runtime
   ctor registration); an ADT is registered, and the one C-side constructor was decoupled
   instead. See the note at the head of Appendix B.
4. **No descending `..` literal syntax.** `5..1` stays an *empty ascending* range, and §5 records
   that asymmetry as a known trap rather than pretending it away.
5. No `Foldable`/`Iterable` instance for `IntRange` — it is kind `*` and the class needs `* -> *`
   (`prelude.sprout:629`), so the `range_*` family stays separate from `list_*`/`vec_*` permanently.

---

## 3. Prior-art survey

Every row verified 2026-08-18/19 by **executing the toolchain locally**, except Kotlin, which is
quoted from the language reference. No row is claimed from recall.

### 3a. What a backwards range does

| language | `0 … -1` / `5..1` | descending spelled as | verified by |
|---|---|---|---|
| Python 3.12 | `[]` | `range(0,-1,-1)`, `reversed()` | executed |
| Haskell GHC 9.x | `[]` | `[5,4..1]` | executed |
| Rust 1.x | empty (`..` and `..=`) | `.rev()` | executed |
| Ruby 3.1 | `[]`, `.size == 0` | `5.downto(1)` | executed |
| Scala 3.7 | `List()` | `5 to 1 by -1`, `.reverse` | executed |
| Kotlin | empty | `downTo` | `ClosedRange.isEmpty`: *"The range is empty if its start value is greater than the end value."* |
| Swift 6.2 | **runtime trap**: *"Range requires lowerBound <= upperBound"* | `stride(from:through:by:)`, `.reversed()` | executed |

**Seven for seven, no language silently counts downward.** Six make it empty; Swift traps. Of the
six with `..`-style syntax, five make `5..1` empty and none descends.

**Swift's trap is not a live option for Sprout, for two independent reasons.**

First, project doctrine forbids it. `docs/guidelines.md:39` makes "Total over partial" a *hard
mandate* — "the stdlib must not export a partial function" — and `:51` rules out panic for exactly
this shape: "`panic` is **not** for input the caller could plausibly supply."

The dividing line is already written down. `spec-v0.md:1651-1654` (§8.2 Partiality) explains why
`stdlib.math.int` returns `Maybe` rather than panicking: an out-of-domain `Int` argument has no total
answer "because `Int` has no spare bottom value". Sprout does panic on div-by-zero (`:1327`) and on
a negative shift count (§8.1.2), and both are that same case — no answer exists. **A backwards
range is not that case.** An empty interval is mathematically well-defined; `[5,1] = ∅` **is** the
total answer, so the convention says return it.

`parse_range` in `examples/aoc_2025_day_5.sprout` builds ranges straight from parsed input, so a trap would turn
one malformed input line into a crash — precisely the shape `guidelines.md:51` prohibits.

Second, and decisively, **a trap does not fix the motivating bug.** The defect is
`range_fold(f, acc, range(0, n - 1))` at `n == 0`. Trapping converts a silent wrong answer into a
loud crash but *still fails the `n == 0` walk*, which is the case this design exists to make work.
Only "empty" makes the ordinary spelling correct.

### 3b. What languages do about the surprise — and Sprout's own precedent

**Sprout has already decided this question in another corner of the language.**
`docs/spec-v0.md` §8.1.2 (Bitwise integer operations), normative:

> A **negative** count is an error: it panics at run time, and a negative *literal* count is
> rejected at compile time.

And the implementation states the rationale in the codebase's own words
(the comment above `translate_folded_shift` in `stdlib/compiler/ast_to_ir.sprout`):

> A literal NEGATIVE count is rejected outright: the dynamic case can only panic at run time, but a
> statically known one is **a program that cannot be right**, and Go and Zig reject constant
> out-of-range shifts at compile time for the same reason.

That is exactly the split this design needs, already established: **the computed case gets the
total runtime rule; the statically-known-wrong case is rejected at compile time.** The reversed
literal range is therefore not a new idea being imported — it is an existing Sprout convention being
applied consistently. (The runtime halves differ — a bad shift panics, a backwards range is empty —
but the diagnostic structure is identical.)

External corroboration: only one surveyed language ships such a diagnostic. Rust's clippy has
`reversed_empty_ranges` **`deny`-by-default** — an error, not a warning, with the fix spelled out.
Executed against `(5..1).collect()`:

```
error: this range is empty so it will yield no values
 --> rev.rs:2:23
  |
2 |     let v: Vec<i32> = (5..1).collect();
  |                       ^^^^^^
  = note: `#[deny(clippy::reversed_empty_ranges)]` on by default
help: consider using the following if you are attempting to iterate over this range in reverse
  |
2 |     let v: Vec<i32> = (1..5).rev().collect();
```

The split this encodes is the one that resolves the "empty is surprising" objection:

- a **literal** `5..1` is essentially always a typo → diagnose it at compile time;
- a **computed** `a..b` with `b < a` is legitimately empty → stay silent, stay total.

### 3c. Naming — the marked/unmarked question

Every opposite-meaning pair in the Sprout tree marks **both** sides:

| pair | location |
|---|---|
| `starts_with` / `ends_with` | `stdlib/string.sprout` |
| `trim_left` / `trim_right` | `stdlib/string.sprout` |
| `strip_prefix` / `strip_suffix` | `stdlib/string.sprout` |
| `vec_prepend` / `vec_append` | `stdlib/prelude.sprout` |

There is no marked/unmarked pair anywhere in the prelude. So *if* a descending constructor is ever
added, `range` + `range_down` would violate house convention and the pair must be
`range_up` / `range_down` with bare `range` retired. This is why descending is deferred rather than
added asymmetrically — see §4.

Note also that every surveyed language marks **only** the descending side (`..` vs `downTo`,
default step vs explicit `-1`, `..` vs `.rev()`). Ascending-unmarked is the external convention and
marked-both-sides is the internal one; they conflict, and that conflict is a reason to decide
descending on its own rather than as a rider on a bug fix.

---

## 4. Implementation overview — the approval gate

**DECIDED 2026-08-19: Package B.** The user chose symmetry, and explicitly approved the runtime
change and the two builtin changes it requires (AGENTS.md Collaboration Rule 6). The reasoning that
carried it: with exactly one consumer of the language, a rename is cheaper now than it will ever be
again, and the range surface is marked experimental in both `docs/int-ranges-v1-draft.md` and
`examples/int_range_demo.sprout:3`. Package A is retained below as the rejected alternative, since
its "no representation change needed" analysis is what establishes that a third field is a *choice*
rather than a necessity.

See §4.1 for the direction-aware contracts, which are not a straightforward extension of Package A's
— a step field makes emptiness **direction-relative**, and every predicate has to branch on the sign
rather than assume `end < start` means empty.

### Package A (REJECTED — retained for its analysis) — semantics + diagnostic, prelude-only

`IntRange` stays a two-field C heap block. This is sufficient because two fields can encode
*empty* **or** *descending* — just not both — and we are choosing empty. No representation change
is needed for the fix.

| change | file |
|---|---|
| `range_step` → always `+1`; demote from `export` to private | `prelude.sprout:76` |
| `range_count` → `max(0, end - start + 1)` | `prelude.sprout:85` |
| `range_contains` → `target >= start && target <= end` | `prelude.sprout:79` |
| three walkers → `current > end_value` base case, so empty is representable | `prelude.sprout:91,98,111` |
| reversed-literal diagnostic | see §7 |
| retire the two `upto` workarounds | `dispatch_bench.sprout:35`, `recognizer.sprout:44` |

`range` keeps its name. Nothing downstream is renamed. Accessors stay functions (§6).

### Package B (CHOSEN) — symmetry, via a step field

Requires direction in the value, which two fields cannot hold alongside emptiness. Everything in
Package A, plus:

- `IntRangeVal` gains `long long step` (`runtime/sprout_runtime.c`). The GC block size derives
  from `sizeof` (`slot_bytes`) and the type has zero pointer slots
  (`sprout_heap_child_count_payload`), so tracing stays at zero traced children — no GC change.
- `int_range` gains a step parameter, or a new 3-arg extern joins it. Either way
  `runtime/APPROVED_BUILTINS:80-82` is amended and **explicit approval is required** per AGENTS.md
  "Builtin vs Stdlib" rules 4-6.
- **One new accessor builtin** `int_range_step`, peer to the existing `int_range_start`/`int_range_end`
  — also approval-gated.
- The hardcoded declare at `stdlib/compiler/ir_lowering.sprout:557`
  (`declare i64 @int_range(i64, i64)`) must match the new arity, and the `IntRangeExpr` lowering
  (`ast_to_ir.sprout:1069`) must pass `step = 1`.
- `range_up(a,b)` / `range_down(a,b)`; bare `range` retired (§3c); `range_step` stays public and
  becomes load-bearing again for the walkers.
- Every in-tree `range(` call site renamed (~12), plus a rename sweep in uncharted-suns.
- A prelude extern signature change forces a **full `just refresh-seed`**, not the `seed-fp-ack`
  bypass — see the AGENTS.md caveat on new prelude externs adding `declare` lines to the seed.

> **Superseded 2026-08-19.** This paragraph said *"**Do not** implement Package B as a native
> Sprout record. Appendix B records why, with the load-bearing fact that kills it."* Package B
> shipped as described, and was then replaced: `IntRange` is a native Sprout ADT
> (`IntRange Int Int Int`), the `step` field is an ordinary field, and the runtime carries no
> range representation at all. The load-bearing fact turned out to be about a shape that was
> not the one available. See Appendix B.

### 4.1 Direction-aware contracts

A step field makes emptiness relative to direction, so **no predicate may assume `end < start` means
empty**. Let `s = range_step(r)`, which is `+1` or `-1` and never `0`.

| | ascending (`s == +1`) | descending (`s == -1`) |
|---|---|---|
| non-empty when | `start <= end` | `start >= end` |
| empty when | `end < start` | `end > start` |
| `range_count` | `max(0, end - start + 1)` | `max(0, start - end + 1)` |
| `range_contains(r, t)` | `start <= t && t <= end` | `end <= t && t <= start` |
| walker base case | stop when `current > end` | stop when `current < end` |

Both empty cases must yield the same observable nothing: `range_count == 0`, `range_to_list == Nil`,
`range_fold` returns `init` untouched, `range_each` applies `f` zero times, `range_contains == false`,
`range_to_vec` empty.

The three walkers (`prelude.sprout:91,98,111`) currently terminate on `current == end_value`, which
is why empty is unrepresentable. Each needs a *direction-dependent* guard, not a single `>`
comparison — the cleanest form is one helper that answers "is `current` past `end` given `s`", used
by all three, so the sign logic exists once rather than three times.

**A step of `0` must be unconstructible.** `range_up` and `range_down` are the only constructors and
they hardcode `+1`/`-1`; the `int_range` extern takes the step as a parameter, so nothing in Sprout
can pass `0`, but the walkers would not terminate if anything did. Guard it at the runtime boundary
(`sprout_fail` on `step == 0` in `int_range`) rather than trusting the callers, since the extern is
reachable from any future stdlib code.

### 4.2 Ordering

Sequenced so that each step is independently verifiable and no step leaves the tree uncompilable:

1. **Failing tests first** (Definition of Ready #2/#3) — `tests/stdlib/test_range_empty.spr` and
   `test_range_down.spr`, confirmed failing for the right reason.
2. **Runtime**: `IntRangeVal.step`, `int_range` arity + `step == 0` guard, `int_range_step`,
   `APPROVED_BUILTINS` entries, the two regex constructors pass `+1`, the debug printer at `:2726`.
3. **Compiler**: the hardcoded declare arity (`ir_lowering.sprout:557`), `TRange` lowering passes
   `+1` (`ast_to_ir.sprout:1069`).
4. **Prelude**: extern decls, `range_up`/`range_down`, `range` retired, `range_step` reads the field,
   the direction-aware predicates and walkers per §4.1.
5. **Rename sweep**: ~12 in-tree `range(` call sites; retire the two `upto` helpers.
6. **Diagnostic** (§7), then its conformance fixtures.
7. **Docs**: spec section, draft amendments, README, `int_range_demo.sprout` rewritten.
8. **Seed + goldens**: full `just refresh-seed`, then read the whole `git diff tests/golden/ir`
   before snapshotting.

Steps 2-4 must land in one commit — the extern arity change makes them mutually dependent, and any
split leaves the tree uncompilable in between.

### 4.3 Deviations from the plan, and why

Recorded during implementation. Both are departures from §4.2 as written above.

**1. `int_range` keeps its 2-arity; a new `int_range_by` carries the step.** §4 said "`int_range`
gains a step parameter, **or** a new 3-arg extern joins it" — the second option turned out to be
strictly better, for a reason not visible when the plan was written. The declare string
`declare i64 @int_range(i64, i64)` is hardcoded at `ir_lowering.sprout:557` *and baked into the
committed bootstrap seed*. Changing the arity would make the old seed emit a 2-arg declare against
3-arg call sites, forcing the 2-step bootstrap protocol. Splitting the constructor avoids it
entirely: `int_range` stays ascending (setting `step = 1` itself), `int_range_by` takes an explicit
step, and `a..b` — which is ascending-only anyway — still reaches the 2-ary one. **Net effect on the
compiler: nothing but comments changed**, so no bootstrap hazard arises at all. Cost: two new
builtins rather than one, both listed in `APPROVED_BUILTINS` with justifications.

**2. The two `upto(n)` helpers are kept, not retired.** §4.2 step 5 said to retire them as
bug workarounds. That reading was wrong: their *justification* changes but their *value* does not.
They are half-open `[0, n)` loop bounds — exactly what `BACKLOG.md:1804` (B5) independently wants —
and inlining `range_up(0, n - 1)` at the seven `recognizer.sprout` call sites would remove a useful
abstraction and add churn for nothing. Both bodies now call `range_up`, and their comments say they
are sugar rather than a guard. Notably `recognizer.sprout:43` already *claimed* "upto(0) is the
empty range"; that claim only became true with this change.

### Why `range_by(a, b, step)` is not in either package

Not taste — arithmetic. `range_contains` and `range_count` with arbitrary step need modular
arithmetic to answer "is `target` on the step grid". Sprout has no `%` operator, and the hand-rolled
idiom is truncated division (`n - (n / m) * m`, as used at `bench/dispatch/dispatch_bench.sprout:37`),
which is **wrong for negative operands** — exactly the case a negative step introduces. Arbitrary-step
`contains` is an off-by-one factory until Sprout has a correct `mod`. File it; do not ship it.

---

## 5. Syntax and semantics impact

No spelling changes. `a..b` still parses to `ast.IntRangeExpr` (`stdlib/compiler/ast.sprout:118`)
and still means the inclusive interval. What changes is what a backwards one *means*.

Normative contracts, now in `spec-v0.md` §8.3. The `before` column uses the retired `range(a, b)`;
the `after` column its replacement `range_up(a, b)`.

| expression | before | after |
|---|---|---|
| `range_count(5, 1)` | `5` | `0` |
| `range_contains((5,1), 3)` | `true` | `false` |
| `range_to_list(5, 1)` | `[5,4,3,2,1]` | `Nil` |
| `range_fold(f, init, (5,1))` | folds 5 elements | `init`, `f` not applied once |
| `range_each(f, (5,1))` | applies `f` 5 times | no-op |
| `range_to_vec(5, 1)` | 5 elements | empty |
| `range_count(3, 3)` | `1` | `1` (unchanged — a single-element range) |
| `to_string(5, 1)` | `"IntRange(5, 1)"` | `"IntRange(5, 1)"` (bounds stored as given) |

And the descending mirror, which has no `before` because it could not be expressed:
`range_down(5, 1)` has five elements starting at 5, while `range_down(1, 5)` is **empty** — the
opposite crossing from the ascending case.

Bounds are stored as written, so `to_string` shows the operands and does not reveal the direction:
a descending range and its reversed ascending twin render alike. `tests/stdlib/test_to_string.spr`
therefore needed only the rename, not new expectations — its case labelled "descending" now
genuinely builds one via `range_down`, where before it was a bound-order accident.

**One asymmetry to document loudly rather than paper over.** `..` exists only in the ascending
form, so under Package B `5..1` would be empty while `range_down(5, 1)` descends. Under Package A
there is no such split. A descending literal is a separate decision either way.

---

## 6. Type-system impact

**No new types and no inference change.** `IntRange` stays an opaque primitive type name in the two
hardcoded lists (`bundler.sprout:1316`, `infer.sprout:5034`), and `infer_range` (`infer.sprout:4925`)
still types `a..b` as `TConst("IntRange")` — the added field is invisible to the type system because
the type stays opaque. This is the payoff of *not* making it a record: the third field is a runtime
detail, not a typing one.

Two signature changes at the extern boundary, both in `stdlib/prelude.sprout`:

- `extern fn int_range(start: Int, end: Int, step: Int) -> IntRange` — was 2-ary
- `extern fn int_range_step(r: IntRange) -> Int` — new

Neither is polymorphic and neither participates in inference beyond ordinary call checking.

**Accessors stay functions, and this is settled by evidence rather than preference.**
`examples/aoc_2025_day_5.sprout` passes `range_start` first-class to `sort_by`. A field read
is not a value and Sprout has no field sections, so replacing accessors with documented field reads
would break working code. `docs/style-guide-v0.md:282` also names `range_start(r)` as an
exemplar of permitted data-first accessor ordering. See Appendix A for why a microbenchmark
initially suggested otherwise and why that reading was wrong.

---

## 7. Error-message impact

One new diagnostic, following the convention `spec-v0.md` §8.1.2 already states (§3b). Proposed text:

```
ERROR: check: range `5..1` is empty, so it yields no values
  the start bound 5 is greater than the end bound 1, and a range counts upward only
  to iterate downward, reverse an ascending range instead
```

### Scope — what it does and does not catch

It fires **only when both bounds are integer literals** and `hi < lo`. Purely syntactic; no type
information needed.

It deliberately does **not** fire on a computed range. `range(0, n - 1)` at `n == 0` stays silent and
yields empty — that is the whole point of §2 goal 1, and warning on it would make the fixed idiom
unusable.

**Both spellings are covered.** `5..1` is an `ast.IntRangeExpr`, but `range_up(5, 1)` is an ordinary
call to a prelude function and is *not* that node. Catching only the syntax form would be a
half-diagnostic — and since most in-tree code uses the constructor rather than `a..b`, it would be
the less useful half.

- The syntax form is checked in `infer_range`, which already holds both operand expressions.
- The call form is checked in `infer_call`, in the arm matching a bare `ast.VarExpr` callee — the
  same place `print` is already special-cased. Matching the **bare** name is what makes this safe:
  prelude functions are not module-qualified, so a user's own `range_up` inside a module reads as
  `mymod.range_up` here and is correctly left alone. Every other call pays one string comparison.

Both share one message builder, so the spellings differ only in the form quoted back. The descending
mirror is covered too: `range_down(1, 5)` is empty for *its* direction and reports "is below the end
bound … counts downward only", suggesting `range_up`.

### Where it lives — the check phase, *not* where the precedent lives

The negative-literal-shift rejection is implemented as an `Err` from translation in
`stdlib/compiler/ast_to_ir.sprout` (`translate_folded_shift`). **Do not copy that location**: a
check-phase rejection carries a source position, and an `ast_to_ir` one does not. That rejection is
pinned by `tests/conformance/emit_error/negative_literal_shift*.spr`, the category for a program that
type-checks and is rejected downstream (`just test-emit-errors`).

The check phase gives the diagnostic a harness that is already gated in `ci-fast-gates`, plus better
source positions. So this design follows the *convention* the spec states while diverging from the
*location* the one existing instance chose.

Rejected alternative: `stdlib/compiler/lint_rules.sprout` — cheapest, and it already walks
`ast.IntRangeExpr` at `:126`, `:192`, `:433`, `:553` with `LintFinding` (`:15-19`) carrying
line/col/rule-id/message. **But lint is a separate `fmt_bin lint` subcommand (`justfile:80`), not
part of compilation**, so a finding would not block a build. A diagnostic that only fires when
someone runs `just lint` does not prevent the bug this document exists to prevent.

---

## 8. Compatibility and migration notes

**Breaking**: any caller relying on descending iteration. In-tree that is:

- `examples/int_range_demo.sprout:17,23` — `return_trip_crosses_loading_bay(6..2)` calls
  `range_contains(6..2, 4)`, which flips `true` → `false`. **The example's printed output changes
  from `124` to `24`.** No test catches this; only golden IR covers the file, and golden IR checks
  IR rather than output. This example exists to demonstrate the semantics being removed and must be
  rewritten, not merely re-snapshotted.
- Nothing else. No in-tree code *iterates* a descending range.

**uncharted-suns** is the language's primary consumer and the reporter of this defect. Package B
(chosen) requires migration there, and it is worth stating plainly what that migration is:

- **Every `range(a, b)` call becomes `range_up(a, b)`.** Mechanical, and a compile error at every
  site if missed — `range` is removed rather than deprecated, so nothing fails silently. That is the
  point of removing rather than aliasing: a retained `range` would keep working with the *new* empty
  semantics, which is exactly the case where silence would be harmful.
- **`a..b` is unaffected.** The syntax keeps working and means `range_up`.
- **No behavioural surprise beyond the fix requested.** Any site relying on `range(hi, lo)` counting
  downward becomes `range_down(hi, lo)`; any site that hit the `n == 0` bug is fixed by the rename
  alone.

`range_step` stays exported under Package B and becomes load-bearing again (it reads the new field
rather than fabricating a direction), so no accessor is withdrawn. Grepped: zero callers outside the
prelude, in-tree.

**Golden IR**: all 60 files in `tests/golden/ir/` reference `int_range` — the prelude is bundled
into every program — so **any** prelude change rewrites all 60. This is a constant, not a cost of
this design. Per AGENTS.md DoD #12 the full `git diff tests/golden/ir` must be read before
regenerating; the `just ir-golden-diff` report is truncated to `head -40` per file and is useless at
this width.

**Bootstrap seed**: `stdlib/prelude.sprout` is bundled into `compile_driver`, so `just refresh-seed`
is required and the `seed-fp-ack` bypass does not apply.

---

## 9. Tests added and updated

Per Definition of Ready #2/#3, these are written and confirmed failing before implementation.

**New** — `tests/stdlib/test_range_empty.spr`:

1. `range_count(range(5, 1)) == 0`
2. `range_to_list(range(5, 1)) == Nil`
3. `range_fold(add, 7, range(5, 1)) == 7` — the accumulator is returned untouched
4. `range_each` over a backwards range applies `f` zero times (observable via a `MutVec` witness)
5. `range_contains(range(5, 1), 3) == false`
6. `range_to_vec(range(5, 1))` is empty
7. `range(0, n - 1)` at `n == 0` iterates zero times — **the motivating case**
8. Boundary preserved: `range(3, 3)` still has exactly one element
9. Boundary preserved: `range(1, 5)` still ascends over five elements
10. `to_string(range(5, 1)) == "IntRange(5, 1)"` — bounds stored as given

**New** — two conformance fixtures under `tests/conformance/type_error/`, one per spelling (§7):

- `reversed_literal_range` — the `5..1` syntax form. Calls **no** prelude function, originally
  because a bare `.spr` got no prelude and `range_count` would have been unbound, masking the
  error under test. That reason expired on 2026-08-20: the prelude is unconditional
  ([prelude-scope-v0.md](./prelude-scope-v0.md)), so `range_count` would resolve fine now. The
  fixture is left minimal anyway — one diagnostic per fixture is the better shape.
- `reversed_literal_range_call` — the constructor form, carrying `range_up(5, 1)` *and* the
  descending mirror `range_down(1, 5)`. Has a `module` header, which is what makes the prelude
  available.

**The positive counterpart is `tests/stdlib/test_range_empty.spr`, not a `run/` fixture.** A `run/`
fixture cannot express it — those are preludeless, so `range_up` would be unbound. The stdlib test
already pins that a *computed* backwards range is accepted silently and yields empty, which is the
property that stops the diagnostic from being widened into the case §2 goal 1 exists to make legal.

**Updated**:

- `examples/int_range_demo.sprout` — rewritten; it currently demonstrates removed semantics
- `bench/dispatch/dispatch_bench.sprout:35`, `examples/digit_recognizer/recognizer.sprout:44` —
  `upto` workarounds retired
- golden IR snapshots (all 60), after reading the full diff

---

## 10. Spec and docs updates

`docs/spec-v0.md` currently says **nothing** about range semantics — `IntRange` appears only at
`:641` as a primitive type name and `..` only at `:948` in passing. It must acquire a normative
section stating:

- `lo..hi : Int -> Int -> IntRange`; both operands evaluated left-to-right
- the inclusive interval `[lo, hi]` when `lo <= hi`
- **empty when `lo > hi`**
- bounds stored as given, so `to_string` reflects the operands
- the empty contracts pinned per §5's table
- the surface remains **experimental**, not stable v0

Also updated:

- `docs/int-ranges-v1-draft.md` — §2 goal 4 and §6 rules 2-3 amended; §14 Q2 marked resolved
  (*defer*); §14 Q4 (half-open) noted as still open and unaffected
- `README.md:205-209` — the `n == 0` guard is obsolete; replace with the fixed semantics
- `BACKLOG.md:2448` closed; `:1804` (B5 half-open helper) annotated as demoted to sugar

---

## Appendix A — measured performance, and a wrong turn worth recording

Benchmarked on macOS arm64, clang `-O2`, two runs, order-reversed to cancel drift. 20M probe
iterations, 5M construction iterations.

| operation | builtin `IntRange` | Sprout record | delta |
|---|---|---|---|
| two field reads | 334ms / 342ms | 27.2ms / 28.3ms | record ~12x faster |
| construct + one read | 87.9ms / 97.2ms | 91.2ms / 102ms | record ~4% slower |
| `range_fold` over 5M | 27.3ms / 29.9ms | unaffected | neutral |

The 12x is **GC-rooting elision, not the heap-kind check**. `ir_rooting.sprout:89` treats every
`IRCall` as possibly allocating, so a live handle is pushed and popped as a GC root around each
accessor call; `IRGetField` is not a trigger at all.

**Why this did not change the API.** Iteration is unaffected because `range_fold` reads the
accessors *once per loop* (`prelude.sprout:109`) and then recurses on plain `Int`s. The only
beneficiaries would be the bodies of `range_contains` and `range_count`. Reshaping the public
accessor surface to chase a 12x figure that iteration never sees would have broken
the `sort_by(range_start, …)` call in `aoc_2025_day_5.sprout` (§6) for no measurable gain in real code.

**Rejected as unsound:** adding `int_range_start`/`int_range_end` to `is_nonallocating_read`
(`ir_rooting.sprout:45`) looked like a free win — both are provably non-allocating. But that
allow-list is keyed on **C symbol names**, and its invariant (`:39-44`) holds only because its three
entries are C symbols. A bare `.spr` file emits top-level Sprout functions *unqualified*, so a
Sprout `range_start` can collide with the allow-listed name and have its rooting elided while
genuinely allocating — a latent use-after-free. The C-extern-only version of this win remains
available and is unrelated to this design.

## Appendix B — why `IntRange` is not becoming a native Sprout record

> **SUPERSEDED 2026-08-19.** `IntRange` *is* now a native Sprout type — an ADT,
> `IntRange Int Int Int` in the prelude — and all five `int_range*` builtins are gone.
> This appendix is kept because it is the argument that lost, and three of its four
> claims were true; what it got wrong is what they were worth.
>
> - **The "load-bearing assumption" was about the wrong shape.** It refutes a *record*
>   (records get no runtime ctor registration, so `find_ctor_tag_by_name` fails). That
>   is correct and still is. But the implementation is an **ADT**, which *is*
>   registered — so the refutation never applied to the shape actually chosen. The
>   appendix rejected an option it had not fully enumerated.
> - **Cost 3 was worthless.** "Bare-file regression" is real — a preludeless `a..b` no
>   longer compiles. But a preludeless file cannot call `range_start`, `range_count` or
>   any other accessor either: they are Sprout prelude functions, and a call to one
>   is an unresolvable `@range_up` / `@range_start` that the IR PARSER rejects
>   ("use of undefined value") — not a link error, since a prelude function gets no
>   `declare` the way an extern does. So
>   the capability being protected was the ability to *construct a range you can
>   perform no operation on*. Nothing in the corpus used it.
> - **Costs 1 and 2 were real and were paid.** GC tracing does go from 0 children to 3
>   (the child count is the object's arity, so scalar fields are walked too), and every
>   ctor tag downstream of the prelude did shift, moving all ~60 goldens. Accepted
>   deliberately, with the diff read per DoD #12.
> - **The escape route the appendix itself named is what unblocked it.** It observed
>   that the regex consumer "could move under an opaque carrier name with zero C
>   change". The actual fix was better: `regex_find_match` returns a `Match` directly,
>   which also closed a separately-filed defect (a half-open span stored in an
>   inclusive-range type).
>
> **On performance, the appendix's implied cost is the wrong sign.** Measured on the
> emitted IR across all 60 goldens, the change *removes* **823 `alloca` +
> `sprout_gc_push_i64_root` pairs** (895 removed, 72 added). The mechanism is
> `ir_rooting.sprout:89`: every `IRCall` counts as possibly-allocating, so each
> `int_range_start(r)` — a call to a C extern — forced a GC root around it. A pattern
> match lowers to a field read (then `sprout_field`, now an inline load), not a
> trigger, so the rooting analysis can
> now see that reading a range field allocates nothing.
>
> An earlier note in this document cited a ~12× read slowdown from a micro-benchmark.
> That figure is **not reproduced here and contradicts the IR evidence above**, so it
> is withdrawn rather than restated: 823 fewer root operations cannot make reads
> slower. Cost 1 (GC tracing 0 → 3 children per range object) is still real and still
> paid; it is a mark-phase cost on live ranges, not a per-read cost.

Considered and rejected. It was attractive because it would have made `step` an ordinary field, so
symmetric constructors would need no new builtin and no approval.

**The load-bearing assumption is false.** Records are never registered with the runtime:
`ast_to_ir.sprout:551-558` passes `regs` through unchanged, commenting *"Not added to regs — GC
tracing is header-driven (arity in the object header), so no runtime ctor registration is needed."*
`find_ctor_tag_by_name` (`runtime/sprout_runtime.c`) therefore ends in
`sprout_fail("constructor metadata not registered")`. **C cannot construct a record by name.**

That is survivable — `stdlib/regex.sprout:32` is the only consumer of `regex_find_range` and
converts to a `Match` ADT immediately, so the three externs could move under an opaque carrier name
with zero C change. But three further costs are not:

1. **GC tracing gets worse.** `SPROUT_HEAP_RANGE` traces **zero** children
   (`sprout_heap_child_count_payload`). An arity-3 record reports 3, so three `Int`s are
   pointer-tested on every mark.
2. **Ctor-tag renumbering.** A prelude record consumes a tag (`ast_to_ir.sprout:553`,
   `next_tag + 1`) and the prelude bundles first, so *every subsequent tag in every program* shifts
   by one — visible in every `sprout_register_ctor` and `sprout_alloc_obj`. All 60 goldens change
   anyway (§8), but this makes the diff far wider and harder to read, defeating the read-before-
   regenerating rule.
3. **Bare-file regression.** `a..b` works with no prelude *today* because
   `declare i64 @int_range(i64, i64)` is hardcoded at `ir_lowering.sprout:557`. As a record literal
   it would need a ctor-table entry that a preludeless file has no way to get.
   > Narrowed on 2026-08-20: the prelude is unconditional
   > ([prelude-scope-v0.md](./prelude-scope-v0.md)), so this now applies only to a file that
   > opts out with `no_prelude`, not to every headerless file. Objections 1 and 2 are
   > unaffected — and 2 got *worse*, since the prelude now bundles into every program rather
   > than only those with a named module in their import closure.

**Conclusion:** if symmetry is wanted, the `long long step` field in `IntRangeVal` (Package B) is
strictly better than the record — it keeps GC tracing at zero children, renumbers no tags, and does
not regress bare files. Its only cost is one accessor builtin needing approval.

---

## Appendix C — adjacent findings

Turned up while surveying; none was in scope here, and each has since been fixed. The summaries
below record what was noticed and set aside.

1. **`lo..hi` unspaced did not compile** — `ERROR: check: Cannot infer the record type of '.hi'`,
   because a dot inside an identifier run was absorbed by the lexer, while `lo .. hi` and `0..n`
   both worked. **Fixed 2026-08-19**: an identifier run now ends before a `..` (spec §2), and the
   formatter emits the tight `a..b` on both sides. Was the one finding here that grew teeth — the
   formatter rewrote the working spaced form into the broken one, so "compiles" and "fmt-clean"
   were unsatisfiable together for that spelling.
2. **The negative-literal shift rejection had no conformance fixture**, because no conformance
   category was thought to cover an `ast_to_ir`-phase rejection. **Fixed**: `emit_error/` is that
   category, and `tests/conformance/emit_error/negative_literal_shift*.spr` pin the rejection.

Deliberately **not** filed: there is no `range_map`, and none should be added until a caller asks
for one — `range_to_list |> list_map` covers it, and the repo's convention is to add on demand
rather than for symmetry. Recorded here so a future reader does not read its absence as an oversight.

## Appendix D — generic `Foldable` consumers over a range (open decision)

**Context.** `Foldable` is a constructor class over `f a`; `IntRange` has kind `*`, so `find`,
`any`, `all`, `fold`, `fold_while` and `sum_by` reject a range (`BACKLOG.md`, "`IntRange` is not
`Foldable`"). The workaround, `range_to_list`, materialises every element even when the answer is
at index 0, and no range walk can stop early. §2 item 5 calls the split permanent; this appendix
reopens it.

**Measured** (macOS arm64, `-O2`, sum over `1..10_000_000`, user file, 5 runs):

| form | time | peak RSS |
|---|---|---|
| `range_fold(add, 0, 1..n)` | 0.03–0.04 s | 4 MB |
| `fold(add, 0, range_view(1..n))` (option 1) | 0.06–0.07 s | 3 MB |
| `fold(add, 0, range_to_list(1..n))` (today) | 0.92–1.52 s | ~632 MB |
| `sum_by(identity, range_cursor(1..n))` (option 3) | 0.43–0.52 s | 4–5 MB |
| `sum_by(identity, range_view(1..n))` | 0.15 s | 4 MB |

**Option 1 — opaque range view.** Prelude `export type RangeView a = | RangeView IntRange (Int -> a)`
without `(..)`; `range_view(r: IntRange) -> RangeView Int = RangeView(r, identity)` is the only
constructor. The field is a producer: it lets the instance return `a`, and is safe only because
the constructor is private. `instance Foldable RangeView` has two loops on `range_past_end` /
`range_at_end` that stop at `i == last` before computing `i + by`, so a range ending at `MAX_INT`
does not overflow; `fold_values` has no `cond` call. No `Functor`: `map` would return a lazy value
re-run on every fold, unlike `map` on `List`/`Vec`. A type-error hint in `type_mismatch_error`
names `range_view` for the fold family and a comprehension for `map`/`filter`, tested against
the current error text. `range_fold` stays (R1): it is effect-polymorphic, takes
`where linear b`, and is about 2× faster. Lands with or after BACKLOG P2 (effect-polymorphic
`step`), which also gives effectful early exit instead of a `range_fold_while`. Representation
prior art: repa's `ADelayed !sh (sh -> a)`; repa exposes the function and maps through it,
which this option deliberately does not.
Consequences: one adapter call at each use; two ways to fold a range; a compiler edit for the
hint (reseed, golden IR, smoke and rooting-cost gates); retired if option 4 lands. Ship only if
an in-prelude measurement of `fold`, `any` on a miss, `find` and `sum_by` stays near the
user-file numbers.

**Option 2 — `IntRange` becomes the view.** `type Range a` with the producer field,
`type alias IntRange = Range Int`, `instance Foldable Range`; `any(p, 1..5)` needs no adapter.
Consequences: breaks spec §8.3 items 1–3 (a public three-field constructor printed as
`IntRange(…)`); errors print `Range Int`; three compiler sites match `TConst("IntRange")`; every
range carries a fourth field (unmeasured against iterable-v0 §6 item 5); `range_fold`,
`range_contains`, `range_count` and comprehensions ignore a field that `Foldable` reads.

**Option 3 — cursor with a `Foldable` instance.** `exists s. Cursor s (s -> Step a s)` with
`Step a s = | Yield a s | Last a | Done`. Covers `String` and user unfolds. Consequences: one
allocation per element, about 3× option 1; commits iterable-v0 stage 2 to its option A before its
own precondition (a committed cursor test with a linear accumulator) is met.

**Option 4 — associated-type `Iterable`** (iterable-v0 §7 option B; `docs/associated-types-v0.md`).
The root fix; XL; parked.

**Option 5 — change nothing, add the hint.** No early exit over a range remains.

**Rejected.** Range twins per consumer (34 `where Foldable` signatures; against R1 and
collections-surface's removal of `*_fold_while`); `range_fold_while` alone (duplicates
`fold_while` once P2 lands); implicit `..`-to-list coercion (hidden O(n) allocation);
`..` as a list (Haskell's `enumFromTo :: a -> a -> [a]` relies on laziness and fusion);
subtyping (Scala `Range extends AbstractSeq[Int]`); a stored push fold (Sprout is rank-1);
a multi-parameter class (spec: none); a GADT without the field (index refinement deferred).
