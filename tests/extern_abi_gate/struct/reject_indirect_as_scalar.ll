; expect: parameter 2: i64 vs indirect
target triple = "unknown-unknown-unknown"
declare void @n(ptr sret([16 x i8]) align 8, i64)
