#!/usr/bin/env bash
# Pass corpus check (docs/specialisation-v0.md §7 M2; docs/closure-specialisation-v0.md §6).
#
# Compiles every golden-IR corpus file (examples/*.sprout, tests/smoke_shapes/*.spr) with the
# pass off and on, using the invocation the golden scripts use. The pass is `spec` (off is
# SPROUT_OPT_OFF=spec,fnspec, on is SPROUT_OPT_OFF=fnspec) or, with `--pass fnspec`, `fnspec`
# (off is SPROUT_OPT_OFF=fnspec, on is the default). `spec` runs with fnspec off in both builds:
# fnspec's budget reacts to the copies spec adds, so a function fnspec had copied away can stay
# defined, and the check would flag a define that is not spec's. The sentinel is some `$spec_` define, or some `$fn_` define for
# fnspec, so a pass that copies nothing fails. `just gate` runs both modes. Checks:
#   A (--off-golden-ref <ref> only): the pass-off output equals the golden at <ref>, byte for byte.
#   B: every define the pass adds is a `$spec_` clone, a `$fn_` copy or a `$lam<k>` lambda of a
#      pass-off define, a lifted `__sprout_ir_*` function, or a CPR worker `X_worker` (X defined
#      off and on) called from a copy or from another such worker; every define it removes has no
#      reference left in the pass-on IR. The rule is in spec_corpus_lib.sh, tested by
#      `just test-spec-corpus-rule`.
#   C: each program in tests/spec_corpus_run.txt prints the same text and exit status on and off.
# Each compile is bounded at 60 s, each run at 30 s.
#
# Run: mise exec -- just spec-corpus-check [--pass spec|fnspec] [--off-golden-ref <git-ref>]
set -uo pipefail

C="${SPROUT_STAGE1:-build/compile_driver_bin_stage1}"
GOLD="tests/golden/ir"
RUNLIST="tests/spec_corpus_run.txt"
TMP="$(mktemp -d /tmp/sprout_speccorpus_XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
COMPILE_LIMIT=60
RUN_LIMIT=30
fail=0
ref=""
PASS=spec
USAGE="usage: $0 [--pass spec|fnspec] [--off-golden-ref <ref>]"
while [ $# -gt 0 ]; do
  case "$1" in
    --off-golden-ref) [ $# -ge 2 ] || { echo "$USAGE" >&2; exit 2; }; ref="$2"; shift 2 ;;
    --pass) [ $# -ge 2 ] || { echo "$USAGE" >&2; exit 2; }; PASS="$2"; shift 2 ;;
    *) echo "$USAGE" >&2; exit 2 ;;
  esac
done
case "$PASS" in
  spec)   SENTINEL='$spec_' ;;
  fnspec) SENTINEL='$fn_' ;;
  *) echo "$USAGE" >&2; exit 2 ;;
esac
# The switches must not leak in from the caller.
unset SPROUT_OPT_OFF

if [[ "$(uname)" == "Darwin" ]]; then
  CLANG_EXTRA=(-framework Security -framework CoreFoundation)
else
  CLANG_EXTRA=()
fi

source "$(dirname "${BASH_SOURCE[0]}")/golden_ir_lib.sh"
source "$(dirname "${BASH_SOURCE[0]}")/spec_corpus_lib.sh"

gold_exists() { # <src>
  if [ -n "$ref" ]; then git cat-file -e "$ref:$GOLD/$(flatten_name "$1")" 2>/dev/null
  else [ -f "$GOLD/$(flatten_name "$1")" ]; fi
}

gold_show() { # <src>
  if [ -n "$ref" ]; then git show "$ref:$GOLD/$(flatten_name "$1")"; else cat "$GOLD/$(flatten_name "$1")"; fi
}

# <on|off> -> sets ENVS to the env argv for the compiler: `env` plus the pass's SPROUT_OPT_OFF.
# Starts with `env` so the array is never empty (macOS bash 3.2 errors on "${empty[@]}" under -u).
set_envs() {
  ENVS=(env)
  if [ "$PASS" = fnspec ]; then
    [ "$1" = off ] && ENVS+=(SPROUT_OPT_OFF=fnspec)
  elif [ "$1" = off ]; then
    ENVS+=(SPROUT_OPT_OFF=spec,fnspec)
  else
    ENVS+=(SPROUT_OPT_OFF=fnspec)
  fi
  return 0
}

# <src> <on|off> <out.ll> -> compiles to <out.ll> (stdout) and <out.ll>.err; 0 ok, 1 fail, 2 timeout
compile() {
  local src="$1" mode="$2" ll="$3" ec
  set_envs "$mode"
  limited "$COMPILE_LIMIT" "${ENVS[@]}" "$C" --use-ir-codegen stdlib "$src" > "$ll" 2> "$ll.err"
  ec=$?
  [ "$ec" -eq 142 ] && return 2
  [ "$ec" -ne 0 ] && return 1
  opt --passes=verify "$ll" -o /dev/null 2> "$ll.verify" || return 1
  return 0
}

refs() { # <ll> -> sorted unique global names referenced (@name and @"quoted name", without @ or quotes)
  { grep -o '@[-A-Za-z$._0-9]*' "$1" | sed 's/^@//'
    grep -o '@"[^"]*"' "$1" | sed 's/^@"//; s/"$//'
  } | LC_ALL=C sort -u
}

run_one() { # <binary> -> combined output plus an exit line
  local out ec
  out="$(limited "$RUN_LIMIT" "$@" 2>&1 </dev/null)"; ec=$?
  printf '%s\nexit=%s\n' "$out" "$ec"
}

nfiles=0
nruns=0
ncopies=0  # files whose pass-on IR has a sentinel define; 0 means the pass never ran
for src in examples/*.sprout tests/smoke_shapes/*.spr; do
  [ -f "$src" ] || continue
  gold_exists "$src" || continue
  nfiles=$((nfiles + 1))
  name="$(flatten_name "$src")"
  ok=1
  for mode in off on; do
    compile "$src" "$mode" "$TMP/$name.$mode.ll"; rc=$?
    if [ "$rc" -eq 2 ]; then
      echo "FAIL: $src: $mode compile timed out after ${COMPILE_LIMIT}s"; fail=1; ok=0
    elif [ "$rc" -ne 0 ]; then
      echo "FAIL: $src: $mode compile or verify failed"
      head -5 "$TMP/$name.$mode.ll.err" "$TMP/$name.$mode.ll.verify" 2>/dev/null; fail=1; ok=0
    fi
  done
  [ "$ok" -eq 1 ] || continue

  if [ -n "$ref" ]; then
    # The golden scripts capture stdout and stderr together.
    if [ -s "$TMP/$name.off.ll.err" ]; then
      set_envs off
      limited "$COMPILE_LIMIT" "${ENVS[@]}" "$C" --use-ir-codegen stdlib "$src" > "$TMP/$name.off.2" 2>&1
    else
      cp "$TMP/$name.off.ll" "$TMP/$name.off.2"
    fi
    gold_show "$src" > "$TMP/$name.gold"
    if cmp -s "$TMP/$name.off.2" "$TMP/$name.gold"; then echo "ok: $src: off equals golden at $ref"
    else
      echo "FAIL: $src: off output differs from golden at $ref"
      diff "$TMP/$name.gold" "$TMP/$name.off.2" | head -10; fail=1
    fi
  fi

  defs "$TMP/$name.off.ll" > "$TMP/off.defs"
  defs "$TMP/$name.on.ll" > "$TMP/on.defs"
  grep -qF -- "$SENTINEL" "$TMP/on.defs" && ncopies=$((ncopies + 1))
  bad=0
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    echo "FAIL: $src: unexpected added define: $n"; bad=1
  done < <(spec_added_rejects "$TMP/off.defs" "$TMP/on.defs" "$TMP/$name.on.ll")
  refs "$TMP/$name.on.ll" > "$TMP/on.refs"
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    echo "FAIL: $src: removed define $n still referenced"; bad=1
  done < <(LC_ALL=C comm -23 "$TMP/off.defs" "$TMP/on.defs" | LC_ALL=C comm -12 - "$TMP/on.refs")
  if [ "$bad" -eq 0 ]; then echo "ok: $src: defines"; else fail=1; fi
done

if [ ! -f "$RUNLIST" ]; then echo "FAIL: missing $RUNLIST"; fail=1; fi
while IFS= read -r p || [ -n "$p" ]; do
  case "$p" in ''|'#'*) continue ;; esac
  if [ ! -f "$p" ]; then echo "FAIL: run list: $p does not exist"; fail=1; continue; fi
  if ! gold_exists "$p"; then echo "FAIL: run list: $p has no golden"; fail=1; continue; fi
  name="$(flatten_name "$p")"
  if [ ! -f "$TMP/$name.on.ll" ] || [ ! -f "$TMP/$name.off.ll" ]; then
    echo "FAIL: run list: $p was not compiled"; fail=1; continue
  fi
  nruns=$((nruns + 1))
  built=1
  for mode in off on; do
    clang "$TMP/$name.$mode.ll" runtime/*.c -O0 "${CLANG_EXTRA[@]}" -o "$TMP/$name.$mode" 2> "$TMP/$name.$mode.link" || {
      echo "FAIL: $p: $mode link failed"; head -5 "$TMP/$name.$mode.link"; fail=1; built=0; }
  done
  [ "$built" -eq 1 ] || continue
  run_one "$TMP/$name.off" > "$TMP/$name.off.out"
  run_one "$TMP/$name.on" > "$TMP/$name.on.out"
  if cmp -s "$TMP/$name.off.out" "$TMP/$name.on.out"; then echo "ok: $p: run"
  else
    echo "FAIL: $p: run output differs, pass on vs off"
    diff "$TMP/$name.off.out" "$TMP/$name.on.out" | head -10; fail=1
  fi
done < "$RUNLIST"

if [ "$ncopies" -eq 0 ]; then echo "FAIL: no file has a $SENTINEL define: the $PASS pass made no copy"; fail=1; fi
echo "spec-corpus-check ($PASS): $nfiles files checked ($ncopies with copies), $nruns runs"
if [ "$fail" -eq 0 ]; then echo "spec-corpus-check ($PASS): PASS"; else echo "spec-corpus-check ($PASS): FAIL"; fi
exit "$fail"
