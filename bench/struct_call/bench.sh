#!/usr/bin/env bash
# Cost of a by-value struct argument through an `extern fn` (docs/c-structs-v0.md §6.1): a
# `wgpuDeviceSetLabel`-shaped call with a two-field `StringView`, against the same call with the two
# scalars. N calls in a self-tail-recursive loop, at -O2, the C functions in their own translation unit.
#
# Compiles struct_call_bench.spr with stage 1 for the host target, checks the emitted IR of each loop
# (a loop, no self-call; `struct`, `struct_let`, `struct_do_let` and `struct_builder` reach the flat
# shim and build no record, `struct_reuse` the record shim), links it at -O2 against struct_call.c and the
# runtime, and times each path ROUNDS times, in an order that rotates per round. Prints median and min
# ns/call per path and the ratio of each struct path to `scalar`. A path whose C-side sum differs from
# the one the program expects fails the run. Not a gate: the numbers are wall-clock.
#
# usage: bench.sh [rounds]   (default 7)
# env:   SPROUT_STAGE1  compiler binary (default build/compile_driver_bin_stage1)
#        CALLS          calls per run (default 50000000)
#        BENCH_OUT      output directory (default: a temporary one, removed on exit)
#        BENCH_SKIP_IR_CHECK=1  skip the IR check, to time a compiler that does not take every path
#                       (the "before" column of results-2026-12-26-struct-sinks.md); default off
# Every SPROUT_* variable is cleared for the timed runs.
set -euo pipefail

ROUNDS="${1:-7}"
DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
STAGE1="${SPROUT_STAGE1:-$REPO/build/compile_driver_bin_stage1}"
N="${CALLS:-50000000}"

if [[ -n "${BENCH_OUT:-}" ]]; then
  OUT="$BENCH_OUT"; mkdir -p "$OUT"
else
  OUT="$(mktemp -d "${TMPDIR:-/tmp}/struct_call_XXXXXX")"
  trap 'rm -rf "$OUT"' EXIT
fi
LL="$OUT/bench.ll"
BIN="$OUT/bench"

case "$(uname -s)" in
  Darwin) CLANG_EXTRA="-framework Security -framework CoreFoundation" ;;
  *) CLANG_EXTRA="" ;;
esac

RUN_ENV=(env)
for v in $(compgen -e | grep '^SPROUT_' || true); do RUN_ENV+=(-u "$v"); done

if [[ ! -x "$STAGE1" ]]; then
  echo "ERROR: $STAGE1 not found (run: just bootstrap-from-seed)" >&2
  exit 1
fi

TARGET="$(clang -print-target-triple)"
echo "==> Compiling for $TARGET" >&2
"$STAGE1" --emit-ir --target "$TARGET" "$REPO/stdlib" --package-root "$REPO" "$DIR/struct_call_bench.spr" > "$LL"

# --- IR check -------------------------------------------------------------------------------
body() { awk -v n="$1" '/^define / { p = ($0 ~ "^define .*@" n "\\(") } p { print }' "$LL"; }
FAIL=0
# expect <function regex> <pattern> <exact count> <what the path claims>
expect() {
  local got
  [[ "${BENCH_SKIP_IR_CHECK:-0}" == 1 ]] && return 0
  if [[ -z "$(body "$1")" ]]; then
    printf '  FAIL  %-34s no function matches @%s\n' "$4" "$1"; FAIL=1; return
  fi
  got="$(body "$1" | grep -cE -- "$2" || true)"
  if [[ "$got" == "$3" ]]; then printf '  ok    %-34s %-40s = %s\n' "$4" "$2" "$got"
  else printf '  FAIL  %-34s %-40s = %s, want %s\n' "$4" "$2" "$got" "$3"; FAIL=1; fi
}
echo "==> IR check" >&2
if [[ "${BENCH_SKIP_IR_CHECK:-0}" == 1 ]]; then echo "  skipped (BENCH_SKIP_IR_CHECK=1)" >&2; fi
expect 'main\.loop_scalar' 'call .*@main\.loop_scalar\(' 0 "scalar: a loop"
expect 'main\.loop_scalar' 'call .*@set_label2\(' 1 "scalar: calls C directly"
expect 'main\.loop_struct' 'call .*@main\.loop_struct\(' 0 "struct: a loop"
expect 'main\.loop_struct' 'call .*@__sprout_cshim_flat\$set_label\(' 1 "struct: calls the flat shim"
expect 'main\.loop_struct' 'call .*@sprout_alloc_obj\(' 0 "struct: builds no record"
for path in let do_let builder; do
  expect "main\\.loop_struct_$path" "call .*@main\\.loop_struct_$path\\(" 0 "struct_$path: a loop"
  expect "main\\.loop_struct_$path" 'call .*@__sprout_cshim_flat\$set_label\(' 1 "struct_$path: calls the flat shim"
  expect "main\\.loop_struct_$path" 'call .*@sprout_alloc_obj\(' 0 "struct_$path: builds no record"
done
expect 'main\.loop_struct_builder' 'call .*@main\.view\(' 0 "struct_builder: inlines the builder"
expect 'main\.loop_struct_reuse' 'call .*@main\.loop_struct_reuse\(' 0 "struct_reuse: a loop"
expect 'main\.loop_struct_reuse' 'call .*@__sprout_cshim\$set_label\(' 1 "struct_reuse: calls the record shim"
expect '__sprout_cshim[$]set_label' 'call .*@set_label\(' 1 "record shim: one C call"
expect '__sprout_cshim_flat[$]set_label' 'call .*@set_label\(' 1 "flat shim: one C call"
if [[ "$FAIL" != 0 ]]; then echo "ERROR: the IR does not match the paths' claims" >&2; exit 1; fi

echo "==> Linking" >&2
# shellcheck disable=SC2086
clang "$LL" "$DIR/struct_call.c" "$REPO"/runtime/*.c -O2 -Wno-override-module $CLANG_EXTRA -lm -o "$BIN" 2> "$OUT/link.err" \
  || { cat "$OUT/link.err" >&2; exit 1; }

# --- Runs -----------------------------------------------------------------------------------
SAMPLES="$OUT/samples.tsv"
: > "$SAMPLES"
echo "load average: $( (uptime 2>/dev/null || echo unknown) | sed 's/.*load averages*: *//')" >&2

run_one() {
  local line
  line="$("${RUN_ENV[@]}" "$BIN" "$1" "$N")" || { echo "ERROR: '$1 $N' exited non-zero" >&2; exit 1; }
  printf '%s\n' "$line" | awk -v p="$1" '{
    for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
    if (v["sum"] != v["want"]) { print "ERROR: " p ": sum " v["sum"] " != want " v["want"] > "/dev/stderr"; exit 1 }
    printf "%s\t%.4f\n", p, v["us"] * 1000 / v["n"] }' >> "$SAMPLES"
}

PATHS=(scalar struct struct_reuse struct_let struct_do_let struct_builder)
NP=${#PATHS[@]}
for r in $(seq 1 "$ROUNDS"); do
  echo "==> round $r/$ROUNDS" >&2
  for ((k = 0; k < NP; k++)); do run_one "${PATHS[$(( (k + r) % NP ))]}"; done
done

# Median and min per path, and each path against `scalar`.
sort -t$'\t' -k1,1 -k2,2g "$SAMPLES" | awk -F'\t' -v n="$N" -v rounds="$ROUNDS" '
  { k = $1; v[k, ++c[k]] = $2 }
  END {
    printf "N = %d calls per run, %d runs per path\n\n", n, rounds
    printf "| path | min ns/call | median ns/call | median / scalar |\n|---|---:|---:|---:|\n"
    nm = split("scalar struct struct_reuse struct_let struct_do_let struct_builder", names, " ")
    for (i = 1; i <= nm; i++) {
      k = names[i]; m = c[k]
      med[k] = (m % 2) ? v[k, (m + 1) / 2] : (v[k, m / 2] + v[k, m / 2 + 1]) / 2
      printf "| %s | %.2f | %.2f | %.2fx |\n", k, v[k, 1], med[k], med[k] / med["scalar"]
    }
  }'
