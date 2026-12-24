# Generic iteration and comprehension sources (proposal)

Status: **stage 1 landed, 2026-12-21.** Stage 1 widened the closed set of comprehension
sources with `Vec` (1a: #1060, #1062) and `String` (1b). Stage 2, a
mechanism for user-defined sources, is chosen later and must not break stage 1 programs (§6).
Each stage needs design approval. The current language is specified by
[spec §5.10](spec-v0.md#510-list-comprehensions).

## 1. Problem

Sprout has two iteration interfaces, designed apart. Comprehensions accept a closed set of
source types, `List a` and `IntRange`, chosen in `resolve_comprehension_source` and
`comp_fold_name` (`stdlib/compiler/infer.sprout`). Generic collection functions require
`Foldable f`, where `f : Type -> Type`; only `List` and `Vec` implement it.

So iterating a string's characters goes through two copies:

```sprout
import stdlib.string as string

[c for c in vec_to_list(string.string_chars("aé🍀"))]
```

A `Vec a` also needs `vec_to_list` before it can be a source, though it implements
`Foldable`. `IntRange` and `String` cannot implement `Foldable` at all: each is a complete
type with a fixed element type (`Int`, `Char`), and `Foldable` has nowhere to put it. The
December stdlib review records the range case in
[§6](stdlib-review-2026-12-02.md#6-friendliness-traps).

## 2. Goals and non-goals

Goals:

- `[c for c in text]` and `[x for x in vec]`, with no intermediate collection.
- Later, user-defined sources, added without breaking any program stage 1 accepts.
- Keep §5.10's evaluation order, guards, nested generators, effects, irrefutable patterns
  and linearity rules.

Non-goals: lazy or asynchronous sources, consuming linear iterators, zip generators, a
result type other than `List`, `Dict` and `Set` sources, byte or grapheme iteration of
strings. Each needs its own design.

## 3. Prior art

| Language | Mechanism | Relevance |
|---|---|---|
| Haskell | `Foldable t` works on `t a`. `mono-traversable`'s `MonoFoldable mono` adds `type family Element mono`, with `type Element Text = Char`. | `Foldable` has Sprout's kind limit; `MonoFoldable` is the associated-type design of §7 option B, in production use. [Data.Foldable](https://hackage.haskell.org/package/base/docs/Data-Foldable.html) · [Data.MonoTraversable](https://hackage.haskell.org/package/mono-traversable/docs/Data-MonoTraversable.html) |
| Rust | `IntoIterator` fixes `Item` through an associated type. `str` does not implement it: the caller picks `.chars()` or `.bytes()`. | Associated types give extensibility; Rust refuses to pick a default element for strings. [IntoIterator](https://doc.rust-lang.org/std/iter/trait.IntoIterator.html) · [str](https://doc.rust-lang.org/std/primitive.str.html) |
| Go | A string range yields one code point per step. A range over a function `func(yield func(V) bool)` lets any library define a source. | Code points as the string default. A push iterator as a plain function type, with no class. [For statements](https://go.dev/ref/spec#For_statements) |
| Python | Comprehensions use the iterator protocol. "Strings are immutable sequences of Unicode code points"; iterating one yields one-code-point strings. | One protocol for all sources; code points as the default. [Expressions](https://docs.python.org/3/reference/expressions.html#displays-for-lists-sets-and-dictionaries) · [str](https://docs.python.org/3/library/stdtypes.html#text-sequence-type-str) |
| Swift | `for c in s` yields `Character` values, each "a single extended grapheme cluster". | Graphemes as the default. [Strings and Characters](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/stringsandcharacters/) |

Three positions: code points (Go, Python), graphemes (Swift), refuse to choose (Rust).
Stage 1 picks code points — Unicode scalar values, which is what a Sprout `Char` holds
(`char_from_codepoint` rejects surrogates in `sprout_validate_codepoint`):

- **Graphemes lose** because the element would be a `String`, not a `Char`, and
  segmentation needs the Unicode tables in `stdlib.unicode.grapheme`, which the prelude
  cannot import. Grapheme iteration can be an adapter returning a `List String`.
- **Refusing loses** because it keeps the adapter call this change exists to remove. Sprout
  already treats a string as a sequence of `Char`: `string_chars` and `str_char_at` work in
  scalar values. A byte walk has a different element type (`Int`) and stays an explicit call.

The choice is permanent: stage 2 cannot change what `[c for c in text]` yields.

## 4. Plan

**Prerequisite, landed (#1060):** add `where linear b` to `range_fold` (§5.2 item 1).
It fixes a bug in today's set and needs no new source.

**Stage 1** adds `Vec a` (element `a`) and `String` (element `Char`) to the closed set.
Each gets a direct fold in the prelude, as `List` and `IntRange` have, and the compiler gains
a source kind. It ships in two parts:

- **1a, `Vec`.** Landed (#1062).
- **1b, `String`.** Landed: the UTF-8 arithmetic moved into the prelude first (§5.3).

**Stage 2** adds user-defined sources, by one of the mechanisms in §7. It is designed when a
user type needs it, under the compatibility contract in §6.

[List comprehensions D2](list-comprehensions-v0.md#d2--checked-then-elaborated-both-inside-inference)
already records that "widening the set later (`Vec`) is compatible; narrowing it would not
be". Stage 1 is that widening.

## 5. Stage 1 design

Both halves of §5.4–§5.6 have landed: `Vec` in #1062 and `String` in 1b. The text below
is the design as built.

### 5.1 Semantics

| Source | Element | Order |
|---|---|---|
| `String` | `Char` | Unicode scalar values in text order. A combining sequence or multi-scalar emoji gives each of its `Char`s. |
| `Vec a` | `a` | Increasing index. |

Everything else in §5.10 is unchanged: each source is evaluated once per iteration of the
generators around it, guards skip the generators to their right, and effects occur in that
order. The result is a `List`, wrapped in `vec_from_list` in a `Vec` context (D8).

Examples:

```sprout
[c for c in "aé🍀"]                      # ['a', 'é', '🍀']
[c for c in "hello world" if c != ' ']
[n * n for n in vec_from_list([1, 2, 3])]
[(i, c) for i in 1..2, c in "ab"]
```

### 5.2 Folds

The comprehension rewrite calls one fold per generator, so the fold's signature sets what a
comprehension over that source can do. `list_fold` is the model:

```sprout
fn list_fold(step: local b -> a -> b !{e}, init: b, xs: List a) -> b !{e} where linear a, linear b
```

- `local` step: the element and guards may read a borrowed value (spec §5.8, "comprehensions
  included").
- `!{e}` on step and result: the element and guards may perform effects.
- `where linear b`: the result list may hold linear values
  (`comprehension_builds_linears` in `tests/stdlib/test_linear_binders.spr`).
- `where linear a`: harmless today, since §5.10 rejects linear binders.

Changes:

1. **Landed (#1060).** **`range_fold` and `range_fold_go`: add `where linear b`** (the
   prerequisite PR). On
   master, `[File(k) for k in range_up(1, n)]` is rejected ("`range_fold` takes `b` as a value
   it may copy or drop"), while `[File(k) for k in [1, 2, n]]` compiles. §5.10 does not limit
   linear results to list sources.
2. **Landed (#1062).** **`vec_fold` and `vec_fold_indexed`: give the step and result
   `!{e}`, and add `where linear b`.** This is the `vec_fold` row of
   [collections surface](collections-surface-v0.md) R4 and the `vec_fold` half of the backlog
   entry "`vec_fold` and `vec_fold_while` take only a pure step". No `linear a`: `vec_get`
   leaves the element in the vector, so a `Vec` walk cannot consume linear elements
   (collections surface §2). Both changes only accept more programs; `Foldable Vec` and
   existing pure callers still fit.
3. **Landed (1b).** **New prelude `string_fold`:**

   ```sprout
   fn string_fold(step: local b -> Char -> b !{e}, init: b, s: String) -> b !{e} where linear b
   ```

   It walks the bytes once with `str_byte_at`, stepping by each scalar's UTF-8 width. A
   `String` is always valid UTF-8 (spec §4), so it does not revalidate. It never indexes by
   scalar, which rescans the prefix on every read. The byte read must keep the shape
   `inlines_byte_read` (`stdlib/compiler/ast_to_ir.sprout`) lowers to an unboxed read; pin it
   with an IR test (`tests/stdlib/test_string_fold_ir.spr`). It reads each continuation byte with
   `str_byte_at` and builds the `Char` with `char_from_codepoint`, the only `Int -> Char`
   constructor, one extern call that checks the scalar range again.

All three loops must be self tail calls, so §5.10's constant-stack claim stays true.

### 5.3 UTF-8 decoding in the prelude (landed before 1b)

The rewrite emits prelude names, and the prelude has no imports, so `string_fold` cannot
call `stdlib.unicode.utf8`. Sprout already decodes UTF-8 twice: `utf8.seq_length`,
`codepoint_at` and `decode_at` (over `Bytes`), and `decode_codepoint_at` in
`stdlib/compiler/source.sprout` (over `String`). The C runtime has its own
(`sprout_utf8_char_width`, `sprout_utf8_decode_at`), which it needs to validate every `String`.

Every way to give the prelude a decoder today either adds a copy (a private one in the
prelude), puts byte arithmetic in the public prelude, moves a compiler helper there, adds
builtins, or makes a `String` source depend on an import. None is a long-term answer.

The long-term answer is the one Haskell, Rust and OCaml use: the prelude is built from lower
layers. That needs a design of its own, `docs/prelude-layering-v0.md`. Its mechanism, named
grants, has landed (#1063), and so has its migration item 1, which moved the UTF-8 arithmetic
into the prelude. 1b builds on it.

### 5.4 Compiler

- `resolve_comprehension_source`: `Vec a` gives `(a, KindVec)` and `String` gives
  `(Char, KindString)`. The name test is canonical, since user types are module-qualified
  after bundling.
- `comp_fold_name`: `KindVec` gives `vec_fold`, `KindString` gives `string_fold`. The bundler
  renames a local named like a prelude value
  ([prelude-name identity](prelude-name-identity-v0.md)), so shadowing needs no change.
  `linear_check` recognizes synthesized folds by binder prefix, not fold name.
- Diagnostics: both `unsupported_source_message` and `undetermined_source_message` list the
  four kinds; the `vec_to_list` hint goes away.
- `no_prelude` files: a `String` source there must fail as a `List` source does today, not
  with an unknown `string_fold`. Test it.
- Do not use the new sources inside `stdlib/compiler/` in the same PR: that needs the
  2-step bootstrap ([debugging](debugging.md#2-step-bootstrap-protocol)).

### 5.5 Spec and docs

- §4: define `Char` as a Unicode scalar value. The spec does not say so today.
- §5.10 "Generator sources": list the four types with element types and order. "Known
  source type" means the head constructor is solved: `[x for x in []]` is accepted with its
  element unsolved, and so is `[x for x in vec_empty()]`. Say the set is closed *for now*.
- §5.8 `local` list: add `string_fold`; update `formal/spec-snapshot/spec-5.8-linear.md`
  (`just lean-spec-snapshot-check`).
- `docs/list-comprehensions-v0.md`: the non-goal "No `Vec` sources", the D2 table and the
  test list's "`Vec` source rejected".
- `docs/idiomatic-sprout.md`: the "bridge a Vec through `vec_to_list`" example and the
  comprehension section.
- `docs/collections-surface-v0.md`: strike the `vec_fold` R4 row and its test.
- `docs/stdlib-reference.md`: `string_fold`, the new `vec_fold` signature, the UTF-8 core.
- `BACKLOG.md`: narrow the `vec_fold` entry to `vec_fold_while` and the other traversals;
  delete this proposal's entry.

### 5.6 Tests and measurement

Tests, written failing first. Together they are the executable form of §6: stage 2 must
pass them unchanged.

- Run, `String`: empty, ASCII, 2-, 3- and 4-byte scalars, a combining sequence; equal to
  `vec_to_list(string.string_chars(s))` over a mixed-width corpus.
- Run, `Vec`: order; a `Vec` source in a `Vec` context (`fn f(v: Vec Int) -> Vec Int =
  [x + 1 for x in v]`).
- Run, both: guards; nested generators of mixed kinds; effect order of an effectful element;
  an effectful inner `String` source evaluated once per outer element; linear results,
  including range outer with `String` or `Vec` inner; a borrowed value read in the element;
  a local shadowing `string_fold` and `vec_fold`; 100k elements in constant stack, as
  `tests/stdlib/test_comprehension_hygiene.spr` does for ranges.
- Head-known sources with unsolved elements: `[x for x in []]`, `[x for x in vec_empty()]`.
- Type errors: rewrite `tests/conformance/type_error/comprehension_unsupported_source.spr`,
  whose `vec_singleton(1)` source now compiles, to use a `Dict`; an unknown source; a
  refutable pattern over a `String` source; a `Vec a` source under `where linear a` reports the
  generator, not `vec_fold`; a `String` source in a `no_prelude` file.
- Stdlib: `string_fold` and `vec_fold` with an effectful step and a linear accumulator;
  `string_fold` in `tests/stdlib/test_local_combinators.spr`; `vec_fold` passed as a value.

Measured (2026-12-21, macOS arm64, `-O2`, runtime counters from `SPROUT_DEBUG_ALLOC=1`, input
built outside the timed region and its allocations subtracted; median of 7 runs, ns per element
at 1M, 2M, 4M and 8M elements). The single-copy `String -> List Char` row is skipped (§9):

| Workload | Objects, bytes per element | ns per element, 1M / 2M / 4M / 8M |
|---|---|---|
| ASCII `[c for c in s]` | 2.00, 64 | 50 / 32 / 43 / 52 |
| ASCII `vec_to_list(string_chars(s))` | 3.00, 96 | 58 / 62 / 54 / 62 |
| Mixed 1-4 byte `[c for c in s]` | 2.00, 64 | 36 / 40 / 46 / 41 |
| Mixed `vec_to_list(string_chars(s))` | 3.00, 96 | 62 / 53 / 59 / 59 |
| `[x for x in v]`, `Vec Int` | 2.00, 64 | 38 / 29 / 34 / 43 |
| `[x for x in vec_to_list(v)]` | 3.00, 96 | 46 / 55 / 56 / 55 |

The two objects per element are the reversed accumulator and its final reverse; the bridge adds
the intermediate list. Allocation is exactly flat in size. Time carries run-to-run noise and a
mild drift at 4M and 8M elements, which the bridge forms show too, so it is not specific to the
new folds. Its cause is not isolated; collecting the growing live list is the suspect. A source kind costs one third fewer
allocations and about 15 to 50 percent less time per element than the adapter it replaces, with no
per-element growth beyond the list it builds.

Gates: a prelude and compiler change, so the full Definition of Done applies, including
reseed and golden IR.

## 6. Compatibility contract for stage 2

Stage 2 must accept every program stage 1 accepts, with the same result:

1. **Element types are fixed.** `List a → a`, `IntRange → Int`, `String → Char` (scalar
   values), `Vec a → a`.
2. **Behaviour is fixed.** For the four built-ins: element order, one step per element,
   effect order, the constant-stack bound.
3. **Source resolution may only widen.** A source whose head constructor is solved resolves,
   whatever its arguments. Stage 2 may accept more, never less.
4. **The checked call may only widen.** Whatever stage 2 elaborates a generator to — the
   built-in fold, `iter_fold` or `cursor_fold` — it is checked against a signature at least
   as permissive, per built-in source: a `local` step; `!{e}` on step and result;
   `where linear b`; and `where linear a` for `List`, should linear binders arrive first.
5. **Cost does not grow.** No per-element allocation or dictionary call is added for the
   four built-ins, checked against the §5.6 numbers.
6. **One mechanism.** No second, parallel way to pick a source. Either the four built-ins
   become instances of the new class, or the new mechanism is one more member of the closed
   set (§7 option A).

Error message wording is not part of the contract.

## 7. Stage 2 options

### Option A: an explicit cursor as one more source kind

```sprout
type Cursor a = | exists s. Cursor s (s -> Maybe (a, s))

fn cursor_fold(step: local b -> a -> b !{e}, init: b, xs: Cursor a) -> b !{e} where linear b
```

A library type offers an adapter, and the user writes `[x for x in tree_cursor(t)]`. The
compiler adds one source kind. `cursor_fold` has no `linear a`, so a cursor cannot hand out
linear elements.

An earlier draft reports a probe of this shape on 2026-12-20: a cursor over `List a` and an
effect-polymorphic fold compiled and ran. The probe is not committed and did not try a
linear accumulator. Commit it as a test, with a linear accumulator, before choosing A.

The cursor is pull-based because Sprout has no higher-rank types: the push form, a function
`forall b. (local b -> a -> b) -> b -> b`, cannot be stored as a value. Go's range-over-func
is push-based, but its `yield` mutates state in scope, which a pure Sprout fold cannot do.
Pull costs a `Maybe (a, s)` and a tuple per element, plus a call through the hidden step.

### Option B: a source class with an associated element type

```sprout
class Iterable s
  type Element
  fn iter_fold(step: local b -> Element s -> b !{e}, init: b, xs: s) -> b !{e} where linear b
```

`[x for x in t]` works for any instance, and generic code can name `Element s`. This is
`MonoFoldable`'s design. The four built-ins become instances that forward to their folds.

It needs associated types, a large type-system addition (demand and costs:
`docs/associated-types-v0.md`). A separate design must settle:

- **Dispatch from the source only.** Matching `Element s` against `List Int` must not solve
  `s`. Projections are not injective and need their own representation and normalization.
  The instance is found from the head constructor alone (§6 item 3), and its projection
  reduced, before the step lambda is checked; `infer_arg_slots` already types non-lambda
  arguments first.
- **Termination.** A projection in an instance context can look smaller and reduce to the
  same obligation. Initially forbid projections in instance contexts.
- **Existentials.** A projection over an unpacked existential's hidden type must not escape
  its scope, and two unpacked sources have no evidence of equal element types. Initially
  forbid associated classes inside constrained existentials.
- **Linearity.** A class's own type variable is unbounded and takes no `where linear`
  (spec §5.8). The design needs a way to keep the source and element non-linear, and a way
  to express `List`'s `linear a` through a projection (§6 item 4).
- **Codegen.** Representation and GC rooting for an unresolved `Element s` at scalar and
  heap types, without boxing each element (§6 item 5).
- **`Foldable`.** Its methods are pure, and widening them to `!{e}` breaks pure-only
  instances under rigid effect variables (spec §7 rule 8). Decide whether `Iterable` replaces
  `Foldable` for generic consumers, and how `where Foldable f` code migrates.

### Choosing

Pick A if user sources are rare and an adapter call is acceptable. Pick B if bare syntax
over user types, or generic functions over `Element s`, are needed. Under either, §6 holds.

## 8. Design invariants

| Invariant | Stage 1 |
|---|---|
| No silent drop of a linear value | Generator binders still cannot be linear (§5.10). Accumulators are threaded through `where linear b` folds. |
| Failure is a value | No new failure. An empty source returns the initial accumulator. |
| No new process abort | `string_fold` reads past the end as `Nothing` and stops; valid UTF-8 needs no error path. |
| One mechanism per job | Source choice stays one closed set. §6 item 6 binds stage 2 to the same. `Foldable` remains a separate job: generic consumers over `f a`. |
| Typical workloads | Text and vector processing are common in general-purpose code. |
| Measured performance | §5.6 measures against the current workarounds; §6 item 5 holds stage 2 to it. |

## 9. Rejected for stage 1

- **A library function, `String -> List Char` in one copy.** `chars_loop` in
  `stdlib/string.sprout` already builds that list before copying it to a `Vec`. It needs no
  language change, but still allocates a cons cell per scalar before the comprehension
  starts, and `Vec` sources still need `vec_to_list`. §5.6 measures it as a baseline.
- **Cursor first.** `[c for c in string.chars_cursor(text)]` still needs an adapter, and a
  per-element allocation, for the case that motivates the change.
- **Associated types first.** A large type-system feature with open soundness questions
  (§7 option B) blocks a small, compatible widening.
- **Generalize comprehensions over `Foldable`.** Cannot express `String` or `IntRange`.

## 10. Related open work

- `BACKLOG.md`: `vec_fold` effects;
  effect-polymorphic `Foldable` steps; `IntRange` lacking `Foldable`; the table builder that
  needs `range_fold` with `where linear b`.
- [Laziness survey §6.4](laziness-v0.md#64-lazy-pipelines): push vs pull traversal.
- [Typeclass policy §5.3](typeclass-policy-v0.md#53-p3--the-freeze-recommended): associated
  types as a possible extension.
- [Collections surface §2](collections-surface-v0.md#2-goals-and-non-goals): linear elements
  in a `Vec`, and why `Foldable (Dict k)` was deferred.
- [#990](https://github.com/cthulhu666/sprout-lang/issues/990) (collection helpers),
  [#365](https://github.com/cthulhu666/sprout-lang/issues/365) (effectful traversal).
