; expect: result: clang writes i8 signext, the Sprout call result is not extended
target triple = "unknown-unknown-unknown"
declare i8 @s8()
define i8 @use() {
  %v = call i8 @s8()
  ret i8 %v
}
