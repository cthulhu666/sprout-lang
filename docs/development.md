# Sprout — Toolchain, Build & Implementation Status

Practical guide to building and running Sprout, plus the current implementation
surface. For normative language semantics see [spec-v0.md](./spec-v0.md); for the
builtin surface see [builtins-reference.md](./builtins-reference.md); for the standard library see
[stdlib-reference.md](./stdlib-reference.md).

## Toolchain (mise + just)

This repo uses [`mise`](https://mise.jdx.dev/) to pin `just`, Python, and GitHub CLI. LLVM and
Clang remain system packages because their distribution and platform SDK integration differ by
host.

### One-command setup

Supported macOS and Linux hosts can install the toolchain and bootstrap Sprout with:

```
./scripts/setup-dev.sh
```

The script is idempotent. It installs or verifies:

- macOS: Xcode Command Line Tools are verified; Homebrew, LLVM, `mise`, and `ripgrep` are installed;
- Debian/Ubuntu: LLVM/Clang 22 from [apt.llvm.org](https://apt.llvm.org), plus C build tools,
  `mise`, and `ripgrep`;
- Fedora/RHEL, Arch/Manjaro, and openSUSE: LLVM, Clang, C build tools, `mise`, and `ripgrep`
  through the host package manager (x86_64 requires a distribution providing Clang 22 or newer);
- repository-managed tools, the tracked Git hooks, and the stage-1 compiler.

WSL follows its Linux distribution path. Native Windows is not yet a supported host; see
[windows-port-v0.md](./windows-port-v0.md). Run `./scripts/setup-dev.sh --print-plan` to inspect
platform commands without changing the host.

After initial setup, `mise exec -- just install-deps` installs or upgrades only the host and
repository-managed dependencies. It deliberately leaves Git hooks and compiler bootstrap alone.

Build recipes discover matching versioned LLVM directories automatically, including
`/usr/lib/llvm-N/bin` on Linux and Homebrew's keg-only LLVM directory on macOS. They reject the
unrelated GNU package also named `opt`, so shell-profile PATH changes are unnecessary. They also
reject a clang that does not lower an `unsigned __int128` return as `i128`
(`scripts/check_clang_cpr.sh`), so an installed clang 22 wins over an older distro default, and
`just bootstrap-from-seed` refuses to build with one. That is x86_64 clang <= 21; Apple clang and
every aarch64 clang pass.

GitHub CLI installation retries transient Aqua failures. If GitHub's attestation endpoint remains
unavailable, setup retries once with that check disabled; Aqua's checksum verification remains
active. Setup fails rather than leaving a configured-but-missing tool that would break every
`mise exec` command.

For manual installation, provide `mise`, LLVM >= 16 `opt`, Clang >= 16 (x86_64: >= 22),
`ripgrep`, and the host C SDK, then run:

```
mise trust mise.toml
mise install python just
mise install gh
mise exec -- just install-hooks bootstrap-from-seed
```

Common tasks:

- Install or upgrade dependencies: `mise exec -- just install-deps`
- Format repo: `mise exec -- just fmt`
- Check repo formatting: `mise exec -- just fmt-check`
- Lint repo: `mise exec -- just lint`
- Format file: `mise exec -- just fmt-file examples/fizzbuzz.sprout`
- Check file formatting: `mise exec -- just fmt-check-file examples/fizzbuzz.sprout`
- Lint file: `mise exec -- just lint-file examples/fizzbuzz.sprout`
- Typecheck file: `mise exec -- just check examples/fizzbuzz.sprout`
- Run file: `mise exec -- just run examples/fizzbuzz.sprout`
- Run stdlib test suite: `mise exec -- just test`
- Emit LLVM IR: `mise exec -- just compile examples/factorial.sprout /tmp/factorial.ll`
- Build native binary (clang): `mise exec -- just compile-native examples/factorial.sprout /tmp/factorial`
- Build debug binary (DWARF, no optimisation): `mise exec -- just build-debug examples/factorial.sprout /tmp/factorial_dbg`
- Debug binary under lldb: `mise exec -- just debug-run examples/factorial.sprout`
- REPL: `mise exec -- just build-sproutd` once, then `mise exec -- just repl`
- Language server (LSP): `build/sproutd --lsp <stdlib-root>`; see [language-server-roadmap.md](./language-server-roadmap.md) and `editors/intellij` for the JetBrains plugin

**What a green `lint` means.** Most rules need an AST, so a file that does not lex
or parse is reported as `[unparsed]` and exits non-zero rather than passing. A
clean `lint` therefore means "this parsed *and* no rule fired" — without that, an
unchecked file is indistinguishable from a checked one and `just lint` over a tree
cannot be read as "every file was linted".

`fmt` is deliberately different: it is line-based, never parses, and falls back to
per-line formatting when the lexer fails, so it can legitimately report `ok` on a
file that does not parse.

**Suppressing a rule.** A file turns one rule off for its whole length with a
header comment:

```
# sprout-ignore-all lint/<rule-id>: <reason>
```

The rule id is the one in brackets in the finding. Both halves are required — a
directive naming no rule, or carrying no reason after the `:`, is itself reported as
`[malformed-suppression]` and suppresses nothing, so a typo cannot read as a working
suppression.

The directive is honoured only in the file's leading header block (the `module` /
`import` / comment / blank lines before the first line of code). That is not a style
rule: the header is read as text before the tokenizer runs, which is what lets a file
that never parses suppress `[unparsed]` at all. Past the first line of code the same
text is an ordinary comment. `tests/conformance/parse_error/` is the worked example —
every fixture there exists in order *not* to parse.

The form follows [Biome's `// biome-ignore-all`](https://biomejs.dev/analyzer/suppressions/),
which is the closest prior art that ports: all of Biome's suppression forms are line
comments, and Sprout has no block comments. ESLint's file-level form is
`/* eslint-disable */`, with no line-comment equivalent. The `lint/` prefix is what
leaves room for `fmt/` categories later — the reason Biome namespaces its own.

There is no per-line or per-range form yet, so a rule that is right about one site in
a file can only be silenced across the whole file. `tests/stdlib/test_vec_literal_coercion.spr`
is the case that costs something today: one deliberate `vec_from_list` needs the
suppression and the file's other eight uses lose the rule with it.

### Platforms

Supported hosts today are **macOS** and **Linux**. The two workflows cover different
slices of that, and it is worth keeping them apart: `ci.yml` runs the full suite on
`ubuntu-latest` (five `test-*` shards, gathered by the `test` check) plus a `macos` job
on `macos-latest`, while `release.yml` publishes binaries for Linux **x86_64 and aarch64**
only — there is no released macOS artifact, and no CI job builds Linux aarch64.

**Windows is a port in progress, not a supported host.** It is parked after milestone W2
with a resume point recorded in [windows-port-v0.md](./windows-port-v0.md). What the
`windows` CI job gates today is compilation and one behavioural check, not a working
toolchain: the golden IR compiles to Windows COFF for x86-64 and ARM64, the runtime
translation units expected to build under MSVC do build, and the WSAPoll poller passes a
self-test over real loopback sockets. Nothing links a Windows executable yet (W5).

Local gates all run the kqueue backend; CI runs epoll + timerfd, and the two diverge in
ways unreachable on macOS. Before pushing a change to `runtime/`, the scheduler, or
`stdlib/net.sprout` / `stdlib/http_server.sprout`, run `mise exec -- just linux-smoke`
(needs a container runtime, which is why it is opt-in).

### Native runtime GC environment variables

All variables are read at program startup; invalid values abort with a message.

**Collection policy**

| Variable | Default | Description |
|---|---|---|
| `SPROUT_GC_THRESHOLD` | `1MiB` | The base of the budget: bytes allocated between collections, with a unit `B`, `KiB`, `MiB` or `GiB` (`4MiB`). A bare number such as `4096` fails at startup; `off`, `0` or a zero with a unit (`0MiB`) collects only at exit. Setting it sets the base and turns the footprint floor (below) and the nursery rule off; the budget still grows with live data, as `max((factor − 1) × B, base − B)`. `SPROUT_GC_ADAPT_RATIO=0` freezes it at the base. |
| `SPROUT_GC_UNSCANNED_WEIGHT` | `0.1` | Number in `[0, 1]`. How much live data the collector never reads (large String bodies, `Bytes` data, NOSCAN vector buffers) licenses garbage: `0` none, `1` as much as a scanned byte. A live 64 MiB buffer adds `0.1 × 64` MiB to `B` at the default, nothing at `0` and all of it at `1`: a smaller weight collects more often, a larger one holds more memory. It never changes what counts toward the next collection. |
| `SPROUT_DEBUG_GC` | off | Set to `1` / `true` / `yes` to log each GC cycle to stderr: `[sprout gc] cycle=N reason=X budget_bytes=N heap_before=N heap_after=N live=N roots=N marked=N alloc_since_gc=N swept=N elapsed_us=N arena_regions=N overflow_regions=N walked=N free=N`. `budget_bytes` is the budget that triggered the cycle. `arena_regions`/`overflow_regions` report how many live regions sit inside the reserved arena versus outside it (see below). `walked` counts the bitmap words the sweep reads and no dead slot is visited; `free` is the free granules below the bump marks over the mean live slot size (`sprout_holes_free_slots`); the `types:` census line prints at majors only; with minor collections on a minor's line ends ` kind=minor sweep=young` and a major's ` kind=major major=good` (or `major=bad`: it freed under half the bytes promoted since the major before), then ` streak_bytes=N`. Every line, minors on or off, then has ` sweep_us=N` (the sweep's share of `elapsed_us`; the rest is mostly marking) and ends ` scanned=N unscanned=N corpse=N alloc_bytes=N free_bytes=N heap_bytes_before=N heap_bytes_after=N` ([gc-byte-trigger-v0.md](gc-byte-trigger-v0.md) §4): the live bytes the collection scans, the live bytes it never reads, lineage corpse bytes, the bytes allocated since the last collection, the granules below the bump marks that no object holds, in bytes, and the heap's live-plus-allocated bytes before the collection and its live bytes after. |

**Region arena** — 1-MiB regions are carved from a contiguous `mmap(PROT_NONE)` *reservation* of
address space (not memory; pages are committed per chunk with `mprotect` on first use). This makes
address→region resolution a shift instead of a binary search, worth ~5–7% on self-hosted
compilation. Objects larger than one region, and any region opened when the arena is unavailable or
exhausted, fall back to `malloc` and the original search — correctness never depends on the arena.
Full rationale and measurements in [gc-arena-lookup-v0.md](gc-arena-lookup-v0.md).

| Variable | Default | Description |
|---|---|---|
| `SPROUT_GC_ARENA_MB` | `4096` | Reserved address space in MiB. Costs no physical memory — RSS is driven by committed chunks, not by this number. Halves on `mmap` failure down to 1 MiB. Set `0` to disable the arena entirely and send every region to `malloc` (the pre-arena behaviour). |

**Adaptive budget** — a collection runs once the bytes allocated since the last one, plus the
payload about to be taken, reach the budget. After each collection the budget is re-based on the
*live* set, so the heap (hence RSS) stays proportional to what a collection reads instead of
ratcheting up: it rises for live-heavy heaps, avoiding GC thrash, and falls again when the working
set shrinks. Let `B` be the live scanned bytes plus `SPROUT_GC_UNSCANNED_WEIGHT` times the live
unscanned bytes, both taken after the sweep. Two regimes, capped by `SPROUT_GC_ADAPT_CAP`. Set
`SPROUT_GC_ADAPT_RATIO=0` to disable both and freeze the budget at `SPROUT_GC_THRESHOLD`.

- **Minor collections on (the default): the nursery rule.** The next collection runs after
  `max(s × B, 2 × m, base / factor)` more bytes, and the budget is at least `base − B`
  (`SPROUT_GC_THRESHOLD`'s default, 1 MiB). `m` is the young survivors of the last minor in bytes,
  `factor` is `SPROUT_GC_ADAPT_FACTOR`, and s is `SPROUT_GC_NURSERY_SHARE`. The `2 × m` term keeps
  the nursery larger than the data still being built, so a minor does not promote it early.
  Setting `SPROUT_GC_THRESHOLD` sets the base and turns the rule off; the budget is then the
  minors-off formula below.
- **`SPROUT_GC_MINOR=0`:** `budget = max((SPROUT_GC_ADAPT_FACTOR − 1) × B, SPROUT_GC_THRESHOLD − B)`.
  The factor governs here; read it as the garbage budget below.
- **The next major.** Old garbage is freed only by a major, so a major runs once the bytes promoted
  since the last one pass `max(B at that major, SPROUT_GC_THRESHOLD)`, all classes at full
  weight. A major that frees under half those bytes is *bad* (`major=bad` in the log): the next one
  waits until the bytes promoted since it pass the sum of those over the run of bad majors
  (`streak_bytes=` in the log), and a good major restores the rule. Every
  `SPROUT_GC_MAJOR_EVERY` (19) minors a major runs regardless.

Design and measurements: [gc-stage2-v0.md](gc-stage2-v0.md) §5.5 and
[the results](../bench/results-2026-11-08-gc-nursery-share.md).

**Footprint floor** — a major sweeps every held region, free slots included, and one survivor
keeps a region held. So the budget is also at least `(slot_live + free_bytes) / 3`, where
`slot_live` is the ordinary live slot bytes and `free_bytes` the granules below the bump marks that
no object holds (`free_bytes=` in the log): collect once the program has allocated a third of the
slot bytes the last sweep left held. Most programs stay under `(factor − 1) × B`, and the compiler
reaches it on part of its run; a program holding a large free pool behind a small live set
collects far less often ([gc-trigger-v0.md](gc-trigger-v0.md) §6.2).
Its limit: a program whose phases take turns across three or more object sizes while its live
data grows can hold several times the memory (§6.2.1); `SPROUT_GC_ADAPT_CAP` bounds it. It is
part of the adaptive re-base, so `SPROUT_GC_ADAPT_RATIO=0` turns it off too, as does setting
`SPROUT_GC_THRESHOLD`.

With `SPROUT_GC_MINOR=0`, read the factor as a **garbage budget**: `(factor − 1) × B` bytes
of garbage are tolerated before the next collection. Raising it trades RSS for time, and only for
programs whose `B` exceeds `SPROUT_GC_THRESHOLD / factor` — smaller programs sit on the floor
and are unaffected. With minors on, the nursery share plays that part.

| Variable | Default | Description |
|---|---|---|
| `SPROUT_GC_ADAPT_RATIO` | `0.2` | On/off switch: any value > 0 enables the adaptive budget, `0` disables it. **No longer a ratio** — it named the swept fraction under the old only-ever-grow policy, which no longer exists; intermediate values are accepted for compatibility but behave like the default. |
| `SPROUT_GC_ADAPT_FACTOR` | `3.0` | Float > 1. Multiplier on `B`, applied with `SPROUT_GC_MINOR=0`. `3.0` is the measured knee on self-hosted compilation (−14% to −19% wall for +13% to +18% peak RSS vs `2.0`); `4.0` gives −29%/+38%, a worse-than-1:1 trade. Lower it toward `2.0` for memory-constrained workloads. With minors on it only sets the nursery's minimum, `base / factor`. |
| `SPROUT_GC_NURSERY_SHARE` | `1.0` | Number in `(0, 4]`; read with minors on, ignored with `SPROUT_GC_MINOR=0`. The nursery's share s of `B`: collect again after `s × B` bytes (or `2 × m`, or `base / factor`, if larger). After a minor the next nursery is `s × B` unless a floor binds, so raising s lets more allocation, and memory, sit between collections. The cycle count is not monotone in s: it also moves where the majors fall, which sets the steady heap ([gc-stage2-v0.md](gc-stage2-v0.md) §7 step 5). Measured: `0.5` kept peak slots at or below 1.00× minor-off on every workload (`1.0` reaches 1.03 on load_spike), for more CPU on the self-compile (0.88 against 0.82 at `1.0`). [Results](../bench/results-2026-11-08-gc-nursery-share.md). |
| `SPROUT_GC_ADAPT_CAP` | `0` (no cap) | Size with a unit, as `SPROUT_GC_THRESHOLD`. The largest budget plus `B` may reach (the budget is at least `base / factor` however small the cap); `0` = unbounded. **Set a cap for long-lived or memory-constrained workloads** to prevent unbounded RSS growth. |

**Livelock detection** — warns or aborts when consecutive GC cycles free almost nothing (working set fills the heap).

| Variable | Default | Description |
|---|---|---|
| `SPROUT_GC_LIVELOCK_RATIO` | `0.05` | Float in `[0, 1]`. A cycle is "bad" when the fraction of the bytes it could free (allocated since the last collection plus `B` before it) that it freed is below this value. Cycles where the live unscanned bytes grew are not counted; the warning names `SPROUT_GC_UNSCANNED_WEIGHT`. |
| `SPROUT_GC_LIVELOCK_CYCLES` | `1000` | Consecutive bad cycles before triggering the action. |
| `SPROUT_GC_LIVELOCK_ACTION` | `warn` | `off`/`0`, `warn`/`1`, or `abort`/`2`. `warn` prints one diagnostic; `abort` also calls `abort()`. |

Tip: `SPROUT_GC_LIVELOCK_ACTION=abort SPROUT_DEBUG_GC=1` turns an infinite GC thrash into a fast diagnosable crash with a full cycle log.


## Compiler driver (CLI)

`build/compile_driver_bin_stage1` **is** the compiler; the `just` recipes above wrap it.
Released binaries are the same driver under a friendlier name
(`sprout-linux-x86_64` / `sprout-linux-aarch64`, built by
`.github/workflows/release.yml` on tag push). The Nix install adds a `sprout` command on top
(below); in the repo, use the `just` recipes.

### The installed `sprout` command

`flake.nix` installs this layout; `bin/sprout` is `scripts/sprout_launcher.sh` and finds the
rest relative to itself:

| Path | What |
|---|---|
| `bin/sprout` | `sprout` (REPL, after a one-line hint on stderr), `sprout repl`, `sprout run <file> [args]`, `sprout build <file> [-o out]` |
| `bin/sproutd` | the REPL; finds `stdlib/` beside `bin/` and exports it as `SPROUT_STDLIB_ROOT` |
| `libexec/sprout/compile_driver` | the stage-1 driver |
| `lib/sprout/runtime/*.o` | the runtime, compiled once at install |
| `stdlib/`, `runtime/` | sources; the REPL compiles `runtime/` and caches the objects |

`sprout` passes the file's directory as `--package-root`, links with `$SPROUT_CLANG` (the
flake sets clang 22) or `clang` on `PATH`, and execs `run`'s binary from
`~/.cache/sprout/run`, one per source path. Unlike `just compile-native` it links the runtime
objects as they are, without whole-program inlining.

Drive the driver directly when you need a phase the recipes do not expose:

| Invocation | Result on stdout |
|---|---|
| `<stdlib-root> <file>...` | compile (default path) |
| `--emit-ir [--debug] <stdlib-root> [--package-root <dir>] <file>...` | LLVM IR text |
| `--phase <p> <stdlib-root> [--package-root <dir>] <file>...` | stop after one phase — see below |
| `--use-ir-codegen <stdlib-root> [--package-root <dir>] <file>` | LLVM IR via typed AST → Sprout-IR |
| `--emit-iface <stdlib-root> <module-name> <file>` | encoded module interface |
| `--check-iface <iface-file>` | interface verification result |

`<stdlib-root>` is a **path**, not a flag — pass the literal `stdlib` directory.
Two flags may sit anywhere in argv (`docs/c-structs-v0.md` §4.3). `--target <triple>` (or
`--target=<triple>`) names the target a by-value struct extern is classified for: a struct extern
that survives dead-code elimination is declared for a known target, and left out with none (a call
of it is then an error). `--declare-all-externs` roots every `extern fn` in
dead-code elimination, struct externs too, so each is declared and needs a known target, else it is
an error. A program with no struct extern gets the same IR with or without either flag, and the
front-end phases ignore both. `sprout` and `just test-file` pass the target of
`clang -print-target-triple`.
`--phase` accepts `bind-census`, `bundle`, `check`, `cse-census`, `cse-keys`,
`dump-qualify`, `effects`, `fn-census`, `fn-keys`, `ir-typed`, `lower`, `recheck`,
`scan-info`, `spec-census` and `spec-keys`;
[debugging.md](./debugging.md) explains what each is for. An unknown phase exits 1
before any file is read.
`just build-debug` passes `--emit-ir --debug` and then links with `clang -g -O0`. The `--debug` flag itself is currently a **no-op** — both `--emit-ir` arms dispatch identically, and the DWARF comes from `clang -g`; see [debugging.md §Debugging compiled programs](./debugging.md#debugging-compiled-programs-dwarf--lldb).

Two invariants the driver guarantees, both gated by `just diagnostic-stream-smoke`:

- **Diagnostics go to stderr**, because stdout carries the artifact. A diagnostic on
  stdout does not merely look untidy — redirected into a `.ll` file it *becomes* the
  artifact, and the Sprout error resurfaces later as a clang parse error.
- **A failed run exits nonzero**, including a mistyped invocation, so a broken step
  stops a script instead of looking like a successful no-op.

For what the *language* accepts, read [spec-v0.md](./spec-v0.md); it is normative and
current, and this document deliberately does not duplicate it.

## Runtime surface notes

TCP server and typed TCP client builtins are available in native builds
(`just compile-native`); client payloads are `Bytes` for raw protocol data.
Application code should prefer the typed `stdlib.net` wrapper API over bare `Int`
socket handles. Raw `bytes_*` primitives are internal to `stdlib.*`; application code
should use `stdlib.bytes`. `to_string` rejects invalid UTF-8 and decoded NUL bytes;
`read_c_string` is the intended helper for null-terminated protocol strings.
`http_request` handles plain `http://`, and `https://` on macOS via the system TLS
stack. Set `SPROUT_HTTP_TLS_DEBUG=1` when running a native binary to emit TLS
handshake/read/write debug lines to stderr.

The native server (`stdlib.http_server` / `stdlib.net`) spawns each accepted connection as a fire-and-forget green task (Layer-0 concurrency), so a slow connection does not block others — handlers interleave at their socket-I/O park points on a single OS thread. `serve_n`'s `max_connections` bounds the number of connections *accepted*; its enclosing `with_scope` joins all spawned handlers before returning.

## Modules

Sprout has file-based modules with top-of-file headers (spec §3).

Sprout supports:

- `module a.b.c`
- `import x.y.z`
- `import x.y.z as alias`
- `import x.y.z (name1, name2)`
- `import x.y.z as alias (name1, name2)`
- `export fn ...`, `export type Name`, `export type Name(..)`, `export wrap Name`,
  `export wrap Name (..)`, `export let ...` (top-level only)

Resolution:

- `import stdlib.http` resolves to `stdlib/http.sprout`
- neither the importing file's directory nor the current working directory is searched
- a **non-stdlib** import, dotted (`import myapp.util`) or not (`import util`), resolves
  only under an extra package root registered with `--package-root <dir>`, passed right
  after `<stdlib-root>`. Without one it is an error: "unknown module — … no package root
  is configured". A name whose first segment the stdlib owns (`log`, `json`) is the stdlib's;
  a package file of that name is a clash error. One root, fixed position — the walking-skeleton surface
  (`docs/packaging-v0.md` §10 phase 2). Gated by `just test-package-resolution`, which
  pins both directions: registered root resolves, unregistered root does not.
- import cycles are rejected
- bare `import x.y.z` introduces a namespace qualifier using the last path segment (`z.symbol`)
- `import x.y.z as alias` introduces `alias.symbol`
- `import x.y.z (name1, name2)` imports only those names unqualified
- importing `export type Name` exposes the type name only
- importing `export type Name(..)` also exposes the type's constructors for pattern matches and calls
- a `wrap`'s type and constructor share one name, so the same marker decides both:
  `export wrap Name` exposes the type alone (abstract — construct it through a
  function the module exports), `export wrap Name (..)` exposes the constructor and
  the destructor pattern too
- top-level declarations are internally namespaced by module, so imported modules no longer flatten into one global scope
- a listed name the module does not export is an error, and so is binding one
  unqualified name twice from two modules — including via constructors two `(..)`
  type imports both carry, and including two whole-module imports that share a
  prefix (spec-v0 §3). An `extern fn` is the exception to the first rule: it is
  global once its module is bundled, so listing one is legal and is what bundles
  the module.

Export behavior:

- only explicitly exported top-level declarations are importable
- declarations without `export` are module-private

Commands:

- Typecheck: `mise exec -- just check input.sprout`
- Emit LLVM IR: `mise exec -- just compile input.sprout out.ll`
- Native binary (requires `clang`): `mise exec -- just compile-native input.sprout out_bin`
- Run without args: `mise exec -- just run input.sprout`
- REPL: `mise exec -- just build-sproutd`, then `mise exec -- just repl`
- Formatter/linter:
  - format in place: `mise exec -- just fmt-file your_file.sprout`
  - check formatting only: `mise exec -- just fmt-check-file your_file.sprout`
  - lint: `mise exec -- just lint-file your_file.sprout`
  - format/lint whole repo: `mise exec -- just fmt` / `mise exec -- just lint`
  - current scope: whitespace-aware formatting, comment preservation, trailing-whitespace/tab/final-newline checks

## Examples

Example classification:

- Runnable examples define `main() -> Unit !{IO}` and can be compiled with `just compile-native` or run with `just run` (no program arguments) or `just compile-native` + direct execution (for programs that read `argv_get`).
- Library-style examples expose helpers without `main`; use `just check` for them directly, or import them from another runnable module.
- `examples/sentry_api.sprout` is a library-style module layering Sentry-specific API helpers plus typed issue-summary and issue-detail decoding on top of generic `stdlib.http` + `stdlib.http_client`.
- `examples/sentry_issue_browser_tui.sprout` is a library-style interactive issue browser module with environment-based config loading, list navigation, refresh, and detail rendering.
- `examples/sentry_issue_browser.sprout` is the runnable wrapper around that helper module for `just run` and `just compile-native`, including HTTPS-backed Sentry API calls in native mode.
- `examples/http_get_cli.sprout` is a runnable CLI example that reads its URL from `argv.get(0)` and prints the response body.
- `examples/text_demo.sprout` is a runnable Unicode-aware text summary CLI showing `Char`, `char_at_or`, `char_to_string`, and code-point `length`.
- `examples/regex_demo.sprout` is a runnable experimental regex demo showing `compile`, `find_first`, `replace_all_literal`, and `escape`.
- `examples/string_templates.sprout` is a runnable string-template demo showing templates in both `String` contexts (lowered to `string_concat_many`) and `StringTemplate` contexts (structured parts passed to a sink).

The stdlib prelude is included automatically when a stdlib root is provided; `just check` and `just run` always include it.

The dev recipes (`check`, `run`, `compile`, `compile-native`, `gc-profile`, `build-debug`, `debug-run`) also pass the repo root as `--package-root`, so `ide.*`, `examples.*` and `testsupport.*` imports resolve: `just run ide/app.sprout` starts the IDE.

Load HTTP and JSON helpers via imports such as `import stdlib.http (...)`, `import stdlib.http_client (...)`, `import stdlib.json as json`, and `import stdlib.string as string`.

For programs that take program arguments (`stdlib.argv`), use `just compile-native` and then run the binary directly. `just run` does not forward arguments.

- Typecheck a file: `mise exec -- just check examples/fizzbuzz.sprout`
- Run a file (no program arguments): `mise exec -- just run examples/fizzbuzz.sprout`
- Run with program arguments (compile first):
  `mise exec -- just compile-native examples/http_get_cli.sprout /tmp/http_get && /tmp/http_get http://127.0.0.1:8080/`
- Example text demo:
  `mise exec -- just compile-native examples/text_demo.sprout /tmp/text_demo && /tmp/text_demo "zażółć gęślą jaźń"`
- Example regex demo:
  `mise exec -- just compile-native examples/regex_demo.sprout /tmp/regex_demo && /tmp/regex_demo "ticket=AB-42 owner=ada"`
- Example string templates demo:
  `mise exec -- just compile-native examples/string_templates.sprout /tmp/string_templates && /tmp/string_templates Ada 3`
- Sentry issue browser build and run:
  `mise exec -- just compile-native examples/sentry_issue_browser.sprout /tmp/sentry_issue_browser`
  `SENTRY_ORG=your-org SENTRY_PROJECT=your-project SENTRY_TOKEN=token /tmp/sentry_issue_browser`
  Interactive terminals use arrow keys or `j`/`k` to move, `Enter` to open details, `r` to refresh, and `q` to quit. Non-interactive runs fall back to the plain issue list.
- Collections helper demo: `mise exec -- just run examples/collections_demo.sprout`
- Typeclass collections demo:
  `mise exec -- just run examples/typeclass_functor_foldable_demo.sprout`
