# Embedded SQL in Sprout — analysis (2026-09-16)

**Status:** analysis / design exploration. **Non-normative.** Nothing here commits Sprout to
anything; `docs/spec-v0.md` remains the contract. It records what an embedded SQL surface would cost
today, what the language already provides for one, and the single gap that decides the design.

---

## 1. Problem

Sprout has no SQL surface in `stdlib/`. Drivers live in their own repos: sprout-postgres (typed
`PgParam`, positional `$n`) and sprout-sqlite (no parameter binding yet). So "embedded SQL" is two
separable questions, and only the second is a language question:

1. **A driver.** Connection, wire protocol, result decoding. `stdlib/net.sprout` (12 `extern fn`s
   over `runtime/sprout_poll.c`) is the shape this takes; it is ordinary FFI work, not a language
   problem, and it is the larger half.
2. **How a query is WRITTEN.** Whether a caller builds a `String` and hands it over, or writes
   something the compiler can check. This document is only about (2).

The motivating failure is the usual one: a query built by `++` puts user input and SQL syntax in the
same string, so injection is reachable by default and correctness is checked by nobody.

## 2. What Sprout already has

**A backtick string is a TEMPLATE literal, not a raw one.** `${expr}` interpolates, and `` \` ``,
`\$`, `\n`, `\t`, `\\` are its escapes (`decode_template_escape`, `stdlib/compiler/lexer.sprout`).

More important, the desugar is **context-aware** (Phase 4B, `docs/string-interpolation-v1.md`): when
the expected type at the use site is `StringTemplate`, the template does not flatten to a `String`.
The callee receives the parts, **tagged by origin**:

```sprout
export type TemplatePart =
  | TemplateLit String        # text the programmer wrote
  | TemplateInterp String     # a value the programmer spliced in
```

That distinction is exactly the one SQL safety needs, and it is already in the prelude. A `query`
taking a `StringTemplate` can emit `TemplateLit` parts as SQL text and turn every `TemplateInterp`
into a placeholder, binding the values out of band.

**This works today.** A probe implementing that rendering over hostile input:

```sprout
let name = "robert'); DROP TABLE students;--"
let min_age = 18
query(`SELECT * FROM users WHERE name = ${name} AND age > ${min_age}`)
```

```
sql   = SELECT * FROM users WHERE name = $1 AND age > $2
binds = [robert'); DROP TABLE students;--, 18]
```

The payload lands in the bind list and never in the SQL. **Injection is not prevented by discipline
here; it is unrepresentable** — there is no concatenation path from an interpolated value into the
query text. Note also that `${min_age}` needed no `to_string`: an interpolation is stringified at the
splice point.

## 3. Three designs

| | Checks | Cost | Verdict |
|---|---|---|---|
| **A. `String` + a driver** | nothing | none | The default, and the one to avoid — it is the failure in §1 |
| **B. Tagged template (`StringTemplate`)** | injection, by construction | a `query` overload; **no language change** | **Recommended** |
| **C. A typed query EDSL** (one Sprout type per SQL type, smart constructors) | column names, expression types, injection | heavy — see §5 | Only for queries composed at RUNTIME |

**B is the recommendation**, and it is unusually cheap: the mechanism exists, so this is a library
decision rather than a language one. It buys the property that actually matters in the field, and it
leaves the SQL readable as SQL — which is most of why people reject query builders.

What B does **not** check is whether the SQL is valid, whether the columns exist, or whether the
types line up. The honest answer there is that a DSL is not the cheapest way to get those either:
**`PREPARE` the statement against a real schema in CI** and the database itself reports unknown
columns, arity errors and type mismatches, as ground truth and with no embedding. Prefer that to
modelling SQL's type system in Sprout's.

**C earns its cost in one case: a query whose SHAPE is decided at runtime** — a filter builder, a
faceted search, a sort chosen by the caller. A statement that does not exist until a user picks four
options cannot be prepared ahead of time, so safety-by-construction is the only mechanism left. This
is the niche jOOQ, Ecto and Diesel actually serve. `docs/quotation-v0.md` §7 removes most of C's
cost (§5): a quoted Sprout predicate uses Sprout's own operators and is typed by the compiler.

## 4. The gap that decides it

`TemplateInterp` carries an **already-evaluated `String`**. The value's type is gone by the time the
callee sees it, so a driver can build correct placeholders but cannot tell `18` from `"18"`, and has
no way to express `NULL`, a byte string, or a timestamp. It must therefore either send everything as
text and let the server infer, or take a second, parallel argument for the typed values — which
gives up the single-expression ergonomics that made B attractive.

**Designed in `docs/typed-template-holes-v0.md`**, which takes the second shape below. In
practice the gap costs a parallel parameter list: repbit's `pg_query_params` sites pass every
value twice.

The minimal fix is to let the interpolated value reach the callee **unflattened**, tagged with
enough to dispatch on. Two shapes:

- `TemplateInterp` carrying a value constrained by a class (a `ToSql`-style seam), which needs the
  template desugar to stop calling `to_string` and start resolving an instance at the splice;
- a second part constructor that preserves a boxed value, leaving today's behaviour untouched.

Both interact with `docs/existential-injection-v0.md` (the parts list is homogeneous, so a
differently-typed value per splice is an existential) and with instance selection — recall that an
instance head takes type variables, not concrete arguments, so `instance ToSql String` is fine but
the dispatch has to key on a real type constructor. **Until one of these lands, B is still worth
doing**: text-mode binding is what most drivers accept anyway, and it is already injection-proof.

## 5. What C would cost, and what it does NOT need

Two limits shape the EDSL option, and both are current:

- **No operator overloading.** Arithmetic is monomorphic `Int`/`Double` with no `Num` class
  (`docs/operators-v0.md` is PROPOSED, not implemented), so `WHERE age > 18 AND active` is written
  `and_(gt(age, lit(18)), active)`. This tax is per call site and permanent.
- **No GADTs** (`docs/gadts-v0.md`, explicitly non-committal), so there is no single `Expr a`
  refining its index. A DSL needs one newtype per SQL type and one function per operand combination.

Worth stating plainly, because it is the thing most likely to be assumed wrong: **neither is a
blocker for B, and neither should be treated as a prerequisite for embedded SQL.** The recommended
design uses no type-level machinery at all. They only bound how good C could be.

Also worth noting that SQL is a **better** EDSL target than an imperative shading or scripting
language: a query is an expression tree with no local bindings, no loops and no assignment, so the
sharing problem that forces such a DSL to grow statements and a name supply barely arises. C is
expensive here for ergonomic reasons, not structural ones.

## 6. Non-goals

- Designing the driver, the wire protocol, or connection pooling (§1.1).
- A migration or schema-definition surface.
- An ORM. B maps a query to rows; mapping rows to a record is `deriving`'s problem and separate.
- Committing the language to anything. §4 names two directions; choosing one is its own document.
