#!/usr/bin/env bash
# Gate: the driver's `--target <triple>` and `--declare-all-externs` flags (docs/c-structs-v0.md §4.3).
#
#   Neutral:     for a program with no struct extern, neither flag changes the IR, on `--emit-ir`,
#                `--use-ir-codegen` and `--phase ir-typed`, wherever the flag sits in argv. An
#                unreadable triple is no error either: only a struct call needs a target.
#   Import-only: a module that declares a struct extern, imported by a program that never calls
#                it, compiles with no target to the same IR as the module without it.
#   No target:   a struct extern with no `--target` (or an unreadable one) is not declared and costs
#                nothing, even in a module with no `main`; a reference to it (call, value, result,
#                higher-order) is the target error, naming `--target` or the unsupported triple;
#                `--declare-all-externs` with no target, or an unsupported one, is the same error.
#   Shim:        with a target a program that references one struct extern from a lambda, a top-level
#                `let` and two functions has exactly one `define` of its shim and no pre-pass warning.
#   Callback:    a struct `c_callback(f)` (docs/c-callbacks-v0.md §7.2) needs the target as a struct extern
#                does: with no target, or an unsupported one, it is that extern's error naming the first
#                struct position of `f`; a scalar-only callback needs none and has no ABI marker. With a
#                target, one referenced from a lambda, a top-level `let` and two functions has exactly one
#                outer thunk, one inner function and no pre-pass warning, and a module that has it, or it
#                and a struct extern call, references the ABI marker once.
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

# A reference with no target, or an unreadable one, is the target error, by every route; `--phase check`
# has no target and gives no error (§4.7).
for fx in "calls_struct probe_len" "value_struct probe_len" "result_struct make_v2" "higher_order_struct probe_len"; do
  set -- $fx
  emit ref --emit-ir "$STDLIB" "$FIX/$1.spr"
  if [ "$EMIT_RC" -ne 0 ] && grep -qF "by-value struct \`V2\` in \`$2\` needs \`--target\`" "$TMPD/ref.err"; then
    pass "$1 with no target is the missing-target error"
  else
    bad "$1 with no target is the missing-target error"; head -3 "$TMPD/ref.err"
  fi
  emit ref --emit-ir --target riscv64-unknown-linux-gnu "$STDLIB" "$FIX/$1.spr"
  if [ "$EMIT_RC" -ne 0 ] && grep -qF 'target `riscv64-unknown-linux-gnu` is not one of the supported C ABIs' "$TMPD/ref.err"; then
    pass "$1 with an unsupported target is the unsupported-target error"
  else
    bad "$1 with an unsupported target is the unsupported-target error"; head -3 "$TMPD/ref.err"
  fi
  emit ref --phase check "$STDLIB" "$FIX/$1.spr"
  if [ "$EMIT_RC" -eq 0 ]; then
    pass "$1: --phase check gives no error"
  else
    bad "$1: --phase check gives no error"; head -3 "$TMPD/ref.err"
  fi
done

# With a target each shim is one function, however many places reference the extern, and the
# streaming pipeline's alloc-summary pre-pass, which translates again, does not fail on it. A program
# that passes a record literal and a record variable has the flat shim and the record shim, one each.
emit shim --emit-ir --target x86_64-unknown-linux-gnu "$STDLIB" "$FIX/shim_once.spr"
if [ "$EMIT_RC" -eq 0 ] && [ "$(grep -c '^define .*@__sprout_cshim\$probe_len(' "$TMPD/shim.ll")" -eq 1 ] \
   && [ "$(grep -c '^define .*@__sprout_cshim_flat\$probe_len(' "$TMPD/shim.ll")" -eq 1 ] \
   && [ "$(grep -c '^define .*@__sprout_cshim' "$TMPD/shim.ll")" -eq 2 ] \
   && ! grep -q 'alloc-summary pre-pass failed' "$TMPD/shim.err"; then
  pass "a struct extern referenced five ways has one record shim, one flat shim and no pre-pass warning"
else
  bad "a struct extern referenced five ways has one record shim, one flat shim and no pre-pass warning"; head -3 "$TMPD/shim.err"
  grep '^define .*@__sprout_cshim' "$TMPD/shim.ll"
fi

# A struct `c_callback` is two functions, the outer C thunk and the inner Sprout function, however many
# places reference it, and the module references its target's ABI marker once, alone or with a struct
# extern call (`@__sprout_abi_ref` is defined once).
emit cbo --emit-ir --target x86_64-unknown-linux-gnu "$STDLIB" "$FIX/callback_struct_once.spr"
if [ "$EMIT_RC" -eq 0 ] && [ "$(grep -c '^define i64 @__sprout_cb\$' "$TMPD/cbo.ll")" -eq 1 ] \
   && [ "$(grep -c '^define internal .*\$cb(' "$TMPD/cbo.ll")" -eq 1 ] \
   && [ "$(grep -c '^@__sprout_abi_ref = ' "$TMPD/cbo.ll")" -eq 1 ] \
   && [ "$(grep -c '^@llvm.used = ' "$TMPD/cbo.ll")" -eq 1 ] \
   && ! grep -q 'alloc-summary pre-pass failed' "$TMPD/cbo.err"; then
  pass "a struct callback referenced five ways has one thunk, one inner function, one marker and no pre-pass warning"
else
  bad "a struct callback referenced five ways has one thunk, one inner function, one marker and no pre-pass warning"
  head -3 "$TMPD/cbo.err"; grep '^define' "$TMPD/cbo.ll" | grep 'cb'
fi
emit cbe --emit-ir --target x86_64-unknown-linux-gnu "$STDLIB" "$FIX/callback_struct_extern.spr"
if [ "$EMIT_RC" -eq 0 ] && [ "$(grep -c '^@__sprout_abi_ref = ' "$TMPD/cbe.ll")" -eq 1 ] \
   && [ "$(grep -c '^@llvm.used = ' "$TMPD/cbe.ll")" -eq 1 ] \
   && grep -q '^define .*@__sprout_cshim' "$TMPD/cbe.ll" && grep -q '^define internal .*\$cb(' "$TMPD/cbe.ll"; then
  pass "a struct callback and a struct extern call reference the marker once"
else
  bad "a struct callback and a struct extern call reference the marker once"; head -3 "$TMPD/cbe.err"
fi
emit cbs --emit-ir --target x86_64-unknown-linux-gnu "$STDLIB" "$FIX/callback_scalar.spr"
if [ "$EMIT_RC" -eq 0 ] && grep -q '^define internal .*\$cb(' "$TMPD/cbs.ll" && ! grep -q '__sprout_abi' "$TMPD/cbs.ll" \
   && ! grep -q '@__sprout_cb\$' "$TMPD/cbs.ll"; then
  pass "a scalar callback with a target has no marker and no inner function"
else
  bad "a scalar callback with a target has no marker and no inner function"; head -3 "$TMPD/cbs.err"
fi
# No target for a scalar callback, which also compiles with an unsupported one.
emit cbs2 --emit-ir "$STDLIB" "$FIX/callback_scalar.spr"
emit cbs3 --emit-ir --target riscv64-unknown-linux-gnu "$STDLIB" "$FIX/callback_scalar.spr"
if [ "$EMIT_RC" -eq 0 ] && grep -q '^define internal .*\$cb(' "$TMPD/cbs2.ll" && cmp -s "$TMPD/cbs2.ll" "$TMPD/cbs3.ll"; then
  pass "a scalar callback needs no target, and an unreadable one is no error"
else
  bad "a scalar callback needs no target"; head -3 "$TMPD/cbs2.err" "$TMPD/cbs3.err"
fi
# A struct callback with no target, or an unsupported one: the struct extern's error, naming the first
# struct position (the parameter `W1`, not the result `V2`) and the function.
emit cbt --emit-ir "$STDLIB" "$FIX/callback_struct_first.spr"
if [ "$EMIT_RC" -ne 0 ] && grep -qF 'by-value struct `W1` in `on_w` needs `--target`' "$TMPD/cbt.err"; then
  pass "a struct callback with no target is the missing-target error naming its first struct position"
else
  bad "a struct callback with no target is the missing-target error"; head -3 "$TMPD/cbt.err"
fi
emit cbt2 --emit-ir --target riscv64-unknown-linux-gnu "$STDLIB" "$FIX/callback_struct_first.spr"
if [ "$EMIT_RC" -ne 0 ] && grep -qF 'by-value struct `W1` in `on_w`: target `riscv64-unknown-linux-gnu` is not one of the supported C ABIs' "$TMPD/cbt2.err"; then
  pass "a struct callback with an unsupported target is the unsupported-target error"
else
  bad "a struct callback with an unsupported target is the unsupported-target error"; head -3 "$TMPD/cbt2.err"
fi
emit cbt3 --phase check "$STDLIB" "$FIX/callback_struct_first.spr"
if [ "$EMIT_RC" -eq 0 ]; then
  pass "a struct callback: --phase check gives no error"
else
  bad "a struct callback: --phase check gives no error"; head -3 "$TMPD/cbt3.err"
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
