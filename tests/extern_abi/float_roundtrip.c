/* C functions behind tests/extern_abi/float_roundtrip.spr: an `F32` crosses as a C float. */

float e2e_fhalf(float x) { return x * 0.5f; }

double e2e_fwiden(float x) { return x; }

float e2e_fthird(void) { return 1.0f / 3.0f; }

/* Integer, float and double arguments interleaved: each class takes its own registers. */
double e2e_fmix(long long n, float x, double d, float y) {
  return (double)n * x + d * y;
}

/* Seven floats: more than fit in the integer registers, all in FP registers. */
float e2e_fsum7(float a, float b, float c, float d, float e, float f, float g) {
  return a + b + c + d + e + f + g;
}
