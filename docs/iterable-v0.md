# Generic iteration and comprehension sources (proposal)

Status: **reviewed proposal — design discussion, 2026-12-20.** Prototype explicit
cursors first, with an associated-type `Iterable` class as a possible later
extension. The current language is specified by
[spec §5.10](spec-v0.md#510-list-comprehensions). Each implementation stage needs
design approval. See §10 for the adversarial review and rationale for this order.

## 1. Problem

Sprout has two independently designed iteration interfaces. Comprehensions
recognize a closed set of source types (`List a` and `IntRange`), while generic
collection functions require `Foldable f`, where `f` has kind `Type -> Type`.
Only `List` and `Vec` currently implement that class in the prelude.

The consequence is visible in ordinary text and collection processing:

```sprout
import stdlib.string as string

[c for c in vec_to_list(string.string_chars("aé🍀"))]
```

The expression returns a `List Char`, but obtains it through an intermediate
vector and list. A `Vec a` also needs conversion before it can be a generator,
despite already implementing `Foldable`. `IntRange` works in comprehensions but
cannot implement `Foldable` because it is a complete type with a fixed `Int`
element type. `String` has the same problem with `Char`.

The immediate request is `[c for c in text]`. The broader problem is that
iteration should be usable for any type with an ordered traversal and a known
element type. The compiler currently selects `list_fold` or `range_fold` in
`resolve_comprehension_source` and `comp_fold_name` in `stdlib/compiler/infer.sprout`.
Adding a branch for each new type would perpetuate this limitation.

The December stdlib review also records the range problem in
[§6](stdlib-review-2026-12-02.md#6-friendliness-traps).

## 2. Goals and scope

- Generalize comprehension sources to user-defined iterable types.
- Permit both parameterized and fixed-element sources, including `List`, `Vec`,
  `IntRange` and `String`, without intermediate collection conversions.
- Preserve comprehension evaluation order, guards, nested generators, effect
  propagation, irrefutable patterns and linearity checks specified in §5.10.
- Let ordinary collection functions reuse the same traversal protocol over time.
- Reuse existing traversal implementations and UTF-8 byte reads in Sprout.

The first implementation should cover finite, non-linear sources. Lazy
evaluation, asynchronous streams, consuming linear iterators, parallel or zip
generators, and changing the result collection selected by a comprehension each
require their own design decisions. Existing collection APIs must remain usable
during migration.

## 3. Prior art

| Language | Mechanism | Relevance to Sprout |
|---|---|---|
| Haskell | `Foldable t` operates on `t a`. | Same higher-kinded restriction as Sprout today. [Data.Foldable](https://hackage.haskell.org/package/base/docs/Data-Foldable.html) |
| Rust | `IntoIterator` determines `Item` and `IntoIter` through associated types. Strings expose a `chars()` adapter. | A concrete source type can determine its element type, and iteration is extensible. [IntoIterator](https://doc.rust-lang.org/std/iter/trait.IntoIterator.html) · [str::chars](https://doc.rust-lang.org/std/primitive.str.html#method.chars) |
| Python | Comprehensions use the language's iterable protocol with nested generators. | A single mechanism accommodates different source types. [Expression reference](https://docs.python.org/3/reference/expressions.html#displays-for-lists-sets-and-dictionaries) |
| Go | String range decodes one Unicode code point per iteration. | A precedent for direct text traversal with code-point semantics. [Language specification](https://go.dev/ref/spec#For_statements) |
| Clojure | Transducers transform reducing functions and can terminate a reduction early. | A push-based traversal can compose without intermediate collections. [Transducers reference](https://clojure.org/reference/transducers) |

Rust's [associated-type RFC](https://rust-lang.github.io/rfcs/0195-associated-items.html)
distinguishes types selecting an implementation from types determined by it.
This fits Sprout's single-dispatch-type rule and its
[typeclass policy](typeclass-policy-v0.md#53-p3--the-freeze-recommended), which already identifies
associated types as a possible extension.

## 4. Options

| Option | Benefit | Cost or limitation |
|---|---|---|
| Caller-side collection conversion | Available today. | Materializes input; source syntax remains cumbersome. |
| Add `String` and `Vec` to the compiler's current source set | Small language change; direct, efficient folds. | Every new source type needs another compiler branch; user-defined sources remain excluded. |
| Generalize comprehension lowering over the present `Foldable f` | Supports user-defined parameterized containers. | `IntRange` and `String` cannot supply instances of the existing class; both require adapters or special handling. |
| Provide an explicit `Iterator a` / cursor type | Library-defined traversal over fixed-element sources and custom states; works with today's type system. | Callers must adapt their sources explicitly; a pull step can incur indirect calls and allocations. |
| Dispatch on a complete source type via an associated element type | Direct comprehensions over all supported sources and generic functions. | Requires associated types, projection checking, and integration into instance resolution. |

**Recommended first step:** prototype an explicit `Cursor a` with adapters for
texts, vectors, ranges and user-defined sources. Comprehension lowering needs one
additional source kind for cursors. The adapter fixes the element type using
ordinary type parameters, and all string-specific code belongs in the library.

If direct syntax over arbitrary source types and generic functions returning
their element types are both required, a single-parameter `Iterable s` class
with an associated element type addresses the representation-level limitation of
the current `Foldable` kind. Select a traversal implementation by `s`, then use
that instance's element type when checking bindings. Multi-parameter classes and
functional dependencies are unnecessary.

### Design invariants

| Option | Safety and ergonomics | Performance to verify |
|---|---|---|
| Explicit conversions | Existing typing and error behavior; caller chooses the conversion. | Extra input allocations and passes. |
| Enumerated source kinds | Existing fold semantics can be preserved with compatible signatures; compiler grows with each source kind. | Match the current concrete folds. |
| Existing `Foldable` | Uniform traversal of parameterized sources with explicit adapters for fixed-element sources. Existing class instances need an effects migration. | Dictionary forwarding and adapter cost. |
| Explicit cursor | State and element types are checked using existing rules. Adapters can reject linear sources and elements via type variables without a `where linear` bound. | Per-step allocation, closure dispatch, stack depth. |
| Associated-type protocol | Direct syntax; requires a proof that projection checking, class dispatch and linearity preserve current safety. | Generic and specialized dictionary dispatch. |

All options must preserve linear result construction and ordinary empty-source
behavior. Cursor exhaustion is `Nothing` and terminating an effectful traversal
must be observable through its published contract. The proposed ordinary sources
need no new trapping operation. Performance costs in the table are hypotheses
until measured. The corpus should cover text, collections and user-defined
sources, beyond any single application.

### Pull vs push traversal

A pull interface would return an iterator from which a caller asks for each next
element. The iterator can expose a persistent cursor over a list, a vector index,
an integer range or a UTF-8 byte offset. It also makes lockstep iteration and
future lazy adapters straightforward.

A push interface accepts an accumulator and a step function and drives the
traversal itself. Sprout already has that shape in `list_fold` and `range_fold`.
Comprehensions already elaborate to nested folds, so push traversal can reuse
the traversal structure and avoid constructing a cursor or `Maybe` for each
element. [The laziness survey §6.4](laziness-v0.md#64-lazy-pipelines) identifies
these costs as hypotheses to measure. A pull iterator may also be efficient
with optimization; neither representation should be selected from a presumed
performance result.

Prefer fold-based comprehension lowering with a cursor fold as a candidate
driver. Explicit pull adapters also make lockstep traversal or lazy pipelines
possible in a separate design. A future associated-type protocol can offer
direct folds for sources with an efficient implementation.

### Existing-language feasibility probe

An existential constructor can hide the state type of an explicit cursor:

```sprout
type Cursor a = | exists s. Cursor s (s -> Maybe (a, s))
```

A temporary standalone program implemented a cursor over `List a` and an
effect-polymorphic tail-recursive fold over the unpacked state and step function.
The stage-1 compiler compiled and ran it on 2026-12-20. Summing `[1, 2, 3]`
returned `6`, and an IO step printed `1`, `2`, `3` in order before returning `6`.
This verifies the representation and effectful consumer; allocation cost and
other source adapters still need measurement.

The initial cursor design should investigate the following public shape
(names provisional):

```sprout
fn cursor_fold(step: local b -> a -> b !{e}, init: b, xs: Cursor a) -> b !{e} where linear b
```

Library adapters can provide `string.chars_cursor(text) -> Cursor Char`,
`vec_cursor(xs) -> Cursor a` and `range_cursor(r) -> Cursor Int`. For example:

```sprout
[c for c in string.chars_cursor("aé🍀")]
```

Checking a `Cursor a` generator uses `a` as its binder type. Its lowering calls
`cursor_fold` with the same accumulator and guards as a list generator. This
extends the existing closed set with a library-extensible representation.
`Cursor` may also implement the existing pure `Foldable` methods once its
early-stop behavior is defined. The probe did not exercise a linear accumulator;
that is a required test for the full fold before the compiler routes through it.

## 5. Candidate direct-source protocol (later stage)

The following uses illustrative associated-type syntax. Its exact grammar,
projection spelling and implementation require a dedicated type-system design.

```sprout
class Iterable s
  type Element
  fn iter_fold(step: local b -> Element s -> b !{e}, init: b, xs: s) -> b !{e} where linear b
  fn iter_fold_while(step: local b -> Element s -> b !{e},
                     cond: local b -> Bool, init: b, xs: s) -> b !{e}
```

The two methods match the existing `Foldable` distinction between a complete
fold and an early-stopping fold. Providing both avoids making every unrestricted
fold ask an extra predicate, and avoids adding a mandatory class method later.
Measure whether both are worth exposing before committing the public interface.

The class input is the complete source type, of kind `Type`. Every instance determines
exactly one element type. `Element` is an associated output, so inference must
never select an implementation by guessing the element type. For example, an
unresolved source cannot be inferred to be `String` simply because the element
is constrained to `Char`.

The full fold must accept an accumulator that holds linear values. This is
already supported by `list_fold`, and ordinary comprehensions can construct
lists of linear values, as tested by `comprehension_builds_linears` in
`tests/stdlib/test_linear_binders.spr`. Carry `where linear b` through each full
fold helper and instance. The early-stop method has a pure accumulator
predicate, so allowing it to inspect a linear accumulator needs a separate
ownership design. Associated types also need an explicit way to restrict the
element and source to unrestricted types. A class's own type variable is
unbounded under spec §5.8, and a non-linear source can produce a fresh linear
element. The checker must enforce these restrictions before the protocol is
available for comprehensions.

### Candidate standard instances

| Source | Element | Iteration order and implementation |
|---|---|---|
| `List a` | `a` | Head to tail; reuse existing list folds. |
| `Vec a` | `a` | Increasing index; make vector fold callbacks effect-polymorphic first. |
| `IntRange` | `Int` | Existing range direction, step and inclusive bounds. Reuse `range_fold`; add an early-stop variant. |
| `String` | `Char` | Unicode code points in text order. One UTF-8 byte-cursor traversal. |
| `Dict k v` | `(k, v)` | Candidate follow-up: ascending key order, as specified for the ordered tree; fold entries directly. |
| `Set a` | `a` | Candidate follow-up: ascending order, traversing the tree directly. |

For `String`, decode once per code point and advance the byte cursor by its UTF-8
width. Share decoding logic with `stdlib.unicode.utf8` and `string.string_chars`
at a layer that can be used without creating a prelude import cycle. Sprout's
existing `str_byte_at` and `str_byte_len` provide the necessary access. A string
is valid UTF-8 by construction, so decoding does not need to revalidate its bytes.
Combining marks and multi-code-point emoji each contribute their constituent
`Char` values. Byte and grapheme traversal can have explicit adapters later.
Avoid code-point indexing in the loop, which scans the prefix on every read.

`Dict` element choice must be deliberate. The current collections design deferred
`Foldable (Dict k)` because it would expose values while `dict_fold` receives keys
and values. An associated element type can express entries directly. Existing
membership helpers may still refer to dictionary keys, so their migration needs
separate review. See [collections surface §2](collections-surface-v0.md#2-goals-and-non-goals).

### Traversal contract

- Within an instance's documented order, a full fold invokes the step exactly once per
  source element. Thread the accumulator in that order. On an empty source,
  return the initial accumulator without invoking the step.
- For `iter_fold_while`, test the initial accumulator before the first visit and
  stop before visiting another element as soon as the pure condition fails.
  Rechecking an equal accumulator is allowed, as in the
  existing `fold_while` contract.
- A repeated traversal over the same immutable source starts from its beginning.
  This matters when an inner comprehension reuses a source for each outer element.
- The traversal effects are those of the callback. A source-producing expression
  can itself be effectful, as it can today. A pure callback does not implicitly
  acquire IO from the instance.

These rules justify `!{e}` on the step under the
[effect-polymorphism policy](effect-polymorphism-policy-v0.md#3-the-rule). The
condition has no specified invocation count and remains pure. Standard instances
should traverse with constant stack depth for linear sequences and bounded tree
depth for ordered trees. Generalizing the source set requires qualifying the
current constant-stack promise in spec §5.10: the standard sequence drivers
provide that guarantee, and user-defined implementations determine their own
traversal complexity. The comprehension lowering avoids materializing input
collections and still builds its reversed accumulator and final list.

## 6. Comprehensions and inference

Examples of the proposed surface:

```sprout
[c for c in "aé🍀"]
[c for c in "hello world" if c != ' ']
[n * n for n in vec_from_list([1, 2, 3])]
[(i, c) for i in 1..2, c in "ab"]
```

Generic code should also be able to name a constrained source type. For example,
using the provisional projection notation:

```sprout
fn collect(xs: s) -> List (Iterable.Element s) where Iterable s =
  [x for x in xs]
```

The compiler can retain the current check-and-elaborate pass in inference:

1. Infer each source left to right. Resolve the `Iterable` obligation from
   its type or an explicit generic constraint. Obtain the element type from
   that instance or the associated projection in the constraint environment.
2. Check generator pattern irrefutability, bindings and guards against the
   element type, as today.
3. Generate one call to the prelude's `iter_fold` per generator, with the
   existing nested accumulator lambdas and final `list_reverse`. Use normal
   class-method dispatch and the existing prelude-name hygiene rules.
4. Infer the synthesized expression within the same inference pass, so the
   ordinary effect and linearity checks see its lambdas and calls.

The lowering evaluates each source once at the same nesting level as today.
Guards, element order, effect order and the list result survive the change.
The existing context-directed `Vec` conversion remains applicable.

A completely unconstrained source such as `fn f(xs) = [x for x in xs]` may still
require an annotation or explicit constraint for the first implementation. A
known source with no instance should produce a positioned diagnostic such as
`a comprehension generator requires an Iterable source; no instance for X`.
Type errors in an element or guard should continue to point to user code.

Associated-type support is a prerequisite for direct-source class dispatch. A separate design
must address instance declarations and method checking after substituting the
associated type, projection identity and reduction, abstract projections in
generic signatures, constraint inference, instance coherence, termination,
exported metadata and separate compilation where applicable. Initially,
associated definitions can be ordinary types built from the instance's type
variables, with no arbitrary type-level recursion. Selection continues to use
one input type under the existing non-overlap policy. Generic code generation
must preserve representation and GC rooting correctness for unresolved element
projections, including instantiation at scalar and heap types.

Specific requirements from the adversarial review:

- Dispatch evidence must come from the source input. The existing first-variable
  search can spuriously infer `s = Int` from matching a projected `Element s`
  against `List Int`, before seeing the real source `Box Int` whose element is
  `List Int`. Projections need distinct representation and normalization rules;
  do not decompose them as injective type applications. Obtain source evidence
  and reduce its projection before the step lambda is checked.
- Instance context termination needs to account for projection reduction. For
  example, with `Element (Box a) = Trouble a Unit Unit`, a context on
  `instance C (Trouble a b c) where C (Element (Box a))` can look smaller in
  syntax but reduce to the same obligation. Initially exclude projections in
  instance contexts unless well-founded reduction and decrease can be proved.
- Existential escape, occurs checks and equality must track a projection's
  hidden source type. `collect(xs)` after unpacking `any Iterable` cannot return
  `List (Element hidden)` to a caller whose scope lacks `hidden`. Independently
  unpacked sources have no evidence of equal associated types. Initially
  restricting associated classes inside constrained existentials is an option
  until the general rule is designed.

## 7. Relationship to `Foldable` and migration

Existing `Foldable f` describes a constructor `f` of kind `Type -> Type`.
The proposed `Iterable s` describes a complete source `s` and its element type.
Replacing the meaning of `Foldable` immediately would break existing constraints
and instance declarations. If the class is adopted, add it separately and
forward its initial standard instances to existing fold implementations. Keep
the current generic consumers (`fold`, `any`, `find`, `count`, etc.) working while
evaluating how to unify the two interfaces. Effect-polymorphic concrete helpers
can be generalized independently of the `Foldable` class. Widening its method
effect rows requires a migration because existing instance implementations with
pure callbacks cannot satisfy a rigid polymorphic effect variable (spec §8.5).

A later migration can generalize consumers to `Iterable s` and document the
change from `where Foldable f` to a source-based constraint. Inventory user and
downstream instances and assess whether a compatibility adapter can be expressed
with the approved instance rules. A blanket `Iterable (f a)` instance would need
separate instance-head and coherence analysis; this proposal makes no assumption
that it is legal. The existing backlog work on `IntRange` and generic consumers
closes when those consumers actually accept ranges directly.

An explicit cursor implementation could be delivered independently if associated
types prove too large. It would provide a library-defined `Cursor a` that can be
folded and adapted from strings and other sources. Direct comprehensions over
that representation could be added as a bounded interim step after approval.

## 8. Proposed stages and verification

1. Agree on the explicit cursor prototype and its API. Test tail-recursive
   traversal, ordinary and linear accumulators, effect order, empty and Unicode
   sources, and user-defined adapters. Generalize concrete fold helpers where
   needed. Validate input allocation costs and cursor step overhead on tiny,
   empty and large sources, and nested comprehensions, including doubling-size
   measurements. Compare against direct list and range folds and
   `vec_to_list(string.string_chars(s))`. The existing forwarded-fold cost
   backlog is relevant to the choice of driver.
2. If the prototype is sufficient, admit `Cursor a` as a comprehension source,
   update spec §5.10 and documentation, and add positive and negative regression
   tests for source resolution, effect order, guards, user-defined adapters and
   linear result construction. Approve public cursor API and cost separately.
3. If directly iterable arbitrary sources are still needed, agree on the
   associated-type design, the iteration protocol, the early-stop method and
   the relationship to `Foldable`. Write normative typing rules and failing
   tests before implementation. Resolve §6's safety questions and review
   compatibility of existing class instances before changing any public class.
4. Implement associated types with one coherent input type and the standard
   `Iterable` instances. Add success and failure tests for instance checking,
   projections through type parameters, cross-module use, unresolved and invalid
   projections, non-injective element types, and ambiguous or missing instances.
5. Switch comprehension source checking and elaboration to use the class.
   Update spec §5.10, class rules in §8.5, diagnostics, README, stdlib reference
   and the original comprehension design. Preserve existing behavior tests and
   add conformance coverage for concrete and generic sources, custom instances,
   Unicode (empty text, ASCII, multibyte and combining sequences), vector/range
   order, nested sources, skipped inner effects, pattern errors, linearity and
   prelude-name shadowing.
6. Measure the implementation at concrete and generic call sites before
   broadening the protocol's use. Compare against direct `list_fold`/`range_fold`
   and `vec_to_list(string.string_chars(s))`, measuring time and allocations over
   ASCII and multibyte text at doubling input sizes. Verify stack behavior and
   absence of materialized intermediates. Investigate generic dispatch cost with
   the existing specialization and devirtualization machinery.
7. Generalize collection consumers and optional standard instances after the
   migration and semantics decisions in §7. Update or remove linked backlog
   entries as their actual work lands.

Compiler changes require the repository's full source, bootstrap and codegen
gates. No runtime or builtin addition is proposed. All changes to the normative
spec belong with their approved implementations.

## 9. Related open work

- `BACKLOG.md`: effect-polymorphic `vec_fold`/`vec_fold_while`, effect-polymorphic
  `Foldable` steps, `IntRange` lacking `Foldable`, collection combinator gaps,
  and default method bodies.
- [List comprehensions D2](list-comprehensions-v0.md#d2--checked-then-elaborated-both-inside-inference)
  records the previous decision to use a closed generator set because an
  extensible class could not express `IntRange`.
- [Laziness survey §6.4](laziness-v0.md#64-lazy-pipelines) compares push and pull
  traversal. Its file-line fold backlog entry is another potential consumer of
  traversal ideas, with source effects requiring separate design.
- [GitHub #990](https://github.com/cthulhu666/sprout-lang/issues/990) requests
  collection helpers and generic frequency counting; [#365](https://github.com/cthulhu666/sprout-lang/issues/365)
  records demand for effectful traversal. Neither currently specifies an iteration
  protocol.

## 10. Adversarial review (2026-12-20)

An independent high-reasoning Astra review challenged the original recommendation
to implement the associated-type class first. It identified four findings:

| Priority | Finding | Revision |
|---|---|---|
| Blocking | The full fold's unbounded accumulator variable rejected valid linear results. | Require `where linear b` and verify the existing linear-result comprehension; clarify unrestricted source and element constraints. |
| High | Generalizing `Foldable` effects would break existing pure-only instances before the migration decision. | Generalize concrete helpers independently; defer class migration. |
| High | Projection-aware dispatch, termination, existential escape and generic representation rules are missing. | Require a separate type-system design resolving the scenarios in §6. |
| Medium | Constant-stack and allocation claims exceeded what the protocol promises. | State the guarantee for standard drivers and measure cursor/dispatch costs before commitment. |

The reviewer recommended either extending the concrete source set for immediate
text use, or prototyping a cursor for uniform library extensibility. The latter
matches the motivating requirement for avoiding string-specific compiler
handling. This proposal therefore stages the cursor experiment first and keeps
the associated-type approach conditional on demonstrated need and a separate
soundness design. The review did not implement the proposed language changes.
