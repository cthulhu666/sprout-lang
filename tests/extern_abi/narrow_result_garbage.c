/* C function behind tests/extern_abi/narrow_result_garbage.spr: returns more than the caller reads. */

unsigned long long e2e_garbage(void) { return 0xFFFFFFFF000000FFull; }
