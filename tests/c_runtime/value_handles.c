/* C value handles (docs/c-handles-v0.md §5 H1a, H3a, H4a): the four sprout_chandle_* builtins over
 * the scheduler's handle table, and the GC root scan of the live value slots.
 *
 * Includes sprout_runtime.c to reach the static collector entry; run.sh links the other TUs.
 * Each phase checks a behaviour of the design and ends with `live == 0`. `gencheck` as argv[1]
 * runs the same phases under SPROUT_GC_GENCHECK=1. What guards the root source is the plain run's
 * content checks (`heap_roots`, `growth`): GENCHECK's reach check starts from the same roots as the
 * minor, so it cannot see a source missing from sprout_gc_mark_roots. GENCHECK adds the old->young
 * edges reached from the handles: a store into a handle's value must be remembered.
 *
 *   round_trip   — new / get / free; live counts up and back to 0.
 *   word_zero    — a stored 0 is `found`, across a minor and a major collection.
 *   heap_roots   — a heap value reachable only from its handle survives minor and major
 *                  collections intact; after free the next major collects it.
 *   wrong_key    — a handle read or freed with another key is 2, and frees nothing.
 *   stale        — after free, a double free, handle 0 and an out-of-range index are 1.
 *   other_kind   — a number equal to a live channel's handle is 1 for get and free, and the
 *                  channel still works (a recv sees it closed; no abort).
 *   growth       — past 64 slots with interleaved frees (swap-remove) and a collection: every
 *                  live value intact, every freed one stale, the dense list's length is `live`.
 *   reuse        — a slot freed and reused: the old handle is stale, the new one is live.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../../runtime/sprout_runtime.c"
#include "runtime_case.h"

long long __scope_open(void);
void      __scope_join(long long scope);
long long __chan_new(long long scope, long long capacity);
void      __chan_close(long long chan);
long long __chan_recv(long long chan);

static const char KEY_A = 'a';
static const char KEY_B = 'b';
#define KA ((const void*)&KEY_A)
#define KB ((const void*)&KEY_B)

static long long get_tag(long long h, const void* key) {
  return (long long)(uint64_t)sprout_chandle_get(h, key);
}
static long long get_val(long long h, const void* key) {
  return (long long)(uint64_t)(sprout_chandle_get(h, key) >> 64);
}

static void gc_minor(void) { sprout_gc_collect_with_reason("threshold"); }
static void gc_major(void) { sprout_gc_collect_with_reason("atexit"); }
/* Several minors then a major, so a value is old by the time the major runs. */
static void churn(void) {
  gc_major();
  for (int i = 0; i < 6; i++) gc_minor();
  gc_major();
}

static int round_trip(void) {
  check(sprout_chandle_live() == 0, "round_trip: starts with no live value handle");
  long long h = sprout_chandle_new(1234, KA);
  check(h != 0, "round_trip: a handle is never 0");
  check(sprout_chandle_live() == 1, "round_trip: live is 1 after new");
  long long roots0 = sprout_gc_root_count();
  long long hs2[3];
  for (int i = 0; i < 3; i++) hs2[i] = sprout_chandle_new(i, KA);
  check(sprout_gc_root_count() == roots0 + 3, "round_trip: root count rises by one per handle");
  for (int i = 0; i < 3; i++) sprout_chandle_free(hs2[i], KA);
  check(sprout_gc_root_count() == roots0, "round_trip: root count falls back after free");
  check(get_tag(h, KA) == 0 && get_val(h, KA) == 1234, "round_trip: get finds the value");
  check(sprout_chandle_live() == 1, "round_trip: get does not free");
  check(sprout_chandle_free(h, KA) == 0, "round_trip: free returns 0");
  check(sprout_chandle_live() == 0, "round_trip: live is 0 after free");
  return g_failed;
}

static int word_zero(void) {
  long long h = sprout_chandle_new(0, KA);
  check(get_tag(h, KA) == 0 && get_val(h, KA) == 0, "word_zero: a stored 0 is found");
  churn();
  check(get_tag(h, KA) == 0 && get_val(h, KA) == 0, "word_zero: still found after collections");
  check(sprout_chandle_live() == 1, "word_zero: a 0 value is live");
  check(sprout_chandle_free(h, KA) == 0, "word_zero: a 0 value frees");
  check(get_tag(h, KA) == 1, "word_zero: stale after free");
  check(sprout_chandle_live() == 0, "word_zero: live is 0");
  return g_failed;
}

static int heap_roots(void) {
  long long r = ref_new(4242);
  long long h = sprout_chandle_new(r, KA);
  r = 0;
  /* Nothing but the handle reaches the Ref now. */
  garbage_refs(2000);
  churn();
  long long v = get_val(h, KA);
  check(get_tag(h, KA) == 0, "heap_roots: found after collections");
  check(v != 0 && sprout_heap_lookup((void*)(uintptr_t)v) != NULL,
        "heap_roots: the value is still a live heap object");
  check(ref_read(v) == 4242, "heap_roots: the value reads back intact");
  /* A write through the handle's value, then a minor: the barrier path of an old object. */
  long long young = ref_new(77);
  ref_write(v, young);
  young = 0;
  garbage_refs(500);
  churn();
  check(ref_read(ref_read(get_val(h, KA))) == 77, "heap_roots: a store into the value survives");
  check(sprout_chandle_free(h, KA) == 0, "heap_roots: free");
  churn();
  check(sprout_heap_lookup((void*)(uintptr_t)v) == NULL,
        "heap_roots: the value is collected after free");
  check(sprout_chandle_live() == 0, "heap_roots: live is 0");
  return g_failed;
}

static int wrong_key(void) {
  long long h = sprout_chandle_new(55, KA);
  check(get_tag(h, KB) == 2, "wrong_key: get with another key is 2");
  check(get_val(h, KB) == 0, "wrong_key: the payload is 0 unless found");
  check(sprout_chandle_free(h, KB) == 2, "wrong_key: free with another key is 2");
  check(sprout_chandle_live() == 1, "wrong_key: a wrong-key free frees nothing");
  check(get_tag(h, KA) == 0 && get_val(h, KA) == 55, "wrong_key: the right key still finds it");
  check(sprout_chandle_free(h, KA) == 0, "wrong_key: the right key frees");
  check(sprout_chandle_live() == 0, "wrong_key: live is 0");
  return g_failed;
}

static int stale(void) {
  long long h = sprout_chandle_new(9, KA);
  check(sprout_chandle_free(h, KA) == 0, "stale: first free");
  check(get_tag(h, KA) == 1, "stale: get after free is 1");
  check(sprout_chandle_free(h, KA) == 1, "stale: double free is 1");
  check(get_tag(0, KA) == 1 && sprout_chandle_free(0, KA) == 1, "stale: handle 0 is 1");
  /* gen 1, idx far beyond the table. */
  long long far = (long long)(((uint64_t)1 << 32) | 0x7fffff00u);
  check(get_tag(far, KA) == 1 && sprout_chandle_free(far, KA) == 1,
        "stale: an index past the table is 1");
  long long maxidx = (long long)(((uint64_t)1 << 32) | 0xffffffffu);
  check(get_tag(maxidx, KA) == 1 && sprout_chandle_free(maxidx, KA) == 1,
        "stale: index UINT32_MAX is 1");
  check(get_tag(1, KA) == 1 && sprout_chandle_free(1, KA) == 1, "stale: gen 0 is 1");
  check(sprout_chandle_live() == 0, "stale: live is 0");
  return g_failed;
}

static int other_kind(void) {
  long long scope = __scope_open();
  long long ch = __chan_new(scope, 1);
  check(get_tag(ch, KA) == 1, "other_kind: get on a channel's handle is 1");
  check(sprout_chandle_free(ch, KA) == 1, "other_kind: free on a channel's handle is 1");
  check(sprout_chandle_live() == 0, "other_kind: no value handle appeared");
  /* The channel is untouched: its handle still resolves (a release would abort here). */
  __chan_close(ch);
  long long r = __chan_recv(ch);
  check(r != 0, "other_kind: the channel still works");
  /* And the scope's own handle. */
  check(get_tag(scope, KA) == 1 && sprout_chandle_free(scope, KA) == 1,
        "other_kind: a scope's handle is 1 too");
  __scope_join(scope);
  return g_failed;
}

#define N 300

static int growth(void) {
  long long hs[N];
  for (int i = 0; i < N; i++) hs[i] = sprout_chandle_new(ref_new(1000 + i), KA);
  check(sprout_chandle_live() == N, "growth: live counts every handle");
  /* Free every third handle, then every seventh of what is left. */
  char freed[N];
  memset(freed, 0, sizeof freed);
  for (int i = 0; i < N; i += 3) {
    check(sprout_chandle_free(hs[i], KA) == 0, "growth: free");
    freed[i] = 1;
  }
  for (int i = 1; i < N; i += 7) {
    if (!freed[i]) { check(sprout_chandle_free(hs[i], KA) == 0, "growth: free"); freed[i] = 1; }
  }
  long long expect_live = 0;
  for (int i = 0; i < N; i++) if (!freed[i]) expect_live++;
  check(sprout_chandle_live() == expect_live, "growth: live follows the swap-removes");
  garbage_refs(3000);
  churn();
  for (int i = 0; i < N; i++) {
    if (freed[i]) {
      check(get_tag(hs[i], KA) == 1, "growth: a freed handle is stale");
    } else {
      long long v = get_val(hs[i], KA);
      check(get_tag(hs[i], KA) == 0 && ref_read(v) == 1000 + i, "growth: a live value is intact");
    }
  }
  /* New handles after the frees reuse slots; the old ones stay stale. */
  long long extra[40];
  for (int i = 0; i < 40; i++) extra[i] = sprout_chandle_new(ref_new(5000 + i), KB);
  churn();
  for (int i = 0; i < 40; i++)
    check(ref_read(get_val(extra[i], KB)) == 5000 + i, "growth: a reused slot holds its value");
  for (int i = 0; i < N; i++)
    if (freed[i]) check(get_tag(hs[i], KA) == 1, "growth: an old handle stays stale after reuse");
  for (int i = 0; i < 40; i++) check(sprout_chandle_free(extra[i], KB) == 0, "growth: free extra");
  for (int i = 0; i < N; i++) if (!freed[i]) check(sprout_chandle_free(hs[i], KA) == 0, "growth: free");
  check(sprout_chandle_live() == 0, "growth: live is 0");
  return g_failed;
}

static int reuse(void) {
  long long h1 = sprout_chandle_new(1, KA);
  check(sprout_chandle_free(h1, KA) == 0, "reuse: free");
  long long h2 = sprout_chandle_new(2, KA);
  check(h2 != h1, "reuse: a reused slot gets a new generation");
  check(get_tag(h1, KA) == 1, "reuse: the old handle is stale");
  check(get_tag(h2, KA) == 0 && get_val(h2, KA) == 2, "reuse: the new handle is live");
  check(sprout_chandle_free(h2, KA) == 0, "reuse: free again");
  return g_failed;
}

typedef int (*Phase)(void);
static const struct { const char* name; Phase fn; } k_phases[] = {
  {"round_trip", round_trip}, {"word_zero", word_zero}, {"heap_roots", heap_roots},
  {"wrong_key", wrong_key},   {"stale", stale},         {"other_kind", other_kind},
  {"growth", growth},         {"reuse", reuse},
};

int main(int argc, char** argv) {
  int gencheck = argc > 1 && strcmp(argv[1], "gencheck") == 0;
  setenv("SPROUT_GC_LINEAGE", "0", 1);
  unsetenv("SPROUT_GC_MINOR");
  if (gencheck) setenv("SPROUT_GC_GENCHECK", "1", 1);
  else unsetenv("SPROUT_GC_GENCHECK");
  sprout_set_argv(argc, argv);
  /* __chan_recv builds a `Recv`; the compiled program registers these, this harness does. */
  sprout_register_ctor(23, "stdlib.chan.Got", 1, "i");
  sprout_register_ctor(24, "stdlib.chan.Closed", 0, "");
  for (size_t i = 0; i < sizeof k_phases / sizeof k_phases[0]; i++) {
    if (k_phases[i].fn() || g_failed) {
      fprintf(stderr, "phase %s failed\n", k_phases[i].name);
      return 1;
    }
    if (sprout_chandle_live() != 0) {
      fprintf(stderr, "phase %s leaked a value handle\n", k_phases[i].name);
      return 1;
    }
  }
  printf("value-handles\n");
  return 0;
}
