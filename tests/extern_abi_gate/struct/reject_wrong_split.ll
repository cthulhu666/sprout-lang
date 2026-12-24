; expect: parameter 2: i64 vs i32
target triple = "unknown-unknown-unknown"
declare { i64, i32 } @h(i64, i64)
