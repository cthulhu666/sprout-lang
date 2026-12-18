struct One { long long a; };
union U { long long i; double d; };
long long f1(struct One s) { return s.a; }
long long f2(union U u) { return u.i; }
