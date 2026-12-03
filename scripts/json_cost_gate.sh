#!/usr/bin/env bash
# Gate: the cost of `json.parse` is BUDGETED, not benchmarked.
#
# `parse` was correct and slow: 75 MB in 4-5 s (issue #942), from a `Maybe (Json, Int)` per
# value, a token slice per number, a Set built per object and an accumulator list per array. Every
# test passed. Only a person parsing a glTF file noticed.
#
# It counts ALLOCATIONS, not time, for the reason scripts/render_cost_gate.sh gives: for a
# workload with no clock and no input the counters repeat exactly.
#
# The probe builds a ~4 MB document in memory and, given the argument `parse`, parses it once. The
# build allocates 75 MB of arena bytes to the parse's 95 MB, so it is run twice, with and without
# `parse`, and the DIFFERENCE of the two reports is the cost of the parse. The budget is per input
# byte.
#
# Deliberately NOT an exact golden: the counts are stable on one machine but the gate must also
# pass on CI's Linux x86_64, and pinning exact values would trade a real signal for a maintenance
# tax. A legitimate change that crosses a ceiling should move it in the same commit, with the new
# number in the message.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${SPROUT_JSON_COST_BIN:-$ROOT/build/json_cost}"

# Per input byte. Observed on the delta: 24 arena bytes (23.1, rounded up) and 852 swept per KiB
# (0.83 per byte), with key sharing; 25 and 903 before it. Each ceiling allows ~1.4x the latter.
# The pre-#942 parser measured 43 arena bytes and 1616 swept per KiB on this probe, so both
# ceilings fail it: the gate was verified against that parser.
#
# BOTH counters are budgeted. `sprout_obj` is deliberately not: it does not count cstr
# allocations, and the number slices and key strings this parser makes are cstrs, so an
# objects-only budget cannot see a string regression (see docs/gates.md §Render cost).
# `arena_bytes` is BYTES and `gc_swept` is a COUNT of everything swept, strings included. Swept is
# per KiB because per byte it is below 1 and integer division would round it to a coarse number.
MAX_ARENA_PER_BYTE=34
MAX_SWEPT_PER_KIB=1265

# FLOORS, because "cheap" and "did nothing" are the same number to a budget. A probe whose parse
# fails at the first byte allocates nothing and would leave this gate green, and nothing else in
# the repo exercises tests/cost/. Each floor sits well below the observed value.
MIN_ARENA_PER_BYTE=17
MIN_SWEPT_PER_KIB=600

if [ ! -x "$BIN" ]; then
  echo "ERROR: $BIN not found; run: just json-cost-gate" >&2
  exit 1
fi

out_a=$(mktemp /tmp/sprout_json_cost_XXXXXX)
err_a=$(mktemp /tmp/sprout_json_cost_err_XXXXXX)
out_b=$(mktemp /tmp/sprout_json_cost_XXXXXX)
err_b=$(mktemp /tmp/sprout_json_cost_err_XXXXXX)
trap 'rm -f "$out_a" "$err_a" "$out_b" "$err_b"' EXIT

# Every failure dumps both runs. A probe that dies before printing its report would otherwise
# exit on a one-line "counter is GONE" and the crash that caused it would be thrown away.
dump_probe() {
  echo "--- build only: stdout ---" >&2; cat "$out_a" >&2
  echo "--- build only: stderr ---" >&2; cat "$err_a" >&2
  echo "--- build and parse: stdout ---" >&2; cat "$out_b" >&2
  echo "--- build and parse: stderr ---" >&2; cat "$err_b" >&2
}

SPROUT_DEBUG_ALLOC=1 "$BIN" > "$out_a" 2> "$err_a"
status_a=$?
SPROUT_DEBUG_ALLOC=1 "$BIN" parse > "$out_b" 2> "$err_b"
status_b=$?
if [ "$status_a" -ne 0 ] || [ "$status_b" -ne 0 ]; then
  echo "FAIL: the probe exited $status_a (build only) and $status_b (build and parse)" >&2
  dump_probe
  exit 1
fi

# Anchored on the separating space, and required to be unique: `.*` is greedy, so an unanchored
# `gc_swept=` binds to the LAST match, and a later counter whose name ends in one of these would
# be returned instead. That failure hands back a plausible NUMBER rather than nothing. Same read
# as scripts/render_cost_gate.sh.
counter() { # name, stderr file
  grep '^\[sprout alloc\]' "$2" | tail -1 | sed -n "s/.*[[:space:]]$1=\([0-9]*\).*/\1/p"
}
require_unique() { # name, stderr file
  local n
  n=$(grep '^\[sprout alloc\]' "$2" | tail -1 | grep -o "[[:space:]]$1=" | wc -l | tr -d ' ')
  [ "$n" -eq 1 ] && return 0
  echo "FAIL: '$1=' occurs $n time(s) in the alloc report; expected exactly 1." >&2
  if [ "$n" -eq 0 ]; then
    echo "      The counter is GONE, or the probe never printed the report at all." >&2
  else
    echo "      A counter whose name ends in '$1' was added to the report; this" >&2
    echo "      read is ambiguous, so it is not a budget." >&2
  fi
  dump_probe
  exit 1
}
for f in "$err_a" "$err_b"; do
  require_unique arena_bytes "$f"
  require_unique gc_swept "$f"
  require_unique sprout_obj "$f"
done

bytes=$(sed -n 's/.*cost-probe bytes=\([0-9]*\).*/\1/p' "$out_b")
bytes_a=$(sed -n 's/.*cost-probe bytes=\([0-9]*\).*/\1/p' "$out_a")
values=$(sed -n 's/.*cost-probe values=\([0-9]*\).*/\1/p' "$out_b")

# The parse must have succeeded and produced a tree. An error line, or no `values` line, means the
# delta below prices a parse that stopped early.
if grep -q 'cost-probe error=' "$out_b"; then
  echo "FAIL: the probe's parse returned an error" >&2
  dump_probe
  exit 1
fi
if [ -z "$bytes" ] || [ "$bytes" -eq 0 ] || [ "$bytes" != "$bytes_a" ] || [ -z "$values" ]; then
  echo "FAIL: could not read the probe's output (bytes='$bytes' / '$bytes_a' values='$values')" >&2
  dump_probe
  exit 1
fi
# Roughly one value per 11 bytes of this document. A parse that stopped early has far fewer.
if [ $((values * 16)) -lt "$bytes" ]; then
  echo "FAIL: the parse produced $values values from $bytes bytes; it stopped early" >&2
  dump_probe
  exit 1
fi

arena=$(( $(counter arena_bytes "$err_b") - $(counter arena_bytes "$err_a") ))
swept=$(( $(counter gc_swept "$err_b") - $(counter gc_swept "$err_a") ))
obj=$(( $(counter sprout_obj "$err_b") - $(counter sprout_obj "$err_a") ))

arena_per=$(( (arena + bytes - 1) / bytes ))
swept_per=$(( (swept * 1024 + bytes - 1) / bytes ))
echo "==> json parse cost: ${arena_per} arena bytes per byte and ${swept_per} swept per KiB" \
     "(${arena} / ${swept} over ${bytes} bytes; ${obj} objects, ${values} values)"

over=0
under=0
if [ "$arena_per" -gt "$MAX_ARENA_PER_BYTE" ]; then
  echo "FAIL: $arena_per arena bytes per byte exceeds the budget of $MAX_ARENA_PER_BYTE" >&2
  over=1
fi
if [ "$swept_per" -gt "$MAX_SWEPT_PER_KIB" ]; then
  echo "FAIL: $swept_per swept per KiB exceeds the budget of $MAX_SWEPT_PER_KIB" >&2
  over=1
fi
if [ "$arena_per" -lt "$MIN_ARENA_PER_BYTE" ] || [ "$swept_per" -lt "$MIN_SWEPT_PER_KIB" ]; then
  echo "FAIL: $arena_per arena bytes per byte / $swept_per swept per KiB is below the floor of" >&2
  echo "      $MIN_ARENA_PER_BYTE / $MIN_SWEPT_PER_KIB. The parse has stopped doing its work, so the" >&2
  echo "      ceiling above is guarding nothing. Check what the probe parses before lowering" >&2
  echo "      the floor." >&2
  under=1
fi
if [ "$over" -ne 0 ]; then
  echo "      Parsing got more expensive. Find what each value now allocates before raising" >&2
  echo "      the ceiling; that is the bug this gate is for." >&2
fi
if [ "$over" -ne 0 ] || [ "$under" -ne 0 ]; then
  exit 1
fi

# RECORDS ARM: key sharing. The probe's `records` document repeats four ~200-byte keys around small
# ints, so an unshared parse slices every key and a shared one reuses the first record's. Arena
# bytes per KiB of input, observed: 880 shared, 1958 unshared. The ceiling allows ~1.4x the shared
# figure and fails the unshared one by 1.6x; the swept count barely moves, so it is not budgeted.
MAX_RECORDS_ARENA_PER_KIB=1230
MIN_RECORDS_ARENA_PER_KIB=440

SPROUT_DEBUG_ALLOC=1 "$BIN" records > "$out_a" 2> "$err_a"
status_a=$?
SPROUT_DEBUG_ALLOC=1 "$BIN" records-parse > "$out_b" 2> "$err_b"
status_b=$?
if [ "$status_a" -ne 0 ] || [ "$status_b" -ne 0 ]; then
  echo "FAIL: the records probe exited $status_a (build only) and $status_b (build and parse)" >&2
  dump_probe
  exit 1
fi
for f in "$err_a" "$err_b"; do
  require_unique arena_bytes "$f"
done
r_bytes=$(sed -n 's/.*cost-probe bytes=\([0-9]*\).*/\1/p' "$out_b")
r_bytes_a=$(sed -n 's/.*cost-probe bytes=\([0-9]*\).*/\1/p' "$out_a")
r_values=$(sed -n 's/.*cost-probe values=\([0-9]*\).*/\1/p' "$out_b")
# 5000 records of four members each, plus the array: 25001 values.
if grep -q 'cost-probe error=' "$out_b" || [ -z "$r_bytes" ] || [ "$r_bytes" != "$r_bytes_a" ] \
   || [ "$r_values" != "25001" ]; then
  echo "FAIL: the records parse did not produce its 25001 values (bytes='$r_bytes' / '$r_bytes_a'" \
       "values='$r_values')" >&2
  dump_probe
  exit 1
fi
r_arena=$(( $(counter arena_bytes "$err_b") - $(counter arena_bytes "$err_a") ))
r_per=$(( (r_arena * 1024 + r_bytes - 1) / r_bytes ))
echo "==> json records cost: ${r_per} arena bytes per KiB (${r_arena} over ${r_bytes} bytes)"
if [ "$r_per" -gt "$MAX_RECORDS_ARENA_PER_KIB" ]; then
  echo "FAIL: $r_per arena bytes per KiB on repeated records exceeds" \
       "$MAX_RECORDS_ARENA_PER_KIB." >&2
  echo "      Sibling records no longer share their keys (\`p_string\` in stdlib/json.sprout)." >&2
  exit 1
fi
if [ "$r_per" -lt "$MIN_RECORDS_ARENA_PER_KIB" ]; then
  echo "FAIL: $r_per arena bytes per KiB on repeated records is below the floor of" \
       "$MIN_RECORDS_ARENA_PER_KIB; check what the records probe parses." >&2
  exit 1
fi

echo "==> json-cost-gate: within budget"
