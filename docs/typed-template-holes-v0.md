# Typed template holes (v0) — design

**Status:** parked, 2026-11-29 (proposal of 2026-11-21, not yet approved). **Non-normative**
until approved and landed; then spec §5.7 and `docs/string-interpolation-v1.md` change with it.
Comes before `docs/quotation-v0.md` stage 1.

---

## 1. Problem

A backtick template turns every `${e}` into a `String` before the receiver sees it
(`docs/embedded-sql-v0.md` §4). A SQL driver can keep values out of the query text, but cannot
tell `18` from `"18"`, and cannot express `NULL`. So real code passes values twice, once as `$n`
in the text and once in a parallel list (repbit `app/store.sprout`, 10 sites):

```sprout
pg_query_params(conn, "SELECT id::text AS id, name FROM users WHERE id = $1::uuid",
                [pg_param_string(id)])
```

The target:

```sprout
pg_sql(conn, `SELECT id::text AS id, name FROM users WHERE id = ${id}::uuid`)
```

Each hole keeps its value and its type; the driver binds it. The `$n` numbering and the parallel
list go away. The same split serves HTML: escape holes, never text
(`docs/template-engine-v0.md`).

## 2. Goals and non-goals

**Goals**

- A hole's value reaches the receiver unconverted, with its type's instance for a class the
  **receiver** chooses (SQL: a to-parameter class; HTML: an escaping class).
- A hole whose type has no instance is a compile error at that hole.
- **The text of a `TemplateOf` comes only from template literals.** User code cannot put a runtime
  string into the text part.
- Chosen by the expected type, as `StringTemplate` already is. No new syntax.
- `StringTemplate` and every existing template keep working unchanged.

**Non-goals**

- Checking the SQL itself. `PREPARE` against a real schema in CI does that (embedded-sql §3).
- Runtime-shaped queries. That is quotation (`docs/quotation-v0.md` §7).
- Format specs inside holes (`${x:.2f}`).
- Widening where the desugar sees an expected type (§4.3).

## 3. Prior art

Checked against the linked primary sources on 2026-11-21.

| | How a template is chosen | Hole values | Who restricts hole types |
|---|---|---|---|
| **Swift** (SE-0228) [1] | the literal's contextual type, via `ExpressibleByStringInterpolation` | passed to `appendInterpolation`, unconverted | the conformer: "Non-literal segments are restricted at compile time to the overloads of `appendInterpolation` supplied by the conformer". Names `SQLKit.SQLStatement`, which "can only bind certain types, like integers and strings" |
| **C# 10** [2] | an "interpolated string handler" target type | `AppendFormatted<T>(T t)`, unconverted | handler overloads, e.g. `where T : IFormattable`; "The compiler picks the best overload" |
| **Python 3.14** (PEP 750) [3] | a separate `t` prefix; always a `Template` | `Interpolation.value`, "the evaluated result", not converted | the processing function, at run time. Motivation names SQL injection and HTML escaping |
| **JavaScript** [4] | a tag function before the literal: `tag(strings, ...values)` | "passed to `tagFunction`", unconverted | the tag function, at run time |
| **Scala 3** [5] | `id"…"` → `StringContext(…).id(args*)`, an extension method | the extension's parameter type, e.g. `args: Double*` | the extension's signature |
| **doobie** (Scala) [6] | the `sql"…"` interpolator | bound into a `PreparedStatement`, "ultimately set via a call to `setInt`" | "any type … with a `Put` instance" |

Where they diverge: Python, JS and Scala mark the template at the literal (a prefix or tag);
Swift and C# let the target type choose. Sprout's `StringTemplate` is already target-chosen, so
this design stays there. Swift and C# restrict holes by overloading; Sprout has no overloading and
its classes take one type, so the restriction is done with a constrained existential (spec §5.6)
instead — doobie's "instance per hole" rule, checked statically.

## 4. Design

### 4.1 Library surface — `stdlib.typed_template`

```sprout
export type TemplateOf h =                  # no `(..)`: constructor hidden
  | TemplateOf (List (TemplateSegment h))

export type TemplateSegment h (..) =
  | TemplateText String                     # text from a template literal
  | TemplateHole h                          # one `${e}`, wrapped (§4.2)

export fn template_segments(t: TemplateOf h) -> List (TemplateSegment h)
instance Semigroup (TemplateOf h)           # `a ++ b` appends segment lists
```

- **A module, not the prelude.** This design puts it in a module. (A prelude type declared
  without `(..)` hides its constructor as well, spec §3.1.) With the `TemplateOf` constructor
  hidden, user code can build a `TemplateSegment` but cannot turn one into a `TemplateOf`. The only sources are the
  desugar (§4.2) and `++` of two existing values. That is what makes the text-only-from-literals
  goal hold. `StringTemplate`'s `TemplateLit` has no such guarantee today.
- **`++` composes fragments.** A `WHERE` clause built separately is appended to a `SELECT`. The
  receiver numbers `$n` when it renders, so appending needs no renumbering.
- **Name.** `Template` is taken: `stdlib/template.sprout` (the HTML engine) exports one.

### 4.2 Desugar

When the expected type of a backtick literal is `TemplateOf H`:

- `H` must be declared with `type` and have **exactly one constructor of exactly one field**; call
  it `K`. Otherwise: compile error at the literal, naming `H`. A `wrap` does not qualify in v0, and
  aliases are not expanded (§4.3).
- Each text run becomes `TemplateText "…"`; each `${e}` becomes `TemplateHole(K(e))`, **with `e`'s
  own source position** (`ast.expr_pos`), so an error points at the hole, not the opening backtick.
- The result is wrapped in the hidden `TemplateOf` constructor.

The desugar runs after bundling, on canonical names (`checker.sprout`, `desugar_modules` inside
type checking; the bundler qualifies constructor names). So it can emit `TemplateOf` and `K` even
where user code could not name them: the caller needs no import, and the library may keep `K`
hidden as well.

Everything else is ordinary typing of `K(e)`. The receiver picks the class by how it declares
`H`:

```sprout
# sprout-postgres
export class ToPg a
  fn to_pg_param(x: a) -> PgParam

export type PgArg = | PgArg (any ToPg)     # constructor not exported

export fn pg_sql(conn: borrowing PgConnection, q: TemplateOf PgArg)
    -> Result PgError PgResult !{IO} = …   # text → SQL text; PgArg x → `$n` + to_pg_param(x)
```

`${id}` with `id: String` becomes `TemplateHole(PgArg(id))`, which packs `ToPg String`. A hole of
type `Widget` with no `ToPg` instance fails at that hole with the existing message, "No instance
of `ToPg` for `Widget`" (spec §5.6 construction rule).

### 4.3 Where the expected type is seen

The same positions as `StringTemplate` (`stdlib/compiler/desugar_ctx.sprout`). The desugar runs
before inference and reads the expected type from syntax:

- **Seen:** a function's declared return type; an annotated top-level `let`; an argument to a top-level
  function, by its declared parameter type (`build_fn_sig_index`, every module in the bundle). A
  pipe counts: the parser rewrites `x |> f(a)` into `f(a, x)` (`pipe_into_call`).
- **Not seen:** any local `let` (Sprout has no typed local `let`, spec §8.5), a lambda body, a call through a function-typed variable, a
  class-method call (`build_fn_sig_index` indexes `fn` declarations only), a constructor field, and
  any type alias of `TemplateOf`. The name test reads the last dot segment (`after_last_dot`), so a
  user type whose last segment is `TemplateOf` would also match — the same quirk `Vec` and
  `StringTemplate` have today.

A literal in an unseen position becomes a `String`. Reaching a `TemplateOf` parameter, that is a
type mismatch: loud, but the message says only `String` vs `TemplateOf`, because the literal is
gone before type checking. A better hint needs the desugar to leave a mark the checker can read;
not in v0.

### 4.4 No `String`-typed SQL entry point

§4.3 is safe only if nothing accepts SQL as a `String`. `pg_query(conn, sql: String)` and
`pg_query_params(conn, sql: String, …)` would take a template literal, flatten it, and put
`${name}` straight into the SQL — the §1 failure, one function name away from the safe one.

So the drivers retype their SQL entry points to `TemplateOf PgArg` (a literal with no holes is
fine: `` pg_sql(conn, `BEGIN`) ``), and keep **one** explicitly named function for SQL text built
at run time, e.g. `pg_query_unchecked_text(conn, sql: String)`. Every `String` reaching the server
as SQL then passes through a name that says so. This is a driver rule, not a compiler one; §6.4
lists it.

### 4.5 Relation to `StringTemplate`

`StringTemplate` keeps its behaviour: holes stringified with `to_string`. It is not
`TemplateOf (any ToString)`: `any C` is a constructor-field form, not a type.

Spec §5.7 already disagrees with the compiler: it says every template literal has type
`StringTemplate` and an elaborator inserts `template_to_string` in `String` positions. No such
coercion exists in `stdlib/compiler/`; the rule implemented is "`String`, unless the syntactic
expected type is `StringTemplate`". §4.3's loud-failure argument depends on the implemented rule.
This change rewrites §5.7 to it (§6).

## 5. Alternatives

| | Shape | Why it loses |
|---|---|---|
| A | Status quo: `StringTemplate` or `String` plus a parallel `Vec PgParam` | the §1 failure: values twice, `$n` by hand |
| B | `TemplateInterp` carries a value packed with a **prelude** class (embedded-sql §4, first shape) | the prelude cannot name `ToPg` (a downstream class), so the class would be a fixed universal one (e.g. to a closed `Arg` enum). SQL and HTML need different rules (bind vs escape); every domain library would share one closed set |
| C | A second `TemplatePart` constructor holding a boxed value (embedded-sql §4, second shape) | same problem: the box's class is fixed where `TemplatePart` is declared |
| D | A prefix or tag at the literal (`sql\`…\``, as Python, JS, Scala) | new syntax, and a second mechanism beside the expected-type one Sprout already has |
| E | A builder class (`FromTemplate t` with a hole method, as Swift, C#) | the hole method's constraint must vary per instance: needs overloading or multi-parameter classes, which Sprout has neither of |

**Chosen:** the receiver declares its own hole type `H`, and `H`'s `any C` field names the class.
That is why `TemplateOf` takes a type parameter: the class lives with the receiver, not the
prelude.

## 6. Impact

- **Syntax:** none.
- **Semantics:** one new desugar case keyed on `TemplateOf`; existing templates unchanged.
- **Types:** none new in the checker. The hole check is the existing `any C` construction check.
- **Errors:** new — `H` is not a one-constructor, one-field `type`. A hole with no instance reuses
  the existing message, now at the hole. `${Nothing}` hits the known opaque-arity error for an
  ambiguous existential construction (spec §5.6 "Known gaps"). Sprout has no expression type
  ascription, so the workaround is a value whose type is declared, e.g.
  `fn no_text() -> Maybe String = Nothing`, until that gap closes.
- **Runtime/perf:** per hole, one wrapper object with its packed dictionary, plus the segment list
  `StringTemplate` already builds. `++` is a list append, linear in the left operand. No new
  runtime function, no builtin.
- **Compatibility:** additive in this repo. `TemplateOf`, `TemplateSegment`, `TemplateHole`,
  `TemplateText` are unused in this repo, repbit, sprout-postgres and sprout-sqlite;
  uncharted-suns to be grepped at implementation time. §4.4 is a breaking change in the drivers,
  done with their callers (repbit, the example app).

## 7. Implementation overview

1. `stdlib/typed_template.sprout`: the module (§4.1).
2. `stdlib/compiler/desugar_ctx.sprout`:
   - The signature index and the threaded `expected` change from `Maybe String` (a bare head name;
     `TypeApply` drops its argument today) to `Maybe ast.TypeExpr`, with a head-name helper for
     the existing `Vec`/`StringTemplate` tests.
   - A type index next to `build_fn_sig_index`, to find `H`'s declaration and `K`.
   - The leaf case for `TemplateOf`: §4.2's rule, positions from `ast.expr_pos`.
   - The lint twin (`find_redundant_*`) and its consumer in `lint_rules.sprout` take the same
     index type.
3. Spec §5.7 rewritten to the implemented rule plus the new case; `docs/string-interpolation-v1.md`
   likewise; `docs/embedded-sql-v0.md` §4 closed.
4. Downstream, separate PRs:
   - sprout-postgres: `ToPg`, `PgArg`, `pg_sql`, instances for `Int`, `String`, `Bool`,
     `Maybe a` (→ `NULL`); §4.4's retyping; array parameters (`PgParam` has none, so
     `= ANY(${ids})` waits on them); a render-time check that rejects a hole inside a quoted SQL
     string (`'${x}'` renders `'$1'`, which the server reads as text).
   - repbit's 10 `pg_query_params` sites.
   - sprout-sqlite after its parameter binding lands, then `examples/twelve_dollar_server` drops
     its hand-quoting.

Compiler-source change, so a reseed and every compiler gate.

## 8. Tests

**Before implementation** — packing into `any C` is only tested with scalars today. These must
pass first, or the design's main consumer is blocked:

- pack `Just(x)`, `[x]`, and a type-variable value (`fn f(x: a) -> … where ToPg a`) into an
  `any ToPg` constructor, with `instance ToPg (Maybe a) where ToPg a`.

**With the change:**

- Typechecker success: `TemplateOf` at a return type, an annotated top-level `let`, an argument of an
  imported function, and through `|>`; holes of several types in one literal; `++` of two
  fragments.
- Typechecker failure: a hole without an instance, **asserting the hole's column**; `H` with two
  constructors; `H` with two fields; `H` a `wrap`; a local `let`, a lambda body and a
  class-method argument each giving the `String` vs `TemplateOf` mismatch.
- Text-only-from-literals: user code cannot construct a `TemplateOf` from a `TemplateSegment`.
- Executable: a test-local `ToPg`-shaped class renders `$1, $2` and the bound values in order,
  including a hostile string; numbering across `++`; an empty literal; a text-only literal;
  adjacent holes.
- Regression: every existing `StringTemplate` and plain-`String` template test unchanged.

## References

1. SE-0228 —
   <https://github.com/swiftlang/swift-evolution/blob/main/proposals/0228-fix-expressiblebystringinterpolation.md>
2. C# interpolated string handlers —
   <https://learn.microsoft.com/en-us/dotnet/csharp/advanced-topics/performance/interpolated-string-handler>;
   version history — <https://learn.microsoft.com/en-us/dotnet/csharp/whats-new/csharp-version-history>
3. PEP 750 — <https://peps.python.org/pep-0750/>;
   <https://docs.python.org/3.14/library/string.templatelib.html>
4. MDN, template literals —
   <https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Template_literals>
5. Scala 3 book, string interpolation —
   <https://docs.scala-lang.org/scala3/book/string-interpolation.html>
6. doobie, parameterized queries — <https://typelevel.org/doobie/docs/05-Parameterized.html>
