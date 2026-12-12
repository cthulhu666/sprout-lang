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
 *   bad_obj_arity_256, bad_obj_arity_neg — sprout_alloc_obj aborts with the range message with
 *                      HDRCHECK off: its check is unconditional, since the fused header write has
 *                      none of its own.
 */
#include <stdio.h>
#include <stdlib.h>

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

static int bad_obj_arity_256(void) {
  sprout_alloc_obj(TAG, 256);
  return 0;
}

static int bad_obj_arity_neg(void) {
  sprout_alloc_obj(TAG, -1);
  return 0;
}

typedef struct { const char* name; int (*fn)(void); const char* env; } AllocCase;

static const AllocCase k_cases[] = {
  { "fast_taken",         fast_taken,         "SPROUT_FL_VERIFY" },
  { "hooks_lineage",      hooks_lineage,      "SPROUT_GC_LINEAGE" },
  { "hooks_stress",       hooks_stress,       "SPROUT_GC_STRESS" },
  { "hooks_debug_alloc",  hooks_debug_alloc,  "SPROUT_DEBUG_ALLOC" },
  { "bad_obj_arity_256",  bad_obj_arity_256,  NULL },
  { "bad_obj_arity_neg",  bad_obj_arity_neg,  NULL },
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
  if (strcmp(c->name, "fast_taken") == 0) {
    setenv("SPROUT_GC_MINOR", "1", 1);
    setenv("SPROUT_GC_GENCHECK", "1", 1);
  }
  if (c->env != NULL) setenv(c->env, "1", 1);
  sprout_set_argv(argc, argv);  /* reads the switches, as a compiled program's main does */
  g_gc_threshold = 0;           /* only an explicit collection collects (stress aside) */
  if (c->fn() || g_failed) return 1;
  printf("alloc-fast-path-%s\n", c->name);
  return 0;
}
