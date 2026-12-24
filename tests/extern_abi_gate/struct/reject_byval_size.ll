; expect: byval(16,8) vs byval(24,8)
target triple = "unknown-unknown-unknown"
declare i64 @g(ptr byval([16 x i8]) align 8)
