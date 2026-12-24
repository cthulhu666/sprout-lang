/* C functions behind tests/extern_abi/struct_gc_nested.spr. */

typedef struct { long long a; double b; } Inner;
typedef struct { Inner i; long long c; } Mid;
typedef struct { Mid m; Inner j; double d; } Outer;

/* Every field is a function of k; `weight` in the Sprout file sums them the same way. */
Outer gc_make(long long k) {
  Outer o = {{{k, 1.0}, k + 1}, {k + 2, 2.0}, 3.0};
  return o;
}

long long gc_weight(Outer o) { return o.m.i.a + o.m.c + o.j.a + (long long)(o.m.i.b + o.j.b + o.d); }
