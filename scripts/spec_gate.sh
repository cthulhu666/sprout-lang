#!/usr/bin/env bash
# Pass gate (docs/specialisation-v0.md §7 M1, §8; docs/closure-specialisation-v0.md §6).
#
# Usage: spec_gate.sh [spec|fnspec] [--snapshot]    (the pass defaults to spec)
#
#   pass     fixtures                 on                     off                         trace
#   pass     fixtures                 on                         off                             trace
#   spec     tests/spec_fixtures      SPROUT_OPT_OFF=fnspec,fwd  SPROUT_OPT_OFF=spec,fnspec,fwd  SPROUT_TRACE_SPEC
#   fnspec   tests/fnspec_fixtures    SPROUT_OPT_OFF=fwd         SPROUT_OPT_OFF=fnspec,fwd       SPROUT_TRACE_FNSPEC
#
# The spec fixtures run with fnspec off in both builds: fnspec rewrites a call to a `$spec_` copy
# that passes a lambda, so the copy the sidecar names is gone. fnspec's own fixtures run with spec
# on, as the compiler does. `fwd` is off in every build: the sidecars name the callee each copy
# calls, and `fwd` calls past a callee that only forwards (`just fwd-gate` checks it).
#
# Each fixture <dir>/<name>.spr is compiled twice, pass on and off, and both builds are linked
# and run. Three things must hold:
#   - on and off print the same text (stdout + stderr) and exit with the same status;
#   - both equal the committed golden <dir>/expected/<name>.out;
#   - the IR assertions in the sidecar <dir>/<name>.ir hold.
# Each compile is bounded at 60 s, so a pass that never terminates fails instead of hanging.
#
# Sidecar format, one directive per line, fixed strings (grep -F), `#` starts a comment:
#   on|off has <text>             some line of that IR contains <text>
#   on|off lacks <text>           no line does
#   on|off count <n> <text>       exactly <n> lines do
#   on trace has <text>           some line of the pass-on compile's stderr (the pass's trace
#                                 variable is set) contains <text>
#   on|off body <fn> has <text>   inside the `define` of the IR function <fn> (name without
#   on|off body <fn> lacks <text> the `@`), through its closing `}`. A missing define fails.
#   stress                        run the fixture under SPROUT_GC_STRESS=1
#   agree                         (fnspec) the census (`--phase fn-keys`) and the pass-on trace
#                                 name the same sites: every live `ok` census site has a `site` or
#                                 `declined` trace line, and with no declines the census key count
#                                 equals the copy count
#
# Regenerate goldens (reads from the pass-OFF build): scripts/spec_gate.sh <pass> --snapshot
#
# Run: mise exec -- just spec-gate | fnspec-gate   (needs build/compile_driver_bin_stage1)
set -uo pipefail

PASS=spec
case "${1:-}" in spec|fnspec) PASS="$1"; shift ;; esac
# What is left is nothing or `--snapshot`; a misspelt pass or flag must not be ignored.
if [ $# -gt 1 ] || { [ $# -eq 1 ] && [ "$1" != "--snapshot" ]; }; then
  echo "usage: $0 [spec|fnspec] [--snapshot]" >&2
  exit 2
fi
case "$PASS" in
  spec)   FIX="tests/spec_fixtures" ;;
  fnspec) FIX="tests/fnspec_fixtures" ;;
esac
# The pass-on and pass-off switches must not leak in from the caller.
unset SPROUT_OPT_OFF

STAGE1="${SPROUT_STAGE1:-build/compile_driver_bin_stage1}"
GOLD="$FIX/expected"
TMP="$(mktemp -d /tmp/sprout_specgate_XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
COMPILE_LIMIT=60
RUN_LIMIT=120
fail=0
snapshot=0
[ "${1:-}" = "--snapshot" ] && snapshot=1

if [[ "$(uname)" == "Darwin" ]]; then
  CLANG_EXTRA=(-framework Security -framework CoreFoundation)
else
  CLANG_EXTRA=()
fi

source "$(dirname "${BASH_SOURCE[0]}")/golden_ir_lib.sh"
# shellcheck source=ir_body_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/ir_body_lib.sh"

build() { # <fixture> <on|off> -> $TMP/<fixture>.<mode>{,.ll}; returns 1 on failure, 2 on timeout
  local fx="$1" mode="$2" ll="$TMP/$1.$2.ll" ec
  if [ "$PASS" = fnspec ]; then
    if [ "$mode" = off ]; then
      SPROUT_OPT_OFF=fnspec,fwd limited "$COMPILE_LIMIT" "$STAGE1" --emit-ir stdlib "$FIX/$fx.spr" \
        > "$ll" 2> "$TMP/$fx.$mode.err"
    else
      SPROUT_OPT_OFF=fwd SPROUT_TRACE_FNSPEC=1 limited "$COMPILE_LIMIT" "$STAGE1" --emit-ir stdlib "$FIX/$fx.spr" \
        > "$ll" 2> "$TMP/$fx.$mode.err"
    fi
  elif [ "$mode" = off ]; then
    SPROUT_OPT_OFF=spec,fnspec,fwd limited "$COMPILE_LIMIT" "$STAGE1" --emit-ir stdlib "$FIX/$fx.spr" \
      > "$ll" 2> "$TMP/$fx.$mode.err"
  else
    SPROUT_OPT_OFF=fnspec,fwd SPROUT_TRACE_SPEC=1 limited "$COMPILE_LIMIT" "$STAGE1" --emit-ir stdlib "$FIX/$fx.spr" \
      > "$ll" 2> "$TMP/$fx.$mode.err"
  fi
  ec=$?
  [ "$ec" -eq 142 ] && return 2
  [ "$ec" -ne 0 ] && return 1
  clang "$ll" runtime/*.c -O2 "${CLANG_EXTRA[@]}" -o "$TMP/$fx.$mode" 2> "$TMP/$fx.$mode.link" || return 1
}

run_one() { # <stress 0|1> <binary> -> combined output plus an exit line
  local stress="$1" out ec; shift
  if [ "$stress" -eq 1 ]; then
    out="$(SPROUT_GC_STRESS=1 limited "$RUN_LIMIT" "$@" 2>&1)"; ec=$?
  else
    out="$(limited "$RUN_LIMIT" "$@" 2>&1)"; ec=$?
  fi
  printf '%s\nexit=%s\n' "$out" "$ec"
}

# <fixture> -> the census and the pass-on trace name the same sites (the `agree` directive).
# A census row is `<holder> <L:C> <callee> arg<i>=.. callee=.. <verdict> .. live=<0|1>`; a trace
# line is `[fnspec] site <g> at <L:C> in <holder>` or `[fnspec] declined <g> at <L:C> in <holder>: ..`.
check_agree() {
  local fx="$1" cen="$TMP/$fx.census" want got keys copies declines
  if ! limited "$COMPILE_LIMIT" "$STAGE1" --phase fn-keys stdlib "$FIX/$fx.spr" > "$cen" 2>&1; then
    echo "  FAIL: $fx: census run failed"; fail=1; return
  fi
  want="$(awk '$6 == "ok" && $NF == "live=1" { print $1, $2, $3 }' "$cen" | sort -u)"
  got="$(awk '$1 == "[fnspec]" && $2 == "site" { print $7, $5, $3 }
              $1 == "[fnspec]" && $2 == "declined" { h = $7; sub(/:$/, "", h); print h, $5, $3 }' \
         "$TMP/$fx.on.err" | sort -u)"
  if [ -z "$want" ]; then echo "  FAIL: $fx: agree: the census has no ok site"; fail=1; return; fi
  if [ "$want" = "$got" ]; then echo "  ok: $fx: census and trace name the same $(printf '%s\n' "$want" | wc -l | tr -d ' ') sites"
  else echo "  FAIL: $fx: census and trace name different sites"; diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") | head -6; fail=1; fi
  declines="$(grep -c '^\[fnspec\] declined ' "$TMP/$fx.on.err")"
  if [ "$declines" -eq 0 ]; then
    keys="$(sed -n 's/^fn-census .* keys=\([0-9]*\) .*/\1/p' "$cen")"
    copies="$(grep -c '^\[fnspec\] copy ' "$TMP/$fx.on.err")"
    if [ "$keys" = "$copies" ]; then echo "  ok: $fx: $copies copies, as many as census keys"
    else echo "  FAIL: $fx: $copies copies, census keys=$keys"; fail=1; fi
  fi
}

# <fixture> -> checks every directive of the sidecar against the IR
check_ir() {
  local fx="$1" side="$FIX/$1.ir" ll verb rest n fnname what text count body
  [ -f "$side" ] || { echo "  FAIL: $fx: no sidecar $side"; fail=1; return; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*) continue ;;
      stress) continue ;;
      agree) check_agree "$fx"; continue ;;
    esac
    read -r mode verb rest <<< "$line"
    if [ "$mode $verb" = "on trace" ]; then
      if grep -qF -- "${rest#has }" "$TMP/$fx.on.err"; then echo "  ok: $fx: on trace $rest"
      else echo "  FAIL: $fx: on trace missing: $rest"; fail=1; fi
      continue
    fi
    case "$mode" in on|off) ll="$TMP/$fx.$mode.ll" ;; *) echo "  FAIL: $fx: bad directive: $line"; fail=1; continue ;; esac
    case "$verb" in
      has)
        if grep -qF -- "$rest" "$ll"; then echo "  ok: $fx: $mode has $rest"
        else echo "  FAIL: $fx: $mode missing: $rest"; fail=1; fi ;;
      lacks)
        if grep -qF -- "$rest" "$ll"; then echo "  FAIL: $fx: $mode unwanted: $rest"; fail=1
        else echo "  ok: $fx: $mode lacks $rest"; fi ;;
      count)
        n="${rest%% *}"; text="${rest#* }"
        count="$(grep -cF -- "$text" "$ll")"
        if [ "$count" = "$n" ]; then echo "  ok: $fx: $mode count $n $text"
        else echo "  FAIL: $fx: $mode count: wanted $n, got $count: $text"; fail=1; fi ;;
      body)
        fnname="${rest%% *}"; rest="${rest#* }"
        what="${rest%% *}"; text="${rest#* }"
        body="$(ir_fn_body "$ll" "$fnname")"
        if [ -z "$body" ]; then echo "  FAIL: $fx: $mode: no define for @$fnname"; fail=1; continue; fi
        case "$what" in
          has)
            if has "$body" -F -- "$text"; then echo "  ok: $fx: $mode body $fnname has $text"
            else echo "  FAIL: $fx: $mode body $fnname missing: $text"; fail=1; fi ;;
          lacks)
            if has "$body" -F -- "$text"; then echo "  FAIL: $fx: $mode body $fnname unwanted: $text"; fail=1
            else echo "  ok: $fx: $mode body $fnname lacks $text"; fi ;;
          *) echo "  FAIL: $fx: bad body directive: $line"; fail=1 ;;
        esac ;;
      *) echo "  FAIL: $fx: bad directive: $line"; fail=1 ;;
    esac
  done < "$side"
}

mkdir -p "$GOLD"
for src in "$FIX"/*.spr; do
  fx="$(basename "$src" .spr)"
  stress=0
  grep -qx 'stress' "$FIX/$fx.ir" 2>/dev/null && stress=1

  built=1
  for mode in on off; do
    build "$fx" "$mode"; rc=$?
    if [ "$rc" -eq 2 ]; then
      echo "  FAIL: $fx: $mode build timed out after ${COMPILE_LIMIT}s"; fail=1; built=0
    elif [ "$rc" -ne 0 ]; then
      echo "  FAIL: $fx: $mode build failed"; head -5 "$TMP/$fx.$mode.err" "$TMP/$fx.$mode.link" 2>/dev/null; fail=1; built=0
    fi
  done
  [ "$built" -eq 1 ] || continue

  run_one "$stress" "$TMP/$fx.on" > "$TMP/$fx.on.out"
  run_one "$stress" "$TMP/$fx.off" > "$TMP/$fx.off.out"
  if [ "$snapshot" -eq 1 ]; then
    cp "$TMP/$fx.off.out" "$GOLD/$fx.out"; echo "  snapshot: $fx"; continue
  fi
  if ! cmp -s "$TMP/$fx.on.out" "$TMP/$fx.off.out"; then
    echo "  FAIL: $fx: pass on and off differ"
    diff "$TMP/$fx.off.out" "$TMP/$fx.on.out" | head -6; fail=1
  elif ! cmp -s "$TMP/$fx.on.out" "$GOLD/$fx.out"; then
    echo "  FAIL: $fx: output differs from $GOLD/$fx.out"
    diff "$GOLD/$fx.out" "$TMP/$fx.on.out" | head -6; fail=1
  else
    echo "  ok: $fx: output"
  fi
  check_ir "$fx"
done

if [ "$snapshot" -eq 1 ]; then echo "$PASS-gate: snapshot written"; exit 0; fi
if [ "$fail" -eq 0 ]; then echo "$PASS-gate: PASS"; else echo "$PASS-gate: FAIL"; fi
exit "$fail"
