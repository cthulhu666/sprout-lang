![Sprout logo](logo.png)

# Sprout

[![CI](https://github.com/cthulhu666/sprout-lang/actions/workflows/ci.yml/badge.svg)](https://github.com/cthulhu666/sprout-lang/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache%202.0-blue)](./LICENSE)

A statically typed functional language that compiles to native binaries. Its compiler checks
more than types: which functions may do IO, that every connection is closed exactly once, and
that every case is handled. The compiler is written in Sprout.

> **Status: v0.** [`docs/spec-v0.md`](./docs/spec-v0.md) is normative; a feature it
> does not specify may still change.

## A taste

**Pipes.** Count the words in a line:

```sprout
import stdlib.string as string
import stdlib.list (frequencies)

fn main() -> Unit !{IO} =
  "To be, or not to be, that is the question"
    |> string.to_lower_ascii
    |> string.replace_all(",", "")
    |> string.words
    |> frequencies
    |> print
```

```
{be: 2, is: 1, not: 1, or: 1, question: 1, that: 1, the: 1, to: 2}
```

**A web server.** `hello` has no `!{IO}`, so the compiler guarantees it cannot touch the disk
or the network.

```sprout
import stdlib.http_server (HttpRequest, HttpServerResponse, serve, ok, request_path)
import stdlib.net (listen_local, tcp_error_message)

fn hello(req: HttpRequest) -> HttpServerResponse =
  ok(`Hello from ${request_path(req)}`)

fn main() -> Unit !{IO} =
  match listen_local(8080) with
  | Ok listener -> serve(listener, hello)
  | Err e -> panic(tcp_error_message(e))
```

```
$ curl localhost:8080/sprout
Hello from /sprout
```

**Use after close, caught at compile time.**

```sprout
import stdlib.net as net

fn main() -> Unit !{IO} =
  match net.connect("example.com", 80) with
  | Err e -> print(net.tcp_error_message(e))
  | Ok conn ->
      do
        net.close(conn)
        net.write_all_utf8(conn, "hello")
        print("sent")
```

```
9:28: ERROR: check: linear value 'conn' is used after the call to `net.close` used it up at 8:19
```

Forgetting the `net.close` entirely is a compile error too.

## Why Sprout

- **Types you rarely write.** Hindley–Milner inference with typeclasses. Exhaustive
  matching, and `Maybe`/`Result` in place of null and exceptions.
- **Purity the compiler checks.** Effects are part of a function's type and are checked:
  IO under a pure signature does not compile, nor does passing an IO function where
  a pure one is expected.
- **Resources released exactly once.** Linear types with `consuming` and `borrowing`
  parameter modes: the compiler checks that a socket or task handle is closed once,
  and never used after.
- **Native and small.** One binary per program, a small C runtime with a GC, and green
  tasks for concurrency. No VM.

## Effects you define

```sprout
effect Log
  fn log(msg: String) -> Unit

fn review(amounts: List Int) -> Unit !{Log} =
  list_each(\a -> if a > 100 then log(`${a} needs approval`) else (), amounts)

fn main() -> Unit !{IO} =
  do
    # Run it with logs printed...
    handle review([40, 250, 900]) with Log
    | log(msg) -> print("audit: " ++ msg)

    # ...or with logs collected, as a test would.
    seen <- ref_new([])
    handle review([40, 250, 900]) with Log
    | log(msg) ->
        do
          old <- ref_read(seen)
          ref_write(seen, Cons(msg, old))
    logged <- ref_read(seen)
    print(list_reverse(logged))
```

```
audit: 250 needs approval
audit: 900 needs approval
[250 needs approval, 900 needs approval]
```

`review` can log and do nothing else: `!{Log}` is in its type. The caller decides what a log
does, so there is no mock and no global logger. See
[`examples/effect_handlers.sprout`](./examples/effect_handlers.sprout) and
[`docs/effect-handlers-v0.md`](./docs/effect-handlers-v0.md).

## The language

- **Functional core** — algebraic data types, exhaustive pattern matching, immutable
  values, tuples, records (`p.name`, `p with (name = …)`), function-local `where`
  blocks, `Int`/`Double` with `0x`/`0b` literals.
- **Typeclasses** — `Eq`, `Ord`, `ToString`, `Semigroup`, `Monoid`, `Functor`,
  `Foldable`, … with return-type dispatch and `deriving`. Existential constructors
  (`(any C)`) give trait objects and heterogeneous collections.
- **Effects** — a function that writes a return type and no row is pure; effectful ones
  carry `!{IO}`, and higher-order helpers take an effect variable `!{e}`. A function that
  writes no return type has its effect inferred. Over-declaring is fine: the
  rule is *inferred ⊑ declared*. `panic` is pure
  ([why](docs/effect-enforcement-v0.md#6-is-panic-an-effect-decided-no)).
- **Linear types** — `consuming`, `borrowing`, `once` and `local` parameter modes.
- **`wrap` newtypes** — zero cost and abstract across a module boundary, so one can
  carry an invariant its inner type cannot. Erased type parameters give units and
  typed handles for free ([guide](./docs/wrap-type-params-v0.md)).
- **Sugar** — `|>`, partial application with `_` holes (`add(_, 1)`), list
  comprehensions (`[x * x for x in 1..n if x > 2]`), `do` for
  `Maybe`/`Result`/`IO`, `let..else`, `try`, template literals.

Implemented but not yet in the spec: green-task concurrency with channels and
`select`, `Char`/Unicode text, `stdlib.regex`, growable `MutVec`.

## Examples

| Example | What it shows |
|---|---|
| [`http_web_server`](./examples/http_web_server.sprout) | Routes and logging middleware on `stdlib.http_server` |
| [`concurrent_fetch`](./examples/concurrent_fetch.sprout) | Three tasks in one scope finish in the time of the slowest |
| [`linear_resources`](./examples/linear_resources.sprout) | A handle the compiler makes you release exactly once |
| [`effect_handlers`](./examples/effect_handlers.sprout) | One `Log` effect, handled once to print and once to record |
| [`wrap_typed_money`](./examples/wrap_typed_money.sprout) | Zero-cost distinct types for account ids and cents |
| [`existential_shapes`](./examples/existential_shapes.sprout) | A user-defined interface used as a trait object |
| [`json_demo`](./examples/json_demo.sprout) | Building and printing JSON, and refusing a value JSON cannot hold |
| [`digit_recognizer`](./examples/digit_recognizer/) | A neural network that learns handwritten digits (92% test accuracy) |
| [`aoc_2025_day_1`](./examples/aoc_2025_day_1.sprout) | Advent of Code 2025, day 1 |

The largest Sprout program is the compiler itself, in [`stdlib/compiler/`](./stdlib/compiler/).
All examples: [`examples/`](./examples/).

## Quick start

### Try it with Nix

No clone or setup is needed. Install [Nix](https://nixos.org) with flakes on; the
[Determinate installer](https://docs.determinate.systems) turns them on for you:

```
curl -fsSL https://install.determinate.systems/nix | sh -s -- install
```

With the official installer, flakes are off: add `experimental-features = nix-command flakes`
to `~/.config/nix/nix.conf`. Then:

```
nix run github:cthulhu666/sprout-lang       # REPL
nix shell github:cthulhu666/sprout-lang     # put `sprout` on PATH in this shell
```

In that shell:

```
sprout run hello.sprout [args...]     # compile and run
sprout build hello.sprout [-o out]    # write a native binary (default name: hello)
sprout repl                           # REPL; bare `sprout` starts it too
sprout help
```

Nix fetches clang 22 and builds the compiler and REPL from the committed seed; the first run
takes a few minutes, later runs reuse the build. A `sprout build` binary links against the Nix
store, so it runs on this machine until `nix-collect-garbage` removes that build; it is not a
binary to copy elsewhere. `sprout run` keeps its binaries in `~/.cache/sprout/run`. Imports
resolve from the file's directory: `import util` reads `util.sprout` beside it (which starts
with `module util`), and `import lib.util` reads `lib/util.sprout`. A module may not share its
first name segment with a stdlib module (`log`, `json`, `test`, …); the compiler says which one
clashes.

### Build from source

There are no prebuilt binaries yet. To work on Sprout, clone the repository and run the
development setup on macOS or Linux:

```
./scripts/setup-dev.sh
mise exec -- just run examples/fizzbuzz.sprout
```

`just compile-native <file> <out>` writes the native binary instead of running it.

The setup installs the system and repository-managed toolchain, configures Git hooks, and
bootstraps the self-hosted compiler. It supports Homebrew and the APT, DNF, Pacman, and Zypper
Linux families; on Debian and Ubuntu it installs the required LLVM/Clang 22 from apt.llvm.org.
WSL follows the Linux path. Use `./scripts/setup-dev.sh --print-plan` to inspect what it would
install. Full toolchain, tasks, driver CLI and platform support:
[docs/development.md](./docs/development.md).

## Tooling

- **Formatter and linter** — `just fmt-file <file>` and `just lint-file <file>`.
- **Language server** — `sproutd` serves LSP: diagnostics, go-to-definition, hover,
  completion. A JetBrains plugin lives in [`editors/intellij`](./editors/intellij).
- **REPL** — `just build-sproutd && just repl`. `:load FILE` opens a file so all its top-level
  names, private ones too, are callable (a different file clears the prompt's declarations and
  imports); `:reload` checks it again after an edit; `:type EXPR` and `:instances TYPE`
  inspect. Details: [docs/repl-load-v0.md](./docs/repl-load-v0.md).
- **Diagnostics** — errors carry `line:col`, check exhaustiveness, report unknown
  names and missing instances, and many say how to fix the code:

```
ERROR: check: range `range_up(5, 1)` is empty, so it yields no values: the start
bound 5 is above the end bound 1, and it counts upward only. To count downward
write `range_down(5, 1)`
```

## Limits (v0)

- **Diagnostics** show `line:col` only: no file path and no source excerpt yet.
- **Packages** — no package manager. A name whose first segment the stdlib owns (a
  top-level `*.sprout` stem or subdirectory) resolves in the stdlib, short (`math.int`) or
  prefixed (`stdlib.math.int`). Any other name, dotted or bare, needs one
  `--package-root <dir>`; without it the import is an "unknown module" error at its line
  (spec §Imports; [packaging-v0.md](./docs/packaging-v0.md) §10).
- **Effects** — `effect` declarations and `handle` work (spec §5.5a, §8.7), but a row
  holds labels or one effect variable, not both: `!{IO, e}` is rejected, and so is an
  inferred type that needs it (spec §7 rule 8). Open effect rows are not supported, so a
  handler function cannot pass other effects through
  ([effect-handlers-v0.md](./docs/effect-handlers-v0.md) §11). A task body is `!{IO}`, so a
  label does not cross `task_spawn` or `with_scope`.
- **C structs** — an `extern type` (a record with C layout) can be passed to and returned from an
  `extern fn` by value when the compiler has a `--target` (the launcher, the REPL and the analysis
  service pass the host's; a program in the REPL can only call a C function the eval link has, the
  runtime and libc). A struct inside a
  struct is supported; arrays, unions and reading a struct through a pointer are not
  ([c-structs-v0.md](./docs/c-structs-v0.md), #925).
- **C calling Sprout** — `c_callback(f)` gives C a function pointer to a top-level Sprout function
  with scalar, `Ptr` and by-value extern-type (struct) parameters and result, for libraries such as
  `qsort` and WebGPU (a struct needs `--target`). A closure becomes a C pointer only through a declared
  slot (`c_closure_slot`, [c-closures-v0.md](./docs/c-closures-v0.md): one slot per pointer, installed
  from a known count of places, not one per runtime closure), a name C can look up is not supported, and a
  call from a thread the runtime did not start exits the process (`c_listener` takes those); a callback that would park the task (a channel, sleep or
  socket wait) stops the program. See [c-callbacks-v0.md](./docs/c-callbacks-v0.md), #926.
- **C calling Sprout from its own threads** — `c_listener(f, capacity)` gives C a function pointer any
  thread may call: the call is queued and the program runs `f` on its own task with
  `c_listener_poll` or `c_listener_wait`. `f` returns `Unit` and takes scalars and pointers, so C
  gets no result and no struct by value; a pointer argument is the library's, valid only during
  its call. One listener per function is open at a time. See [c-listeners-v0.md](./docs/c-listeners-v0.md), #926.
- **C userdata** — `c_handle_new(v)` keeps a Sprout value alive and gives C a pointer to pass as
  userdata; `c_handle_get(p)` returns it inside a callback, typed, and `c_handle_free(p)` frees it.
  The value's type is ground and not linear, and the target has 64-bit pointers. A handle is a
  number in a runtime table, not an address; a forged number that equals a live handle of the right
  type reads it. See [c-handles-v0.md](./docs/c-handles-v0.md), #926.
- **Concurrency** — `select` takes receive cases only, over channels of one type.
- **Syntax** — no operator sections (write `\x -> x * 2`, not `_ * 2`), and a
  lambda body cannot be a multi-statement `do` block.

Coming from Haskell, Rust or Go? Read
[Rules that surprise newcomers](./docs/idiomatic-sprout.md#rules-that-surprise-newcomers).

## Documentation

- **[Language spec (v0, normative)](./docs/spec-v0.md)** — the stable core.
- **[Idiomatic Sprout](./docs/idiomatic-sprout.md)** — start here to write Sprout.
- [Stdlib reference](./docs/stdlib-reference.md) — the `stdlib.*` modules, one section each.
- [Builtins reference](./docs/builtins-reference.md) — host builtins (`extern fn`).
- [Style guide](./docs/style-guide-v0.md) · [stdlib/compiler guidelines](./docs/guidelines.md)
- [Language design](./docs/language-design-v0.md) · [design best practices](./docs/language-design-best-practices.md)
- [HM typechecker guide](./docs/hm-typechecker.md) · [effect enforcement](./docs/effect-enforcement-v0.md) · [records](./docs/records-v0.md)
- [Compiler internals](./docs/compiler-internals.md) · [packaging](./docs/packaging-v0.md) · [language server](./docs/language-server-roadmap.md)
- [Toolchain and build](./docs/development.md) · [debugging](./docs/debugging.md) · [gates](./docs/gates.md) · [bootstrap chain](./docs/bootstrap-chain.md)
- Design drafts: [effect system](./docs/effect-system-v0-plan.md) ([v1](./docs/effect-system-v1-draft.md)) · [int ranges](./docs/int-ranges-v1-draft.md) · [char & text](./docs/char-text-v1-draft.md) · [sequencing sugar](./docs/sequencing-sugar-v1-draft.md)
- [Backlog & roadmap](./BACKLOG.md)

## Repository layout

- `docs/` — design and process documents
- `examples/` — sample programs
- `stdlib/` — standard library (`prelude.sprout` and the `stdlib.*` modules)
- `stdlib/compiler/` — the self-hosted compiler (`parser`, `infer`/`checker`, `ast_to_ir`/`ir_lowering`, `compile_driver`)
- `runtime/` — C runtime, GC, poller and scheduler
- `webhooks/` — a webhook inspector on `stdlib.http_server` ([design](./docs/webhooks-v0.md))
- `tests/` — native Sprout tests (`tests/stdlib/`) and behavior fixtures (`tests/conformance/`)
- `bootstrap/` — committed LLVM IR seed for the stage-1 bootstrap
- `mise.toml` / `justfile` — pinned toolchain and common commands

## Contributing

See [AGENTS.md](./AGENTS.md) for collaboration and change rules. Run the test suite
with `mise exec -- just test`.

## License

Apache License 2.0 — see [LICENSE](./LICENSE) and [NOTICE](./NOTICE).
