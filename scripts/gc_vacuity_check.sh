#!/usr/bin/env bash
# Vacuity gate — docs/gc-byte-trigger-v0.md §6, docs/gates.md §GC vacuity gate.
#
# A GC rooting test that never collects passes for the wrong reason. Each program in
# tests/gc_vacuity.list must show at least one collection that is not the exit one under
# SPROUT_DEBUG_GC=1 at the default trigger. A change to the trigger's defaults re-runs it.
#
#   scripts/gc_vacuity_check.sh              # check the committed list
#   scripts/gc_vacuity_check.sh <list>       # check <list> (one path per line, `#` starts a comment)
#   scripts/gc_vacuity_check.sh --self-test  # a program that does not collect must make the gate fail
set -uo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO" || exit 1
# The recipe passes its build dir: the Linux container builds into /tmp/build, not build/.
BIN="${SPROUT_STAGE1:-build/compile_driver_bin_stage1}"
EXTRA=()
[ "$(uname -s)" = Darwin ] && EXTRA=(-framework Security -framework CoreFoundation)

TMPD=$(mktemp -d "${TMPDIR:-/tmp}/gc_vacuity_XXXXXX"); trap 'rm -rf "$TMPD"' EXIT

build_runtime() {
  mkdir -p "$TMPD/rtobj"
  local src
  for src in runtime/*.c; do
    clang -c "$src" -O2 "${EXTRA[@]}" -o "$TMPD/rtobj/$(basename "$src" .c).o" 2>"$TMPD/rt.err" \
      || { echo "gc-vacuity-check: runtime compile failed ($src)" >&2; cat "$TMPD/rt.err" >&2; return 1; }
  done
}

# check_one <program> <tag>: prints "ok <n>" or the reason it failed; exit status 0 only for ok.
check_one() {
  local src=$1 tag=$2
  [ -f "$src" ] || { echo "$src: no such file"; return 1; }
  "$BIN" --emit-ir "$REPO/stdlib" --package-root "$REPO" "$src" > "$TMPD/$tag.ll" 2>"$TMPD/$tag.err" \
    || { echo "$src: compile failed: $(head -c 300 "$TMPD/$tag.err")"; return 1; }
  clang "$TMPD/$tag.ll" "$TMPD/rtobj"/*.o "${EXTRA[@]}" -o "$TMPD/$tag.bin" 2>"$TMPD/$tag.err" \
    || { echo "$src: link failed: $(head -c 300 "$TMPD/$tag.err")"; return 1; }
  env -u SPROUT_GC_THRESHOLD -u SPROUT_GC_MINOR -u SPROUT_GC_ADAPT_RATIO -u SPROUT_GC_ADAPT_CAP \
      -u SPROUT_GC_ADAPT_FACTOR -u SPROUT_GC_UNSCANNED_WEIGHT -u SPROUT_GC_STRESS \
      SPROUT_DEBUG_GC=1 SPROUT_STDLIB_ROOT="$REPO/stdlib" "$TMPD/$tag.bin" </dev/null >"$TMPD/$tag.out" 2>"$TMPD/$tag.log"
  local rc=$? n
  [ "$rc" = 0 ] || { echo "$src: exit $rc"; return 1; }
  n=$(grep '^\[sprout gc\] cycle=' "$TMPD/$tag.log" | grep -vc 'reason=atexit')
  [ "$n" -ge 1 ] || { echo "$src: no collection before exit"; return 1; }
  echo "ok $n"
}

check_list() { # <list> -> 0 when every program collects before exit
  local list=$1 bad=0 i=0 line src
  local -a srcs=()
  while IFS= read -r line; do
    src=${line%%#*}; src=${src//[[:space:]]/}
    [ -n "$src" ] && srcs+=("$src")
  done < "$list"
  [ "${#srcs[@]}" -gt 0 ] || { echo "gc-vacuity-check: $list names no program" >&2; return 1; }
  local jobs; jobs=$(bash "$REPO/scripts/test_jobs.sh")
  for src in "${srcs[@]}"; do
    ( check_one "$src" "$i" > "$TMPD/$i.res" ) &
    i=$((i + 1))
    (( i % jobs == 0 )) && wait
  done
  wait
  for i in "${!srcs[@]}"; do
    if grep -q '^ok ' "$TMPD/$i.res" 2>/dev/null; then
      echo "  ${srcs[$i]}: $(cut -d' ' -f2 "$TMPD/$i.res") collections before exit"
    else
      echo "gc-vacuity-check: $(cat "$TMPD/$i.res" 2>/dev/null)" >&2
      bad=1
    fi
  done
  return $bad
}

build_runtime || exit 1

if [ "${1:-}" = "--self-test" ]; then
  # A program that allocates almost nothing, on a list of its own: the gate must fail on it.
  printf 'module main\n\nfn main() -> Unit !{IO} = print("x")\n' > "$TMPD/idle.spr"
  printf '%s\n' "$TMPD/idle.spr" > "$TMPD/idle.list"
  if check_list "$TMPD/idle.list" 2> "$TMPD/self.err"; then
    echo "gc-vacuity-check self-test: a program that never collects passed" >&2; exit 1
  fi
  grep -q 'no collection before exit' "$TMPD/self.err" \
    || { echo "gc-vacuity-check self-test: wrong failure:" >&2; cat "$TMPD/self.err" >&2; exit 1; }
  # A program that does collect passes.
  printf '%s\n' tests/gc_bytes/units_probe.spr > "$TMPD/busy.list"
  check_list "$TMPD/busy.list" >/dev/null 2> "$TMPD/self.err" \
    || { echo "gc-vacuity-check self-test: a collecting program failed:" >&2; cat "$TMPD/self.err" >&2; exit 1; }
  echo "gc-vacuity-check self-test: ok"
  exit 0
fi

check_list "${1:-$REPO/tests/gc_vacuity.list}" || exit 1
echo "==> gc-vacuity-check ✓"
