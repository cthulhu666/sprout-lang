; expect: sret(8,8) vs sret(24,8)
target triple = "unknown-unknown-unknown"
declare void @r(ptr sret([8 x i8]) align 8, i64)
