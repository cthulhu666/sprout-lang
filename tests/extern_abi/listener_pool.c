/* C side of tests/extern_abi/listener_pool.spr: a pool of 4 pthreads that run `n` jobs between them and
 * call done(job, ctx) from the worker that ran each one (docs/c-listeners-v0.md §8). Worker t runs the
 * jobs t, t+4, t+8, ... in that order, so each calling thread's calls arrive in increasing job order. */
#include <pthread.h>

#define WORKERS 4

typedef void (*done_fn)(long long job, const void* ctx);

typedef struct {
  done_fn done;
  const void* ctx;
  long long n;
  int t;
} Worker;

static Worker g_workers[WORKERS];
static pthread_t g_threads[WORKERS];
static int g_started;

static void* run_worker(void* p) {
  Worker* w = (Worker*)p;
  for (long long job = w->t; job < w->n; job += WORKERS) w->done(job, w->ctx);
  return 0;
}

void pool_start(long long n, const void* done, const void* ctx) {
  for (int t = 0; t < WORKERS; t++) {
    g_workers[t].done = (done_fn)done;
    g_workers[t].ctx = ctx;
    g_workers[t].n = n;
    g_workers[t].t = t;
    pthread_create(&g_threads[t], 0, run_worker, &g_workers[t]);
  }
  g_started = 1;
}

void pool_join(void) {
  if (!g_started) return;
  for (int t = 0; t < WORKERS; t++) pthread_join(g_threads[t], 0);
  g_started = 0;
}
