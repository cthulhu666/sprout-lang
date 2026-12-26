/* A value slot whose generation is used up is retired (docs/c-handles-v0.md §5 H1a, §8): freed,
 * it is stale, and never reused. Reaching generation UINT32_MAX takes 2^32 frees of one slot, which
 * no Sprout program can do, so this case includes the scheduler and sets the slot's generation
 * directly. run.sh links the runtime and the poller around it.
 *
 * A value slot's liveness is its kind, and `handle_release` returns early for a retired slot
 * without touching it, so `sprout_chandle_free` must clear the kind itself; otherwise the slot
 * stays live at generation UINT32_MAX and a second get or free succeeds.
 */
/* The scheduler comes first: sprout_context.h sets feature-test macros that must precede every libc
 * header, or `ucontext_t` is laid out differently here than in libc and makecontext overruns it. */
#include "../../runtime/sprout_scheduler.c"

#include <stdio.h>
#include <stdlib.h>

long long      sprout_chandle_new(long long value, const void* key);
SproutUnboxed2 sprout_chandle_get(long long handle, const void* key);
long long      sprout_chandle_free(long long handle, const void* key);
long long      sprout_chandle_live(void);

static const char KEY = 'k';
#define K ((const void*)&KEY)

static int g_failed = 0;
static void check(int ok, const char* what) {
  if (!ok) { g_failed = 1; fprintf(stderr, "FAIL: %s\n", what); }
}

static long long get_tag(long long h) { return (long long)(uint64_t)sprout_chandle_get(h, K); }

int main(void) {
  long long h = sprout_chandle_new(0, K);   /* a word-0 value: liveness is not `ptr != NULL` */
  uint32_t idx = (uint32_t)((uint64_t)h & 0xffffffffu);
  g_handles[idx].gen = UINT32_MAX;          /* one free from retirement */
  long long last = handle_make(UINT32_MAX, idx);
  check(get_tag(last) == 0, "the last generation is live");
  check(sprout_chandle_live() == 1, "live is 1");
  check(sprout_chandle_free(last, K) == 0, "free at UINT32_MAX");
  check(sprout_chandle_live() == 0, "live is 0 after the retiring free");
  check(get_tag(last) == 1, "get on a retired slot is stale");
  check(sprout_chandle_free(last, K) == 1, "free on a retired slot is stale");
  check(sprout_chandle_live() == 0, "a stale free does not change live");
  /* The slot is never reused. */
  for (int i = 0; i < 200; i++) {
    long long n = sprout_chandle_new(i, K);
    check((uint32_t)((uint64_t)n & 0xffffffffu) != idx, "a retired slot is never reused");
    check(sprout_chandle_free(n, K) == 0, "free");
  }
  check(sprout_chandle_live() == 0, "live is 0 at the end");
  if (g_failed) return 1;
  printf("value-handles-retired\n");
  return 0;
}
