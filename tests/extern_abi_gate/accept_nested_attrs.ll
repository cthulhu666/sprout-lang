; Nested parentheses in attribute lists must not end a parameter list early.
; expect: checked 1
target triple = "unknown-unknown-unknown"
declare noundef range(i64 0, 2) i64 @nested(i64 noundef range(i64 0, 2), ptr noundef dereferenceable(8) align 8, ptr sret({ i64, i64 }) align 8)
