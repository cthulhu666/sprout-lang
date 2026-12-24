; expect: checked 1
target triple = "unknown-unknown-unknown"
declare { float, float, float, float } @k([4 x float] alignstack(8))
