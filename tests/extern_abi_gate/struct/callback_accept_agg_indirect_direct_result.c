typedef struct { long long a, b; } S16;
typedef struct { long long a, b, c; } S24;
S16 k(S16 s, S24 t) { (void)t; return s; }
