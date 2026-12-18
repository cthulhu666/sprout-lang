/* C function behind tests/extern_abi/narrow_arg_extension.spr: reads a narrow argument as a 64-bit one. */

long long e2e_low32(long long x) { return x & 0xFFFFFFFF; }
