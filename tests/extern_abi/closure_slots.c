/* C functions behind tests/extern_abi/closure_slots.spr: each calls the function pointer it is given
 * (a Sprout closure slot's) with fixed arguments and prints or returns what comes back. */
#include <stdio.h>

typedef long long (*bin_fn)(long long, long long);
typedef void (*hook_fn)(void);
typedef long long (*one_fn)(long long);
typedef double (*dbl_fn)(double, int);

long long c_call_bin(const void* f, long long a, long long b) { return ((bin_fn)f)(a, b); }

long long c_call_one(const void* f, long long a) { return ((one_fn)f)(a); }

void c_fire(const void* f, long long times) {
  for (long long i = 0; i < times; i++) ((hook_fn)f)();
}

double c_call_dbl(const void* f, double x, int k) { return ((dbl_fn)f)(x, k); }
