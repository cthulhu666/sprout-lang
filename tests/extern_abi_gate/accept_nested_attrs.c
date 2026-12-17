typedef struct { long long a, b; } pair;
long long nested(long long x, void *p, pair *out) { (void)p; out->a = x; return x; }
