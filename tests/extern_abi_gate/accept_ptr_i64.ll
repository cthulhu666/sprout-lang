; ptr and i64 are one register class, in a parameter and in a result.
; expect: checked 3
target triple = "unknown-unknown-unknown"
declare i64 @peek(i64)
declare i64 @poke(ptr, i64)
declare i64 @get_ptr()
