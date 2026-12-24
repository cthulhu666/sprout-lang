/* C functions behind tests/extern_abi/struct_literals.spr. */
#include <stdint.h>

typedef struct { long long a, b; } L2;
typedef struct { int8_t c; float d; } Inner;
typedef struct { long long a; Inner i; } Outer;

long long lit_l2(L2 s) { return s.a * 10 + s.b; }

L2 lit_add(L2 x, L2 y) {
  L2 r = {x.a + y.a, x.b + y.b};
  return r;
}

long long lit_mix(L2 x, long long k, L2 y) { return lit_l2(x) * 10000 + k * 100 + lit_l2(y); }

long long lit_outer(Outer o) { return o.a * 1000000 + (long long)o.i.c * 10000 + (long long)(o.i.d * 10.0f); }
