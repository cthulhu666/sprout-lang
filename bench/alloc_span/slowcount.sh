#!/bin/bash
# How often the eager arm leaves its fast path, GC on: counts sprout_gc_alloc_block_slow calls and
# spans opened, printed at exit.  Per-TU build (counts do not depend on the link).
set -uo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}"
export PATH=/opt/homebrew/opt/llvm/bin:$PATH
A=$W/arms/eager_count
rm -rf $A; mkdir -p $A
cp $W/arms/eager/runtime/*.c $W/arms/eager/runtime/*.h $A/
python3 -I - $A/sprout_runtime.c <<'EOF'
import sys
p = sys.argv[1]; s = open(p).read()
def rep(o, n):
    global s
    assert s.count(o) == 1, o[:60]
    s = s.replace(o, n)
rep('''static void sprout_ea_open(void) {''', '''static unsigned long long g_ec_slow, g_ec_open;
__attribute__((destructor)) static void sprout_ec_dump(void) {
  fprintf(stderr, "[ec] slow=%llu spans_opened=%llu\\n", g_ec_slow, g_ec_open);
}
static void sprout_ea_open(void) {''')
rep('''  g_ea_r = r;
  g_ea_hp = r->base''', '''  g_ec_open++;
  g_ea_r = r;
  g_ea_hp = r->base''')
rep('''    unsigned long long aux, size_t payload_bytes, const char* ctx) {
  sprout_ea_close();''', '''    unsigned long long aux, size_t payload_bytes, const char* ctx) {
  g_ec_slow++;
  sprout_ea_close();''')
open(p, "w").write(s)
EOF
args() { [ $1 = cd ] && echo "--emit-ir stdlib stdlib/compiler/compile_driver.sprout"; }
for w in nq bench json cd; do
  clang -O2 $W/ir/$w.ll $A/sprout_runtime.c $A/sprout_poll.c $A/sprout_scheduler.c \
    -framework Security -framework CoreFoundation -o $W/bin/$w.eager_count 2>/dev/null
  echo "$w $(cd $R && $W/bin/$w.eager_count $(args $w) 2>&1 >/dev/null | grep '^\[ec\]')"
  rm -f $W/bin/$w.eager_count
done
rm -rf $A
