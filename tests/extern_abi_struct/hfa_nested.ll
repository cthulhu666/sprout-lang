; Nested vs flat HFA return: llc must emit the same code for both (scripts/extern_abi_struct_gate.sh);
; the declare for a nested HFA is spelled flat. TRIPLE is replaced per target.
target triple = "TRIPLE"
%F2 = type { float, float }
%N = type { %F2, %F2 }
declare %N @callee(i64)
define float @caller(i64 %x) {
  %r = call %N @callee(i64 %x)
  %a = extractvalue %N %r, 0, 0
  %b = extractvalue %N %r, 1, 1
  %s = fadd float %a, %b
  ret float %s
}
define %N @defn(i64 %x) {
  %f = sitofp i64 %x to float
  %r0 = insertvalue %N undef, float %f, 0, 0
  %r1 = insertvalue %N %r0, float %f, 0, 1
  %r2 = insertvalue %N %r1, float %f, 1, 0
  %r3 = insertvalue %N %r2, float %f, 1, 1
  ret %N %r3
}
