#!/bin/bash
# Correctness and GC-off checks.  One run per (workload, arm) under SPROUT_DEBUG_GC=1 with
# /usr/bin/time -l: rc, output vs stock_on (timings stripped), GC cycle lines, peak RSS.
# Arms: stock_on eager_on stock_off eager_off oracle_off. A non-zero exit fails the script.
# usage: check.sh [workloads...]
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}"
cd $R
OFF="SPROUT_GC_DISABLE=1 SPROUT_GC_THRESHOLD=0 SPROUT_GC_ARENA_MB=65536"
args() { [ $1 = cd ] && echo "--emit-ir stdlib stdlib/compiler/compile_driver.sprout"; }
O=$W/logs/check; mkdir -p $O
failed=0
for w in ${@:-nq bench json cd}; do
  for arm in stock_on eager_on stock_off eager_off oracle_off; do
    v=${arm%_*}; env=""; [ ${arm#*_} = off ] && env=$OFF
    env $env SPROUT_DEBUG_GC=1 /usr/bin/time -l $W/bin/$w.$v $(args $w) > $O/out_${w}_$arm.txt 2> $O/err_${w}_$arm.txt
    rc=$?
    rss=$(awk '/maximum resident set size/{printf "%.0f", $1/1048576}' $O/err_${w}_$arm.txt)
    cyc=$(grep -c 'cycle=' $O/err_${w}_$arm.txt)
    sed -E 's/\([0-9.]+ ms\)//; s/[0-9]+\.[0-9]+//g; s/parse [0-9]+ ms/parse N ms/' $O/out_${w}_$arm.txt > $O/outn_${w}_$arm.txt
    if cmp -s $O/outn_${w}_stock_on.txt $O/outn_${w}_$arm.txt; then same=yes; else same=NO; fi
    echo "$w $arm rc=$rc rss_MiB=$rss gc_cycle_lines=$cyc out_matches_stock_on=$same"
    [ $rc = 0 ] || { echo "check.sh: $w $arm exited $rc" >&2; failed=1; }
  done
done
exit $failed
