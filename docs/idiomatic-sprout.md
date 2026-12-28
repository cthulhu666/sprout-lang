# Idiomatic Sprout

A short guide to the shapes idiomatic Sprout code takes — how to stay flat,
declarative, and free of boilerplate. Companion to
[style-guide-v0.md](./style-guide-v0.md) (how code looks) and
[guidelines.md](./guidelines.md) (design principles).

## Flatten "unwrap-or-default" with `let..else`

Instead of nesting `match` expressions to peel off `Maybe`/`Result` values, use
refutable `let` bindings. Each `<pat> = <e> else <fallback>` short-circuits the
whole block to its `else`; the happy path lands unindented at the bottom.

```sprout
# Nested — the shape to avoid:
fn build(ret_te: Maybe TypeExpr, ret_ty: Type, theta: Dict String Type) -> Dict String Type =
  match ret_te with
  | Nothing -> theta
  | Just te ->
      match match_te(te, ret_ty, theta) with
      | Nothing -> theta
      | Just theta1 -> theta1

# Idiomatic — two guard lines, flat:
fn build(ret_te: Maybe TypeExpr, ret_ty: Type, theta: Dict String Type) -> Dict String Type =
  let Just te = ret_te else theta
      Just theta1 = match_te(te, ret_ty, theta) else theta
  in theta1
```

A refutable pattern *requires* `else`; an irrefutable binding must not have one.
Refutability is judged against the pattern's **type**, not its shape, so a
`wrap` or single-constructor ADT pattern is irrefutable and takes no `else` —
including in a `do` block, where `Cents(c) <- earn()` destructures directly:

```sprout
fn take_home() -> Int !{IO} =
  do
    Cents(c) <- earn()
    c - 50
```

The right-hand sides are pure, and every `else` and the body unify to one result
type.

When the failure case needs the *value* it failed on — the common "format the
error from its payload" shape — write a **binding-else** whose residual pattern
names that value. It replaces the classic rightward staircase where each `Err`
arm re-reads its own payload:

```sprout
# Given:
#   fn require_int(req: Request, key: String) -> Result String Int
#   fn require_str(req: Request, key: String) -> Result String String
#   fn session(id: Int, kind: String) -> Session

# Nested — each level re-matches to reach its own error payload:
fn validate(req: Request) -> Result String Session =
  match require_int(req, "id") with
  | Err msg -> Err(`id: ${msg}`)
  | Ok id ->
      match require_str(req, "kind") with
      | Err msg -> Err(`kind: ${msg}`)
      | Ok kind -> Ok(session(id, kind))

# Idiomatic — the residual pattern binds each payload right at the `else`:
fn validate(req: Request) -> Result String Session =
  let Ok id   = require_int(req, "id")   else Err msg -> Err(`id: ${msg}`)
      Ok kind = require_str(req, "kind") else Err msg -> Err(`kind: ${msg}`)
  in Ok(session(id, kind))

# When each failure passes on unchanged, `try` says it shorter:
fn validate(req: Request) -> Result String Session =
  let id = try require_int(req, "id")
      kind = try require_str(req, "kind")
  in Ok(session(id, kind))
```

Pick by what happens to the failure: changed, a binding-`else`; passed on as it
is, `try` (see "Pass a failure on with `try`" below). One group may mix the two.

The residual (`Err msg`) is a *full* pattern spliced into the fallback arm: it
binds `msg` for the handler, and a bare variable (`else other -> …`) would bind
the whole failing value instead. A constant `else` and a binding-`else` are told
apart by the `->`.

The same bindings work as `do` statements, `else` included, so a validation gate
sits in line with the effects it guards — no outer `let … in` needed (spec
§5.2.1a, §5.2.2). An effectful step takes an `else` too:

```sprout
fn serve(req: Request) -> Unit !{IO} =
  do
    let Ok id = require_int(req, "id") else Err msg -> print(msg)
    Found row <- load(id) else print("no such row")
    print(render(row))
```

**One trap.** When the effectful step returns a `Maybe`/`Result`, `<-` unwraps it
first (spec §5.9), so `Just row <- find(id) else …` is a type error: the pattern
meets the success value, not the `Maybe`. Match on the call itself —
`match find(id) with` — not on a name bound by `<-`, which is already unwrapped. Or,
when the block itself returns that `Maybe`/`Result`, pass the failure on with `try`.

## Pass a failure on with `try`

When a failure should end the block unchanged, write `try` in front of the call.
`let x = try e` binds the success; on failure the enclosing `let … in` or `do` block
— the function, when that block is its body — returns the failure as it is (spec
§5.9.1). It needs no `do`:

```sprout
fn sum_pos(a: Int, b: Int) -> Result String Int =
  let x = try check_pos(a)
      y = try check_pos(b)
  in Ok(x + y)
```

`try` marks each line that can end the block, so a reader sees the exits without
knowing which calls return a `Maybe`/`Result`. It is legal only where the block
returns the same shape: a `Maybe` failure in a `Result` block, or `Result String _`
in a `Result Int _` block, is an error at the `try`. Change the error type first
with `result_map_error`, or handle the failure in place with `let..else`.

In a `do` block, `x <- try e` runs the step's effect and binds the success, and a
bare `try e` statement passes a failure on and drops the success. A plain `x <- e`
on a `Maybe`/`Result` still propagates without `try` (spec §5.9) until the
migration in `docs/try-propagate-v0.md` §8 completes; write `try` in new code.

`try` is not limited to `Maybe` and `Result`: a type with an instance of the
prelude's `Propagate` class — one method, `branch`, splitting a value into
`Continue(value)` or `Break(failure)` — works with it too.

## Reach for a combinator on a single `Maybe`/`Result`

`let..else` (above) shines for a *chain* of binds. For a *single* value, the
prelude combinators are shorter than a two-arm `match`:

```sprout
# unwrap-or-default:
maybe_with_default(dflt, dict_get(key, d))  # vs. match … | Just v -> v | Nothing -> dflt

# transform the payload (Functor `map`; `import stdlib.string as string`):
map(string.trim, dict_get(key, d))  # Maybe String -> Maybe String

# chain another fallible step (Monad `and_then`):
and_then(parse_int, dict_get("port", d))  # Maybe String -> Maybe Int

# cross from Maybe into Result by naming the error:
result_from_maybe(NoPort, dict_get("port", d))  # -> Result ConfigError String

# state a precondition as a Result, so a `do` block can bind it:
guard(port > 0, BadPort)  # Bool -> Result ConfigError Unit

# ask only which constructor it is — the payload is not needed:
count(is_err, results)  # vs. a match whose arms are true/false
```

`is_just`/`is_nothing`/`is_ok`/`is_err` answer yes/no and nothing more. Testing
`is_just(m)` and then unwrapping `m` asks twice; `match` once. A key's presence
in a `Dict` is `dict_member`, which says what you mean.

A `Dict k v` and a `Set a` take any key with an `Ord` instance: `String`, `Int`, a tuple, a
`deriving (Ord)` type. Key an `Int` map by the `Int` (`dict_set(10, v, d)`), not by `int_to_string`;
`dict_keys` and `dict_entries` come out in key order, `9` before `10`. A dict literal
`{foo: 1}` has `String` keys.

Say what the lookup means. A value or a default is `dict_get_or(key, 0, d)`, not a `match` on
`dict_get`. Change a value in place of reading and setting it: `dict_update(key, bump, d)` with
`bump: Maybe Int -> Maybe Int` is one walk, and `list.frequencies(xs)` counts a list that way. The
size of a collection is `dict_size(d)` and `set_size(s)`, O(1), not `vec_length(dict_keys(d))`.
Ordered queries have their own names, so do not scan `dict_entries` for them: `dict_range(lo, hi,
d)`, `dict_lookup_ge(key, d)`, `dict_lookup_le(key, d)`, `dict_min_entry(d)`, `set_min(s)`.

`map` works over any `Functor` (`Maybe`, `Result`, `List`, `Vec`, `Dict k`) and `and_then`
over any `Monad` (`Maybe`, `Result`, `List`), so one name covers each; `Result` adds
`result_map_error`/`result_with_default`. Still `match` directly when you branch
on the shape instead of threading the payload onward.

**Cost.** `maybe_with_default`, `result_with_default`, `is_just` and
`result_from_maybe` only match their argument, so a call passed straight to one
builds no wrapper ([arg-cpr-v0.md](arg-cpr-v0.md)). `map` and `and_then` are
class methods: a call passed to one is boxed. So is a `Maybe` returned by a
lambda. In a hot loop over those, match the producing call (below).

`result_from_maybe` and `guard` are what let a whole parse be one `do` block:
every step answers `Result`, so the binds thread and the first failure names
itself, instead of a `match` per field whose only content is which error to give.

`guard` is for a predicate no type can carry — a range, an ordering between two
fields. It is not the easy way out of "parse, don't validate"
([guidelines.md](./guidelines.md) #4): when the check is "this is a valid X",
return an `X` that cannot exist otherwise and let its absence be the error.

Over a whole collection, all or nothing, use `traverse`: it runs a fallible step
on each element and gives back every success, or the first failure. `sequence` is
the same for a collection that already holds the wrappers. Both work on `List`,
`Vec` and `Maybe`, and replace a fold that threads a `Maybe`/`Result` by hand:

```sprout
traverse(parse_int, ["1", "2"])  # Just([1, 2])
traverse(parse_int, ["1", "x"])  # Nothing
sequence([Ok(1), Err("e"), Err("f")])  # Err("e") — the first failure
```

**Where the wrapper is still built.** A `match` on a call *in place* takes the
callee's unboxed `{ tag, field }` worker and allocates nothing. So does passing
the call straight to a top-level function whose body only matches that
parameter — the eliminators above, or your own: the callee gets an argument
worker ([arg-cpr-v0.md](arg-cpr-v0.md)). The wrapper is built when the
`Maybe` goes to `map` or `and_then` (class methods), to a closure or a
parameter, into a variable first, or to a recursive function from inside its
own loop. One `Just` costs **+17.5 ns/read, rising to 110–135 ns with 100k
live — 70–90x** — because per-read allocation is flat but collection cost
scales with the live set (`bench/results-2026-09-28-vec-box-tax.md`). It is why
`mutvec_at` exists beside `mutvec_get`.

A literal under `Just` keeps a builtin read unboxed when the payload is a scalar: `| Just 45 -> …`
allocates nothing, also in a tuple column. That holds over the extern itself: `bytes_get`,
`str_byte_at` and `str_char_at`. All three are private (to `stdlib.bytes` and the prelude), so
only the standard library, or a file that declares the extern with its signature, writes it.
An application calls `bytes.get` or `string.char_at`, functions: a function worker or argument
worker takes only a variable or `_` under `Just`, so a literal over them builds the wrapper, and
`| Just b -> …` is the allocation-free form ([why](inline-byte-reads-v0.md#43-the-payload-kind)).

Returning a wrapper keeps it unboxed through a layer that ends in a constructor,
an `if`, or a tail call to any top-level function with a known result (it
gets a worker even if no caller matches on it), unless that function is in the
caller's own recursive group. Nor is this
builtins-only: the worker exists for **any top-level function** whose result is
an ADT with at most one field per constructor, user-defined ones and `Maybe a`
included (`ast_to_ir.cpr_result_known`). A result that is a bare type variable
has none, and a call through a closure or a parameter has no worker to take. A
worker whose body ends in a multi-arm `match` still boxes each arm, then unpacks
it.

## Transform collections with combinators, not index loops

Work on elements directly with the prelude's combinators. They pass you the
element, so there is no index arithmetic and no per-element unwrapping. Multi-
argument steps are written `\ (a, b) -> …`.

```sprout
# Pure transforms:
let louder = vec_map(\n -> n + 1, nums)
let big = vec_filter(\n -> n > 2, nums)
let total = vec_fold(\ (acc, n) -> acc + n, 0, nums)

# Effectful traversal (bridge a Vec through vec_to_list):
list_each(print, names)
list_each(print, vec_to_list(items))
```

Write a lambda when the step *does* something to the element. When it only hands
the element straight to one function, pass that function's name — `\name ->
print(name)` and `print` are the same function, and the shorter one has nothing
to misread.

When the per-element action needs more than one expression, name a helper and pass
it the same way — see [Name the lambda that doesn't fit its
line](#name-the-lambda-that-doesnt-fit-its-line) below:

```sprout
fn greet(name: String) -> Unit !{IO} = do
  print("welcome,")
  print(name)

list_each(greet, names)
```

Two collections walked in step are `zip_with`, not a shared index; each element
and its successor are `list.map_adjacent`:

```sprout
import stdlib.list as list
...
let diffs = zip_with(\ (a, b) -> b - a, before, after)  # as long as the shorter
let changes = list.map_adjacent(\ (a, b) -> b - a, readings)
```

Reach for `range_each` only when you genuinely need the index — a numeric loop, or
writing into a `MutVec` by position:

```sprout
range_each(\i -> print(i * i), 1..n)
```

Indexed writes are for when you know the size. When you *don't* — the count is
discovered as you go — start empty and push, rather than guessing a capacity and
inventing an overflow policy at the call site:

```sprout
import stdlib.mutable as mut
...
do
  log <- mut.mutvec_empty()
  list_each(\body -> mut.mutvec_push(log, body), bodies)  # grows as needed
```

## Loop for effect with list_each and range_each

Use the prelude's iteration combinators instead of hand-rolling counter recursion. Each
takes an effect-polymorphic step (`!{e}`), so the same function serves pure and `!{IO}`
code. All follow the data-last convention: the collection is the final argument.

```sprout
range_each(f: local Int -> Unit !{e}, r: IntRange) -> Unit !{e}  # imperative loop
range_fold(step: local b -> Int -> b !{e}, init: b, r: IntRange) -> b !{e}
list_each(f: local a -> Unit !{e}, xs: List a) -> Unit !{e}  # traverse for effect
list_fold(step: local b -> a -> b !{e}, init: b, xs: List a) -> b !{e}
```

`local` promises the combinator does not keep the function past the call, so a lambda
passed to it (or to `fold`, `any`, `find` and the other `Foldable` functions) may read a
borrowed linear value. `map`, `filter` and `and_then` do not make that promise.

A multi-statement `do`-lambda parses, but `just lint` rejects it as `multi-line-lambda-arg`.
Lift a multi-line step body into a named helper and pass its name:

```sprout
fn greet(name: String) -> Unit !{IO} = do
  print("welcome,")
  print(name)

list_each(greet, names)
```

## Count with a range

`IntRange` is inclusive of both ends, so a half-open `[0, n)` loop is
`range_up(0, n - 1)` — including at `n == 0`, which needs **no guard**.

Ranges are built by one of two peer constructors, and neither is the default spelling:

```sprout
range_up(1, 5)  # 1 2 3 4 5      1..5 is the same thing
range_down(5, 1)  # 5 4 3 2 1
```

Emptiness is direction-relative: a range is empty when its end lies past its start
*in the direction of travel*, so `range_up(hi, lo)` with `hi > lo` yields nothing, and
so does `range_down(lo, hi)` with `lo < hi`. Both are spelled with **computed** bounds
above on purpose — written with constant ones they are rejected at compile time:

```
ERROR: check: range `range_up(5, 1)` is empty, so it yields no values: the start
bound 5 is above the end bound 1, and it counts upward only. To count downward
write `range_down(5, 1)`
```

An empty range is what you want from `range_up(0, n - 1)` at `n == 0`; an empty range
you *wrote out in full* is a typo, and the two are distinguishable because only the
second has literal bounds.

Direction lives in the range itself (`range_step` reports `+1` or `-1`), so every
combinator takes either one unchanged. The `a..b` literal is **ascending only** —
there is no descending literal, so a reversed one is an *empty ascending* range rather
than a descending one, and the same literal-bounds rule rejects it. See
[ranges-v0.md](./ranges-v0.md).

## Writing at an index

`vec_set` copies the whole vector, so a fold of `vec_set` over n elements costs O(n) per write.
Pick by what the loop does:

- **Each new value depends on earlier ones** (a DP table): build it, no write at all. Build each
  row from the one before:

```sprout
fn next_row(row: Vec Int) -> Vec Int =
  vec_from_list([vec_get_or(j - 1, 0, row) + vec_get_or(j, 0, row) for j in 0..vec_length(row)])

fn pascal(n: Int) -> Vec Int =
  range_fold(\ (row, _) -> next_row(row), vec_from_list([1]), 1..n)
```

- **Writes land where the data says** (a sieve, a histogram, a search), and the function is
  pure: `LinVec` (`stdlib.linvec`). A set consumes the vector and returns it, so
  thread it through explicit recursion; a set inside a lambda is rejected. The bulk operations
  take one call per batch, and each path returns the vector or ends it with `linvec.freeze` or
  `linvec.drop`:

```sprout
import stdlib.linvec as linvec

fn histogram(buckets: Int, xs: List Int) -> Vec Int =
  linvec.new(buckets, 0)
  |> linvec.accum(\ (n, k) -> n + k, list_map(\x -> (x, 1), xs))
  |> linvec.freeze
```

- **`IO` is fine, or the writes sit in a lambda**: `MutVec`.
- **Old versions must stay readable**: `vec_set`, and keep the vector small.

## Name the lambda that doesn't fit its line

A lambda passed as a call argument whose body is a `match`, `if`, `do` or `let .. in`
stays on **one line**. When that body runs past the line the lambda opens on, lift it into a
named function and pass the name. `just lint` enforces this as `multi-line-lambda-arg`.
A short one-line `let` or `if` lambda is fine.

The reason is not width. A lambda's parameter types come from the slot it is
passed into, so they are never written at the call site — a block body is the one
place in the language where several lines of logic carry no signature at all, and
reading it means recovering the types from the callee first. Naming the function
puts the signature back:

```sprout
# Avoid — the reader meets `o` with no idea what it is:
fn front_gap(b: Battle, c: Combatant) -> Maybe Double =
  minimum(filter_map(\o -> let d = space.along(c.pos, o.pos, marching(c))
                           in if d > 0.0 then Just(d) else Nothing,
                     opposing(b, c)))

# Idiomatic — the step is a function with a type, and the two jobs separate:
fn gap_to(c: Combatant, o: Combatant) -> Double =
  space.along(c.pos, o.pos, marching(c))

fn front_gap(b: Battle, c: Combatant) -> Maybe Double =
  minimum(filter(\d -> d > 0.0, list_map(gap_to(c, _), opposing(b, c))))
```

The lifted function usually needs the locals the lambda closed over. Take them as
leading parameters and fill them at the call site with a `_` placeholder (spec
§5.3) — `gap_to(c, _)` is `\o -> gap_to(c, o)`. Two holes give a two-parameter
step, which is the shape a fold wants:

```sprout
list_fold(merge_into(sep, _, _), Nil, rows)  # ≡ \ (acc, r) -> merge_into(sep, acc, r)
```

A hole works in **any** position, not just the last: `add(10, _)` is `\x -> add(10, x)`.
Several holes give a multi-argument function, filled left to right: `add3(_, _, 3)` is
`\ (a, b) -> add3(a, b, 3)`.

A `_` binds to the innermost enclosing call, so in `f(g(_), 3)` the hole belongs to `g`.
Operator sections (`_ * 2`) are not supported — write `\x -> x * 2`.

**One trap.** Non-hole arguments in a placeholder are captured *by expression* and
re-evaluated on every call, so a computed value belongs in a `where` binding, not
inline:

```sprout
# `girth_of(c)` is re-run for every element:
fn settle(all: List Body, c: Body) -> Point =
  list_fold(shoved_from(c, girth_of(c), _, _), c.pos, all)

# Once, before the fold starts:
fn settle(all: List Body, c: Body) -> Point =
  list_fold(shoved_from(c, r, _, _), c.pos, all)
where
  r = girth_of(c)
```

The lift does not have to go all the way to the top level. A `where` binding takes
a lambda too, and an annotated parameter now carries a *checked* signature — write
one and a wrong type is a compile error, not decoration:

```sprout
fn front_gap(b: Battle, c: Combatant) -> Maybe Double =
  minimum(filter(\d -> d > 0.0, list_map(gap_to, opposing(b, c))))
where
  gap_to = \ (o: Combatant) -> space.along(c.pos, o.pos, marching(c))
```

That reads best when the helper is used once and belongs to this function. Prefer a
top-level `fn` when it is reused, when the enclosing function is already long, or
when it needs to recurse — `where` bindings cannot self-reference (spec §5.1).

Lifting is not always the answer — often the multi-line body is a `map` and a
`filter` fused by hand, as `front_gap` was above, and splitting them is both
shorter and the better fix. Look for that first.

## Build a list with a comprehension

A comprehension is for *building a list*. It reads in the order the data flows —
source, filter, shape — and it elaborates to the same fold you would have written
by hand, so there is nothing to trade off on speed or stack depth.

With one source and one transform, either form is fine; pick whichever the
surrounding code already reads like. The comprehension pulls ahead as soon as
there is more than one thing going on:

```sprout
# Filter and transform: said once, in one place.
[n * 2 for n in ns if n > 0]
list_map(\n -> n * 2, list_filter(\n -> n > 0, ns))  # same thing, read inside-out

# Destructuring: the binder names the parts, so the body has no accessors.
[name for (name, age) in people if age > 18]

# Two sources: the clear win — no nested map, no concat.
[(x, y) for x in xs, y in ys]

# A range, a Vec or a String source needs no conversion.
[i * i for i in 1..n]
[x * x for x in v]  # v : Vec Int, in index order
[c for c in text if c != ' ']  # text : String; one Char per Unicode scalar value

# Nor does a Vec result — the comprehension is wrapped for you.
fn squares(n: Int) -> Vec Int = [i * i for i in 1..n]
```

Generators are comma-separated, and the leftmost is the outermost loop. A guard attaches
to the generator on its left with no comma, and there may be several.

It runs in constant stack space: it elaborates to the `list_fold`/`range_fold`/`vec_fold`/`string_fold` you would
have written, accumulating in reverse and reversing once at the end. In a `Vec`-expected
position it lowers to `vec_from_list(…)`, the same rule a list literal gets
([spec-v0.md §5.5.1](./spec-v0.md)). See also [spec-v0.md §5.10](./spec-v0.md),
[list-comprehensions-v0.md](./list-comprehensions-v0.md) and the runnable tour
[comprehension_demo.sprout](../examples/comprehension_demo.sprout).

Three places to *not* reach for one:

- **You are chaining.** A comprehension is not a pipe stage, so it breaks a `|>`
  chain in half. If the value is already flowing through `|>`, keep using
  combinators.
- **You want effects, not a list.** A comprehension builds a value; running an
  action per element is `list_each`. Building a list you then throw away is the
  tell.
- **The pattern can fail.** A generator pattern must be irrefutable, and this is
  deliberate: skipping non-matching elements is a *decision*, so Sprout makes you
  write it. Use `list_filter_map` and say which elements survive.

```sprout
[x for Just x in maybes]  # rejected: `Just x` can fail
list_filter_map(identity, maybes)  # the idiom — drops Nothing
```

## Accumulate with `ListBuilder` only when a fold cannot say it

A fold or a comprehension is the default for building a list, and neither needs a
builder. Reach for `ListBuilder` in the one shape they cannot express: a list added
to from several places in the code, where there is no single traversal to fold over.

The reason is cost, not taste. `list_append(acc, [x])` in a loop copies `acc` every
time — O(n) per step, quadratic overall — while `list_builder_add` is O(1) and
`list_builder_build` pays one reversing pass at the end:

```sprout
# Avoid — quadratic, and the shape is easy to reach for without noticing:
fn collect(xs: List Int, acc: List Int) -> List Int =
  match xs with
  | Nil -> acc
  | Cons x rest -> collect(rest, list_append(acc, [x]))

# A fold already says this, so prefer it when there IS one traversal:
list_fold(\ (acc, x) -> Cons(x, acc), Nil, xs) |> list_reverse

# The builder is for when there is not — emitting from several branches, threading
# one builder through all of them. Builder last, as `list_builder_add` takes it:
fn emit(node: Node, b: ListBuilder Op) -> ListBuilder Op =
  match node with
  | Leaf v -> list_builder_add(Push(v), b)
  | Pair l r -> list_builder_add(Join, emit(r, emit(l, b)))

let ops = list_builder_build(emit(tree, list_builder_empty))
```

`list_builder_empty` takes **no parentheses** — it is a top-level `let`, evaluated once
for the process. It is polymorphic because its initializer is a *syntactic value*,
which exempts it from the value restriction (spec §5.2); the annotation pins the type,
it does not generalise (see "Bind a constant with a top-level `let`" below). `vec_empty()`
keeps its parentheses because its body is a call rather than a value, so a `let` there could
not be generalised.

`list_builder_build` gives the elements back in the order they were added. The type
holds them reversed, so build it with these functions: the bare `ListBuilder(…)`
constructor is private to the prelude (spec §3.1) and is refused elsewhere.

`bytes.builder_*` is the same pattern for `Bytes`, and `string.join` / `mconcat` are what
to use for strings — see "Build strings with `++` and
backtick templates" below, where accumulating in a loop is quadratic for the same
reason.

## Chain transforms with `|>`

The prelude is data-last — the collection is always the final argument — so a
linear sequence of transforms reads top-to-bottom with `|>`. `x |> f` is `f(x)`,
and a partially-applied data-last function threads the value into its last slot:

```sprout
let total =
  nums
  |> vec_filter(\n -> n > 1)
  |> vec_sum

let clean = raw |> vec_reverse |> vec_to_list
```

Use `|>` for linear chains of pure transforms; a plain call reads better for a
single step, and a `let` reads better when an intermediate name aids understanding.

Do not hand-write a sum or product fold. `stdlib.math.int`, `stdlib.math` (`Double`) and
`stdlib.math.bigint` each export `sum`, `sum_by`, `product` and `product_by` over any
`Foldable`, `List` or `Vec`:

```sprout
import stdlib.math.int (sum_by)

let total_hp = sum_by(\u -> u.hp, units)
```

## Match the producing call directly

To handle every case of a `Maybe`/`Result`, match the call in place — no
intermediate binding:

```sprout
match find(key) with
| Just v -> use(v)
| Nothing -> fallback()
```

Matching the call in place takes its unboxed worker and builds no wrapper. So
does passing it to `maybe_with_default` and the other combinators that only
match; passing it to `map` or `and_then` does not. See "Reach for a combinator
on a single `Maybe`/`Result`".

## Pick the accessor that matches what you know

`try` passes a failure out of the block, so it only works where the block returns
the same shape (see "Pass a failure on with `try`"). In a function that returns a
plain value, say what you actually mean:

```sprout
# You know the index is in range (fixed layout, freshly sized buffer, loop bound).
x <- mutvec_at(v, i)  # no Maybe box; fails loudly if you were wrong

# You have a sensible fallback.
let x = vec_get_or(i, 0.0, v)
let c = mutmatrix_at_or(m, r, col, 0.0)

# You want to handle both cases here.
match mutvec_get(v, i) with
| Just x -> use(x)
| Nothing -> recover()

# You want the failure to propagate — only in a Maybe-returning block.
x <- try mutvec_get(v, i)
```

Binding `mutvec_get` with `<-` in a `-> Double` kernel is a compile error — the
block cannot carry the `Nothing` — so pick one of the four above. `mutvec_at` is
also faster: it allocates no `Maybe` per read, which dominates in a hot loop.

To run a fallible call for its effect and **continue** regardless, use it as a bare
statement; `try e` and `_ <- e` do *not* mean that, they pass the failure on. A planned
`ignore(e)` will spell the discard out ([try-propagate-v0.md](try-propagate-v0.md) §8):

```sprout
import stdlib.fs as fs
...
do
  fs.write_text(path, contents)  # run it, discard the Result, continue
  try fs.write_text(path, more)  # passes Err on — needs a Result-returning block
  Ok(())  # the last step is the block's value: an expression
```

## Match lists by shape with `[…]` patterns

`List` is an ordinary ADT (`Nil` / `Cons head tail`), but match it with list
literals rather than raw constructors — the literal shows the length at a glance.
The parser desugars `[…]` to the same `Cons`/`Nil` chains, so the sugar is pure
readability.

```sprout
match xs with
| [] -> 0  # empty
| [x] -> x  # exactly one element
| [a, b] -> a * 10 + b  # exactly two
| [a, b | _] -> a + b  # two or more; a tail after `|` matches the rest
```

The `|` separates fixed leading positions from the rest: everything to its left
matches elements by position, and a *name* to its right binds the remainder of
the list (which may be `Nil`). So `[a, b | rest]` matches any list of length ≥ 2,
with `rest` bound to what follows the first two, and `[x | rest]` is the plain
head-and-tail split — length ≥ 1, `rest` bound to everything after the first
element. Without `|`, the pattern is exact-length: `[a, b]` matches two-element
lists only.

## Collapse a trivial `do` block

A `do` block earns its keep only when it *sequences* — two or more effectful steps,
or a bind whose value feeds a later expression. When the whole block is a single
bind that is immediately returned, the block *is* the call:

```sprout
import stdlib.chan as chan
...
# Ceremony:
fn next(ch: chan.Chan Int) -> chan.Recv Int !{IO} =
  do
    r <- chan.chan_recv(ch)
    r

# Idiomatic — the function is the call:
fn next(ch: chan.Chan Int) -> chan.Recv Int !{IO} = chan.chan_recv(ch)
```

The `!{IO}` is an *effect*, not a value wrapper to peel off, so binding the result
and returning it unchanged adds nothing. This holds for any result type except
`Maybe`/`Result`, where `<-` unwraps (spec §5.9) and the two are not the same.

## Bind a constant with a top-level `let`, not a nullary `fn`

A top-level `let` is evaluated **once** for the process; a nullary `fn` re-runs its
body at every call. LLVM folds a literal body either way, so `fn limb_bits() -> Int = 26`
costs nothing — but a body it cannot fold is paid for per reference:

```sprout
# Re-parses 64 hex digits on every reference — 52 µs each:
fn field_prime() -> bigint.BigInt = constant("0xffffffff000000010000...")

# Evaluated once — 0.03 µs each:
let field_prime = constant("0xffffffff000000010000...")
```

Top-level initializers must be pure, and may be `export`ed. Measured in
`docs/bigint-v0.md` §9 Stage 4, where the function spelling was re-parsing the P-256
group order twice on every signature verification.

A `let` may be written anywhere in its module, and runs after every `let` it reaches,
through functions and instance methods. One that reaches itself through its
initializer, as `let l = f(1)` does when `f` reads `l`, is a compile error: pass the value
to `f` as a parameter. Writing `l` as a `fn` helps only when `f` does not read `l` while
`l` is computed; otherwise the two call each other forever.

`lint/nullary-const-fn` reports this shape, but only on a **pure**, non-linear `fn`
other than `main` whose body is a syntactic value: a top-level `let` initializer must
be pure (spec §5.2), and outside that set a `let` is monomorphic.
So it does **not** flag the costly case above — a body that is a call. Spot that one
yourself. It also skips a record literal and a field read, though the checker
generalizes both; that is a gap in the rule, not a ruling that they must stay functions.

**Carry the return type across** — `fn lengths() -> Vec Int = [1, 2, 3]` is a `Vec`
*because* the return type says so (§5.5.1), and a bare `let lengths = [1, 2, 3]` is a
`List`. Write `let lengths: Vec Int = [1, 2, 3]`.

Two shapes stay functions, and the rule leaves them alone:

- a `where` **constraint** — a `fn` receives its dictionary per call, a binding gets
  one choice, and an open one is rejected (`ambiguous typeclass binding`);
- a body that is a **bare name or a lambda** — those take their type from the
  declared return type, so dropping it can un-determine them.

**Migration — 27 exported names dropped their parentheses** when the rule landed, so
`mod.name()` at a call site becomes `mod.name`:

| module | names |
| --- | --- |
| `stdlib.tui.event` | `mods_none`, `mods_ctrl`, `mods_alt`, `mods_shift` |
| `stdlib.tui.style` | `style_default` |
| `stdlib.json` | `null` |
| `stdlib.version` | `origin` |
| `stdlib.scram` | `no_channel_binding` |
| `stdlib.unicode.lookup` | `entry_width`, `entries_per_chunk`, `b62_alphabet` |
| `stdlib.unicode.tables` | `{zerow,wide,gcb,extpict,incb}_{count,chunks}` |
| `stdlib.compiler.types` | `effect_pure`, `effect_io` |
| `stdlib.compiler.source` | `canonical_marker` |
| `stdlib.compiler.compiler` | `source_entry_path` |
| `stdlib.compiler.opt_config` | `all_passes` |
| `ide.saving` | `tick_ms` |

The compiler reports each stale call site, so the migration is mechanical: the old
spelling is a type error, never a silent change of meaning.

## Build strings with `++` and backtick templates

Append with `++`; interpolate with backtick templates, which evaluate real
expressions inside `${…}`. (Double-quoted strings are plain text.)

```sprout
let greeting = "hello, " ++ name ++ "!"
let msg = `processed ${done} of ${total}`
```

**Both are idiomatic — choose on readability.** Embedding a value is not on its
own a reason to prefer `${…}`: `"total: " ++ int_to_string(total)` is good style,
not a form awaiting modernisation.

A template is **not** an allocation win — it costs three more allocations than an
equivalent `++` chain, at every size, because it builds a `List String` of the
parts first. What it buys back is copying, which only pays off once the result is
large:

- **result under ~1 KB** (diagnostics, labels, keys) — `++` is faster, up to 2×
- **result over ~3 KB** — the template is faster, 1.4× rising to ~9× at 13 KB
- **accumulating in a loop** — use neither; both copy the whole result each
  iteration, O(n²) in total.
  Collect into a `List String` and call `string.join` / `mconcat` once.

Numbers, method, and the reasoning: **[string-building-v0.md](./string-building-v0.md)**
(re-runnable via `just bench-string-concat`).

Backtick templates may span multiple physical lines — the newlines are literal
content. This is the idiomatic way to embed a multi-line block (a shader, a
query, an HTML fragment) instead of a `"…\n" ++ "…\n"` chain:

```sprout
let vertex_shader =
  `#version 330
in vec3 pos;
void main() { gl_Position = vec4(pos, 1.0); }
`
```

## Make illegal states unrepresentable

Encode invariants in types rather than runtime checks or boolean flags, and return
`Maybe`/`Result` for an expected failure instead of panicking.

```sprout
type Visibility = Public | Private  # not is_public: Bool
fn vec_get(index: Int, vec: Vec a) -> Maybe a  # not "trust me it's in range"
```

Two panics are by design and worth knowing. `mutvec_at` and `mutmatrix_at` are the
sanctioned exception to totality: calling one asserts the index is in range, and a
wrong index fails loudly. And `Int` arithmetic traps rather than wrap to a wrong
answer: `+`, `-`, `*` and negation on overflow, `/` on a zero divisor or
`INT_MIN / -1` (spec §8.1).
When a value has no fixed bound — a factorial, a cryptographic field element — use
`BigInt` from `stdlib.math.bigint`. Its arithmetic is named functions, not operators:

```sprout
import stdlib.math.bigint as bigint
...
let big = bigint.mul(bigint.from_int(9223372036854775807), bigint.from_int(2))
```

## Distinguish same-typed values with `wrap`

When two values share a representation (`String`, `Int`, …) but mean different
things, `wrap` each so the type checker keeps them apart. It is zero-cost.

```sprout
wrap FilePath = String
wrap StdlibRoot = String
fn compile(path: FilePath, root: StdlibRoot) -> ...  # the arguments can't be swapped
```

Exported, the type and its constructor share one name, so `(..)` says which of
the two callers get. `export wrap Foo (..) = T` gives them both — the usual case,
and what every wrap above wants. Leave it off and the constructor stays private,
which makes an exported function the only way in and so lets the type mean
*validated* rather than *labelled*. This holds in a module and in the prelude alike: a prelude
type declared without `(..)` keeps its constructor private to the prelude (spec §3.1):

```sprout
export wrap Port = Int  # no (..): callers cannot write Port(-1)

export fn port(n: Int) -> Maybe Port =
  if n < 1 || n > 65535 then Nothing else Just(Port(n))

export fn port_number(p: Port) -> Int =  # the pattern is private too,
  match p with | Port n -> n  # so export an accessor
```

A wrap may derive `Eq`, `Ord` and `ToString` (spec §8.6), so a key or an id needs
no hand-written instance. `Eq` and `Ord` compare the inner value; `ToString` is
structural, so `to_string(Uuid("a"))` shows the constructor, not just `a`. The
clause goes **after** the right-hand side, as on a record; on a sum `type` it goes
before the `=`:

```sprout
export wrap Uuid = String deriving (Eq, Ord)  # stdlib.uuid
```

A wrap may take type parameters. One the right-hand side never mentions is
*phantom* — it exists only in the type, so it separates values that share a
representation and costs nothing at runtime:

```sprout
wrap Tagged u = Int  # both are an Int underneath
type Metres = | Metres
type Feet = | Feet

fn metres(n: Int) -> Tagged Metres = Tagged(n)  # lowers to `ret i64`
fn feet(n: Int) -> Tagged Feet = Tagged(n)  # passing one for the other is a type error
```

Reach for this when the distinction is an *index* — units, which resource a
handle names, which state a protocol is in — rather than a payload. Reach for it
early: an index costs nothing at runtime, and retrofitting one onto code that has
been passing bare `Double`s around means visiting every call site.

The rule that makes it work: `Tagged` is `forall u. Int -> Tagged u`, so the bare
constructor fits *any* index and `Tagged(5)` proves nothing. Smart constructors
being the only way in is the guarantee — which means leaving `(..)` off the export,
as with `Port` above. With `(..)`, the index is a label again.

A parameter the right-hand side *does* mention is stored, and makes the wrap
generic: `wrap Sorted a = Vec a`, built only by a sorting function, is how "this
vector is ascending" stops being a comment. Four worked patterns — invariants,
units, typed handles, protocol state — are in `examples/wrap_*.sprout`, and
`docs/wrap-type-params-v0.md` covers when a parameterized wrap is the wrong choice
(a closed set of kinds is better served by separate wraps) and the limits. `deriving`
constrains only the parameters the right-hand side stores, so a tag needs no instances
of its own — on that declaration; an index threaded through another indexed type is
still constrained.

## Hide a type behind an interface with existentials

When a collection must hold values of *different* types touched only through a
shared interface — a heterogeneous "render these" list, a registry of handlers, an
interface value that closes over private state — box them with an existential.
`(any C)` hides one value that has a `C` instance; the explicit `exists … where`
prefix generalizes it to a hidden type that spans several fields or carries several
constraints. Unpacking dispatches through the witness packed at construction, so
each element behaves as its own concrete type would.

```sprout
type Cell = | Cell (any ToString)  # ≡ | exists a. Cell a where ToString a
let row = [Cell(42), Cell("hi"), Cell(true)]  # one flat list, mixed element types
type View s = (state: s, step: s -> s, render: s -> String)  # a parametric record names the parts
type Widget = | exists s. Widget (View s)  # `exists s` hides the state type
```

Reach for this only when the types genuinely differ, cannot be restructured into
per-type columns (struct-of-arrays), and the set is open to new instances. See
`examples/existential_render.sprout` and `examples/existential_widget.sprout`.
(Spec §5.6, design in `docs/gadts-v0.md`.)

## Keep effects at the edges

Leave the functional core pure; carry `!{IO}` only where a function actually does
IO, and push that to the drivers at the edge of the call graph. A pure transform
returns a value; its already-in-IO caller does the printing.

## Keep per-call-tree state in an effect

When many functions down a call tree need one capability — logging, a test recorder, a
drawing layer — declare an `effect` rather than thread an argument through every
signature. The label in a row marks the functions that use it; call sites do not change.

```sprout
effect Log
  fn log(msg: String) -> Unit

# Avoid — a logger argument in every signature on the path:
fn load_one(logger: String -> Unit !{IO}, id: Int) -> Unit !{IO} =
  logger(`loading ${id}`)

fn load(logger: String -> Unit !{IO}, ids: List Int) -> Unit !{IO} =
  list_each(\id -> load_one(logger, id), ids)

# Idiomatic — the row says the same, and nothing is passed down:
fn load_one(id: Int) -> Unit !{Log} =
  log(`loading ${id}`)

fn load(ids: List Int) -> Unit !{Log} =
  list_each(load_one, ids)
```

The handler decides what `log` does. A branch returns the operation's value, and each
operation has one branch. One handler prints; another records into a `Ref`:

```sprout
fn run_printing(ids: List Int) -> Unit !{IO} =
  handle load(ids) with Log
  | log(msg) -> print(msg)

fn run_recording(ids: List Int, seen: Ref (List String)) -> Unit !{IO} =
  handle load(ids) with Log
  | log(msg) ->
      do
        so_far <- ref_read(seen)
        ref_write(seen, Cons(msg, so_far))
```

`stdlib.test` uses this for tests. A helper typed `!{Test}` can be called from a lambda, and
`run_tests` handles it and prints the report. A bare `check_*` line in a `!{Test}` block is a
discarded value, so write `expect_*`.

```sprout
fn check_double(x: Int) -> Unit !{Test} =
  expect_eq("double " ++ int_to_string(x), x * 2, x + x)

fn main() -> Unit !{IO} =
  run_tests("math", \_ -> list_each(check_double, [1, 2, 3]))
```

Limits (spec §5.5a, §8.7; `docs/effect-handlers-v0.md` §4.2, §5, §11):

- A branch is the operation's value: there is no `resume`, so a handler cannot run the rest
  of the handled code later or twice.
- A task starts with no handlers and a task body is `!{IO}`, so a label does not cross
  `task_spawn` or `with_scope`. Use `TestState` there.
- A row holds labels or one effect variable, not both: `!{IO, e}` is rejected.

## Let the compiler enforce "release it exactly once"

A resource with an explicit release — a socket, a file handle — is
**acquire → use N times → release once**. Declare the handle `type linear`, take
it `borrowing` in the operations that only read or write it, and `consuming` in
the one that releases it. Then forgetting the release is a compile error rather
than a leak found in production. A handle over one value is a `wrap linear`, which costs no
box: `export wrap linear Fd = Int`. Leave off `(..)`, so only its module can unwrap it: the
`Int` inside is not linear, so another module could copy it out or forge an `Fd`, and the
compiler refuses `(..)` on a linear type whose fields are not all linear.

```sprout
# stdlib.net, the shipped example:
export fn write_all(conn: borrowing TcpConnection, payload: Bytes) -> … !{IO} = …
export fn close(conn: consuming TcpConnection) -> Unit !{IO} =
  match conn with
  | TcpConnection fd -> tcp_close(fd)
```

A session then reads like ordinary code — no block, no reference type:

```sprout
fn fetch(host: String, port: Int) -> Unit !{IO} =
  match connect(host, port) with
  | Ok conn ->
      do
        send_or_fail(conn, request)  # borrows
        report(conn, "response")  # borrows again
        close(conn)  # the single consuming use
  | Err _ -> term_write("connect failed\n")
```

Two things to know when writing the operations themselves. A **`consuming`
function must destructure the value** — calling a `borrowing` accessor on it only
borrows, leaving nothing consumed, and the compiler will say so. And an argument
in a `borrowing` position must be a **variable**: `report(connect(…), …)` is
rejected, because that connection would never be released.

To stop the release being written out at every call site, wrap the session in a
combinator whose work function takes the resource `borrowing`. The caller passes
a lambda or a partially applied function; the combinator keeps the handle and
releases it:

```sprout
fn with_conn(host: String, port: Int, work: (borrowing TcpConnection) -> a !{IO}) -> a !{IO} =
  do
    c <- connect_or_fail(host, port)
    r <- work(c)
    close(c)
    r

with_conn(host, 80, \c -> report(c, "response"))
with_conn(host, 80, send_body(_, payload))  # `_` is the resource
```

The lambda's parameter takes its mode from the slot, so `borrowing` need not be
repeated — except on a lambda bound by a `let` first, which must spell it. Inside,
the work function may read the resource as often as it likes but may not release
or return it; that stays the combinator's job, which is the point.

To bound a read on a connection you hold, lend it to `with_timeout`: its body is a `local`
closure, so it may borrow `conn`, and the release stays with you on `Completed` and `Expired`
alike:

```sprout
fn timed_reply(conn: borrowing TcpConnection) -> TimeoutResult (Result TcpError Bytes) !{IO} =
  with_timeout(500, \_ -> read_exact(conn, 4))

# caller, inside a `do` block:
r <- timed_reply(conn)
close(conn)
r
```

The prelude's combinators lend too: `list_*`, `vec_*`, `range_*`, `fold`, `any`, `find`, `count`
and the rest of the `Foldable` functions take their function `local`, so a lambda may read a
borrowed value, and so may a comprehension. `map`, `filter` and `and_then` do not, because an
instance may keep the function; use `list_map` or `list_filter` when you need to lend.

```sprout
fn count_unseen(seen: borrowing LinVec Bool, n: Int, c: Int) -> Int =
  match linvec.get(c, seen) with
  | Just b -> if b then n else n + 1
  | Nothing -> n

fn unseen(cells: List Int, seen: borrowing LinVec Bool) -> Int =
  list_fold(count_unseen(seen, _, _), 0, cells)
```

Holes inside the function argument, as above, lend: that argument is a lambda at the `local`
slot. A `_` standing for the *data* argument does not: `xs |> list_each(\x -> write(c, x), _)` is
an ordinary lambda wrapped around the whole call, so the borrow is rejected; write
`list_each(\x -> write(c, x), xs)` instead.

Your own combinator can lend the same way. If it calls a callback and is done with it before it
returns, mark the callback `local`, and callers may capture a borrowed resource in it:

```sprout
fn retry(times: Int, body: local Unit -> Result String a !{IO}) -> Result String a !{IO} =
  match body(()) with
  | Ok v -> Ok(v)
  | Err e -> if times <= 1 then Err(e) else retry(times - 1, body)

retry(5, \_ -> flaky(journal))  # journal is borrowed; the caller releases it after
```

Pick the callback's mode by what the caller's lambda must capture: plain for ordinary values,
`once` to move a linear value in (the callee calls it at most once), `local` to borrow one (the
callee does not keep it), `once local` for both. Marking a callback `local` and then keeping it —
storing a handler, returning it, handing it to `task_spawn` — is a compile error in that function.
`examples/linear_resources.sprout` walks through every
mode on one resource; [local-closures-v0.md §11](./local-closures-v0.md) has the table.

A generic function takes a linear value only if it says so. Write `where linear a` when the body
uses its `a` exactly once — passes it on, returns it, or matches it — and leave it off when the
body may copy or drop one, as `list_length` does:

```
fn keep_last(old: a, new: a) -> a = new                  # drops `old`: no bound
fn hand_back(value: a, log: String) -> a !{IO} where linear a =
  do
    print(log)
    value
```

Calling `keep_last(f, g)` with a `File` is rejected and names the fix. An instance method of a
class method that declares the bound (`pure`, `branch`) restates it. A generic instance takes
the bound on its head the same way, `instance ToString (Maybe a) where linear a, ToString a`,
when each method uses an `a` exactly once. An existential that may hide a resource takes it on
its `exists` variable, `| exists a. Boxed a where linear a, Taker a`, which makes the type
linear: unpack each box once.

Reach for this when a type has a release operation. For plain data with no
release, `linear` only gets in the way — see
[spec-v0.md §5.8](./spec-v0.md).

## Rules that surprise newcomers

Each rule below is a reflex from another language that Sprout rejects, or in one case
accepts with another meaning. Each has the form to use instead.

### Negate with `!`, not `not`

Use the prefix `!` operator to negate a `Bool`; prefix `-` negates a number. The *word*
`not` is not an operator and is a parse error.

```sprout
if !is_valid(x) then handle_error() else proceed()  # ! negates a Bool
let below = -temperature  # - negates a number
# `not is_valid(x)` does NOT parse — use `!is_valid(x)`
```

### Destructure a tuple with a pattern slot: `\((a, b)) -> e`

`\ (a, b) -> e` takes two arguments; it does not take one pair (spec §5.3). Passed to a named
function that calls it with one tuple, it is rejected at the lambda. A slot may be a pattern, so
double the parentheses to take one pair:

```sprout
let pairs = [("a", 1), ("b", 2)]
    counts = list_map(\ (_, n) -> n, pairs)
    # this lambda takes 2 parameters, but 'list_map' calls it with one 2-tuple.
    # To unpack the tuple, write a tuple pattern: \((_, n)) -> …

let counts = list_map(\ ((_, n)) -> n, pairs)  # ok: one slot, a tuple pattern
```

A pattern slot is `let pattern = p in body`, so it must always match: a tuple, a `wrap` or a
constructor of a one-constructor type. `\ (Just(x)) -> x` is rejected; take a name and `match`
in the body. `once` and `local` go on a name, not on a pattern. A capitalised name is a
constructor pattern, so write `\(Ok)`, not `\Ok`.

When the slot's parameter is not yet known (`\ps -> list_map(\ (a, b) -> a + b, ps)`), the
message says `calls it with one argument` and offers the tuple pattern first, then
`\a -> \b -> …`, which takes one argument per call. A
named function of two or more parameters in such a slot, `list_map(add, xs)`, is rejected the same
way: `'add' takes 2 arguments, but 'list_map' calls it with one`, and the fix is a partial
application such as `list_map(add(_, 1), xs)`.

The check needs the callee's declared type, so it does not cover a local function value.
There the lambda still type-checks, with a function as its result. The error appears at the
first use that fixes that result's type (an annotation, a return type, arithmetic), or the
program aborts when the lambda runs: `this function value expects 2 arguments, got 1 — it
takes them all in one call. Fix the call: …. Or fix the function: …`. The function-side fix
is the one here: the pattern slot. A `let`-bound lambda is not checked at the call, and a
callee that only stores a function can type the slot as a bare variable (`fn keep(f: a) -> a`).

`list_fold`'s step really takes two arguments, so `\(acc, x) -> …` is right there; destructure
a pair element with a pattern in its slot: `\(acc, (_, n)) -> acc + n`.

### Give an instance head distinct type variables

`instance C (List Int)` is rejected. The head must be a type constructor applied to
*distinct* type variables (spec §8.5, following Haskell 2010 §4.3.2). Instance selection
keys on the head constructor alone, so a `List Int` instance would also answer for
`List String` — and run its `Int` code on it. To get an instance at one specific argument
type, give that instantiation a type of its own.

```sprout
instance Summable (Vec Int)  # rejected: `Int` is a concrete type
instance Summable (Vec a)  # ok — a distinct type variable

type IntVec =  # the idiom for a specific element type
  | MkIntVec (Vec Int)
instance Summable IntVec  # ok — `IntVec` is its own head
```

### Write `type alias` for an alias

Without `alias`, `type T = …` declares a new type and the first word is a constructor
name. When that type has one constructor named after a type in scope, it is rejected
(spec §5.6).

```sprout
type Pairs = List (String, Int)  # rejected: a constructor named `List`
type alias Pairs = List (String, Int)  # ok — the same type as List (String, Int)
wrap Pairs = List (String, Int)  # ok — a distinct type over it
```

### Pass `--package-root` for your own modules

The stdlib owns its top-level names: the `*.sprout` stems and the subdirectories under the
stdlib root (`math`, `list`, `fs`, `tui`, ...). `import stdlib.math.int` and `import math.int`
are the same import. Every *other* import, dotted (`import myapp.util`) or bare, resolves
under a package root, registered by passing `--package-root <dir>` right after the stdlib
root. Omit the flag and the import is an error at its line: `unknown module ... no package
root is configured`.

Give your modules a first segment of your own. A package with `<root>/math/int.sprout` cannot
reach it by `import math.int`, which means the stdlib's: that import is an error, naming both
files, until the package directory is renamed.

```
compile_driver_bin_stage1 --emit-ir stdlib --package-root ./lib app.sprout
```

There is one extra root, in that fixed position (spec §3, Imports: "the first package root").

### Expect the prelude in every file; opt out with `no_prelude`

The prelude is unconditional — a file with no `module` header gets it too
([prelude-scope-v0.md](./prelude-scope-v0.md)). Redefining a prelude name is fine and
shadows it (`examples/maybe_map.sprout` redefines `Maybe` and `map`), because a headerless
file gets its own namespace rather than sharing the prelude's.

To opt out, put `no_prelude` on its own line in the header block:

```sprout
no_prelude

fn twice(n: Int) -> Int = n + n
```

A `no_prelude` file stays *unqualified*, which is what lets it redefine `Maybe` and bind
it with `<-`, or declare its own `class Eq`. Both resolve by unqualified name, so they
only work without a prelude to collide with. Nothing is in scope: the file declares the
`extern fn`s it uses (`extern fn print_str(s: String) -> Unit !{IO}`). Naming anything it
did not declare is a checked error with a source position (`Unknown variable: print_str`),
not a link failure. [no_prelude_core.sprout](../examples/no_prelude_core.sprout) is a whole
program written this way.

### Give an imported file a `module` header

An **imported** file must declare a `module` header. Only the entry may be headerless.

### Import bare names, not `(..)`

`import demo.shapes (Shape(..))` is the Haskell reflex and is rejected, spaced
(`Shape (..)`) or not. Write `import demo.shapes (Shape)`. Naming a type already imports
its constructors, and `(..)` belongs on the type's *declaration*, where it decides
whether they are published at all.

### Use the alias, not the module path

A module path is not a name. `demo.sealed.unseal(v)` is rejected even where
`import demo.sealed as sealed` is in scope: import the module and use the alias
(`sealed.unseal(v)`). Sprout follows Haskell and Go here, not Java or Rust. Those
full-path spellings reached private bindings, so `export` guarded nothing against a
caller who knew the convention.

### Keep top-level `let` pure; start at `main`

Top-level `let` bindings must be pure. Effectful work lives in functions, with `main` as
the entrypoint. See also [Bind a constant with a top-level
`let`](#bind-a-constant-with-a-top-level-let-not-a-nullary-fn).

---

For the reasoning behind totality, `wrap`, effects, and data-last, see
[guidelines.md](./guidelines.md).
