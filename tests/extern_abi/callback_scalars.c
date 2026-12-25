/* C functions behind tests/extern_abi/callback_scalars.spr: each calls the Sprout callback it is given
 * and prints what comes back. A callee must not trust the bits above a narrow argument, so each narrow
 * case also calls through a pointer type that passes a whole register with garbage above the byte. */
#include <stdio.h>

typedef long long (*wide_fn)(long long);

void run_i8(const void* cb) {
  signed char r = ((signed char (*)(signed char))cb)(-5);
  printf("c: i8 -> %d\n", r);
  int w = (int)((wide_fn)cb)(0x7FFF0000DEADBE85LL);   /* low byte 0x85 = -123 */
  printf("c: i8 garbage -> %d\n", w);
}

void run_u8(const void* cb) {
  unsigned char r = ((unsigned char (*)(unsigned char))cb)(250);
  printf("c: u8 -> %u\n", r);
  unsigned w = (unsigned)((wide_fn)cb)(0x7FFF0000DEADBE85LL);   /* 0x85 = 133 */
  printf("c: u8 garbage -> %u\n", w);
}

void run_i16(const void* cb) {
  short r = ((short (*)(short))cb)(-300);
  printf("c: i16 -> %d\n", r);
  int w = (int)((wide_fn)cb)(0x7FFF0000DEAD8001LL);   /* 0x8001 = -32767 */
  printf("c: i16 garbage -> %d\n", w);
}

void run_u16(const void* cb) {
  unsigned short r = ((unsigned short (*)(unsigned short))cb)(60000);
  printf("c: u16 -> %u\n", r);
  unsigned w = (unsigned)((wide_fn)cb)(0x7FFF0000DEAD8001LL);   /* 0x8001 = 32769 */
  printf("c: u16 garbage -> %u\n", w);
}

void run_i32(const void* cb) {
  int r = ((int (*)(int))cb)(-70000);
  printf("c: i32 -> %d\n", r);
  int w = (int)((wide_fn)cb)(0x7FFF000080000001LL);   /* 0x80000001 = -2147483647 */
  printf("c: i32 garbage -> %d\n", w);
}

void run_u32(const void* cb) {
  unsigned r = ((unsigned (*)(unsigned))cb)(4000000000u);
  printf("c: u32 -> %u\n", r);
  unsigned w = (unsigned)((wide_fn)cb)(0x7FFF000080000001LL);   /* 2147483649 */
  printf("c: u32 garbage -> %u\n", w);
}

void run_f32(const void* cb) {
  float r = ((float (*)(float))cb)(1.5f);
  printf("c: f32 -> %.9g\n", r);
  r = ((float (*)(float))cb)(0.1f);
  printf("c: f32 -> %.9g\n", r);
}

void run_double(const void* cb) {
  double r = ((double (*)(double))cb)(2.5);
  printf("c: double -> %.17g\n", r);
}

void run_int(const void* cb) {
  long long r = ((long long (*)(long long))cb)(0x7FFFFFFFFFFFFFF0LL);
  printf("c: int -> %lld\n", r);
}

void run_ptr(const void* cb) {
  char buf[16];
  const char* r = ((const char* (*)(const char*))cb)(buf);
  printf("c: ptr -> %lld\n", (long long)(r - buf));
}

void run_unit(const void* cb) {
  ((void (*)(int))cb)(42);
  printf("c: unit returned\n");
}

void run_zero(const void* cb) {
  long long r = ((long long (*)(void))cb)();
  printf("c: zero -> %lld\n", r);
}
