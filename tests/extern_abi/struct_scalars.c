/* C functions behind tests/extern_abi/struct_scalars.spr: a struct beside narrow scalars, a void result
   with a struct argument, a struct result with no parameter, and a float field. */
#include <stdint.h>

typedef struct { const uint8_t *data; long long length; } Label;
typedef struct { long long x; long long y; } V2;
typedef struct { int8_t a; uint8_t b; uint32_t c; float d; } Narrow;

static long long last_len;
static long long last_ptr;

/* `wgpuDeviceSetLabel`-shaped: a handle, a struct by value, nothing back. */
void sc_set_label(long long h, Label label) {
  last_len = h * 100 + label.length;
  last_ptr = (long long)label.data;
}
long long sc_label_len(void) { return last_len; }
long long sc_label_ptr(void) { return last_ptr; }

V2 sc_zero(void) {
  V2 v = {31, -41};
  return v;
}

/* Narrow scalars on both sides of the struct; a wrongly extended one changes the sum. */
int32_t sc_mix(float a, Narrow s, uint8_t b, int32_t c, double d) {
  if (s.c != 4000000000u) return -999999;
  return s.a + s.b + b + c + (int)(a * 2) + (int)(d * 4) + (int)s.d;
}

uint8_t sc_narrow_u8(Narrow s) { return s.b; }
int8_t sc_narrow_i8(Narrow s) { return s.a; }

Narrow sc_make(uint8_t x, float y, int32_t z) {
  Narrow n = {(int8_t)z, x, (uint32_t)z, y};
  return n;
}

double sc_float_bits(Narrow s) { return (double)s.d; }

Narrow sc_third(void) {
  Narrow n = {-1, 0, 0xFFFFFFFFu, 1.0f / 3.0f};
  return n;
}
