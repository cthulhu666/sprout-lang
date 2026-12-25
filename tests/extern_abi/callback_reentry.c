/* C functions behind tests/extern_abi/callback_reentry.spr: C calls the Sprout callback it is given,
 * which calls C again, which calls it back, several levels deep. */
#include <stdio.h>

typedef long long (*step_fn)(long long);

long long c_apply(const void* cb, long long n) {
  printf("c: apply %lld\n", n);
  long long r = ((step_fn)cb)(n);
  printf("c: back %lld -> %lld\n", n, r);
  return r;
}
