; expect: a C _Bool parameter needs i8 zeroext
target triple = "unknown-unknown-unknown"
declare i64 @flag_on(i8)
