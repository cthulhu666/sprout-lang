#!/usr/bin/env bash
# Peak RSS, wall time and collection count for the byte-blind-trigger repros —
# docs/gc-byte-trigger-v0.md §1.
#
#   bench/gc_bytes/run.sh [program...]     # default: every program below
#
# Programs (bench/gc_bytes/<name>.sprout): churn_bytes churn_string live_mutvec_int
# live_mutvec_list, plus vec_literal, whose row is the COMPILER's peak RSS emitting it. Also
# many_large_strings and accumulate_1g, which are named, not default.
# Needs build/compile_driver_bin_stage1 (`just bootstrap-from-seed`). Output goes to
# ${OUT:-${TMPDIR:-/tmp}/sprout_gc_bytes}.
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
OUT="${OUT:-${TMPDIR:-/tmp}/sprout_gc_bytes}"
COMPILER="$REPO/build/compile_driver_bin_stage1"
PROGS=("$@"); [ ${#PROGS[@]} -gt 0 ] || PROGS=(churn_bytes churn_string live_mutvec_int live_mutvec_list vec_literal)
mkdir -p "$OUT"
[ -x "$COMPILER" ] || { echo "ERROR: $COMPILER missing; run: just bootstrap-from-seed" >&2; exit 1; }

# macOS `time -l` reports peak RSS in bytes; Linux `time -v` in KiB (as time_fields in
# bench/gc_trigger/measure.sh).
case "$(uname -s)" in
  Darwin) TIME_FLAG=-l; LINK_EXTRA=(-framework Security -framework CoreFoundation) ;;
  *)      TIME_FLAG=-v; LINK_EXTRA=(-lm -lpthread) ;;
esac

# <time output> -> "wall_s rss_mb"
time_fields() {
  if [ "$TIME_FLAG" = -l ]; then
    awk '/ real / { w = $1 } /maximum resident set size/ { r = $1 / 1048576 } END { printf "%.2f %.1f\n", w, r }' "$1"
  else
    awk -F': ' '/Elapsed \(wall clock\)/ { n = split($2, p, ":"); w = p[n] + (n > 1 ? p[n-1] * 60 : 0) }
                /Maximum resident set size/ { r = $2 / 1024 } END { printf "%.2f %.1f\n", w, r }' "$1"
  fi
}

printf '%-18s %8s %10s %12s\n' program wall_s rss_mb collections
for p in "${PROGS[@]}"; do
  src="$DIR/$p.sprout"
  if [ "$p" = vec_literal ]; then
    src="$OUT/vec_literal.sprout"
    bash "$DIR/gen_vec_literal.sh" > "$src"
    /usr/bin/time "$TIME_FLAG" "$COMPILER" --emit-ir "$REPO/stdlib" "$src" > "$OUT/$p.ll" 2> "$OUT/$p.time" \
      || { echo "$p: compile failed"; tail -3 "$OUT/$p.time"; continue; }
    read -r wall rss < <(time_fields "$OUT/$p.time")
    printf '%-18s %8s %10s %12s\n' "$p" "$wall" "$rss" "(compiler)"
    continue
  fi
  "$COMPILER" --emit-ir "$REPO/stdlib" "$src" > "$OUT/$p.ll" 2> "$OUT/$p.err" \
    || { echo "$p: compile failed"; tail -3 "$OUT/$p.err"; continue; }
  clang -O2 "$OUT/$p.ll" "$REPO"/runtime/*.c ${LINK_EXTRA[@]+"${LINK_EXTRA[@]}"} -o "$OUT/$p.bin" 2> "$OUT/$p.cerr" \
    || { echo "$p: link failed"; tail -3 "$OUT/$p.cerr"; continue; }
  /usr/bin/time "$TIME_FLAG" "$OUT/$p.bin" > "$OUT/$p.out" 2> "$OUT/$p.time" \
    || { echo "$p: run failed"; tail -3 "$OUT/$p.time"; continue; }
  read -r wall rss < <(time_fields "$OUT/$p.time")
  SPROUT_DEBUG_GC=1 "$OUT/$p.bin" > /dev/null 2> "$OUT/$p.gc"
  cycles=$(grep -c '^\[sprout gc\] cycle=' "$OUT/$p.gc" || true)
  atexit=$(grep -c 'reason=atexit' "$OUT/$p.gc" || true)
  printf '%-18s %8s %10s %12s\n' "$p" "$wall" "$rss" "$((cycles - atexit))"
done
