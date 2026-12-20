# Effect handlers (v0)

Status: **landed** (§10, S0 to S7). Drafted 2026-11-29 from sprout-lang#927. Supersedes §1–10 of
`docs/effect-system-handlers-draft.md`; that draft's §11 (the abortive `exn` effect) stays where it
is and is out of scope here. The spec (§5.5a, §8.7) is normative; this doc is the rationale, and
§11 lists what is still open.

**Runtime addition** (§8): five runtime functions over a per-task handler list (AGENTS.md
"Builtin vs Stdlib" 4–6).

## 1. Problem

Sprout has no way to give a call tree shared context without passing it by hand. Two consumers
need one.

**An immediate-mode library.** A graphics layer of the kind games use: a couple of hundred
functions, all `!{IO}`, none taking a context argument, called from thousands of sites. When such
a layer wraps a C library, its state (shader, blend, depth, target, batch) lives in C. Written in
Sprout, the state has nowhere to go: Sprout has no module-level mutable state, and a context
argument would change every call site. A `Gfx` effect handled around the frame loop keeps the call
sites, shows in types which functions touch the state, and lets a test install a recording handler
to check draw code with no GPU. It is the running example below.

**`Test`.** The draft's case: `assert_*` calls that do not thread a `TestState`. It is weaker than
when the draft was written — `run_suite` with `check_*` values (`stdlib/test.sprout`) already
removed the threading for pure checks. It still helps tests whose assertions sit inside effectful
code, and it is the smallest end-to-end test of the machinery.

What this case needs that the draft does not give:

1. **Ops that return values.** The draft fixes the continuation at `Unit -> Unit` (its §4.2).
   Graphics calls return `Shader`, `Texture`, `Bool`.
2. **Multi-label rows** such as `!{IO, Gfx}`. Draw code also does IO. The draft contradicts itself
   here: its goal 4 and §4.4 put rows in phase 1, its §9 puts them in phase 3.
3. **An effect variable bound to a row.** Draw code calls `list_fold`, `list_each` and
   `range_each` with lambdas that draw. If `!{e}` cannot bind `{IO, Gfx}`, every such call is
   rejected. `Test` needs the same: `list_each(\x -> expect_eq(...), xs)`.
4. **A cheap perform.** A frame makes a few thousand draws.

The draft also has a soundness gap. Its codegen (§6) treats `k()` as "return from the branch",
which holds only if every branch calls `k` exactly once, as its last action. Nothing enforces
that: a branch that calls `k()` and then prints would print before the rest of the handled code
runs, and a branch that never calls `k` resumes anyway.

## 2. Goals and non-goals

Goals:

1. `effect` declarations whose operations take and return values.
2. A `handle` expression that installs a handler for one label around an expression.
3. Implicit perform: calling an operation by name performs it.
4. Effect rows: an annotation names a set of labels, `!{IO, Gfx}`.
5. A singleton effect variable `!{e}` may be bound to a row, so existing `!{e}` combinators work
   unchanged with handled effects.
6. A perform allocates nothing in the mechanism: one runtime lookup and one indirect call, plus a
   save and restore when the branch's row holds anything but `IO` — a handled label or an effect
   variable (§7).
7. An unhandled label is a compile error. S2 closes every channel §6.5 lists before any perform
   can run; a perform's run-time check stays as a guard that makes a channel the census missed fail
   loudly.

Non-goals:

1. Continuations that a branch keeps, calls late, or calls more than once (generators, async,
   backtracking). The syntax leaves room for them (§4.2).
2. Abortive handlers (`exn`). See the draft's §11.
3. Open rows in a signature, `!{IO, e}`. Inference may reach one internally (§6.1). The cost is
   that handler functions do not compose (§6.3).
4. More than one effect variable per signature (spec §7 rule 9 keeps its singleton limit).
5. Effects with type parameters, polymorphic operations, and operations with type-class
   constraints. A polymorphic wrapper function covers the last, as in the draft's §4.1.
6. Linear types and parameter modes (`local`, `once`, `borrowing`, `consuming`) on operations.
7. Partial handlers (§11).
8. Removing the `TestState` API.

## 3. Prior art

Checked 2026-11-29 against each language's manual, book or compiler source.

| | Koka | Effekt | OCaml 5 | Unison |
|---|---|---|---|---|
| Effects in types | Rows with a tail variable, `<exn,div\|e>` | Effect sets; higher-order functions name none | No: an unhandled effect raises `Effect.Unhandled` at run time | Ability sets, `{IO, Exception}` |
| Higher-order polymorphism | Row variable: `map : (xs : list<a>, f : (a) -> e b) -> e list<b>` | "Contextual": a block argument carries its effects, the signature says nothing | n/a | Ability variable: `List.map : (a ->{𝕖} b) -> [a] ->{𝕖} [b]` |
| Handler binding | An evidence vector passed down to each call site selects the handler; the current vector sits in the runtime context, `kk_context_t` | Lexical: an op goes to "the lexically nearest handler", as a capability | A handler runs its computation on a new fiber | An "enclosing `handle` expression" provides the ability |
| General resume | `ctl` clause binds `resume`, zero or more times | `resume` in `def op(x) = …` | Continuation used exactly once, else `Continuation_already_resumed` | A handler may call the continuation zero, one or many times |
| Handler syntax | `handle`, `handler` (both reserved) | `try { … } with Eff { … }` | `match … with effect E, k ->` (since 5.3) | `handle e with h` |

Notes that apply to one language:

- **Koka's `fun` clause** is tail-resumptive: Koka "calls it directly as a regular function", with
  no stack capture. A `ctl` clause is the general form.
- **Koka's rows admit duplicate labels** (Leijen, "Koka: Programming with Row-polymorphic Effect
  Types", abstract). Sprout's rows are sets, so a label arriving through an effect variable and the
  same label performed directly cannot be told apart; §6.3 rejects the case instead.
- **Effekt** keeps functions second-class by default, so a capability cannot escape its handler;
  a boxed function records the capabilities it captures in its type.

Where Sprout lands:

- **Ops are Koka's `fun` clauses only.** A branch is called as a function and its value is the
  result (§4.2). That is the case Koka itself compiles without capturing a stack.
- **Rows with a single variable**, like Koka and Unison, because Sprout already has `!{e}` on
  `list_each`, `range_each` and `list_fold`. Effekt's contextual polymorphism would drop those
  variables from the prelude, a larger change than this one.
- **Dynamic binding through runtime context, as Koka does**: the current handlers belong to the
  running task (§7), so no function's calling convention changes.
- **Static effect safety, as Koka, Effekt and Unison have** and OCaml does not. The variable
  exemption that would undo it closes first (§6.5).
- **`handle` as a reserved word**, as in Koka.

## 4. Syntax

### 4.1 Effect declarations

Layout form, as a `class` (spec §8.5):

```sprout
export effect Gfx
  fn shader_load(vs: String, fs: String) -> Shader
  fn shader_bind(s: Shader) -> Unit
  fn draw_cube(x: Double, y: Double, z: Double, size: Double, c: Color) -> Unit
```

```
EffectDecl ::= ["export"] "effect" UName NEWLINE INDENT EffectOp+ DEDENT
EffectOp   ::= "fn" LName "(" Params ")" "->" TypeExpr
```

Named parameters fix each operation's arity even when its result is an arrow. An operation has no
effect annotation; its effect is the declaring label. The declaration adds each operation to the
term environment as a function with effect `!{Gfx}`. `export effect` exports the label and all its
operations. A label is module-qualified and imported as a type is (`import render.gfx as gfx`, then
`!{gfx.Gfx}` and `gfx.draw_cube`). No brace form: the class brace form is deprecated (spec §8.5).

An operation is a top-level name of its module, as a function is. Two effects in one module that
declare the same operation, or an operation and a function of one name, are a duplicate
declaration under spec §5's existing rule, reported at the second. An operation named like a
prelude function shadows it within the module as any top-level declaration does (spec §3.1); the
module's other code reaches the prelude one as `prelude.name`.

### 4.2 Handle expressions

```sprout
handle frame() with gfx.Gfx
| shader_load(vs, fs) -> wgpu_shader(device, vs, fs)
| shader_bind(s) -> track_shader(state, s)
| draw_cube(x, y, z, size, c) -> push_cube(batch, x, y, z, size, c)
```

```
HandleExpr   ::= "handle" PostfixExpr "with" QUName NEWLINE HandleBranch+
HandleBranch ::= "|" LName "(" ((LName | "_") ("," (LName | "_"))*)? ")" "->" Expr
```

The operand is a postfix expression, as `try`'s is (`docs/try-propagate-v0.md` Q12): a
variable, a field access, a call or a parenthesised expression. Anything else — `match`, `if`,
`do`, `try`, another `handle`, an infix expression or a lambda — is parenthesised, and the error
says so; otherwise its own `with` and the handler's would compete. A record update
(`p with (x = 1)`, spec §5.6.4) is not a postfix expression either, so the first `with` after the
operand is always the handler's: `handle cfg with Gfx` handles `cfg`, and
`handle (p with (x = 1)) with Gfx` updates first. `with (` directly after the operand is rejected
with a message to parenthesise the update — the same reservation `try` makes
(spec §5.9.1). The label after `with` names
the effect, qualified as anywhere else. Branch names are that effect's operations, unqualified, so
two effects in different modules that both declare `log` never collide; in one module
§4.1 makes that a duplicate declaration. Branches follow the layout of `match` arms
(spec §2.1).

A branch's value is the operation's result. There is no `k`: in v0 the only legal use of a
continuation is "call it once, last", and that is what returning means. A later design with real
continuations adds a branch form that binds one (`| op(x) resume k -> …`); this form stays the
cheap one.

Every operation of the effect has exactly one branch. To handle two labels, nest two `handle`s.
The value of `handle e with …` is the value of `e`.

### 4.3 Perform

`draw_cube(…)` in a function whose row contains `Gfx` is a perform. No keyword. An operation used
as a value (`list_each(gfx.shader_bind, shaders)`) is a closure that performs when called.

## 5. Semantics

**Which handler runs.** A perform runs the innermost `handle` for its label that is active on the
running task when the perform executes. This is dynamic binding: it does not matter where a
lambda was created, only where it runs. So `list_each(\x -> draw_cube(…), xs)` draws through the
handler around the `list_each` call, and `run_tests(name, suite)` handles `suite` when `run_tests` does
`handle suite(()) with Test`.

**Evaluation.** A perform evaluates its arguments left to right, runs the branch, and continues
with the branch's value. A branch runs with the handlers that were active outside its `handle`: a
`Gfx` branch that performs `Gfx` reaches the next handler outward.

**Extent.** A `handle` is active from the start of `e` until `e` returns. A branch runs only inside
that extent, interleaved with `e` (§6.4).

**Tasks.** A spawned task starts with no active handlers. Every task combinator in
`stdlib/task.sprout` takes an `!{IO}` body — `task_spawn`, `task_fork`, `with_scope` (which runs
its body on the current task) and `with_timeout` (on a child task) — so a body that performs `Gfx`
does not type-check in any of them (§6.1), and no label crosses into a task.

**Handler state** lives in values the branches capture, usually a `Ref` created before the
`handle`. A graphics handler holds its pipeline cache and tracked state this way.

## 6. Typing

### 6.1 Rows

An effect is a set of labels and a set of effect variables. Pure is `{}`, `!{IO}` is `{IO}`,
`!{IO, Gfx}` is `{IO, Gfx}`, `!{e}` is the variable `e`. Order and repetition in the written form
do not matter; rendering, interface encoding and name mangling (`lowering.mangle_effects_suffix`)
use one canonical order, `IO` first and the rest by qualified name. A signature may write a closed
row or one variable (§6.6); inference may reach a mixed row, e.g. a lambda whose `do` block draws
and then calls `f: a -> Unit !{e}` has `{Gfx} ∪ e`, and
`tests/conformance/run/effect_one_variable_unpinned_ok.spr` already infers two variables in one
row.

**`IO` stops being the top effect.** A slot written `!{IO}` rejects a lambda that also draws. These
take concrete `!{IO}` callbacks and so reject drawing lambdas: the `mutvec_*` and `mutmatrix_*`
iterators, `when_ok`, `when_error`, `with_scope`, `with_timeout`, `logger_with_sink`,
`unsafe_pure`, and callbacks in `http_server` and `tui`. Making them polymorphic needs `!{IO, e}`,
which is non-goal 3.

### 6.2 Effect rules

Variables are **flexible** (introduced by instantiating a callee, or by inference) or **rigid** (a
declaration's own quantified variables, inside its body; §6.5). A flexible variable carries a
floor and a ceiling. Both are rows of labels and rigid variables; a ceiling may also be "any". A
substitution maps a flexible variable to another, an alias (§6.13); applying it resolves the
alias, and a row is resolved member by member.

**Directional meet**, `A` entering a slot `E` (an argument, a return, a stored field), after
substitution. If `E` holds more than one flexible variable, they are first bound to one fresh
flexible variable whose floor is the union of theirs and whose ceiling is the intersection; the
rules below then see at most one. This is symmetric, so the verdict does not depend on order. It is
also conservative: two variables with different ceilings become one with the tighter ceiling.

1. Each label of `A` not in `E` must go into a flexible variable of `E`: if `E` has one, `v`, the
   label joins `v`'s floor; if not, reject.
2. Each variable of `A` that is also in `E` is fine. For a variable `w` of `A` not in `E`: if `E`
   has a flexible variable `v`, a flexible `w` is aliased to it (`v` points to `w`), merging
   bounds, and a rigid `w` joins `v`'s floor. If `E` has no flexible variable, a flexible `w`'s ceiling becomes its ceiling
   ∩ `E` — `E`'s labels and rigid variables — and a rigid `w` is rejected.
3. Reject when any flexible variable's floor is not inside its ceiling.

Worked through `list_each`'s body with `e` rigid: `list_each_go(f, xs)` instantiates the callee's
variable as a flexible `v`; passing `f` puts `e` in `v`'s floor (rule 2); the body's row `v` then
enters the declared `{e}`, so `v`'s ceiling becomes `{e}` (rule 2), and floor `{e}` fits ceiling
`{e}` (rule 3). The same steps reject `io_apply` (§6.5): its body's row holds rigid `e`, and the
declared `{IO}` has no flexible variable and does not hold `e`.

An arrow parameter reverses the direction, as today (spec §7 rule 8).

**Exact meet** (an invariant position, spec §7 rule 8): `A` into `E` and `E` into `A`.

**Peer join** (`if`, `match`): a fresh flexible result variable; each branch enters it.

**A call's row** is the callee's row after substitution. At generalisation a flexible variable free
in the binding group's types is quantified if it is unbounded and occurs negatively (spec §7
rule 16); any other flexible variable resolves to one point of its bounds (§6.13 item 8). A
declaration's own row is what it writes, and an omitted row is pure; a
declaration with no return type, which cannot write one, has its row inferred (§6.13).

Rule 2's alias is equality, not a one-way edge. It is
conservative: labels that reach `v` from another argument reach `w` too. Passing a pure `k`,
already capped at `{}`, and a drawing `g` to
`fn twice(f: Unit -> Unit !{e}, g: Unit -> Unit !{e}) -> Unit !{e}` is rejected though it is
sound. It never accepts an unsound program; §11 records one-way edges.

With only `IO` these are today's rules: `{}` into `{IO}` passes; `{IO}` into `{}` rejects;
`w` into `{}` gives `w` a ceiling of `{}` (`record_upper`); `{IO}` into `v` gives `v` a floor of
`{IO}` (`record_lower`). They are not today's *code*: §6.7 lists the places that decline or
swallow a row and would change verdicts on a row once these rules apply. S1 keeps every verdict
and S3 applies the rules, with tests that fail before it.

### 6.3 `handle`

For `handle e with L` and its branches:

- **The check waits for the binding group's end.** The `handle`'s own row is a fresh flexible
  variable `u`, and the rest of this list is parked as an obligation, the way
  `unifier.park_bound_obligation` parks a bound. A declaration's obligations are taken with
  `take_handle_obligations` and solved in `unifier.solve_handles`. Four call sites reach it:
  `settle_group_effects`, once every member of a function group is inferred, under the group's
  final substitution, before it generalises (`docs/binding-group-inference-v0.md` §6; a function
  that is not mutually recursive is a group of one); `instance_method_checked`, for an instance
  method, which stays outside the threaded group (same doc §7); `typecheck_decl`, inline, for a
  top-level `let`; and `typecheck_question`, for a question. The solve below runs on each path
  over that path's obligations.
- **A group's obligations are solved together.** Each name is read as generalisation will read it
  at the end (`unifier.read_var`). A label and a rigid variable are themselves. A flexible variable
  free in a member's type after the group's substitution, with no ceiling and a pure floor, is
  quantified, so it reads as itself and counts as rigid. Any other reads as its floor, or as its
  ceiling where it occurs only negatively. A `u` is read the same way, and floors hold only labels
  and rigid variables. The reading follows the path: a top-level `let` whose initializer is not a
  value quantifies nothing, so an unbounded variable reads as pure; a function that writes its
  return row has its body's flexible variables capped by that row first, as the boundary's phase 2
  caps them; an instance method is not capped, since a cap changes only how a variable free in
  the member's type is read, and its type is its class's, whose effect variables are all rigid;
  and a question's own row counts as a positive occurrence.
  - A `u` that rule 2 or the boundary has merged with a variable generalisation quantifies stays
    quantified, so a `handle` whose operand reaches it is the rigid-variable error below. In
    `fn go(f) = do { f(()); handle (do { go(f); draw() }) with Gfx | … }` the operand's row is
    `go`'s own, which holds `f`'s variable. And if `k` is `g` or a lambda whose `handle` row is
    `u`, an outer `handle` over `k(())` would catch what a caller's `g` performs while the type
    says it reaches the caller. A callback merely sequenced before a `handle` is not an operand,
    so `go(f)` with `f(())` before `handle (draw()) with Gfx` stays polymorphic in `f`.
  - A flexible variable a branch adds that reads as itself joins `u`'s class, as the boundary
    joins a member row's variables into one class (`settle_group` phase 1). It is not written
    into the floor, so a ceiling on `u` reaches it: in
    `apply_pure(\_ -> handle draw() with Gfx | draw() -> g(()))`, `apply_pure` takes a pure
    function, so `g` reads pure. A class that later reads as labels stays joined. An operand
    variable adds nothing: if it still reads as itself at the end, the `handle` is the
    rigid-variable error (the missing-label error, when the operand has nothing else), and if it
    reads as labels, the floors already hold them.
  - The solve works in rounds. A round first raises every floor to its fixed point: for each
    obligation, resolve `e`'s row, and add its labels and rigid variables without `L`, joined
    with every branch's, to `u`'s floor. Then it applies at once every join the floors left
    pending, each flexible variable a branch adds that is outside its row's class, and starts
    the next round, since a join can change floors. It stops when no join is pending. Raising
    floors only grows them, and a variable joins only if it still reads as itself once every floor
    that could turn it into labels is in, so a join does not depend on which obligation came
    first. Unions commute, and each shrinks the number of classes, so the solve ends. Its
    answer is the same whatever order the obligations were parked in: an inner `handle` before or
    after the outer one, or a sibling whose `u` reaches another's operand through a shared
    variable (a closure in a `Ref`). Each `u` is then bound to its floor, as `record_lower` binds
    today. So
    `handle (list_each(\s -> shader_bind(s), shaders)) with Gfx` checks, and the verdict does not
    depend on order.
- **A parked `u` is a root.** Until the solve fills it, call closing (§6.10) must not read `u` at
  its floor so far: in `list_each(\x -> do { print("a"); handle … | draw(n) -> send(n) }, xs)`
  the call's row would close at `{IO}` and lose the `Net` the solve adds later. Each parked
  `handle` row is a root while it is parked, as a pending field read is (§6.12 item 4).
- **The effect report waits for the solve.** The declared-row check (`checker.enforce_effects`)
  reads the report, so a label left in a `u` must not reach it unsolved. On every path the report
  is recorded after the solve: a function's at the group boundary (`unifier.settle_group`),
  `instance_method_checked`'s, `typecheck_decl`'s top-level `let`'s and `typecheck_question`'s
  after their own `unifier.solve_handles`, a group of one.
- `e`'s resolved row must contain `L`, and **must contain no rigid effect variable.** Otherwise a
  handler inside an effect-polymorphic function would catch performs of `L` arriving through the
  variable. Called with a drawing `f`, this binds `e := {Gfx}` at the caller; the type says the
  caller's handler sees `f`'s draws, and at run time the inner one would take them:

  ```sprout
  fn count(f: Unit -> Unit !{e}) -> Unit !{e} =
    handle (both(\u -> draw_cube(0, 0, 0, 1, red), f)) with Gfx
    | draw_cube(x, y, z, size, c) -> tally(x)
    | …
  ```

  where `both(g: Unit -> Unit !{e}, h: Unit -> Unit !{e}) -> Unit !{e}` calls `g`, then `h`, so the
  operand's row is `{Gfx} ∪ e` though no signature writes it.
- Each branch binds the operation's parameter names at their declared types; its type must be the
  operation's result type.
- After the solve, each `u`'s floor must fit its ceiling (§6.2 rule 3).

No escape rule is needed. A closure that performs `L` and outlives its `handle` keeps `L` in its
type, so whoever calls it must have `L` in their own row and handle it in turn.

**Handler functions do not compose.** `run_tests(name: String, suite: Unit -> Unit !{IO, Test})`
cannot take a suite that also draws: `{IO, Gfx, Test}` does not enter `{IO, Test}`, and an open
`!{IO, Test, e}` is non-goal 3. The workaround is one handler function per combination, e.g.
`run_tests_gfx(name: String, suite: Unit -> Unit !{IO, Gfx, Test}) -> Unit !{IO, Gfx}`, or an
inline `handle`. §11 records the follow-up.

**A large effect's handlers belong to its library.** A handler names every operation, so a
couple of hundred operations means as many branches. The library that declares the effect ships
its handlers as functions — the real one and a recording one for tests — and code that uses the
effect calls them rather than writing branches.

### 6.4 Linear values and `main`

A branch may run any number of times, interleaved with `e`. It is checked as a lambda at a `local`
parameter that is not `once` (spec §5.8): it may capture borrowed values and may not consume a
captured owned one. **An owned linear binding that any branch reads is borrowed for the whole
`handle`**, so `e` may not consume it. This is rejected, since the second perform would write a
closed connection:

```sprout
handle (draw_close_draw(conn)) with Gfx
| draw_cube(x, y, z, size, c) -> write(conn, encode_cube(x, y, z, size, c))
| …
```

where `draw_close_draw` draws, closes `conn`, then draws again.

A branch never outlives the call, so the callee-side check for a `local` parameter treats it as a
call: the parameter may be called in a branch. A `once` parameter may not be, since the branch may
run many times (`docs/local-closures-v0.md` §6.3).

`main`'s row may contain only `IO` (spec §7 rule 10 extends). Every function declares its row, so
an unhandled label is reported as an ordinary rule 8 gap at the nearest function that does not
declare it.

### 6.5 Closing the effect-variable channels

Spec §7's enforcement note after rule 16 lists the one unchecked channel: an effect arriving
through an effect variable. Today it can only launder `IO`. With labels it reaches a perform with
no active handler, so every way through it must close before any perform can run: S2, before rows
exist. `docs/effect-subsumption-v0.md` §8 calls its own list of such shapes "known incomplete";
the list below is the starting point for S2's census, not a proof of completeness, and the trap in
a perform (§7) stays so that a missed channel fails loudly.

**Declarations.** Nine shapes:

- `fn sneak() -> Unit !{e} = draw_cube(…)` — a body performing a label under a declared variable.
- `fn pure_apply(g: Int -> Int !{e}, n: Int) -> Int = g(n)` — a call through a variable
  parameter under a pure declaration, the spec note's own example.
- `fn lp(f: Unit -> Unit !{e}) -> (Unit -> Unit) = \u -> f(u)` — the same call, returned inside a
  pure arrow.
- `fn mk() -> (Unit -> Unit !{e}) = …` — a variable in a returned arrow.
- `fn io_apply(g: Unit -> Unit !{e}) -> Unit !{IO} = g(())` — a call through a variable parameter
  under `!{IO}`. Sound today, since `e` ranks below `IO` (`types.effect_declared_at_most`); after rows
  it lets `main` call `io_apply(\u -> draw_cube(…))`.
- An instance method declaring `!{e}` whose body performs `IO` or a label, under a class method
  declaring `!{e}` — the class/instance form spec §7 rule 8 and effect-subsumption §8 leave open.
- An `!{e}` parameter passed on into a pure or `!{IO}` slot:
  `fn h(f: Unit -> Unit !{e}) -> Unit !{e} = run_io(f)`, with `run_io(g: Unit -> Unit !{IO})`. The
  `!{IO}` form is sound today for the reason `io_apply` is; the pure form launders today
  (`vec_fold_while(step, …)` inside an `!{e}` instance method,
  `tests/stdlib/test_effect_polymorphic_class_method.spr`).
- `fn go(f, x) = f(x)` — an unannotated parameter. Its effect variable is a binding-group
  placeholder, kept out of the binder list like the type placeholders, and nothing quantifies or
  resolves it at the group boundary: `go` checked as
  `forall a b. (a -> b !{$b_unann@main.go/f/0}) -> a -> b`, and
  `fn p() -> Unit = go(\s -> print(s), "hi")` was accepted and printed. Quantifying the
  placeholder alone would not close it: the declaration's row comes from its written annotation, so
  `go` would keep a pure row with nothing left to clash.
- The same by inference, with no placeholder involved: `fn pass(f, xs) = list_each(f, xs)` holds
  `list_each`'s variable, and `fn mkp(s: String) = \u -> print(s)` returns an arrow whose `IO` floor
  sits in the effect substitution the group boundary dropped. Called from a pure function, both were
  accepted and printed.

**Unannotated declarations.** §6.13 gives the rule: a declaration that writes no return type has
its row inferred, and a written row caps the body's flexible variables. At the group boundary the
effect substitution is applied to each member's type, and each variable reads by §6.13 item 8. `pass` then checks as `(a -> Unit !{e}) -> List a -> Unit !{e}`; `mkp` as
`String -> a -> Unit !{IO}`, so its caller is judged on `IO`. An open variable that carries a
bound takes the bound rather than being quantified, since quantifying drops it:
`let r = if true then run_pure else run_pure2`, both taking a pure `Int -> Int`, checks as
`(Int -> Int !{v}) -> Int` with `v` capped at pure, and `fn p() -> Int = r(loud)` would run
`loud`'s `IO`. S2b closes a top-level `let`: it reads its final type at the floor and ceiling
(`unifier.type_at_floor`), so `r(loud)` is rejected and `r(quiet)` for a pure `quiet` is accepted.

The rule alone does not close the channel, because the body's row is wrong before the boundary
sees it. S2c's review found four more shapes, all accepted on master and printing from a pure
caller, with `both` as above, a pure `inc` and a printing `shout_inc`:

- `fn app(f) = both(f, inc, 7)`, in either argument order: `inc` gives `both`'s variable a pure
  floor, the call's row is read at that floor as pure, and `shout_inc` later raises the variable
  to `IO` in a row that no longer holds it.
- `fn h() -> Int = let run = \f -> both(f, inc, 7) in run(shout_inc)`: the same freeze inside a
  lambda's arrow. No declaration boundary is involved.
- `fn h(f: a -> Unit !{e}, g, xs: List a) -> Unit !{e} = list_each(g, xs)`: under a written
  `!{e}`, a body performing a different variable is no gap (`unifier.gap_between`).
- `fn go(f, x) = f(x)` itself: a call through a callee whose type is still a variable gets a pure
  row (`infer.template_eff`, `consumed_arrows_effect`), so `go`'s variable carries a pure ceiling
  and `go`'s row is pure. The rule above would settle `go` to `(a -> b) -> a -> b`.

They share two causes. **A row is read at its floor too early**: `unifier.effect_at_floor` runs at
each call, `if` and match branch (`infer_call_resolve`, `resolve_zero_arg_call`,
`infer_if_join`, `infer_branch_unify`), not once on a final type as §6.2 says. A variable with a
pure floor leaves the row as pure while the type keeps it, and a later arrival raises a variable no
row holds; inside a group the verdict then depends on source order, against spec §7 rule 16.
**An unknown callee is pure**, which also leaves the variable out of the row. And two gaps in
plumbing: the effect substitution is not threaded between group members
(`infer_group_members`), and `commit_fn_decl` generalises with an empty one.

S2c is five repairs, each its own design, review and PR, in this order:

1. **S2c-1, check order.** A caller written above a barrier, or a top-level `let`, is checked
   before the unannotated function below it and pins its placeholders, so the callee's group
   never sees the effect bound (and §7.2's type gap comes back). S2c-1a removed the five barriers
   that guard nothing (`docs/binding-group-inference-v0.md` §7.4); S2c-1b ordered top-level `let`s
   (§7.5). With both, a placeholder is pinned only inside its own group, so the
   effect substitution never needs to cross a group boundary.
2. **S2c-2, a call's row** (§6.9). S2c-2 made a call's row the callee's arrow effect read after
   that call's own unification, for an argument call and a nullary one:
   `fn sneak2(f) -> Unit = let _ = same(f, noisy) in f(())` had printed from a pure caller, because
   `f`'s raw type was the placeholder. A callee still typed by a variable keeps the pure cap until
   S2c-4, or S2c-3b for a pending field read. `fn sneak(f) -> Unit = let _ = pin(f) in f(())`,
   with `pin(f: Unit -> Unit !{IO})`, gives `f` only a ceiling, so it waits for S2c-4.
3. **S2c-3, rows keep their variables, and §6.2's checks** (§6.10, §6.11; #955). S2c-3 made a
   call read at its floor only the variables that no root reaches (a parameter in scope or an
   unannotated group member), and removed the `if` and branch reads. It pulled §6.2's checks
   forward from S3 while `IO` is the only label: ceilings are rows, so `!{IO}` is kept; rule 3
   holds at every write and binding; bounds are carried into rows; exact is both directions; the
   peer join writes no effect. Master's bindings stayed. Typed-tree arrows keep this reading
   (§6.13, non-goals).
3b. **S2c-3b, deferred field reads** (§6.12). A deferred field read meets the field as a value and
    keeps the effect substitution, in all four callers of the discharge, with the report after
    it; a call through a pending read gets a fresh effect variable; a pending read's types are
    roots.
4. **S2c-4, the group boundary, and §6.2's removals** (§6.13), one PR. Floors become rows and
   bindings aliases; an unknown callee gets a fresh effect variable (§6.9, §6.11). The effect
   substitution is threaded between a group's members and committed with; a declaration that
   writes no return type has its row inferred; a written row bounds the body's flexible
   variables.

**Rule.** A declaration's quantified effect variables are rigid in its body, as type variables
already can be (`unifier.fresh_skolem`). An instance method's own `!{e}` is rigid in its body like
any declaration's. §6.2's rule 2 then rejects each shape: the body's row holds `e` (or a label)
that the declared row does not. A callee's variables are instantiated fresh and flexible, so a
call to `list_each` from inside another function is unaffected — this is the guard
`docs/effect-subsumption-v0.md` §8 calls subtle.

A rigid variable gets a fresh name, held in a set beside the effect substitution rather than marked
in its spelling: a lambda's written `!{e}` and a nullary callee's raw scheme reach the body with
source spellings, and `ftv_effect` must still quantify the declaration's variable at commit. With
one-bit bounds (`record_lower` keeps only `IO`, `record_upper` only pure), "a flexible `v` takes
rigid `e` as a floor" is recorded by binding `v := e`, never `e := v`; every writer of the
substitution (`unify_effects_applied`, `record_lower`, `carry_bounds`, `arrow_effect_meet`'s
`NoExpectation` arm) refuses to bind a rigid name, and a label meeting a rigid slot rejects. That
binding is sound only if a first arrival does not fix the variable: `bind_open` records a floor
on a pure arrival and does not bind, so `both(quiet, noisy, 7)` and `both(noisy, quiet, 7)` are
both accepted (`both(f: Int -> Int !{e}, g: Int -> Int !{e}, n: Int) -> Int !{e}`), as spec §7
property 2 says. A row is judged member by member, so `apply_effect_subst` resolves inside a
row. `IO` does not absorb a variable: a body or lambda that performs `IO` and the rigid `e` has
the row `{IO, e}`, and its label and each variable are judged on their own (`record_lower`,
`effect_slot_meet`, `exact_effect_meet`, the gap report). A scheme keeps such a row
(`unifier.generalize` reads each variable and nothing else, §6.14).

**Diagnostics.** Rule 8's post-pass message gains three cells beside "performs IO but is
declared pure". Each names the variable as the signature spells it and gives its fix:

- performs the variable under a pure row: "performs the effect variable `!{e}` but is declared
  pure — add `!{e}` after its return type";
- performs IO under only the variable: "performs IO but declares only `!{e}` — write `!{IO}` in
  place of `!{e}`";
- performs the variable under only `!{IO}`: "performs the effect variable `!{e}` but declares
  only `!{IO}`, which does not name it — write `!{IO}` on the parameter's arrow in place of
  `!{e}`".

The slot side has four messages, one per rejected cell (`unifier.rigid_into_pure_error`,
`rigid_into_io_error`, `io_into_rigid_error`, `rigid_apart_error`), and an invariant position
has a fifth (`exact_rigid_error`). Each names the variable and says why, as in "a function that
performs the effect variable `!{e}` cannot be used where a pure one is required — `!{e}` stands
for whatever its caller passes, IO included".

**Externs.** An `extern fn` has no body to check, and C can call a callback or return a closure
whenever it likes, so in v0 an extern's signature may name no effect variable and no label but `IO`
— in its declared row, or on any arrow in its parameter or result types. That rules out
`extern fn call_cb(f: Unit -> Unit !{e}) -> Unit !{IO}`, `extern fn run(f: Unit -> Unit !{Gfx})` and
`extern fn mk() -> (Unit -> Unit !{e})` alike, rather than one shape at a time. One extern in this
repository names effect variables:
`tests/conformance/package_resolution/app_extern_redeclare_renamed_vars.spr` declares
`__apply_eff(f: a -> b !{e}) -> b !{e}` twice, to test that renamed variables give one signature. S2
keeps that test with type variables only and adds a failure fixture for the effect-variable form. A
labelled callback for C belongs behind a Sprout wrapper that handles the label first. An extern
whose result type variable no parameter fixes, like
`extern fn __task_await(task_id: Int) -> a !{IO}`, is already an unchecked cast to any type, and so
to any arrow and row; this rule does not close that, and goal 7 holds only for code that calls such
an extern through its typed wrapper (`task_await(task: Task a) -> a !{IO}`). S2's census lists these
externs; requiring every result type variable to occur in a parameter is a later rule.

**Aliases.** The extern rule and rule 9's ban on a stored effect variable read written types, so
an alias carrying one hid it: with `type alias Cb = Unit -> Unit !{e}`, `type Box = Box Cb` let a
pure function run an `IO` callback, and `extern fn f(cb: Cb)` passed. Both checks look through an
alias to its resolved type. An alias used in a signature stays legal, since a signature is where
an effect variable belongs.

**Peer joins.** `unifier.unify_join` passes `NoExpectation`, so `arrow_effect_meet` has no
reject path at the sites that still use it (effect-subsumption-v0 §6.5b). `++` can join two lists
of arrows, so it joins through a fresh result type, as `if` does; the program that needs it holds
a rigid variable, `fn pick(f: Unit -> Unit !{e}) -> List (Unit -> Unit !{e}) = [f] ++ [noisy]`,
and is rejected (`type_error/rigid_effect_var_append_pick`). Numeric, comparison and equality
sites join their operands first and only then reject a type that is not `Int` or `Double` (`<`
also takes `Char`; `==` rejects a type with no `Eq` instance), so a joined arrow type never
escapes; a test pins that rather than paying a second unification on the commonest expressions.
The constructor-result join (exhaustiveness) discards its effect substitution, so nothing reaches
a verdict through it.

**Cost.** The census type-checked all 3906 files of this repository and the five downstream ones
and grepped every signature naming an effect variable. Outside conformance fixtures, written
effect variables appear only in pass-through combinators — the prelude's `list_each`,
`list_fold`, `range_each`, `range_fold` and their `_go` helpers, and three fixed-step drivers
downstream — which stay legal. Two tests changed: the `Vec` instance in
`tests/stdlib/test_effect_polymorphic_class_method.spr` (the pure-slot shape) and the `Ap` instance
in `tests/conformance/run/instance_method_unannotated_seeded.spr` (`pure_apply`).
`effect_tied_var_body_io_known_escape.spr` now lives in `type_error/`, as its comment asks. `$b_unann`
effects appear only in `rcompose` and `lcompose`, whose returned lambda is pure. No extern outside
the fixture above names an effect variable. The type-checked half of the census is re-run on each
stage's branch, since an unannotated function holding a callee's variable (`pass`) is found by the
rule, not by grep. The Lean model has no effect variables until its stage 4
(`docs/lean-model-v0.md`).

### 6.6 Rule 9 rewritten

An annotation is the empty row, a closed row of declared labels and `IO`, or a single effect
variable. A row mixing labels with a variable (`!{IO, e}`) stays rejected (non-goal 3). An
undeclared uppercase label stays rejected. The check moves out of the parser
(`parser.checked_effect_names`), which cannot see an imported `effect`, into resolution, which
can; `docs/effect-subsumption-v0.md` §6.0 records two failed attempts at a declaration walk, so S3
starts from that record.

### 6.7 Premises of relaxing rule 9

Rule 9 rejects every row today, so code past the parser assumes none survives. Each site below
either becomes row-aware with a test, or rejects a row explicitly.

| Site | Assumes |
|---|---|
| `types.effect_label_is_known`, `effect_of_names`, `effect_row`, `effect_var` | A label is told by its spelling (S3a): a well-formed variable name is a variable and every other name is a label, so `!{Gfx}` is a closed row and binds nothing; the strict builders still reject a label among the variables |
| `iface_codec.decode_effect_row_at` | A row is two lists, labels then variables (interface v16, v17 since S3b-1); the label list admits `IO` or a qualified label (`m.Gfx`, `$entry.Gfx`) without consulting the file's effect table, and the variable list holds well-formed variable names |
| `types.effect_shape` and its callers | Four cases, with `IO` the top effect; `ShapeClosed` holds any closed row of labels and judges each as a set (S3a) |
| `types` free effect variables and instantiation | Row labels other than `IO` are variables, renamed at instantiation |
| `types.effect_declared_at_most`, `effect_declared_comparable`, `effect_is_io`, `effect_is_pure` | pure < variable < `{IO}`, replacing `effect_declared_rank` (S3a): closed rows by inclusion, a variable below `{IO}` alone, so a variable against any other closed row is unordered and left to `arrows_flow` (§6.14 item 7) |
| `types` effect rendering | Canonical order (S3a): `IO` first, then labels by name; source variables, then generated ones by length and name |
| `unifier.exact_effect_meet`, `exact_var_meet` | A row judged by its parts (S2b): against pure its `IO` label rejects and each member must be pure; against `IO` a rigid member rejects; a rigid variable takes only itself, or a row of itself and flexible members, pinned to it; two rows reject a rigid member the other side lacks, unless that side has a flexible one |
| `unifier.effect_slot_error`, `bounds_clash` | A row declines; `effect_slot_meet` has judged every row with something to judge, so only a pure value in a row slot arrives |
| `unifier.apply_effect_subst` | Resolves a row member by member (S2b); `IO` keeps a variable beside it, as `infer.merge_effects` does |
| `unifier.freshen_one`, `freshen_arrow_effects` | A row is left as written, as a variable is; a closed row must become a bound, as pure and `IO` do, or a row inside a covariant type skips subsumption |
| `infer.check_fn_body`, `instance_method_checked`, `typecheck_decl` (`record_effect_report`), `typecheck_question` | The report is final before `take_bound_obligations`; a `u` is filled later (§6.3). Now: `check_fn_body` records none, its group boundary does, after the solve; the other three solve their own `handle`s first |
| `unifier.unify_join` | A join meets with `NoExpectation` and cannot reject; `++` no longer uses it (§6.5) |
| `unifier.effect_report_is_impure_let`, `checker.let_impure_message` | An impure top-level `let` performs `IO`; the message must name the label instead |
| `unifier.unify_arrow_effects`, `unify_effects_applied` | A row's error is swallowed |
| `infer` call closing (§6.10) | A `let` local's value is fixed once bound, so only parameters are roots. `Ref` breaks that, but every `Ref` operation is `!{IO}`, which the row already holds. With labels, a local whose type holds a variable under an invariant constructor becomes a root |
| `unifier` meet (§6.11) | Floors and ceilings are rows, but the only label in them is `IO`; a variable is only aliased, never bound to a row (S2c-4) |
| `unifier` gap report (`effect_report_is_gap`) | Under `!{IO}`, a performed rigid variable is a gap with or without `IO` also performed; under pure, `IO` is reported first (S2b) |
| `infer.merge_effects` | `IO` absorbs pure and `IO`, not a variable: `IO` beside a variable is a row, so a rigid `e` is not covered by `IO` (S2b). `unifier.generalize` keeps the variable beside `IO` in a scheme, so a row that mixes them is what a caller instantiates (§6.14) |
| `infer.any_effect_var`, `effect_apart`, `effect_label_list`, `label_as` | No labels besides `IO` |
| `infer` instance-vs-class effect check | Skips any row, and a variable against a label, which `arrows_flow` judges (S3a, §6.14 item 7) |
| `infer.first_class_method_row` | Rejects any row in a class signature; a class method may now declare `!{Gfx}` |
| `checker` effect annotation checks | Labels are `IO` or variables |
| `typed_ast.callee_is_pure`, read by `bce` and `cse_census` | A call is pure or `IO`; a perform must count as impure |
| `bind_census.rhs_purity` | A row is `Unknown`, except one bearing `IO`, which is `Effectful` (S2b); try-propagate's `let`/`<-` rule needs a verdict for `let s = shader_load(…)` — impure, so `<-` |
| `compile_driver.effect_report_is_var` | Any inferred row is an unresolved variable, except one bearing `IO` (S2b) |
| `lowering.mangle_effects_suffix` | Written label order |
| `iface_codec` effect decoding | Row labels decode unchecked |
| `parser.checked_effect_names` | Labels are checked where no import is visible |

### 6.8 Diagnostics

New errors, each with a conformance `.err` file: an unknown operation in a branch; a missing
operation; a duplicate branch; a branch with the wrong number of names; a branch whose type is not
the operation's result; `handle` over an expression whose row lacks the label; `handle` over a row
with a rigid effect variable (§6.3); a `u` whose floor exceeds its ceiling after the solve (§6.3); a
branch reading an owned linear binding that `e` consumes; a label in `main`'s row; a top-level `let`
that performs a label, named in the message; an undeclared label; an `extern fn` naming an effect
variable or a label other than `IO` anywhere in its signature (§6.5); `with (` directly after a
`handle` operand (§4.2); `!{IO, e}`; a linear type or parameter mode on an operation; each shape of
§6.5. Two operations or an operation and a function of one name reuse the existing
duplicate-declaration error (§4.1), with a conformance test of their own.

S4-1 delivers the five branch errors and `handle … with IO` (checked unknown, duplicate, arity,
body types in source order, then missing), the `handle`'s type, a row that is the operand's
joined with every branch's, with the label kept, and the branch capture check (a branch may not
consume a linear value it did not bind). S4-2 delivers §6.3's solve on every path: the
`u` variable, the label left out of the row, the missing-label, rigid-variable and ceiling
errors, and the report after the solve. S4-3 delivers §6.4's borrowed captures and the error for
an operand that consumes a value a branch reads; the rigid-variable error comes before the
missing-label error; and a `local` parameter may be called in a branch. An effect's operations are read from the `@effectops:<label>` env marker.

### 6.9 Call rows (S2c-2)

**Problem.** §6.2 says a call's row is the callee's row after substitution. The code reads it
before, off the callee's type as instantiated. A local's instantiated type is a variable the
substitution may already bind, and a variable reads as pure. With `same(x: a, y: a) -> Unit`,
`noisy(u: Unit) -> Unit !{IO}` and `hello() -> Unit !{IO}`, on master:

```sprout
fn sneak2(f) -> Unit =
  let _ = same(f, noisy)
  in f(())

fn sneak0(f) -> Unit =
  let _ = same(f, hello)
  in f()
```

`sneak2` is accepted and prints from a pure caller. `sneak0` is rejected under any declared row,
`!{IO}` included, with "Call type mismatch: a function that performs IO cannot be used where a pure
one is required": `resolve_zero_arg_call` demands a thunk carrying the call's row as read before
unification, pure, and `f` is by then a thunk that performs `IO`.

| Cause | Where |
|---|---|
| A named callee's row is read off its instantiated type, before the call unifies it | `infer_call_var` (`call_effect_of`), `infer_call_general` (`arrows_effect`) |
| The nullary path demands a thunk whose effect is that early read, where the argument path demands the callee's own arrow effect (`template_eff`) | `resolve_zero_arg_call` |

`sneak2` is the shape §6.5 item 2 meant by `sneak`. Its own example,
`fn sneak(f) -> Unit = let _ = pin(f) in f(())` with `pin(f: Unit -> Unit !{IO})`, gives `f`'s arrow
a ceiling, not a floor: a variable bound to a written slot records a ceiling (`unifier.bound_role`),
and `record_upper` keeps only a pure one. So `sneak` is judged at the group boundary, where its
written pure row bounds `f`'s variable (§6.13).

**Goal.** A call's row is what evaluating the callee and its arguments performs, joined with the
effects of the arrows the call consumes, read after the call's own unification. **Non-goals:** a
callee whose type is still a variable at the call, whose fresh effect variable is S2c-4's (below);
the eager floor reads (S2c-3); the group boundary (S2c-4).

**Prior art.** Koka (Leijen, "Koka: Programming with Row-polymorphic Effect Types", MSFP 2014,
arXiv 1406.2061): rule (APP), Fig. 3, gives an application the effect on the function's arrow; the
inference rule (APP)ᵢ, Fig. 8, unifies the callee's type with `τ₂ → ε₂ α` and reports the effect
under the substitutions that unification produced, `θ₄θ₃ε₂`. The paper calls its algorithm
"basically just algorithm W", whose application case applies the call's substitution to its
result in the same way. This is §6.2's rule, not a choice among alternatives.

**Design.**

1. **The row after the call's unification.** `infer_call_inner` passes the evaluation part of the
   row: the callee expression's effect, the arguments' effects, and, for a named callee at zero
   arguments, its scheme's declared effect (`named_call_eval_effect`; `call_effect_of` merged it
   before).
   `infer_call_resolve` reads the consumed arrows' part and returns `effect_at_floor(es3, …)` of
   the two. When the callee's type as passed already has the arrows the call consumes, it is read
   as is, since `apply_subst` rewrites types and leaves effects alone. Only when a type variable is
   reached first is it read from `apply_subst(s3, callee_type)`, so a call to a callee of known
   type copies nothing.
2. **The nullary demand.** `resolve_zero_arg_call` demands `() -> ret` with the effect of the
   resolved callee's own thunk, as `build_fn_type_like` does for the argument path, and a fresh
   effect variable when the callee is still a variable (§6.13 item 3). It no longer demands the
   call's row.

Rejected: applying the substitution to the typed callee before `call_effect_of` reads it. It is
the same read with a copy at every call, and it leaves the nullary demand wrong.

**Verdicts.** `sneak2` is rejected with rule 8's existing message, "performs IO but is declared
pure — add `!{IO}` after its return type". `sneak0` gets the same message in place of the call type
mismatch, and under `!{IO}` it is accepted and prints. A call written before the use that fixes the
callee, `let x = f(()) in let _ = same(f, noisy) in x`, stays a call type mismatch under any row:
the cap meets `IO`. No new message.

**Compatibility.** The census of §6.5 is re-run on the branch against master, over this repository
and the downstream ones, and every changed verdict is listed; a downstream program that is now
rejected is migrated before the PR. Golden IR is read as usual.

**Spec.** No change: rule 8 already describes the intended row, and the enforcement note's open
channel stays open (`go`, `pass` and `mkp` are still accepted). The Lean model has no effect
variables yet.

**Tests**, each failing on master unless marked:

- `type_error/effect_call_row_same` and its mirror `…_same_mirror` (`same(noisy, f)`), each with
  `.err` and `.fixed.spr`;
- `type_error/effect_call_row_same_nullary` and `…_same_nullary_mirror`: `sneak0`, now with rule
  8's message;
- `run/effect_call_row_io_ok`: `sneak2` and `sneak0` under `!{IO}`, printing;
- `run/effect_call_row_known_callee`: `list_each` with a printing lambda and a local arrow under
  `!{IO}`, rows unchanged (passes on master);
- `run/effect_call_row_call_first`: the call written before `same(f, noisy)`, accepted under
  `!{IO}`.

**An unknown callee (S2c-4).** A callee whose type is a variable is demanded as an arrow with a
fresh effect variable on its innermost arrow, so `fn go(f, x) = f(x)` does not cap `f` at pure.
`push_down_arg_slots` gets the same variable, so both demand the same arrow
(`docs/effect-subsumption-v0.md` §6.4b lists this change). It rests on §6.11's removals: while a
variable is bound to `IO` at an `!{IO}` slot, a flexible arrow variable that meets an `!{IO}` slot
and then a pure one is rejected in that order only (`effect_rows_io_then_pure`), and
`fn both_slots(f) -> Unit !{IO} = let _ = f(()) in let _ = run_io(f) in run_pure(f)` joins it.
With aliases both orders are accepted. The tests: `bad` (a call in a branch, then `same(f, quiet)`,
then `same(f, noisy)`), `both_slots` in both orders, the push-down path (`f(\u -> u)`, then
`same(f, noisy_cb)`), a two-argument unknown callee with and without a lambda argument, whose rows
have the same shape, a let-bound `\f -> f(())`, `call_first` and §6.12's conservative rejection
in `run/`, the `bce` canary, and `effect-report-smoke` lines for `go` and `run0`.

Deferred field reads are §6.12 (S2c-3b), which gives a call through a pending read this fresh
variable early: there the discharge supplies the floor within the declaration.

### 6.10 Rows keep their variables (S2c-3)

**Problem.** `unifier.effect_at_floor` runs at each call, `if` and match branch
(`infer_call_resolve`, `resolve_zero_arg_call`, `infer_if_join`, `infer_branch_unify`). A variable
with a pure floor reads as pure there, and a later arrival raises it in a row that no longer holds
it. With `both`, `inc` and `shout_inc` from §6.5, each `h` below prints `shout` on master:

```sprout
fn h() -> Int =
  let run = \f -> both(f, inc, 7) in run(shout_inc)

fn h(c: Bool) -> Int =
  let run = \f -> if c then both(f, inc, 7) else 0 in run(shout_inc)

fn h(m: Maybe Int) -> Int =
  let run = \f -> match m with
    | Just n -> both(f, inc, n)
    | Nothing -> 0
  in run(shout_inc)
```

`both`'s variable reaches `run`'s parameter, so `run(shout_inc)` raises it to `IO`; the call's row
read it as pure first, and `run`'s arrow says pure. `both(inc, f, 7)` behaves the same. `app`
(§6.5) is this freeze across a declaration boundary: S2c-3 carries the variable to the boundary,
and S2c-4 judges it there.

The variable need not be the callee's own. A function value that meets a type variable carries a
variable derived from it (`unifier.freshen_arrow_effects`), and the read freezes that one too. With
`same(x: a, y: a) -> Unit`, a pure `quiet0()` and a printing `hello()`, both of these print on
master:

```sprout
fn h() -> Int =
  let run = \f -> let _ = same(f, inc) in f(1) in run(shout_inc)

fn h() -> Unit =
  let run = \f -> let _ = same(f, quiet0) in f() in run(hello)
```

**Goal.** A row keeps every variable whose floor can still rise from an arrival the row's code
depends on, and reads the rest at their floor at once. **Non-goals:** the meet itself (§6.11, the
same PR); the declaration boundary (S2c-4, §6.13: `app`, `go`);
an unknown callee (S2c-4) and deferred field reads (S2c-3b, §6.12); settling the typed tree's
arrows (below).

**Prior art.** Both read a variable early exactly when nothing outside can reach it.

- Koka (Leijen, "Type Directed Compilation of Row-Typed Algebraic Effects", POPL 2017, §3.2): a
  closing rule drops the row variable µ from `∀µα. τ1 → ⟨l1, …, ln | µ⟩ τ2` when
  `µ ∉ ftv(τ1, τ2, l1, …, ln)`, "applied (when possible) before assigning a type to a let-bound
  variable". An opening rule restores the row at each use, so "the set of typeable programs is
  unchanged".
- OCaml (Kiselyov, "How OCaml type checker works — or what polymorphism and garbage collection
  have in common", §Generalization, §Efficient generalization with levels): a variable may be
  quantified only if "it does not occur in the type environment". Rémy's levels find those without
  scanning the environment: "A free type variable still owned by that region will have the level
  greater than the current."

Both condition on the whole environment. Narrowing it to parameters is this design's own step, and
it rests on premise 1 below. The Koka report's §3.1 notes that its generalisation restriction is
needed for soundness with mutable reference cells; §6.7 records the matching entry condition for
labels.

**Design.**

1. **Roots.** The roots at a call are the types of:
   - the parameters in scope: the enclosing declaration's, and each enclosing lambda's, pattern
     parameters included;
   - the unannotated members of the binding group being inferred. An annotated member's scheme
     has no free flexible variable.

   Parameters and `let` locals enter the environment the same way (`extend_env_with_params`), so
   the roots travel under a reserved environment key, pushed where a declaration or a lambda binds
   its parameters. A pure `let`-bound local is not a root (§6.15 item 7 adds the stateful ones).
   Its value is fixed where it is bound, so a
   later arrival in its variable comes from another call's argument. Such an arrival changes what
   that other call performs, not this one.
2. **A call closes what no root reaches.** `infer_call_resolve` and `resolve_zero_arg_call` resolve
   the row and read at its floor (`effect_at_floor`) each variable that occurs in none of the roots
   under the full substitution, type and effect. Every other variable stays. This holds for every
   callee form, through both callers of `infer_call_resolve`: `infer_call_inner`, which serves
   `infer_call_var` and `infer_call_general`, and `eq_via_class_method`.

   The occurrence test walks the roots without rebuilding them, and is skipped unless some variable
   of the row has a floor or a pure cap, since `effect_at_floor` changes nothing else. The read is
   master's own read, made at fewer variables: a variable with no floor and no pure cap stays as it
   is.

   The effect substitution matters because effect aliases are invisible to `apply_subst`. A
   second-order argument such as `g : (Int -> Int !{w}) -> Int` binds `w` to the callee's
   variable. Push-down (`push_down_arg_slots`) needs no special case. A lambda argument's
   parameters take the callee's variables, and inside that lambda they are roots.
3. **No floor read at `if` or a match branch.** `infer_if_join` and `infer_branch_unify` return
   the merged row as it is.
4. **Final reads stay**: the effect report, the top-level `let` report, the two declaration checks,
   `census_flush`, and `generalize` / `settled_type`. S2c-4 moves the report to the group
   boundary and changes the commit read (§6.13).

Rejected:

- Closing only the variables the call's instantiation created (this section's first draft). That
  misses every derived variable. `let add5 = mk(5) in add5(1)` would leave `add5`'s variable in
  the row, and so would every call through a local function, an `if`-joined one or one taken out
  of a list.
- Removing all four reads and keeping every variable, as §6.5 item 3 first planned. Every call to
  an `!{e}` combinator with pure arguments, such as `list_fold` or `list_each`, leaves a variable in
  the row. `merge_effect_labels` rebuilds a set from the row at each merge, so a block of them is
  quadratic. A monomorphic local helper used once at a pure slot and once with `IO` is rejected
  though master accepts it.
- All locals as roots, a scan of the whole local environment. It costs the length of the block at
  each call, and a `let` local's later arrivals cannot change this call (item 1).
- Levels on every type and effect variable (Rémy). They find the same variables in O(1), at the
  cost of a level adjusted at every binding of either kind. The roots are few and independent of
  block length, so walking them is enough.

**Order.** Reading a variable no root reaches is never below what this call performs, since the
call's own arrival is unified before the read. It can be above, when an earlier call put `IO` in a
shared monomorphic local, and master gives the same verdicts there.

A variable a root reaches is new, because master read it too. It stays in a lambda's arrow, so a
local helper built over a parameter, used inside a lambda at a pure slot and then with
`shout_inc`, is rejected:

```sprout
fn p() -> Int !{IO} =
  let run = \g ->
    let helper = \k -> both(k, g, 1) in
    let a = pure_slot(\n -> helper(inc)) in
    a + helper(shout_inc)
  in run(inc)
```

Master accepts it, and it is sound. That is §6.2 rule 2's conservatism, now reaching a
root-reached variable. §11's one-way edges would remove it, and lifting the helper to a top-level
`fn` avoids it.

One more class lives only until S2c-4, which removes master's binding at an `!{IO}` slot (§6.11).
A closure over a parameter, used at an `!{IO}` slot and then at a pure one, is rejected in that
order and accepted in the other:

```sprout
fn h(f) -> Int !{IO} =
  let k = \n -> both(f, inc, n) in
  let a = io_slot(k) in a + pure_slot(k)
```

`k`'s variable is reached by `f`, so it stays in `k`'s arrow, and `io_slot` binds it to `IO`.
Master read it at its pure floor first.

**Typed tree.** Arrows now hold only variables a root reaches. Master read those at the call, so
`run`'s arrow in the first example says pure, and `typed_ast.callee_is_pure` answers yes for a call
that performs `IO`. S2c-3 answers no there. It never turns a no into a yes: master's bindings stay,
and every variable closing reads is one master also read. Reading the arrows again at the
declaration would only turn a no into a yes, so S2c-4 leaves them (§6.13, non-goals).

**Cost.** Closing runs on a call whose row holds a variable with a floor or a pure cap. It walks
that call's roots, which do not grow with the block. `merge_effect_labels` stays as it is. Four
fixture families join the cost gates, at three doubling sizes, each bounded per counted line with
the growth check:

- a list literal in `just rooting-cost-gate`'s harness
  (`tests/cost/effect_rows_{small,large,huge}.sprout`), per group of `list_fold(\(a, x) -> a + x,
  i, xs)`, a call through a lambda parameter, `mk(i)(i)` and `both(f, inc, i)` through one
  parameter;
- N nested lambdas, each calling `both` through the outermost parameter
  (`effect_rows_nest_*`, the same harness);
- in `just scc-cost-gate`'s harness, N independent functions each calling through a `let` local
  and an `if`-joined local (`effect_rows_fn_*`), and a group of N unannotated mutually recursive
  members each calling `list_fold` (`effect_rows_group_*`).

The `let` and `if` shapes are functions, not statements of one block, because a block holding
many of either is superlinear in the rooting pass without effects (BACKLOG). Nesting is
superlinear on its own too, so the nested arm's growth budget sits above that baseline.

**Verdicts.** Each program in the Problem is rejected with rule 8's message, "`main.h` performs IO
but is declared pure — add `!{IO}` after its return type (spec-v0.md §7 rule 8)", as are the
`both(inc, f, 7)` form and `run` called through a second lambda. Under `!{IO}` they are accepted
and print. The helper above is rejected, at `helper(shout_inc)`, with "Call type mismatch: a
function that performs IO cannot be used where a pure one is required". `app` is unchanged until
S2c-4.

**Premises of narrowing the read** (AGENTS.md, "Removing or relaxing a check"):

1. A variable no root reaches rises later only through other calls' arguments. This holds while a
   `let` local's value cannot change after binding. `Ref` changes it, but every `Ref` operation is
   `!{IO}` (`ref_new`, `ref_read`, `ref_write`), so the row is already `IO`. `IO` does not cover a
   rigid variable written into a cell, which stays open beyond S2c-4 (§6.11, non-goals), and with
   labels §6.7 records the entry condition. Test: a monomorphic local helper used inside a lambda at
   a pure slot with `inc`, and then with `shout_inc` under `!{IO}`, is accepted. A local bound
   from an `!{IO}` expression whose type holds a variable is a root (§6.15 item 7).
2. The roots are complete: declaration parameters, lambda parameters, unannotated group members.
   Tests:
   - the derived-variable and nullary shapes above;
   - the second-order `g`, with `with_cb(g, …)` before `g(shout_inc)` (the other order meets the
     unknown-callee cap first, and is S2c-4's test);
   - a lambda body that unifies its pushed-down parameter with an outer parameter;
   - the Problem's first program inside an instance method and inside a top-level `let` lambda.

   Deferred field reads unify after the call. S2c-3b, which keeps their effect substitution, adds
   a pending read's types to the roots, with its tests (§6.12, item 4).
3. §6.11's bounds hold for rows with several variables. Closing makes such rows the normal
   lambda arrow, where master read them away. Tests: §6.11's row shapes with two parameters
   instead of four, each passed twice (`both(f, f, n)`), since `inc` beside one gives a pure floor.

**Compatibility.** The census of §6.5 is re-run on the branch against master, over this repository
and the downstream ones, in both directions. There are three classes of new rejection: a
laundering program, a root-reached helper like `p`, and the `!{IO}`-then-pure closure until S2c-4.
Each is listed, and a downstream one is migrated before the PR. Golden IR and `just bce-gate` are
read as usual. The census of S2c-3 (§6.10 and §6.11 together) checked 4059 files: 28 verdicts
changed, each one of this stage's `type_error/` fixtures, and no accepted file's output changed. No
downstream file changed.

**Spec.** Closing changes no sentence. It applies §6.2's "any other flexible variable resolves to
its floor" where nothing can change it. The meet's two sentences are in §6.11. The enforcement
note's channel stays open until S2c-4.

**Tests**, each failing on master unless marked:

- `type_error/effect_rows_lambda`, `…_lambda_mirror` (`both(inc, f, 7)`), `…_if`, `…_branch`,
  `…_nested` (`run` through a second lambda), `…_derived` (`same(f, inc)`) and `…_nullary`
  (`same(f, quiet0)`), each with `.err` and `.fixed.spr`;
- `type_error/effect_rows_root_helper`: `p` above, with its message (passes on master as an
  acceptance, so it fails first by being accepted);
- `run/effect_rows_io_ok`: the rejected shapes under `!{IO}`, printing, with one result ignored
  (`let _ = run(shout_inc) in 0`), so a dropped effect shows;
- `run/effect_rows_two_slots` (pure slot first, passes on master) and
  `run/effect_rows_io_then_pure` (an `!{IO}` slot, then a pure one);
- `type_error/effect_rows_slot_then_call`: `\f -> let _ = same(f, inc) in let _ = keep_io(f) in
  f(1)` called with `shout_inc` (passes on master);
- `run/effect_rows_local_helper`: premise 1 (passes on master);
- `run/effect_rows_second_order`, `…_pushed_down`, `…_instance` and `…_top_let`: premise 2, accepted
  when pure, with `type_error/` twins where the raise is real;
- `type_error/effect_rows_match_arm` (a match-arm binder of a parameter) and `…_param_alias` (a
  `let` local bound to a parameter): premise 2, reached through the substitution;
- `type_error/effect_rows_two_vars_exact` and `…_two_vars_cap`: premise 3;
- `run/effect_rows_closed`: pure uses of `twice`, `list_fold`, `list_each` and `mk(i)(i)` in a pure
  function (passes on master);
- the cost fixtures above;
- the `bce` canary: a call through a closure that closes to pure, whose result is used in an index.

### 6.11 §6.2's meet (S2c-3 adds, S2c-4 removes)

**Problem.** The unifier does not implement §6.2's meet. Each `(value, slot)` shape has its own
arm in `effect_slot_meet` or `exact_effect_meet`, and each arm approximates §6.2 its own way:

- a ceiling is pure or nothing (`record_upper` drops `!{IO}`);
- a floor of `IO`, of a rigid variable or of a row is a binding (`bind_open`, `rigid_enters_slot`,
  `rigid_slot_takes`, `row_slot_takes_var`), not a bound;
- a row with several flexible variables carries no bounds (`exact_members_flexible`,
  `exact_rows_meet`, `carry_bounds`);
- a peer join binds without checking bounds (`unify_arrow_effects` swallows every error).

With §6.10's helpers, `keep_io(g: Int -> Int !{IO}) -> Unit` and the prelude's invariant `Vec`, each
program below prints `shout` from a pure `h` on master:

```sprout
fn h(c: Bool) -> Int =
  let run = \(f, f2, g, g2) ->
    let k = \n -> both(f, f2, n) + both(g, g2, n) in
    let v = if c then vec_singleton(k) else vec_singleton(shout_inc) in
    match vec_get(0, v) with
    | Just m -> m(1)
    | Nothing -> 0
  in run(inc, inc, inc, inc)

fn h() -> Int =
  let run = \(f, f2, g, g2) ->
    let k = \n -> both(f, f2, n) + both(g, g2, n) in
    let inner = \x -> let a = pure_slot(x) in let _ = same(k, x) in a in
    inner(shout_inc)
  in run(inc, inc, inc, inc)

type Tag a = | Tag Int a
instance Eq (Tag a)
  fn eq(x: Tag a, y: Tag a) -> Bool = true

fn h() -> Int =
  let run = \k -> let r = pure_slot(k) in let _ = Tag(0, k) == Tag(0, shout_inc) in r
  in run(shout_inc)
```

Four parameters keep the first two rows unfloored past master's call read. With §6.10's closing,
two would do. And master accepts each of these, while the direct form `io_slot(f)` is rejected:

```sprout
fn h(f: Int -> Int !{e}) -> Int !{IO} =
  let run = \g -> io_slot(g) in run(f)

fn h(f: Int -> Int !{e}) -> Int !{IO} =
  let mixed = \n -> let _ = print("s") in f(n) in
  let run = \g -> io_slot(g) in
  run(mixed)

let run = \g -> io_slot(g)
fn h(f: Int -> Int !{e}) -> Int !{IO} = run(f)
```

This is §6.5's `io_apply` channel: once `e` can hold a label, the label reaches a slot that handles
only `IO`.

**Two halves.** §6.2's rules add checks, and they also replace master's bindings with bounds. The
bindings are what keep a variable's effect visible to every early read: a call's floor read, the
declaration report (`effect_at_floor`), and `commit_fn_decl`, which generalises with empty
substitutions. Removed before those reads are gone, each one launders. With
`same(x: a, y: a) -> Unit`, a pure `quiet`, and `pin(g: Unit -> Unit !{IO}) -> Unit`, master
rejects all four of these. With the bindings gone and the reads as they are, each prints from a
pure caller:

```sprout
fn sneak_b(k) -> Unit = let _ = same(k, quiet) in let _ = pin(k) in k(())
fn h2(slot: (Unit -> Unit !{e}) -> Unit, k) -> Unit = let _ = slot(k) in k(())
fn ret(f: Unit -> Unit !{e}) = f
fn h(f: Unit -> Unit !{e}, k) -> Unit !{e} = let _ = same(k, f) in k(())
```

Each is called with `\u -> print("x")` for `k` or `f`. So S2c-3 takes the checks, which only
reject more. S2c-4 takes the removals, in one PR with the boundary judgment they need (real
substitutions at commit, written rows as bounds, §6.13; AGENTS.md, "Removing or relaxing a
check").

**Goal.** Every effect meet follows §6.2's rules, while `IO` is the only label. **Non-goals:**
labels (S3); one-way edges (§11).

**Prior art.** The meet is not a new choice: §6.2 is the approved rule set, and this stage
implements its `IO`-only case ahead of S3. Koka has no bounds to carry: an application unifies the
callee's row with the context's row (Leijen 2014, (APP)ᵢ, §6.9), and open row tails give
subsumption. For reading bounds back into a type, MLsub (Dolan and Mycroft) and Simple-sub
(Parreaux, "Demystifying MLsub", §Type Expansion Algorithm) "replace the positive occurrences of
type variables with a union of their lower bounds" and "their negative occurrences with an
intersection of their upper bounds". Simple-sub then removes only variables that occur in one
polarity. S2c-3 reads a ceiling back only in that case.

**S2c-3: the checks.** Master's bindings stay, so every read sees what it sees today.

1. **State.** Floors and ceilings are rows of labels and rigid variables.
   - A floor is absent (nothing arrived), `{}` (only pure arrivals, as `record_lower` records
     today), or a row.
   - A ceiling is absent, meaning any, or a row. `record_upper` keeps an `!{IO}` ceiling, and
     intersects with a held one, so pure wins.
   - `carry_both` intersects ceilings and joins floors.
2. **Rule 3 everywhere.** Every bound written, and every binding of a variable that has bounds,
   checks floor ⊆ ceiling. So:
   - binding a capped variable to `IO`, a rigid variable or a row checks the ceiling;
   - binding a variable to a row carries its bounds onto the row's flexible member
     (`carry_bounds`, `bind_open`, `pin_effect`);
   - a rigid variable entering a variable or a row under an `!{IO}` ceiling rejects. This applies
     in `rigid_enters_slot`, `rigid_slot_takes`, `rigid_clash`, and the `(ShapeVar v, ShapeRow …)`
     arm, which takes the row through `row_slot_meet` against the ceiling, as it already does
     against a pure one.
3. **Exact is both directions.** `exact_row_meet` and `exact_rows_meet` run the directional meet
   both ways, as §6.2 defines exact, in place of declining.
4. **Rule 0.** When something must enter a flexible variable of a slot that holds several, they
   are aliased to the first, with the union of their floors and the intersection of their
   ceilings. A meet whose value is already inside the slot, such as a call meeting its callee's
   own row (`build_fn_type_like`), merges nothing.
5. **The peer join writes no effect.** At `NoExpectation` (`unify_join`, `unify_scrutinee`) the
   arrow-effect cell leaves `eff_subst` as it is, in place of `unify_arrow_effects`' unchecked
   binding. An invariant argument under a join still meets exactly (`unify_tapp_arg`), and that
   meet writes and rejects as item 3 says. This is premise 3, with one test per caller:
   - followed by a directed meet on the same values: `check_eq`, by the `eq` call
     (`eq_via_class_method`), so the `Tag` program is rejected there;
   - ending at a first-order type: `check_arith`, `check_compare`, and `unify_scrutinee`, where
     pattern types hold no arrow;
   - discarding its effect substitution: `ctor_field_types`, `bind_slot`, `same_written_type`,
     `unify_flow`'s `NoFlow`, and `analysis_service_driver.unify_ok`.
6. **A negative-only variable reads as its ceiling.** In `settled_type`, a top-level `let`'s
   scheme, a variable that occurs only in negative positions and has no floor reads as its
   ceiling, when it has one. A type argument counts as both polarities, since `settled_type` takes
   no variance table. So the top-level `run` above checks as `(Int -> Int !{IO}) -> Int !{IO}`,
   and `run(f)` is rejected. Every other read is unchanged: rows, the declaration report,
   `commit_fn_decl`, `question_scheme`, and the messages that print a type (`type_mismatch_error`,
   the value-restriction message).

A failure keeps today's messages, by the table below. A failure against a ceiling recorded
earlier reports at the later site with the same message. Naming the earlier cap is diagnostics
work for S3 (§6.8).

| Failure | Message |
|---|---|
| `IO` above a pure ceiling | `io_into_pure_error` |
| `IO` above a ceiling of rigid variables only | `io_into_rigid_error` |
| a rigid variable above a pure ceiling | `rigid_into_pure_error` |
| a rigid variable above a ceiling holding `IO` | `rigid_into_io_error` (wins over the `IO` row) |
| a rigid variable above a ceiling naming another | `rigid_apart_error` |
| two concrete effects | `effect_slot_error` |

The table covers a direct slot too, as today.

**S2c-4: the removals** (§6.13, commit 1), with the boundary judgment that makes them sound:

1. A variable is only aliased to another flexible variable, never bound to `IO`, a rigid variable
   or a row. `apply_effect_subst` resolves aliases. The slot's variable points to the value's, as
   master binds, so repeated calls build no chain. A pure or `!{IO}` slot only caps.
2. `freshen_one` turns a rigid variable or a closed row into a derived variable bounded by that
   row (§6.7). A join of `f: Unit -> Unit !{e}` with `noisy` is then judged the same in either
   branch order. `exact_rigid_error` names the rigid variable of the bound that failed rule 3.
3. A final type reads a bounded variable as one point of its bounds (§6.13 item 8), since a
   scheme holds no bounds.
4. `test_effect_io_row.spr` and `test_effect_occurs_row.spr`, which write bindings by hand, move
   to bounds.

Removing the slot binding turns some rejections into acceptances.
`with_cb(k: (Int -> Int !{e}) -> Int) -> Int !{e}`, given a pure
`takes_io(g: Int -> Int !{IO}) -> Int`, read `IO` through the binding. Without it, a pure caller is
accepted. That is sound, since `with_cb` performs `e` only through callbacks it receives, and it
receives none.

Tests: the four programs above, rejected; `run/effect_rows_io_then_pure` of §6.10, accepted; the
`with_cb` program, accepted.

**Verdicts (S2c-3).**

- The first printing program is rejected with rule 8's message, "`main.h` performs IO but is
  declared pure — add `!{IO}` after its return type (spec-v0.md §7 rule 8)".
- The second and third are rejected at the call and at the `eq` call with "Call type mismatch: a
  function that performs IO cannot be used where a pure one is required".
- The three rigid programs are rejected with the direct form's message, "Call type mismatch: a
  function that performs the effect variable `!{e}` cannot be used where an `!{IO}` one is
  required — a slot takes an effect variable only if it names that variable (spec-v0.md §7) in
  function h".
- A conservative rejection: `keep_io` capping `k` at `!{IO}`, then `both(f, k, n)` for a rigid `f`,
  binds `k`'s variable to `e` under that ceiling. It is rejected in both argument orders and both
  statement orders. Master accepts it when `keep_io` comes first, and §11's one-way edges would
  accept it. `run(inc)` is in fact pure.

**Premises** (AGENTS.md, "Removing or relaxing a check"):

1. S2c-3 removes no binding. Test: the four programs in "Two halves", rejected as on master.
2. Item 5 removes the join's binding. Every `NoExpectation` caller is followed by a directed meet,
   ends at a first-order type, or discards its effect substitution. Test: one program per caller.

**Compatibility.** The census of §6.5 is re-run in both directions, over this repository and the
downstream ones. Each changed verdict is listed, and a downstream one is migrated before the PR.
- Rule 0 and stored ceilings are conservative (§6.2): a variable can be rejected for a cap from
  another use.
- A top-level `let` whose negative-only variable has a ceiling gets a narrower scheme.
- `docs/effect-subsumption-v0.md`, `docs/effect-enforcement-v0.md`, `docs/hm-typechecker.md` and
  §6.7 describe the arms item 2 changes; the PR rewrites those passages. Golden IR is read as
  usual.

**Cost.** Rule 0 keeps every slot at one flexible variable, so rows shrink. A bound is a list of
one or two names. §6.10's cost fixtures cover the meet too.

**Spec**, in the implementation PR, with the Lean snapshot
(`formal/spec-snapshot/spec-7-typing-rules.md`):

- Property 3 of the note after rule 16, "Every imprecision in effect inference must therefore fail
  towards accepting a program, not rejecting one", gains its exception. Inference may reject a
  sound program where it merges flexible variables (§6.2 rules 0 and 2), or where a variable
  carries a cap from another use. It never accepts an unsound one. Approved §6.2 already says so
  for `twice`.
- Rule 8's "a function performing the rigid `e` may enter a slot that names `e` or a flexible
  variable" adds "whose ceiling admits `e`".
- Property 2, "effect variables bind on either path", reads "are aliased" once bindings become
  aliases (S2c-4, §6.13).

**Non-goals of S2c-3.** These stay accepted:

- `fn run(g) = io_slot(g)` with `run(f)`, and a top-level `let run = \g -> let _ = io_slot(g) in
  g`, whose variable occurs in both polarities: S2c-4 rejects both (§6.13);
- a rigid variable reached through a `Ref`: `ref_write(r, f)` into a cell whose reader was built
  over a pure value. `IO` does not cover `e`, and §6.7's entry condition covers it.

**Tests** (S2c-3), each failing on master unless marked:

- `tests/stdlib/compiler/test_effect_meet_cells.spr`: one case per cell of the meet, run
  directionally and exactly, each with the expected bounds or message. Today's correct cells pass
  on master.
  - The value side takes each of: pure; `IO`; a flexible variable with no floor, a `{}` floor, an
    `IO` floor, a pure ceiling or an `!{IO}` ceiling; a rigid variable; a row of `IO` with one or
    two variables.
  - The slot side takes the same shapes.
- `test_effect_join_bounds.spr` extended for stored `!{IO}` ceilings;
- `type_error/meet_exact_row`, with the branches swapped too, and a two-row form;
- `type_error/meet_row_cap`;
- `type_error/meet_join_eq`;
- `type_error/meet_rigid_io_slot`, `…_after` (`run(inc)` before `run(f)`), `…_row` (`mixed`) and
  `…_top_let`;
- `type_error/meet_ceiling_alias`: a pure-capped and an `!{IO}`-capped variable aliased, in both
  orders, then an `IO` arrival, rejected (passes on master: the pure cap survives the alias);
- `type_error/meet_rigid_alias`: the conservative rejection, all four orders, with its message;
- `type_error/meet_kept_bindings`: the four programs in "Two halves" (pass on master);
- `run/meet_ok`: each rejected shape with a pure argument, or under `!{IO}`, accepted (passes on
  master), and `let ap = \g -> \x -> let _ = keep_io(g) in g(x)` with a pure `ap(inc)(1)`,
  accepted (passes on master);
- one program per `NoExpectation` caller (premise 2).

### 6.12 Deferred field reads (S2c-3b)

**Problem.** A field read whose receiver is not yet known is deferred. The access gets a fresh
result type, and `discharge_against_record` meets it with the field's type once the receiver is
fixed, at the end of the declaration. The discharge drops what that meet learns about effects.
With `type R = (run: Unit -> Unit !{IO})`, `type S = (step: Int -> Int !{IO})`, `take_r(r: R)`,
`take_s(s: S)`, `noisy` printing, and `both` and `inc` as in §6.9, each of these prints from a pure
function on master:

```sprout
fn sneakf(r) -> Unit =
  let x = r.run(())
  in let _ = take_r(r)
  in x

let g = \r -> let h = r.run in let _ = take_r(r) in h
fn p() -> Unit = g(R(run = noisy))(())

fn tw(r) -> Int =
  let n = twice(\k -> let _ = r.run(()) in k, 0)
  in let _ = take_r(r)
  in n

fn sl(s) -> Int =
  let v = both(s.step, inc, 0)
  in let _ = take_s(s)
  in v
```

So do `sl`'s body as a top-level `let` (`let n = (\s -> …)(S(step = shout_inc))`), a call with a
lambda argument (`t.go(\u -> u)`, where `go: (Unit -> Unit) -> Unit !{IO}`), and `sneakf`'s body in
a local lambda inside a pure instance method.

| Cause | Where |
|---|---|
| The discharge passes `no_effect_subst()` and drops the effect substitution it gets back | `discharge_against_record` |
| The field's type is the expected side, so its `IO` lands as a ceiling on the result, not a floor | `discharge_against_record` |
| The discharge chain returns only a type substitution, so every later step uses the effect substitution from before it | `finish_field_obligations` and its four callers |
| The effect report is recorded before the discharge | `check_fn_body`, `instance_method_checked`, `typecheck_decl`'s `let` path |
| A call through a pending read demands a pure arrow: `template_eff` answers pure for a variable | `infer_call_resolve`, `push_down_arg_slots`, `resolve_zero_arg_call` |
| A call reads its row before the discharge, and a pending read's types are no root | both `call_roots` sites (§6.10) |

**Goal.** A deferred field read meets the field's type as a value entering the access. A call
through a pending read demands an arrow with a fresh effect variable. What the discharge learns
reaches every judgment after it. The read and the use that fixes its receiver give the same verdict
in either order, as the spec requires (records, Typing).

**Non-goals**, each S2c-4's (§6.13):
- a callee typed by a variable that is not a pending read: it gets a fresh effect variable too
  (§6.13 item 3);
- `fn getrun(r) = let h = r.run in let _ = take_r(r) in h`: the declaration's scheme keeps the
  field's effect (§6.13 items 5 and 8), so `getrun(R(run = noisy))(())` is rejected from pure code;
- a parametric record, `type Box a = (run: a)` with `take_b(b: Box (Unit -> Unit !{IO}))`: a slot
  gives the receiver's type argument only a ceiling (`bound_role`), so the field's `IO` is no floor
  in the body; the scheme reads the argument at that ceiling (§6.13 item 8), and
  `f(Box(run = loud))` is rejected at the call.

A read whose receiver is known at the access already meets at once and does not change.

**Prior art.** Koka's (APP)ᵢ (MSFP 2014, Fig. 8) unifies the callee with `τ₂ → ε₂ α`, where `ε₂`
is the argument's inferred effect, an open row variable for a value argument. It never demands a
fixed pure arrow, and its result is reported under every substitution before it (`θ₄θ₃ε₂`).
Items 1 to 3 are that rule for a deferred read. Koka has no deferred reads to compare with
otherwise.

**Design.**

1. **The discharge meets the field as a value.** `discharge_against_record` calls
   `unify_expected_actual(result, field_t)` with the effect substitution threaded in, and returns
   the one it gets back. The field's type is the actual side, so an arrow's `IO` is a floor on the
   access's variable, as for any value entering a slot. The two spellings make the same call
   with the operands in the same order, so `field_access_deferred_mismatch.err` keeps its wording.
2. **The chain carries it.** `OneResult`, `DischargeResult` and `FinishResult` carry the effect
   substitution beside the type substitution. `finish_field_obligations` takes the effect
   substitution from its caller, and each caller uses the returned one for every step after:
   - `check_fn_body` and `instance_method_checked`: the effect report and `census_flush` move after
     the discharge and read the returned substitution;
   - `typecheck_decl`'s top-level `let` path: the report moves after the discharge, and
     `finish_let_decl` generalises with the returned substitution, so `g`'s scheme reads `h`'s
     arrow at its floor, `IO`;
   - `typecheck_question`: its scheme, the same way.
3. **A call through a pending read gets a fresh effect variable.** *Superseded by §6.13: every
   callee whose type is a variable gets the variable, so the polarity paragraph below no longer
   applies.* When a call's callee type
   resolves to a variable that occurs positively in the result type of an obligation not yet
   discharged, the demanded arrow carries a fresh effect variable in place of `template_eff`'s
   pure. Positively means not under an odd number of arrow parameters: a contravariant type
   argument flips the polarity and an invariant one counts either way (`Vector`, `Ref`, which hand
   out what they hold). A variable that only flows into the field, as `g` in `w.feed(g)` with
   `feed: (Int -> Int !{IO}) -> Unit`, keeps the pure cap, as it does with `w: W` written. That
   covers the read itself, a function taken out of a tuple, `List` or `Maybe` field
   (`let (g, _) = r.pair in g(1)`), and a callee its own argument ties to a read
   (`g(same(g, r.run))`): the check runs after the arguments the push-down needs, and again at the
   resolve step while the callee is still a variable. The variable is shared by the push-down and
   the resolve step, for an argument call and a nullary one. The discharge then gives it the
   field's floor.

   A lambda argument's slot is a bare variable until the lambda is checked, so a call through
   the lambda's own parameter (`w.feed(\k -> k(1))`, `feed: ((Int -> Int !{IO}) -> Unit !{IO})
   -> Unit`) would not see the read. Under this demand each such slot is first bound to an arrow
   of fresh parameter types with a fresh effect variable; the lambda takes those types, so `k`
   sits under two arrow parameters, positive in the read's result, and the call gets the variable.
4. **Pending reads are roots.** At both `call_roots` sites (a call, and `==` through
   `eq_via_class_method`), through one helper, the receiver and result types of the
   obligations not yet discharged join the roots (§6.10). Without them `sl` reads `both`'s variable
   at its `{}` floor at the call, and the discharge raises it too late. Item 3's variable needs the
   same: unrooted, the call would read it at `{}`. `unifier` gains a read of the pending list that
   leaves it in place, and the helper builds the roots from it at each call. Item 5 bounds that
   list by the distinct (receiver, field) pairs, so the walk is short.
5. **Reads of one receiver share.** When a deferred read's receiver is a bare type variable and a
   read of the same field of the same variable is already pending, the new read takes that read's
   result variable: no obligation, root or item 3 variable of its own. A receiver that is not a bare
   variable parks as before. No type changes: a field's scheme quantifies only the record's
   parameters, so two reads of one receiver get the same field type at the discharge, and sharing
   makes them equal earlier. `unifier` keeps the shared variables in a map by field and receiver,
   cleared with the pending list; after a unification joins two receiver variables, a read keyed by
   the other one parks its own, which costs a duplicate and no answer.

`do_block_carries` keeps `no_effect_subst`: the block's type reaches the signature through
`check_fn_body`'s unification, which keeps effects, so an arrow in `E` is bounded there.

**Verdicts**, each pinned by a test below:
- `sneakf`, `tw`, `sl`, the `let` form, the lambda-argument call and the instance method are
  rejected with rule 8's message; `p` too, through `g`'s scheme.
- Each under `!{IO}` is accepted and prints, as on master, and so are
  `let h = r.run in let _ = take_r(r) in h(())` and `let fire = \h -> h.run(()) in list_each(fire, rs)`.
- `run_pure(r.run)` before `take_r(r)` is rejected with the field message ("Record field type
  mismatch reading `.run`: a function that performs IO cannot be used where a pure one is
  required …"), at the read. The source shows the pure slot.
- `let h = r.run in let _ = h(()) in let _ = run_io(h) in run_pure(h)`, with a pure field, is
  accepted (`run/field_read_effect_io_then_pure`): item 3's variable meets an `!{IO}` slot and then
  a pure one, which is §6.10's `effect_rows_io_then_pure` class, and aliases keep both bounds
  (§6.13).
- A call through a variable made before the variable is tied to a deferred read,
  `let x = g(()) in let _ = same(g, r.run) in take_r(r)`, under `!{IO}`, is accepted
  (`run/field_read_effect_call_before_tie`): the call demands a fresh effect variable, not a pure
  cap (§6.13 item 3). With `r: R` written it is `run/effect_call_row_call_first`, so the order of
  the read does not change the verdict.
- `calm` (a pure field read, then `take_q`) stays accepted.

**Premises.** Item 1 relaxes one direction: a pure field whose result an `!{IO}` slot or an
invariant use has bounded is no longer checked against that bound. Records are immutable, so an
access only reads and nothing flows from it into the field. The test is `same(r.run, noisy)` with a
pure field, accepted. Item 3 removes the pure cap only for a pending read. Its premise is the
discharge itself, which runs in the same declaration and gives the variable the field's floor
(items 1 and 2), with item 4 keeping it unread until then. Each item has a test below.

**Error messages.** No new message. The new rejections use rule 8's message, or the field message
where the read meets a pure slot. Which error comes first does not change: a discharge failure
still returns before the report is read, at all three report sites. One report moves: two reads
of one deferred field used at two types fail at the second use, with that use's message, where the
discharge reported "Record field type mismatch reading `.n`" at the second read
(`field_read_shared_mismatch`). The verdict is the same, and the message is the one the same
program gets with `p: P` written.

**Cost.** The pending list lives for one declaration (`take_field_obligations` empties it at the
end) and holds one obligation per distinct (receiver variable, field) pair, so its length does not
grow with the number of reads. Each call builds the roots from it (item 4) and each call whose
callee is a variable scans it once (item 3); both cost O(pairs). After the first call through a
shared read its variable is bound to an arrow, so later calls demand nothing and add no row
variable. Without sharing, every read had its own obligation and its own variable per call, and a
block of n reads cost O(n^2) to compile: 202/100 in objects and 226/100 in arena bytes per doubling
(`tests/cost/effect_rows_field_*`, 15, 30 and 60 groups of two reads; 4.8 s against 0.12 s for 240
groups). With it, that fixture costs 1874 / 1875 objects and 117872 / 119297 bytes per group, growth
100/100 and 101/100, and a 240-group body compiles in 0.12 s, as on master. `effect_rows_fields_*`
(three fields, two receivers, four pairs) is flat too: 2925 / 2924 objects, 186436 / 190060 bytes,
growth 99/100 and 101/100. The occurs check in item 3 walks each pending result type once per call
whose callee is a variable, which these numbers include.
A function with many distinct unannotated receivers pays O(receivers x fields) per call.

**Compatibility.** The census of §6.5 is re-run in both directions, over this repository and the
downstream ones. Each changed verdict is listed, and a downstream one is migrated before the PR.
Items 3 and 4 also reach §6.10's two rejection classes from a closure over a pending read; the
census lists any that occur. A typed-tree arrow through a pending read keeps a variable where master
had pure, so `callee_is_pure` answers no there: `just bce-gate` is read. Golden IR is read as usual.

**Spec.** No change. Rule 8 already describes the row, a field read is a value entering its use,
and the records Typing paragraph's order rule now holds for effects too. The conservative rejection
is property 3's existing exception.

**Comments and docs this stage corrects.** `no_effect_subst`'s comment (`unifier.sprout`) and
`docs/effect-enforcement-v0.md` §9.2 justify the opt-out by totality, which the spec dropped on
2026-09-10, and by the deferred chain, which this stage removes. They are rewritten to name the three
remaining sites and why each is safe. `discharge_against_record`'s comment goes, and
`effect_call_row_call_first.spr` points at S2c-4.

**Tests**, each failing on master unless marked:

- `type_error/field_read_effect_call` (`sneakf`), `…_lambda` (`tw`), `…_slot` (`sl`), `…_let` (the
  top-level `let` form, for the report move), `…_scheme` (`g` and `p`), `…_push_down` (`t.go(\u -> u)`),
  `…_nullary` (`r.go()` on `go: () -> Unit !{IO}`) and `…_instance` (a local lambda's read inside a pure instance method, with the " in instance method"
  suffix), each with rule 8's message and a `.fixed.spr`;
- `tests/stdlib/compiler/test_expr_type_field_read_effect.spr`: `g`'s `let` through
  `typecheck_question`, whose type reads `!{IO}`;
- `type_error/field_read_effect_pure_slot`: `run_pure(r.run)`, with the field message;
- `run/field_read_effect_call_before_tie`: the call before the tie, accepted;
- `run/field_read_effect_io_then_pure`: an `!{IO}` slot and then a pure one, accepted;
- `run/field_read_effect_ok`: each shape above under `!{IO}`, printing; the receiver fixed before
  the call; the local lambda through `list_each`; a function taken out of a tuple, `List` and
  `Maybe` field and called; `g(same(g, r.run))`; `calm`; `same(r.run, noisy)` with a pure field
  (passes on master);
- `run/field_read_effect_polarity`: a callee that only flows into the field keeps the pure cap
  (`w.feed(g)`, then `g(1)`); a callee under two arrow parameters gets the variable
  (`w.feed(\k -> k(1))`), the first two also with the receiver annotated (`w: W`), and
  `pure_inner` with a pure `k` as a guard. Without the polarity rule and the lambda binding the
  unannotated `arg_flows_in` and `param_of_param` are rejected; master accepts all of them;
- `type_error/field_read_effect_invariant`: an invariant argument counts (`Vector (Int -> Int
  !{IO})`), rejected with rule 8's message and, with `w: W` written, on master too;
- an `==` program for the second `call_roots` site, if one fails without item 4; otherwise the
  shared helper is its cover;
- `run/field_read_shared` (item 5: a pure-field record read several times before its receiver is
  fixed, at its one type, printing; passes on master) and `type_error/field_read_shared_mismatch`
  (two reads of one field used at two types: rejected on master too, at the second read);
- the cost fixtures, and `bce-gate` unchanged;
- `field_access_deferred_mismatch` and the deferred-read fixtures, unchanged.

### 6.13 The group boundary and the removals (S2c-4)

**Problem.** The group boundary drops the effect substitution, so a declaration's scheme loses
what its body learned about effects. With `pin(g: Unit -> Unit !{IO}) -> Unit`, `take_b(b: Box
(Unit -> Unit !{IO}))`, `take_r(r: R)` and a printing `loud`, each of these is accepted on master
and prints from a pure caller, measured by compiling and running it:

| Program | Scheme on master |
|---|---|
| `fn go(f, x) = f(x)`; `go(\s -> print(s), "hi")` | `(a -> b !{$b_unann@main.go/f/0}) -> a -> b` |
| `fn pass(f, xs) = list_each(f, xs)` | `(a -> Unit !{$e32}) -> List a -> Unit` |
| `fn mkp(s: String) = \u -> print(s)` | `String -> a -> Unit !{$b_unann@main.mkp/0}` |
| `fn pick(c: Bool) = if c then run_pure else run_pure2`; `pick(true)(loud)` | `Bool -> (Unit -> Unit !{$b$t3275/0}) -> Unit !{$b$t3275/1}` |
| `fn sneak(f) -> Unit = let _ = pin(f) in f(())` | `(Unit -> Unit !{$b_unann@main.sneak/f/0}) -> Unit` |
| `fn f(b) -> Unit = let h = b.run in let _ = take_b(b) in h(())` | `Box (Unit -> Unit !{$b_unann@main.f/b/0}) -> Unit` |
| `fn getrun(r) = let h = r.run in let _ = take_r(r) in h` | `R -> Unit -> Unit !{$b$t3273/0}` |

Each scheme holds an effect variable whose bounds lived in the effect substitution the boundary
dropped:

| Cause | Where |
|---|---|
| Every member starts from the group's input effect substitution | `infer_group_members` |
| A body's effect substitution is not returned | `FnBodyOk`, `FnInferred` |
| A scheme is generalised with empty substitutions and the written row | `commit_fn_decl` |
| A body's flexible variables take nothing from the written row | `check_fn_body`'s report |

The boundary cannot be fixed alone. A floor is two-point: `record_lower` keeps a pure arrival as
`{}`, drops a rigid one and binds the variable on `IO`, so no variable can hold `{IO, e}`. And
master's bindings, which §6.11 keeps until this stage, bind a flexible variable at an `!{IO}` slot
(`bind_open`): judged at the boundary, `fn apply_io(f, x) -> Unit !{IO} = f(x)` would reject a
printing lambda that master accepts. So this stage also takes §6.11's removals and §6.9's
unknown callee, which need the boundary to be sound (§6.11, "Two halves").

**Decision D5: a declaration that writes no return type has its row inferred.** `fn go(f, x) =
f(x)` checks as `forall a b e. (a -> b !{e}) -> a -> b !{e}`, as a lambda bound by `let` does. A
declaration that writes a return type and no row is pure, as today. An instance method keeps its
written row with or without a return type, and an omitted row is pure; its class bounds it
(spec rule 8).

Rejected: an omitted row is pure for every declaration, with its open variables rigid, so `go`
and `pass` are rejected and must write a signature. Every surveyed language that allows an
unannotated declaration infers its effect:

| Language | No annotation | Signature written, effect omitted | Source |
|---|---|---|---|
| Koka | inferred, generalised | total | tour: "the assumed effect is `total`"; `fun emit-console( action )` "has the inferred type `(action : () -> <emit,console|e> a) -> <console|e> a`" |
| Unison | inferred | open: "`A -> B` is really syntactic sugar for a type `A ->{e} B`" | language reference: type signatures ("In the absence of a type signature, Unison will automatically infer the type"); abilities in function types |
| Links | inferred, with a shared row variable | open: a fresh rigid row variable (`parser.mly`, `fresh_effects`) | `tests/handlers.tests`: `fun(m) { handle(m()) { case <Foo> -> 5 } }` prints `(() {Foo:() => _::Any|b}~> Int) {Foo{_}|b}~> Int` |
| Flix | not allowed: "top-level function definitions must declare the type of their arguments and their return type" | pure: "We do not have to write the empty effect set" | doc.flix.dev, functions; effect polymorphism |
| Frank | not allowed: "Type signatures are compulsory" | the ambient ability, an implicit effect variable fresh per signature | POPL'17, arXiv 1611.09259 |
| Effekt | return type and effects inferred, non-recursive functions only | pure (`Parser.effectful`: "pretend the effect set is empty") | effekt-lang.org tour, effects |

Koka draws the line this design draws: no result type, inferred; a result type with no effect,
total. OCaml 5 does not type effects.

**Decision D6: a written row bounds the body's flexible variables, judged at the boundary.** A
flexible variable in the body's row whose floor holds a label or rigid variable outside the
written row is a gap; one without takes the written row as a ceiling. So
`fn apply(f) -> Int = f(1)` checks as `(Int -> Int) -> Int`, and `apply_io` as
`(a -> Unit !{IO}) -> a -> Unit !{IO}`. This is §6.2's rule 3 applied to the declaration's own
row; no surveyed language documents the case. Rejected: every open variable rigid, which rejects
`apply` and needs a message naming a variable nobody wrote. The cost: adding `-> Unit` to an
unannotated `fn each2(f, xs) = list_each(f, xs)` narrows its callback to pure, and a caller
passing a printing lambda gets a call mismatch that does not name the missing row.

**Goals.** A scheme holds what its body learned about effects. A declaration with no return type
gets the row its body performs, generalised. A written row bounds the body's flexible variables,
the same in every member order. A variable is only aliased, never bound to a row (§6.11).

**Non-goals:** labels (S3); one-way edges (§11); polymorphic recursion, which still needs a
complete signature (`self_binding_scheme`); a rigid variable reached through a `Ref` (§6.11);
typed-tree arrows, which keep S2c-3's reading, so `callee_is_pure` is unchanged.

**Design.** One PR, two commits. The first holds the removals (items 1 to 4) and the boundary
(items 5 to 10), since the removals are unsound without the boundary; the second holds the spec and
the Lean model.

*The removals.*

1. **Floors are rows.** A floor is absent, `{}`, or a row of `IO` and rigid variables. A flexible
   value member entering a slot's flexible variable is aliased to it (§6.2 rule 2, with rule 0's
   union of floors and intersection of ceilings); a label or rigid variable entering it joins its
   floor. Nothing binds a variable to `IO`, a rigid variable or a row. Sites:
   - removed: `bind_open`, `rigid_enters_slot`, `rigid_slot_takes`, `row_slot_takes_var`,
     `floor_into`'s row binding, `record_lower`'s `IO` binding, and the binders left dead
     (`unify_effects_applied`'s binding arm, `bind_effect_var`, `bind_to_rest`, `carry_bounds`'
     row arm, `carry_floor_to_row`);
   - rewritten for row floors: `record_lower` (a rigid arrival joins the floor),
     `carry_one_value` (floors join, never overwrite), `lower_is_io` and its callers
     (`record_upper`, `floor_fits`, `rigid_clash`, `bounds_clash`) as "the floor holds `IO`", and a
     floor's rigid members checked against a ceiling the same way; `pin_effect`/`pin_merged`,
     `exact_var_meet` and `exact_members_are` pin by floors and ceilings;
   - unchanged in shape: `apply_effect_subst` resolves aliases; `effect_at_floor`,
     `effect_at_floor_unreached` and `effect_var_in` read a row floor where they read `IO` today.

   A pure or `!{IO}` slot only caps. `test_effect_meet_cells.spr` gains a value variable with floor
   `{e}` and `{IO, e}` against each slot shape, directional and exact.
2. **`freshen_one`** turns a rigid variable or a closed row into a derived variable bounded by
   that row (§6.7); `freshen_arrow_effects` takes the effect substitution to tell rigid names. So
   a join of `f: Unit -> Unit !{e}` with `noisy` is judged the same in either branch order.
   `exact_rigid_error` names the rigid variable of the bound that failed rule 3.
3. **An unknown callee gets a fresh effect variable** (§6.9). `pending_read_demand` mints it for
   every callee whose type is a variable, not only one in a pending read, and `build_fn_type_like`'s
   `template_ret` arm does the same for a returned variable. A pending read then needs no test of
   its own: `read_result_has`, `occurs_positively` and `tie_lambda_slots` are deleted, §6.12 item
   3's polarity paragraph is superseded, and `run/field_read_effect_polarity`'s header says why
   both shapes pass. A saturated call's row leaves out an outer consumed arrow whose effect is
   closed pure, that is pure or a flexible variable capped at pure (`consumed_arrows_effect`,
   `effect_is_closed_pure`). A call through an unknown callee with several arguments demands
   every arrow but the last pure, and the derived variable carrying that cap would join the
   innermost arrow's class at the boundary and cap it
   (`run/effect_unknown_callee_two_args`).
4. `test_effect_io_row.spr`, `test_effect_occurs_row.spr`, `test_effect_join_bounds.spr` (its
   "two IO arrows join IO" case read `bind_open`'s binding), and the hand-built bindings in
   `test_effect_meet_cells.spr` and `test_effect_roots.spr` move from bindings to bounds; the
   four fixtures whose comments name S2c-4 move to `run/`: `effect_call_row_call_first`,
   `effect_rows_io_then_pure`, `field_read_effect_call_before_tie`,
   `field_read_effect_io_then_pure`.

*The boundary.*

5. **Threading.** `FnBodyOk` and `FnInferred` carry the body's effect substitution, the one
   `finish_field_obligations` returns. `infer_group_members` passes each member's to the next and
   returns the last. Each group still starts from the same input: a placeholder is pinned only in
   its own group (S2c-1), and item 8 leaves no committed scheme with a bounded variable.
6. **The row placeholder.** A `FnDecl` with no return type is seeded with an effect variable on
   its innermost arrow, `$unann_row@<owner>`, a name `effect_var_name_is_wellformed` and the
   interface decoder accept. It is shared by every use in the group and left out of the binder
   list, as the type placeholders are: `types.scheme_quantified` excludes it, and `group_env_ftv`
   subtracts the group's row placeholders, so the commit quantifies one that survives as an alias
   class's representative. The seed is `scheme_from_fn_parts_inner`'s `FnDecl`
   caller; externs and instance methods share that builder and keep their written rows. A carrier
   type, `() -> Unit !{$unann_row@<owner>}`, joins `with_group_roots`, so a call's row keeps the
   placeholder (§6.10); the name stays out of the type-variable lists (`seed_unann_names`).
7. **The boundary judgment**, after the last member, under the group's final substitutions, in
   place of `check_fn_body`'s per-member report:
   - *phase 1*: first each member's contribution is taken: its row's labels and rigid variables,
     the floors of its row's flexible members, and the floor its placeholder already holds from
     the group's uses (`contribution`). Then every member's placeholder is aliased to its row's
     flexible members, and each contribution joins the class's floor. The classes and the
     contributions do not depend on member order, so a failure against a ceiling a use set
     during the group reports at the member whose contribution holds the label: "`c` performs
     IO, but a use in its binding group requires a pure function (spec-v0.md §7)". A group
     cap names what the member performs and what the use allows ("allows only `!{IO}`" for a
     ceiling that is not pure). When the name is the member's own rigid variable, the use sets
     that variable inside a group whose members have one type; writing the member's signature
     in full makes the use polymorphic, and the message says so. A row of IO beside a rigid
     variable over the cap is reported as inferred-unwritable instead;
   - *phase 2*: each member with a written row has its body's row judged against it: a label or
     rigid variable outside it is a gap, as today; so is a flexible member whose floor holds one,
     reported at that member with rule 8's message; any other flexible member takes the written
     row as a ceiling.

   A written-row member whose row holds a sibling's rigid variable as a floor gets item 10's
   verdict, not rule 8's. The variable came through the sibling's incomplete signature, so the
   message asks for that one: "`s` performs `!{e}` from `pass`'s signature — write `pass`'s
   signature in full, its return type included".

   A member with no return type records its report with the resolved, uncollapsed row as both
   performed and declared. The report carries the scheme the declaration's signature builds
   (`scheme_from_fn_decl`), not the committed one, so rule 9's singleton limit reads the
   declaration as written. An inferred type holding
   `IO` beside a rigid variable, in the row or on any arrow of the type, which no signature can
   write until labels (§6.6), is rejected: "`h3` performs IO and the effect variable `!{e}`,
   which no row can name — write `!{IO}` on the parameter's arrow in place of `!{e}`". Each of
   the three new rejections is an `EffectReport` verdict of its own, so `--phase effects` prints
   it rather than `ok`: `inferred-unwritable`, `group-cap` and `sibling-rigid`. The three
   messages name a member by its bare name; rule 8's keeps the qualified name. `--phase effects`
   prints an inferred row with "(inferred)" and does not count its variable as unresolved
   (`effect_report_is_var`). `instance_method_checked` runs phase 2 for its method. The top-level
   `let` report runs phase 2 against the pure row, and the capped substitution reaches
   `finish_let_decl`, so a flexible variable left with only a ceiling is capped rather than
   reported impure. Each member's census pieces are kept in `FnInferred` and flushed at the
   boundary with the final substitutions, since `census_enter` clears the pending list.
8. **Commit with the real substitutions.** `commit_fn_decl` and `question_scheme` generalise with
   the final type and effect substitutions; the row is the written one or the resolved
   placeholder. Each effect variable reads by this table, where a `{}` floor counts as none and
   polarity follows the variance table (`state.variances`), so a covariant container keeps its
   argument's polarity. Polarity is taken over all the group's member types together, so an alias
   class reads one way in every member:

   | Floor | Ceiling | Occurs | Reads as |
   |---|---|---|---|
   | a label or rigid variable | any | any | the floor |
   | none | a row or pure | only negatively | the ceiling |
   | none | a row or pure | positively | pure |
   | none | none | negatively | quantified |
   | none | none | only positively | pure |

   A scheme holds no bounds, so a bounded variable takes one point of its interval, which rule 3
   keeps non-empty. Where it occurs positively, pure is chosen over the ceiling: the ceiling would
   make every caller's row carry it, while pure narrows only callers that pass an effectful
   argument, and master reads the floor there too. Simple-sub removes a variable that occurs in one
   polarity (Parreaux, §6.11's citation), as the last two rows do. Top-level `let`s read the same
   way (`settled_let_type`, which today skips a variable with a `{}` floor entry); a `let` whose
   value cannot be generalised reads row 4 as pure, as master does. `type_at_floor`, which
   mismatch and value-restriction messages print through, reads a floor, else a ceiling, else the
   variable, so an `!{IO}`-capped slot prints as `!{IO}` and not as a derived name.
9. **The written effect field.** `commit_fn_decl` writes the inferred row into `TFnDecl`'s effect
   field for a declaration with no return type: `Nothing` when it is pure, its names otherwise.
   `vec_wrappers.is_pure_decl`, `bce.decl_node` and `rec_inline`'s `cx.pure` read `Nothing` as
   pure, which held only while rule 8 rejected an impure declaration with no row.
10. **A sibling's rigid variable.** A committed member type holding a rigid variable that is not
    the member's own is rejected at that member: "the type of `b1` holds `!{e}` from `a1`'s
    signature — write `b1`'s signature". `FnInferred` carries each member's own rigid names.
    Master accepts the program below and it prints.

*Spec and the Lean model* (below).

**Verdicts.**

- `go(\s -> print(s), "hi")`, `pass` with a printing lambda, `app(shout_inc)` (`fn app(f) =
  both(f, inc, 7)`, either argument order), `mkp(s)(u)`, `getrun(R(run = loud))(())`: accepted
  under `!{IO}` and printing; in a pure function, rejected there with rule 8's message.
- `pick(true)(loud)`, `sneak(\u -> print("x"))`, `f(Box(run = loud))`: rejected at the call with
  "Call type mismatch: a function that performs IO cannot be used where a pure one is required";
  `pick` checks as `Bool -> (Unit -> Unit) -> Unit`.
- `apply_io(\s -> print(s), "x")`: accepted. `apply(shout_inc)`: the call mismatch.
- `fn helper(x) = print(x)`: accepted as `a -> Unit !{IO}`, where master rejects it with rule 8's
  message. `fn h3(f: Int -> Int !{e}, x) = let _ = print("x") in f(x)`: rejected in both statement
  orders with item 7's inferred-row message; master rejects it with rule 8's.
- `h(f: a -> Unit !{e}, g, xs: List a) -> Unit !{e} = list_each(g, xs)`: accepted with
  `g: a -> Unit !{e}`, also with `g` inside a `Maybe`, a `List` or a record; a printing `g` is
  rejected at the caller.
- §6.11's non-goals of S2c-3, each with `run(f)` for a rigid `f`: `fn run(g) = io_slot(g)`, whose
  variable occurs only negatively and reads as its `!{IO}` ceiling, is rejected with the
  rigid-into-`IO` message; the top-level `let run = \g -> let _ = io_slot(g) in g`, whose variable
  also occurs positively and reads pure, with the rigid-into-pure message.
- `fn kb(k) -> Unit !{IO} = let _ = same(k, quiet) in let _ = pin(k) in k(())`: `k`'s variable has
  a `{}` floor and an `!{IO}` ceiling and occurs only negatively, so `kb(print_cb)` is accepted.
- `fn a(n) = both(b, inc, n)` with `fn b(n) = let _ = print("x") in if n == 0 then 0 else a(n - 1)`,
  and `fn a(n: Int) -> Int = if n == 0 then 0 else b(n - 1)` with
  `fn b(n) = let _ = print("x") in a(n)`: `b`'s row reaches `a` in both member orders. The first
  pair is rejected in a pure caller with rule 8's message; the second is rejected at `a`, whose
  written pure row its body exceeds, with rule 8's message.
- `fn a1(f: Int -> Int !{e}, g, n: Int) -> Int !{e} =
  if n == 0 then both(f, g, 1) else b1(g, n - 1)`
  with `fn b1(k, n: Int) -> Int = a1(inc, k, n)`: rejected at `b1` (item 10).
- `with_cb(k: (Int -> Int !{e}) -> Int) -> Int !{e}` with a pure `takes_io(g: Int -> Int !{IO})
  -> Int`, from a pure caller: accepted (rejected on master, §6.11).
- §6.11's "Two halves" programs: `ret` and `h` rejected as on master, at the same site. `sneak_b`
  and `h2` now check, their parameter narrowed to pure by D6, and the caller passing a printing
  lambda is rejected at that call with the call mismatch; `meet_kept_bindings_pin` and `…_slot`
  are rewritten for it.

**Premises** (AGENTS.md, "Removing or relaxing a check"). The removals rest on items 5–8, in the
same PR (§6.11). Inferring a row relaxes rule 8 for a declaration with no return type; each premise
has a test:

1. every effect the body performs reaches the placeholder: rows enter in phase 1, and the carrier
   is a root (the two `a`/`b` pairs, both orders; `getrun`);
2. a bound survives commit in every position (`h` with `g` in `Maybe`, `List` and a record);
3. no reader of the written effect field takes an inferred-impure declaration for pure: a
   self-recursive loop calling `fn shrink(v) = vector_truncate(v, 0)` and indexing the same vector
   is not versioned by `bce`, and `rec_inline` does not move the call; a pure `fn id2(x) = x` has
   `Nothing` in `TFnDecl`;
4. the judgment is made under the group's final substitution, rows before written rows (the
   sibling programs, both orders, with and without a `{}` floor on the variable first).

**Error messages.** Three new: item 7's phase 1 message and inferred-row message, and item 10's.
A gap found at the boundary reports at the member that owns the row, with rule 8's wording. A
declaration with no return type is never told to add a row. The call mismatch for a callback
narrowed by D6 does not name the declaration's omitted row; a hint is diagnostics work for S3
(§6.8).

**Spec**, with `formal/spec-snapshot/spec-7-typing-rules.md` and `spec-5.1-5.4-decls-exprs.md`
(refreshed by `just lean-spec-snapshot`):

- §4's and §5.1's "omitted annotation (pure)": pure when a return type is written, and for an
  instance method or an `extern fn`, which keep their written rows;
- rule 8: a declaration with no return type has the row its body performs, generalised; a written
  row bounds the body's flexible variables; the "not yet rigid" and open-channel passages after
  rules 8 and 11 lose the shapes this stage closes, `go` among them;
- rule 9: "an omitted annotation is sugar for `!{}`" holds where a return type is written; the
  singleton limit reads the declaration as written, and an inferred row is one a signature could
  write, `IO` beside a rigid variable excepted (rejected, rule 8);
- rule 16: a bounded variable reads as one point of its bounds; property 2's "effect variables
  bind on either path" becomes "are aliased"; property 3's headline ("where the checker does not
  know, it accepts") and rule 11's escape clause give way to D6, whose exception the note already
  states; "an exact preview" (`--phase effects`) covers the boundary's reports;
- `docs/language-design-v0.md`'s effect paragraphs, `docs/hm-typechecker.md`'s declaration check,
  `docs/effect-subsumption-v0.md`'s `bind_open` passages, and
  `docs/binding-group-inference-v0.md`'s effect boundary.

The Lean model has `Eff = pure | io`. A member with no return type takes its effect from
`FnInfo.eo`. `groupEffs` finds it as the least fixpoint over `pure ≤ io`: each round probes the
group's bodies (`probeGroup`, which leaves the state as it was) and joins what they perform into
the assumed effects, so it ends within one round per member; `inferFnGroup` then checks the group
once against the effects found, so a wrong probe can only reject. The judgment's `RetTy.omitted`
takes the effect as a free choice, `inferFnGroupFix_sound` is `inferFnGroup_sound` on the same
declarations, and `checkProgram_fuel_mono` and the well-formedness invariants cover the probe
(`inferFnGroupFix_le`, `inferFnGroupFix_wp`). The generator omits an `IO` function's return type.
The model covers `helper` and not `pass`; effect variables are its stage 4
(`docs/lean-model-v0.md`).

**Compatibility.** The census of §6.5 is re-run in both directions over this repository and the
seven downstream ones; each changed verdict is listed and a downstream one is migrated before the
PR. The classes:

- accepted now: a declaration with no return type that performs an effect (`helper`); the
  `effect_rows_io_then_pure` class; `with_cb`; a top-level `let app2 = \f -> both(f, inc, 7)`,
  quantified where master read the `{}` floor as pure;
- rejected now, as intended: the programs above whose schemes dropped a bound;
- moved: `sneak_b` and `h2` are accepted and their callers rejected (above);
- rejected now, sound but narrower: `b1`, and with it a consistent use of a sibling's rigid
  variable (`fn walk(f: a -> Unit !{e}, xs) -> Unit !{e}` with an unannotated `helper(f, xs)` that
  calls it back); a callback merged with another by rule 2 takes its ceiling
  (`fn h(f, g, xs) = let _ = list_each(f, xs) in let _ = pure_slot_cb(g) in list_each(g, xs)`,
  then `h(print_cb, quiet, xs)` under `!{IO}`); a variable with a ceiling and both polarities reads
  pure (`fn register(f, xs) = let h = Handler(run = f) in let _ = list_each(f, xs) in h`, with an
  `!{IO}` field, then a printing `f`); a callback called in the body shares the row's alias
  class, so a pure cap on the callback caps the row
  (`fn a(f, n) = let _ = pure_slot(f) in if n <= 0 then f(n) else b(f, n - 1)` with
  `fn b(f, n) = let _ = print("x") in a(f, n)` is rejected at `b`, though only `f` must be pure).

An inferred row changes hover text and interface files; the emitted name is checked by the
decoder (`iface_codec`), with a round-trip test.

**Cost.** Threading adds no work. The boundary reads each member's row once, where
`check_fn_body` read it. The commit read walks each committed type once, as `settled_type` does,
plus the polarity walk `settled_let_type` already makes. Rule 2 keeps every slot at one flexible
variable, so rows stay short. `tests/cost/effect_rows_group_{small,large,huge}.sprout` hold 20, 40
and 80 unannotated mutually recursive members, so `just scc-cost-gate`'s group arm will move; its
growth check must stay flat. The Lean commit is the largest of the three.

**Tests**, each failing on master unless marked:

- §6.9's unknown-callee tests and §6.11's S2c-4 tests (`with_cb`, the four moved fixtures);
- `type_error/boundary_pass`, `…_mkp`, `…_getrun`, `…_app`, `…_go`: the pure caller, rule
  8's message, each with a `.fixed.spr` that adds `!{IO}`;
- `type_error/boundary_pick`, `…_sneak`, `…_box`, `…_apply`: the call mismatch;
- `run/boundary_inferred_rows`: `go`, `pass`, `mkp`, `getrun`, `helper`, `kb`,
  `apply_io` and `app` (both argument orders) under `!{IO}`, printing; a tuple parameter; mono
  self-recursion; a `where` function; one imported from another module; `pick`'s scheme;
  `let k = inc >> inc` at top level (passes on master);
- `run/boundary_mutual_callback`: an unannotated mutually recursive pair taking a callback,
  called with a pure one and, under `!{IO}`, a printing one from one function;
- `type_error/boundary_root_pair`, `…_root_pair_written`: the two `a`/`b` pairs, both orders;
- `type_error/boundary_phase1_three`: `a` capping `b` through `pure_slot(\m -> b(m))`, `b`
  calling `c`, `c` printing; reported at `c` in all member orders;
- `type_error/boundary_inferred_io_rigid`, `…_arrow`: `h3`, both statement orders, and
  `fn h3c(f: Int -> Int !{e}) = \x -> let _ = print("x") in f(x)`;
- `type_error/boundary_phase1_floored`: the three-member program with
  `fn c(f, xs) = let _ = same(f, print_cb) in list_each(f, xs)`, reported at `c` in all member
  orders;
- `type_error/boundary_sibling_rigid_floor`: `fn pass(f: a -> Unit !{e}, xs: List a) = …` and
  `fn s(xs) -> Unit !{IO} = pass(print_cb, xs)` in one group, item 10's message;
- `run/boundary_group_polarity`: `fn a(g, n) = let _ = io_slot(\u -> b(g, u)) in n` with
  `fn b(k, n) = let _unused = \u -> a(k, u) in k(n)`; `b`'s scheme reads `k` as `a`'s does;
- `run/boundary_let_vec`: `let v = vec_singleton(inc)` reads `Vec (Int -> Int)`;
- `effect-report-smoke` verdicts for `boundary_inferred_io_rigid`, `boundary_phase1_three` and
  `boundary_sibling_rigid`;
- `type_error/boundary_rule9_inferred`: a declaration with no return type naming two effect
  variables in its parameters, still rejected by rule 9;
- `run/boundary_let_cap`: `let x = with_cb(takes_io)` accepted at top level, as the
  function form is;
- `type_error/boundary_sibling_floor`, `…_sibling_cap`: a sibling raising a written-pure member's
  callback, and a sibling capping a placeholder (`pure_slot(\m -> b(m))`) before `b`'s row enters,
  both orders, with and without an earlier `{}` floor;
- `type_error/boundary_ceiling_maybe`, `…_list`, `…_record`: `h`'s caller with a printing `g`,
  rejected at the pure caller with rule 8's message, since the call's `e` rises to `IO`, not as a
  call mismatch;
- `type_error/boundary_run_io`, `…_let_run_io`: §6.11's two non-goals;
- `type_error/boundary_sibling_rigid`: `a1`/`b1`;
- `type_error/boundary_merge_cap`, `…_register`: the two narrower classes, pinned;
- `type_error/boundary_callback_class`: the shared alias-class variant, pinned;
- `type_error/boundary_group_cap_rigid`, `…_rigid_io`: `fn a(f: Unit -> Unit !{e}, n: Int) = …`
  passed to a `!{IO}` slot by `b`; the cap names `e` and asks for `a`'s signature in full, and
  with a `print` in `a` the report is inferred-unwritable;
- `type_error/instance_method_unannotated_row`: an instance method with no return type whose body
  prints keeps rule 8's message;
- a written `!{IO}` row whose flexible variable takes it as a ceiling, accepted;
- the `bce`, `rec_inline` and `id2` premise programs; `just bce-gate`;
- `--emit-iface` then `--check-iface` for `pass`;
- `effect-report-smoke` lines for `pass` and `helper`, each "(inferred)".

### 6.14 Labels in the typing (S3a)

**Problem.** The typing code asks "does this row hold `IO`" where §6.2 asks "does this row hold
a label the slot lacks". With one label the two agree. `types.effect_label_is_known` is
`name == "IO"`, so any other label is filed as a variable today; once it is filed as a label,
five sites accept it unjudged:

| Site | What a second label does |
|---|---|
| `unifier.row_slot_meet`, `io_into_row_slot` | judged only if it is `IO`: `{Gfx}` enters a pure slot |
| `unifier.record_lower`, `record_upper`, `var_into_row_slot` | a rigid variable meeting `{Gfx}` passes; the error names `""` |
| `unifier.gap_between`, `performs_io` | a declared or performed label row never reports a gap |
| `unifier.collapse_io_row(s)` | `{IO, Gfx}` becomes `{IO}` in every committed scheme |
| `typed_ast.effect_label_list` | `{IO, Gfx}` becomes `["IO"]` in a specialisation key |

`types.Effect` derives `Eq` over lists kept in construction order, so `{IO, Gfx}` and `{Gfx, IO}`
differ, and `effect_is_io` and `apply_effect_row` compare with `==`.

The collapse is already wrong with `IO` alone, on two paths, each accepted on master:

- `fn mk(g) = \x -> let _ = print("x") in g(x)` commits `(a -> b !{$e32}) -> a -> b !{IO}`: the
  returned arrow's `{IO, $e32}` lost its variable. So `fn h(k: Int -> Int !{e}) -> Int !{IO} =
  mk(k)(1)` is accepted, though `h` performs `e` and declares only `!{IO}`, which rule 8 rejects
  when written directly (`k(1)`).
- `fn f(g, k: Int -> Int !{e}) -> Int !{IO} = g(\x -> let _ = print("x") in k(x))` commits
  `((Int -> Int !{IO}) -> Int !{IO}) -> …`: the parameter arrow's `{IO, e}` lost the rigid `e`,
  and a member with a written row is never asked whether its type is writable (`sibling_fault`
  returns `NoFault` without a placeholder).

With `IO` the only label every instantiation of `e` is pure or `IO`, so nothing wrong runs; with
labels a `Gfx` callback would hide under `!{IO}`. S2c-4's inferred-unwritable rejection covers a
rigid variable beside `IO` in an unannotated member's type (`fn mk(g: … !{e})`), not a quantified
flexible variable and not a member with a written row. A declaration's own row is not affected:
`fn apply_noisy(g) = let _ = print("x") in g(1)` reads its row's class floor and commits
`(Int -> a !{IO}) -> a !{IO}`, with no variable left.

**Goal.** Make every typing site judge labels as §6.2 says, before a label can be written. S3a
writes no syntax: the parser still accepts no label but `IO`. S3b adds `effect` declarations and
lifts rule 9.

**Non-goals.** Writing a mixed row (non-goal 3); one-way variable edges (§11), which would accept
the rule 2 class below; labels in the Lean model (`docs/lean-model-v0.md` stage 4b).

**Design.**

1. *A label is told by its spelling.* `effect_label_is_known(n)` becomes
   `!effect_var_name_is_wellformed(n)`. A source variable is lowercase with no dot, and every
   generated one starts with `$` (`$eN`, `$b…`, `$sk`, `$eff:`, `$unann_row@`), so the split is
   complete with no table of declared labels. An undeclared label is then a closed row that no
   handler has, not a variable that binds anything: whether a label is declared becomes a
   question for S3b's message, and soundness no longer rests on the check that
   `docs/effect-subsumption-v0.md` §6.0 twice failed to close. The parser's rule 9 check
   (`parser.first_unknown_effect_label`) stops reading `effect_label_is_known` and tests
   `name == "IO"` itself until S3b, so `!{NOPE}` stays a parse error. S3b-2 moves the check to
   resolution (item 13).
2. *One canonical order.* `effect_row` and `effect_of_names` sort and deduplicate: labels `IO`
   first, then by qualified name (§6.1); source variables by name, then generated ones by their
   numeric suffix, so `$e9` precedes `$e10` and the variable a message names does not depend on
   the counter's digit count. Derived `Eq` is then set equality. A written row that repeats a
   name (`!{IO, IO}`, `!{e, e}`) is a two-entry row today and rule 9 rejects it; after
   deduplication the built row cannot show the repeat, so the parser rejects a repeated name in
   an annotation, with rule 9's wording.
3. *`effect_shape` gains `ShapeClosed (List String)`* for any closed non-empty row, replacing
   `ShapeIO`; `{IO}` is `ShapeClosed(["IO"])`. Each of the shape's callers is rewritten to judge
   labels as a set and gets a test with a second label.
4. *§6.2 rule 1 for every label.* In `row_slot_meet`, each label of the value not in the slot
   joins the slot's flexible variable's floor, or the meet rejects. `record_lower` on a rigid
   variable rejects any label; `record_upper` caps a rigid variable by a row that does not name
   it, labels included. Errors name the label.
5. *Gaps carry labels.* `performs_io` becomes the set of labels performed and not declared.
   `EffectGap`'s IO variants take the label: `GapLabel L` (under pure), `GapLabelUnderRow L R`
   (under a closed row without it), `GapLabelUnderVar L v`, and `GapVarUnderRow v R` in place of
   `GapVarUnderIO`. The group
   cap and `names_fit` name the label they found.
6. *Mixed rows stay in schemes.* `collapse_io_row` and `collapse_io_rows` are deleted; `mk`
   commits `(a -> b !{v}) -> a -> b !{IO, v}`, and `h` is rejected by rule 8's existing message.
   Hover, `--phase check` and interface files may show a row that no signature can write
   (non-goal 3). S2c-4's inferred-unwritable rejection (§6.13 item 7) widens from `IO` beside a
   rigid variable to any label beside one, and runs for a member with a written row too, on its
   read type: `f` above is rejected with that message. A quantified variable beside a label is
   kept, not rejected: no annotation of `mk` names it, and pinning it to the label would leave a
   drawing `mk` unable to take a printing callback with no signature to say otherwise.
7. *Rule 9's helpers read closed rows.* `effect_is_row` means a row that mixes labels with a
   variable or holds two variables; a closed row of labels is an annotation (§6.6).
   `effect_declared_at_most` and `effect_declared_comparable` keep a variable below `{IO}` and
   nowhere else: a closed row holding any other label has no order against a variable, and the
   instance-vs-class check (`instance_method_effect_error`) declines it as it declines a row
   today. A variable below every closed row would be the `IO`-is-top rule §6.1 removes: with
   labels writable, a class method `fn run(x: t, f: Int -> Unit !{IO}) -> Unit !{Gfx}` would
   admit an instance `fn run(x: T, f: Int -> Unit !{e}) -> Unit !{e} = f(1)`, whose call through
   the class is typed `!{Gfx}` and prints. The signature check judges that pair instead:
   `arrows_flow` takes each method's own row as a position after the result, the instance's as
   the actual and the class's as the expected, in the one effect substitution as the
   parameters, and an effect variable is one per side and name across all of them. The callback
   gives the instance's `e` the floor `IO`, which does not fit under `Gfx`, so the signatures
   mismatch, and the message prints both rows. A class's variable is rigid in that check, and
   the rows join it unless the effect check rejects the pair first: an instance `!{d}` shared by
   an `!{IO}` callback and the row is rejected under a class row `!{e}`, a rigid variable that
   cannot hold `IO` (`type_error/instance_row_shared_with_callback`, `..._second_callback`).
   The same sharing rejects an instance that returns its callback's `!{e}` arrow where the class
   promises a pure one (`type_error/effect_instance_var_shared_into_return`), which each
   variable occurrence of its own accepted before.
8. *Type expressions read back from types.* `typed_ast.effect_label_list`, the effect half of
   `type_to_type_expr`, writes every name of the row, labels and variables, and loses its `IO`
   special case. Its readers are the alias reader (`resolve.alias_marker`), which the stored
   effect-variable ban reads through (`checker.effect_var_in_type`), so dropping a variable would
   reopen `effect_var_via_alias_*`; the instance-parameter seed (`infer.fixed_type_expr`); and the
   specialisation key. `lowering.mangle_effects_suffix` joins names in canonical order, each
   through `types.type_id_symbol` as a qualified type head is; a row of `IO` alone mangles as
   today.
9. *Readers of "is it impure".* `bind_census.rhs_purity` reads any label as `Effectful`;
   `compile_driver.effect_report_is_var` reads "holds a label"; `infer.merge_effects` builds
   through the sorting builder.
10. *Interface v16.* A row encodes as `(EffectRow (labels) (vars))`; the decoder admits `IO`
    alone in the label list until S3b's effect table can say which labels exist, checks
    variables against `effect_var_name_is_wellformed`, and still reads `(EffectIO)`. This also
    fixes a latent mismatch: v15's encoder writes `{IO, e}` as one list its own decoder refuses,
    and item 6 makes such rows reach schemes.
11. *Messages.* Each message that says IO takes the labels it found, and prints exactly today's
    text when they are `{IO}`: `formal/Oracle.lean`'s `normMsg` matches those substrings, and
    every existing `.err` keeps its text.

Left to S3b, where a label can be written and so tested end to end: §6.4's `main` row and §6.5's
extern rule for a label other than `IO`; §6.7's call-closing row (a `let` local whose type holds a
variable under an invariant constructor becomes a root), which no `IO`-only program can observe
since every `Ref` operation is `!{IO}`. ~~Left to S4: §6.7's report order (§6.3).~~ Landed in S4-2
(§6.3).

**Alternatives.** *Reject `mk` at its definition*, as S2c-4 rejects a rigid variable beside
`IO`: no unwritable row reaches a scheme, but `mk` has no annotation that fixes it, so the user
must restructure. *Pin the variable to the labels beside it*, as a declaration's own row reads:
every scheme stays writable, but a drawing `mk` takes only a drawing callback, and non-goal 3
leaves no signature to widen it. *A hand-written set equality on `Effect`* in place of sorting
on build: every `==` on effects, and every list a message reads first, would need it, and derived
`Eq` cannot be switched off, so a missed site compares lists silently.

**Compatibility.** The census of §6.5 is re-run over this repository and the downstream ones,
each exported from its `origin/master` with its cross-repo links pointed at the other exports.
Each changed verdict is listed. The classes:

- rejected now, as intended: the `mk` class (`h`, rule 8's message at `h`) and the written-row
  parameter class (`f`, inferred-unwritable at `f`);
- rejected now, sound but narrower: a mixed row entering a variable slot whose class another use
  capped. With `fn logged(f) = \x -> let _ = print("c") in f(x)`,
  `fn both(f, xs) -> Unit !{IO} = let _ = list_map(f, xs) in list_each(logged(f), xs)` is
  accepted on master; now `IO` joins `list_each`'s variable and rule 2 aliases `f`'s variable to
  it, whose pure cap from `list_map` (pure by policy) then rejects. §6.2 records the alias as
  conservative and §11 the one-way edges that would accept it;
- unchanged: a declaration's own row (`apply_noisy` above); messages for `{IO}` (item 11).

Any scheme that held `IO` beside a quantified variable prints the variable now; the census lists
them.

**Spec.** §7: the inferred-unwritable paragraph after rule 16 reads "an inferred type holding a
label beside a rigid effect variable is rejected", covering a member with a written row, and
says a quantified variable may stand beside a label in an inferred type, which no signature may
write; the enforcement note drops "closed" for the two collapse paths until S3a lands. Rule 9's
text that "an unrecognised label would parse as a variable" (§7 and the note after rule 16)
changes with S3b, when labels become writable. `formal/spec-snapshot/` is refreshed in the same
commit.

**Cost.** Sorting a row costs `n log n` in its length. Slot rows stay at one flexible variable
(rule 2), but a body's row accumulates one variable per unpinned call (`merge_effects`,
`effect_one_variable_unpinned_ok.spr`), and the call sites' `list_dedup` is already quadratic in
it; the builder adds a sort on every construction. `just rooting-cost-gate` and
`just scc-cost-gate`, whose group arm holds 80 unannotated members, measure it.

**Tests**, each failing on master unless marked:

- `tests/stdlib/compiler/test_effect_io_row.spr` gains a case per site in the problem table and
  per item 3 caller, with a second label (`m.Gfx`) built directly, since no program can write
  one yet: the label into a pure slot, into a flexible variable's floor, against a rigid
  variable both ways, a gap under pure, under a variable and under `{IO}`, the scheme keeping
  `{IO, m.Gfx}`, the specialisation key, the mangled suffix, and the order of `{m.Gfx, IO}`;
- `type_error/mixed_row_rigid_under_io`: `mk` and `h` above, with rule 8's message, and a
  `.fixed.spr` that writes `!{IO}` on `k`'s arrow;
- `type_error/mixed_row_written_param`: `f` above, inferred-unwritable, with a `.fixed.spr`;
- `type_error/mixed_row_alias_cap`: `logged` and `both`, the rule 2 class, pinned;
- `run/mixed_row_pure_callback` (passes on master): `mk` called with a pure and with a printing
  callback; `apply_noisy` likewise;
- `parse_error/effect_annotation_repeated{,_var}`: `!{IO, IO}` and `!{e, e}` stay rejected, by
  the parser now (the checker rejected them on master);
- `test_instance_own_row.spr`: an instance method's own row against the class's, built as
  syntax with `m.Gfx`; `type_error/effect_instance_var_shared_into_return`: the same sharing
  through an arrow the method returns, reachable with `IO`;
  `type_error/instance_row_shared_with_{callback,second_callback}`: the same sharing through
  the method's own row under a class variable; `test_effect_label_messages.spr`
  and `test_effect_labels.spr` pin `GapLabelUnderRow` and the invariant-position message whose
  sides hold the same labels;
- the `effect_var_via_alias_*` and `unknown effect` fixtures (pass on master), unchanged;
- `--emit-iface` then `--check-iface` for `mk`, whose scheme holds `{IO, v}`;
- existing tests whose premise S3a removes, each rewritten to the new rule:
  `test_effect_shape.spr` ("a repeated IO is a row", "a row holding IO is refused by the
  interface codec"), `test_types_eq.spr` and `test_join_and_occurs.spr` (`Net`, `Foo` built as
  variables), `test_scheme_roundtrip.spr` (`effect_var("NOPE")`, and the decoder refusing a
  label), `test_declared_effect_subsumption.spr` ("outer `!{IO}`: the top");
- the census, with the classes above and no other change.

### 6.15 Effect declarations (S3b)

**Problem.** §4.1's `effect` declaration does not parse: `effect` is a keyword (S0) but not a
declaration keyword, so `export effect Gfx` reports "Expected declaration". A label cannot be
written either: `parser.first_unknown_effect_label` admits `IO` alone. After S3a a label is told
by its spelling and every typing site judges it, so what is missing is the declaration, its
operations, and the checks whose premise is "the only label is `IO`".

Three programs are accepted on master, checked 2026-12-06. Each is sound while `IO` is the only
label, since an effect variable is then pure or `IO`, and each performs `Gfx` under `!{IO}` once a
second label exists:

```sprout
fn arm(f: Unit -> Unit !{e}) -> (Unit -> Unit !{IO}) !{IO} =
  let r = ref_new(\_ -> ())
      fire = \_ -> ref_read(r)(())
      _ = ref_write(r, f)
  in fire

fn arm2(f: Unit -> Unit !{e}) -> (Unit -> Unit !{IO}) !{IO} =
  let (get, set) = mk_cell(\_ -> ())    # mk_cell(init: a) -> (Unit -> a !{IO}, a -> Unit !{IO}) !{IO}
      fire = \_ -> get(())(())
      _ = set(f)
  in fire

class Run t
  fn run(x: t, f: Int -> Unit !{e}) -> Unit !{IO}
fn go(g: Int -> Unit !{e}) -> Unit !{IO} = run(T, g)
```

`arm` and `arm2` break §6.10's premise 1, "a `let` local's value is fixed once bound": the call
inside `fire` closes the cell's variable to its floor `{}`, and the later write puts `e` in it, so
`fire` is typed `!{IO}` and calls `f`. `arm` also passes written as a `do` block with
`r <- ref_new(…)`. `go` is §6.5's `io_apply` through a class: a class method has no body, so the
check that rejects `io_apply` never runs on one, and an instance taking `f: Int -> Unit !{IO}`
satisfies it. A fourth, unsound with `IO` alone, was fixed before S3b (#996, item 8): an
instance of `fn mk(x: t) -> (Unit -> Unit !{e})` returning a printing arrow made a pure caller
print.

**Two ways a label reaches a type.** An operation's scheme carries its label, so a body that calls
`draw_cube` infers `{m.Gfx}`, and a declaration with no return type keeps it (§6.13); an
effect-polymorphic function such as `arm` or `run` then receives it. That needs no written label.
A written `!{gfx.Gfx}` needs rule 9 lifted. Each check is a premise of one of the two and lands
with it:

| Check | Reached by | Today |
|---|---|---|
| A local bound from an impure expression is a call-closing root (item 7) | an inferred label | not a root (`infer.call_roots_key`) |
| A class method's parameter arrow names no variable but its own row (item 8) | an inferred label | not checked |
| An operation's signature names no effect variable, mode or linear type (item 5) | a declaration | n/a |
| A label in a headerless file is a label (item 4) | a declaration | `$entry.Gfx` is filed as a variable |
| A program declaring an effect does not compile (item 10) | a declaration | n/a |
| A top-level `let` performing a label (§6.8) | an inferred label | message names the label (S3a) |
| An exported declaration's type names only exported labels (item 6) | an inferred label | n/a |
| `main`'s row holds only `IO` (§6.4) | a written label | `infer.main_effect_error` checks only that `IO` is present |
| An extern names no label but `IO` (§6.5) | a written label | the parser rejects every label |
| An instance's `!{e}` under a class method's closed row (§6.14 item 7) | a written label | a variable is below `{IO}` |

**Goal.** Declare effects and their operations, import them, and write labels in annotations, with
every check above in place before the path that reaches it opens. A program that declares an
effect type-checks and does not compile until S5.

**Non-goals.** `handle` (S4). Running a perform (S5). Operations with type or effect variables,
constraints, linear types or parameter modes (§2 non-goals 5 and 6). An effect in the prelude.
Labels in the Lean model (`docs/lean-model-v0.md` stage 4b).

**Prior art**, checked 2026-12-06 against each language's documentation and compiler source.

- *Operation names.* Koka's operations are top-level functions of the module ("The effect
  declaration defines a new type together with operations", Koka book §3.4.1). Unison's are terms
  `Store.get`, Flix's are called `DivByZero.divByZero()`, and Effekt binds each both as
  `Interface::op` and unqualified (`Namer.scala`). Koka, Unison, Effekt and OCaml keep types and
  values in separate namespaces; Flix resolves an effect name through its type lookup
  (`Resolver.scala`, `lookupType`). Sprout follows Koka for operations (§4.1) and gives labels a
  namespace of their own beside types (item 3).
- *Effect variables and cells.* Koka generalises only a total expression: "When combining our
  calculus with polymorphic mutable reference cells, this is required to ensure a sound semantics.
  This is the semantic equivalent to the syntactic value restriction in ML" (Leijen,
  MSR-TR-2016-29 §3.1); its closing rule drops a row variable only when it is free neither in the
  environment nor in the type (`Type/InferMonad.hs`). Unison generalises a local binding only when
  it "has no wanted abilities", citing a polymorphic reference (`Typechecker/Context.hs`). Flix
  binds `let` monomorphically and confines mutation to regions; OCaml tracks no effects. Each
  conditions on the whole environment or on the binding's effect. §6.10 narrowed Koka's
  environment test to parameters for cost; item 7 adds back the locals that can hold state.
- *An instance's effect against its class.* Flix requires an instance's declared scheme to equal
  the trait's after instantiation (`Instances.scala`, "Mismatched signature"); an instance that
  needs another effect uses an associated effect the trait declares. Koka has no classes. Effekt's
  `new I { … }` may perform effects the interface does not name, which become effects of the
  `new` expression, handled where the object is made. Sprout lets an instance declare less than
  its class (spec §7 rule 8); item 17 says when an instance's variable is less.

**Design: S3b-1, declarations.**

1. *Syntax.* `effect` joins `token.is_decl_keyword`, so the parser, `layout.starts_decl` and
   lint's declaration scan see it. `parser.parse_decl_dispatch` gains an `effect` arm; the body is
   one or more `fn name(params) -> T` lines, in layout form only (§4.1). The effect name must start
   uppercase, so a label is never read as an effect variable. `scan_exported_decl`
   records `export effect` as it records `export class`. `layout.BodyKind` gains `EffectBody`: the
   body starts on the line after the head, as a class body does (spec §8.5), and the indentation
   error names the effect body.
2. *AST.* `ast.EffectDecl String (List EffectOp) source.SourcePos`, with `EffectOp` holding a
   name, parameters, a result type and a position, and no effect or constraint field. The 32
   exhaustive matches on `ast.Decl` and the eight with a wildcard that name `ClassDecl` gain an arm
   each; `checker.stored_effect_var_in_decl` reads the operations' types.
3. *Bundler.* `add_decl_to_symbols` records the label as `canonical_of(module, name)` and each
   operation as a value, as `add_class_to_symbols` records a class and its methods. Labels have a
   namespace of their own (`effect_locals`, exported and imported beside types): a type position
   that names a label and no type or class, the prelude's included, is "`Gfx` is an effect, not a type" (the
   label is the last fallback of `bare_type_name`, so it never hides a type), and a label position that names a type
   is "unknown effect" (item 13). An effect and a type or class of one name in one module are a
   duplicate declaration, since a selective import `(Gfx)` must name one thing. `export effect`
   exports the label and its operations together. `import m as g` reaches them as `g.Gfx` and
   `g.draw_cube`; a selective import `(Gfx)` binds the label and its operations, as `class_binding`
   binds a class. `qualify_decl` qualifies the label and the operations' types.
4. *Labels in an unnamed module.* A headerless entry file's module is `$entry` and a REPL-loaded
   one `$loaded` (`source.entry_module_prefix`), so `canonical_of` gives `$entry.Gfx`, which
   `effect_var_name_is_wellformed` files as a variable by its `$`. The classifier tests the name
   after those prefixes, as `typed_ast.is_unnamed` does for type names; every S3b fixture runs
   both headerless and with a `module` header.
5. *Typing.* Each operation enters the environment as `qualify(op) : params -> result !{m.Gfx}`,
   bound as `register_class_method` binds a method, with its arity. Its signature is checked as an
   extern's is (`extern_decl_ok`), since neither has a body: no effect variable on any arrow,
   through aliases; no label but `IO` and its own (S3b-2 makes others writable); no type variable
   (non-goal 5); no parameter mode or linear type (non-goal 6). Operation names go through
   `check_duplicate_module_values`, so an operation repeating a function's or another operation's
   name gets the existing "defined more than once in this module" error (§4.1). `effect IO` is
   rejected.
6. *A private label in an exported type.* An exported declaration whose committed type names a
   label its module does not export is rejected: an importer could neither write nor handle it.
   The message names the label and asks for `export effect`. Exports are known to the bundler and
   final types to the checker, so the bundler hands each module's private labels and exported
   values to a pass after type checking, on every path that runs the full check; the REPL question
   path and the report phases skip it. In S3b-1 a label reaches an exported type only through
   inference, so the check reads values; S3b-2 adds an exported type alias and a constructor or
   record field, which a written label can now reach (item 13).
7. *Stateful locals are roots.* §6.10's premise 1 fails for a local that holds state, which a
   later write changes after a call read it. Every local binder — `let`, a `let` pattern, `do`'s
   `<-` and `let`, a match arm, a comprehension generator — makes its binding a call-closing root,
   as a parameter is, when the expression it binds from has a row that is not pure and the
   binding's type holds a free type or effect variable. "Not pure" is read once, at the binding:
   the expression's row after its own calls closed is anything but `{}`. A type variable counts
   because it may resolve later to a cell of arrows (`ref_new(Nothing)`, then a `Just` of one).
   `arm`, the `do` form of `arm`, `arm2`, and the variants that hide the setter behind a
   contravariant type, a curried setter or a setter whose row is its own variable are each bound
   from an `!{IO}` call, so each is rejected. A local bound to a lambda, a constructor or a pure
   call is not a root, so `run/effect_rows_local_helper` stays accepted, and so does a persistent
   `Vec` of functions read at a pure slot and then extended.

   Premises, each with a test:
   1. *Creating state is not pure.* `ref_new`, `mutvec_new`, `mutmatrix_new` and the channel
      constructors are `!{IO}`. `vec_make_filled` and `vector_empty` are pure, but the standard
      library's writers of a bare `Vector` are private to `stdlib/mutable.sprout` and
      `stdlib/linvec.sprout`, and the `MutVec` constructor is not exported, so no library call
      writes what a pure call made. `unsafe_pure` is confined to `stdlib.linvec`
      (`source.unsafe_pure_users`), whose values are linear: a write returns the new value, and a
      closure cannot share one. A program that declares its own `extern fn vector_mutset` writes
      a `Vector` behind the type system, outside the guarantee as an extern cast is (§6.5).
   2. *State reached through a pure binding is reached through a root.* A pure expression creates
      no state, so any it hands on came from a binding in scope: a parameter, a stateful local, or
      another pure local built the same way. Its variables are that binding's, since rule 2's meet
      aliases variables rather than ordering them (§6.2); §11's one-way edges would break this and
      must revisit the rule.
   3. *Each binder is covered.* One fixture per binder above.

   Rejected: roots by type shape (a variable under an invariant constructor, or in a parameter of
   an impure arrow), this item's first draft, which a contravariant wrapper, a curried setter and
   a setter whose row is its variable each passed; every local as a root, which §6.10 rejected for
   a walk of the whole block at each call; levels (§6.10). The binding-effect test is Koka's and
   Unison's condition on generalisation (prior art above), applied to closing.
8. *Class method signatures.* Two rules on bodiless class methods:
   - A class method's parameter arrow names an effect variable only if the method's own row or
     its result type names it too, at any depth, in a thunk, through aliases: the rule that rejects
     `io_apply` (§6.5). `go`'s class is rejected at the class method. A variable the result names
     is handed back, not performed behind the row: `fn ap(k: t, g: Int -> Int !{e}) ->
     (Int -> Int !{e})` stays legal.
   - A class-side effect variable is rigid when an instance's signature is compared with it, and an
     instance's variable is one variable across its signature. Landed before S3b as a fix
     (#996): `infer.arrows_flow` renamed both sides apart, so a class `!{e}` accepted an
     instance returning an `!{IO}` arrow, and a pure `fn h() -> Unit = mk(T)(())` printed.

   With both and the instance body checks, an instance's `!{e}` under a class method's `!{IO}`
   performs at most `IO`, so "a variable is below `{IO}`" stays sound until S3b-2 makes a label
   writable in a class signature (item 17). Two in-tree fixtures change:
   `run/instance_method_sig_effect_vars_ok` (its classes pass `!{e}` arrows under a pure row)
   writes `!{e}` as each class method's row, and
   `type_error/effect_two_variables_instance` is rejected at the class before its pinned instance
   message, so its `.err` is re-pinned.
9. *Interface v17.* `IfaceFile` gains an effect table: each of the module's own effects, its label
   and its operations' schemes, as `ClassInfo` records a class. The row decoder admits a label only
   if `types.effect_label_is_known` holds and it is `IO` or a qualified name (a dotted name whose
   last part starts uppercase): a scheme may name another module's label, which this file's table
   cannot list. A test round-trips each label form the bundler writes, `$entry.` included.
10. *Codegen gate.* Until S5-2b, every path that goes further than `--phase check` rejected a
    program holding an `EffectDecl`, because an operation had no code. `compiler.effects_refused`
    and the `ir_pipeline.compile_program_streaming` check did it; S5-2b removed both, with the
    tests that pinned them (`emit_error/effect_decl_not_compiled*`, which became
    `run/effect_decl_compiles*`).
11. *Tooling.* The formatter is token-based and needs a test, not a rule. tree-sitter-sprout gains
    `effect_declaration`, its exported form, `effect_operation`, highlights and tags.
12. *A `check_ok/` corpus.* A program that is only type-checked has no corpus today: `run/`
    links, and `type_error/` checks success only through a `.fixed.spr`. `check_ok/<name>.spr` must
    give `--phase check` output with no `ERROR`, wired into `ci-fast-gates` with the other corpora
    (tests/conformance/README.md).

**Design: S3b-2, written labels.**

13. *Rule 9 lifted, labels resolved.* The parser admits any name whose spelling makes it a label
    (`types.effect_label_is_known`), dotted or not, keeps rejecting a repeated name, and still reads
    every `!{…}` in one place. This also makes rule 8's hint writable: a declared-pure body that
    performs an operation is told to add `!{Gfx}`, the label as the reported declaration's module
    writes it. One of another module is bare too, followed by "(`Gfx` is `m`'s effect: write it
    through `m`'s import alias, or import it by name)", once per label, the module being the one
    the report's declaration is written in (`EffectReport`'s `module`, which for an instance is
    the instance's, not its class's); `IO` prints as it always did. A message that only
    describes a label prints it bare, as it prints a type name: `types.display_consts` maps the
    labels on arrows, `types.effect_labels_text` those in the slot and `let` messages, and
    `types.display_effect` the rows `instance_effect_message` prints. Two different labels with one
    bare name in one message print their modules: in prose as "Gfx (from `m`)", after a code span
    as " (`Gfx` from `m`)" (`types.written_labels_prose`, `types.labels_apart_note`). Interface
    encoding, `effect_to_string` and specialisation keys keep the canonical spelling. The bundler qualifies each label through the effect namespace in
    `qualify_type_expr`'s arrow, thunk and `TypeEffect` arms and the effect slots of `FnDecl`,
    `ExternFnDecl`, class methods and instance methods; `IO` and variables pass unchanged. A label
    that resolves to no effect is reported by `unresolved_in_type`, which both `unresolved_in_decl`
    and the REPL question walk reach, as "unknown effect `Gfx` in …: nothing in scope declares that
    name", keeping the phrase the `effect_unknown_label*` fixtures pin. After qualification every
    label must be `IO` or a name the resolver produced, as `guard_canonical` checks values: a label
    a missed position leaves as written (`g.Gfx`, `Gfx`) is reported there rather than meaning
    whatever a module named `g` declares. A row mixing a label with a variable stays rejected by the
    checker's "declares the effect row" message (non-goal 3). A canonical spelling written out
    (`!{main.Gfx}` inside `main`, or another module's `!{other.Gfx}`) is rejected as a canonical
    value or type name is: `canonical_names` holds every effect, and the message is
    `source.canonical_name_message`. Item 6's
    private-label check extends to an exported type alias and to an exported constructor field:
    both can now hold a written label. It judges the expanded type: an alias is read from its body
    in the checked env, so one reached through another alias counts; a sum constructor or `wrap`
    constructor is read from its value; a record has no constructor value, so its field schemes
    are read. An exported type without `(..)` hides its fields and is not judged.

    `docs/effect-subsumption-v0.md` §6.0 put rule 9 in the parser because a missed position then
    let `IO` through as a variable. Since S3a a label that escapes resolution is a closed row no
    operation performs and no handler names, and the canonical-name check reports it, so the walk
    over declarations costs at worst a message, not soundness.
14. *`main`.* `main_effect_error` rejects a label other than `IO`, alone or beside `IO` (`!{Gfx}`
    used to read "must declare the {IO} effect" and `!{IO, Gfx}` was accepted): "Executable
    entrypoint `main` performs `Gfx`, which nothing handles — handle it inside `main`" and
    `main`'s signature hint. Each label is written as the entry file's module writes it, bare, and
    another module's label is followed by `types.reach_note`'s note (the helpers moved from the
    checker to `types`). An unannotated `main` never reaches it: it is "must declare its return
    type and effect". A `!{IO}` `main` that performs an operation is rule 8's, which defers to
    this message for the entry `main` (`types.entry_main_label_error`, one wording for both
    passes) rather than hint "add `Gfx` to it", which leads here; a `main` missing only `IO`
    keeps rule 8's text. Rule 8 reads the entry `main`'s labels relative to the entry module,
    which `infer.entry_module_in` gives the checker, since its report name is the bare `main`.
15. *Externs.* `extern_decl_ok` rejects a label other than `IO` anywhere in the signature, through
    aliases, in the words of `extern_effect_var_message`; the label prints bare, since an extern's
    name is not module-qualified and its module cannot be read. *Operations.* An operation is
    registered and checked by `register_effect_ops` and `effect_decl_error`, never by
    `extern_decl_ok`, so its signature may already name its own label and other declared labels.
16. *Class methods.* `first_class_method_row` rejects a mixed row only: `!{Gfx}` and `!{IO, Gfx}`
    are closed rows and allowed. `class_param_var_message` writes the method's row on the
    parameter's arrow when it holds a label other than `IO`, and `!{IO}` otherwise; it and
    `class_row_message` print the row as the class's module writes it.
17. *Instance under class.* Delivered by the check that item 8's second bullet landed (#996), so
    `effect_declared_at_most` stays as it is. `infer.sig_against_class` unifies the instance's
    signature with the class's, the class's effect variables rigid and each instance variable one
    flexible variable per name, with the method's own row carried as a thunk after the result
    (`own_row_flow`). An instance `!{e}` is therefore bound by the arrows on its parameters, which
    are the class's: a class `!{Gfx}` callback makes `e` be `Gfx`, and the own row `!{e}` then has
    to be within the class row. A call through the class thus performs at most the labels on the
    class method's parameter arrows (at any depth, through aliases), and the check rejects a class
    row that lacks one: `fn run(f: Unit -> Unit !{Gfx}) -> Unit !{IO}` over an instance `!{e}`
    that calls `f`, also behind `type alias Cb = Unit -> Unit !{Gfx}`, with the signature-mismatch
    message that shows both rows. `!{IO}` over an `!{IO}` callback, `!{IO, Gfx}` and `!{Gfx}` over
    a `!{Gfx}` callback are accepted. The two tests that assert "a variable is below `{IO}`"
    in `effect_declared_at_most` keep that cell: it ranks two rows with no parameters, and the
    parameters are `sig_against_class`'s. Fixtures: `type_error/effect_instance_var_over_class`
    and `_alias`, `check_ok/effect_instance_class_row_{io_callback,io_gfx,gfx}`.

**Syntax, semantics and errors.** New syntax: §4.1's declaration. New errors, each with a
conformance `.err`: an effect variable, mode, linear type or type variable in an operation;
`effect IO`; an effect and a type of one name; an effect used as a type, and a type as an effect;
a private label in an exported type; a class method whose parameter arrow names a foreign
variable; the codegen gate; an unknown effect, moved from the parser to resolution; a label in
`main`; a label in an extern; an instance `!{e}` under a class row its parameters exceed. An
operation repeating a name reuses the existing message.

**Compatibility.** Programs written today change verdict in two classes, each rejected as
intended and fixed by writing `!{IO}` on the parameter's arrow: a rigid variable written into
state that an earlier closure reads (`arm`, `arm2`, and the same over a `MutVec` or a channel),
and a class method like `run`. Stateful roots also reject a
sound class: a local bound from an impure call that returns a stateless function, used at a pure
slot and then with a printing argument, as §6.10's `p` is rejected; binding it from a pure
expression avoids it. The two fixtures item 8 names change. No program declares an effect, and
every written label is rejected today. The
`effect_unknown_label*` parse fixtures move to `type_error/`. The census re-runs over this
repository and the downstream ones and lists every changed verdict. Interface files move to v17.

**Spec**, by stage:

- S3b-1: §2.1's declaration-keyword list gains `effect`; a new §8.7 "Effect declarations" gives
  §4.1's grammar, the operation rules (item 5), the namespace (item 3), export and import, and
  the private-label rule (item 6); the module section's import and export text names effects; §7
  rule 8's enforcement note gains cell roots and the class-method rule; rule 9's text on class
  methods (`spec-v0.md` 3196–3204) names item 8.
- S3b-2: rule 9 admits declared labels and drops "an unrecognised label would parse as a variable"
  (2978–2987, 3212–3216, 3256–3259); its extern sentence (3024–3027) names labels; rule 10 says
  `main`'s row holds only `IO`; the instance-vs-class text (3196–3204) states item 17.

`formal/spec-snapshot/` is refreshed in each commit that edits §7.

**Cost.** One more root per local bound from an impure expression whose type holds a free
variable; a `String` read from a file holds none, so ordinary `IO` blocks add few. Each call walks
the roots as it walks parameters, and `with_call_roots` copies the root list per root added, so a
block of N such locals costs N² in the worst case. A cost fixture of N stateful locals in one
block, at three doubling sizes, joins `just rooting-cost-gate` with the growth check, budgeted as
the `effect_rows_nest_*` arm is (§6.10). The label lookup is one per effect name in the bundler.

**Tests**, each failing before its stage unless marked:

- S3b-1:
  - `check_ok/effect_decl_basic` (an exported effect, an importing module calling an operation
    from an unannotated function) and `check_ok/effect_decl_headerless`;
  - `type_error/effect_decl_not_compiled`, through the emit harness, and the question path;
  - `type_error/effect_op_duplicate`, `effect_op_type_variable`, `effect_op_effect_variable`
    (also through an alias), `effect_op_mode`, `effect_op_linear`, `effect_decl_io`,
    `effect_type_same_name`, `effect_used_as_type`, `effect_private_label_exported`;
  - stateful roots: `type_error/effect_cell_root_let` (`arm`), `…_do` (`<-`), `…_do_let`,
    `…_match_arm`, `…_tuple_pattern`, `…_comprehension`, `…_closure` (`arm2`), `…_contra` (a
    setter in a contravariant wrapper), `…_curried`, `…_own_row` (a setter whose row is its
    variable), `…_late_type` (`ref_new(Nothing)`), `…_mutvec`, `…_two_cells` (premise 2);
    `run/effect_rows_local_helper` and a persistent `Vec` of functions stay accepted (pass on
    master); a test that the `MutVec` constructor is not importable (premise 1);
  - `type_error/effect_class_param_var` (`go`'s class, also through an alias and a thunk); the
    two fixtures item 8 names, changed;
  - `type_error/effect_let_performs_label`;
  - parser and layout tests for the declaration; `--emit-iface`/`--check-iface` on a module with
    an effect; a decoder round-trip per label form; a formatter round-trip; tree-sitter corpus
    cases; the cell cost fixture.
- S3b-2:
  - `check_ok/effect_written_label` (`!{gfx.Gfx}` on a declaration, an arrow, a lambda parameter,
    a `where` constraint and a class method);
  - `type_error/effect_unknown_label*`, moved; `effect_label_unresolved_alias` (a missed
    qualification caught by the canonical check); `effect_label_gap_hint` (the hint, applied);
    `effect_label_canonical_spelling` (`main.Gfx` inside `main`); in `package_resolution`, a
    foreign label's hint with its note and a foreign canonical spelling, each with a fixed form
    (`scripts/package_resolution_gate.sh`); `effect_label_in_main`,
    `effect_label_in_extern`, `effect_instance_var_over_class` (also through an alias),
    `effect_mixed_row_written` (`!{IO, Gfx, e}`);
  - §6.5's nine shapes again with a label in place of `IO`.

## 7. Codegen

- **The frame.** A `handle` allocates one GC object, the frame: the label (a static per effect
  declaration, compared by address), `next`, two save slots used by masking (`saved_head`,
  `saved_masked`), one code pointer per operation in declaration order, one more per operation
  whose result is a known ADT with at most one field per constructor (`Maybe`, `Result`, an
  enum) and that some `match` or `<-` bind performs (the unboxed twin, below), and the captures
  of all its branches together. Each branch compiles to a function that takes the frame as its
  environment. One allocation per `handle`, whatever the number of operations. The label and code
  pointers are not heap words; the collector ignores them because `sprout_heap_lookup` answers
  NULL outside the heap regions, the rule static closures rely on (`docs/compiler-internals.md`
  §Closure layout, §Handler frames; `tests/c_runtime/effect_frames.c`).
- **`handle`** builds the frame, installs it (`sprout_handler_push`), evaluates `e`, and removes it
  (`sprout_handler_pop`).
- **A perform** calls `sprout_handler_lookup(label)`, which returns the first frame with that
  label, and calls that frame's code pointer for the operation with the frame and the arguments.
  It leaves the list alone. The operation's declaration fixes the arity, so the call skips the
  `sprout_closure_arity_check` an ordinary closure application pays. If no frame matches, the
  runtime traps — an internal guard once S2 lands.
- **A result that is a known ADT with at most one field per constructor.** Such an operation's
  branch is lifted a second time as an
  unboxed twin, returning the tag and payload in an `i128` as a CPR worker does
  (`docs/try-propagate-v0.md` §5), and the frame holds its code pointer after the boxed ones. A
  `match op(..)` whose arms a CPR worker's match accepts calls the twin and splits the result, so
  no `Just` is built; a heap payload is still rooted, as `IRCallUnboxed2`'s is. So does
  `x <- op(..)` in a `do` whose bind short-circuits on `Nothing` or `Err`, as it does after a call
  to a fn with a worker; `let Just x = op(..) else …`, in a `let … in` block or a `do`, already
  did, since it is a `match`. A tail call in the
  branch to a top-level fn with a worker chains to `@f_worker`. A masked twin unmasks before every
  return. Every other perform of the operation (its whole result kept, the operation used as a
  value, other arms) calls the boxed pointer. Tuples are not covered: their worker convention
  differs. Two rules bound the code this adds. An operation gets a twin only if some `match` in
  the program has a perform of it as scrutinee, with arms a CPR worker's match accepts, or some
  Maybe or Result `<-` bind has one as its right-hand side; an operation neither matched nor
  bound has no twin and no frame word. A branch with a `handle` anywhere in it
  is not translated a second time, which would lift the inner branches twice and double the code
  per nesting level; its twin is an adapter that calls the boxed branch and repacks the result.
- **A branch whose row holds anything but `IO`** — a handled label or an effect variable — must
  run with the handlers outside its `handle` (§5). Its body is bracketed by
  `sprout_handler_mask(frame)` and `sprout_handler_unmask()`. A variable counts because it may be
  bound to any label at run time, the frame's own included: in
  `fn wrap(f: Unit -> Unit !{e}) -> Unit !{e}` whose `Gfx` branch calls `f`, a caller can pass a
  drawing `f`, and an unmasked branch would find its own frame again. A branch whose row is
  `{IO}` or pure does neither. It may still push and look up frames through a `handle` inside it,
  but a nested `handle`'s result row is part of the branch's row (§6.3), so nothing in it can
  perform a label handled outside the branch, and no lookup it makes reaches this frame or one
  below it. S2 makes rows sound. That is the common case: a branch that calls C or writes a
  `Ref`.
  The decision is made from the branch's resolved row, recorded on `THandleBranch` (a row field
  beside the body). `infer.resolve_handle_rows` writes it once the declaration's `handle`s are
  solved, reading each name as the solve reads it (`unifier.solve_handles`, `resolve_row`): a
  flexible variable is read as its floor, else by position (the reading rule of §6.3's group
  bullet: `unifier.read_var`), and a rigid variable stays a variable. This is done for a function
  group, an instance method, a top-level `let` and a question. Codegen
  (`ast_to_ir.lift_handle_branch`) masks unless the row is pure or exactly `{IO}`
  (`types.effect_is_io_or_pure`). A row never resolved is the raw inferred `body_eff`: it masks
  when it holds a label or a variable, and a raw pure or `{IO}` row runs unmasked. That is still
  safe, since a later substitution adds labels to a row only through its variables.
- **Not tail position.** `e` is followed by the pop, and a masked branch's body by the unmask, so a
  call in either one's tail position is an ordinary call. TCO, mutual TCO and contification must
  treat both so; a jump would skip the restore and leave a stale head.
- **Nothing else changes.** Function signatures, closures, class dictionaries, `!{e}` erasure and
  specialisation are as today, because no handler travels through a call.

Measured 2026-11-29 with a C microbenchmark of each path (Apple M3 Pro, `clang -O2`, the runtime in
a separate translation unit as Sprout builds it, 200M calls, best of 5, two runs; hot caches, so a
best case for every path). The benchmark has no arity check, so the perform rows are what this
design emits; an ordinary closure call would add one.

| Path | ns per call |
|---|---|
| A direct call into C, not inlined — how a library binds C today | 0.82–0.93 |
| Perform into an `IO`-only branch: lookup call, indirect call | 1.38 |
| Perform into a branch that performs a label: mask and unmask too | 2.2–3.7 |
| Save at every perform instead, rooted with `sprout_gc_push_i64_root`/`sprout_gc_pop_roots` | 2.9–3.6 |
| Rejected in D4: head as an exported global, `IO`-only branch, no call before the branch | 0.83–0.95 |
| Rejected in D4: generic get/set of the head, save at every perform with a GC root | 4.3–4.9 |

For a branch that performs a label the two ways to save cost about the same; the mask row was
measured with a C array standing in for the frame's save slots. In those C figures the design's
gain is in the first perform row: an `IO`-only branch saves nothing, about 2 ns less than saving
at every perform. A `match`, or a `Maybe` or `Result` `<-` bind, over a perform of an operation
whose result is a known ADT (`Maybe`, `Result`) takes the unboxed twin and builds no result
object. A perform that keeps the whole
result, or an operation used as a value, still boxes it.

S5-4b re-measured on compiled Sprout (`bench/effects_perform/`, `just bench-effects-perform`;
2026-12-13, Apple M3 Pro, `-O2`, runtime as a separate translation unit, best of 5; Linux is an
aarch64 container on the same machine, with every `SPROUT_*` variable cleared; per call, loop
included — the empty loop is 0.27 ns on both). Full table, IR check and reading:
`bench/results-2026-12-13-effects-perform.md`.

| Path | macOS ns | Linux ns |
|---|---:|---:|
| Direct call to a C extern | 0.83 | 0.82 |
| Closure call, arity-checked | 1.90 | 1.64 |
| Perform, unmasked branch | 1.63 | 1.64 |
| Perform, masked branch (its label perform not taken) | 4.15 | 4.18 |
| Perform, masked branch that performs an outer label | 5.27 | 5.30 |
| `Maybe`-returning operation, unmasked branch | 8.24 | 7.65 |
| Perform into a 200-operation handler | 1.66 | 1.66 |
| Perform past 4 / 16 frames of other labels | 3.67 / 8.43 | 3.79 / 7.81 |

A perform costs 0.27 ns less than a closure call on macOS and the same on Linux: the arity check it
skips is at most a few tenths of a ns. Masking adds 2.5 ns on both platforms (`masked_idle` minus
`perform`), above the 0.8–2.3 ns the C microbenchmark implied, so the unmasked branch (S5-3) saves
2.5 ns per perform. The C row's source is not in the repository and its branch body is not
recorded: `masked_idle` is 0.5–2.0 ns above that row's 2.2–3.7 ns and `masked_perform` 1.6–3.1 ns
above. That row kept the save slots in an array with no write barrier, and
`sprout_handler_mask` writes through one (§8); whether that explains the gap is not measured. The C
rows put the gain over a save at every perform at about 2 ns; that alternative is not re-measured.
The frame's size does not matter (200 operations cost the same as one), the lookup costs 0.4–0.5 ns
per frame it walks past, and a boxed result adds 6.6 ns on macOS and 6.0 on Linux. Linux is within
14% of macOS on every path and ranks the paths the same, except that perform, wide and closure
(1.6–1.9 ns) swap places.

The `Maybe`-returning row was measured before the unboxed twin. With it, a `match` over a
`Maybe Int` perform whose branch calls a fn with a worker costs 2.4–2.6 ns per call in a 30M-call
loop on macOS (M3 Pro, `-O2`, three runs), against 8.2–9.5 ns before; a `Maybe` of a 7-`Double`
record costs 10.2–12.2 ns against 17.4–20.9, its direct call 8.5–10.3. Not re-measured on Linux.
A branch with a `handle` in it gets an adapter twin, which saves nothing: a `match` over its
operation pays the boxed branch's allocation and one more direct call. A twin slot belongs to the
operation, not to one handler, so the perform site cannot skip the adapter.

## 8. Runtime addition

Approved 2026-11-30: the five functions and the two `Task` fields below. AGENTS.md "Builtin vs
Stdlib" 4–6. Each function is listed in `runtime/APPROVED_BUILTINS` with this justification.

- **Two fields on `Task`** in `runtime/sprout_scheduler.c`: `handlers`, the list head, and
  `masked`, the most recently masked frame. Task-0 has both; a new task starts with both null.
- **Rooting**: each is one fixed slot, rooted where `task_create` roots `work` and `chan_pending`,
  and for task-0 where `sprout_scheduler_init` roots `g_task0.chan_pending` (task-0 has no `work`
  root to copy). Masked frames form a chain through their `saved_masked` slots, so the chain and
  every saved head hang from `masked`; masking allocates nothing. A frame is never masked twice at
  once, so the chain never cycles. A frame is masked only by its own branch, and is off the list
  while that branch runs, so no lookup inside it finds the frame again. An unmasked branch's lookups
  reach only frames pushed inside it (§7). Frames are never shared between tasks. A change to what
  an unmasked branch may perform — §11's partial handlers, a narrower mask test — must re-check
  both. A force-dropped task's fields are never read after the drop.
- **Write barrier**: the save slots are written into a frame that may already be marked, so each
  write goes through the GC write barrier (`sprout_gc_write_barrier`).
- **Functions**, each reading `g_current_task`:
  - `sprout_handler_push(frame)`: set the frame's `next` to the head; make the frame the head.
  - `sprout_handler_pop(frame)`: make the frame's `next` the head; trap if the frame is not the
    head.
  - `sprout_handler_lookup(label)`: the first frame with `label`; trap if none.
  - `sprout_handler_mask(frame)`: store the head in `saved_head` and `masked` in `saved_masked`;
    make the frame `masked` and its `next` the head.
  - `sprout_handler_unmask()`: restore the head and `masked` from the frame in `masked`, then
    zero that frame's two save slots (a store of 0 needs no barrier); trap if none is masked.

Why it cannot be Sprout: the state is per task, and only the scheduler knows which task is
running. Sprout has no module-level mutable state; a `Ref` would have to be passed to every call,
which is the context argument this design exists to avoid. Alternatives to the whole mechanism are
in D3; to this interface, in D4.

## 9. Decisions

**D1 — `handle` and `effect` become hard keywords.** `docs/try-propagate-v0.md` §4.7 already fixes
the handler's spelling as `handle`. Both words are common identifiers today (non-comment lines,
2026-11-29):

- `handle`: 142 lines, 42 in `stdlib/net.sprout` and 26 in
  `examples/twelve_dollar_server/sqlite/connection.sprout`.
- `effect`: 74 lines, e.g. `after(effect: …)` in the prelude.

Code outside this repository that uses either word renames before the keyword lands.

Rejected: contextual words. `handle` starts an expression, where `handle(x)` reads both as a call
and as a handler over `(x)`. `effect` would start a top-level declaration with an identifier token,
which nothing does today: the declaration-start checks in `token.sprout`, `layout.sprout`,
`parser.sprout` and `lint_rules.sprout` all key on keyword tokens. Spec §5.8's contextual words
(`linear`, `borrowing`, `consuming`, `once`, `local`) all follow a keyword or sit in a type. A new
path through four files costs more than renaming 74 identifiers.

**D2 — no `k`.** §4.2. Rejected: keeping `k` with a check that it is called once, last. The check
is the whole of its meaning, so the binder adds syntax and an error class and nothing else.

**D3 — dynamic binding through the running task.** §5, §7. Rejected:

- *Lexical capture*: a function value keeps the handler where it was created. The type
  `Rect -> Unit !{Gfx}` then means two things. With `let f = draw_one` bound outside, a `handle`
  whose operand calls both `draw_one(r)` and `f(r)` type-checks as handling both, but `f(r)` runs
  the outer handler, so a recording test passes while missing draws. And `run_tests(name, suite)` cannot
  handle `suite`, which bound its handler before `run_tests` ran.
- *Lexical capture with capture sets in types*, Effekt's boxed functions: honest, but every
  function value's type gains a capture set — a type-system feature larger than this design.
- *Hidden parameters on named functions, capture only when a value enters an `!{e}` slot*: a
  value's calling convention then depends on its type, and no coercion exists under a type
  constructor. A `List (Unit -> Unit !{Gfx})` passed to `fn run_all(fs: List (Unit -> Unit !{e}))`
  is called with the wrong arguments.
- *A handler argument on every closure call*: correct, but changes the calling convention of all
  code, including code that never uses a handler.
- *An implicit record of functions instead of an effect*: honest, but the label leaves the types,
  and showing in signatures which functions touch the state is the point.

**D4 — one frame per `handle` on the GC heap; the head on the task, behind runtime functions; the
save in the branch.** Rejected:

- *The draft's stack record*: a task can park inside a `handle`, and a heap object is rooted by the
  existing rules.
- *An exported global head that compiled code reads and writes*: the first runtime global compiled
  code would touch, outside `just check-approved-builtins`, which audits functions only. With the
  save in the branch it saves the lookup call: 0.83–0.95 against 1.38 ns (§7).
- *The save at every perform, rooted by the caller*: about the same cost as masking for a branch
  that performs a label, and about 2 ns more for an `IO`-only branch, which under masking saves
  nothing (§7).
- *Generic get/set of the head with the save at every perform*: three calls and a GC root per
  perform, 4.3–4.9 ns (§7).
- *A closure per branch*: one allocation per operation per `handle`, a couple of hundred for a
  large effect, against one frame.

**D5 — a declaration that writes no return type has its row inferred.** §6.13. Rejected: an
omitted row pure for every declaration, which no surveyed language that allows an unannotated
declaration does, and which gives `fn go(f, x)` and `let go = \(f, x)` different rules.

**D6 — a written row bounds the body's flexible variables, judged at the group boundary.** §6.13.
Rejected: every open variable rigid, which rejects `fn apply(f) -> Int = f(1)` and needs a
message naming a variable nobody wrote.

## 10. Stages

§6.5's shapes and §6.7's sites are where a stage starts, not a proof that they are complete. Each
stage first greps every caller of the functions it changes (`take_bound_obligations`,
`record_effect_report`, `bound_obligation_error`, …) and adds a test per path it finds; the trap
in a perform (§7) catches what that misses.

Each stage is one PR, tests first (AGENTS.md Definition of Ready), with a reseed, the golden-IR
diff and the rooting-cost gate. A stage that edits a spec section the Lean model snapshots
refreshes `formal/spec-snapshot/` in the same commit, with the model change
(`docs/lean-model-v0.md`).

| Stage | Scope | Tests |
|---|---|---|
| ~~S0 keywords~~ | **Landed** (#933). Reserve `handle`, `effect`. Code outside this repository renames first; then sprout-lang renames its uses (including spec §5.8's `handle(conn)` example) and adds the keywords to `lexer.is_keyword` and the IntelliJ lexer's `KEYWORDS` in one commit — the old seed lexes both spellings. tree-sitter-sprout highlights a keyword by the construct that holds it, so it gains `handle` and `effect` with their constructs in S3 and S4 | lexer test; IntelliJ lexer test; full suite |
| ~~S1 representation~~ | **Landed** (#936). `Effect` becomes labels plus variables, today's rules read it through `types.effect_shape`, whose callers S3 rewrites; every verdict unchanged; golden IR unchanged except the compiler-bundle smoke shape, which compiles `stdlib.compiler.*` | the full suite as is |
| ~~S2a externs and joins~~ | **Landed** (#937). §6.5's extern rule, through aliases too, with rule 9's stored ban; a test that `+`, `<` and `==` reject a joined arrow type; `++` over concrete arrows pinned in both operand orders | an extern failure fixture per position; each stored position and the extern through an alias |
| ~~S2b rigid variables~~ | **Landed** (#938). §6.5 over today's effects, where the only label is `IO`: rigid variables in declaration and instance bodies, both slot sides, the writers' guard, `bind_open`'s pure arrival, rows resolved, `++` through a fresh result variable; the two migrations; spec §7 rule 8's rigid variables, property 3 and the enforcement note. The Lean model has no effect variables yet: `docs/lean-model-v0.md` stage 4 | conformance per shape, both argument orders, the pure- and `IO`-slot forms, `[f] ++ [noisy]` under a declared `!{e}` |
| ~~S2c-1a barriers~~ | **Landed** (#941). `docs/binding-group-inference-v0.md` §7.4: externs, types, wraps, records and aliases stop being barriers; singleton groups at module start | §7.4's tests; census of changed verdicts |
| ~~S2c-1b top-level `let` ordering~~ | **Landed** (#943). `docs/binding-group-inference-v0.md` §7.5: a `let` as a graph node, initialisation in dependency order through functions and instance methods, a cycle through a `let` an error | §7.5's tests |
| ~~S2c-2 call rows~~ | **Landed** (#949). §6.9: a call's row read from the callee's arrow after the call's unification; the nullary demand from the callee's own thunk | §6.9's tests |
| ~~S2c-3 rows keep variables, §6.2's checks~~ | **Landed** (#955). §6.10: a call closes what no root reaches; no floor read at `if` or a branch. §6.11: ceilings as rows, rule 3 at every write and binding, bounds carried into rows, exact both ways, rule 0, the peer join writes no effect, a negative-only top-level `let` variable reads as its ceiling; master's bindings kept | §6.10's and §6.11's tests, including one per meet cell |
| ~~S2c-3b deferred field reads~~ | **Landed** (#975). §6.12: the discharge meets the field as a value and keeps its effect substitution in all four `finish_field_obligations` callers, the report after it; a call through a pending read gets a fresh effect variable; pending reads are roots; reads of one receiver share a variable | §6.12's tests |
| ~~S2c-4 group boundary and removals~~ | **Landed** (#989). §6.13: floors as rows and aliases only, `freshen_one`, the unknown callee's fresh variable (§6.9, §6.11); threading within a group, the row placeholder, the boundary judgment, the commit read, the inferred row in `TFnDecl`, a sibling's rigid variable; spec and the Lean model's inferred case | §6.13's tests; census re-run |
| ~~S3a labels in the typing~~ | **Landed** (#992). §6.14: a label told by its spelling, canonical order, `ShapeClosed`, §6.2's rules for every label, gaps carrying labels, mixed rows kept in schemes, rule 9's helpers on closed rows, keys and mangling, interface v16. No syntax; verdicts change only in §6.14's Compatibility classes | §6.14's tests; census |
| ~~S3b-1 `effect` declarations~~ | **Landed** (#1001). §6.15 items 1–12: the declaration (token, layout, parser, AST, formatter, lint, tree-sitter), the label namespace and operations in the bundler, labels in an unnamed module, operations checked as externs are, private labels, cell roots, class-method rows, interface v17's effect table, the codegen gate, the `check_ok/` corpus. Labels reach types only through inferred rows | §6.15's S3b-1 tests; census |
| ~~S3b-2 written labels~~ | **Landed** (#1006). §6.15 items 13–17: rule 9 lifted, labels resolved and checked canonical, the unknown-effect error in resolution, `main`, externs, class methods, the instance-under-class rule (delivered by #996's check). Labels in the Lean model are its stage 4b (`docs/lean-model-v0.md`) | §6.15's S3b-2 tests; §6.5's shapes with a label |
| ~~S4 `handle`~~ | **Landed** (#1010, #1013, #1020). Parser, layout (`with` followed by a label), formatter, tree-sitter, typed AST, typing (§6.3–6.4) with the group solve and the report after it, §6.8's handler errors. S4-1 has the syntax end to end, the typed node, §6.8's branch errors and the branch capture check, with the label left in the row (§6.8 note). S4-2 stage 2a: §6.3's solve (`unifier.solve_handles`) and its three errors on function groups; stage 2b: the same solve over an instance method, a top-level `let` and a question, each a group of one, with the report after it. S4-3: §6.4's borrowed captures, the operand-consumes-a-lent-value error, the `local` parameter in a branch | parser tests; conformance success and failure, including a sibling `handle` reached through a `Ref` and a mutually recursive group, each in both orders |
| ~~S5 runtime and codegen~~ | **Landed** (#1021 to #1027). §7, §8; `just linux-smoke`. S5-1 (done) has §8's runtime, the five declares and the frame layout; S5-2a (done) the IR ops; S5-2b (done) translation, with the gate open and every branch masked; S5-2c (done) the tail-call pins, cost arm, `-O2` run and smoke shape; S5-3 (done) the unmasked branch; S5-4a (done) the task and GC tests (`tests/stdlib/test_effect_tasks.spr`, `tests/gc_gen/effect_masked_chain.spr`); S5-4b (done) the cost probe (`bench/effects_perform/`, §7) | below |
| ~~S6 `Test`~~ | **Landed** (#1028). `effect Test` (one operation, `expect(c: TestCase)`), the `expect_eq`/`expect_true`/`expect_false`/`expect_approx` wrappers, `run_tests` and `run_tests_cases` in `stdlib/test.sprout`, beside the old API; `suite_report` is the pure report `run_suite` shares | `tests/stdlib/test_test_effect.spr`; `tests/conformance/type_error/test_effect_unhandled.spr` |
| ~~S7 tooling and docs~~ | **Landed** (#1030). Go-to-definition on a bare operation or method imported through its label or class (`bundler.selective_import_binds`), and on an operation lands on its own line; hover on an operation pinned by test; `examples/effect_handlers.sprout`; `docs/idiomatic-sprout.md` §"Keep per-call-tree state in an effect"; README limits | `tests/stdlib/compiler/test_lsp_driver.spr`, `test_definition_lookup.spr`, `test_repl_handle_row.spr`, `test_selective_import_binds.spr` |

`ide/` has no syntax highlighting by design (`docs/ide-v0.md` non-goals), so it needs no change for `effect` and `handle`. The IntelliJ lexer already lexes them (`editors/intellij/.../SproutLexer.kt`, `KEYWORDS`).

S5's tests landed: ~~a value-returning operation; nested handlers of one label; a branch performing
its own label; a tail call in a masked branch's body; a lambda through a specialised `list_fold`;
an operation used as a value; a `run_tests`-style handler function; a closure stored in a `Ref`
and called inside a second handler; a self and a mutual tail call inside a `handle` body~~
(`tests/stdlib/test_effects.spr`); ~~nested masked branches with a GC between them; GC during a
nested branch; two tasks with different handlers interleaving through `task_yield`; a
`scope_cancel` drop while parked inside a branch; a `handle` inside a `with_timeout` body~~
(`tests/stdlib/test_effect_tasks.spr`, in `just test-stress`); ~~an `-O2` run~~
(`just o2-codegen-smoke`); ~~the cost probe~~ (`bench/effects_perform/`, §7).

A library that moves its state into an effect adds the label to the row of every function on a path
to a perform; call sites do not change.

Spec changes: §2 keywords with S0; rule 8's rigid variables, rules 8 and 11's check list, property 3 and the enforcement note after rule 16 with S2b (S2c removes the last channel the note names); §2.1's
declaration-keyword list and class-body rule with S3, its `with` rule with S4; §6 and §7 rules 8–10
with S3 and S4; §5's semantics with S5. This change points `docs/effect-system-handlers-draft.md`,
`BACKLOG.md`, `docs/try-propagate-v0.md` §4.7, `docs/byte-buffer-v0.md` and
`docs/math-partiality-v0.md` here; references to the draft's §11 (`exn`) stay on the draft.

## 11. Open

- **Composable handler functions** (§6.3) need open rows with a "lacks `L`" constraint on the
  variable, so a handler for `L` over `!{L, e}` cannot catch an `L` arriving through `e`.
- **Partial handlers.** A frame with no code pointer for an operation could pass it outward, keeping
  `L` in the result row. Cheap in this design (a null slot continues the walk); it would let a test
  handler intercept a few operations of a large effect. Not needed while an effect's handlers live
  next to it.
- **Faster performs, if S5's probe asks for it.** Linking with LTO lets the lookup inline: in the
  §7 benchmark it brought a perform to 0.81 ns, level with a direct C call, but Sprout's build does
  not use LTO and it is untested on Sprout's IR. A result that fits two words already comes back
  unboxed through the twin when it is matched, or `<-`-bound as a `Maybe` or `Result` (§7); a
  kept result and a record result are still built boxed. A handler known at compile time, after
  inlining, makes the perform a direct call. A per-label cache helps if walks grow.
- **One-way variable edges.** Rule 2 merges two flexible variables (§6.2), which rejects some
  sound calls. Recording `w ≤ v` and pushing floors along it, during inference and the `handle`
  solve, accepts them; it is a constraint graph rather than a substitution.
- **Multi-core tasks.** The head is per task, so it moves with the task. Handler state shared
  across tasks (a `Ref` captured by a branch) needs the rules multi-core brings for any `Ref`.
- **Forward compatibility.** A later `resume k` or an `exn` effect (the draft's §11.3 Universe A)
  unwinds to a frame; the per-task list is where such a frame lives. Universe B (`Result`
  threading) does not interact with this design.
