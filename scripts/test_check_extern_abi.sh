#!/usr/bin/env bash
# check_extern_abi.sh against tests/extern_abi_gate/. Each <name>.ll is run with <name>.c and
# <name>.h when present. accept_* must exit 0 and print the `; expect:` text; reject_* must
# exit 1 and print it on stderr. Then the struct-mode fixtures of tests/extern_abi_gate/struct/
# (the same, with --struct and the target in <name>.target), then the vacuity and --require cases.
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

echo "test-check-extern-abi: all cases passed"
