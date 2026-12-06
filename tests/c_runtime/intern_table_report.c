/* Computed Strings do not grow the intern table.
 *
 * The intern table (sprout_str_intern) is a permanent malloc'd table outside
 * the arena, kept for env, argv and terminal tokens; `intern=` in the exit report
 * is the only account of it, since neither the allocation counters nor the live
 * census can see that memory.
 *
 * This probe covers `int_to_string` only: computed strings must not be interned.
 * It does not exercise Dict or Set, which are prelude trees whose keys are
 * ordinary heap strings, so it cannot fail for them. Each selector below must
 * leave the table where one string repeated leaves it:
 *
 *   distinct - KEYS computed strings must add no entries.
 *   repeated - the same string KEYS times: the baseline.
 *
 * run.sh reads the number from the exit REPORT rather than the counters, which
 * are static. That is the better assertion anyway: the report is the product, so
 * this covers its format alongside the arithmetic. No run asserts an absolute
 * value - the runtime interns during init, and only the difference between two
 * runs of this binary cancels that baseline.
 */
#include <stdio.h>
#include <string.h>

long long sprout_set_argv(int argc, char** argv);
long long int_to_string(long long value);
long long sprout_gc_push_i64_root(void* slot);
long long sprout_gc_pop_roots(long long count);

#define KEYS 2000

int main(int argc, char** argv) {
  sprout_set_argv(argc, argv);
  if (argc < 2) {
    fprintf(stderr, "usage: %s distinct|repeated\n", argv[0]);
    return 2;
  }
  int distinct = strcmp(argv[1], "distinct") == 0;
  if (!distinct && strcmp(argv[1], "repeated") != 0) {
    fprintf(stderr, "unknown selector '%s'\n", argv[1]);
    return 2;
  }

  /* Rooted for the whole loop: int_to_string allocates, so a collection can run
     while the previous string is only in a local. */
  long long key = 0;
  sprout_gc_push_i64_root(&key);

  for (long long i = 0; i < KEYS; i++) key = int_to_string(distinct ? i : 7);

  sprout_gc_pop_roots(1);
  printf("intern-probe-%s\n", argv[1]);
  return 0;
}
