#!/bin/bash
# Do the debug checks see the eager fast path?  Two mutants of the eager runtime, each run on
# nqueens under the debugcheck.sh switches; each must abort.
#   m_young: the fast path skips its `youngmap` bit      (GENCHECK)
#   m_slot:  the fast path skips its `slotmap` bit       (HDRCHECK / GENCHECK)
#   m_cur:   the fast path does not move g_hole_cur.gran (FL_VERIFY: cursor moved backward)
# (A mutant that skips the `occ` write ran clean on nqueens: no reader of `occ` reaches those
#  granules before the next sweep rebuilds it, which is the premise the span design relies on.)
set -uo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}"
export PATH=/opt/homebrew/opt/llvm/bin:$PATH
FW="-framework Security -framework CoreFoundation"
DBG="SPROUT_GC_HDRCHECK=1 SPROUT_GC_MINOR=1 SPROUT_GC_GENCHECK=1 SPROUT_FL_VERIFY=1"
for m in m_young m_slot m_cur; do
  A=$W/arms/$m
  rm -rf $A; mkdir -p $A/runtime $A/scripts
  cp $W/arms/eager/runtime/*.c $W/arms/eager/runtime/*.h $A/runtime/
  cp $R/scripts/link_whole_program.sh $A/scripts/
  case $m in
    m_young) old='      youngmap_set(r, g);
      r->young_count++;'; new='      r->young_count++;' ;;
    m_slot) old='    slotmap_set(r, g);
    if (g_gen.on) {'; new='    if (g_gen.on) {' ;;
    m_cur) old='    g_hole_cur.gran = g + n;
    bitmap_set_range'; new='    bitmap_set_range' ;;
  esac
  OLD="$old" NEW="$new" python3 -I -c '
import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ["OLD"]
assert s.count(o) == 1, "anchor"
open(p, "w").write(s.replace(o, os.environ["NEW"]))' $A/runtime/sprout_runtime.c
  bash $A/scripts/link_whole_program.sh $W/ir/nq.ll $W/bin/nq.$m $FW 2>/dev/null
  (cd $R && env $DBG $W/bin/nq.$m > /dev/null 2> $W/logs/check/mutant_$m.err); rc=$?
  echo "$m rc=$rc first_error: $(grep -m1 -E 'FL_VERIFY|GENCHECK|HDRCHECK|sprout\]' $W/logs/check/mutant_$m.err)"
  rm -rf $A $W/bin/nq.$m
done
