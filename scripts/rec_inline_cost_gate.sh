#!/usr/bin/env bash
# Gate: splitting one more record let in a block costs a BOUNDED amount.
#
# `rec_inline` splits a record let `let x = R(..) in b` when `b` reads `x` only by field. It used to
# do that one let at a time: a scan of everything after the let for `x`, then a copy of it with
# `x` replaced, so a block of N record lets cost N^2 scans and copies, and N^3 while each binder
# also copied the list of variables about to split. A `do` block of 1000 record lets took 48 s
# and 67 GB of arena (2026-12-26); nothing that checks output saw it, because the IR was right.
# The chain walk (`rec_inline.walk_chain_let`, `walk_do`) does all the scans and rewrites of a
# block in one pass each.
#
# The chain walk batches the scans, which is exact unless a binder is a record let named like a callee
# (a name `Ctx.special` holds: the scans read `locals` for it). The bundler renames a local named like
# a prelude value or an extern, and a program's own functions are dotted, so only an unbundled program
# has one, and a third family prices that (`special`, over tests/cost/rec_inline_unbundled.sprout):
# such a chain used to be walked one let at a time, quadratic, and now only its special lets are.
#
# The fixtures are blocks at three doubling sizes (scripts/gen_rec_inline_cost.py): a `do`
# with a read after each let, and a `let..in` chain read all at once at the bottom. The gate counts
# ALLOCATIONS (`SPROUT_DEBUG_ALLOC=1`), which repeat exactly from run to run and across platforms.
# It does not compile them. tests/cost/rec_inline_pass.sprout checks a fixture and then runs the
# pass or not (`baseline`); the cost of the pass is the difference of the two runs. The front end
# and the passes after `rec_inline` are not linear in a long block, and they cancel out here.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${SPROUT_REC_INLINE_COST_BIN:-$ROOT/build/rec_inline_cost}"
STDLIB="${SPROUT_REC_INLINE_COST_STDLIB:-$ROOT/stdlib}"
UNB_BIN="${SPROUT_REC_INLINE_UNB_BIN:-$ROOT/build/rec_inline_unbundled}"
GEN="$ROOT/scripts/gen_rec_inline_cost.py"

for b in "$BIN" "$UNB_BIN"; do
  if [ ! -x "$b" ]; then
    echo "ERROR: $b not found; run: just rec-inline-cost-gate" >&2
    exit 1
  fi
done

work=$(mktemp -d /tmp/sprout_rec_inline_cost_XXXXXX)
trap 'rm -rf "$work"' EXIT

alloc_line() { grep '^\[sprout alloc\]' "$1" | tail -1; }
# Anchored on the separating space; see rooting_cost_gate.sh for why.
counter() { sed -n "s/.*[[:space:]]$2=\([0-9]*\).*/\1/p" <<< "$(alloc_line "$1")"; }
require_unique() {
  local n
  n=$(grep -o "[[:space:]]$2=" <<< "$(alloc_line "$1")" | wc -l | tr -d ' ')
  [ "$n" -eq 1 ] && return 0
  echo "FAIL: '$2=' occurs $n time(s) in the alloc report; expected exactly 1." >&2
  echo "--- $1 ---" >&2; cat "$1" >&2
  exit 1
}

# probe <fixture> <expand|baseline> <prefix>: the counters of one run, in <prefix>_obj, <prefix>_bytes,
# <prefix>_nodes and, for the unbundled probe, <prefix>_calls. A run that fails still prints a report,
# of a run that stopped early, so the exit status and the probe's own line are what say it worked.
# $PROBE_BIN is the probe in use.
probe() {
  local fixture="$1" mode="$2" prefix="$3" out="$work/$3.out" err="$work/$3.err" status nodes calls
  SPROUT_DEBUG_ALLOC=1 "$PROBE_BIN" "$fixture" "$STDLIB" "$mode" > "$out" 2> "$err"
  status=$?
  nodes=$(sed -n 's/^cost-probe nodes=\([0-9]*\)\( calls=[0-9]*\)\{0,1\}$/\1/p' "$out")
  calls=$(sed -n 's/^cost-probe nodes=[0-9]* calls=\([0-9]*\)$/\1/p' "$out")
  if [ "$status" -ne 0 ] || [ -z "$nodes" ]; then
    echo "FAIL: $PROBE_BIN $fixture $mode exited $status, said: $(cat "$out")" >&2
    cat "$err" >&2
    exit 1
  fi
  require_unique "$err" sprout_obj
  require_unique "$err" arena_bytes
  eval "${prefix}_obj=$(counter "$err" sprout_obj) ${prefix}_bytes=$(counter "$err" arena_bytes) ${prefix}_nodes=$nodes ${prefix}_calls=${calls:--1}"
}

# Hundredths. Chain walk: 104/100 and 105/100 (the sets and dicts it reads are logarithmic), which is
# why the budget has 5 to spare. One let at a time: 380/100 on the `do`, 369/100 on the `let`, 420/100
# with special binders.
MAX_GROWTH_PCT=110
over=0

# price_family <name> <shape> <n> <max objects> <max bytes> <min objects> <min bytes> [probe]
# <n> is the smallest size; the others are 2n and 4n. The costs are per record let. `unbundled` as
# the last argument runs the unbundled probe, which also says how many calls of the fixture's callees
# `main` holds: the special binders mean nothing unless those are callees, so the pass must inline
# all of them and the baseline have some.
price_family() {
  local name="$1" shape="$2" n="$3" max_obj="$4" max_bytes="$5" min_obj="$6" min_bytes="$7"
  PROBE_BIN="$BIN"
  if [ "${8:-}" = unbundled ]; then PROBE_BIN="$UNB_BIN"; fi
  local size cost_obj=() cost_bytes=() i=0
  for size in "$n" $((2 * n)) $((4 * n)); do
    python3 "$GEN" "$shape" "$size" > "$work/fixture_$size.spr" || { echo "FAIL: generator" >&2; exit 1; }
    probe "$work/fixture_$size.spr" expand run
    probe "$work/fixture_$size.spr" baseline base
    if [ "$run_nodes" -ge "$base_nodes" ]; then
      echo "FAIL: the pass left $run_nodes nodes of $base_nodes at size $size ($name): it split nothing," >&2
      echo "      so the costs below would price a pass that did not run." >&2
      exit 1
    fi
    if [ "${8:-}" = unbundled ] && { [ "$run_calls" -ne 0 ] || [ "$base_calls" -le 0 ]; }; then
      echo "FAIL: $name at size $size: main holds $base_calls calls of sum_p and scale before the pass and" >&2
      echo "      $run_calls after; expected some, then none. Neither is a callee now, so the fixture's special" >&2
      echo "      binders are not special and the costs below price nothing (rec_inline.callee_of," >&2
      echo "      rec_inline.special_names)." >&2
      exit 1
    fi
    cost_obj[$i]=$((run_obj - base_obj))
    cost_bytes[$i]=$((run_bytes - base_bytes))
    i=$((i + 1))
  done

  local obj_per obj_per2 sb_per sb_per2
  obj_per=$(( (cost_obj[1] - cost_obj[0]) / n ));  obj_per2=$(( (cost_obj[2] - cost_obj[1]) / (2 * n) ))
  sb_per=$(( (cost_bytes[1] - cost_bytes[0]) / n )); sb_per2=$(( (cost_bytes[2] - cost_bytes[1]) / (2 * n) ))
  echo "==> $name cost: ${obj_per} objects and ${sb_per} arena bytes per record let ($n -> $((2 * n)));" \
       "${obj_per2} / ${sb_per2} ($((2 * n)) -> $((4 * n)))"

  # Floors on BOTH deltas: a fixture that stops costing more than the smaller one drives the ratio
  # below toward zero, which reads as flat.
  local v got floor what
  for v in "$obj_per:$min_obj:objects" "$obj_per2:$min_obj:objects" \
           "$sb_per:$min_bytes:arena bytes" "$sb_per2:$min_bytes:arena bytes"; do
    IFS=: read -r got floor what <<< "$v"
    if [ "$got" -lt "$floor" ]; then
      echo "FAIL: $got $what per record let is below the floor of $floor. The $name fixtures have" >&2
      echo "      stopped differing by a block of record lets, so the bounds guard nothing." >&2
      echo "      Check what they hold before lowering the floor." >&2
      exit 1
    fi
  done

  if [ "$obj_per" -gt "$max_obj" ] || [ "$sb_per" -gt "$max_bytes" ]; then
    echo "FAIL: $obj_per objects / $sb_per arena bytes per record let of a $name exceeds the budget of" >&2
    echo "      $max_obj / $max_bytes. Suspect work per let that the chain walk does once per block" >&2
    echo "      (rec_inline.prescan, forward, backward, assemble)." >&2
    over=1
  fi

  # SHAPE, not level: per-let cost measured again over a block twice as long.
  local obj_growth sb_growth
  obj_growth=$(( (100 * obj_per2) / obj_per ))
  sb_growth=$(( (100 * sb_per2) / sb_per ))
  echo "==> $name growth at 2x length: objects ${obj_growth}/100, arena bytes ${sb_growth}/100;" \
       "flat is 100/100, quadratic 200/100"
  if [ "$obj_growth" -gt "$MAX_GROWTH_PCT" ] || [ "$sb_growth" -gt "$MAX_GROWTH_PCT" ]; then
    echo "FAIL: per-let cost of a $name GREW with its length (objects ${obj_growth}/100, bytes" >&2
    echo "      ${sb_growth}/100; budget ${MAX_GROWTH_PCT}/100), so the pass is superlinear in the" >&2
    echo "      number of record lets in a block. Suspect a scan or a copy of the rest of the block per" >&2
    echo "      let (splittable, subst), or a per-binder copy of Ctx.flat." >&2
    over=1
  fi
}

price_family "do block" do 100 660 28000 160 6800
price_family "let chain" let 100 600 26000 140 6100
price_family "special-binder let chain (unbundled)" special 100 800 36000 100 4500 unbundled
if [ "$over" -ne 0 ]; then exit 1; fi
echo "==> rec-inline-cost-gate: within budget"
