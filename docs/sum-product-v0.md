# `sum` / `product` — design (v0, 2026-12-01)

**Status:** implemented. Normative: spec §8.1 (`stdlib.math.int`); the `Double` and `BigInt`
forms are in [stdlib-reference.md](stdlib-reference.md). This added `sum` and `product` to §8
(math modules). It follows the per-type module split of
[math-transcendental-v0.md](math-transcendental-v0.md) §4 and leaves the classes to
[numeric-types-v1-draft.md](numeric-types-v1-draft.md) N1. It fills
[collections-surface-v0.md](collections-surface-v0.md) §6's `sum, sum_by` row with a per-type
form for now.

## 1. Problem

The prelude has `vec_sum(Vec Int)` and `vec_sum_by(a -> Int, Vec a)`. Nothing sums a `List`, a
`Double`, or a `BigInt`, and nothing takes a product. Callers write the fold by hand.

A regex census (`fold(\ (acc, x) -> acc + …` / `acc * …`) over this repo and the Sprout code
downstream of it finds about 180 sum-shaped `list_fold` / `vec_fold` / `fold` calls from `0` or
`0.0`. About 40 are a plain sum (`acc + x`), the rest are `sum_by`, and about a third are over
`Double`, which `vec_sum` cannot take. Product folds are rare: three, two of them `product_by`.
Many in-repo hits are tests that exercise `fold` itself and stay as they are.

## 2. Goals and non-goals

Goals:
- `sum`, `sum_by`, `product`, `product_by` for `Int`, `Double` and `BigInt`, over any `Foldable`.
- No caller slower per element; per-call cost measured and stated (§6).
- Semantics specified: order, empty case, overflow, NaN.
- Generalising later costs call sites an import line, nothing more (§5 D1).

Non-goals:
- Numeric classes (`Additive`, `Numeric`, …). They are N1's, decided with the whole hierarchy.
- A generic prelude `sum`. It needs those classes.
- `mean`, `dot`. `mean` needs division, which is N1's `Real`.
- Compensated or pairwise `Double` summation (D3).
- `MutVec`, `range_fold` and other non-`Foldable` sources. `IntRange` has kind `*` and cannot be a
  `Foldable` instance; `MutVec` folds are effectful.

## 3. Prior art

Checked against source or the official reference, 2026-12-01.

| Language | Signature | Polymorphism from | Empty | Float algorithm |
|---|---|---|---|---|
| Haskell | `sum :: (Foldable t, Num a) => t a -> a` (a `Foldable` method) | `Num` | `0` / `1` | naive; list instance is `foldl' (+) 0` |
| PureScript | `sum :: Foldable f => Semiring a => f a -> a` | `Semiring` (add, zero, mul, one in one class) | `zero` / `one` | naive `foldl` |
| Elm | `sum : List number -> number` | built-in `number` variable | `0` / `1` | naive `foldl` |
| Rust | `fn sum<S: Sum<Self::Item>>(self) -> S` | `Sum` / `Product` traits | `0`; `-0.0` for floats | naive `fold` |
| Scala | `def sum[B >: A](implicit num: Numeric[B]): B` | `Numeric` | `num.zero` | naive `foldLeft` |
| OCaml | none in Stdlib; Base `List.sum (module M) xs ~f` | first-class module (`zero`, `+`) | `M.zero` | order documented as unspecified |
| Python | `sum(it, start=0)`, `math.prod`, `math.fsum` | duck typing | `start` | Neumaier since 3.12 |
| Julia | `sum(itr)`, `sum(f, itr)` | generic `+` | `zero(T)` | pairwise for arrays |
| Kotlin | `Iterable<Int>.sum()`, one overload per type; `sumOf` | overloading | `0` | naive; no `product` |
| Swift | none; `reduce(0, +)` | — | — | — |

Where they diverge: (1) the source of polymorphism — a class (Haskell, PureScript, Rust, Scala),
a built-in pseudo-variable (Elm), overloading (Kotlin), or nothing; (2) one class for `+` and `*`
(PureScript, Haskell `Num`) or separate ones (Rust); (3) float accuracy — six of the typed
languages fold naively, Python and Julia do not. Kotlin is the nearest to this design: one
function per element type, generic over the container. Sprout has no overloading, so the module
plays that role.

## 4. Design

The same four names in each per-type module, generic over the container:

```sprout
# stdlib.math.int
# O(n). Left to right from 0; an empty structure gives 0. Traps on overflow.
export fn sum(xs: c Int) -> Int where Foldable c = fold(add_int, 0, xs)
export fn sum_by(f: local a -> Int, xs: c a) -> Int where Foldable c =
  fold(\ (acc, x) -> acc + f(x), 0, xs)
export fn product(xs: c Int) -> Int where Foldable c = fold(mul_int, 1, xs)
export fn product_by(f: local a -> Int, xs: c a) -> Int where Foldable c =
  fold(\ (acc, x) -> acc * f(x), 1, xs)
```

- `stdlib.math`: the same four over `Double`, from `0.0` / `1.0`.
- `stdlib.math.bigint`: the same four over `BigInt`, from `from_int(0)` / `from_int(1)`, through
  the module's own `add` / `mul`. Called qualified (`bigint.sum(xs)`), as the module is.

Use:

```sprout
import stdlib.math.int (sum_by)
import stdlib.math as math

let total_hp = sum_by(\u -> u.hp, units)
let total_mass = math.sum_by(\b -> b.mass, bodies)
```

## 5. Decisions

**D1. Split by module now; classes come with N1.**

| Option | Covers | Cost |
|---|---|---|
| **(a) Per-type modules (chosen)** | Int, Double, BigInt | An import per caller; a module summing two types qualifies one |
| (b) `Additive` / `Multiplicative` classes now | Int, Double, BigInt, user types | Fixes N1's class shape before N1's review — `negate`'s place, monoid vs group, one class or two |
| (c) `Int`-only prelude `sum` | Int | Misses the third of sites that sum `Double` |
| (d) `fold_map` + `wrap Sum = Int` (Haskell's `Monoid` route) | per wrapper | A wrapper per number type, wrap/unwrap at every call |
| (e) Elm-style `number` variable | Int, Double | Type-system work as large as the class, and closed to user types |

(b) was the first draft of this design. A review found it had to change N1: classes carry no
default bodies (spec §8.5, *Instance rules*), so `negate` added to `Additive` later would reject
every existing instance, user instances included. That decision belongs to N1's review, with the
whole hierarchy in view. (a) needs no class and no prelude change.

(a) generalises cheaply because the names match the future generic ones, as math-transcendental §4
argued for `sqrt` and `pow`. When a generic prelude `sum` lands, a caller drops its import line.
No user types get `sum` until then; the census found no such sums.

**D2. When the generic `sum` lands, the module versions stay only if they are faster.** Nothing
forces their removal: an imported name and a prelude name can both exist. `stdlib.math.int`
already exports `max` / `min` beside the prelude's generic `max` / `min`, kept because the generic
one compares through `Ord` (the prelude comment: "~10× slower"). Keeping a copy has a cost,
checked on the current compiler: a selective import shadows the prelude name for the whole file,
so in a file that imports `stdlib.math.int (max)`, `max(1.5, 2.5)` fails with
`Int vs Double`, and the error does not mention the generic one. So the rule, from
collections-surface R1 (speed): re-measure when the generic lands; keep the module versions only
if the generic one is measurably slower, and remove them otherwise, with no alias. Both forms
pass `add` straight to `fold`, so removal is the expected outcome.

**D3. Semantics.** A left fold, first element to last.
- Empty: `sum` gives zero, `product` gives one. Total; no `Maybe`.
- `Int` traps at the first partial sum or product that overflows (spec §6, §8.1), exactly where
  the hand-written fold traps today.
- `BigInt` `product` panics where `bigint.mul` does: both operands past its 2047-limb ceiling.
- `Double` folds naively, so `sum` is bit-identical to the hand-written folds it replaces;
  migrating a call site changes no result. NaN propagates through `+`. The empty `Double` sum is
  `0.0`, not Rust's `-0.0`.
- Compensated summation (Python 3.12, Julia) changes results and costs per element. If wanted it
  is a separate `stdlib.math.fsum`, not a different `sum`.

**D4. `product_by` ships.** Demand is two sites, but it costs two lines and keeps the
`sum`/`product` and `min_by`/`max_by` pairs complete.

**D5. `vec_sum` / `vec_sum_by` stay until the `fwd` pass
([forwarder-retarget-v0.md](forwarder-retarget-v0.md)) is re-measured against them, or the broader
_Calls to Sprout functions root their operands_ lands.** collections-surface §6 removes
them "after re-measure"; §6 below is that measurement for this row. `imath.sum` matches `vec_sum`
per element but costs 4–8 ns more per call, so removing `vec_sum` now would slow short-vector
callers, against that design's §2. When either entry lands, re-measure and remove both with no
alias, as collections-surface §8 says. numeric-types-v1-draft §6.5's "become aliases" is
superseded by D2.

D5 governs *removing* a concrete name, which would move every caller at once, hot or not.
*Adopting* `sum` at a call site is a per-site choice. The stdlib TUI and width sites switched
because they run once per layout pass or label measure, where ~8 ns per call does not show.
A hot inner loop over short collections keeps the direct fold. `fwd` did not close the gap: at 8
elements `imath.sum` on a `Vec Int` costs 19.5 ns per call against `vec_sum`'s 0.83
([forwarder-retarget-v0.md](forwarder-retarget-v0.md) §6), so `vec_sum` waits on BACKLOG
_Calls to Sprout functions root their operands_.

## 6. Performance

`bench/sum_product/bench.sh 9` on the module form: `just compile-native` (whole-program, `-O2`),
specialisation on (the default), Apple M3 Pro, load average 6–8 (a shared machine, so read the
ratios). Every variant ran 9 times, interleaved; the table gives the median. Each run times its
loop twice, once with the variant stubbed out, and reports the difference. The long shape is a
1M-element structure, 200 passes; the short one is 8 elements, 20M calls. BigInt rows use 10k
elements, 100 passes, and 8 elements, 2M calls.

| Variant | ns per element (long) | ns per call (8 elements) |
|---|---:|---:|
| `Vec Int`: hand `vec_fold` | 1.52 | 15.6 |
| `Vec Int`: `vec_sum` | 1.55 | 15.8 |
| `Vec Int`: `imath.sum` | 1.52 | 21.4 |
| `List Int`: hand `list_fold` | 3.02 | 31.0 |
| `List Int`: `imath.sum` | 2.94 | 38.7 |
| `Vec Int`, `sq` summed: `vec_sum_by` | 3.24 | 51.5 |
| `Vec Int`, `sq` summed: `imath.sum_by` | 3.16 | 55.2 |
| `Vec Double`: hand `vec_fold` | 3.82 | 20.2 |
| `Vec Double`: `math.sum` | 3.73 | 27.9 |
| `List BigInt`: hand `list_fold` with `bigint.add` | 103.2 | 696 |
| `List BigInt`: `bigint.sum` | 102.7 | 708 |
| in a `where Foldable c` fn: `imath.sum` | 1.47 | 21.7 |
| in a `where Foldable c` fn: `fold` with a lambda | 1.52 | 19.6 |

Per element, `sum` costs nothing measurable, on every container and element type: specialisation
copies `fold` per container (`fold$spec_Vec`), and `sum` hands its step straight to it, one
indirect call per element like the hand fold. `sum_by` wraps `f` in one more closure; it measured
equal to `vec_sum_by`, which wraps it the same way. The BigInt rows are dominated by `add`.

Per call, `sum` pays about 4–8 ns more than a direct fold: 5.6 ns on a `Vec Int` (median;
4.4 at the minimum), 7.7 on a `List Int` and on a `Vec Double`. `sum_by` is within the noise of
`vec_sum_by` (spread up to 14%). A plain `fold` with a lambda pays the same. The IR shows why:
`fold$spec_Vec` only forwards to `Foldable_Vec_fold_values`, yet pushes three GC roots around
that call (`xs`, `step`, and `init`, which is rooted because `b` is still a type variable in the
copy). The `Foldable` instance method is a second forwarder, to `vec_fold` / `list_fold`, with
the same three pushes. `vec_sum` calls `vec_fold` directly.

Removing both forwarders recovers the gap. Retargeting `sum$spec_List` / `sum$spec_Vec` by hand
in the emitted IR to call `list_fold` / `vec_fold` directly (clang `-O2` link, 8 elements, 20M
calls, 5 interleaved rounds, medians, no baseline subtracted, so absolute values differ from the
table above):

| ns per call | base | forwarders removed | hand fold |
|---|---:|---:|---:|
| `List Int` | 52.6 | 47.0 | 46.9 |
| `Vec Int` | 40.7 | 34.4 | 33.6 |

What is left, under 1 ns, is `sum`'s own frame. The `fwd` pass does this retargeting
([forwarder-retarget-v0.md](forwarder-retarget-v0.md)).

A call from inside a `where Foldable c` function is not a dictionary call: specialisation copies
the calling function too (`main.generic_imath$spec_Vec`), so those rows match the `Vec Int`
ones. The dictionary path is reached only where the pass declines a key (polymorphic recursion,
[specialisation-v0.md](specialisation-v0.md) §4). It is not benchmarked here.

## 7. Impact

- **Syntax, types, prelude:** none. Twelve module functions.
- **Seed:** none. No `stdlib/compiler/` module imports `stdlib.math*`, so the seed's closure is
  unchanged (math-transcendental §9).
- **Diagnostics:** `imath.sum(["a"])` is a plain type mismatch against `Int`, not a missing
  instance (§9 pins it). A file that imports `sum` from one
  module and calls it at another type gets the D2 shadowing error.
- **Names:** `sum` / `product` / `_by` become exports of three modules. `stdlib.math.bigint`
  binds `sum` and `product` locally (`add_mag_go`'s `let sum`; `mul_small_go`'s `let product`,
  `correct_digit`'s `product` parameter, `divide_loop`'s `(digit, product)` pattern), shadowing
  its own exports inside those bodies only (legal; none of them calls the export). Four test files define their own top-level `sum`;
  none imports these modules' `sum`, so nothing collides.

## 8. Migration

Nothing breaks: every name is new and nothing is in the prelude. No call site has to move.
Replacing a hand-written sum fold is optional; a changed result would be a bug, since D3 keeps
`Double` sums bit-identical.

## 9. Tests

`tests/stdlib/test_math_int.spr`, `test_math_double.spr`, and the `BigInt` test file each gain:
- `sum` / `product` / `_by` on `List` and `Vec`; the empty case (`0`, `1`, `0.0`, `1.0`,
  `from_int(0)`, `from_int(1)`).
- `Double`: bit-equal to a hand fold over values that round differently in another order.
- `BigInt`: a sum and a product past `Int` range.
- `Int`: overflow traps (in the trap-test harness).

A type-error test: `imath.sum` over `List String`.

DoD: `just test`, `just compile-examples-stage1`, and `just ir-golden-diff` — 16 examples and
smoke shapes import `stdlib.math*`.

## 10. Spec and docs

- Spec §8.1 (`stdlib.math.int`, the one normative math module): the four functions and D3's
  `Int` semantics.
- `docs/stdlib-reference.md`, where spec §8 puts the `Double` layer: the `stdlib.math` and
  `stdlib.math.bigint` functions with D3's `Double` and `BigInt` semantics.
- `docs/idiomatic-sprout.md` gains a `sum_by` example.
- numeric-types-v1-draft: §6.5 and §8 note that `sum` / `sum_by` / `product` exist per type, that
  N3 generalises them, and D2's keep-only-if-faster rule replacing "become aliases".
- collections-surface §6: the `sum, sum_by` row points here; the `vec_sum` removal row points at
  D5's P2 entry.
- `docs/leetcode-survey-2026-10-27.md` §2: the `sum`/`product` cell is marked done.
- BACKLOG: **Vector utility combinators** loses `vec_sum_by`.
