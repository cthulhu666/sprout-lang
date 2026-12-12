#!/usr/bin/env python3
"""Oracle copy of sprout_runtime.c: pure bump allocator, GC unusable.  usage: ab_patch.py SRC DST
Every patch below is listed in the report (P1..P5)."""
import sys
src, dst = sys.argv[1], sys.argv[2]
s = open(src).read()

def rep(old, new, count=1):
    global s
    n = s.count(old)
    if n != count:
        sys.exit(f"anchor count {n} != {count}: {old[:70]!r}")
    s = s.replace(old, new)

# P1: small-object path of sprout_gc_alloc_block -> pure bump through consecutive regions.
# Regions still come from open_new_region (registered, so region_find works). Header only.
# Split: an always_inline fast path (bump + header) and the original function, renamed _slow and
# noinline, whose small path now opens a fresh region and bumps from it (no occ/slotmap/young bits,
# no counters).  The large-object path is unchanged.
rep('''static void* sprout_gc_alloc_block(SproutHeapKind kind, unsigned long long aux,
                                   size_t payload_bytes, const char* ctx) {
  size_t needed_slot = round16(8 + payload_bytes);''',
'''static char* ab_cur = NULL;
static char* ab_end = NULL;
__attribute__((noinline)) static void* sprout_gc_alloc_block_slow(SproutHeapKind kind, unsigned long long aux,
                                   size_t payload_bytes, const char* ctx);
static inline __attribute__((always_inline)) void* sprout_gc_alloc_block(SproutHeapKind kind,
    unsigned long long aux, size_t payload_bytes, const char* ctx) {
  size_t needed = round16(8 + payload_bytes);
  if (__builtin_expect(!SPROUT_SLOT_IS_LARGE(needed) && (size_t)(ab_end - ab_cur) >= needed, 1)) {
    char* s = ab_cur;
    ab_cur += needed;
    sprout_hdr_write(s + 8, kind, aux);
    return s + 8;
  }
  return sprout_gc_alloc_block_slow(kind, aux, payload_bytes, ctx);
}
__attribute__((noinline)) static void* sprout_gc_alloc_block_slow(SproutHeapKind kind, unsigned long long aux,
                                   size_t payload_bytes, const char* ctx) {
  size_t needed_slot = round16(8 + payload_bytes);''')
rep('''  size_t cls = needed_slot / SPROUT_SLOT_GRAN;  /* class 1..256 */
  if (cls < 1) cls = 1;
  /* The slot comes from a freed tail or a hole; sprout_holes_slot sets `occ`. */
  SproutRegion* r = NULL;
  char* hs = sprout_holes_slot(needed_slot, cls, &r);''',
'''  {
    SproutRegion* nr = open_new_region();
    nr->bump = nr->cap;
    ab_cur = nr->base + needed_slot;
    ab_end = nr->base + nr->cap;
    sprout_hdr_write(nr->base + 8, kind, aux);
    return nr->base + 8;
  }
  size_t cls = needed_slot / SPROUT_SLOT_GRAN;  /* class 1..256 */
  if (cls < 1) cls = 1;
  /* The slot comes from a freed tail or a hole; sprout_holes_slot sets `occ`. */
  SproutRegion* r = NULL;
  char* hs = sprout_holes_slot(needed_slot, cls, &r);''')

# P2: threshold test free.
rep('''static void sprout_gc_maybe_collect_threshold(void) {
  if (g_gc_stress < 0)''', '''static void sprout_gc_maybe_collect_threshold(void) {
  return;
  if (g_gc_stress < 0)''')

# P3: membership no longer consults slotmap (never set); alignment + FREE-header checks kept.
rep('''  if (!slotmap_test(r, slot)) {
    SPROUT_PROF_HOT(sprout_prof_note_probe(0));
    return NULL;
  }
  /* No collector path writes a FREE header''', '''  (void)slot;
  /* No collector path writes a FREE header''')

# P4: inline vector tail is not released; it stays inside the vector (header aux unchanged).
rep('''static void sprout_vec_release_inline_tail(VectorVal* v) {
  char* hdr_addr''', '''static void sprout_vec_release_inline_tail(VectorVal* v) {
  return;
  char* hdr_addr''')

# P5: let LTO inline the ctor entry point into program code (cost 320 > threshold 225 otherwise);
# nfields is a constant at every codegen call site, so its range check and nullary branch fold.
rep('long long sprout_alloc_obj(long long tag, long long nfields) {',
    '__attribute__((always_inline)) long long sprout_alloc_obj(long long tag, long long nfields) {')

open(dst, 'w').write(s)
print("patched ->", dst)
