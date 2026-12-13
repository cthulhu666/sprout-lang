#!/usr/bin/env bash
# Cost of a perform on compiled Sprout (docs/effect-handlers-v0.md §7).
#
# Compiles effects_perform_bench.sprout with stage 1, checks the emitted IR of each path, links it
# at -O2 against the runtime as separate translation units (as `just test` builds programs), and
# runs each path ROUNDS times. Prints the best ns per call. Not a gate: the numbers are wall-clock.
#
# usage: bench.sh [rounds]   (default 5)
# env:   SPROUT_STAGE1  compiler binary (default build/compile_driver_bin_stage1)
#        BENCH_OUT      output directory (default: a temporary one, removed on exit)
#        N_SCALE        percent of each path's call count (default 100)
set -euo pipefail

ROUNDS="${1:-5}"
DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
STAGE1="${SPROUT_STAGE1:-$REPO/build/compile_driver_bin_stage1}"
SCALE="${N_SCALE:-100}"
SRC="$DIR/effects_perform_bench.sprout"

if [[ -n "${BENCH_OUT:-}" ]]; then
  OUT="$BENCH_OUT"; mkdir -p "$OUT"
else
  OUT="$(mktemp -d "${TMPDIR:-/tmp}/effects_perform_XXXXXX")"
  trap 'rm -rf "$OUT"' EXIT
fi
LL="$OUT/bench.ll"
BIN="$OUT/bench"

case "$(uname -s)" in
  Darwin) CLANG_EXTRA="-framework Security -framework CoreFoundation" ;;
  *) CLANG_EXTRA="" ;;
esac

if [[ ! -x "$STAGE1" ]]; then
  echo "ERROR: $STAGE1 not found (run: just bootstrap-from-seed)" >&2
  exit 1
fi

echo "==> Compiling" >&2
"$STAGE1" --emit-ir "$REPO/stdlib" --package-root "$REPO" "$SRC" > "$LL"

# --- IR check -------------------------------------------------------------------------------
# body <regex>: the text of every function whose name matches (the two masked branches share
# the op name `msk`, so a pattern can match two).
body() { awk -v n="$1" '/^define / { p = ($0 ~ "^define .*@" n "\\(") } p { print }' "$LL"; }
count() { body "$1" | grep -cE -- "$2" || true; }

FAIL=0
# expect <function regex> <pattern> <exact count> <what the path claims>
expect() {
  local got
  got="$(count "$1" "$2")"
  if [[ "$got" == "$3" ]]; then
    printf '  ok    %-40s %-26s = %s\n' "$4" "$2" "$got"
  else
    printf '  FAIL  %-40s %-26s = %s, want %s\n' "$4" "$2" "$got" "$3"
    FAIL=1
  fi
}

echo "==> IR check" >&2
expect 'main\.loop_base' 'call i64 @(sprout_|char_from)' 0 "base: no runtime call"
expect 'main\.loop_c' 'call i64 @char_from_codepoint' 1 "c_call: direct call to the extern"
expect 'main\.loop_c' 'sprout_handler_lookup' 0 "c_call: no lookup"
expect 'main\.loop_closure' 'sprout_closure_arity_check' 1 "closure: arity check"
expect 'main\.loop_closure' 'call i64 \(i64, i64\) %t\$[0-9]+\$code' 1 "closure: indirect call"
expect 'main\.loop_perform' 'call i64 @sprout_handler_lookup' 1 "perform: lookup"
expect 'main\.loop_perform' 'call i64 \(i64, i64\) %t\$[0-9]+\$code' 1 "perform: indirect call"
expect 'main\.loop_perform' 'sprout_closure_arity_check' 0 "perform: no arity check"
expect '__sprout_ir_branch_[0-9]+_tgt' 'sprout_handler_(un)?mask' 0 "perform: branch unmasked"
expect 'main\.loop_masked' 'call i64 @sprout_handler_lookup' 1 "masked: lookup"
expect '__sprout_ir_branch_[0-9]+_msk' 'call i64 @sprout_handler_mask' 2 "masked: both branches mask"
expect '__sprout_ir_branch_[0-9]+_msk' 'call i64 @sprout_handler_unmask' 2 "masked: both branches unmask"
expect '__sprout_ir_branch_[0-9]+_msk' 'call i64 @sprout_handler_lookup' 2 "masked: both branches can perform bas"
expect '__sprout_ir_branch_[0-9]+_bas' 'sprout_handler_(un)?mask' 0 "masked: outer branches unmasked"
expect 'main\.loop_maybe' 'call i64 @sprout_handler_lookup' 1 "maybe: lookup"
expect '__sprout_ir_branch_[0-9]+_mby' 'sprout_handler_(un)?mask' 0 "maybe: branch unmasked"
expect '__sprout_ir_branch_[0-9]+_mby' 'call i64 @sprout_alloc_obj\(i64 1, i64 1\)' 1 "maybe: a boxed Just per perform"
expect 'main\.loop_maybe_closure' 'sprout_closure_arity_check' 1 "maybe_closure: arity check"
expect 'main\.loop_wide' 'call i64 @sprout_handler_lookup' 1 "wide: lookup"
expect 'main\.loop_wide' 'getelementptr i64, ptr %t\$[0-9]+\$fp, i64 103' 1 "wide: code slot 4 + 99 (o100)"
expect 'main\.run_wide' 'sprout_alloc_closure\(i64 1632, i64 0\)' 1 "wide: one frame of 4 + 200 words"
expect 'main\.loop_walk4' 'call i64 @sprout_handler_lookup' 1 "walk4: one lookup"
expect 'main\.walk4_frames' 'call i64 @sprout_handler_push' 4 "walk4: 4 frames above Tgt"
expect 'main\.loop_walk16' 'call i64 @sprout_handler_lookup' 1 "walk16: one lookup"
expect 'main\.walk16_frames' 'call i64 @sprout_handler_push' 16 "walk16: 16 frames above Tgt"
expect '__sprout_ir_branch_[0-9]+_pad16' 'sprout_handler_(un)?mask' 0 "walk16: pad branch unmasked"

if [[ "$FAIL" != 0 ]]; then
  echo "ERROR: the IR does not match the paths' claims" >&2
  exit 1
fi

echo "==> Linking" >&2
# shellcheck disable=SC2086
clang "$LL" "$REPO"/runtime/*.c -O2 $CLANG_EXTRA -o "$BIN" 2> "$OUT/link.err" \
  || { cat "$OUT/link.err" >&2; exit 1; }

# --- Runs -----------------------------------------------------------------------------------
# path:calls, sized so that each path runs at least 0.5 s on an Apple M3 Pro.
PATHS="base:2000000000 c_call:700000000 closure:300000000 perform:300000000 \
masked_idle:150000000 masked_perform:100000000 maybe:70000000 maybe_closure:70000000 \
wide:400000000 walk4:150000000 walk16:100000000"
SAMPLES="$OUT/samples.tsv"
: > "$SAMPLES"

for r in $(seq 1 "$ROUNDS"); do
  echo "==> round $r/$ROUNDS" >&2
  for spec in $PATHS; do
    name="${spec%%:*}"
    n=$(( ${spec##*:} * SCALE / 100 ))
    "$BIN" "$name" "$n" | awk '{ split($3, t, "="); split($4, c, "="); printf "%s\t%s\t%s\n", $1, t[2], c[2] }' >> "$SAMPLES"
  done
done

echo "| path | calls | ns per call (best of $ROUNDS) |"
echo "|---|---:|---:|"
for spec in $PATHS; do
  name="${spec%%:*}"
  n=$(( ${spec##*:} * SCALE / 100 ))
  awk -F'\t' -v p="$name" -v n="$n" '
    $1 == p { if (best == "" || $2 + 0 < best + 0) best = $2; sums[$3] = 1 }
    END { ns = 0; for (s in sums) ns++
          printf "| %s | %d | %s%s |\n", p, n, best, (ns > 1 ? " (checksums differ)" : "") }' "$SAMPLES"
done
