/* C functions behind tests/extern_abi/callback_shapes.spr: each calls the callback it is given. */
#include <stdio.h>

typedef long long (*one_fn)(long long);
typedef long long (*two_fn)(long long, long long);

void call_one(const char* name, const void* cb, long long a) {
  printf("c: %s(%lld) = %lld\n", name, a, ((one_fn)cb)(a));
}

void call_two(const char* name, const void* cb, long long a, long long b) {
  printf("c: %s(%lld, %lld) = %lld\n", name, a, b, ((two_fn)cb)(a, b));
}
