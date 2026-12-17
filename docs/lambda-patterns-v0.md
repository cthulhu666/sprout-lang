# Patterns in lambda parameters — design (v0)

Status: **parked, unapproved.** The §8 tuple-slot diagnostic is built on its own, in the
k = 1 form of §4 (spec §5.3): it changes no syntax and keeps options A and B open, since
both need the §4 test. Spec §5.3 says a lambda parameter is a name; option A would change
that rule.

§1 describes the language before that diagnostic, which now rejects the `list_map` case
at the lambda when the callee is a named function.

## 1. Problem

`\(a, b) -> e` is a lambda with two parameters (spec §5.3). Users of Haskell, OCaml, Elm,
F# and Rust read it as one parameter that is a pair, because in those languages it is.

The wrong reading type-checks where it is written. A lambda with parameters `x, y` has
type `tx -> ty -> tr` (§5.3), so in a one-argument slot its result is taken to be a
function:

```sprout
let pairs = [("a", 1), ("b", 2)]
    counts = list_map(\(_, n) -> n, pairs)          # counts : List ($t -> $t)
    total = list_fold(\(a, n) -> a + n, 0, counts)  # error here: Int vs $t -> $t
```

If nothing later forces the type, the program compiles and **aborts at run time**:
`list_map` applies the lambda to one argument, and a function value's argument count is
checked when it is applied (§5.3, "Applying a function-typed value is checked at run
time"): `runtime error: this function value expects 2 arguments, got 1 — if it returns a
function, apply the rest in a separate call, as f(…)(…)`. Its hint points the wrong way for
this mistake. Either way the report is far from the lambda.

Today's workaround binds a name and destructures it in the body:

```sprout
list_map(\p -> let (_, n) = p in n, pairs)
list_map(\p -> match p with | (_, n) -> n, pairs)
```

Repo census (`stdlib`, `ide`, `examples`, `tests`):

| Shape | Count |
|---|---|
| Lambdas with two or more parameters | about 780, in about 190 files |
| `\p -> match p with`, one arm, on a tuple | 9 |
| `\p -> match p with`, one arm, on another one-constructor type | 13 |
| `\p -> let (…) = p in` (all tuples) | 4 |
| `\p -> match p with`, two arms on `Maybe` | 4 |

The 13 non-tuple sites match a record or ADT constructor (`IRBlock`, `RecordField`, …) or
the existential `Shape x f`. Most of them are in tests.

The 780 rule out redefining `\(a, b)` as a pair pattern. That would change the meaning of
code that compiles and runs correctly today.

## 2. Goals and non-goals

Goals:
- Destructure a parameter in the lambda head, for any pattern that cannot fail to match.
- Leave the meaning of every program that runs correctly today unchanged.
- Report a lambda with too many parameters for a tuple slot at the lambda, and name the
  fix.

Non-goals:
- Patterns that can fail to match (`Just x`, `[h | t]`). They need a fallback, which
  belongs in a `match`. See §9, lambda-case.
- Patterns in `fn` parameters. The parser shares `collect_params` with five declaration
  forms; this design forks the lambda path and leaves those alone.
- A pattern after the single-parameter shorthand. `\x -> e` stays a name.

## 3. Prior art

Each row was checked against the language reference or the compiler source, and most were
also compiled locally.

| Language | Two params | One pair param | Patterns allowed? Must always match? | Adaptation |
|---|---|---|---|---|
| Haskell 2010 §3.3 | `\a b -> e` | `\(a, b) -> e` | Yes. No: a failed match is ⊥; GHC warns (`-Wincomplete-uni-patterns`, in `-Wall`) | None |
| OCaml (manual, "Function definition") | `fun a b -> e` | `fun (a, b) -> e` | Yes. No: Warning 8, then `Match_failure` | None |
| Rust (Reference, closure expressions) | `\|a, b\| e` | `\|(a, b)\| e` | Yes. **Yes**: "closure parameters are irrefutable patterns", else E0005 | None (E0593) |
| Elm (compiler source) | `\a b -> e` | `\(a, b) -> e` | Yes. **Yes**: "UNSAFE PATTERN" error | None |
| F# (spec, §Function Expressions) | `fun a b -> e` | `fun (a, b) -> e` | Yes. No: warning, then `MatchFailureException` | None described |
| Scala 3 (syntax; parameter-untupling spec) | `(a, b) => e` | `{ case (a, b) => e }` | Plain params: names only | A literal n-parameter lambda is adapted when the expected type is `TupleN[…] => R` |
| Swift (TSPL grammar; SE-0110) | `{ (a, b) in }` | Not expressible | Names only | An n-parameter closure is accepted for a `((T, U)) -> V` parameter, in argument position only |

The table splits two ways:
- **Haskell, OCaml, Elm, F#, Rust:** these languages separate parameters with spaces or
  `|…|`, so a parenthesized pair can only be a pattern. Of these, only Rust and Elm reject,
  at compile time, a pattern that can fail.
- **Scala and Swift:** like Sprout, they write parameters as a parenthesized list, so
  `(a, b)` was already taken. Neither added patterns to parameters. Both added a narrow,
  type-directed exception for the pair case:
  - Swift removed implicit tuple splatting in SE-0110. Its Core Team then called that "the
    SE-0110 usability regression" and restored the conversion for function arguments only.
  - Scala 3 untuples only a literal lambda, and only against a fully known
    `TupleN => R` type.

## 4. The tuple-slot condition

Both the diagnostic in option A and the rewrite in option B need the same test. It must
not fire on a fold whose accumulator is a pair: `list_fold(\(acc, t) -> …, (Nil, Nil), tys)`
(`unifier.sprout`, `variance.sprout`, `cse_census.sprout`). There the slot is
`b -> a -> b` with `b` a pair. That has two arrows, so two parameters are right.

The condition. A lambda the user wrote, with n ≥ 2 parameters, is an argument to a named
callee with a declared arity, and:
- the callee's **declared** parameter type has exactly one arrow (k = 1), counted after
  `type alias` expansion and before substitution (`list_map`'s `a -> b`); and
- that arrow's parameter type, after substitution, is an n-tuple.

A callee that applies the lambda then passes one argument, and §5.3's run-time check
aborts. The exception is a callee that lets the lambda escape unapplied: it returns it
(`fn keep(f: a -> b) -> a -> b = f`), stores it in a list, record or constructor, or
passes it on. A caller can later apply it to n arguments, and it runs. The rule reads the
callee's type, not its body, so it rejects those programs too. The repo and its known
downstream code have none; §10 lists the case.

A slot with k ≥ 2 arrows and n > k parameters also aborts when applied, but no single
tuple explains it, so the built diagnostic leaves it to the type checker's own errors.

## 5. Options

**A. A pattern in a parameter slot (recommended).** Inside the parenthesized list, a
parameter may be a pattern that always matches:

```sprout
list_map(\((_, n)) -> n, pairs)                # one pair parameter
list_fold(\(acc, (_, n)) -> acc + n, 0, pairs)  # a name, then a pair
list_map(\(Shape x f) -> f(x), shapes)          # a constructor with fields
```

The slot's grammar. A mode keyword (`borrowing`, `once`, `local`) is read first, as today;
what follows it must be a binder (§6). Then:
- A bare identifier followed by `,`, `)` or `:` is a **binder**, as today, in any case.
  `\(Ok) -> Ok + 1` keeps shadowing `Ok` (§5.3; `tests/stdlib/test_ctor_shadowed_by_param.spr`).
- Anything else is a pattern: one that starts with `(`, or a constructor applied to fields.
  So a nullary constructor cannot appear as a pattern here. A one-constructor nullary type
  has nothing to bind, so `_` serves.

Pro:
- It is explicit, and means the same in every position, `let`-bound too.
- It covers records, `wrap` types and existentials, which are half the census, as well as
  tuples.

Con: doubled parentheses for the common one-pair case.

**B. Untupling under the tuple-slot condition (Scala 3, Swift).** When §4 holds,
`\(a, b) -> e` becomes `\p -> match p with | (a, b) -> e`.

Pro:
- No new syntax, and the newcomer's first guess works.
- By §4 it changes only programs that abort when the lambda is applied. That is as safe
  as A's diagnostic.

Con:
- The same text has different arities by context. A `let`-bound `\(a, b) -> e` keeps two
  parameters (Swift's own rule), so you cannot tell a lambda's arity without reading the
  callee's signature.
- It covers tuples only: 13 of the 26 workaround sites.

A and B are not exclusive; Scala 3 has both. The recommendation is A now, with B left
open: A's diagnostic collects evidence of how often the pair case comes up after A ships.

**C. Only the doc entry and the diagnostic.** Keep `\p -> let (a, b) = p in e`.
Pro: no grammar change. Con: the workaround stays, at every use.

## 6. Implementation overview (option A)

1. **Parser.** `parse_lambda` gets its own parameter parser. It no longer calls
   `collect_params`, so `fn` parameters do not change. A pattern parameter is carried on
   the AST, not desugared, so names and positions stay as written.
2. **AST.** A lambda parameter is either today's `ast.Param` or a pattern parameter: a
   pattern and an optional annotation. The parameter's own name is synthesized in infer,
   never by the parser.
3. **Infer.** `infer_lambda_expected` gives a pattern parameter a fresh binder and
   elaborates the body as a one-arm `match` with a new `MatchSource` variant,
   `LambdaParam`, beside `LetBinding`. The always-match check runs on the `match` after
   the pattern is unified with the scrutinee type. Checking earlier would see a type
   variable for a `let`-bound lambda, which `coverage_gap` accepts. `MatchSource` picks
   the message (§8).
4. **Duplicate names.** The duplicate check (`first_dup_param`) covers the names the
   patterns bind, across all parameters, so `\((a, _), (a, _)) -> a` is an error.
5. **Messages naming a parameter.** The annotation mismatch in infer and the linear
   checker's parameter errors name the pattern as written, never the synthesized binder.
   The linear checker must not mistake it for a comprehension binder: `linear_check`
   tests `comp_binder_prefix` on parameter names in three places, so the lambda binder
   needs its own prefix.
6. **Lint.** `multi-line-lambda-arg` judges the body as written, not the elaborated
   `match`.
7. **Modes.** `borrowing`, `once` and `local` stay on name parameters. A mode on a pattern
   parameter is a parse error, which a later version may relax.

## 7. Semantics and types

- A pattern parameter has the type its slot gives it, unified with the annotation if one
  is written. `\((a, b): (Int, Int)) -> …` annotates the whole pattern.
- The pattern must not be able to fail to match. That is decided by the same judgement
  `match` exhaustiveness uses (§5.5), as for generator patterns (§5.10). Tuple, `wrap`,
  record and constructor-with-fields patterns of a one-constructor type are accepted,
  nested too. `Just x` is not.
- Each name is bound at most once across all of a lambda's parameters.
- The match cannot fail and runs no user code, so when it runs is not observable, and
  partial application needs no rule.

## 8. Error messages

- **A pattern that can fail**, at the pattern:
  `a lambda parameter pattern must always match, and this one does not match \`Nothing\`.
  Take a name and match on it in the body`.
- **The tuple-slot condition (§4)**, at the lambda. As built, it suggests today's form:
  `this lambda takes 2 parameters, but 'list_map' calls it with one 2-tuple. To unpack the
  tuple, take one name: \p -> let (_, n) = p in …`. When A lands, the suggestion becomes
  `\((_, n)) -> …`.

## 9. Later: lambda-case

Four sites in §1 are two-arm matches on `Maybe`. A lambda whose body is a `match` on its
only parameter (Haskell's `\case`, OCaml's `function`, Scala's `{ case … }`) would cover
those, including patterns that can fail. It is orthogonal to A and can be designed on its
own.

## 10. Compatibility and migration

- The pattern forms are parse errors today, and a bare identifier keeps its meaning, so no
  program that compiles today parses differently.
- The §8 diagnostic rejects programs that used to compile: those meeting §4. Each such
  program aborts when the lambda is applied. A program that compiled and does not abort
  is rejected when:
  - the lambda is never applied (for example, `list_map` over an empty list), or
  - a callee lets the lambda escape unapplied, as in §4.
- Migration is optional. The 26 workaround sites in §1 can move in the landing PR, or
  later.

## 11. Tests

- Parser: a pattern parameter, mixed with names, annotated, nested. A mode on a pattern
  parameter is rejected. `\(Ok) -> Ok` is still a binder. `fn f((a, b))` still fails to
  parse.
- Type errors: a pattern that can fail, in argument position and `let`-bound. A name
  bound twice across parameters. The §8 diagnostic for `list_map` over pairs. No
  diagnostic for a fold with a pair accumulator.
- Linear: a pattern parameter's error names the pattern, not the binder.
- Lint: `multi-line-lambda-arg` does not fire on a one-line pattern lambda.
- Run: tuple, record, `wrap`, existential and nested patterns, in argument position and
  `let`-bound.

## 12. Spec and docs

- Spec §5.3: the parameter grammar, the binder rule for a bare identifier, the
  always-match rule and the §8 diagnostic. §5.3's sentence "a parameter is not a
  pattern" becomes "a bare identifier parameter is a binder".
- `formal/spec-snapshot/spec-5.1-5.4-decls-exprs.md` copies §5.3; update it alongside.
  The Lean model has patterns and `match` (`PatOk`, `HasType.matchE`), but its lambda takes
  one name parameter (`docs/lean-model-v0.md`). A pattern parameter elaborates to a one-arm
  `match` the model can already check; modelling the parameter form itself is part of
  landing A.
- `docs/idiomatic-sprout.md` §"Rules that surprise newcomers": replace the workaround
  with the new form.
