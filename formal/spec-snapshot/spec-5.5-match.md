### 5.5 Match expression

```sprout
match m with
| Just x -> x
| Nothing -> 0
```

Patterns are checked top-to-bottom; first match wins.

A `match` must be **exhaustive**: the branch patterns must cover every value of
the scrutinee type, or it is a compile error. Coverage is checked per field
position ("column"): a constructor is covered when, for each of its fields, the
union of the sub-patterns appearing at that position covers the field's type;
`Bool` requires both `true` and `false` (or a catch-all); `Unit` requires the
unit pattern; the unbounded scalar domains (`Int`, `String`, `Char`) are covered
only by a catch-all. Because coverage is checked one column at a time,
non-exhaustiveness that arises only from a *combination* of field values —
e.g. `(true, true) | (false, false)` on `(Bool, Bool)` — is not yet rejected in
v0 (a full usefulness matrix is future work); everything else is.

Unreachable top-level branches are a compile error when they are
shadowed by one earlier branch that covers the scrutinee's type on its own,
repeat an earlier top-level literal pattern, repeat an earlier top-level
constructor branch that already covers that constructor completely, or appear
after both `true` and `false` on a `Bool`, or after all constructors of an ADT
have already been covered. A pattern covers a type on its own when it is `_` or
a variable; `()` for `Unit`; a tuple pattern whose every element pattern covers
its element type on its own (so `(a, (b, c))` covers `(Int, (Int, Int))`); or a
constructor pattern for an ADT's only constructor whose sub-patterns each cover
their field's type on their own. `Bool`, `Int`, `String`, `Char`, type
variables and function types are covered on their own only by `_` or a
variable. "Covers completely" for a constructor is not the exhaustiveness
notion above: it means a single earlier branch whose sub-patterns each cover their
field's type, not the union of several (a union would flag a reachable `_` in
`| P(Nothing, _) | P(_, Nothing) | _`). The same holds for a tuple:
`| (true, _) | (false, _) | _` on `(Bool, Int)` is accepted. More advanced
nested-pattern subsumption is not part of the v0 contract.

Tuple expressions use comma-separated elements inside parentheses:

```sprout
(x, y, z)
```

`(x)` remains ordinary grouping, not a 1-tuple.

The unique value of `Unit` is written `()`:

```sprout
()
```

Tuple patterns are positional and arity-sensitive:

```sprout
match pair with
| (x, y) -> x
```

A tuple pattern against a value that is not a tuple of its length is a compile error naming
the value's type: "this pattern is a 2-tuple, but the value has type `Int`".

`()` is the unit pattern and matches only the `Unit` value.

**A pattern binds each name at most once.** `(a, a)` and `Pair(a, (b, a))` are
compile errors, reported at the second occurrence: "`a` is bound more than once in
this pattern; rename one, or use `_` for the one you do not read". `_` binds nothing
and may repeat. The rule holds in every pattern position: a `match` branch, a `let`
or `where` binding (§5.1, §5.2.1), a `let … else` pattern (§5.2.2), a `<-` bind
(§5.9) and a comprehension generator (§5.10). Binding one name in two scopes is not
a repeat: an inner pattern shadows an outer one (`| (a, b) -> match b with | a -> …`),
and a `do` `let` group that binds `a` in two of its bindings is sequential
(§5.2.1a).

**A pattern binds unqualified names.** A qualified lowercase name such as `m.x` is a
parse error, "`m.x` is not a binder: a name bound by a pattern is unqualified". A qualified
capitalised name stays a constructor pattern.

**A capitalised name in a pattern is a constructor.** One that is bound but is not a
constructor, such as a top-level `fn Make`, is a compile error, "`Make` is not a constructor".
A constructor written with the wrong number of fields is one too: "`Just` takes 1 field, but
this pattern gives it 0". The rule holds in every pattern position. In a lambda slot (§5.3)
that is one bare capitalised name, these two and "Unknown constructor: Acc" end with "If `Acc`
is meant as a parameter name, rename it: a parameter name starts with a lowercase letter or
`_`".

Composition operators desugar to `rcompose` and `lcompose` from the prelude:

- `f >> g` desugars to `rcompose(f, g)`, meaning `\x -> g(f(x))` — apply `f` first, then `g`
- `f << g` desugars to `lcompose(f, g)`, meaning `\x -> f(g(x))` — apply `g` first, then `f`

They associate to the right, so `f >> g >> h` means `\x -> h(g(f(x)))`.
`rcompose` and `lcompose` are first-class functions and can be passed as values.
So is the prelude's `identity(x: a) -> a where linear a`, which returns its argument,
linear or not. `map(identity, xs)` is `xs`, `filter_map(identity, xs)` drops the
`Nothing`s and `traverse(identity, xs)` is `sequence(xs)`.

The pipe operator is a binary operator that threads a value into the final
argument position of the expression on its right:

- `value |> f` means `f(value)`
- `value |> g(a, b)` means `g(a, b, value)` — with no placeholder, the piped value
  is appended as the final argument (data-last convention).
- `value |> g(a, _)` means `g(a, value)` — a `_` placeholder in the piped call
  fills at the hole's position instead of the final position (§5.3), the explicit
  way to thread a value into a non-final argument. Append and hole-fill coincide
  only when the hole is last.

It associates to the left, so `x |> f(a) |> g(b)` means `g(b, f(a, x))`.

