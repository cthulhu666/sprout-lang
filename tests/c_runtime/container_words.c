/* The container builtins and GC internals hand Sprout well-formed pointer words
 * (docs/string-header-invariant-v0.md §7 step 3).
 *
 * Runs under SPROUT_GC_HDRCHECK=1, so every String that enters or leaves through the header-checked
 * paths is checked, and the sweep walk verifies slot sizes. The runtime is included, not linked, so
 * main can setenv before the first HDRCHECK query and the test can reach the static helpers.
 * argv[1] = "stress" also sets SPROUT_GC_STRESS=1: every allocation collects, so an input or an
 * element a function fails to root across its own allocations is freed and fails the byte check.
 * Vector elements are unrooted Strings (F): only the vector holds them.
 *
 * Covered: vector_empty, vector_append, vector_set, vector_concat, vec_make_filled,
 * vector_from_list;
 * sprout_alloc_closure, sprout_alloc_tuple_blob, ref_new;
 * sprout_heap_child_value_payload for every heap kind; the sweep (garbage is reclaimed, and
 * a lineage sweep records the corpse's backtrace in its payload).
 * Not covered: the size/arity aborts in sprout_alloc_closure and sprout_alloc_tuple_blob, the
 * null-payload and out-of-range aborts in sprout_heap_child_value_payload, and out-of-memory.
 */
#include <stdio.h>

#include "../../runtime/sprout_runtime.c"
#include "runtime_case.h"
#include "str_check.h"

enum { ERR = 1, OK = 2, JUST = 3, NOTHING = 4, CONS = 5, NIL = 6 };

static int is_vec(long long v, int n) {
  return v != 0 && sprout_hdr_kind(sprout_hdr_of((void*)(uintptr_t)v)) == SPROUT_HEAP_VECTOR &&
         vector_length(v) == n;
}

/* Element i of the vector is the String "e<i>". */
static int elem_is(long long v, int i) {
  char buf[16];
  snprintf(buf, sizeof buf, "e%d", i);
  long long got = vector_get(v, i);
  return sprout_tag(got) == JUST && is_str(sprout_field(got, 0), buf);
}

static long long E(int i) {
  char buf[16];
  snprintf(buf, sizeof buf, "e%d", i);
  return F(buf);
}

static void run_vectors(void) {
  check(is_vec(vector_empty(), 0), "vector_empty");

  /* Elements are unrooted Strings; once stored only the vector holds them. */
  SPROUT_HANDLE(h_v, vector_empty());
  for (int i = 0; i < 40; i++)
    SPROUT_HANDLE_SET(h_v, vector_append(sprout_handle_get(h_v), E(i)));
  long long v = sprout_handle_get(h_v);
  int ok = is_vec(v, 40);
  for (int i = 0; ok && i < 40; i++) ok = elem_is(v, i);
  check(ok, "vector_append");

  SPROUT_HANDLE(h_set, vector_set(v, 7, F("replaced")));
  long long s = sprout_handle_get(h_set);
  long long got = vector_get(s, 7);
  check(is_vec(s, 40) && sprout_tag(got) == JUST && is_str(sprout_field(got, 0), "replaced"),
        "vector_set replaces the element");
  check(elem_is(s, 6) && elem_is(s, 8) && elem_is(v, 7), "vector_set copies and leaves the source");
  check(is_vec(vector_set(v, 99, F("out of range")), 40) && elem_is(v, 39),
        "vector_set out of range keeps the vector");
  SPROUT_HANDLE(h_none, vector_empty());
  check(is_vec(vector_set(sprout_handle_get(h_none), 0, F("x")), 0), "vector_set on the empty vector");

  SPROUT_HANDLE(h_w, vector_empty());
  for (int i = 40; i < 90; i++)
    SPROUT_HANDLE_SET(h_w, vector_append(sprout_handle_get(h_w), E(i)));
  SPROUT_HANDLE(h_cat, vector_concat(v, sprout_handle_get(h_w)));
  long long c = sprout_handle_get(h_cat);
  ok = is_vec(c, 90);
  for (int i = 0; ok && i < 90; i++) ok = elem_is(c, i);
  check(ok, "vector_concat");
  check(is_vec(vector_concat(sprout_handle_get(h_none), sprout_handle_get(h_none)), 0),
        "vector_concat of two empty vectors");
  check(is_vec(vector_concat(c, sprout_handle_get(h_none)), 90) && elem_is(c, 89),
        "vector_concat with an empty vector");

  /* The fill value is an unrooted String. */
  SPROUT_HANDLE(h_fill, vec_make_filled(60, F("fill")));
  long long f = sprout_handle_get(h_fill);
  ok = is_vec(f, 60);
  for (int i = 0; ok && i < 60; i++) {
    long long g = vector_get(f, i);
    ok = sprout_tag(g) == JUST && is_str(sprout_field(g, 0), "fill");
  }
  check(ok, "vec_make_filled");
  check(is_vec(vec_make_filled(0, 0), 0), "vec_make_filled(0)");

  /* A list of unrooted Strings; once the vector exists nothing else holds them. */
  SPROUT_HANDLE(h_list, sprout_make0(NIL));
  for (int i = 49; i >= 0; i--) {
    SPROUT_HANDLE(h_e, E(i)); /* sprout_make2 does not root its arguments */
    SPROUT_HANDLE_SET(h_list,
                      sprout_make2(CONS, sprout_handle_get(h_e), sprout_handle_get(h_list)));
  }
  SPROUT_HANDLE(h_fl, vector_from_list(sprout_handle_get(h_list)));
  SPROUT_HANDLE_SET(h_list, 0);
  long long fl = sprout_handle_get(h_fl);
  ok = is_vec(fl, 50);
  for (int i = 0; ok && i < 50; i++) ok = elem_is(fl, i);
  check(ok, "vector_from_list");
  check(is_vec(vector_from_list(sprout_make0(NIL)), 0), "vector_from_list of Nil");
}

/* The words every heap kind exposes as GC children. */
static void run_child_values(void) {
  SPROUT_HANDLE(h_obj, sprout_make2(CONS, 11, 22));
  long long obj = sprout_handle_get(h_obj);
  check(sprout_heap_child_value_payload((void*)(uintptr_t)obj, 0) == 11 &&
        sprout_heap_child_value_payload((void*)(uintptr_t)obj, 1) == 22, "child values of an object");

  SPROUT_HANDLE(h_vec, vec_make_filled(3, 33));
  long long vec = sprout_handle_get(h_vec);
  check(sprout_heap_child_value_payload((void*)(uintptr_t)vec, 2) == 33, "child value of a vector");

  SPROUT_HANDLE(h_ref, ref_new(44));
  long long ref = sprout_handle_get(h_ref);
  check(sprout_hdr_kind(sprout_hdr_of((void*)(uintptr_t)ref)) == SPROUT_HEAP_REF,
        "ref_new returns a REF block");
  check(sprout_heap_child_value_payload((void*)(uintptr_t)ref, 0) == 44, "child value of a ref");

  /* A builder: its chunks are Bytes blocks. */
  SPROUT_HANDLE(h_b, bytes_builder_u32_be(0x01020304));
  void* b = (void*)(uintptr_t)sprout_handle_get(h_b);
  long long chunk = sprout_heap_child_value_payload(b, 0);
  check(chunk == sprout_ptr_word(((BuilderVal*)b)->chunks[0]) && chunk != 0 &&
        sprout_hdr_kind(sprout_hdr_of((void*)(uintptr_t)chunk)) == SPROUT_HEAP_BYTES,
        "child value of a builder is its Bytes chunk");

  /* A closure: slot 0 is the code pointer and is skipped. */
  SPROUT_HANDLE(h_cl, sprout_alloc_closure(3 * 8, 1));
  long long* cl = (long long*)(uintptr_t)sprout_handle_get(h_cl);
  cl[1] = 55; cl[2] = 66;
  check(sprout_heap_child_value_payload(cl, 0) == 55 && sprout_heap_child_value_payload(cl, 1) == 66,
        "child values of a closure");

  /* A tuple blob: raw words. */
  SPROUT_HANDLE(h_t, sprout_alloc_tuple_blob(2 * 8));
  long long* t = (long long*)(uintptr_t)sprout_handle_get(h_t);
  t[0] = 77; t[1] = 88;
  check(sprout_heap_child_value_payload(t, 0) == 77 && sprout_heap_child_value_payload(t, 1) == 88,
        "child values of a tuple");
}

static void run_blocks(void) {
  SPROUT_HANDLE(h_c, sprout_alloc_closure(4 * 8, 2));
  void* c = (void*)(uintptr_t)sprout_handle_get(h_c);
  uint64_t hc = sprout_hdr_of(c);
  check(sprout_hdr_kind(hc) == SPROUT_HEAP_CLOSURE && sprout_closure_ncaps(sprout_hdr_aux(hc)) == 3,
        "sprout_alloc_closure: a CLOSURE block with 3 captures");
  int zeroed = 1;
  for (int i = 0; i < 4; i++) zeroed = zeroed && ((long long*)c)[i] == 0;
  check(zeroed, "sprout_alloc_closure zero-fills the environment");

  SPROUT_HANDLE(h_c0, sprout_alloc_closure(0, 0));
  check(sprout_hdr_kind(sprout_hdr_of((void*)(uintptr_t)sprout_handle_get(h_c0))) == SPROUT_HEAP_CLOSURE,
        "sprout_alloc_closure of size 0");

  SPROUT_HANDLE(h_t, sprout_alloc_tuple_blob(5 * 8));
  uint64_t ht = sprout_hdr_of((void*)(uintptr_t)sprout_handle_get(h_t));
  check(sprout_hdr_kind(ht) == SPROUT_HEAP_TUPLE && sprout_hdr_aux(ht) == 5,
        "sprout_alloc_tuple_blob: a TUPLE block of 5 words");
}

/* Garbage is reclaimed; live data is kept. */
static void run_sweep(void) {
  sprout_gc_collect_with_reason("container_words");
  SPROUT_HANDLE(h_keep, vec_make_filled(4, 9));
  sprout_gc_collect_with_reason("container_words");
  long long base = g_managed_heap_count;
  for (int i = 0; i < 100; i++) (void)vector_empty();
  sprout_gc_collect_with_reason("container_words");
  check(g_managed_heap_count <= base, "the sweep reclaims unreachable vectors");
  check(is_vec(sprout_handle_get(h_keep), 4), "the sweep keeps a rooted vector");

  /* Under lineage a swept OBJ becomes a corpse whose payload holds the free backtrace. */
  g_gc_lineage = 1;
  long long* corpse = (long long*)(uintptr_t)sprout_make2(CONS, 1, 2);
  sprout_gc_collect_with_reason("container_words");
  g_gc_lineage = 0;
  check(sprout_hdr_kind(sprout_hdr_of(corpse)) == (SproutHeapKind)SPROUT_GC_POISON &&
        corpse[0] != 0 && corpse[1] > 0, "a lineage sweep stores the backtrace in the corpse");
}

int main(int argc, char** argv) {
  setenv("SPROUT_GC_HDRCHECK", "1", 1);
  setenv("SPROUT_GC_LINEAGE", "0", 1);
  if (argc == 2 && strcmp(argv[1], "stress") == 0) setenv("SPROUT_GC_STRESS", "1", 1);
  else if (argc != 1) return 99;
  sprout_register_ctor(ERR, "Err", 1, "p");
  sprout_register_ctor(OK, "Ok", 1, "p");
  sprout_register_ctor(JUST, "Just", 1, "p");
  sprout_register_ctor(NOTHING, "Nothing", 0, "");
  sprout_register_ctor(CONS, "Cons", 2, "pp");
  sprout_register_ctor(NIL, "Nil", 0, "");
  run_vectors();
  run_blocks();
  run_child_values();
  run_sweep();
  if (g_failed) return 1;
  printf("containers%s\n", argc == 2 ? "-stress" : "");
  return 0;
}
