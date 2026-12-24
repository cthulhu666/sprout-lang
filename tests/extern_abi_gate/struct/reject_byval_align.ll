; expect: byval(24,4) vs byval(24,8)
target triple = "unknown-unknown-unknown"
declare i64 @g(ptr byval([24 x i8]) align 4)
