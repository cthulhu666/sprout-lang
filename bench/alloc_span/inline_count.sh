#!/bin/bash
# Direct call sites (bl) to the allocator entry points in each whole-program binary.
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}"
T=$W/logs/tmp_dis.txt
for w in bench nq cd json; do
  for v in stock eager oracle; do
    otool -tV $W/bin/$w.$v > $T
    printf "%-12s bl_alloc_obj=%-5s bl_alloc_closure=%-5s bl_gc_alloc_block=%-5s bl_alloc_block_slow=%-5s bl_alloc_obj_raw=%-5s sym_alloc_obj=%s\n" $w.$v \
      "$(grep -cE 'bl\s+_sprout_alloc_obj$' $T)" \
      "$(grep -cE 'bl\s+_sprout_alloc_closure$' $T)" \
      "$(grep -cE 'bl\s+_sprout_gc_alloc_block$' $T)" \
      "$(grep -cE 'bl\s+_sprout_gc_alloc_block_slow' $T)" \
      "$(grep -cE 'bl\s+_sprout_alloc_obj_raw' $T)" \
      "$(nm $W/bin/$w.$v | grep -cE ' _sprout_alloc_obj$')"
  done
done
rm -f $T
