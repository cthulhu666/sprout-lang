/* C functions behind tests/extern_abi/closure_structs.spr: each calls the function pointer it is given with
   struct arguments, or collects a struct result, and returns 0, or the 1-based index of the first value that
   is wrong. The struct layouts are the Sprout `extern type`s' own. */
typedef struct { long long a, b; } Pair;
typedef struct { int a, b; } Small;
typedef struct { long long a, b, c; } Big;
typedef struct { double a, b; } D2;
typedef struct { int a; float b; } IF;

#define LL 1099511627776LL
#define CHECK(i, cond) do { if (!(cond)) return (i); } while (0)

long long call_pair(const void* f) { return ((long long (*)(Pair, int))f)((Pair){LL, LL + 1}, -5); }

long long call_small(const void* f) { return ((int (*)(Small))f)((Small){-2000000000, 7}); }

long long call_big(const void* f) { return ((long long (*)(Big, long long))f)((Big){LL, LL + 1, LL + 2}, 9); }

long long call_d2(const void* f) { return (long long)((double (*)(D2, double))f)((D2){1.5, 10000000000.0}, 0.25); }

long long call_mk_pair(const void* f) {
  Pair p = ((Pair (*)(long long))f)(5);
  CHECK(1, p.a == LL + 5);
  CHECK(2, p.b == LL + 6);
  return 0;
}

long long call_mk_big(const void* f) {
  Big b = ((Big (*)(long long))f)(3);
  CHECK(1, b.a == LL + 3);
  CHECK(2, b.b == LL + 4);
  CHECK(3, b.c == LL + 5);
  return 0;
}

long long call_mk_if(const void* f) {
  IF v = ((IF (*)(int))f)(4);
  CHECK(1, v.a == -2000000000 + 4);
  CHECK(2, v.b == 1.5f);
  return 0;
}
