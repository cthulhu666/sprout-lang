#!/usr/bin/env bash
# check_extern_abi.sh against tests/extern_abi_gate/. Each <name>.ll is run with <name>.c and
# <name>.h when present. accept_* must exit 0 and print the `; expect:` text; reject_* must
# exit 1 and print it on stderr. Then the struct-mode fixtures of tests/extern_abi_gate/struct/
# (the same, with --struct and the target in <name>.target), the callee-side fixtures of
# struct/callback_* (--callbacks: the Sprout side is the thunks), then the vacuity and --require cases.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="$ROOT/scripts/check_extern_abi.sh"
DIR="$ROOT/tests/extern_abi_gate"
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/sprout_externabi_test_XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# run_check <ll> [extra args]: output in $OUT, exit code in $RC.
run_check() {
  local ll="$1"; shift
  local base="${ll%.ll}" args=()
  [[ -f "$base.c" ]] && args+=(--c "$base.c")
  [[ -f "$base.h" ]] && args+=(--header "$base.h")
  RC=0
  OUT="$(bash "$CHECK" "$ll" ${args[@]+"${args[@]}"} "$@" 2>&1)" || RC=$?
}

expected() { sed -n 's/^; expect: //p' "$1"; }

n=0
for ll in "$DIR"/accept_*.ll "$DIR"/reject_*.ll; do
  name="$(basename "$ll" .ll)"
  want="$(expected "$ll")"
  [[ -n "$want" ]] || fail "$name: no '; expect:' line"
  run_check "$ll"
  case "$name" in
    accept_*) [[ "$RC" == 0 ]] || fail "$name: exit $RC, want 0: $OUT" ;;
    reject_*) [[ "$RC" == 1 ]] || fail "$name: exit $RC, want 1: $OUT" ;;
  esac
  grep -qF -- "$want" <<<"$OUT" || fail "$name: output lacks '$want': $OUT"
  echo "ok: $name"
  n=$((n + 1))
done
((n >= 10)) || fail "only $n fixtures ran"

# Struct mode (docs/c-structs-v0.md §4.8): each fixture names its target; the C side is compiled for it.
sn=0
for ll in "$DIR"/struct/accept_*.ll "$DIR"/struct/reject_*.ll; do
  base="${ll%.ll}"
  name="struct/$(basename "$ll" .ll)"
  want="$(expected "$ll")"
  [[ -n "$want" ]] || fail "$name: no '; expect:' line"
  RC=0
  OUT="$(bash "$CHECK" "$ll" --struct --c "$base.c" --cflags "--target=$(cat "$base.target") -ffreestanding" 2>&1)" || RC=$?
  case "$(basename "$ll")" in
    accept_*) [[ "$RC" == 0 ]] || fail "$name: exit $RC, want 0: $OUT" ;;
    reject_*) [[ "$RC" == 1 ]] || fail "$name: exit $RC, want 1: $OUT" ;;
  esac
  grep -qF -- "$want" <<<"$OUT" || fail "$name: output lacks '$want': $OUT"
  echo "ok: $name"
  sn=$((sn + 1))
done
((sn >= 14)) || fail "only $sn struct fixtures ran"

# Callback mode (docs/c-callbacks-v0.md §7.2): the Sprout side is `define internal @<mod>.<name>$cb`, compared
# with clang's `define` for <name>.
cn=0
for ll in "$DIR"/struct/callback_accept_*.ll "$DIR"/struct/callback_reject_*.ll; do
  base="${ll%.ll}"
  name="struct/$(basename "$ll" .ll)"
  want="$(expected "$ll")"
  [[ -n "$want" ]] || fail "$name: no '; expect:' line"
  RC=0
  OUT="$(bash "$CHECK" "$ll" --callbacks --c "$base.c" --cflags "--target=$(cat "$base.target") -ffreestanding" 2>&1)" || RC=$?
  case "$(basename "$ll")" in
    callback_accept_*) [[ "$RC" == 0 ]] || fail "$name: exit $RC, want 0: $OUT" ;;
    callback_reject_*) [[ "$RC" == 1 ]] || fail "$name: exit $RC, want 1: $OUT" ;;
  esac
  grep -qF -- "$want" <<<"$OUT" || fail "$name: output lacks '$want': $OUT"
  echo "ok: $name"
  cn=$((cn + 1))
done
((cn >= 8)) || fail "only $cn callback fixtures ran"

# A thunk the C side does not define is not checked, and --require names it. A plain `declare` is no
# thunk: an input with none checks nothing.
RC=0
OUT="$(bash "$CHECK" "$DIR/struct/callback_accept_split_and_sret.ll" --callbacks --c "$DIR/struct/callback_accept_result_ext_extra.c" \
  --cflags "--target=x86_64-unknown-linux-gnu -ffreestanding" 2>&1)" || RC=$?
[[ "$RC" == 1 ]] || fail "callback: a thunk with no C definition: exit $RC, want 1: $OUT"
grep -qF "no symbol was checked" <<<"$OUT" || fail "callback: $OUT"
printf 'f\nmissing\n' > "$TMPD/req_cb.txt"
RC=0
OUT="$(bash "$CHECK" "$DIR/struct/callback_accept_split_and_sret.ll" --callbacks --c "$DIR/struct/callback_accept_split_and_sret.c" \
  --cflags "--target=x86_64-unknown-linux-gnu -ffreestanding" --require "$TMPD/req_cb.txt" 2>&1)" || RC=$?
[[ "$RC" == 1 ]] || fail "callback require: exit $RC, want 1: $OUT"
grep -qF "@missing is required but was not checked: " <<<"$OUT" || fail "callback require: $OUT"
printf 'declare void @f(ptr sret([24 x i8]) align 8, i64, i64, i64)\n' > "$TMPD/decl_only.ll"
RC=0
OUT="$(bash "$CHECK" "$TMPD/decl_only.ll" --callbacks --c "$DIR/struct/callback_accept_split_and_sret.c" \
  --cflags "--target=x86_64-unknown-linux-gnu -ffreestanding" 2>&1)" || RC=$?
[[ "$RC" == 1 ]] || fail "callback: a declare is not a thunk: exit $RC, want 1: $OUT"
grep -qF "no symbol was checked" <<<"$OUT" || fail "callback declare: $OUT"
echo "ok: callback mode checks thunks only, and --require lists them"

# Without --struct the same files are held to the scalar rules: an aggregate behind a hidden pointer
# never matches there, and a struct declare is not an accepted shape.
RC=0
OUT="$(bash "$CHECK" "$DIR/struct/accept_byval_spelling.ll" --c "$DIR/struct/accept_byval_spelling.c" 2>&1)" || RC=$?
[[ "$RC" == 1 ]] || fail "scalar mode accepted a byval struct declare: exit $RC: $OUT"
echo "ok: scalar mode still rejects a byval aggregate"

# A declare with no C counterpart is skipped, and a run that checks nothing fails.
printf 'declare i64 @nobody_defines_this(i64)\n' > "$TMPD/vacuous.ll"
RC=0; OUT="$(bash "$CHECK" "$TMPD/vacuous.ll" --c "$DIR/accept_void.c" 2>&1)" || RC=$?
[[ "$RC" == 1 ]] || fail "vacuous: exit $RC, want 1: $OUT"
grep -qF "no symbol was checked" <<<"$OUT" || fail "vacuous: $OUT"
echo "ok: vacuous run fails"

# --require: a listed name that is not checked fails; a checked one passes.
printf 'is_ok\nnot_declared\n' > "$TMPD/req_bad.txt"
run_check "$DIR/accept_bool_result.ll" --require "$TMPD/req_bad.txt"
[[ "$RC" == 1 ]] || fail "require-bad: exit $RC, want 1: $OUT"
grep -qF "@not_declared is required but was not checked" <<<"$OUT" || fail "require-bad: $OUT"
printf '# comment\nis_ok\n' > "$TMPD/req_ok.txt"
run_check "$DIR/accept_bool_result.ll" --require "$TMPD/req_ok.txt"
[[ "$RC" == 0 ]] || fail "require-ok: exit $RC, want 0: $OUT"
echo "ok: --require"

# check_struct_sroa.sh (docs/c-structs-v0.md §4.6): a slot that is stored and loaded is replaced at -O2;
# one whose address leaves the function stays and fails; an input with no slot fails as vacuous.
SROA="$ROOT/scripts/check_struct_sroa.sh"
cat > "$TMPD/sroa_gone.ll" <<'LL'
define i64 @f(i64 %a, i64 %b) {
entry:
  %s = alloca [16 x i8], align 8
  store i64 %a, ptr %s, align 8
  %p = getelementptr i8, ptr %s, i64 8
  store i64 %b, ptr %p, align 8
  %x = load i64, ptr %s, align 8
  %y = load i64, ptr %p, align 8
  %r = add i64 %x, %y
  ret i64 %r
}
LL
cat > "$TMPD/sroa_kept.ll" <<'LL'
declare void @use(ptr)
define i64 @f(i64 %a) {
entry:
  %s = alloca [16 x i8], align 8
  store i64 %a, ptr %s, align 8
  call void @use(ptr %s)
  %x = load i64, ptr %s, align 8
  ret i64 %x
}
LL
printf 'define i64 @f(i64 %%a) {\nentry:\n  ret i64 %%a\n}\n' > "$TMPD/sroa_none.ll"
RC=0; OUT="$(bash "$SROA" "$TMPD/sroa_gone.ll" 2>&1)" || RC=$?
[[ "$RC" == 0 ]] || fail "sroa accept: exit $RC, want 0: $OUT"
RC=0; OUT="$(bash "$SROA" "$TMPD/sroa_kept.ll" 2>&1)" || RC=$?
[[ "$RC" == 1 ]] || fail "sroa reject: exit $RC, want 1: $OUT"
grep -qF "struct slot(s) left at -O2" <<<"$OUT" || fail "sroa reject: $OUT"
RC=0; OUT="$(bash "$SROA" "$TMPD/sroa_none.ll" 2>&1)" || RC=$?
[[ "$RC" == 1 ]] || fail "sroa vacuous: exit $RC, want 1: $OUT"
grep -qF "no struct slot to check" <<<"$OUT" || fail "sroa vacuous: $OUT"
echo "ok: check_struct_sroa.sh"

echo "test-check-extern-abi: all cases passed"
