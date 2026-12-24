#!/usr/bin/env bash
# Gate: the driver's `--target <triple>` and `--declare-all-externs` flags (docs/c-structs-v0.md §4.3).
#
#   Neutral:     for a program with no struct extern, neither flag changes the IR, on `--emit-ir`,
#                `--use-ir-codegen` and `--phase ir-typed`, wherever the flag sits in argv. An
#                unreadable triple is no error either: only a struct call needs a target.
#   Import-only: a module that declares a struct extern, imported by a program that never calls
#                it, compiles with no target to the same IR as the module without it.
#   Usage:       `--target` with no value is a usage error, on stderr, nonzero, nothing on stdout.
#   Check:       `--phase check` takes the flags and ignores them.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DRV="${SPROUT_STAGE1:-$ROOT/build/compile_driver_bin_stage1}"
STDLIB="$ROOT/stdlib"
FIX="$ROOT/tests/target_flags"
fail=0
TMPD="$(mktemp -d /tmp/sprout_target_flags_XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT

pass() { echo "PASS $1"; }
bad() { echo "FAIL $1"; fail=1; }

# emit <out-name> <args...>: run the driver, keep stdout in $TMPD/<out-name>.ll and stderr in .err.
emit() {
  local name="$1"
  shift
  EMIT_RC=0
  "$DRV" "$@" > "$TMPD/$name.ll" 2> "$TMPD/$name.err" || EMIT_RC=$?
}

# same <msg> <a> <b>: the two outputs are byte-identical, and emitted code at all.
same() {
  if [ ! -s "$TMPD/$2.ll" ] || ! grep -q '^define ' "$TMPD/$2.ll"; then
    bad "$1: the baseline emitted no IR"; head -3 "$TMPD/$2.err"
  elif cmp -s "$TMPD/$2.ll" "$TMPD/$3.ll"; then pass "$1"; else bad "$1: IR differs"; fi
}

PLAIN="$FIX/plain.spr"
emit base --emit-ir "$STDLIB" "$PLAIN"
[ "$EMIT_RC" -eq 0 ] || { bad "baseline --emit-ir failed"; cat "$TMPD/base.err"; exit 1; }

emit t1 --emit-ir --target x86_64-pc-linux-gnu "$STDLIB" "$PLAIN"
same "--target after --emit-ir leaves the IR alone" base t1
emit t2 --emit-ir "$STDLIB" "$PLAIN" --target arm64-apple-darwin24.6.0
same "--target at the end leaves the IR alone" base t2
emit t3 --target aarch64-pc-windows-msvc --emit-ir "$STDLIB" "$PLAIN"
same "--target first leaves the IR alone" base t3
emit t4 --emit-ir "$STDLIB" --declare-all-externs "$PLAIN"
same "--declare-all-externs leaves the IR alone" base t4
emit t5 --emit-ir --target x86_64-pc-linux-gnu --declare-all-externs "$STDLIB" "$PLAIN"
same "both flags together leave the IR alone" base t5
emit t6 --emit-ir --target riscv64-unknown-linux-gnu "$STDLIB" "$PLAIN"
same "an unreadable triple is no error without a struct call" base t6

emit cg --use-ir-codegen "$STDLIB" "$PLAIN"
emit cg1 --use-ir-codegen --target x86_64-pc-linux-gnu --declare-all-externs "$STDLIB" "$PLAIN"
same "--use-ir-codegen takes both flags" cg cg1
emit ph --phase ir-typed "$STDLIB" "$PLAIN"
emit ph1 --phase ir-typed --target x86_64-pc-linux-gnu --declare-all-externs "$STDLIB" "$PLAIN"
same "--phase ir-typed takes both flags" ph ph1

emit ck --phase check "$STDLIB" "$PLAIN"
emit ck1 --phase check --target x86_64-pc-linux-gnu --declare-all-externs "$STDLIB" "$PLAIN"
if [ "$EMIT_RC" -eq 0 ] && cmp -s "$TMPD/ck.ll" "$TMPD/ck1.ll"; then
  pass "--phase check ignores both flags"
else
  bad "--phase check ignores both flags"; head -3 "$TMPD/ck1.err"
fi

# A module declaring a struct extern that nothing calls: no target, same IR (§8, DCE).
emit without --emit-ir "$STDLIB" --package-root "$FIX/without_struct" "$FIX/import_app.spr"
emit with --emit-ir "$STDLIB" --package-root "$FIX/with_struct" "$FIX/import_app.spr"
if [ "$EMIT_RC" -ne 0 ]; then bad "import-only: compiling the importer failed"; head -3 "$TMPD/with.err"; fi
same "import-only: an uncalled struct extern changes nothing" without with

# `--target` needs a value: at the end of argv, or followed by another flag.
for where in "at the end" "before another flag"; do
  if [ "$where" = "at the end" ]; then
    emit bare --emit-ir "$STDLIB" "$PLAIN" --target
  else
    emit bare --emit-ir --target --declare-all-externs "$STDLIB" "$PLAIN"
  fi
  if [ "$EMIT_RC" -ne 0 ] && [ ! -s "$TMPD/bare.ll" ] && grep -q -- '--target requires a value' "$TMPD/bare.err"; then
    pass "a --target with no value $where is a usage error"
  else
    bad "a --target with no value $where is a usage error"
    head -3 "$TMPD/bare.err"
  fi
done

[ "$fail" -eq 0 ] && echo "==> target-flags gate: OK" || echo "==> target-flags gate: FAILED"
exit $fail
