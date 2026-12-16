/* A Builder allocated into a reused slot starts with no chunk table.
 *
 * sprout_alloc_builder_val lists the new Builder on its region's buffer list before the caller
 * attaches the table (sprout_builder_set_chunks).  If `chunks` still held the dead occupant's
 * pointer, a failure between the two steps would let the exit collection free it twice.
 *
 *   zeroed_on_reuse — NB Builders with chunk tables die in one collection; the same number is
 *                     allocated again.  At least one lands on a dead Builder's slot, and every
 *                     new Builder reads chunks == NULL and count == 0 before set_chunks.
 */
#include <stdio.h>
#include <stdlib.h>

#define SPROUT_GC_TRACE_HOOKS_EXTERNAL
#include "../../runtime/sprout_runtime.c"
#include "runtime_case.h"

void sprout_gc_trace_alloc(void* payload) { (void)payload; }
void sprout_gc_trace_free(void* payload) { (void)payload; }

enum { NB = 64, CHUNKS = 4 };

static int zeroed_on_reuse(void) {
  uintptr_t dead[NB];
  for (int i = 0; i < NB; i++) {
    BuilderVal* b = sprout_alloc_builder_val(CHUNKS * sizeof(BytesVal*), "builder_slot_zeroed: out of memory");
    b->len = 0;
    sprout_builder_set_chunks(b, sprout_alloc_builder_chunks(CHUNKS, "builder_slot_zeroed: out of memory"), CHUNKS);
    dead[i] = (uintptr_t)b;
  }
  sprout_gc_collect_with_reason("atexit");
  g_gc_budget_bytes = 0;

  int reused = 0;
  for (int i = 0; i < NB; i++) {
    BuilderVal* b = sprout_alloc_builder_val(CHUNKS * sizeof(BytesVal*), "builder_slot_zeroed: out of memory");
    for (int k = 0; k < NB; k++) if (dead[k] == (uintptr_t)b) reused = 1;
    check(b->chunks == NULL, "a new Builder has no chunk table before set_chunks");
    check(b->count == 0, "a new Builder has no chunks before set_chunks");
  }
  check(reused, "a new Builder landed on a dead Builder's slot");
  return g_failed;
}

int main(int argc, char** argv) {
  if (argc < 2 || strcmp(argv[1], "zeroed_on_reuse") != 0) return 2;
  unsetenv("SPROUT_GC_STRESS");
  unsetenv("SPROUT_GC_MINOR");
  sprout_set_argv(argc, argv);  /* reads the switches, as a compiled program's main does */
  g_gc_budget_bytes = 0;        /* only an explicit collection collects */
  if (zeroed_on_reuse() || g_failed) return 1;
  printf("builder-slot-zeroed-zeroed_on_reuse\n");
  return 0;
}
