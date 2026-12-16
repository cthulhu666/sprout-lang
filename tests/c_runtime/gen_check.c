/* Minor collections and the GENCHECK verifier (docs/gc-generational-v0.md §14.4, §14.5), driven
 * directly with the mode on (the default) and SPROUT_GC_GENCHECK=1.
 *
 * An object is made old the real way: rooted across collections until it has survived
 * g_gen.promote_age of them (the first is a major). The runtime is included so the cases reach the static
 * remembered set and the collector entry. Nothing here is rooted except `g_old`, a permanent root.
 *
 *   missing_barrier — a young Ref is stored into the old one with NO barrier and has no other
 *                     root. The next minor would free it while reachable: GENCHECK must abort,
 *                     naming the owner. The caller checks for the abort and its message.
 *   barrier         — the same store through ref_write: no abort, the young Ref survives, is
 *                     promoted, and the remembered set is empty again.
 *   minor_keeps_old — a minor does not free an unrooted old object; a major does.
 *   no_check        — the unbarriered store without GENCHECK is not detected: the verifier is
 *                     what turns the missing barrier into an abort, not the minor itself.
 *   bad_every_off   — SPROUT_GC_MAJOR_EVERY=abc with SPROUT_GC_MINOR=0: the mode is off, the bad
 *                     value is never read, and the collection runs.
 *   bad_every_on    — the same value with SPROUT_GC_MINOR=1 aborts at startup, in
 *                     sprout_set_argv, before any collection.
 *   bad_every_late  — the same, where the program's only collection is the atexit one: the abort
 *                     must come before the program prints anything.
 *   default_on      — SPROUT_GC_MINOR unset turns the mode on, so a rooted survivor of a
 *                     collection is old; empty_on, the same when it is empty.
 *   bad_minor       — SPROUT_GC_MINOR=yes aborts at startup, in sprout_set_argv.
 *   major_every     — SPROUT_GC_MAJOR_EVERY=3: a major follows every three minors.
 *   promoted_rule   — the next collection is a major because the bytes promoted since the last
 *                     major passed B and the base: the prediction, the chain readable after the
 *                     major, the old Ref old. Colour persists and the Ref stays remembered.
 *
 * `k_cases` lists every case with its environment; main sets it before sprout_set_argv. */
#include <stdio.h>
#include <stdlib.h>

#include "../../runtime/sprout_runtime.c"
#include "runtime_case.h"

static void* g_old;  /* permanent root: the old Ref */

static void collect(void) { sprout_gc_collect_with_reason("threshold"); }

/* Root a fresh Ref, collect until it is old (the first collection is a major), and return it. */
static long long make_old_ref(void) {
  long long r = ref_new(0);
  g_old = (void*)(uintptr_t)r;
  register_root_slot(&g_old, SPROUT_ROOT_PTR, 0);
  age_to_old(r, collect);
  check(is_old(r), "a rooted survivor is old after promote_age collections");
  check(g_gen.n_major >= 1, "the first collection is a major");
  return (long long)(uintptr_t)g_old;
}

static int missing_barrier(void) {
  long long r = make_old_ref();
  long long y = ref_new(7);
  ((RefVal*)(uintptr_t)r)->value = y;  /* the bug: no sprout_gc_write_barrier */
  collect();                           /* a minor: GENCHECK aborts here */
  fprintf(stderr, "missing_barrier: no abort\n");
  return 1;
}

static int barrier(void) {
  long long r = make_old_ref();
  long long y = ref_new(7);
  ref_write(r, y);
  check(is_remembered(r) && g_gen.remembered.len == 1, "the barrier remembers the old Ref");
  long long minors = g_gen.n_minor;
  collect();
  check(g_gen.n_minor == minors + 1, "the next collection is a minor");
  long long got = ref_read(r);
  check(got == y, "the old Ref still holds the young one");
  check(sprout_heap_lookup((void*)(uintptr_t)y) != NULL, "the young Ref survived");
  age_to_old(y, collect);
  check(is_old(y), "the young Ref is old after promote_age collections");
  check(g_gen.remembered.len == 0 && !is_remembered(r),
        "the set is empty once the young Ref is promoted");
  check(ref_read(y) == 7, "the young Ref still reads back");
  /* Churn: many minors keep the structure intact. */
  for (int i = 0; i < 50; i++) {
    long long z = ref_new(i);
    ref_write(y, z);
    collect();
    check(ref_read(ref_read(y)) == i, "a store into an old Ref survives each minor");
  }
  return g_failed;
}

static int minor_keeps_old(void) {
  long long r = make_old_ref();
  g_old = NULL;
  long long minors = g_gen.n_minor, majors = g_gen.n_major;
  collect();
  check(g_gen.n_minor == minors + 1, "the next collection is a minor");
  check(sprout_heap_lookup((void*)(uintptr_t)r) != NULL, "a minor keeps an unrooted old object");
  sprout_gc_collect_with_reason("atexit");
  check(g_gen.n_major == majors + 1, "a non-threshold reason forces a major");
  check(sprout_heap_lookup((void*)(uintptr_t)r) == NULL, "a major frees it");
  return g_failed;
}

static int major_every(void) {
  make_old_ref();                      /* the major and the minors that promote the Ref */
  for (int i = 0; i < 10 && g_gen.n_major == 1; i++) collect();
  check(g_gen.n_major == 2 && g_gen.n_minor == 3, "three minors follow a major, then a major");
  return g_failed;
}

/* A minor after which the bytes promoted since the last major exceed B at that major and the base
 * is followed by a major, which here frees none of them and starts a streak. 1,000 Refs are
 * 16,000 bytes against a base of 4,096; they are promoted by the third collection after they are
 * made (K = 3), and young survivors count for nothing. */
static int promoted_rule(void) {
  long long r = make_old_ref();
  g_gc_base_bytes = 4096;
  const long long n = 1000;
  long long head = ref_new(0);
  long long tail = head;
  for (long long i = 1; i < n; i++) {
    long long next = ref_new(i);
    ref_write(tail, next);
    tail = next;
  }
  ref_write(r, head);
  long long minors = g_gen.n_minor, majors = g_gen.n_major;
  collect();
  check(g_gen.n_minor == minors + 1 && g_gen.n_major == majors, "the next collection is a minor");
  check(g_gen.next_major == 0, "a young chain does not make a major next");
  /* No sweep clears colour: r stays old, the chain is young (age 1), and r, which points
     at it, stays remembered until the chain is promoted. */
  check(is_old(r) && !is_old(head) && !is_old(tail), "colour persists: r is old, the chain young");
  check(is_remembered(r) && g_gen.remembered.len == 1, "r stays remembered while its child is young");
  collect();
  collect();                           /* the chain reaches age 3: promoted */
  check(g_gen.promoted_bytes >= n * sprout_slot_charge(sizeof(RefVal)), "the chain's bytes are promoted");
  check(g_gen.next_major == 1, "a major is next");
  const long long promoted = g_gen.promoted_bytes;
  collect();
  check(g_gen.n_major == majors + 1 && g_gen.n_minor == minors + 3, "the collection after it is a major");
  check(g_gen.last_bad == 1 && g_gen.streak_bytes == promoted, "it freed none: bad, the streak is their bytes");
  check(g_gen.next_major == 0, "so another major waits for that many more");
  long long cur = ref_read(r);
  long long len = 0;
  while (cur != 0 && sprout_heap_lookup((void*)(uintptr_t)cur) != NULL) { len++; cur = ref_read(cur); }
  check(len == n, "the whole chain is readable after the major");
  check(is_old(r), "the old Ref is old after the major");
  return g_failed;
}

static int bad_every_off(void) {
  ref_new(0);
  collect();
  check(g_gen.on == 0, "SPROUT_GC_MINOR=0 leaves the mode off");
  return g_failed;
}

static int default_on(void) {
  long long r = make_old_ref();  /* survivors are old only with the mode on */
  check(g_gen.on == 1, "SPROUT_GC_MINOR unset turns the mode on");
  check(is_old(r), "a rooted survivor stays old, so the mode is live");
  return g_failed;
}

static int empty_on(void) {
  check(g_gen.on == 1, "SPROUT_GC_MINOR empty turns the mode on");
  return g_failed;
}

static int bad_minor(void) {
  /* Not reached: sprout_set_argv aborts on the bad SPROUT_GC_MINOR. */
  fprintf(stderr, "bad_minor: no abort\n");
  return 1;
}

static int bad_every_on(void) {
  /* Not reached: sprout_set_argv aborts on the bad SPROUT_GC_MAJOR_EVERY. */
  fprintf(stderr, "bad_every_on: no abort\n");
  return 1;
}

static int bad_every_late(void) {
  ref_new(0);
  printf("after-alloc\n");
  fflush(stdout);
  return 0;  /* the atexit collection is the first one */
}

/* The unbarriered store without GENCHECK is not detected: missing_barrier returns 1 because
 * nothing aborted, which is the point. */
static int no_check(void) {
  (void)missing_barrier();
  return 0;
}

typedef struct {
  const char* name;
  int (*fn)(void);
  const char* minor;        /* SPROUT_GC_MINOR, or NULL to leave it unset */
  int gencheck;             /* set SPROUT_GC_GENCHECK=1 */
  const char* major_every;  /* SPROUT_GC_MAJOR_EVERY, or NULL to leave it unset */
} GenCase;

static const GenCase k_cases[] = {
  { "missing_barrier", missing_barrier, "1", 1, NULL },
  { "barrier",         barrier,         "1", 1, NULL },
  { "minor_keeps_old", minor_keeps_old, "1", 1, NULL },
  { "major_every",     major_every,     "1", 1, "3" },
  { "promoted_rule",   promoted_rule,   "1", 1, NULL },
  { "no_check",        no_check,        "1", 0, NULL },
  { "bad_every_off",   bad_every_off,   "0", 1, "abc" },
  { "bad_every_on",    bad_every_on,    "1", 1, "abc" },
  { "bad_every_late",  bad_every_late,  "1", 1, "abc" },
  { "default_on",      default_on,      NULL, 0, NULL },
  { "empty_on",        empty_on,        "", 0, NULL },
  { "bad_minor",       bad_minor,       "yes", 0, NULL },
};

int main(int argc, char** argv) {
  if (argc < 2) return 2;
  const GenCase* c = NULL;
  for (size_t i = 0; i < sizeof k_cases / sizeof k_cases[0]; i++)
    if (strcmp(argv[1], k_cases[i].name) == 0) c = &k_cases[i];
  if (!c) return 2;
  setenv("SPROUT_GC_LINEAGE", "0", 1);
  if (c->minor) setenv("SPROUT_GC_MINOR", c->minor, 1);
  else unsetenv("SPROUT_GC_MINOR");
  if (c->gencheck) setenv("SPROUT_GC_GENCHECK", "1", 1);
  else unsetenv("SPROUT_GC_GENCHECK");
  if (c->major_every) setenv("SPROUT_GC_MAJOR_EVERY", c->major_every, 1);
  else unsetenv("SPROUT_GC_MAJOR_EVERY");
  sprout_set_argv(argc, argv);  /* reads the switches, as a compiled program's main does */
  if (c->fn() || g_failed) return 1;
  printf("gen-check-%s\n", c->name);
  return 0;
}
