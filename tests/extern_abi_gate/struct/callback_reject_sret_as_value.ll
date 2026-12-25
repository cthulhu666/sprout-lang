; expect: parameter count 1 vs 2
target triple = "unknown-unknown-unknown"
define internal { i64, i64, i64 } @main.f$cb(i64 %a0) {
  ret { i64, i64, i64 } zeroinitializer
}
