#!/usr/bin/env bash
# Gate: what a C callback must refuse or survive (docs/c-callbacks-v0.md §6.2, D3a, D4a). Each case in
# tests/c_callback_traps/ is a Sprout program that C calls back into, linked with helper.c; the gate
# checks its exit status and its stdout and its stderr separately, byte for byte, against
# <case>.out and <case>.err. The two streams are never merged: stderr is unbuffered and stdout is
# line-buffered, so a merged capture orders them by accident.
#
#   chan_send_room   `chan_send` into a channel with room traps on entry, not when the buffer fills.
#   task_sleep       `task_sleep` traps.
#   task_yield       `task_yield` traps.
#   accept_parks     `accept` traps; `try_accept` (try_accept_ok) does not.
#   try_accept_ok    `try_accept` never parks, so it runs inside a callback.
#   panic_partial    a panic leaves through `_Exit` after a flush: a `term_write` with no newline
#                    before it is still on stdout.
#   abort_match      so does `sprout_abort_match`, the end of a match no arm covers (helper.c calls it).
#   foreign_thread   C calls the callback from a pthread: exit 70 and the message, no Sprout code runs.
#   depth_restored   a callback that returns leaves nothing behind: a parking operation after it works.
#
# Every case is built at -O0 and -O2.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${SPROUT_TRAPS_BIN:-$ROOT/build/compile_driver_bin_stage1}"
STDLIB="${SPROUT_TRAPS_STDLIB:-$ROOT/stdlib}"
CC_EXTRA="${SPROUT_TRAPS_CC_EXTRA:-}"
CASES="$ROOT/tests/c_callback_traps"
TMPD=$(mktemp -d /tmp/sprout_cbtraps_XXXXXX)
trap 'rm -rf "$TMPD"' EXIT
fail=0

bad() { echo "c-callback-traps: FAIL $*" >&2; fail=1; }

# case|expected exit status
table="chan_send_room|1
task_sleep|1
task_yield|1
accept_parks|1
try_accept_ok|0
panic_partial|1
abort_match|1
foreign_thread|70
depth_restored|0"

# The runtime is compiled once (each source -> its own .o) per optimisation level.
for opt in -O0 -O2; do
  mkdir -p "$TMPD/rt$opt"
  for src in "$ROOT"/runtime/*.c; do
    # shellcheck disable=SC2086
    clang -c "$src" "$opt" $CC_EXTRA -o "$TMPD/rt$opt/$(basename "$src" .c).o" 2> "$TMPD/rt.err" \
      || { echo "c-callback-traps: runtime compile failed ($src)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
  done
done

total=0
while IFS='|' read -r name want_rc; do
  [ -n "$name" ] || continue
  spr="$CASES/$name.spr"
  [ -f "$spr" ] || { bad "$name: $spr is missing"; continue; }
  "$BIN" --emit-ir --target "$(clang -print-target-triple)" "$STDLIB" --package-root "$ROOT" "$spr" > "$TMPD/$name.ll" 2> "$TMPD/$name.emit" \
    || { bad "$name: emit-IR failed"; cat "$TMPD/$name.emit" >&2; continue; }
  for opt in -O0 -O2; do
    exe="$TMPD/$name$opt"
    # shellcheck disable=SC2086
    clang "$TMPD/$name.ll" "$CASES/helper.c" "$TMPD/rt$opt"/*.o "$opt" $CC_EXTRA -lm -o "$exe" 2> "$TMPD/$name.link" \
      || { bad "$name $opt: link failed"; cat "$TMPD/$name.link" >&2; continue; }
    "$exe" > "$TMPD/$name.stdout" 2> "$TMPD/$name.stderr" < /dev/null
    rc=$?
    total=$((total + 1))
    if [ "$rc" -ne "$want_rc" ]; then bad "$name $opt: exit status $rc, want $want_rc"; fi
    if ! cmp -s "$TMPD/$name.stdout" "$CASES/$name.out"; then
      bad "$name $opt: stdout differs"; diff "$CASES/$name.out" "$TMPD/$name.stdout" | head -5 >&2
    fi
    if ! cmp -s "$TMPD/$name.stderr" "$CASES/$name.err"; then
      bad "$name $opt: stderr differs"; diff "$CASES/$name.err" "$TMPD/$name.stderr" | head -5 >&2
    fi
  done
done <<< "$table"

if [ "$total" -eq 0 ]; then echo "c-callback-traps: no case ran" >&2; exit 1; fi
if [ "$fail" -ne 0 ]; then exit 1; fi
echo "==> c-callback-traps ✓ ($total runs)"
