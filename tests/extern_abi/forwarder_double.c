/* C function behind tests/extern_abi/forwarder_double.spr. */

double e2e_fwd_scale(double x, long long n) { return x * (double)n; }
