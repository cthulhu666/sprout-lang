/* C functions behind tests/extern_abi/struct_shapes.spr: each struct shape as an argument and a result. */
#include <stdint.h>
#include <string.h>

typedef struct { uint8_t a; } B1;
typedef struct { uint8_t a; uint8_t b; uint8_t c; } B3;
typedef struct { int8_t a; uint8_t b; int16_t c; } B4;
typedef struct { int32_t a; uint32_t b; int32_t c; } W3;
typedef struct { long long a; long long b; } L2;
typedef struct { long long a; long long b; long long c; } L3;
typedef struct { long long a; uint32_t b; } M16;
typedef struct { uint8_t a; long long b; uint8_t c; } S24;
typedef struct { const void * p; } P1;
typedef struct { const void * p; long long q; } P2;
typedef struct { float a; } F1;
typedef struct { float a; float b; } F2;
typedef struct { float a; float b; float c; } F3;
typedef struct { float a; float b; float c; float d; } F4;
typedef struct { float a; float b; float c; float d; float e; } F5;
typedef struct { double a; } D1;
typedef struct { double a; double b; } D2;
typedef struct { double a; double b; double c; } D3;
typedef struct { double a; double b; double c; double d; } D4;
typedef struct { float a; double b; } FD;
typedef struct { int32_t a; float b; } IF;
typedef struct { long long a; double b; } ID;
typedef struct { double a; long long b; } DI;
typedef struct { int8_t a; uint8_t b; int16_t c; uint32_t d; float e; } Mix5;
typedef struct { F2 a; F2 b; } Nest;
typedef struct { IF a; double b; } NestM;
typedef struct { B3 a; W3 b; } NestI;

long long p_B1(B1 s) {
  if (s.a != 200) return 1;
  return 0;
}
B1 r_B1(long long k) {
  B1 s;
  memset(&s, 0, sizeof s);
  s.a = (uint8_t)(200 + k);
  return s;
}

long long p_B3(B3 s) {
  if (s.a != 200) return 1;
  if (s.b != 201) return 2;
  if (s.c != 202) return 3;
  return 0;
}
B3 r_B3(long long k) {
  B3 s;
  memset(&s, 0, sizeof s);
  s.a = (uint8_t)(200 + k);
  s.b = (uint8_t)(201 + k);
  s.c = (uint8_t)(202 + k);
  return s;
}

long long p_B4(B4 s) {
  if (s.a != (-100)) return 1;
  if (s.b != 201) return 2;
  if (s.c != (-29998)) return 3;
  return 0;
}
B4 r_B4(long long k) {
  B4 s;
  memset(&s, 0, sizeof s);
  s.a = (int8_t)((-100) + k);
  s.b = (uint8_t)(201 + k);
  s.c = (int16_t)((-29998) + k);
  return s;
}

long long p_W3(W3 s) {
  if (s.a != (-2000000000)) return 1;
  if (s.b != 4000000001U) return 2;
  if (s.c != (-1999999998)) return 3;
  return 0;
}
W3 r_W3(long long k) {
  W3 s;
  memset(&s, 0, sizeof s);
  s.a = (int32_t)((-2000000000) + k);
  s.b = (uint32_t)(4000000001U + k);
  s.c = (int32_t)((-1999999998) + k);
  return s;
}

long long p_L2(L2 s) {
  if (s.a != 1099511627776LL) return 1;
  if (s.b != 1099511627777LL) return 2;
  return 0;
}
L2 r_L2(long long k) {
  L2 s;
  memset(&s, 0, sizeof s);
  s.a = (long long)(1099511627776LL + k);
  s.b = (long long)(1099511627777LL + k);
  return s;
}

long long p_L3(L3 s) {
  if (s.a != 1099511627776LL) return 1;
  if (s.b != 1099511627777LL) return 2;
  if (s.c != 1099511627778LL) return 3;
  return 0;
}
L3 r_L3(long long k) {
  L3 s;
  memset(&s, 0, sizeof s);
  s.a = (long long)(1099511627776LL + k);
  s.b = (long long)(1099511627777LL + k);
  s.c = (long long)(1099511627778LL + k);
  return s;
}

long long p_M16(M16 s) {
  if (s.a != 1099511627776LL) return 1;
  if (s.b != 4000000001U) return 2;
  return 0;
}
M16 r_M16(long long k) {
  M16 s;
  memset(&s, 0, sizeof s);
  s.a = (long long)(1099511627776LL + k);
  s.b = (uint32_t)(4000000001U + k);
  return s;
}

long long p_S24(S24 s) {
  if (s.a != 200) return 1;
  if (s.b != 1099511627777LL) return 2;
  if (s.c != 202) return 3;
  return 0;
}
S24 r_S24(long long k) {
  S24 s;
  memset(&s, 0, sizeof s);
  s.a = (uint8_t)(200 + k);
  s.b = (long long)(1099511627777LL + k);
  s.c = (uint8_t)(202 + k);
  return s;
}

long long p_P1(P1 s) {
  if (s.p != (const void *)4096) return 1;
  return 0;
}
P1 r_P1(long long k) {
  P1 s;
  memset(&s, 0, sizeof s);
  s.p = (const void *)(4096 + k);
  return s;
}

long long p_P2(P2 s) {
  if (s.p != (const void *)4096) return 1;
  if (s.q != 1099511627777LL) return 2;
  return 0;
}
P2 r_P2(long long k) {
  P2 s;
  memset(&s, 0, sizeof s);
  s.p = (const void *)(4096 + k);
  s.q = (long long)(1099511627777LL + k);
  return s;
}

long long p_F1(F1 s) {
  if (s.a != 1.5f) return 1;
  return 0;
}
F1 r_F1(long long k) {
  F1 s;
  memset(&s, 0, sizeof s);
  s.a = 1.5f + (float)k;
  return s;
}

long long p_F2(F2 s) {
  if (s.a != 1.5f) return 1;
  if (s.b != 1.75f) return 2;
  return 0;
}
F2 r_F2(long long k) {
  F2 s;
  memset(&s, 0, sizeof s);
  s.a = 1.5f + (float)k;
  s.b = 1.75f + (float)k;
  return s;
}

long long p_F3(F3 s) {
  if (s.a != 1.5f) return 1;
  if (s.b != 1.75f) return 2;
  if (s.c != 2.0f) return 3;
  return 0;
}
F3 r_F3(long long k) {
  F3 s;
  memset(&s, 0, sizeof s);
  s.a = 1.5f + (float)k;
  s.b = 1.75f + (float)k;
  s.c = 2.0f + (float)k;
  return s;
}

long long p_F4(F4 s) {
  if (s.a != 1.5f) return 1;
  if (s.b != 1.75f) return 2;
  if (s.c != 2.0f) return 3;
  if (s.d != 2.25f) return 4;
  return 0;
}
F4 r_F4(long long k) {
  F4 s;
  memset(&s, 0, sizeof s);
  s.a = 1.5f + (float)k;
  s.b = 1.75f + (float)k;
  s.c = 2.0f + (float)k;
  s.d = 2.25f + (float)k;
  return s;
}

long long p_F5(F5 s) {
  if (s.a != 1.5f) return 1;
  if (s.b != 1.75f) return 2;
  if (s.c != 2.0f) return 3;
  if (s.d != 2.25f) return 4;
  if (s.e != 2.5f) return 5;
  return 0;
}
F5 r_F5(long long k) {
  F5 s;
  memset(&s, 0, sizeof s);
  s.a = 1.5f + (float)k;
  s.b = 1.75f + (float)k;
  s.c = 2.0f + (float)k;
  s.d = 2.25f + (float)k;
  s.e = 2.5f + (float)k;
  return s;
}

long long p_D1(D1 s) {
  if (s.a != 2.25) return 1;
  return 0;
}
D1 r_D1(long long k) {
  D1 s;
  memset(&s, 0, sizeof s);
  s.a = 2.25 + (double)k;
  return s;
}

long long p_D2(D2 s) {
  if (s.a != 2.25) return 1;
  if (s.b != 2.75) return 2;
  return 0;
}
D2 r_D2(long long k) {
  D2 s;
  memset(&s, 0, sizeof s);
  s.a = 2.25 + (double)k;
  s.b = 2.75 + (double)k;
  return s;
}

long long p_D3(D3 s) {
  if (s.a != 2.25) return 1;
  if (s.b != 2.75) return 2;
  if (s.c != 3.25) return 3;
  return 0;
}
D3 r_D3(long long k) {
  D3 s;
  memset(&s, 0, sizeof s);
  s.a = 2.25 + (double)k;
  s.b = 2.75 + (double)k;
  s.c = 3.25 + (double)k;
  return s;
}

long long p_D4(D4 s) {
  if (s.a != 2.25) return 1;
  if (s.b != 2.75) return 2;
  if (s.c != 3.25) return 3;
  if (s.d != 3.75) return 4;
  return 0;
}
D4 r_D4(long long k) {
  D4 s;
  memset(&s, 0, sizeof s);
  s.a = 2.25 + (double)k;
  s.b = 2.75 + (double)k;
  s.c = 3.25 + (double)k;
  s.d = 3.75 + (double)k;
  return s;
}

long long p_FD(FD s) {
  if (s.a != 1.5f) return 1;
  if (s.b != 2.75) return 2;
  return 0;
}
FD r_FD(long long k) {
  FD s;
  memset(&s, 0, sizeof s);
  s.a = 1.5f + (float)k;
  s.b = 2.75 + (double)k;
  return s;
}

long long p_IF(IF s) {
  if (s.a != (-2000000000)) return 1;
  if (s.b != 1.75f) return 2;
  return 0;
}
IF r_IF(long long k) {
  IF s;
  memset(&s, 0, sizeof s);
  s.a = (int32_t)((-2000000000) + k);
  s.b = 1.75f + (float)k;
  return s;
}

long long p_ID(ID s) {
  if (s.a != 1099511627776LL) return 1;
  if (s.b != 2.75) return 2;
  return 0;
}
ID r_ID(long long k) {
  ID s;
  memset(&s, 0, sizeof s);
  s.a = (long long)(1099511627776LL + k);
  s.b = 2.75 + (double)k;
  return s;
}

long long p_DI(DI s) {
  if (s.a != 2.25) return 1;
  if (s.b != 1099511627777LL) return 2;
  return 0;
}
DI r_DI(long long k) {
  DI s;
  memset(&s, 0, sizeof s);
  s.a = 2.25 + (double)k;
  s.b = (long long)(1099511627777LL + k);
  return s;
}

long long p_Mix5(Mix5 s) {
  if (s.a != (-100)) return 1;
  if (s.b != 201) return 2;
  if (s.c != (-29998)) return 3;
  if (s.d != 4000000003U) return 4;
  if (s.e != 2.5f) return 5;
  return 0;
}
Mix5 r_Mix5(long long k) {
  Mix5 s;
  memset(&s, 0, sizeof s);
  s.a = (int8_t)((-100) + k);
  s.b = (uint8_t)(201 + k);
  s.c = (int16_t)((-29998) + k);
  s.d = (uint32_t)(4000000003U + k);
  s.e = 2.5f + (float)k;
  return s;
}

long long p_Nest(Nest s) {
  if (s.a.a != 1.5f) return 1;
  if (s.a.b != 1.75f) return 2;
  if (s.b.a != 2.0f) return 3;
  if (s.b.b != 2.25f) return 4;
  return 0;
}
Nest r_Nest(long long k) {
  Nest s;
  memset(&s, 0, sizeof s);
  s.a.a = 1.5f + (float)k;
  s.a.b = 1.75f + (float)k;
  s.b.a = 2.0f + (float)k;
  s.b.b = 2.25f + (float)k;
  return s;
}

long long p_NestM(NestM s) {
  if (s.a.a != (-2000000000)) return 1;
  if (s.a.b != 1.75f) return 2;
  if (s.b != 3.25) return 3;
  return 0;
}
NestM r_NestM(long long k) {
  NestM s;
  memset(&s, 0, sizeof s);
  s.a.a = (int32_t)((-2000000000) + k);
  s.a.b = 1.75f + (float)k;
  s.b = 3.25 + (double)k;
  return s;
}

long long p_NestI(NestI s) {
  if (s.a.a != 200) return 1;
  if (s.a.b != 201) return 2;
  if (s.a.c != 202) return 3;
  if (s.b.a != (-1999999997)) return 4;
  if (s.b.b != 4000000004U) return 5;
  if (s.b.c != (-1999999995)) return 6;
  return 0;
}
NestI r_NestI(long long k) {
  NestI s;
  memset(&s, 0, sizeof s);
  s.a.a = (uint8_t)(200 + k);
  s.a.b = (uint8_t)(201 + k);
  s.a.c = (uint8_t)(202 + k);
  s.b.a = (int32_t)((-1999999997) + k);
  s.b.b = (uint32_t)(4000000004U + k);
  s.b.c = (int32_t)((-1999999995) + k);
  return s;
}

