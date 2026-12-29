/* C function behind tests/extern_abi/closure_spec.spr: calls the function pointer it is given. */
typedef long long (*one_fn)(long long);

long long c_call_one(const void* f, long long a) { return ((one_fn)f)(a); }
