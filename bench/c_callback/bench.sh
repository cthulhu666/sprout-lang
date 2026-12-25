#!/usr/bin/env bash
# Cost of a Sprout function called by C through `c_callback` (docs/c-callbacks-v0.md §6.3): libc `qsort`
# over N `I32`s with a Sprout comparator, against the same sort with a C comparator, at -O2.
#
# Compiles callback_bench.spr with stage 1 for the host target, links it at -O2 against callback_bench.c
# and the runtime, checks that the thunk is in the IR, and times each path ROUNDS times in an order that
# rotates per round. Prints min and median ns per comparison and the Sprout path's excess over C. A sort
# that comes back unsorted fails the run. Not a gate: the numbers are wall-clock.
#
# A second measurement times a callback that takes a `{ptr, size_t}` struct by value and returns an `I32`
# (stage 1C), called VIEW_N times from a C loop, against the same function in C, the same way. The
# struct callback needs `--target`, which this script always passes.
#
# usage: bench.sh [rounds]   (default 7)
# env:   SPROUT_STAGE1  compiler binary (default build/compile_driver_bin_stage1)
#        N              elements per sort (default 1000000)
#        VIEW_N         calls per struct-callback run (default 50000000)
#        BENCH_OUT      output directory (default: a temporary one, removed on exit)
# Every SPROUT_* variable is cleared for the timed runs.
set -euo pipefail

ROUNDS="${1:-7}"
DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
STAGE1="${SPROUT_STAGE1:-$REPO/build/compile_driver_bin_stage1}"
N="${N:-1000000}"
VIEW_N="${VIEW_N:-50000000}"

if [[ -n "${BENCH_OUT:-}" ]]; then
  OUT="$BENCH_OUT"; mkdir -p "$OUT"
else
  OUT="$(mktemp -d "${TMPDIR:-/tmp}/c_callback_XXXXXX")"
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
"$STAGE1" --emit-ir --target "$TARGET" "$REPO/stdlib" --package-root "$REPO" "$DIR/callback_bench.spr" > "$LL"
grep -q '^define internal .* @main\.compare\$cb(' "$LL" || { echo "ERROR: no thunk for main.compare in the IR" >&2; exit 1; }
grep -q '^define internal .* @main\.view_len\$cb(' "$LL" || { echo "ERROR: no thunk for main.view_len in the IR" >&2; exit 1; }

echo "==> Linking" >&2
# shellcheck disable=SC2086
clang "$LL" "$DIR/callback_bench.c" "$REPO"/runtime/*.c -O2 -Wno-override-module $CLANG_EXTRA -lm -o "$BIN" 2> "$OUT/link.err" \
  || { cat "$OUT/link.err" >&2; exit 1; }

SAMPLES="$OUT/samples.tsv"
: > "$SAMPLES"
echo "load average: $( (uptime 2>/dev/null || echo unknown) | sed 's/.*load averages*: *//')" >&2

run_one() {
  local line count="$N"
  case "$1" in view_*) count="$VIEW_N" ;; esac
  line="$("${RUN_ENV[@]}" "$BIN" "$1" "$count")" || { echo "ERROR: '$1 $count' exited non-zero" >&2; exit 1; }
  printf '%s\n' "$line" | awk -v p="$1" '{
    for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
    if (v["us"] < 0) { print "ERROR: " p ": the result is wrong" > "/dev/stderr"; exit 1 }
    printf "%s\t%.4f\t%d\n", p, v["us"] * 1000 / v["compares"], v["compares"] }' >> "$SAMPLES"
}

PATHS=(sprout c view_sprout view_c)
for r in $(seq 1 "$ROUNDS"); do
  echo "==> round $r/$ROUNDS" >&2
  for k in 0 1; do run_one "${PATHS[$(( (k + r) % 2 ))]}"; done
  for k in 0 1; do run_one "${PATHS[$(( 2 + (k + r) % 2 ))]}"; done
done

sort -t$'\t' -k1,1 -k2,2g "$SAMPLES" | awk -F'\t' -v n="$N" -v vn="$VIEW_N" -v rounds="$ROUNDS" '
  { k = $1; v[k, ++c[k]] = $2; cm[k] = $3 }
  function table(label, base, other, unit,    nm, names, i, k, m) {
    printf "| path | min ns/%s | median ns/%s | median / %s |\n|---|---:|---:|---:|\n", unit, unit, base
    nm = split(base " " other, names, " ")
    for (i = 1; i <= nm; i++) {
      k = names[i]; m = c[k]
      med[k] = (m % 2) ? v[k, (m + 1) / 2] : (v[k, m / 2] + v[k, m / 2 + 1]) / 2
      printf "| %s | %.2f | %.2f | %.2fx |\n", k, v[k, 1], med[k], med[k] / med[base]
    }
  }
  END {
    printf "N = %d I32, %d comparisons per sort, %d runs per path\n\n", n, cm["c"], rounds
    table("sort", "c", "sprout", "comparison")
    printf "\nThe Sprout comparator costs %.2f ns more per comparison than the C one.\n", med["sprout"] - med["c"]
    printf "\n%d calls of a callback taking a {ptr, size_t} by value, returning I32, %d runs per path\n\n", vn, rounds
    table("view", "view_c", "view_sprout", "call")
    printf "\nThe Sprout struct callback costs %.2f ns more per call than the C one.\n", med["view_sprout"] - med["view_c"]
  }'
