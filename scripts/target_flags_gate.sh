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
#   Sinks:       a record bound by a `let..in` or a do step, or built by a function at the call, and passed
#                to a struct extern is split (docs/record-sra-v0.md §10): each use takes the flat shim and
#                the function allocates nothing; a record that is also kept stays built, on the record
#                shim. With no target the same program is the missing-target error.
#   Callback:    a struct `c_callback(f)` (docs/c-callbacks-v0.md §7.2) needs the target as a struct extern
#                does: with no target, or an unsupported one, it is that extern's error naming the first
#                struct position of `f`; a scalar-only callback needs none and has no ABI marker. With a
#                target, one referenced from a lambda, a top-level `let` and two functions has exactly one
#                outer thunk, one inner function and no pre-pass warning, and a module that has it, or it
#                and a struct extern call, references the ABI marker once.
#   Handles:     a `c_handle_*` program (docs/c-handles-v0.md §3, §7) needs 64-bit pointers: with a
#                64-bit target, an unreadable but 64-bit one or none, it compiles and declares the
#                runtime symbols; with a 32-bit triple (`i686`, `armv7`, `wasm32`, `riscv32`, `nvptx`,
#                an `x32` or `n32` ABI, any case) it is the error naming the call and the target,
#                `c_handle_live` included; `nvptx64` and the 64-bit mips ABI are not refused.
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

# A record bound or built and passed to a struct extern is not built: every use takes the flat shim
# (docs/record-sra-v0.md §10). `kept` also keeps its record, so it is built and takes the record shim.
emit snk --emit-ir --target x86_64-unknown-linux-gnu "$STDLIB" "$FIX/struct_sinks.spr"
fn_body() { awk -v n="$1" '/^define / { p = ($0 ~ "^define .*@main\\." n "\\(") } p { print }' "$TMPD/snk.ll"; }
# sink_fn <function> <flat calls it makes>: no allocation, no record-shim call, that many flat-shim calls.
sink_fn() {
  local body allocs rec flat
  body="$(fn_body "$1")"
  allocs="$(grep -c 'call .*@sprout_alloc_obj(' <<<"$body" || true)"
  rec="$(grep -c 'call .*@__sprout_cshim\$probe' <<<"$body" || true)"
  flat="$(grep -c 'call .*@__sprout_cshim_flat\$probe' <<<"$body" || true)"
  if [ "$EMIT_RC" -eq 0 ] && [ -n "$body" ] && [ "$allocs" -eq 0 ] && [ "$rec" -eq 0 ] && [ "$flat" -eq "$2" ]; then
    pass "$1 builds no record and makes $2 flat-shim calls"
  else
    bad "$1 builds no record and makes $2 flat-shim calls (allocs $allocs, record-shim calls $rec, flat-shim calls $flat)"
  fi
}
sink_fn via_let 1
sink_fn via_do_let 1
sink_fn via_builder 1
sink_fn via_two 2
sink_fn via_lambda 1
# The closure of `via_lambda` captures the fields, so its body (`__sprout_ir_lambda_0`) makes the other
# flat call: across the module the record shim is called once, by `kept`, and the flat shims 6 + 1 times.
if [ "$EMIT_RC" -eq 0 ] && [ "$(grep -c 'call .*@__sprout_cshim\$probe' "$TMPD/snk.ll" || true)" -eq 1 ] \
   && [ "$(grep -c 'call .*@__sprout_cshim_flat\$probe_len(' "$TMPD/snk.ll" || true)" -eq 6 ] \
   && [ "$(grep -c 'call .*@__sprout_cshim_flat\$probe_mix(' "$TMPD/snk.ll" || true)" -eq 1 ]; then
  pass "the record shim is called once in the module, by the function that keeps its record"
else
  bad "the record shim is called once in the module, by the function that keeps its record"
fi
kept_body="$(fn_body kept)"
if [ "$EMIT_RC" -eq 0 ] && [ "$(grep -c 'call .*@__sprout_cshim\$probe_len(' <<<"$kept_body" || true)" -eq 1 ] \
   && [ "$(grep -c 'call .*@__sprout_cshim_flat' <<<"$kept_body" || true)" -eq 0 ]; then
  pass "a record that is also kept is built and takes the record shim"
else
  bad "a record that is also kept is built and takes the record shim"; head -3 "$TMPD/snk.err"
fi
emit snk0 --emit-ir "$STDLIB" "$FIX/struct_sinks.spr"
if [ "$EMIT_RC" -ne 0 ] && grep -qF 'by-value struct `V2` in `probe_' "$TMPD/snk0.err" && grep -qF 'needs `--target`' "$TMPD/snk0.err"; then
  pass "struct_sinks with no target is the missing-target error"
else
  bad "struct_sinks with no target is the missing-target error"; head -3 "$TMPD/snk0.err"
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

# C value handles need 64-bit pointers. A target the C classifier does not know is no reason to refuse:
# only a 32-bit one is.
emit hd0 --emit-ir "$STDLIB" "$FIX/handle_ops.spr"
emit hd1 --emit-ir --target x86_64-unknown-linux-gnu "$STDLIB" "$FIX/handle_ops.spr"
emit hd2 --emit-ir --target riscv64-unknown-linux-gnu "$STDLIB" "$FIX/handle_ops.spr"
# Each output is checked on its own: one file with the declare is no evidence about another.
hd_ok=1
for hd in hd0 hd1 hd2; do
  if [ ! -s "$TMPD/$hd.ll" ] || ! grep -q 'declare i128 @sprout_chandle_get' "$TMPD/$hd.ll"; then
    hd_ok=0; hd_miss="$hd"; break
  fi
done
if [ "$hd_ok" -eq 1 ]; then
  pass "c_handle compiles with no target, a known 64-bit one and an unknown 64-bit one"
else
  bad "c_handle compiles with a 64-bit or no target: $hd_miss has no declare"; head -3 "$TMPD/hd0.err" "$TMPD/hd1.err" "$TMPD/hd2.err"
fi
# A 64-bit triple the 32-bit deny-list must not catch: nvptx64 and spir64 beside nvptx and spir, the
# 64-bit mips ABI beside n32.
for triple in nvptx64-nvidia-cuda spir64-unknown-unknown mips64el-unknown-linux-gnuabi64; do
  emit hd5 --emit-ir --target "$triple" "$STDLIB" "$FIX/handle_ops.spr"
  if [ -s "$TMPD/hd5.ll" ] && grep -q 'declare i128 @sprout_chandle_get' "$TMPD/hd5.ll"; then
    pass "c_handle_new on 64-bit target $triple compiles"
  else
    bad "c_handle_new on 64-bit target $triple compiles"; head -3 "$TMPD/hd5.err"
  fi
done
for triple in i686-unknown-linux-gnu armv7-unknown-linux-gnueabihf wasm32-unknown-unknown riscv32-unknown-none \
              thumbv7m-none-eabi x86_64-unknown-linux-gnux32 x86_64-unknown-linux-GNUX32 I686-unknown-linux-gnu \
              mips64el-unknown-linux-gnuabin32 mips64-unknown-linux-muslabin32 nvptx-nvidia-cuda \
              spir-unknown-unknown r600-unknown-unknown lanai-unknown-unknown csky-unknown-linux-gnu \
              arc-unknown-unknown xcore-unknown-unknown; do
  emit hd3 --emit-ir --target "$triple" "$STDLIB" "$FIX/handle_ops.spr"
  if [ "$EMIT_RC" -ne 0 ] && [ ! -s "$TMPD/hd3.ll" ] && grep -qF "needs 64-bit pointers: target \`$triple\`" "$TMPD/hd3.err"; then
    pass "c_handle_new on 32-bit target $triple is refused, naming it"
  else
    bad "c_handle_new on 32-bit target $triple is refused"; head -3 "$TMPD/hd3.err"
  fi
  emit hd4 --emit-ir --target "$triple" "$STDLIB" "$FIX/handle_live_only.spr"
  if [ "$EMIT_RC" -ne 0 ] && grep -qF 'c_handle_live needs 64-bit pointers' "$TMPD/hd4.err"; then
    pass "c_handle_live on 32-bit target $triple is refused"
  else
    bad "c_handle_live on 32-bit target $triple is refused"; head -3 "$TMPD/hd4.err"
  fi
done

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
