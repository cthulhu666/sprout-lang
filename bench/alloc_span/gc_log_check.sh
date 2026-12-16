#!/bin/bash
# Premise 8.1 #1 of docs/alloc-span-v0.md: the inline fast path places every request where stock
# does.  Builds nqueens and the self-compile against stock's runtime and the working tree's, runs
# both with SPROUT_DEBUG_GC=1, masks the timing and byte fields, and requires the `[sprout` lines (and the
# programs' own output) to be identical.  Needs build/compile_driver_bin_stage1 and clang.
# usage: gc_log_check.sh [STOCK_REF]   (default: the merge base of HEAD and origin/master)
# env: ALLOC_SPAN_WORK  scratch dir (default ${TMPDIR:-/tmp}/alloc_span); nothing is written into the repo.
set -euo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}/gclog"
REF="${1:-$(git -C "$R" merge-base HEAD origin/master)}"
C="$R/build/compile_driver_bin_stage1"
FW=""
[ "$(uname)" = Darwin ] && FW="-framework Security -framework CoreFoundation"
[ "$(uname)" = Linux ] && FW="-D_GNU_SOURCE"
rm -rf "$W"
mkdir -p "$W/stock" "$W/tree"
git -C "$R" archive "$REF" runtime | tar -x -C "$W/stock"
cp -R "$R/runtime" "$W/tree/"
echo "stock = $REF ($(git -C "$R" rev-parse --short "$REF")), tree = working copy"

# workload name -> compiler arguments (nq: examples/nqueens.sprout; cd: the self-compile).
args() {
  case $1 in
    nq) echo "--emit-ir $R/stdlib --package-root $R $R/examples/nqueens.sprout" ;;
    cd) echo "--emit-ir $R/stdlib --package-root $R $R/stdlib/compiler/compile_driver.sprout" ;;
  esac
}
run_args() {  # the built binary's own arguments
  case $1 in
    nq) echo "" ;;
    cd) echo "--emit-ir stdlib stdlib/compiler/compile_driver.sprout" ;;
  esac
}

fail=0
for w in nq cd; do
  # shellcheck disable=SC2046 # args splits on purpose
  "$C" $(args $w) > "$W/$w.ll"
  for v in stock tree; do
    # shellcheck disable=SC2086
    clang -O2 "$W/$w.ll" "$W/$v"/runtime/*.c $FW -o "$W/$w.$v"
    # shellcheck disable=SC2046
    (cd "$R" && SPROUT_DEBUG_GC=1 "$W/$w.$v" $(run_args $w)) > "$W/$w.$v.out" 2> "$W/$w.$v.err"
    # The byte fields and the budget (docs/gc-byte-trigger-v0.md §4.5) are dropped: a stock before them has none, and threshold= is the object trigger's.
    sed -E 's/elapsed_us=[^ ]*/elapsed_us=X/g; s/sweep_us=[^ ]*/sweep_us=X/g; s/ (scanned|unscanned|corpse|alloc_bytes|free_bytes|heap_bytes_before|heap_bytes_after|budget_bytes|threshold)=[^ ]*//g' "$W/$w.$v.err" \
      | grep '^\[sprout' > "$W/$w.$v.log"
    # nqueens prints its own timings, "(12.3 ms)"
    sed -E 's/\([0-9.]+ ms\)/(X ms)/' "$W/$w.$v.out" > "$W/$w.$v.outm"
  done
  lines=$(wc -l < "$W/$w.stock.log" | tr -d ' ')
  if [ "$lines" -eq 0 ]; then
    echo "$w: stock logged no [sprout lines (nothing to compare)"; fail=1; continue
  fi
  if cmp -s "$W/$w.stock.log" "$W/$w.tree.log" && cmp -s "$W/$w.stock.outm" "$W/$w.tree.outm"; then
    echo "$w: identical ($lines [sprout lines, output equal)"
  else
    echo "$w: DIFFERS"
    diff "$W/$w.stock.log" "$W/$w.tree.log" | head -20 || true
    cmp "$W/$w.stock.outm" "$W/$w.tree.outm" || true
    fail=1
  fi
done
exit $fail
