/* Promotion age, the remembered rule and the nursery rule (docs/gc-stage2-v0.md §5.1, §5.5, §6),
 * driven directly with minor collections on and SPROUT_GC_GENCHECK=1, which adds the map,
 * count, premise-3 and live-prediction checks after every sweep.
 *
 * Collection is explicit: the budget is zeroed after each one (the policy's result is kept in
 * g_budget first), so only `collect` runs the collector.  The promotion age K is
 * g_gen.promote_age (default 3); a case sets it directly.  The marker bumps each age it reads, and
 * a survivor is old once its age reaches K.  Colour persists between collections.
 *
 * Sizes are bytes (docs/gc-byte-trigger-v0.md §4.4).  A Ref is one 16-byte slot, so the cases that
 * were derived with an object base of 4,096 run at a base of 65,536 bytes (`use_test_base`) and
 * every figure is 16 times the object count it was.
 *
 *   age_seq        — a rooted Ref is young after the first K-1 collections and old after the Kth:
 *                    colour, youngmap bit, region counts.  Run at K = 2 (age2) and the default 3
 *                    (age3).
 *   age_large      — the same for a large object.
 *   remember       — a store into a young Ref (no barrier), whose parent is then promoted while
 *                    the child stays young: the parent is remembered and the child survives the
 *                    minor that promotes it.  The crash case without the rule.  The rule tests
 *                    the bumped age (young_below = K), so a rule off by one in either direction
 *                    fails.
 *   holes_remember_old_child — a remembered old parent whose child is old stays out of the set
 *                    (an old child's age is at least K).
 *   major_rule     — the next major reads the bytes promoted since the last major: young
 *                    survivors do not count toward it, promoted ones do.
 *   bad_major, good_major — a major that frees under half the bytes promoted before it is bad and
 *                    the next waits for that many promoted bytes, a second bad one adding its own;
 *                    one that frees them is good and empties the streak.
 *   defaults       — the shipped defaults: K=3, share 1.0, survivor floor 2.0, nursery rule on.
 *   nursery_*      — with minors on the budget is max(base - B, s x B, c x m, base / factor), B
 *                    the live scanned bytes and m the last minor's young survivors in bytes; a
 *                    pinned threshold turns the rule off; the footprint floor is a lower bound
 *                    before a major and at the major (§5.5).  Run at K=1.
 *   minors_off     — SPROUT_GC_MINOR=0 ignores the nursery rule: (factor - 1) x B, as before.
 *   share_*        — SPROUT_GC_NURSERY_SHARE is read with minors on and ignored with them off.
 *   holes_census   — the marker counts the census at a major; a minor keeps the last major's
 *                    counts and leaves the `types:` line out.  holes_census_minors_off runs
 *                    census_age with every collection a major: the counts are exact each time.
 *   census_large   — live large objects are in the census at a major.
 *   bad_*          — each aborts with a message the caller checks.
 *
 * `k_cases` lists every case with its environment; main sets it before sprout_set_argv. */
#include <stdio.h>
#include <stdlib.h>

#include "../../runtime/sprout_runtime.c"
#include "runtime_case.h"

static void* g_chain;     /* permanent root: head of a chain of Refs */
static long long g_tail;  /* last Ref of the chain */
static void* g_keep;      /* permanent root: one rooted object */
static void* g_keep2;
static void* g_keep3;
static void* g_doom;     /* permanent root: a chain that census_age drops */
static long long g_budget;  /* the budget the last collection chose, in bytes */
static long long g_heap;    /* the heap count after it */
static int g_k;             /* the case's promotion age */
static long long g_ref;     /* bytes one Ref charges: its slot */

static void collect(void) {
  sprout_gc_collect_with_reason("threshold");
  g_budget = g_gc_budget_bytes;
  g_heap = g_managed_heap_count;
  g_gc_budget_bytes = 0;  /* the policy re-sets it; only `collect` collects here */
}

/* The 4,096-object base these cases were derived with, in bytes of 16-byte Refs. */
static void use_test_base(void) { g_gc_base_bytes = 65536; }

static void register_roots(void) {
  g_ref = sprout_slot_charge(sizeof(RefVal));
  register_root_slot(&g_chain, SPROUT_ROOT_PTR, 0);
  register_root_slot(&g_keep, SPROUT_ROOT_PTR, 0);
  register_root_slot(&g_keep2, SPROUT_ROOT_PTR, 0);
  register_root_slot(&g_keep3, SPROUT_ROOT_PTR, 0);
}

/* Extend the rooted chain by n Refs. */
static void extend_chain(long long n) {
  for (long long i = 0; i < n; i++) {
    long long x = ref_new(0);
    if (g_chain == NULL) g_chain = (void*)(uintptr_t)x;
    else ref_write(g_tail, x);
    g_tail = x;
  }
}

static int young_bit_set(long long w) {
  SproutRegion* r = region_find((void*)(uintptr_t)w);
  if (r->is_large) return r->young_count == 1;
  return youngmap_test(r, (size_t)((char*)(uintptr_t)w - 8 - r->base) / SPROUT_SLOT_GRAN);
}

static long long young_count_of(long long w) { return region_find((void*)(uintptr_t)w)->young_count; }
static long long old_count_of(long long w)   { return region_find((void*)(uintptr_t)w)->old_count; }

/* Survivors that are young after collection n are not old; after collection K they are. */
static int age_seq(void) {
  register_roots();
  long long x = ref_new(7);
  g_keep = (void*)(uintptr_t)x;
  for (int n = 1; n <= g_k; n++) {
    collect();
    char what[96];
    if (n < g_k) {
      snprintf(what, sizeof what, "after collection %d of K=%d the survivor is young", n, g_k);
      check(!is_old(x), what);
      snprintf(what, sizeof what, "after collection %d of K=%d its youngmap bit is set", n, g_k);
      check(young_bit_set(x), what);
      snprintf(what, sizeof what, "after collection %d of K=%d its region counts it young", n, g_k);
      check(young_count_of(x) >= 1, what);
    } else {
      snprintf(what, sizeof what, "after collection %d of K=%d the survivor is old", n, g_k);
      check(is_old(x), what);
      snprintf(what, sizeof what, "after collection %d of K=%d its youngmap bit is clear", n, g_k);
      check(!young_bit_set(x), what);
      snprintf(what, sizeof what, "after collection %d of K=%d its region counts it old", n, g_k);
      check(old_count_of(x) >= 1, what);
    }
  }
  check(ref_read(x) == 7, "the survivor is intact");
  check(g_gen.n_major == 1 && g_gen.n_minor == g_k - 1, "one major, then minors");
  return g_failed;
}

static int age_large(void) {
  register_roots();
  long long s = make_str(10000);
  g_keep = (void*)(uintptr_t)s;
  collect();
  check(!is_old(s), "a large survivor is young after the first collection (K=2)");
  check(young_count_of(s) == 1 && old_count_of(s) == 0, "its region counts it young");
  collect();
  check(is_old(s), "and old after the second");
  check(young_count_of(s) == 0 && old_count_of(s) == 1, "its region counts it old");
  g_keep = NULL;
  return g_failed;
}

/* The crash case: P young (no barrier on a store into it), then promoted while C stays young. */
static int remember(void) {
  register_roots();
  long long p = ref_new(0);
  g_keep = (void*)(uintptr_t)p;
  collect();                               /* the major: P survives, young (age 1) */
  check(!is_old(p), "P is young after the first collection");
  long long c = ref_new(42);
  ref_write(p, c);                         /* P is young: no barrier, no record */
  check(!is_remembered(p), "a store into a young Ref records nothing");
  collect();                               /* minor: P promoted, C (age 0) stays young */
  check(is_old(p) && !is_old(c), "P is promoted while its child stays young");
  check(is_remembered(p) && g_gen.remembered.len == 1, "the promoted parent of a young child is remembered");
  collect();                               /* minor: P traced through the set, C marked and promoted */
  check(g_gen.n_minor == 2, "two minors ran");
  check(sprout_heap_lookup((void*)(uintptr_t)c) != NULL, "the child survived the minor after its parent's promotion");
  check(ref_read(p) == c && ref_read(c) == 42, "the edge and the child are intact");
  check(is_old(c) && !is_remembered(p) && g_gen.remembered.len == 0,
        "the child is promoted, and the parent is dropped from the set");
  return g_failed;
}

/* P and C are both old, and a store (with its barrier) remembers P.  The minor traces P through
 * the set; C is old, so the marker neither bumps nor re-marks it, and the rule must read its age
 * as at least K: P leaves the set and nothing is left in it. */
static int remember_old_child(void) {
  register_roots();
  long long p = ref_new(0);
  long long c = ref_new(42);
  g_keep = (void*)(uintptr_t)p;
  g_keep2 = (void*)(uintptr_t)c;
  age_to_old(p, collect);
  check(is_old(p) && is_old(c), "P and C are old");
  ref_write(p, c);                         /* the barrier remembers P */
  check(is_remembered(p) && g_gen.remembered.len == 1, "P is remembered");
  collect();                               /* minor: P traced through the set, C is old */
  check(g_gen.n_minor == g_k, "the last collection is a minor");
  check(!is_remembered(p) && g_gen.remembered.len == 0, "an old child leaves P out of the set");
  check(ref_read(p) == c && ref_read(c) == 42, "the edge and the child are intact");
  return g_failed;
}

/* K=2: 2000 Refs survive the first major, then 5000 new ones.  Seven thousand objects are 3.5 x
 * the live set at the major, but only the first 2000 are promoted, which is exactly B at the major:
 * the rule asks for more than that, so no major is next.  The minor that promotes the 5000 asks. */
static int major_rule(void) {
  register_roots();
  g_gc_base_bytes = 4096;
  extend_chain(2000);
  collect();
  check(g_gen.major_b == 2000 * g_ref, "B at the major is the 2000 Refs");
  extend_chain(5000);
  collect();
  check(g_gen.n_minor == 1, "the second collection is a minor");
  check(g_gen.promoted_bytes == 2000 * g_ref, "the minor promoted the first 2000");
  check(g_gen.next_major == 0, "young survivors, and promoted bytes equal to B, trigger no major");
  collect();
  check(g_gen.promoted_bytes == 7000 * g_ref && g_gen.next_major == 1, "promoting the 5000 more does");
  collect();
  check(g_gen.n_major == 2 && g_gen.promoted_bytes == 0, "the major resets the promoted bytes");
  check(chain_length(g_chain) == 7000, "the chain is intact");
  return g_failed;
}

/* A major that frees under half the bytes promoted before it is bad: the next waits until the
 * bytes promoted since it pass the streak, the sum of the P of the run of bad majors, even where
 * B and the base alone would ask.  A second bad major adds its P.  K=2, a base of 4,096 bytes; the
 * Strings are large, so their bytes are unscanned and add nothing to B. */
static int bad_major(void) {
  register_roots();
  g_gc_base_bytes = 4096;
  extend_chain(100);
  g_keep = (void*)(uintptr_t)make_str(100000);
  collect();                               /* the major */
  check(g_gen.n_major == 1 && !g_gen.last_bad, "the first major is good: nothing was promoted before it");
  check(g_gen.streak_bytes == 0, "a good major leaves the streak empty");
  collect();                               /* minor: the Refs and the String are promoted */
  check(g_gen.next_major == 1, "the promoted bytes exceed B and the base: a major is next");
  const long long p1 = g_gen.promoted_bytes;
  collect();                               /* the major frees nothing */
  check(g_gen.n_major == 2 && g_gen.last_bad == 1, "a major that freed none of the promoted bytes is bad");
  check(g_gen.streak_bytes == p1, "the streak is the bytes that major promoted");
  check(g_gen.next_major == 0, "a bad major leaves no major next");
  g_keep2 = (void*)(uintptr_t)make_str(90000);
  collect();
  collect();                               /* minors: the second String is promoted */
  check(g_gen.promoted_bytes > g_gen.major_b && g_gen.promoted_bytes > g_gc_base_bytes,
        "the promoted bytes would trigger a major after a good one");
  check(g_gen.promoted_bytes <= g_gen.streak_bytes && g_gen.next_major == 0,
        "but they do not pass the streak, so after a bad one none is next");
  /* The wait is exactly the streak: at it no major, one byte over a major. */
  const long long kept = g_gen.promoted_bytes;
  const long long old_now = g_gc_old_scanned + g_gc_old_unscanned;
  g_gen.promoted_bytes = g_gen.streak_bytes;
  sprout_gc_gen_after_sweep(1, old_now, 0);
  check(g_gen.next_major == 0, "promoted bytes equal to the streak ask for no major");
  g_gen.promoted_bytes = g_gen.streak_bytes + 1;
  sprout_gc_gen_after_sweep(1, old_now, 0);
  check(g_gen.next_major == 1, "one byte more asks for one");
  g_gen.promoted_bytes = kept;
  sprout_gc_gen_after_sweep(1, old_now, 0);
  check(g_gen.next_major == 0, "restored, no major is next");
  g_keep3 = (void*)(uintptr_t)make_str(60000);
  collect();
  collect();                               /* minors: the third String is promoted */
  check(g_gen.next_major == 1, "the promoted bytes passed the streak: a major is next");
  const long long p2 = g_gen.promoted_bytes;
  collect();                               /* the major frees nothing again */
  check(g_gen.n_major == 3 && g_gen.last_bad == 1, "the second major is bad too");
  check(g_gen.streak_bytes == p1 + p2, "a second bad major adds its bytes to the streak");
  check(g_gen.next_major == 0, "and waits that much longer");
  return g_failed;
}

/* The mirror: a bad major, then a promoted String that dies; the major frees it, the verdict is
 * good, and the streak empties, so the promoted rule alone asks again. */
static int good_major(void) {
  register_roots();
  g_gc_base_bytes = 4096;
  extend_chain(100);
  g_keep = (void*)(uintptr_t)make_str(100000);
  collect();                               /* the major */
  collect();                               /* minor: promoted */
  collect();                               /* a bad major: the String is still held */
  check(g_gen.n_major == 2 && g_gen.last_bad == 1 && g_gen.streak_bytes > 0, "a bad major starts a streak");
  const long long streak = g_gen.streak_bytes;
  g_keep2 = (void*)(uintptr_t)make_str(streak + 50000);
  collect();
  collect();                               /* minors: the larger String is promoted */
  g_keep2 = NULL;                          /* old, and now garbage only a major frees */
  check(g_gen.next_major == 1, "the promoted bytes passed the streak: a major is next");
  long long live_before = g_gc_live_scanned + g_gc_live_unscanned;
  collect();                               /* the major */
  check(g_gen.n_major == 3 && live_before - (g_gc_live_scanned + g_gc_live_unscanned) >= (long long)streak,
        "it freed the String");
  check(g_gen.last_bad == 0, "a major that freed what was promoted is good");
  check(g_gen.streak_bytes == 0, "and the streak is empty");
  check(g_gen.next_major == 0 && g_gen.promoted_bytes == 0, "and the promoted rule starts over");
  return g_failed;
}

/* The nursery rule's pieces, all in bytes and in double as the policy computes them. */
static double live_b(void) { return (double)g_gc_live_scanned + g_gc_unscanned_weight * (double)g_gc_live_unscanned; }
static double nursery_min(void) { return (double)g_gc_base_bytes / g_gc_adapt_factor; }
static long long imax(long long a, long long b) { return a > b ? a : b; }

/* The budget the nursery rule picks after a collection: the nursery is the larger of s x B and
 * c x m, floored at base / factor; the budget is floored at base - B (§5.5 cause 2).  Before the
 * footprint floor and the cap. */
static long long nursery_budget(void) {
  double raw = g_gen.nursery_share * live_b();
  double surv = g_gen.nursery_survive * (double)g_gen.last_minor_bytes;
  if (surv > raw) raw = surv;
  if (nursery_min() > raw) raw = nursery_min();
  double base_room = (double)g_gc_base_bytes - live_b();
  return (long long)(base_room > raw ? base_room : raw);
}

static long long footprint_floor(void) {
  return (long long)((double)(g_gc_slot_live + g_gc_free_bytes) / (double)g_gc_footprint_k);
}

/* The shipped defaults, at the default K=3: minors on, s = 1.0, c = 2.0, and the rule is live. */
static int defaults(void) {
  register_roots();
  check(g_gc_base_bytes == 1024 * 1024, "the budget base is 1 MiB");
  check(g_gc_unscanned_weight == 0.1, "the unscanned weight is 0.1");
  use_test_base();
  check(g_gen.on == 1, "minor collections are on");
  check(g_gen.promote_age == 3, "the promotion age is 3");
  check(g_gen.nursery_share == 1.0 && g_gen.nursery_survive == 2.0, "s = 1.0 and c = 2.0");
  extend_chain(3000);
  collect();
  extend_chain(1500);
  collect();
  check(g_gen.n_minor == 1, "the second collection is a minor");
  check(g_budget == nursery_budget(), "the budget is the nursery rule's");
  check((double)g_budget > live_b(), "c x m (young survivors at K=3) raised the nursery above the share");
  return g_failed;
}

/* N=1, K=1.  3000 survive the major, a minor keeps 1500 more: B is 4500 Refs, the nursery B x
 * share.  With c = 0 and s = 1 the next budget is B; s = 0.5 gives half of it. */
static int nursery_sizing(void) {
  register_roots();
  use_test_base();
  extend_chain(3000);
  collect();
  extend_chain(1500);
  garbage_refs(500);
  collect();
  check(g_gen.n_minor == 1, "the second collection is a minor");
  check(g_heap == 4500 && g_gc_live_scanned == 4500 * g_ref, "the heap holds the old and the young survivors");
  check(g_gen.nursery_survive * (double)g_gen.last_minor_bytes <= g_gen.nursery_share * live_b(),
        "the share is the larger term here");
  check(g_budget == (long long)(g_gen.nursery_share * live_b()), "the nursery is the share of B");
  check(g_budget == nursery_budget(), "that is the rule's budget");
  check(g_gen.major_b == 3000 * g_ref, "B at the last major does not enter");
  return g_failed;
}

/* A small live set: the budget is floored at base - B, not the nursery, so the next collection
 * does not run base more allocations on (§5.5 cause 2). */
static int nursery_small_heap(void) {
  register_roots();
  use_test_base();
  extend_chain(100);
  collect();                               /* the major */
  check(g_gen.major_b == 100 * g_ref && g_heap == 100, "100 objects are live");
  check(g_budget + g_gc_live_scanned == g_gc_base_bytes, "a small heap gets exactly the base, B included");
  check(g_budget == nursery_budget(), "that is the rule's budget");
  garbage_refs(10);
  collect();                               /* a minor */
  check(g_gen.n_minor == 1, "the second collection is a minor");
  check(g_budget + g_gc_live_scanned == g_gc_base_bytes, "and so does the minor");
  return g_failed;
}

/* The nursery is floored at base / factor: 100 live at the major, then a minor keeps 3400 more.
 * A 10% share (5,600 bytes) falls below 21,845; c = 0 here. */
static int nursery_min_binds(void) {
  register_roots();
  use_test_base();
  extend_chain(100);
  collect();                               /* the major */
  extend_chain(3400);
  collect();                               /* a minor */
  check(g_gen.n_minor == 1 && g_heap == 3500, "a minor kept 3400 young survivors");
  check(footprint_floor() < (long long)nursery_min(), "the footprint floor is below the budget here");
  check(g_budget == (long long)nursery_min(), "the nursery is floored at base / factor");
  check(g_budget + g_gc_live_scanned > g_gc_base_bytes, "and the budget is above base - B");
  return g_failed;
}

/* The survivor floor (§5.5): 3000 survive the major, a minor keeps 1500 young survivors (m).
 * With s = 0.5 and c = 4, c x m beats s x B (96,000 > 36,000): the next budget is c x m.  With
 * c = 0 (nursery_survive_off) the rule is the share alone. */
static int nursery_survive(void) {
  register_roots();
  use_test_base();
  extend_chain(3000);
  collect();
  check(g_gen.last_minor_bytes == 0, "a major leaves m at 0");
  extend_chain(1500);
  garbage_refs(500);
  collect();
  check(g_gen.n_minor == 1, "the second collection is a minor");
  check(g_gen.last_minor_bytes == 1500 * g_ref, "m is the young survivors of the minor that just finished");
  if (g_gen.nursery_survive > 0.0) {
    check(g_gen.nursery_survive * (double)g_gen.last_minor_bytes > g_gen.nursery_share * live_b(),
          "c x m beats s x B here");
    check(g_budget == (long long)(g_gen.nursery_survive * (double)g_gen.last_minor_bytes),
          "the budget is c x m");
  } else {
    check(g_budget == (long long)(g_gen.nursery_share * live_b()), "c = 0: the share alone");
  }
  check(g_budget == nursery_budget(), "that is the rule's budget");
  return g_failed;
}

/* A major leaves m alone: the budget after a major uses the last minor's survivors, not the
 * major's (the whole live set).  EVERY=1: major, minor, major. */
static int nursery_survive_major(void) {
  register_roots();
  use_test_base();
  extend_chain(3000);
  collect();                               /* the major */
  extend_chain(1500);
  collect();                               /* a minor: m = its young survivors */
  long long m = g_gen.last_minor_bytes;
  long long minor_marked = g_gc_marked_count;
  check(g_gen.n_minor == 1 && m == 1500 * g_ref, "a minor set m");
  collect();                               /* the major */
  check(g_gen.n_major == 2, "the third collection is a major");
  check(g_gc_marked_count > minor_marked, "the major marked more than the minor");
  check(g_gen.last_minor_bytes == m, "the major did not change m");
  check(footprint_floor() < nursery_budget(), "the floor is below the nursery here");
  check(g_budget == nursery_budget(), "the major's budget uses the minor's m");
  check((double)g_budget < g_gen.nursery_survive * live_b(), "and not the major's whole live set");
  return g_failed;
}

/* SPROUT_GC_MINOR=0 ignores the nursery rule: the budget is (factor - 1) x B, then the footprint
 * floor, as before the nursery rule existed. */
static int minors_off(void) {
  register_roots();
  use_test_base();
  check(g_gen.on == 0, "minor collections are off");
  extend_chain(3000);
  collect();
  check(g_gen.n_minor == 0 && g_gen.n_major == 0, "no collection is a generational one");
  double garbage = (g_gc_adapt_factor - 1.0) * live_b();
  double room = (double)g_gc_base_bytes - live_b();
  if (room > garbage) garbage = room;
  long long want = imax((long long)garbage, footprint_floor());
  check(g_budget == want, "the budget is (factor - 1) x B");
  check(g_budget != nursery_budget(), "and not the nursery rule's");
  return g_failed;
}

/* SPROUT_GC_NURSERY_SHARE is read with minors on: s = 2 doubles the nursery. */
static int share_read(void) {
  register_roots();
  use_test_base();
  check(g_gen.nursery_share == 2.0, "the share is read");
  extend_chain(3000);
  collect();
  check(g_budget == 2 * g_gc_live_scanned, "the nursery is 2 x B");
  return g_failed;
}

/* ...and ignored with minors off: a bad value does not abort and the share stays at its default. */
static int share_ignored_minors_off(void) {
  check(g_gen.on == 0, "minor collections are off");
  check(g_gen.nursery_share == 1.0, "a bad share is not read");
  return g_failed;
}

/* A pinned threshold (SPROUT_GC_THRESHOLD, here 80,000 bytes) turns the rule off: the budget is
 * (factor - 1) x B, floored at the pin less B, as before. */
static int nursery_pinned(void) {
  register_roots();
  check(g_gc_base_bytes == 80000 && g_gc_budget_pinned, "the pin is the base");
  extend_chain(3000);
  collect();
  extend_chain(1500);
  collect();
  check(g_gen.n_minor == 1, "the second collection is a minor");
  check(g_budget == (long long)((g_gc_adapt_factor - 1.0) * live_b()),
        "a pinned threshold keeps (factor - 1) x B");
  check(g_budget != nursery_budget(), "and not the nursery rule's budget");
  return g_failed;
}

/* The collection before a major and the major size the next one by the nursery, not
 * (factor - 1) x B, when that exceeds the footprint floor. */
static int nursery_floor_before_major(void) {
  register_roots();
  use_test_base();
  extend_chain(3000);
  collect();
  extend_chain(1500);
  collect();                               /* minors_since_major reaches MAJOR_EVERY: a major is next */
  check(g_gen.next_major == 1, "a major is next");
  check(footprint_floor() < nursery_budget(), "the floor is below the nursery here");
  check(g_budget == nursery_budget(), "the collection before a major sizes the next one by the nursery");
  collect();                               /* the major */
  check(footprint_floor() < nursery_budget(), "the floor is below the nursery after the major");
  check(g_budget == nursery_budget(), "and so does the major");
  return g_failed;
}

/* A large free pool makes the footprint floor exceed the nursery: the floor is the lower bound
 * before a major and at the major. */
static int nursery_floor_binds(void) {
  register_roots();
  use_test_base();
  garbage_refs(60000);
  extend_chain(3000);
  collect();                               /* the major: the garbage becomes the free pool */
  extend_chain(10);
  collect();                               /* the minor before a major */
  check(g_gen.next_major == 1, "a major is next");
  check(footprint_floor() > nursery_budget(), "the floor exceeds the nursery here");
  check(g_budget == footprint_floor(), "before a major the floor is the budget");
  collect();                               /* the major */
  check(footprint_floor() > nursery_budget(), "the floor exceeds the nursery after the major");
  check(g_budget == footprint_floor(), "at the major the floor is the budget");
  return g_failed;
}

/* K=3: the census ref count is the live count after every collection.  10 Refs live on, 4 die
 * after one survival (age 1), and 5 more arrive after the doomed ones are gone. */
static int census_age(void) {
  register_roots();
  register_root_slot(&g_doom, SPROUT_ROOT_PTR, 0);
  g_debug_gc_enabled = 1;
  extend_chain(10);
  for (int i = 0; i < 4; i++) {
    long long x = ref_new(i);
    ref_write(x, g_doom == NULL ? 0 : (long long)(uintptr_t)g_doom);
    g_doom = (void*)(uintptr_t)x;
  }
  collect();                               /* the major recounts: 14 */
  check(g_gc_live_ref == 14, "after the major the census holds all 14 Refs");
  collect();                               /* minor: all 14 survive at age 1, already counted */
  check(g_gc_live_ref == 14, "a young survivor that was counted is not counted again");
  g_doom = NULL;
  collect();                               /* minor: the 4 die at age 2, the 10 are promoted */
  check(g_gc_live_ref == 10, "a dead young slot that was counted leaves the census");
  extend_chain(5);
  collect();                               /* minor: 5 new survivors are counted once */
  check(g_gc_live_ref == 15, "a new survivor joins the census once");
  collect();
  check(g_gc_live_ref == 15, "and is not counted again at its next survival");
  return g_failed;
}

/* Minors on, a major after two minors: the marker counts the census at a major.  A minor
 * leaves the last major's counts in place and the cycle line without a `types:` line. */
static int holes_census(void) {
  register_roots();
  register_root_slot(&g_doom, SPROUT_ROOT_PTR, 0);
  g_debug_gc_enabled = 1;
  extend_chain(10);
  for (int i = 0; i < 4; i++) {
    long long x = ref_new(i);
    ref_write(x, g_doom == NULL ? 0 : (long long)(uintptr_t)g_doom);
    g_doom = (void*)(uintptr_t)x;
  }
  collect();                               /* major: counted from the marker */
  check(g_gc_live_ref == 14 && g_gc_census_off == 0, "the major counts all 14 Refs and prints them");
  collect();                               /* minor: marks the young, counts nothing */
  check(g_gc_census_off == 1, "a minor leaves the census line out");
  g_doom = NULL;
  collect();                               /* minor: the 4 die */
  check(g_gc_census_off == 1 && g_gc_live_ref == 14, "a minor keeps the last major's counts");
  extend_chain(5);
  collect();                               /* major */
  check(g_gen.n_major == 2 && g_gc_census_off == 0, "the fourth collection is a major and prints");
  check(g_gc_live_ref == 15, "the major recounts: 10 + 5 Refs, the 4 dead gone");
  return g_failed;
}

/* Live large objects are in the census.  A major counts them (the marker); a minor keeps the last
 * major's counts. */
static int census_large(void) {
  register_roots();
  g_debug_gc_enabled = 1;
  extend_chain(1);                         /* keeps the ordinary region */
  g_keep = (void*)(uintptr_t)make_str(10000);
  collect();                               /* major */
  check(g_gc_live_cstr == 1 && g_gc_live_cstr_bytes == 10000, "the major counts the large CSTR");
  g_keep2 = (void*)(uintptr_t)make_str(20000);
  collect();                               /* minor */
  check(g_gc_live_cstr == 1 && g_gc_live_cstr_bytes == 10000, "a minor keeps the last major's counts");
  g_keep2 = NULL;
  collect();                               /* minor: the second dies at age 1 */
  check(g_gc_live_cstr == 1 && g_gc_live_cstr_bytes == 10000, "the dead large CSTR is not counted");
  sprout_gc_collect_with_reason("atexit"); /* major */
  check(g_gc_live_cstr == 1 && g_gc_live_cstr_bytes == 10000, "the next major recounts only the live one");
  return g_failed;
}

/* An old object whose store skipped the barrier, with a young child that stays young: premise 3. */
static int bad_unremembered_edge(void) {
  register_roots();
  long long a = ref_new(0);
  g_keep = (void*)(uintptr_t)a;
  collect();
  collect();                               /* K=2: A is old after the second collection */
  check(is_old(a), "A is old");
  long long y = ref_new(1);
  g_keep2 = (void*)(uintptr_t)y;           /* Y is also a root, so the minor marks it */
  ((RefVal*)(uintptr_t)a)->value = y;      /* the store skips sprout_gc_write_barrier */
  collect();                               /* Y stays young; A is old, unremembered: the check aborts */
  fprintf(stderr, "bad_unremembered_edge: no abort\n");
  return 1;
}

/* Bit 13 on an old object that is not in the set, then an ordinary minor.  The barrier and the
 * premise-3 check both skip such an object, so only the bit count against the set sees it. */
static int bad_stray_bit13(void) {
  register_roots();
  long long p = ref_new(0);
  g_keep = (void*)(uintptr_t)p;
  collect();
  collect();                               /* K=2: P is old after the second collection */
  check(is_old(p), "P is old");
  uint64_t h = sprout_hdr_of((void*)(uintptr_t)p) | SPROUT_GC_REMEMBERED_BIT;
  memcpy((char*)(uintptr_t)p - 8, &h, 8);  /* bit 13 set, not pushed on the set */
  collect();                               /* minor, colour kept: the check aborts */
  fprintf(stderr, "bad_stray_bit13: no abort\n");
  return 1;
}

typedef struct {
  const char* name;
  int (*fn)(void);
  int k;               /* g_gen.promote_age, set after startup; 0 keeps the default */
  int minor;           /* SPROUT_GC_MINOR */
  const char* every;   /* SPROUT_GC_MAJOR_EVERY */
  const char* thr;     /* SPROUT_GC_THRESHOLD, or NULL */
  const char* share;   /* SPROUT_GC_NURSERY_SHARE, or NULL */
  double survive;      /* g_gen.nursery_survive (c), set after startup; < 0 keeps the default */
} AgeCase;

static const AgeCase k_cases[] = {
  { "age2",                      age_seq,                     2, 1, "1000", NULL, NULL, -1 },
  { "age3",                      age_seq,                     0, 1, "1000", NULL, NULL, -1 },
  { "age_large",                 age_large,                   2, 1, "1000", NULL, NULL, -1 },
  { "remember",                  remember,                    2, 1, "1000", NULL, NULL, -1 },
  { "major_rule",                major_rule,                  2, 1, "1000", NULL, NULL, -1 },
  { "bad_major",                 bad_major,                   2, 1, "1000", NULL, NULL, -1 },
  { "good_major",                good_major,                  2, 1, "1000", NULL, NULL, -1 },
  { "defaults",                  defaults,                    0, 1, "1000", NULL, NULL, -1 },
  { "nursery_sizing",            nursery_sizing,              1, 1, "1000", NULL, NULL, -1 },
  { "nursery_share_half",        nursery_sizing,              1, 1, "1000", NULL, "0.5", 0 },
  { "nursery_small_heap",        nursery_small_heap,          1, 1, "1000", NULL, NULL, -1 },
  { "nursery_min_binds",         nursery_min_binds,           1, 1, "1000", NULL, "0.1", 0 },
  { "nursery_pinned",            nursery_pinned,              1, 1, "1000", "80000B", NULL, -1 },
  { "nursery_floor_before_major", nursery_floor_before_major, 1, 1, "1",   NULL, NULL, -1 },
  { "nursery_floor_binds",       nursery_floor_binds,         1, 1, "1",    NULL, NULL, -1 },
  { "nursery_survive",           nursery_survive,             1, 1, "1000", NULL, "0.5", 4 },
  { "nursery_survive_major",     nursery_survive_major,       1, 1, "1",    NULL, "0.5", 4 },
  { "nursery_survive_off",       nursery_survive,             1, 1, "1000", NULL, NULL, 0 },
  { "minors_off",                minors_off,                  1, 0, "1000", NULL, NULL, -1 },
  { "share_read",                share_read,                  1, 1, "1000", NULL, "2", -1 },
  { "share_ignored_minors_off",  share_ignored_minors_off,    1, 0, "1000", NULL, "abc", -1 },
  { "holes_remember_old_child",  remember_old_child,          2, 1, "1000", NULL, NULL, -1 },
  { "holes_census",              holes_census,                0, 1, "2",    NULL, NULL, -1 },
  { "holes_census_minors_off",   census_age,                  0, 0, "1000", NULL, NULL, -1 },
  { "census_large",              census_large,                0, 1, "1000", NULL, NULL, -1 },
  { "bad_unremembered_edge",     bad_unremembered_edge,       2, 1, "1000", NULL, NULL, -1 },
  { "bad_stray_bit13",           bad_stray_bit13,             2, 1, "1000", NULL, NULL, -1 },
};

int main(int argc, char** argv) {
  if (argc < 2) return 2;
  const AgeCase* c = NULL;
  for (size_t i = 0; i < sizeof k_cases / sizeof k_cases[0]; i++)
    if (strcmp(argv[1], k_cases[i].name) == 0) c = &k_cases[i];
  /* bad_env <var> <value> [<var> <value>]: a bad switch value aborts at startup, before anything
   * runs. */
  int bad_env = strcmp(argv[1], "bad_env") == 0 && (argc == 4 || argc == 6);
  if (!c && !bad_env) return 2;
  setenv("SPROUT_GC_MINOR", "1", 1);
  setenv("SPROUT_GC_GENCHECK", "1", 1);
  setenv("SPROUT_GC_HDRCHECK", "1", 1);
  setenv("SPROUT_GC_LINEAGE", "0", 1);
  unsetenv("SPROUT_GC_STRESS");
  unsetenv("SPROUT_GC_AGEPROF");
  unsetenv("SPROUT_GC_THRESHOLD");
  unsetenv("SPROUT_GC_ADAPT_CAP");
  unsetenv("SPROUT_GC_UNSCANNED_WEIGHT");
  unsetenv("SPROUT_GC_PROMOTE_AGE");
  unsetenv("SPROUT_GC_NURSERY");
  unsetenv("SPROUT_GC_NURSERY_SHARE");
  unsetenv("SPROUT_GC_NURSERY_SURVIVE");
  if (bad_env) {
    for (int i = 2; i + 1 < argc; i += 2) setenv(argv[i], argv[i + 1], 1);
    sprout_set_argv(argc, argv);
    fprintf(stderr, "bad_env: no abort\n");
    return 1;
  }
  setenv("SPROUT_GC_MINOR", c->minor ? "1" : "0", 1);
  if (c->share) setenv("SPROUT_GC_NURSERY_SHARE", c->share, 1);
  setenv("SPROUT_GC_MAJOR_EVERY", c->every, 1);
  if (c->thr) setenv("SPROUT_GC_THRESHOLD", c->thr, 1);
  sprout_set_argv(argc, argv);  /* reads the switches, as a compiled program's main does */
  if (c->k) g_gen.promote_age = (unsigned)c->k;
  if (c->survive >= 0.0) g_gen.nursery_survive = c->survive;
  g_k = (int)g_gen.promote_age;
  g_gc_budget_bytes = 0;
  if (c->fn() || g_failed) return 1;
  printf("promote-age-%s\n", c->name);
  return 0;
}
