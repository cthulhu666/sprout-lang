/* The C half of struct_call_bench.spr: `wgpuDeviceSetLabel` in both shapes. Each adds the handle and
 * the length into `sink`, a volatile global, so a call has an effect that cannot be dropped. They live
 * in a translation unit of their own, so the compiler cannot inline them into the Sprout loop. */
#include <stdint.h>

typedef struct {
  const void* data;
  long long length;
} StringView;

static volatile long long sink;

void set_label(const void* device, StringView label) {
  sink += (long long)(intptr_t)device + label.length;
}

void set_label2(const void* device, const void* data, long long length) {
  (void)data;
  sink += (long long)(intptr_t)device + length;
}

long long bench_sink(void) {
  return sink;
}

void bench_sink_reset(void) {
  sink = 0;
}
