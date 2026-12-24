/* C functions behind tests/extern_abi/struct_tco_loop.spr. */

typedef struct { long long a; long long b; } G;

long long tco_sum(G g) { return g.a + g.b; }

G tco_pair(long long n) {
  G g = {n, 2};
  return g;
}
