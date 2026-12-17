; expect: @scale: sprout i64(double) vs clang i64(i64) [reject_double_vs_i64.c]: parameter 1: double vs i64
target triple = "unknown-unknown-unknown"
declare i64 @scale(double)
