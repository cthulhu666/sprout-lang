/* C functions behind tests/extern_abi/double_value.spr. */

double e2e_neg(double x) { return -x; }

double e2e_scale_n(double x, long long n) { return x * (double)n; }
