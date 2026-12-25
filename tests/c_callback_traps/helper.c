/* C side of the c_callback trap gate (scripts/c_callback_traps.sh): calls a callback, or calls it from
 * a thread the runtime did not start, and ends a match the way the compiler does when no arm fits. */
#include <pthread.h>

typedef long long (*cb_fn)(void);

long long call_cb(const void* cb) { return ((cb_fn)cb)(); }

static void* run_cb(void* cb) {
  ((cb_fn)cb)();
  return 0;
}

void call_from_thread(const void* cb) {
  pthread_t t;
  if (pthread_create(&t, 0, run_cb, (void*)cb) == 0) pthread_join(t, 0);
}

extern void sprout_abort_match(void);

void force_abort(void) { sprout_abort_match(); }
