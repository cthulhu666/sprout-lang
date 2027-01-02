set shell := ["bash", "-eu", "-o", "pipefail", "-c"]

llvm_bindir := `bash scripts/llvm-toolchain-path.sh`
export PATH := if llvm_bindir == "" { env_var("PATH") } else { llvm_bindir + ":" + env_var("PATH") }

stdlib_root := justfile_directory() / "stdlib"
driver      := stdlib_root / "compiler" / "compile_driver.sprout"
clang_extra := if os() == "macos" { "-framework Security -framework CoreFoundation" } else { "" }
# ASan+UBSan settings, shared by every sanitized build and run (docs/gates.md §ASan gate).
# No leak report: the GC arena is never freed. halt_on_error: UBSan fails the test.
asan_flags  := "-O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer"
asan_opts   := "detect_leaks=0:halt_on_error=1"
# ThreadSanitizer for the one C runtime case that posts from several threads (listeners.c).
tsan_flags  := "-O1 -g -fsanitize=thread -fno-omit-frame-pointer"
ubsan_opts  := "halt_on_error=1:print_stacktrace=1"
build_dir   := justfile_directory() / "build"
# Single source of truth for the runtime C sources. A glob so splitting
# sprout_runtime.c into more files (scheduler, GC, net, …) needs zero build edits.
# Used UNQUOTED in recipes so bash expands it; every runtime .c is compiled+linked.
runtime_src := "runtime/*.c"
# Container-backed Linux gate — see the "Linux gate" section near `task-io-smoke`.
# The tag is a content hash of the Dockerfile and the script it runs, so editing either one
# makes the old image miss and forces a rebuild.
linux_image := "sprout-linux-smoke:" + replace_regex(sha256(sha256_file(justfile_directory() / "scripts/linux_smoke.Dockerfile") + sha256_file(justfile_directory() / "scripts/ci_install_llvm.sh")), "^(.{12}).*$", "$1")
# Host-side cache for the container's `just` binary. Outside build_dir on purpose: it
# is a tool, not a build artifact, and must survive `just clean`.
linux_cache := justfile_directory() / ".cache" / "linux-smoke"
# MUST track the `just` pin in mise.toml. The checksums below are version-specific, so
# bumping this means bumping both of them (from casey/just's release SHA256SUMS).
linux_just_version := "1.39.0"
linux_just_sha_aarch64 := "f1b9acdb4374983539c765d60374350932527df807b25975e05abb152c9021e7"
linux_just_sha_x86_64  := "1c53fa85a8c021ce7b19814e1a5e1dc0aa10c04bddca75196f7ab6db6130d2cd"

default:
  @just --list

# Install or upgrade the host and repository-managed development dependencies.
# Hooks and compiler bootstrap remain explicit so this is safe to rerun for tool upgrades.
[group('bootstrap')]
install-deps:
  bash scripts/setup-dev.sh --deps-only

# Wire the tracked .githooks/ directory as the active hook path (run once after cloning).
[group('bootstrap')]
install-hooks:
  git config core.hooksPath .githooks
  @echo "Hooks installed — .githooks/pre-commit and .githooks/pre-push are now active."

# Bypass the bootstrap seed gate for one commit when a compiler change does not
# affect IR output.  Run `just verify-bootstrap-fixed-point` first to confirm.
[group('bootstrap')]
seed-fp-ack:
  #!/usr/bin/env bash
  set -euo pipefail
  cd "{{invocation_directory()}}"
  ACK="$(git rev-parse --git-dir)/seed-fp-ack"
  git write-tree > "$ACK"
  echo "Seed fixed-point acked for staged tree: $(cat "$ACK")"

# Measure `++` chain vs backtick template across part count x part length.
# Produces (and re-verifies) the table in docs/string-building-v0.md.
#
# NOT a gate, on purpose: the output is a wall-clock timing, so a threshold
# assertion on it would go red for machine load rather than for a defect. Run it
# when the template lowering, str_concat/string_concat_many, or the GC's
# allocation path changes — those can move the crossover.
[group('dev')]
bench-string-concat: bootstrap-from-seed
  DRIVER="{{build_dir}}/compile_driver_bin_stage1" STDLIB="{{stdlib_root}}" \
    CLANG_EXTRA="{{clang_extra}}" bash scripts/bench_string_concat.sh

# Optimisation-pass A/B over the bench corpus: `just bench-opt [pass]`
# (docs/opt-passes-v0.md §M0). One compiler build, each program compiled with the
# pass ON and OFF.
#
# NOT a gate, for bench-string-concat's reason — the run columns are wall-clock.
# The gate half is `just opt-harness-check`, which asserts only exact properties.
[group('dev')]
bench-opt pass="spec": bootstrap-from-seed
  bash bench/optpasses/bench.sh {{quote(pass)}}

# HTTP keep-alive A/B: one server, compiled against the stdlib from before keep-alive and from this
# tree, driven by wrk (`brew install wrk`); adds an nginx-proxied run when nginx is on PATH. NOT a
# gate — wall-clock numbers. Env: BASE, DUR, CONNS, ROUNDS (bench/http_keep_alive/bench.sh).
[group('dev')]
bench-keep-alive: bootstrap-from-seed
  bash bench/http_keep_alive/bench.sh

# Cost of a perform on compiled Sprout, one row per path (docs/effect-handlers-v0.md §7):
# `just bench-effects-perform [rounds]`; in the Linux container, `just linux-run bench-effects-perform`.
# Checks the emitted IR of each path first. NOT a gate — wall-clock numbers.
[group('dev')]
bench-effects-perform rounds="5": bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash bench/effects_perform/bench.sh {{rounds}}

# A `Maybe`-returning lambda passed to `list_filter_map` / `list_fold` against direct recursion,
# over a 1000 x 1000 grid: `just bench-fn-args [rounds]`. Checks the emitted IR of each path first.
# NOT a gate — wall-clock numbers.
[group('dev')]
bench-fn-args rounds="5": bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash bench/fn_args/bench.sh {{rounds}}

# Quiet-machine compiler A/B on a throwaway GCE VM: `just bench-vm <base-ref> <head-ref>`.
# Creates a VM, runs scripts/bench_vm_remote.sh on it, always deletes it. NOT a gate (wall-clock
# numbers, bills the cloud). Needs BENCH_PROJECT, BENCH_ACCOUNT, BENCH_ZONE: docs/bench-vm.md.
[group('dev')]
bench-vm base head:
  bash scripts/bench_vm.sh {{quote(base)}} {{quote(head)}}

# GC A/B (bench/gc_minor/ab.sh) of ONE ref on the same kind of VM, with named env arms:
# `just bench-vm-gc <ref> "s50:SPROUT_GC_NURSERY_SHARE=0.5;m0:SPROUT_GC_MINOR=0" -n 6 -w nqueens`.
# Extra args go to ab.sh. Same config and cleanup as bench-vm; docs/bench-vm.md.
[group('dev')]
bench-vm-gc ref arms *args:
  bash scripts/bench_vm.sh --gc {{quote(ref)}} {{quote(arms)}} {{args}}

# Workload A/B of two refs on the same kind of VM: `just bench-vm-workloads <base-ref> <head-ref>`.
# Times nqueens, gc_roots, http_log_middleware, dict_update_{int,string}, dict_ops and the compiler,
# each linked three ways (ordmap-v0 §6.1). Same config and cleanup as bench-vm; docs/bench-vm.md.
[group('dev')]
bench-vm-workloads base head:
  bash scripts/bench_vm.sh --workloads {{quote(base)}} {{quote(head)}}

# Launch the interactive Sprout REPL via sproutd (self-configuring).
# Prerequisites: just build-sproutd
[group('dev')]
repl:
  #!/usr/bin/env bash
  set -euo pipefail
  if [[ ! -x "{{build_dir}}/sproutd" ]]; then
    echo "ERROR: sproutd not found; run: just build-sproutd" >&2; exit 1
  fi
  exec "{{build_dir}}/sproutd"

# ── Formatting & Linting ──────────────────────────────────────────────────────
#
# All fmt/lint recipes depend on `build-fmt-from-seed`, which has its own
# no-op guard. This makes `just fmt` self-sufficient: it never runs against
# a stale fmt_bin, and the common case (everything fresh) costs only stat
# calls. Without this dependency chain, running `just fmt` with a stale
# fmt_bin silently produces obsolete formatting — exactly the bug that
# broke PR #19's CI (2026-06-10): test files formatted with no-space
# `deriving(...)` locally vs CI's fresh `deriving (...)`.
#
# `-n 10` is the measured optimum. Best of 3 over 1165 files: -n 1 = 21.1s,
# -n 10 = 19.6s, -n 25 = 21.4s, -n 100 = 24.7s.
#
# Cost rises in BOTH directions from a middle, for opposite reasons: per file
# (-n 1) pays ~4.3ms of process startup 1153 times, while unbounded pays GC,
# because a process that lints one file usually exits before collecting and one
# that lints them all collects repeatedly (peak RSS stays flat near 60MB, so that
# is collection cost, not a leak).
#
# It was 100 while each process re-derived its patterns from the prelude, a cost
# that fell on every process and so argued for few of them. Revision 7 embedded
# the definitions (docs/lint-rules-v0.md §10), that cost went, and 100 went from
# the best of these four values to the worst.

[group('fmt')]
fmt: build-fmt-from-seed
  rg --files -0 -g '*.sprout' -g '*.spr' | xargs -0 -n 10 "{{build_dir}}/fmt_bin" fmt

[group('fmt')]
fmt-check: build-fmt-from-seed
  rg --files -0 -g '*.sprout' -g '*.spr' | xargs -0 -n 10 "{{build_dir}}/fmt_bin" fmt --check

[group('fmt')]
fmt-file file: build-fmt-from-seed
  "{{build_dir}}/fmt_bin" fmt {{quote(file)}}

[group('fmt')]
fmt-check-file file: build-fmt-from-seed
  "{{build_dir}}/fmt_bin" fmt --check {{quote(file)}}

[group('fmt')]
lint: build-fmt-from-seed
  rg --files -0 -g '*.sprout' -g '*.spr' | xargs -0 -n 10 "{{build_dir}}/fmt_bin" lint

[group('fmt')]
lint-file file: build-fmt-from-seed
  "{{build_dir}}/fmt_bin" lint {{quote(file)}}

# The batch behaviour the fmt/lint loops above depend on: which paths get processed,
# and where a failure goes. `just test` reaches the argv parsing (fmt_cli is pure, and
# tests/stdlib/compiler/test_fmt_cli.spr covers it) but not these, which live in the
# IO fold. The flag case is deliberately covered both places — see the note there.
#
# Runs against fixtures in $TMPD, never the repo. Asserting on tracked sources would
# make a new lint rule firing on stdlib/string.sprout fail this gate with a message
# about batching, and would have this gate write to a tracked file when it regresses.
[group('fmt')]
fmt-batch-smoke: build-fmt-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  BIN="{{build_dir}}/fmt_bin"
  TMPD=$(mktemp -d /tmp/sprout_fmtbatch_XXXXXX)
  trap 'chmod -R u+w "$TMPD" 2>/dev/null; rm -rf "$TMPD"' EXIT
  fail=0

  # Two lint-clean, fmt-clean fixtures, and one that needs reformatting.
  printf 'module fixture\n\nfn add_one(n: Int) -> Int =\n  n + 1\n' > "$TMPD/a.sprout"
  printf 'module fixture\n\nfn add_two(n: Int) -> Int =\n  n + 2\n' > "$TMPD/b.sprout"
  printf 'module fixture\n\nfn  add_one( n: Int )  -> Int =\n      n + 1\n' > "$TMPD/ugly.sprout"

  # Every path in the batch is linted, not just the first.
  "$BIN" lint "$TMPD/a.sprout" "$TMPD/b.sprout" > "$TMPD/multi.out" 2>&1
  if [[ $(grep -c '^ok: ' "$TMPD/multi.out") -ne 2 ]]; then
    echo "fmt-batch-smoke: expected 2 'ok:' lines, got:" >&2; cat "$TMPD/multi.out" >&2; fail=1
  fi

  # An unreadable path reports on stderr, fails the run, and does NOT abandon the
  # rest of the batch — it used to panic, taking every later path with it.
  status=0
  "$BIN" lint "$TMPD/a.sprout" "$TMPD/absent.sprout" "$TMPD/b.sprout" \
    > "$TMPD/bad.out" 2>"$TMPD/bad.err" || status=$?
  if [[ "$status" -eq 0 ]]; then
    echo "fmt-batch-smoke: an unreadable path must exit nonzero" >&2; fail=1
  fi
  if ! grep -qs 'cannot read .*absent.sprout: ' "$TMPD/bad.err"; then
    echo "fmt-batch-smoke: the read failure must reach stderr, not stdout" >&2
    echo "  --- stdout ---" >&2; cat "$TMPD/bad.out" >&2
    echo "  --- stderr ---" >&2; cat "$TMPD/bad.err" >&2
    fail=1
  fi
  if [[ $(grep -c '^ok: ' "$TMPD/bad.out") -ne 2 ]]; then
    echo "fmt-batch-smoke: the batch stopped at the bad path; both good paths must still lint" >&2
    cat "$TMPD/bad.out" >&2; fail=1
  fi

  # An UNWRITABLE path is the other half of the same conversion, and the one whose
  # regression is silent: `just fmt` exiting 0 having skipped a file stages
  # unformatted source under a green signal (Definition of Done #4).
  #
  # SKIPPED AS ROOT, and it cannot be fixed instead: mode 444 does not stop uid 0
  # from opening for write, so as root fmt succeeds and the two assertions below
  # fire with messages about the read/write conversion when nothing is wrong. The
  # arm needs "read succeeds, write fails", and every root-proof shape (a
  # directory at the path, a non-directory parent) breaks the READ instead, which
  # is the half the bad-path arm above already covers. CI is unaffected — the
  # workflows use bare runners as `runner` — but `just linux-run fmt-batch-smoke`
  # does `docker run` with no `--user` and would hit it.
  if [[ $(id -u) -eq 0 ]]; then
    echo "fmt-batch-smoke: skipping the unwritable-path arm (running as root; mode 444 does not bind uid 0)"
  else
  chmod 444 "$TMPD/ugly.sprout"
  status=0
  "$BIN" fmt "$TMPD/ugly.sprout" "$TMPD/a.sprout" \
    > "$TMPD/ro.out" 2>"$TMPD/ro.err" || status=$?
  if [[ "$status" -eq 0 ]]; then
    echo "fmt-batch-smoke: an unwritable path must exit nonzero" >&2; fail=1
  fi
  if ! grep -qs 'cannot write .*ugly.sprout: ' "$TMPD/ro.err"; then
    echo "fmt-batch-smoke: the write failure must reach stderr, not stdout" >&2
    cat "$TMPD/ro.out" "$TMPD/ro.err" >&2; fail=1
  fi
  if ! grep -qs '^ok: ' "$TMPD/ro.out"; then
    echo "fmt-batch-smoke: the batch stopped at the unwritable path" >&2
    cat "$TMPD/ro.out" >&2; fail=1
  fi
  chmod 644 "$TMPD/ugly.sprout"
  fi

  # A flag after a path is refused. Asserting the exit status is not enough: the bug
  # this guards WROTE the file, so the gate has to check the file too. The fixture is
  # deliberately unformatted, or "unchanged" would hold however broken the parse is.
  cp "$TMPD/ugly.sprout" "$TMPD/ugly.before"
  status=0
  "$BIN" fmt "$TMPD/ugly.sprout" --check > "$TMPD/flag.out" 2>"$TMPD/flag.err" || status=$?
  if [[ "$status" -eq 0 ]] || ! grep -qs 'unknown flag: --check' "$TMPD/flag.err"; then
    echo "fmt-batch-smoke: 'fmt <path> --check' must be refused on stderr" >&2
    cat "$TMPD/flag.out" "$TMPD/flag.err" >&2; fail=1
  fi
  if ! cmp -s "$TMPD/ugly.before" "$TMPD/ugly.sprout"; then
    echo "fmt-batch-smoke: a refused 'fmt <path> --check' REWROTE the file" >&2
    diff "$TMPD/ugly.before" "$TMPD/ugly.sprout" >&2; fail=1
  fi

  [[ "$fail" -eq 0 ]] || exit 1
  echo "==> fmt-batch-smoke ✓ (multi-path · read/write failures isolated to stderr · flag refused without writing)"

# Build fmt_bin via stage-1 (which is built from the IR seed).  fmt_bin chains
# off compile_driver_bin_stage1 — no platform-specific binary required.
#
# No-op guard: skips rebuild when fmt_bin is newer than stage-1 binary, the
# seed, fmt_driver source, and formatter source. Mirrors the bootstrap-from-seed
# guard pattern so `just fmt` is cheap in the common case but always fresh.
[group('fmt')]
build-fmt-from-seed: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  OUT="{{build_dir}}/fmt_bin"
  STAGE1="{{build_dir}}/compile_driver_bin_stage1"
  SEED="bootstrap/compile_driver.ll"
  FMT_DRIVER="{{stdlib_root}}/compiler/fmt_driver.sprout"
  FORMATTER="{{stdlib_root}}/compiler/formatter.sprout"
  LINT_RULES="{{stdlib_root}}/compiler/lint_rules.sprout"
  FMT_CLI="{{stdlib_root}}/compiler/fmt_cli.sprout"
  # Freshness check: skip rebuild if fmt_bin is newer than every input it
  # transitively depends on. The six checks cover: compiler changes
  # (STAGE1, SEED), formatter rule changes (FORMATTER), lint rule changes
  # (LINT_RULES — fmt_bin's `lint` subcommand is built on it, so a new or
  # edited rule would otherwise never reach `just lint` or the pre-commit
  # hook), driver wiring (FMT_DRIVER) and argv parsing (FMT_CLI, where a
  # mis-parse would send every path to the wrong subcommand). Misses subtle
  # prelude.sprout changes affecting fmt; force a rebuild with
  # `rm build/fmt_bin && just build-fmt-from-seed`.
  if [[ -x "$OUT" && "$OUT" -nt "$STAGE1" && "$OUT" -nt "$SEED" && "$OUT" -nt "$FMT_DRIVER" && "$OUT" -nt "$FORMATTER" && "$OUT" -nt "$LINT_RULES" && "$OUT" -nt "$FMT_CLI" ]]; then
    echo "==> fmt_bin is up-to-date with stage-1 + seed + formatter/lint sources; skipping rebuild."
    exit 0
  fi
  TMP_LL="/tmp/sprout_fmt_$$.ll"
  trap 'rm -f "$TMP_LL"' EXIT
  echo "==> Emitting LLVM IR for fmt_bin via stage-1..."
  "$STAGE1" --emit-ir "{{stdlib_root}}" "$FMT_DRIVER" > "$TMP_LL"
  echo "==> Linking with clang..."
  mkdir -p "{{build_dir}}"
  clang "$TMP_LL" {{runtime_src}} -O2 {{clang_extra}} -o "$OUT"
  echo "==> Built $OUT"

# ── Iface (precompiled module interfaces) ────────────────────────────────────
#
# Phase 1.x of docs/iface-precompiled-modules-v1-draft.md.  Each stdlib module
# emits a build/iface/<qualified-name>.iface artifact: an S-expression
# listing every exported scheme.  No consumer yet wires these into the bundler
# (that's Phase 2); this recipe just exercises the producer side end-to-end.

# Compile every stdlib module to its .iface artifact under build/iface/.
[group('iface')]
refresh-iface: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  STAGE1="{{build_dir}}/compile_driver_bin_stage1"
  OUT_DIR="{{build_dir}}/iface"
  mkdir -p "$OUT_DIR"
  count=0
  while IFS= read -r -d '' f; do
    # Convert path -> qualified module name (strip .sprout, / -> .).
    module_name=$(echo "$f" | sed 's,\.sprout$,,; s,/,.,g')
    out="$OUT_DIR/$module_name.iface"
    "$STAGE1" --emit-iface "{{stdlib_root}}" "$module_name" "$f" > "$out" 2>/dev/null \
      || { echo "ERROR: failed to emit iface for $f" >&2; rm -f "$out"; exit 1; }
    count=$((count + 1))
  done < <(find stdlib -name '*.sprout' -type f -print0)
  echo "==> Emitted $count iface(s) to $OUT_DIR/"

# Validate every cached .iface file under build/iface/ via the decoder.
[group('iface')]
check-iface-all: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  STAGE1="{{build_dir}}/compile_driver_bin_stage1"
  source scripts/test_lib.sh
  IFACE_DIR="{{build_dir}}/iface"
  if [[ ! -d "$IFACE_DIR" ]]; then
    echo "ERROR: $IFACE_DIR not found; run: just refresh-iface" >&2; exit 1
  fi
  count=0
  ok_count=0
  while IFS= read -r -d '' f; do
    count=$((count + 1))
    if res="$("$STAGE1" --check-iface "$f" 2>&1)" && has "$res" "^OK:"; then
      ok_count=$((ok_count + 1))
    else
      echo "FAIL: $f"
    fi
  done < <(find "$IFACE_DIR" -name '*.iface' -type f -print0)
  echo "==> $ok_count / $count ifaces validated"
  if [[ "$ok_count" -ne "$count" ]]; then exit 1; fi

# ── Check / Run ───────────────────────────────────────────────────────────────

[group('dev')]
check file: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  "{{build_dir}}/compile_driver_bin_stage1" --phase check "{{stdlib_root}}" --package-root "{{justfile_directory()}}" {{quote(file)}}

# Compile {{file}} with stage-1 and run the resulting binary.
[group('dev')]
run file: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMP_LL="/tmp/sprout_run_$$.ll"
  TMP_BIN="/tmp/sprout_run_$$"
  trap 'rm -f "$TMP_LL" "$TMP_BIN"' EXIT
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" {{quote(file)}} > "$TMP_LL"
  clang "$TMP_LL" {{runtime_src}} -O2 {{clang_extra}} -o "$TMP_BIN"
  "$TMP_BIN"

# Build {{file}} with GC profiling compiled in (-DSPROUT_GC_PROFILE) and run it
# with SPROUT_GC_PROFILE=1, printing a "[gc profile] ..." summary to stderr at
# exit: cycles, heap_lookup_calls, drain edges, mark-root slots,
# gc_us, trace hits/misses, and region_count; then drain edges and
# hits by source field kind (i/b/s/p/_, unregistered OBJ, non-OBJ). The hot-path
# counters are compile-time gated, so a normal `just run` build is byte-identical.
[group('dev')]
gc-profile file: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMP_LL="/tmp/sprout_gcprof_$$.ll"
  TMP_BIN="/tmp/sprout_gcprof_$$"
  trap 'rm -f "$TMP_LL" "$TMP_BIN"' EXIT
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" {{quote(file)}} > "$TMP_LL"
  clang "$TMP_LL" {{runtime_src}} -O2 -DSPROUT_GC_PROFILE {{clang_extra}} -o "$TMP_BIN"
  SPROUT_GC_PROFILE=1 "$TMP_BIN"

# Emit LLVM IR for {{file}} to {{out}} using stage-1.
[group('dev')]
compile file out: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" {{quote(file)}} > {{quote(out)}}

# Compile {{file}} to a native binary at {{out}} using stage-1.
# Whole-program linked (scripts/link_whole_program.sh): slower to link, ~38% faster
# to run, because runtime calls can only be inlined when the two sides are one module.
[group('dev')]
compile-native file out: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  bash scripts/compile_native.sh {{quote(file)}} {{quote(out)}}

# Compile {{file}} to an unoptimised binary at {{out}} using stage-1, for lldb. clang `-g` only
# records the generated IR's own lines: no Sprout source attribution (BACKLOG: source-level DWARF).
# Use: just build-debug path/to/prog.sprout ./prog_dbg && lldb ./prog_dbg
[group('dev')]
build-debug file out: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMP_LL="/tmp/sprout_debug_$$.ll"
  trap 'rm -f "$TMP_LL"' EXIT
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" {{quote(file)}} > "$TMP_LL"
  clang "$TMP_LL" {{runtime_src}} -g -O0 {{clang_extra}} -o {{quote(out)}}

# Compile {{file}} unoptimised (see build-debug) and launch it under lldb.
[group('dev')]
debug-run file: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMP_LL="/tmp/sprout_debug_$$.ll"
  TMP_BIN="/tmp/sprout_debug_$$"
  trap 'rm -f "$TMP_LL" "$TMP_BIN"' EXIT
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" {{quote(file)}} > "$TMP_LL"
  clang "$TMP_LL" {{runtime_src}} -g -O0 {{clang_extra}} -o "$TMP_BIN"
  lldb "$TMP_BIN"

# `build-debug` builds examples/factorial.sprout and the binary runs. Both recipes once passed a
# flag the driver read as a file, and nothing ran them.
[group('smoke')]
build-debug-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_build_debug_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  "{{just_executable()}}" build-debug examples/factorial.sprout "$TMPD/fact" >"$TMPD/build.out" 2>&1 \
    || { echo "build-debug-smoke: build-debug failed" >&2; cat "$TMPD/build.out" >&2; exit 1; }
  "$TMPD/fact" >"$TMPD/run.out" 2>&1 \
    || { echo "build-debug-smoke: binary failed" >&2; cat "$TMPD/run.out" >&2; exit 1; }
  [ "$(cat "$TMPD/run.out")" = "120" ] || { echo "build-debug-smoke: expected 120, got:" >&2; cat "$TMPD/run.out" >&2; exit 1; }

# ── Testing ───────────────────────────────────────────────────────────────────

# Run all stdlib + compiler-stage tests (stage-1).
[group('test')]
test: test-stdlib-stage1 test-ide test-webhooks test-type-errors test-linear-grid test-parse-errors test-check-ok test-executable-errors test-emit-errors test-conformance-run test-package-resolution test-target-flags dict-invariant-gate test-front-end-agreement test-renaming-termination test-ir-parity

# MANUAL, not a gate: runs the whole suite under an instrumented compiler plus every test binary (long).
# Compiler, stdlib and C runtime coverage from `just test`'s inputs, in build/coverage/results.
# See scripts/coverage/README.md.
[group('test')]
coverage: bootstrap-from-seed
  bash scripts/coverage/run_all.sh

# The two typecheck front ends must reach the same verdict, and the editor one must
# terminate. `--phase check` runs the bundler; the DEFAULT phase runs the env path, which
# is what the REPL, analysis service and LSP use — and which no gate ran before this one,
# because every compile_driver call in this file passes an explicit phase. Both bugs it
# was written for came from a user in an editor, not from CI. Bounds time as well as
# comparing verdicts: a non-terminating check cannot be caught by an in-process .spr test,
# which would hang `just test` rather than fail it.
[group('test')]
test-front-end-agreement: bootstrap-from-seed
  bash scripts/front_end_agreement.sh

# A lambda pattern slot must compile to the IR of its hand-written workaround
# (docs/lambda-patterns-v0.md §13; scripts/ir_parity.sh).
[group('test')]
test-ir-parity: bootstrap-from-seed
  bash scripts/ir_parity.sh "{{build_dir}}/compile_driver_bin_stage1" "{{stdlib_root}}"

# Instantiating a scheme must TERMINATE. `apply_full_subst` chases, so a renaming
# whose fresh names land back in its own domain cycles forever — the LSP hang of
# 2026-08-18 (docs/instantiate-renaming-v0.md). The red signal is a hang, which an
# in-process .spr test cannot catch: it would hang `just test` rather than fail it.
[group('test')]
test-renaming-termination: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_renaming_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  FIX=tests/renaming_smoke/cyclic_renaming.spr
  if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIX" > "$TMPD/out.ll" 2>"$TMPD/emit.err"; then
    echo "renaming-termination: emit-IR failed for $FIX" >&2; cat "$TMPD/emit.err" >&2; exit 1
  fi
  if ! clang "$TMPD/out.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$TMPD/bin" 2>"$TMPD/link.err"; then
    echo "renaming-termination: link failed" >&2; cat "$TMPD/link.err" >&2; exit 1
  fi
  set +e
  # perl alarm = portable timeout; a HANG -> non-zero exit.
  perl -e 'alarm 30; exec @ARGV' "$TMPD/bin" > "$TMPD/run.out" 2>"$TMPD/run.err"
  ec=$?
  set -e
  if [ "$ec" -ne 0 ]; then
    echo "renaming-termination: did not complete (exit $ec) — a cyclic renaming is looping" >&2
    cat "$TMPD/run.out" >&2; cat "$TMPD/run.err" >&2; exit 1
  fi
  if ! grep -q "renaming-terminates" "$TMPD/run.out"; then
    echo "renaming-termination: fixture ran but printed no completion marker" >&2
    cat "$TMPD/run.out" >&2; exit 1
  fi
  echo "renaming-termination: ok"

# The driver's `--target` and `--declare-all-externs` (docs/c-structs-v0.md §4.3): neutral for a
# program with no struct extern, import-only and no-target need no target, `--declare-all-externs`
# does, a bare `--target` is a usage error.
# See scripts/target_flags_gate.sh.
[group('test')]
test-target-flags: bootstrap-from-seed
  bash scripts/target_flags_gate.sh

# Second-root (--package-root) module resolution gate: an app importing a module
# from an extra package root resolves only when that root is registered
# (docs/packaging-v0.md §10 phase 2). See scripts/package_resolution_gate.sh.
[group('test')]
test-package-resolution: bootstrap-from-seed
  bash scripts/package_resolution_gate.sh

# `Dict` and `Set` are the prelude's weight-balanced tree: a stand-in prelude with a test-only
# validator runs a model corpus and checks order, stored sizes and balance after every step, and
# an absent-key remove, or an update that leaves an absent key absent, must allocate nothing.
# See scripts/dict_invariant_gate.sh, docs/gates.md §Dict and Set tree.
[group('test')]
dict-invariant-gate: bootstrap-from-seed
  SPROUT_DICT_GATE_BIN="{{build_dir}}/compile_driver_bin_stage1" SPROUT_DICT_GATE_STDLIB="{{stdlib_root}}" SPROUT_DICT_GATE_CC_EXTRA="{{clang_extra}}" bash scripts/dict_invariant_gate.sh

# Golden-stdout conformance gate. Each tests/conformance/run/<name>.spr is
# compiled (stage-1), linked, and run; its stdout must equal <name>.out byte for
# byte. tests/conformance/run/XFAIL quarantines known-broken fixtures WITHOUT
# silently skipping them: a quarantined fixture that starts passing again turns
# the gate RED (so quarantine self-heals), as does an orphan .out with no .spr.
# NOTE: --emit-ir now reports source errors on stderr and exits NONZERO, but this
# gate still matches on OUTPUT CONTENT rather than exit status, and deliberately
# greps BOTH streams. Reason: the fixtures distinguish "compile failed" from "link
# failed" from "wrong output" in the `why` label, and content is what names which.
# Grepping both streams also means the gate does not silently change meaning if a
# diagnostic moves between streams again.
[group('test')]
test-conformance-run: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  STAGE="{{build_dir}}/compile_driver_bin_stage1"
  DIR="tests/conformance/run"
  # Per-step hang guard (emit-IR, fixture binary): SPROUT_TEST_TIMEOUT seconds, default 300.
  source scripts/test_lib.sh
  TEST_TO="$(test_timeout)" || exit 1
  TMPD=$(mktemp -d /tmp/sprout_conf_run_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  # The target clang links for, as `_test-file` passes it (docs/c-structs-v0.md §4.3).
  TARGET="$(clang -print-target-triple)"
  RTO="$TMPD/rtobj"; mkdir -p "$RTO"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$RTO/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "ERROR: runtime compile failed ($rtsrc)"; cat "$TMPD/rt.err"; exit 1; }
  done
  # Load the XFAIL manifest (first token per non-comment line).
  declare -A xfail=()
  if [[ -f "$DIR/XFAIL" ]]; then
    while read -r name _; do
      [[ -z "$name" || "$name" == \#* ]] && continue
      xfail["$name"]=1
    done < "$DIR/XFAIL"
  fi
  failed=0; xfailed=0; passed=0
  # Orphan .out (golden with no source) — the exact rot that hid a deleted fixture.
  for out in "$DIR"/*.out; do
    [ -f "$out" ] || continue
    name="$(basename "$out" .out)"
    [[ -f "$DIR/$name.spr" ]] || { echo "  ORPHAN  $name.out has no $name.spr"; failed=$((failed + 1)); }
  done
  for spr in "$DIR"/*.spr; do
    [ -f "$spr" ] || continue
    name="$(basename "$spr" .spr)"
    golden="$DIR/$name.out"
    ok=1; why=""
    if [[ ! -f "$golden" ]]; then ok=0; why="no .out golden"; fi
    if [[ $ok -eq 1 ]]; then
      limited "$TEST_TO" "$STAGE" --emit-ir --target "$TARGET" "{{stdlib_root}}" "$spr" > "$TMPD/t.ll" 2>"$TMPD/t.err"
      emit_rc=$?
      if [[ $emit_rc -eq 142 ]]; then
        ok=0; why="TIMEOUT after ${TEST_TO}s (emit-ir)"
      elif grep -qE "^([0-9]+:[0-9]+: )?ERROR:" "$TMPD/t.ll" "$TMPD/t.err"; then
        ok=0; why="compile: $(grep -hE '^([0-9]+:[0-9]+: )?ERROR:' "$TMPD/t.ll" "$TMPD/t.err" | head -1)"
      elif ! clang "$TMPD/t.ll" "$RTO"/*.o {{clang_extra}} -o "$TMPD/t.bin" 2>"$TMPD/t.err"; then
        ok=0; why="link: $(grep -iE 'undefined|error' "$TMPD/t.err" | head -1)"
      else
        # Golden-stdout: assert stdout only, deliberately ignoring the binary's
        # exit code (a fixture that prints the right thing then exits nonzero is
        # not what this corpus checks — see conformance/{run,runtime_error}).
        got="$(limited "$TEST_TO" "$TMPD/t.bin" 2>/dev/null)"; run_rc=$?
        if [[ $run_rc -eq 142 ]]; then ok=0; why="TIMEOUT after ${TEST_TO}s (run)"
        elif [[ "$got" != "$(cat "$golden")" ]]; then ok=0; why="stdout mismatch"; fi
      fi
    fi
    if [[ -n "${xfail[$name]:-}" ]]; then
      if [[ $ok -eq 1 ]]; then echo "  UNEXPECTED PASS  $name (remove from XFAIL)"; failed=$((failed + 1))
      else echo "  xfail  $name ($why)"; xfailed=$((xfailed + 1)); fi
    else
      if [[ $ok -eq 1 ]]; then passed=$((passed + 1))
      else echo "  FAIL  $name — $why"; failed=$((failed + 1)); fi
    fi
  done
  echo ""
  echo "==> conformance/run: $passed passed, $xfailed xfail (quarantined), $failed failed"
  [ "$failed" -eq 0 ] || { echo "==> test-conformance-run FAILED" >&2; exit 1; }
  echo "==> test-conformance-run ✓"

# B1-Double regression gate: assert the inline Vector-Double optimization fires on
# genuine `Vector Double`, does NOT fire on a shadowed heap `Double` (UAF guard),
# still allows partial application, and traps on out-of-bounds. See scripts/b1_gate.sh.
[group('test')]
b1-gate: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/b1_gate.sh

# NOSCAN emission gate (docs/pointer-free-vectors-v0.md §4.2): a direct creating-extern call at
# `Vector Int/Bool/Char/Double` is followed by the header-bit write; every other element type is not.
# See scripts/noscan_gate.sh.
[group('test')]
noscan-gate: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/noscan_gate.sh

# Bounds-check elimination gate: the pass fires on its fixtures, and a failing entry test
# reaches the original body, which panics where it always did. See scripts/bce_gate.sh.
[group('test')]
bce-gate: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/bce_gate.sh

# Specialisation gate (docs/specialisation-v0.md §8): each tests/spec_fixtures program is built
# with the pass on and off, must print the same, and must match the IR shape in its .ir sidecar.
# See scripts/spec_gate.sh.
[group('test')]
spec-gate: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/spec_gate.sh spec

# Function-specialisation gate (docs/closure-specialisation-v0.md §6): each tests/fnspec_fixtures
# program is built with the pass on (the default) and off (SPROUT_OPT_OFF=fnspec), must print the
# same, and must match the IR shape in its .ir sidecar. See scripts/spec_gate.sh.
[group('test')]
fnspec-gate: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/spec_gate.sh fnspec

# Forwarder-retarget gate (docs/forwarder-retarget-v0.md §5): on emitted IR, direct calls of a pure
# forwarder go to the end of its chain, closure calls do not, and SPROUT_OPT_OFF=fwd retargets nothing.
[group('test')]
fwd-gate: bootstrap-from-seed
  bash scripts/check_fwd_retarget.sh "{{build_dir}}/compile_driver_bin_stage1"

# Check the specialisation pass across the golden IR corpus: defines, and run output on vs off.
# Usage: just spec-corpus-check [--pass spec|fnspec] [--off-golden-ref <ref>]. See scripts/spec_corpus_check.sh.
[group('test')]
spec-corpus-check *args: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/spec_corpus_check.sh {{args}}

# `spec-corpus-check --pass fnspec`: function specialisation on (the default) vs off (SPROUT_OPT_OFF=fnspec).
[group('test')]
fnspec-corpus-check: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/spec_corpus_check.sh --pass fnspec

# Byte-diff --use-ir-codegen output for the whole example + smoke-shape corpus
# against the committed goldens in tests/golden/ir/ (57 files, ~55s serial).
#
# This is a CHANGE DETECTOR, not a correctness oracle: it answers "did this edit
# alter the IR of any real program, and is that what you intended?".  That makes
# the golden diff review signal as much as a gate — the diff shows precisely what
# a codegen change did to shipping code.
#
# It also fails on MISSING GOLDEN, so an example that newly becomes IR-compilable
# must be snapshotted rather than silently sitting outside the corpus.
#
# When a diff is INTENTIONAL: run `just ir-golden-snapshot` and stage the result.
# Read the diff first — regenerating without reading it is how a real regression
# gets laundered into an "expected" snapshot.
#
# Wired into `gate` and `ci-fast-gates` deliberately, NOT into `gate-quick`: at
# ~55s it is the single slowest fast-gate, and gate-quick exists for the seconds-
# scale edit loop.  The tradeoff is that a stale golden survives a green
# gate-quick and is caught by CI instead — which is the arrangement that let two
# stale snapshots reach master before this recipe existed, so the mitigation is
# that CI now blocks it, not that the local quick loop catches it.
[group('test')]
ir-golden-diff: bootstrap-from-seed
  bash scripts/ir_golden_diff.sh

# Diff two emitted modules with the GC rooting stripped from both: the check for a change that
# rewrites rooting everywhere (docs/gates.md §Golden IR). Exit 1 and the residual if any.
[group('dev')]
golden-root-strip old new:
  bash scripts/golden_ir_root_strip.sh {{quote(old)}} {{quote(new)}}

# Regenerate tests/golden/ir/ from the CURRENT compiler.  Run only after reading
# the `just ir-golden-diff` output and confirming every change is intended.
[group('dev')]
ir-golden-snapshot: bootstrap-from-seed
  bash scripts/ir_golden_snapshot.sh

[private]
_test-stdlib stage dirs="tests/stdlib tests/stdlib/compiler" sanitize="":
  #!/usr/bin/env bash
  set -euo pipefail
  STAGE="{{stage}}"
  # sanitize=asan: runtime and test binaries get ASan+UBSan (docs/gates.md §ASan gate).
  RT_OPT="-O2"
  SAN_LINK=""
  # Per-step hang guard (emit-IR, test binary): SPROUT_TEST_TIMEOUT seconds, default 300, 900 under ASan.
  source scripts/test_lib.sh
  TEST_DEFAULT=300
  case "{{sanitize}}" in
    "") ;;
    asan)
      RT_OPT="{{asan_flags}}"
      SAN_LINK="$RT_OPT"
      TEST_DEFAULT=900
      export ASAN_OPTIONS="{{asan_opts}}"
      export UBSAN_OPTIONS="{{ubsan_opts}}"
      ;;
    *) echo "ERROR: sanitize must be '' or 'asan' (got '{{sanitize}}')" >&2; exit 1 ;;
  esac
  TEST_TO="$(test_timeout "$TEST_DEFAULT")" || exit 1
  if [[ ! -x "./$STAGE" ]]; then
    echo "ERROR: $STAGE not found" >&2; exit 1
  fi
  JOBS=$(bash scripts/test_jobs.sh)
  # The target clang links for, as `_test-file` passes it (docs/c-structs-v0.md §4.3).
  TARGET="$(clang -print-target-triple)"
  TMPD=$(mktemp -d /tmp/sprout_tests_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  # Pre-compile the runtime once (each source -> its own .o); tests link the set.
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" $RT_OPT {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "ERROR: runtime compile failed ($rtsrc)"; cat "$TMPD/rt.err"; exit 1; }
  done
  declare -a files=()
  declare -a outs=()
  declare -a stats=()
  for dir in {{dirs}}; do
    [ -d "$dir" ] || continue
    for f in "$dir"/*.spr "$dir"/*.sprout; do
      [ -f "$f" ] || continue
      files+=("$f")
    done
  done
  # SPROUT_TEST_SHARD=k/n keeps every n-th file starting at the k-th, so n CI runners can
  # split one directory. Unset runs everything. An empty shard fails rather than passing.
  if [[ -n "${SPROUT_TEST_SHARD:-}" ]]; then
    if [[ ! "$SPROUT_TEST_SHARD" =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ ]] || (( BASH_REMATCH[1] > BASH_REMATCH[2] )); then
      echo "ERROR: SPROUT_TEST_SHARD must be k/n with 1 <= k <= n (got '$SPROUT_TEST_SHARD')" >&2; exit 1
    fi
    k=${BASH_REMATCH[1]}; n=${BASH_REMATCH[2]}
    declare -a picked=()
    for i in "${!files[@]}"; do
      if (( i % n == k - 1 )); then picked+=("${files[$i]}"); fi
    done
    if (( ${#picked[@]} == 0 )); then
      echo "ERROR: shard $k/$n selects none of ${#files[@]} files" >&2; exit 1
    fi
    echo "==> shard $k/$n: ${#picked[@]} of ${#files[@]} files"
    files=("${picked[@]}")
  fi
  declare -a pids=()
  idx=0
  active=0
  for f in "${files[@]}"; do
    outs+=("$TMPD/$idx.out")
    stats+=("$TMPD/$idx.st")
    (
      set +e
      echo "==> $f" > "$TMPD/$idx.out"
      ok=1
      limited "$TEST_TO" "./$STAGE" --emit-ir --target "$TARGET" "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$f" > "$TMPD/$idx.ll" 2>"$TMPD/$idx.err"
      emit_rc=$?
      if [[ $emit_rc -eq 142 ]]; then
        echo "  TIMEOUT after ${TEST_TO}s (emit-ir)" >> "$TMPD/$idx.out"; ok=0
      elif [[ $emit_rc -ne 0 ]]; then
        { echo "  COMPILE FAILED:"; cat "$TMPD/$idx.err"; } >> "$TMPD/$idx.out"; ok=0
      elif ! opt --passes=verify "$TMPD/$idx.ll" -o /dev/null 2>"$TMPD/$idx.err"; then
        { echo "  IR INVALID (opt --passes=verify):"; cat "$TMPD/$idx.err"; } >> "$TMPD/$idx.out"; ok=0
      else
        clang "$TMPD/$idx.ll" "$TMPD/rtobj"/*.o $SAN_LINK {{clang_extra}} -o "$TMPD/$idx.bin" 2>"$TMPD/$idx.err"
        if [[ $? -ne 0 ]]; then
          { echo "  LINK FAILED:"; cat "$TMPD/$idx.err"; } >> "$TMPD/$idx.out"; ok=0
        fi
      fi
      if [[ $ok -eq 1 ]]; then
        if out=$(SPROUT_STDLIB_ROOT="{{stdlib_root}}" limited "$TEST_TO" "$TMPD/$idx.bin" 2>&1); then
          echo "$out" >> "$TMPD/$idx.out"
          # A suite that prints no verdict (main never reached summary/run_suite) must not pass silently.
          vrc=0; suite_verdict <<<"$out" || vrc=$?
          if [[ $vrc -eq 0 ]]; then
            echo 0 > "$TMPD/$idx.st"
          else
            [[ $vrc -eq 2 ]] && echo "  $NO_VERDICT_MSG" >> "$TMPD/$idx.out"
            echo 1 > "$TMPD/$idx.st"
          fi
        else
          status=$?
          echo "$out" >> "$TMPD/$idx.out"
          if [[ $status -eq 142 ]]; then
            echo "  TIMEOUT after ${TEST_TO}s (run)" >> "$TMPD/$idx.out"
          else
            echo "  RUN FAILED: exit $status" >> "$TMPD/$idx.out"
          fi
          echo 1 > "$TMPD/$idx.st"
        fi
      else
        echo 1 > "$TMPD/$idx.st"
      fi
    ) &
    pids+=($!)
    idx=$((idx + 1))
    active=$((active + 1))
    if (( active >= JOBS )); then
      wait -n 2>/dev/null || wait "${pids[idx - active]}" || true
      active=$((active - 1))
    fi
  done
  for pid in "${pids[@]}"; do wait "$pid" || true; done
  total_failed=0
  for i in "${!outs[@]}"; do
    cat "${outs[$i]}" 2>/dev/null || true
    case "$(cat "${stats[$i]}" 2>/dev/null || echo 1)" in
      0) ;;
      *) total_failed=$((total_failed + 1)) ;;
    esac
  done
  if [ "$total_failed" -gt 0 ]; then
    echo ""
    echo "==> $total_failed test suite(s) FAILED"
    exit 1
  fi
  echo ""
  echo "==> All suites PASSED"

# Stage-1: emit IR → clang link → run for each test file. Full suite (core + compiler);
# this is the local/master gate — keep it running BOTH dirs (DoD #5, `just test`).
[group('test')]
test-stdlib-stage1: bootstrap-from-seed (_test-stdlib "build/compile_driver_bin_stage1")

# The IDE's own suites. A separate directory, not another `dirs` entry above,
# because `ide/` lifts out of this repo whole (the plan's M8) and its tests go
# with it.
[group('test')]
test-ide: bootstrap-from-seed (_test-stdlib "build/compile_driver_bin_stage1" "tests/ide")

# The webhook inspector's suites, apart for the same reason as `ide/`.
[group('test')]
test-webhooks: bootstrap-from-seed (_test-stdlib "build/compile_driver_bin_stage1" "tests/webhooks")

# Stage-1, core only (tests/stdlib/*, excluding the tests/stdlib/compiler/ subdir).
# CI runs this on every PR; the compiler subdir is gated on compiler-affecting paths
# (see .github/workflows/ci.yml "Detect compiler-affecting changes"). The glob in
# _test-stdlib is non-recursive, so "tests/stdlib" does NOT pull in the compiler subdir.
[group('test')]
test-stdlib-core-stage1: bootstrap-from-seed (_test-stdlib "build/compile_driver_bin_stage1" "tests/stdlib")

# Stage-1, compiler subdir only (tests/stdlib/compiler/*). The 58 self-hosted-compiler
# suites each re-bundle the whole compiler (~260k IR lines, ~15s emit); ~61% of the
# stdlib-test CPU. PR-gated to compiler-affecting paths; always run on master + nightly.
[group('test')]
test-stdlib-compiler-stage1: bootstrap-from-seed (_test-stdlib "build/compile_driver_bin_stage1" "tests/stdlib/compiler")

# The suite runner itself: a suite with no `SUITE PASSED` line fails (NO VERDICT), a hung one is
# killed (TIMEOUT), a good one passes. Fixtures in tests/harness_selftest/, outside every globbed
# suite dir. See scripts/test_harness_selftest.sh and docs/gates.md §Suite runner.
[group('test')]
test-harness-selftest: bootstrap-from-seed
  bash scripts/test_harness_selftest.sh "{{just_executable()}}" build/compile_driver_bin_stage1

# The ASan gate (docs/gates.md §ASan gate): the suites and the C runtime tests against an
# ASan+UBSan runtime. `test-asan` runs all four; CI shards them over four parallel jobs.
# Core suite (tests/stdlib) against a sanitized runtime.
[group('test')]
test-stdlib-asan-core: bootstrap-from-seed (_test-stdlib "build/compile_driver_bin_stage1" "tests/stdlib" "asan")

# Compiler suite (tests/stdlib/compiler) against a sanitized runtime.
[group('test')]
test-stdlib-asan-compiler: bootstrap-from-seed (_test-stdlib "build/compile_driver_bin_stage1" "tests/stdlib/compiler" "asan")

# The sanitized and unsanitized builds of the same compiler (one IR) emit the same driver IR, with no report.
[group('test')]
asan-self-compile: bootstrap-from-seed build-stage2-asan
  #!/usr/bin/env bash
  set -euo pipefail
  export ASAN_OPTIONS="{{asan_opts}}"
  export UBSAN_OPTIONS="{{ubsan_opts}}"
  T=$(mktemp -d /tmp/sprout_asan_self_XXXXXX); trap 'rm -rf "$T"' EXIT
  clang "{{build_dir}}/compile_driver_stage2_src.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$T/plain"
  "$T/plain" --emit-ir "{{stdlib_root}}" "{{driver}}" > "$T/plain.ll"
  "{{build_dir}}/compile_driver_bin_stage2_asan" --emit-ir "{{stdlib_root}}" "{{driver}}" > "$T/asan.ll" 2> "$T/asan.err" \
    || { echo "ERROR: sanitized compiler failed:" >&2; cat "$T/asan.err" >&2; exit 1; }
  cmp "$T/plain.ll" "$T/asan.ll" || { echo "ERROR: sanitized and unsanitized builds of the same compiler emitted different IR" >&2; exit 1; }
  echo "==> asan-self-compile: clean, sanitized and unsanitized IR identical"

# The C runtime tests, every build sanitized, plus the positive control (tests/c_runtime/asan_control.c).
[group('test')]
c-runtime-test-asan:
  SPROUT_C_RUNTIME_SANITIZE=1 SPROUT_C_RUNTIME_SAN_FLAGS="{{asan_flags}}" ASAN_OPTIONS="{{asan_opts}}" UBSAN_OPTIONS="{{ubsan_opts}}" bash tests/c_runtime/run.sh

# The C listener queue test (docs/c-listeners-v0.md) under ThreadSanitizer: eight threads post while
# the runtime thread takes, stops and closes. Its `park` mode runs a task and is skipped (TSan does not
# follow a stack switch). run.sh's SPROUT_C_RUNTIME_ONLY=listeners selects the case.
[group('test')]
c-runtime-test-tsan:
  SPROUT_C_RUNTIME_SANITIZE=1 SPROUT_C_RUNTIME_ONLY=listeners SPROUT_C_RUNTIME_SAN_FLAGS="{{tsan_flags}}" TSAN_OPTIONS="halt_on_error=1:second_deadlock_stack=1" bash tests/c_runtime/run.sh

# The whole ASan gate.
[group('test')]
test-asan: c-runtime-test-asan asan-self-compile test-stdlib-asan-core test-stdlib-asan-compiler

# Stage-2: emit IR → clang link → run for each test file.
[group('test')]
test-stdlib-stage2: (_test-stdlib "build/compile_driver_bin_stage2")

# Exercise the Stop review-gate hook in a throwaway repo. Pure Python, no toolchain
# deps — the hook itself never runs in CI, so this is what keeps it from rotting.
[group('test')]
test-review-gate:
  #!/usr/bin/env bash
  set -euo pipefail
  D=$(mktemp -d /tmp/sprout_review_gate_XXXXXX); trap 'rm -rf "$D"' EXIT
  python3 scripts/test_review_gate.py "$D"

# Exercise the seed-gate and guidelines-reminder hooks. Same rationale as above: a hook
# is only run by Claude Code, so nothing else notices when one stops firing.
[group('test')]
test-shell-hooks:
  #!/usr/bin/env bash
  set -euo pipefail
  D=$(mktemp -d /tmp/sprout_shell_hooks_XXXXXX); trap 'rm -rf "$D" "$D-wt"' EXIT
  python3 scripts/test_shell_hooks.py "$D"

# Exercise the `/sprout-review` run ledger. Same rationale as the two above: only
# the skill writes it and only the `/prs` plugin reads it, so nothing else notices
# when the count stops being right — and a wrong count reads as authoritative.
[group('test')]
test-review-ledger:
  bash .claude/skills/pr-tracker/scripts/test_review_ledger.sh

# Exercise `pr-rebase` against throwaway repos and stub reseed/check commands.
[group('test')]
test-pr-rebase:
  bash scripts/test_pr_rebase.sh

# Exercise the `.githooks/pre-push` seed check against throwaway repos and a stub check command.
[group('test')]
test-pre-push:
  bash scripts/test_pre_push.sh

# Exercise the worktree hand-off in `.githooks/pre-commit` and `pre-push` against throwaway repos.
[group('test')]
test-hook-handoff:
  bash scripts/test_hook_handoff.sh

# Exercise `bench-vm` against a stub `gcloud`: the VM is deleted on every exit path, by name only.
# Also covers the parsing helpers in scripts/bench_vm_remote.sh. No network, no cloud calls.
[group('test')]
test-bench-vm:
  bash scripts/test_bench_vm.sh

# ── Lean model of the core typing rules (docs/lean-model-v0.md, docs/gates.md §Lean model) ──
# A separate CI job, not part of `test` or `gate`. Lean is pinned here, not in mise.toml: its
# release ships its own `clang` (no system headers), which on PATH shadows the real one and breaks
# every runtime build. The version is read from formal/lean-toolchain (`leanprover/lean4:vX.Y.Z`).
lake := "mise exec github:leanprover/lean4@" + replace(trim(read("formal/lean-toolchain")), "leanprover/lean4:v", "") + " -- lake"

# Run it after re-checking formal/SproutCore against a spec change; commit it with the model change.
# Copy the spec sections the model follows into formal/spec-snapshot/.
[group('lean')]
lean-spec-snapshot:
  python3 scripts/lean_spec_snapshot.py --write

# Fail when a spec section the model follows differs from its snapshot.
[group('lean')]
lean-spec-snapshot-check:
  python3 scripts/lean_spec_snapshot.py --check

# Build formal/; fail on an unfinished proof (a `sorry`) in formal/SproutCore, on a constant of the
# package resting on an axiom beyond Lean's three (formal/AxiomCheck.lean, docs/lean-model-v0.md §7)
# and on a stale spec snapshot.
[group('lean')]
lean-model: lean-spec-snapshot-check
  #!/usr/bin/env bash
  set -euo pipefail
  {{lake}} -d formal build
  if grep -rnw --include='*.lean' 'sorry' formal/SproutCore; then
    echo "lean-model: unfinished proof left in formal/SproutCore" >&2
    exit 1
  fi
  {{lake}} -d formal exe axiom-check --src formal
  echo "==> lean-model ✓ — formal/ builds, 0 sorry, standard axioms only, spec snapshot current"

# Fixed seed; override with LEAN_ORACLE_SEED. Shrunk programs go to build/lean-oracle/.
# Fails on a disagreement outside formal/oracle/ALLOWLIST, a harness error, or an allowlist entry
# whose witness (formal/SproutCore/Witnesses.lean) no longer disagrees.
# N generated programs through the Lean model and `compile_driver_bin_stage1 --phase check`.
[group('lean')]
lean-oracle n="500": bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  {{lake}} -d formal build sprout-oracle
  rm -rf "{{build_dir}}/lean-oracle"
  formal/.lake/build/bin/sprout-oracle --count {{quote(n)}} --seed "${LEAN_ORACLE_SEED:-20261117}" \
    --driver "{{build_dir}}/compile_driver_bin_stage1" --stdlib "{{stdlib_root}}" \
    --out "{{build_dir}}/lean-oracle" --allowlist formal/oracle/ALLOWLIST

# A model with one rule removed must disagree with the compiler, a printer with a planted bug must
# give a harness error and not a disagreement, a small run must pass, an allowlist entry whose
# witness does not disagree (or that has none) must fail the run, a model run cut off by low fuel
# must be a harness error and never a verdict, the referee must refuse an allowlisted `Unreachable
# match branch` flag on a program with several matches or with no useless arm, in a sample and in
# its witnesses (`--plant compiler-unreachable`), and allow it on one useless arm, the axiom check
# must fail on a `sorry`, a `native_decide` and a declared axiom (and pass a clean theorem), and the
# snapshot check must notice a changed section and an uncovered rule tag.
# Self-test of the Lean oracle, as `test-review-gate` tests its hook.
[group('test')]
test-lean-oracle: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  {{lake}} -d formal build sprout-oracle axiom-check
  D=$(mktemp -d /tmp/sprout_lean_oracle_XXXXXX); trap 'rm -rf "$D"' EXIT
  O=formal/.lake/build/bin/sprout-oracle
  COMMON=(--driver "{{build_dir}}/compile_driver_bin_stage1" --stdlib "{{stdlib_root}}" --out "$D/out"
          --allowlist formal/oracle/ALLOWLIST)
  echo "== planted model: a local let generalises =="
  $O "${COMMON[@]}" --count 200 --plant no-local-let-mono --expect disagreement \
    --expect-shape "Call type mismatch" 2>&1 | tail -n 2
  echo "== planted model, no shape named =="
  $O "${COMMON[@]}" --count 200 --plant no-local-let-mono --expect disagreement 2>&1 | tail -n 2
  echo "== planted printer bug =="
  $O "${COMMON[@]}" --count 40 --plant printer-bug --expect harness-error 2>&1 | tail -n 2
  echo "== planted low fuel: every cut-off is a harness error, none a verdict =="
  $O "${COMMON[@]}" --count 100 --plant low-fuel --expect fuel-error 2>&1 | tail -n 2
  echo "== planted compiler: an allowlisted unreachable flag on a useful arm is refused =="
  printf 'useless-arm | model-accepts/compiler-rejects: Unreachable match branch | planted\n' > "$D/allow"
  $O "${COMMON[@]}" --allowlist "$D/allow" --count 10 --plant compiler-unreachable --expect referee 2>&1 | tail -n 2
  echo "== referee witness: a flag on the one useless arm is allowed =="
  if ! out=$($O "${COMMON[@]}" --allowlist "$D/allow" --count 0 --plant compiler-unreachable 2>&1); then
    echo "$out" >&2; echo "test-lean-oracle: the referee refused a flag on a useless arm" >&2; exit 1
  fi
  grep -q 'oracle ok' <<<"$out" || { echo "$out" >&2; echo "test-lean-oracle: no oracle ok" >&2; exit 1; }
  for w in all-useful-arms two-matches; do
    echo "== referee witness: $w is refused =="
    printf '%s | model-accepts/compiler-rejects: Unreachable match branch | planted\n' "$w" > "$D/allow"
    if out=$($O "${COMMON[@]}" --allowlist "$D/allow" --count 0 --plant compiler-unreachable 2>&1); then
      echo "test-lean-oracle: the referee allowed a flag on $w" >&2; exit 1
    fi
    grep -q 'REFEREE REFUSED witness' <<<"$out" || { echo "$out" >&2; echo "test-lean-oracle: no referee refusal for $w" >&2; exit 1; }
  done
  echo "== small runs pass: an allowlist entry the run did not sample is not stale =="
  $O "${COMMON[@]}" --count 15 --seed 7 2>&1 | tail -n 2
  $O "${COMMON[@]}" --count 8 --seed 3 2>&1 | tail -n 2
  echo "== stale allowlist entry: its witness does not disagree with the shape =="
  printf 'let-rhs-io | model-accepts/compiler-rejects: no such shape | stale\n' > "$D/allow"
  if out=$($O "${COMMON[@]}" --allowlist "$D/allow" --count 3 2>&1); then
    echo "test-lean-oracle: a stale allowlist entry did not fail the run" >&2; exit 1
  fi
  grep -q 'STALE ALLOWLIST ENTRY' <<<"$out" || { echo "$out" >&2; echo "test-lean-oracle: no stale-entry report" >&2; exit 1; }
  echo "== allowlist entry with no witness =="
  printf 'no-such-id | model-accepts/compiler-rejects: x | no witness\n' > "$D/allow"
  if out=$($O "${COMMON[@]}" --allowlist "$D/allow" --count 3 2>&1); then
    echo "test-lean-oracle: an allowlist entry without a witness did not fail the run" >&2; exit 1
  fi
  grep -q 'no witness' <<<"$out" || { echo "$out" >&2; echo "test-lean-oracle: no missing-witness report" >&2; exit 1; }
  echo "== axiom check: a planted sorry, native_decide and axiom fail; a clean theorem passes =="
  mkdir -p "$D/ax"
  printf 'theorem planted : 1 = 2 := sorry\n' > "$D/ax/PlantedSorry.lean"
  printf 'theorem planted : 2 + 2 = 4 := by native_decide\n' > "$D/ax/PlantedNative.lean"
  printf 'axiom plantedAx : False\ntheorem planted : 1 = 2 := plantedAx.elim\n' > "$D/ax/PlantedAxiom.lean"
  printf 'theorem planted (a b : Nat) : a + b = b + a := Nat.add_comm a b\n' > "$D/ax/PlantedClean.lean"
  for m in PlantedSorry PlantedNative PlantedAxiom PlantedClean; do
    {{lake}} -d formal env lean --root="$D/ax" -o "$D/ax/$m.olean" "$D/ax/$m.lean" >/dev/null 2>&1
  done
  AX=({{lake}} -d formal exe axiom-check --lib-path "$D/ax")
  # 4.35 routes `native_decide` through a per-use axiom named `<decl>._native.native_decide.ax_*`
  for pair in PlantedSorry:sorryAx PlantedNative:native_decide PlantedAxiom:plantedAx; do
    if out=$("${AX[@]}" "${pair%%:*}" 2>&1); then
      echo "$out" >&2; echo "test-lean-oracle: the axiom check passed ${pair%%:*}" >&2; exit 1
    fi
    grep -q "${pair##*:}" <<<"$out" || { echo "$out" >&2; echo "test-lean-oracle: no report naming ${pair##*:}" >&2; exit 1; }
  done
  "${AX[@]}" PlantedClean | tail -n 1
  echo "== axiom check: a source file no import reaches fails =="
  mkdir -p "$D/src/SproutCore"
  printf 'theorem orphan : True := trivial\n' > "$D/src/SproutCore/Orphan.lean"
  if out=$({{lake}} -d formal exe axiom-check --src "$D/src" 2>&1); then
    echo "$out" >&2; echo "test-lean-oracle: the axiom check missed an unimported module" >&2; exit 1
  fi
  grep -q 'SproutCore.Orphan' <<<"$out" || { echo "$out" >&2; echo "test-lean-oracle: no report naming Orphan" >&2; exit 1; }
  echo "== axiom check: a --src with no <Root> directory is a setup error (exit 2) =="
  rc=0; out=$({{lake}} -d formal exe axiom-check --src "$D/no-such-dir" 2>&1) || rc=$?
  [ "$rc" = 2 ] || { echo "$out" >&2; echo "test-lean-oracle: a missing --src exited $rc, not 2" >&2; exit 1; }
  grep -q 'no directory' <<<"$out" || { echo "$out" >&2; echo "test-lean-oracle: no report naming the missing --src" >&2; exit 1; }
  echo "== snapshot check notices a change =="
  LEAN_SNAPSHOT_DIR="$D/snap" python3 scripts/lean_spec_snapshot.py --write
  LEAN_SNAPSHOT_DIR="$D/snap" python3 scripts/lean_spec_snapshot.py --check
  echo "drift" >> "$D/snap/spec-7-typing-rules.md"
  if LEAN_SNAPSHOT_DIR="$D/snap" python3 scripts/lean_spec_snapshot.py --check 2>/dev/null; then
    echo "test-lean-oracle: the snapshot check missed a changed section" >&2; exit 1
  fi
  echo "== snapshot check notices an unsnapshotted tag =="
  mkdir -p "$D/model"
  printf -- '-- spec §9.9: planted\n' > "$D/model/Planted.lean"
  if out=$(LEAN_MODEL_DIR="$D/model" python3 scripts/lean_spec_snapshot.py --check 2>&1); then
    echo "test-lean-oracle: the snapshot check missed a tag citing an unsnapshotted section" >&2; exit 1
  fi
  grep -q '§9.9' <<<"$out" || { echo "$out" >&2; echo "test-lean-oracle: no report naming §9.9" >&2; exit 1; }
  echo "== snapshot check: a subsection of a snapshotted heading is not covered =="
  # the 5.6 cut stops at `### 5.6.1`, so §5.6.1 is outside the snapshot
  printf -- '-- spec §5.6.1: planted\n' > "$D/model/Planted.lean"
  if out=$(LEAN_MODEL_DIR="$D/model" python3 scripts/lean_spec_snapshot.py --check 2>&1); then
    echo "test-lean-oracle: the snapshot check counted §5.6.1 as covered by §5.6" >&2; exit 1
  fi
  grep -q '§5.6.1' <<<"$out" || { echo "$out" >&2; echo "test-lean-oracle: no report naming §5.6.1" >&2; exit 1; }
  echo "==> test-lean-oracle ✓"

# Validate and test the `/prs` pane plugin. Local only: CI has no `claude` CLI.
[group('test')]
test-pr-tracker:
  claude plugin validate .claude/skills/pr-tracker
  claude plugin test .claude/skills/pr-tracker

# Exercise the `#~^ ERROR` line check the reject fixtures run (_test-reject).
[group('test')]
test-error-line-marker:
  bash scripts/test_error_line_marker.sh

# Exercise scripts/check_clang_cpr.sh against stub clangs: one per lowering of `__int128`.
[group('test')]
test-check-clang-cpr:
  bash scripts/test_check_clang_cpr.sh

# Exercise setup planning without changing the host. This also guards against
# Ubuntu's unrelated package named `opt` being mistaken for LLVM's optimizer.
[group('test')]
test-setup-dev:
  bash scripts/test_setup_dev.sh

# Run a single test file with stage-1.
[group('test')]
test-file file: (_test-file "build/compile_driver_bin_stage1" file)

# The parse_double differential harness at sweep width. `just test` runs the same
# file at its default 10 runs per digit length; this is what settles an algorithm
# change, where a table of worst-ULP per length answers in one command what an
# argument about rounding cannot.
[group('test')]
parse-double-sweep runs="1500" seed="20260925": bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  STAGE="{{build_dir}}/compile_driver_bin_stage1"
  # A directory, not two file templates: BSD mktemp only substitutes TRAILING
  # X's, so `..._XXXXXX.ll` names one fixed path and the second run of the day
  # dies on it. clang picks the language from the extension, so the name is kept.
  TMPD=$(mktemp -d /tmp/sprout_pdsweep_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  TMP_LL="$TMPD/sweep.ll"
  TMP_BIN="$TMPD/sweep"
  "$STAGE" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" \
    tests/stdlib/test_parse_double_differential.spr > "$TMP_LL"
  clang "$TMP_LL" {{runtime_src}} {{clang_extra}} -o "$TMP_BIN"
  "$TMP_BIN" --runs={{runs}} --seed={{seed}}

[private]
_test-file stage file:
  #!/usr/bin/env bash
  set -euo pipefail
  STAGE="{{stage}}"
  if [[ ! -x "./$STAGE" ]]; then
    echo "ERROR: $STAGE not found" >&2; exit 1
  fi
  TMP_LL="/tmp/sprout_test_$$.ll"
  TMP_BIN="/tmp/sprout_testbin_$$"
  TMP_ERR="/tmp/sprout_testerr_$$.txt"
  TMP_RT="/tmp/sprout_runtime_$$.o"
  trap 'rm -f "$TMP_LL" "$TMP_BIN" "$TMP_ERR" "$TMP_RT"' EXIT
  # Single binary: link the runtime sources directly (no object cache needed).
  echo "==> {{file}}"
  # Per-step hang guard (emit-IR, test binary): SPROUT_TEST_TIMEOUT seconds, default 300.
  source scripts/test_lib.sh
  TEST_TO="$(test_timeout)" || exit 1
  emit_rc=0
  # The target clang links for: a struct test's IR is classified for it (docs/c-structs-v0.md §4.3).
  TARGET="$(clang -print-target-triple)"
  limited "$TEST_TO" "./$STAGE" --emit-ir --target "$TARGET" "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "{{file}}" > "$TMP_LL" 2>"$TMP_ERR" || emit_rc=$?
  if [[ $emit_rc -eq 142 ]]; then
    echo "  TIMEOUT after ${TEST_TO}s (emit-ir)"; exit 1
  elif [[ $emit_rc -ne 0 ]]; then
    echo "  COMPILE FAILED:"; cat "$TMP_ERR"; exit 1
  fi
  if ! clang "$TMP_LL" {{runtime_src}} {{clang_extra}} -o "$TMP_BIN" 2>"$TMP_ERR"; then
    echo "  LINK FAILED:"; cat "$TMP_ERR"; exit 1
  fi
  if out=$(limited "$TEST_TO" "$TMP_BIN" 2>&1); then
    echo "$out"
  else
    status=$?
    echo "$out"
    if [[ $status -eq 142 ]]; then
      echo "  TIMEOUT after ${TEST_TO}s (run)"; exit 1
    fi
    echo "  RUN FAILED: exit $status"; exit 1
  fi
  vrc=0; suite_verdict <<<"$out" || vrc=$?
  if [[ $vrc -eq 2 ]]; then echo "  $NO_VERDICT_MSG"; fi
  exit "$vrc"

[group('test')]
c-runtime-test:
  bash tests/c_runtime/run.sh

# Lint the C runtime for GC safety: const char* params used after gc_maybe_collect.
# Use --strict to exit 1 on findings (CI gate).
[group('test')]
gc-safety-check *args:
  bash scripts/gc_safety_check.sh {{args}}

# ── Compiler Stages ───────────────────────────────────────────────────────────

[private]
_build-stage in_bin out_bin:
  #!/usr/bin/env bash
  set -euo pipefail
  if [[ ! -x "./{{in_bin}}" ]]; then
    echo "ERROR: {{in_bin}} not found" >&2; exit 1
  fi
  TMP_LL="/tmp/sprout_build_$$.ll"
  TMP_ERR="/tmp/sprout_build_$$.err"
  TMP_BIN="{{out_bin}}.$$.tmp"
  trap 'rm -f "$TMP_LL" "$TMP_ERR" "$TMP_BIN"' EXIT
  echo "==> Emitting LLVM IR via {{in_bin}}..."
  # A source error now sets a NONZERO exit and reports on stderr, so the exit
  # status is the primary signal. `{{in_bin}}` may still be an OLD stage built
  # before that change, which reported on stdout and exited 0 — so both streams
  # are checked and the status is captured rather than allowed to abort under
  # `set -e`. That keeps this recipe able to bootstrap from either generation of
  # compiler, which matters because it is the recipe the seed bootstrap runs
  # through. Without it, refreshing the seed across this change would need a
  # hand-built compiler.
  emit_status=0
  ./{{in_bin}} --emit-ir "{{stdlib_root}}" "{{driver}}" > "$TMP_LL" 2>"$TMP_ERR" || emit_status=$?
  cat "$TMP_ERR" >&2 || true
  # Diagnostics are "ERROR: bundle: ..." (parse) or "<line>:<col>: ERROR: check: ..."
  # (typecheck) — both anchored at line start. The prefix guards against matching
  # "ERROR:" inside emitted IR string constants (which begin with @.str).
  if [[ "$emit_status" -ne 0 ]] || grep -qE "^([0-9]+:[0-9]+: )?ERROR:" "$TMP_LL" "$TMP_ERR"; then
    echo "ERROR: compile failed while emitting IR via {{in_bin}} (exit $emit_status) — source error:" >&2
    grep -hE "^([0-9]+:[0-9]+: )?ERROR:" "$TMP_LL" "$TMP_ERR" 2>/dev/null | head -8 >&2
    exit 1
  fi
  echo "==> Validating IR..."
  opt --passes=verify "$TMP_LL" -o /dev/null
  echo "==> Linking with clang..."
  mkdir -p "{{build_dir}}"
  # Build to a temp then move, so a failed build never leaves a STALE {{out_bin}}
  # behind (which would silently be used by the next step as if freshly built).
  clang "$TMP_LL" {{runtime_src}} -O2 {{clang_extra}} -o "$TMP_BIN"
  mv -f "$TMP_BIN" "{{out_bin}}"
  echo "==> Built {{out_bin}}"

# Build compile_driver_bin_stage2 from stage-1.
[group('build')]
build-stage2: (_build-stage "build/compile_driver_bin_stage1" "build/compile_driver_bin_stage2")

# Build compile_driver_bin_stage3 from stage-2.
[group('build')]
build-stage3: (_build-stage "build/compile_driver_bin_stage2" "build/compile_driver_bin_stage3")

# Build stage-2 with AddressSanitizer + UBSan (slow). `asan-self-compile` runs it; also for debugging.
[group('build')]
build-stage2-asan: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  # Kept: asan-self-compile links the unsanitized twin from this same IR.
  TMP_LL="{{build_dir}}/compile_driver_stage2_src.ll"
  mkdir -p "{{build_dir}}"
  echo "==> Emitting LLVM IR via stage-1..."
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "{{driver}}" > "$TMP_LL"
  echo "==> Linking with clang + ASan/UBSan..."
  clang "$TMP_LL" {{runtime_src}} {{asan_flags}} {{clang_extra}} -o "{{build_dir}}/compile_driver_bin_stage2_asan"
  echo "==> Built {{build_dir}}/compile_driver_bin_stage2_asan (asan)"

# ── Examples ──────────────────────────────────────────────────────────────────

# Compile all examples using stage-1 (default).
[group('examples')]
compile-examples: compile-examples-stage1

# Compile all examples for every stage (1–3).
[group('examples')]
compile-examples-all: compile-examples-stage1 compile-examples-stage2 compile-examples-stage3

[private]
_compile-examples stage xfail="" srcs="examples/*.sprout examples/*/*.sprout" label="example":
  #!/usr/bin/env bash
  set -euo pipefail
  STAGE="{{stage}}"
  XFAIL_EXAMPLES="{{xfail}}"
  if [[ ! -x "./$STAGE" ]]; then
    echo "ERROR: $STAGE not found" >&2; exit 1
  fi
  JOBS=$(bash scripts/test_jobs.sh)
  # The target clang links for, as `_test-file` passes it (docs/c-structs-v0.md §4.3).
  TARGET="$(clang -print-target-triple)"
  TMPD="/tmp/sprout_ex_$$"
  mkdir -p "$TMPD"
  trap 'rm -rf "$TMPD"' EXIT
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "ERROR: runtime compile failed ($rtsrc)"; cat "$TMPD/rt.err"; exit 1; }
  done
  declare -a pids=()
  declare -a outs=()
  declare -a stats=()
  idx=0
  active=0
  for f in {{srcs}}; do
    [ -f "$f" ] || continue
    outs+=("$TMPD/$idx.out")
    stats+=("$TMPD/$idx.st")
    (
      set +e
      is_xfail=0
      for xf in $XFAIL_EXAMPLES; do [[ "$f" == "$xf" ]] && is_xfail=1 && break; done
      printf '==> %s\n' "$f" > "$TMPD/$idx.out"
      ok=1
      "./$STAGE" --emit-ir --target "$TARGET" "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$f" > "$TMPD/$idx.ll" 2>"$TMPD/$idx.err"
      if [[ $? -ne 0 ]]; then
        { printf '  COMPILE FAILED:\n'; cat "$TMPD/$idx.err"; } >> "$TMPD/$idx.out"; ok=0
      elif ! opt --passes=verify "$TMPD/$idx.ll" -o /dev/null 2>"$TMPD/$idx.err"; then
        { printf '  IR INVALID (opt --passes=verify):\n'; cat "$TMPD/$idx.err"; } >> "$TMPD/$idx.out"; ok=0
      else
        clang "$TMPD/$idx.ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$TMPD/$idx.bin" 2>"$TMPD/$idx.err"
        if [[ $? -ne 0 ]]; then
          { printf '  LINK FAILED:\n'; cat "$TMPD/$idx.err"; } >> "$TMPD/$idx.out"; ok=0
        fi
      fi
      if [[ $ok -eq 1 ]]; then
        if [[ $is_xfail -eq 1 ]]; then printf '  UNEXPECTED OK (remove from xfail)\n' >> "$TMPD/$idx.out"; echo 2 > "$TMPD/$idx.st"
        else printf '  OK\n' >> "$TMPD/$idx.out"; echo 0 > "$TMPD/$idx.st"; fi
      else
        if [[ $is_xfail -eq 1 ]]; then printf '  xfail (expected)\n' >> "$TMPD/$idx.out"; echo 3 > "$TMPD/$idx.st"
        else echo 1 > "$TMPD/$idx.st"; fi
      fi
    ) &
    pids+=($!)
    idx=$((idx + 1))
    active=$((active + 1))
    if (( active >= JOBS )); then
      wait -n 2>/dev/null || wait "${pids[idx - active]}" || true
      active=$((active - 1))
    fi
  done
  for pid in "${pids[@]}"; do wait "$pid" || true; done
  total_failed=0
  total_xfail=0
  for i in "${!outs[@]}"; do
    cat "${outs[$i]}" 2>/dev/null || true
    case "$(cat "${stats[$i]}" 2>/dev/null || echo 1)" in
      0) ;;
      1) total_failed=$((total_failed + 1)) ;;
      2) total_failed=$((total_failed + 1)) ;;
      3) total_xfail=$((total_xfail + 1)) ;;
    esac
  done
  echo ""
  [[ $total_xfail -gt 0 ]] && echo "==> $total_xfail {{label}}(s) xfail (expected)"
  if [ "$total_failed" -gt 0 ]; then
    echo "==> $total_failed {{label}}(s) FAILED"
    exit 1
  fi
  if [ "$idx" -eq 0 ]; then
    echo "==> ERROR: no {{label}} sources matched — the glob is stale, not the tree empty"
    exit 1
  fi
  echo "==> All ${idx} {{label}}s compiled OK"

# Stage-1: emit IR → clang link for each example. (This lane registers the repo as
# a package root, so examples importing examples.* — e.g. sentry_issue_browser —
# resolve and compile.)
[group('examples')]
compile-examples-stage1: bootstrap-from-seed (_compile-examples "build/compile_driver_bin_stage1" "")

# Same pipeline over bench/. Until 2026-08-11 NOTHING compiled bench/ — not this
# file, not `gate`, not CI — so it rotted silently while looking maintained. Two
# concrete costs, both found by hand rather than by a gate:
#
#   * `bench/http_worker_pool/{pool,spawn}_server.sprout` leaked a TcpConnection on
#     every read timeout (the `P0` linear facet), with a comment above it asserting
#     the obligation was discharged "on every path". It was discharged on one of three.
#   * `bench/unboxed_read` needed migrating for the `P0` fallible-bind rule and would
#     have broken the build the moment anyone ran it.
#
# Benches are compiled and linked, NOT run: they are deliberately long-running, so
# their value here is that they keep type-checking and lowering as the language moves.
[group('examples')]
compile-bench: bootstrap-from-seed (_compile-examples "build/compile_driver_bin_stage1" "" "bench/*.sprout bench/*/*.sprout" "bench file")

# Negative-diagnostic conformance: each tests/conformance/<dir>/<n>.spr must be
# rejected by `--phase check` with output containing the substring in <n>.err.
# Covers both parse-phase and type-phase rejections — `--phase check` runs the
# bundler (parse) first, so a parse error surfaces here too. (Matching is by
# output CONTENT, not exit status: these fixtures assert a specific DIAGNOSTIC, and
# a nonzero status alone cannot distinguish the expected diagnostic from a
# different rejection. `--phase check` does now exit nonzero on a source error —
# it previously exited 0 — so `|| true` below is what keeps `set -e` from aborting
# on the very rejection each fixture is asserting.) <noun> labels the summary; xfail =
# fixtures whose expected diagnostic is not yet produced (tracked TODO).
# Optional <n>.fixed.spr = the same program with the diagnostic's hint applied; once
# the rejection matches it must check clean (exit 0, no `ERROR:`), so a hint that
# cannot be followed fails the gate. `*.fixed.spr` files are not fixtures themselves.
# A `#~^ ERROR` line in the fixture marks the line the error must be reported on
# (scripts/error_line_marker.sh).
[private]
_test-reject stage dir noun xfail="" phase="check":
  #!/usr/bin/env bash
  set -euo pipefail
  STAGE="{{stage}}"
  XFAIL="{{xfail}}"
  # Per-compile hang guard: SPROUT_TEST_TIMEOUT seconds, default 300.
  source scripts/test_lib.sh
  TEST_TO="$(test_timeout)" || exit 1
  if [[ ! -x "./$STAGE" ]]; then
    echo "ERROR: $STAGE not found" >&2; exit 1
  fi
  # A fixture that calls a struct extern is classified for a target (docs/c-structs-v0.md §4.3), as
  # `test-file` does; the front-end phases ignore the flag.
  TARGET="$(clang -print-target-triple)"
  # Fan out JOBS-wide. Each fixture is an independent `--phase check` process, so
  # this loop was pure serial latency: 99 type-error fixtures cost ~58s on ONE core
  # while _test-stdlib right next door ran JOBS-wide. Per-fixture output goes to its
  # own file and is replayed in fixture order at the end, so parallelism does not
  # interleave or reorder the report.
  JOBS=$(bash scripts/test_jobs.sh)
  TMPD=$(mktemp -d /tmp/sprout_reject_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  declare -a fixtures=()
  orphans=0
  for spr in tests/conformance/{{dir}}/*.spr; do
    [ -f "$spr" ] || continue
    if [[ "$spr" == *.fixed.spr ]]; then
      # A fixed file whose fixture was renamed away would never be checked.
      if [[ ! -f "${spr%.fixed.spr}.spr" ]]; then
        echo "==> ORPHAN $(basename "$spr") has no $(basename "${spr%.fixed.spr}").spr"
        orphans=$((orphans + 1))
      fi
      continue
    fi
    fixtures+=("$spr")
  done
  declare -a pids=()
  idx=0
  active=0
  for spr in "${fixtures[@]}"; do
    (
      set +e
      name="$(basename "${spr%.spr}")"
      err="tests/conformance/{{dir}}/$name.err"
      echo "==> $name" > "$TMPD/$idx.out"
      if [[ ! -f "$err" ]]; then
        echo "  MISSING .err" >> "$TMPD/$idx.out"; echo fail > "$TMPD/$idx.st"; exit 0
      fi
      is_xfail=0
      for xf in $XFAIL; do [[ "$name" == "$xf" ]] && is_xfail=1 && break; done
      expected="$(cat "$err")"
      out="$(limited "$TEST_TO" "./$STAGE" --phase {{phase}} --target "$TARGET" "{{stdlib_root}}" "$spr" 2>&1)"; rc=$?
      if [[ $rc -eq 142 ]]; then
        echo "  TIMEOUT after ${TEST_TO}s (--phase {{phase}})" >> "$TMPD/$idx.out"; echo fail > "$TMPD/$idx.st"; exit 0
      fi
      if has "$out" -F -- "$expected"; then
        if [[ $is_xfail -eq 1 ]]; then
          echo "  UNEXPECTED MATCH (remove from xfail)" >> "$TMPD/$idx.out"; echo fail > "$TMPD/$idx.st"
        else
          echo "  OK (rejected)" >> "$TMPD/$idx.out"; echo ok > "$TMPD/$idx.st"
          echo "$out" > "$TMPD/$idx.log"
          # `$lp_` names the parameter a lambda's pattern slot becomes; no diagnostic may print it.
          if has "$out" -F -- '$lp_'; then
            echo "  FAILED: $name's diagnostic prints the synthesized lambda parameter name \$lp_" >> "$TMPD/$idx.out"; echo fail > "$TMPD/$idx.st"
          fi
          if ! where="$(bash scripts/error_line_marker.sh "$spr" "$TMPD/$idx.log")"; then
            echo "  FAILED: $where" >> "$TMPD/$idx.out"; echo fail > "$TMPD/$idx.st"
          fi
          fixed="tests/conformance/{{dir}}/$name.fixed.spr"
          if [[ -f "$fixed" ]]; then
            fout="$(limited "$TEST_TO" "./$STAGE" --phase {{phase}} --target "$TARGET" "{{stdlib_root}}" "$fixed" 2>&1)"; fst=$?
            if [[ $fst -ne 0 ]] || has "$fout" 'ERROR:'; then
              first="$(grep -m1 'ERROR:' <<<"$fout" || echo "exit $fst")"
              [[ $fst -eq 142 ]] && first="TIMEOUT after ${TEST_TO}s"
              echo "  FAILED: $name.fixed.spr does not check clean: $first" >> "$TMPD/$idx.out"; echo fail > "$TMPD/$idx.st"
            fi
          fi
        fi
      else
        if [[ $is_xfail -eq 1 ]]; then
          echo "  xfail (expected diagnostic not yet produced)" >> "$TMPD/$idx.out"; echo xfail > "$TMPD/$idx.st"
        else
          echo "  FAILED: expected output to contain: $expected" >> "$TMPD/$idx.out"; echo fail > "$TMPD/$idx.st"
        fi
      fi
    ) &
    pids+=($!)
    idx=$((idx + 1))
    active=$((active + 1))
    if (( active >= JOBS )); then
      wait -n 2>/dev/null || wait "${pids[idx - active]}" || true
      active=$((active - 1))
    fi
  done
  for pid in "${pids[@]}"; do wait "$pid" || true; done
  total_failed=$orphans
  total_xfail=0
  for (( i = 0; i < idx; i++ )); do
    cat "$TMPD/$i.out" 2>/dev/null || true
    # A missing verdict means the subshell died before writing one — count it as a
    # failure rather than silently passing.
    case "$(cat "$TMPD/$i.st" 2>/dev/null || echo fail)" in
      ok) ;;
      xfail) total_xfail=$((total_xfail + 1)) ;;
      *) total_failed=$((total_failed + 1)) ;;
    esac
  done
  echo ""
  [[ $total_xfail -gt 0 ]] && echo "==> $total_xfail {{noun}} fixture(s) xfail (expected)"
  if [ "$total_failed" -gt 0 ]; then
    echo "==> $total_failed {{noun}} fixture(s) FAILED"
    exit 1
  fi
  echo "==> All {{noun}} fixtures rejected as expected"

# Stage-1 negative type-checking gate. (Overlapping-instance and do-block
# family-conflict diagnostics landed in PR-3; missing_nested_instance{,_maybe}
# via the resolve pass in #110.)
#
# The xfail list is empty. It held the arrow-position effect fixtures until that
# check landed; the self-healing worked as designed — the gate went RED with
# UNEXPECTED MATCH, which was the signal to empty it.
[group('test')]
test-type-errors: bootstrap-from-seed (_test-reject "build/compile_driver_bin_stage1" "type_error" "type-error" "")

# Generated linear misuse grid: reach path x misuse, one program each (docs/gates.md
# §Linear grid).
[group('test')]
test-linear-grid: bootstrap-from-seed (_test-reject "build/compile_driver_bin_stage1" "linear_grid" "linear-grid" "")

# The grid is generated: a hand edit, or a generator edit without regenerating, fails here.
[group('test')]
linear-grid-drift:
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_linear_grid_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  bash scripts/gen_linear_grid.sh "$TMPD/want"
  # The accept cells (run/) and the parse-time rejections (parse_error/) sit among hand-written
  # fixtures, so copy only the grid's files before one `diff -r`.
  have="$TMPD/have/tests/conformance"
  mkdir -p "$have/run" "$have/parse_error"
  cp -R tests/conformance/linear_grid "$have/"
  shopt -s nullglob
  for d in run parse_error; do
    for f in tests/conformance/$d/linear_grid_*; do cp "$f" "$have/$d/"; done
  done
  diff -r "$TMPD/want/tests/conformance" "$have"
  echo "linear-grid-drift ✓"

# Positive check gate: each tests/conformance/check_ok/<n>.spr must pass `--phase check` with no
# `ERROR` and exit 0. For a program that is only type-checked, which `run/` cannot hold
# and `type_error/` holds only as a `.fixed.spr`. A module a fixture imports lives under
# check_ok/roots, a package root.
[group('test')]
test-check-ok: bootstrap-from-seed (_test-accept "build/compile_driver_bin_stage1" "check_ok" "check-ok")

[private]
_test-accept stage dir noun:
  #!/usr/bin/env bash
  set -euo pipefail
  STAGE="{{stage}}"
  source scripts/test_lib.sh
  TEST_TO="$(test_timeout)" || exit 1
  if [[ ! -x "./$STAGE" ]]; then
    echo "ERROR: $STAGE not found" >&2; exit 1
  fi
  failed=0
  total=0
  for spr in tests/conformance/{{dir}}/*.spr; do
    [ -f "$spr" ] || continue
    total=$((total + 1))
    name="$(basename "${spr%.spr}")"
    echo "==> $name"
    rc=0
    out="$(limited "$TEST_TO" "./$STAGE" --phase check "{{stdlib_root}}" --package-root tests/conformance/{{dir}}/roots "$spr" 2>&1)" || rc=$?
    if [[ $rc -eq 142 ]]; then
      echo "  TIMEOUT after ${TEST_TO}s"; failed=$((failed + 1))
    elif [[ $rc -ne 0 ]] || has "$out" 'ERROR'; then
      echo "  FAILED: $(grep -m1 'ERROR' <<<"$out" || echo "exit $rc")"; failed=$((failed + 1))
    else
      echo "  OK (accepted)"
    fi
  done
  echo ""
  if [ "$total" -eq 0 ]; then
    echo "==> no {{noun}} fixtures found" >&2; exit 1
  fi
  if [ "$failed" -gt 0 ]; then
    echo "==> $failed {{noun}} fixture(s) FAILED"
    exit 1
  fi
  echo "==> All {{noun}} fixtures accepted as expected"

# Stage-1 negative parse gate: tests/conformance/parse_error/<n>.spr must be
# rejected at parse time with the diagnostic substring in <n>.err.
[group('test')]
test-parse-errors: bootstrap-from-seed (_test-reject "build/compile_driver_bin_stage1" "parse_error" "parse-error" "")

# Stage-1 executable-entrypoint gate: a DEFINED `main` with a malformed signature
# (nonzero args, non-Unit/Int return, pure, or effect-polymorphic) is rejected by
# validate_entrypoint at check time. `missing_main` is xfail — enforcing a REQUIRED
# main needs an explicit executable-vs-library compile mode (a library legitimately
# has none, e.g. examples/sentry_api.sprout); tracked in BACKLOG §7.3.
[group('test')]
test-executable-errors: bootstrap-from-seed (_test-reject "build/compile_driver_bin_stage1" "executable_error" "executable-error" "missing_main")

# Stage-1 negative EMIT gate: tests/conformance/emit_error/<n>.spr type-checks but
# must be rejected downstream, at ast_to_ir. The other reject gates run `--phase
# check` and so cannot see a diagnostic raised after it; `ir-typed` runs the IR path.
[group('test')]
test-emit-errors: bootstrap-from-seed (_test-reject "build/compile_driver_bin_stage1" "emit_error" "emit-error" "" "ir-typed")

# Stage-2: emit IR → clang link for each example.
[group('examples')]
compile-examples-stage2: (_compile-examples "build/compile_driver_bin_stage2")

# Stage-3: emit IR → clang link for each example.
[group('examples')]
compile-examples-stage3: (_compile-examples "build/compile_driver_bin_stage3")

# ── Bootstrap & Seeds ─────────────────────────────────────────────────────────
#
# The committed seed is platform-agnostic LLVM IR text at bootstrap/compile_driver.ll.
# Bootstrap = link the IR with the runtime via clang.  No per-platform binaries.
# Master invariant: stage-1 built from the seed re-emits IR byte-identical to the
# seed for the current compile_driver.sprout — i.e. the seed is a fixed point of
# the compiler.  CI enforces this; refresh the seed with `just refresh-seed`
# whenever a compiler-source change perturbs the IR.

# Bootstrap compile_driver_bin_stage1 from the committed IR seed.
[group('bootstrap')]
bootstrap-from-seed:
  #!/usr/bin/env bash
  set -euo pipefail
  SEED="bootstrap/compile_driver.ll"
  OUT="{{build_dir}}/compile_driver_bin_stage1"
  if [[ ! -f "$SEED" ]]; then
    echo "ERROR: $SEED not found." >&2
    exit 1
  fi
  # Before the guard, so a cached stage-1 does not hide an unusable clang.
  bash scripts/check_clang_cpr.sh
  # No-op guard: if stage-1 binary is already up-to-date with seed + runtime,
  # skip the rebuild. CI steps each invoke `just bootstrap-from-seed` as a
  # `just` dependency in a fresh process, so just's dedupe doesn't apply —
  # without this guard the bootstrap runs 5+ times per CI run.
  rt_stale=0
  for rtsrc in {{runtime_src}}; do [[ "$OUT" -nt "$rtsrc" ]] || rt_stale=1; done
  if [[ -x "$OUT" && "$OUT" -nt "$SEED" && $rt_stale -eq 0 ]]; then
    echo "==> Stage-1 binary is up-to-date with seed + runtime; skipping bootstrap."
    exit 0
  fi
  echo "==> Validating IR seed..."
  opt --passes=verify "$SEED" -o /dev/null
  echo "==> Linking with clang..."
  mkdir -p "{{build_dir}}"
  clang "$SEED" {{runtime_src}} -O2 {{clang_extra}} -o "$OUT"
  echo "==> Built $OUT from IR seed."

# Refresh bootstrap/compile_driver.ll from the current compile_driver.sprout source.
# Use this after any compiler-source change that perturbs the IR.  Reaches the
# new fixed point by iterating until two consecutive stages produce identical IR
# (typically one iteration after a codegen change).
[group('bootstrap')]
refresh-seed: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  bash scripts/opt_env_guard.sh
  TMPD=$(mktemp -d /tmp/sprout_refresh_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  ITER=0
  PREV="bootstrap/compile_driver.ll"
  while :; do
    ITER=$((ITER + 1))
    if (( ITER > 5 )); then
      echo "ERROR: did not converge to a fixed point after 5 iterations." >&2
      echo "       Likely cause: non-deterministic codegen." >&2
      exit 1
    fi
    NEXT="$TMPD/stage${ITER}.ll"
    echo "==> Iteration $ITER: emitting IR via stage-$ITER..."
    "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "{{driver}}" > "$NEXT"
    opt --passes=verify "$NEXT" -o /dev/null
    if cmp -s "$PREV" "$NEXT"; then
      echo "==> Fixed point reached at iteration $ITER."
      FP=$(find stdlib/compiler -name "*.sprout" | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1)
      { echo "; seed-fingerprint: $FP"; cat "$NEXT"; } > bootstrap/compile_driver.ll
      echo "==> bootstrap/compile_driver.ll updated (fingerprint: $FP)."
      break
    fi
    echo "    Diverges from previous; rebuilding stage from new IR..."
    clang "$NEXT" {{runtime_src}} -O2 {{clang_extra}} -o "{{build_dir}}/compile_driver_bin_stage1"
    PREV="$NEXT"
  done

# Verify the committed seed is a fixed point: stage-1 built from the seed
# re-emits identical IR for the current driver source.  CI runs this on every PR.
[group('bootstrap')]
verify-bootstrap-fixed-point: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  bash scripts/opt_env_guard.sh
  TMP_LL="/tmp/sprout_fp_$$.ll"
  trap 'rm -f "$TMP_LL"' EXIT
  echo "==> Re-emitting IR via stage-1..."
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "{{driver}}" > "$TMP_LL"
  # The fingerprint header is written only by refresh-seed; stage-1 output omits it.
  if cmp -s <(tail -n +2 bootstrap/compile_driver.ll) "$TMP_LL"; then
    echo "==> Fixed point ✓ — bootstrap/compile_driver.ll matches stage-1 output."
  else
    echo "==> FIXED POINT BROKEN ✗" >&2
    echo "    bootstrap/compile_driver.ll diverges from current stage-1 output." >&2
    echo "    Run: just refresh-seed   (then stage the updated bootstrap/compile_driver.ll)" >&2
    exit 1
  fi

# Rebase onto origin/master, reseeding each compiler commit; never pushes (scripts/pr_rebase.sh).
[group('bootstrap')]
pr-rebase:
  bash scripts/pr_rebase.sh

# Instant seed-freshness check — no compilation required.
# Reads the '; seed-fingerprint: <hash>' comment embedded in line 1 of
# bootstrap/compile_driver.ll (written by refresh-seed) and compares it
# against a freshly computed hash of all stdlib/compiler/*.sprout sources.
[group('bootstrap')]
seed-stale:
  #!/usr/bin/env bash
  set -euo pipefail
  CURRENT=$(find stdlib/compiler -name "*.sprout" | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1)
  FIRST=$(head -1 bootstrap/compile_driver.ll)
  if [[ "$FIRST" != "; seed-fingerprint: "* ]]; then
    echo "==> SEED STALE ✗ — no fingerprint comment found in bootstrap/compile_driver.ll." >&2
    echo "    Run: just refresh-seed   (then stage the updated bootstrap/compile_driver.ll)" >&2
    exit 1
  fi
  STORED="${FIRST#; seed-fingerprint: }"
  if [[ "$CURRENT" == "$STORED" ]]; then
    echo "==> Seed fingerprint ✓ — compiler sources unchanged since last refresh-seed."
  else
    echo "==> SEED STALE ✗ — compiler sources changed since last refresh-seed." >&2
    echo "    Run: just refresh-seed   (then stage the updated bootstrap/compile_driver.ll)" >&2
    exit 1
  fi

# ── Diagnostic Tools ──────────────────────────────────────────────────────────

# Map an opt/clang error line number back to its enclosing Sprout function.
# When opt --passes=verify fails with "error at line N of stage2.ll", run:
#   just llvm-where build/stage2.ll N
# See docs/debugging.md §llvm-where for full context.
[group('dev')]
llvm-where ll_file line:
  bash scripts/llvm_diag.sh "{{ll_file}}" "{{line}}"

# ── Code generation ───────────────────────────────────────────────────────────

# Regenerate stdlib/unicode/tables.sprout and the grapheme conformance suite
# from the Unicode Character Database.
#
# Run this ONLY when moving to a new Unicode version: update the pins in
# scripts/fetch_ucd.sh and the version in docs/stdlib-unicode-v0.md, then run
# this and commit the two generated files.  The UCD itself is not vendored
# (docs/stdlib-unicode-v0.md §3.5); it lands in build/ucd/, which is ignored.
#
# The generator is Sprout, and it imports stdlib.unicode.lookup for the base-62
# encoder — the same module the runtime search decodes with, so writer and
# reader cannot drift.  That is why this needs --package-root.
[group('dev')]
gen-unicode-tables: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  STAGE1="{{build_dir}}/compile_driver_bin_stage1"
  UCD="{{build_dir}}/ucd"
  bash scripts/fetch_ucd.sh "$UCD"
  TMPD=$(mktemp -d)
  trap 'rm -rf "$TMPD"' EXIT
  echo "==> Building the generator..."
  "$STAGE1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" \
    tools/gen_unicode_tables.sprout > "$TMPD/gen.ll"
  clang "$TMPD/gen.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$TMPD/gen"
  echo "==> Generating..."
  "$TMPD/gen" "$UCD" "{{justfile_directory()}}"
  echo "==> Wrote stdlib/unicode/tables.sprout and"
  echo "    tests/stdlib/test_unicode_grapheme_conformance.spr"

# ── DoD CI Gates ──────────────────────────────────────────────────────────────
#
# These recipes enforce DoD items #7–#10 — the checks that previously lived in
# pre-commit but were trimmed to keep that hook lightweight.  Run by CI on every
# PR; locally available for self-verification before commit.

# DoD #7 — smoke shapes.  Each tests/smoke_shapes/*.spr must emit IR cleanly,
# contain at least one `define` block, and contain no `str_concat(ptr null,…)`
# (null-pointer codegen regression guard).
[group('smoke')]
smoke-shapes: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_smk_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  failed=0
  for f in tests/smoke_shapes/*.spr; do
    [ -f "$f" ] || continue
    ir="$TMPD/$(basename "$f").ll"
    if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$f" > "$ir" 2>"$TMPD/err"; then
      echo "smoke-shapes: emit-IR failed for $f" >&2; cat "$TMPD/err" >&2
      failed=$((failed + 1)); continue
    fi
    if ! grep -q '^define ' "$ir"; then
      echo "smoke-shapes: $f produced IR with no 'define' block" >&2
      failed=$((failed + 1)); continue
    fi
    if grep -qE 'str_concat\(ptr null,|, ptr null\)' "$ir"; then
      echo "smoke-shapes: $f contains str_concat(ptr null,…) — null-ptr codegen regression" >&2
      failed=$((failed + 1))
    fi
  done
  if (( failed > 0 )); then
    echo "smoke-shapes: $failed shape(s) failed" >&2; exit 1
  fi
  echo "==> smoke-shapes ✓"

# The CPR `_unboxed` declares in emitted IR must match clang's definitions of the C
# functions on this host, or whole-program linking cannot inline them.
[group('smoke')]
cpr-declare-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_cprdecl_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" \
    tests/smoke_shapes/01_noparam.spr > "$TMPD/shape.ll"
  bash scripts/cpr_declare_check.sh "$TMPD/shape.ll" runtime/sprout_runtime.c

# Every `declare` the compiler emits for a runtime symbol must match clang's view of the C
# function. The program imports each stdlib module that declares an `extern fn`, so the IR
# declares them all; --require fails when a stdlib extern the runtime defines goes unchecked.
# docs/gates.md §Extern ABI.
[group('smoke')]
extern-abi-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_externabi_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  grep -rlE '^[[:space:]]*(export[[:space:]]+)?extern[[:space:]]+fn[[:space:]]' --include='*.sprout' stdlib \
    | grep -v '^stdlib/prelude\.sprout$' | sort \
    | sed -E 's/\.sprout$//; s#/#.#g' \
    | awk '{ printf "import %s as m%d\n", $0, NR }' > "$TMPD/all_externs.spr"
  echo 'fn main() -> Unit !{IO} = ()' >> "$TMPD/all_externs.spr"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$TMPD/all_externs.spr" > "$TMPD/all_externs.ll"
  # Required: stdlib externs that a runtime file defines (global text symbols; Mach-O adds `_`).
  find stdlib -name '*.sprout' -print0 \
    | xargs -0 perl -ne 'print "$1\n" if /^\s*(?:export\s+)?extern\s+fn\s+([A-Za-z_]\w*)/' | sort -u > "$TMPD/stdlib_externs.txt"
  : > "$TMPD/runtime_defs.raw"
  for f in {{runtime_src}}; do
    clang -c -O0 "$f" -o "$TMPD/rt.o"
    nm -g "$TMPD/rt.o" | awk 'NF == 3 && $2 == "T" { print $3 }' >> "$TMPD/runtime_defs.raw"
  done
  sed -E 's/^_//' "$TMPD/runtime_defs.raw" | sort -u > "$TMPD/runtime_defs.txt"
  comm -12 "$TMPD/stdlib_externs.txt" "$TMPD/runtime_defs.txt" > "$TMPD/required.txt"
  c_args=()
  for f in {{runtime_src}}; do c_args+=(--c "$f"); done
  bash scripts/check_extern_abi.sh "$TMPD/all_externs.ll" "${c_args[@]}" --require "$TMPD/required.txt"
  # The runtime symbol of a C callback is declared only by a module that has one, so no stdlib import
  # reaches it: a second pass over the callback smoke shape, which must check it.
  echo sprout_callback_foreign_thread > "$TMPD/callback_required.txt"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" tests/smoke_shapes/16_c_callback.spr > "$TMPD/callback.ll"
  bash scripts/check_extern_abi.sh "$TMPD/callback.ll" "${c_args[@]}" --require "$TMPD/callback_required.txt"
  # The same for C value handles: the four `sprout_chandle_*` symbols are declared only by a module that
  # has a handle op (docs/c-handles-v0.md §7), so a third pass over the handle smoke shape must check them.
  printf '%s\n' sprout_chandle_new sprout_chandle_get sprout_chandle_free sprout_chandle_live > "$TMPD/handle_required.txt"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" tests/smoke_shapes/17_c_handle.spr > "$TMPD/handle.ll"
  bash scripts/check_extern_abi.sh "$TMPD/handle.ll" "${c_args[@]}" --require "$TMPD/handle_required.txt"
  # The same for C listeners: `sprout_listener_open`, `post` and `take` are declared only by a module that
  # has a listener op (docs/c-listeners-v0.md §7), so a fourth pass over the listener smoke shape checks them.
  printf '%s\n' sprout_listener_open sprout_listener_post sprout_listener_take > "$TMPD/listener_required.txt"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" tests/smoke_shapes/18_c_listener.spr > "$TMPD/listener.ll"
  bash scripts/check_extern_abi.sh "$TMPD/listener.ll" "${c_args[@]}" --require "$TMPD/listener_required.txt"
  # The same for C closure slots: a slot's thunk declares `sprout_callback_foreign_thread` as a callback's
  # does, and its installs call `sprout_closure_arity_check` (docs/c-closures-v0.md §7), so a fifth pass
  # over the closure smoke shape checks both.
  printf '%s\n' sprout_callback_foreign_thread sprout_closure_arity_check > "$TMPD/closure_required.txt"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" tests/smoke_shapes/19_c_closure.spr > "$TMPD/closure.ll"
  bash scripts/check_extern_abi.sh "$TMPD/closure.ll" "${c_args[@]}" --require "$TMPD/closure_required.txt"

# The by-value struct classifier against clang for six triples: declares, layouts, backend, the ABI
# marker in each object, and the link-time mismatch guard on the host. docs/gates.md §Extern ABI.
[group('smoke')]
extern-abi-struct-check: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" CLANG_EXTRA="{{clang_extra}}" RUNTIME_SRC="{{runtime_src}}" bash scripts/extern_abi_struct_gate.sh

# check_extern_abi.sh against tests/extern_abi_gate/: each reject fixture fails for its reason.
[group('smoke')]
test-check-extern-abi:
  bash scripts/test_check_extern_abi.sh

# Under whole-program linking a ctor tag the runtime names must be a constant, not a
# lazy name lookup: in an inlined CPR read, and in the runtime's own ctor builders.
[group('smoke')]
ctor-tag-fold-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_tagfold_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" \
    tests/ctor_tag_fold/reads.sprout > "$TMPD/reads.ll"
  bash scripts/ctor_tag_fold_check.sh "$TMPD/reads.ll"
  bash scripts/ctor_tag_fold_check.sh --names bootstrap/compile_driver.ll

# Optimized-codegen smoke.  Each tests/codegen_o2/*.spr must emit IR that survives
# `clang -O2`.  Nothing else checks this: `just test` links test IR with no -O flag,
# so a backend failure that only -O2 reaches (an LLVM pass breaking a `musttail`,
# say) is invisible to every other gate while shipping binaries are built -O2.
[group('smoke')]
o2-codegen-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_o2cg_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  failed=0
  checked=0
  for f in tests/codegen_o2/*.spr; do
    [ -f "$f" ] || continue
    checked=$((checked + 1))
    ir="$TMPD/$(basename "$f").ll"
    if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$f" > "$ir" 2>"$TMPD/err"; then
      echo "o2-codegen-smoke: emit-IR failed for $f" >&2; cat "$TMPD/err" >&2
      failed=$((failed + 1)); continue
    fi
    if ! clang -c "$ir" -O2 {{clang_extra}} -o "$TMPD/obj.o" 2>"$TMPD/err"; then
      echo "o2-codegen-smoke: clang -O2 failed for $f" >&2; cat "$TMPD/err" >&2
      failed=$((failed + 1))
    fi
  done
  if (( failed > 0 )); then
    echo "o2-codegen-smoke: $failed shape(s) failed" >&2; exit 1
  fi
  if (( checked == 0 )); then
    echo "o2-codegen-smoke: no fixtures matched — the glob is stale, not the tree empty" >&2; exit 1
  fi
  # Effect handlers run, not only compile, at -O2: a handler frame is read through a loaded code
  # pointer and a runtime list, which the optimizer sees as opaque, and nothing else runs one
  # through it. The verdict is read as `just test` reads it.
  source scripts/test_lib.sh
  EFFECTS="tests/stdlib/test_effects.spr"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" \
    "$EFFECTS" > "$TMPD/effects.ll" 2>"$TMPD/err" \
    || { echo "o2-codegen-smoke: emit-IR failed for $EFFECTS" >&2; cat "$TMPD/err" >&2; exit 1; }
  clang "$TMPD/effects.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$TMPD/effects" 2>"$TMPD/err" \
    || { echo "o2-codegen-smoke: clang -O2 failed for $EFFECTS" >&2; cat "$TMPD/err" >&2; exit 1; }
  TEST_TO="$(test_timeout)" || exit 1
  eff_rc=0
  eff_out=$(limited "$TEST_TO" "$TMPD/effects" 2>&1) || eff_rc=$?
  if [[ $eff_rc -ne 0 ]]; then
    echo "$eff_out" >&2; echo "o2-codegen-smoke: $EFFECTS at -O2 exited $eff_rc" >&2; exit 1
  fi
  eff_v=0; suite_verdict <<<"$eff_out" || eff_v=$?
  if [[ $eff_v -ne 0 ]]; then
    echo "$eff_out" >&2; echo "o2-codegen-smoke: $EFFECTS at -O2: no passing verdict ($eff_v)" >&2; exit 1
  fi
  # Foreign loads, stores, copy and fill run at -O2 too: the optimizer may reorder or merge the
  # unaligned accesses, which a compile-only check cannot see. Output is compared byte for byte.
  FOREIGN="tests/codegen_o2/foreign_roundtrip"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FOREIGN.spr" \
    > "$TMPD/foreign.ll" 2>"$TMPD/err" \
    || { echo "o2-codegen-smoke: emit-IR failed for $FOREIGN.spr" >&2; cat "$TMPD/err" >&2; exit 1; }
  clang "$TMPD/foreign.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$TMPD/foreign" 2>"$TMPD/err" \
    || { echo "o2-codegen-smoke: clang -O2 failed for $FOREIGN.spr" >&2; cat "$TMPD/err" >&2; exit 1; }
  for_rc=0
  for_out=$(limited "$TEST_TO" "$TMPD/foreign" 2>&1) || for_rc=$?
  if [[ $for_rc -ne 0 ]]; then
    echo "$for_out" >&2; echo "o2-codegen-smoke: $FOREIGN.spr at -O2 exited $for_rc" >&2; exit 1
  fi
  if [[ "$for_out" != "$(cat "$FOREIGN.out")" ]]; then
    echo "o2-codegen-smoke: $FOREIGN.spr at -O2 printed:" >&2; echo "$for_out" >&2
    echo "expected ($FOREIGN.out):" >&2; cat "$FOREIGN.out" >&2; exit 1
  fi
  echo "==> o2-codegen-smoke ✓ ($checked shapes, $EFFECTS and $FOREIGN.spr run)"

# C functions called through `extern fn` (docs/extern-c-abi-v0.md). Each tests/extern_abi/<name>.spr
# is linked with <name>.c and the runtime, at -O0 and -O2, and its output must equal <name>.out
# byte for byte. The -O2 binary also runs under SPROUT_GC_STRESS=1. A declaration that disagrees
# with its C function passes the IR verifier and the registers often agree, so only a run shows it.
# The emitted IR is also checked by scripts/check_extern_abi.sh against <name>.c, and against the
# prototypes in <name>.h when one exists (a library function, with no C file of our own). A fixture
# that disagrees with its C function on purpose says so on its first line,
# `# abi-check: skip — <reason>`; the skip is printed. A fixture that declares an `extern type` is
# emitted with the host's --target (struct externs need one) and checked in struct mode. The
# fixtures whose struct calls all travel in registers also keep no struct slot at -O2
# (scripts/check_struct_sroa.sh, docs/c-structs-v0.md §4.6). On macOS this is the only job that runs
# the AAPCS64 lowering (HFA, DirectAgg, Indirect).
[group('smoke')]
extern-abi-e2e: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  source scripts/test_lib.sh
  TMPD=$(mktemp -d /tmp/sprout_abie2e_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  TEST_TO="$(test_timeout)" || exit 1
  # The target clang links for, as `_test-file` passes it (docs/c-structs-v0.md §4.3): a struct fixture's
  # IR is classified for it.
  TARGET="$(clang -print-target-triple)"
  checked=0
  skipped=0
  sroa_fixtures="struct_scalars struct_routes struct_tco_loop struct_literals"
  sroa_checked=0
  for spr in tests/extern_abi/*.spr; do
    [ -f "$spr" ] || continue
    checked=$((checked + 1))
    base="${spr%.spr}"
    name="$(basename "$base")"
    "{{build_dir}}/compile_driver_bin_stage1" --emit-ir --target "$TARGET" "{{stdlib_root}}" "$spr" > "$TMPD/$name.ll" 2>"$TMPD/err" \
      || { echo "extern-abi-e2e: emit-IR failed for $spr" >&2; cat "$TMPD/err" >&2; exit 1; }
    # The fixtures whose struct calls are all passed in registers on every host the gate runs on keep no
    # slot at -O2 (docs/c-structs-v0.md §4.6, scripts/check_struct_sroa.sh).
    case " $sroa_fixtures " in
      *" $name "*)
        bash scripts/check_struct_sroa.sh "$TMPD/$name.ll" >/dev/null 2>"$TMPD/err" \
          || { echo "extern-abi-e2e: the SROA check failed for $spr:" >&2; cat "$TMPD/err" >&2; exit 1; }
        sroa_checked=$((sroa_checked + 1)) ;;
    esac
    csrc=()
    [ -f "$base.c" ] && csrc=("$base.c")
    skip_reason="$(sed -n '1s/^# abi-check: skip — //p' "$spr")"
    if [[ -n "$skip_reason" ]]; then
      skipped=$((skipped + 1))
      echo "extern-abi-e2e: $name: ABI check skipped: $skip_reason"
    else
      abi_args=()
      [ -f "$base.c" ] && abi_args+=(--c "$base.c")
      [ -f "$base.h" ] && abi_args+=(--header "$base.h")
      # A fixture that declares a struct extern is checked in struct mode, compiled for the host target:
      # the scalar mode rejects `byval` and `sret`. A skip marker is never used for one.
      if grep -q '^extern type' "$spr"; then abi_args+=(--struct --cflags "--target=$TARGET"); fi
      bash scripts/check_extern_abi.sh "$TMPD/$name.ll" ${abi_args[@]+"${abi_args[@]}"} 2>"$TMPD/err" >/dev/null \
        || { echo "extern-abi-e2e: the ABI check failed for $spr:" >&2; cat "$TMPD/err" >&2; exit 1; }
    fi
    for opt in -O0 -O2; do
      clang "$TMPD/$name.ll" ${csrc[@]+"${csrc[@]}"} {{runtime_src}} "$opt" {{clang_extra}} -lm -o "$TMPD/$name$opt" 2>"$TMPD/err" \
        || { echo "extern-abi-e2e: clang $opt failed for $spr" >&2; cat "$TMPD/err" >&2; exit 1; }
      rc=0
      out=$(limited "$TEST_TO" "$TMPD/$name$opt" 2>&1) || rc=$?
      if [[ $rc -ne 0 || "$out" != "$(cat "$base.out")" ]]; then
        echo "extern-abi-e2e: $spr at $opt exited $rc and printed:" >&2; echo "$out" >&2
        echo "expected ($base.out):" >&2; cat "$base.out" >&2; exit 1
      fi
    done
    rc=0
    out=$(SPROUT_GC_STRESS=1 limited "$TEST_TO" "$TMPD/$name-O2" 2>&1) || rc=$?
    if [[ $rc -ne 0 || "$out" != "$(cat "$base.out")" ]]; then
      echo "extern-abi-e2e: $spr under SPROUT_GC_STRESS=1 exited $rc and printed:" >&2; echo "$out" >&2
      echo "expected ($base.out):" >&2; cat "$base.out" >&2; exit 1
    fi
  done
  # The struct sinks fixture again with `rec_inline` off (docs/record-sra-v0.md §10.5): the flat route
  # and the record route print the same. Only this fixture, at -O0.
  off=struct_sinks
  SPROUT_OPT_OFF=rec_inline "{{build_dir}}/compile_driver_bin_stage1" --emit-ir --target "$TARGET" "{{stdlib_root}}" "tests/extern_abi/$off.spr" > "$TMPD/$off-off.ll" 2>"$TMPD/err" \
    || { echo "extern-abi-e2e: emit-IR with rec_inline off failed for $off" >&2; cat "$TMPD/err" >&2; exit 1; }
  clang "$TMPD/$off-off.ll" "tests/extern_abi/$off.c" {{runtime_src}} -O0 {{clang_extra}} -lm -o "$TMPD/$off-off" 2>"$TMPD/err" \
    || { echo "extern-abi-e2e: clang failed for $off with rec_inline off" >&2; cat "$TMPD/err" >&2; exit 1; }
  rc=0
  out=$(limited "$TEST_TO" "$TMPD/$off-off" 2>&1) || rc=$?
  if [[ $rc -ne 0 || "$out" != "$(cat "tests/extern_abi/$off.out")" ]]; then
    echo "extern-abi-e2e: $off with SPROUT_OPT_OFF=rec_inline exited $rc and printed:" >&2; echo "$out" >&2
    echo "expected (tests/extern_abi/$off.out):" >&2; cat "tests/extern_abi/$off.out" >&2; exit 1
  fi
  if (( checked == 0 )); then
    echo "extern-abi-e2e: no fixtures matched — the glob is stale, not the tree empty" >&2; exit 1
  fi
  if (( sroa_checked != $(wc -w <<<"$sroa_fixtures") )); then
    echo "extern-abi-e2e: the SROA check ran on $sroa_checked of: $sroa_fixtures — a name is stale" >&2; exit 1
  fi
  echo "==> extern-abi-e2e ✓ ($checked cases at -O0, -O2 and under GC stress; $((checked - skipped)) ABI-checked, $skipped skipped by marker; $sroa_checked with no struct slot at -O2; $off also with rec_inline off)"

# What a C callback must refuse or survive (docs/c-callbacks-v0.md §6.2, D3a, D4a): a parking runtime
# operation traps on entry (all 19 entries), `try_accept` and a zero wait do not, a panic or a match no
# arm covers leaves through `_Exit` after a flush (a partial stdout line survives) and restores the
# terminal, a call from a foreign pthread exits 70, and nested callbacks that return leave the depth
# at zero (`depth_restored`) and, while the outer one still runs, at one (`nested_park`: it still traps
# on a parking operation). Exit status, stdout and stderr are checked apart, at
# -O0 and -O2. Details in scripts/c_callback_traps.sh.
[group('smoke')]
c-callback-traps: bootstrap-from-seed
  SPROUT_TRAPS_BIN="{{build_dir}}/compile_driver_bin_stage1" SPROUT_TRAPS_STDLIB="{{stdlib_root}}" SPROUT_TRAPS_CC_EXTRA="{{clang_extra}}" bash scripts/c_callback_traps.sh

# What `just test` cannot see of `LinVec` (stdlib/linvec.sprout): its test at -O2, the same
# test against copying writes, the out-of-range traps, that a set allocates nothing and builds
# no closure, that a read compiles to a worker over `vector_get_unboxed`, the shape rules of
# `unsafe_pure`, and that bounds-check elimination versions no LinVec loop. Details in the script.
[group('smoke')]
linvec-smoke: bootstrap-from-seed
  SPROUT_LINVEC_BIN="{{build_dir}}/compile_driver_bin_stage1" SPROUT_LINVEC_STDLIB="{{stdlib_root}}" SPROUT_LINVEC_CC_EXTRA="{{clang_extra}}" bash scripts/linvec_smoke.sh

# What `just test` cannot see of in-place reuse of a consumed linear cell
# (docs/linear-reuse-v0.md): at -O2 a Grid sieve and a CSV splitter allocate the same number
# of objects at two input sizes, so a step allocates nothing, and print the right answer.
[group('smoke')]
linear-reuse-smoke: bootstrap-from-seed
  SPROUT_REUSE_BIN="{{build_dir}}/compile_driver_bin_stage1" SPROUT_REUSE_STDLIB="{{stdlib_root}}" SPROUT_REUSE_CC_EXTRA="{{clang_extra}}" bash scripts/linear_reuse_smoke.sh

# The pass A/B harness's self-check (docs/opt-passes-v0.md §M0).  Three properties,
# each with a silent-wrong failure mode: the switch reaches emitted IR at all, the
# pass it disables is semantics-preserving, and an unset variable leaves the
# pipeline exactly where it was.  It runs on `spec`, a pass known to do work on the
# fixture; a harness that cannot detect that would not detect CSE either.
[group('smoke')]
opt-harness-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_optharness_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  F=tests/opt_harness/specialise.spr
  [ -f "$F" ] || { echo "opt-harness-check: missing fixture $F" >&2; exit 1; }

  SPROUT_OPT_STATS=1 "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$F" \
    > "$TMPD/on.ll" 2>"$TMPD/on.err"
  SPROUT_OPT_STATS=1 SPROUT_OPT_OFF=spec "{{build_dir}}/compile_driver_bin_stage1" --emit-ir \
    "{{stdlib_root}}" "$F" > "$TMPD/off.ll" 2>"$TMPD/off.err"

  grep -q '^\[opt\] spec on ' "$TMPD/on.err" \
    || { echo "opt-harness-check: no ON stats line" >&2; cat "$TMPD/on.err" >&2; exit 1; }
  grep -q '^\[opt\] spec off ' "$TMPD/off.err" \
    || { echo "opt-harness-check: SPROUT_OPT_OFF=spec did not disable the pass" >&2; cat "$TMPD/off.err" >&2; exit 1; }
  # The stats line carries `added=`, and the pass must fire on the fixture. Anchored to
  # the spec line: unanchored, a second instrumented pass makes this a multi-line
  # string and the -gt below fails as a syntax error, red-lighting this gate for a
  # reason that has nothing to do with spec.
  added=$(sed -n 's/^\[opt\] spec on .*added=\([0-9]\{1,\}\).*/\1/p' "$TMPD/on.err")
  [ "${added:-0}" -gt 0 ] \
    || { echo "opt-harness-check: spec added $added nodes to the fixture — it no longer fires" >&2; cat "$TMPD/on.err" >&2; exit 1; }

  if cmp -s "$TMPD/on.ll" "$TMPD/off.ll"; then
    echo "opt-harness-check: ON and OFF emit identical IR — the switch does not reach codegen" >&2
    exit 1
  fi

  # Semantics-preserving: both binaries must print the same thing.
  for v in on off; do
    clang "$TMPD/$v.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$TMPD/$v.bin" 2>/dev/null
    "$TMPD/$v.bin" > "$TMPD/$v.out"
  done
  cmp -s "$TMPD/on.out" "$TMPD/off.out" \
    || { echo "opt-harness-check: spec changed program output — not semantics-preserving" >&2
         diff "$TMPD/on.out" "$TMPD/off.out" >&2; exit 1; }

  # An unrecognised pass name warns and disables nothing.
  SPROUT_OPT_OFF=nosuchpass "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$F" \
    > "$TMPD/bogus.ll" 2>"$TMPD/bogus.err"
  grep -q 'no such pass' "$TMPD/bogus.err" \
    || { echo "opt-harness-check: an unknown pass name was accepted silently" >&2; exit 1; }
  cmp -s "$TMPD/on.ll" "$TMPD/bogus.ll" \
    || { echo "opt-harness-check: an unknown pass name changed the output" >&2; exit 1; }

  # A pass that is declared but not yet implemented must say so — otherwise
  # `SPROUT_OPT_OFF=cse` clears CSE of a fault it never had a chance to have.
  SPROUT_OPT_OFF=cse "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$F" \
    > /dev/null 2>"$TMPD/pending.err"
  grep -q 'not implemented yet' "$TMPD/pending.err" \
    || { echo "opt-harness-check: disabling an unimplemented pass looked like it took effect" >&2; exit 1; }

  # `fnspec` runs by default; SPROUT_OPT_OFF=fnspec turns it off and the switch must reach
  # codegen. `print` is not a function argument, so the pass adds nothing to $F: its own fixture does.
  grep -q '^\[opt\] fnspec on .* added=[0-9]' "$TMPD/on.err" \
    || { echo "opt-harness-check: fnspec is not on by default" >&2; cat "$TMPD/on.err" >&2; exit 1; }
  FN=tests/fnspec_fixtures/lambda_filter_map.spr
  [ -f "$FN" ] || { echo "opt-harness-check: missing fixture $FN" >&2; exit 1; }
  SPROUT_OPT_STATS=1 "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FN" \
    > "$TMPD/fn.ll" 2>"$TMPD/fn.err"
  fn_added=$(sed -n 's/^\[opt\] fnspec on .*added=\([0-9]\{1,\}\).*/\1/p' "$TMPD/fn.err")
  [ "${fn_added:-0}" -gt 0 ] \
    || { echo "opt-harness-check: fnspec added ${fn_added:-none} nodes to $FN — it no longer fires" >&2; cat "$TMPD/fn.err" >&2; exit 1; }
  SPROUT_OPT_STATS=1 SPROUT_OPT_OFF=fnspec "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FN" \
    > "$TMPD/nofn.ll" 2>"$TMPD/nofn.err"
  grep -q '^\[opt\] fnspec off ' "$TMPD/nofn.err" \
    || { echo "opt-harness-check: SPROUT_OPT_OFF=fnspec did not turn the pass off" >&2; cat "$TMPD/nofn.err" >&2; exit 1; }
  if cmp -s "$TMPD/fn.ll" "$TMPD/nofn.ll"; then
    echo "opt-harness-check: SPROUT_OPT_OFF=fnspec emits the default IR — the switch does not reach codegen" >&2
    exit 1
  fi

  # The seed guard refuses SPROUT_OPT_OFF and passes without it.
  if SPROUT_OPT_OFF=x bash scripts/opt_env_guard.sh 2>"$TMPD/guard.err"; then
    echo "opt-harness-check: opt_env_guard.sh accepted SPROUT_OPT_OFF" >&2; exit 1
  fi
  grep -q SPROUT_OPT_OFF "$TMPD/guard.err" \
    || { echo "opt-harness-check: opt_env_guard.sh does not name SPROUT_OPT_OFF" >&2; exit 1; }
  env -u SPROUT_OPT_OFF bash scripts/opt_env_guard.sh \
    || { echo "opt-harness-check: opt_env_guard.sh refused a clean environment" >&2; exit 1; }

  echo "==> opt-harness-check ✓ (spec added $added nodes; OFF restores them)"

# DoD #8 — bundle smoke.  `--phase bundle` on token.sprout, ast.sprout, and
# prelude.sprout must produce non-empty output with no dot-prefix qualified names.
[group('smoke')]
bundle-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_bsm_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  failed=0
  for f in stdlib/compiler/token.sprout stdlib/compiler/ast.sprout stdlib/prelude.sprout; do
    [ -f "$f" ] || { echo "bundle-smoke: missing corpus file $f" >&2; failed=$((failed + 1)); continue; }
    out="$TMPD/$(basename "$f").out"
    if ! "{{build_dir}}/compile_driver_bin_stage1" --phase bundle "{{stdlib_root}}" "$f" > "$out" 2>"$TMPD/err"; then
      echo "bundle-smoke: --phase bundle failed for $f" >&2; cat "$TMPD/err" >&2
      failed=$((failed + 1)); continue
    fi
    # Extract qualified-name lines (skip "=== file ===" headers and "OK" lines).
    names=$(awk '/^=== .+ ===$/{past=1;next} past && /^OK$/{next} past && NF{print}' "$out")
    if [[ -z "$names" ]]; then
      echo "bundle-smoke: no qualified names emitted for $f" >&2
      failed=$((failed + 1)); continue
    fi
    dot_names=$(printf '%s\n' "$names" | grep '^\.' || true)
    if [[ -n "$dot_names" ]]; then
      echo "bundle-smoke: $f has dot-prefix qualified names:" >&2
      printf '%s\n' "$dot_names" >&2
      failed=$((failed + 1))
    fi
  done
  if (( failed > 0 )); then
    echo "bundle-smoke: $failed corpus file(s) failed" >&2; exit 1
  fi
  echo "==> bundle-smoke ✓"

# Shared by the census smokes: run `--phase <phase>` over <fixtures>, optionally rewrite the
# output with the `sed -E` expression <mask>, and diff it against <want>. An exact diff.
[private]
_census-diff name phase want mask fixtures:
  #!/usr/bin/env bash
  set -euo pipefail
  WANT="{{want}}"
  TMPD=$(mktemp -d /tmp/sprout_census_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  if ! "{{build_dir}}/compile_driver_bin_stage1" --phase {{phase}} "{{stdlib_root}}" {{fixtures}} > "$TMPD/out" 2>&1; then
    echo "{{name}}: --phase {{phase}} failed" >&2; cat "$TMPD/out" >&2; exit 1
  fi
  if [ -n "{{mask}}" ]; then
    sed -E '{{mask}}' "$TMPD/out" > "$TMPD/masked"
  else
    cp "$TMPD/out" "$TMPD/masked"
  fi
  if ! diff -u "$WANT" "$TMPD/masked" >&2; then
    echo "{{name}}: output differs from $WANT (- expected, + actual)" >&2; exit 1
  fi
  echo "{{name}}: OK ($(grep -c . "$WANT") lines)"

# `--phase bind-census` against its canaries, line for line. The census is the
# `try` migration's worklist and done-check (docs/try-propagate-v0.md §8 step 1a),
# so a site it silently drops is a site the codemods never touch. collide.spr
# imports collide/dep.sprout, found under the package root. An exact diff,
# not greps: a missing line and an extra line are both failures.
[group('smoke')]
bind-census-smoke: bootstrap-from-seed (_census-diff "bind-census-smoke" "bind-census" "tests/bind_census/canaries.expected" "" "--package-root tests/bind_census tests/bind_census/canaries.spr tests/bind_census/collide.spr")

# `--phase spec-keys` against its fixture, line for line. The census prices
# specialisation before it is built (docs/specialisation-v0.md §7 M0a), so a count it
# gets wrong is a design decision made on a wrong number. program_nodes is masked: it
# counts the whole prelude. An exact diff: a missing key and an extra key are both failures.
[group('smoke')]
spec-census-smoke: bootstrap-from-seed (_census-diff "spec-census-smoke" "spec-keys" "tests/spec_census/dicts.expected" "s/ program_nodes=[0-9]+/ program_nodes=N/" "tests/spec_census/dicts.spr")

# `--phase fn-keys` against its fixture, line for line. The census prices copying a function
# per function argument before it is built (docs/closure-specialisation-v0.md §6 S1), so a
# verdict it gets wrong is a decision made on a wrong number. The prelude holds sites of its
# own, so for `args.spr` the summary counts are masked and only the fixture's own lines (holder
# `$entry.`, or an instance method of the file's) are kept. `pinned.spr` has no prelude, so its
# summary is pinned unmasked, with the liveness of its sites. `scc.spr` is nine functions that
# pass a function around: its depth, and a run that must end at once. An exact diff: a missing
# line and an extra line are both failures.
[group('smoke')]
fn-census-smoke: bootstrap-from-seed (_census-diff "fn-census-smoke" "fn-keys" "tests/fn_census/args.expected" "/^fn-census/s/=[0-9]+/=N/g;/^  /{/^  (key )?(\\$entry\\.|__tc_\\$entry\\.)/!d;}" "tests/fn_census/args.spr") (_census-diff "fn-census-smoke (pinned)" "fn-keys" "tests/fn_census/pinned.expected" "" "tests/fn_census/pinned.spr") (_census-diff "fn-census-smoke (scc)" "fn-keys" "tests/fn_census/scc.expected" "/ arg0=param /d" "tests/fn_census/scc.spr")

# Calibration gate for `--phase effects`, the declared-vs-inferred effect report.
#
# This gate exists because the instrument's failure mode is SILENCE, not noise.
# A hand-rolled predecessor reported zero gaps across 316 declarations and read
# as "the codebase is well-annotated"; it was actually reporting nothing at all,
# and was caught only by running it against a case already known to be broken.
# So this asserts on both halves: the cases that MUST be flagged, and the ones
# that must NOT — a report that flags everything is as useless as one that flags
# nothing. tests/effects/canaries.spr documents the expected answer per function.
[group('smoke')]
effect-report-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  source scripts/test_lib.sh
  FIX=tests/effects/canaries.spr
  [ -f "$FIX" ] || { echo "effect-report-smoke: missing fixture $FIX" >&2; exit 1; }
  TMPD=$(mktemp -d /tmp/sprout_eff_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  if ! "{{build_dir}}/compile_driver_bin_stage1" --phase effects "{{stdlib_root}}" "$FIX" > "$TMPD/out" 2>&1; then
    echo "effect-report-smoke: --phase effects failed" >&2; cat "$TMPD/out" >&2; exit 1
  fi
  failed=0
  # Every name in this report is MODULE-QUALIFIED, and the patterns below allow an
  # optional dotted prefix (`Q`) rather than pinning one. `--phase effects` is a
  # debug surface, so it deliberately shows real qualified names — including the
  # synthetic `$entry.` a headerless entry file carries since
  # docs/prelude-scope-v0.md. canaries.spr is headerless, so `shout` reports as
  # `$entry.shout`.
  #
  # This is not cosmetic. The NEGATIVE assertions below are of the form "no GAP
  # line for this name", so a pattern that can no longer match makes them pass
  # VACUOUSLY — the gate would go green while testing nothing. An optional prefix
  # keeps both directions live and survives the fixture gaining a `module` header
  # or the synthetic name changing.
  Q='([A-Za-z0-9_.$]+\.)?'
  # infer.sprout has TWO sites that discard a body's inferred effect — the `fn`
  # one and the `instance` one. Instrumenting only the first left every instance
  # method out of the census, silently and in the flattering direction. These two
  # lines are the guard against that regressing.
  if ! grep -qE "^effect GAP instance describe\(${Q}Noisy\):" "$TMPD/out"; then
    echo "effect-report-smoke: instance methods are not being recorded" >&2
    grep -E '^effect (GAP|ok) instance ' "$TMPD/out" >&2 || echo "  (no instance lines at all)" >&2
    failed=$((failed + 1))
  fi
  if ! grep -qE "^effect ok instance describe\(${Q}Quiet\):" "$TMPD/out"; then
    echo "effect-report-smoke: expected a clean instance line for describe(Quiet)" >&2
    failed=$((failed + 1))
  fi
  # A function that MUST be reported as a gap (declared pure, body reaches IO).
  # apply_now and via_local are the counterweights to make_shouter below: all
  # three build a closure over `print`, and only make_shouter fails to call it.
  # A fix that makes closure-construction pure by simply dropping infer_lambda's
  # over-approximation turns ALL THREE clean — these two are what catch that.
  for fn in shout calls_loud each_lambda each_named apply_now via_local pure_apply; do
    if ! grep -qE "^effect GAP ${Q}${fn}:" "$TMPD/out"; then
      echo "effect-report-smoke: expected a GAP for '${fn}', got:" >&2
      grep -E "^effect (GAP|ok) ${Q}${fn}:" "$TMPD/out" >&2 || echo "  (no line at all)" >&2
      failed=$((failed + 1))
    fi
  done
  # A function that must NOT be reported as a gap. `calls_shout` is here as a
  # documented LIMITATION, not a success — see the fixture. `each_pure` is the
  # false-positive guard: it fails if `!{e}` stops being freshened per
  # instantiation and the IO binding from the two calls above leaks into it.
  for fn in loud over_declared honest_pure calls_shout each_pure make_shouter unreachable_arm var_apply main; do
    if grep -qE "^effect GAP ${Q}${fn}:" "$TMPD/out"; then
      echo "effect-report-smoke: unexpected GAP for '${fn}':" >&2
      grep -E "^effect GAP ${Q}${fn}:" "$TMPD/out" >&2
      failed=$((failed + 1))
    fi
  done
  # A declaration's own effect variable prints as written, never as a fresh `$eN`, and is
  # not an "unresolved effect var": `var_apply` names `e` and its signature covers it.
  if ! grep -qE "^effect GAP ${Q}pure_apply: declared pure, inferred !\{e\}$" "$TMPD/out"; then
    echo "effect-report-smoke: pure_apply should read 'declared pure, inferred !{e}', got:" >&2
    grep -E "^effect (GAP|ok) ${Q}pure_apply:" "$TMPD/out" >&2 || echo "  (no line at all)" >&2
    failed=$((failed + 1))
  fi
  if ! grep -qE "^effect ok ${Q}var_apply: declared !\{e\}, inferred !\{e\}$" "$TMPD/out"; then
    echo "effect-report-smoke: var_apply should read 'declared !{e}, inferred !{e}', got:" >&2
    grep -E "^effect (GAP|ok) ${Q}var_apply:" "$TMPD/out" >&2 || echo "  (no line at all)" >&2
    failed=$((failed + 1))
  fi
  # Adding one more declaration that only performs its own variable leaves the count alone.
  unresolved() { sed -nE 's/^effect-summary: .* ([0-9]+) unresolved effect vars.*/\1/p' "$1"; }
  { cat "$FIX"; echo; echo 'fn var_apply_again(g: Int -> Int !{e}, n: Int) -> Int !{e} = g(n)'; } > "$TMPD/more.spr"
  if ! "{{build_dir}}/compile_driver_bin_stage1" --phase effects "{{stdlib_root}}" "$TMPD/more.spr" > "$TMPD/more.out" 2>&1 \
     || [ "$(unresolved "$TMPD/out")" != "$(unresolved "$TMPD/more.out")" ]; then
    echo "effect-report-smoke: a declaration's own effect variable counts as unresolved:" >&2
    grep -h '^effect-summary' "$TMPD/out" "$TMPD/more.out" >&2
    failed=$((failed + 1))
  fi
  # The summary line is what the D1 migration estimate is read off. If the report
  # ever stops emitting it, every downstream number silently becomes zero.
  # The report must NEVER print `ok` for something the checker rejects. Every
  # non-ok verdict is a rejection, so a new rule that gains an error without
  # gaining a verdict silently breaks that correspondence. `ROW` (rule 9) is
  # asserted against its own fixture, since canaries.spr has no two-variable
  # declaration — it could not, being a file that must keep reporting rather
  # than failing to compile.
  ROWFIX=tests/conformance/type_error/effect_two_variables.spr
  if ! rowout="$("{{build_dir}}/compile_driver_bin_stage1" --phase effects "{{stdlib_root}}" "$ROWFIX" 2>&1)" \
     || ! has "$rowout" -E '^effect ROW .*two_hofs'; then
    echo "effect-report-smoke: no ROW verdict for the two-effect-variable fixture" >&2
    grep -E 'two_hofs' <<<"$rowout" >&2 || echo "  (no line at all)" >&2
    failed=$((failed + 1))
  fi
  # `LET` (spec §5.2) likewise: canaries.spr cannot hold an impure top-level
  # `let`, since the rejected program would stop reporting.
  LETFIX=tests/conformance/type_error/toplevel_let_print.spr
  if ! letout="$("{{build_dir}}/compile_driver_bin_stage1" --phase effects "{{stdlib_root}}" "$LETFIX" 2>&1)" \
     || ! has "$letout" -E '^effect LET .*boom'; then
    echo "effect-report-smoke: no LET verdict for the impure top-level let fixture" >&2
    grep -E 'boom' <<<"$letout" >&2 || echo "  (no line at all)" >&2
    failed=$((failed + 1))
  fi
  # A declaration with no return type has its row inferred (effect-handlers-v0.md §6.13): its
  # line is `ok` with "(inferred)", and the inferred row is not an unresolved variable
  # (the count assertion above holds with `pass` and `helper` in the fixture).
  if ! grep -qE "^effect ok ${Q}pass: declared !\{[^}]+\}, inferred !\{[^}]+\} \(inferred\)$" "$TMPD/out"; then
    echo "effect-report-smoke: pass should read 'ok ... (inferred)', got:" >&2
    grep -E "^effect [A-Za-z-]+ ${Q}pass:" "$TMPD/out" >&2 || echo "  (no line at all)" >&2
    failed=$((failed + 1))
  fi
  if ! grep -qE "^effect ok ${Q}helper: declared !\{IO\}, inferred !\{IO\} \(inferred\)$" "$TMPD/out"; then
    echo "effect-report-smoke: helper should read 'ok declared !{IO}, inferred !{IO} (inferred)', got:" >&2
    grep -E "^effect [A-Za-z-]+ ${Q}helper:" "$TMPD/out" >&2 || echo "  (no line at all)" >&2
    failed=$((failed + 1))
  fi
  # The group boundary's three rejections print a verdict of their own, never `ok` and
  # never GAP (§6.13 item 7): each fixture is a program the checker rejects with it.
  for pair in "inferred-unwritable:boundary_inferred_io_rigid:h3" \
              "group-cap:boundary_phase1_three:c" \
              "sibling-rigid:boundary_sibling_rigid:b1"; do
    IFS=: read -r verdict fixture name <<<"$pair"
    if ! bout="$("{{build_dir}}/compile_driver_bin_stage1" --phase effects "{{stdlib_root}}" "tests/conformance/type_error/$fixture.spr" 2>&1)" \
       || ! has "$bout" -E "^effect ${verdict} ${Q}${name}:"; then
      echo "effect-report-smoke: no ${verdict} verdict for ${name} in ${fixture}" >&2
      grep -E "${name}:" <<<"$bout" >&2 || echo "  (no line at all)" >&2
      failed=$((failed + 1))
    fi
  done
  if ! grep -qE "^effect-summary: [0-9]+ declarations, [0-9]+ gaps" "$TMPD/out"; then
    echo "effect-report-smoke: no effect-summary line in output:" >&2
    cat "$TMPD/out" >&2
    failed=$((failed + 1))
  fi
  # --- The interface-file path, which the fixture above structurally cannot reach. ---
  #
  # canaries.spr has no module header on purpose, so `--phase effects` on it only
  # ever exercises within-module inference. iface_codec carries a SECOND copy of
  # the AST-to-type walk, and every assertion above is blind to it. These three
  # pin the encoded output, which is the only place that copy's result is visible.
  IFX=tests/effects/iface_effects.sprout
  [ -f "$IFX" ] || { echo "effect-report-smoke: missing fixture $IFX" >&2; exit 1; }
  if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-iface "{{stdlib_root}}" \
         tests.effects.iface_effects "$IFX" > "$TMPD/iface" 2>"$TMPD/iface.err"; then
    echo "effect-report-smoke: --emit-iface failed on $IFX" >&2; cat "$TMPD/iface.err" >&2; exit 1
  fi
  # What the driver writes, its decoder must read: a version bump once reached the
  # emitter alone, and every new iface was INVALID.
  if ! "{{build_dir}}/compile_driver_bin_stage1" --check-iface "$TMPD/iface" > "$TMPD/check" 2>&1; then
    echo "effect-report-smoke: --check-iface rejects what --emit-iface wrote:" >&2
    cat "$TMPD/check" >&2
    failed=$((failed + 1))
  fi
  # A declared !{IO} must reach the method's INNERMOST arrow, not just the
  # scheme's trailing effect field. `params_to_func_type` built every arrow pure.
  if ! grep -q '(TFunc (TConst String) (TConst Unit) (EffectIO) consume)' "$TMPD/iface"; then
    echo "effect-report-smoke: class method 'emit' lost its !{IO} on the arrow:" >&2
    tr ')' ')\n' < "$TMPD/iface" | grep -A2 -E "NamedScheme ${Q}emit" >&2
    failed=$((failed + 1))
  fi
  # A method's !{IO} must normalise to (EffectIO), the same value infer builds.
  # iface_codec's own effect_from_maybe_labels produced (EffectRow (IO)) — a
  # value unify_effects has no rule relating to the label it contains.
  if grep -q '(EffectRow (IO))' "$TMPD/iface"; then
    echo "effect-report-smoke: !{IO} encoded as a one-element row, not EffectIO:" >&2
    tr ')' ')\n' < "$TMPD/iface" | grep 'EffectRow' >&2
    failed=$((failed + 1))
  fi
  # An effect-polymorphic method must QUANTIFY its variable. An empty list in the
  # scheme's second field is the every-`!{e}`-is-one-global-variable bug.
  # A method's name is module-qualified like a function's, so allow the prefix (`Q`).
  if ! grep -qE "NamedScheme ${Q}run_with \(Scheme \(a\) \(e\)" "$TMPD/iface"; then
    echo "effect-report-smoke: 'run_with' does not quantify its effect variable:" >&2
    tr ')' ')\n' < "$TMPD/iface" | grep -A2 -E "NamedScheme ${Q}run_with" >&2
    failed=$((failed + 1))
  fi
  # A function with no return type commits an INFERRED row (effect-handlers-v0.md §6.13): its
  # variable is quantified under a name the decoder accepts, which the round trip above checks.
  if ! grep -qE 'NamedScheme [A-Za-z0-9_.]*pass \(Scheme \([^)]*\) \(\$e[0-9]+\)' "$TMPD/iface"; then
    echo "effect-report-smoke: 'pass' does not quantify its inferred effect variable:" >&2
    tr ')' ')\n' < "$TMPD/iface" | grep -A2 -E "NamedScheme ${Q}pass" >&2
    failed=$((failed + 1))
  fi
  # `mk` commits `IO` beside its quantified variable (effect-handlers-v0.md §6.14), which an
  # interface writes as a two-list row, labels then variables, and the round trip above reads.
  # The row's variable is the scheme's quantified one (the backreference), not any `$eN`.
  if ! grep -qE 'NamedScheme [A-Za-z0-9_.]*mk \(Scheme \([^)]*\) \((\$e[0-9]+)\).*\(EffectRow \(IO\) \(\1\)\)' "$TMPD/iface"; then
    echo "effect-report-smoke: 'mk' lost the variable beside IO in its row:" >&2
    tr ')' ')\n' < "$TMPD/iface" | grep -A2 -E "NamedScheme ${Q}mk" >&2
    failed=$((failed + 1))
  fi
  # A PARENTHESISED arrow parameter reaches the walk as a TypeEffect wrapper, not
  # as labels on the TypeArrow. Dropping that wrapper typed the parameter pure
  # against its own source text.
  if ! grep -q '(TFunc (TConst Int) (TConst Unit) (EffectIO) consume)' "$TMPD/iface"; then
    echo "effect-report-smoke: 'accept' lost the !{IO} on its parenthesised arrow:" >&2
    tr ')' ')\n' < "$TMPD/iface" | grep -A2 -E "NamedScheme ${Q}accept" >&2
    failed=$((failed + 1))
  fi
  # A module that declares an effect: its interface lists the label and its operations in the
  # effect table, a scheme performing the label is written with the qualified name, and the
  # decoder reads all of it back (`--check-iface` once rejected every label but `IO`).
  IFD=tests/effects/iface_declared_effect.sprout
  [ -f "$IFD" ] || { echo "effect-report-smoke: missing fixture $IFD" >&2; exit 1; }
  if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-iface "{{stdlib_root}}" \
         tests.effects.iface_declared_effect "$IFD" > "$TMPD/iface_decl" 2>"$TMPD/iface_decl.err"; then
    echo "effect-report-smoke: --emit-iface failed on $IFD" >&2; cat "$TMPD/iface_decl.err" >&2; exit 1
  fi
  if ! "{{build_dir}}/compile_driver_bin_stage1" --check-iface "$TMPD/iface_decl" > "$TMPD/check_decl" 2>&1 \
     || ! grep -q '^OK:.* 1 effects)' "$TMPD/check_decl"; then
    echo "effect-report-smoke: --check-iface does not accept an interface with an effect table:" >&2
    cat "$TMPD/check_decl" >&2
    failed=$((failed + 1))
  fi
  if ! grep -q '(EffectInfo tests.effects.iface_declared_effect.Gfx ((NamedScheme tests.effects.iface_declared_effect.draw ' "$TMPD/iface_decl"; then
    echo "effect-report-smoke: the effect table lost the declared effect or its operations:" >&2
    tr ')' ')\n' < "$TMPD/iface_decl" | grep -A2 'EffectInfo' >&2
    failed=$((failed + 1))
  fi
  if ! grep -qE 'NamedScheme tests.effects.iface_declared_effect.spin \(Scheme \(\) \(\) \(TFunc \(TConst Int\) \(TConst Unit\) \(EffectRow \(tests.effects.iface_declared_effect.Gfx\) \(\)\)' "$TMPD/iface_decl"; then
    echo "effect-report-smoke: 'spin' does not perform the qualified label in its scheme:" >&2
    tr ')' ')\n' < "$TMPD/iface_decl" | grep -A2 -E "NamedScheme ${Q}spin" >&2
    failed=$((failed + 1))
  fi
  if (( failed > 0 )); then
    echo "effect-report-smoke: $failed assertion(s) failed" >&2; exit 1
  fi
  echo "==> effect-report-smoke ✓"

# Loud-fail guard.  A call to a callee that resolves to NOTHING must be
# DIAGNOSED, never silently zero-filled into `ret i64 0`.  This is the
# regression guard for the strictness that replaced direct codegen's
# `zero_val` fallback, which used to disguise bundler/iface gaps as
# GC/typeclass/print bugs.
#
# REWRITTEN 2026-08-07 — the original probe had rotted in three independent
# ways, and each one alone was enough to make the gate meaningless:
#
#   1. It grepped for "unresolved call".  That string was a `panic` in
#      `emit_named_call` at codegen.sprout:2601, and that FILE was deleted when
#      direct codegen was retired.  The string now exists nowhere in the tree
#      except, formerly, this recipe's own body.
#   2. Its probe was an importless `print(int_to_string(5))`, asserted to fail.
#      But `int_to_string` is a runtime builtin whose `declare i64
#      @int_to_string(i64)` ir_header emits unconditionally, and `print` is a
#      compiler intrinsic — so an importless call to either is resolvable BY
#      DESIGN.  That program compiles, links, and correctly prints 5.
#   3. It detected failure via exit status and read the message from stderr.
#      Before the ERROR-stream fix in this same PR, the driver reported source
#      errors on STDOUT and exited 0, so `if <compile>; then fail` could never
#      fire and `grep <stderr>` could never match — independent of 1 and 2.
#
# So the probe now uses a name that is neither a builtin nor an intrinsic, and
# reads BOTH streams.  Reading both is deliberate rather than lazy: it keeps the
# assertion about the DIAGNOSTIC, not about which stream carries it, so this gate
# stays honest whether or not a future change moves diagnostics between streams.
# The exit-status and stderr-specific assertions live in `diagnostic-stream-smoke`,
# which is where a stream regression belongs.
#
# The final check is a POSITIVE CONTROL.  Without it, "no IR was emitted" would
# pass vacuously if the compiler ever stopped emitting IR at all — a gate that
# cannot distinguish "correctly rejected" from "totally broken" is not a gate.
[group('smoke')]
loud-fail-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_lfs_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  DRIVER="{{build_dir}}/compile_driver_bin_stage1"
  # Neither a runtime builtin nor a compiler intrinsic, and deliberately
  # unmistakable in a diff so nobody "helpfully" defines it later.
  printf 'fn main() -> Unit !{IO} =\n  print(int_to_string(sprout_lfs_undefined_callee(5)))\n' > "$TMPD/unresolved.spr"
  "$DRIVER" --emit-ir "{{stdlib_root}}" "$TMPD/unresolved.spr" > "$TMPD/out.ll" 2>"$TMPD/err" || true

  if ! grep -qs "ERROR: check: Unknown variable" "$TMPD/out.ll" "$TMPD/err"; then
    echo "loud-fail-smoke: an undefined callee was NOT diagnosed." >&2
    echo "  expected 'ERROR: check: Unknown variable' on either stream; got:" >&2
    echo "  --- stdout ---" >&2; head -20 "$TMPD/out.ll" >&2
    echo "  --- stderr ---" >&2; head -20 "$TMPD/err" >&2
    exit 1
  fi
  # The zero-fill regression itself: a rejected program must yield NO code.
  if grep -qs "^define " "$TMPD/out.ll"; then
    echo "loud-fail-smoke: rejected program still emitted IR (silent zero-fill regression):" >&2
    grep -s "^define " "$TMPD/out.ll" | head -5 >&2
    exit 1
  fi

  # Positive control — the same shape WITHOUT the undefined callee must emit IR.
  printf 'fn main() -> Unit !{IO} =\n  print(int_to_string(5))\n' > "$TMPD/ok.spr"
  "$DRIVER" --emit-ir "{{stdlib_root}}" "$TMPD/ok.spr" > "$TMPD/ok.ll" 2>"$TMPD/ok.err" || true
  if ! grep -qs "^define " "$TMPD/ok.ll"; then
    echo "loud-fail-smoke: POSITIVE CONTROL failed — a resolvable program emitted no IR," >&2
    echo "  so the 'no IR' assertion above proves nothing.  Compiler or stdlib_root is broken:" >&2
    head -20 "$TMPD/ok.err" >&2; head -5 "$TMPD/ok.ll" >&2
    exit 1
  fi
  echo "==> loud-fail-smoke ✓ (undefined callee diagnosed, no IR emitted, control emits IR)"

# Diagnostic-stream guard.  A source error must go to STDERR and set a NONZERO
# exit status; stdout carries the artifact (IR / iface / status lines) and
# nothing else.
#
# Why this is a gate and not a style preference.  `--emit-ir` is used as
# `compile_driver --emit-ir <root> f.spr > f.ll` — the documented dev loop in
# AGENTS.md pipes it straight into clang.  When a diagnostic goes to stdout it
# physically BECOMES the .ll file, so a Sprout type error surfaces as a clang
# parse error quoting the Sprout error text:
#
#     error: expected top-level entity
#         1 | 1:1: ERROR: check: Executable entrypoint `main` must declare …
#
# compile_driver.sprout already states this rule for --emit-iface ("Errors go to
# stderr so they don't pollute the iface artifact when stdout is redirected to a
# file"); --emit-ir has the identical requirement and used to violate it.
#
# The exit status matters independently: with errors on stdout AND exit 0, no
# caller could detect failure at all, which is how `loud-fail-smoke` came to be
# structurally incapable of firing.  Note the whole negative-test suite is
# exit-status-blind by construction (`_test-reject` runs `2>&1 || true` and greps
# text), so nothing else in the tree covers this.
[group('smoke')]
diagnostic-stream-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_dss_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  DRIVER="{{build_dir}}/compile_driver_bin_stage1"
  FIX="tests/diagnostic_stream"
  failed=0
  for f in unknown_variable parse_error valid; do
    [[ -f "$FIX/$f.spr" ]] || { echo "diagnostic-stream-smoke: missing fixture $FIX/$f.spr" >&2; exit 1; }
  done

  # A plain check error (unknown variable) — the most common diagnostic.
  status=0
  "$DRIVER" --emit-ir "{{stdlib_root}}" "$FIX/unknown_variable.spr" > "$TMPD/bad.out" 2>"$TMPD/bad.err" || status=$?

  if ! grep -qs "ERROR: check: Unknown variable" "$TMPD/bad.err"; then
    echo "diagnostic-stream-smoke: diagnostic did NOT reach stderr." >&2
    echo "  --- stdout (should hold IR only) ---" >&2; head -5 "$TMPD/bad.out" >&2
    echo "  --- stderr (should hold the error) ---" >&2; head -5 "$TMPD/bad.err" >&2
    failed=1
  fi
  if grep -qsE "^([0-9]+:[0-9]+: )?ERROR:" "$TMPD/bad.out"; then
    echo "diagnostic-stream-smoke: diagnostic leaked into STDOUT — it would become the .ll file:" >&2
    grep -sE "^([0-9]+:[0-9]+: )?ERROR:" "$TMPD/bad.out" | head -3 >&2
    failed=1
  fi
  if [[ "$status" -eq 0 ]]; then
    echo "diagnostic-stream-smoke: a rejected program exited 0 — callers cannot detect failure." >&2
    failed=1
  fi

  # Parse errors take a different path (bundler, not checker) — cover it too.
  pstatus=0
  "$DRIVER" --emit-ir "{{stdlib_root}}" "$FIX/parse_error.spr" > "$TMPD/p.out" 2>"$TMPD/p.err" || pstatus=$?
  if ! grep -qs "ERROR: bundle:" "$TMPD/p.err"; then
    echo "diagnostic-stream-smoke: parse diagnostic did not reach stderr:" >&2
    head -5 "$TMPD/p.out" "$TMPD/p.err" >&2; failed=1
  fi
  if [[ "$pstatus" -eq 0 ]]; then
    echo "diagnostic-stream-smoke: a parse error exited 0." >&2; failed=1
  fi

  # Positive control — a VALID program must exit 0, put IR on stdout, and keep
  # stderr free of diagnostics.  Without this the checks above would also pass
  # on a compiler that rejected everything.
  okstatus=0
  "$DRIVER" --emit-ir "{{stdlib_root}}" "$FIX/valid.spr" > "$TMPD/ok.out" 2>"$TMPD/ok.err" || okstatus=$?
  if [[ "$okstatus" -ne 0 ]]; then
    echo "diagnostic-stream-smoke: POSITIVE CONTROL — a valid program exited $okstatus:" >&2
    head -10 "$TMPD/ok.err" >&2; failed=1
  fi
  if ! grep -qs "^define " "$TMPD/ok.out"; then
    echo "diagnostic-stream-smoke: POSITIVE CONTROL — a valid program emitted no IR on stdout." >&2
    failed=1
  fi
  if grep -qsE "^([0-9]+:[0-9]+: )?ERROR:" "$TMPD/ok.err"; then
    echo "diagnostic-stream-smoke: POSITIVE CONTROL — a valid program wrote a diagnostic to stderr:" >&2
    grep -sE "^([0-9]+:[0-9]+: )?ERROR:" "$TMPD/ok.err" | head -3 >&2; failed=1
  fi

  # --check-iface must never SUCCEED SILENTLY. Its own contract (compile_driver.sprout) promises a
  # caller can gate on the exit status "instead of scraping text", and an unreadable path defeated
  # that completely: `contents <- fs.read_text(path)` discarded the Err and returned early, so the
  # driver printed NOTHING and exited 0 for a file it never read. Found 2026-08-11 by the
  # discarded-fallible-bind measurement (docs/fallible-bind-diagnostic-v0.md) — it was the only
  # production hit in the whole tree.
  #
  # Two cases, because they take different paths: readable-but-undecodable, and unreadable.
  for case in "$FIX/malformed.iface" "$TMPD/definitely-not-here.iface"; do
    istatus=0
    "$DRIVER" --check-iface "$case" > "$TMPD/i.out" 2>"$TMPD/i.err" || istatus=$?
    if [[ "$istatus" -eq 0 ]]; then
      echo "diagnostic-stream-smoke: --check-iface '$case' exited 0 — a status-gating caller sees SUCCESS." >&2
      failed=1
    fi
    if ! grep -qs "^INVALID: " "$TMPD/i.out"; then
      echo "diagnostic-stream-smoke: --check-iface '$case' printed no INVALID line:" >&2
      head -3 "$TMPD/i.out" "$TMPD/i.err" >&2; failed=1
    fi
    # The greppable contract `just check-iface-all` consumes is `^OK:`; it must be absent here.
    if grep -qs "^OK: " "$TMPD/i.out"; then
      echo "diagnostic-stream-smoke: --check-iface '$case' claimed OK:" >&2
      head -3 "$TMPD/i.out" >&2; failed=1
    fi
  done

  # An unknown --phase is rejected before the file loop: once, on stderr, nonzero,
  # and with no files too — a batch naming none must not exit 0 for a typo.
  for nfiles in 0 1; do
    ufiles=()
    if [[ "$nfiles" -eq 1 ]]; then ufiles=("$FIX/valid.spr"); fi
    ustatus=0
    "$DRIVER" --phase efects "{{stdlib_root}}" ${ufiles[@]+"${ufiles[@]}"} > "$TMPD/u.out" 2>"$TMPD/u.err" || ustatus=$?
    if [[ "$ustatus" -eq 0 ]]; then
      echo "diagnostic-stream-smoke: unknown phase with $nfiles file(s) exited 0." >&2; failed=1
    fi
    if [[ "$(grep -c '^ERROR: unknown phase `efects`' "$TMPD/u.err" || true)" -ne 1 ]]; then
      echo "diagnostic-stream-smoke: unknown phase with $nfiles file(s) was not reported once on stderr:" >&2
      head -3 "$TMPD/u.err" >&2; failed=1
    fi
    if [[ -s "$TMPD/u.out" ]]; then
      echo "diagnostic-stream-smoke: unknown phase with $nfiles file(s) wrote to stdout:" >&2
      head -3 "$TMPD/u.out" >&2; failed=1
    fi
  done

  if (( failed > 0 )); then exit 1; fi
  echo "==> diagnostic-stream-smoke ✓ (errors on stderr, nonzero exit, stdout artifact-only, check-iface never silently OK, unknown phase rejected)"

# Dispatch-trace guard.  SPROUT_TRACE_DISPATCH=1 must emit a `[dispatch] ...` line
# per constrained call site, and a projection sort (`sort_by` with key type !=
# element type) must resolve through the PRECISE branch (`path=precise-just -> Ord
# Int`) — the invariant the df36c0d canonicalize-markers fix established. Also
# asserts the flag is zero-output when unset (gating works). Regression for the
# dict-dispatch soundness diagnostic (BACKLOG "Dispatch Soundness & Diagnostics"
# item 2). See docs/retro-dict-dispatch-soundness-2026-07-13.md.
[group('smoke')]
trace-dispatch-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_tds_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  FIXTURE=tests/trace_dispatch/projection_sort.spr
  # With the flag set: compile must succeed and the projection sort must trace the precise path.
  if ! SPROUT_TRACE_DISPATCH=1 "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIXTURE" > "$TMPD/out.ll" 2>"$TMPD/err"; then
    echo "trace-dispatch-smoke: fixture failed to compile:" >&2; cat "$TMPD/err" >&2; exit 1
  fi
  if ! grep -q '\[dispatch\].*path=precise-just -> Ord Int' "$TMPD/err"; then
    echo "trace-dispatch-smoke: expected a '[dispatch] ... path=precise-just -> Ord Int' line for the projection sort; got:" >&2
    grep '\[dispatch\]' "$TMPD/err" >&2 || echo "  (no [dispatch] lines at all)" >&2
    exit 1
  fi
  # With the flag unset: zero [dispatch] output (gating / zero-cost-when-off).
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIXTURE" > /dev/null 2>"$TMPD/err_off"
  if grep -q '\[dispatch\]' "$TMPD/err_off"; then
    echo "trace-dispatch-smoke: emitted [dispatch] lines without SPROUT_TRACE_DISPATCH set:" >&2
    cat "$TMPD/err_off" >&2; exit 1
  fi
  echo "==> trace-dispatch-smoke ✓"

# Dict-passing verifier guard.  The dispatch verifier (retro item 1, phase 1) is
# default-fatal: it must ACCEPT legitimate code (no false positive) AND be ACTIVE
# (verified>=1 on a real constrained call — a silent no-op is a regression). The
# projection sort exercises `sort_by ... where Ord k`. Regression for the
# BACKLOG "Dispatch Soundness & Diagnostics" item 1. See docs/debugging.md.
[group('smoke')]
verify-dispatch-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_vds_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  FIXTURE=tests/trace_dispatch/projection_sort.spr
  # 1. Default-fatal verifier must accept legit code (no false positive).
  if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIXTURE" > "$TMPD/out.ll" 2>"$TMPD/err"; then
    echo "verify-dispatch-smoke: verifier REJECTED a legitimate projection sort (false positive):" >&2
    grep -i verify "$TMPD/err" >&2 || cat "$TMPD/err" >&2
    exit 1
  fi
  # 2. Verifier must be ACTIVE: verified>=1 (else it is a silent no-op).
  stats=$(SPROUT_VERIFY_DISPATCH_STATS=1 "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIXTURE" 2>&1 >/dev/null | grep 'stats:' | head -1)
  verified=$(printf '%s' "$stats" | sed -n 's/.*verified=\([0-9][0-9]*\).*/\1/p')
  if [ -z "$verified" ] || [ "$verified" -lt 1 ]; then
    echo "verify-dispatch-smoke: verifier did not fire (expected verified>=1); got: '$stats'" >&2
    exit 1
  fi
  echo "==> verify-dispatch-smoke ✓ ($stats)"

# Typed-codegen argv gate.  The typed `main` shim (ir_lowering.main_shim) must
# call @sprout_set_argv(argc, argv) so a typed-built binary's `argv.all()` sees
# its command-line arguments — the typed-codegen flip self-compiles the
# compiler, whose main() reads argv.  The parity corpus runs every binary with
# NO args, so this is the ONLY gate exercising argv under typed codegen.
# It also covers the other ways outside bytes reach a program, none of which may mint a String
# that is not valid UTF-8: an argument (argv_utf8.spr, argv_bytes.spr), an environment value
# (env_utf8.spr), a stdin line (term_line.spr) and stdin bytes (stdin_nul.spr, stdin_all.spr). It
# also pins that `fs.read_text("-")` reads a file, not stdin (fs_read_dash.spr).
[group('smoke')]
argv-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_argv_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  # build_fixture <source> <binary> <emit failure message> <link failure message>
  build_fixture() {
    local src="$1" bin="$2" emit_msg="$3" link_msg="$4"
    if ! "{{build_dir}}/compile_driver_bin_stage1" --use-ir-codegen "{{stdlib_root}}" "$src" > "$bin.ll" 2>"$TMPD/err"; then
      echo "argv-smoke: $emit_msg" >&2; cat "$TMPD/err" >&2; exit 1
    fi
    if ! clang "$bin.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$bin" 2>"$TMPD/link.err"; then
      echo "argv-smoke: $link_msg" >&2; cat "$TMPD/link.err" >&2; exit 1
    fi
  }
  build_fixture tests/argv_smoke/argv_echo.spr "$TMPD/bin" "typed emit failed" "link failed"
  got=$("$TMPD/bin" ping hello)
  if [[ "$got" != "pong:hello" ]]; then
    echo "argv-smoke: typed-built binary mishandled argv — expected 'pong:hello', got '$got'" >&2
    echo "  (typed main shim likely missing @sprout_set_argv; see ir_lowering.main_shim)" >&2
    exit 1
  fi
  # Second fixture: argv.all answers Err for an argument that is not valid UTF-8, and the program
  # prints its own message. The runtime does not stop it: the exit status is the program's (0).
  # $'..' passes the raw bytes.
  build_fixture tests/argv_smoke/argv_utf8.spr "$TMPD/utf8_bin" \
    "argv_utf8 fixture emit failed" "argv_utf8 fixture link failed"
  # Valid arguments, ASCII and not, reach the program.
  want=$'Ok abc|\xc3\xa9|42\nend'
  got=$("$TMPD/utf8_bin" abc $'\xc3\xa9' 42 2>"$TMPD/utf8.err") || {
    echo "argv-smoke: valid arguments were rejected" >&2; cat "$TMPD/utf8.err" >&2; exit 1
  }
  if [[ "$got" != "$want" ]]; then
    echo "argv-smoke: argv_utf8 on valid arguments - expected:" >&2; echo "$want" >&2
    echo "got:" >&2; echo "$got" >&2
    exit 1
  fi
  # Invalid arguments, wherever they sit: Err, the program's message, exit 0, nothing on stderr.
  for bad in $'x\xff' $'\xff' $'1\xff' $'12\xc3' $'\xed\xa0\x80'; do
    rc=0
    out=$("$TMPD/utf8_bin" ok "$bad" other 2>"$TMPD/utf8.err") || rc=$?
    if [[ "$rc" -ne 0 || "$out" != $'argument is not valid UTF-8\nend' || -s "$TMPD/utf8.err" ]]; then
      echo "argv-smoke: invalid argument: got exit $rc, output '$out', stderr:" >&2
      cat "$TMPD/utf8.err" >&2; exit 1
    fi
  done
  # The Bytes path: argv_all_bytes gets the raw bytes of an argument that is not valid UTF-8.
  build_fixture tests/argv_smoke/argv_bytes.spr "$TMPD/bytes_bin" \
    "argv_bytes fixture emit failed" "argv_bytes fixture link failed"
  want=$'3\n2\n6\n3\n0\nend'
  got=$("$TMPD/bytes_bin" $'ab\xff' $'\xff\xfe' $'h\xc3\xa9llo' $'\xed\xa0\x80' "" 2>"$TMPD/bytes.err") || {
    echo "argv-smoke: argv_all_bytes failed" >&2; cat "$TMPD/bytes.err" >&2; exit 1
  }
  if [[ "$got" != "$want" ]]; then
    echo "argv-smoke: argv_all_bytes - expected:" >&2; echo "$want" >&2; echo "got:" >&2; echo "$got" >&2
    exit 1
  fi
  # A compiler binary given an argument that is not valid UTF-8 reports it on stderr and exits 1
  # (a usage error); it does not abort in the runtime.
  rc=0
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" $'x\xff' \
    >/dev/null 2>"$TMPD/drv.err" || rc=$?
  if [[ "$rc" -ne 1 ]] || ! grep -q "not valid UTF-8" "$TMPD/drv.err" \
     || grep -q "runtime error" "$TMPD/drv.err"; then
    echo "argv-smoke: compiler given an invalid argument: exit $rc, stderr:" >&2
    cat "$TMPD/drv.err" >&2; exit 1
  fi
  # env.get answers Result Utf8Error (Maybe String): Err for a value that is not valid UTF-8,
  # Ok(Nothing) for an unset name, Ok(Just _) otherwise.
  build_fixture tests/argv_smoke/env_utf8.spr "$TMPD/env_bin" \
    "env_utf8 fixture emit failed" "env_utf8 fixture link failed"
  for bad in $'1\xff' $'\xff' $'x\xff' $'12\xc3' $'\xed\xa0\x80'; do
    rc=0
    got=$(SPROUT_SMOKE_VALUE="$bad" "$TMPD/env_bin" 2>"$TMPD/env.err") || rc=$?
    if [[ "$rc" -ne 0 || "$got" != "Err" ]]; then
      echo "argv-smoke: env.get on an invalid value: exit $rc, output '$got'" >&2
      cat "$TMPD/env.err" >&2; exit 1
    fi
  done
  got=$(env -u SPROUT_SMOKE_VALUE "$TMPD/env_bin")
  if [[ "$got" != "unset" ]]; then
    echo "argv-smoke: env.get on an unset name: got '$got'" >&2; exit 1
  fi
  for pair in "42|Just 42 Just 42" $'\xc3\xa9|Just \xc3\xa9 Nothing' "|Just  Nothing"; do
    got=$(SPROUT_SMOKE_VALUE="${pair%%|*}" "$TMPD/env_bin")
    if [[ "$got" != "${pair#*|}" ]]; then
      echo "argv-smoke: env.get on '${pair%%|*}': got '$got'" >&2; exit 1
    fi
  done
  # The compiler reads its switches through env.get. One that is not valid UTF-8 reads as unset:
  # the compile succeeds with its defaults, writes `<VAR> is not valid UTF-8; ignored` once, and
  # emits the same IR as with the switch unset.
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" \
    tests/argv_smoke/argv_echo.spr >"$TMPD/cfg_base.ll" 2>"$TMPD/cfg_base.err"
  if [[ -s "$TMPD/cfg_base.err" ]]; then
    echo "argv-smoke: the baseline compile wrote to stderr:" >&2; cat "$TMPD/cfg_base.err" >&2; exit 1
  fi
  for var in SPROUT_OPT_OFF SPROUT_OPT_STATS SPROUT_TRACE_DISPATCH SPROUT_VERIFY_ROOTS \
             SPROUT_VERIFY_DISPATCH_STATS; do
    rc=0
    env "$var=$(printf 'x\xff')" "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" \
      tests/argv_smoke/argv_echo.spr >"$TMPD/cfg.ll" 2>"$TMPD/cfg.err" || rc=$?
    if [[ "$rc" -ne 0 || "$(cat "$TMPD/cfg.err")" != "$var is not valid UTF-8; ignored" ]]; then
      echo "argv-smoke: $var holding invalid UTF-8: exit $rc, stderr:" >&2
      cat "$TMPD/cfg.err" >&2; exit 1
    fi
    if ! cmp -s "$TMPD/cfg_base.ll" "$TMPD/cfg.ll"; then
      echo "argv-smoke: $var holding invalid UTF-8 changed the emitted IR" >&2; exit 1
    fi
  done
  # term_read_line: Err for a line that is not valid UTF-8 or holds a NUL, Ok(Nothing) at EOF.
  # term_read_line_bytes keeps every byte of the line.
  build_fixture tests/argv_smoke/term_line.spr "$TMPD/term_bin" \
    "term_line fixture emit failed" "term_line fixture link failed"
  want=$'Line ok\nErr\nErr\nErr\nLine \xc3\xa9\nLine last\neof\nend'
  got=$(printf 'ok\r\n\xff\nbad\xff\na\0b\n\xc3\xa9\nlast' | "$TMPD/term_bin" string)
  if [[ "$got" != "$want" ]]; then
    echo "argv-smoke: term_read_line - expected:" >&2; echo "$want" >&2; echo "got:" >&2; echo "$got" >&2
    exit 1
  fi
  want=$'Bytes 2\nBytes 1\nBytes 4\nBytes 3\nBytes 2\nBytes 4\neof\nend'
  got=$(printf 'ok\r\n\xff\nbad\xff\na\0b\n\xc3\xa9\nlast' | "$TMPD/term_bin" bytes)
  if [[ "$got" != "$want" ]]; then
    echo "argv-smoke: term_read_line_bytes - expected:" >&2; echo "$want" >&2; echo "got:" >&2; echo "$got" >&2
    exit 1
  fi
  got=$("$TMPD/term_bin" string < /dev/null)
  if [[ "$got" != $'eof\nend' ]]; then
    echo "argv-smoke: term_read_line at EOF: got '$got'" >&2; exit 1
  fi
  # stdin_read_bytes keeps NUL and non-UTF-8 bytes: 5 bytes in, 5 out, then EOF.
  build_fixture tests/argv_smoke/stdin_nul.spr "$TMPD/stdin_bin" \
    "stdin_nul fixture emit failed" "stdin_nul fixture link failed"
  want=$'5: 97 0 98 255 99 \neof'
  got=$(printf 'a\0b\xffc' | "$TMPD/stdin_bin")
  if [[ "$got" != "$want" ]]; then
    echo "argv-smoke: stdin_read_bytes - expected:" >&2; echo "$want" >&2; echo "got:" >&2; echo "$got" >&2
    exit 1
  fi
  # fs.read_text("-") reads a file called `-`; it does not read stdin. stdin carries `S` in both
  # arms, so output `S` means stdin was read.
  build_fixture tests/argv_smoke/fs_read_dash.spr "$TMPD/dash_bin" \
    "fs_read_dash fixture emit failed" "fs_read_dash fixture link failed"
  mkdir "$TMPD/with_dash" "$TMPD/no_dash"
  printf 'F' > "$TMPD/with_dash/-"
  # stdin comes from a file, not a pipe: the fixture never reads it, and a writer on a pipe that
  # closes early dies of SIGPIPE, which `pipefail` reports as 141.
  printf 'S' > "$TMPD/stdin_S"
  got=$(cd "$TMPD/with_dash" && "$TMPD/dash_bin" < "$TMPD/stdin_S")
  if [[ "$got" != "Ok F" ]]; then
    echo "argv-smoke: fs.read_text(\"-\") with a file named - - expected 'Ok F', got '$got'" >&2; exit 1
  fi
  # perl alarm is the portable timeout (macOS lacks `timeout`); it bounds a run that waits on stdin.
  got=$(cd "$TMPD/no_dash" && perl -e 'alarm 5; exec @ARGV' "$TMPD/dash_bin" < "$TMPD/stdin_S")
  if [[ "$got" != *"Err"*"No such file"* ]]; then
    echo "argv-smoke: fs.read_text(\"-\") with no file named - - expected an Err, got '$got'" >&2; exit 1
  fi
  # read_stdin_bytes: an exact round trip, with CR, NUL and no trailing newline. Decimal
  # bytes are 97 13 10 98 0 99. An empty stdin (/dev/null, not pollable) is Ok with no bytes.
  build_fixture tests/argv_smoke/stdin_all.spr "$TMPD/all_bin" \
    "stdin_all fixture emit failed" "stdin_all fixture link failed"
  got=$(printf 'a\r\nb\0c' | "$TMPD/all_bin" bytes)
  if [[ "$got" != "Ok 97 13 10 98 0 99 " ]]; then
    echo "argv-smoke: read_stdin_bytes - expected 'Ok 97 13 10 98 0 99 ', got '$got'" >&2; exit 1
  fi
  got=$("$TMPD/all_bin" bytes < /dev/null)
  if [[ "$got" != "Ok " ]]; then
    echo "argv-smoke: read_stdin_bytes on /dev/null - expected 'Ok ', got '$got'" >&2; exit 1
  fi
  # read_stdin_text: text comes back whole; input that is not UTF-8 is an Err.
  got=$(printf 'h\xc3\xa9llo' | "$TMPD/all_bin" text)
  if [[ "$got" != $'Ok h\xc3\xa9llo' ]]; then
    echo "argv-smoke: read_stdin_text - expected 'Ok h\xc3\xa9llo', got '$got'" >&2; exit 1
  fi
  got=$(printf '\xff' | "$TMPD/all_bin" text)
  if [[ "$got" != Err* ]]; then
    echo "argv-smoke: read_stdin_text on non-UTF-8 - expected an Err, got '$got'" >&2; exit 1
  fi
  echo "==> argv-smoke ✓"

# DoD #10 — APPROVED_BUILTINS guard.  runtime/APPROVED_BUILTINS must list exactly the runtime
# functions Sprout can call: an `extern fn`, or a `declare` in the compiler's IR header, that a
# runtime object defines.  Per AGENTS.md "Builtin vs Stdlib" rules 4-6.
# docs/string-header-invariant-v0.md §7 step 6.
[group('smoke')]
check-approved-builtins: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_approved_ir_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" tests/smoke_shapes/01_noparam.spr > "$TMPD/header.ll"
  # A module with a `c_callback` declares `sprout_callback_foreign_thread` itself, so a second IR joins
  # the first: the allowlist is checked against the declares of both.
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" tests/smoke_shapes/16_c_callback.spr >> "$TMPD/header.ll"
  # The same for a module with a C value handle, which declares the four `sprout_chandle_*` symbols.
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" tests/smoke_shapes/17_c_handle.spr >> "$TMPD/header.ll"
  # And with a C listener, which declares `sprout_listener_open`, `post` and `take`.
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" tests/smoke_shapes/18_c_listener.spr >> "$TMPD/header.ll"
  # And with a C closure slot, which declares the same runtime symbols a callback does.
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" tests/smoke_shapes/19_c_closure.spr >> "$TMPD/header.ll"
  ./scripts/check_approved_builtins.sh --allowlist runtime/APPROVED_BUILTINS --ir "$TMPD/header.ll" \
    --extern-root stdlib --extern-root tests --extern-root examples --extern-root ide --extern-root webhooks \
    --exclude tests/approved_builtins -- {{runtime_src}}

# check_approved_builtins.sh against tests/approved_builtins/ fixtures.
[group('smoke')]
test-approved-builtins:
  bash scripts/test_approved_builtins.sh

# One C symbol, one `extern fn` declaration.  Externs are invisible to the
# module system (bundler.sprout:597) and the LLVM `declare` is deduped by name
# (ir_lowering.sprout:585), so a symbol declared twice with different parameter
# orders typechecks and silently resolves to whichever copy a call site sees.
# `regex_replace_all_literal` shipped that way; this gate is why it cannot again.
[group('smoke')]
check-extern-signatures:
  ./scripts/check_extern_signatures.sh

# check_extern_signatures.sh against throwaway fixture roots.
[group('smoke')]
test-check-extern-signatures:
  bash scripts/test_check_extern_signatures.sh

# AGENTS.md "Backlog Discipline" rules 1 and 2: BACKLOG.md wraps at 100 columns,
# no entry exceeds 10 lines, and a landed entry is deleted rather than ticked.
# The column check is what makes the line budget mean anything — without it one
# line can hold a paragraph and the entry limit measures editor width.
[group('smoke')]
backlog-shape:
  #!/usr/bin/env bash
  set -euo pipefail
  ./scripts/backlog_shape.sh

# AGENTS.md "Docs & Spec" #6: cite runtime C code by identifier, not line number.
# The runtime only grows, so a line number decays in one direction; when this gate
# landed 15 of the 25 checkable refs were already wrong by 14-75 lines. An
# identifier survives every insertion above it and is greppable.
[group('smoke')]
runtime-line-refs:
  ./scripts/runtime_line_refs.sh

# No compiler string literal names an unexported prelude fn/let (spec-v0 §3.1).
prelude-private-names:
  ./scripts/prelude_private_names.sh

# Every top-level stdlib module has a `## stdlib.<name>` section in docs/stdlib-reference.md.
# The not-yet-documented ones are listed in the script, and that list can only shrink.
[group('smoke')]
stdlib-reference:
  ./scripts/stdlib_reference_gate.sh

# The gates that read prose. CI's docs job runs this on a docs-only change, when every other
# job is skipped; otherwise ci-fast-gates runs each one.
[group('smoke')]
docs-gates: backlog-shape runtime-line-refs stdlib-reference

# docs/string-header-invariant-v0.md §4.3, rule 1: the runtime converts a pointer to an
# integer, or an address to a signed 64-bit integer, only inside sprout_str_word/sprout_ptr_word,
# or the runtime/ADDRESS_CASTS functions. Reads clang's AST, so it sees the host platform's
# #ifdef branches only (docs/gates.md). This recipe never passes --scan-cache. CI and `gate` run
# the check through test-runtime-word-casts, whose case (a) is it on the real tree.
[group('smoke')]
runtime-word-casts:
  python3 -I scripts/runtime_word_casts.py clang runtime runtime/ADDRESS_CASTS

# Case (a) is runtime-word-casts on the real runtime/; the others plant one defect at a time in
# copies of it.
[group('smoke')]
test-runtime-word-casts:
  bash scripts/test_runtime_word_casts.sh

# Every descriptor the runtime creates is close-on-exec: no raw socket/accept/pipe/open/fopen/opendir
# call in runtime/*.c outside the cloexec_* wrappers (docs/gates.md §Close-on-exec).
[group('smoke')]
cloexec-gate:
  bash scripts/cloexec_gate.sh

# cloexec_gate.sh against copies of runtime/ with one raw call planted at a time, and lookalikes.
[group('smoke')]
test-cloexec-gate:
  bash scripts/test_cloexec_gate.sh

# The check-B rule of spec-corpus-check against small hand-written IR: what it accepts and what it
# rejects (docs/gates.md §Specialisation).
[group('test')]
test-spec-corpus-rule:
  bash scripts/test_spec_corpus_rule.sh

# runtime/*.c under -Wall -Wextra; -Werror only on the clang major CI pins (docs/gates.md
# §Runtime warnings).
[group('smoke')]
runtime-warnings:
  bash scripts/check_runtime_warnings.sh

# check_runtime_warnings.sh against fixtures (-Werror on the pinned major only), then on the real
# runtime/.
[group('smoke')]
test-runtime-warnings:
  bash scripts/test_check_runtime_warnings.sh

# Every Ubuntu `runs-on` in ci.yml must equal the linux-smoke image's FROM version
# (docs/gates.md §`just linux-smoke`).
[group('smoke')]
ci-image-pin:
  bash scripts/check_ci_image_pin.sh

# check_ci_image_pin.sh against fixtures, then on the real tree (docs/gates.md §`just linux-smoke`).
[group('smoke')]
test-ci-image-pin:
  bash scripts/test_check_ci_image_pin.sh

# gc_safety_check.sh against fixtures: braces in literals and comments must not hide a later
# function, and brace drift must fail with exit 2 (docs/gates.md §GC safety linter).
[group('smoke')]
test-gc-safety-check:
  bash scripts/test_gc_safety_check.sh

# DoD #10 — example canary RUN.  The canary set must compile AND run to
# completion without crashing.  `just compile-examples-stage1` only covers
# compile; this recipe adds the runtime check.
[group('smoke')]
run-example-canary: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_canary_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "run-example-canary: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  failed=0
  for f in examples/tuples.sprout examples/factorial.sprout examples/maybe_map.sprout examples/typeclass_collections_demo.sprout examples/fizzbuzz.sprout; do
    [ -f "$f" ] || { echo "run-example-canary: missing $f" >&2; failed=$((failed + 1)); continue; }
    name=$(basename "$f" .sprout)
    ll="$TMPD/$name.ll"
    bin="$TMPD/$name.bin"
    if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$f" > "$ll" 2>"$TMPD/err"; then
      echo "run-example-canary: emit-IR failed for $f" >&2; cat "$TMPD/err" >&2
      failed=$((failed + 1)); continue
    fi
    if ! clang "$ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$bin" 2>"$TMPD/err"; then
      echo "run-example-canary: link failed for $f" >&2; cat "$TMPD/err" >&2
      failed=$((failed + 1)); continue
    fi
    if ! "$bin" > /dev/null 2>"$TMPD/err"; then
      echo "run-example-canary: $f crashed at runtime (exit $?)" >&2; cat "$TMPD/err" >&2
      failed=$((failed + 1))
    fi
  done
  if (( failed > 0 )); then
    echo "run-example-canary: $failed canary(s) failed" >&2; exit 1
  fi
  echo "==> run-example-canary ✓"

# Stack-overflow diagnostic regression (CI gate). A deeply (non-tail) recursive
# program overflows the native stack; the runtime must catch it on its alternate
# signal stack and panic cleanly ("stack overflow" + a backtrace) instead of
# dying with a bare, silent SIGSEGV. -rdynamic (Linux only) makes the backtrace
# frames named rather than bare addresses; macOS symbolises from the symbol table.
[group('smoke')]
stack-overflow-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_sov_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  FIXTURE=tests/stack_overflow_smoke/deep_recursion.spr
  RDYN=""; [ "$(uname)" != "Darwin" ] && RDYN="-rdynamic"
  if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIXTURE" > "$TMPD/out.ll" 2>"$TMPD/emit.err"; then
    echo "stack-overflow-smoke: emit-IR failed" >&2; cat "$TMPD/emit.err" >&2; exit 1
  fi
  if ! clang "$TMPD/out.ll" {{runtime_src}} -O2 $RDYN {{clang_extra}} -o "$TMPD/bin" 2>"$TMPD/link.err"; then
    echo "stack-overflow-smoke: link failed" >&2; cat "$TMPD/link.err" >&2; exit 1
  fi
  set +e
  "$TMPD/bin" > "$TMPD/run.out" 2>"$TMPD/run.err"
  ec=$?
  set -e
  if [ "$ec" -eq 0 ]; then
    echo "stack-overflow-smoke: fixture did NOT overflow (exit 0) — the optimizer likely folded the recursion; make it deeper/less foldable" >&2
    exit 1
  fi
  if ! grep -q "stack overflow" "$TMPD/run.err"; then
    echo "stack-overflow-smoke: overflow was not reported cleanly (exit $ec); expected 'stack overflow' on stderr" >&2
    echo "  (runtime crash handler likely missing the sigaltstack/SA_ONSTACK path — see sprout_install_crash_handlers)" >&2
    echo "--- stderr was ---" >&2; cat "$TMPD/run.err" >&2
    exit 1
  fi
  echo "==> stack-overflow-smoke ✓ (clean panic, exit $ec)"
  # Green task stacks carry a guard page, and the crash handler names a fault in it.
  # Without the guard the recursion writes into neighbouring memory: no clean message.
  FIXTURE=tests/stack_overflow_smoke/task_deep_recursion.spr
  if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIXTURE" > "$TMPD/task.ll" 2>"$TMPD/emit.err"; then
    echo "stack-overflow-smoke: task fixture emit-IR failed" >&2; cat "$TMPD/emit.err" >&2; exit 1
  fi
  if ! clang "$TMPD/task.ll" {{runtime_src}} -O2 $RDYN {{clang_extra}} -o "$TMPD/task_bin" 2>"$TMPD/link.err"; then
    echo "stack-overflow-smoke: task fixture link failed" >&2; cat "$TMPD/link.err" >&2; exit 1
  fi
  set +e
  "$TMPD/task_bin" > "$TMPD/task.out" 2>"$TMPD/task.err"
  ec=$?
  set -e
  if [ "$ec" -eq 0 ]; then
    echo "stack-overflow-smoke: task fixture did NOT overflow (exit 0)" >&2
    exit 1
  fi
  if grep -q "RESULT" "$TMPD/task.out"; then
    echo "stack-overflow-smoke: task fixture ran past its stack (RESULT printed)" >&2
    exit 1
  fi
  if ! grep -q "stack overflow in a green task" "$TMPD/task.err"; then
    echo "stack-overflow-smoke: green-task overflow was not reported (exit $ec); expected 'stack overflow in a green task' on stderr" >&2
    echo "  (green stack guard page missing, or sprout_sched_fault_in_guard not consulted by sprout_crash_handler)" >&2
    echo "--- stderr was ---" >&2; cat "$TMPD/task.err" >&2
    exit 1
  fi
  echo "==> stack-overflow-smoke ✓ (green-task overflow reported, exit $ec)"

# Stdout-flush-on-abnormal-exit regression (CI gate). A program prints a sentinel
# line, THEN overflows the native stack (SIGSEGV -> crash handler -> `_exit`,
# which bypasses stdio flushing). With stdout captured to a FILE it is fully
# buffered by libc, so without the startup `setvbuf(stdout, _IOLBF)` the sentinel
# is discarded on `_exit` and lost. The gate asserts the pre-crash line survives.
# RED signal (fix missing/reverted): the sentinel is absent from captured stdout.
[group('smoke')]
flush-on-crash-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  TMPD=$(mktemp -d /tmp/sprout_flush_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  FIXTURE=tests/stack_overflow_smoke/print_then_overflow.spr
  RDYN=""; [ "$(uname)" != "Darwin" ] && RDYN="-rdynamic"
  if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIXTURE" > "$TMPD/out.ll" 2>"$TMPD/emit.err"; then
    echo "flush-on-crash-smoke: emit-IR failed" >&2; cat "$TMPD/emit.err" >&2; exit 1
  fi
  if ! clang "$TMPD/out.ll" {{runtime_src}} -O2 $RDYN {{clang_extra}} -o "$TMPD/bin" 2>"$TMPD/link.err"; then
    echo "flush-on-crash-smoke: link failed" >&2; cat "$TMPD/link.err" >&2; exit 1
  fi
  # stdout -> a regular file so libc fully buffers it (the case where the bug bites).
  set +e
  "$TMPD/bin" > "$TMPD/run.out" 2>"$TMPD/run.err"
  ec=$?
  set -e
  if [ "$ec" -eq 0 ]; then
    echo "flush-on-crash-smoke: fixture did NOT crash (exit 0) — recursion folded; make it deeper" >&2
    exit 1
  fi
  if ! grep -q "SENTINEL_BEFORE_CRASH" "$TMPD/run.out"; then
    echo "flush-on-crash-smoke: pre-crash stdout was LOST (buffered output discarded on _exit)" >&2
    echo "  -> startup setvbuf(stdout, _IOLBF) missing or reverted; see sprout_set_argv" >&2
    exit 1
  fi
  echo "==> flush-on-crash-smoke ✓ (pre-crash stdout survived a crash, exit $ec)"

# (The former `task-guard-smoke` recipe was retired at L0.3: both guards it tested
# became obsolete — nested scopes are now supported, and under the top-level pump
# task-0 is a materialized task so `task_yield` from main is a legal no-op rather
# than an error. See docs/concurrency-layer0-io-park-design.md.)

# L0.3 I/O-parking smoke (CI gate). Two green tasks share a loopback pair: `reader`
# calls tcp_read before data exists, `writer` then sends. With I/O parking the
# reader suspends on EAGAIN, the scheduler runs the writer, and the read is woken —
# the program COMPLETES printing the interleaved order. With a blocking baseline it
# would DEADLOCK (reader freezes the thread), so the RED signal is a hang, caught by
# a timeout. Also run under SPROUT_GC_STRESS=1: a value held across the park must
# survive a collection driven by the sibling. Needs kqueue (macOS) / epoll (Linux)
# — the epoll backend is only exercised on the Linux CI runner.
[group('smoke')]
task-io-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_taskio_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  # Compile the runtime once; each of the ~44 fixtures links the objects.
  mkdir -p "$TMPD/rt"
  for src in {{runtime_src}}; do
    clang -c "$src" -O2 -o "$TMPD/rt/$(basename "$src" .c).o" 2>"$TMPD/rt.err" \
      || { echo "task-io-smoke: runtime compile failed ($src)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  build() {  # $1 = fixture -> $TMPD/bin
    # --package-root: fixtures share their bind helpers through testsupport.listen.
    if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$1" > "$TMPD/out.ll" 2>"$TMPD/emit.err"; then
      echo "task-io-smoke: emit-IR failed for $1" >&2; cat "$TMPD/emit.err" >&2; exit 1
    fi
    if ! clang "$TMPD/out.ll" "$TMPD/rt"/*.o -O2 {{clang_extra}} -o "$TMPD/bin" 2>"$TMPD/link.err"; then
      echo "task-io-smoke: link failed for $1" >&2; cat "$TMPD/link.err" >&2; exit 1
    fi
  }
  check_markers() {  # $1 = label, then markers that must each be a whole line of the last run
    local label="$1"; shift
    for m in "$@"; do
      grep -qx "$m" "$TMPD/run.out" || { echo "task-io-smoke [$label]: missing $m" >&2; cat "$TMPD/run.out" >&2; exit 1; }
    done
  }
  check_out() {  # $1 = label, $2 = required substring
    if ! grep -q "$2" "$TMPD/run.out"; then
      echo "task-io-smoke [$1]: missing expected output '$2'" >&2
      cat "$TMPD/run.out" >&2; exit 1
    fi
    # A fixture names a failed check inside its MISMATCH line, so the marker alone matches a failure.
    if grep -q '^MISMATCH' "$TMPD/run.out"; then
      echo "task-io-smoke [$1]: a check failed" >&2
      cat "$TMPD/run.out" >&2; exit 1
    fi
  }
  run_once() {  # $1 = label, $2 = required substring; env (e.g. SPROUT_GC_STRESS) from caller
    local label="$1" want="$2"
    set +e
    # perl alarm = portable timeout (macOS lacks `timeout`); a HANG -> non-zero exit.
    perl -e 'alarm 15; exec @ARGV' "$TMPD/bin" > "$TMPD/run.out" 2>"$TMPD/run.err"
    local ec=$?
    set -e
    if [ "$ec" -ne 0 ]; then
      echo "task-io-smoke [$label]: did not complete (exit $ec) — likely a HANG (parking broken)" >&2
      echo "--- stdout ---" >&2; cat "$TMPD/run.out" >&2; echo "--- stderr ---" >&2; cat "$TMPD/run.err" >&2
      exit 1
    fi
    check_out "$label" "$want"
  }
  run_stdin() {  # $1 = label, $2 = required substring, $3 = stdin spec
    # run_once inherits whatever stdin the caller had, which is exactly what a stdin
    # fixture cannot do. The spec selects the source:
    #   delay:<secs>:<payload>  a PIPE, silent for <secs>, then <payload>
    #   silent:<secs>           a PIPE held open for <secs> that never writes
    #   devnull                 /dev/null — a character device, so the register path
    #                           kqueue refuses; immediate EOF
    local label="$1" want="$2" spec="$3"
    set +e
    case "$spec" in
      devnull)
        perl -e 'alarm 15; exec @ARGV' "$TMPD/bin" < /dev/null > "$TMPD/run.out" 2>"$TMPD/run.err"
        ;;
      silent:*)
        # Writes NOTHING. A fixture that outlives its own reads (anything asserting
        # what happens AFTER a cancel) finishes before the writer would, and a write
        # into the closed pipe would take SIGPIPE — which `pipefail` then reports as
        # the pipeline's status, failing the gate on a run whose output was correct.
        ( sleep "${spec#silent:}" ) \
          | perl -e 'alarm 15; exec @ARGV' "$TMPD/bin" > "$TMPD/run.out" 2>"$TMPD/run.err"
        ;;
      delay:*)
        local rest="${spec#delay:}"
        local delay="${rest%%:*}"
        local payload="${rest#*:}"
        # The trailing sleep keeps the write end open past the payload, so a reader
        # that is still parked sees data rather than EOF.
        ( sleep "$delay"; printf '%s' "$payload"; sleep 0.2 ) \
          | perl -e 'alarm 15; exec @ARGV' "$TMPD/bin" > "$TMPD/run.out" 2>"$TMPD/run.err"
        ;;
      *)
        echo "task-io-smoke [$label]: bad stdin spec '$spec'" >&2; exit 1
        ;;
    esac
    local ec=$?
    set -e
    if [ "$ec" -ne 0 ]; then
      echo "task-io-smoke [$label]: did not complete (exit $ec) — likely a HANG (stdin parking broken)" >&2
      echo "--- stdout ---" >&2; cat "$TMPD/run.out" >&2; echo "--- stderr ---" >&2; cat "$TMPD/run.err" >&2
      exit 1
    fi
    check_out "$label" "$want"
  }
  # (1) minimal read-park: reader parks, sibling write wakes it (assert interleaved order).
  build tests/task_io_smoke/concurrent_read.spr
  run_once "read-park" "reader got ping"
  if ! awk '/writer sent/{w=NR} /reader got ping/{if(w && NR>w) ok=1} END{exit !ok}' "$TMPD/run.out"; then
    echo "task-io-smoke: wrong order (writer should precede the woken reader)" >&2
    cat "$TMPD/run.out" >&2; exit 1
  fi
  SPROUT_GC_STRESS=1 run_once "read-park/stress" "reader got ping"
  # (2) accept-park + poller RE-ARM (park->wake->park again on one fd) + write side.
  # Reaching "round2" proves the second read-park on the same fd was re-armed.
  build tests/task_io_smoke/echo_roundtrip.spr
  run_once "rearm" "client round2 ack2"
  SPROUT_GC_STRESS=1 run_once "rearm/stress" "client round2 ack2"
  # (2b) http_server concurrency: serve_n spawns a per-connection green task, so a slow
  # first connection must not block a second. client1 (accepted first, via a `ready`
  # channel that orders the connects) sends a PARTIAL request then sleeps; client2 sends
  # a FULL request and must be served FIRST. Concurrent -> [client2, client1]; the old
  # serial handle-inline loop -> [client1, client2]. Both TERMINATE, so a wrong order
  # (not a hang) is the RED, asserted with the awk order idiom.
  build tests/task_io_smoke/http_concurrent_serve.spr
  run_once "http-serve" "client1 served"
  if ! awk '/client2 served/{w=NR} /client1 served/{if(w && NR>w) ok=1} END{exit !ok}' "$TMPD/run.out"; then
    echo "task-io-smoke: http_server serialized (client2 should be served before the slow client1)" >&2
    cat "$TMPD/run.out" >&2; exit 1
  fi
  SPROUT_GC_STRESS=1 run_once "http-serve/stress" "client1 served"
  # (2c) http_server unbounded serve: `serve` (no connection count) keeps accepting past
  # any small bound. One client opens THREE sequential connections; all must be answered
  # (asserted on "req3 ok"). A bounded mis-impl (serve_n(port,1)) closes the listener after
  # the first, so req2/req3 fail. serve never returns, so the owner force-drops it with
  # scope_cancel once the client signals done; reaching "done" proves the drop released the
  # join (a broken drop HANGS -> alarm fires).
  build tests/task_io_smoke/http_serve_forever.spr
  run_once "http-serve-forever" "req3 ok"
  if ! grep -q "done" "$TMPD/run.out"; then
    echo "task-io-smoke: unbounded serve did not shut down (scope_cancel drop of parked serve failed)" >&2
    cat "$TMPD/run.out" >&2; exit 1
  fi
  SPROUT_GC_STRESS=1 run_once "http-serve-forever/stress" "req3 ok"
  # (2d) http_server connection-error isolation (C1): a per-connection handler whose socket write
  # FAILS (the client closed early, so the ~512 KiB response resets the peer) must drop only that
  # connection, not exit(1) the whole process. The server uses the recoverable tcp_read_avail/
  # tcp_write_string, so the crashing connection's write returns an Err the handler swallows; the
  # good client is still served and the scope joins. Reaching "done" proves the process survived —
  # the fatal tcp_read/tcp_write it replaced aborted here (RED = non-zero exit, no "done").
  build tests/task_io_smoke/http_conn_error_survives.spr
  run_once "http-conn-error" "done"
  SPROUT_GC_STRESS=1 run_once "http-conn-error/stress" "done"
  # (2e) tcp_read_some argument validation: an unallocated handle returns Err(TcpInvalidHandle) and a
  # non-positive max_bytes returns an Err too — never an abort. Deterministic (no socket timing).
  # Reaching "done" proves both Err branches; a regression to the fatal tcp_read behaviour exits
  # non-zero before printing it.
  build tests/task_io_smoke/tcp_read_some_bad_args.spr
  run_once "tcp-read-some-bad-args" "done"
  # (3) I/O-drop cancellation (L0.5): scope_cancel force-drops tasks parked in the
  # poller (both task_fork and task_spawn) so __scope_join returns instead of blocking
  # the pump forever. Reaching "done" proves the drop; a broken drop HANGS (alarm fires).
  build tests/task_io_smoke/cancel_io_drop.spr
  run_once "cancel-io-drop" "done"
  SPROUT_GC_STRESS=1 run_once "cancel-io-drop/stress" "done"
  # (4) await-a-dropped-task guard (L0.5): awaiting a task that scope_cancel dropped must
  # LOUD-FAIL, not hang. run_expect_fail asserts a non-zero exit AND the guard message
  # (a HANG would trip the alarm -> also non-zero, so we additionally require the message).
  run_expect_fail() {  # $1 = label, $2 = required stderr substring
    local label="$1" want="$2"
    set +e
    perl -e 'alarm 15; exec @ARGV' "$TMPD/bin" > "$TMPD/run.out" 2>"$TMPD/run.err"
    local ec=$?
    set -e
    if [ "$ec" -eq 0 ]; then
      echo "task-io-smoke [$label]: expected a loud-fail abort, but exited 0" >&2
      cat "$TMPD/run.out" >&2; exit 1
    fi
    if ! grep -q "$want" "$TMPD/run.err"; then
      echo "task-io-smoke [$label]: exited $ec but stderr lacked '$want' (a HANG, not the guard?)" >&2
      echo "--- stderr ---" >&2; cat "$TMPD/run.err" >&2; exit 1
    fi
  }
  build tests/task_io_smoke/await_dropped_fails.spr
  run_expect_fail "await-dropped" "dropped by scope_cancel"
  # (5) task_sleep fired-timer drop (L0.6): a sleeper whose timer fired kernel-side while
  # the owner ran must be safely force-dropped (poll_remove_timer discards the stale event)
  # so a later poll_wait cannot resume a freed task. Reaching "done" proves it; a leaked
  # stale token corrupts (verified by a no-op-remove_timer ASan negative control).
  build tests/task_io_smoke/cancel_timer_drop.spr
  run_once "timer-drop" "done"
  SPROUT_GC_STRESS=1 run_once "timer-drop/stress" "done"
  # (6) with_timeout I/O-drop (L0.7): a body parked on tcp_accept must be FORCE-DROPPED when its
  # deadline fires (poll_remove(fd) + reclaim roots+stack), so __scope_join returns instead of
  # blocking the pump forever. Reaching "done" proves the fd-park drop; a broken drop HANGS.
  build tests/task_io_smoke/timeout_io_drop.spr
  run_once "timeout-io-drop" "done"
  SPROUT_GC_STRESS=1 run_once "timeout-io-drop/stress" "done"
  # (6b) with_timeout lends a borrowed TcpConnection to its `local` body (docs/local-closures-v0.md):
  # the read parks, the deadline force-drops it, and the caller still owns and closes the connection.
  build tests/task_io_smoke/timeout_lend_conn.spr
  run_once "timeout-lend-conn" "lent-read-expired"
  SPROUT_GC_STRESS=1 run_once "timeout-lend-conn/stress" "lent-read-expired"
  # (7) with_timeout MVP boundary (L0.7): timing out a body blocked in a NESTED with_scope join
  # must LOUD-FAIL (the tree-cancel cascade is deferred), not hang or orphan the inner scope.
  build tests/task_io_smoke/timeout_nested_loudfail.spr
  run_expect_fail "timeout-nested-loudfail" "nested scope/await"
  # (8) channel-drop cancellation (L0.8): scope_cancel force-drops tasks parked in chan_recv on
  # an empty channel (both task_fork and task_spawn), so __scope_join returns instead of the pump
  # deadlock-panicking. Reaching "done" proves the drop; a broken drop panics/hangs (non-zero).
  build tests/task_io_smoke/cancel_chan_drop.spr
  run_once "cancel-chan-drop" "done"
  SPROUT_GC_STRESS=1 run_once "cancel-chan-drop/stress" "done"
  # (9) with_timeout over a channel recv (L0.8): a body parked in chan_recv must be force-dropped
  # when the deadline fires (__await_deadline PARK_CHAN classification), so with_timeout returns
  # Expired and the scope joins. Reaching "done" proves it; a broken drop panics/hangs.
  build tests/task_io_smoke/timeout_chan_drop.spr
  run_once "timeout-chan-drop" "done"
  SPROUT_GC_STRESS=1 run_once "timeout-chan-drop/stress" "done"
  # (10) rendezvous send-park drop (L0.10): scope_cancel force-drops a task parked in chan_send on
  # a cap-0 channel nobody receives from (both fork + spawn). The buffered fixtures only drop RECV-
  # parked tasks, so this covers the send_waiters force-drop path. "done" proves it; broken = panic.
  build tests/task_io_smoke/cancel_rendezvous_send_drop.spr
  run_once "rendezvous-send-drop" "done"
  SPROUT_GC_STRESS=1 run_once "rendezvous-send-drop/stress" "done"
  # (11) channel close guard (L0.9): sending into a CLOSED channel must LOUD-FAIL (send-after-close
  # is a program bug; Sprout has no recovery, so it aborts rather than dropping the value silently).
  build tests/task_io_smoke/send_on_closed_fails.spr
  run_expect_fail "send-on-closed" "send on closed channel"
  # (12) double-close guard (L0.9): closing an ALREADY-CLOSED channel must LOUD-FAIL (Go panics on
  # double-close — a synchronization bug), not silently no-op.
  build tests/task_io_smoke/double_close_fails.spr
  run_expect_fail "double-close" "channel already closed"
  # (13) send-PARKED-then-close guard (L0.9): a sender parked on a FULL channel that is then closed
  # must abort on resume (the post-park check, distinct from #11's send-entry check), not return.
  build tests/task_io_smoke/send_parked_close_fails.spr
  run_expect_fail "send-parked-close" "send on closed channel"
  # (15b) stale-handle guards: a Scope or Chan handle used after its scope joined must LOUD-FAIL
  # with a named message, not touch the freed record. The capture case reaches the stale channel
  # through a task of an outer scope, which no result type shows.
  build tests/task_io_smoke/scope_escape_chan_fails.spr
  run_expect_fail "scope-escape-chan" "channel used after its scope closed"
  build tests/task_io_smoke/scope_escape_scope_fails.spr
  run_expect_fail "scope-escape-scope" "scope used after it closed"
  build tests/task_io_smoke/scope_escape_capture_fails.spr
  run_expect_fail "scope-escape-capture" "channel used after its scope closed"
  build tests/task_io_smoke/scope_escape_task_fails.spr
  run_expect_fail "scope-escape-task" "task used after its scope closed"
  # A handle of the wrong kind, or one never issued, is rejected by kind and range.
  build tests/task_io_smoke/invalid_handle_kind_fails.spr
  run_expect_fail "invalid-handle-kind" "invalid channel handle"
  build tests/task_io_smoke/invalid_handle_stale_kind_fails.spr
  run_expect_fail "invalid-handle-stale-kind" "invalid channel handle"
  build tests/task_io_smoke/invalid_handle_never_issued_fails.spr
  run_expect_fail "invalid-handle-never-issued" "invalid channel handle"
  # A join must not free a channel a task outside the scope is still parked on.
  build tests/task_io_smoke/scope_join_foreign_waiter_fails.spr
  run_expect_fail "scope-join-foreign-waiter" "a task outside the scope is parked on its channel"
  # (16) select cancel-drop (L0.11): scope_cancel force-drops a task parked in chan_select, unlinking
  # it from EVERY channel it listed (both fork + spawn, each on two channels). "done" proves the
  # multi-channel unlink; a broken single-channel unlink double-frees (ASan-verified negative control).
  build tests/task_io_smoke/cancel_select_drop.spr
  run_once "select-cancel-drop" "done"
  SPROUT_GC_STRESS=1 run_once "select-cancel-drop/stress" "done"
  # (17) with_timeout over chan_select (L0.11): a select-parked body is force-dropped when its deadline
  # fires (__await_deadline PARK_SELECT classification), so with_timeout returns Expired and joins.
  build tests/task_io_smoke/timeout_select_drop.spr
  run_once "select-timeout-drop" "done"
  SPROUT_GC_STRESS=1 run_once "select-timeout-drop/stress" "done"
  # (18) connect-park (L0.3 regression): `tcp_connect` must park on an in-flight connect rather than
  # blocking the OS thread, so a `with_timeout` deadline can fire and force-drop it — and that drop
  # must CLOSE the in-flight socket (it is not in the handle table, so nothing else ever will).
  # Run under a 64-descriptor cap: that is what gives the no-leak half of the fixture teeth, since
  # a leak then exhausts the table mid-loop and connect reports "Too many open files" (verified as a
  # negative control by disabling the close). Unfixed, the blocking connect burns ~7.5 s of frozen
  # scheduler per attempt on macOS and minutes on Linux — RED as a missing marker or as a hang.
  build tests/task_io_smoke/connect_park.spr
  ( ulimit -n 64; run_once "connect-park" "connect-park-ok" )
  ( ulimit -n 64; SPROUT_GC_STRESS=1 run_once "connect-park/stress" "connect-park-ok" )
  # (18a) proc_run-fds: a child started by proc_run holds no more descriptors with a listener, a
  # client and an accepted socket open than without them (every runtime descriptor is close-on-exec).
  build tests/task_io_smoke/proc_run_fds.spr
  run_once "proc-run-fds" "proc-run-fds-ok"
  # (18a2) proc_run parks: while a child runs, a sibling task's timers keep firing (ten 50 ms sleeps
  # finish near 500 ms, not after the 1 s child). RED against the blocking proc_run: it freezes the
  # scheduler thread in poll/waitpid, so the sibling finishes after the child.
  build tests/task_io_smoke/proc_run_parks.spr
  run_once "proc-run-parks" "scheduler stayed live"
  check_markers "proc-run-parks" "child done"
  # (18a3) proc_run cancel: with_timeout force-drops a task parked in proc_run; the park hook kills
  # the child and every descriptor is released. 40 cancels under a 64-descriptor cap give the leak
  # check teeth; the child's pid must be gone afterwards. RED against the blocking proc_run: with_timeout
  # cannot cancel a call that never parks, so the first `sleep 30` outlives the 15 s alarm.
  build tests/task_io_smoke/proc_run_cancel_drop.spr
  ( ulimit -n 64; run_once "proc-run-cancel" "proc-cancel-ok" )
  check_markers "proc-run-cancel" child-dead done
  ( ulimit -n 64; SPROUT_GC_STRESS=1 run_once "proc-run-cancel/stress" "proc-cancel-ok" )
  # (18b) listen-backlog: a listener that never accepts must queue 100 connects. The backlog was 16,
  # so connect #17 was dropped and waited out a ~1 s SYN retransmit — behind nginx, the p99 tail.
  build tests/task_io_smoke/listen_backlog.spr
  run_once "listen-backlog" "listen-backlog-ok"
  # (18c) accept fairness: with 40 connections queued, `tcp_accept` parks after ACCEPT_FAIR_STREAK
  # calls in a row that did not park (docs/http-connection-cap-v0.md) so a task spawned beside the
  # accept loop runs. RED: it ran after all 40 (recorded 40).
  build tests/task_io_smoke/accept_fairness.spr
  run_once "accept-fairness" "done"
  check_markers "accept-fairness" all-accepted other-task-ran-within-streak
  SPROUT_GC_STRESS=1 run_once "accept-fairness/stress" "other-task-ran-within-streak"
  # (19) http_server idle-connection timeout (C3): a peer that connects and sends NOTHING must be
  # answered 408 and closed on a TOTAL header deadline, instead of parking its handler forever and
  # leaking the connection handle (slowloris). The same fixture's prompt client must still get 200,
  # so an over-eager timeout is RED too. Unfixed, the silent client's read never returns -> HANG.
  build tests/task_io_smoke/http_idle_timeout.spr
  run_once "http-idle-timeout" "silent-got-408"
  run_once "http-idle-timeout/served" "prompt-got-200"
  SPROUT_GC_STRESS=1 run_once "http-idle-timeout/stress" "silent-got-408"
  # (20) http_server header-flood bound: a peer that streams bytes with no "\r\n\r\n" keeps every
  # read succeeding, so NO deadline can fire — (19)'s timeout does not bound it and the header
  # accumulator grew for the whole budget. max_header_bytes must reject it while it is still
  # flooding, and the server must keep serving afterwards. Verified RED against the pre-cap
  # http_server ("server accepted an unbounded header block").
  build tests/task_io_smoke/http_header_flood.spr
  run_once "http-header-flood" "flood-bounded"
  SPROUT_GC_STRESS=1 run_once "http-header-flood/stress" "flood-bounded"
  # (21) http_server response-WRITE bound: bounding the read left the same handle exhaustion
  # reachable from the write side — a client that requests a large response and then stops reading
  # (without closing) parked its handler in send() forever. The fixture asserts on TRUNCATION, not
  # on termination: a client that merely slept and closed would let the unfixed server finish too
  # (its close resets the connection), so the discriminator is that the bounded server delivers only
  # what the kernel had buffered while the unfixed one delivers the whole 8 MiB body once the client
  # finally drains. Verified RED against the unbounded write ("delivered 8388697 bytes").
  build tests/task_io_smoke/http_write_timeout.spr
  run_once "http-write-timeout" "write-bounded"
  SPROUT_GC_STRESS=1 run_once "http-write-timeout/stress" "write-bounded"
  # (22) http_server BODY-phase timeout, and total-vs-idle. Nothing previously drove
  # continue_read_request -> read_remaining_body at all. Two clients: one completes its headers,
  # promises a body and sends none (must get 408 — the coverage half), one dribbles 5 bytes every
  # 200 ms for ~800 ms with a 300 ms body budget (must get 200 — the semantics half, since nginx's
  # client_body_timeout is idle-based, not total). Verified RED against a total body deadline
  # ("server hung up on a body that was still making progress").
  build tests/task_io_smoke/http_body_timeout.spr
  run_once "http-body-timeout" "stalled-body-408"
  run_once "http-body-timeout/idle" "dribbled-body-200"
  SPROUT_GC_STRESS=1 run_once "http-body-timeout/stress" "dribbled-body-200"
  # (23) The two bounds that make handler occupancy finite, and so unblock a bounded worker pool: an
  # over-large Content-Length refused 413 on the announcement, and a body crawling BELOW min_rate_bps
  # cut off at 408. The third marker is the control that matters more than either: a client above the
  # floor must still be served, because the failure mode of a rate floor is killing legitimate slow
  # uploads. RED as a 200 for the oversized body, a hang for the crawler (the old idle deadline was
  # re-armed forever by its steady trickle), or a 408 for the prompt client.
  build tests/task_io_smoke/http_body_bounds.spr
  run_once "http-body-bounds" "huge-body-413"
  run_once "http-body-bounds/rate" "below-rate-408"
  run_once "http-body-bounds/control" "above-rate-200"
  SPROUT_GC_STRESS=1 run_once "http-body-bounds/stress" "huge-body-413"
  # (24) serve_pooled: a FIXED worker pool instead of a task per connection. Two workers serve five
  # connections, so markers 3-5 can only appear if a worker looped back for more work — a pool whose
  # workers do not loop answers the first two and then hangs silently, which is the failure this
  # exists to make loud. Marker 3 is answered with a 500 and markers 4-5 prove the pool did not
  # lose capacity to it. RED as a hang (no `done`) or as missing later markers.
  build tests/task_io_smoke/http_pooled_serve.spr
  run_once "http-pooled-serve" "pooled-5-200"
  run_once "http-pooled-serve/non-2xx" "pooled-3-500"
  SPROUT_GC_STRESS=1 run_once "http-pooled-serve/stress" "pooled-5-200"
  # (24) read_avail_timeout's two contract ends, both previously untested: `timeout_ms <= 0` polls
  # ONCE and reports a timeout without parking (what makes http_server's total header budget
  # composable — it passes the remaining slice), and a live budget still delivers data that arrives
  # inside it (which is what catches a fix that just always reports a timeout).
  build tests/task_io_smoke/read_timeout_poll_once.spr
  run_once "read-poll-once" "poll-once-timed-out"
  run_once "read-poll-once/data" "bounded-read-got-data"
  # (24b) A read must not report a timeout while its data is already buffered. Forces the fd-ready
  # event and the expired deadline into ONE poll batch (write at t=0, deadline at t=50ms, a
  # CPU-bound sibling delaying the poll to t=200ms), which is the case where pump_loop must pick
  # the fd over the timer. Both backends harvest in activation order today, so the data event is
  # first and this passes; it is pinned because that ordering is an undocumented property of the
  # epoll/kqueue ready list, not a contract, and this is the assertion that would catch it changing.
  build tests/task_io_smoke/read_deadline_loses_to_data.spr
  run_once "read-deadline-loses-to-data" "reader got ping"
  # (24c) read_exact_by: read_exact under an absolute deadline, the read-side twin of write_all_by.
  # Seven assertions, each verified to fail alone under a targeted mutation — in-order reassembly
  # across five stalled writes (a loop returning its first chunk mis-frames every length-prefixed
  # protocol, and five chunks also drive the accumulator's merge past the two-chunk case),
  # TcpTimeout on a count the peer never completes (the availability half: an unbounded read parks
  # an http_server worker for good), buffered bytes beating an EXPIRED deadline (recv before
  # clock), read_exact_utf8_by counting BYTES with the decode deferred until reassembly (a `é`
  # split across two arrivals), a peer close before `count` answering TcpEndOfStream rather than
  # TcpTimeout, a NEGATIVE count refused as TcpInvalidArgument while zero stays Ok(empty), and the
  # deadline being enforced BETWEEN recvs — the bulk case is 65600 bytes, just past tcp_read_some's
  # 64 KiB scratch cap, because that is the smallest count needing two data-returning recvs.
  # The short case discriminates by VARIANT, not by hanging: a read ignoring its deadline reaches
  # the server's close and answers TcpEndOfStream. One label per assertion, as everywhere in this
  # recipe; for a timing fixture the repeat runs are also independent samples.
  build tests/task_io_smoke/read_exact_deadline.spr
  run_once "read-exact-by/chunked" "chunked-reassembled"
  run_once "read-exact-by/buffered" "buffered-beats-deadline"
  run_once "read-exact-by/timeout" "short-read-timed-out"
  run_once "read-exact-by/utf8" "utf8-split-decoded"
  run_once "read-exact-by/guards" "count-guards-hold"
  run_once "read-exact-by/eof" "close-before-count-eof"
  run_once "read-exact-by/bulk" "bulk-deadline-enforced"
  SPROUT_GC_STRESS=1 run_once "read-exact-by/stress" "chunked-reassembled"
  # (24d) read_exact: allocation follows the bytes that arrive, not the count asked for. A 2^62 count
  # against a peer that sends three bytes and closes must answer TcpEndOfStream and leave the process
  # alive (RED was "out of memory" and exit 1, before any other case ran); a 200000-byte payload in
  # four stalled writes is reassembled in order; a read started before any data parks and returns
  # exactly its count, leaving the next message's bytes in the stream; negative and zero counts
  # answer as read_exact_by's do.
  build tests/task_io_smoke/read_exact.spr
  run_once "read-exact/huge" "huge-count-eof"
  run_once "read-exact/chunks" "chunks-reassembled"
  run_once "read-exact/park" "parked-read-exact"
  run_once "read-exact/no-overread" "park-then-no-overread"
  run_once "read-exact/guards" "count-guards-hold"
  run_once "read-exact/parked-eof" "parked-eof"
  SPROUT_GC_STRESS=1 run_once "read-exact/stress" "chunks-reassembled"
  # (24e) stdin_read_bytes: the same property. 70003 bytes on a pipe: a 70000-byte read (past the
  # 64 KiB the buffer starts at) is complete, a 2^62 read over the three bytes left is Nothing
  # rather than an abort, and EOF stays Nothing.
  build tests/task_io_smoke/stdin_read_bytes_grows.spr
  stdin_payload="$(head -c 70003 /dev/zero | tr '\0' x)"
  run_stdin "stdin-read-bytes/grown" "grown-read-complete" "delay:0.1:$stdin_payload"
  check_markers "stdin-read-bytes" "huge-count-eof" "eof-again" "done"
  # (25) Content-Length is denominated in BYTES while the body path measured and cut in CODEPOINTS
  # (concurrency review C5). `café` is 5 bytes / 4 codepoints and separates the two; an ASCII body
  # cannot, which is why the fixtures above all missed it. Three paths, because they used different
  # length calls: the read loop (body in a second write), the already-buffered fast path (one write),
  # and a byte count cutting INSIDE a character. The last is a liveness check too — the obvious
  # implementation (`str_slice_bytes`) calls sprout_fail on a split codepoint, so it would let that one
  # request kill the server. RED as a 408 for the split client (a complete body looked one byte short,
  # so the loop waited for a byte already sent), a 500 for either (handler saw a mis-framed body), or
  # no output at all for the cut client (process aborted).
  build tests/task_io_smoke/http_utf8_body.spr
  run_once "http-utf8-body" "split-multibyte-200"
  run_once "http-utf8-body/inline" "inline-multibyte-200"
  run_once "http-utf8-body/cut" "split-codepoint-400"
  SPROUT_GC_STRESS=1 run_once "http-utf8-body/stress" "split-multibyte-200"
  # HEAD: the headers a GET gets, and no body (RFC 9110 §9.3.2). RED: the body follows the header
  # block, so "head-has-no-body" is missing. The GET control proves the handler body is there to leak.
  build tests/task_io_smoke/http_head_no_body.spr
  run_once "http-head" "head-has-no-body"
  run_once "http-head/length" "head-keeps-length"
  run_once "http-head/get" "get-has-body"
  # Keep-alive under serve_n: reuse on one socket, a `close` option (also in a repeated Connection
  # line), pipelined requests, HTTP/1.0, a handler's close, an error's close, HEAD then GET, a stray
  # CRLF after a body (also split across reads), the header cap on a pipelined request, a quiet idle
  # close, and the idle cap. RED: every response said `connection: close`, so the reuse markers never
  # print.
  build tests/task_io_smoke/http_keep_alive.spr
  run_once "http-keep-alive" "done"
  check_markers "http-keep-alive" first-kept second-on-same-socket close-token-closes \
    pipelined-both-answered http10-closes handler-close-closes error-closes head-kept-no-body \
    get-after-head idle-closes-quietly repeated-connection-close post-before-crlf stray-crlf-ignored \
    post-then-crlf stray-crlf-idles-quietly post-before-split-crlf split-crlf-ignored \
    pipelined-headers-capped idle-cap-closes
  SPROUT_GC_STRESS=1 run_once "http-keep-alive/stress" "idle-cap-closes"
  # Keep-alive under load: the idle cap holds while writes park, 500 pipelined requests, and 5000
  # requests on one socket in constant space, and CRLFs that must not restart the idle wait. RED: all
  # three parked writes kept their connections, the 5000 exhausted the GC root pool, and each CRLF
  # re-armed idle_ms. Too slow, and too timing-bound, for a GC-stress run.
  build tests/task_io_smoke/http_keep_alive_load.spr
  run_once "http-keep-alive-load" "done"
  check_markers "http-keep-alive-load" parked-writes-respect-cap pipelined-many-answered \
    long-lived-connection crlf-does-not-extend-idle
  # A client in another process keeps the idle socket readable with empty lines, so every read finds
  # data; the server must still close at idle_ms (300). A client task in the server's own process
  # cannot do this: it only runs when the server parks. RED: still open after 3 s.
  build tests/task_io_smoke/http_idle_flood.spr
  "$TMPD/bin" > "$TMPD/run.out" 2>&1 &
  flood_srv=$!
  for _ in $(seq 50); do grep -q '^port ' "$TMPD/run.out" && break; sleep 0.1; done
  flood=$(perl tests/task_io_smoke/http_idle_flood.pl "$(sed -n 's/^port //p' "$TMPD/run.out")")
  wait "$flood_srv"
  case "$flood" in
    "closed "*) [ "${flood#closed }" -le 1 ] || { echo "task-io-smoke [http-idle-flood]: $flood s" >&2; exit 1; } ;;
    *) echo "task-io-smoke [http-idle-flood]: $flood" >&2; exit 1 ;;
  esac
  # Keep-alive under serve_pooled: three idle connections fill a 4-worker pool's reserve, so the
  # fourth response closes; a response closes while a connection is queued; and the queued one is
  # served within a fraction of idle_ms. RED: no connection was held.
  build tests/task_io_smoke/http_keep_alive_pooled.spr
  run_once "http-keep-alive-pooled" "done"
  check_markers "http-keep-alive-pooled" a-held-idle b-held-idle c-held-idle reserve-full-closes \
    busy-with-queue-closes queued-not-starved queued-served-promptly
  SPROUT_GC_STRESS=1 run_once "http-keep-alive-pooled/stress" "queued-not-starved"
  # Live-connection cap under serve_n: the cap closes the next connection at once with nothing sent
  # (also when the connections held are idle keep-alive ones), a freed place is reused, and a refused
  # connection does not count toward serve_n's total. RED: nothing is refused, so the third
  # connection waits for its 408.
  build tests/task_io_smoke/http_live_cap.spr
  run_once "http-live-cap" "done"
  check_markers "http-live-cap" third-refused-at-once first-times-out served-after-a-slot-frees \
    first-kept-served idle-connections-count served-after-keep-alive-ends \
    both-places-free-again
  SPROUT_GC_STRESS=1 run_once "http-live-cap/stress" "both-places-free-again"
  # The idle cap is held to 3/4 of the live cap: live 4 and idle 4 keep three connections and close the
  # fourth; live 1 keeps none. RED: the fourth and the live-1 response kept their connection.
  build tests/task_io_smoke/http_idle_clamp.spr
  run_once "http-idle-clamp" "done"
  check_markers "http-idle-clamp" first-kept second-kept third-kept fourth-closes live-cap-1-closes
  SPROUT_GC_STRESS=1 run_once "http-idle-clamp/stress" "live-cap-1-closes"
  # A cap outside 1..2046 aborts at serve start; the nearest valid one starts.
  build tests/task_io_smoke/http_live_cap_zero_fails.spr
  run_expect_fail "http-live-cap-zero" "max_live_connections must be"
  check_markers "http-live-cap-zero" cap-1-accepted
  build tests/task_io_smoke/http_live_cap_table_fails.spr
  run_expect_fail "http-live-cap-table" "max_live_connections must be"
  check_markers "http-live-cap-table" cap-2046-accepted
  # (26) Binary request bodies, now that the body is Bytes rather than String. The payload is
  # 0x00 0xFF 0x41 so each old failure mode is separately fatal: a strlen-based accumulator stops at
  # the NUL, a UTF-8 validator rejects the 0xFF, and the trailing 'A' is missing if anything truncated.
  # Both paths are covered because they used different code: headers+body in one write (already
  # buffered) and body in a second write (the read loop). RED as a 400 (validator still on the read
  # path), a 500 (handler saw a corrupted body), or a hang.
  build tests/task_io_smoke/http_binary_body.spr
  run_once "http-binary-body" "binary-inline-200"
  run_once "http-binary-body/split" "binary-split-200"
  SPROUT_GC_STRESS=1 run_once "http-binary-body/stress" "binary-inline-200"
  # (27) W2 R2 regression at the `net` layer: a payload containing 0x00 read back over loopback must
  # arrive as intact Bytes AND be refused by bytes.to_string. The deleted read builtins stamped the
  # byte count into the String header, minting a String that violates docs/spec-v0.md:64 — silently (byte_length 3,
  # length 1) with HDRCHECK off, and as an abort with it on. http-binary-body covers the same property
  # through the HTTP server; this pins it where the defect lived, so a regression is attributed to
  # `net` rather than diagnosed through a request parser. Run under HDRCHECK as well as the default,
  # since the default build is exactly what let this reach CI unnoticed.
  # (28) C3: tcp_accept is RECOVERABLE. Accepting on a listener handle that was never allocated must
  # return Err(TcpInvalidHandle), not abort. Deterministic — no socket timing — and this is the load-
  # bearing coverage of the contract; the exhaustion fixture below is the end-to-end half.
  build tests/task_io_smoke/tcp_accept_bad_handle.spr
  run_once "tcp-accept-bad-handle" "done"
  # (29) C3, end-to-end: a server under descriptor pressure must SURVIVE and still serve afterwards.
  # `ulimit -n` has to be imposed before the process starts, hence the subshell. Read the fixture's
  # header before treating this as EMFILE coverage: the branch is only reached in a narrow band of
  # limits (measured: hit at 32-40 on macOS, missed at 24 and at 64), so a run that does not reach it
  # still passes. What is asserted unconditionally is survival — on the unfixed runtime any accept
  # failure aborted the process, so the marker was unreachable.
  build tests/task_io_smoke/http_accept_exhaustion.spr
  ( ulimit -n 32; run_once "http-accept-exhaustion" "served-after-descriptor-pressure" )
  # (29a) try_accept + write_some serve a socket from ONE task with no park: no client answers
  # WouldBlock, a client is accepted and answered, and a client that drops mid-reply ends in
  # Err TcpWriteFailed with the process alive. RED against a parking accept: the first call hangs.
  build tests/task_io_smoke/try_accept_single_task.spr
  run_once "try-accept-single-task" "survived"
  check_markers "try-accept-single-task" idle-wouldblock reply-delivered disconnect-detected
  SPROUT_GC_STRESS=1 run_once "try-accept-single-task/stress" "survived"
  # (29b) try_accept at the descriptor limit sheds the backlog and answers AcceptExhausted instead of
  # parking on the listener. The fixture floods clients until connect itself fails, so EMFILE is
  # reached by construction, not by luck of the limit. RED against a parking accept: it hangs.
  build tests/task_io_smoke/try_accept_exhaustion.spr
  ( ulimit -n 48; run_once "try-accept-exhaustion" "done" )
  check_markers "try-accept-exhaustion" exhausted-reported backlog-shed accepts-after-exhaustion
  build tests/task_io_smoke/tcp_nul_payload.spr
  run_once "tcp-nul-payload" "nul-bytes-intact"
  run_once "tcp-nul-payload/decode" "nul-decode-refused"
  # HDRCHECK: the post-sweep walk by runs of `occ`.
  SPROUT_GC_HDRCHECK=1 run_once "tcp-nul-payload/holes-hdrcheck" "nul-bytes-intact"
  # (30) The HTTP CLIENT must PARK, not block the OS thread. `http_request` ran on a blocking socket
  # bounded by SO_RCVTIMEO/SO_SNDTIMEO, so every call froze the pump for its whole duration: no
  # sibling task advanced and no timer fired. Measured on the unfixed runtime, a 2000 ms request
  # froze the scheduler for 2001 ms. The probe is a sibling already parked on a 50 ms timer when the
  # request starts — the thing a blocked thread cannot serve — so the RED is a 50 ms sleep that
  # takes seconds. One-sided: no amount of scheduling jitter reaches the 500 ms threshold.
  build tests/task_io_smoke/http_request_parks.spr
  run_once "http-request-parks" "scheduler stayed live"
  SPROUT_GC_STRESS=1 run_once "http-request-parks/stress" "scheduler stayed live"
  # (30b) `timeout_ms` is a TOTAL request budget (Go's http.Client.Timeout / reqwest's timeout), not
  # an idle one that progress re-arms. A semantics guard rather than a bug reproduction: the two
  # readings are indistinguishable on any well-behaved peer, so the fixture is a server that drips
  # one byte per 100 ms for 3 s against a 400 ms client. Negative control: re-stamping the deadline
  # on each successful read makes it report 3123 ms and fail.
  build tests/task_io_smoke/http_request_total_deadline.spr
  run_once "http-request-total-deadline" "client honored its total deadline"
  # (30c) Cancelling an in-flight request must free the socket AND the buffers the C frame owns.
  # New surface: a blocking client could never be force-dropped mid-request because it never parked.
  # Run under `ulimit -n 64` like connect-park, so a per-cancellation descriptor leak exhausts the
  # table part-way through 80 attempts and reports a shortfall. Negative control: parking via the
  # owned-fd entry point (no close-on-drop) yields "only 59 of 80".
  build tests/task_io_smoke/http_request_cancel_drop.spr
  ( ulimit -n 64; run_once "http-cancel-drop" "http-cancel-drop-ok" )
  ( ulimit -n 64; SPROUT_GC_STRESS=1 run_once "http-cancel-drop/stress" "http-cancel-drop-ok" )
  # (31) http_server header-parse must be LINEAR per header line. `parse_header_pair` lowercased the
  # field-name and trimmed the value by rebuilding a String one codepoint at a time — Θ(n²), and
  # nothing yields mid-parse, so one connection's parse froze every green task. The fixture sends a
  # single header line whose 30 000-byte name and 30 000-space value drive both helpers, kept under
  # max_header_bytes so it is PARSED (not 431-rejected). The probe is a sibling on a 50 ms timer; the
  # unfixed parse pins the pump for ~1 s (measured 1058 ms), so a 50 ms sleep overruns to seconds —
  # RED as "scheduler FROZEN". No /stress twin: collect-on-every-alloc trips the GC livelock guard on
  # the large pure O(n)-piece build (a stress-mode artifact — threshold GC and HDRCHECK are both
  # clean), and this fixture's value is the liveness measurement, which stress does not sharpen.
  build tests/task_io_smoke/http_header_lower_parks.spr
  run_once "http-header-lower-parks" "scheduler stayed live"
  # (32) finding 10: resolving a NAME must PARK, not block the OS thread. getaddrinfo is opaque
  # blocking libc, so on the unfixed runtime a lookup freezes every green task. async_resolve runs it
  # on a detached thread and parks the caller on a pipe. The probe is a sibling on a 50 ms timer while
  # the main task resolves "localhost" with the resolve slowed 1000 ms via SPROUT_DNS_RESOLVE_DELAY_MS
  # (a test seam honored on both the sync and threaded paths). RED = "scheduler FROZEN" (~1006 ms
  # measured); one-sided, 500 ms threshold. Numeric-host connects across the other fixtures cover the
  # Option C inet_pton fast path.
  build tests/task_io_smoke/dns_resolve_parks.spr
  SPROUT_DNS_RESOLVE_DELAY_MS=1000 run_once "dns-resolve-parks" "scheduler stayed live"
  # (32b) Cancelling a task mid-resolve must not hang or crash — the delicate path, since this is the
  # first OS thread in the runtime (a refcount bug would double-free/UAF the DnsRequest; a broken
  # unpark would hang). delay=40 keeps the resolve parked when the 10 ms with_timeout force-drops it.
  # NO tight ulimit and BOTH outcomes accepted: the synchronous fallback fires legitimately when a
  # loaded runner's pipe()/pthread_create transiently fails, flipping Expired->Completed, and cannot
  # be suppressed on a shared runner (earlier fd-budget versions flaked 77/80 then 39/40 on CI macOS).
  # The pipe-fd close on drop is covered deterministically by http-cancel-drop; this is the DNS-thread-
  # lifetime half — it requires completing all 60 force-drops with no hang/crash, floor >= 40 Expired.
  build tests/task_io_smoke/dns_resolve_cancel_drop.spr
  SPROUT_DNS_RESOLVE_DELAY_MS=40 run_once "dns-cancel-drop" "dns-cancel-drop-ok"
  # (34) STDIN parks the calling task, not the OS thread — the stdin twin of (1). `reader` waits on
  # terminal.read_avail before any byte exists, `sibling` only prints, and stdin is a pipe that stays
  # silent for 300ms. Parked: the reader suspends, sibling runs, the delayed byte wakes the reader.
  # Blocking: the reader owns the thread for the full 300ms and sibling cannot run until it is done.
  # So ORDER is the signal — and both orders TERMINATE, so a regression reports as a wrong order
  # rather than as this recipe's 15s alarm, which is a strictly better failure mode than a hang.
  #
  # Verified RED before the park landed, on the same fixture and the same binary: a poll(2)-based
  # term_read_avail printed [reader got ping, sibling ran]; substituting
  # scheduler_park_on_unowned_fd_timeout, with no other change, flipped it to
  # [sibling ran, reader got ping].
  #
  # The /dev/null case is not a formality. It is a CHARACTER device, exactly like a tty, but kqueue's
  # EVFILT_READ refuses to register it and sprout_poll_add ABORTS rather than returning an error —
  # so "not a regular file" as the pollability test crashes here, and "not a character device"
  # excludes the tty this whole surface exists for. That is why term_stdin_pollable is an allowlist
  # (fifo/socket/tty), and this case is what holds it to that.
  build tests/task_io_smoke/stdin_park.spr
  run_stdin "stdin-park" "reader got ping" "delay:0.3:ping"
  if ! awk '/sibling ran/{s=NR} /reader got ping/{if(s && NR>s) ok=1} END{exit !ok}' "$TMPD/run.out"; then
    echo "task-io-smoke [stdin-park]: wrong order (sibling should precede the woken reader)" >&2
    cat "$TMPD/run.out" >&2; exit 1
  fi
  SPROUT_GC_STRESS=1 run_stdin "stdin-park/stress" "reader got ping" "delay:0.3:ping"
  run_stdin "stdin-park/devnull" "reader: eof" "devnull"
  # (34b) Two tasks parked on stdin at once must FAIL LOUDLY rather than wedge. Both wake on
  # readability, the first consumes the bytes, and the second's read then blocks the OS thread —
  # silently undoing what (34) pins, since nothing crashes and the program just stops progressing.
  # A TTY is immune (raw mode sets VMIN=0, so its read returns at once), so this is reachable only
  # over a pipe or socket and a hand-run terminal check would miss it entirely.
  # RED here is a hang (the alarm) or a clean exit; GREEN is the named runtime error.
  build tests/task_io_smoke/stdin_two_readers.spr
  set +e
  ( sleep 0.3; printf 'ping'; sleep 0.2 ) \
    | perl -e 'alarm 15; exec @ARGV' "$TMPD/bin" > "$TMPD/run.out" 2>"$TMPD/run.err"
  two_reader_ec=$?
  set -e
  if [ "$two_reader_ec" -eq 0 ]; then
    echo "task-io-smoke [stdin-two-readers]: expected a loud failure, got a clean exit" >&2
    cat "$TMPD/run.out" >&2; exit 1
  fi
  if ! grep -q "stdin already has a parked reader" "$TMPD/run.err"; then
    echo "task-io-smoke [stdin-two-readers]: exited $two_reader_ec without the guard's message" >&2
    echo "--- stdout ---" >&2; cat "$TMPD/run.out" >&2; echo "--- stderr ---" >&2; cat "$TMPD/run.err" >&2
    exit 1
  fi
  # (34c) A with_timeout expiring across a stdin park must NOT close fd 0. `unowned` in
  # scheduler_park_on_unowned_fd_timeout does not mean "an fd we may not close" — it means "no
  # handle table owns this fd, so the parked frame is its only reference and a force-drop must
  # close it or leak it". It sets park_close_fd and force_drop_task close()s it: right for an
  # in-flight connect(), catastrophic for stdin. Measured on the unowned variant, this fixture
  # prints `stdin-broken-after-cancel (failed Bad file descriptor)`; on the plain one it prints
  # `stdin-survived-cancel`. In a real program the damage is worse than the message — fd 0 is
  # then free, so the next open/socket/accept is handed it and a later read reads a stranger.
  #
  # None of (34)/(34b) can catch this: they all COMPLETE their read, so no force-drop ever
  # happens. It needs a cancel or timeout ACROSS a park, which is what this adds.
  build tests/task_io_smoke/stdin_cancel_keeps_fd.spr
  run_stdin "stdin-cancel-keeps-fd" "stdin-survived-cancel" "silent:3"
  # (35) http_request frames the response head in one pass. A header-less response, mixed CR/LF
  # terminators and CRLF bytes inside a bare-LF body each used to crash or exit the process, or to
  # report the wrong head as `Ok` (the `lfcr` case). The `bad` case covers the status >= 400 branch.
  build tests/task_io_smoke/http_client_framing.spr
  run_once "http-client-framing" "done"
  check_markers "http-client-framing" "ok: 200 headers=(X-A: 1) body=2" "lflf: 200 headers=() body=2" \
    "crlf: 204 headers=() body=0" "mixed1: 200 headers=() body=2" "mixed2: 200 headers=(X-A: 1) body=2" \
    "lfbody: 200 headers=(X-A: 1) body=8" "lfcr: 200 headers=(A: 1) body=9" "bad: Err status 404"
  SPROUT_GC_STRESS=1 run_once "http-client-framing/stress" "done"
  # (36) The Host line repeats the URL authority (host:port when a port is spelled), caller headers go
  # out once per pair in the given order, and a tab inside a value is sent after SP/HTAB trimming.
  build tests/task_io_smoke/http_client_headers.spr
  run_once "http-client-headers" "done"
  check_markers "http-client-headers" "host-port: ok" "repeated: ok" "tab-in-value: ok"
  SPROUT_GC_STRESS=1 run_once "http-client-headers/stress" "done"
  # (37) Response size limits and body framing. Size cases run under 200 header / 100 body bytes: a
  # body or a head past the limit is `HttpTooLarge` (a Content-Length past it fails before the body
  # is read), and the limit counts raw bytes, so chunk framing counts. Framing cases: a short
  # Content-Length body and a chunked body without its last chunk are `HttpIncomplete`; a conflicting
  # or malformed Content-Length and a bad or overflowing chunk size are `HttpDecode`; HEAD and 204
  # have no body; extra bytes after Content-Length are dropped; the read stops at Content-Length
  # without waiting for the close (`cl-noclose`).
  build tests/task_io_smoke/http_client_limits.spr
  run_once "http-client-limits" "done"
  check_markers "http-client-limits" \
    "close-big: Err too large 100" "close-edge: Ok 200 body=100 text=aaaaa" "close-over1: Err too large 100" \
    "chunk-big: Err too large 100" "chunk-framing: Err too large 100" "cl-big: Err too large 100" \
    "head-big: Err too large 200" "head-open: Err too large 200" "status-big: Err status 404" \
    "cl-short: Err incomplete body shorter than Content-Length" \
    "cl-conflict: Err decode invalid Content-Length" "cl-list: Err decode invalid Content-Length" \
    "cl-same: Ok 200 body=2 text=hi" "cl-same-list: Ok 200 body=2 text=hi" \
    "cl-neg: Err decode invalid Content-Length" "cl-nan: Err decode invalid Content-Length" \
    "cl-huge: Err decode invalid Content-Length" "cl-extra: Ok 200 body=5 text=hello" \
    "chunk-ok: Ok 200 body=5 text=hello" \
    "chunk-short: Err incomplete chunked body ended before the last chunk" \
    "chunk-cut: Err incomplete chunked body ended before the last chunk" \
    "chunk-over: Err decode chunk size too large" "chunk-bad: Err decode invalid chunk size" \
    "te-wins: Ok 200 body=3 text=abc" "split: Ok 200 body=5 text=hello" "head-cl: Ok 200 body=0 text=" "no-body-204: Ok 204 body=0 text=" \
    "head-gzip: Ok 200 body=0 text=" "head-te: Ok 200 body=0 text=" "304-gzip: Ok 304 body=0 text=" \
    "cl-noclose: Ok 200 body=5 text=hello"
  SPROUT_GC_STRESS=1 run_once "http-client-limits/stress" "done"
  # (38) Many identical Content-Length lines near the header limit are read in linear time. A scan
  # that restarts at the head's start for every value would exceed the run_once alarm. No stress
  # run: it moves a 1.9 MB response through the collector on every allocation, and that is slow
  # for reasons unrelated to the check.
  build tests/task_io_smoke/http_client_many_headers.spr
  run_once "http-client-many-headers" "done"
  check_markers "http-client-many-headers" "cl-many: Ok 200 body=5 text=hello"
  echo "==> task-io-smoke ✓ (read-park, accept-park, re-arm, http-serve-concurrency, http-conn-error-isolation, tcp-read-some-bad-args, write, cancel-drop, await-guard, timer-drop, timeout-drop, timeout-lend-conn, timeout-nested-guard, chan-cancel-drop, chan-timeout-drop, rendezvous-send-drop, send-on-closed-guard, double-close-guard, send-parked-close-guard, stale-handle-guards, select-cancel-drop, select-timeout-drop, connect-park, proc-run-fds, listen-backlog, http-idle-timeout, http-header-flood, http-write-timeout, http-body-timeout, http-body-bounds, http-pooled-serve, read-poll-once, read-deadline-loses-to-data, read-exact-by, read-exact, stdin-read-bytes, http-utf8-body, http-binary-body, tcp-accept-bad-handle, http-accept-exhaustion, tcp-nul-payload, http-request-parks, http-request-total-deadline, http-cancel-drop, http-header-lower-parks, dns-resolve-parks, dns-cancel-drop, stdin-park, stdin-two-readers, stdin-cancel-keeps-fd, http-client-framing, http-client-headers, http-client-limits, http-client-many-headers; interleaved; stress-clean)"

# ── Linux gate (local, container-backed) ──────────────────────────────────────
#
# WHY THIS EXISTS. Sprout's I/O layer has two poll backends and a developer Mac can
# only run one of them: kqueue on macOS, epoll + timerfd on Linux. Every other local
# gate therefore certifies the backend CI does NOT use. That divergence is not
# cosmetic — both of these landed as red CI runs on branches that were green on every
# local gate:
#
#   * `task_sleep` arms a TIMERFD on Linux — a file DESCRIPTOR — but an EVFILT_TIMER on
#     the already-open kqueue on macOS, needing no descriptor. So a descriptor-
#     exhaustion back-off written with `task_sleep` required the very resource it was
#     recovering from, on Linux only. See tests/task_io_smoke/http_accept_exhaustion.spr.
#   * accept(2) on Linux passes ALREADY-PENDING network errors (ENETDOWN, EPROTO,
#     EHOSTUNREACH, …) through to the caller; BSD does not. A macOS run cannot reach
#     the branch that handles them at all.
#
# `just linux-smoke` closes the hole: it runs `task-io-smoke` — the gate that covers the
# whole park/timer/socket surface — inside a Linux container against the working tree,
# under CI's SPROUT_GC_HDRCHECK=1.
#
# PROVEN RED SIGNAL. This is not a decorative gate. At commit 4dcfad79, whose CI run
# failed, it reproduces that failure verbatim:
#     task-io-smoke [http-accept-exhaustion]: did not complete (exit 1) …
#     runtime error: task_sleep: could not arm a timer (descriptor exhaustion?)
# and it is green at 681a9fe8, the commit that fixed it. Cost: ~14s to link stage-1 from
# the seed plus ~1m45s for the 34 fixtures, against a ~13min CI round-trip.
#
# WHAT IT DOES NOT COVER. The container is the host's architecture, while CI is x86_64.
# This catches OPERATING-SYSTEM asymmetry — the epoll/timerfd backend, Linux errno
# semantics, glibc — which is what has actually bitten us twice. It does NOT catch ISA
# asymmetry. Tracked in BACKLOG. Forcing --platform linux/amd64 is deliberately NOT done
# here: it would silently route every compile through QEMU emulation, and a gate slow
# enough to skip is a gate that does not run.
#
# NOT wired into `gate` or `ci-fast-gates`, deliberately: CI already runs on Linux, so a
# container there is pure waste, and a container runtime is not a required contributor
# dependency. This is opt-in, before pushing changes to runtime/, the scheduler, or the
# net/http_server stack.

# Build the pinned Linux toolchain image if it is absent (one-off, ~970MB, ~3min).
[group('smoke')]
linux-image:
  #!/usr/bin/env bash
  set -euo pipefail
  if ! docker info >/dev/null 2>&1; then
    echo "ERROR: linux-image needs a running Linux container runtime; \`docker info\` failed." >&2
    echo "  colima users: colima start" >&2
    exit 1
  fi
  if docker image inspect "{{linux_image}}" >/dev/null 2>&1; then exit 0; fi
  LOG=$(mktemp /tmp/sprout_linux_image_XXXXXX.log)
  trap 'rm -f "$LOG"' EXIT
  echo "==> Building {{linux_image}} (one-off, ~970MB)..."
  # A tar of the Dockerfile and ci_install_llvm.sh on stdin is the whole build context, so
  # the repo is never uploaded to the daemon across colima's sshfs mount.
  if ! tar --no-xattrs -cf - scripts/linux_smoke.Dockerfile scripts/ci_install_llvm.sh \
      | docker build -f scripts/linux_smoke.Dockerfile -t "{{linux_image}}" - 2>&1 | tee "$LOG"; then
    if grep -q "No space left on device" "$LOG"; then
      echo "" >&2
      echo "ERROR: the container VM's disk is full — the image is ~970MB plus transient apt space." >&2
      echo "  Inspect first (some 'reclaimable' volumes are real databases):" >&2
      echo "      docker system df -v" >&2
      echo "  Non-destructive fix — colima grows its disk in place on restart (>= v0.5.3):" >&2
      echo "      colima stop && colima start --disk <bigger-GiB>" >&2
    fi
    exit 1
  fi
  echo "==> Built {{linux_image}}."

# Fetch the pinned `just` as a static musl binary matching the container's architecture,
# verified against the official release checksum. The host's `just` is a macOS binary and
# cannot run in the container, and the container image deliberately has no just.
_linux-just: linux-image
  #!/usr/bin/env bash
  set -euo pipefail
  DEST="{{linux_cache}}/just-{{linux_just_version}}"
  if [[ -x "$DEST" ]]; then exit 0; fi
  # Ask the IMAGE for its architecture rather than querying the daemon with a Go
  # --format template: uname is the value that actually decides which binary can
  # execute, and a Go template's doubled braces are read as just interpolation —
  # inside a shebang recipe even a COMMENT containing them is a parse error.
  ARCH="$(docker run --rm "{{linux_image}}" uname -m)"
  case "$ARCH" in
    aarch64) SHA="{{linux_just_sha_aarch64}}"; TRIPLE="aarch64-unknown-linux-musl" ;;
    x86_64)  SHA="{{linux_just_sha_x86_64}}";  TRIPLE="x86_64-unknown-linux-musl" ;;
    *) echo "ERROR: no pinned \`just\` checksum for container arch '$ARCH'." >&2; exit 1 ;;
  esac
  TMPD=$(mktemp -d /tmp/sprout_linuxjust_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  URL="https://github.com/casey/just/releases/download/{{linux_just_version}}/just-{{linux_just_version}}-${TRIPLE}.tar.gz"
  echo "==> Fetching just {{linux_just_version}} ($TRIPLE)..."
  curl -sSfL -o "$TMPD/just.tgz" "$URL"
  GOT="$(shasum -a 256 "$TMPD/just.tgz" | cut -d' ' -f1)"
  if [[ "$GOT" != "$SHA" ]]; then
    echo "ERROR: checksum mismatch for $URL" >&2
    echo "  expected $SHA" >&2
    echo "  got      $GOT" >&2
    exit 1
  fi
  tar xzf "$TMPD/just.tgz" -C "$TMPD" just
  mkdir -p "{{linux_cache}}"
  mv "$TMPD/just" "$DEST"
  chmod +x "$DEST"
  echo "==> Cached $DEST"

# Run an arbitrary just recipe inside the Linux container: `just linux-run test-stdlib-core-stage1`.
[group('smoke')]
linux-run *ARGS: _linux-just
  #!/usr/bin/env bash
  set -euo pipefail
  REPO="{{justfile_directory()}}"
  # The container sees the repo through the VM's $HOME mount. A repo outside $HOME
  # silently appears as an EMPTY directory rather than failing, which presents as a
  # baffling "file not found" from the compiler — so refuse up front.
  if [[ "$REPO" != "$HOME"/* ]]; then
    echo "ERROR: linux-run needs the repo under \$HOME ($HOME); it is at $REPO." >&2
    echo "  The container runtime only exposes \$HOME to the VM, so any other path mounts empty." >&2
    exit 1
  fi
  # Three of the flags below are load-bearing, not tuning:
  #
  #  :ro on the repo — the container physically cannot mutate the working tree, so no
  #    root-owned files can appear in it. Recipes that must write are out of scope.
  #
  #  --set build_dir /tmp/build — MANDATORY. build/compile_driver_bin_stage1 is a NATIVE
  #    binary and bootstrap-from-seed's no-op guard is a bare mtime test
  #    (`[[ "$OUT" -nt "$SEED" ]]`). A container writing into the shared build/ would
  #    leave a Linux ELF that the host then considers UP TO DATE: every host gate fails
  #    to exec it while the guard insists no rebuild is needed. CI avoids the same trap
  #    by keying its stage-1 cache on runner.os as well as the file hashes.
  #
  #  --tmpfs /tmp:rw,exec — docker's --tmpfs defaults to NOEXEC, which breaks both just's
  #    shebang recipes and every fixture binary the gate compiles and runs.
  docker run --rm \
    -v "$REPO":/work:ro \
    -v "{{linux_cache}}":/opt/sprout-just:ro \
    --tmpfs /tmp:rw,exec,size=3g \
    -w /work \
    -e SPROUT_GC_HDRCHECK=1 \
    "{{linux_image}}" \
    "/opt/sprout-just/just-{{linux_just_version}}" --set build_dir /tmp/build {{ARGS}}

# HTTP CLIENT binary-body regression (code review finding 8): a response body containing 0x00 or
# non-UTF-8 bytes must arrive byte-for-byte on BOTH body paths (Content-Length and chunked). Before
# the fix the runtime re-measured the body with strlen, so `AAAA\0BBBB...` arrived as 4 bytes and an
# `Ok`, and the chunked path failed outright with "truncated chunk data".
#
# Its own recipe rather than a tests/task_io_smoke fixture because it drives the client from a peer
# PROCESS with its own scheduler, so a body split across several kernel reads is a matter of real
# socket timing. (That split was once forced — a blocking `http_request` deadlocked a Sprout server
# task against a Sprout client in one process — and is now kept for the coverage it buys.) The peer
# is the fixture itself, run in a second role by argv, so the gate has no external dependency.
[group('test')]
http-client-binary-gate: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/http_client_binary_gate.sh

# The HTTPS client path, against a private CA served by `openssl s_server` — offline and
# deterministic. macOS-only BY NATURE, not by choice: `http_request_tls` is `#ifdef __APPLE__`, so
# the Linux CI job cannot even compile it and this was the one client path with no automated
# coverage of any kind. The script SKIPS (exit 0) off Darwin, which is what makes it safe to list in
# `gate`; the `macos` CI job is what actually runs it. Asserts the request succeeds, that the pump
# stays live while the TLS handshake and read are in flight, and — the part that gives the gate its
# teeth — that the same request FAILS without the anchor.
[group('test')]
http-tls-gate: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/http_tls_gate.sh

# The twelve-dollar-server-challenge app in examples/twelve_dollar_server, with its vendored sqlite
# driver: builds it and checks every route once over HTTP. Its own recipe because compile-examples
# links the runtime alone, and this app also needs the driver's C shim and the system libsqlite3.
# Its .sprout files sit two folders deep, out of compile-examples' glob.
[group('examples')]
twelve-dollar-example: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/twelve_dollar_example.sh

# The curated Linux gate: the park/timer/socket surface, on the backend CI uses.
[group('smoke')]
linux-smoke: (linux-run "task-io-smoke") (linux-run "c-runtime-test")
  @echo "==> linux-smoke ✓ (task-io-smoke and c-runtime-test on Linux, epoll+timerfd backend, HDRCHECK on)"

# Compile runtime/*.c on Debian 12's older glibc (docs/gates.md §Debian 12). Needs a container runtime.
[group('smoke')]
runtime-debian12:
  bash scripts/check_runtime_debian12.sh

# Windows port W0a. DIAGNOSTIC, not a gate: the runtime is POSIX-only today, so a
# non-zero "missing" count is the expected state and the output IS the port's work
# list. Becomes a gate at W3, when all three TUs are meant to compile
# (docs/windows-port-v0.md §5). Needs a mingw-w64 sysroot: `brew install mingw-w64`,
# or point SPROUT_MINGW_SYSROOT at one.
# Report what the Windows target provides, and where each runtime TU stops.
[group('dev')]
windows-probe:
  bash scripts/windows_probe.sh

# Windows port. A REAL GATE, unlike windows-probe, and green today: it compiles only
# committed golden IR, which needs no runtime and no Windows host. Gates the claim
# that codegen is already target-neutral (docs/windows-port-v0.md §1.1) — emitted IR
# carries `unknown-unknown-unknown` with no datalayout and passes everything as boxed
# i64, so there is no struct-passing surface for Win64-vs-SysV to disagree about.
# Also run by the `windows` CI job. Needs only clang >= 16 (SPROUT_CLANG overrides).
# Compile every golden IR snapshot to a Windows COFF object, x86-64 and ARM64.
[group('dev')]
windows-ir-gate:
  bash scripts/windows_ir_gate.sh

# Windows port. A GATE over the runtime TUs that are expected to compile for Windows,
# growing one entry per milestone (docs/windows-port-v0.md §5). A TU on the EXPECTED
# list is a promise: a regression that stops it compiling turns this red. NOT in
# `just gate` — it needs a mingw-w64 sysroot the average contributor has no reason to
# install; CI runs it on a real Windows host against MSVC instead, which is also the
# stricter surface (§4.1's develop-mingw / ship-MSVC rule).
# Compile the runtime TUs that are meant to build for Windows, and list what is left.
[group('dev')]
windows-tu-check:
  bash scripts/windows_tu_check.sh

# Windows port. The one Windows gate that checks BEHAVIOUR, not compilation — and the only
# one that can before W5 links an executable, because the poller needs Ws2_32 alone: no
# scheduler, no GC, no runtime. Skips with a note off-Windows (it has to RUN a .exe), so it
# is CI-only in practice for the same reason windows-tu-check is.
# Build and run the WSAPoll poller self-test against real loopback sockets.
[group('dev')]
windows-poll-selftest:
  bash scripts/windows_poll_selftest.sh

# Division-by-zero guard regression (CI gate). The fixture divides by a RUNTIME
# zero (`10 / list_length(argv)` with no args), which neither the compiler nor
# clang can fold. A bare `sdiv i64 _, 0` is LLVM undefined behavior; the emitted
# ast_to_ir guard must panic cleanly ("division by zero", non-zero exit) rather
# than return UB garbage.
[group('smoke')]
div-by-zero-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_divz_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  FIXTURE=tests/div_smoke/div_by_zero.spr
  if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIXTURE" > "$TMPD/out.ll" 2>"$TMPD/emit.err"; then
    echo "div-by-zero-smoke: emit-IR failed" >&2; cat "$TMPD/emit.err" >&2; exit 1
  fi
  if ! clang "$TMPD/out.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$TMPD/bin" 2>"$TMPD/link.err"; then
    echo "div-by-zero-smoke: link failed" >&2; cat "$TMPD/link.err" >&2; exit 1
  fi
  set +e
  "$TMPD/bin" > "$TMPD/run.out" 2>"$TMPD/run.err"
  ec=$?
  set -e
  if [ "$ec" -eq 0 ]; then
    echo "div-by-zero-smoke: 10/0 did NOT panic (exit 0) — the guard is missing or was optimized away" >&2
    exit 1
  fi
  if ! grep -q "division by zero" "$TMPD/run.err"; then
    echo "div-by-zero-smoke: not reported cleanly (exit $ec); expected 'division by zero' on stderr" >&2
    echo "--- stderr was ---" >&2; cat "$TMPD/run.err" >&2
    exit 1
  fi
  echo "==> div-by-zero-smoke ✓ (clean panic, exit $ec)"

# Runtime abort messages print verbatim (CI gate). `sprout_fail` used to split on the first
# colon and label the left half a builtin, which lied for every stdlib `panic` and for 25+
# runtime messages whose prefix is an env var, an internal helper or a subsystem. Nothing
# asserted the format, which is how it drifted; this pins both halves — a `name: detail`
# message keeps its prefix and gains no label, and a colon-free message is untouched.
[group('smoke')]
runtime-diag-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_rtdiag_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  run_fixture() {
    local fixture="$1" name="$2"
    if ! "{{ build_dir }}/compile_driver_bin_stage1" --emit-ir "{{ stdlib_root }}" "$fixture" \
         > "$TMPD/$name.ll" 2>"$TMPD/$name.emit.err"; then
      echo "runtime-diag-smoke: emit-IR failed for $fixture" >&2
      cat "$TMPD/$name.emit.err" >&2; exit 1
    fi
    if ! clang "$TMPD/$name.ll" {{ runtime_src }} -O2 {{ clang_extra }} -o "$TMPD/$name" \
         2>"$TMPD/$name.link.err"; then
      echo "runtime-diag-smoke: link failed for $fixture" >&2
      cat "$TMPD/$name.link.err" >&2; exit 1
    fi
    set +e
    "$TMPD/$name" > "$TMPD/$name.out" 2>"$TMPD/$name.err"
    local ec=$?
    set -e
    if [ "$ec" -eq 0 ]; then
      echo "runtime-diag-smoke: $fixture did not abort (exit 0)" >&2; exit 1
    fi
  }

  run_fixture tests/runtime_diag_smoke/panic_named.spr named
  if ! grep -q "^runtime error: demo_helper: deliberate failure$" "$TMPD/named.err"; then
    echo "runtime-diag-smoke: a 'name: detail' panic did not print verbatim" >&2
    echo "--- stderr was ---" >&2; cat "$TMPD/named.err" >&2
    exit 1
  fi
  if grep -q "builtin" "$TMPD/named.err"; then
    echo "runtime-diag-smoke: the message was labelled a builtin; Sprout code is not a builtin" >&2
    echo "--- stderr was ---" >&2; cat "$TMPD/named.err" >&2
    exit 1
  fi

  run_fixture tests/runtime_diag_smoke/panic_plain.spr plain
  if ! grep -q "^runtime error: deliberate failure with no prefix$" "$TMPD/plain.err"; then
    echo "runtime-diag-smoke: a colon-free panic did not print verbatim" >&2
    echo "--- stderr was ---" >&2; cat "$TMPD/plain.err" >&2
    exit 1
  fi
  echo "==> runtime-diag-smoke ✓ (abort messages print verbatim)"

# Overflow-panic guard regression (CI gate, bigint-v0 Stage 1 — docs/bigint-v0.md
# §5.1, Option A of docs/int-overflow-policy-decision.md). Same shape and reason
# as div-by-zero-smoke above: each fixture makes the overflowing
# operand a RUNTIME value (derived from `list_length(argv_all_bytes())`, which is 0
# with no args), so neither the Sprout compiler nor clang can constant-fold the
# operation away and hide a missing guard.
#
# Per-case assertion strength (see EXPECT below):
#   add/sub/mul_overflow — MESSAGE-EXACT: `+`, `-`, `*` must each panic naming
#     the operator ("Int overflow in <op>", docs/bigint-v0.md §7).
#   neg_overflow — EXIT-CODE-ONLY (substring "overflow", not operator-exact):
#     whether unary negation's message reads "Int overflow in -" (sharing binary
#     `-`'s wording) or names negation distinctly is the implementer's call;
#     pinning one would over-constrain it.
#   int_min_div — MESSAGE-EXACT, and it MUST be: LLVM has no `sdiv.with.overflow`
#     intrinsic (only sadd/ssub/smul/uadd/usub/umul), so INT_MIN / -1 rides its
#     own check in `ast_to_ir.finish_checked_div`. An exit-code-only assertion
#     cannot gate that check where CI runs: on x86-64 an UNGUARDED build faults
#     with SIGFPE and exits 136, which is non-zero, so the gate passed whether or
#     not the guard existed. CI is ubuntu-26.04. Pinning the message is what
#     makes this architecture-independent — on arm64 the unguarded division
#     quietly returns INT_MIN and exits 0, which is the case exit code alone
#     does catch.
#   range_count_span — MESSAGE-EXACT on "range_count": the panic must name the
#     exported function whose answer does not exist, not the prelude arithmetic
#     that noticed. Pins the diagnostic, not the fact of panicking.
#   bigint_mul_ceiling — MESSAGE-EXACT on "bigint.mul" (Stage 2). The only case
#     here that is NOT an Int overflow: it pins the guard that PREVENTS one. A
#     bigint column sum leaves i64 above 2047 limbs, so `mul` refuses instead,
#     and the refusal must name the module — an unguarded build returns a wrong
#     product with exit 0, which exit code alone cannot catch.
#   dead_let_* — a do-block `let` runs even when its name is never read (docs/spec-v0.md §6
#     rule 4), and a pure RHS can still panic (`panic`, `/` by zero, Int overflow). Each binds a
#     panicking RHS to a name nothing reads, then prints. MESSAGE-EXACT, and stdout must be
#     EMPTY: a deleted binding shows as output where there must be none.
[group('smoke')]
overflow-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_ovf_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  RTO="$TMPD/rtobj"; mkdir -p "$RTO"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$RTO/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "overflow-smoke: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  FIXTURES=(add_overflow sub_overflow mul_overflow neg_overflow int_min_div
            abs_int_min pow_overflow range_count_span bigint_mul_ceiling
            bigint_shl_ceiling sum_overflow
            dead_let_panic_discarded dead_let_panic_named dead_let_div_by_zero
            dead_let_mul_overflow dead_let_neg_overflow
            foreign_u8_range foreign_i8_range foreign_u16_range foreign_i16_range
            foreign_u32_range foreign_i32_range)
  # Every case now pins a message substring; an empty string here would mean
  # exit-code-only, which int_min_div showed is unfalsifiable on x86-64.
  # abs_int_min/pow_overflow pin only "overflow": they gate docs/spec-v0.md
  # §8.4's claim that the stdlib.math.int functions panic rather than answer a
  # silently wrong value, and WHICH operator inside `abs`/`pow_loop` overflows
  # is an implementation detail those fixtures must not freeze.
  declare -A EXPECT=(
    [add_overflow]="Int overflow in +"
    [sub_overflow]="Int overflow in -"
    [mul_overflow]="Int overflow in *"
    [neg_overflow]="overflow"
    [int_min_div]="Int overflow in /"
    [abs_int_min]="overflow"
    [pow_overflow]="overflow"
    [range_count_span]="range_count"
    [bigint_mul_ceiling]="bigint.mul"
    [bigint_shl_ceiling]="bigint.shl"
    [sum_overflow]="Int overflow in +"
    [dead_let_panic_discarded]="insufficient funds"
    [dead_let_panic_named]="insufficient funds"
    [dead_let_div_by_zero]="division by zero"
    [dead_let_mul_overflow]="Int overflow in *"
    [dead_let_neg_overflow]="overflow"
    [foreign_u8_range]="u8: 300 is outside 0..255"
    [foreign_i8_range]="i8: -129 is outside -128..127"
    [foreign_u16_range]="u16: 65536 is outside 0..65535"
    [foreign_i16_range]="i16: 32768 is outside -32768..32767"
    [foreign_u32_range]="u32: 4294967296 is outside 0..4294967295"
    [foreign_i32_range]="i32: 2147483648 is outside -2147483648..2147483647"
  )
  for f in "${FIXTURES[@]}"; do
    FIXTURE="tests/overflow_smoke/$f.spr"
    if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIXTURE" > "$TMPD/$f.ll" 2>"$TMPD/$f.emit.err"; then
      echo "overflow-smoke: emit-IR failed for $f" >&2; cat "$TMPD/$f.emit.err" >&2; exit 1
    fi
    if ! clang "$TMPD/$f.ll" "$RTO"/*.o -O2 {{clang_extra}} -o "$TMPD/$f.bin" 2>"$TMPD/$f.link.err"; then
      echo "overflow-smoke: link failed for $f" >&2; cat "$TMPD/$f.link.err" >&2; exit 1
    fi
    set +e
    "$TMPD/$f.bin" > "$TMPD/$f.out" 2>"$TMPD/$f.err"
    ec=$?
    set -e
    if [ "$ec" -eq 0 ]; then
      echo "overflow-smoke: $f did NOT panic (exit 0) — the overflow guard is missing or was optimized away (for dead_let_*, the unused let was dropped)" >&2
      echo "  stdout was: $(cat "$TMPD/$f.out")" >&2
      exit 1
    fi
    if [[ "$f" == dead_let_* && -s "$TMPD/$f.out" ]]; then
      echo "overflow-smoke: $f printed before panicking — the unused let ran too late" >&2
      echo "  stdout was: $(cat "$TMPD/$f.out")" >&2
      exit 1
    fi
    expect="${EXPECT[$f]}"
    if [ -n "$expect" ]; then
      if ! grep -qF "$expect" "$TMPD/$f.err"; then
        echo "overflow-smoke: $f not reported cleanly (exit $ec); expected '$expect' on stderr" >&2
        echo "--- stderr was ---" >&2; cat "$TMPD/$f.err" >&2
        exit 1
      fi
    fi
  done
  echo "==> overflow-smoke ✓ (${#FIXTURES[@]} overflow cases panic cleanly)"

# stdlib.bits shift-count guard regression (CI gate). Same shape and same reason as
# div-by-zero-smoke above: the count is -1 at RUNTIME (`list_length(argv) - 1` with
# no args), which neither the compiler nor clang can fold, and a LITERAL negative
# count is a compile error so it would not reach this path at all. Unguarded,
# `shl i64 %x, -1` is LLVM poison — and poison propagates, so a missing guard can
# look correct at -O0 and diverge at -O2. The emitted guard must panic cleanly.
[group('smoke')]
negative-shift-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_negshift_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  FIXTURE=tests/bits_smoke/negative_shift.spr
  if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$FIXTURE" > "$TMPD/out.ll" 2>"$TMPD/emit.err"; then
    echo "negative-shift-smoke: emit-IR failed" >&2; cat "$TMPD/emit.err" >&2; exit 1
  fi
  if ! clang "$TMPD/out.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$TMPD/bin" 2>"$TMPD/link.err"; then
    echo "negative-shift-smoke: link failed" >&2; cat "$TMPD/link.err" >&2; exit 1
  fi
  set +e
  "$TMPD/bin" > "$TMPD/run.out" 2>"$TMPD/run.err"
  ec=$?
  set -e
  if [ "$ec" -eq 0 ]; then
    echo "negative-shift-smoke: a negative shift count did NOT panic (exit 0) — the guard is missing or was optimized away" >&2
    exit 1
  fi
  if ! grep -q "negative shift count" "$TMPD/run.err"; then
    echo "negative-shift-smoke: not reported cleanly (exit $ec); expected 'negative shift count' on stderr" >&2
    echo "--- stderr was ---" >&2; cat "$TMPD/run.err" >&2
    exit 1
  fi
  echo "==> negative-shift-smoke ✓ (clean panic, exit $ec)"

# Closure-arity guard regression (CI gate).  A Sprout function type does not fix
# a value's arity — `\(x, y) -> …` and `\x -> \y -> …` share `Int -> Int -> Int`
# — so applying a function-typed VALUE with the wrong argument count cannot be
# caught by the call-site checks in infer.sprout, which key on a named callee.
# Unguarded, over-application returned the closure handle as the result type
# (silent wrong answer, exit 0) and under-application SIGSEGV'd.  Each fixture
# picks its callee from argv at RUNTIME so neither Sprout nor clang can resolve
# it statically and fold the mismatch away.
#
# `saturated_value` is a POSITIVE CONTROL: a guard that panicked on every closure
# application would satisfy the first two on its own.
[group('smoke')]
closure-arity-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_cloar_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  build_fixture() {
    if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" \
         "tests/closure_arity_smoke/$1.spr" > "$TMPD/$1.ll" 2>"$TMPD/$1.emit.err"; then
      echo "closure-arity-smoke: emit-IR failed for $1" >&2; cat "$TMPD/$1.emit.err" >&2; exit 1
    fi
    if ! clang "$TMPD/$1.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$TMPD/$1.bin" 2>"$TMPD/$1.link.err"; then
      echo "closure-arity-smoke: link failed for $1" >&2; cat "$TMPD/$1.link.err" >&2; exit 1
    fi
  }
  for f in under_apply_value under_apply_value3 over_apply_value over_apply_value3 over_apply_static saturated_value; do build_fixture "$f"; done

  # Both mismatch directions must abort cleanly, naming the counts.
  for f in under_apply_value under_apply_value3 over_apply_value over_apply_value3 over_apply_static; do
    set +e; "$TMPD/$f.bin" > "$TMPD/$f.out" 2>"$TMPD/$f.err"; ec=$?; set -e
    if [ "$ec" -eq 0 ]; then
      echo "closure-arity-smoke: $f did NOT panic (exit 0) — the arity guard is missing." >&2
      echo "  stdout was: $(cat "$TMPD/$f.out")" >&2
      exit 1
    fi
    if [ "$ec" -ge 128 ]; then
      echo "closure-arity-smoke: $f died on signal $((ec - 128)) instead of panicking cleanly." >&2
      exit 1
    fi
    if ! grep -q "this function value expects" "$TMPD/$f.err"; then
      echo "closure-arity-smoke: $f aborted (exit $ec) without the arity diagnostic." >&2
      echo "--- stderr was ---" >&2; cat "$TMPD/$f.err" >&2
      exit 1
    fi
    # Each direction names its own fix, with examples built from the counts; a
    # swapped branch prints the other's, a fixed example the 2-vs-1 one.
    case "$f" in
      under_apply_value)  wants=("it takes them all in one call" 'as f(…, _).' '\a -> \b -> … returns a function for the rest; \((a, b)) -> … takes one tuple') ;;
      under_apply_value3) wants=("it takes them all in one call" 'as f(…, _).' '\ (a, b) -> \c -> … returns a function for the rest') ;;
      over_apply_value3)  wants=("apply the rest in a separate call" '\ (a, b, c) -> … takes them in one call') ;;
      *)                  wants=("apply the rest in a separate call" '\ (a, b) -> … takes them in one call') ;;
    esac
    for want in "${wants[@]}"; do
      if ! grep -qF -- "$want" "$TMPD/$f.err"; then
        echo "closure-arity-smoke: $f did not print '$want'." >&2
        echo "--- stderr was ---" >&2; cat "$TMPD/$f.err" >&2
        exit 1
      fi
    done
    if [ "$f" = under_apply_value3 ] && grep -qF "one tuple" "$TMPD/$f.err"; then
      echo "closure-arity-smoke: $f offered a tuple, which fits only one argument given." >&2
      exit 1
    fi
  done

  # Positive control: every legal spelling still runs and still computes 1 + 2.
  set +e; "$TMPD/saturated_value.bin" > "$TMPD/sat.out" 2>"$TMPD/sat.err"; ec=$?; set -e
  if [ "$ec" -ne 0 ]; then
    echo "closure-arity-smoke: POSITIVE CONTROL failed (exit $ec) — the guard fires on" >&2
    echo "  saturated applications, so the assertions above prove nothing." >&2
    cat "$TMPD/sat.err" >&2; exit 1
  fi
  if [ "$(tr -d '\n' < "$TMPD/sat.out")" != "333" ]; then
    echo "closure-arity-smoke: POSITIVE CONTROL produced '$(tr '\n' ' ' < "$TMPD/sat.out")', expected 3 3 3." >&2
    exit 1
  fi
  echo "==> closure-arity-smoke ✓ (both mismatch directions panic cleanly, saturated calls unaffected)"

# TCO runtime regression (CI gate): a deep tail-recursive program must run to
# completion under typed codegen (--use-ir-codegen, now the default). The fixture
# carries a heap param rooted across the recursive call, so a non-TCO'd typed
# build either exhausts the GC root pool or overflows the stack (the failure
# WITHOUT a per-iteration root reset on the back-edge). Guards against a TCO
# regression in the self-tail-recursion lowering.
[group('smoke')]
tco-runtime-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  TMPD=$(mktemp -d /tmp/sprout_tcort_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  FIXTURE=tests/stack_overflow_smoke/deep_tail_recursion.spr
  if ! "{{build_dir}}/compile_driver_bin_stage1" --use-ir-codegen "{{stdlib_root}}" "$FIXTURE" > "$TMPD/out.ll" 2>"$TMPD/emit.err"; then
    echo "tco-runtime-smoke: typed emit failed" >&2; cat "$TMPD/emit.err" >&2; exit 1
  fi
  if ! clang "$TMPD/out.ll" {{runtime_src}} -O2 {{clang_extra}} -o "$TMPD/bin" 2>"$TMPD/link.err"; then
    echo "tco-runtime-smoke: link failed" >&2; cat "$TMPD/link.err" >&2; exit 1
  fi
  set +e
  got=$("$TMPD/bin" 2>"$TMPD/run.err"); ec=$?
  set -e 2>/dev/null || true
  if [ "$ec" -ne 0 ] || [ "$got" != "1" ]; then
    echo "tco-runtime-smoke: deep tail recursion failed under typed codegen (exit $ec, output '$got', expected '1')" >&2
    echo "  -> typed codegen is not TCO-ing self-tail-recursion (or not resetting roots on the back-edge); see blocker #2." >&2
    echo "--- stderr ---" >&2; head -c 400 "$TMPD/run.err" >&2 || true; echo "" >&2
    exit 1
  fi
  echo "==> tco-runtime-smoke ✓ (deep tail recursion completes under typed codegen)"

# GC-stress pass (P11-2e lessons): run a curated set of rooting-exercising
# typed-codegen tests under SPROUT_GC_STRESS=1 (collect on EVERY allocation).
# The default-threshold suite hides use-after-free rooting bugs as false greens;
# stress collapses the timing window and fails loudly.  This is the durable
# guard for the whole typed-codegen rooting class.  See project_gc_stress_oracle.
# Grow STRESS_FILES as typed-codegen coverage warrants.
[group('test')]
test-stress: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_stress_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "test-stress: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  # Gated (must pass under stress).  ctors/match/closures promoted here once the
  # PR 11 item 4 GC-UAF was fixed (ir_rooting: IRCall now roots its heap operands
  # across the call; @ref_new and other builtins may collect before consuming an
  # operand).  All three were the same class — they presented differently (tag-
  # read abort vs EXC_BAD_ACCESS) only by how the swept address was reused.
  # test_task_cooperative: L0.1 green tasks — the canonical multi-task rooting
  # exercise. Under stress a second task allocates while the first is suspended
  # at a yield point; per-task root contexts (sprout_scheduler.c) must keep the
  # suspended task's values live. A rooting regression there presents as a
  # collected-while-live abort here.
  # test_task_nested_scope: nested scopes — the join loop's caller_roots save/
  # restore is the new rooting surface; a leaf allocating while an outer task is
  # suspended inside its nested join must keep the outer task's values live.
  # test_chan / test_chan_close: channel buffer slots, a parked task's chan_pending,
  # and (L0.9) the Got-payload boxed by chan_recv must stay rooted while another task
  # drives a GC — a rooting regression presents as a collected-while-live abort here.
  # test_chan_rendezvous: (L0.10) the direct sender→receiver hand-off carries a heap value
  # through the parked sender's chan_pending across a GC storm — same rooting oracle, cap-0 path.
  # test_chan_select: (L0.11) a parked selector receives a heap value via the send-side select
  # delivery into chan_pending under a GC storm — the select rooting oracle.
  # SPROUT_FL_VERIFY is set alongside the stress flag below: it checks the allocation cursors
  # and the freed-tail lists on EVERY collection, and collect-on-every-allocation is the setting
  # that maximises the number of those checks. It is NOT enabled job-wide (it slows a
  # compile-heavy run) and is skipped per-file below where the combination is disproportionate.
  # test_gc_freelist_reuse: drives the free-slot cases that produce a wrong list
  # rather than a crash — slots free across a cycle boundary, and regions that are
  # released or kept depending on what survives.
  # test_gc_vec_buffer_heap_elems: a vector's elements live in its own slot while
  # they fit, so every vector allocation picks a size class by element count and a
  # push out of the inline area SPLITS the slot, handing the tail back mid-mutator
  # — heap shapes no other stress file produces. It is cheap here (0.09s). What it
  # is NOT is the oracle for that split: stress passes all four broken versions of
  # the release. The file's header comment has the measured table; HDRCHECK and
  # FL_VERIFY name three each, and between them all four.
  # test_linear_reuse: a reused linear cell must stay rooted across an allocating call between
  # the match and the rebuild; `tock` is entered by a tail call, so only its own token roots it.
  # test_match_tuple_scrutinee: a tuple-literal match builds no tuple, so fresh heap elements
  # bound in an arm are held only by their own SSA values across the arm's allocations.
  # test_frame_slot_rooting: frame slots (docs/frame-slot-rooting-v0.md) under an awaited task, a task
  # parked with its frame values while another allocates, deep recursion and a TCO loop.
  # test_vec_noscan: a directly built Vector String must keep every string, and `vector_empty()`
  # at Int and at String in one body must not share a flagged vector (pointer-free-vectors-v0 §4.5).
  # test_dict_mutation, test_gc_dict_keys: Dict and Set are the prelude's tree, so every set, remove,
  # `++` and set_union/set_diff allocates GC nodes whose keys and values must stay rooted across the
  # allocations of the path copy; the first checks each against a sorted association list, the second
  # reads back keys built at runtime after the other references are dropped.
  # test_effect_tasks: handler frames across task switches, a force-dropped task and nested masked
  # branches under a GC storm; a frame left unrooted, or a per-task list read from the wrong task,
  # shows as a wrong result or a handler trap.
  # test_vec_noscan_copies: each creating stdlib function at Int and Double reads back after
  # collections, and a `Vec String` built through vec_map or a user generic builder keeps its strings.
  STRESS_FILES="tests/stdlib/test_vec_noscan.spr tests/stdlib/test_vec_noscan_copies.spr tests/stdlib/test_frame_slot_rooting.spr tests/stdlib/test_linear_reuse.spr tests/stdlib/test_match_tuple_scrutinee.spr tests/stdlib/test_gc_vec_buffer_heap_elems.spr tests/stdlib/test_gc_freelist_reuse.spr tests/stdlib/test_ir_rooting.spr tests/stdlib/test_gc_phi_of_params.spr tests/stdlib/test_ir_codegen_ctors.spr tests/stdlib/test_ir_codegen_match.spr tests/stdlib/test_ir_codegen_closures.spr tests/stdlib/test_ir_codegen_char_rooting.spr tests/stdlib/test_stress_global_roots.spr tests/stdlib/test_stress_unboxed_maybe_heap_payload.spr tests/stdlib/test_stress_cpr_tier2_worker.spr tests/stdlib/test_cpr_worker_unboxed_exits.spr tests/stdlib/test_cpr_worker_tail_chain.spr tests/stdlib/test_cpr_argw_behaviour.spr tests/stdlib/test_stress_records_heap.spr tests/stdlib/test_stress_wrap_heap_roots.spr tests/stdlib/test_stress_wrap_cross_module.spr tests/stdlib/test_stress_wrap_vector_store.spr tests/stdlib/test_gc_shadowed_scalar_name.spr tests/stdlib/test_task_cooperative.spr tests/stdlib/test_task_nested_scope.spr tests/stdlib/test_gc_root_cross_task.spr tests/stdlib/test_chan.spr tests/stdlib/test_chan_close.spr tests/stdlib/test_chan_rendezvous.spr tests/stdlib/test_chan_select.spr tests/stdlib/test_dict_mutation.spr tests/stdlib/test_gc_dict_keys.spr tests/stdlib/test_effect_tasks.spr tests/stdlib/test_foreign_rooting.spr tests/stdlib/test_stress_forwarder_retarget.spr"
  # Known-failing under stress — false-green at the default threshold, FOUND BY
  # THIS PASS (residual typed-codegen rooting UAF, GC-confirmed via
  # SPROUT_GC_DISABLE).  Tracked in BACKLOG.md; warn-only here.  Promote to
  # STRESS_FILES as each is fixed (an UNEXPECTED PASS flags that it's ready).
  STRESS_XFAIL=""
  # Files that run under stress but WITHOUT FL_VERIFY, because the two together
  # were disproportionate.  Empty: test_ir_codegen_ctors, once skipped, runs in 2s under
  # stress and 3s with FL_VERIFY=1 (macOS, one run, stage-1 compiler).  Keep this list
  # minimal and justify each entry with a measurement; FL_VERIFY is ON by default so new
  # stress files are covered.
  FL_VERIFY_SKIP=""
  failed=0
  JOBS=$(bash scripts/test_jobs.sh)
  source scripts/test_lib.sh
  # Per-file wall-clock bound.  Not every GC regression crashes: a collector that
  # livelocks hangs the run, and this recipe prints nothing until the last file
  # finishes — so without a bound that failure reads as a hung CI step rather than
  # a red one.
  STRESS_TIMEOUT_SEC="${STRESS_TIMEOUT_SEC:-900}"
  run_one() {  # prints "ok", "fail" or "timeout"; never exits.  Per-file err file
               # avoids the shared-$TMPD/err race when invoked concurrently.
    local f="$1" name ll bin err fv=1 pid rc waited=0
    name=$(basename "$f" .spr); ll="$TMPD/$name.ll"; bin="$TMPD/$name.bin"; err="$TMPD/$name.err"
    case "$FL_VERIFY_SKIP" in *" $name "*) fv=0 ;; esac
    "{{build_dir}}/compile_driver_bin_stage1" --use-ir-codegen "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$f" > "$ll" 2>"$err" || { echo fail; return; }
    clang "$ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$bin" 2>"$err" || { echo fail; return; }
    SPROUT_GC_STRESS=1 SPROUT_FL_VERIFY=$fv "$bin" > "$TMPD/$name.run" 2>&1 &
    pid=$!
    # Both `wait`s carry `|| true` / `|| rc=$?` because this recipe runs under
    # `set -euo pipefail`: a bare `wait` on a killed (137) or aborting (134)
    # child exits the subshell before the verdict is echoed, which turns every
    # interesting outcome into an empty .result.  Verified: a `kill -9; wait;
    # echo` sequence under errexit never reaches the echo.
    while kill -0 "$pid" 2>/dev/null; do
      if (( waited >= STRESS_TIMEOUT_SEC )); then
        kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null || true; echo timeout; return
      fi
      sleep 1; waited=$((waited + 1))
    done
    rc=0; wait "$pid" || rc=$?
    if (( rc == 0 )) && suite_verdict "$TMPD/$name.run"; then echo ok; else echo fail; fi
  }
  # Dispatch every file JOBS-wide; each writes its ok/fail verdict to <name>.result.
  # SPROUT_GC_STRESS (collect-on-every-alloc) makes each run slow and single-
  # threaded, so fanning the fixed file set across the cores is a near-linear win.
  declare -a pids=()
  idx=0; active=0
  for f in $STRESS_FILES $STRESS_XFAIL; do
    [ -f "$f" ] || continue
    name=$(basename "$f" .spr)
    ( run_one "$f" > "$TMPD/$name.result" 2>/dev/null ) &
    pids+=($!); idx=$((idx + 1)); active=$((active + 1))
    if (( active >= JOBS )); then
      wait -n 2>/dev/null || wait "${pids[idx - active]}" || true
      active=$((active - 1))
    fi
  done
  for pid in "${pids[@]}"; do wait "$pid" 2>/dev/null || true; done
  # Tally gated files (must pass): absent result or non-"ok" verdict is a failure.
  for f in $STRESS_FILES; do
    name=$(basename "$f" .spr)
    if [ ! -f "$f" ]; then echo "test-stress: missing $f" >&2; failed=$((failed + 1)); continue; fi
    verdict="$(cat "$TMPD/$name.result" 2>/dev/null)"
    if [[ "$verdict" == ok ]]; then
      echo "  PASS (stress): $f"
    elif [[ "$verdict" == timeout ]]; then
      echo "test-stress: $f TIMED OUT after ${STRESS_TIMEOUT_SEC}s under SPROUT_GC_STRESS=1 (livelock?)" >&2
      failed=$((failed + 1))
    else
      echo "test-stress: $f FAILED under SPROUT_GC_STRESS=1" >&2
      # The run's own output, which the old `out=$(...)` form discarded on
      # failure: a stress failure is usually an abort message, and reading it
      # here beats reproducing the run to see it.
      tail -8 "$TMPD/$name.run" 2>/dev/null >&2
      failed=$((failed + 1))
    fi
  done
  # Tally xfail files (tracked; an unexpected pass is informational, never fatal).
  for f in $STRESS_XFAIL; do
    [ -f "$f" ] || continue
    name=$(basename "$f" .spr)
    if [[ "$(cat "$TMPD/$name.result" 2>/dev/null)" == ok ]]; then
      echo "  UNEXPECTED PASS (stress) — promote to STRESS_FILES: $f"
    else
      echo "  xfail (stress, tracked): $f"
    fi
  done
  if (( failed > 0 )); then
    echo "test-stress: $failed gated file(s) failed under SPROUT_GC_STRESS=1" >&2; exit 1
  fi
  echo "==> test-stress ✓"

# FL_VERIFY at the DEFAULT threshold (SPROUT_FL_VERIFY=1, no GC stress): the allocation cursors,
# the freed-tail lists and each allocation's extent.
#
# `test-stress` already runs the check, but only under SPROUT_GC_STRESS=1, which
# forces small heaps — and a small heap barely releases any region. These files
# carry multi-region heaps that die wholesale, so they need the default threshold
# to stay affordable. Both halves are needed: measured with a release counter,
# test_gc_region_release drives 14 region releases against the reuse test's 1.
[group('test')]
test-freelist-verify: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  source scripts/test_lib.sh
  TMPD=$(mktemp -d /tmp/sprout_flverify_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "test-freelist-verify: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  # test_gc_vec_buffer_heap_elems: the only file whose slots are sized by a payload
  # count rather than a fixed struct (a vector's class follows its element count),
  # and the only one that hands a freed tail back mid-mutator. It is here so the tail
  # lists see those classes. Measured against four broken splits, this flag names three
  # of them, one of which HDRCHECK passes (the file's header comment has the table).
  FILES="tests/stdlib/test_gc_region_release.spr tests/stdlib/test_gc_freelist_reuse.spr tests/stdlib/test_gc_vec_buffer_heap_elems.spr"
  failed=0
  for f in $FILES; do
    [ -f "$f" ] || { echo "test-freelist-verify: missing $f" >&2; failed=$((failed + 1)); continue; }
    name=$(basename "$f" .spr)
    if ! "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$f" > "$TMPD/$name.ll" 2>"$TMPD/$name.err"; then
      echo "test-freelist-verify: compile failed: $f" >&2; cat "$TMPD/$name.err" >&2; failed=$((failed + 1)); continue
    fi
    if ! clang "$TMPD/$name.ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$TMPD/$name.bin" 2>"$TMPD/$name.err"; then
      echo "test-freelist-verify: link failed: $f" >&2; cat "$TMPD/$name.err" >&2; failed=$((failed + 1)); continue
    fi
    # FL_VERIFY checks the cursors, the tail lists and each allocation's extent
    # (docs/gc-stage2-v0.md §6 premise 12).
    if out=$(env SPROUT_FL_VERIFY=1 SPROUT_STDLIB_ROOT="{{stdlib_root}}" "$TMPD/$name.bin" 2>&1); then
      if ! suite_verdict <<<"$out"; then
        echo "test-freelist-verify: $f FAILED (or printed no verdict) under SPROUT_FL_VERIFY=1" >&2; echo "$out" >&2; failed=$((failed + 1))
      else
        echo "  PASS (fl-verify): $f"
      fi
    else
      echo "test-freelist-verify: $f aborted under SPROUT_FL_VERIFY=1" >&2
      echo "$out" | grep FL_VERIFY >&2 || echo "$out" | tail -5 >&2
      failed=$((failed + 1))
    fi
  done
  if (( failed > 0 )); then
    echo "test-freelist-verify: $failed file(s) failed" >&2; exit 1
  fi
  echo "==> test-freelist-verify ✓"

# Calibration gate for the object-age instrument (SPROUT_GC_AGEPROF=1), which
# measures how much of each collection's mark work is spent on objects that
# already survived a previous cycle — i.e. the ceiling on what a generational
# nursery could skip.  A counter is only evidence if it can come out DIFFERENT on
# inputs whose answer is known, so this runs two workloads that differ only in
# whether a large structure is held live across collections and asserts the gap:
#   retain_all  -> marked_age_ge1 ratio HIGH  (retained chain re-marked every cycle)
#   retain_none -> marked_age_ge1 ratio LOW   (nothing survives a cycle)
# A stuck, inverted, or live-vs-marked-confused counter fails here.  The runtime
# separately aborts on internal inconsistency (histogram vs totals), so this gate
# only has to check the separation. The marker counts and no dead slot is visited.
[group('test')]
gc-ageprof-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  TMPD=$(mktemp -d /tmp/sprout_ageprof_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "gc-ageprof-check: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  # run_one <name> <label> [ENV=V ...]: emits "<name> <marked_ratio> <died_young_ratio> ..." or
  # exits non-zero. A workload's binary is built once; the label names an arm's output files.
  run_one() {
    local name="$1" label="$2" f="tests/stdlib/$1.spr" tag="$1.$2"
    shift 2
    [ -f "$f" ] || { echo "gc-ageprof-check: missing $f" >&2; return 1; }
    if [ ! -x "$TMPD/$name.bin" ]; then
      "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$f" > "$TMPD/$name.ll" 2>"$TMPD/$name.err" \
        || { echo "gc-ageprof-check: compile failed: $f" >&2; cat "$TMPD/$name.err" >&2; return 1; }
      clang "$TMPD/$name.ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$TMPD/$name.bin" 2>"$TMPD/$name.err" \
        || { echo "gc-ageprof-check: link failed: $f" >&2; cat "$TMPD/$name.err" >&2; return 1; }
    fi
    # SPROUT_GC_ADAPT_FACTOR is PINNED, not left at the default, because the measured
    # re-mark ratio is a function of collection frequency: fewer collections mean each
    # object's first (age-0) mark is a larger share of a smaller total, so raising the
    # factor lowers the ratio without anything being wrong.  (Raising the default 2.0
    # -> 3.0 moved retain_all from 73% to 52% and broke this gate's 70% bound.)  This
    # gate validates the age COUNTER; `gc-adapt-check` covers the threshold POLICY.
    # Keeping them separate means a future factor change cannot silently recalibrate
    # the instrument's own correctness check.
    # SPROUT_GC_MINOR=0 is pinned too: under minor collections an old object is not re-marked,
    # which is the quantity this counter exists to measure.
    env "$@" SPROUT_GC_MINOR=0 SPROUT_GC_AGEPROF=1 SPROUT_GC_ADAPT_FACTOR=2 "$TMPD/$name.bin" > "$TMPD/$tag.out" 2>"$TMPD/$tag.prof" \
      || { echo "gc-ageprof-check: $f ($label) aborted under SPROUT_GC_AGEPROF=1" >&2; tail -5 "$TMPD/$tag.prof" >&2; return 1; }
    grep -q "SUITE PASSED" "$TMPD/$tag.out" \
      || { echo "gc-ageprof-check: $f ($label) workload did not pass" >&2; tail -5 "$TMPD/$tag.out" >&2; return 1; }
    local line ages
    line=$(grep -m1 "ageprof.*marked_total=" "$TMPD/$tag.prof") \
      || { echo "gc-ageprof-check: $f ($label) emitted no ageprof summary (is SPROUT_GC_AGEPROF wired up?)" >&2; return 1; }
    ages=$(grep -m1 "ageprof.*marked_by_age:" "$TMPD/$tag.prof") \
      || { echo "gc-ageprof-check: $f ($label) emitted no marked_by_age histogram" >&2; return 1; }
    # Emits "<name> <marked%> <died_young%> <marked_age_ge1> <cycles> <root_floor> <flat> <marked_total>".
    # root_floor is read off age bucket 14 — the last before the 4-bit age saturates.
    # A permanently-rooted object is marked once at every age, so in a workload that
    # retains nothing each bucket 1..14 holds exactly the permanent-root count, and the
    # caller can subtract that steady state from marked_age_ge1.  `flat` reports whether
    # 1..14 really are equal, which is what makes the subtraction self-validating: a
    # churn object that starts surviving breaks the flatness instead of hiding in it.
    printf '%s\n%s\n' "$line" "$ages" | awk -v n="$name" '
      NR == 1 {
        for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] + 0 }
        next
      }
      { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+=[0-9]+$/) { split($i, kv, "="); a[kv[1] + 0] = kv[2] + 0 } }
      END {
        if (v["marked_total"] <= 0) { print "gc-ageprof-check: " n ": marked_total=0, workload drove no marking" > "/dev/stderr"; exit 1 }
        if (v["freed_total"]  <= 0) { print "gc-ageprof-check: " n ": freed_total=0, workload freed nothing"    > "/dev/stderr"; exit 1 }
        flat = 1
        for (k = 1; k <= 14; k++) if (a[k] != a[14]) flat = 0
        printf "%s %d %d %d %d %d %d %d\n", n, (100 * v["marked_age_ge1"]) / v["marked_total"], (100 * v["freed_age0"]) / v["freed_total"], v["marked_age_ge1"], v["cycles"], a[14], flat, v["marked_total"]
      }'
  }
  failed=0
  label=default
  ALL=$(run_one test_gc_age_retain_all "$label")   || exit 1
  NONE=$(run_one test_gc_age_retain_none "$label") || exit 1
  read -r _ all_marked all_young _ _ _ _ _ <<< "$ALL"
  read -r _ none_marked none_young none_ge1 none_cycles none_roots none_flat none_total <<< "$NONE"
  # retain_none retains nothing, so every age>=1 mark it reports is a permanently
  # rooted global being re-marked — one per root per cycle.  Subtract that steady
  # state and what is left is the quantity the fixture actually claims: churn that
  # outlived a collection.  The raw ratio cannot be bounded directly because it
  # scales with the number of rooted globals, which is unrelated to what this gate
  # measures: it read 0% when calibrated, 12% once `pow10_exact_unit` landed and 24%
  # at the second root, crossing a 15% bound that nothing had regressed against.
  # The subtraction cannot itself tell a rooted global from an object retained for the
  # whole run — both are steady state — so the floor is bounded too, which is what
  # keeps a leak from being absorbed into it.
  none_churn=$(( none_ge1 - none_roots * (none_cycles - 1) ))
  none_churn_pct=$(( 100 * none_churn / none_total ))
  echo "  [$label] retain_all : marked_age_ge1=${all_marked}%  died_young=${all_young}%"
  echo "  [$label] retain_none: marked_age_ge1=${none_marked}%  died_young=${none_young}%  (${none_roots} permanent root(s) => churn survivors ${none_churn_pct}%)"
  # Thresholds are deliberately loose — this gate checks that the instrument
  # DISCRIMINATES, not that a workload hits a precise number.  The separation
  # bound is the load-bearing one; a stuck counter passes the one-sided bounds
  # only if it happens to sit inside all of them, which it cannot.
  (( all_marked >= 70 ))                     || { echo "gc-ageprof-check[$label]: retain_all marked_age_ge1 ${all_marked}% < 70% — retained chain is not dominating mark work" >&2; failed=1; }
  (( none_cycles > 15 ))                     || { echo "gc-ageprof-check[$label]: retain_none ran ${none_cycles} cycles, too few to reach age bucket 14 — the permanent-root floor is unreadable, so raise the churn" >&2; failed=1; }
  (( none_roots <= 8 ))                      || { echo "gc-ageprof-check[$label]: retain_none permanent-root floor is ${none_roots}, over 8 — either a rooted global was added (raise this bound) or objects are being retained for the whole run" >&2; failed=1; }
  (( none_flat == 1 ))                       || { echo "gc-ageprof-check[$label]: retain_none age buckets 1..14 are not flat at ${none_roots} — something other than a permanent root is surviving cycles" >&2; failed=1; }
  (( none_churn_pct <= 5 ))                  || { echo "gc-ageprof-check[$label]: retain_none churn survivors ${none_churn_pct}% > 5% (marked_age_ge1=${none_ge1}, ${none_roots} root(s) x ${none_cycles} cycles) — objects are surviving cycles that should not" >&2; failed=1; }
  (( all_marked - none_churn_pct >= 40 ))    || { echo "gc-ageprof-check[$label]: separation $(( all_marked - none_churn_pct ))pp < 40pp — the counter does not discriminate" >&2; failed=1; }
  (( none_young >= 90 ))                     || { echo "gc-ageprof-check[$label]: retain_none died_young ${none_young}% < 90% — weak generational hypothesis not reproduced on pure churn" >&2; failed=1; }
  # The store counters are a build flag. Without it the report must say "off", not 0;
  # with it, a workload that stores pairs into a MutVec must count them.
  mkdir -p "$TMPD/rtobj_st"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 -DSPROUT_GC_AGEPROF_STORES -o "$TMPD/rtobj_st/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "gc-ageprof-check: runtime compile failed with -DSPROUT_GC_AGEPROF_STORES ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  st=tests/stdlib/test_mutvec_sort.spr
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$st" > "$TMPD/st.ll" 2>"$TMPD/st.err" \
    || { echo "gc-ageprof-check: compile failed: $st" >&2; cat "$TMPD/st.err" >&2; exit 1; }
  for rt in rtobj rtobj_st; do
    clang "$TMPD/st.ll" "$TMPD/$rt"/*.o {{clang_extra}} -o "$TMPD/st_$rt.bin" 2>"$TMPD/st.err" \
      || { echo "gc-ageprof-check: link failed: $st ($rt)" >&2; cat "$TMPD/st.err" >&2; exit 1; }
    SPROUT_GC_MINOR=0 SPROUT_GC_AGEPROF=1 "$TMPD/st_$rt.bin" > /dev/null 2>"$TMPD/st_$rt.prof" \
      || { echo "gc-ageprof-check: $st failed ($rt)" >&2; tail -5 "$TMPD/st_$rt.prof" >&2; exit 1; }
  done
  grep -q "mut_calls=off ptr_stores=off old_to_young=off " "$TMPD/st_rtobj.prof" \
    || { echo "gc-ageprof-check: default build does not report its store counters as off" >&2; failed=1; }
  stores=$(grep -m1 -o "mut_calls=[0-9]* ptr_stores=[0-9]*" "$TMPD/st_rtobj_st.prof")
  echo "  stores (-DSPROUT_GC_AGEPROF_STORES): ${stores:-none}"
  [[ "$stores" =~ ^mut_calls=[1-9][0-9]*\ ptr_stores=[1-9][0-9]*$ ]] \
    || { echo "gc-ageprof-check: -DSPROUT_GC_AGEPROF_STORES counted no stores on $st" >&2; failed=1; }
  (( failed == 0 )) || exit 1
  echo "==> gc-ageprof-check ✓"

# Pin the adaptive-budget policy (`budget = max((adapt_factor - 1) x B, base - B, floor)`, in bytes), which governs
# with SPROUT_GC_MINOR=0. With minors on the nursery rule governs and the factor only floors it.
# Three properties: 1 and 2 pin the `adapt_factor` default (minors off), 3 pins the share (minors on).
#   1. The DEFAULT collects as sparsely as an explicit F=3, and strictly less often
#      than the old F=2 default.  This is what makes the default a policy and not an
#      accident — an accidental revert to 2.0 fails here.
#   2. On a workload whose live set is below the budget floor, the factor is
#      PROVABLY INERT: cycles/marked/freed are bit-identical at F=2 and F=4.  This is
#      the safety argument for raising the default at all (small programs cannot pay
#      RSS for it), so it is asserted rather than assumed.
#   3. With minors on, the nursery after a minor is SPROUT_GC_NURSERY_SHARE x the heap it left:
#      on test_gc_nursery_share (a 3 MB live list, garbage churn), at share 1 and 2, the median ratio of a minor's alloc_bytes to
#      that heap is the share within 10%.
# Reuses the age-instrument workloads: retain_all holds a 150k-node chain live (live
# set >> floor, so the factor binds), retain_none retains nothing (floor-pinned).
# Cycle counts come from SPROUT_GC_AGEPROF and are deterministic run to run, so the
# assertions can be exact rather than ranged.
[group('test')]
gc-adapt-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  TMPD=$(mktemp -d /tmp/sprout_adapt_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "gc-adapt-check: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  build_one() {
    local name="$1" f="tests/stdlib/$1.spr"
    [ -f "$f" ] || { echo "gc-adapt-check: missing $f" >&2; return 1; }
    "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$f" > "$TMPD/$name.ll" 2>"$TMPD/$name.err" \
      || { echo "gc-adapt-check: compile failed: $f" >&2; cat "$TMPD/$name.err" >&2; return 1; }
    clang "$TMPD/$name.ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$TMPD/$name.bin" 2>"$TMPD/$name.err" \
      || { echo "gc-adapt-check: link failed: $f" >&2; cat "$TMPD/$name.err" >&2; return 1; }
  }
  # Emits "<cycles> <marked_total> <freed_total>" for one binary at one factor.
  # An empty SPROUT_GC_ADAPT_FACTOR means "use the compiled-in default".
  probe() {
    local name="$1" factor="$2" line
    if [ -n "$factor" ]; then export SPROUT_GC_ADAPT_FACTOR="$factor"; else unset SPROUT_GC_ADAPT_FACTOR; fi
    # SPROUT_GC_MINOR=0 is pinned: the assertions below are exact cycle counts, and the
    # minor/major mix would move them.
    line=$(env -u SPROUT_GC_THRESHOLD -u SPROUT_GC_ADAPT_CAP -u SPROUT_GC_UNSCANNED_WEIGHT -u SPROUT_GC_ADAPT_RATIO SPROUT_GC_MINOR=0 SPROUT_GC_AGEPROF=1 "$TMPD/$name.bin" 2>"$TMPD/$name.prof" >"$TMPD/$name.out"; grep -m1 "ageprof.*cycles=" "$TMPD/$name.prof") \
      || { echo "gc-adapt-check: $name emitted no ageprof summary at factor='${factor:-default}'" >&2; return 1; }
    grep -q "SUITE PASSED" "$TMPD/$name.out" \
      || { echo "gc-adapt-check: $name did not pass at factor='${factor:-default}'" >&2; tail -5 "$TMPD/$name.out" >&2; return 1; }
    awk '{ for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] + 0 }
           printf "%d %d %d\n", v["cycles"], v["marked_total"], v["freed_total"] }' <<< "$line"
  }
  build_one test_gc_age_retain_all  || exit 1
  build_one test_gc_age_retain_none || exit 1
  failed=0
  # --- Property 1: the default is the loose factor, not the old 2.0 -------------
  read -r def_cyc def_marked _   < <(probe test_gc_age_retain_all "")  || exit 1
  read -r f2_cyc  f2_marked  _   < <(probe test_gc_age_retain_all 2)   || exit 1
  read -r f3_cyc  f3_marked  _   < <(probe test_gc_age_retain_all 3)   || exit 1
  echo "  retain_all: default cycles=${def_cyc} marked=${def_marked} | F=2 cycles=${f2_cyc} marked=${f2_marked} | F=3 cycles=${f3_cyc} marked=${f3_marked}"
  (( def_cyc == f3_cyc && def_marked == f3_marked )) \
    || { echo "gc-adapt-check: default (cycles=${def_cyc}) does not match F=3 (cycles=${f3_cyc}) — SPROUT_GC_ADAPT_FACTOR default is not 3.0" >&2; failed=1; }
  (( def_cyc < f2_cyc )) \
    || { echo "gc-adapt-check: default collects as often as F=2 (${def_cyc} vs ${f2_cyc}) — the adaptive factor is not taking effect" >&2; failed=1; }
  # Marking is the whole point of the knob: fewer passes over the same live set.
  (( f3_marked * 100 < f2_marked * 70 )) \
    || { echo "gc-adapt-check: F=3 mark work ${f3_marked} is not <70% of F=2's ${f2_marked} — no mark-work reduction" >&2; failed=1; }
  # --- Property 2: below the floor, the factor is inert -------------------------
  none_f2=$(probe test_gc_age_retain_none 2) || exit 1
  none_f4=$(probe test_gc_age_retain_none 4) || exit 1
  echo "  retain_none (floor-pinned): F=2 '${none_f2}' | F=4 '${none_f4}'  (cycles marked freed)"
  [ "$none_f2" = "$none_f4" ] \
    || { echo "gc-adapt-check: floor-pinned workload changed with the factor ('${none_f2}' vs '${none_f4}') — raising the default is NOT free for small-live-set programs" >&2; failed=1; }
  # --- Property 3: with minors on, the share (not the factor) sizes the nursery --
  # After a minor, the next cycle triggers after max(s x B, c x m, floors) more bytes, so its
  # alloc_bytes is s x the B the minor left: `scanned=` plus the default 0.1 (the variable is unset
  # above) times `unscanned=`. A line's budget_bytes=
  # is the trigger THAT cycle hit (printed before the collection sets the next), so it is the one
  # that sized this cycle's nursery. Read the ratio off every pair of consecutive minors where the
  # second's budget is above the base (the first cycle's), so the base floor did not size the
  # nursery, and take the median: it must be s within 10%. The cycle COUNT is not the check: the share also moves
  # where the majors fall, which sets the steady heap, so the count is not monotone in s
  # (docs/gates.md).
  build_one test_gc_nursery_share || exit 1
  # A crashed run has fewer cycles, so rc and the verdict are checked. Prints "<pairs> <median>".
  # share_ratio <share>
  share_ratio() {
    local share="$1" rc tag="share$1"
    env -u SPROUT_GC_ADAPT_FACTOR -u SPROUT_GC_THRESHOLD -u SPROUT_GC_ADAPT_CAP -u SPROUT_GC_UNSCANNED_WEIGHT SPROUT_GC_MINOR=1 SPROUT_GC_NURSERY_SHARE="$share" SPROUT_DEBUG_GC=1 \
      "$TMPD/test_gc_nursery_share.bin" >"$TMPD/$tag.out" 2>"$TMPD/$tag.err"
    rc=$?
    if [ "$rc" != 0 ] || ! grep -q "SUITE PASSED" "$TMPD/$tag.out"; then
      echo "gc-adapt-check: test_gc_nursery_share failed at SHARE=$share (rc=$rc)" >&2; tail -5 "$TMPD/$tag.out" "$TMPD/$tag.err" >&2
      return 1
    fi
    awk '/\[sprout gc\] cycle=/ {
           delete v
           for (i = 1; i <= NF; i++) { n = split($i, kv, "="); if (n == 2) v[kv[1]] = kv[2] }
           if (!base) base = v["budget_bytes"]
           if (v["kind"] == "minor" && pk == "minor" && ph > 0 && v["budget_bytes"] > base) printf "%.4f\n", v["alloc_bytes"] / ph
           pk = v["kind"]; ph = v["scanned"] + 0.1 * v["unscanned"]
         }' "$TMPD/$tag.err" | sort -g | awk '{ a[NR] = $1 } END { printf "%d %s\n", NR, a[int((NR + 1) / 2)] }'
  }
  for share in 1 2; do
    read -r pairs med < <(share_ratio "$share") || exit 1
    echo "  nursery_share, minors on SHARE=${share}: alloc_bytes / prior B, median ${med} over ${pairs} pairs"
    awk -v m="$med" -v s="$share" -v n="$pairs" 'BEGIN { exit !(n >= 8 && m >= 0.9 * s && m <= 1.1 * s) }' \
      || { echo "gc-adapt-check: SHARE=${share}: median ${med} over ${pairs} pairs is not within 10% of ${share} (or under 8 pairs) — the nursery is not s x heap" >&2; failed=1; }
  done
  (( failed == 0 )) || exit 1
  echo "==> gc-adapt-check ✓"

# The generational write barrier, checked under minor collections (docs/gc-generational-v0.md
# §14.4, §14.5; docs/gates.md). One program per barrier site Sprout can drive (tests/gc_gen/), run
# with SPROUT_GC_MINOR=1 SPROUT_GC_GENCHECK=1 SPROUT_GC_STRESS=1: every allocation collects, so a
# store without its barrier is caught by the verifier within a few allocations. Each program must
# print the exact stdout in its sidecar tests/gc_gen/<name>.out, and must have run minor
# collections. The default arm is the shipped default (K=3, s=1, c=2, occupancy maps, §5.7) under
# GENCHECK, SPROUT_FL_VERIFY=1 and HDRCHECK. Also run with SPROUT_GC_LINEAGE=1 (same flags, same
# output) and with the mode off, where the output must be the same. SPROUT_GC_GENCHECK=1 also runs
# the exact-total walk of the byte totals after every sweep (docs/gc-byte-trigger-v0.md §6), with
# minors off too. The nursery share is not varied here: under STRESS
# every allocation collects, and without it these programs run no minor at either share.
# The two analysis helpers are static and need a live analysis service to reach from Sprout, so a C case covers
# them (tests/c_runtime/analysis_strings.c).
[group('test')]
gc-gen-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  TMPD=$(mktemp -d /tmp/sprout_gcgen_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "gc-gen-check: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  build_one() { # build_one <src> <name>: compile and link to $TMPD/<name>.bin; nonzero on failure
    "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$1" > "$TMPD/$2.ll" 2>"$TMPD/$2.err" \
      || { echo "gc-gen-check: compile failed: $1" >&2; cat "$TMPD/$2.err" >&2; return 1; }
    clang "$TMPD/$2.ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$TMPD/$2.bin" 2>"$TMPD/$2.err" \
      || { echo "gc-gen-check: link failed: $1" >&2; cat "$TMPD/$2.err" >&2; return 1; }
  }
  report_mismatch() { # report_mismatch <name> <description> <actual-file>
    echo "gc-gen-check: $1 $2" >&2
    echo "  expected: $(cat "tests/gc_gen/$1.out")" >&2
    echo "  actual:   $(cat "$3")" >&2
  }
  failed=0
  min_minors=20  # fewer minor collections than this means the barrier was not exercised
  for f in tests/gc_gen/*.spr; do
    name=$(basename "$f" .spr)
    case "$name" in *_nostress) continue ;; esac  # run below, without STRESS
    want_file="tests/gc_gen/$name.out"
    [ -f "$want_file" ] || { echo "gc-gen-check: missing $want_file (the expected stdout of $f)" >&2; failed=1; continue; }
    build_one "$f" "$name" || { failed=1; continue; }
    # Occupancy maps (docs/gc-stage2-v0.md §5.7): GENCHECK walks every region by slotmap and
    # checks the maps, counts and buffer lists; FL_VERIFY checks the cursors, the tail lists and
    # each allocation's extent (premise 12); HDRCHECK walks each run of `occ` by headers.
    # Same stdout, with the minor-count floor.
    SPROUT_FL_VERIFY=1 SPROUT_GC_HDRCHECK=1 SPROUT_GC_MINOR=1 SPROUT_GC_GENCHECK=1 SPROUT_GC_STRESS=1 SPROUT_DEBUG_GC=1 \
      "$TMPD/$name.bin" > "$TMPD/$name.out" 2>"$TMPD/$name.gc"
    rc=$?
    if [ "$rc" != 0 ] || ! cmp -s "$want_file" "$TMPD/$name.out"; then
      report_mismatch "$name" "failed under FL_VERIFY=1 HDRCHECK=1 MINOR=1 GENCHECK=1 STRESS=1 (rc=$rc)" "$TMPD/$name.out"
      grep -A4 'GENCHECK\|FL_VERIFY\|HDRCHECK' "$TMPD/$name.gc" | head -8 >&2
      failed=1; continue
    fi
    minors=$(grep -c 'kind=minor' "$TMPD/$name.gc")
    majors=$(grep -c 'kind=major' "$TMPD/$name.gc")
    echo "  $name: ok ($minors minor, $majors major collections)"
    (( minors >= min_minors )) \
      || { echo "gc-gen-check: $name ran only $minors minor collections; the barrier was not exercised" >&2; failed=1; }
    # A byte-total program names the payload it promotes in a `# gc-gen-payload: <field>>=<bytes>`
    # header (field: scanned or unscanned). The cycle lines must show it for at least four
    # collections in a row (promotion takes three) and a minor must run in that stretch, so the
    # walk saw a minor over an old payload and the case cannot pass because none ran.
    for cond in $(sed -n 's/^# gc-gen-payload: //p' "$f"); do
      fld=${cond%%>=*}; need=${cond##*>=}
      awk -v fld="$fld" -v need="$need" '
        /^\[sprout gc\] cycle=/ {
          v = -1; k = ""
          for (i = 1; i <= NF; i++) { split($i, kv, "="); if (kv[1] == fld) v = kv[2] + 0; if (kv[1] == "kind") k = kv[2] }
          if (v >= need) { held++; if (k == "minor" && held >= 4) seen = 1 } else held = 0
        }
        END { exit seen ? 0 : 1 }' "$TMPD/$name.gc" \
        || { echo "gc-gen-check: $name: no minor ran while $fld stayed >= $need for four collections" >&2; failed=1; }
    done
    # Lineage keeps a dead OBJ as a corpse: a `slotmap` start kept in `oldocc`, through majors too
    # (§5.7).
    SPROUT_GC_LINEAGE=1 SPROUT_GC_MINOR=1 SPROUT_GC_GENCHECK=1 SPROUT_GC_STRESS=1 \
      "$TMPD/$name.bin" > "$TMPD/$name.mode.out" 2>"$TMPD/$name.mode.err"
    rc=$?
    if [ "$rc" != 0 ] || ! cmp -s "$want_file" "$TMPD/$name.mode.out"; then
      report_mismatch "$name" "failed under MINOR=1 GENCHECK=1 STRESS=1 SPROUT_GC_LINEAGE=1 (rc=$rc)" "$TMPD/$name.mode.out"
      grep -A4 'GENCHECK\|FL_VERIFY' "$TMPD/$name.mode.err" | head -8 >&2
      failed=1
    fi
    # Minors off: GENCHECK is read for the byte-total walk alone (docs/gc-byte-trigger-v0.md §6).
    SPROUT_GC_MINOR=0 SPROUT_GC_GENCHECK=1 SPROUT_GC_STRESS=1 "$TMPD/$name.bin" > "$TMPD/$name.off" 2>"$TMPD/$name.off.err"
    cmp -s "$want_file" "$TMPD/$name.off" \
      || { report_mismatch "$name" "differs with SPROUT_GC_MINOR=0 GENCHECK=1 SPROUT_GC_STRESS=1" "$TMPD/$name.off"
           grep 'GENCHECK' "$TMPD/$name.off.err" | head -4 >&2; failed=1; }
    SPROUT_GC_MINOR=0 SPROUT_GC_GENCHECK=1 "$TMPD/$name.bin" > "$TMPD/$name.off" 2>"$TMPD/$name.off.err"
    cmp -s "$want_file" "$TMPD/$name.off" \
      || { report_mismatch "$name" "differs with SPROUT_GC_MINOR=0 GENCHECK=1" "$TMPD/$name.off"
           grep 'GENCHECK' "$TMPD/$name.off.err" | head -4 >&2; failed=1; }
  done
  # `*_nostress` programs build too large a live heap to collect on every allocation. They reach
  # what STRESS cannot: premise 12's cursors (checked by FL_VERIFY at every allocation) need a
  # cursor that advanced past a region, which a collection per allocation resets. Stdout is
  # compared; no minor-count floor.
  for f in tests/gc_gen/*_nostress.spr; do
    name=$(basename "$f" .spr)
    want_file="tests/gc_gen/$name.out"
    [ -f "$want_file" ] || { echo "gc-gen-check: missing $want_file (the expected stdout of $f)" >&2; failed=1; continue; }
    build_one "$f" "$name" || { failed=1; continue; }
    ok=1
    for mode in "SPROUT_GC_MINOR=1" \
                "SPROUT_GC_MINOR=1 SPROUT_FL_VERIFY=1"; do
      # shellcheck disable=SC2086
      env $mode SPROUT_GC_GENCHECK=1 "$TMPD/$name.bin" > "$TMPD/$name.mode.out" 2>"$TMPD/$name.mode.err"
      rc=$?
      if [ "$rc" != 0 ] || ! cmp -s "$want_file" "$TMPD/$name.mode.out"; then
        report_mismatch "$name" "failed under GENCHECK=1 $mode (rc=$rc)" "$TMPD/$name.mode.out"
        grep 'GENCHECK\|FL_VERIFY' "$TMPD/$name.mode.err" | head -4 >&2
        failed=1; ok=0
      fi
    done
    [ "$ok" = 1 ] && echo "  $name: ok"
  done
  clang tests/c_runtime/analysis_strings.c runtime/sprout_scheduler.c runtime/sprout_poll.c -O1 -g -D_GNU_SOURCE {{clang_extra}} \
      -o "$TMPD/analysis.bin" 2>"$TMPD/analysis.err" \
    || { echo "gc-gen-check: analysis_strings.c failed to build" >&2; cat "$TMPD/analysis.err" >&2; exit 1; }
  SPROUT_GC_MINOR=1 SPROUT_GC_GENCHECK=1 SPROUT_DEBUG_GC=1 "$TMPD/analysis.bin" stress > "$TMPD/analysis.out" 2>"$TMPD/analysis.gc"
  rc=$?
  if [ "$rc" != 0 ] || [ "$(cat "$TMPD/analysis.out")" != "analysis-stress" ]; then
    echo "gc-gen-check: the analysis helpers failed under MINOR=1 GENCHECK=1 (rc=$rc)" >&2
    head -8 "$TMPD/analysis.gc" >&2
    failed=1
  else
    minors=$(grep -c 'kind=minor' "$TMPD/analysis.gc")
    echo "  analysis helpers (C case): ok ($minors minor collections)"
    (( minors >= min_minors )) \
      || { echo "gc-gen-check: the analysis helpers ran only $minors minor collections; the barrier was not exercised" >&2; failed=1; }
  fi
  (( failed == 0 )) || exit 1
  echo "==> gc-gen-check ✓"

# Peak memory of the repros of the old object-counting trigger (tests/gc_bytes/,
# docs/gc-byte-trigger-v0.md §6).
# Each program prints the stdout of its sidecar tests/gc_bytes/<name>.out and must stay under its
# bound in MiB. The metric is per OS: macOS reads "peak memory footprint" from `time -l` (bytes),
# because libmalloc returns freed medium blocks lazily and max RSS swings 19-97 MiB on one
# program; Linux reads max RSS from `time -v` (KiB). Also asserts the bad-major streak wait and
# the unit cases of the size variables (docs/gates.md §Byte trigger repros).
[group('test')]
gc-bytes-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  TMPD=$(mktemp -d /tmp/sprout_gcbytes_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  case "$(uname -s)" in Darwin) TIME_FLAG=-l ;; *) TIME_FLAG=-v ;; esac
  [ -x /usr/bin/time ] || { echo "gc-bytes-check: /usr/bin/time not found (apt: time)" >&2; exit 1; }
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "gc-bytes-check: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  if [ "$TIME_FLAG" = -l ]; then METRIC="peak footprint"; else METRIC="peak RSS"; fi
  peak_mib() { # <time output> -> the OS's peak metric in MiB
    if [ "$TIME_FLAG" = -l ]; then
      awk '/peak memory footprint/ { printf "%.1f\n", $1 / 1048576 }' "$1"
    else
      awk -F': ' '/Maximum resident set size/ { printf "%.1f\n", $2 / 1024 }' "$1"
    fi
  }
  # <name>:<bound MiB>. live = 64 for the buffer rows and 256 for accumulate.
  #   churn rows            < 64 (bytes, foreign buffer, string, builder, vec)
  #   big_live_buffer       < live + 64
  #   buffer_window         < 192 = live 64 + one streak wait 64 + window 4 x 8 + 32 slack (the test header)
  #   accumulate            < 2 x live + 64
  CASES=(
    test_gc_bytes_churn:64
    test_gc_buffer_churn:64
    test_gc_string_churn:64
    test_gc_builder_churn:64
    test_gc_vec_churn:64
    test_gc_big_live_buffer:128
    test_gc_big_live_buffer_string:128
    test_gc_buffer_window:192
    test_gc_accumulate:576
  )
  failed=0
  for c in "${CASES[@]}"; do
    name=${c%%:*}; bound=${c##*:}
    src="tests/gc_bytes/$name.spr"
    "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$src" > "$TMPD/$name.ll" 2>"$TMPD/$name.err" \
      || { echo "gc-bytes-check: compile failed: $src" >&2; cat "$TMPD/$name.err" >&2; failed=1; continue; }
    clang "$TMPD/$name.ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$TMPD/$name.bin" 2>"$TMPD/$name.err" \
      || { echo "gc-bytes-check: link failed: $src" >&2; cat "$TMPD/$name.err" >&2; failed=1; continue; }
    env -u SPROUT_GC_THRESHOLD -u SPROUT_GC_MINOR -u SPROUT_GC_ADAPT_RATIO -u SPROUT_GC_ADAPT_CAP -u SPROUT_GC_UNSCANNED_WEIGHT \
      SPROUT_DEBUG_GC=1 /usr/bin/time "$TIME_FLAG" "$TMPD/$name.bin" > "$TMPD/$name.out" 2>"$TMPD/$name.time"
    rc=$?
    if [ "$rc" != 0 ] || ! cmp -s "tests/gc_bytes/$name.out" "$TMPD/$name.out"; then
      echo "gc-bytes-check: $name: rc=$rc, expected $(cat "tests/gc_bytes/$name.out"), got $(cat "$TMPD/$name.out")" >&2
      failed=1; continue
    fi
    peak=$(peak_mib "$TMPD/$name.time")
    # An empty reading would compare as the string "" < bound and pass.
    if ! [[ "$peak" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
      echo "gc-bytes-check: $name: no $METRIC reading in the time output: $(head -c 300 "$TMPD/$name.time")" >&2
      failed=1; continue
    fi
    cycles=$(grep -c '^\[sprout gc\] cycle=' "$TMPD/$name.time")
    if awk -v r="$peak" -v b="$bound" 'BEGIN { exit !(r < b) }'; then
      echo "  $name: ok ($METRIC ${peak} MiB < ${bound}; $((cycles - 1)) collections before exit)"
    else
      echo "gc-bytes-check: $name: $METRIC ${peak} MiB, bound ${bound} MiB" >&2
      failed=1
    fi
  done
  # Bad-major streak (§4.4 "Next major"): 4,096 chunks promoted and never freed. A major that frees
  # little marks itself bad and the next waits for the bytes its streak promoted, so the log shows
  # `major=bad`, the livelock warning stays quiet, and the majors stay at the 19-minor backstop's rate
  # (one in 20 collections) plus ten, about log2(256 MiB / 1 MiB base) bad majors as each wait doubles.
  # 8 majors in 47 collections measured (6 bad); with no wait the promoted-bytes rule alone runs 16.
  name=test_gc_accumulate
  env -u SPROUT_GC_THRESHOLD -u SPROUT_GC_MINOR -u SPROUT_GC_ADAPT_RATIO -u SPROUT_GC_ADAPT_CAP -u SPROUT_GC_UNSCANNED_WEIGHT \
    SPROUT_DEBUG_GC=1 "$TMPD/$name.bin" > /dev/null 2>"$TMPD/$name.gc"
  cycles=$(grep -c '^\[sprout gc\] cycle=' "$TMPD/$name.gc")
  majors=$(grep -c ' kind=major' "$TMPD/$name.gc")
  bad=$(grep -c ' major=bad' "$TMPD/$name.gc")
  max_majors=$(( cycles / 19 + 10 ))
  if (( majors > max_majors )) || (( bad < 1 )) || grep -q 'livelock' "$TMPD/$name.gc"; then
    echo "gc-bytes-check: $name streak: $majors majors in $cycles collections (want <= $max_majors), $bad bad (want >= 1), livelock lines: $(grep -c livelock "$TMPD/$name.gc")" >&2
    failed=1
  else
    echo "  $name streak: ok ($majors majors in $cycles collections, $bad bad)"
  fi
  # The window's dead old buffers are freed by majors: after the first, bad one a good major empties
  # the streak (§4.4).
  good=$(grep -c ' major=good' "$TMPD/test_gc_buffer_window.time")
  if (( good < 3 )); then
    echo "gc-bytes-check: test_gc_buffer_window: $good good majors (want >= 3)" >&2
    failed=1
  fi
  # Units (§4.5): a size knob takes B, KiB, MiB or GiB; a bare number is refused at startup, 0/off keep
  # their meaning, and the weight must lie in [0, 1]. units_probe allocates ~60 MB of small lists.
  name=units_probe
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "tests/gc_bytes/$name.spr" > "$TMPD/$name.ll" 2>"$TMPD/$name.err" \
    && clang "$TMPD/$name.ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$TMPD/$name.bin" 2>"$TMPD/$name.err" \
    || { echo "gc-bytes-check: units probe did not build" >&2; cat "$TMPD/$name.err" >&2; exit 1; }
  # units_run <label> <expect: ok|fail> <ENV=V ...>: runs the probe with the GC variables it does not
  # name unset; prints the collections that were not the exit one into $UNITS_CYCLES.
  UNITS_CYCLES=0
  units_run() {
    local label=$1 expect=$2; shift 2
    env -u SPROUT_GC_THRESHOLD -u SPROUT_GC_ADAPT_CAP -u SPROUT_GC_UNSCANNED_WEIGHT -u SPROUT_GC_ADAPT_RATIO -u SPROUT_GC_MINOR \
      "$@" SPROUT_DEBUG_GC=1 "$TMPD/$name.bin" > "$TMPD/$name.out" 2>"$TMPD/$name.gc"
    local rc=$?
    UNITS_CYCLES=$(grep '^\[sprout gc\] cycle=' "$TMPD/$name.gc" | grep -vc 'reason=atexit')
    if [ "$expect" = ok ] && { [ "$rc" != 0 ] || ! cmp -s "tests/gc_bytes/$name.out" "$TMPD/$name.out"; }; then
      echo "gc-bytes-check: units: $label: expected success, rc=$rc: $(head -c 200 "$TMPD/$name.gc")" >&2; return 1
    fi
    if [ "$expect" = fail ] && [ "$rc" = 0 ]; then
      echo "gc-bytes-check: units: $label: expected a startup failure, got rc=0" >&2; return 1
    fi
    return 0
  }
  units_msg() { grep -q -- "$1" "$TMPD/$name.gc" || { echo "gc-bytes-check: units: message lacks '$1': $(head -c 300 "$TMPD/$name.gc")" >&2; return 1; }; }
  units_fail=0
  units_run "THRESHOLD=4096 (bare number)" fail SPROUT_GC_THRESHOLD=4096 \
    && units_msg 'SPROUT_GC_THRESHOLD=4096: needs a unit (B, KiB, MiB, GiB), e.g. 4MiB; 0 or off collects only at exit' || units_fail=1
  units_run "ADAPT_CAP=4096 (bare number)" fail SPROUT_GC_ADAPT_CAP=4096 \
    && units_msg 'SPROUT_GC_ADAPT_CAP=4096: needs a unit (B, KiB, MiB, GiB), e.g. 4MiB; 0 means no cap' || units_fail=1
  units_run "THRESHOLD=4MiB" ok SPROUT_GC_THRESHOLD=4MiB || units_fail=1
  (( UNITS_CYCLES >= 1 )) || { echo "gc-bytes-check: units: THRESHOLD=4MiB never collected" >&2; units_fail=1; }
  units_run "ADAPT_CAP=64MiB" ok SPROUT_GC_ADAPT_CAP=64MiB || units_fail=1
  units_run "THRESHOLD=0" ok SPROUT_GC_THRESHOLD=0 || units_fail=1
  (( UNITS_CYCLES == 0 )) || { echo "gc-bytes-check: units: THRESHOLD=0 collected $UNITS_CYCLES times before exit" >&2; units_fail=1; }
  units_run "THRESHOLD=off" ok SPROUT_GC_THRESHOLD=off || units_fail=1
  (( UNITS_CYCLES == 0 )) || { echo "gc-bytes-check: units: THRESHOLD=off collected $UNITS_CYCLES times before exit" >&2; units_fail=1; }
  units_run "THRESHOLD=0MiB (zero with a unit)" ok SPROUT_GC_THRESHOLD=0MiB || units_fail=1
  (( UNITS_CYCLES == 0 )) || { echo "gc-bytes-check: units: THRESHOLD=0MiB collected $UNITS_CYCLES times before exit" >&2; units_fail=1; }
  units_run "THRESHOLD=0B (zero with a unit)" ok SPROUT_GC_THRESHOLD=0B || units_fail=1
  (( UNITS_CYCLES == 0 )) || { echo "gc-bytes-check: units: THRESHOLD=0B collected $UNITS_CYCLES times before exit" >&2; units_fail=1; }
  units_run "THRESHOLD=0xyz (zero with no unit)" fail SPROUT_GC_THRESHOLD=0xyz || units_fail=1
  units_run "ADAPT_CAP=0" ok SPROUT_GC_ADAPT_CAP=0 || units_fail=1
  units_run "ADAPT_CAP=0MiB (zero with a unit)" ok SPROUT_GC_ADAPT_CAP=0MiB || units_fail=1
  units_run "UNSCANNED_WEIGHT=2" fail SPROUT_GC_UNSCANNED_WEIGHT=2 \
    && units_msg 'SPROUT_GC_UNSCANNED_WEIGHT=2: must be between 0 and 1' || units_fail=1
  units_run "UNSCANNED_WEIGHT=0.5" ok SPROUT_GC_UNSCANNED_WEIGHT=0.5 || units_fail=1
  (( units_fail == 0 )) && echo "  units: ok" || failed=1
  (( failed == 0 )) || exit 1
  echo "==> gc-bytes-check ✓"

# Setter lint (docs/gc-byte-trigger-v0.md §6, docs/gates.md §GC setter lint): payload pointers and
# sizes of Bytes, Builder and Vector change only inside their setters, and
# sprout_realloc_vector_data has one caller. The self-test plants a violation in a copy of the
# runtime and demands the lint fail.
[group('smoke')]
gc-setter-lint:
  bash scripts/gc_setter_lint.sh
  bash scripts/gc_setter_lint.sh --self-test

# Vacuity gate (docs/gc-byte-trigger-v0.md §6, docs/gates.md §GC vacuity gate): every program in
# tests/gc_vacuity.list shows a collection before exit at the default trigger, so a rooting test
# cannot stop collecting without a failure. The self-test requires a program that never collects
# to fail it.
[group('smoke')]
gc-vacuity-check: bootstrap-from-seed
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/gc_vacuity_check.sh
  SPROUT_STAGE1="{{build_dir}}/compile_driver_bin_stage1" bash scripts/gc_vacuity_check.sh --self-test

# The allocation-trace recorder (-DSPROUT_GC_ALLOCTRACE, docs/compiler-internals.md): runs a few
# programs with the trace on and checks each trace with `bench/gc_place/replay --check` (every free
# names a live allocation, allocs - frees equals heap_after at every collection end, vector tail
# and buffer records are well formed). Each trace must end with the atexit collection's end
# record, whose cycle is the run's last, and the program's stdout must be what it is without the
# flag. Covers minors off, minors on, collect-every-allocation and large objects; the sweep
# writes the F records from the occupancy maps.
[group('test')]
gc-alloctrace-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  TMPD=$(mktemp -d /tmp/sprout_alloctrace_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  mkdir -p "$TMPD/rtobj"
  clang bench/gc_place/replay.c -O2 -Wall -Wextra -o "$TMPD/replay" 2>"$TMPD/rt.err" \
    || { echo "gc-alloctrace-check: replay.c failed to build" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 -DSPROUT_GC_ALLOCTRACE {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "gc-alloctrace-check: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  build_one() { # build_one <src> <name>
    "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$1" > "$TMPD/$2.ll" 2>"$TMPD/$2.err" \
      || { echo "gc-alloctrace-check: compile failed: $1" >&2; cat "$TMPD/$2.err" >&2; return 1; }
    clang "$TMPD/$2.ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$TMPD/$2.bin" 2>"$TMPD/$2.err" \
      || { echo "gc-alloctrace-check: link failed: $1" >&2; cat "$TMPD/$2.err" >&2; return 1; }
  }
  SUMMARY=""
  field() { grep -o "$1=[0-9]*" <<<"$SUMMARY" | head -1 | cut -d= -f2; }
  # run_case <name> <label> [ENV=V ...]: sets SUMMARY, returns nonzero (after saying why) on failure.
  run_case() {
    local name="$1" label="$2" tag="$1.$2" spat want last
    shift 2
    spat="$TMPD/$tag.spat"
    env "$@" SPROUT_DEBUG_GC=1 SPROUT_GC_ALLOCTRACE="$spat" "$TMPD/$name.bin" > "$TMPD/$tag.out" 2>"$TMPD/$tag.gc" \
      || { echo "gc-alloctrace-check: $tag: program failed" >&2; tail -5 "$TMPD/$tag.gc" >&2; return 1; }
    want="tests/gc_gen/$name.out"
    if [ -f "$want" ]; then
      cmp -s "$want" "$TMPD/$tag.out" || { echo "gc-alloctrace-check: $tag: stdout differs from $want" >&2; return 1; }
    else
      grep -q "SUITE PASSED" "$TMPD/$tag.out" || { echo "gc-alloctrace-check: $tag: SUITE PASSED missing" >&2; return 1; }
    fi
    SUMMARY=$("$TMPD/replay" --check "$spat" 2>&1) \
      || { echo "gc-alloctrace-check: $tag: $SUMMARY" >&2; return 1; }
    last=$(grep '^\[sprout gc\] cycle=' "$TMPD/$tag.gc" | tail -1)
    [[ "$last" == *"reason=atexit"* && "$last" == *" cycle=$(field last_cycle) "* && "$SUMMARY" == *"ends_with=E" ]] \
      || { echo "gc-alloctrace-check: $tag: trace does not end with the atexit collection (last log line: $last; $SUMMARY)" >&2; return 1; }
    echo "  $tag: $SUMMARY"
  }
  failed=0
  build_one tests/gc_gen/inline_tail_reuse.spr inline_tail_reuse || exit 1
  for case in "holes|" "holes_minor0|SPROUT_GC_MINOR=0" "holes_stress|SPROUT_GC_STRESS=1"; do
    # shellcheck disable=SC2086
    run_case inline_tail_reuse "${case%%|*}" ${case#*|} || { failed=1; continue; }
    # This program grows inline vectors out of line: T and B records must appear.
    (( $(field tails) > 0 && $(field vec_out) > 0 )) \
      || { echo "gc-alloctrace-check: inline_tail_reuse.${case%%|*}: no T/B records, the inline-tail path was not traced" >&2; failed=1; }
  done
  build_one tests/gc_gen/vector_push.spr vector_push || exit 1
  run_case vector_push holes_stress SPROUT_GC_STRESS=1 || failed=1
  build_one tests/gc_gen/region_empty_minor.spr region_empty_minor || exit 1
  run_case region_empty_minor holes_stress SPROUT_GC_STRESS=1 || failed=1
  # Minors and majors without STRESS, and objects past the large-slot threshold.
  build_one tests/stdlib/test_gc_large_object_arena.spr test_gc_large_object_arena || exit 1
  for case in "holes|" "holes_minor0|SPROUT_GC_MINOR=0" "holes_stress|SPROUT_GC_STRESS=1"; do
    # shellcheck disable=SC2086
    run_case test_gc_large_object_arena "${case%%|*}" ${case#*|} || { failed=1; continue; }
    (( $(field large) > 0 )) \
      || { echo "gc-alloctrace-check: test_gc_large_object_arena.${case%%|*}: no large allocation in the trace" >&2; failed=1; }
    if [ "${case%%|*}" = holes ]; then
      (( $(field major) > 0 && $(field minor_young) > 0 )) \
        || { echo "gc-alloctrace-check: test_gc_large_object_arena.${case%%|*}: expected both major and young-only minor collections" >&2; failed=1; }
    fi
  done
  (( failed == 0 )) || exit 1
  echo "==> gc-alloctrace-check ✓"

# The trigger's footprint floor (docs/gc-trigger-v0.md §6.2, in bytes by docs/gc-byte-trigger-v0.md
# §4.4): after each sweep the next budget is at least `(slot_live + free_bytes) / 3`, where
# `free_bytes` is the granules below the bump marks that no object holds (`free_bytes=` on the
# SPROUT_DEBUG_GC cycle line). Known answers, under the DEFAULT trigger:
#   1. It is ON: test_gc_walk_sparse, minors off, runs at least 2x fewer collections than with
#      SPROUT_GC_THRESHOLD=1MiB pinned (the default base, floor off): 37 against 87. That is the
#      `pinned` mode below. The pool is 7.29 MB behind ~1,560 survivors, so the floor is 2.33 MiB
#      against the 1 MiB base: a ratio of 2.35, and 1.0 with the floor off.
#   2. It SETTLES: test_gc_trigger_adversary's footprint (free_bytes + heap_bytes_after) stops
#      growing, with minor collections on and off. A floor that counts free slots by class demand
#      grows it ~100,000 slots a cycle there instead. Free alone is not the footprint under minors:
#      a major moves the dead old objects a minor kept from the heap into the free pool.
#   3. It settles with the nursery rule, which is the default with minors on: it sizes every
#      collection, so the floor is its lower bound before a major and at it. The `share` mode
#      repeats the check at SPROUT_GC_NURSERY_SHARE=0.5.
# The probes clear the GC tuning env (SPROUT_GC_NURSERY_SHARE too); SPROUT_GC_THRESHOLD turns the floor off (§12 Q5).
[group('test')]
gc-trigger-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  TMPD=$(mktemp -d /tmp/sprout_trigger_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "gc-trigger-check: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  # run <test> [default|0|1|share|pinned]: SPROUT_GC_MINOR unset (the default) or set; `share` is
  # minors on with SPROUT_GC_NURSERY_SHARE=0.5; `pinned` is minors off with SPROUT_GC_THRESHOLD
  # set, which turns the floor off. Log: <test>.<mode>.log.
  run() {
    local name="$1" mode="${2:-default}" f="tests/stdlib/$1.spr" menv=(-u SPROUT_GC_MINOR)
    case "$mode" in
      default) ;;
      share)      menv=(SPROUT_GC_MINOR=1 SPROUT_GC_NURSERY_SHARE=0.5) ;;
      pinned)     menv=(SPROUT_GC_MINOR=0 SPROUT_GC_THRESHOLD=1MiB) ;;
      *)          menv=("SPROUT_GC_MINOR=$mode") ;;
    esac
    [ -f "$f" ] || { echo "gc-trigger-check: missing $f" >&2; return 1; }
    "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$f" > "$TMPD/$name.ll" 2>"$TMPD/$name.err" \
      || { echo "gc-trigger-check: compile failed: $f" >&2; cat "$TMPD/$name.err" >&2; return 1; }
    clang "$TMPD/$name.ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$TMPD/$name.bin" 2>"$TMPD/$name.err" \
      || { echo "gc-trigger-check: link failed: $f" >&2; cat "$TMPD/$name.err" >&2; return 1; }
    env -u SPROUT_GC_THRESHOLD -u SPROUT_GC_ADAPT_FACTOR -u SPROUT_GC_ADAPT_RATIO -u SPROUT_GC_ADAPT_CAP -u SPROUT_GC_UNSCANNED_WEIGHT \
      -u SPROUT_GC_LINEAGE -u SPROUT_GC_STRESS -u SPROUT_GC_NURSERY_SHARE "${menv[@]}" SPROUT_DEBUG_GC=1 "$TMPD/$name.bin" > "$TMPD/$name.out" 2>"$TMPD/$name.$mode.log" \
      || { echo "gc-trigger-check: $name ($mode) failed" >&2; tail -5 "$TMPD/$name.$mode.log" >&2; return 1; }
    grep -q "SUITE PASSED" "$TMPD/$name.out" \
      || { echo "gc-trigger-check: $name did not pass" >&2; tail -5 "$TMPD/$name.out" >&2; return 1; }
  }
  # pool <test> <mode>: "<cycles> <footprint at the middle cycle> <at the last>", atexit
  # excluded. The footprint is free + heap_after.
  pool() {
    run "$1" "$2" || return 1
    awk -v n="$1" '/^\[sprout gc\] cycle=/ && !/reason=atexit/ {
           delete v
           for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
           if (!("free_bytes" in v)) { print "gc-trigger-check: " n ": cycle " v["cycle"] " has no free_bytes= field" > "/dev/stderr"; bad = 1; exit 1 }
           f[++c] = v["free_bytes"] + v["heap_bytes_after"]
         }
         END {
           if (bad) exit 1
           if (c < 10) { print "gc-trigger-check: " n ": " c " cycles, too few to see a trend" > "/dev/stderr"; exit 1 }
           printf "%d %d %d\n", c, f[int(c / 2)], f[c]
         }' "$TMPD/$1.$2.log"
  }
  # cycles <test> <mode>: the collection count, atexit excluded.
  cycles() {
    run "$1" "$2" || return 1
    grep '^\[sprout gc\] cycle=' "$TMPD/$1.$2.log" | grep -vc 'reason=atexit'
  }
  failed=0
  if sp_on=$(cycles test_gc_walk_sparse 0) && sp_off=$(cycles test_gc_walk_sparse pinned); then
    echo "  walk_sparse : minors off, collections with the floor=${sp_on}, floor off (pinned)=${sp_off}"
    (( sp_on > 0 && 2 * sp_on <= sp_off )) \
      || { echo "gc-trigger-check: walk_sparse ran ${sp_on} collections with the floor, ${sp_off} without — the footprint floor is not raising the threshold" >&2; failed=1; }
  else failed=1; fi
  for mode in default 0 share; do
    if read -r ad_c ad_mid ad_end < <(pool test_gc_trigger_adversary "$mode"); then
      echo "  adversary   : minor=${mode} cycles=${ad_c} free+heap at middle=${ad_mid} at end=${ad_end}"
      (( ad_end - ad_mid <= ad_mid / 50 )) \
        || { echo "gc-trigger-check: adversary footprint grew ${ad_mid} -> ${ad_end} over the second half (minor=${mode}) — the floor does not settle" >&2; failed=1; }
    else failed=1; fi
  done
  (( failed == 0 )) || exit 1
  echo "==> gc-trigger-check ✓"

# Prove the O(1) arena lookup path is actually TAKEN, and that its fallback works.
# This gate exists because the optimisation is invisible to every other test: if the
# reservation fails or is mis-sized, `region_find` silently reverts to the binary
# search and the whole change becomes a no-op that still passes the full suite.
# (Same failure shape as the PR #48 freelist oracle — an instrument that never
# reaches its state looks identical to one that works.)
#
# Asserts both directions:
#   1. Default: normal regions live in the arena (arena_regions > 0) and NOTHING
#      overflowed (overflow_regions == 0), so lookups take the shift path.
#   2. SPROUT_GC_ARENA_MB=0: the arena is disabled, everything overflows, and the
#      workload still passes — the graceful-degradation path is executed, not assumed.
[group('test')]
gc-arena-check: bootstrap-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  TMPD=$(mktemp -d /tmp/sprout_arena_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  mkdir -p "$TMPD/rtobj"
  for rtsrc in {{runtime_src}}; do
    clang -c "$rtsrc" -O2 {{clang_extra}} -o "$TMPD/rtobj/$(basename "$rtsrc" .c).o" 2>"$TMPD/rt.err" \
      || { echo "gc-arena-check: runtime compile failed ($rtsrc)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
  NAME=test_gc_age_retain_all   # allocates a 150k-node chain: many normal regions
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "tests/stdlib/$NAME.spr" > "$TMPD/w.ll" 2>"$TMPD/w.err" \
    || { echo "gc-arena-check: compile failed" >&2; cat "$TMPD/w.err" >&2; exit 1; }
  clang "$TMPD/w.ll" "$TMPD/rtobj"/*.o {{clang_extra}} -o "$TMPD/w.bin" 2>"$TMPD/w.err" \
    || { echo "gc-arena-check: link failed" >&2; cat "$TMPD/w.err" >&2; exit 1; }
  # Emits "<max arena_regions> <max overflow_regions>" over ALL logged cycles.
  # Maxima, not the last cycle: the final collection can run after the workload's
  # data is already dead, so the last line understates occupancy — and a maximum
  # of 0 overflow is a stronger claim than 0 at one arbitrary instant.
  probe() {
    local label="$1"; shift
    env "$@" SPROUT_DEBUG_GC=1 "$TMPD/w.bin" > "$TMPD/$label.out" 2>"$TMPD/$label.err" \
      || { echo "gc-arena-check: workload failed under $label" >&2; tail -5 "$TMPD/$label.err" >&2; return 1; }
    grep -q "SUITE PASSED" "$TMPD/$label.out" \
      || { echo "gc-arena-check: workload did not pass under $label" >&2; tail -5 "$TMPD/$label.out" >&2; return 1; }
    grep -q "arena_regions=" "$TMPD/$label.err" \
      || { echo "gc-arena-check: no arena_regions field in SPROUT_DEBUG_GC output under $label — is the arena instrumented?" >&2; return 1; }
    awk '/arena_regions=/ {
           for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] + 0 }
           if (v["arena_regions"]    > a) a = v["arena_regions"]
           if (v["overflow_regions"] > o) o = v["overflow_regions"]
         } END { printf "%d %d\n", a, o }' "$TMPD/$label.err"
  }
  failed=0
  read -r on_arena on_overflow < <(probe default) || exit 1
  echo "  default            : max arena_regions=${on_arena} max overflow_regions=${on_overflow}"
  # > 1, not > 0: one region could be an artefact of the always-open bump region,
  # whereas several proves the arena is genuinely serving the allocation path.
  (( on_arena > 1 )) \
    || { echo "gc-arena-check: max arena_regions=${on_arena} with the arena enabled — the O(1) path is NOT being taken, so this optimisation is inert" >&2; failed=1; }
  (( on_overflow == 0 )) \
    || { echo "gc-arena-check: overflow_regions=${on_overflow} on a workload that should fit the reservation — lookups for those regions still binary-search" >&2; failed=1; }
  read -r off_arena off_overflow < <(probe disabled SPROUT_GC_ARENA_MB=0) || exit 1
  echo "  SPROUT_GC_ARENA_MB=0: max arena_regions=${off_arena} max overflow_regions=${off_overflow}"
  (( off_arena == 0 )) \
    || { echo "gc-arena-check: arena_regions=${off_arena} with the arena disabled — SPROUT_GC_ARENA_MB=0 is not honoured" >&2; failed=1; }
  (( off_overflow > 0 )) \
    || { echo "gc-arena-check: overflow_regions=0 with the arena disabled — the fallback path was never exercised" >&2; failed=1; }
  # 3. Deliberately undersized arena: BOTH paths live at once.  This is the riskiest
  #    configuration — every lookup picks between the shift path and the binary
  #    search on the same heap — and no other gate reaches it.
  read -r mix_arena mix_overflow < <(probe mixed SPROUT_GC_ARENA_MB=2) || exit 1
  echo "  SPROUT_GC_ARENA_MB=2: max arena_regions=${mix_arena} max overflow_regions=${mix_overflow}"
  (( mix_arena > 0 && mix_overflow > 0 )) \
    || { echo "gc-arena-check: undersized arena did not produce a mixed state (arena=${mix_arena} overflow=${mix_overflow}) — the both-paths-live configuration is untested" >&2; failed=1; }
  (( failed == 0 )) || exit 1
  echo "==> gc-arena-check ✓"

# Run the independent, single-threaded CI gates concurrently (JOBS-wide) instead
# of as a sequential chain of `just` steps.  On the 4-vCPU CI worker each of these
# gates used only 1 core, leaving 3 idle for the duration; fanning them out fills
# the cores.  Failure propagation is EXPLICIT — each gate's exit status is captured
# and this recipe exits non-zero if ANY gate failed.  (A bare `a & b & wait` would
# report success even when a background gate failed, silently disabling the gate.)
# stage-1 + fmt_bin are built once as deps before fan-out; each gate's own
# `bootstrap-from-seed`/`build-fmt-from-seed` dep then no-ops via its freshness guard.
[group('test')]
ci-fast-gates: bootstrap-from-seed build-fmt-from-seed
  #!/usr/bin/env bash
  set -uo pipefail
  JUST="{{just_executable()}}"
  TMPD=$(mktemp -d /tmp/sprout_gates_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  JOBS=$(bash scripts/test_jobs.sh)
  # "<label>|<gate-command>"; labels are filesystem-safe (result/output filenames).
  # Longest first: dispatch is greedy, so a long gate started late runs alone at the
  # end. The order comes from the seconds printed beside each ✓ below; re-check it
  # when a gate grows.
  GATES=(
    "task-io-smoke|task-io-smoke"
    "conformance-run|test-conformance-run"
    "ir-golden-diff|ir-golden-diff"
    # One invocation for all three: each rebuilds stage-2, and two parallel entries would
    # write the same binary at once. `just` runs a shared dependency once per call.
    "compile-cost|rooting-cost-gate scc-cost-gate verify-roots"
    # Builds its own probe binary, so it shares nothing with the stage-2 entry above.
    "rec-inline-cost|rec-inline-cost-gate"
    # `just test` runs front-end-agreement, package-resolution and renaming-termination, but CI
    # runs ci-fast-gates, not `test`, so each needs its own entry here (21s, 4s, 3s).
    "front-end-agreement|test-front-end-agreement"
    # Added when Assertion D landed: both had names that CLAIM verification while nothing
    # ran them. c-runtime-test's ten C-level assertions were unrunnable for however long it
    # took someone to try (the runtime split into sprout_scheduler.c/sprout_poll.c broke its
    # link line and nothing noticed); b1-gate sat RED on master behind a fixture that
    # predated the explicit-`_` partial-application syntax.
    "c-runtime-test|c-runtime-test"
    "b1-gate|b1-gate"
    "bce-gate|bce-gate"
    # harness-selftest (9s) is the suite runner's own regression test.
    "harness-selftest|test-harness-selftest"
    "noscan-gate|noscan-gate"
    "spec-gate|spec-gate"
    "fnspec-gate|fnspec-gate"
    "fwd-gate|fwd-gate"
    "approved-builtins|check-approved-builtins"
    "test-approved-builtins|test-approved-builtins"
    "test-check-extern-signatures|test-check-extern-signatures"
    "smoke-shapes|smoke-shapes"
    "o2-codegen-smoke|o2-codegen-smoke"
    "linvec-smoke|linvec-smoke"
    "linear-reuse-smoke|linear-reuse-smoke"
    "cpr-declare-check|cpr-declare-check"
    "extern-abi-check|extern-abi-check"
    "extern-abi-struct-check|extern-abi-struct-check"
    "extern-abi-e2e|extern-abi-e2e"
    "c-callback-traps|c-callback-traps"
    "test-check-extern-abi|test-check-extern-abi"
    "ctor-tag-fold-check|ctor-tag-fold-check"
    "opt-harness-check|opt-harness-check"
    "bundle-smoke|bundle-smoke"
    "effect-report-smoke|effect-report-smoke"
    "bind-census-smoke|bind-census-smoke"
    "spec-census-smoke|spec-census-smoke"
    "fn-census-smoke|fn-census-smoke"
    "fmt-check|fmt-check"
    "fmt-batch-smoke|fmt-batch-smoke"
    "tui-files-smoke|tui-files-smoke"
    "package-resolution|test-package-resolution"
    "target-flags|test-target-flags"
    "dict-invariant|dict-invariant-gate"
    "renaming-termination|test-renaming-termination"
    "ide-smoke|ide-smoke"
    "webhooks-smoke|webhooks-smoke"
    "render-cost|render-cost-gate"
    "json-cost|json-cost-gate"
    "type-errors|test-type-errors"
    "linear-grid|test-linear-grid"
    "linear-grid-drift|linear-grid-drift"
    "parse-errors|test-parse-errors"
    "check-ok|test-check-ok"
    "executable-errors|test-executable-errors"
    "emit-errors|test-emit-errors"
    "example-canary|run-example-canary"
    "gc-safety|gc-safety-check --strict"
    "test-gc-safety-check|test-gc-safety-check"
    "freelist-verify|test-freelist-verify"
    "gc-ageprof|gc-ageprof-check"
    "gc-alloctrace|gc-alloctrace-check"
    "gc-adapt|gc-adapt-check"
    "gc-gen|gc-gen-check"
    "gc-setter-lint|gc-setter-lint"
    "gc-vacuity|gc-vacuity-check"
    "gc-arena|gc-arena-check"
    "gc-trigger|gc-trigger-check"
    "gc-bytes|gc-bytes-check"
    "argv-smoke|argv-smoke"
    "build-debug-smoke|build-debug-smoke"
    "div-by-zero-smoke|div-by-zero-smoke"
    "runtime-diag-smoke|runtime-diag-smoke"
    "overflow-smoke|overflow-smoke"
    "negative-shift-smoke|negative-shift-smoke"
    "closure-arity-smoke|closure-arity-smoke"
    "stack-overflow-smoke|stack-overflow-smoke"
    "flush-on-crash-smoke|flush-on-crash-smoke"
    "http-client-binary|http-client-binary-gate"
    "twelve-dollar-example|twelve-dollar-example"
    "tco-runtime-smoke|tco-runtime-smoke"
    "trace-dispatch-smoke|trace-dispatch-smoke"
    "verify-dispatch-smoke|verify-dispatch-smoke"
    "loud-fail-smoke|loud-fail-smoke"
    "diagnostic-stream-smoke|diagnostic-stream-smoke"
    "gate-audit|gate-audit"
    "seed-dep-check|seed-dep-check"
    "check-clang-cpr|test-check-clang-cpr"
    "review-gate|test-review-gate"
    "shell-hooks|test-shell-hooks"
    "review-ledger|test-review-ledger"
    "pr-rebase|test-pr-rebase"
    "pre-push|test-pre-push"
    "hook-handoff|test-hook-handoff"
    "bench-vm|test-bench-vm"
    "error-line-marker|test-error-line-marker"
    "setup-dev|test-setup-dev"
    # Added with the prelude-extern relocation: one C symbol, one `extern fn`
    # declaration, repo-wide. The prelude and stdlib.regex both declared
    # regex_replace_all_literal with DIFFERENT parameter orders, both typechecked
    # (all three params are String), and the wrong one was the globally reachable
    # one — so this catches a class of defect that produces silently wrong output
    # with no diagnostic. gate-audit caught it being unwired before it ever ran here.
    "extern-signatures|check-extern-signatures"
    "backlog-shape|backlog-shape"
    "runtime-line-refs|runtime-line-refs"
    "prelude-private-names|prelude-private-names"
    "stdlib-reference|stdlib-reference"
    # Includes the real-tree check, so `runtime-warnings` is not listed on its own.
    "test-runtime-warnings|test-runtime-warnings"
    # Includes the real-tree check, so `ci-image-pin` is not listed on its own.
    "test-ci-image-pin|test-ci-image-pin"
    # Includes the real-tree check, so `runtime-word-casts` is not listed on its own.
    "test-runtime-word-casts|test-runtime-word-casts"
    "cloexec-gate|cloexec-gate"
    "test-cloexec-gate|test-cloexec-gate"
    "test-spec-corpus-rule|test-spec-corpus-rule"
  )
  declare -a pids=() labels=()
  idx=0; active=0
  for entry in "${GATES[@]}"; do
    label="${entry%%|*}"; cmd="${entry#*|}"
    labels+=("$label")
    # word-split $cmd deliberately: it is a controlled "recipe [args]" string.
    ( s=$SECONDS; $JUST $cmd > "$TMPD/$label.out" 2>&1; echo $? > "$TMPD/$label.status"
      echo $((SECONDS - s)) > "$TMPD/$label.secs" ) &
    pids+=($!); idx=$((idx + 1)); active=$((active + 1))
    if (( active >= JOBS )); then
      wait -n 2>/dev/null || wait "${pids[idx - active]}" || true
      active=$((active - 1))
    fi
  done
  for pid in "${pids[@]}"; do wait "$pid" 2>/dev/null || true; done
  failed=0
  echo ""
  for label in "${labels[@]}"; do
    st=$(cat "$TMPD/$label.status" 2>/dev/null || echo 1)
    secs=$(cat "$TMPD/$label.secs" 2>/dev/null || echo "?")
    if [ "$st" = 0 ]; then echo "  ✓ $label (${secs}s)"; else echo "  ✗ $label (exit $st, ${secs}s)"; failed=$((failed + 1)); fi
  done
  if (( failed > 0 )); then
    echo "" >&2
    echo "==> $failed gate(s) FAILED — full output of each below:" >&2
    for label in "${labels[@]}"; do
      st=$(cat "$TMPD/$label.status" 2>/dev/null || echo 1)
      [ "$st" = 0 ] && continue
      echo "" >&2; echo "───── $label (exit $st) ─────" >&2; cat "$TMPD/$label.out" >&2
    done
    exit 1
  fi
  echo "==> all ${#labels[@]} fast gates ✓"

# GC use-after-free free-tracer (P11-2e diagnostic).  Compiles <file> via typed
# codegen with debug info, runs it under lldb + SPROUT_GC_STRESS=1, and stops the
# instant <watch_fn> is entered with a pointer arg (x0) that was already freed,
# printing the victim's full alloc/free lineage.  <watch_fn> MUST be a function
# that RECEIVES the suspected victim as its first argument — find it from the
# crash's abort backtrace first (e.g. the match-dispatch fn that reads the
# corrupted scrutinee), NOT the arg-less sprout_abort_match.  See scripts/gc_free_trace.py.
[group('dev')]
gc-trace file watch_fn: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMPD=$(mktemp -d /tmp/sprout_gctrace_XXXXXX); trap 'rm -rf "$TMPD"' EXIT
  "{{build_dir}}/compile_driver_bin_stage1" --use-ir-codegen "{{stdlib_root}}" "{{file}}" > "$TMPD/t.ll" 2>"$TMPD/err" \
    || { echo "gc-trace: typed emit failed for {{file}}" >&2; cat "$TMPD/err" >&2; exit 1; }
  clang -g "$TMPD/t.ll" {{runtime_src}} -O0 {{clang_extra}} -o "$TMPD/t.bin" -Wno-override-module 2>"$TMPD/err" \
    || { echo "gc-trace: link failed for {{file}}" >&2; cat "$TMPD/err" >&2; exit 1; }
  lldb -b \
    -o "settings set target.env-vars SPROUT_GC_STRESS=1" \
    -o "command script import scripts/gc_free_trace.py" \
    -o "gctrace {{watch_fn}}" \
    -o "run" -o "quit" "$TMPD/t.bin"

# ── REPL ──────────────────────────────────────────────────────────────────────

# Build sproutd — combined REPL + analysis service binary (self-configuring).
[group('build')]
build-sproutd: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  TMP_LL="/tmp/sprout_sproutd_$$.ll"
  trap 'rm -f "$TMP_LL"' EXIT
  echo "==> Emitting LLVM IR for sproutd..."
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "{{stdlib_root}}/compiler/sproutd_driver.sprout" > "$TMP_LL"
  echo "==> Validating IR..."
  opt --passes=verify "$TMP_LL" -o /dev/null
  echo "==> Linking whole-program (runtime inlined into emitted code)..."
  mkdir -p "{{build_dir}}"
  bash scripts/link_whole_program.sh "$TMP_LL" "{{build_dir}}/sproutd" {{clang_extra}}
  echo "==> Built {{build_dir}}/sproutd"

# The standalone analysis-service binary is retired: sproutd subsumes it.
# `sproutd --analysis-service <stdlib_root>` runs the identical
# analysis_service_driver.run_service entry (see stdlib/compiler/sproutd_driver.sprout).

# ── JetBrains plugin (editors/intellij) ───────────────────────────────────────
#
# A Gradle/Kotlin subproject with its own toolchain, on the same footing as
# tree-sitter-sprout/. Its JDK and Gradle are pinned in editors/intellij/mise.toml
# rather than the root one, so no other recipe pays for a JVM it never uses.
# Design: docs/intellij-plugin-v0.md.

# Lexer tests. Fixture-free JUnit — no IDE sandbox, so it runs in seconds.
[group('test')]
plugin-test:
  cd editors/intellij && mise exec -- gradle --quiet test

# Build the installable plugin zip and print where it landed — the path is the whole
# point of running this, since installing means pasting it into an IDE's file dialog.
[group('build')]
plugin-build:
  #!/usr/bin/env bash
  set -euo pipefail
  cd editors/intellij
  mise exec -- gradle --quiet buildPlugin
  ZIP="$(ls -t build/distributions/*.zip | head -1)"
  echo "==> Built $(pwd)/$ZIP"
  echo "    Install: IDE → Settings → Plugins → gear icon → Install Plugin from Disk…"
  echo "    Requires a JetBrains IDE version 2024.2 or newer."

# JetBrains' own plugin verifier, across the recommended IDE range. Downloads IDE
# distributions on first run (GBs, cached afterwards).
[group('test')]
plugin-verify:
  cd editors/intellij && mise exec -- gradle --quiet verifyPlugin

# The plugin must load in IDEs with NO LSP module (IntelliJ IDEA Community, Android
# Studio) with the language layer intact. Asserts that from the shipped bytecode: only
# classes under dev.sprout.intellij.lsp may reference com.intellij.platform.lsp.
# See the script's header for why the verifier cannot answer this.
[group('test')]
plugin-split-check: plugin-build
  bash scripts/plugin_lsp_split_check.sh

# Launch a sandbox IDE with the plugin installed, for manual checks.
[group('dev')]
plugin-run:
  cd editors/intellij && mise exec -- gradle runIde

# ── REPL, continued ───────────────────────────────────────────────────────────

# Drive `sproutd --lsp` with framed JSON-RPC and assert the protocol contract.
# Covers what only a round-trip shows: Content-Length framing, diagnostic
# line/column, and that every advertised capability actually answers. The pure
# helpers are covered by tests/stdlib/compiler/test_lsp_driver.spr under `just test`.
[group('test')]
lsp-smoke: build-sproutd
  bash scripts/lsp_smoke.sh

# The REPL on piped stdin with lines that are not valid UTF-8: skipped outside a `:{ ... :}` block,
# cancelling it inside one. OPT-IN like lsp-smoke: it needs the sproutd build.
[group('test')]
repl-smoke: build-sproutd
  bash scripts/repl_smoke.sh

# The analysis service run as a process: end of stdin stops it even in the middle of an eval, with
# no eval binary or scratch dir left. OPT-IN like lsp-smoke: it needs the sproutd build.
[group('test')]
analysis-cancel-smoke: build-sproutd
  bash scripts/analysis_cancel_smoke.sh

# Drive `app.run`'s TermResized arm under a pty. OPT-IN, not in any aggregate:
# it depends on `script(1)` and on process timing, and has no CI track record
# yet. Every other arm of `run` is reachable with piped stdin; this one needs a
# tty, because term_raw_enter arms the SIGWINCH handler only for one.
[group('test')]
tui-resize-probe: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  SRC="tests/tui_smoke/resize_probe.spr"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$SRC" > "{{build_dir}}/resize_probe.ll"
  clang "{{build_dir}}/resize_probe.ll" {{runtime_src}} -O2 {{clang_extra}} -o "{{build_dir}}/resize_probe"
  SPROUT_RESIZE_PROBE_BIN="{{build_dir}}/resize_probe" bash scripts/tui_resize_probe.sh

# Runs a TUI program rather than only compiling one. Piped stdin drives the
# whole app loop — no pty, unlike the resize probe.
tui-files-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  SRC="examples/tui_files.sprout"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$SRC" > "{{build_dir}}/tui_files.ll"
  clang "{{build_dir}}/tui_files.ll" {{runtime_src}} -O2 {{clang_extra}} -o "{{build_dir}}/tui_files"
  SPROUT_TUI_FILES_BIN="{{build_dir}}/tui_files" bash scripts/tui_files_smoke.sh

# Drives the IDE end to end: the tree opens a file, an edit reaches the disk.
# The save handshake hands text out of an existential, so a file on disk with
# the right bytes in it is the only proof `update` got the right bytes out.
ide-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  SRC="ide/app.sprout"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$SRC" > "{{build_dir}}/ide.ll"
  clang "{{build_dir}}/ide.ll" {{runtime_src}} -O2 {{clang_extra}} -o "{{build_dir}}/ide"
  SPROUT_IDE_BIN="{{build_dir}}/ide" bash scripts/ide_smoke.sh

# Starts the webhook inspector on a port the OS picks and drives it with curl: the only check of
# `webhooks/main.sprout`, the server settings and the real wire.
webhooks-smoke: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  SRC="webhooks/main.sprout"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" --package-root "{{justfile_directory()}}" "$SRC" > "{{build_dir}}/webhooks.ll"
  clang "{{build_dir}}/webhooks.ll" {{runtime_src}} -O2 {{clang_extra}} -o "{{build_dir}}/webhooks"
  SPROUT_WEBHOOKS_BIN="{{build_dir}}/webhooks" bash scripts/webhooks_smoke.sh

# Counts allocations rather than milliseconds, so the number repeats exactly.
# Prices one frame of the real render stack against a per-cell budget.
render-cost-gate: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  SRC="tests/cost/render_frame.sprout"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$SRC" > "{{build_dir}}/render_cost.ll"
  clang "{{build_dir}}/render_cost.ll" {{runtime_src}} -O2 {{clang_extra}} -o "{{build_dir}}/render_cost"
  SPROUT_RENDER_COST_BIN="{{build_dir}}/render_cost" bash scripts/render_cost_gate.sh

# Prices `json.parse` per input byte. The probe builds a glTF-shaped document and is run twice,
# with and without parsing it; the budget is on the difference (docs/gates.md §Json parse cost).
json-cost-gate: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  SRC="tests/cost/json_parse.sprout"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$SRC" > "{{build_dir}}/json_cost.ll"
  clang "{{build_dir}}/json_cost.ll" {{runtime_src}} -O2 {{clang_extra}} -o "{{build_dir}}/json_cost"
  SPROUT_JSON_COST_BIN="{{build_dir}}/json_cost" bash scripts/json_cost_gate.sh

# Prices the COMPILER, not a compiled program: what one more op in a single
# basic block costs the rooting pass. A per-op cost that grows with block size
# OOMs on a generated vector suite and reports it as a compile error.
#
# Measures STAGE-2, and that is load-bearing. Every other bootstrap-from-seed gate
# prices a compiled program, so a stale seed degrades it partially; here the
# compiler IS the subject, so stage-1 — linked from the committed seed, which
# `bootstrap-from-seed` skips rebuilding when it is newer — would price the
# PRE-EDIT pass and report "within budget" for a reintroduced quadratic.
# `_build-stage` has no no-op guard, so stage-2 always reflects the working tree.
rooting-cost-gate: bootstrap-from-seed build-stage2
  #!/usr/bin/env bash
  set -euo pipefail
  SPROUT_ROOTING_COST_BIN="{{build_dir}}/compile_driver_bin_stage2" \
  SPROUT_ROOTING_COST_STDLIB="{{stdlib_root}}" bash scripts/rooting_cost_gate.sh

# Prices the COMPILER per top-level function: a tail-call chain at three doubling
# lengths. Stage-2 for the reason rooting-cost-gate gives.
scc-cost-gate: bootstrap-from-seed build-stage2
  #!/usr/bin/env bash
  set -euo pipefail
  SPROUT_SCC_COST_BIN="{{build_dir}}/compile_driver_bin_stage2" \
  SPROUT_SCC_COST_STDLIB="{{stdlib_root}}" bash scripts/scc_cost_gate.sh

# Prices `rec_inline` per record let: a `do` block and a `let..in` chain of N record lets at three
# doubling sizes, and an unbundled chain with binders named like callees. The probes
# (tests/cost/rec_inline_pass.sprout, rec_inline_unbundled.sprout) are compiled programs that run the
# pass or not, so, as in json-cost-gate, the budget is on the difference; the working tree's pass is
# in the probe's own source, so stage-1 is enough (docs/gates.md §Splitting record lets).
rec-inline-cost-gate: bootstrap-from-seed
  #!/usr/bin/env bash
  set -euo pipefail
  SRC="tests/cost/rec_inline_pass.sprout"
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" "$SRC" > "{{build_dir}}/rec_inline_cost.ll"
  clang "{{build_dir}}/rec_inline_cost.ll" {{runtime_src}} -O2 {{clang_extra}} -o "{{build_dir}}/rec_inline_cost"
  # The same pass on a program nobody bundled, where a binder can be named like a callee.
  "{{build_dir}}/compile_driver_bin_stage1" --emit-ir "{{stdlib_root}}" tests/cost/rec_inline_unbundled.sprout > "{{build_dir}}/rec_inline_unbundled.ll"
  clang "{{build_dir}}/rec_inline_unbundled.ll" {{runtime_src}} -O2 {{clang_extra}} -o "{{build_dir}}/rec_inline_unbundled"
  SPROUT_REC_INLINE_COST_BIN="{{build_dir}}/rec_inline_cost" \
  SPROUT_REC_INLINE_UNB_BIN="{{build_dir}}/rec_inline_unbundled" \
  SPROUT_REC_INLINE_COST_STDLIB="{{stdlib_root}}" bash scripts/rec_inline_cost_gate.sh

# Post-rooting root verifier (stdlib/compiler/ir_verify.sprout): with
# SPROUT_VERIFY_ROOTS=1 the compiler checks every rooted function and fails on a
# violation. Runs over the smoke shapes, the examples and the compiler itself.
# Stage-2 so the verifier is the working tree's, not the seed's.
[group('smoke')]
verify-roots: bootstrap-from-seed build-stage2
  #!/usr/bin/env bash
  set -uo pipefail
  BIN="{{build_dir}}/compile_driver_bin_stage2"
  TMPD=$(mktemp -d /tmp/sprout_vroots_XXXXXX)
  trap 'rm -rf "$TMPD"' EXIT
  JOBS=$(bash scripts/test_jobs.sh)
  start=$SECONDS
  srcs=(tests/smoke_shapes/*.spr examples/*.sprout examples/*/*.sprout "{{driver}}")
  printf '%s\n' "${srcs[@]}" | SPROUT_VERIFY_ROOTS=1 xargs -P "$JOBS" -I{} bash -c '
    f="$1"; out="$2/$(echo "$f" | tr "/" "_").err"
    if ! "$3" --emit-ir "$4" --package-root "$5" "$f" > /dev/null 2> "$out"; then
      { echo "==> $f"; cat "$out"; } >> "$2/failed.txt"
    fi' _ {} "$TMPD" "$BIN" "{{stdlib_root}}" "{{justfile_directory()}}"
  if [[ -s "$TMPD/failed.txt" ]]; then
    cat "$TMPD/failed.txt" >&2
    echo "verify-roots: FAILED ($((SECONDS - start))s)" >&2; exit 1
  fi
  echo "==> verify-roots ✓ ${#srcs[@]} sources in $((SECONDS - start))s"

# ── Aggregate Gates ───────────────────────────────────────────────────────────
#
# One-shot verification batteries so the pre-commit ritual is a single command
# instead of a hand-assembled `&&` chain.  Both are VERIFICATION-ONLY: they run
# `fmt-check` (not `fmt`), so a failure means "run `just fmt` and re-stage", never
# a silent reformat.
#
#   just gate-quick   fast edit->commit loop  (fmt-check, test, examples, 2 smokes)
#   just dod          the Definition of Done  (gate-quick + seed, cost, canary, IR gates)
#   just gate         full CI parity          (mirrors .github/workflows/ci.yml)
#   just gate-audit   guard: fails if CI runs a task `gate` misses, or if a
#                     scripts/ gate is invoked by nothing at all
#
# `gate` is a superset of `gate-quick`; a green `gate` means CI will not surprise
# you.  It is slow (~15-25 min: test-stress + task-io-smoke dominate) — use
# gate-quick during iteration and gate before pushing.

# Fast pre-commit battery: the tasks run together most often during iteration.
[group('gate')]
gate-quick: fmt-check test compile-examples-stage1 smoke-shapes bundle-smoke
  @echo "==> gate-quick ✓ (fmt-check · test · compile-examples-stage1 · smoke-shapes · bundle-smoke)"

# See docs/gates.md §Definition of Done.
# The Definition of Done's gates (AGENTS.md), each once, one at a time.
[group('gate')]
dod: verify-bootstrap-fixed-point gate-quick rooting-cost-gate scc-cost-gate rec-inline-cost-gate run-example-canary ir-golden-diff o2-codegen-smoke extern-abi-e2e c-callback-traps extern-abi-struct-check gc-gen-check c-runtime-test-tsan

# Full CI-parity battery.  Dependencies are ordered cheap->expensive so a failure
# surfaces fast; `just` runs them sequentially and deduplicates the shared
# bootstrap-from-seed.  gc-safety-check needs `--strict` to gate (bare it is
# advisory), so it runs in the body rather than as an arg-less dependency.
# Full CI-parity battery (slow, ~15-25m); a green run means CI will not surprise you.
[group('gate')]
gate: seed-dep-check fmt-check fmt-batch-smoke smoke-shapes bundle-smoke tui-files-smoke ide-smoke webhooks-smoke render-cost-gate json-cost-gate rooting-cost-gate scc-cost-gate rec-inline-cost-gate verify-roots loud-fail-smoke diagnostic-stream-smoke argv-smoke trace-dispatch-smoke verify-dispatch-smoke div-by-zero-smoke stack-overflow-smoke flush-on-crash-smoke tco-runtime-smoke c-runtime-test b1-gate bce-gate noscan-gate spec-gate fnspec-gate fwd-gate spec-corpus-check fnspec-corpus-check check-approved-builtins test-approved-builtins test-check-extern-signatures check-extern-signatures test-check-extern-abi extern-abi-check extern-abi-struct-check extern-abi-e2e c-callback-traps cpr-declare-check ctor-tag-fold-check docs-gates test-runtime-word-casts cloexec-gate c-runtime-test-tsan test-cloexec-gate test-spec-corpus-rule test-gc-safety-check linear-grid-drift verify-bootstrap-fixed-point ir-golden-diff windows-ir-gate compile-examples-stage1 compile-bench run-example-canary test test-asan lsp-smoke repl-smoke analysis-cancel-smoke task-io-smoke http-client-binary-gate twelve-dollar-example http-tls-gate test-stress
  #!/usr/bin/env bash
  set -euo pipefail
  echo "==> gate: gc-safety-check --strict..."
  just gc-safety-check --strict
  echo "==> gate ✓ — full CI-parity battery passed; CI will not surprise you."

# A gate that USES the stage-1 binary must also BUILD it. `_test-stdlib` and
# `_test-reject` guard the path with `[[ -x ]]` — existence, not freshness — so a
# gate lacking the `bootstrap-from-seed` dependency runs whatever binary is in
# build/, which after a branch switch or a `refresh-seed` is the PREVIOUS
# compiler. Depending on the AGGREGATE does not help: `just` runs dependencies in
# order, each fully, so members listed before the first one that declares
# `bootstrap-from-seed` have already run stale. See scripts/seed_dep_check.sh.
[group('gate')]
seed-dep-check:
  JUST="{{just_executable()}}" bash scripts/seed_dep_check.sh

# Drift guard, two independent assertions:
#
#   A. Every `just` task CI runs is covered by `gate`.  Computes gate's coverage
#      LIVE by recursively expanding its dependencies via `just --show` (so `test`
#      gaining a child needs no edit here), then diffs against the tasks grepped
#      out of the CI workflow.
#
#   B. Every gate script under scripts/ is REACHABLE — referenced by the justfile,
#      by a .claude hook, or explicitly allowlisted with a reason.  Assertion A
#      only checks the CI->gate direction, so it is blind to a script that no
#      recipe invokes at all: that rots silently while still LOOKING like
#      coverage, which is exactly how two stale tests/golden/ir/ snapshots reached
#      master while scripts/ir_golden_diff.sh was wired to nothing.  A corpus
#      nothing checks is worse than no corpus, because it reads as verified.
#
#   C. The CONVERSE of A: every task `gate` runs is also exercised in CI.  A and B
#      together still left a hole, and `loud-fail-smoke` fell straight through it:
#      it was listed in `gate` but absent from ci-fast-gates and the workflow, so
#      CI never ran it — and it sat RED on master for weeks with nothing to signal
#      that.  A cannot catch this (it only walks CI->gate) and B cannot either (it
#      guards orphaned scripts/*.sh, and this is a justfile recipe).  Note the
#      failure is worse than an un-run gate: `gate` aborts at the first failure, so
#      a gate-only recipe going red silently truncates the whole LOCAL battery
#      after it — here, everything past loud-fail-smoke, which is most of it.
#      Comparison is by dependency CLOSURE, not by name, because CI runs umbrella
#      recipes (`test`, `ci-fast-gates`) whose children it never names.
#
#   D. Every recipe whose NAME claims verification is reachable from `gate` or CI.
#      A, B and C all start from something that already runs, so none of them can
#      see a recipe nothing runs at all — the hole `c-runtime-test` and `b1-gate`
#      fell through. B even made it worse by validating a single hop:
#      scripts/b1_gate.sh passed as "reachable" because the `b1-gate` recipe named
#      it, while nothing ran that recipe.  D starts from the recipe LIST instead.
#
# Run after touching ci.yml, the gate list, or scripts/.
# Assert every CI task is gated and every gate script is reachable (drift guard).
[group('gate')]
gate-audit:
  #!/usr/bin/env bash
  set -euo pipefail
  CI_WORKFLOW=".github/workflows/ci.yml"
  # CI tasks gate covers under a DIFFERENT recipe name (the audit name-matches, so
  # it can't see equivalent coverage) or intentionally omits:
  #   bootstrap-from-seed / build-fmt-from-seed — auto-run build deps.
  #   refresh-seed — mutate-then-check seed path; gate covers it via verify-bootstrap-fixed-point.
  #   ci-fast-gates — the aggregate CI invokes; gate runs each constituent by name instead
  #     (smoke-shapes, bundle-smoke, fmt-check, check-approved-builtins, ir-golden-diff,
  #     the *-smoke regression gates), plus gc-safety-check (from gate's body) and test
  #     (which covers the type/parse/executable/conformance error suites ci-fast-gates
  #     also runs).  gate-audit itself is a ci-fast-gates member and needs no gate entry:
  #     it is a meta-guard over the gate list, so `gate` depending on it would be circular.
  #   test-stdlib-core-stage1 / test-stdlib-compiler-stage1 — the split suite CI runs; gate
  #     covers both via test → test-stdlib-stage1 (the combined core+compiler suite).
  #   windows-tu-check — CI-only BY DESIGN. It needs a mingw-w64 sysroot to run off-Windows,
  #     which a contributor who never touches the port has no reason to install; putting it in
  #     `gate` would make the standard battery fail on a missing optional toolchain. CI runs it
  #     on a real Windows host against MSVC, which is the stricter surface anyway.
  #   windows-poll-selftest — CI-only for a harder reason than the above: it RUNS a Windows
  #     executable, so no cross-compiler substitutes. Off-Windows it exits 0 with a note, and a
  #     gate entry that is a guaranteed no-op for every non-Windows contributor is worse than no
  #     entry — it reads as coverage that is not there.
  #   plugin-test / plugin-build — CI-only for the windows-tu-check reason: they need a JVM,
  #     Gradle and a ~1GB IDE distribution (editors/intellij/mise.toml pins the first two, but
  #     nothing installs them until you work on the plugin). A contributor who never touches
  #     editors/intellij has no reason to hold that toolchain, and `gate` failing on its absence
  #     would make the standard battery unrunnable for them. `just plugin-test` is the local
  #     equivalent when you are working there. NOTE: lsp-smoke is deliberately NOT here — it
  #     needs only sproutd, which this repo builds itself, so it belongs in `gate` proper.
  #   plugin-split-check — same toolchain reason as plugin-test/plugin-build, which it
  #     depends on for the artifact it inspects.
  #   runtime-debian12 — CI-only: it needs a container runtime, which is not a required
  #     contributor dependency (the linux-smoke rule).
  #   lean-model / lean-oracle / test-lean-oracle — CI-only for the plugin-test reason: they need
  #     the Lean pin (the `lake` variable), which a contributor who never touches formal/ has no
  #     reason to install, and the oracle takes minutes. Their own `lean` CI job runs them
  #     (docs/lean-model-v0.md §7: a Lean breakage must not block compiler work until the model
  #     has proved its value).
  EXCLUDE="bootstrap-from-seed build-fmt-from-seed refresh-seed ci-fast-gates test-stdlib-core-stage1 test-stdlib-compiler-stage1 windows-tu-check windows-poll-selftest plugin-test plugin-build plugin-split-check runtime-debian12 lean-model lean-oracle test-lean-oracle"
  # Tasks gate runs from its BODY (not reachable via --show dependency expansion).
  BODY="gc-safety-check"
  expand() {  # print a recipe name and, recursively, its dependency recipe names
    local r="$1" line deps d
    echo "$r"
    line=$(just --show "$r" 2>/dev/null | grep -E "^$r *:" | head -1) || return 0
    deps=${line#*:}; deps=${deps%%#*}
    for d in $deps; do [[ "$d" =~ ^[a-z][a-z0-9-]*$ ]] && expand "$d"; done
  }
  gate_set=$(printf '%s\n%s\n' "$(expand gate)" "$BODY" | sort -u)
  # NOTE: this matches COMMENTS as well as `run:` lines, so a task named in workflow prose
  # counts as "CI runs it" and the English word "just" can invent a task name. Both are load-
  # bearing today: `just test` appears only in a comment, and the gate-only assertion below
  # relies on that match. See BACKLOG §10 before "fixing" it.
  ci_tasks=$(grep -oE 'just +[a-z][a-z0-9-]*' "$CI_WORKFLOW" | awk '{print $2}' | sort -u)
  missing=""
  for t in $ci_tasks; do
    grep -qw "$t" <<<"$EXCLUDE" && continue
    grep -qx "$t" <<<"$gate_set" || missing="$missing $t"
  done
  if [[ -n "$missing" ]]; then
    echo "gate-audit ✗ — CI runs these tasks that 'just gate' does not cover:" >&2
    printf '   %s\n' $missing >&2
    echo "   Add each to the 'gate' recipe, or to EXCLUDE if it is intentionally CI-only." >&2
    exit 1
  fi

  # ── Assertion B: every scripts/ gate is reachable ───────────────────────────
  # Scripts that are deliberately NOT invoked from the justfile, each with the
  # reason it is unreachable BY DESIGN.  Adding a name here is a decision, not a
  # formality: it asserts "nothing should run this automatically".
  #   seed_gate.sh          — PreToolUse Bash hook (.claude/settings.json); intercepts
  #                           `git commit`, so a justfile recipe would be the wrong home.
  #   guidelines_reminder.sh — .claude hook; agent-facing prompt, not a build step.
  #   memwatch.sh           — interactive RSS observer for a running process; attaches
  #                           to a PID, so it has no non-interactive gate form.
  #   ir_byte_identical_check.sh — SITUATIONAL: asserts stage1 and stage2 emit
  #                           byte-identical IR, which holds only for a refactor
  #                           claimed behavior-preserving.  It fails BY DESIGN on any
  #                           intentional codegen change, so gating it would invert
  #                           its meaning.  Run it by hand to substantiate such a claim.
  #   setup-dev.sh          — manual installer; an automatic gate must never install host
  #                           packages. test-setup-dev covers its dry-run and idempotent paths.
  # scripts/coverage/ is not listed: the loop below globs scripts/*.sh only, and the `coverage`
  # recipe is manual (its name matches no verification pattern in assertion D either).
  SCRIPTS_EXCLUDE="seed_gate.sh guidelines_reminder.sh memwatch.sh ir_byte_identical_check.sh setup-dev.sh"
  unreachable=""
  shopt -s nullglob
  for s in scripts/*.sh; do
    b="$(basename "$s")"
    grep -qw "$b" <<<"$SCRIPTS_EXCLUDE" && continue
    # Reachable if the justfile invokes it, a CI workflow runs it, or a .claude hook wires it.
    grep -q "$b" justfile && continue
    grep -rq "$b" .github/workflows/ && continue
    grep -rq "$b" .claude/ 2>/dev/null && continue
    # A sourced library runs with the scripts that source it, which are audited themselves.
    grep -qE "^[[:space:]]*(source|\.) .*/$b\"?\$" scripts/*.sh && continue
    unreachable="$unreachable $b"
  done
  shopt -u nullglob
  if [[ -n "$unreachable" ]]; then
    echo "gate-audit ✗ — these scripts/ gates are invoked by NOTHING (they rot while looking like coverage):" >&2
    printf '   %s\n' $unreachable >&2
    echo "   Wire each into a just recipe (and into 'gate'/'ci-fast-gates' if it is a gate)," >&2
    echo "   delete it, or add it to SCRIPTS_EXCLUDE with the reason it must stay manual." >&2
    exit 1
  fi

  # ── Assertion C: every gate task is exercised in CI (the converse of A) ──────
  # Built from the dependency CLOSURE of everything CI invokes — both the tasks
  # named in ci.yml and the members of ci-fast-gates' own GATES array — so an
  # umbrella recipe covers its children without naming them.
  #
  # Recipes that are legitimately LOCAL-ONLY, each with the reason:
  #   gate — the battery itself.  CI deliberately runs the constituents in
  #          parallel via ci-fast-gates rather than `gate` sequentially, so `gate`
  #          appearing in its own closure is self-reference, not a gap.
  GATE_ONLY_EXCLUDE="gate"
  gates_arr=$(sed -n '/^  GATES=(/,/^  )/p' justfile \
                | grep -oE '"[^"]+"' | tr -d '"' | cut -d'|' -f2 | awk '{print $1}' | sort -u)
  if [[ -z "$gates_arr" ]]; then
    echo "gate-audit ✗ — could not parse ci-fast-gates' GATES array; assertion C would pass vacuously." >&2
    exit 1
  fi
  ci_closure=$(for t in $ci_tasks $gates_arr; do expand "$t"; done | sort -u)
  ungated=""
  for t in $gate_set; do
    grep -qw "$t" <<<"$GATE_ONLY_EXCLUDE" && continue
    grep -qx "$t" <<<"$ci_closure" || ungated="$ungated $t"
  done
  if [[ -n "$ungated" ]]; then
    echo "gate-audit ✗ — 'just gate' runs these tasks that CI never exercises:" >&2
    printf '   %s\n' $ungated >&2
    echo "   A gate CI never runs can go red unnoticed AND truncates the local battery" >&2
    echo "   after it (gate stops at the first failure). Add each to ci-fast-gates' GATES" >&2
    echo "   array or to the workflow, or to GATE_ONLY_EXCLUDE with the reason." >&2
    exit 1
  fi

  # ── Assertion D: every recipe that CLAIMS to verify is reachable ─────────────
  # A, B and C all start from something that already runs: A and C walk gate<->CI, B walks
  # scripts/. None of them can see a recipe that nothing runs at all. That is the hole
  # `c-runtime-test` and `b1-gate` fell through — and B made it worse by validating only ONE
  # hop: scripts/b1_gate.sh counted as "reachable" because the b1-gate recipe named it, while
  # nothing ran that recipe. A *_gate.sh was rotting behind the very assertion whose comment
  # says scripts "rot while looking like coverage".
  #
  # So D starts from the recipe LIST instead: any recipe whose name claims verification must
  # be reachable from `gate` or CI, or be excluded with a stated reason. Name-based is a
  # heuristic and deliberately so — a recipe called `foo-check` that nothing runs is a lie
  # whatever its body does, and the classifier costs nothing to widen.
  #
  # Measured when this landed (2026-08-11): 42 of 75 recipes were reachable from neither gate
  # nor CI. Most are legitimately manual (repl, run, build-*, llvm-where, gc-profile) and do
  # not claim verification. Of the seven that did, all were executed by hand: four were green,
  # check-iface-all needed a precondition, and the two wired in above were broken — one
  # totally (c-runtime-test could not link), one red (b1-gate's stale fixture).
  VERIFY_RE='(^|-)(test|tests|check|verify|gate|audit|smoke|lint)($|-)|-(diff|verify|check|gate|test|smoke|audit)$'
  # Exclusions are matched as WHOLE LINES (grep -qxF), not with -w: a hyphen is a non-word
  # character, so `grep -w test` would also match `test-file` and silently excuse it.
  # (printf rather than a heredoc: a heredoc's terminator must sit at column 0, and a
  # column-0 line ends a just recipe body.)
  VERIFY_EXCLUDE=$(printf '%s\n' gate gate-quick check lint test-file fmt-check-file \
                                 lint-file check-iface-all test-stdlib-stage2 linux-smoke \
                                 windows-tu-check windows-poll-selftest plugin-verify \
                                 test-pr-tracker)
  #   gate, gate-quick — the batteries themselves; C already covers gate's membership, and
  #     gate-quick is the deliberately-partial local subset (its point is being faster than CI).
  #   check, lint, test-file, fmt-check-file, lint-file — single-FILE / interactive developer
  #     entry points taking a path argument. There is no whole-repo form to gate, and the
  #     repo-wide equivalents (fmt-check, gc-safety-check, test) are all gated.
  #   check-iface-all — requires `just refresh-iface` first, so gating it as-is would fail on a
  #     missing precondition rather than a real defect. The .iface speedup wiring it belongs to
  #     is unbuilt (BACKLOG, iface-precompiled-modules); gate it together with that work.
  #   test-stdlib-stage2 — stage-2 suite. CI builds and tests stage-1 from the committed seed;
  #     stage-2 is the bootstrap's next hop, exercised by verify-bootstrap-fixed-point instead.
  #   linux-smoke — needs a container runtime, and CI already RUNS on Linux, so gating it there
  #     is pure waste. Its whole purpose is covering a platform CI has and developers do not.
  #   windows-tu-check — CI DOES run it, in the `windows` job, but by invoking the script
  #     directly: that runner has no mise/just, deliberately, so the job stays a checkout plus
  #     two bash scripts and depends on no toolchain nobody has tested there. This assertion
  #     looks for `just <recipe>`, so it cannot see that. Off-Windows the recipe also needs a
  #     mingw-w64 sysroot, which is why it is not in `gate` either (see EXCLUDE above).
  #   windows-poll-selftest — same story: the `windows` job runs the script directly, and this
  #     assertion only sees `just <recipe>` invocations.
  #   plugin-verify — JetBrains' plugin verifier. Genuinely manual, and genuinely NOT dead: it
  #     is the pre-release gate for editors/intellij, and it already caught a defect that
  #     plugin-build and the lexer tests both accepted (a plugin ID the Marketplace rejects).
  #     It stays out of CI because it downloads a full IDE distribution for every version in
  #     its recommended range — several GB per run — which is disproportionate for a per-push
  #     gate on a subproject most changes never touch. Run it before publishing.
  #   test-pr-tracker — runs `claude plugin test`, and CI has no `claude` CLI. Run it after
  #     editing .claude/skills/pr-tracker/.
  all_recipes=$(just --summary 2>/dev/null | tr ' ' '\n' | sort -u)
  if [[ -z "$all_recipes" ]]; then
    echo "gate-audit ✗ — could not enumerate recipes; assertion D would pass vacuously." >&2
    exit 1
  fi
  reachable=$(printf '%s\n%s\n' "$gate_set" "$ci_closure" | sort -u)
  orphan_gates=""
  for t in $all_recipes; do
    grep -qE "$VERIFY_RE" <<<"$t" || continue
    grep -qxF "$t" <<<"$VERIFY_EXCLUDE" && continue
    grep -qxF "$t" <<<"$reachable" || orphan_gates="$orphan_gates $t"
  done
  if [[ -n "$orphan_gates" ]]; then
    echo "gate-audit ✗ — these recipes CLAIM to verify something but nothing runs them:" >&2
    printf '   %s\n' $orphan_gates >&2
    echo "   A gate nobody runs is worse than no gate, because it reads as coverage." >&2
    echo "   Wire each into ci-fast-gates' GATES array (and 'gate'), or add it to" >&2
    echo "   VERIFY_EXCLUDE with the reason it must stay manual." >&2
    exit 1
  fi
  echo "==> gate-audit ✓ — gate covers every CI task; CI exercises every gate task; every scripts/ gate is reachable; every verification recipe is run."

# Refresh the bootstrap seed from a GUARANTEED-clean stage-1, then verify the
# fixed point.  Use after any compiler-source edit under stdlib/compiler/.
#
# Why a dedicated recipe: `just refresh-seed` alone can silently reuse a stale
# stage-1 binary — bootstrap-from-seed's freshness guard skips the rebuild when
# the committed seed is unchanged, which is exactly the case mid-edit.  Deleting
# the binary first forces a clean rebuild from the committed seed before the
# fixed-point iteration.  This recipe takes NO dependencies on purpose: recipe
# deps run before the body, so a `bootstrap-from-seed` dep (pulled in transitively
# by refresh-seed) would rebuild stage-1 BEFORE the rm, defeating the guard.
# Refresh the bootstrap seed from a clean stage-1, then verify the fixed point.
[group('bootstrap')]
refresh-seed-clean:
  #!/usr/bin/env bash
  set -euo pipefail
  echo "==> Removing stage-1 binary to force a clean bootstrap..."
  rm -f "{{build_dir}}/compile_driver_bin_stage1"
  echo "==> Refreshing seed (iterates to the new fixed point)..."
  just refresh-seed
  echo "==> Verifying the refreshed seed is a fixed point..."
  just verify-bootstrap-fixed-point
  echo "==> refresh-seed-clean ✓ — stage bootstrap/compile_driver.ll, then commit."
