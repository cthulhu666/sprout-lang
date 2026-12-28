# Patterns in lambda parameters — design (v0)

Status: **approved: A'' (§13), 2026-12-26; stage 0 and PR 2 (pattern slots) landed.** The §8
tuple-slot diagnostic is built in the k = 1 form of §4, and a lambda slot is a pattern (spec
§5.3, §5.5).

§1 describes the language before either, when `list_map` over pairs was accepted by
the checker and aborted at run time.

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
time"): `runtime error: this function value expects 2 arguments, got 1 — it takes them all
in one call. Fix the call: …. Or fix the function: …` (it once said "apply the rest in a
separate call", the wrong way for this mistake; §16). Either way the report is far from the
lambda.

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
| Swift (TSPL grammar; SE-0110) | `{ (a, b) in }` | Not expressible | Names only | Any multi-parameter function argument (closures included) is accepted for a `((T, U)) -> V` parameter, in argument position only |
| Kotlin (docs, "Destructuring declarations") | `{ a, b -> e }` | `{ [a, b] -> e }` | Yes, delimited; "it still counts as a single parameter" | None |
| Python 2 (PEP 3113) | `lambda a, b: e` | `lambda (a, b): e` | Removed in Python 3: introspection, poor errors, 0.18% usage | None |

The table splits two ways:
- **Haskell, OCaml, Elm, F#:** these languages separate parameters with spaces, so a
  parenthesized pair can only be a pattern. Only Elm rejects a pattern that can fail.
- **Rust and Kotlin:** like Sprout, they write a comma-separated parameter list, and each
  slot may hold a delimited pattern (`|(a, b), c|`, `{ [a, b], c -> }`). Rust requires it
  to be irrefutable, "just like a `let` binding". This is option A's shape.
- **Scala and Swift:** they also use a parenthesized list. Neither added patterns to
  parameters. Both added a type-directed exception for the pair case:
  - Swift removed implicit tuple splatting in SE-0110. Its Core Team then called that "the
    SE-0110 usability regression" and restored the conversion for function arguments only.
  - Scala 3 untuples against a "fully defined" `TupleN[…] => R` expected type, and the
    rule "composes with eta-expansion", so it adapts named functions too.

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

Stage 0a (§13) widened this: the second condition is gone, and the check covers a bare function
name of arity ≥ 2 too. The tuple shape now picks the message, not whether the check fires;
spec §5.3 holds the rule as built.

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

The slot's grammar (superseded by §13). A mode follows the colon (`c: borrowing T`), as
today. Then:
- A bare identifier followed by `,`, `)` or `:` is a **binder**, as today, in any case.
  `\(Ok) -> Ok + 1` keeps shadowing `Ok`, as §5.3 then allowed.
- Anything else is a pattern: one that starts with `(`, or a constructor applied to fields.
  So a nullary constructor cannot appear as a pattern here. A one-constructor nullary type
  has nothing to bind, so `_` serves.

Pro:
- It is explicit, and means the same in every position, `let`-bound too.
- It covers `wrap` types, one-constructor ADTs and existentials, which are half the
  census, as well as tuples. Records have no pattern (spec §3), so not records.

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
  `match` exhaustiveness uses (§5.5), as for generator patterns (§5.10). Tuple, `wrap`
  and constructor-with-fields patterns of a one-constructor type are accepted,
  nested too. `Just x` is not.
- Each name is bound at most once across all of a lambda's parameters.
- The match cannot fail and runs no user code, so when it runs is not observable, and
  partial application needs no rule.

## 8. Error messages

- **A pattern that can fail**, at the pattern:
  `a lambda parameter pattern must always match, and this one does not match \`Nothing\`.
  Take a name and match on it in the body`.
- **The tuple-slot condition (§4)**, at the lambda:
  `this lambda takes 2 parameters, but 'list_map' calls it with one 2-tuple. To unpack the
  tuple, write a tuple pattern: \((_, n)) -> …`. The other messages stage 0a added (an
  unresolved or non-tuple slot, a named function, a constructor callee) give the same
  pattern; they are listed in spec §5.3. When one slot of the rejected lambda is itself a
  pattern, as in `\ (x, (a, b)) -> …`, the rewrites print it as written, `\((x, (a, b))) -> …`
  and `\x -> \((a, b)) -> …`: there is a printer for syntactically irrefutable patterns only
  (§15). A slot it cannot print makes both rewrites a skeleton, `\((…, …)) -> …`. A named function the hint calls by its short name must be bound in the module; an
  imported one is called `f`, "where `f` is this argument".
- **The reverse slip**, at the lambda: `list_fold(\ ((acc, x)) -> acc + x, …)` reads `this
  lambda takes one 2-tuple, but 'list_fold' calls it with 2 arguments. To take them as
  parameters, drop the inner parentheses: \(acc, x) -> …`. It needs one slot, a tuple pattern
  of `k` elements, a callee slot of `k` declared arrows and a first parameter resolved to
  neither a tuple nor a variable, so `\ ((a, b)) -> \ c -> …` at `(Int, Int) -> Int -> Int`
  still passes. The rewrite is printed when every element prints (§15), nested tuples
  included. A declared type
  gets the same message.
- **A name bound twice across slots**: `parameter \`a\` is declared more than once; rename
  one, or use \`_\` for the one you do not read`. Inside one slot, `\((a, a)) -> a`, it is the
  pattern's error, `\`a\` is bound more than once in this pattern; …`, at the repeat.
- **`once` or `local` on a pattern slot**: `\`once\` applies to a parameter name, not to a
  pattern`; `\`local\` cannot be written on a lambda parameter: the promise is checked only on a
  declared function's parameters, so on a lambda nobody would hold the body to it`.
- **A keyword in a slot**: `Expected parameter name, but 'match' is a reserved keyword`.
- **A capitalised shorthand**: `\`Ok\` is not a parameter name: a parameter name starts with a
  lowercase letter or \`_\`. Rename it, or, for a constructor pattern, write \`\(Ok)\``.
- **A bare capitalised name in a slot** gets a rename suffix, `If \`Make\` is meant as a
  parameter name, rename it: a parameter name starts with a lowercase letter or \`_\``, after:
  `\`Make\` is not a constructor` (bound, not a constructor), `Unknown constructor: Acc`, or
  `\`Just\` takes 1 field, but this pattern gives it 0`. The first and last hold in every
  pattern position, without the suffix.
- **A pattern over a linear type** names the slot: `this lambda's pattern parameter has type
  \`(main.File, Int)\`, which contains the linear type`, and `consuming this lambda's pattern
  parameter is not yet supported`. An annotation that disagrees with the slot reads `type
  annotation mismatch for this lambda's pattern parameter`. No message shows `$lp_`.

## 9. Later: lambda-case

Four sites in §1 are two-arm matches on `Maybe`. A lambda whose body is a `match` on its
only parameter (Haskell's `\case`, OCaml's `function`, Scala's `{ case … }`) would cover
those, including patterns that can fail. It is orthogonal to A and can be designed on its
own.

## 10. Compatibility and migration

- The pattern forms are parse errors today, and a bare identifier keeps its meaning, so no
  program that compiles today parses differently.
- The §8 diagnostic rejects programs that used to compile: those meeting §4 as widened in
  stage 0a, so also a lambda whose slot is not a tuple or not yet resolved, and a bare
  function name of arity ≥ 2 (`list_map(add, xs)`). Each such program aborts when the
  argument is applied. A program that compiled and does not abort is rejected when:
  - the lambda is never applied (for example, `list_map` over an empty list), or
  - a callee lets the lambda escape unapplied, as in §4.
- Migration is optional. The 26 workaround sites in §1 can move in the landing PR, or
  later.

## 11. Tests

- Parser: a pattern parameter, mixed with names, annotated, nested. A mode on a pattern
  parameter is rejected. `\(Ok)` is a constructor pattern (§14). `fn f((a, b))` still fails to
  parse. Fixtures `parse_error/lambda_pattern_once`, `lambda_pattern_local`,
  `lambda_keyword_slot`, `param_upper_lambda_shorthand`; slot decoding in
  `tests/stdlib/compiler/test_parser.spr`.
- Type errors: `lambda_pattern_refutable`, `lambda_pattern_refutable_let`,
  `lambda_pattern_nullary`; a name bound twice across slots, `lambda_pattern_dup` and
  `lambda_pattern_dup_mixed`; `lambda_pattern_not_ctor`, `lambda_pattern_unknown_ctor`,
  `lambda_pattern_ctor_no_fields` and `pattern_not_ctor_match`. The §8 diagnostic for
  `list_map` over pairs is covered by the `lambda_pair_slot*`, `lambda_triple_slot`,
  `lambda_tuple_*` and `fn_tuple_hint_*` fixtures. A fold with a pair accumulator is not
  rejected.
- Linear: `lambda_pattern_linear_param` and `lambda_pattern_linear_contained` name the
  pattern, not the binder.
- Lint: `multi-line-lambda-arg` does not fire on a one-line pattern lambda
  (`tests/stdlib/compiler/test_lint_rules.spr`).
- Run: `run/lambda_pattern_tuple`, `lambda_pattern_adt` (one-constructor type, `wrap`,
  existential) and `lambda_pattern_let_bound`.
- IR parity: `tests/ir_parity/pattern_slots.spr` against its workaround (`just
  test-ir-parity`).

## 12. Spec and docs

- Spec §5.3: the parameter grammar, the binder rule for a bare identifier, the
  always-match rule and the §8 diagnostic. §5.3's sentence "a parameter is not a
  pattern" becomes "a bare identifier parameter is a binder".
- `formal/spec-snapshot/spec-5.1-5.4-decls-exprs.md` copies §5.3; update it alongside.
  The Lean model has patterns and `match` (`PatOk`, `HasType.matchE`), and its lambda takes
  one name parameter (`docs/lean-model-v0.md`). Under A'' a pattern slot is a parse-time
  desugar to `let`, which the model already checks, so the model needs no new form; only the
  snapshot moves.
- `docs/idiomatic-sprout.md` §"Rules that surprise newcomers": replace the workaround
  with the new form.

## 13. Decision record (2026-12-26)

**New evidence.** The largest downstream game has about 211 single-parameter tuple workaround
lambdas, about 22 fold steps that destructure their second parameter, about 5 `let`-bound ones
and 4–6 refutable one-arm sites. AoC 2026 has 8, 3 of them `let`-bound. Defects found in the
built diagnostic, each reproduced:
- `list_map(add(_, _), pairs)` suggests `let ($ph_0, $ph_1) = p`: a synthesized name leaks.
- `list_map(\ (a, b) -> a + b, [1, 2, 3])` and `list_map(add, [1, 2, 3])` compile, then abort.
- `let go = \ps -> list_map(\ (a, b) -> a + b, ps)` reports only `Int vs (Int, Int)` at
  the call to `go`: the slot was unresolved when the lambda was checked.

**Stage 0, shared by every option (its own PR).**
- ~~Hole lambdas: say "this partial application has n holes"; print no `let` line.~~ Landed (0a).
- ~~Widen the k = 1 rejection to `n >= 2`, whether or not the slot has resolved; the tuple hint
  only when it is a known n-tuple. Not for constructor callees, unless the slot's result is
  rigid: a constructor stores its argument, and `Box(\ (x, y) -> x + y)` then `f(1, 2)` runs
  correctly. The non-tuple message names both ways out: `\x -> \y -> …`, or bind the lambda
  with `let` first.~~ Landed (0a); spec §5.3. The `let` way out is false; §16 drops it.
- ~~The same check for a bare function name of declared arity ≥ 2 in a k = 1 slot.~~ Landed (0a).
- ~~Stage 0b: a unifier hint for an n-arrow function against a one-arrow function over an
  n-tuple, only when the parameters unify pairwise with the elements; and the tuple arm at
  `typecheck_let_rhs` / `typecheck_fn_body`, where the expected type is written.~~ Landed (0b)
  as a call-level retry: the hint is given when the call type-checks with that argument adapted;
  the unifier alone never sees the pair in `list_map(g, pairs)`.
- ~~Fixtures: alias as the slot's result; one per name-taking message.~~ Landed (0a).

**A'' — recommended.** Option A, defined as a desugar:
- ~~Slot grammar: `pattern [: [borrowing|consuming] Type]`, parsed by `parse_pattern`. A
  variable or `_` stays an `ast.Param` (`once` only there; `local` is rejected on every
  lambda parameter today). Any other pattern becomes a parameter `$lp_i` plus
  `let pat = $lp_i in body`, so irrefutability, linearity, borrowing and effects come from
  `let`, and the tree equals today's workaround.~~ Landed; spec §5.3. `local` stays rejected on
  every lambda parameter: at parse on a pattern, at check on a name.
- ~~`$lp_i` stays one plain named `ast.Param`, and a lambda's `TLambda` parameter count stays its
  source arity: later passes read lambda parameters by name and count.~~ Landed.
- ~~`ast.lambda_slots` decodes the written slots and body for infer (a `LambdaParam` match
  source for the refutable-pattern message; the cross-slot duplicate check), lint
  (`multi-line-lambda-arg` judges the decoded body) and the stage 0 hint. `linear_check` gets
  a `LamPattern` origin. Messages say "this lambda's pattern parameter"; there is a printer
  for syntactically irrefutable patterns only (§15).~~ Landed. `linear_check` tells a pattern slot by `ast.is_lambda_pattern_param`, not
  by an origin.
- ~~Gates: no `$` in any expected diagnostic; a paired fixture whose IR matches the workaround
  modulo binder names.~~ Landed. The negative-diagnostic runner fails any output containing
  `$lp_`; `just test-ir-parity` (`scripts/ir_parity.sh`, `tests/ir_parity/`) requires a pattern
  slot's IR to equal its workaround's, modulo the parameter name and an overflow message's
  column.
- ~~Open sub-decision, §14: what a bare capitalized identifier in a slot means.~~ Decided, §14.
- ~~Canonical spelling is the formatter's: `\ ((a, b)) -> …`.~~ Landed.

**Rejected.**
- **B (untupling).** The same text has different arities by context, and whether it is
  accepted depends on inference order. It covers tuples only, not fold steps or ADTs.
- **A+B.** B's flaws, plus two spellings for one job.
- **C (stage 0 only), D (plus `fst`/`snd`).** They break nothing but leave about 180 sites
  with the workaround. `fst`/`snd` stays a separate entry.
- **`tupled`/`uncurry`.** An unmeasured call per element, and pairs only.
- **Lambda-match (unary or n-ary).** It duplicates `\x -> match x with` and gains about 5
  characters on tuples. Its only unique coverage is 4–6 refutable sites; revisit on evidence.
- **G (redefine `\(a, b)`).** About 2,200 edits, and lambda parameters would stop mirroring
  `fn f(a, b)` and calls.

**Consequences of A''.**
- The first guess `\ (a, b)` is still wrong; after stage 0 it is a compile error at the lambda
  in argument position, and a hinted mismatch elsewhere.
- One pair means doubled parentheses.
- `fn` parameters stay name-only until a follow-up gives them the same slot grammar.
- A third synthesized prefix; two earlier ones leaked, hence the gates.
- Arity-carrying function types (BACKLOG "Package C-a") remain the full fix for the abort;
  stage 0 covers the k = 1 half.

## 14. Capitalized names in parameter positions

**Context.** Patterns in `match`, `let`, `where` and `<-` are lexical: a capitalized head is a
constructor. Parameter lists bind any identifier (spec §5.3), and handle-branch parameters
reject capitals. Under A'' a lambda slot is a pattern, so `\(Nothing) -> 0` must mean one
thing. Census, all eight repos: capitalized parameters appear only in six test sites, and
dotted ones nowhere.

**Decision (2026-12-27): lowercase parameter names, staged.**
  - ~~PR 1.5 rejects only. `expected_lower_name` runs `expected_ident` (keeping the keyword
    message), then rejects a capitalized last component, then a dot. It is used by
    `parse_param`, the lambda shorthand and handle-branch parameters: `fn`, `extern fn`,
    class and effect signatures, instance methods, lambdas, handlers. The message names both
    fixes: a lowercase name, or `x: Type`. A dotted lowercase binder is rejected in
    `parse_ident_pattern` too, for every pattern position.~~ Landed; spec §5.3, §5.5. `x: Type` is
    offered only for a name alone in a slot that takes an annotation: not after `:`, not in a
    bare lambda `\Ok ->`, not in a handler branch.
  - ~~PR 2: a slot is `parse_pattern`, so a capitalized head is a constructor pattern;
    `\Ok -> e` is a parse error naming `\(Ok)`. A constructor pattern requires the `@ctor:`
    marker ("`N` is not a constructor"). The slot hint covers an unknown name, a
    non-constructor value and a constructor written without its fields.~~ Landed; spec §5.3,
    §5.5.

**Rejected.**
- *Lambda slots only*: `\Ok` (binder) and `\(Ok)` (pattern) differ; a capitalized `fn`
  parameter captures a constructor pattern's head in its scope (`qualify_pattern`); the
  body-less signature forms need a name rule anyway.
- *Strict slots*: a slot would be a pattern with one exception, in spec, parser and model.
- *Binder plus warning*: `\(Nothing) -> 0` compiles; `(p)` would differ from `p` in this one
  position; there is no warning channel.
- *Error on collision, resolution*: meaning depends on imports, and three check paths never
  resolve (`docs/prelude-name-identity-v0.md`). Resolution can re-read a binder silently;
  Rust patched the same rule with the deny lint `bindings_with_variant_name` and E0530.
- *No change*: a nullary constructor cannot be written at slot top, and `\(Nothing)` binds.

**Consequences.**
- Rejects programs: six test sites become rejection fixtures; downstream re-checked on each
  repo's `origin/master` before each PR merges.
- No accepted program is re-read: 1.5 only rejects, and by 2 every accepted slot is a
  lowercase name or `_`.
- `N`, `A` as parameter names go; local `let N = 5` is already rejected.
- Spec: §5.3's shadowing paragraph, the handle sentence, and the two local-binder sentences
  in §3.1 change; the Lean snapshot follows. `tree-sitter-sprout` drifts until updated.
- The `@ctor:` drop in `bind_local_scheme` stays, defensive. Its removal rests on two premises,
  each needing a test: no capitalized parameter, and no lowercase constructor declaration
  (`parse_type_constructor_def` has no case check).
- Top-level `fn` and `let` names, and capitalized `extern fn` names, stay; the `@ctor:` check
  in PR 2 stops them acting as constructor patterns.

## 15. Arity hints for a lambda with a pattern slot

**Context.** Stage 0 rejects an n-parameter lambda at a slot that passes one argument and offers
rewrites that list the slots: `\((x, y)) -> …` and `\x -> \y -> …`. A pattern slot has no name
of its own (`$lp_i` must never print). Printing it as `_` lost the binders it names
(`\(x, (a, b))` became `\((x, _)) -> …`). Leaving the rewrites out left, in two arms, only "if
X only stores it, bind the lambda with let first", which for a callee that applies the argument
compiles into the abort of §1 (§16 drops the clause).

**Decision (2026-12-27).** One printer for syntactically irrefutable patterns.
- `pattern_text` in `ast.sprout`, beside `pattern_irrefutable`: a name, `_`, `()`, and tuples of
  those print as written; any other pattern (constructor, literal, list) prints nothing.
  Constructors are left out because their names arrive bundler-qualified and an alias spelling
  cannot be recovered.
- `slot_texts(params, body)`, also in `ast.sprout`: each slot's text through `lambda_slots`; a
  name slot whose name is a `$lp_` or `$ph_` name yields nothing.
- When every slot prints: the tuple rewrite `\((x, (a, b))) -> …` and the curried rewrite
  `\x -> \((a, b)) -> …`. Otherwise the same lead-in with a skeleton, `\((…, …)) -> …` and
  `\(…) -> \(…) -> …`, valid for names and patterns alike.
- The reverse-slip message (`\((acc, x))` at two arguments) uses the same printer, so
  `\((acc, (a, b)))` gets `\(acc, (a, b)) -> …`.
- No message builder outside the hole arms reads `ast.param_names`. The decode runs only in the
  arm that rejects.

**Rejected.**
- *Omit the rewrites* (A): the store clause is then the only advice in two arms.
- *Words only* (C): never concrete for the common tuple slot, and keeps two partial printers.
- *Placeholders* `\((x, (…))) -> …`: never valid code; `…` already means "your body".
- *Constructor patterns too*: bundled names, nested-argument parentheses, `Cons` for list
  sugar; an uncounted population. Extend `pattern_text` when one is counted.
- *Keep the written slot text in the AST, or slice the source*: an AST arity change at 68
  `Param(` sites and an unmeasured per-lambda cost; infer has no source text and `SourcePos`
  has no end.

**Consequences.**
- A printed tuple rewrite can fail to type-check when a slot's pattern does not fit the
  element type (`\(x, (a, b))` at `(Int, Int) -> Int`), as the curried hint already prints too
  many arrows for a slot of fewer. A fixture pins the message the applied rewrite then gets.
- Annotations and modes are not reprinted, as for name slots.
- A `.fixed.spr` does not test a printed hint; a unit test parses the printed text back.
- The store clause leads to the abort for name slots too; §16 drops it.
- Prior art: rustc prints `_` for a tuple-pattern closure argument in the same suggestion;
  GHC prints the lambda and offers no rewrite. Neither does what is proposed here.

## 16. The "bind the lambda with let first" clause

Context. Stage 0's arity hints end, for an unresolved or non-tuple slot, with "if X only stores
it, bind the lambda with let first". Following it compiles and aborts whenever the callee
applies the function: `let f = \ (x, y) -> x + y in list_map(f, [1, 2, 3])`. All six `.err`
files that pin the clause name `list_map`, whose slot is `local` (§5.8 forbids storing it), so
the clause is never true there. It is also false at non-local callees that apply: `map`,
`rcompose`, `pipe_apply` all abort the same way. A callee can apply a one-arrow parameter to
one argument only (a written result variable is rigid, §7 rule 15; an inferred slot applied to
two would have two arrows), so `\a -> \b -> …` is right for every callee; an n-parameter
function is right only when the callee never applies it and code outside applies it to all n.
`keep(\a -> \b -> a * b)` applied as `h(3)(4)` runs today.

The run-time message has the mirror fault. `sprout_closure_arity_check` says "if it returns a
function, apply the rest in a separate call" in both directions. For a missing argument that is
the wrong fix, and for a surplus it is wrong when the call sits inside a library function the
user cannot edit: `list_fold(\acc -> \x -> acc + x, 0, xs)` aborts with "expects 1 arguments,
got 2" inside `list_fold`.

Options, in their improved forms:
- **Drop the clause, state the rule's limit, fix the run-time text. Decision 2026-12-28: chosen.**
  Both builders lose the clause (`named_arity_slot_msg` loses its dead `rigid` parameter). The
  curried hint gains "which takes one argument per call". Spec §5.3 replaces its three mentions
  with the condition above and says a function value reached any other way keeps the run-time
  check. The run-time message keeps its prefix and names both fixes per direction: fewer
  arguments — fix the call (pass all, or fill the rest with `_`) or the function (`\a -> \b ->
  …`, or a tuple pattern); more — today's call fix, or the function (`\ (a, b) -> …`). Buffer
  grows from 224 bytes; `closure-arity-smoke` greps each direction. A run fixture pins
  `keep(\a -> \b -> …)` applied as `h(3)(4)`, not the let route, which arity-aware types would
  reject.
- **The same without the run-time change, which follows as its own PR.** Same compile side; the
  let route still ends in a wrong-way message until then.
- **Drop the clause only.** No bad advice; the spec says nothing on what still works.
- **Keep the clause at non-`local` slots.** Fails at `map`, `rcompose`, `pipe_apply`; a type
  cannot tell a storing callee from a decorator (`fn logged(f: a -> b) -> a -> b = \x -> f(x)`).
- **Also reject a let-bound n-parameter lambda at a `local` slot.** A second, name-keyed arity
  channel; one already leaked (`bind_local_scheme`); an alias bypasses it; misses `map`.
- **Reword the clause.** Still unsatisfiable at every pinned site.
- **Read the callee's body.** Duplicates `local`; contradicts §5.3's declared-type rule; a body
  edit would break callers.
- **Arity-aware types or generic apply.** The root fixes (BACKLOG); too large here. The chosen
  text stays right under both.

Consequences: a written lambda at a storing callee gets no in-message escape except the curried
form, so that callee's later calls become `f(a)(b)`. A let-bound n-parameter lambda passed to an
applying callee still aborts; only arity-aware types make that a compile error. A callee that
only stores a function can type the slot as a bare variable (`fn keep(f: a) -> a`), which the
rule does not check.
