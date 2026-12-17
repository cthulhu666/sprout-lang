/* C functions behind tests/extern_abi/void_unit.spr. The void ones leave the return register
   undefined, so a caller that reads their result as an i64 reads garbage. */

static long long e2e_cell;

void e2e_store(long long n) { e2e_cell = n; }

void e2e_add_cell(long long n) { e2e_cell += n; }

void e2e_nop(void) {}

long long e2e_load(void) { return e2e_cell; }
