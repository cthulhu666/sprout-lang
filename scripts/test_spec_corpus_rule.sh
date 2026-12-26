#!/usr/bin/env bash
# Feeds the check-B rule of spec_corpus_check.sh (spec_corpus_lib.sh) small hand-written IR.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/spec_corpus_lib.sh"
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/sprout_speccorpus_test_XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# def <ll> <name> [callee...]: append a define that calls each callee.
def() {
  local f="$1" name="$2" c
  shift 2
  printf 'define i64 @"%s"(i64 %%a) {\nentry:\n' "$name" >> "$f"
  for c in "$@"; do printf '  %%r = tail call i64 @"%s"(i64 %%a)\n' "$c" >> "$f"; done
  printf '  ret i64 0\n}\n\n' >> "$f"
}

# check <case> <want> <off names, space separated> <on defs: "name[:callee,callee]" ...>
# <want> is the rejected names, space separated ("" for none).
check() {
  local name="$1" want="$2" off="$3" d n got
  shift 3
  rm -f "$TMPD/off.ll" "$TMPD/on.ll"
  : > "$TMPD/off.ll"; : > "$TMPD/on.ll"
  for n in $off; do def "$TMPD/off.ll" "$n"; done
  for d in "$@"; do
    n="${d%%:*}"
    if [ "$n" = "$d" ]; then def "$TMPD/on.ll" "$n"
    else def "$TMPD/on.ll" "$n" $(printf '%s' "${d#*:}" | tr ',' ' '); fi
  done
  defs "$TMPD/off.ll" > "$TMPD/off.defs"
  defs "$TMPD/on.ll" > "$TMPD/on.defs"
  got="$(spec_added_rejects "$TMPD/off.defs" "$TMPD/on.defs" "$TMPD/on.ll" | tr '\n' ' ' | sed 's/ $//')"
  [ "$got" = "$want" ] || fail "$name: rejected '$got', want '$want'"
}

# accepted
check lambda-eta "" "f" f __sprout_ir_lambda_1 __sprout_ir_eta_2
check handler-branch "" "f" f __sprout_ir_branch_2_log
check op-wrapper "" "f" f __sprout_ir_op_log_2
check unresolved-thunk "" "f" f __sprout_ir_unresolved_thunk_2
check spec-clone "" "f" 'f' 'f$spec_Int'
check worker-from-spec "" "X g" X 'g$spec_1:X_worker' X_worker
check chain "" "A B g" A B 'g$spec_1:A_worker' A_worker:B_worker B_worker
check argw-plain-caller-calls-copy-worker "" "X f g" X g 'g$spec_Maybe' 'g$spec_Maybe_worker' 'f:g$spec_Maybe_worker,X_argw' X_argw
check argw-from-spec "" "X g" X g 'g$spec_1:X_argw' X_argw
check argw-from-accepted-worker "" "X Y g" X Y 'g$spec_1:Y_worker' Y_worker:X_argw X_argw
check argw-from-accepted-argw "" "X Y g" X Y 'g$spec_1:Y_argw' Y_argw:X_argw X_argw
check argw-worker-of-off-argw "" "X X_argw g" X X_argw g 'g$spec_1:X_argw_worker' X_argw_worker
check argw-ir-name "" "f" f __sprout_ir_op_argw
check argw-on-spec-clone "" "f" f 'f$spec_1_argw'
check fn-copy "" "g" g 'g$fn_0_f'
check fn-copy-two-binds "" "g" g 'g$fn_0_f_2_h'
check fn-copy-of-spec-clone "" "g" g 'g$spec_Int' 'g$spec_Int$fn_0_f'
check fn-copy-own-worker "" "g" g 'g$fn_0_f' 'g$fn_0_f_worker'
check lam "" "g" g 'g$lam0'
check lam-of-spec-clone "" "g" g 'g$spec_Int' 'g$spec_Int$lam0'
check lam-worker "" "g" g 'g$lam0' 'g$lam0_worker'
# fnspec mode: spec's clones are off defines already, and the entry point has a shim name.
check lam-of-common-spec-clone "" 'g$spec_Int' 'g$spec_Int' 'g$spec_Int$lam0'
check fn-copy-of-common-spec-clone "" 'g$spec_Int' 'g$spec_Int' 'g$spec_Int$fn_0_f'
check lam-of-entry "" "__sprout_user_main" __sprout_user_main '$entry.main$lam0'
check lam-of-entry-int "" "__sprout_user_main_int" __sprout_user_main_int '$entry.main$lam0'
check lam-of-entry-worker "" "__sprout_user_main" __sprout_user_main '$entry.main$lam0' '$entry.main$lam0_worker'
check fn-scalar-copy "" 'g$Int' 'g$Int' 'g$fn_0_f$Int'
check fn-scalar-copy-two-scalars "" 'g$Int_Bool' 'g$Int_Bool' 'g$fn_0_f_2_h$Int_Bool'
check worker-from-fn-copy "" "X g" X 'g$fn_0_f:X_worker' X_worker
check worker-from-lam "" "X g" X 'g$lam1:X_worker' X_worker

# rejected
check argw-plain-caller-only X_argw "X f" X f:X_argw X_argw
check argw-x-not-off "X X_argw" "f g" X 'f:g$spec_Maybe_worker,X_argw' 'g$spec_Maybe' 'g$spec_Maybe_worker' X_argw
check argw-no-caller X_argw "X" X X_argw
check argw-worker-of-non-off-argw "X_argw X_argw_worker" "X g" X g 'g$spec_1:X_argw_worker' X_argw X_argw_worker
check argw-on-spec-clone-base-not-off 'q$spec_1_argw' "f" f 'q$spec_1_argw'
check spec-base-not-off 'h$spec_Int' "f" f 'h$spec_Int'
check worker-no-caller X_worker "X" X X_worker
check worker-caller-not-accepted "X_worker Y_worker" "X Y g" X Y 'g$spec_1' Y_worker X_worker:Y_worker
check worker-base-not-on X_worker "X g" 'g$spec_1:X_worker' X_worker
check worker-base-not-off "X X_worker" "g" 'g$spec_1:X_worker' X X_worker
check unrelated zzz "f" f zzz
check spec-name-ends-worker 'q$spec_1_worker' "f" f 'q$spec_1_worker'
check spec-of-lifted-base-not-off '__sprout_ir_op_log_2$spec_Int' "f" f '__sprout_ir_op_log_2$spec_Int'
check near-prefix "__sprout_irx_1 __sprout_lambda_1" "f" f __sprout_irx_1 __sprout_lambda_1
check fn-base-not-off 'h$fn_0_f' "f" f 'h$fn_0_f'
check lam-base-not-off 'h$lam0' "f" f 'h$lam0'
check lam-of-entry-no-main '$entry.main$lam0' "f" f '$entry.main$lam0'
check fn-scalar-copy-base-not-off 'h$fn_0_f$Int' "x" x 'h$fn_0_f$Int'
check lam-of-common-spec-clone-not-off 'g$spec_Int$lam0' "g" g 'g$spec_Int$lam0'
# A name with a `$spec_` clone of an off define in it is judged by the `$fn_`/`$lam` rule, which
# needs the clone itself to be an added define, not just `g` to be off.
check shadow-lam 'g$spec_Int$lam0' "g" g 'g$spec_Int$lam0'
check shadow-fn 'g$spec_Int$fn_0_f' "g" g 'g$spec_Int$fn_0_f'
check lam-of-rejected-clone 'h$spec_Int h$spec_Int$lam0' "f" f 'h$spec_Int' 'h$spec_Int$lam0'
check lam-worker-no-lam 'g$lam0_worker' "g" g 'g$lam0_worker'
check lam-worker-of-rejected-lam 'h$lam0 h$lam0_worker' "f" f 'h$lam0' 'h$lam0_worker'
check fn-copy-worker-base-not-off 'h$fn_0_f_worker' "f" f 'h$fn_0_f_worker'
check worker-caller-not-a-copy 'X_worker g$other' "X g" X 'g$other:X_worker' X_worker

echo "==> test-spec-corpus-rule ✓"
