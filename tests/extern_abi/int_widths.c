/* C functions behind tests/extern_abi/int_widths.spr: each fixed-width integer crosses at its width. */
#include <stdbool.h>
#include <stdint.h>

int8_t e2e_i8(int8_t x) { return x; }
uint8_t e2e_u8(uint8_t x) { return x; }
int16_t e2e_i16(int16_t x) { return x; }
uint16_t e2e_u16(uint16_t x) { return x; }
int32_t e2e_i32(int32_t x) { return x; }
uint32_t e2e_u32(uint32_t x) { return x; }

/* The sum is taken in 64 bits, so a wrongly extended argument changes it. */
long long e2e_sum6(int8_t a, uint8_t b, int16_t c, uint16_t d, int32_t e, uint32_t f) {
  return (long long)a + b + c + d + e + f;
}

bool e2e_positive(long long n) { return n > 0; }
