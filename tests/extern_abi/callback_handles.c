/* C functions behind tests/extern_abi/callback_handles.spr: a table of (callback, userdata) pairs.
 * `req_store` keeps a pair, `req_fire` calls it back later, any number of times, from C. The
 * userdata is whatever pointer Sprout stored; C never looks at it (docs/c-handles-v0.md). */
typedef void (*req_cb)(const void* ud, long long arg);

#define SLOTS 512
static req_cb g_cb[SLOTS];
static const void* g_ud[SLOTS];

void req_store(long long slot, const void* cb, const void* ud) {
  g_cb[slot] = (req_cb)cb;
  g_ud[slot] = ud;
}

void req_fire(long long slot, long long arg) { g_cb[slot](g_ud[slot], arg); }
