#!/usr/bin/env python3
"""No-span arm of docs/alloc-span-v0.md step 0: inlining and fusion without the span.

usage: nospan_patch.py SRC DST

Eager (eager_patch.py) bundles five changes.  This arm keeps E1, E4 and E5 and drops the span, to
tell whether the span itself pays.  Placement is identical to stock for every request: there is no
cached pointer and no state beside the cursor; the fast path reads `g_hole_cur` and the region
table each time.  Changes:
  N1 sprout_gc_alloc_block splits into an always_inline fast path and a noinline slow path (today's
     body, unchanged).  The fast path takes a request only when all of these hold:
       - it is small (not SPROUT_SLOT_IS_LARGE);
       - the exact-class tail list g_hole_tails[cls] is empty (tails first, as today);
       - g_hole_cur sits in an ordinary region and the request's granules at the cursor are clear
         within one `occ` word (occ_clear_in_word), which is today's in-word case in
         sprout_holes_take/hole_find, and the main cursor is the one sprout_holes_slot picks;
       - no hook mode: stress, lineage, g_debug_alloc_enabled (read through one OR; the cold
         helper resolves the lazy -1s as the runtime does), and ALLOCTRACE (compile time: the
         fast path is absent).
     It then does every per-object write today's path does, in the same order, with the same
     values: `occ`, `r->bump`, header, `slotmap`, `youngmap`/`young_count` with minors on, both
     counts, the cursor granule.  With FL_VERIFY it calls sprout_holes_verify_cursor and
     sprout_holes_verify_alloc as sprout_holes_take does.
  N4 as eager's E4: sprout_alloc_obj always_inline, OBJ header written once (tag and arity
     together), lineage branch kept on the padded path, threshold test and
     g_debug_alloc_sprout_obj kept.
  N5 as eager's E5: sprout_alloc_closure always_inline.
"""
import sys
src, dst = sys.argv[1], sys.argv[2]
s = open(src).read()

def rep(old, new, count=1):
    global s
    n = s.count(old)
    if n != count:
        sys.exit(f"anchor count {n} != {count}: {old[:70]!r}")
    s = s.replace(old, new)

# N1: split sprout_gc_alloc_block.
rep('''static void* sprout_gc_alloc_block(SproutHeapKind kind, unsigned long long aux,
                                   size_t payload_bytes, const char* ctx) {
  size_t needed_slot = round16(8 + payload_bytes);''',
'''/* Is any per-object hook on?  Called only when the OR of the three switches is non-zero: one is
 * on, or a lazy -1 is unresolved.  Resolves them as the runtime does. */
__attribute__((noinline)) static int sprout_ns_hooks_on(void) {
  if (g_gc_stress < 0) { const char* e = getenv("SPROUT_GC_STRESS"); g_gc_stress = (e && e[0]=='1') ? 1 : 0; }
  return g_gc_stress == 1 || sprout_gc_lineage_on() || g_debug_alloc_enabled;
}

__attribute__((noinline)) static void* sprout_gc_alloc_block_slow(SproutHeapKind kind,
    unsigned long long aux, size_t payload_bytes, const char* ctx);

static inline __attribute__((always_inline)) void* sprout_gc_alloc_block(SproutHeapKind kind,
    unsigned long long aux, size_t payload_bytes, const char* ctx) {
#if !defined(SPROUT_GC_ALLOCTRACE)
  const size_t needed = round16(8 + payload_bytes);
  if (__builtin_expect(!SPROUT_SLOT_IS_LARGE(needed), 1)
      && __builtin_expect(g_hole_tails[needed / SPROUT_SLOT_GRAN] == NULL, 1)
      && __builtin_expect(g_hole_cur.ri < g_region_count, 1)) {
    SproutRegion* const r = &g_regions[g_hole_cur.ri];
    const size_t g = g_hole_cur.gran, n = needed / SPROUT_SLOT_GRAN;
    if (__builtin_expect(!r->is_large, 1) && __builtin_expect(occ_clear_in_word(r->occ, g, n), 1)
        && !(__builtin_expect((g_gc_stress | g_gc_lineage | g_debug_alloc_enabled) != 0, 0)
             && sprout_ns_hooks_on())) {
      if (__builtin_expect(g_holes_verify, 0)) {
        sprout_holes_verify_cursor(&g_hole_cur);
        sprout_holes_verify_alloc(&g_hole_cur, r, g, n);
      }
      char* const slot = r->base + g * SPROUT_SLOT_GRAN;
      g_hole_cur.gran = g + n;
      bitmap_set_range(r->occ, g, n);
      if (g * SPROUT_SLOT_GRAN + needed > r->bump) r->bump = g * SPROUT_SLOT_GRAN + needed;
      sprout_hdr_write(slot + 8, kind, aux);
      slotmap_set(r, g);
      if (g_gen.on) {
        youngmap_set(r, g);
        r->young_count++;
      }
      g_managed_heap_count++;
      g_managed_alloc_since_gc++;
      return slot + 8;
    }
  }
#endif
  return sprout_gc_alloc_block_slow(kind, aux, payload_bytes, ctx);
}

__attribute__((noinline)) static void* sprout_gc_alloc_block_slow(SproutHeapKind kind,
    unsigned long long aux, size_t payload_bytes, const char* ctx) {
  size_t needed_slot = round16(8 + payload_bytes);''')

# N4: constructor entry inlined, header written once.  Same text as eager's E4.
rep('''long long sprout_alloc_obj(long long tag, long long nfields) {
  if (nfields < 0 || nfields > SPROUT_MAX_OBJ_ARITY) {
    fprintf(stderr, "[sprout] sprout_alloc_obj: arity %lld out of 0..%d range\\n",
            nfields, SPROUT_MAX_OBJ_ARITY);
    abort();
  }
  if (nfields == 0) return sprout_make0(tag);
  void* payload = sprout_alloc_obj_raw((int)nfields, "sprout_alloc_obj: out of memory");
  sprout_obj_write_tag(payload, tag, (int)nfields);
  return sprout_ptr_word(payload);
}''',
'''__attribute__((always_inline)) long long sprout_alloc_obj(long long tag, long long nfields) {
  if (nfields < 0 || nfields > SPROUT_MAX_OBJ_ARITY) {
    fprintf(stderr, "[sprout] sprout_alloc_obj: arity %lld out of 0..%d range\\n",
            nfields, SPROUT_MAX_OBJ_ARITY);
    abort();
  }
  if (nfields == 0) return sprout_make0(tag);
  if (__builtin_expect(sprout_gc_lineage_on(), 0)) {
    void* payload = sprout_alloc_obj_raw((int)nfields, "sprout_alloc_obj: out of memory");
    sprout_obj_write_tag(payload, tag, (int)nfields);
    return sprout_ptr_word(payload);
  }
  sprout_gc_maybe_collect_threshold();
  void* payload = sprout_gc_alloc_block(SPROUT_HEAP_OBJ,
      ((unsigned long long)tag << SPROUT_OBJ_ARITY_BITS) |
      ((unsigned long long)(unsigned int)nfields & SPROUT_OBJ_ARITY_MASK),
      (size_t)nfields * 8, "sprout_alloc_obj: out of memory");
  if (g_debug_alloc_enabled) g_debug_alloc_sprout_obj++;
  return sprout_ptr_word(payload);
}''')

# N5
rep('''long long sprout_alloc_closure(long long size, long long arity) {''',
    '''__attribute__((always_inline)) long long sprout_alloc_closure(long long size, long long arity) {''')

open(dst, 'w').write(s)
print("patched ->", dst)
