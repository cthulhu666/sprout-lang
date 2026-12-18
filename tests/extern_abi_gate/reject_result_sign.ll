; expect: result: clang writes i8 signext, the Sprout call extends with zext
target triple = "unknown-unknown-unknown"
declare i8 @s8()
define i64 @use() {
  %v = call i8 @s8()
  %w = zext i8 %v to i64
  ret i64 %w
}
