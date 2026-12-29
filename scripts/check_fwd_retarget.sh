#!/usr/bin/env bash
# Forwarder retarget, checked on emitted IR (docs/forwarder-retarget-v0.md §5).
# usage: scripts/check_fwd_retarget.sh <compile_driver_bin> [stdlib_root]
set -euo pipefail

BIN="${1:?usage: check_fwd_retarget.sh <compile_driver_bin> [stdlib_root]}"
ROOT="${2:-stdlib}"
FIX="tests/fwd_fixtures/retarget.spr"
# The pass-on and pass-off switches must not leak in from the caller.
unset SPROUT_OPT_OFF
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/sprout_fwd_XXXXXX")
trap 'rm -rf "$TMPD"' EXIT

"$BIN" --emit-ir "$ROOT" "$FIX" > "$TMPD/on.ll"
SPROUT_OPT_OFF=fwd "$BIN" --emit-ir "$ROOT" "$FIX" > "$TMPD/off.ll"

# The text of one function: its `define` line to the closing brace.
body() {
  awk -v name="$2" 'index($0, "define ") == 1 && index($0, "@" name "(") { on = 1 }
                    on { print } on && $0 == "}" { exit }' "$1"
}

fail=0
expect() {  # <label> <ir file> <fn> <grep -F pattern>
  if ! body "$2" "$3" | grep -qF -- "$4"; then
    echo "check_fwd_retarget: $1: $3 has no '$4'" >&2; fail=1
  fi
}
reject() {  # <label> <ir file> <fn> <grep -F pattern>
  if body "$2" "$3" | grep -qF -- "$4"; then
    echo "check_fwd_retarget: $1: $3 still has '$4'" >&2; fail=1
  fi
}

# A direct call goes to the end of the chain, arguments mapped through both hops.
expect on  "$TMPD/on.ll" '$entry.direct_user' 'call i64 @$entry.target(i64 %p$y, i64 %p$x)'
reject on  "$TMPD/on.ll" '$entry.direct_user' '@$entry.hop_a('
reject on  "$TMPD/on.ll" '$entry.direct_user' '@$entry.hop_b('
# A runtime builtin behind a forwarder is reached directly.
expect on  "$TMPD/on.ll" '$entry.len_user' 'call i64 @str_len('
reject on  "$TMPD/on.ll" '$entry.len_user' '@stdlib.string.length('
# A call through a closure is not a direct call, so it is left as it was.
expect on  "$TMPD/on.ll" '$entry.value_user' 'sprout_closure_arity_check'
reject on  "$TMPD/on.ll" '$entry.value_user' '@$entry.target('
reject on  "$TMPD/on.ll" '$entry.value_user' '@$entry.hop_a('
# The forwarders themselves are still emitted: they may be used as values.
expect on  "$TMPD/on.ll" '$entry.hop_a' 'call i64 @$entry.target('
expect on  "$TMPD/on.ll" '$entry.hop_b' 'call i64 @$entry.target('
# SPROUT_OPT_OFF=fwd retargets nothing.
expect off "$TMPD/off.ll" '$entry.direct_user' 'call i64 @$entry.hop_a(i64 %p$x, i64 %p$y)'
expect off "$TMPD/off.ll" '$entry.len_user' 'call i64 @stdlib.string.length('
expect off "$TMPD/off.ll" '$entry.hop_a' 'call i64 @$entry.hop_b('

if (( fail )); then exit 1; fi
echo "==> check_fwd_retarget ✓"
