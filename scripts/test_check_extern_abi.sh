#!/usr/bin/env bash
# check_extern_abi.sh against tests/extern_abi_gate/. Each <name>.ll is run with <name>.c and
# <name>.h when present. accept_* must exit 0 and print the `; expect:` text; reject_* must
# exit 1 and print it on stderr. Then the vacuity and --require cases.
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
