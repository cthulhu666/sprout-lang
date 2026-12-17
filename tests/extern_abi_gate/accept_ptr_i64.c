long long peek(void *p) { return *(long long *)p; }
long long poke(long long a, void *b) { (void)b; return a; }
void *get_ptr(void) { return 0; }
