/* C functions behind tests/extern_abi/closure_gc.spr: call the function pointer they are given. */
typedef long long (*one_fn)(long long);

long long c_call_one(const void* f, long long a) { return ((one_fn)f)(a); }

long long c_call_sum(const void* f, long long n) {
  long long total = 0;
  for (long long i = 0; i < n; i++) total += ((one_fn)f)(i);
  return total;
}
