; expect: parameter 1: clang writes i8 zeroext, the Sprout declare writes signext
target triple = "unknown-unknown-unknown"
declare i64 @take_u8(i8 signext)
