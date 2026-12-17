/* C functions behind tests/extern_abi/double_roundtrip.spr: a `Double` crosses as a C double. */

double e2e_add(double a, double b) { return a + b; }

/* Integer and FP arguments interleaved: each class takes its own register sequence. */
double e2e_mix(long long n, double x, long long m, double y) {
  return (double)n * x + (double)m * y;
}

double e2e_id(double x) { return x; }
