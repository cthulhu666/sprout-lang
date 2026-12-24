#!/usr/bin/env bash
# Gate: the driver's `--target <triple>` and `--declare-all-externs` flags (docs/c-structs-v0.md §4.3).
#
#   Neutral:     for a program with no struct extern, neither flag changes the IR, on `--emit-ir`,
#                `--use-ir-codegen` and `--phase ir-typed`, wherever the flag sits in argv. An
#                unreadable triple is no error either: only a struct call needs a target.
#   Import-only: a module that declares a struct extern, imported by a program that never calls
#                it, compiles with no target to the same IR as the module without it.
#   No target:   a struct extern with no `--target` (or an unreadable one) is not declared and costs
#                nothing, even in a module with no `main`; a call of it reports the call error, not
#                a missing target; `--declare-all-externs` with no target, or an unsupported one,
#                is the target error.
#   Usage:       `--target` with no value, or `--target=` with none, is a usage error, on stderr,
#                nonzero, nothing on stdout; `--target=<triple>` is `--target <triple>`.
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

# No target: a struct extern in a module with no `main` survives DCE, and is skipped all the same.
emit nm --emit-ir "$STDLIB" "$FIX/no_main.spr"
if [ "$EMIT_RC" -eq 0 ] && grep -q '^define .*@main.twice' "$TMPD/nm.ll" && ! grep -q 'probe_len' "$TMPD/nm.ll"; then
  pass "a struct extern in a module with no main needs no target and is not declared"
else
  bad "a struct extern in a module with no main needs no target"; head -3 "$TMPD/nm.err"
fi
emit nm2 --emit-ir --target riscv64-unknown-linux-gnu "$STDLIB" "$FIX/no_main.spr"
if [ "$EMIT_RC" -eq 0 ] && ! grep -q 'probe_len' "$TMPD/nm2.ll"; then
  pass "an unreadable target is no error for an uncalled struct extern"
else
  bad "an unreadable target and an uncalled struct extern"; head -3 "$TMPD/nm2.err"
fi
emit nm3 --emit-ir --target x86_64-unknown-linux-gnu "$STDLIB" "$FIX/no_main.spr"
if [ "$EMIT_RC" -eq 0 ] && grep -q 'declare i64 @probe_len(i64, i64)' "$TMPD/nm3.ll"; then
  pass "with a target the same module declares the struct extern"
else
  bad "with a target the same module declares the struct extern"; head -3 "$TMPD/nm3.err"
fi

# A call with no target is the call error, "cannot lower yet", not "needs --target".
emit call --emit-ir "$STDLIB" "$FIX/calls_struct.spr"
if [ "$EMIT_RC" -ne 0 ] && grep -qF 'extern fn `probe_len` passes extern type `V2` by value, which the compiler cannot lower yet' "$TMPD/call.err" \
   && ! grep -qF 'needs `--target`' "$TMPD/call.err"; then
  pass "a struct call with no target reports the call error"
else
  bad "a struct call with no target reports the call error"; head -3 "$TMPD/call.err"
fi

# --declare-all-externs keeps the error: it declares every extern, so it needs the target.
emit all --emit-ir --declare-all-externs "$STDLIB" "$FIX/no_main.spr"
if [ "$EMIT_RC" -ne 0 ] && grep -qF 'by-value struct `V2` in `probe_len` needs `--target`' "$TMPD/all.err"; then
  pass "--declare-all-externs with no target is the missing-target error"
else
  bad "--declare-all-externs with no target"; head -3 "$TMPD/all.err"
fi
emit all2 --emit-ir --declare-all-externs --target riscv64-unknown-linux-gnu "$STDLIB" "$FIX/no_main.spr"
if [ "$EMIT_RC" -ne 0 ] && grep -qF 'target `riscv64-unknown-linux-gnu` is not one of the supported C ABIs' "$TMPD/all2.err"; then
  pass "--declare-all-externs with an unsupported target is the unsupported-target error"
else
  bad "--declare-all-externs with an unsupported target"; head -3 "$TMPD/all2.err"
fi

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

# `--target=<triple>` is `--target <triple>`; an empty value is the usage error.
emit eq1 --emit-ir --target=x86_64-unknown-linux-gnu "$STDLIB" "$FIX/no_main.spr"
if [ "$EMIT_RC" -eq 0 ] && cmp -s "$TMPD/eq1.ll" "$TMPD/nm3.ll"; then
  pass "--target=<triple> is --target <triple>"
else
  bad "--target=<triple> is --target <triple>"; head -3 "$TMPD/eq1.err"
fi
emit eq2 --emit-ir "$STDLIB" "$FIX/no_main.spr" --target=riscv64-unknown-linux-gnu --declare-all-externs
if [ "$EMIT_RC" -ne 0 ] && grep -qF 'target `riscv64-unknown-linux-gnu` is not one of the supported C ABIs' "$TMPD/eq2.err"; then
  pass "--target=<triple> reaches the classifier wherever it sits in argv"
else
  bad "--target=<triple> wherever it sits"; head -3 "$TMPD/eq2.err"
fi
emit eq3 --emit-ir --target= "$STDLIB" "$PLAIN"
if [ "$EMIT_RC" -ne 0 ] && [ ! -s "$TMPD/eq3.ll" ] && grep -q -- '--target requires a value' "$TMPD/eq3.err"; then
  pass "--target= with no value is a usage error"
else
  bad "--target= with no value is a usage error"; head -3 "$TMPD/eq3.err"
fi
emit eq4 --emit-ir --target "" "$STDLIB" "$PLAIN"
if [ "$EMIT_RC" -ne 0 ] && grep -q -- '--target requires a value' "$TMPD/eq4.err"; then
  pass "--target with an empty value is a usage error"
else
  bad "--target with an empty value is a usage error"; head -3 "$TMPD/eq4.err"
fi

[ "$fail" -eq 0 ] && echo "==> target-flags gate: OK" || echo "==> target-flags gate: FAILED"
exit $fail
