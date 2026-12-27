#!/usr/bin/env bash
# Cost of a row callback that reaches its state through a C value handle (docs/c-handles-v0.md §5.5, §8).
#
#   1. Per-call cost: handle_bench.c calls a Sprout row callback N times through the pointer, as
#      `sqlite3_exec` does, with the count in foreign memory (stage 1: `unsafe_peek_i64` and
#      `unsafe_poke_64` on a malloc'd cell) against in a `Ref Int` behind `c_handle_get`.
#   2. Minor-collection pause with one live handle after TASKS tasks have each made and freed one,
#      against the same run with none live: the scan follows live handles, not the slots ever used.
#
# Compiles handle_bench.spr with stage 2 or later for the host target and links it at -O2. Prints the
# min and median over ROUNDS runs. Not a gate: the numbers are wall-clock.
#
# usage: bench.sh [rounds]   (default 7)
# env:   SPROUT_STAGE1  compiler binary (default build/compile_driver_bin_stage1)
#        N              callbacks per timed run (default 10000000)
#        TASKS          tasks in the pause measurement (default 100000)
#        BENCH_OUT      output directory (default: a temporary one, removed on exit)
set -euo pipefail

ROUNDS="${1:-7}"
DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
STAGE1="${SPROUT_STAGE1:-$REPO/build/compile_driver_bin_stage1}"
N="${N:-10000000}"
TASKS="${TASKS:-100000}"

if [[ -n "${BENCH_OUT:-}" ]]; then
  OUT="$BENCH_OUT"; mkdir -p "$OUT"
else
  OUT="$(mktemp -d "${TMPDIR:-/tmp}/c_handle_XXXXXX")"
  trap 'rm -rf "$OUT"' EXIT
fi

case "$(uname -s)" in
  Darwin) CLANG_EXTRA="-framework Security -framework CoreFoundation" ;;
  *) CLANG_EXTRA="" ;;
esac

[[ -x "$STAGE1" ]] || { echo "ERROR: $STAGE1 not found" >&2; exit 1; }

RUN_ENV=(env)
for v in $(compgen -e | grep '^SPROUT_' || true); do RUN_ENV+=(-u "$v"); done

TARGET="$(clang -print-target-triple)"
echo "==> Compiling for $TARGET" >&2
"$STAGE1" --emit-ir --target "$TARGET" "$REPO/stdlib" --package-root "$REPO" "$DIR/handle_bench.spr" > "$OUT/bench.ll"
grep -q 'call i128 @sprout_chandle_get' "$OUT/bench.ll" || { echo "ERROR: no handle get in the IR" >&2; exit 1; }
# shellcheck disable=SC2086
clang "$OUT/bench.ll" "$DIR/handle_bench.c" "$REPO"/runtime/*.c -O2 -Wno-override-module $CLANG_EXTRA -lm -o "$OUT/bench" 2> "$OUT/link.err" \
  || { cat "$OUT/link.err" >&2; exit 1; }
echo "load average: $( (uptime 2>/dev/null || echo unknown) | sed 's/.*load averages*: *//')" >&2

# ns per call, one line per run: <path> <ns>
: > "$OUT/calls.tsv"
for r in $(seq 1 "$ROUNDS"); do
  for k in 0 1; do
    if (( (k + r) % 2 == 0 )); then p=foreign; else p=handle; fi
    line="$("${RUN_ENV[@]}" "$OUT/bench" "$p" "$N")"
    echo "$line" | awk -v p="$p" '{ for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
      if (v["us"] < 0) { print "ERROR: " p ": wrong count" > "/dev/stderr"; exit 1 }
      printf "%s\t%.4f\n", p, v["us"] * 1000 / v["n"] }' >> "$OUT/calls.tsv"
  done
done

# minor-collection pauses after the tasks: <mode> <p50> <p99> <max> <minors> <roots>
: > "$OUT/pause.tsv"
for r in $(seq 1 "$ROUNDS"); do
  for mode in churn_live churn_none; do
    SPROUT_DEBUG_GC=1 SPROUT_GC_MINOR=1 "${RUN_ENV[@]}" "SPROUT_DEBUG_GC=1" "SPROUT_GC_MINOR=1" "$OUT/bench" "$mode" "$TASKS" 2>&1 >/dev/null \
      | grep '^\[sprout gc\] cycle' | grep 'kind=minor' \
      | sed -E 's/.* roots=([0-9]+) .* elapsed_us=([0-9]+) .*/\2 \1/' \
      | sort -n | awk -v m="$mode" '{ us[NR] = $1; roots[NR] = $2 } END {
          printf "%s\t%d\t%d\t%d\t%d\t%d\n", m, us[int((NR + 1) / 2)], us[int(NR * 0.99) > 0 ? int(NR * 0.99) : 1], us[NR], NR, roots[NR] }' >> "$OUT/pause.tsv"
  done
done

echo
echo "$N row callbacks per run, $ROUNDS runs per path"
echo
sort -t$'\t' -k1,1 -k2,2g "$OUT/calls.tsv" | awk -F'\t' '
  { k = $1; v[k, ++c[k]] = $2 }
  END {
    printf "| path | min ns/call | median ns/call | median / foreign |\n|---|---:|---:|---:|\n"
    n = split("foreign handle", names, " ")
    for (i = 1; i <= n; i++) {
      k = names[i]; m = c[k]
      med[k] = (m % 2) ? v[k, (m + 1) / 2] : (v[k, m / 2] + v[k, m / 2 + 1]) / 2
      printf "| %s | %.2f | %.2f | %.2fx |\n", k, v[k, 1], med[k], med[k] / med["foreign"]
    }
    printf "\nThe handle callback costs %.2f ns more per call than the foreign-memory one.\n", med["handle"] - med["foreign"]
  }'
echo
echo "Minor collections after $TASKS tasks each made and freed one handle (median over $ROUNDS runs of each statistic)"
echo
sort -t$'\t' -k1,1 -k2,2g "$OUT/pause.tsv" | awk -F'\t' '
  { k = $1; p50[k, ++c[k]] = $2; p99[k, c[k]] = $3; mx[k, c[k]] = $4; mn[k, c[k]] = $5; rt[k] = $6 }
  END {
    printf "| live handles | minors | p50 us | p99 us | max us | roots at the last minor |\n|---|---:|---:|---:|---:|---:|\n"
    n = split("churn_live churn_none", names, " ")
    for (i = 1; i <= n; i++) {
      k = names[i]; m = c[k]; h = int((m + 1) / 2)
      printf "| %s | %d | %d | %d | %d | %d |\n", (k == "churn_live" ? "1" : "0"), mn[k, h], p50[k, h], p99[k, h], mx[k, h], rt[k]
    }
  }'
