#!/usr/bin/env bash
# Gate: compiling one big basic block costs a BOUNDED amount per op.
#
# The rooting pass decides, at every op, which values must stay rooted across
# it. Asking that question per op with a materialised set per op is quadratic in
# block size, and nothing that checks output can see it: the IR was correct, the
# golden snapshots matched, every test passed. It surfaced as a generated vector
# suite taking 1.8 GB to compile and being SIGKILLed under CI's parallelism,
# which reads as `COMPILE FAILED` with empty stderr — a compile error, not a
# cost. That is the failure this gate exists to make loud — for the ROOTING pass
# only; see the gc_swept note below for the half it cannot see.
#
# It counts ALLOCATION COUNTS, not time or peak RSS. `SPROUT_DEBUG_ALLOC=1` makes the
# runtime report totals at exit, and compiling a fixed file repeats them
# exactly, which is what lets one number mean the same thing here and on CI's
# Linux x86_64. Peak RSS would not survive the trip.
#
# The measurement is a DIFFERENCE between two fixtures that differ only in
# element count, so the several hundred thousand allocations it takes to compile
# the prelude cancel and never enter the budget. A per-element number stays
# meaningful as the compiler grows; an absolute one would drift until it guarded
# nothing.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${SPROUT_ROOTING_COST_BIN:-$ROOT/build/compile_driver_bin_stage1}"
STDLIB="${SPROUT_ROOTING_COST_STDLIB:-$ROOT/stdlib}"
SMALL="$ROOT/tests/cost/rooting_block_small.sprout"
LARGE="$ROOT/tests/cost/rooting_block_large.sprout"
HUGE="$ROOT/tests/cost/rooting_block_huge.sprout"
# COUNTED from the fixtures, not declared here. Hardcoding them left the growth arm
# coupled to the files by nothing but a comment in them ("Change one, change all
# three"), and a truncated `huge` would have collapsed its delta to zero and read as
# perfectly flat — the vacuous green that arm exists to prevent, reintroduced by it.
fixture_n() { grep -c 'int_to_string([0-9]*) ++ "-row"' "$1"; }
SMALL_N=$(fixture_n "$SMALL")
LARGE_N=$(fixture_n "$LARGE")
HUGE_N=$(fixture_n "$HUGE")
DELTA_N=$((LARGE_N - SMALL_N))
DELTA2_N=$((HUGE_N - LARGE_N))

# The growth arm divides one per-element figure by the other and calls the result a
# ratio "at 2x block length", which is only true while the sizes really do double.
# Asserted rather than assumed, and before any compile, so a resized fixture fails
# here with its own message instead of somewhere downstream as a strange number.
if [ "$LARGE_N" -ne $((2 * SMALL_N)) ] || [ "$HUGE_N" -ne $((2 * LARGE_N)) ]; then
  echo "FAIL: the three cost fixtures must double: got $SMALL_N / $LARGE_N / $HUGE_N" >&2
  echo "      elements in rooting_block_{small,large,huge}.sprout." >&2
  echo "      The growth arm reports the ratio of two per-element figures as the cost" >&2
  echo "      of doubling the block; at other spacings that number means nothing, and" >&2
  echo "      a shrunken \`huge\` would read as perfectly flat. Resize all three." >&2
  exit 1
fi

# Everything above the literal must match too. `huge` once carried a three-line
# longer header, and header stripping is quadratic in header length, so the extra
# comment read as 901 arena bytes per element of "growth" (2026-10-04).
fixture_head() { sed '/^fn rows()/,$d' "$1"; }
if [ "$(fixture_head "$SMALL")" != "$(fixture_head "$LARGE")" ] \
   || [ "$(fixture_head "$SMALL")" != "$(fixture_head "$HUGE")" ]; then
  echo "FAIL: the cost fixtures' headers differ (everything above \`fn rows()\`)." >&2
  echo "      The gate reads differences between the fixtures as per-element cost, so" >&2
  echo "      a longer comment in one of them is measured as growth. Make them identical." >&2
  exit 1
fi

# Per element added to the literal. Observed 300 map / 7650 swept on 2026-09-28
# against a stage-2 build, with per-op live sets replaced by one per-block
# last-use index (`map` was the C map's allocation count; see below). Stage-1 scored 6752 swept on the same source — ~13%
# build-to-build spread, which is why nothing tight is budgeted on it.
#
# SWEPT has since fallen to 3259 (2026-09-29, stage-2), and by this gate's own
# subject rather than by drift: putting ast_to_ir's op accumulator on ListBuilder
# removed most of the objects, so most of the sweeping went with them. Read the
# floor against 3259, not 7650 — it is 2.2x below the observation now, not 5.1x.
# 3076 on 2026-09-30, after verify_dispatch's walk stopped copying its outcomes.
# 1913 on 2026-10-04, after the rooting scan stopped building a closure per
# comparison; the floor moved 1500 -> 1000 so the ~13% build spread fits under it.
#
# THERE WAS A `map` ARM HERE, and it was the sharp one for the rooting pass: 4076 per element
# and rising before the fix, 300 after. It counted allocations in the C map, which `Dict` and
# `Set` were. They are the prelude's tree now, so the rooting pass allocates the same nodes as
# `sprout_obj`, and the objects arm below prices them: a return of the per-op live set overshoots
# its ceiling and its growth bound (premise test: docs/gates.md §Compiling one long block).
# The runtime has stopped reporting `map=`: the C map is gone.

# SWEPT IS FLOORED, NOT CAPPED, and the floor is a fixture check — NOT a churn
# detector. Measured by reintroducing right-nested `++` in ir_lowering.lower_ops
# and rebuilding: peak RSS went 88 MB -> 1907 MB on a 400-element literal, while
# gc_swept moved 7650 -> 7628 and map 300 -> 300. NO SIGNAL AT ALL, in either.
#
# An earlier revision of this comment claimed gc_swept separated the two by 1.7x.
# That was wrong, and the mistake is worth naming: the 11707 figure it compared
# against came from master's binary, which carried BOTH quadratics, so the
# movement was entirely the ROOTING fix. Measure the regression alone before
# claiming a counter guards it.
#
# The ir_lowering half is guarded by SLOT_BYTES, which the two concatenation
# forms DO separate: they allocate the same number of objects and differ only in
# bytes, so a count cannot see them and a byte total can. Right-nested `++`
# allocates a string as long as the whole remaining text at every step, so the
# per-element byte cost rises with block size where one-pass joining is flat.

# A FLOOR, for the reason render_cost_gate.sh documents: "cheap" and "compiled
# nothing" are the same number to a budget. If an edit leaves the two fixtures
# the same size, or the literal stops being one block, the delta collapses and
# the ceilings above guard nothing while staying green.
MIN_SWEPT_PER_ELEM=1000

# ARENA BYTES, the only arm here that sees ir_lowering. Named for the
# allocator it covers: off-arena payloads are counted separately
# (offarena_bytes) and are NOT budgeted here. Observed 249472 per
# element on 2026-09-28 (stage-2); reintroducing right-nested `++` in lower_ops
# moved it to 1475716, a 5.9x separation that GROWS with block size. The same run
# moved sprout_obj by 0.8%, map by 0, gc_swept by -0.3% — so this arm, and only
# this arm, guards the string-building half.
# It is not ir_lowering's ALONE, though, which the 2026-09-28 note could not know:
# putting ast_to_ir's op accumulator on ListBuilder moved this arm 397637 -> 108996
# per element with lower_ops untouched. Objects and bytes both fall for an
# accumulator fix and only bytes fall for a string fix, so read the two together.
# Retightened to 250000 against the 108996 now observed; 550000 was set when a
# quadratic was already inside it.
MAX_ARENA_BYTES_PER_ELEM=250000
MIN_ARENA_BYTES_PER_ELEM=50000

# OBJECT COUNT. It prices the rooting pass too, since the C map went: that pass was `map`'s
# subject, and `map` never moved for ast_to_ir's op accumulator (303 -> 343, flat) while
# `arena_bytes` did move, so the accumulator was
# never invisible to this gate -- it was invisible to every CEILING, sitting at
# 397637 inside a budget of 550000. This arm is the one that measures it directly.
# It was quadratic in block length the whole time the gate was green: per-element
# sprout_obj measured 10454 / 19643 / 38002 at block sizes 120 / 240 / 480 --
# doubling with n, which is the signature, not the size.
#
# Observed 1251 per element on 2026-09-30 (stage-2): 1434 with the accumulator on
# ListBuilder, less verify_dispatch's walk no longer copying its outcome list. The
# back half is FLAT at 245 per element across those three sizes, and so is the
# front end now. A return of the quadratic overshoots this ceiling by 3.5x at THIS
# fixture size (10454 against 3000) and by more at any larger one.
MAX_SPROUT_OBJ_PER_ELEM=3000
MIN_SPROUT_OBJ_PER_ELEM=400

if [ ! -x "$BIN" ]; then
  echo "ERROR: $BIN not found; run: just rooting-cost-gate" >&2
  exit 1
fi

err_small=$(mktemp /tmp/sprout_rooting_cost_s_XXXXXX)
err_large=$(mktemp /tmp/sprout_rooting_cost_l_XXXXXX)
err_huge=$(mktemp /tmp/sprout_rooting_cost_h_XXXXXX)
trap 'rm -f "$err_small" "$err_large" "$err_huge"' EXIT

alloc_line() { grep '^\[sprout alloc\]' "$1" | tail -1; }

# Read a counter out of the runtime's exit report. Anchored on the separating
# space: `.*` is greedy, so an UNanchored `map=` binds to the last match, and the
# report is append-mostly — a later counter whose name ends in one we read
# (`slotmap=`, `bitmap=`) would be returned instead.
counter() { sed -n "s/.*[[:space:]]$2=\([0-9]*\).*/\1/p" <<< "$(alloc_line "$1")"; }

# The anchor alone is not enough, because the failure it prevents returns a
# plausible NUMBER rather than nothing — so it sails past the empty-check below,
# and the gate then budgets an unrelated counter and passes whatever the rooting
# pass costs. That is the exact vacuous green this gate exists to prevent, so the
# name is required to occur exactly once.
require_unique() {
  local n
  n=$(grep -o "[[:space:]]$2=" <<< "$(alloc_line "$1")" | wc -l | tr -d ' ')
  [ "$n" -eq 1 ] && return 0
  echo "FAIL: '$2=' occurs $n time(s) in the alloc report; expected exactly 1." >&2
  if [ "$n" -eq 0 ]; then
    echo "      The counter is GONE, so this arm is measuring nothing. Either the" >&2
    echo "      runtime stopped reporting it, or the report was not produced at all." >&2
  else
    echo "      A counter whose name ends in '$2' was probably added to the report." >&2
    echo "      This read is ambiguous, so it is not a budget — name the counters" >&2
    echo "      apart or anchor this read further." >&2
  fi
  # The earliest failure point, so it dumps the compile's own output here. The
  # later empty-counter branch exists to do that and is never reached from here.
  echo "--- $1 ---" >&2; cat "$1" >&2
  exit 1
}

compile_one() {
  SPROUT_DEBUG_ALLOC=1 "$BIN" --emit-ir "$STDLIB" "$1" > /dev/null 2> "$2"
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: compiling $1 exited $status" >&2
    cat "$2" >&2
    exit 1
  fi
}

compile_one "$SMALL" "$err_small"
compile_one "$LARGE" "$err_large"
compile_one "$HUGE" "$err_huge"

for f in "$err_small" "$err_large" "$err_huge"; do
  require_unique "$f" gc_swept
  require_unique "$f" arena_bytes
  require_unique "$f" sprout_obj
  require_unique "$f" closure_apply
done

swept_s=$(counter "$err_small" gc_swept); swept_l=$(counter "$err_large" gc_swept)
sb_s=$(counter "$err_small" arena_bytes);  sb_l=$(counter "$err_large" arena_bytes)
obj_s=$(counter "$err_small" sprout_obj); obj_l=$(counter "$err_large" sprout_obj)
obj_h=$(counter "$err_huge" sprout_obj);  sb_h=$(counter "$err_huge" arena_bytes)
clo_s=$(counter "$err_small" closure_apply); clo_l=$(counter "$err_large" closure_apply)
clo_h=$(counter "$err_huge" closure_apply)

# A missing counter means the report did not appear — the runtime lost
# SPROUT_DEBUG_ALLOC, or its format changed. A blind gate must fail, not pass.
if [ -z "$swept_s" ] || [ -z "$swept_l" ] \
   || [ -z "$sb_s" ] || [ -z "$sb_l" ] || [ -z "$obj_s" ] || [ -z "$obj_l" ] \
   || [ -z "$obj_h" ] || [ -z "$sb_h" ] || [ -z "$clo_s" ] || [ -z "$clo_l" ] \
   || [ -z "$clo_h" ]; then
  echo "FAIL: could not read the counters (swept='$swept_s'/'$swept_l'" >&2
  echo "      arena_bytes='$sb_s'/'$sb_l' sprout_obj='$obj_s'/'$obj_l'" >&2
  echo "      closure_apply='$clo_s'/'$clo_l'/'$clo_h')" >&2
  echo "--- small ---" >&2; cat "$err_small" >&2
  echo "--- large ---" >&2; cat "$err_large" >&2
  exit 1
fi

# Signed, because a NEGATIVE delta is as broken as a tiny one: it means the
# larger fixture compiled less, so the pair is no longer a clean difference.
swept_per=$(( (swept_l - swept_s) / DELTA_N ))
sb_per=$(( (sb_l - sb_s) / DELTA_N ))
obj_per=$(( (obj_l - obj_s) / DELTA_N ))
echo "==> rooting cost: ${swept_per} swept, ${sb_per} arena bytes and ${obj_per} objects per element" \
     "($((swept_l - swept_s)) / $((sb_l - sb_s)) / $((obj_l - obj_s)) over $DELTA_N added elements)"

if [ "$swept_per" -lt "$MIN_SWEPT_PER_ELEM" ] \
   || [ "$sb_per" -lt "$MIN_ARENA_BYTES_PER_ELEM" ] || [ "$obj_per" -lt "$MIN_SPROUT_OBJ_PER_ELEM" ]; then
  echo "FAIL: $swept_per swept / $sb_per arena bytes / $obj_per objects per element is below the floor of" >&2
  echo "      $MIN_SWEPT_PER_ELEM / $MIN_ARENA_BYTES_PER_ELEM / $MIN_SPROUT_OBJ_PER_ELEM. The two fixtures have stopped differing by" >&2
  echo "      $DELTA_N elements of one list literal, so the ceiling is guarding nothing." >&2
  echo "      Check what they contain before lowering the floor." >&2
  exit 1
fi

over=0
if [ "$sb_per" -gt "$MAX_ARENA_BYTES_PER_ELEM" ]; then
  echo "FAIL: $sb_per arena bytes per element exceeds the budget of $MAX_ARENA_BYTES_PER_ELEM" >&2
  echo "      Two causes reach this arm, and the objects arm below tells them apart:" >&2
  echo "      if objects moved too, it is an op accumulator copying itself (see that" >&2
  echo "      arm). If objects held FLAT, it is string building before rooting: a" >&2
  echo "      right-nested \`++\` over one block's ops copies the whole remaining" >&2
  echo "      text per op. Collect parts and join once (see lower_ops_parts)." >&2
  over=1
fi
if [ "$obj_per" -gt "$MAX_SPROUT_OBJ_PER_ELEM" ]; then
  echo "FAIL: $obj_per objects per element exceeds the budget of $MAX_SPROUT_OBJ_PER_ELEM" >&2
  echo "      Counts, not bytes. Two suspects: an op accumulator appending to itself" >&2
  echo "      (\`list_append(ops, [op])\` per op copies the whole block; accumulate into" >&2
  echo "      a ListBuilder and build once where the block is sealed, see ast_to_ir's" >&2
  echo "      cur_ops), or the rooting pass building a live set per op instead of" >&2
  echo "      asking ir_rooting.live_after_at on the per-block index." >&2
  over=1
fi
# SHAPE, not level: the same per-element figure measured again over a block twice
# as long. Quadratic cost per element is proportional to block length, so it
# DOUBLES between the two measurements; linear cost holds flat. A ceiling cannot
# make this distinction, which is the whole reason a 550000-byte ceiling sat green
# over a per-element cost of 397637 that grew with every element added.
#
# Measured 2026-10-04 (stage-2): objects 100/100, bytes 102/100. Objects read
# 107/100 until the fixtures' headers were made identical: `huge` carried three
# more comment lines, and header stripping re-scanned from byte 0 per header line.
# That 7 was blamed on the fixtures' longer digits for a week; it was the header.
# Bytes read 112/100 until ir_lowering stopped appending each string global to the
# function's growing globals text, 130/100 until the rooting scan stopped building
# a closure per comparison (the closure arm below). Before verify_dispatch's walk
# stopped copying its outcome list the objects read 119/100; before ast_to_ir's op
# accumulator moved to ListBuilder, 180/100 on both.
#
# Hundredths, to stay in integer arithmetic: tenths floor 107 and 112 alike. The
# bounds sit a few points over what is measured, under every regression above.
# Re-measure before relaxing either.
MAX_OBJ_GROWTH_PCT=105
MAX_BYTES_GROWTH_PCT=106

obj_per2=$(( (obj_h - obj_l) / DELTA2_N ))
sb_per2=$(( (sb_h - sb_l) / DELTA2_N ))

# FLOOR THE SECOND DELTA, for the reason the first one is floored. A ratio is only
# as meaningful as its numerator: a `huge` fixture that compiles but does almost no
# extra work drives obj_per2 toward zero, and a ceiling-only arm reads that as
# "flat" and passes. Checked here, ahead of the ratio, so the failure names the
# fixtures rather than appearing as a suspiciously good number.
if [ "$obj_per2" -lt "$MIN_SPROUT_OBJ_PER_ELEM" ] || [ "$sb_per2" -lt "$MIN_ARENA_BYTES_PER_ELEM" ]; then
  echo "FAIL: over the SECOND delta ($LARGE_N -> $HUGE_N elements) the cost is" >&2
  echo "      $obj_per2 objects / $sb_per2 arena bytes per element, below the floor of" >&2
  echo "      $MIN_SPROUT_OBJ_PER_ELEM / $MIN_ARENA_BYTES_PER_ELEM. The huge fixture has stopped costing more than the large" >&2
  echo "      one, so the growth ratio below divides by a numerator that is not there" >&2
  echo "      and would read as perfectly flat. Check the fixture, not the budget." >&2
  exit 1
fi

obj_growth=$(( (100 * obj_per2) / obj_per ))
sb_growth=$(( (100 * sb_per2) / sb_per ))
echo "==> growth at 2x block length: objects ${obj_per} -> ${obj_per2} (${obj_growth}/100)," \
     "arena bytes ${sb_per} -> ${sb_per2} (${sb_growth}/100); flat is 100/100, quadratic is 200/100"

if [ "$obj_growth" -gt "$MAX_OBJ_GROWTH_PCT" ] || [ "$sb_growth" -gt "$MAX_BYTES_GROWTH_PCT" ]; then
  echo "FAIL: per-element cost GREW with block length (objects ${obj_growth}/100, bytes ${sb_growth}/100;" >&2
  echo "      budget ${MAX_OBJ_GROWTH_PCT}/100 and ${MAX_BYTES_GROWTH_PCT}/100). Cost per element that rises with the number of elements is" >&2
  echo "      quadratic in block length, whatever the absolute figures are -- the" >&2
  echo "      ceilings above can be green while this is broken, and have been." >&2
  echo "      Objects grew: an accumulator is being copied per element. Bytes only:" >&2
  echo "      a string is. Both: the same accumulator, since copying it costs both." >&2
  echo "      Split it by phase first: \`--phase bundle\`, \`--phase check\` and" >&2
  echo "      \`--phase recheck\` each stop earlier, and the phase whose own" >&2
  echo "      per-element cost rises is the one to read. The front end has done" >&2
  echo "      this too (verify_dispatch's outcome list), not only lowering." >&2
  over=1
fi

# CLOSURE APPLICATIONS, the rooting pass's own growth arm. Every `list_member` call
# applies the `Eq String` dictionary's comparison once per element it visits, so a scan
# that compares strings and allocates nothing else still counts here. The pass once ran
# `list_member` against the root stack for every value in scope at every trigger:
# per-element closures measured 1212 -> 2382 (196/100) on 2026-10-04 (stage-2), while
# objects and map read flat and `--emit-ir` took 37 s on 960 elements. Scanning only the
# values defined since the last trigger: 36 -> 36 (100/100), and 0.34 s.
#
# It counts applications (`closure_apply=`), not allocations (`closure=`). The arm first
# read allocations, which only moved because each call built its dictionary as a fresh
# closure; a capture-free closure is a static constant now, and an allocation count
# would stop seeing the comparisons. Applications are the comparisons themselves.
# Measured 2026-10-23 (stage-2): 211 -> 212 (100/100).
#
# BLIND SPOT: this sees the comparisons, not the walk. A rewrite that drops
# `list_member` but still visits every in-scope value per trigger is quadratic and
# applies no closure; only time or a compiler-side counter would catch it.
MAX_CLOSURE_GROWTH_PCT=125
# Floor at half the 211 observed, for the same reason as the floors above.
MIN_CLOSURE_PER_ELEM=105

clo_per=$(( (clo_l - clo_s) / DELTA_N ))
clo_per2=$(( (clo_h - clo_l) / DELTA2_N ))
if [ "$clo_per" -lt "$MIN_CLOSURE_PER_ELEM" ] || [ "$clo_per2" -lt "$MIN_CLOSURE_PER_ELEM" ]; then
  echo "FAIL: $clo_per / $clo_per2 closure applications per element is below the floor of $MIN_CLOSURE_PER_ELEM." >&2
  echo "      The ratio below would divide by nothing and read as flat. Check what the" >&2
  echo "      fixtures still apply per element before lowering the floor." >&2
  exit 1
fi
clo_growth=$(( (100 * clo_per2) / clo_per ))
echo "==> closure applications at 2x block length: ${clo_per} -> ${clo_per2} (${clo_growth}/100)"
if [ "$clo_growth" -gt "$MAX_CLOSURE_GROWTH_PCT" ]; then
  echo "FAIL: closure applications per element grew ${clo_growth}/100 (budget ${MAX_CLOSURE_GROWTH_PCT}/100)." >&2
  echo "      Suspect a membership test against a list that grows with the block --" >&2
  echo "      in ir_rooting, the scan at each trigger. Only values defined since the" >&2
  echo "      last trigger can need a root; walk those, not the whole scope." >&2
  over=1
fi

# PUSH COUNT, the only arm here that reads what the pass EMITS instead of what it costs to
# run. Frame-slot rooting (docs/frame-slot-rooting-v0.md) exists to make pushes
# O(rooted values) instead of O(blocks x live values); every arm above is one long block, where
# the two are the same number, so none of them sees a return of the per-block re-push.
#
# The fixture is one self-tail-recursive function over a chain of 24 `if`s (127 blocks, 25
# appends). The hand count is in the fixture: `tag` is live across the appends, so there is
# exactly one sprout_gc_push_scan_root call, and each stage's carried value is dead after its
# append, so it takes no slot and is pushed once, in the block that appends it: 23
# sprout_gc_push_i64_root calls, one per stage but the last. Rooted block by block the same
# function pushed 50 (2026-10-26, the compiler before frame slots).
#
# The ceiling is the count itself, not a budget with headroom: a push beyond one per stage is a
# value that was rooted again in a block it only passes through. Floors, for the reason the arms
# above give theirs: a fixture that stops having blocks or triggers passes any ceiling.
FRAME_CHAIN="$ROOT/tests/cost/rooting_frame_chain.sprout"
FRAME_CHAIN_FN='define i64 @$entry.stages('
EXPECTED_FRAME_PUSHES=1
MAX_FRAME_CHAIN_I64_PUSHES=23
MIN_FRAME_CHAIN_BLOCKS=100
MIN_FRAME_CHAIN_APPENDS=24

chain_ll=$(mktemp /tmp/sprout_rooting_cost_chain_XXXXXX)
chain_fn=$(mktemp /tmp/sprout_rooting_cost_chainfn_XXXXXX)
front_small=$(mktemp /tmp/sprout_rooting_cost_front_XXXXXX)
front_large=$(mktemp /tmp/sprout_rooting_cost_front_XXXXXX)
front_huge=$(mktemp /tmp/sprout_rooting_cost_front_XXXXXX)
trap 'rm -f "$err_small" "$err_large" "$err_huge" "$chain_ll" "$chain_fn" "$front_small" "$front_large" "$front_huge"' EXIT
if ! "$BIN" --emit-ir "$STDLIB" "$FRAME_CHAIN" > "$chain_ll" 2> "$err_small"; then
  echo "FAIL: compiling $FRAME_CHAIN exited non-zero" >&2
  cat "$err_small" >&2
  exit 1
fi
# The fixture's function only: the prelude and runtime glue push roots of their own.
awk -v pre="$FRAME_CHAIN_FN" 'index($0, pre) == 1 {p = 1} p {print} p && /^}/ {exit}' "$chain_ll" > "$chain_fn"
chain_scan=$(grep -c 'call i64 @sprout_gc_push_scan_root' "$chain_fn")
chain_i64=$(grep -c 'call i64 @sprout_gc_push_i64_root' "$chain_fn")
chain_blocks=$(grep -c '^[A-Za-z0-9_.$]*:$' "$chain_fn")
chain_appends=$(grep -c '@__tc_Semigroup_String_append' "$chain_fn")
echo "==> frame chain: ${chain_scan} frame push, ${chain_i64} block-local pushes over ${chain_blocks} blocks and ${chain_appends} appends"

if [ "$chain_blocks" -lt "$MIN_FRAME_CHAIN_BLOCKS" ] || [ "$chain_appends" -lt "$MIN_FRAME_CHAIN_APPENDS" ]; then
  echo "FAIL: the frame-chain fixture has $chain_blocks blocks and $chain_appends appends in" >&2
  echo "      $FRAME_CHAIN_FN, below the floors of $MIN_FRAME_CHAIN_BLOCKS / $MIN_FRAME_CHAIN_APPENDS. It is no longer a long" >&2
  echo "      chain of blocks with triggers (or the function was not found), so the push count" >&2
  echo "      below guards nothing. Check the fixture before lowering a floor." >&2
  exit 1
fi
push_failed=0
if [ "$chain_scan" -ne "$EXPECTED_FRAME_PUSHES" ]; then
  echo "FAIL: $chain_scan sprout_gc_push_scan_root calls in the frame-chain function; expected" >&2
  echo "      $EXPECTED_FRAME_PUSHES (one frame, registered at entry)." >&2
  push_failed=1
fi
if [ "$chain_i64" -gt "$MAX_FRAME_CHAIN_I64_PUSHES" ]; then
  echo "FAIL: $chain_i64 sprout_gc_push_i64_root calls in the frame-chain function; the ceiling is" >&2
  echo "      $MAX_FRAME_CHAIN_I64_PUSHES (one per stage). A value that lives across a trigger in a later block, or a" >&2
  echo "      carried TCO parameter, is being rooted block by block again instead of through its" >&2
  echo "      frame slot (ir_rooting.plan_frame / update_scope)." >&2
  push_failed=1
fi
[ "$push_failed" -eq 0 ] || exit 1

# EFFECT ROWS (docs/effect-handlers-v0.md §6.10). A call's row keeps a variable that a
# root reaches and reads the rest at their floor, which walks the roots; an edit that
# makes that walk, or the rows it leaves, grow with the block or the nesting is caught
# by the growth ratio, since the walk's per-call cost is flat today.
#
# price_effect_rows <name> <fixture prefix> <call line, fixed string> <entry fn> <max obj>
#                   <max bytes> <min obj> <min bytes> <max growth pct> <hint>
# Costs are per counted line. The fixtures are tests/cost/<prefix>_{small,large,huge}.sprout.
price_effect_rows() {
  local name="$1" prefix="$2" pat="$3" entry="$4" max_obj="$5" max_bytes="$6"
  local min_obj="$7" min_bytes="$8" max_growth="$9" hint="${10}"
  local small="$ROOT/tests/cost/${prefix}_small.sprout"
  local large="$ROOT/tests/cost/${prefix}_large.sprout"
  local huge="$ROOT/tests/cost/${prefix}_huge.sprout"
  local small_n large_n huge_n
  small_n=$(grep -cF -- "$pat" "$small"); large_n=$(grep -cF -- "$pat" "$large")
  huge_n=$(grep -cF -- "$pat" "$huge")
  local delta_n=$((large_n - small_n)) delta2_n=$((huge_n - large_n))
  if [ "$small_n" -eq 0 ] || [ "$large_n" -ne $((2 * small_n)) ] || [ "$huge_n" -ne $((2 * large_n)) ]; then
    echo "FAIL: the $name fixtures must double: got $small_n / $large_n / $huge_n lines of '$pat'." >&2
    exit 1
  fi
  head_of() { sed "/^fn ${entry}(/,\$d" "$1"; }
  if [ "$(head_of "$small")" != "$(head_of "$large")" ] || [ "$(head_of "$small")" != "$(head_of "$huge")" ]; then
    echo "FAIL: the $name fixtures' headers differ (everything above \`fn $entry\`)." >&2
    exit 1
  fi
  compile_one "$small" "$err_small"; compile_one "$large" "$err_large"; compile_one "$huge" "$err_huge"
  local f
  for f in "$err_small" "$err_large" "$err_huge"; do
    require_unique "$f" sprout_obj
    require_unique "$f" arena_bytes
  done
  local obj_per obj_per2 sb_per sb_per2
  obj_per=$(( ($(counter "$err_large" sprout_obj) - $(counter "$err_small" sprout_obj)) / delta_n ))
  obj_per2=$(( ($(counter "$err_huge" sprout_obj) - $(counter "$err_large" sprout_obj)) / delta2_n ))
  sb_per=$(( ($(counter "$err_large" arena_bytes) - $(counter "$err_small" arena_bytes)) / delta_n ))
  sb_per2=$(( ($(counter "$err_huge" arena_bytes) - $(counter "$err_large" arena_bytes)) / delta2_n ))
  echo "==> $name cost: ${obj_per} objects and ${sb_per} arena bytes per counted line" \
       "($small_n -> $large_n); ${obj_per2} / ${sb_per2} ($large_n -> $huge_n)"
  if [ "$obj_per" -lt "$min_obj" ] || [ "$obj_per2" -lt "$min_obj" ] \
     || [ "$sb_per" -lt "$min_bytes" ] || [ "$sb_per2" -lt "$min_bytes" ]; then
    echo "FAIL: $name costs below the floor of $min_obj objects / $min_bytes bytes per counted line;" >&2
    echo "      the fixtures have stopped differing, so the bounds guard nothing." >&2
    exit 1
  fi
  if [ "$obj_per" -gt "$max_obj" ] || [ "$sb_per" -gt "$max_bytes" ]; then
    echo "FAIL: $name: $obj_per objects / $sb_per arena bytes per counted line exceeds $max_obj / $max_bytes. $hint" >&2
    over=1
  fi
  local obj_growth sb_growth
  obj_growth=$(( (100 * obj_per2) / obj_per )); sb_growth=$(( (100 * sb_per2) / sb_per ))
  echo "==> $name growth at 2x: objects ${obj_growth}/100, arena bytes ${sb_growth}/100 (budget ${max_growth}/100)"
  if [ "$obj_growth" -gt "$max_growth" ] || [ "$sb_growth" -gt "$max_growth" ]; then
    echo "FAIL: $name: per-call cost GREW with size (objects ${obj_growth}/100, bytes ${sb_growth}/100;" >&2
    echo "      budget ${max_growth}/100). $hint" >&2
    over=1
  fi
}

# A group of four calls per fixture step, 15 -> 30 -> 60: 5036 objects and 302530 arena bytes
# per group, growth 100/100 and 101/100 (2026-12-02, stage-2). Ceilings at twice, floors at half.
price_effect_rows "effect rows block" effect_rows "both(f, inc, i)" block 10100 610000 2500 150000 106 \
  "Suspect the root walk in unifier.effect_at_floor_unreached, or rows that keep growing across calls."

# Per lambda, 20 -> 40 -> 80 nested: 2186 objects and 172646 bytes, growth 133/100 and 161/100.
# Nesting alone, with `inc(a)` in place of `both(f, inc, a)`, reads 140/100 on the same compiler, so
# the growth budget sits over that baseline and the arm catches a jump above it, not a drift.
price_effect_rows "effect rows nested lambdas" effect_rows_nest "both(f, inc, a_" nest 4400 350000 1100 86000 180 \
  "Suspect the root walk, whose cost per call grows with the number of enclosing lambdas."

# Stateful locals (§6.15 item 7): a `do` block of cells, each a root and each read through a call
# inside a lambda, so a call walks every root bound before it. Per local, 20 -> 40 -> 80: 2812
# objects and 172409 arena bytes, growth 119/100 and 129/100 (2026-12-06, stage-2). The same
# block without the roots is flat (100/100 and 102/100), so the growth budget sits over what the
# walk adds and the arm catches a jump above it. Ceilings at twice, floors at half.
price_effect_rows "effect rows stateful locals" effect_rows_cells 'ref_new(\_ -> ())' cells 5600 345000 1400 86000 150 \
  "Suspect infer.with_stateful_roots / with_call_roots, or the root walk in unifier.effect_at_floor_unreached."

# Deferred field reads (§6.12): reads of one field of one receiver share a variable, so the
# pending list and each call's row stay the same size however many reads there are. One field,
# per group of two reads, 15 -> 30 -> 60: 1874 / 1875 objects and 117872 / 119297 arena bytes,
# growth 100/100 and 101/100 (2026-12-04, stage-2). Ceilings at twice, floors at half.
price_effect_rows "effect rows deferred reads" effect_rows_field "      both(r.step, inc, i)" block 3750 236000 930 58900 106 \
  "Suspect a read that no longer shares (unifier.field_read_result) or the fresh variable per call (infer.pending_read_demand)."

# Three fields of two receivers, four pending pairs, per group of three reads: 2925 / 2924
# objects and 186436 / 190060 bytes, growth 99/100 and 101/100.
price_effect_rows "effect rows deferred reads, several fields" effect_rows_fields "      both(r.hop, q.hop, i)" block 5850 373000 1460 93000 106 \
  "Suspect the pending list (infer.call_roots_with_pending, infer.pending_read_demand), which is walked once per pair."

# HANDLE OVER MANY OPERATIONS (docs/effect-handlers-v0.md §7; docs/compiler-internals.md
# §Handler frames). One `handle` over an effect of 25, 50 and 100 operations; the entry function
# takes one parameter per five operations and each branch captures `x` and its group's parameter,
# so the union of captures grows with the operations (6, 11 and 21 slots). Translating it sorts the
# branches into declaration order, builds capture slots over that union and lifts one function per
# branch: work that scans the operations or the captures per branch is quadratic in the count.
#
# The arm prices the BACK HALF (the full compile less `--phase lower`, which stops where
# translation starts) and the FRONT END (`--phase lower` alone) separately, so neither buries the
# other. Per operation the front end is about 57% of the objects and 44% of the closure
# applications.
#
# Three counters, since a scan shows in different ones. A list search with a lambda applies a
# closure per element and allocates nothing, so only `closure_apply` sees it; a list rebuilt per
# branch allocates, so `sprout_obj` does; a string built per branch shows in `arena_bytes`.
#
# price_handle_ops <fixture prefix> <counted line, fixed string> <entry fn>
#                  <max obj> <min obj> <max bytes> <min bytes> <max closures> <min closures>
#                  <max obj growth pct> <max bytes growth pct> <max closure growth pct>
#                  <front-end: the same nine, in the same order>
price_handle_ops() {
  local prefix="$1" pat="$2" entry="$3" max_obj="$4" min_obj="$5" max_bytes="$6" min_bytes="$7"
  local max_clo="$8" min_clo="$9" g_obj="${10}" g_bytes="${11}" g_clo="${12}"
  local fmax_obj="${13}" fmin_obj="${14}" fmax_bytes="${15}" fmin_bytes="${16}"
  local fmax_clo="${17}" fmin_clo="${18}" fg_obj="${19}" fg_bytes="${20}" fg_clo="${21}"
  local small="$ROOT/tests/cost/${prefix}_small.sprout"
  local large="$ROOT/tests/cost/${prefix}_large.sprout"
  local huge="$ROOT/tests/cost/${prefix}_huge.sprout"
  local small_n large_n huge_n
  small_n=$(grep -cF -- "$pat" "$small"); large_n=$(grep -cF -- "$pat" "$large")
  huge_n=$(grep -cF -- "$pat" "$huge")
  local delta_n=$((large_n - small_n)) delta2_n=$((huge_n - large_n))
  if [ "$small_n" -eq 0 ] || [ "$large_n" -ne $((2 * small_n)) ] || [ "$huge_n" -ne $((2 * large_n)) ]; then
    echo "FAIL: the handle fixtures must double: got $small_n / $large_n / $huge_n lines of '$pat'." >&2
    exit 1
  fi
  head_of() { sed "/^fn ${entry}(/,\$d" "$1"; }
  if [ "$(head_of "$small")" != "$(head_of "$large")" ] || [ "$(head_of "$small")" != "$(head_of "$huge")" ]; then
    echo "FAIL: the handle fixtures' headers differ (everything above \`fn $entry\`)." >&2
    exit 1
  fi
  local f e
  local -a errs=("$err_small" "$err_large" "$err_huge")
  local -a files=("$small" "$large" "$huge")
  local -a front=("$front_small" "$front_large" "$front_huge")
  local i
  for i in 0 1 2; do
    compile_one "${files[$i]}" "${errs[$i]}"
    e="${front[$i]}"
    if ! SPROUT_DEBUG_ALLOC=1 "$BIN" --phase lower "$STDLIB" "${files[$i]}" > /dev/null 2> "$e"; then
      echo "FAIL: --phase lower on ${files[$i]} exited non-zero" >&2
      cat "$e" >&2
      exit 1
    fi
    for f in "${errs[$i]}" "$e"; do
      require_unique "$f" sprout_obj
      require_unique "$f" arena_bytes
      require_unique "$f" closure_apply
    done
  done
  # The back half of one fixture's compile: the full report less the front end's.
  back() { echo $(( $(counter "${errs[$1]}" "$2") - $(counter "${front[$1]}" "$2") )); }
  local o_s o_l o_h b_s b_l b_h c_s c_l c_h
  o_s=$(back 0 sprout_obj); o_l=$(back 1 sprout_obj); o_h=$(back 2 sprout_obj)
  b_s=$(back 0 arena_bytes); b_l=$(back 1 arena_bytes); b_h=$(back 2 arena_bytes)
  c_s=$(back 0 closure_apply); c_l=$(back 1 closure_apply); c_h=$(back 2 closure_apply)
  local obj_per obj_per2 sb_per sb_per2 clo_per clo_per2
  obj_per=$(( (o_l - o_s) / delta_n )); obj_per2=$(( (o_h - o_l) / delta2_n ))
  sb_per=$(( (b_l - b_s) / delta_n )); sb_per2=$(( (b_h - b_l) / delta2_n ))
  clo_per=$(( (c_l - c_s) / delta_n )); clo_per2=$(( (c_h - c_l) / delta2_n ))
  echo "==> handle operations cost: ${obj_per} objects, ${sb_per} arena bytes and ${clo_per} closure applications" \
       "per operation ($small_n -> $large_n); ${obj_per2} / ${sb_per2} / ${clo_per2} ($large_n -> $huge_n)"
  if [ "$obj_per" -lt "$min_obj" ] || [ "$obj_per2" -lt "$min_obj" ] \
     || [ "$sb_per" -lt "$min_bytes" ] || [ "$sb_per2" -lt "$min_bytes" ] \
     || [ "$clo_per" -lt "$min_clo" ] || [ "$clo_per2" -lt "$min_clo" ]; then
    echo "FAIL: handle operations cost below the floor of $min_obj objects / $min_bytes bytes /" >&2
    echo "      $min_clo closure applications per operation; the fixtures have stopped differing," >&2
    echo "      or --phase lower no longer stops before translation. The bounds guard nothing." >&2
    exit 1
  fi
  if [ "$obj_per" -gt "$max_obj" ] || [ "$sb_per" -gt "$max_bytes" ] || [ "$clo_per" -gt "$max_clo" ]; then
    echo "FAIL: handle operations: $obj_per objects / $sb_per arena bytes / $clo_per closure applications" >&2
    echo "      per operation exceeds $max_obj / $max_bytes / $max_clo. Suspect ast_to_ir.translate_handle." >&2
    over=1
  fi
  local obj_growth sb_growth clo_growth
  obj_growth=$(( (100 * obj_per2) / obj_per )); sb_growth=$(( (100 * sb_per2) / sb_per ))
  clo_growth=$(( (100 * clo_per2) / clo_per ))
  echo "==> handle operations growth at 2x: objects ${obj_growth}/100 (budget ${g_obj}), arena bytes" \
       "${sb_growth}/100 (budget ${g_bytes}), closure applications ${clo_growth}/100 (budget ${g_clo})"
  if [ "$obj_growth" -gt "$g_obj" ] || [ "$sb_growth" -gt "$g_bytes" ] || [ "$clo_growth" -gt "$g_clo" ]; then
    echo "FAIL: handle operations: per-operation cost GREW with their number. Objects: a list rebuilt per" >&2
    echo "      branch. Closure applications: a list searched per branch (use a Dict, as" >&2
    echo "      name_index does). Bytes: a string built per branch." >&2
    over=1
  fi
  # The front end alone: the `--phase lower` counters, which stop where translation starts.
  local fo_s fo_l fo_h fb_s fb_l fb_h fc_s fc_l fc_h
  fo_s=$(counter "${front[0]}" sprout_obj); fo_l=$(counter "${front[1]}" sprout_obj)
  fo_h=$(counter "${front[2]}" sprout_obj)
  fb_s=$(counter "${front[0]}" arena_bytes); fb_l=$(counter "${front[1]}" arena_bytes)
  fb_h=$(counter "${front[2]}" arena_bytes)
  fc_s=$(counter "${front[0]}" closure_apply); fc_l=$(counter "${front[1]}" closure_apply)
  fc_h=$(counter "${front[2]}" closure_apply)
  local fo_per fo_per2 fb_per fb_per2 fc_per fc_per2
  fo_per=$(( (fo_l - fo_s) / delta_n )); fo_per2=$(( (fo_h - fo_l) / delta2_n ))
  fb_per=$(( (fb_l - fb_s) / delta_n )); fb_per2=$(( (fb_h - fb_l) / delta2_n ))
  fc_per=$(( (fc_l - fc_s) / delta_n )); fc_per2=$(( (fc_h - fc_l) / delta2_n ))
  echo "==> handle front end cost: ${fo_per} objects, ${fb_per} arena bytes and ${fc_per} closure applications" \
       "per operation ($small_n -> $large_n); ${fo_per2} / ${fb_per2} / ${fc_per2} ($large_n -> $huge_n)"
  if [ "$fo_per" -lt "$fmin_obj" ] || [ "$fo_per2" -lt "$fmin_obj" ] \
     || [ "$fb_per" -lt "$fmin_bytes" ] || [ "$fb_per2" -lt "$fmin_bytes" ] \
     || [ "$fc_per" -lt "$fmin_clo" ] || [ "$fc_per2" -lt "$fmin_clo" ]; then
    echo "FAIL: handle front end cost below the floor of $fmin_obj objects / $fmin_bytes bytes /" >&2
    echo "      $fmin_clo closure applications per operation; --phase lower no longer runs the" >&2
    echo "      checker over the branches, or the fixtures have stopped differing. The bounds guard nothing." >&2
    exit 1
  fi
  if [ "$fo_per" -gt "$fmax_obj" ] || [ "$fb_per" -gt "$fmax_bytes" ] || [ "$fc_per" -gt "$fmax_clo" ]; then
    echo "FAIL: handle front end: $fo_per objects / $fb_per arena bytes / $fc_per closure applications" >&2
    echo "      per operation exceeds $fmax_obj / $fmax_bytes / $fmax_clo. Suspect infer.infer_handle_branches." >&2
    over=1
  fi
  local fo_growth fb_growth fc_growth
  fo_growth=$(( (100 * fo_per2) / fo_per )); fb_growth=$(( (100 * fb_per2) / fb_per ))
  fc_growth=$(( (100 * fc_per2) / fc_per ))
  echo "==> handle front end growth at 2x: objects ${fo_growth}/100 (budget ${fg_obj}), arena bytes" \
       "${fb_growth}/100 (budget ${fg_bytes}), closure applications ${fc_growth}/100 (budget ${fg_clo})"
  if [ "$fo_growth" -gt "$fg_obj" ] || [ "$fb_growth" -gt "$fg_bytes" ] || [ "$fc_growth" -gt "$fg_clo" ]; then
    echo "FAIL: handle front end: per-operation cost GREW with their number. Suspects: infer.handle_arms," >&2
    echo "      infer.handle_missing, unifier.solve_handles. A per-branch list scan (find, list_member," >&2
    echo "      list_filter over the operations) is the usual cause; look it up in a Dict or Set instead." >&2
    echo "      Bisect: SPROUT_DEBUG_ALLOC=1 --phase bundle, then --phase check, on tests/cost/handle_ops_*." >&2
    over=1
  fi
}

# Per operation, 25 -> 50 -> 100 (2026-12-12, stage-2): 910 / 956 objects, 70337 / 72614 arena
# bytes, 284 / 284 closure applications; growth 105/100, 103/100 and 100/100. The 3-5 points above
# flat come from the entry function's own parameters (branches that capture only `x` give 104/100
# for objects), not from the capture slots. Ceilings at twice the observed, floors at half.
#
# Red-verified by a pass in `translate_handle` that filters the union of captures once per branch
# with a lambda (a lambda search per capture): closure applications 109/100, over budget; objects
# and bytes stay at 105/100 and 103/100, so only the closure arm sees it.
# BLIND SPOT: a scan that is hand-recursive, allocates nothing and applies no closure moves none of
# the three counters.
#
# Front end, same doubling (2026-12-19, stage-2): 1206 / 1234 objects, 46265 / 47612 arena bytes,
# 222 / 224 closure applications; growth 102/100, 102/100 and 100/100, budgets 105 each. Ceilings
# at twice the observed, floors at half. Red-verified with `infer.handle_arms` and
# `handle_missing` scanning the operations per branch (a `find`, a `list_member`, a `list_filter`
# over a list): 1263 / 1363 objects, 336 / 450 closure applications; growth 107/100, 109/100 and
# 133/100, over budget.
price_handle_ops handle_ops "| op_" handled 1850 450 145000 35000 570 140 106 106 106 \
  2400 600 93000 23000 450 110 105 105 105

if [ "$over" -ne 0 ]; then
  echo "      Compile cost per counted line grew (each FAIL above names its suspect). If it" >&2
  echo "      now rises with input size, a large program will OOM rather than fail visibly." >&2
  echo "      Find what each op allocates before raising the ceiling." >&2
  exit 1
fi



echo "==> rooting-cost-gate: within budget"
