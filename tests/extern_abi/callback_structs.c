/* C functions behind tests/extern_abi/callback_structs.spr: each calls the callback it is given with
   struct arguments or collects a struct result, and returns 0, or the 1-based index of the first
   value that is wrong. The struct layouts are the Sprout `extern type`s' own. */
#include <stddef.h>
#include <stdio.h>

typedef struct { long long a, b; } Pair;
typedef struct { int a, b; } Small;
typedef struct { signed char a; unsigned char b; short c; unsigned d; float e; } Narrow;
typedef struct { long long a, b, c; } Big;
typedef struct { float a, b; } F2;
typedef struct { float a, b, c, d; } F4;
typedef struct { double a, b; } D2;
typedef struct { double a, b, c, d; } D4;
typedef struct { const unsigned char* data; size_t len; } View;
typedef struct { int a; float b; } IF;
typedef struct { IF a; double b; } NestM;

#define LL 1099511627776LL

/* The first check that fails, as its 1-based index. */
#define CHECK(i, cond) do { if (!(cond)) return (i); } while (0)

long long call_pair(const void* cb) { return ((long long (*)(Pair, int))cb)((Pair){LL, LL + 1}, -5); }

long long call_alias(const void* cb) { return ((long long (*)(Pair))cb)((Pair){LL, LL + 1}); }

long long call_small(const void* cb) { return ((int (*)(Small))cb)((Small){-2000000000, 7}); }

long long call_narrow(const void* cb) {
  Narrow n = {-100, 201, -29998, 4000000001u, 1.5f};
  return ((long long (*)(Narrow))cb)(n);
}

long long call_big(const void* cb) { return ((long long (*)(Big))cb)((Big){LL, LL + 1, LL + 2}); }

long long call_f2(const void* cb) { return ((long long (*)(F2))cb)((F2){1.5f, 1.75f}); }

long long call_f4(const void* cb) { return ((long long (*)(F4))cb)((F4){1.5f, 1.75f, 2.25f, 2.5f}); }

long long call_d2(const void* cb) { return ((long long (*)(D2))cb)((D2){1.5, 1.0e10}); }

long long call_d4(const void* cb) { return ((long long (*)(D4))cb)((D4){1.5, 1.0e10, -2.25, 0.125}); }

long long call_nest(const void* cb) {
  NestM s = {{-2000000000, 1.5f}, 1.0e10};
  return ((long long (*)(NestM))cb)(s);
}

long long call_two(const void* cb) {
  return ((long long (*)(Pair, int, Small, float, double, Big))cb)(
      (Pair){LL, LL + 1}, -5, (Small){-2000000000, 7}, 1.5f, 2.5, (Big){LL, LL + 1, LL + 2});
}

long long call_view(const void* cb) {
  View v = {(const unsigned char*)"hello view!", 10};
  return ((long long (*)(View, int))cb)(v, 3);
}

long long call_exh_i6(const void* cb) {
  return ((long long (*)(long long, long long, long long, long long, long long, long long, Pair))cb)(
      1, 2, 3, 4, 5, 6, (Pair){7, 8});
}

long long call_exh_i5(const void* cb) {
  return ((long long (*)(long long, long long, long long, long long, long long, Pair, long long))cb)(
      1, 2, 3, 4, 5, (Pair){6, 7}, 8);
}

long long call_exh_d8(const void* cb) {
  return ((long long (*)(double, double, double, double, double, double, double, double, D2))cb)(
      1, 2, 3, 4, 5, 6, 7, 8, (D2){9, 10});
}

long long call_tail(const void* cb) { return ((long long (*)(Pair, long long))cb)((Pair){500, 7}, 0); }

long long call_mutual(const void* cb) { return ((long long (*)(Pair, long long))cb)((Pair){100, 7}, 0); }

long long call_helper_worker(const void* cb) {
  long long (*f)(Pair) = (long long (*)(Pair))cb;
  CHECK(1, f((Pair){5, 10}) == 12);
  CHECK(2, f((Pair){20, 10}) == -1);
  return 0;
}

long long call_mk_pair(const void* cb) {
  Pair r = ((Pair (*)(long long))cb)(3);
  CHECK(1, r.a == LL + 3);
  CHECK(2, r.b == LL + 4);
  return 0;
}

long long call_mk_small(const void* cb) {
  Small r = ((Small (*)(int))cb)(3);
  CHECK(1, r.a == -2000000000 + 3);
  CHECK(2, r.b == 10);
  return 0;
}

long long call_mk_narrow(const void* cb) {
  Narrow r = ((Narrow (*)(long long))cb)(3);
  CHECK(1, r.a == -97);
  CHECK(2, r.b == 204);
  CHECK(3, r.c == -29995);
  CHECK(4, r.d == 4000000004u);
  CHECK(5, r.e == 1.5f);
  return 0;
}

long long call_mk_big(const void* cb) {
  Big r = ((Big (*)(long long))cb)(3);
  CHECK(1, r.a == LL + 3);
  CHECK(2, r.b == LL + 4);
  CHECK(3, r.c == LL + 5);
  return 0;
}

long long call_mk_f2(const void* cb) {
  F2 r = ((F2 (*)(long long))cb)(3);
  CHECK(1, r.a == 1.5f);
  CHECK(2, r.b == 4.75f);
  return 0;
}

long long call_mk_f4(const void* cb) {
  F4 r = ((F4 (*)(long long))cb)(3);
  CHECK(1, r.a == 1.5f);
  CHECK(2, r.b == 1.75f);
  CHECK(3, r.c == 2.25f);
  CHECK(4, r.d == 5.5f);
  return 0;
}

long long call_mk_d2(const void* cb) {
  D2 r = ((D2 (*)(long long))cb)(3);
  CHECK(1, r.a == 1.5);
  CHECK(2, r.b == 1.0e10 + 3);
  return 0;
}

long long call_mk_d4(const void* cb) {
  D4 r = ((D4 (*)(long long))cb)(3);
  CHECK(1, r.a == 1.5);
  CHECK(2, r.b == 1.0e10);
  CHECK(3, r.c == -2.25);
  CHECK(4, r.d == 3.125);
  return 0;
}

long long call_mk_nest(const void* cb) {
  NestM r = ((NestM (*)(long long))cb)(3);
  CHECK(1, r.a.a == -2000000000 + 3);
  CHECK(2, r.a.b == 1.5f);
  CHECK(3, r.b == 1.0e10 + 3);
  return 0;
}

long long call_mk_exh(const void* cb) {
  Big r = ((Big (*)(long long, long long, long long, long long, long long, long long))cb)(1, 2, 3, 4, 5, 6);
  CHECK(1, r.a == 3);
  CHECK(2, r.b == 7);
  CHECK(3, r.c == 11);
  return 0;
}

long long call_combine(const void* cb) {
  Pair r = ((Pair (*)(Pair, int, Pair))cb)((Pair){10, 20}, 5, (Pair){100, 200});
  CHECK(1, r.a == 115);
  CHECK(2, r.b == 220);
  return 0;
}

/* Each callback builds a 20-element list: i + 210 and 20 come back, so the total is
   sum(i) + n * 230. */
long long call_many(const void* cb, long long n) {
  long long total = 0;
  for (long long i = 0; i < n; i++) {
    Pair r = ((Pair (*)(Pair))cb)((Pair){i, 20});
    total += r.a + r.b;
  }
  return total;
}
