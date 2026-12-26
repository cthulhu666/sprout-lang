## 6. Evaluation Semantics (Strict)

1. Function application: evaluate callee, then args left-to-right.
   A call to a known function must supply exactly its parameters: supplying fewer is a
   compile error (`'f' expects N arguments, got M`, §5.3), and so is supplying more.
   A call to a function **value** (a `let`-bound lambda, for one) is counted at run
   time, after its arguments are evaluated: a count other than the value's arity, fewer
   or more (up to what its type takes, counting every arrow), stops with `runtime error:
   this function value expects N arguments, got M`. More arguments than the value's type
   takes is a type error. To bind some arguments now, use a `_` placeholder (§5.3),
   which builds a closure that captures the supplied ones.
2. Lambda expression: evaluating a lambda produces a closure that captures the current lexical environment.
3. Function-local `where` bindings evaluate in source order after function parameters are bound, with each binding extending the environment for later bindings and the final body.
4. `let`: evaluate RHS immediately, then bind. A `let` runs even if its name is never used: a pure RHS can still panic.
5. Binary operators: evaluate left operand, then right operand.
   - Integer division `/`: dividing by zero **panics** with a runtime error
     (`division by zero`) rather than producing an undefined result. `INT_MIN / -1`
     also panics, for the same reason: it is the one input for which the mathematical
     quotient does not fit in `Int`. For a total, non-panicking division use
     `safe_div : Int -> Int -> Result DivByZero Int`, which returns `Err(DivByZero)`
     in exactly those two cases.
   - `Int` addition, subtraction, multiplication, and unary negation **panic** on
     overflow, with a source-located message naming the operator; see §8.1. `Int`
     never silently yields a wrong value. `BigInt` (`docs/bigint-v0.md`) is the
     escape hatch for values that do not fit in 64 bits.
   - `Double` operators never panic; they give IEEE 754 results (§4.1).
6. Short-circuiting:
- `a && b`: evaluate `b` only if `a` is `true`.
- `a || b`: evaluate `b` only if `a` is `false`.
7. `if`: evaluate condition, then exactly one branch.
8. `match`: evaluate scrutinee once, then patterns in order, evaluate first matching branch.
9. Constructors and tuples evaluate fields left-to-right before construction.
10. Top-level `let` initializers run in dependency order (§5.2), imported modules first.
11. `do` block: statements evaluate top to bottom, and a `let` or `<-` binding is in
    scope for the statements below it. The block's value is its last statement's,
    unless a fallible bind (§5.9), a failing `try` (§5.9.1) or a refutable binding's
    `else` (§5.2.2) ends it first.

Effect note for v0:

- Calling a function typed with `!{IO}` behaves like any other strict function call.
- Effects happen when the call expression is evaluated.
- Host-implemented builtins participate in effect checking exactly like ordinary
  functions; their declared function type is the language contract. A builtin has
  no Sprout body to infer from, so its declaration is taken on trust and is the
  one place the effect discipline rests on an assertion rather than a check —
  which is why the rule below is stated normatively and `runtime/APPROVED_BUILTINS`
  requires a justification per entry.
- **`unsafe_pure`** is the second such place. `stdlib.unsafe` declares
  `unsafe_pure(action: local Unit -> a !{IO}) -> a where linear a`, which runs `action(())` and gives its result a
  pure type. The caller asserts that, apart from a trap, the action's effects are observable only
  through its result. It is a compiler intrinsic with no C symbol, reserved for the stdlib
  modules the compiler lists (`stdlib.linvec`; module names under `stdlib` belong to the stdlib
  root, §"Externs are outside the module system"): a reference from any other module, a declaration
  outside `stdlib.unsafe` and `export` on it are compile errors. Its argument must be a lambda
  literal, and the name cannot be used as a value. Design: `docs/unsafe-primitives-v0.md`.
- A builtin uses `!{IO}` when evaluating the call may interact with runtime or
  external state such as terminal IO, files, environment, network, randomness,
  or host-backed analysis services **in a way the rest of the program can
  observe**. The qualifier is normative: the test is whether a *continuation* can
  tell the call happened, not whether the implementation touches a descriptor.
  The two readings differ only on builtins that abort, covered below.
- A builtin stays pure when it only computes or transforms values, even if its
  result type is `Maybe ...` or `Result ...`.
- **Aborting the program is not an effect.** A builtin that may terminate the
  process stays pure. An abort has no continuation, so no Sprout expression can
  observe it, and no caller behaves differently for having called a function that
  might abort — if it aborts, the caller does not run.

  This is not a new exemption; it is what the prelude has always done.
  `sprout_fail` writes `runtime error: <msg>` to stderr and calls `exit(1)`, and
  over 200 of its call sites sit behind builtins that are overwhelmingly declared
  **pure**: `vector_length : Vector a -> Int` aborts on a null vector, as do
  `vector_get`, `str_len` and most of the rest.
  Under the descriptor-touching reading every one of them would be `!{IO}`.

  `panic : String -> a` is the only builtin whose *sole purpose* is to abort, and
  until 2026-08-16 it was the only one annotated `!{IO}` for it. That made it the
  odd one out rather than the exception, so it is now declared pure like the rest.
  Its bottom-shaped return type `a` already carries the only information a caller
  can act on: this does not come back.

  The cost was measured in both directions: as `!{IO}` it made nine functions in
  `stdlib/compiler/` — pure in every case where they return, ending in
  `| _ -> panic("… (internal error)")` — report as effect gaps. It also matches
  every language surveyed; Java, Swift and Zig each track recoverable failure in a
  signature and each deliberately exempt the abort, and Koka, the one language
  that tracks it, tracks it as `exn`, a separate weaker effect inside its own
  `pure` alias rather than folded into `io`. Rationale and primary sources:
  `docs/effect-enforcement-v0.md` §6.

  Note this does **not** generalise to "diverging calls are pure". An infinite
  loop is not an abort; a Sprout function that never returns but keeps running
  can still perform observable I/O, and its effects are tracked as usual. The
  exemption is for termination of the whole program, which is why it covers
  exactly one builtin.
- v0 provides only restricted effect polymorphism via a single effect variable
  per signature, such as `!{e}`.
- v0 does not provide delayed execution or open effect rows (a label beside an
  effect variable). Effect handlers exist only as `handle` over a declared
  effect (§5.5a, §8.7).
- Because top-level `let` bindings must be pure, imported modules do not perform
  effectful initialization merely by being loaded.

> **Enforced.** A top-level `let` whose initializer's resolved effect is not pure is a
> compile error, reported with the §7 rule 8 post-pass: `let boom = print("at load time")`
> is rejected, and so is `let x = loud()` for a user `!{IO}` function. An unresolved
> effect variable counts as not pure. `--phase effects` prints such a `let` as `LET`.

