/* C listener queues (docs/c-listeners-v0.md §6, §7): the eight sprout_listener_* builtins in
 * sprout_scheduler.c. The case includes the scheduler to read the state block (the pipe's read end
 * and `byte_in_pipe`), so run.sh links the runtime and the poller around it.
 *
 * No tasks in the default mode: the main thread is the runtime thread and calls open / take / stop /
 * close itself while pthreads post. Without tasks ThreadSanitizer applies (`just
 * c-runtime-test-tsan` runs this mode only).
 *
 *   queue (default) — capacity errors; no-parameter listeners; FIFO and the pipe invariant after
 *                     every step; a full ring refuses; stop, drain, close; stale stop tokens;
 *                     reopen; 8 threads x 10^5 posts; burst against a small ring; stop and close
 *                     while threads post; reopen under load; two listener functions and a never
 *                     opened one at once.
 *   park            — sprout_listener_park inside a task: woken by a post from another thread, a
 *                     timeout, work already queued, and a stopped listener. Tasks switch stacks,
 *                     which TSan does not follow, so the TSan run skips it.
 *
 * Every counted outcome is exact: each post is taken, refused, late, dropped at close, or unheard.
 */
/* The scheduler comes first: sprout_context.h sets feature-test macros that must precede every libc
 * header, or `ucontext_t` is laid out differently here than in libc and makecontext overruns it. */
#include "../../runtime/sprout_scheduler.c"

#include <poll.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int g_failed = 0;
static void check(int ok, const char* what) {
  if (!ok) { g_failed = 1; fprintf(stderr, "FAIL: %s\n", what); }
}

#define NPROD 8
#define NPOST 100000LL

static ListenerState* ST(void** slot) { return (ListenerState*)__atomic_load_n(slot, __ATOMIC_ACQUIRE); }

static int pipe_has_byte(int rd) {
  struct pollfd p = { rd, POLLIN, 0 };
  return poll(&p, 1, 0) == 1 && (p.revents & POLLIN) != 0;
}

/* The pipe invariant (§6): a byte exactly when the listener is open and (calls are queued or it is
 * stopped), and the byte flag agrees with the pipe. Call with no thread posting, or accept that the
 * lock makes the reading consistent: the mutex is taken. */
static void invariant(ListenerState* s, const char* what) {
  pthread_mutex_lock(&s->mu);
  int want = s->open && (s->queued > 0 || s->stopped);
  int has = s->rd >= 0 && pipe_has_byte(s->rd);
  int ok = (has == want) && (s->byte_in_pipe == want);
  pthread_mutex_unlock(&s->mu);
  if (!ok) { g_failed = 1; fprintf(stderr, "FAIL: pipe invariant: %s (want byte %d, pipe %d)\n", what, want, has); }
}

static long long now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}
static void sleep_ms(long ms) {
  struct timespec ts = { ms / 1000, (ms % 1000) * 1000000L };
  nanosleep(&ts, NULL);
}

/* ---- threads ---------------------------------------------------------------------------- */

typedef struct {
  void**            slot;
  long long         id;
  long long         n;        /* posts to make (stops early at quit) */
  _Atomic int*      quit;     /* NULL: post all n */
  _Atomic int*      finished; /* incremented when done */
  long long         posted;   /* out: posts made */
} Prod;

static void* producer(void* arg) {
  Prod* p = (Prod*)arg;
  for (long long i = 0; i < p->n; i++) {
    if (p->quit != NULL && atomic_load(p->quit)) break;
    long long w[2] = { p->id, i };
    sprout_listener_post(p->slot, w);
    p->posted++;
    if (p->quit != NULL && (i & 255) == 255) sched_yield();   /* let the runtime thread take the lock */
  }
  atomic_fetch_add(p->finished, 1);
  return NULL;
}

static void start(pthread_t* th, Prod* p, int count) {
  for (int i = 0; i < count; i++) pthread_create(&th[i], NULL, producer, &p[i]);
}
static void join(pthread_t* th, int count) {
  for (int i = 0; i < count; i++) pthread_join(th[i], NULL);
}

/* Per-producer order: sequence numbers must strictly increase. */
typedef struct { long long last[NPROD]; long long taken; int bad; } Seen;
static void seen_init(Seen* s) { for (int i = 0; i < NPROD; i++) s->last[i] = -1; s->taken = 0; s->bad = 0; }
static void seen_take(Seen* s, const long long* w) {
  long long id = w[0];
  if (id < 0 || id >= NPROD || w[1] <= s->last[id]) s->bad = 1;
  else s->last[id] = w[1];
  s->taken++;
}
/* Exact variant: no call may be missing in between. */
static void seen_take_exact(Seen* s, const long long* w) {
  long long id = w[0];
  if (id < 0 || id >= NPROD || w[1] != s->last[id] + 1) s->bad = 1;
  else s->last[id] = w[1];
  s->taken++;
}

static long long open_ok(void** slot, long long nwords, long long cap) {
  return sprout_listener_open(slot, nwords, cap);
}

/* ---- single-threaded phases --------------------------------------------------------------- */

static void capacity_errors(void) {
  void* slot = NULL;
  check(sprout_listener_open(&slot, 4, 0) == SPROUT_LISTENER_CAPACITY, "capacity 0 is ListenerCapacity");
  check(sprout_listener_open(&slot, 4, -5) == SPROUT_LISTENER_CAPACITY, "negative capacity is ListenerCapacity");
  check(sprout_listener_open(&slot, 4, 1LL << 61) == SPROUT_LISTENER_CAPACITY, "capacity 2^61 x 4 words is ListenerCapacity");
  check(sprout_listener_open(&slot, 4, (1LL << 32) + 1) == SPROUT_LISTENER_CAPACITY, "capacity above 2^32 is ListenerCapacity");
  check(sprout_listener_open(&slot, 1LL << 62, 4) == SPROUT_LISTENER_CAPACITY, "slot words x capacity overflowing is ListenerCapacity");
  check(sprout_listener_open(&slot, -1, 4) == SPROUT_LISTENER_CAPACITY, "negative nwords is ListenerCapacity");
  check(slot == NULL, "a failed first open allocates no state");
  long long g = sprout_listener_open(&slot, 2, 8);
  check(g == 1, "first successful open returns generation 1");
  check(ST(&slot) != NULL, "open publishes the state in the slot");
  check(sprout_listener_open(&slot, 2, 0) == SPROUT_LISTENER_CAPACITY, "capacity error on a reopen attempt");
  check(sprout_listener_open(&slot, 2, 8) == SPROUT_LISTENER_BUSY, "a second open while open is ListenerBusy");
  invariant(ST(&slot), "after failed opens");
  long long out[3];
  check(sprout_listener_close(ST(&slot), (unsigned long long)g, out) == 1, "close after failed opens");
}

static void zero_words(void) {
  void* slot = NULL;
  long long g = open_ok(&slot, 0, 4);
  check(g >= 1, "a listener with no parameters opens");
  ListenerState* s = ST(&slot);
  for (int i = 0; i < 3; i++) sprout_listener_post(&slot, NULL);
  check(sprout_listener_queued(s) == 3, "three calls with no words are queued");
  invariant(s, "zero words, queued");
  long long w[1] = { 77 };
  for (int i = 0; i < 3; i++) check(sprout_listener_take(s, w) == 1, "take returns a no-word call");
  check(w[0] == 77, "take with no words writes nothing");
  check(sprout_listener_take(s, w) == 0, "take on an empty queue is 0");
  invariant(s, "zero words, drained");
  long long out[3];
  check(sprout_listener_close(s, (unsigned long long)g, out) == 1, "zero words close");
  check(out[0] == 0 && out[1] == 0 && out[2] == 0, "zero words close counts");
}

static void fifo_ring_refuse(void) {
  void* slot = NULL;
  long long g = open_ok(&slot, 2, 8);
  ListenerState* s = ST(&slot);
  invariant(s, "after open");
  check(sprout_listener_take(s, (long long[2]){0, 0}) == 0, "take on a new listener is 0");
  /* Wrap the ring several times with a partly full queue (3 to 8 of 8 slots). */
  long long next_in = 0, next_out = 0;
  for (int i = 0; i < 3; i++) { long long w[2] = { 1, next_in++ }; sprout_listener_post(&slot, w); }
  for (int round = 0; round < 40; round++) {
    for (int i = 0; i < 5; i++) { long long w[2] = { 1, next_in++ }; sprout_listener_post(&slot, w); }
    invariant(s, "after posts");
    for (int i = 0; i < 5; i++) {
      long long w[2];
      check(sprout_listener_take(s, w) == 1, "take after posts");
      check(w[0] == 1 && w[1] == next_out, "FIFO across ring wrap");
      next_out++;
    }
    invariant(s, "after takes");
  }
  check(sprout_listener_count(s, 0) == 0, "nothing refused while the ring had room");
  /* Fill past capacity: the rest are refused, counted exactly. */
  long long queued = sprout_listener_queued(s);
  check(queued == 3, "three calls still queued");
  long long fill_start = next_in, posts = 100;
  for (int i = 0; i < posts; i++) { long long w[2] = { 1, next_in++ }; sprout_listener_post(&slot, w); }
  check(sprout_listener_queued(s) == 8, "queue is at capacity");
  long long refused = queued + posts - 8;
  check(sprout_listener_count(s, 0) == refused, "refused counted exactly");
  check(sprout_listener_count(s, 1) == 0, "no late calls");
  invariant(s, "full ring");
  long long taken = 0;
  long long w[2];
  while (sprout_listener_take(s, w) == 1) {
    long long want = taken < queued ? next_out + taken : fill_start + (taken - queued);
    check(w[1] == want, "FIFO when draining a full ring: the kept calls are the oldest");
    taken++;
  }
  check(taken == 8, "a full ring yields capacity calls");
  invariant(s, "drained");
  long long out[3];
  check(sprout_listener_close(s, (unsigned long long)g, out) == 1, "close");
  check(out[0] == 0 && out[1] == refused && out[2] == 0, "close reports refused, nothing dropped");
}

static void stop_drain_close(void) {
  void* slot = NULL;
  long long g = open_ok(&slot, 2, 16);
  ListenerState* s = ST(&slot);
  for (long long i = 0; i < 5; i++) { long long w[2] = { 2, i }; sprout_listener_post(&slot, w); }
  check(sprout_listener_count(s, 3) == 0, "not stopped");
  check(sprout_listener_stop(s, (unsigned long long)g) == 1, "stop");
  check(sprout_listener_count(s, 3) == 1, "stopped flag");
  invariant(s, "stopped with calls queued");
  check(sprout_listener_stop(s, (unsigned long long)g) == 0, "a second stop does nothing");
  for (long long i = 0; i < 3; i++) { long long w[2] = { 2, 100 + i }; sprout_listener_post(&slot, w); }
  check(sprout_listener_count(s, 1) == 3, "posts after the stop are late");
  check(sprout_listener_queued(s) == 5, "late calls are not queued");
  long long w[2];
  for (long long i = 0; i < 5; i++) {
    check(sprout_listener_take(s, w) == 1 && w[1] == i, "take still drains what was queued before the stop");
  }
  check(sprout_listener_take(s, w) == 0, "drained after stop");
  invariant(s, "stopped and drained (the byte stays)");
  check(pipe_has_byte(s->rd), "a stopped listener keeps its byte so a waiter wakes");
  long long out[3];
  check(sprout_listener_close(s, (unsigned long long)g, out) == 1, "close after drain");
  check(out[0] == 0 && out[1] == 0 && out[2] == 3, "close after a full drain drops nothing and reports late");

  /* Close without a drain reports what was queued. */
  long long g2 = open_ok(&slot, 2, 16);
  check(g2 > g, "reopen bumps the generation");
  s = ST(&slot);
  check(sprout_listener_count(s, 0) == 0 && sprout_listener_count(s, 1) == 0 && sprout_listener_count(s, 3) == 0,
        "reopen resets the counts and the stopped flag");
  invariant(s, "after reopen");
  for (long long i = 0; i < 6; i++) { long long x[2] = { 2, i }; sprout_listener_post(&slot, x); }
  check(sprout_listener_close(s, (unsigned long long)g2, out) == 1, "close without a stop");
  check(out[0] == 6 && out[1] == 0 && out[2] == 0, "close without a drain reports the queued calls as dropped");
}

static void stale_tokens(void) {
  void* slot = NULL;
  long long g = open_ok(&slot, 1, 4);
  ListenerState* s = ST(&slot);
  long long out[3] = { 9, 9, 9 };
  check(sprout_listener_close(s, (unsigned long long)g, out) == 1, "close");
  int fresh[2];
  check(pipe(fresh) == 0, "a fresh pipe (likely reuses the closed descriptor numbers)");
  check(sprout_listener_stop(s, (unsigned long long)g) == 0, "a stop token used after close is a no-op");
  check(!pipe_has_byte(fresh[0]), "the stale stop wrote nothing to a reused descriptor");
  out[0] = out[1] = out[2] = 9;
  check(sprout_listener_close(s, (unsigned long long)g, out) == 0, "a second close with the same token is stale");
  check(out[0] == 0 && out[1] == 0 && out[2] == 0, "a stale close zeroes the counts");
  close(fresh[0]); close(fresh[1]);

  /* Reopened: the old token still does nothing, and the new pipe stays empty. */
  long long g2 = open_ok(&slot, 1, 4);
  check(g2 > g, "reopen's generation is newer");
  check(sprout_listener_stop(s, (unsigned long long)g) == 0, "the old token after a reopen is a no-op");
  check(sprout_listener_count(s, 3) == 0, "the old token did not stop the new listener");
  invariant(s, "after a stale stop on a reopened listener");
  check(sprout_listener_close(s, (unsigned long long)g, out) == 0, "the old token cannot close the new listener");
  check(sprout_listener_close(s, (unsigned long long)g2, out) == 1, "the new token closes it");
  check(sprout_listener_stop(s, (unsigned long long)g2) == 0, "a stop after the closing token is a no-op");
}

static void unheard_counts(void) {
  void* never = NULL;
  long long base = sprout_listener_count(NULL, 2);
  long long w[1] = { 1 };
  for (int i = 0; i < 4; i++) sprout_listener_post(&never, w);
  check(sprout_listener_count(NULL, 2) == base + 4, "posts to a never-opened function are unheard");
  void* slot = NULL;
  long long g = open_ok(&slot, 1, 4);
  long long out[3];
  sprout_listener_close(ST(&slot), (unsigned long long)g, out);
  for (int i = 0; i < 3; i++) sprout_listener_post(&slot, w);
  check(sprout_listener_count(NULL, 2) == base + 7, "posts after close are unheard");
  check(sprout_listener_count(ST(&slot), 2) == base + 7, "the unheard count is process-wide");
  check(sprout_listener_count(ST(&slot), 9) == -1, "an unknown count is -1");
}

/* ---- threaded phases ---------------------------------------------------------------------- */

static void threads_exact(void) {
  void* slot = NULL;
  long long g = open_ok(&slot, 2, NPROD * NPOST);
  check(g >= 1, "open for the 8-thread run");
  ListenerState* s = ST(&slot);
  _Atomic int finished = 0;
  pthread_t th[NPROD];
  Prod p[NPROD];
  for (int i = 0; i < NPROD; i++) p[i] = (Prod){ &slot, i, NPOST, NULL, &finished, 0 };
  start(th, p, NPROD);
  Seen seen;
  seen_init(&seen);
  for (;;) {
    int done = atomic_load(&finished) == NPROD;
    long long w[2];
    if (sprout_listener_take(s, w) == 1) { seen_take_exact(&seen, w); continue; }
    if (done) break;
    sched_yield();
  }
  join(th, NPROD);
  check(seen.taken == NPROD * NPOST, "every call is taken exactly once");
  check(!seen.bad, "each thread's calls arrive in order with none missing");
  check(sprout_listener_count(s, 0) == 0, "nothing refused with room for every post");
  invariant(s, "after 8 x 10^5 posts");
  long long out[3];
  check(sprout_listener_close(s, (unsigned long long)g, out) == 1 && out[0] == 0, "close after a full drain");
}

static void burst_small_ring(void) {
  /* All posts land before any take: exactly `cap` are kept, the rest refused. */
  void* slot = NULL;
  long long g = open_ok(&slot, 2, 64);
  ListenerState* s = ST(&slot);
  _Atomic int finished = 0;
  pthread_t th[NPROD];
  Prod p[NPROD];
  for (int i = 0; i < NPROD; i++) p[i] = (Prod){ &slot, i, NPOST, NULL, &finished, 0 };
  start(th, p, NPROD);
  join(th, NPROD);
  check(sprout_listener_queued(s) == 64, "a burst fills the ring");
  check(sprout_listener_count(s, 0) == NPROD * NPOST - 64, "posts = taken + refused: refused is exact");
  Seen seen;
  seen_init(&seen);
  long long w[2];
  while (sprout_listener_take(s, w) == 1) seen_take(&seen, w);
  check(seen.taken == 64 && !seen.bad, "the kept calls are the first 64, in per-thread order");
  invariant(s, "after the burst drain");
  long long out[3];
  sprout_listener_close(s, (unsigned long long)g, out);

  /* The same burst with main taking concurrently: nothing lost or doubled. */
  long long g2 = open_ok(&slot, 2, 64);
  s = ST(&slot);
  atomic_store(&finished, 0);
  for (int i = 0; i < NPROD; i++) p[i] = (Prod){ &slot, i, NPOST, NULL, &finished, 0 };
  start(th, p, NPROD);
  seen_init(&seen);
  for (;;) {
    int done = atomic_load(&finished) == NPROD;
    if (sprout_listener_take(s, w) == 1) { seen_take(&seen, w); continue; }
    if (done) break;
  }
  join(th, NPROD);
  long long refused = sprout_listener_count(s, 0);
  check(seen.taken + refused == NPROD * NPOST, "concurrent burst: posts = taken + refused");
  check(!seen.bad, "concurrent burst: per-thread order holds across gaps");
  sprout_listener_close(s, (unsigned long long)g2, out);
}

static void stop_while_posting(void) {
  void* slot = NULL;
  long long g = open_ok(&slot, 2, 1024);
  ListenerState* s = ST(&slot);
  _Atomic int finished = 0, quit = 0;
  pthread_t th[NPROD];
  Prod p[NPROD];
  for (int i = 0; i < NPROD; i++) p[i] = (Prod){ &slot, i, 50 * NPOST, &quit, &finished, 0 };
  start(th, p, NPROD);
  Seen seen;
  seen_init(&seen);
  long long w[2];
  while (seen.taken < 1000) {
    if (sprout_listener_take(s, w) == 1) seen_take(&seen, w); else sched_yield();
  }
  check(sprout_listener_stop(s, (unsigned long long)g) == 1, "stop while threads post");
  /* Let the threads post into the stopped listener (a loaded machine may not run them at once). */
  for (long long t0 = now_ms(); sprout_listener_count(s, 1) == 0 && now_ms() - t0 < 10000;) sleep_ms(1);
  atomic_store(&quit, 1);
  join(th, NPROD);
  while (sprout_listener_take(s, w) == 1) seen_take(&seen, w);
  long long posted = 0;
  for (int i = 0; i < NPROD; i++) posted += p[i].posted;
  long long refused = sprout_listener_count(s, 0), late = sprout_listener_count(s, 1);
  check(seen.taken + refused + late == posted, "posts = taken + refused + late");
  check(late > 0, "posts after the stop are counted late");
  check(!seen.bad, "per-thread order across the stop");
  invariant(s, "stopped and drained after posting");
  long long out[3];
  check(sprout_listener_close(s, (unsigned long long)g, out) == 1, "close");
  check(out[0] == 0, "close after a full drain drops nothing");
  check(out[1] == refused && out[2] == late, "close reports the same refused and late counts");
}

static void close_while_posting(void) {
  void* slot = NULL;
  long long g = open_ok(&slot, 2, 1024);
  ListenerState* s = ST(&slot);
  long long unheard0 = sprout_listener_count(NULL, 2);
  _Atomic int finished = 0, quit = 0;
  pthread_t th[NPROD];
  Prod p[NPROD];
  for (int i = 0; i < NPROD; i++) p[i] = (Prod){ &slot, i, 50 * NPOST, &quit, &finished, 0 };
  start(th, p, NPROD);
  Seen seen;
  seen_init(&seen);
  long long w[2];
  while (seen.taken < 500) {
    if (sprout_listener_take(s, w) == 1) seen_take(&seen, w); else sched_yield();
  }
  long long out[3];
  check(sprout_listener_close(s, (unsigned long long)g, out) == 1, "close while threads post, no stop first");
  /* Let the threads post into the closed listener (a loaded machine may not run them at once). */
  for (long long t0 = now_ms(); sprout_listener_count(NULL, 2) == unheard0 && now_ms() - t0 < 10000;) sleep_ms(1);
  atomic_store(&quit, 1);
  join(th, NPROD);
  long long posted = 0;
  for (int i = 0; i < NPROD; i++) posted += p[i].posted;
  long long unheard = sprout_listener_count(NULL, 2) - unheard0;
  check(seen.taken + out[0] + out[1] + out[2] + unheard == posted,
        "posts = taken + dropped + refused + late + unheard");
  check(out[2] == 0, "a close without a stop counts nothing late");
  check(unheard > 0, "posts after the close are unheard");
  check(!seen.bad, "per-thread order up to the close");

  /* Reopen: a new generation, counts reset, Busy while open. */
  long long g2 = open_ok(&slot, 2, 16);
  check(g2 >= g + 2, "reopen bumps the generation past the close's bump");
  check(ST(&slot) == s, "the state block is reused");
  check(sprout_listener_count(s, 0) == 0 && sprout_listener_count(s, 1) == 0, "reopen resets the counts");
  check(sprout_listener_queued(s) == 0, "reopen starts empty");
  check(sprout_listener_open(&slot, 2, 16) == SPROUT_LISTENER_BUSY, "ListenerBusy on a second open while open");
  invariant(s, "after the reopen");
  long long x[2] = { 5, 6 };
  sprout_listener_post(&slot, x);
  check(sprout_listener_take(s, w) == 1 && w[0] == 5 && w[1] == 6, "a reopened listener works");
  sprout_listener_close(s, (unsigned long long)g2, out);
}

static void reopen_under_load(void) {
  void* slot = NULL;
  long long unheard0 = 0;
  _Atomic int finished = 0, quit = 0;
  pthread_t th[4];
  Prod p[4];
  long long g = open_ok(&slot, 2, 64);   /* open once so the threads post to a published slot */
  ListenerState* s = ST(&slot);
  long long out[3];
  sprout_listener_close(s, (unsigned long long)g, out);
  unheard0 = sprout_listener_count(NULL, 2);
  for (int i = 0; i < 4; i++) p[i] = (Prod){ &slot, i, 50 * NPOST, &quit, &finished, 0 };
  start(th, p, 4);
  long long taken = 0, dropped = 0, refused = 0, late = 0, last_gen = g;
  long long w[2];
  for (int round = 0; round < 300; round++) {
    long long gen = open_ok(&slot, 2, 32);
    check(gen == last_gen + 2, "each open follows the previous close's bump");
    last_gen = gen;
    for (int k = 0; k < 20; k++) {
      if (sprout_listener_take(s, w) == 1) taken++; else sched_yield();
    }
    if (round % 3 == 0) sprout_listener_stop(s, (unsigned long long)gen);
    check(sprout_listener_close(s, (unsigned long long)gen, out) == 1, "close in a reopen round");
    dropped += out[0]; refused += out[1]; late += out[2];
    sched_yield();
  }
  atomic_store(&quit, 1);
  join(th, 4);
  long long posted = 0;
  for (int i = 0; i < 4; i++) posted += p[i].posted;
  long long unheard = sprout_listener_count(NULL, 2) - unheard0;
  check(taken + dropped + refused + late + unheard == posted, "reopen under load: every post is accounted for once");
}

static void two_functions_and_unopened(void) {
  void *a = NULL, *b = NULL, *never = NULL;
  long long ga = open_ok(&a, 2, 2 * 50000), gb = open_ok(&b, 2, 2 * 50000);
  ListenerState *sa = ST(&a), *sb = ST(&b);
  long long unheard0 = sprout_listener_count(NULL, 2);
  _Atomic int finished = 0;
  pthread_t th[6];
  Prod p[6] = {
    { &a, 0, 50000, NULL, &finished, 0 }, { &a, 1, 50000, NULL, &finished, 0 },
    { &b, 0, 50000, NULL, &finished, 0 }, { &b, 1, 50000, NULL, &finished, 0 },
    { &never, 0, 50000, NULL, &finished, 0 }, { &never, 1, 50000, NULL, &finished, 0 },
  };
  start(th, p, 6);
  Seen xa, xb;
  seen_init(&xa); seen_init(&xb);
  for (;;) {
    int done = atomic_load(&finished) == 6;
    long long w[2];
    int got = 0;
    if (sprout_listener_take(sa, w) == 1) { seen_take_exact(&xa, w); got = 1; }
    if (sprout_listener_take(sb, w) == 1) { seen_take_exact(&xb, w); got = 1; }
    if (!got) { if (done) break; sched_yield(); }
  }
  join(th, 6);
  check(xa.taken == 100000 && !xa.bad, "listener A takes every call, in order");
  check(xb.taken == 100000 && !xb.bad, "listener B takes every call, in order");
  check(sprout_listener_count(NULL, 2) - unheard0 == 100000, "the never-opened function's posts are all unheard");
  check(sprout_listener_count(sa, 0) == 0 && sprout_listener_count(sb, 0) == 0, "nothing refused");
  check(never == NULL, "a post never creates a state");
  long long out[3];
  sprout_listener_close(sa, (unsigned long long)ga, out);
  sprout_listener_close(sb, (unsigned long long)gb, out);
}

/* ---- park (needs a task) -------------------------------------------------------------------- */

static void*              g_park_slot;
static long long          g_park_gen;
static pthread_t          g_poster;

static void* delayed_post(void* arg) {
  (void)arg;
  sleep_ms(50);
  long long w[2] = { 3, 4 };
  sprout_listener_post(&g_park_slot, w);
  return NULL;
}

static long long park_body(long long env, long long unit) {
  (void)env; (void)unit;
  ListenerState* s = ST(&g_park_slot);
  long long w[2];

  pthread_create(&g_poster, NULL, delayed_post, NULL);
  long long t0 = now_ms();
  check(sprout_listener_park(s, 5000) == 1, "park is woken by a post from another thread");
  long long waited = now_ms() - t0;
  check(waited >= 30 && waited < 4000, "the wake came from the post, not the deadline");
  pthread_join(g_poster, NULL);
  check(sprout_listener_take(s, w) == 1 && w[0] == 3 && w[1] == 4, "the woken call is queued");
  invariant(s, "after a woken park and take");

  t0 = now_ms();
  check(sprout_listener_park(s, 40) == 0, "park returns 0 when the deadline wins");
  waited = now_ms() - t0;
  check(waited >= 25 && waited < 4000, "the timeout took about its deadline");
  invariant(s, "after a timed-out park");

  w[0] = 7; w[1] = 8;
  sprout_listener_post(&g_park_slot, w);   /* from the runtime thread, before the park */
  t0 = now_ms();
  check(sprout_listener_park(s, 5000) == 1, "park with work already queued returns at the next poll");
  check(now_ms() - t0 < 4000, "queued work did not wait for the deadline");
  check(sprout_listener_take(s, w) == 1 && w[0] == 7, "the queued call");

  check(sprout_listener_stop(s, (unsigned long long)g_park_gen) == 1, "stop");
  t0 = now_ms();
  check(sprout_listener_park(s, 5000) == 1, "park on a stopped listener returns at the next poll");
  check(now_ms() - t0 < 4000, "a stopped listener wakes a waiter at once");
  check(sprout_listener_take(s, w) == 0, "nothing queued after the stop");
  check(sprout_listener_park(s, 5000) == 1, "the byte stays: a stopped listener never blocks a waiter");
  return 0;
}

/* ms <= 0 returns 0 at once, without parking or arming a timer: the poller's timer needs ms > 0
 * (a zero timerfd disarms, so the park would hang on epoll). A fresh open, so no byte is queued. */
static long long park_nonpositive_body(long long env, long long unit) {
  (void)env; (void)unit;
  ListenerState* s = ST(&g_park_slot);
  long long t0 = now_ms();
  check(sprout_listener_park(s, 0) == 0, "park with ms == 0 returns 0");
  check(sprout_listener_park(s, -1) == 0, "park with ms < 0 returns 0");
  check(now_ms() - t0 < 1000, "a non-positive park returns at once");
  return 0;
}
static long long g_park_env[1] = { (long long)(uintptr_t)park_body };
static long long g_park_nonpos_env[1] = { (long long)(uintptr_t)park_nonpositive_body };

static void park_task(void) {
  g_park_gen = open_ok(&g_park_slot, 2, 8);
  check(g_park_gen >= 1, "open for the park run");
  long long scope = __scope_open();
  __scope_spawn(scope, (long long)(uintptr_t)g_park_env);
  __scope_join(scope);
  long long out[3];
  sprout_listener_close(ST(&g_park_slot), (unsigned long long)g_park_gen, out);

  g_park_slot = NULL;
  g_park_gen = open_ok(&g_park_slot, 2, 8);
  scope = __scope_open();
  __scope_spawn(scope, (long long)(uintptr_t)g_park_nonpos_env);
  __scope_join(scope);
  sprout_listener_close(ST(&g_park_slot), (unsigned long long)g_park_gen, out);
}

/* A pipe write or read that fails unexpectedly leaves `byte_in_pipe` matching the pipe, and the
 * queue itself is untouched. */
static void pipe_failures(void) {
  void* slot = NULL;
  long long g = open_ok(&slot, 1, 4);
  ListenerState* s = ST(&slot);
  long long w[1] = { 5 };

  /* Write failure: the write end is a bad descriptor. The call is still queued, no byte is claimed. */
  int wr = s->wr;
  s->wr = -1;
  sprout_listener_post(&slot, w);
  check(s->queued == 1 && s->byte_in_pipe == 0, "a failed pipe write queues the call and claims no byte");
  s->wr = wr;
  check(sprout_listener_take(s, w) == 1 && w[0] == 5, "the call is still taken");
  invariant(s, "after a failed write and a take");

  /* Read failure: the byte flag is set but the pipe is empty, so the read gets EAGAIN. */
  w[0] = 6;
  sprout_listener_post(&slot, w);
  char b;
  check(read(s->rd, &b, 1) == 1, "drain the byte by hand");
  check(s->byte_in_pipe == 1, "the flag is stale on purpose");
  check(sprout_listener_take(s, w) == 1 && w[0] == 6, "take still returns the call");
  check(s->byte_in_pipe == 0, "a read that finds no byte clears the flag");
  invariant(s, "after a failed read");

  long long out[3];
  sprout_listener_close(s, (unsigned long long)g, out);
}

int main(int argc, char** argv) {
  const char* mode = argc > 1 ? argv[1] : "queue";
  if (strcmp(mode, "park") == 0) {
    park_task();
  } else {
    capacity_errors();
    zero_words();
    fifo_ring_refuse();
    stop_drain_close();
    stale_tokens();
    unheard_counts();
    threads_exact();
    burst_small_ring();
    stop_while_posting();
    close_while_posting();
    reopen_under_load();
    two_functions_and_unopened();
    pipe_failures();
  }
  if (g_failed) return 1;
  printf("listeners-%s\n", mode);
  return 0;
}
