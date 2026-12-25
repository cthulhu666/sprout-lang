/* The C half of callback_bench.spr: a deterministic I32 array, `qsort` with either comparator, a loop that
 * calls a callback taking a `{ptr, size_t}` struct, and the clock. The C comparator is in this
 * translation unit but reached through qsort's function pointer, as the Sprout thunk is, so both paths
 * pay the same indirect call. */
#include <stdlib.h>
#include <time.h>

static int cmp_c(const void* a, const void* b) {
  int x = *(const int*)a, y = *(const int*)b;
  return (x > y) - (x < y);
}

static long long compares;
static int cmp_counting(const void* a, const void* b) {
  compares++;
  return cmp_c(a, b);
}

static void fill(int* p, long long n) {
  unsigned s = 2463534242u;
  for (long long i = 0; i < n; i++) {
    s ^= s << 13;
    s ^= s >> 17;
    s ^= s << 5;
    p[i] = (int)s;
  }
}

const void* bench_c_comparator(void) { return (const void*)cmp_c; }

/* Sorts n pseudo-random ints with `cmp`; returns microseconds, or -1 if the result is not sorted. */
long long bench_sort(const void* cmp, long long n) {
  int* p = malloc((size_t)n * sizeof(int));
  fill(p, n);
  struct timespec t0, t1;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  qsort(p, (size_t)n, sizeof(int), (int (*)(const void*, const void*))cmp);
  clock_gettime(CLOCK_MONOTONIC, &t1);
  long long ok = 1;
  for (long long i = 1; i < n; i++)
    if (p[i - 1] > p[i]) ok = 0;
  free(p);
  if (!ok) return -1;
  return (t1.tv_sec - t0.tv_sec) * 1000000LL + (t1.tv_nsec - t0.tv_nsec) / 1000;
}

/* How many times qsort calls the comparator on that input: the same for either path, since the
 * comparison results are the same. */
long long bench_count(long long n) {
  int* p = malloc((size_t)n * sizeof(int));
  fill(p, n);
  compares = 0;
  qsort(p, (size_t)n, sizeof(int), cmp_counting);
  free(p);
  return compares;
}

/* The struct callback: a `{ptr, size_t}` view by value (two registers on every supported ABI) and an
 * `int` result, called n times in a loop. The C function does the work the Sprout one does: it reads the
 * length and the first byte. Returns microseconds, or -1 if the sum is wrong. */
typedef struct { const unsigned char* data; size_t length; } view_t;
typedef int (*view_fn)(view_t);

static int view_c(view_t v) { return (int)v.length + (int)v.data[0]; }

const void* bench_c_view(void) { return (const void*)view_c; }

long long bench_view_calls(const void* cb, long long n) {
  static const unsigned char bytes[8] = {3, 1, 4, 1, 5, 9, 2, 6};
  view_fn f = (view_fn)cb;
  long long sum = 0;
  struct timespec t0, t1;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  for (long long i = 0; i < n; i++) {
    view_t v = {bytes, (size_t)(i & 7)};
    sum += f(v);
  }
  clock_gettime(CLOCK_MONOTONIC, &t1);
  long long want = 0;
  for (long long i = 0; i < n; i++) want += (i & 7) + 3;
  if (sum != want) return -1;
  return (t1.tv_sec - t0.tv_sec) * 1000000LL + (t1.tv_nsec - t0.tv_nsec) / 1000;
}
