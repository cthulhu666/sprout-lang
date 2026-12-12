/* Effect-handler frames and the per-task handler list (docs/effect-handlers-v0.md §7, §8), driven
 * directly through the five sprout_handler_* functions in sprout_scheduler.c.
 *
 * The runtime is included so the cases reach the static collector entry, the remembered set and
 * the header helpers. g_task0 is static in the scheduler, so a case reads the list head and the
 * masked frame through `state`, which masks a scratch frame and reads its two save slots.
 *
 * Frame layout, words of the closure payload (SYNC WITH the SPROUT_HANDLER_FRAME_* defines in
 * sprout_scheduler.c): 0 label, 1 next, 2 saved_head, 3 saved_masked, 4.. code pointers, then
 * captures. Each case is its own process, selected by argv[1]; the cases that must trap are
 * checked by run.sh for exit status and message.
 *
 *   order          push and pop keep the list in order, across two labels
 *   lookup         lookup finds the innermost frame of a label and leaves the list alone
 *   lookup_none    no frame of the label: traps naming it
 *   lookup_empty   an empty list: traps naming the label
 *   lookup_address a label with the same text at another address is a different label: traps
 *   pop_not_head   pop of a frame that is not the head: traps naming its label
 *   pop_empty      pop on an empty list: traps naming the label
 *   mask           mask and unmask restore head and masked exactly, two deep
 *   unmask_none    unmask with nothing masked: traps
 *   unmask_clears  unmask zeroes the frame's two save slots
 *   gc           frames, saved heads, the masked chain and a capture survive collections
 *   old_mask       mask writes into an old frame: remembered, and the young saved head survives
 *   old_push       push writes into an old frame: remembered, and the young next survives */
#include <stdio.h>
#include <stdlib.h>

#include "../../runtime/sprout_runtime.c"
#include "runtime_case.h"

enum { LABEL = 0, NEXT = 1, SAVED_HEAD = 2, SAVED_MASKED = 3, FIRST_OP = 4 };

static const char L_A[] = "Test.A";
static char L_A_COPY[] = "Test.A";  /* the same text, a different address */
static const char L_B[] = "Test.B";
static const char L_C[] = "Test.C";

static long long label(const char* s) { return (long long)(uintptr_t)s; }
static long long* words(long long f) { return (long long*)(uintptr_t)f; }
static long long word(long long f, int i) { return words(f)[i]; }

static long long op_code(long long x) { return x; }

/* Objects the test holds in C locals across later allocations. g_keep is a scan root, so under
 * SPROUT_GC_STRESS an allocation does not free them. A case that tests reachability from the
 * handler list calls unkeep_all after its setup, so only the list holds them. */
enum { KEEP_MAX = 32 };
static long long g_keep[KEEP_MAX];
static int g_nkeep = 0;

static long long keep(long long x) {
  if (g_nkeep == KEEP_MAX) { fprintf(stderr, "g_keep is full\n"); exit(2); }
  g_keep[g_nkeep++] = x;
  return x;
}

static void unkeep_all(void) {
  for (int i = 0; i < g_nkeep; i++) g_keep[i] = 0;
  g_nkeep = 0;
}

/* A frame for `l` with n_ops operation slots, each holding a code pointer, and n_caps capture
 * slots. The payload starts zeroed. The frame is kept. */
static long long frame(const char* l, int n_ops, int n_caps) {
  long long f = sprout_alloc_closure((FIRST_OP + n_ops + n_caps) * 8, 0);
  words(f)[LABEL] = label(l);
  for (int i = 0; i < n_ops; i++) words(f)[FIRST_OP + i] = (long long)(uintptr_t)&op_code;
  return keep(f);
}

/* A Ref holding v. The Ref is kept. */
static long long kept_ref(long long v) { return keep(ref_new(v)); }

/* The list head and the masked frame: mask a scratch frame, read what it saved, unmask. */
static void state(long long* head, long long* masked) {
  long long p = frame("Test.Probe", 0, 0);
  sprout_handler_mask(p);
  *head = word(p, SAVED_HEAD);
  *masked = word(p, SAVED_MASKED);
  sprout_handler_unmask();
  g_nkeep--;  /* the probe */
  g_keep[g_nkeep] = 0;
}

static int is(long long head, long long masked) {
  long long h, m;
  state(&h, &m);
  return h == head && m == masked;
}

static void collect(void) { sprout_gc_collect_with_reason("threshold"); }

static int order(void) {
  long long a1 = frame(L_A, 1, 0), b = frame(L_B, 1, 0), a2 = frame(L_A, 1, 0);
  check(is(0, 0), "an empty task has no handlers and nothing masked");
  check(sprout_handler_push(a1) == 0, "push returns 0");
  check(sprout_handler_push(b) == 0, "push returns 0 (second)");
  check(sprout_handler_push(a2) == 0, "push returns 0 (third)");
  check(is(a2, 0), "the last frame pushed is the head");
  check(word(a2, NEXT) == b && word(b, NEXT) == a1 && word(a1, NEXT) == 0, "next links the frames in order");
  check(sprout_handler_pop(a2) == 0, "pop returns 0");
  check(is(b, 0), "pop makes next the head");
  sprout_handler_pop(b);
  check(is(a1, 0), "pop makes next the head (second)");
  sprout_handler_pop(a1);
  check(is(0, 0), "the list is empty again");
  return g_failed;
}

static int lookup(void) {
  long long a1 = frame(L_A, 1, 0), b = frame(L_B, 1, 0), a2 = frame(L_A, 1, 0);
  sprout_handler_push(a1);
  sprout_handler_push(b);
  check(sprout_handler_lookup(label(L_A)) == a1, "lookup skips a frame of another label");
  sprout_handler_push(a2);
  check(sprout_handler_lookup(label(L_A)) == a2, "lookup returns the innermost frame of the label");
  check(sprout_handler_lookup(label(L_B)) == b, "lookup finds the other label past a frame of the first");
  check(is(a2, 0), "lookup leaves the list alone");
  sprout_handler_pop(a2);
  check(sprout_handler_lookup(label(L_A)) == a1, "after a pop the outer frame of the label is found");
  sprout_handler_pop(b);
  sprout_handler_pop(a1);
  return g_failed;
}

static int lookup_none(void) {
  long long a = frame(L_A, 1, 0);
  sprout_handler_push(a);
  sprout_handler_lookup(label(L_B));
  fprintf(stderr, "lookup_none: no trap\n");
  return 1;
}

static int lookup_empty(void) {
  sprout_handler_lookup(label(L_C));
  fprintf(stderr, "lookup_empty: no trap\n");
  return 1;
}

static int lookup_address(void) {
  long long a = frame(L_A, 1, 0);
  sprout_handler_push(a);
  sprout_handler_lookup(label(L_A_COPY));
  fprintf(stderr, "lookup_address: no trap\n");
  return 1;
}

static int pop_not_head(void) {
  long long f1 = frame(L_A, 0, 0), f2 = frame(L_B, 0, 0);
  sprout_handler_push(f1);
  sprout_handler_push(f2);
  sprout_handler_pop(f1);
  fprintf(stderr, "pop_not_head: no trap\n");
  return 1;
}

static int pop_empty(void) {
  long long f = frame(L_C, 0, 0);
  sprout_handler_pop(f);
  fprintf(stderr, "pop_empty: no trap\n");
  return 1;
}

static int mask(void) {
  long long f0 = frame(L_A, 1, 0), f1 = frame(L_B, 1, 0), g = frame(L_C, 1, 0);
  long long h = frame(L_C, 1, 0);

  /* A masked branch sees the frames outside its handle, not its own or those above it. */
  sprout_handler_push(f0);
  sprout_handler_push(f1);
  sprout_handler_push(g);
  check(sprout_handler_mask(f1) == 0, "mask returns 0");
  check(is(f0, f1), "mask: head is the frame's next, masked is the frame");
  check(word(f1, SAVED_HEAD) == g && word(f1, SAVED_MASKED) == 0, "mask saves the head and masked");
  check(sprout_handler_lookup(label(L_A)) == f0, "a masked branch finds a frame outside its handle");

  /* A handle inside the branch, masked in turn: two deep. */
  sprout_handler_push(h);
  check(is(h, f1), "a frame pushed inside the branch is the head");
  sprout_handler_mask(h);
  check(is(f0, h), "inner mask: head is the inner frame's next, masked is the inner frame");
  check(word(h, SAVED_HEAD) == h && word(h, SAVED_MASKED) == f1, "inner mask saves head and the outer masked");
  sprout_handler_unmask();
  check(is(h, f1), "inner unmask restores head and masked exactly");
  sprout_handler_pop(h);
  check(is(f0, f1), "the pop after it returns to the outer masked state");
  check(sprout_handler_unmask() == 0, "unmask returns 0");
  check(is(g, 0), "outer unmask restores head and masked exactly");
  sprout_handler_pop(g);
  sprout_handler_pop(f1);
  sprout_handler_pop(f0);
  check(is(0, 0), "everything is popped");
  return g_failed;
}

static int unmask_none(void) {
  sprout_handler_unmask();
  fprintf(stderr, "unmask_none: no trap\n");
  return 1;
}

static int unmask_clears(void) {
  long long f = frame(L_A, 1, 0), g = frame(L_B, 1, 0);
  sprout_handler_push(f);
  sprout_handler_push(g);
  sprout_handler_mask(g);  /* g saves head g, masked 0; head is f */
  sprout_handler_mask(f);  /* f saves head f, masked g; head is 0 */
  check(word(f, SAVED_HEAD) == f && word(f, SAVED_MASKED) == g, "mask fills the save slots");
  sprout_handler_unmask();
  check(word(f, SAVED_HEAD) == 0 && word(f, SAVED_MASKED) == 0, "unmask zeroes the frame's save slots");
  check(word(g, SAVED_HEAD) == g, "unmask leaves the other masked frame's slots alone");
  sprout_handler_unmask();
  check(word(g, SAVED_HEAD) == 0 && word(g, SAVED_MASKED) == 0, "the outer unmask zeroes its slots too");
  check(is(g, 0), "the list is restored");
  sprout_handler_pop(g);
  sprout_handler_pop(f);
  return g_failed;
}

static int gc(void) {
  /* a has a capture; the Ref it holds is reachable from nothing else. */
  long long a = frame(L_A, 2, 1), b = frame(L_B, 1, 0), d = frame(L_C, 1, 0);
  long long cap = kept_ref(42);
  long long junk = frame(L_A, 1, 0);  /* a control: unreachable, so a major frees it */
  long long e = frame(L_B, 1, 1), cap_e = kept_ref(7);
  words(a)[FIRST_OP + 2] = cap;
  words(e)[FIRST_OP + 1] = cap_e;
  /* a is masked alone, so b hangs from a.saved_head; d is masked next, so a hangs from d.saved_masked
   * and d from masked; e is the head, with nothing masked above it. Nothing else roots any of them. */
  sprout_handler_push(a);
  sprout_handler_push(b);
  sprout_handler_mask(a);
  sprout_handler_push(d);
  sprout_handler_mask(d);
  sprout_handler_push(e);
  unkeep_all();  /* from here the handler list is the only root */
  check(is(e, d), "the setup leaves e as the head and d masked");

  sprout_gc_collect_with_reason("atexit");  /* a major */
  check(sprout_heap_lookup((void*)(uintptr_t)junk) == NULL, "the control frame was freed: the collection ran");
  for (int i = 0; i < 6; i++) collect();    /* minors, and the age that promotes the survivors */
  check(sprout_heap_lookup((void*)(uintptr_t)a) != NULL, "a frame reachable from the saved masked chain survives");
  check(sprout_heap_lookup((void*)(uintptr_t)b) != NULL, "a frame reachable only from a saved head survives");
  check(sprout_heap_lookup((void*)(uintptr_t)d) != NULL, "the masked frame survives");
  check(sprout_heap_lookup((void*)(uintptr_t)e) != NULL && ref_read(cap_e) == 7,
        "the head frame and its capture survive");
  check(sprout_heap_lookup((void*)(uintptr_t)cap) != NULL, "a captured Ref survives");
  check(ref_read(cap) == 42 && word(a, FIRST_OP + 2) == cap, "the capture word and its contents are intact");
  check(word(a, FIRST_OP) == (long long)(uintptr_t)&op_code, "a code pointer word is untouched");
  check(word(a, LABEL) == label(L_A), "the label word is untouched");
  check(word(a, SAVED_HEAD) == b && word(d, SAVED_MASKED) == a, "the saved words are intact");

  sprout_handler_pop(e);
  sprout_handler_unmask();
  check(is(d, a), "unmask d: d is the head again, a masked");
  sprout_handler_pop(d);
  sprout_handler_unmask();
  check(is(b, 0), "unmask a: b is the head, nothing masked");
  sprout_handler_pop(b);
  sprout_handler_pop(a);
  check(is(0, 0), "everything is popped");
  return g_failed;
}

/* An old frame f is the head; its next stays 0. g is young. */
static long long old_frame(void) {
  long long f = frame(L_A, 1, 0);
  sprout_handler_push(f);
  unkeep_all();
  age_to_old(f, collect);
  check(is_old(f), "a frame rooted by the handler list becomes old");
  check(g_gen.remembered.len == 0, "nothing is remembered yet");
  return f;
}

static int old_mask(void) {
  long long f = old_frame();
  long long g = frame(L_B, 1, 0);
  sprout_handler_push(g);  /* g.next = f: a young frame pointing at an old one */
  check(!is_remembered(f), "pushing a frame above f does not write into f");
  sprout_handler_mask(f);  /* f.saved_head = g */
  unkeep_all();
  check(is_remembered(f) && g_gen.remembered.len == 1, "mask remembers the old frame it writes into");
  long long minors = g_gen.n_minor;
  collect();
  check(g_gen.n_minor == minors + 1, "the next collection is a minor");
  check(sprout_heap_lookup((void*)(uintptr_t)g) != NULL, "a young frame held only by an old frame's saved head survives");
  check(word(f, SAVED_HEAD) == g && word(g, NEXT) == f, "the links are intact");
  sprout_handler_unmask();
  check(is(g, 0), "unmask restores the head");
  sprout_handler_pop(g);
  sprout_handler_pop(f);
  return g_failed;
}

static int old_push(void) {
  long long f = old_frame();
  sprout_handler_pop(f);   /* f is off the list; it keeps its age */
  keep(f);
  long long g = frame(L_B, 1, 0);
  sprout_handler_push(g);
  check(!is_remembered(f), "nothing has written into f since it was popped");
  sprout_handler_push(f);  /* f.next = g: a store into an old frame */
  unkeep_all();
  check(is_remembered(f) && g_gen.remembered.len == 1, "push remembers the old frame it writes into");
  long long minors = g_gen.n_minor;
  collect();
  check(g_gen.n_minor == minors + 1, "the next collection is a minor");
  check(sprout_heap_lookup((void*)(uintptr_t)g) != NULL, "a young frame held only by an old frame's next survives");
  sprout_handler_pop(f);
  sprout_handler_pop(g);
  return g_failed;
}

typedef struct { const char* name; int (*fn)(void); } Case;

static const Case k_cases[] = {
  { "order", order },
  { "lookup", lookup },
  { "lookup_none", lookup_none },
  { "lookup_empty", lookup_empty },
  { "lookup_address", lookup_address },
  { "pop_not_head", pop_not_head },
  { "pop_empty", pop_empty },
  { "mask", mask },
  { "unmask_none", unmask_none },
  { "unmask_clears", unmask_clears },
  { "gc", gc },
  { "old_mask", old_mask },
  { "old_push", old_push },
};

int main(int argc, char** argv) {
  if (argc < 2) return 2;
  const Case* c = NULL;
  for (size_t i = 0; i < sizeof k_cases / sizeof k_cases[0]; i++)
    if (strcmp(argv[1], k_cases[i].name) == 0) c = &k_cases[i];
  if (!c) return 2;
  setenv("SPROUT_GC_LINEAGE", "0", 1);
  sprout_set_argv(argc, argv);  /* reads the GC switches, as a compiled program's main does */
  sprout_gc_register_scan_root(g_keep, sizeof g_keep);
  if (c->fn() || g_failed) return 1;
  printf("effect-frames-%s\n", c->name);
  return 0;
}
