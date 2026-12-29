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
#   park_ops         one program, run once per operation with CB_OP set: each of `chan_recv`,
#                    `chan_select`, `task_await`, `scope_join`, `await_deadline` (a `with_timeout`),
#                    `tcp_connect`, `tcp_read_exact`, `tcp_write`, `tcp_write_all`, `http_request` and
#                    `proc_run_raw` traps, named.
#   tcp_wait_modes, tcp_write_all_timeout_modes, term_read_avail_modes
#                    the entries with a caller-chosen mode that never parks (`ms`, `idle_ms` or
#                    `timeout_ms` at 0 or below): that mode runs, the waiting one traps.
#   panic_partial    a panic leaves through `_Exit` after a flush: a `term_write` with no newline
#                    before it is still on stdout.
#   abort_match      so does `sprout_abort_match`, the end of a match no arm covers (helper.c calls it).
#   terminal_restore the exit path also puts the terminal back: the case panics in a callback with a
#                    pseudo-terminal in raw mode, and helper.c reads its modes once the child is gone.
#   foreign_thread   C calls the callback from a pthread: exit 70 and the message, no Sprout code runs.
#   depth_restored   two nested callbacks that return leave nothing behind: a parking operation after
#                    them works.
#   listener_poll_parks, listener_wait_in_callback, listener_wait_queued
#                    a C listener inside a callback (docs/c-listeners-v0.md §6): `poll` runs a function that
#                    parks and it traps; `wait` traps on entry, the queue empty or not.
#   closure_empty_scalar, closure_empty_struct, closure_empty_struct_result
#                    C calls the pointer of an empty closure slot (docs/c-closures-v0.md K3a): the thunk traps,
#                    naming the slot, for a scalar signature and for a struct parameter and result.
#   closure_foreign_thread, closure_park
#                    a slot's thunk is a callback: a foreign thread stops it (70), and the closure it runs
#                    cannot park.
#   closure_arity_set, closure_arity_in_callback
#                    a curried closure held in a variable fails at `c_closure_set` with the arity message
#                    (K4a), outside a callback and inside one.
#   nested_park      the converse: an inner callback that returns lowers the depth by one, not to zero,
#                    so the outer callback, still running, traps on a parking operation after it.
#
# NOT covered: the `park_to_pump` backstop, which names the operation `park`. It fires only for a
# parking entry the list misses, and none is known, so no case reaches it.
#
# A table line is `case|exit status`, or `case|exit status|op` for a case run once per `op`: CB_OP is
# set to `op` and the expected files are `<case>.<op>.out` and `<case>.<op>.err`.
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

# case|expected exit status[|op]
table="chan_send_room|1
task_sleep|1
task_yield|1
accept_parks|1
try_accept_ok|0
park_ops|1|chan_recv
park_ops|1|chan_select
park_ops|1|task_await
park_ops|1|scope_join
park_ops|1|await_deadline
park_ops|1|tcp_connect
park_ops|1|tcp_read_exact
park_ops|1|tcp_write
park_ops|1|tcp_write_all
park_ops|1|http_request
park_ops|1|proc_run_raw
tcp_wait_modes|1
tcp_write_all_timeout_modes|1
term_read_avail_modes|1
panic_partial|1
abort_match|1
terminal_restore|1
foreign_thread|70
depth_restored|0
nested_park|1
listener_poll_parks|1
listener_wait_in_callback|1
listener_wait_queued|1
closure_empty_scalar|1
closure_empty_struct|1
closure_empty_struct_result|1
closure_foreign_thread|70
closure_park|1
closure_arity_set|1
closure_arity_in_callback|1"

# `openpty` (helper.c) is in libutil on an older glibc.
case "$(uname -s)" in Linux) LIBS="-lm -lutil" ;; *) LIBS="-lm" ;; esac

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
built=""
while IFS='|' read -r name want_rc op; do
  [ -n "$name" ] || continue
  spr="$CASES/$name.spr"
  [ -f "$spr" ] || { bad "$name: $spr is missing"; continue; }
  label="$name"; stem="$name"
  if [ -n "$op" ]; then label="$name[$op]"; stem="$name.$op"; fi
  case " $built " in
    *" $name "*) ;;
    *)
      built="$built $name"
      "$BIN" --emit-ir --target "$(clang -print-target-triple)" "$STDLIB" --package-root "$ROOT" "$spr" > "$TMPD/$name.ll" 2> "$TMPD/$name.emit" \
        || { bad "$label: emit-IR failed"; cat "$TMPD/$name.emit" >&2; continue; }
      for opt in -O0 -O2; do
        # shellcheck disable=SC2086
        clang "$TMPD/$name.ll" "$CASES/helper.c" "$TMPD/rt$opt"/*.o "$opt" $CC_EXTRA $LIBS -o "$TMPD/$name$opt" 2> "$TMPD/$name.link" \
          || { bad "$label $opt: link failed"; cat "$TMPD/$name.link" >&2; rm -f "$TMPD/$name$opt"; }
      done
      ;;
  esac
  for opt in -O0 -O2; do
    exe="$TMPD/$name$opt"
    [ -x "$exe" ] || continue
    CB_OP="$op" "$exe" > "$TMPD/$stem.stdout" 2> "$TMPD/$stem.stderr" < /dev/null
    rc=$?
    total=$((total + 1))
    if [ "$rc" -ne "$want_rc" ]; then bad "$label $opt: exit status $rc, want $want_rc"; fi
    if ! cmp -s "$TMPD/$stem.stdout" "$CASES/$stem.out"; then
      bad "$label $opt: stdout differs"; diff "$CASES/$stem.out" "$TMPD/$stem.stdout" | head -5 >&2
    fi
    if ! cmp -s "$TMPD/$stem.stderr" "$CASES/$stem.err"; then
      bad "$label $opt: stderr differs"; diff "$CASES/$stem.err" "$TMPD/$stem.stderr" | head -5 >&2
    fi
  done
done <<< "$table"

if [ "$total" -eq 0 ]; then echo "c-callback-traps: no case ran" >&2; exit 1; fi
if [ "$fail" -ne 0 ]; then exit 1; fi
echo "==> c-callback-traps ✓ ($total runs)"
