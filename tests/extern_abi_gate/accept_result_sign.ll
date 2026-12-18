; expect: checked 2
target triple = "unknown-unknown-unknown"
declare i8 @s8()
declare i16 @u16()
define i64 @use() {
  %v = call i8 @s8()
  %w = sext i8 %v to i64
  %a = call i16 @u16()
  %b = zext i16 %a to i64
  %r = add i64 %w, %b
  ret i64 %r
}
