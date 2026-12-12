#!/bin/bash
# Build every workload x runtime variant through a COPY of scripts/link_whole_program.sh.
# Each variant lives in arms/<v>/ with runtime/ and scripts/ beside each other, so the script's
# ROOT is arms/<v> and its bitcode cache is arms/<v>/build/runtime-bc: the repo's cache is untouched.
#   stock:  the repo runtime as is
#   eager:  eager_patch.py
#   oracle: oracle_patch.py (the prior run's oracle, unchanged)
# usage: build.sh [variants...]   (default: stock eager oracle)
set -euo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}"
export PATH=/opt/homebrew/opt/llvm/bin:$PATH   # what the repo's mise.toml puts first
FW="-framework Security -framework CoreFoundation"
mkdir -p $W/bin $W/logs
for v in ${@:-stock eager oracle}; do
  A=$W/arms/$v
  rm -rf $A
  mkdir -p $A/runtime $A/scripts
  cp $R/runtime/*.c $R/runtime/*.h $A/runtime/
  cp $R/scripts/link_whole_program.sh $A/scripts/
  case $v in
    stock) ;;
    eager) python3 -I $D/eager_patch.py $R/runtime/sprout_runtime.c $A/runtime/sprout_runtime.c ;;
    oracle) python3 -I $D/oracle_patch.py $R/runtime/sprout_runtime.c $A/runtime/sprout_runtime.c ;;
  esac
  diff -u $R/runtime/sprout_runtime.c $A/runtime/sprout_runtime.c > $W/logs/runtime_$v.diff || true
  for w in bench nq cd json; do
    bash $A/scripts/link_whole_program.sh $W/ir/$w.ll $W/bin/$w.$v $FW 2> $W/logs/build_$w.$v.err
    echo "built $w.$v"
  done
done
