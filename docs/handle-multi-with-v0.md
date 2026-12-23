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
§5.5a rejects a `handle … with L` whose operand performs a row variable, so a caller's `L` cannot
be caught by mistake. Lifting that is a type-system change: `docs/effect-handlers-v0.md` §11,
"Composable handler functions".

## 3. Prior art

Checked 2026-12-23 against each project's own docs or source.

| Language | Several effects around one computation | Source |
|---|---|---|
| Effekt | `try { … } with State { … } with raise { … }`: "a try block, followed by one or more handlers, starting with `with`" | effekt-lang.org/tour/effects; `examples/pos/multieffects.effekt` |
| Koka | One effect per `handler`; stack `with` statements: `with pstate(init)` / `with raise-maybe` / `no-odds()`. `with f(…) <body>` is `f(…, fn(){ <body> })` | koka-lang/koka `doc/spec/tour.kk.md` §With Statements, §Combining Handlers; `spec.kk.md` §Handler Expressions |
| OCaml 5 | One `effc` matches several effects, `\| _ -> None` forwards the rest; handlers also nest. A library, not syntax, with no effect safety | ocaml.org/manual/5.2/effects.html §24.1, §24.3, §24.5 |
| Unison | Not checked (docs page returned 404) | — |

Koka also lets a handler be an ordinary function with an open row
(`emit-console : (action : () -> <emit,console|e> a) -> <console|e> a`). It accepts duplicate
labels (`<raise,raise>`, the outer one handled) and has `mask<l>` to skip the innermost handler.
That is the machinery a non-goal above would need.

Not checked: whether Effekt's clauses nest or sit side by side.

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

Meaning, by desugaring in the parser: the first clause is innermost.

```
handle e with L1 B1 with L2 B2   ≡   handle (handle e with L1 B1) with L2 B2
```

- Typing, linearity and codegen see only the nested form, so the change adds no rule.
- One label twice in one `handle` is an error: the inner clause would catch every operation and
  the outer one would be dead.
- `with Log, Config` keeps failing, with a message naming the new form.

## 5. Open questions

1. Order. "First clause innermost" reads as "handle `e` with `L1`, then with `L2`". Koka's stacked
   `with` statements read the other way: the first one is outermost. The order is visible when a
   branch of one clause performs another clause's label. Settle it with a fixture.
2. Layout. A `with` after the branches must end the previous clause's last branch. The formatter
   (`stdlib/compiler/formatter.sprout`) and `tree-sitter-sprout/grammar.js` need the same rule.
3. Record update. `handle p with (x = 1) with Gfx` is already a parse error that asks for
   parentheses (§5.5a); a second `with` must not change that.

## 6. Work if unshelved

Spec §5.5a grammar and the desugaring rule; parser and parse-error tests; a `run/` fixture with
two labels where a branch performs the other label; a `type_error/` fixture for a repeated label;
formatter round-trip; the tree-sitter grammar; the README "Effects you define" section if it uses
two effects.
