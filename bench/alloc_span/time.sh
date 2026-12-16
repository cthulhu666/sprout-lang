#!/bin/bash
# Interleaved timing.  ROUNDS rounds; each round runs every workload x arm once, the arm order
# rotated by one per round.  `uptime` is logged before and after each round.
# One line per run: run <workload> <arm> r<round> <real> <user> <sys> <cycles> <instructions>
# Arms (env ARMS overrides): stock_on eager_on stock_off eager_off oracle_off  (off = SPROUT_GC_THRESHOLD=0:
# collect only at exit). A run that exits non-zero aborts the script, so a startup failure is never timed.
# usage: ROUNDS=7 time.sh [workloads...] > logs/time.log
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}"
ROUNDS=${ROUNDS:-7}
cd $R
OFF="SPROUT_GC_DISABLE=1 SPROUT_GC_THRESHOLD=0 SPROUT_GC_ARENA_MB=65536"
args() { [ $1 = cd ] && echo "--emit-ir stdlib stdlib/compiler/compile_driver.sprout"; }
ARMS=(${ARMS:-stock_on eager_on stock_off eager_off oracle_off})
NA=${#ARMS[@]}
T=$W/logs/tmp_time.txt
for r in $(seq 1 $ROUNDS); do
  echo "uptime_before_r$r $(uptime)"
  for w in ${@:-nq bench json cd}; do
    for k in $(seq 0 $((NA - 1))); do
      arm=${ARMS[$(( (k + r) % NA ))]}
      v=${arm%_*}; env=""; [ ${arm#*_} = off ] && env=$OFF
      env $env /usr/bin/time -l $W/bin/$w.$v $(args $w) > /dev/null 2> $T
      rc=$?
      awk -v w=$w -v a=$arm -v r=$r -v rc=$rc '/ real /{re=$1; us=$3; sy=$5} /cycles elapsed/{cy=$1} /instructions retired/{ins=$1}
        END{printf "run %s %s r%d %s %s %s %s %s rc=%s\n", w, a, r, re, us, sy, cy, ins, rc}' $T
      [ $rc = 0 ] || { echo "time.sh: $w $arm exited $rc" >&2; exit 1; }
    done
  done
  echo "uptime_after_r$r $(uptime)"
done
rm -f $T
