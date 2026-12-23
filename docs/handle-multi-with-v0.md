# Several `with` clauses on one `handle` (v0)

Status: **proposal, shelved** (2026-12-23). Not designed past this sketch; nothing is implemented.
BACKLOG: "Several `with` clauses on one `handle`". The spec (§5.5a) is normative; this doc is not.

## 1. Problem

A `handle` covers one effect (spec §5.5a: `"handle" PostfixExpr "with" QUName …`). Two effects
need nested handles, and the operand of the outer one must be parenthesised:

```sprout
handle
  (handle check(250) with Log
   | log(msg) -> print("audit: " ++ msg))
with Config
| limit() -> 100
```

Each further effect adds a level and a pair of parentheses. The natural guess, `with Log, Config`,
is a parse error that does not say why: ``Expected a branch of `handle` … `| operation(parameter,
…) -> expression` ``.

## 2. Goals and non-goals

Goals: handle several effects around one expression without nesting; keep each effect's branches
grouped under it; no change to typing or codegen.

Non-goals: reusable handler functions over an open row (`fn print_logs(work: … !{Log, e})`). Spec
§5.5a ("Three errors") rejects a `handle … with L` whose operand's row holds an effect variable
that counts as rigid, one the enclosing signature names or generalisation would quantify, so a
caller's `L` cannot be caught by mistake. Lifting that is a type-system change:
`docs/effect-handlers-v0.md` §11, "Composable handler functions".

## 3. Prior art

Checked 2026-12-23 against each project's own docs or source.

| Language | Several effects around one computation | Source |
|---|---|---|
| Effekt | `try { … } with State { … } with raise { … }`: "a try block, followed by one or more handlers, starting with `with`". One `TryHandle(prog, handlers: List[Handler])` node holds all clauses: siblings, not nested trys | effekt-lang.org/tour/effects; `examples/pos/multieffects.effekt`; `effekt/source/Tree.scala` |
| Koka | One effect per `handler`; stack `with` statements: `with pstate(init)` / `with raise-maybe` / `no-odds()`. `with f(…) <body>` is `f(…, fn(){ <body> })`, so the first `with` is outermost | koka-lang/koka `doc/spec/tour.kk.md` §With Statements, §Combining Handlers; `spec.kk.md` §Handler Expressions |
| OCaml 5 | One `effc` matches several effects, `\| _ -> None` forwards the rest; handlers also nest. A library, not syntax, with no effect safety | ocaml.org/manual/5.2/effects.html §24.1, §24.3, §24.5 |
| Unison | `handle e with h`, where `e : {A} T` and `h : Request A T -> R`: a handler for one ability, as documented | unison-lang.org language reference, "Abilities and ability handlers" |

Koka also lets a handler be an ordinary function with an open row
(`emit-console : (action : () -> <emit,console|e> a) -> <console|e> a`). It accepts duplicate
labels (`<raise,raise>`, the outer one handled) and has `mask<l>` to skip the innermost handler.
That is the machinery the non-goal above would need.

Not settled by these sources: whether an Effekt clause's body can perform an effect that a
sibling clause of the same `try` handles. The proposal below does not depend on it.

## 4. Proposal

```
HandleExpr   ::= "handle" PostfixExpr HandleClause+
HandleClause ::= "with" QUName NEWLINE HandleBranch+
```

```sprout
handle check(250)
with Log
| log(msg) -> print("audit: " ++ msg)
with Config
| limit() -> 100
```

Meaning, by desugaring: the first clause is innermost.

```
handle e with L1 B1 with L2 B2   ≡   handle (handle e with L1 B1) with L2 B2
```

- Typing, linearity and codegen see the nested form; no typing rule is added.
- Spec §5.5a: "a branch runs with the handlers that were active outside its `handle`". So a
  branch of `L1` that performs `L2` reaches the `L2` clause, and a branch of `L2` cannot reach
  `L1`. Repeating a label is legal for the same reason: a branch of the inner `with L` that
  performs `L` reaches the outer one. A repeat that no inner branch feeds is already rejected,
  since the outer handle's operand then lacks `L`.
- `with Log, Config` keeps failing, with a message naming the new form.

**Error messages.** §5.5a reports its three errors "at the `handle`", and every desugared level
would share the one written `handle`'s position. Each message must name its clause (`with Config`)
and its position, and must not call the inner levels "the operand": the user wrote one operand.
Branch errors already name the branch.

## 5. Open questions

1. Order. "First clause innermost" lets earlier clauses use later ones, and matches the reading
   "handle `e` with `L1`, then with `L2`". Koka's stacked `with` runs the other way. Settle it
   with a fixture where one clause's branch performs another clause's label.
2. Layout. The layout pass, not only the parser, changes: in `stdlib/compiler/layout.sprout`,
   `FHandle` waits for one `with` and `OpenHandleLabel` opens one branch block. A later `with`
   must close the current block and open the next. The hard case is a last branch whose body is
   a multi-line `match … with` (or a nested `handle`): its `|` arms and the next clause's `with`
   must attach by the same rule. The formatter (`stdlib/compiler/formatter.sprout`) and
   `tree-sitter-sprout/grammar.js` must follow it.
3. Record update. `handle p with (x = 1) with Gfx` is already a parse error that asks for
   parentheses (§5.5a); a second `with` must not change that.

## 6. Work if unshelved

Spec §5.5a grammar, the desugaring rule and the error positions; the layout pass and parser, with
layout tests for a trailing multi-line `match`; parse-error tests; a `run/` fixture with two
labels where a branch performs the other label; a `run/` fixture with a repeated label;
`type_error/` fixtures for each §5.5a error naming its clause; formatter round-trip; the
tree-sitter grammar; the README "Effects you define" section if it uses two effects.
