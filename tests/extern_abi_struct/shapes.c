/* Struct-by-value fixture of the extern ABI gate (docs/c-structs-v0.md §4.8): every prototype
   gets a trivial body so clang emits the lowering it chooses for the target. Fixed-width types
   only (`long` is 32-bit on Windows). tests/extern_abi_struct/shapes.spr declares the same
   structs and prototypes in Sprout. Generated once; edit both files together. */
#include <stdint.h>

typedef struct { uint8_t a; } Sz1;
typedef struct { uint8_t a; uint8_t b; } Sz2;
typedef struct { uint8_t a; uint8_t b; uint8_t c; } Sz3;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; } Sz4;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; } Sz5;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; } Sz6;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; } Sz7;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; } Sz8;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; } Sz9;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; } Sz10;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; } Sz11;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; } Sz12;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; } Sz13;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; } Sz14;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; uint8_t o; } Sz15;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; uint8_t o; uint8_t p; } Sz16;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; uint8_t o; uint8_t p; uint8_t q; } Sz17;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; uint8_t o; uint8_t p; uint8_t q; uint8_t r; } Sz18;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; uint8_t o; uint8_t p; uint8_t q; uint8_t r; uint8_t s; } Sz19;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; uint8_t o; uint8_t p; uint8_t q; uint8_t r; uint8_t s; uint8_t t; } Sz20;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; uint8_t o; uint8_t p; uint8_t q; uint8_t r; uint8_t s; uint8_t t; uint8_t u; } Sz21;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; uint8_t o; uint8_t p; uint8_t q; uint8_t r; uint8_t s; uint8_t t; uint8_t u; uint8_t v; } Sz22;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; uint8_t o; uint8_t p; uint8_t q; uint8_t r; uint8_t s; uint8_t t; uint8_t u; uint8_t v; uint8_t w; } Sz23;
typedef struct { uint8_t a; uint8_t b; uint8_t c; uint8_t d; uint8_t e; uint8_t f; uint8_t g; uint8_t h; uint8_t i; uint8_t j; uint8_t k; uint8_t l; uint8_t m; uint8_t n; uint8_t o; uint8_t p; uint8_t q; uint8_t r; uint8_t s; uint8_t t; uint8_t u; uint8_t v; uint8_t w; uint8_t x; } Sz24;
typedef struct { uint8_t a; } Al1;
typedef struct { uint16_t a; } Al2;
typedef struct { uint32_t a; } Al4;
typedef struct { int64_t a; } Al8;
typedef struct { int64_t a; int64_t b; } Al16;
typedef struct { int64_t a; int64_t b; int64_t c; } Al24;
typedef struct { uint16_t a; uint16_t b; uint16_t c; } H3;
typedef struct { uint32_t a; uint32_t b; uint32_t c; } W3;
typedef struct { uint32_t a; uint32_t b; uint32_t c; uint32_t d; } W4;
typedef struct { uint32_t a; uint32_t b; uint32_t c; uint32_t d; uint32_t e; } W5;
typedef struct { uint32_t a; uint32_t b; uint32_t c; uint32_t d; uint32_t e; uint32_t f; } W6;
typedef struct { uint32_t a; uint16_t b; } Mix6;
typedef struct { int64_t a; uint32_t b; } Mix12;
typedef struct { float a; } F1;
typedef struct { double a; } D1;
typedef struct { float a; float b; } F2;
typedef struct { double a; double b; } D2;
typedef struct { float a; float b; float c; } F3;
typedef struct { double a; double b; double c; } D3;
typedef struct { float a; float b; float c; float d; } F4;
typedef struct { double a; double b; double c; double d; } D4;
typedef struct { float a; float b; float c; float d; float e; } F5;
typedef struct { double a; double b; double c; double d; double e; } D5;
typedef struct { float a; uint32_t b; } FI;
typedef struct { uint32_t a; float b; } IF;
typedef struct { double a; int64_t b; } DI;
typedef struct { int64_t a; double b; } ID;
typedef struct { uint32_t a; double b; } ID4;
typedef struct { float a; float b; uint32_t c; } FFI;
typedef struct { float a; double b; } FD;
typedef struct { double a; float b; } DF;
typedef struct { float a; float b; double c; } FFD;
typedef struct { double a; float b; float c; } DFF;
typedef struct { float a; uint32_t b; float c; uint32_t d; } FIFI;
typedef struct { float a; float b; float c; uint32_t d; } FFFI;
typedef struct { void * a; float b; } PF;
typedef struct { float a; void * b; } FP;
typedef struct { double a; void * b; } DP;
typedef struct { void * a; double b; } PD;
typedef struct { F2 a; F2 b; } NestF;
typedef struct { F2 a; F1 b; } NestF3;
typedef struct { F2 a; uint32_t b; } NestFI;
typedef struct { Al8 a; Al4 b; } NestI;
typedef struct { D2 a; double b; } NestD;
typedef struct { FI a; double b; } NestM;
typedef struct { Al4 a; Al4 b; } NestP;
typedef struct { NestF a; D1 b; } NestDeep;
typedef struct { void * a; } P1;
typedef struct { void * a; void * b; } P2;
typedef struct { void * a; int64_t b; } PI;
typedef struct { char const * data; uint64_t length; } StringView;
typedef struct { uint64_t id; } Future;
typedef struct { void const * next; uint32_t mode; void * callback; void * userdata1; void * userdata2; } CallbackInfo;

int64_t p_Sz1(Sz1 s) { (void)s; return 0; }
Sz1 r_Sz1(int64_t x) { (void)x; Sz1 r = {0}; return r; }
int64_t p_Sz2(Sz2 s) { (void)s; return 0; }
Sz2 r_Sz2(int64_t x) { (void)x; Sz2 r = {0}; return r; }
int64_t p_Sz3(Sz3 s) { (void)s; return 0; }
Sz3 r_Sz3(int64_t x) { (void)x; Sz3 r = {0}; return r; }
int64_t p_Sz4(Sz4 s) { (void)s; return 0; }
Sz4 r_Sz4(int64_t x) { (void)x; Sz4 r = {0}; return r; }
int64_t p_Sz5(Sz5 s) { (void)s; return 0; }
Sz5 r_Sz5(int64_t x) { (void)x; Sz5 r = {0}; return r; }
int64_t p_Sz6(Sz6 s) { (void)s; return 0; }
Sz6 r_Sz6(int64_t x) { (void)x; Sz6 r = {0}; return r; }
int64_t p_Sz7(Sz7 s) { (void)s; return 0; }
Sz7 r_Sz7(int64_t x) { (void)x; Sz7 r = {0}; return r; }
int64_t p_Sz8(Sz8 s) { (void)s; return 0; }
Sz8 r_Sz8(int64_t x) { (void)x; Sz8 r = {0}; return r; }
int64_t p_Sz9(Sz9 s) { (void)s; return 0; }
Sz9 r_Sz9(int64_t x) { (void)x; Sz9 r = {0}; return r; }
int64_t p_Sz10(Sz10 s) { (void)s; return 0; }
Sz10 r_Sz10(int64_t x) { (void)x; Sz10 r = {0}; return r; }
int64_t p_Sz11(Sz11 s) { (void)s; return 0; }
Sz11 r_Sz11(int64_t x) { (void)x; Sz11 r = {0}; return r; }
int64_t p_Sz12(Sz12 s) { (void)s; return 0; }
Sz12 r_Sz12(int64_t x) { (void)x; Sz12 r = {0}; return r; }
int64_t p_Sz13(Sz13 s) { (void)s; return 0; }
Sz13 r_Sz13(int64_t x) { (void)x; Sz13 r = {0}; return r; }
int64_t p_Sz14(Sz14 s) { (void)s; return 0; }
Sz14 r_Sz14(int64_t x) { (void)x; Sz14 r = {0}; return r; }
int64_t p_Sz15(Sz15 s) { (void)s; return 0; }
Sz15 r_Sz15(int64_t x) { (void)x; Sz15 r = {0}; return r; }
int64_t p_Sz16(Sz16 s) { (void)s; return 0; }
Sz16 r_Sz16(int64_t x) { (void)x; Sz16 r = {0}; return r; }
int64_t p_Sz17(Sz17 s) { (void)s; return 0; }
Sz17 r_Sz17(int64_t x) { (void)x; Sz17 r = {0}; return r; }
int64_t p_Sz18(Sz18 s) { (void)s; return 0; }
Sz18 r_Sz18(int64_t x) { (void)x; Sz18 r = {0}; return r; }
int64_t p_Sz19(Sz19 s) { (void)s; return 0; }
Sz19 r_Sz19(int64_t x) { (void)x; Sz19 r = {0}; return r; }
int64_t p_Sz20(Sz20 s) { (void)s; return 0; }
Sz20 r_Sz20(int64_t x) { (void)x; Sz20 r = {0}; return r; }
int64_t p_Sz21(Sz21 s) { (void)s; return 0; }
Sz21 r_Sz21(int64_t x) { (void)x; Sz21 r = {0}; return r; }
int64_t p_Sz22(Sz22 s) { (void)s; return 0; }
Sz22 r_Sz22(int64_t x) { (void)x; Sz22 r = {0}; return r; }
int64_t p_Sz23(Sz23 s) { (void)s; return 0; }
Sz23 r_Sz23(int64_t x) { (void)x; Sz23 r = {0}; return r; }
int64_t p_Sz24(Sz24 s) { (void)s; return 0; }
Sz24 r_Sz24(int64_t x) { (void)x; Sz24 r = {0}; return r; }
int64_t p_Al1(Al1 s) { (void)s; return 0; }
Al1 r_Al1(int64_t x) { (void)x; Al1 r = {0}; return r; }
int64_t p_Al2(Al2 s) { (void)s; return 0; }
Al2 r_Al2(int64_t x) { (void)x; Al2 r = {0}; return r; }
int64_t p_Al4(Al4 s) { (void)s; return 0; }
Al4 r_Al4(int64_t x) { (void)x; Al4 r = {0}; return r; }
int64_t p_Al8(Al8 s) { (void)s; return 0; }
Al8 r_Al8(int64_t x) { (void)x; Al8 r = {0}; return r; }
int64_t p_Al16(Al16 s) { (void)s; return 0; }
Al16 r_Al16(int64_t x) { (void)x; Al16 r = {0}; return r; }
int64_t p_Al24(Al24 s) { (void)s; return 0; }
Al24 r_Al24(int64_t x) { (void)x; Al24 r = {0}; return r; }
int64_t p_H3(H3 s) { (void)s; return 0; }
H3 r_H3(int64_t x) { (void)x; H3 r = {0}; return r; }
int64_t p_W3(W3 s) { (void)s; return 0; }
W3 r_W3(int64_t x) { (void)x; W3 r = {0}; return r; }
int64_t p_W4(W4 s) { (void)s; return 0; }
W4 r_W4(int64_t x) { (void)x; W4 r = {0}; return r; }
int64_t p_W5(W5 s) { (void)s; return 0; }
W5 r_W5(int64_t x) { (void)x; W5 r = {0}; return r; }
int64_t p_W6(W6 s) { (void)s; return 0; }
W6 r_W6(int64_t x) { (void)x; W6 r = {0}; return r; }
int64_t p_Mix6(Mix6 s) { (void)s; return 0; }
Mix6 r_Mix6(int64_t x) { (void)x; Mix6 r = {0}; return r; }
int64_t p_Mix12(Mix12 s) { (void)s; return 0; }
Mix12 r_Mix12(int64_t x) { (void)x; Mix12 r = {0}; return r; }
int64_t p_F1(F1 s) { (void)s; return 0; }
F1 r_F1(int64_t x) { (void)x; F1 r = {0}; return r; }
int64_t p_D1(D1 s) { (void)s; return 0; }
D1 r_D1(int64_t x) { (void)x; D1 r = {0}; return r; }
int64_t p_F2(F2 s) { (void)s; return 0; }
F2 r_F2(int64_t x) { (void)x; F2 r = {0}; return r; }
int64_t p_D2(D2 s) { (void)s; return 0; }
D2 r_D2(int64_t x) { (void)x; D2 r = {0}; return r; }
int64_t p_F3(F3 s) { (void)s; return 0; }
F3 r_F3(int64_t x) { (void)x; F3 r = {0}; return r; }
int64_t p_D3(D3 s) { (void)s; return 0; }
D3 r_D3(int64_t x) { (void)x; D3 r = {0}; return r; }
int64_t p_F4(F4 s) { (void)s; return 0; }
F4 r_F4(int64_t x) { (void)x; F4 r = {0}; return r; }
int64_t p_D4(D4 s) { (void)s; return 0; }
D4 r_D4(int64_t x) { (void)x; D4 r = {0}; return r; }
int64_t p_F5(F5 s) { (void)s; return 0; }
F5 r_F5(int64_t x) { (void)x; F5 r = {0}; return r; }
int64_t p_D5(D5 s) { (void)s; return 0; }
D5 r_D5(int64_t x) { (void)x; D5 r = {0}; return r; }
int64_t p_FI(FI s) { (void)s; return 0; }
FI r_FI(int64_t x) { (void)x; FI r = {0}; return r; }
int64_t p_IF(IF s) { (void)s; return 0; }
IF r_IF(int64_t x) { (void)x; IF r = {0}; return r; }
int64_t p_DI(DI s) { (void)s; return 0; }
DI r_DI(int64_t x) { (void)x; DI r = {0}; return r; }
int64_t p_ID(ID s) { (void)s; return 0; }
ID r_ID(int64_t x) { (void)x; ID r = {0}; return r; }
int64_t p_ID4(ID4 s) { (void)s; return 0; }
ID4 r_ID4(int64_t x) { (void)x; ID4 r = {0}; return r; }
int64_t p_FFI(FFI s) { (void)s; return 0; }
FFI r_FFI(int64_t x) { (void)x; FFI r = {0}; return r; }
int64_t p_FD(FD s) { (void)s; return 0; }
FD r_FD(int64_t x) { (void)x; FD r = {0}; return r; }
int64_t p_DF(DF s) { (void)s; return 0; }
DF r_DF(int64_t x) { (void)x; DF r = {0}; return r; }
int64_t p_FFD(FFD s) { (void)s; return 0; }
FFD r_FFD(int64_t x) { (void)x; FFD r = {0}; return r; }
int64_t p_DFF(DFF s) { (void)s; return 0; }
DFF r_DFF(int64_t x) { (void)x; DFF r = {0}; return r; }
int64_t p_FIFI(FIFI s) { (void)s; return 0; }
FIFI r_FIFI(int64_t x) { (void)x; FIFI r = {0}; return r; }
int64_t p_FFFI(FFFI s) { (void)s; return 0; }
FFFI r_FFFI(int64_t x) { (void)x; FFFI r = {0}; return r; }
int64_t p_PF(PF s) { (void)s; return 0; }
PF r_PF(int64_t x) { (void)x; PF r = {0}; return r; }
int64_t p_FP(FP s) { (void)s; return 0; }
FP r_FP(int64_t x) { (void)x; FP r = {0}; return r; }
int64_t p_DP(DP s) { (void)s; return 0; }
DP r_DP(int64_t x) { (void)x; DP r = {0}; return r; }
int64_t p_PD(PD s) { (void)s; return 0; }
PD r_PD(int64_t x) { (void)x; PD r = {0}; return r; }
int64_t p_NestF(NestF s) { (void)s; return 0; }
NestF r_NestF(int64_t x) { (void)x; NestF r = {0}; return r; }
int64_t p_NestF3(NestF3 s) { (void)s; return 0; }
NestF3 r_NestF3(int64_t x) { (void)x; NestF3 r = {0}; return r; }
int64_t p_NestFI(NestFI s) { (void)s; return 0; }
NestFI r_NestFI(int64_t x) { (void)x; NestFI r = {0}; return r; }
int64_t p_NestI(NestI s) { (void)s; return 0; }
NestI r_NestI(int64_t x) { (void)x; NestI r = {0}; return r; }
int64_t p_NestD(NestD s) { (void)s; return 0; }
NestD r_NestD(int64_t x) { (void)x; NestD r = {0}; return r; }
int64_t p_NestM(NestM s) { (void)s; return 0; }
NestM r_NestM(int64_t x) { (void)x; NestM r = {0}; return r; }
int64_t p_NestP(NestP s) { (void)s; return 0; }
NestP r_NestP(int64_t x) { (void)x; NestP r = {0}; return r; }
int64_t p_NestDeep(NestDeep s) { (void)s; return 0; }
NestDeep r_NestDeep(int64_t x) { (void)x; NestDeep r = {0}; return r; }
int64_t p_P1(P1 s) { (void)s; return 0; }
P1 r_P1(int64_t x) { (void)x; P1 r = {0}; return r; }
int64_t p_P2(P2 s) { (void)s; return 0; }
P2 r_P2(int64_t x) { (void)x; P2 r = {0}; return r; }
int64_t p_PI(PI s) { (void)s; return 0; }
PI r_PI(int64_t x) { (void)x; PI r = {0}; return r; }
int64_t p_StringView(StringView s) { (void)s; return 0; }
StringView r_StringView(int64_t x) { (void)x; StringView r = {0}; return r; }
int64_t p_Future(Future s) { (void)s; return 0; }
Future r_Future(int64_t x) { (void)x; Future r = {0}; return r; }
int64_t p_CallbackInfo(CallbackInfo s) { (void)s; return 0; }
CallbackInfo r_CallbackInfo(int64_t x) { (void)x; CallbackInfo r = {0}; return r; }
int64_t ex_six_ints_then_8(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, Al8 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; return 0; }
int64_t ex_six_ints_then_4(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, Al4 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; return 0; }
int64_t ex_six_ints_then_16(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, Al16 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; return 0; }
int64_t ex_five_ints_then_16(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, Al16 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)s; return 0; }
int64_t ex_five_ints_16_then_int(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, Al16 s, int64_t t) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)s; (void)t; return 0; }
int64_t ex_five_ints_then_16_sv(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, StringView s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)s; return 0; }
int64_t ex_seven_dbl_then_D2(double d0, double d1, double d2, double d3, double d4, double d5, double d6, D2 s) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)s; return 0; }
int64_t ex_seven_dbl_then_D1(double d0, double d1, double d2, double d3, double d4, double d5, double d6, D1 s) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)s; return 0; }
int64_t ex_seven_dbl_D2_then_dbl(double d0, double d1, double d2, double d3, double d4, double d5, double d6, D2 s, double e) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)s; (void)e; return 0; }
int64_t ex_eight_dbl_then_D1(double d0, double d1, double d2, double d3, double d4, double d5, double d6, double d7, D1 s) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)d7; (void)s; return 0; }
int64_t ex_eight_dbl_then_D2(double d0, double d1, double d2, double d3, double d4, double d5, double d6, double d7, D2 s) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)d7; (void)s; return 0; }
int64_t ex_seven_dbl_then_F2(double d0, double d1, double d2, double d3, double d4, double d5, double d6, F2 s) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)s; return 0; }
int64_t ex_seven_dbl_then_F3(double d0, double d1, double d2, double d3, double d4, double d5, double d6, F3 s) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)s; return 0; }
int64_t ex_seven_dbl_then_FI(double d0, double d1, double d2, double d3, double d4, double d5, double d6, FI s) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)s; return 0; }
int64_t ex_seven_dbl_then_DI(double d0, double d1, double d2, double d3, double d4, double d5, double d6, DI s) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)s; return 0; }
int64_t ex_six_dbl_then_D2_D2(double d0, double d1, double d2, double d3, double d4, double d5, D2 s, D2 t) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)s; (void)t; return 0; }
Al24 ex_sret_six_ints(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; Al24 r = {0}; return r; }
Al24 ex_sret_five_ints(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; Al24 r = {0}; return r; }
Al24 ex_sret_five_ints_then_8(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, Al8 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)s; Al24 r = {0}; return r; }
Al24 ex_sret_five_ints_then_16(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, Al16 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)s; Al24 r = {0}; return r; }
Al16 ex_ret16_six_ints(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; Al16 r = {0}; return r; }
Al16 ex_ret16_six_ints_then_8(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, Al8 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; Al16 r = {0}; return r; }
int64_t ex_seven_ints_then_16(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, int64_t i6, Al16 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)i6; (void)s; return 0; }
int64_t ex_seven_ints_then_16_then_int(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, int64_t i6, Al16 s, int64_t t) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)i6; (void)s; (void)t; return 0; }
int64_t ex_eight_ints_then_8(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, int64_t i6, int64_t i7, Al8 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)i6; (void)i7; (void)s; return 0; }
int64_t ex_eight_ints_then_24(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, int64_t i6, int64_t i7, Al24 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)i6; (void)i7; (void)s; return 0; }
int64_t ex_seven_ints_then_24(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, int64_t i6, Al24 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)i6; (void)s; return 0; }
int64_t ex_float_then_F2(float x, F2 s) { (void)x; (void)s; return 0; }
int64_t ex_float_then_FI(float x, FI s) { (void)x; (void)s; return 0; }
int64_t ex_int_then_FI_then_D1(int64_t x, FI s, D1 t) { (void)x; (void)s; (void)t; return 0; }
int64_t ex_six_ints_then_FI_FI(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, FI s, FI t) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; (void)t; return 0; }
int64_t ex_five_ints_then_DI(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, DI s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)s; return 0; }
int64_t ex_two_structs(StringView s, Future t, F2 u) { (void)s; (void)t; (void)u; return 0; }
int64_t ex_struct_then_ints(W3 s, int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5) { (void)s; (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; return 0; }
FI ex_ret_FI_with_ptr(void * p, FI s) { (void)p; (void)s; FI r = {0}; return r; }
StringView ex_ret_StringView_with_info(void * p, CallbackInfo i) { (void)p; (void)i; StringView r = {0}; return r; }
int64_t ex_narrow_then_Sz3(uint32_t a, uint32_t b, Sz3 s) { (void)a; (void)b; (void)s; return 0; }
F2 ex_float_scalar_ret_F2(double x) { (void)x; F2 r = {0}; return r; }
int64_t ex_six_ints_then_P1(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, P1 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; return 0; }
int64_t ex_six_ints_then_P2(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, P2 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; return 0; }
int64_t ex_six_ints_then_F2(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, F2 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; return 0; }
int64_t ex_six_ints_then_Sz3(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, Sz3 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; return 0; }
int64_t ex_six_ints_then_Sz8b(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, Sz8 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; return 0; }
int64_t ex_six_ints_then_FI(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, FI s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)s; return 0; }
int64_t ex_five_ints_then_P2(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, P2 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)s; return 0; }
int64_t ex_six_ints_eight_dbl_then_F2(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, double d0, double d1, double d2, double d3, double d4, double d5, double d6, double d7, F2 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)d7; (void)s; return 0; }
int64_t ex_six_ints_eight_dbl_then_F3(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, double d0, double d1, double d2, double d3, double d4, double d5, double d6, double d7, F3 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)d7; (void)s; return 0; }
int64_t ex_six_ints_eight_dbl_then_D1(int64_t i0, int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, double d0, double d1, double d2, double d3, double d4, double d5, double d6, double d7, D1 s) { (void)i0; (void)i1; (void)i2; (void)i3; (void)i4; (void)i5; (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)d7; (void)s; return 0; }
int64_t ex_eight_dbl_then_D1_then_int(double d0, double d1, double d2, double d3, double d4, double d5, double d6, double d7, D1 s, int64_t t) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)d7; (void)s; (void)t; return 0; }
int64_t ex_seven_dbl_then_F1(double d0, double d1, double d2, double d3, double d4, double d5, double d6, F1 s) { (void)d0; (void)d1; (void)d2; (void)d3; (void)d4; (void)d5; (void)d6; (void)s; return 0; }
void ex_void_result(StringView s) { (void)s; }
void ex_void_Sz24(Al24 s) { (void)s; }
