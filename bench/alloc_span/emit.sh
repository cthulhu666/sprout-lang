#!/bin/bash
# Emit the four workloads' IR with the repo's stage-1 compiler (current with the seed).
#   bench: uncharted-suns tests/loam/bench_body_stack.spr at figures=1500 (bench_body_stack.spr),
#          package root uncharted-suns, as its Justfile does
#   nq:    examples/nqueens.sprout
#   cd:    the self-compile: compile_driver.sprout's own IR (= bootstrap/compile_driver.ll)
#   json:  the #942 probe (json_probe.sprout)
set -euo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}"
U="${UNSUNS:?set UNSUNS to an uncharted-suns checkout}"
C=$R/build/compile_driver_bin_stage1
mkdir -p $W/ir
cp $D/bench_body_stack.spr $W/ir/bench_body_stack.spr
$C --emit-ir $R/stdlib --package-root $U $W/ir/bench_body_stack.spr > $W/ir/bench.ll
$C --emit-ir $R/stdlib --package-root $R $R/examples/nqueens.sprout > $W/ir/nq.ll
$C --emit-ir $R/stdlib --package-root $R $R/stdlib/compiler/compile_driver.sprout > $W/ir/cd.ll
sed "s|@SYNTH_JSON@|$W/data/synth.json|" $D/json_probe.sprout > $W/ir/json_probe.sprout
$C --emit-ir $R/stdlib $W/ir/json_probe.sprout > $W/ir/json.ll
cmp -s $W/ir/cd.ll $R/bootstrap/compile_driver.ll && echo "cd.ll == seed" || echo "cd.ll differs from seed"
ls -la $W/ir
