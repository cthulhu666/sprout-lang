; cos has no --c definition. not_in_header is declared by no header: skipped, not an error.
; expect: checked 1 (1 from headers), skipped 1
target triple = "unknown-unknown-unknown"
declare double @cos(double)
declare i64 @not_in_header(i64)
