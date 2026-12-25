typedef struct { long long a, b; } S16;
typedef struct { long long a, b, c; } S24;
S24 f(S16 s, long long k) { S24 r = {s.a, s.b, k}; return r; }
