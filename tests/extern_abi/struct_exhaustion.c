/* C functions behind tests/extern_abi/struct_exhaustion.spr: the register-exhaustion prototypes. */

typedef struct { long long a; long long b; } V16;
typedef struct { long long a; } V8;
typedef struct { double a; double b; } D2;
typedef struct { long long a; long long b; long long c; } L3;

long long ex1(long long a, long long b, long long c, long long d, long long e, V16 s, long long f) {
  long long want[] = {1, 2, 3, 4, 5, 6, 7, 8};
  long long got[] = {a, b, c, d, e, s.a, s.b, f};
  for (int i = 0; i < 8; i++)
    if (got[i] != want[i]) return i + 1;
  return 0;
}

long long ex2(long long a, long long b, long long c, long long d, long long e, long long f, V8 s) {
  long long want[] = {1, 2, 3, 4, 5, 6, 7};
  long long got[] = {a, b, c, d, e, f, s.a};
  for (int i = 0; i < 7; i++)
    if (got[i] != want[i]) return i + 1;
  return 0;
}

long long ex3(double a, double b, double c, double d, double e, double f, double g, D2 s) {
  double want[] = {1, 2, 3, 4, 5, 6, 7, 8, 9};
  double got[] = {a, b, c, d, e, f, g, s.a, s.b};
  for (int i = 0; i < 9; i++)
    if (got[i] != want[i]) return i + 1;
  return 0;
}

/* The fields are pair sums of the arguments, so a misplaced argument changes one. */
L3 ex4(long long a, long long b, long long c, long long d, long long e, long long f) {
  L3 r = {a + b, c + d, e + f};
  return r;
}

long long ex5(long long a, long long b, long long c, long long d, long long e, long long f, long long g, V16 s) {
  long long want[] = {1, 2, 3, 4, 5, 6, 7, 8, 9};
  long long got[] = {a, b, c, d, e, f, g, s.a, s.b};
  for (int i = 0; i < 9; i++)
    if (got[i] != want[i]) return i + 1;
  return 0;
}
