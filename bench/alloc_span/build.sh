#!/bin/bash
# Build every workload x runtime variant through a COPY of scripts/link_whole_program.sh.
# Each variant lives in arms/<v>/ with runtime/ and scripts/ beside each other, so the script's
# ROOT is arms/<v> and its bitcode cache is arms/<v>/build/runtime-bc: the repo's cache is untouched.
#   stock:  the repo runtime as is
#   master: MASTER_REF's runtime (default master), exported with git archive
#   eager:  eager_patch.py
#   nospan: nospan_patch.py (eager's inlining and header fusion, no span)
#   oracle: oracle_patch.py (the prior run's oracle, unchanged)
# usage: build.sh [variants...]   (default: stock eager nospan oracle; master is opt-in)
# env: WORKLOADS (default "bench nq cd json")
set -euo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}"
export PATH=/opt/homebrew/opt/llvm/bin:$PATH   # what the repo's mise.toml puts first
FW="-framework Security -framework CoreFoundation"
mkdir -p $W/bin $W/logs
for v in ${@:-stock eager nospan oracle}; do
  A=$W/arms/$v
  rm -rf $A
  mkdir -p $A/runtime $A/scripts
  cp $R/runtime/*.c $R/runtime/*.h $A/runtime/
  cp $R/scripts/link_whole_program.sh $A/scripts/
  case $v in
    stock) ;;
    master) rm -rf $A/runtime; git -C $R archive ${MASTER_REF:-master} runtime | tar -x -C $A ;;
    eager) python3 -I $D/eager_patch.py $R/runtime/sprout_runtime.c $A/runtime/sprout_runtime.c ;;
    nospan) python3 -I $D/nospan_patch.py $R/runtime/sprout_runtime.c $A/runtime/sprout_runtime.c ;;
    oracle) python3 -I $D/oracle_patch.py $R/runtime/sprout_runtime.c $A/runtime/sprout_runtime.c ;;
  esac
  diff -u $R/runtime/sprout_runtime.c $A/runtime/sprout_runtime.c > $W/logs/runtime_$v.diff || true
  for w in ${WORKLOADS:-bench nq cd json}; do
    bash $A/scripts/link_whole_program.sh $W/ir/$w.ll $W/bin/$w.$v $FW 2> $W/logs/build_$w.$v.err
    echo "built $w.$v"
  done
done
