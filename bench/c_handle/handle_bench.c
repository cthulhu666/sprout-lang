/* The C half of handle_bench.spr: an `sqlite3_exec`-shaped row loop and the clock. `bench_rows` calls
 * `cb(userdata, ncolumns, values, names)` n times through the pointer, as sqlite3_exec calls its
 * row callback, and returns microseconds. */
#include <stdlib.h>
#include <time.h>

typedef int (*row_cb)(void*, int, char**, char**);

long long bench_rows(const void* cb, void* userdata, long long n) {
  static char* values[2] = {"1", "x"};
  static char* names[2] = {"id", "name"};
  struct timespec t0, t1;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  long long bad = 0;
  for (long long i = 0; i < n; i++)
    if (((row_cb)cb)(userdata, 2, values, names) != 0) bad++;
  clock_gettime(CLOCK_MONOTONIC, &t1);
  if (bad) return -1;
  return (t1.tv_sec - t0.tv_sec) * 1000000LL + (t1.tv_nsec - t0.tv_nsec) / 1000;
}

void* bench_alloc_cell(void) { return calloc(1, 8); }

long long bench_cell(void* p) { return *(long long*)p; }
