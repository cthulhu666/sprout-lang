; expect: parameter 1: [2 x i64]:alignstack(8) vs [2 x float]:alignstack(8)
target triple = "unknown-unknown-unknown"
declare i64 @f([2 x i64] alignstack(8))
