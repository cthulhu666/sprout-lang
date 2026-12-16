/* GENCHECK on the occupancy-map collector (docs/gc-stage2-v0.md §5.7, §6 premises 2, 3, 5-7, 10, 11, 13-16),
 * driven directly with minor collections on.  Collection is explicit: the budget is zeroed
 * after each one, so only `collect` runs the collector.  An object is made old the real way,
 * rooted across g_gen.promote_age collections, the first a major.
 *
 *   positive       — an old heap, minors and majors, young survivors that stay young, vectors with
 *                    out-of-line buffers, bytes and builders (young and promoted), a large object
 *                    and inline-tail release; GENCHECK passes throughout.
 *   scribble       — every hole is filled with junk that looks like headers and part of it is
 *                    allocated into; no walk steps over a hole by header (premise 14).
 *   tail_retained  — an old vector in a region with no young object releases its inline tail;
 *                    the next minor must drop the tail from `occ`.
 *   *_verify, *_hdrcheck — the positive and scribble cases again with SPROUT_FL_VERIFY=1 or
 *                    SPROUT_GC_HDRCHECK=1: the verify and HDRCHECK walks hold on a real heap.
 *   *_lineage      — the positive and scribble cases again with SPROUT_GC_LINEAGE=1, which keeps
 *                    each dead OBJ as a POISON corpse in `slotmap` and `oldocc`.
 *   lineage_corpses — dead young OBJs become corpses in a minor and stay through minors and
 *                    majors; nothing is allocated over one, a marker that reaches one leaves it
 *                    alone, and a region holding only corpses is kept.
 *   *_trace        — under SPROUT_GC_LINEAGE=1 without STRESS, a released vector tail and a dead
 *                    large object each fire the free anchor (sprout_gc_trace_free), recorded by
 *                    hooks this file supplies (SPROUT_GC_TRACE_HOOKS_EXTERNAL).
 *   bad_*          — each corrupts one map, count or list after a clean collection and runs the
 *                    check, which must abort with its own message (the caller checks it).
 *   bad_fl_*       — the same under SPROUT_FL_VERIFY=1 (premise 12): the cursors, the tail lists
 *                    and each allocation's extent.  bad_hdr_* — under SPROUT_GC_HDRCHECK=1: a
 *                    header whose step does not land on a `slotmap` start or the run's end, and a
 *                    zeroed (FREE) header.  bad_bit13_before_major — the remembered bit on a header
 *                    outside the set when a major starts.
 *   bad_corpse_*, bad_poison_* — under SPROUT_GC_LINEAGE=1 a corpse missing from `oldocc` or a
 *                    wrong poison count; without lineage a POISON header at all.
 *   bad_total_*    — the byte-total walk (docs/gc-byte-trigger-v0.md §6): a payload counted in the
 *                    wrong class, a corpse counted as scanned, a large body in the wrong class, a
 *                    drifted old carry, a drifted old granule count and a drifted old part each
 *                    abort with their own message.
 *   counter_charges — each allocation adds what it takes to g_gc_alloc_bytes, a growth only its
 *                    delta, and a collection zeroes it; the live totals match.
 *
 * `k_cases` lists every case and the switch it sets; main sets the environment before
 * sprout_set_argv. */
#include <stdio.h>
#include <stdlib.h>

#define SPROUT_GC_TRACE_HOOKS_EXTERNAL
#include "../../runtime/sprout_runtime.c"
#include "runtime_case.h"

/* The lineage anchors `just gc-trace` breaks on, recorded: 'A' for an allocation, 'F' for a free. */
typedef struct { char op; const void* payload; } TraceEvent;
static TraceEvent g_trace[64];
static size_t g_trace_n;
static void trace_note(char op, void* payload) {
  if (g_trace_n < sizeof g_trace / sizeof g_trace[0]) g_trace[g_trace_n++] = (TraceEvent){ op, payload };
}
void sprout_gc_trace_alloc(void* payload) { trace_note('A', payload); }
void sprout_gc_trace_free(void* payload) { trace_note('F', payload); }
static int trace_seen(char op, const void* payload) {
  for (size_t i = 0; i < g_trace_n; i++)
    if (g_trace[i].op == op && g_trace[i].payload == payload) return 1;
  return 0;
}

static void* g_chain;     /* permanent root: head of the old chain of Refs */
static long long g_tail;  /* last Ref of the chain */
static void* g_o[8];      /* permanent roots: the objects a case keeps alive */

static void collect(void) {
  sprout_gc_collect_with_reason("threshold");
  g_gc_budget_bytes = 0;  /* the policy re-sets it; only `collect` collects here */
}

static void collect_major(void) {
  sprout_gc_collect_with_reason("atexit");
  g_gc_budget_bytes = 0;
}

static void register_roots(void) {
  register_root_slot(&g_chain, SPROUT_ROOT_PTR, 0);
  for (size_t i = 0; i < sizeof g_o / sizeof g_o[0]; i++) register_root_slot(&g_o[i], SPROUT_ROOT_PTR, 0);
}

static long long W(void* p) { return (long long)(uintptr_t)p; }
static void* P(long long w) { return (void*)(uintptr_t)w; }

/* A chain of n Refs rooted at g_chain. */
static void extend_chain(long long n) {
  for (long long i = 0; i < n; i++) {
    long long x = ref_new(0);
    if (g_chain == NULL) g_chain = P(x);
    else ref_write(g_tail, x);
    g_tail = x;
  }
}

/* n OBJs of one to five fields nothing roots (corpses under lineage). */
static void garbage_objs(int n) {
  for (int i = 0; i < n; i++) {
    long long o = sprout_alloc_obj(7, 1 + i % 5);
    for (int f = 0; f < 1 + i % 5; f++) ((long long*)P(o))[f] = 0;
  }
}

/* Strings of mixed classes, vectors with out-of-line buffers, bytes, builders, a large
 * object and OBJs, none rooted. */
static void churn(int round) {
  garbage_objs(100);
  for (int i = 0; i < 400; i++) make_str(1 + ((size_t)i * 7 + (size_t)round) % 200);
  for (int i = 0; i < 6; i++) {
    vec_make_filled(600 + i, 0);
    bytes_singleton(i);
    bytes_builder_append(bytes_builder_u16_be(i), bytes_builder_u16_be(i + 1));
  }
  long long v = vec_make_filled(100, 0);
  vector_push(v, 1);
  make_str(10000 + (size_t)round);
}

static int positive(void) {
  register_roots();
  g_o[0] = P(vec_make_filled(600, 0));                                      /* out-of-line, old */
  g_o[1] = P(vec_make_filled(100, 0));                                      /* inline, old, grows */
  g_o[2] = P(make_str(10000));                                              /* large, old */
  g_o[3] = P(bytes_singleton(7));                                           /* bytes, old */
  g_o[4] = P(bytes_builder_append(bytes_builder_u16_be(1), bytes_builder_u16_be(2)));  /* builder */
  extend_chain(2000);
  age_to_old(W(g_chain), collect);
  check(g_gen.n_major == 1, "the first collection is a major");
  check(is_old(W(g_o[0])) && is_old(W(g_o[1])) && is_old(W(g_o[3])) && is_old(W(g_o[4])),
        "the owners are old");
  for (int round = 0; round < 30; round++) {
    churn(round);
    for (int i = 0; i < 10; i++) {  /* young survivors, promoted by later minors */
      long long x = ref_new(0);
      ref_write(g_tail, x);
      g_tail = x;
    }
    g_o[5] = P(vec_make_filled(600 + round, 0));                              /* young, out of line */
    g_o[6] = P(bytes_builder_append(bytes_builder_u16_be(round), bytes_builder_u16_be(1)));
    g_o[7] = P(vec_make_filled(200, 0));                                      /* young, inline */
    if (round % 3 == 1) vector_push(W(g_o[7]), 1);                            /* releases a young tail */
    if (round % 4 == 1) vector_push(W(g_o[1]), round);                        /* old: tail, then growth */
    if (round % 7 == 6) collect_major(); else collect();
  }
  check(g_gen.n_minor > 15 && g_gen.n_major >= 4, "minors and majors ran");
  check(chain_length(g_chain) == 2000 + 300, "the chain, with its survivors, is intact");
  check(vector_length(W(g_o[0])) == 600 && vector_length(W(g_o[1])) > 100, "the vectors are intact");
  check(bytes_length(W(g_o[3])) == 1 && sprout_heap_lookup(g_o[2]) != NULL, "bytes and the large string are intact");
  return g_failed;
}

/* Fill every hole below the bump of every ordinary region with junk: 0xFF bytes, and at the
 * first granule of each run a header that is a plausible OBJ of 3 fields. */
static void scribble_holes(void) {
  const uint64_t obj = sprout_hdr_make(SPROUT_HEAP_OBJ, 3);
  size_t runs = 0;
  for (size_t ri = 0; ri < g_region_count; ri++) {
    SproutRegion* r = &g_regions[ri];
    if (r->is_large) continue;
    const size_t top = r->bump / SPROUT_SLOT_GRAN;
    for (size_t g = 0; g < top;) {
      if (bitmap_test(r->occ, g)) { g++; continue; }
      size_t e = g;
      while (e < top && !bitmap_test(r->occ, e)) e++;
      memset(r->base + g * SPROUT_SLOT_GRAN, 0xFF, (e - g) * SPROUT_SLOT_GRAN);
      memcpy(r->base + g * SPROUT_SLOT_GRAN, &obj, sizeof obj);
      runs++;
      g = e;
    }
  }
  check(runs > 0, "the collection left holes to scribble on");
}

static int scribble(void) {
  register_roots();
  for (int i = 0; i < 3000; i++) {  /* survivors interleaved with garbage of other sizes */
    extend_chain(1);
    make_str(1 + (size_t)i % 150);
    ref_new(i);
  }
  age_to_old(W(g_chain), collect);
  for (int round = 0; round < 4; round++) {
    for (int i = 0; i < 1500; i++) {
      if (i % 3 == 0) extend_chain(1);
      make_str(1 + (size_t)(i + round) % 120);
    }
    collect();
    scribble_holes();
    garbage_refs(400);                  /* allocates into part of the holes */
    garbage_objs(200);
    for (int i = 0; i < 100; i++) make_str(1 + (size_t)i % 90);
    collect();
    scribble_holes();
    collect_major();
    scribble_holes();
    garbage_refs(50);
    collect();
  }
  check(chain_length(g_chain) == 3000 + 4 * 500, "the chain is intact");
  return g_failed;
}

static int tail_retained(void) {
  register_roots();
  g_o[0] = P(vec_make_filled(100, 0));
  age_to_old(W(g_o[0]), collect);
  check(is_old(W(g_o[0])), "the vector is old");
  SproutRegion* r = region_find(g_o[0]);
  check(r != NULL && !r->is_large && r->young_count == 0, "its region holds no young object");
  const size_t hdr = (size_t)((char*)g_o[0] - 8 - r->base);
  const size_t old_slot = slot_bytes(SPROUT_HEAP_VECTOR, 100);
  const size_t new_slot = slot_bytes(SPROUT_HEAP_VECTOR, 0);
  vector_push(W(g_o[0]), 1);            /* past the inline capacity: the tail is released */
  collect();                            /* a minor that sweeps only young regions */
  check(g_gen.n_minor >= 1, "the last collection is a minor");
  const size_t first = (hdr + new_slot) / SPROUT_SLOT_GRAN, n = (old_slot - new_slot) / SPROUT_SLOT_GRAN;
  int held = 0;
  for (size_t g = first; g < first + n; g++) held += bitmap_test(r->occ, g);
  check(held == 0, "the freed tail left `occ` at the next minor");
  check(bitmap_test(r->occ, hdr / SPROUT_SLOT_GRAN), "the vector itself is still in `occ`");
  check(vector_length(W(g_o[0])) == 101, "the vector is intact");
  return g_failed;
}

/* Under LINEAGE (no STRESS) a vector's released inline tail gets the free anchor at its payload,
 * so the next object allocated there reads as an alias of the old inline area. */
static int tail_release_trace(void) {
  register_roots();
  g_o[0] = P(vec_make_filled(100, 0));
  const char* tail_payload = (char*)g_o[0] - 8 + slot_bytes(SPROUT_HEAP_VECTOR, 0) + 8;
  g_trace_n = 0;
  vector_push(W(g_o[0]), 1);            /* past the inline capacity: the tail is released */
  check(g_gc_stress != 1, "the case runs without STRESS");
  check(trace_seen('F', tail_payload), "the released tail got the lineage free anchor");
  return g_failed;
}

/* Under LINEAGE (no STRESS) a dead large object gets the free anchor its allocation has an alloc
 * anchor for. */
static int large_free_trace(void) {
  register_roots();
  void* big = P(make_str(10000));       /* a large object nothing roots */
  check(g_gc_stress != 1, "the case runs without STRESS");
  check(trace_seen('A', big), "the large object's allocation was traced");
  collect_major();
  check(trace_seen('F', big), "the dead large object got the lineage free anchor");
  return g_failed;
}

/* Old and young objects of every owner kind, in ordinary regions: g_o[0..2] old (a 7-granule
 * string, a vector with an out-of-line buffer, bytes), g_o[3..5] the same kinds young after one
 * minor.  The collection's own GENCHECK passes; each bad case then breaks one thing. */
static void scene(void) {
  register_roots();
  g_o[0] = P(make_str(100));
  g_o[1] = P(vec_make_filled(600, 0));
  g_o[2] = P(bytes_singleton(1));
  extend_chain(50);
  age_to_old(W(g_chain), collect);
  check(is_old(W(g_o[0])) && is_old(W(g_o[1])) && is_old(W(g_o[2])), "the first three are old");
  g_o[3] = P(make_str(100));
  g_o[4] = P(vec_make_filled(600, 0));
  g_o[5] = P(bytes_singleton(2));
  collect();
  check(!is_old(W(g_o[3])) && !is_old(W(g_o[4])) && !is_old(W(g_o[5])), "the next three are young");
}

static size_t granule_of(void* payload) {
  SproutRegion* r = region_find(payload);
  return (size_t)((char*)payload - 8 - r->base) / SPROUT_SLOT_GRAN;
}

static int bad_end(const char* name) {
  sprout_gc_check_sweep();              /* what the collector runs after a sweep */
  fprintf(stderr, "%s: no abort\n", name);
  return 1;
}

static int bad_slotmap_outside_occ(void) {
  scene();
  SproutRegion* r = region_find(g_o[3]);
  size_t g = r->bump / SPROUT_SLOT_GRAN + 3;
  r->slotmap[g / 8] |= (uint8_t)(1u << (g % 8));
  return bad_end("bad_slotmap_outside_occ");
}

static int bad_youngmap_outside_occ(void) {
  scene();
  SproutRegion* r = region_find(g_o[3]);
  youngmap_set(r, r->bump / SPROUT_SLOT_GRAN + 3);
  return bad_end("bad_youngmap_outside_occ");
}

static int bad_extent_outside_occ(void) {
  scene();
  SproutRegion* r = region_find(g_o[3]);
  r->occ[(granule_of(g_o[3]) + 3) / 64] &= ~((uint64_t)1 << ((granule_of(g_o[3]) + 3) % 64));
  return bad_end("bad_extent_outside_occ");
}

static int bad_oldocc_extra(void) {
  scene();
  SproutRegion* r = region_find(g_o[3]);
  size_t g = r->bump / SPROUT_SLOT_GRAN + 3;
  r->oldocc[g / 64] |= (uint64_t)1 << (g % 64);
  return bad_end("bad_oldocc_extra");
}

static int bad_oldocc_missing(void) {
  scene();
  SproutRegion* r = region_find(g_o[0]);
  size_t g = granule_of(g_o[0]) + 3;    /* inside the old string's extent, not its start */
  r->oldocc[g / 64] &= ~((uint64_t)1 << (g % 64));
  return bad_end("bad_oldocc_missing");
}

static int bad_markocc(void) {
  scene();
  SproutRegion* r = region_find(g_o[3]);
  r->markocc[0] |= 1;
  return bad_end("bad_markocc");
}

static void set_color(void* payload, int on) {
  uint64_t h = sprout_hdr_of(payload);
  if (on) h |= SPROUT_GC_COLOR_BIT; else h &= ~SPROUT_GC_COLOR_BIT;
  memcpy((char*)payload - 8, &h, 8);
}

static int bad_color_young(void) {
  scene();
  set_color(g_o[3], 1);
  return bad_end("bad_color_young");
}

static int bad_color_old(void) {
  scene();
  set_color(g_o[0], 0);
  return bad_end("bad_color_old");
}

/* Take `payload` off the list it is on, and put it on `to` (NULL: nowhere). */
static void move_buffer(void* payload, SproutWorklist* from, SproutWorklist* to) {
  size_t i = 0;
  while (i < from->len && from->items[i] != payload) i++;
  check(i < from->len, "the owner is on the list the case takes it from");
  from->items[i] = from->items[--from->len];
  if (to != NULL) sprout_wl_push(to, payload, "holes_check: out of memory");
}

static int bad_buf_missing(void) {
  scene();
  move_buffer(g_o[4], &region_find(g_o[4])->buf_young, NULL);
  return bad_end("bad_buf_missing");
}

static int bad_buf_twice(void) {
  scene();
  sprout_wl_push(&region_find(g_o[4])->buf_young, g_o[4], "holes_check: out of memory");
  return bad_end("bad_buf_twice");
}

static int bad_buf_young_on_old(void) {
  scene();
  SproutRegion* r = region_find(g_o[4]);
  move_buffer(g_o[4], &r->buf_young, &r->buf_old);
  return bad_end("bad_buf_young_on_old");
}

/* ---- SPROUT_GC_LINEAGE: a dead OBJ is kept as a corpse ---- */

enum { N_CORPSE = 40000 };   /* 32-byte slots: more than one region, so one holds only corpses */
static void* g_corpse[N_CORPSE];

/* A corpse: POISON header with its slot size in aux, a `slotmap` start, in `oldocc` and `occ`,
 * and never young.  Returns the number of corpses that fail, and the ones in a region with no
 * live object through `*alone`. */
static int corpses_bad(size_t n, size_t* alone) {
  int bad = 0;
  *alone = 0;
  for (size_t i = 0; i < n; i++) {
    void* p = g_corpse[i];
    SproutRegion* r = region_find(p);
    if (r == NULL || r->is_large) { bad++; continue; }
    const size_t g = granule_of(p);
    const uint64_t h = sprout_hdr_of(p);
    if ((h & 0xFF) != SPROUT_GC_POISON || (h >> 14) != 32 || !slotmap_test(r, g) ||
        !bitmap_test(r->oldocc, g) || !bitmap_test(r->occ, g) || youngmap_test(r, g)) bad++;
    *alone += r->live_count == 0;
  }
  return bad;
}

static void check_corpses(size_t n, const char* when) {
  size_t alone;
  int bad = corpses_bad(n, &alone);
  if (bad != 0) fprintf(stderr, "%s: %d of %zu corpses are not intact\n", when, bad, n);
  check(bad == 0, when);
  check(alone > 0, "some corpse sits in a region with no live object");
}

static int lineage_corpses(void) {
  register_roots();
  extend_chain(2000);
  age_to_old(W(g_chain), collect);
  check(g_gen.n_major == 1, "the first collection is a major");
  sprout_register_ctor(11, "main.Ember", 0, "");
  void* ember = P(sprout_alloc_obj(11, 0));   /* a singleton nothing roots */
  for (size_t i = 0; i < N_CORPSE; i++) {
    long long o = sprout_alloc_obj(7, 2);
    ((long long*)P(o))[0] = ((long long*)P(o))[1] = 0;
    g_corpse[i] = P(o);
  }
  const long long before = g_managed_heap_count;
  collect();
  check(g_gen.n_minor >= 1, "the corpses were made by a minor");
  check(find_ctor(11)->singleton == NULL, "a dead singleton is cleared from its cache");
  check((sprout_hdr_of(ember) & 0xFF) == SPROUT_GC_POISON, "the dead singleton is a corpse");
  check(g_managed_heap_count == before - N_CORPSE - 1, "the heap count excludes the corpses");
  check(P(sprout_alloc_obj(11, 0)) != ember, "a new singleton is not the corpse");
  check_corpses(N_CORPSE, "after the minor that killed them");
  g_o[0] = g_corpse[5];                 /* a dangling root: the marker must leave the corpse alone */
  const uint64_t h5 = sprout_hdr_of(g_corpse[5]);
  const size_t regions = g_region_count;
  for (int round = 0; round < 7; round++) {
    for (int i = 0; i < 3000; i++) {    /* the same size class: allocation must not land on a corpse */
      long long o = sprout_alloc_obj(8, 2);
      ((long long*)P(o))[0] = ((long long*)P(o))[1] = 0;
    }
    garbage_refs(500);
    if (round == 2 || round == 5) collect_major(); else collect();
    check_corpses(N_CORPSE, "after a later collection");
    check(sprout_hdr_of(g_corpse[5]) == h5, "a corpse a root reaches is not marked or aged");
    check(g_region_count >= regions, "no region holding a corpse was released");
  }
  check(g_gen.n_major >= 3, "two more majors ran");
  check(chain_length(g_chain) == 2000, "the old chain is intact");
  return g_failed;
}

/* One corpse among old objects, made by a minor. */
static void corpse_scene(void) {
  register_roots();
  extend_chain(200);
  age_to_old(W(g_chain), collect);
  long long o = sprout_alloc_obj(7, 2);
  ((long long*)P(o))[0] = ((long long*)P(o))[1] = 0;
  g_corpse[0] = P(o);
  collect();
  size_t alone;
  check(corpses_bad(1, &alone) == 0, "the corpse is intact");
}

static int bad_corpse_not_in_oldocc(void) {
  corpse_scene();
  SproutRegion* r = region_find(g_corpse[0]);
  const size_t g = granule_of(g_corpse[0]);
  r->oldocc[g / 64] &= ~((uint64_t)1 << (g % 64));
  return bad_end("bad_corpse_not_in_oldocc");
}

static int bad_corpse_count(void) {
  corpse_scene();
  region_find(g_corpse[0])->poison_count++;
  return bad_end("bad_corpse_count");
}

/* ---- Byte totals (docs/gc-byte-trigger-v0.md §4.2, §6): sprout_gc_check_totals ---- */

static int bad_total_end(const char* name) {
  sprout_gc_check_totals();             /* what the collector runs after every sweep */
  fprintf(stderr, "%s: no abort\n", name);
  return 1;
}

/* A payload counted in the wrong class: the old vector is flagged NOSCAN after its buffer was
 * counted as scanned, so the walk reads it unscanned. The totals are off by one class. */
static int bad_total_class(void) {
  scene();
  sprout_vec_set_noscan(g_o[1]);
  return bad_total_end("bad_total_class");
}

/* A corpse counted as scanned: the totals take the corpse bytes into `scanned`. */
static int bad_total_corpse_as_scanned(void) {
  corpse_scene();
  check(g_gc_live_corpse > 0, "the scene has corpse bytes");
  g_gc_live_scanned += g_gc_live_corpse;
  g_gc_live_corpse = 0;
  return bad_total_end("bad_total_corpse_as_scanned");
}

/* A large region's body counted in the wrong class (a CSTR is unscanned). */
static int bad_total_large_class(void) {
  scene();
  void* big = P(make_str(10000));
  g_o[6] = big;
  collect();
  check(sprout_heap_lookup(big) != NULL, "the large string is live");
  g_gc_live_scanned += 10000;
  g_gc_live_unscanned -= 10000;
  return bad_total_end("bad_total_large_class");
}

/* An old owner's carry that drifted from its payload, as a growth that skipped the carry would. */
static int bad_total_old_carry(void) {
  scene();
  region_find(g_o[1])->old_buf_scanned += 8;
  return bad_total_end("bad_total_old_carry");
}

/* A region's old granule count that drifted from its `oldocc` (a tail freed from an old vector that
 * skipped it), and an old part that drifted from the headers: each aborts with its own message. */
static int bad_total_old_gran(void) {
  scene();
  region_find(g_o[1])->old_gran += 1;
  return bad_total_end("bad_total_old_gran");
}

static int bad_total_old_part(void) {
  scene();
  g_gc_old_unscanned += 16;
  return bad_total_end("bad_total_old_part");
}

/* The byte counter: each allocation adds what it takes, each collection zeroes it, and the totals
 * the sweep sets match the walk (GENCHECK runs inside every collect). */
static int counter_charges(void) {
  register_roots();
  collect();
  check(g_gc_alloc_bytes == 0, "a collection resets the counter");
  long long before = g_gc_alloc_bytes;
  ref_new(1);
  check(g_gc_alloc_bytes - before == 16, "a Ref takes one 16-byte slot");
  before = g_gc_alloc_bytes;
  g_o[0] = P(make_str(10000));
  check(g_gc_alloc_bytes - before == (long long)round16(8 + 10001), "a large string takes its whole block");
  before = g_gc_alloc_bytes;
  g_o[1] = P(bytes_singleton(1));
  check(g_gc_alloc_bytes - before == 32 + 1, "a Bytes takes its slot and its data");
  before = g_gc_alloc_bytes;
  g_o[2] = P(vec_make_filled(600, 0));
  check(g_gc_alloc_bytes - before == 32 + 600 * 8, "an out-of-line vector takes its slot and buffer");
  before = g_gc_alloc_bytes;
  g_o[3] = P(vec_make_filled(100, 0));
  check(g_gc_alloc_bytes - before == (long long)round16(8 + sizeof(VectorVal) + 100 * 8),
        "an inline vector takes its slot alone");
  before = g_gc_alloc_bytes;
  vector_push(W(g_o[3]), 1);            /* full at 100: the elements move out to a 200-element buffer */
  check(g_gc_alloc_bytes - before == 200 * 8, "leaving the inline area charges the new buffer");
  before = g_gc_alloc_bytes;
  for (int i = 0; i < 100; i++) vector_push(W(g_o[3]), i);   /* the 201st element regrows to 400 */
  check(g_gc_alloc_bytes - before == 200 * 8, "a realloc charges the growth, not the whole buffer");
  before = g_gc_alloc_bytes;
  g_o[4] = P(bytes_builder_append(bytes_builder_u16_be(1), bytes_builder_u16_be(2)));
  /* Each u16 builder: a Bytes (slot 32 + 2 data) and a Builder (slot 32 + one 8-byte table entry);
   * the append: a Builder (slot 32 + two entries). */
  check(g_gc_alloc_bytes - before == 2 * (32 + 2 + 32 + 8) + (32 + 16), "a Builder charges its chunk table");
  collect();
  check(g_gc_alloc_bytes == 0, "the next collection resets the counter");
  /* Unscanned: the 10,000-byte large string body, one byte, and the builder's two 2-byte chunks. */
  check(g_gc_live_unscanned == 10000 + 1 + 4, "the unscanned total holds the unscanned payloads");
  check(g_gc_live_scanned >= (600 + 400) * 8, "the scanned total holds the vector buffers");
  return g_failed;
}

/* No lineage: a POISON header on a live object. */
static int bad_poison_no_lineage(void) {
  scene();
  uint64_t h = sprout_hdr_of(g_o[3]);
  h = (h & ~(uint64_t)0xFF) | SPROUT_GC_POISON;
  memcpy((char*)g_o[3] - 8, &h, 8);
  return bad_end("bad_poison_no_lineage");
}

/* ---- SPROUT_FL_VERIFY (premise 12) ---- */

/* Release a real inline tail: an inline vector of 100 elements grows past its slot.  Returns the
 * tail's address, and its region and class. */
static char* release_tail(SproutRegion** rp, size_t* cls) {
  register_roots();
  g_o[0] = P(vec_make_filled(100, 0));
  SproutRegion* r = region_find(g_o[0]);
  const size_t hdr = (size_t)((char*)g_o[0] - 8 - r->base);
  const size_t old_slot = slot_bytes(SPROUT_HEAP_VECTOR, 100);
  const size_t new_slot = slot_bytes(SPROUT_HEAP_VECTOR, 0);
  vector_push(W(g_o[0]), 1);
  *rp = r;
  *cls = (old_slot - new_slot) / SPROUT_SLOT_GRAN;
  return r->base + hdr + new_slot;
}

static int bad_fl_cursor_backward(void) {
  scene();
  void* a = P(make_str(1));             /* one granule, from the main cursor */
  SproutRegion* r = region_find(a);
  const size_t ga = granule_of(a), g0 = occ_next_set(r->occ, 0);
  check(g0 < ga, "a live granule lies below the allocation");
  r->occ[g0 / 64] &= ~((uint64_t)1 << (g0 % 64));   /* a hole the cursor already passed */
  g_hole_cur.ri = (size_t)(r - g_regions);
  g_hole_cur.gran = g0;
  make_str(1);
  fprintf(stderr, "bad_fl_cursor_backward: no abort\n");
  return 1;
}

static int bad_fl_tail_twice(void) {
  SproutRegion* r; size_t cls;
  char* tail = release_tail(&r, &cls);
  sprout_holes_push_tail(r, tail, cls);
  fprintf(stderr, "bad_fl_tail_twice: no abort\n");
  return 1;
}

static int bad_fl_tail_not_in_occ(void) {
  scene();
  SproutRegion* r = region_find(g_o[3]);
  sprout_holes_push_tail(r, r->base + (r->bump / SPROUT_SLOT_GRAN + 3) * SPROUT_SLOT_GRAN, 1);
  fprintf(stderr, "bad_fl_tail_not_in_occ: no abort\n");
  return 1;
}

static int bad_fl_tail_slotmap(void) {
  scene();
  SproutRegion* r = region_find(g_o[3]);   /* young: in `occ`, not in `oldocc`, but a slot start */
  sprout_holes_push_tail(r, r->base + granule_of(g_o[3]) * SPROUT_SLOT_GRAN, 1);
  fprintf(stderr, "bad_fl_tail_slotmap: no abort\n");
  return 1;
}

static int bad_fl_tail_oldocc(void) {
  scene();
  SproutRegion* r = region_find(g_o[0]);   /* inside the old string's extent: `oldocc`, no slot start */
  sprout_holes_push_tail(r, r->base + (granule_of(g_o[0]) + 3) * SPROUT_SLOT_GRAN, 1);
  fprintf(stderr, "bad_fl_tail_oldocc: no abort\n");
  return 1;
}

static int bad_fl_tail_take_unlisted(void) {
  SproutRegion* r; size_t cls;
  char* tail = release_tail(&r, &cls);
  const size_t idx = (size_t)(tail - r->base) / SPROUT_SLOT_GRAN;
  check(r->tailvf != NULL && bitmap_test(r->tailvf, idx), "the released tail is recorded as listed");
  if (r->tailvf != NULL) r->tailvf[idx / 64] &= ~((uint64_t)1 << (idx % 64));
  make_str(cls * SPROUT_SLOT_GRAN - 9);  /* the tail's exact class: allocation takes it */
  fprintf(stderr, "bad_fl_tail_take_unlisted: no abort\n");
  return 1;
}

static int bad_fl_alloc_in_occ(void) {
  scene();
  sprout_holes_verify_alloc(&g_hole_cur, region_find(g_o[3]), granule_of(g_o[3]), 1);
  fprintf(stderr, "bad_fl_alloc_in_occ: no abort\n");
  return 1;
}

static int bad_fl_tails_at_sweep(void) {
  scene();
  g_hole_tails[2] = (void*)&g_o[0];
  sprout_holes_verify_before_sweep();
  fprintf(stderr, "bad_fl_tails_at_sweep: no abort\n");
  return 1;
}

static int bad_fl_cursor_not_reset(void) {
  scene();
  g_hole_ovf.gran = 5;
  sprout_holes_verify_after_sweep();
  fprintf(stderr, "bad_fl_cursor_not_reset: no abort\n");
  return 1;
}

/* ---- HDRCHECK: a header whose step ends off a `slotmap` start or the run's end ---- */

static void set_aux(void* payload, uint64_t aux) {
  uint64_t h = sprout_hdr_of(payload);
  h = (h & (((uint64_t)1 << 14) - 1)) | (aux << 14);
  memcpy((char*)payload - 8, &h, 8);
}

static int bad_hdr_too_long(void) {
  scene();
  set_aux(g_o[0], 164);                 /* a 100-byte string; the header now says 164 */
  sprout_holes_hdrcheck_walk();
  fprintf(stderr, "bad_hdr_too_long: no abort\n");
  return 1;
}

static int bad_hdr_too_short(void) {
  scene();
  set_aux(g_o[0], 20);
  sprout_holes_hdrcheck_walk();
  fprintf(stderr, "bad_hdr_too_short: no abort\n");
  return 1;
}

/* HDRCHECK: a zeroed header, kind FREE, inside a run of `occ`.  Nothing writes one; the walk
 * must reject it as an unknown kind. */
static int bad_hdr_free(void) {
  scene();
  const uint64_t zero = 0;
  memcpy((char*)g_o[0] - 8, &zero, 8);
  sprout_holes_hdrcheck_walk();
  fprintf(stderr, "bad_hdr_free: no abort\n");
  return 1;
}

/* GENCHECK: bit 13 on a live header that is not in the remembered set, then a major.  The major
 * clears bit 13 only through the set's entries, so the check at its start must see this one. */
static int bad_bit13_before_major(void) {
  scene();
  const uint64_t h = sprout_hdr_of(g_o[3]) | SPROUT_GC_REMEMBERED_BIT;
  memcpy((char*)g_o[3] - 8, &h, 8);
  collect_major();
  fprintf(stderr, "bad_bit13_before_major: no abort\n");
  return 1;
}

/* hole_find and hole_fits_at against a brute-force scan, on random `occ` maps: densities from
 * empty to full, holes that run to the region's end, starts on and across word edges, and
 * requests from 1 granule to 256. */
static uint64_t g_rng = 0x9e3779b97f4a7c15ull;
static uint64_t rng(void) {
  g_rng ^= g_rng << 13; g_rng ^= g_rng >> 7; g_rng ^= g_rng << 17;
  return g_rng;
}
static int ref_clear_run(const uint64_t* m, size_t g, size_t n) {
  if (g + n > SPROUT_OCC_NONE) return 0;
  for (size_t i = g; i < g + n; i++) if (bitmap_test(m, i)) return 0;
  return 1;
}
static size_t ref_hole_find(const uint64_t* m, size_t g, size_t n) {
  if (n == 0) return g < SPROUT_OCC_NONE ? g : SPROUT_OCC_NONE;
  size_t run = 0;
  for (size_t i = g; i < SPROUT_OCC_NONE; i++) {
    run = bitmap_test(m, i) ? 0 : run + 1;
    if (run == n) return i + 1 - n;
  }
  return SPROUT_OCC_NONE;
}
static void occ_fill(uint64_t* m, int set) {
  for (size_t w = 0; w < SPROUT_OCC_WORDS; w++) m[w] = set ? ~(uint64_t)0 : 0;
}
static void occ_clear_run(uint64_t* m, size_t g, size_t n) {
  for (size_t i = g; i < g + n; i++) m[i / 64] &= ~((uint64_t)1 << (i % 64));
}
/* Both functions on one map: the expected answers, and the reference's. */
static void fit_case(const uint64_t* m, size_t g, size_t n, size_t want_find, int want_fits,
                     const char* what) {
  const size_t f = hole_find(m, g, n);
  const int fits = hole_fits_at(m, g, n);
  if (f != want_find || fits != want_fits || f != ref_hole_find(m, g, n)
      || fits != ref_clear_run(m, g, n)) {
    fprintf(stderr, "%s: g=%zu n=%zu: find %zu (want %zu), fits %d (want %d)\n", what, g, n, f,
            want_find, fits, want_fits);
    check(0, what);
  }
}

/* The edges a random map rarely hits: a hole of exactly n, or longer, ending inside the last word
 * the fit test reads; one granule short, ending on a word edge; a start on a set bit before a
 * clear run; the largest request from the last bit of a word; and n = 0. */
static int hole_fit_edges(void) {
  static uint64_t m[SPROUT_OCC_WORDS];
  const size_t NONE = SPROUT_OCC_NONE;
  for (size_t n = 1; n <= 256; n += (n < 4 ? 1 : 61)) {
    const size_t h = 64 * 7 + 30 - n;   /* the hole ends at bit 30 of word 7 */
    occ_fill(m, 1); occ_clear_run(m, h, n);
    fit_case(m, h - 1, n, h, 0, "exact hole, start on the set bit before it");
    fit_case(m, h, n, h, 1, "exact hole, start on it");
    fit_case(m, h, n + 1, NONE, 0, "exact hole, one granule too small");
    if (n > 1) {
      occ_fill(m, 1); occ_clear_run(m, 64 * 9 - (n - 1), n - 1);
      fit_case(m, 64 * 9 - (n - 1), n, NONE, 0, "hole one short, ending on a word edge");
    }
  }
  occ_fill(m, 1); occ_clear_run(m, 64 * 7 + 60, 12);   /* longer than 8, ends in word 8 */
  fit_case(m, 64 * 7 + 60, 8, 64 * 7 + 60, 1, "hole longer than the request, same last word");
  occ_fill(m, 1); occ_clear_run(m, NONE - 100, 100);   /* clear tail to the region's end */
  fit_case(m, NONE - 101, 1, NONE - 100, 0, "set bit before the clear tail");
  fit_case(m, NONE - 100, 100, NONE - 100, 1, "the whole tail");
  fit_case(m, NONE - 100, 101, NONE, 0, "past the region's end");
  occ_fill(m, 0);
  fit_case(m, 64 * 10 + 63, 256, 64 * 10 + 63, 1, "256 from a word's last bit");
  m[(64 * 10 + 63 + 255) / 64] |= (uint64_t)1 << ((64 * 10 + 63 + 255) % 64);
  fit_case(m, 64 * 10 + 63, 256, 64 * 10 + 63 + 256, 0, "256 from a word's last bit, last granule set");
  occ_fill(m, 1);
  fit_case(m, 5, 0, 5, 1, "n = 0");
  fit_case(m, NONE, 0, NONE, 1, "n = 0 at the region's end");
  return 0;
}

static int hole_find_ref(void) {
  static uint64_t m[SPROUT_OCC_WORDS];
  static const size_t ns[] = { 1, 2, 3, 15, 16, 17, 63, 64, 65, 127, 128, 255, 256 };
  static const unsigned dens[] = { 0, 1, 8, 32, 56, 63, 64 };   /* set bits per 64, about */
  for (int map = 0; map < 70; map++) {
    const unsigned d = dens[map % 7];
    for (size_t w = 0; w < SPROUT_OCC_WORDS; w++) {
      uint64_t v = 0;
      for (int b = 0; b < 64; b++) if (rng() % 64 < d) v |= (uint64_t)1 << b;
      m[w] = v;
    }
    if (map % 2) {   /* a clear tail, so a hole reaches the region's end */
      const size_t from = SPROUT_OCC_NONE - 1 - rng() % 600;
      for (size_t i = from; i < SPROUT_OCC_NONE; i++) m[i / 64] &= ~((uint64_t)1 << (i % 64));
    }
    for (int k = 0; k < 40; k++) {
      const size_t n = ns[rng() % (sizeof ns / sizeof ns[0])];
      size_t g;
      switch (k % 4) {
        case 0: g = rng() % (SPROUT_OCC_NONE + 1); break;
        case 1: g = (rng() % SPROUT_OCC_WORDS) * 64 + 64 - 1 - rng() % 3; break;   /* by a word edge */
        case 2: g = SPROUT_OCC_NONE - rng() % 300; break;                          /* by the end */
        default: g = rng() % 64; break;
      }
      if (hole_find(m, g, n) != ref_hole_find(m, g, n)) {
        fprintf(stderr, "hole_find map=%d g=%zu n=%zu: %zu, want %zu\n", map, g, n,
                hole_find(m, g, n), ref_hole_find(m, g, n));
        check(0, "hole_find agrees with a brute-force scan");
        return 1;
      }
      if (hole_fits_at(m, g, n) != ref_clear_run(m, g, n)) {
        fprintf(stderr, "hole_fits_at map=%d g=%zu n=%zu: %d\n", map, g, n, hole_fits_at(m, g, n));
        check(0, "hole_fits_at agrees with a brute-force scan");
        return 1;
      }
    }
  }
  return 0;
}

typedef struct {
  const char* name;
  int (*fn)(void);
  const char* env;   /* the verify switch the case sets, "both" for the two, or NULL */
} HolesCase;

static const HolesCase k_cases[] = {
  { "positive",               positive, NULL },
  { "positive_verify",        positive, "both" },
  { "scribble",               scribble, NULL },
  { "scribble_verify",        scribble, "SPROUT_FL_VERIFY" },
  { "scribble_hdrcheck",      scribble, "SPROUT_GC_HDRCHECK" },
  { "tail_retained",          tail_retained, NULL },
  { "positive_lineage",       positive, "SPROUT_GC_LINEAGE" },
  { "scribble_lineage",       scribble, "SPROUT_GC_LINEAGE" },
  { "lineage_corpses",        lineage_corpses, "SPROUT_GC_LINEAGE" },
  { "tail_release_trace",     tail_release_trace, "SPROUT_GC_LINEAGE" },
  { "large_free_trace",       large_free_trace, "SPROUT_GC_LINEAGE" },
  { "bad_corpse_not_in_oldocc", bad_corpse_not_in_oldocc, "SPROUT_GC_LINEAGE" },
  { "bad_corpse_count",       bad_corpse_count, "SPROUT_GC_LINEAGE" },
  { "bad_poison_no_lineage",  bad_poison_no_lineage, NULL },
  { "bad_total_class",        bad_total_class, NULL },
  { "bad_total_corpse_as_scanned", bad_total_corpse_as_scanned, "SPROUT_GC_LINEAGE" },
  { "bad_total_large_class",  bad_total_large_class, NULL },
  { "bad_total_old_carry",    bad_total_old_carry, NULL },
  { "bad_total_old_gran",     bad_total_old_gran, NULL },
  { "bad_total_old_part",     bad_total_old_part, NULL },
  { "counter_charges",        counter_charges, NULL },
  { "bad_slotmap_outside_occ", bad_slotmap_outside_occ, NULL },
  { "bad_youngmap_outside_occ", bad_youngmap_outside_occ, NULL },
  { "bad_extent_outside_occ", bad_extent_outside_occ, NULL },
  { "bad_oldocc_extra",       bad_oldocc_extra, NULL },
  { "bad_oldocc_missing",     bad_oldocc_missing, NULL },
  { "bad_markocc",            bad_markocc, NULL },
  { "bad_color_young",        bad_color_young, NULL },
  { "bad_color_old",          bad_color_old, NULL },
  { "bad_buf_missing",        bad_buf_missing, NULL },
  { "bad_buf_twice",          bad_buf_twice, NULL },
  { "bad_buf_young_on_old",   bad_buf_young_on_old, NULL },
  { "bad_fl_cursor_backward", bad_fl_cursor_backward, "SPROUT_FL_VERIFY" },
  { "bad_fl_tail_twice",      bad_fl_tail_twice, "SPROUT_FL_VERIFY" },
  { "bad_fl_tail_not_in_occ", bad_fl_tail_not_in_occ, "SPROUT_FL_VERIFY" },
  { "bad_fl_tail_slotmap",    bad_fl_tail_slotmap, "SPROUT_FL_VERIFY" },
  { "bad_fl_tail_oldocc",     bad_fl_tail_oldocc, "SPROUT_FL_VERIFY" },
  { "bad_fl_tail_take_unlisted", bad_fl_tail_take_unlisted, "SPROUT_FL_VERIFY" },
  { "bad_fl_alloc_in_occ",    bad_fl_alloc_in_occ, "SPROUT_FL_VERIFY" },
  { "bad_fl_tails_at_sweep",  bad_fl_tails_at_sweep, "SPROUT_FL_VERIFY" },
  { "bad_fl_cursor_not_reset", bad_fl_cursor_not_reset, "SPROUT_FL_VERIFY" },
  { "bad_hdr_too_long",       bad_hdr_too_long, "SPROUT_GC_HDRCHECK" },
  { "bad_hdr_too_short",      bad_hdr_too_short, "SPROUT_GC_HDRCHECK" },
  { "bad_hdr_free",           bad_hdr_free, "SPROUT_GC_HDRCHECK" },
  { "bad_bit13_before_major", bad_bit13_before_major, NULL },
  { "hole_find_ref",          hole_find_ref, NULL },
  { "hole_fit_edges",         hole_fit_edges, NULL },
};

int main(int argc, char** argv) {
  if (argc < 2) return 2;
  const HolesCase* c = NULL;
  for (size_t i = 0; i < sizeof k_cases / sizeof k_cases[0]; i++)
    if (strcmp(argv[1], k_cases[i].name) == 0) c = &k_cases[i];
  if (!c) return 2;
  setenv("SPROUT_GC_MINOR", "1", 1);
  setenv("SPROUT_GC_GENCHECK", "1", 1);
  setenv("SPROUT_GC_MAJOR_EVERY", "1000", 1);
  unsetenv("SPROUT_GC_HDRCHECK");
  unsetenv("SPROUT_FL_VERIFY");
  unsetenv("SPROUT_GC_LINEAGE");
  if (c->env != NULL && strcmp(c->env, "both") == 0) {
    setenv("SPROUT_FL_VERIFY", "1", 1);
    setenv("SPROUT_GC_HDRCHECK", "1", 1);
  } else if (c->env != NULL) {
    setenv(c->env, "1", 1);
  }
  unsetenv("SPROUT_GC_STRESS");
  unsetenv("SPROUT_GC_AGEPROF");
  sprout_set_argv(argc, argv);  /* reads the switches, as a compiled program's main does */
  g_gc_budget_bytes = 0;
  if (c->fn() || g_failed) return 1;
  printf("holes-check-%s\n", c->name);
  return 0;
}
