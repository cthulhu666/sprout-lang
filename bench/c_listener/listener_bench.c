/* The C half of listener_bench.spr: a foreign thread that posts calls to a C listener, the clock, and the
 * sample buffers. Every function a Sprout call reaches takes and returns `long long`. */
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <time.h>

typedef void (*post_fn)(long long);

static long long mono_ns(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000000000LL + t.tv_nsec;
}

long long bench_now_ns(void) { return mono_ns(); }

/* --- post cost: one thread posts n calls, none drained meanwhile --- */

typedef struct {
  post_fn fn;
  long long n;
  long long gap_us;
  long long burst;
  long long ns;
} Job;

static Job g_job;
static pthread_t g_thread;

static void* post_loop(void* p) {
  Job* j = (Job*)p;
  long long t0 = mono_ns();
  for (long long i = 0; i < j->n; i++) j->fn(i);
  j->ns = mono_ns() - t0;
  return 0;
}

void bench_post_start(const void* fn, long long n) {
  g_job.fn = (post_fn)fn;
  g_job.n = n;
  pthread_create(&g_thread, 0, post_loop, &g_job);
}

long long bench_join(void) {
  pthread_join(g_thread, 0);
  return g_job.ns;
}

/* --- latency: one call every gap_us carrying its post time; f reports the time it ran --- */

static long long* g_lat;
static atomic_llong g_lat_n;

static void* latency_loop(void* p) {
  Job* j = (Job*)p;
  for (long long i = 0; i < j->n; i++) {
    struct timespec gap = {j->gap_us / 1000000, (j->gap_us % 1000000) * 1000};
    nanosleep(&gap, 0);
    j->fn(mono_ns());
  }
  return 0;
}

void bench_latency_start(const void* fn, long long n, long long gap_us) {
  g_lat = malloc((size_t)n * sizeof(long long));
  atomic_store(&g_lat_n, 0);
  g_job.fn = (post_fn)fn;
  g_job.n = n;
  g_job.gap_us = gap_us;
  pthread_create(&g_thread, 0, latency_loop, &g_job);
}

void bench_record(long long posted_ns) {
  long long i = atomic_load(&g_lat_n);
  g_lat[i] = mono_ns() - posted_ns;
  atomic_store(&g_lat_n, i + 1);
}

long long bench_recorded(void) { return atomic_load(&g_lat_n); }

static int cmp_ll(const void* a, const void* b) {
  long long x = *(const long long*)a, y = *(const long long*)b;
  return (x > y) - (x < y);
}

/* Sorts the samples and returns the percentile `pct` (0..100) in ns; joins the poster on the first ask. */
long long bench_percentile(long long pct) {
  static int sorted;
  long long n = atomic_load(&g_lat_n);
  if (!sorted) {
    pthread_join(g_thread, 0);
    qsort(g_lat, (size_t)n, sizeof(long long), cmp_ll);
    sorted = 1;
  }
  long long k = (n * pct + 99) / 100 - 1;
  if (k < 0) k = 0;
  return g_lat[k];
}

/* --- throughput: bursts of `burst` calls, each waited for before the next, so the consumer's entry
 * cost is paid once per burst --- */

static atomic_llong g_acked;

void bench_ack(void) { atomic_fetch_add(&g_acked, 1); }
long long bench_acked(void) { return atomic_load(&g_acked); }

static void* burst_loop(void* p) {
  Job* j = (Job*)p;
  long long posted = 0;
  while (posted < j->n) {
    long long b = j->n - posted < j->burst ? j->n - posted : j->burst;
    for (long long i = 0; i < b; i++) j->fn(posted + i);
    posted += b;
    while (atomic_load(&g_acked) < posted) {}
  }
  return 0;
}

void bench_burst_start(const void* fn, long long n, long long burst) {
  atomic_store(&g_acked, 0);
  g_job.fn = (post_fn)fn;
  g_job.n = n;
  g_job.burst = burst;
  pthread_create(&g_thread, 0, burst_loop, &g_job);
}

void bench_burst_join(void) { pthread_join(g_thread, 0); }
