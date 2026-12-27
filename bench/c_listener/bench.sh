#!/usr/bin/env bash
# Cost of a C listener (docs/c-listeners-v0.md §8): the cost of one post from a foreign thread, the
# latency from a post to `f` running on the runtime thread (idle: parked in `wait`; busy: running 50 us
# slices with `poll` between them), and calls per second through a `wait` loop against a `poll` loop.
#
# Compiles listener_bench.spr with stage 1 for the host target, links it at -O2 against listener_bench.c
# and the runtime, and runs each path ROUNDS times, the order of the two throughput loops rotating per
# round. Prints the median of the per-run numbers. Not a gate: the numbers are wall-clock.
#
# usage: bench.sh [rounds]   (default 5)
# env:   SPROUT_STAGE1  compiler binary (default build/compile_driver_bin_stage1)
#        POSTS          calls posted per `post` run (default 1000000)
#        SAMPLES        calls per latency run (default 2000)
#        CALLS          calls per throughput run (default 2000000)
# Every SPROUT_* variable is cleared for the timed runs.
set -euo pipefail

ROUNDS="${1:-5}"
DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
STAGE1="${SPROUT_STAGE1:-$REPO/build/compile_driver_bin_stage1}"
POSTS="${POSTS:-1000000}"
SAMPLES="${SAMPLES:-2000}"
CALLS="${CALLS:-2000000}"

OUT="$(mktemp -d "${TMPDIR:-/tmp}/c_listener_XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

case "$(uname -s)" in
  Darwin) CLANG_EXTRA="-framework Security -framework CoreFoundation" ;;
  *) CLANG_EXTRA="-lpthread" ;;
esac

RUN_ENV=(env)
for v in $(compgen -e | grep '^SPROUT_' || true); do RUN_ENV+=(-u "$v"); done

if [[ ! -x "$STAGE1" ]]; then
  echo "ERROR: $STAGE1 not found (run: just bootstrap-from-seed)" >&2
  exit 1
fi

TARGET="$(clang -print-target-triple)"
echo "==> Compiling for $TARGET" >&2
"$STAGE1" --emit-ir --target "$TARGET" "$REPO/stdlib" --package-root "$REPO" "$DIR/listener_bench.spr" > "$OUT/bench.ll"
grep -q '^define linkonce_odr void @"main\.stamped\$listen"' "$OUT/bench.ll" || { echo "ERROR: no listener thunk for main.stamped in the IR" >&2; exit 1; }

echo "==> Linking" >&2
# shellcheck disable=SC2086
clang "$OUT/bench.ll" "$DIR/listener_bench.c" "$REPO"/runtime/*.c -O2 -Wno-override-module $CLANG_EXTRA -lm -o "$OUT/bench" 2> "$OUT/link.err" \
  || { cat "$OUT/link.err" >&2; exit 1; }

echo "load average: $( (uptime 2>/dev/null || echo unknown) | sed 's/.*load averages*: *//')" >&2

run() { "${RUN_ENV[@]}" "$OUT/bench" "$1" "$2"; }
field() { tr ' ' '\n' <<<"$1" | sed -n "s/^$2=//p"; }
median() { sort -g | awk '{ v[NR] = $1 } END { print (NR % 2) ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2 }'; }

: > "$OUT/post.txt"; : > "$OUT/idle_p50.txt"; : > "$OUT/idle_p99.txt"; : > "$OUT/busy_p50.txt"; : > "$OUT/busy_p99.txt"
: > "$OUT/wait.txt"; : > "$OUT/poll.txt"
for r in $(seq 1 "$ROUNDS"); do
  echo "==> round $r/$ROUNDS" >&2
  line="$(run post "$POSTS")"
  [[ "$(field "$line" queued)" == "$POSTS" && "$(field "$line" refused)" == 0 ]] || { echo "ERROR: post run: $line" >&2; exit 1; }
  awk -v ns="$(field "$line" ns)" -v n="$POSTS" 'BEGIN { printf "%.2f\n", ns / n }' >> "$OUT/post.txt"
  line="$(run latency_idle "$SAMPLES")"; field "$line" p50_ns >> "$OUT/idle_p50.txt"; field "$line" p99_ns >> "$OUT/idle_p99.txt"
  line="$(run latency_busy "$SAMPLES")"; field "$line" p50_ns >> "$OUT/busy_p50.txt"; field "$line" p99_ns >> "$OUT/busy_p99.txt"
  if (( r % 2 )); then order=(wait poll); else order=(poll wait); fi
  for k in "${order[@]}"; do
    line="$(run "$k" "$CALLS")"
    awk -v ns="$(field "$line" ns)" -v n="$CALLS" 'BEGIN { printf "%.0f\n", n / (ns / 1e9) }' >> "$OUT/$k.txt"
  done
done

printf '\n%d runs per path, median of the per-run numbers\n\n' "$ROUNDS"
printf '| measurement | value |\n|---|---:|\n'
printf '| post from a foreign thread, ns per call (%d posts per run) | %s |\n' "$POSTS" "$(median < "$OUT/post.txt")"
printf '| latency post to f, runtime thread idle in wait, p50 ns (%d calls per run) | %s |\n' "$SAMPLES" "$(median < "$OUT/idle_p50.txt")"
printf '| latency post to f, runtime thread idle in wait, p99 ns | %s |\n' "$(median < "$OUT/idle_p99.txt")"
printf '| latency post to f, runtime thread busy (50 us slices, poll between), p50 ns | %s |\n' "$(median < "$OUT/busy_p50.txt")"
printf '| latency post to f, runtime thread busy, p99 ns | %s |\n' "$(median < "$OUT/busy_p99.txt")"
printf '| calls per second, wait loop (bursts of 100, %d calls per run) | %s |\n' "$CALLS" "$(median < "$OUT/wait.txt")"
printf '| calls per second, poll loop (same bursts) | %s |\n' "$(median < "$OUT/poll.txt")"
