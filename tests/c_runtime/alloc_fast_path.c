/* The inline allocation fast path (docs/alloc-span-v0.md §5.1, premises 8.1 #2-#4).
 *
 * The runtime is built with SPROUT_C_TEST_ALLOC_COUNTERS, which adds g_test_alloc_fast: the
 * allocations sprout_gc_alloc_block served without its slow path.  Each case is its own process
 * and sets its switches before sprout_set_argv, as holes_check.c does.
 *
 *   fast_taken       — under SPROUT_FL_VERIFY=1 (and minors, GENCHECK), nearly every small
 *                      allocation takes the fast path, the verifier runs on each, the OBJ header
 *                      the fused write leaves reads back as tag and arity, and two collections
 *                      find the maps and counts consistent.
 *   hooks_lineage    — under SPROUT_GC_LINEAGE=1 the fast path is never taken and the lineage
 *                      hook fires once per allocation, large ones included.
 *   hooks_stress     — the same under SPROUT_GC_STRESS=1.
 *   hooks_debug_alloc — under SPROUT_DEBUG_ALLOC=1 the fast path is never taken and each per-kind
 *                      counter and arena_bytes grow by exactly what the allocations ask for.
 *   placement_minor, placement_major — one deterministic workload runs twice in forked children,
 *                      once with g_test_force_slow (every request through sprout_gc_alloc_block_slow)
 *                      and once without.  The two placement sequences must match record for record.
 *                      The workload reaches the exact-class tail lists, the overflow cursor, large
 *                      objects and holes after collections; _minor runs with minor collections and
 *                      GENCHECK on, _major with them off.
 *   collect_due_obj, collect_due_closure — with the heap count at the threshold, the next
 *                      sprout_alloc_obj / sprout_alloc_closure collects before it allocates.  A
 *                      second call, with the threshold out of reach, collects nothing.
 *   bad_obj_arity_256, bad_obj_arity_neg — sprout_alloc_obj aborts with the range message with
 *                      HDRCHECK off: its check is unconditional, since the fused header write has
 *                      none of its own.
 *   bad_closure_size_neg, bad_closure_arity_neg, bad_closure_arity_big — sprout_alloc_closure
 *                      fails with its message.
 */
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>

#define SPROUT_GC_TRACE_HOOKS_EXTERNAL
#define SPROUT_C_TEST_ALLOC_COUNTERS
#include "../../runtime/sprout_runtime.c"
#include "runtime_case.h"

static unsigned long long g_hooks_alloc;
void sprout_gc_trace_alloc(void* payload) { (void)payload; g_hooks_alloc++; }
void sprout_gc_trace_free(void* payload) { (void)payload; }

enum { N = 10000, TAG = 7, FIELDS = 2 };

/* Small allocations of five kinds, n of each, left unrooted: nothing collects while the
 * threshold is zero.  Returns how many allocations it made. */
static unsigned long long alloc_small_mix(int n) {
  for (int i = 0; i < n; i++) {
    sprout_alloc_obj(TAG, FIELDS);
    sprout_alloc_closure(16, 0);
    ref_new(i);
    make_str(5);
    sprout_alloc_tuple_blob(24);
  }
  return 5ull * (unsigned long long)n;
}

static int fast_taken(void) {
  check(g_holes_verify, "SPROUT_FL_VERIFY is on");
  const unsigned long long fast0 = g_test_alloc_fast;
  const long long heap0 = g_managed_heap_count;
  const unsigned long long made = alloc_small_mix(N);
  const unsigned long long fast = g_test_alloc_fast - fast0;
  check((unsigned long long)(g_managed_heap_count - heap0) == made, "every allocation is counted once");
  check(fast > made / 10 * 9, "at least 90% of small allocations take the fast path");
  check(fast <= made, "the fast path serves no more than were made");

  /* The fused header write: tag and arity read back as sprout_obj_write_tag would leave them. */
  long long o = sprout_alloc_obj(TAG, FIELDS);
  const uint64_t h = sprout_hdr_of((void*)(uintptr_t)o);
  check(sprout_hdr_kind(h) == SPROUT_HEAP_OBJ, "OBJ kind");
  check(sprout_hdr_aux(h) == (((unsigned long long)TAG << SPROUT_OBJ_ARITY_BITS) | FIELDS),
        "OBJ aux packs (tag << 8) | arity");
  check(sprout_tag(o) == TAG, "sprout_tag reads the fused tag");

  /* The maps and counts the fast path wrote survive a collection and the next allocations. */
  sprout_gc_collect_with_reason("atexit");
  g_gc_threshold = 0;
  alloc_small_mix(N / 10);
  sprout_gc_collect_with_reason("atexit");
  g_gc_threshold = 0;
  return g_failed;
}

static int hooks_lineage(void) {
  const unsigned long long hooks0 = g_hooks_alloc, fast0 = g_test_alloc_fast;
  unsigned long long made = alloc_small_mix(200);
  sprout_alloc_obj(TAG, FIELDS);
  sprout_alloc_tuple_blob(5000);  /* over SPROUT_LARGE_THRESHOLD: the large path */
  made += 2;
  check(g_hooks_alloc - hooks0 == made, "the lineage hook fires once per allocation");
  check(g_test_alloc_fast == fast0, "the fast path is never taken under lineage");
  return g_failed;
}

static int hooks_stress(void) {
  const unsigned long long hooks0 = g_hooks_alloc, fast0 = g_test_alloc_fast;
  const unsigned long long made = alloc_small_mix(50);
  check(g_hooks_alloc - hooks0 == made, "the stress hook fires once per allocation");
  check(g_test_alloc_fast == fast0, "the fast path is never taken under stress");
  return g_failed;
}

static int hooks_debug_alloc(void) {
  check(g_debug_alloc_enabled, "SPROUT_DEBUG_ALLOC is on");
  const unsigned long long fast0 = g_test_alloc_fast;
  const long long obj0 = g_debug_alloc_sprout_obj, clo0 = g_debug_alloc_closure;
  const long long bytes0 = g_debug_alloc_arena_bytes;
  const int n = 300;
  for (int i = 0; i < n; i++) {
    sprout_alloc_obj(TAG, FIELDS);   /* 8 + 16 -> a 32-byte slot */
    sprout_alloc_closure(16, 0);     /* 8 + 16 -> a 32-byte slot */
  }
  check(g_debug_alloc_sprout_obj - obj0 == n, "sprout_obj counts every sprout_alloc_obj");
  check(g_debug_alloc_closure - clo0 == n, "closure counts every sprout_alloc_closure");
  check(g_debug_alloc_arena_bytes - bytes0 == 2ll * n * 32, "arena_bytes counts every slot");
  check(g_test_alloc_fast == fast0, "the fast path is never taken under SPROUT_DEBUG_ALLOC");
  return g_failed;
}

/* ---- Differential placement: fast path against slow path ---------------------------------- */

enum { RING = 192, NVEC = 8, ROUNDS = 14, MAX_REGIONS = 256 };

static void* g_ring[RING];     /* roots: every third allocation, the oldest overwritten */
static void* g_vecs[NVEC];     /* roots: inline vectors that release a tail when pushed to */
static unsigned g_seed;
static const char* g_seen[MAX_REGIONS];
static size_t g_nseen;
static unsigned long long g_w_allocs, g_w_tail_hits, g_w_overflow, g_w_large, g_w_kept;

static unsigned rnd(void) {
  g_seed = g_seed * 1664525u + 1013904223u;
  return g_seed >> 8;
}

/* Where `payload` sits, as a line of `out`.  A region is named by the order it was first seen,
 * not by its index in g_regions (address-sorted) or its address, which two processes may not
 * share.  A large object is its size. */
static void note(FILE* out, void* payload) {
  const char* p = (const char*)payload;
  for (size_t i = 0; i < g_region_count; i++) {
    const SproutRegion* r = &g_regions[i];
    if (p < r->base || p >= r->base + r->cap) continue;
    if (r->is_large) {
      fprintf(out, "L %zu\n", r->cap);
      return;
    }
    size_t id = 0;
    while (id < g_nseen && g_seen[id] != r->base) id++;
    if (id == g_nseen) {
      if (g_nseen == MAX_REGIONS) { fprintf(stderr, "workload opened too many regions\n"); _exit(3); }
      g_seen[g_nseen++] = r->base;
    }
    fprintf(out, "%zu %zu\n", id, (size_t)(p - 8 - r->base) / SPROUT_SLOT_GRAN);
    return;
  }
  fprintf(out, "?\n");
}

/* A String length: mostly small, some over 256 B (the overflow cursor), a few large. */
static size_t pick_len(void) {
  const unsigned r = rnd() % 100;
  if (r < 60) return 1 + rnd() % 120;
  if (r < 80) return 121 + rnd() % 127;
  if (r < 95) return 248 + rnd() % 1250;
  if (r < 99) return 1500 + rnd() % 2500;
  return 4088 + rnd() % 5000;
}

static void keep(void* p) {
  if (g_w_allocs % 3 == 0) g_ring[g_w_kept++ % RING] = p;
}

/* One allocation, noted.  Strings dominate; OBJs and Refs fill small classes. */
static void alloc_one(FILE* out, size_t len) {
  void* p;
  const unsigned k = rnd() % 8;
  if (k == 0) {
    const int f = 1 + (int)(rnd() % 5);
    long long o = sprout_alloc_obj(TAG, f);
    for (int i = 0; i < f; i++) ((long long*)(uintptr_t)o)[i] = 0;
    p = (void*)(uintptr_t)o;
  } else if (k == 1) {
    p = (void*)(uintptr_t)ref_new(0);
  } else {
    const size_t needed = (9 + len + 15) / 16 * 16;
    if (needed <= SPROUT_LARGE_THRESHOLD) {
      if (g_hole_tails[needed / SPROUT_SLOT_GRAN] != NULL) g_w_tail_hits++;
      if (needed > 256) g_w_overflow++;
    } else {
      g_w_large++;
    }
    p = (void*)(uintptr_t)make_str(len);
  }
  note(out, p);
  keep(p);
  g_w_allocs++;
}

static void batch(FILE* out, int n) {
  for (int i = 0; i < n; i++) alloc_one(out, pick_len());
}

/* The workload: per round, a collection, a batch into the holes it left, inline vectors pushed
 * past their capacity (each frees a tail), a sweep of every small class (taking those tails),
 * and a second batch.  Placement lines go to `out`, counts after them. */
static void workload(FILE* out) {
  static const long long vsize[NVEC] = { 4, 10, 20, 40, 80, 150, 300, 480 };
  g_seed = 12345;
  for (size_t i = 0; i < RING; i++) register_root_slot(&g_ring[i], SPROUT_ROOT_PTR, 0);
  for (size_t i = 0; i < NVEC; i++) register_root_slot(&g_vecs[i], SPROUT_ROOT_PTR, 0);
  for (int round = 0; round < ROUNDS; round++) {
    if (round > 0) {
      sprout_gc_collect_with_reason(round % 3 == 0 ? "atexit" : "threshold");
      g_gc_threshold = 0;
    }
    batch(out, 1200);
    for (int k = 0; k < NVEC; k++) {
      g_vecs[k] = (void*)(uintptr_t)vec_make_filled(vsize[k], 0);
      note(out, g_vecs[k]);
      g_w_allocs++;
    }
    for (int k = 0; k < NVEC; k++) vector_push((long long)(uintptr_t)g_vecs[k], 1);
    for (size_t len = 1; len < 600; len += 7) alloc_one(out, len);
    batch(out, 300);
    for (int i = 0; i < 4; i++) alloc_one(out, 4088 + 50 * (size_t)i);  /* large, between holes */
  }
  fprintf(out, "#state heap=%lld regions=%zu\n", g_managed_heap_count, g_region_count);
  fprintf(out, "#stats fast=%llu allocs=%llu tails=%llu overflow=%llu large=%llu minors=%lld cycles=%lld\n",
          g_test_alloc_fast, g_w_allocs, g_w_tail_hits, g_w_overflow, g_w_large, g_gen.n_minor,
          g_gc_cycle_count);
}

/* Fork a child that runs the workload with the fast path on or off and return what it wrote. */
static char* run_child(int force_slow) {
  int fds[2];
  if (pipe(fds) != 0) { perror("pipe"); exit(2); }
  const pid_t pid = fork();
  if (pid < 0) { perror("fork"); exit(2); }
  if (pid == 0) {
    close(fds[0]);
    FILE* out = fdopen(fds[1], "w");
    g_test_force_slow = force_slow;
    workload(out);
    fflush(out);
    _exit(0);
  }
  close(fds[1]);
  size_t cap = 1 << 16, n = 0;
  char* buf = malloc(cap + 1);
  for (;;) {
    if (n == cap) { cap *= 2; buf = realloc(buf, cap + 1); }
    const ssize_t got = read(fds[0], buf + n, cap - n);
    if (got <= 0) break;
    n += (size_t)got;
  }
  buf[n] = '\0';
  close(fds[0]);
  int status = 0;
  waitpid(pid, &status, 0);
  check(WIFEXITED(status) && WEXITSTATUS(status) == 0, "the workload child exits cleanly");
  return buf;
}

/* The unsigned value after `key=` on the "#stats" line of `buf`. */
static unsigned long long stat_of(const char* buf, const char* key) {
  const char* line = strstr(buf, "#stats");
  const char* at = line ? strstr(line, key) : NULL;
  return at ? strtoull(at + strlen(key), NULL, 10) : 0;
}

static int placement(int minors) {
  char* fast = run_child(0);
  char* slow = run_child(1);
  /* Compare line by line up to the "#stats" line (the counts differ by design). */
  const char* a = fast;
  const char* b = slow;
  size_t rec = 0;
  for (;;) {
    const char* ea = strchr(a, '\n');
    const char* eb = strchr(b, '\n');
    const size_t la = ea ? (size_t)(ea - a) : strlen(a), lb = eb ? (size_t)(eb - b) : strlen(b);
    if (strncmp(a, "#stats", 6) == 0 && strncmp(b, "#stats", 6) == 0) break;
    if (la != lb || strncmp(a, b, la) != 0) {
      fprintf(stderr, "FAIL: placement differs at record %zu: fast path \"%.*s\", slow path \"%.*s\"\n",
              rec, (int)la, a, (int)lb, b);
      g_failed = 1;
      break;
    }
    if (ea == NULL || eb == NULL) { check(0, "both children end with a #stats line"); break; }
    a = ea + 1;
    b = eb + 1;
    rec++;
  }
  /* The comparison is not vacuous. */
  check(rec > 15000, "the workload placed a meaningful number of objects");
  check(stat_of(slow, "fast=") == 0, "force_slow keeps the fast path out");
  check(stat_of(fast, "fast=") > stat_of(fast, "allocs=") / 4,
        "the fast path served over a quarter of the allocations");
  check(stat_of(fast, "tails=") >= 30, "requests met a non-empty exact-class tail list");
  check(stat_of(fast, "overflow=") >= 500, "requests over 256 B reached the overflow cursor");
  check(stat_of(fast, "large=") >= 20, "large objects were allocated");
  check(stat_of(fast, "cycles=") == ROUNDS - 1, "every round collected");
  check(minors ? stat_of(fast, "minors=") >= 5 : stat_of(fast, "minors=") == 0,
        minors ? "minor collections ran" : "no minor collection ran");
  free(fast);
  free(slow);
  return g_failed;
}

static int placement_minor(void) {
  check(g_gen.on, "minor collections are on");
  return placement(1);
}

static int placement_major(void) {
  check(!g_gen.on, "minor collections are off");
  return placement(0);
}

/* The heap count is the threshold, so the next allocation is due.  The 100 warm-up allocations
 * give g_managed_heap_count a nonzero value to arm at (zero would mean "no threshold") and leave
 * room in the main cursor so the triggering call does not also open a region. */
static void arm_threshold(void) {
  alloc_small_mix(100);
  g_gc_threshold = g_managed_heap_count;
}

static size_t granule_of(void* payload) {
  SproutRegion* r = region_find(payload);
  return (size_t)((char*)payload - 8 - r->base) / SPROUT_SLOT_GRAN;
}

/* `payload` was returned by the call that collected.  It is unrooted, so a collection after its
 * allocation would have swept it: the slot must still be live and the header intact. */
static void check_survivor(void* payload, unsigned kind, unsigned long long aux, const char* what) {
  SproutRegion* r = region_find(payload);
  check(r != NULL && !r->is_large, what);
  if (r == NULL || r->is_large) return;
  check(slotmap_test(r, granule_of(payload)), "the new object's slot is still allocated");
  const uint64_t h = sprout_hdr_of(payload);
  check(sprout_hdr_kind(h) == kind, "the new object's header kind is intact");
  check(sprout_hdr_aux(h) == aux, "the new object's header aux is intact");
}

static int collect_due_obj(void) {
  arm_threshold();
  const long long cycles0 = g_gc_cycle_count;
  long long o = sprout_alloc_obj(TAG, FIELDS);
  check(g_gc_cycle_count == cycles0 + 1, "sprout_alloc_obj collects when the threshold is reached");
  check_survivor((void*)(uintptr_t)o, SPROUT_HEAP_OBJ, sprout_obj_aux(TAG, FIELDS),
                 "the new object is in a small region");
  g_gc_threshold = g_managed_heap_count + 1000000;
  sprout_alloc_obj(TAG, FIELDS);
  check(g_gc_cycle_count == cycles0 + 1, "it does not collect below the threshold");
  return g_failed;
}

static int collect_due_closure(void) {
  arm_threshold();
  const long long cycles0 = g_gc_cycle_count;
  long long c = sprout_alloc_closure(16, 0);
  check(g_gc_cycle_count == cycles0 + 1, "sprout_alloc_closure collects when the threshold is reached");
  check_survivor((void*)(uintptr_t)c, SPROUT_HEAP_CLOSURE, sprout_closure_aux(1, 0),
                 "the new closure is in a small region");
  g_gc_threshold = g_managed_heap_count + 1000000;
  sprout_alloc_closure(16, 0);
  check(g_gc_cycle_count == cycles0 + 1, "it does not collect below the threshold");
  return g_failed;
}

static int bad_obj_arity_256(void) {
  sprout_alloc_obj(TAG, 256);
  return 0;
}

static int bad_obj_arity_neg(void) {
  sprout_alloc_obj(TAG, -1);
  return 0;
}

static int bad_closure_size_neg(void) {
  sprout_alloc_closure(-8, 0);
  return 0;
}

static int bad_closure_arity_neg(void) {
  sprout_alloc_closure(16, -1);
  return 0;
}

static int bad_closure_arity_big(void) {
  sprout_alloc_closure(16, (long long)SPROUT_CLOSURE_ARITY_MASK + 1);
  return 0;
}

typedef struct { const char* name; int (*fn)(void); const char* env; } AllocCase;

static const AllocCase k_cases[] = {
  { "fast_taken",         fast_taken,         "SPROUT_FL_VERIFY" },
  { "hooks_lineage",      hooks_lineage,      "SPROUT_GC_LINEAGE" },
  { "hooks_stress",       hooks_stress,       "SPROUT_GC_STRESS" },
  { "hooks_debug_alloc",  hooks_debug_alloc,  "SPROUT_DEBUG_ALLOC" },
  { "placement_minor",    placement_minor,    NULL },
  { "placement_major",    placement_major,    NULL },
  { "collect_due_obj",    collect_due_obj,    NULL },
  { "collect_due_closure", collect_due_closure, NULL },
  { "bad_obj_arity_256",  bad_obj_arity_256,  NULL },
  { "bad_obj_arity_neg",  bad_obj_arity_neg,  NULL },
  { "bad_closure_size_neg", bad_closure_size_neg, NULL },
  { "bad_closure_arity_neg", bad_closure_arity_neg, NULL },
  { "bad_closure_arity_big", bad_closure_arity_big, NULL },
};

int main(int argc, char** argv) {
  if (argc < 2) return 2;
  const AllocCase* c = NULL;
  for (size_t i = 0; i < sizeof k_cases / sizeof k_cases[0]; i++)
    if (strcmp(argv[1], k_cases[i].name) == 0) c = &k_cases[i];
  if (!c) return 2;
  unsetenv("SPROUT_GC_HDRCHECK");
  unsetenv("SPROUT_FL_VERIFY");
  unsetenv("SPROUT_GC_LINEAGE");
  unsetenv("SPROUT_GC_STRESS");
  unsetenv("SPROUT_DEBUG_ALLOC");
  unsetenv("SPROUT_GC_MINOR");
  unsetenv("SPROUT_GC_GENCHECK");
  if (strcmp(c->name, "fast_taken") == 0 || strcmp(c->name, "placement_minor") == 0) {
    setenv("SPROUT_GC_MINOR", "1", 1);
    setenv("SPROUT_GC_GENCHECK", "1", 1);
  }
  if (strcmp(c->name, "placement_major") == 0) setenv("SPROUT_GC_MINOR", "0", 1);
  if (c->env != NULL) setenv(c->env, "1", 1);
  sprout_set_argv(argc, argv);  /* reads the switches, as a compiled program's main does */
  g_gc_threshold = 0;           /* only an explicit collection collects (stress aside) */
  if (c->fn() || g_failed) return 1;
  printf("alloc-fast-path-%s\n", c->name);
  return 0;
}
