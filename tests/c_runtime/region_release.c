/* The end of a sweep releases every freed region in one pass (sprout_sweep_release_regions).
 *
 * The runtime is built with SPROUT_C_TEST_ALLOC_COUNTERS, which adds g_test_region_moved (table
 * entries the release copied) and g_test_reindex_calls (arena_reindex_from calls).  Removing the
 * k freed regions one at a time from a table of T moves O(k*T) entries and reindexes k times; one
 * compaction pass moves at most T and reindexes once.
 *
 *   release_plain, release_verified — half of 2000 large strings and every ordinary region but
 *                      the last die in one collection.  The table work is bounded by T, not k*T;
 *                      the table, the chunk map and the survivors agree afterwards; every
 *                      ordinary region without a survivor is released, top-down, so the next
 *                      chunk the arena hands out is the lowest one freed; a second
 *                      collection that frees everything reopens a region the allocator can use.
 *                      _verified sets GENCHECK, FL_VERIFY and HDRCHECK.
 */
#include <stdio.h>
#include <stdlib.h>

#define SPROUT_GC_TRACE_HOOKS_EXTERNAL
#define SPROUT_C_TEST_ALLOC_COUNTERS
#include "../../runtime/sprout_runtime.c"
#include "runtime_case.h"

void sprout_gc_trace_alloc(void* payload) { (void)payload; }
void sprout_gc_trace_free(void* payload) { (void)payload; }

enum { NLARGE = 2000, LARGE_LEN = 8192, NSMALL = 400000, NKEEP = 8 };

static void* g_large[NLARGE];
static void* g_small[NKEEP];

/* The table is sorted with no freed entry left, every ordinary arena region is found through the
 * chunk map under its own index, and every survivor is found in the region that holds it. */
static void check_table(const char* when) {
  char msg[96];
  for (size_t i = 0; i < g_region_count; i++) {
    const SproutRegion* r = &g_regions[i];
    snprintf(msg, sizeof msg, "%s: no freed entry stays in the table", when);
    check(r->base != NULL, msg);
    if (i > 0) {
      snprintf(msg, sizeof msg, "%s: the table stays sorted by base", when);
      check((uintptr_t)g_regions[i - 1].base < (uintptr_t)r->base, msg);
    }
    if (!r->is_large && arena_contains(r->base)) {
      snprintf(msg, sizeof msg, "%s: the chunk map names each ordinary region's index", when);
      check(g_chunk_ri[(size_t)(r->base - g_arena_base) >> SPROUT_REGION_SHIFT] == i, msg);
    }
  }
}

static void check_survivor_found(void* p, const char* what) {
  const SproutRegion* r = region_find(p);
  check(r != NULL && (const char*)p >= r->base && (const char*)p < r->base + r->cap, what);
}

static int release(void) {
  for (int i = 0; i < NLARGE; i++) register_root_slot(&g_large[i], SPROUT_ROOT_PTR, 0);
  for (int i = 0; i < NKEEP; i++) register_root_slot(&g_small[i], SPROUT_ROOT_PTR, 0);

  for (int i = 0; i < NLARGE; i++) g_large[i] = (void*)(uintptr_t)make_str(LARGE_LEN);
  for (int i = 0; i < NSMALL; i++) {
    const long long r = ref_new(i);
    if (i >= NSMALL - NKEEP) g_small[i - (NSMALL - NKEEP)] = (void*)(uintptr_t)r;
  }
  size_t large = 0, ordinary = 0;
  for (size_t i = 0; i < g_region_count; i++) {
    if (g_regions[i].is_large) large++; else ordinary++;
  }
  check(large >= NLARGE, "every large string has a region of its own");
  check(ordinary >= 3, "the small objects span several ordinary regions");
  check_table("before");

  /* Odd large strings die; so do all ordinary regions that hold no survivor.  Record the arena
   * chunks of those, in table (address) order, for the free-order check below. */
  for (int i = 1; i < NLARGE; i += 2) g_large[i] = NULL;
  const char* keep_base[NKEEP];
  for (int i = 0; i < NKEEP; i++) keep_base[i] = region_find(g_small[i])->base;
  size_t* dead_chunk = (size_t*)malloc(ordinary * sizeof(size_t));
  size_t dead = 0, kept = 0;
  for (size_t i = 0; i < g_region_count; i++) {
    const SproutRegion* r = &g_regions[i];
    if (r->is_large) continue;
    int holds = 0;
    for (int k = 0; k < NKEEP; k++) if (keep_base[k] == r->base) holds = 1;
    if (holds) { kept++; continue; }
    check(arena_contains(r->base), "every ordinary region sits in the arena");
    dead_chunk[dead++] = (size_t)(r->base - g_arena_base) >> SPROUT_REGION_SHIFT;
  }
  check(dead >= 2 && kept >= 1, "some ordinary regions die and some survive");
  const size_t free0 = g_chunk_free_len;
  const size_t t = g_region_count;
  const unsigned long long moved0 = g_test_region_moved, reidx0 = g_test_reindex_calls;
  sprout_gc_collect_with_reason("atexit");
  g_gc_budget_bytes = 0;
  const unsigned long long moved = g_test_region_moved - moved0;
  const unsigned long long reidx = g_test_reindex_calls - reidx0;
  size_t ordinary_after = 0;
  for (size_t i = 0; i < g_region_count; i++) if (!g_regions[i].is_large) ordinary_after++;
  check(ordinary_after == kept, "every ordinary region without a survivor was released");
  check(g_region_count + NLARGE / 2 + dead == t, "the collection released its regions");
  /* Chunks go onto the free stack top-down, so the lowest freed chunk is on top and comes back first. */
  check(g_chunk_free_len == free0 + dead, "each released chunk went onto the free stack");
  for (size_t j = 0; j < dead && g_chunk_free_len == free0 + dead; j++) {
    check(g_chunk_free[g_chunk_free_len - 1 - j] == dead_chunk[j],
          "released chunks are freed top-down, lowest address on top");
  }
  free(dead_chunk);
  check(moved <= t, "the release moves at most one table's worth of entries");
  check(reidx <= 1, "the release reindexes the chunk map once");
  if (g_failed) fprintf(stderr, "T=%zu moved=%llu reindexed=%llu\n", t, moved, reidx);
  check_table("after the release");
  for (int i = 0; i < NLARGE; i += 2) check_survivor_found(g_large[i], "a live large string is found");
  for (int i = 0; i < NKEEP; i++) check_survivor_found(g_small[i], "a live small object is found");
  for (int i = 0; i < NLARGE; i += 2) {
    check(str_byte_len((long long)(uintptr_t)g_large[i]) == LARGE_LEN, "a live large string kept its length");
  }
  for (int i = 0; i < NKEEP; i++) {
    check(ref_read((long long)(uintptr_t)g_small[i]) == NSMALL - NKEEP + i, "a live Ref kept its value");
  }

  /* Everything dies: the ordinary regions all go and one is reopened for the allocator. */
  for (int i = 0; i < NLARGE; i++) g_large[i] = NULL;
  for (int i = 0; i < NKEEP; i++) g_small[i] = NULL;
  sprout_gc_collect_with_reason("atexit");
  g_gc_budget_bytes = 0;
  check_table("after the second release");
  check(g_region_count >= 1, "a region is reopened when every ordinary region was released");
  const long long r = ref_new(42);
  check(ref_read(r) == 42, "the reopened region serves an allocation");
  check_survivor_found((void*)(uintptr_t)r, "the new object is found");
  return g_failed;
}

typedef struct { const char* name; int (*fn)(void); int verified; } Case;

static const Case k_cases[] = {
  { "release_plain",    release, 0 },
  { "release_verified", release, 1 },
};

int main(int argc, char** argv) {
  if (argc < 2) return 2;
  const Case* c = NULL;
  for (size_t i = 0; i < sizeof k_cases / sizeof k_cases[0]; i++)
    if (strcmp(argv[1], k_cases[i].name) == 0) c = &k_cases[i];
  if (!c) return 2;
  unsetenv("SPROUT_GC_HDRCHECK");
  unsetenv("SPROUT_FL_VERIFY");
  unsetenv("SPROUT_GC_LINEAGE");
  unsetenv("SPROUT_GC_STRESS");
  unsetenv("SPROUT_GC_MINOR");
  unsetenv("SPROUT_GC_GENCHECK");
  if (c->verified) {
    setenv("SPROUT_GC_GENCHECK", "1", 1);
    setenv("SPROUT_FL_VERIFY", "1", 1);
    setenv("SPROUT_GC_HDRCHECK", "1", 1);
  }
  sprout_set_argv(argc, argv);  /* reads the switches, as a compiled program's main does */
  g_gc_budget_bytes = 0;        /* only an explicit collection collects */
  if (c->fn() || g_failed) return 1;
  printf("region-release-%s\n", c->name);
  return 0;
}
