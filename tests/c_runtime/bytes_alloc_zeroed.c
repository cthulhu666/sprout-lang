/* bytes_alloc_zeroed (docs/foreign-memory-v0.md §4.4), driven directly. Each case runs in its own
 * process; "negative" expects the runtime error and exit status 1.
 *
 *   negative — n < 0 fails.
 *   empty    — n == 0 is a fresh owner for every call, with NULL data.
 *   charged  — the payload is added to g_gc_alloc_bytes and the debug allocation counters.
 *   zeroed   — every byte reads 0, also after the memory was dirtied and freed.
 *   layout   — `data` is at offset 8 of a BytesVal, where the lend and bytes_get read it.
 *
 * The runtime is included so the cases reach its statics. */
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

#include "../../runtime/sprout_runtime.c"
#include "runtime_case.h"

static const BytesVal* as_bytes(long long w) { return (const BytesVal*)(uintptr_t)w; }

static int negative(void) {
  bytes_alloc_zeroed(-1);
  return 0;
}

static int empty(void) {
  long long a = bytes_alloc_zeroed(0);
  long long b = bytes_alloc_zeroed(0);
  check(a != 0 && b != 0, "an empty owner is a heap object");
  check(a != b, "each call is a fresh owner");
  check(as_bytes(a)->len == 0 && as_bytes(a)->data == NULL, "no data and no length");
  check(sprout_hdr_kind(sprout_hdr_of((void*)(uintptr_t)a)) == SPROUT_HEAP_BYTES, "it is a Bytes block");
  return g_failed;
}

static int charged(void) {
  g_gc_budget_bytes = 0;  /* no collection between the readings */
  g_debug_alloc_enabled = 1;
  /* The owner's slot is charged by the allocator; an empty owner measures exactly that. */
  long long before = g_gc_alloc_bytes;
  long long count_before = g_debug_alloc_bytes;
  bytes_alloc_zeroed(0);
  long long slot = g_gc_alloc_bytes - before;
  check(g_debug_alloc_bytes - count_before == 1, "an empty owner counts once");

  before = g_gc_alloc_bytes;
  count_before = g_debug_alloc_bytes;
  long long off_before = g_debug_alloc_offarena_bytes;
  long long w = bytes_alloc_zeroed(4096);
  check(as_bytes(w)->len == 4096, "the length is n");
  check(g_gc_alloc_bytes - before == slot + 4096, "the payload is charged to the byte trigger");
  check(g_debug_alloc_bytes - count_before == 2, "the owner and the data count in the Bytes counter");
  check(g_debug_alloc_offarena_bytes - off_before == 4096, "the data counts as off-arena bytes");
  return g_failed;
}

static int zeroed(void) {
  g_gc_budget_bytes = 0;
  for (int round = 0; round < 4; round++) {
    long long w = bytes_alloc_zeroed(65536);
    const BytesVal* v = as_bytes(w);
    size_t nonzero = 0;
    for (size_t i = 0; i < v->len; i++) nonzero += v->data[i] != 0;
    check(v->len == 65536 && nonzero == 0, "every byte reads 0");
    memset(v->data, 0xA5, v->len);
    free(v->data);
    ((BytesVal*)(uintptr_t)w)->data = NULL;
    ((BytesVal*)(uintptr_t)w)->len = 0;
  }
  return g_failed;
}

static int layout(void) {
  check(offsetof(BytesVal, data) == 8, "data is at offset 8");
  check(offsetof(BytesVal, len) == 0, "len is at offset 0");
  return g_failed;
}

typedef struct { const char* name; int (*fn)(void); } Case;
static const Case k_cases[] = {
  { "negative", negative }, { "empty", empty }, { "charged", charged },
  { "zeroed", zeroed },     { "layout", layout },
};

int main(int argc, char** argv) {
  if (argc < 2) return 2;
  const Case* c = NULL;
  for (size_t i = 0; i < sizeof k_cases / sizeof k_cases[0]; i++)
    if (strcmp(argv[1], k_cases[i].name) == 0) c = &k_cases[i];
  if (!c) return 2;
  sprout_set_argv(argc, argv);
  if (c->fn() || g_failed) return 1;
  printf("bytes-alloc-zeroed-%s\n", c->name);
  return 0;
}
