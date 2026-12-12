#!/usr/bin/env python3
"""Eager-maps arm of docs/alloc-span-v0.md step 0: the "inlining alone" control.

usage: eager_patch.py SRC DST

The allocator keeps the main cursor's current hole as hp/limit.  A request that fits bumps from hp
without reading `occ`, then does every per-object write today's path does: `occ` over the extent,
`r->bump`, the header, `slotmap`, `youngmap` and `young_count` with minors on, both counters, and
the main cursor's granule (so `g_hole_cur` always equals hp, and FL_VERIFY's cursor/alloc checks
run per object as today).  The threshold test stays in the same callers.  Differences from stock:
  E1 fast path always_inline in sprout_gc_alloc_block; the old body is the noinline slow path,
     which closes the span first and reopens one at the main cursor after a small request.
  E2 span opens only from the main cursor; never with SPROUT_DEBUG_ALLOC, stress, lineage or
     ALLOCTRACE (those keep their per-object work in the slow path, as alloc-span-v0 §5.5).
  E3 every other writer of occ / the region table / the cursor closes the span first:
     region_table_insert, region_table_remove, collection start, the post-sweep cursor reset.
  E4 sprout_alloc_obj is always_inline and writes the OBJ header once (tag and arity together).
  E5 sprout_alloc_closure is always_inline.
No cap: counts are per object, so the threshold test fires exactly as today.
Freed exact-class tails are taken only when a request misses the span (stock takes them first).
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

# Span state, next to the cursors it shadows.  hp == lim (both NULL when closed) never fits.
rep('''static SproutHoleCursor g_hole_cur, g_hole_ovf;''',
'''static SproutHoleCursor g_hole_cur, g_hole_ovf;
static char* g_ea_hp = NULL;            /* next free byte of the main cursor's hole */
static char* g_ea_lim = NULL;           /* end of that hole */
static SproutRegion* g_ea_r = NULL;     /* its region; valid only while hp < lim */
static inline void sprout_ea_close(void) { g_ea_hp = NULL; g_ea_lim = NULL; }''')

# E3: table changes move g_regions and the cursor's index.
rep('''static void region_table_insert(SproutRegion r) {''',
'''static void region_table_insert(SproutRegion r) {
  sprout_ea_close();''')
rep('''static void region_table_remove(size_t i) {''',
'''static void region_table_remove(size_t i) {
  sprout_ea_close();''')
rep('''  g_gc_active = 1;
  long long started_us = time_now_micros();''',
'''  g_gc_active = 1;
  sprout_ea_close();
  long long started_us = time_now_micros();''')
rep('''  g_hole_cur = (SproutHoleCursor){ 0, 0 };
  g_hole_ovf = (SproutHoleCursor){ 0, 0 };
  if (g_holes_verify) sprout_holes_verify_after_sweep();''',
'''  sprout_ea_close();
  g_hole_cur = (SproutHoleCursor){ 0, 0 };
  g_hole_ovf = (SproutHoleCursor){ 0, 0 };
  if (g_holes_verify) sprout_holes_verify_after_sweep();''')

# E1/E2: split sprout_gc_alloc_block.
rep('''static void* sprout_gc_alloc_block(SproutHeapKind kind, unsigned long long aux,
                                   size_t payload_bytes, const char* ctx) {
  size_t needed_slot = round16(8 + payload_bytes);''',
'''/* Open a span over the rest of the main cursor's hole, when it sits in one. */
static void sprout_ea_open(void) {
#if defined(SPROUT_GC_ALLOCTRACE)
  return;
#endif
  if (g_debug_alloc_enabled || sprout_gc_lineage_on()) return;
  if (g_gc_stress != 0) {
    if (g_gc_stress < 0) { const char* e = getenv("SPROUT_GC_STRESS"); g_gc_stress = (e && e[0]=='1') ? 1 : 0; }
    if (g_gc_stress) return;
  }
  const SproutHoleCursor* c = &g_hole_cur;
  if (c->ri >= g_region_count) return;
  SproutRegion* r = &g_regions[c->ri];
  if (r->is_large || c->gran >= SPROUT_OCC_NONE || bitmap_test(r->occ, c->gran)) return;
  const size_t e = occ_next_set(r->occ, c->gran);   /* SPROUT_OCC_NONE = the region's end */
  g_ea_r = r;
  g_ea_hp = r->base + c->gran * SPROUT_SLOT_GRAN;
  g_ea_lim = r->base + e * SPROUT_SLOT_GRAN;
}

__attribute__((noinline)) static void* sprout_gc_alloc_block_slow(SproutHeapKind kind,
    unsigned long long aux, size_t payload_bytes, const char* ctx);

static inline __attribute__((always_inline)) void* sprout_gc_alloc_block(SproutHeapKind kind,
    unsigned long long aux, size_t payload_bytes, const char* ctx) {
  const size_t needed = round16(8 + payload_bytes);
  if (__builtin_expect(!SPROUT_SLOT_IS_LARGE(needed) && (size_t)(g_ea_lim - g_ea_hp) >= needed, 1)) {
    char* const slot = g_ea_hp;
    SproutRegion* const r = g_ea_r;
    const size_t off = (size_t)(slot - r->base);
    const size_t g = off / SPROUT_SLOT_GRAN, n = needed / SPROUT_SLOT_GRAN;
    if (__builtin_expect(g_holes_verify, 0)) {
      sprout_holes_verify_cursor(&g_hole_cur);
      sprout_holes_verify_alloc(&g_hole_cur, r, g, n);
    }
    g_ea_hp = slot + needed;
    g_hole_cur.gran = g + n;
    bitmap_set_range(r->occ, g, n);
    if (off + needed > r->bump) r->bump = off + needed;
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
  return sprout_gc_alloc_block_slow(kind, aux, payload_bytes, ctx);
}

__attribute__((noinline)) static void* sprout_gc_alloc_block_slow(SproutHeapKind kind,
    unsigned long long aux, size_t payload_bytes, const char* ctx) {
  sprout_ea_close();
  size_t needed_slot = round16(8 + payload_bytes);''')
rep('''  if (g_gc_stress == 1 || sprout_gc_lineage_on()) sprout_gc_trace_alloc(slot_base + 8);
  return slot_base + 8;   /* payload pointer */''',
'''  if (g_gc_stress == 1 || sprout_gc_lineage_on()) sprout_gc_trace_alloc(slot_base + 8);
  sprout_ea_open();
  return slot_base + 8;   /* payload pointer */''')

# E4: constructor entry inlined, header written once.  The arity range check above it is
# unconditional, so HDRCHECK's arity check in sprout_obj_write_tag adds nothing here.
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

# E5
rep('''long long sprout_alloc_closure(long long size, long long arity) {''',
    '''__attribute__((always_inline)) long long sprout_alloc_closure(long long size, long long arity) {''')

open(dst, 'w').write(s)
print("patched ->", dst)
