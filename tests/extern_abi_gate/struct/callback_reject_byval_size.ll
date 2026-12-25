; expect: parameter 1: byval(24,8) vs byval(32,8)
target triple = "unknown-unknown-unknown"
define internal i64 @main.f$cb(ptr byval([24 x i8]) align 8 %a0$p) {
  ret i64 0
}
