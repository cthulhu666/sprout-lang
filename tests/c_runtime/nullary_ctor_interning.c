/* Nullary constructors are interned per tag, not per name.
 *
 * A zero-arity constructor has no fields, so two values carrying the same tag
 * are indistinguishable and nothing can mutate one. Sharing a single object per
 * tag is therefore observationally equivalent for EVERY nullary ctor — it was
 * never a property of `Nothing`, which is all sprout_make0's strcmp allowlist
 * ever covered. `Nil` terminates every list and was not on it. (`Bool` is NOT
 * among them: it lowers to a native i1 and constructs no object at all.)
 *
 *   intern   — two constructions of one tag return the SAME object, for a name
 *              that no allowlist could have known.
 *   distinct — interning is keyed on the tag, so two nullary ctors do not
 *              collide, and each reads back its own tag.
 *   arity    — a ctor WITH fields is never interned, by either route: built
 *              normally two constructions are separate objects, and reaching
 *              sprout_make0 with nfields==0 on an arity>0 meta must decline to
 *              intern rather than cache a short object under that tag.
 *   weak     — the cache is weak: the singleton is an ordinary managed object,
 *              and when a sweep reclaims it the cache slot must be cleared. If
 *              it is not, the next construction hands back freed memory.
 *
 * TAG 7, NOT TAG 0, IN case_weak, AND THAT IS THE WHOLE POINT. The sweep
 * writes no header into a dead slot; it only clears the slot's `occ` bits, so
 * the stale header stays until a new object reuses the slot. An earlier
 * version of this case registered tag 0 and asserted the readback was 0 — which
 * freed-slot garbage satisfies, so the whole file passed with the invalidation
 * deleted. A short CSTR reusing the slot reads 0 too (aux = strlen,
 * strlen >> 8 == 0). A dead slot nothing has touched still reads 7, so the
 * readback alone catches a stale cache only once the slot is reused or poisoned.
 * The case also asks sprout_heap_lookup whether the new singleton is a live slot: a
 * stale one is not, since the sweep cleared its slotmap bit, so the plain run catches it.
 *
 * Under SPROUT_GC_LINEAGE=1 the reclaimed slot is POISONED rather than reused,
 * and sprout_tag aborts on it — a discriminator that does not depend on what the
 * allocator hands back next. run.sh runs this case that way too.
 *
 * Every case also runs under SPROUT_GC_STRESS=1, which collects on every
 * allocation. That is why the identity cases hold their handles in ROOTED
 * slots: an unrooted handle is freed by that collection and the next allocation
 * reuses the address, making `a == b` true for entirely the wrong reason.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* Included, not linked, so case_weak can ask sprout_heap_lookup whether a slot is live. */
#include "../../runtime/sprout_runtime.c"

/* Rooted across every allocation below; see the header note. */
static long long g_a, g_b, g_c, g_d;

static void root_slots(void) {
  sprout_gc_push_i64_root(&g_a);
  sprout_gc_push_i64_root(&g_b);
  sprout_gc_push_i64_root(&g_c);
  sprout_gc_push_i64_root(&g_d);
}

/* Must actually cross the collector's budget, which is g_gc_base_bytes and stays there while the
 * live set is this small. Each int_to_string of fewer than 8 digits is one 16-byte slot, so twice
 * the base in slots is two budgets of churn. 200 — what this used to allocate — never collected at
 * all without SPROUT_GC_STRESS, so half the matrix exercised nothing. */
static void churn(void) {
  const long long n = g_gc_base_bytes / 8;
  for (long long i = 0; i < n; i++) (void)int_to_string(i % 1000000);
}

static int case_intern(void) {
  root_slots();
  sprout_register_ctor(0, "main.Spark", 0, "");
  g_a = sprout_alloc_obj(0, 0);
  g_b = sprout_alloc_obj(0, 0);
  if (g_a != g_b) {
    fprintf(stderr, "intern: nullary ctor allocated twice (%lld vs %lld)\n", g_a, g_b);
    return 1;
  }
  if (sprout_tag(g_a) != 0) {
    fprintf(stderr, "intern: tag readback %lld, expected 0\n", sprout_tag(g_a));
    return 1;
  }
  printf("nullary-ctor-interned\n");
  return 0;
}

static int case_distinct(void) {
  root_slots();
  sprout_register_ctor(0, "main.Red", 0, "");
  sprout_register_ctor(1, "main.Green", 0, "");
  g_a = sprout_alloc_obj(0, 0);
  g_b = sprout_alloc_obj(1, 0);
  if (g_a == g_b) {
    fprintf(stderr, "distinct: two nullary tags share one object\n");
    return 1;
  }
  if (sprout_tag(g_a) != 0 || sprout_tag(g_b) != 1) {
    fprintf(stderr, "distinct: tags read back as %lld / %lld, expected 0 / 1\n",
            sprout_tag(g_a), sprout_tag(g_b));
    return 1;
  }
  /* Re-entering each must still hit its own slot, not the most recent one. */
  g_c = sprout_alloc_obj(0, 0);
  g_d = sprout_alloc_obj(1, 0);
  if (g_c != g_a || g_d != g_b) {
    fprintf(stderr, "distinct: re-construction did not return the cached object\n");
    return 1;
  }
  printf("nullary-ctor-distinct\n");
  return 0;
}

static int case_arity(void) {
  root_slots();
  sprout_register_ctor(0, "main.Pair", 2, "ii");

  /* The normal route. Fields are written immediately, as codegen does:
   * sprout_alloc_obj returns UNINITIALIZED payload words under a header that
   * already advertises them, so rooting the handle across another allocation
   * with them unwritten hands the marker two garbage words to trace. */
  g_a = sprout_alloc_obj(0, 2);
  ((long long*)(uintptr_t)g_a)[0] = 0;
  ((long long*)(uintptr_t)g_a)[1] = 0;
  g_b = sprout_alloc_obj(0, 2);
  ((long long*)(uintptr_t)g_b)[0] = 0;
  ((long long*)(uintptr_t)g_b)[1] = 0;
  if (g_a == g_b) {
    fprintf(stderr, "arity: a ctor with fields was interned; writes would alias\n");
    return 1;
  }

  /* The route that actually reaches sprout_make0's `meta->arity == 0` guard:
   * nfields==0 on a meta whose arity is 2. Interning here would cache a
   * zero-field object under a tag whose readers expect two. */
  g_c = sprout_alloc_obj(0, 0);
  g_d = sprout_alloc_obj(0, 0);
  if (g_c == g_d) {
    fprintf(stderr, "arity: sprout_make0 interned a tag whose meta arity is 2\n");
    return 1;
  }
  printf("nullary-ctor-arity-respected\n");
  return 0;
}

/* The singleton just built, after a collection that reclaimed the previous one. */
static int weak_check(const char* phase) {
  /* A stale cache returns the dead slot: its slotmap bit is clear, so it is no live object, even
   * while its header still reads 7. */
  if (sprout_heap_lookup((void*)(uintptr_t)g_a) == NULL) {
    fprintf(stderr, "weak (%s): the singleton is not a live slot after collection — "
                    "the cache was not cleared when it was swept\n", phase);
    return 1;
  }
  /* A reused slot reads back as another tag, a poisoned one aborts (SPROUT_GC_LINEAGE=1). */
  if (sprout_tag(g_a) != 7) {
    fprintf(stderr, "weak (%s): tag readback %lld after collection, expected 7 — "
                    "the cache was not cleared when the singleton was swept\n",
            phase, sprout_tag(g_a));
    return 1;
  }
  return 0;
}

static int case_weak(void) {
  root_slots();
  sprout_register_ctor(7, "main.Ember", 0, "");
  (void)sprout_alloc_obj(7, 0);   /* caches the singleton, then drops every reference */
  churn();                        /* the sweep reclaims it and must clear the cache */
  g_a = sprout_alloc_obj(7, 0);
  if (weak_check("churn")) return 1;
  /* The same, with nothing allocated between the sweep and the next construction, so a stale
   * cache points at a dead slot nothing has reused. */
  g_a = 0;
  (void)sprout_alloc_obj(7, 0);
  sprout_gc_collect_with_reason("atexit");   /* a major */
  g_a = sprout_alloc_obj(7, 0);
  if (weak_check("untouched slot")) return 1;
  printf("nullary-ctor-weak-cache\n");
  return 0;
}

int main(int argc, char** argv) {
  const char* sel = (argc > 1) ? argv[1] : "intern";
  if (strcmp(sel, "intern") == 0) return case_intern();
  if (strcmp(sel, "distinct") == 0) return case_distinct();
  if (strcmp(sel, "arity") == 0) return case_arity();
  if (strcmp(sel, "weak") == 0) return case_weak();
  fprintf(stderr, "unknown selector: %s\n", sel);
  return 2;
}
