/* C side of tests/extern_abi/listener_behaviour.spr (docs/c-listeners-v0.md §8): calls a listener's
 * function pointer from the calling thread, from a thread that waits first, and from a thread that
 * posts steadily; and keeps a pointer to call again later. */
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>

typedef void (*job_fn)(long long job, const void* ctx);
typedef void (*job1_fn)(long long job);

/* The runtime thread, inside a foreign call. */
void call_direct(const void* fn, long long job, const void* ctx) { ((job_fn)fn)(job, ctx); }
void call_direct1(const void* fn, long long job) { ((job1_fn)fn)(job); }

static const void* g_fn;
static const void* g_ctx;
void remember(const void* fn, const void* ctx) {
  g_fn = fn;
  g_ctx = ctx;
}
void recall(long long job) { ((job_fn)g_fn)(job, g_ctx); }
void recall1(long long job) { ((job1_fn)g_fn)(job); }

/* One call from a new thread after `delay_ms`. */
typedef struct {
  job_fn fn;
  const void* ctx;
  long long job;
  long long delay_ms;
} Later;
static Later g_later;
static pthread_t g_later_thread;
static int g_later_on;
static atomic_int g_later_done;

static void* run_later(void* p) {
  Later* a = (Later*)p;
  usleep((useconds_t)(a->delay_ms * 1000));
  a->fn(a->job, a->ctx);
  atomic_store(&g_later_done, 1);
  return 0;
}

void post_later(const void* fn, const void* ctx, long long job, long long delay_ms) {
  g_later.fn = (job_fn)fn;
  g_later.ctx = ctx;
  g_later.job = job;
  g_later.delay_ms = delay_ms;
  atomic_store(&g_later_done, 0);
  g_later_on = pthread_create(&g_later_thread, 0, run_later, &g_later) == 0;
}

/* 1 once the thread of the last `post_later` has made its call. */
long long later_done(void) { return atomic_load(&g_later_done); }

/* Jobs 0..count-1 from a new thread, one every `gap_us` microseconds. */
typedef struct {
  job_fn fn;
  const void* ctx;
  long long count;
  long long gap_us;
} Steady;
static Steady g_steady;
static pthread_t g_steady_thread;
static int g_steady_on;

static void* run_steady(void* p) {
  Steady* a = (Steady*)p;
  for (long long job = 0; job < a->count; job++) {
    a->fn(job, a->ctx);
    usleep((useconds_t)a->gap_us);
  }
  return 0;
}

void post_steady(const void* fn, const void* ctx, long long count, long long gap_us) {
  g_steady.fn = (job_fn)fn;
  g_steady.ctx = ctx;
  g_steady.count = count;
  g_steady.gap_us = gap_us;
  g_steady_on = pthread_create(&g_steady_thread, 0, run_steady, &g_steady) == 0;
}

void threads_join(void) {
  if (g_later_on) pthread_join(g_later_thread, 0);
  if (g_steady_on) pthread_join(g_steady_thread, 0);
  g_later_on = g_steady_on = 0;
}
