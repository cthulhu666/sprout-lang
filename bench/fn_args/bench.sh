#!/usr/bin/env bash
# Cost of a `Maybe`-returning function passed as an argument, against direct recursion.
#
# Compiles fn_args_bench.sprout with stage 1, checks the emitted IR of each path, links it at -O2
# against the runtime as separate translation units (as `just test` builds programs), and times
# each A/B pair ROUNDS times. The order within a pair alternates per round. Prints the median ms
# per path, the gap (A - B) and the ratio A / B. Not a gate: the numbers are wall-clock. A pair
# whose two checksums differ fails the run. `fm_lambda0` (a lambda with no capture) is paired with
# `fm_direct` at GRID_W=1000 only, so `fm_direct` is timed twice per round and its median is over
# both runs. `fm_lambda_gen` (the same work, with a capture `fnspec` leaves unannotated) is paired
# with `fm_lambda`, which is then timed in two pairs. `fm_lambda_tag` is `fm_lambda_gen` with the
# capture annotated; that pair prices the unannotated type.
#
# usage: bench.sh [rounds]   (default 5)
# env:   SPROUT_STAGE1  compiler binary (default build/compile_driver_bin_stage1)
#        FNSPEC         default 1: compile with the pass on, and check that each lambda site calls
#                       a copy that calls the lifted lambda directly, builds no closure and
#                       allocates no `Just` (the compiler must have the pass on by default; the
#                       committed seed may not). 0: compile with SPROUT_OPT_OFF=fnspec, and check
#                       that each lambda is a closure called through `list_filter_map_go`
#        BENCH_OUT      output directory (default: a temporary one, removed on exit)
#        GRID_W         grid width (default 1000, so 1,000,000 cells)
#        GC_THRESHOLD   SPROUT_GC_THRESHOLD for the timed runs (default: unset)
# Every other SPROUT_* variable is cleared for the timed runs.
set -euo pipefail

ROUNDS="${1:-5}"
DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
STAGE1="${SPROUT_STAGE1:-$REPO/build/compile_driver_bin_stage1}"
W="${GRID_W:-1000}"
SRC="$DIR/fn_args_bench.sprout"

if [[ -n "${BENCH_OUT:-}" ]]; then
  OUT="$BENCH_OUT"; mkdir -p "$OUT"
else
  OUT="$(mktemp -d "${TMPDIR:-/tmp}/fn_args_XXXXXX")"
  trap 'rm -rf "$OUT"' EXIT
fi
LL="$OUT/bench.ll"
BIN="$OUT/bench"

case "$(uname -s)" in
  Darwin) CLANG_EXTRA="-framework Security -framework CoreFoundation" ;;
  *) CLANG_EXTRA="" ;;
esac

RUN_ENV=(env)
for v in $(compgen -e | grep '^SPROUT_' || true); do RUN_ENV+=(-u "$v"); done
if [[ -n "${GC_THRESHOLD:-}" ]]; then RUN_ENV+=("SPROUT_GC_THRESHOLD=$GC_THRESHOLD"); fi

if [[ ! -x "$STAGE1" ]]; then
  echo "ERROR: $STAGE1 not found (run: just bootstrap-from-seed)" >&2
  exit 1
fi

if [[ "${FNSPEC:-1}" == 0 ]]; then
  echo "==> Compiling (SPROUT_OPT_OFF=fnspec)" >&2
  SPROUT_OPT_OFF=fnspec "$STAGE1" --emit-ir "$REPO/stdlib" --package-root "$REPO" "$SRC" > "$LL"
else
  echo "==> Compiling" >&2
  env -u SPROUT_OPT_OFF "$STAGE1" --emit-ir "$REPO/stdlib" --package-root "$REPO" "$SRC" > "$LL"
fi

# --- IR check -------------------------------------------------------------------------------
# body <name regex>: the text of every function whose name matches.
body() { awk -v n="$1" '/^define / { p = ($0 ~ "^define .*@" n "\\(") } p { print }' "$LL"; }
# lambda_calling <callee regex>: the name of the lambda whose text calls the callee.
lambda_calling() {
  awk -v c="$1" '/^define / { name = $0; sub(/^define [^@]*@/, "", name); sub(/\(.*/, "", name) }
                 name ~ /^__sprout_ir_lambda_/ && $0 ~ ("call [^@]*@" c "\\(") { print name }' "$LL" | sort -u
}

# lambda_loading <global regex>: the lambdas whose text loads the global.
lambda_loading() {
  awk -v g="$1" '/^define / { name = $0; sub(/^define [^@]*@/, "", name); sub(/\(.*/, "", name) }
                 name ~ /^__sprout_ir_lambda_/ && $0 ~ ("load [^@]*@" g "$") { print name }' "$LL" | sort -u
}

FAIL=0
# expect <function regex> <pattern> <exact count> <what the path claims>
# An empty function text fails: a zero count over nothing proves nothing.
expect() {
  local got
  if [[ -z "$(body "$1")" ]]; then
    printf '  FAIL  %-44s no function matches @%s\n' "$4" "$1"
    FAIL=1
    return
  fi
  got="$(body "$1" | grep -cE -- "$2" || true)"
  if [[ "$got" == "$3" ]]; then
    printf '  ok    %-44s %-34s = %s\n' "$4" "$2" "$got"
  else
    printf '  FAIL  %-44s %-34s = %s, want %s\n' "$4" "$2" "$got" "$3"
    FAIL=1
  fi
}

echo "==> IR check" >&2
# The check returns Maybe: callers get the CPR worker, a closure caller gets the boxed `Just`.
expect 'main\.checked_index' 'sprout_alloc_obj\(i64 1, i64 1\)' 1 "checked_index: boxes its Just"
expect 'main\.checked_index_worker' 'sprout_alloc_obj\(i64 1, i64 1\)' 0 "worker: no Just"
# Direct path: the call site matches the result; it calls the worker, never the boxed form.
expect 'main\.neighbours_direct' 'call i128 @main\.checked_index_worker' 1 "fm_direct: calls the worker"
expect 'main\.neighbours_direct' 'call i64 @main\.checked_index\(' 0 "fm_direct: no boxed call"
expect 'main\.fold_loop' 'call i128 @main\.checked_index_worker' 1 "fold_direct: calls the worker"
expect 'main\.fold_loop' 'call i64 @main\.checked_index\(' 0 "fold_direct: no boxed call"
# Fold step: `fold_step` matches at the call site, so it calls the worker.
expect 'main\.fold_step' 'call i128 @main\.checked_index_worker' 1 "fold_lambda: step calls the worker"

# An indirect call through a closure's code pointer, whatever its signature.
INDIRECT='call i64 \([^)]*\) %t\$[0-9]+\$code'
# Pass on: the holder of each lambda site calls the copy and builds no closure; the copy of the
# `_go` helper calls the lifted lambda directly (`<callee>`, a regex), makes no indirect call and
# allocates no `Just`. <holder> <copy of the entry function> <copy of go> <callee> <name>
expect_copy() {
  expect "main\\.$1" "call i64 @$2\\(" 1 "$5: calls the copy"
  expect "main\\.$1" 'sprout_alloc_closure' 0 "$5: builds no closure"
  expect "$3" "call [^@]*@$4\\(" 1 "$5: copy calls the lambda"
  expect "$3" "$INDIRECT" 0 "$5: copy makes no indirect call"
  expect "$3" 'sprout_alloc_obj\(i64 1, i64 1\)' 0 "$5: copy allocates no Just"
}

if [[ "${FNSPEC:-1}" == 0 ]]; then
  # Pass off: each lambda is a closure that returns checked_index's boxed result to
  # list_filter_map_go. `fm_lambda0`'s loads `grid_bound`, the `_gen` and `_tag` lambdas call `tag_never`.
  GB_LAMBDA="$(lambda_loading 'main\.grid_bound')"
  GEN_LAMBDA="$(lambda_calling 'main\.tag_never')"
  FM_LAMBDA="$(comm -23 <(lambda_calling 'main\.checked_index') \
    <(printf '%s\n%s\n' "$GB_LAMBDA" "$GEN_LAMBDA" | sort -u))"
  if [[ "$(printf '%s\n' "$FM_LAMBDA" | grep -c .)" != 1 ]]; then
    printf '  FAIL  %-44s want exactly one lambda calling the boxed form, got: %s\n' \
      "fm_lambda: lambda body" "${FM_LAMBDA:-none}"
    FAIL=1
  else
    expect "$FM_LAMBDA" 'call i64 @main\.checked_index\(' 1 "fm_lambda: lambda calls the boxed form"
    expect "$FM_LAMBDA" 'checked_index_worker' 0 "fm_lambda: lambda has no worker"
  fi
  # `fm_lambda_gen` and `fm_lambda_tag` have the same lambda body: two lambdas call `tag_never`.
  if [[ "$(printf '%s\n' "$GEN_LAMBDA" | grep -c .)" != 2 ]]; then
    printf '  FAIL  %-44s want exactly two lambdas, got: %s\n' "fm_lambda_gen, fm_lambda_tag: lambda bodies" "${GEN_LAMBDA:-none}"
    FAIL=1
  else
    for l in $GEN_LAMBDA; do
      expect "$l" 'call i64 @main\.checked_index\(' 1 "fm_lambda_gen, tag: lambda calls the boxed form"
    done
  fi
  for want in "fm_lambda0:$GB_LAMBDA"; do
    if [[ "$(printf '%s\n' "${want#*:}" | grep -c .)" != 1 ]]; then
      printf '  FAIL  %-44s want exactly one lambda, got: %s\n' "${want%%:*}: lambda body" "${want#*:}"
      FAIL=1
    else
      expect "${want#*:}" 'call i64 @main\.checked_index\(' 1 "${want%%:*}: lambda calls the boxed form"
    fi
  done
  expect 'list_filter_map_go' "$INDIRECT" 1 "fm_lambda: go calls the closure"
  expect 'list_filter_map_go' 'checked_index' 0 "fm_lambda: go names no worker"
  # The placeholder `fold_step(vals, bound, _, _)` is a closure that calls the step.
  FOLD_LAMBDA="$(lambda_calling 'main\.fold_step')"
  if [[ "$(printf '%s\n' "$FOLD_LAMBDA" | grep -c .)" != 1 ]]; then
    printf '  FAIL  %-44s want exactly one closure calling fold_step, got: %s\n' \
      "fold_lambda: closure body" "${FOLD_LAMBDA:-none}"
    FAIL=1
  fi
  expect 'list_fold_go' "$INDIRECT" 1 "fold_lambda: go calls the closure"
else
  # No lambda that calls a step is left as a closure.
  LEFT="$(lambda_calling 'main\.(checked_index|tag_never|fold_step)'; lambda_loading 'main\.grid_bound')"
  if [[ -n "$LEFT" ]]; then
    printf '  FAIL  %-44s a closure is still built: %s\n' "no closure left" "$(printf '%s' "$LEFT" | tr '\n' ' ')"
    FAIL=1
  fi
  for h in cells_lambda:fm_lambda cells_lambda0:fm_lambda0 cells_gen:fm_lambda_gen cells_tag:fm_lambda_tag; do
    holder="${h%%:*}"; name="${h##*:}"
    expect_copy "$holder" "list_filter_map[\$]fn_0_main_${holder}_lam0" \
      "list_filter_map_go[\$]fn_0_main_${holder}_lam0" "main\\.${holder}[\$]lam0_worker" "$name"
    expect "main\\.${holder}[\$]lam0_worker" 'sprout_alloc_obj\(i64 1, i64 1\)' 0 "$name: worker allocates no Just"
  done
  expect_copy folds_lambda "list_fold[\$]fn_0_main_folds_lambda_lam0" \
    "list_fold_go[\$]fn_0_main_folds_lambda_lam0" 'main\.folds_lambda[$]lam0' fold_lambda
fi

if [[ "$FAIL" != 0 ]]; then
  echo "ERROR: the IR does not match the paths' claims" >&2
  exit 1
fi

echo "==> Linking" >&2
# shellcheck disable=SC2086
clang "$LL" "$REPO"/runtime/*.c -O2 $CLANG_EXTRA -o "$BIN" 2> "$OUT/link.err" \
  || { cat "$OUT/link.err" >&2; exit 1; }

# --- Runs -----------------------------------------------------------------------------------
SAMPLES="$OUT/samples.tsv"
: > "$SAMPLES"
echo "SPROUT_* in the timed runs: $("${RUN_ENV[@]}" env | grep '^SPROUT_' | tr '\n' ' ' || true)" >&2
echo "load average: $( (uptime 2>/dev/null || echo unknown) | sed 's/.*load averages*: *//')" >&2

run_one() {
  local line
  if ! line="$("${RUN_ENV[@]}" "$BIN" "$1" "$W")"; then
    echo "ERROR: '$1 $W' exited non-zero" >&2
    exit 1
  fi
  printf '%s\n' "$line" \
    | awk '{ split($3, t, "="); split($4, c, "="); printf "%s\t%s\t%s\n", $1, t[2], c[2] }' >> "$SAMPLES"
}

PAIRS="fm_lambda:fm_direct fm_lambda0:fm_direct fold_lambda:fold_direct fm_lambda_gen:fm_lambda fm_lambda_gen:fm_lambda_tag"
# fm_lambda0 names the 1000 x 1000 grid, so the program refuses another width.
if [[ "$W" != 1000 ]]; then PAIRS="fm_lambda:fm_direct fold_lambda:fold_direct fm_lambda_gen:fm_lambda fm_lambda_gen:fm_lambda_tag"; fi
for r in $(seq 1 "$ROUNDS"); do
  echo "==> round $r/$ROUNDS" >&2
  for pair in $PAIRS; do
    a="${pair%%:*}"; b="${pair##*:}"
    if (( r % 2 == 1 )); then run_one "$a"; run_one "$b"; else run_one "$b"; run_one "$a"; fi
  done
done

# median <path>: the median wall time in microseconds.
median() { awk -F'\t' -v p="$1" '$1 == p { print $2 }' "$SAMPLES" | sort -n \
  | awk '{ v[NR] = $1 } END { print (NR % 2 ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2) }'; }
# checksums <path>: the distinct checksums seen.
checksums() { awk -F'\t' -v p="$1" '$1 == p { print $3 }' "$SAMPLES" | sort -u; }

echo "grid ${W} x ${W}, median of $ROUNDS rounds, order alternates per round"
echo "| pair | A (lambda) ms | B (direct) ms | gap A-B ms | ratio A/B |"
echo "|---|---:|---:|---:|---:|"
for pair in $PAIRS; do
  a="${pair%%:*}"; b="${pair##*:}"
  ca="$(checksums "$a")"; cb="$(checksums "$b")"
  if [[ "$(printf '%s\n' "$ca" | wc -l | tr -d ' ')" != 1 || "$ca" != "$cb" ]]; then
    echo "ERROR: checksum mismatch: $a = [$ca], $b = [$cb]" >&2
    exit 1
  fi
  ma="$(median "$a")"; mb="$(median "$b")"
  awk -v n="$a vs $b" -v a="$ma" -v b="$mb" -v c="$ca" 'BEGIN {
    printf "| %s (checksum %s) | %.1f | %.1f | %.1f | %.2f |\n", n, c, a / 1000, b / 1000, (a - b) / 1000, a / b }'
done
