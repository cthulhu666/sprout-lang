/* C functions behind tests/extern_abi/struct_routes.spr. */
#include <stdint.h>

typedef struct { uint32_t a; float b; int8_t c; } Q;

/* Each field steps by one and wraps at its own width: U32 and I8 wrap, the float adds 0.5. */
Q q_bump(Q s) {
  Q r = {s.a + 1u, s.b + 0.5f, (int8_t)(s.c + 1)};
  return r;
}

long long q_sum(Q s) { return (long long)s.a + (long long)s.b + s.c; }
