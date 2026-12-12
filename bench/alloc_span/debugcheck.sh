#!/bin/bash
# Eager arm under the GC debug checks: HDRCHECK, minors, GENCHECK and FL_VERIFY (which runs
# sprout_holes_verify_cursor / g_hv_last on every allocation, fast path included).  Stock too, as
# the reference.  Output compared against stock_on from check.sh.
# usage: debugcheck.sh [workloads...]   (default: nq bench)
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}"
cd $R
DBG="SPROUT_GC_HDRCHECK=1 SPROUT_GC_MINOR=1 SPROUT_GC_GENCHECK=1 SPROUT_FL_VERIFY=1"
args() { [ $1 = cd ] && echo "--emit-ir stdlib stdlib/compiler/compile_driver.sprout"; }
O=$W/logs/check; mkdir -p $O
for w in ${@:-nq bench}; do
  for v in stock eager; do
    env $DBG /usr/bin/time -l $W/bin/$w.$v $(args $w) > $O/dbg_out_${w}_$v.txt 2> $O/dbg_err_${w}_$v.txt
    rc=$?
    sed -E 's/\([0-9.]+ ms\)//; s/[0-9]+\.[0-9]+//g; s/parse [0-9]+ ms/parse N ms/' $O/dbg_out_${w}_$v.txt > $O/dbg_outn_${w}_$v.txt
    if cmp -s $O/outn_${w}_stock_on.txt $O/dbg_outn_${w}_$v.txt; then same=yes; else same=NO; fi
    real=$(awk '/ real /{print $1}' $O/dbg_err_${w}_$v.txt)
    fails=$(grep -c 'FL_VERIFY\|GENCHECK\|HDRCHECK\|abort' $O/dbg_err_${w}_$v.txt)
    echo "$w $v debug rc=$rc real=$real check_failure_lines=$fails out_matches_stock_on=$same"
  done
done
