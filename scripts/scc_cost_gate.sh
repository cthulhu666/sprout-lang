#!/usr/bin/env bash
# Gate: compiling one more top-level function costs a BOUNDED amount.
#
# Mutual TCO's Phase B finds tail-call cycles over every function in the program.
# It once asked "does f reach g, and g reach f?" for every pair, one graph search
# per question, which is cubic in the length of a tail-call chain: 400 chained
# functions took 48 s and 33 GB of arena to compile (2026-10-04, stage-2), and the
# same pass was 55% of the compiler's own self-compile allocation. Nothing that
# checks output saw it, because the IR was right.
#
# Each link also passes a lambda. Inference once turned the whole type environment
# into a list for every lambda, twice, to pick out its alias markers
# (infer.aliases_for_annotations): 18% of the self-compile's allocation, and a
# cost that grows with the environment.
#
# The fixtures are a tail-call chain at three doubling lengths. The gate counts
# ALLOCATIONS (`SPROUT_DEBUG_ALLOC=1`), which repeat exactly from run to run and
# across platforms, and reads DIFFERENCES between fixtures, so compiling the
# prelude cancels out. rooting_cost_gate.sh, whose fixtures are one long basic
# block, cannot see this: its function count does not vary.
#
# A second family prices initialisation order (init_order.order_lets): a chain of
# top-level `let`s, each waiting on a later one through a function, so one search
# walks the whole chain and every `let` slot is permuted.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${SPROUT_SCC_COST_BIN:-$ROOT/build/compile_driver_bin_stage1}"
STDLIB="${SPROUT_SCC_COST_STDLIB:-$ROOT/stdlib}"

if [ ! -x "$BIN" ]; then
  echo "ERROR: $BIN not found; run: just scc-cost-gate" >&2
  exit 1
fi

err_small=$(mktemp /tmp/sprout_scc_cost_s_XXXXXX)
err_large=$(mktemp /tmp/sprout_scc_cost_l_XXXXXX)
err_huge=$(mktemp /tmp/sprout_scc_cost_h_XXXXXX)
trap 'rm -f "$err_small" "$err_large" "$err_huge"' EXIT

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

# A fixture that fails to compile still prints an alloc report, of a compile that
# stopped early. The exit status is what tells the two apart.
compile_one() {
  SPROUT_DEBUG_ALLOC=1 "$BIN" --emit-ir "$STDLIB" "$1" > /dev/null 2> "$2"
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: compiling $1 exited $status" >&2
    cat "$2" >&2
    exit 1
  fi
}

# Hundredths, objects and bytes, stage-2 with fnspec on, 2026-12-27: scc 101/101, let order
# 103/103, effect rows 103/103, effect rows group 104/103. The environment walk: 109/100 and
# 108/100, which is why the ceilings and not this arm caught it. Pairwise SCC reachability:
# 231/100 and 264/100.
MAX_GROWTH_PCT=110
over=0

# price_family <name> <fixture prefix> <max objects> <max bytes> <min objects> <min bytes> <growth hint>
# The growth hint names what to suspect when per-link cost grows with the chain.
# The fixtures are tests/cost/<prefix>_{small,large,huge}.sprout, `fn link_<i>` links each.
price_family() {
  local name="$1" prefix="$2" max_obj="$3" max_bytes="$4" min_obj="$5" min_bytes="$6" growth_hint="$7"
  local small="$ROOT/tests/cost/${prefix}_small.sprout"
  local large="$ROOT/tests/cost/${prefix}_large.sprout"
  local huge="$ROOT/tests/cost/${prefix}_huge.sprout"

  # Counted from the fixtures, so a truncated one fails here rather than reading as flat.
  local small_n large_n huge_n
  small_n=$(grep -c '^fn link_' "$small")
  large_n=$(grep -c '^fn link_' "$large")
  huge_n=$(grep -c '^fn link_' "$huge")
  local delta_n=$((large_n - small_n)) delta2_n=$((huge_n - large_n))
  if [ "$large_n" -ne $((2 * small_n)) ] || [ "$huge_n" -ne $((2 * large_n)) ]; then
    echo "FAIL: the $name fixtures must double: got $small_n / $large_n / $huge_n links." >&2
    echo "      The growth arm reads its ratio as the cost of doubling the chain." >&2
    exit 1
  fi

  # Everything above the chain must match too: a longer comment in one fixture is
  # measured as per-link cost (rooting_cost_gate.sh found that out the hard way).
  fixture_head() { sed '/^fn link_0(/,$d' "$1"; }
  if [ "$(fixture_head "$small")" != "$(fixture_head "$large")" ] \
     || [ "$(fixture_head "$small")" != "$(fixture_head "$huge")" ]; then
    echo "FAIL: the $name fixtures' headers differ (everything above \`fn link_0\`)." >&2
    exit 1
  fi

  compile_one "$small" "$err_small"
  compile_one "$large" "$err_large"
  compile_one "$huge" "$err_huge"

  local f
  for f in "$err_small" "$err_large" "$err_huge"; do
    require_unique "$f" sprout_obj
    require_unique "$f" arena_bytes
  done

  local obj_s obj_l obj_h sb_s sb_l sb_h
  obj_s=$(counter "$err_small" sprout_obj); obj_l=$(counter "$err_large" sprout_obj)
  obj_h=$(counter "$err_huge" sprout_obj)
  sb_s=$(counter "$err_small" arena_bytes);  sb_l=$(counter "$err_large" arena_bytes)
  sb_h=$(counter "$err_huge" arena_bytes)

  local obj_per obj_per2 sb_per sb_per2
  obj_per=$(( (obj_l - obj_s) / delta_n ));  obj_per2=$(( (obj_h - obj_l) / delta2_n ))
  sb_per=$(( (sb_l - sb_s) / delta_n ));     sb_per2=$(( (sb_h - sb_l) / delta2_n ))
  echo "==> $name cost: ${obj_per} objects and ${sb_per} arena bytes per link" \
       "($small_n -> $large_n links); ${obj_per2} / ${sb_per2} ($large_n -> $huge_n)"

  # Floors on BOTH deltas: a fixture that stops costing more than the smaller one
  # drives the ratio below toward zero, which reads as flat.
  local v got floor what
  for v in "$obj_per:$min_obj:objects" "$obj_per2:$min_obj:objects" \
           "$sb_per:$min_bytes:arena bytes" "$sb_per2:$min_bytes:arena bytes"; do
    IFS=: read -r got floor what <<< "$v"
    if [ "$got" -lt "$floor" ]; then
      echo "FAIL: $got $what per link is below the floor of $floor. The $name fixtures have" >&2
      echo "      stopped differing by a chain of functions, so the bounds guard nothing." >&2
      echo "      Check what they contain before lowering the floor." >&2
      exit 1
    fi
  done

  if [ "$obj_per" -gt "$max_obj" ] || [ "$sb_per" -gt "$max_bytes" ]; then
    echo "FAIL: $obj_per objects / $sb_per arena bytes per $name link exceeds the budget of" >&2
    echo "      $max_obj / $max_bytes. Suspect work per function or per lambda that reads" >&2
    echo "      the whole type environment (dict_entries(env)); for the let chain, work per" >&2
    echo "      node that rebuilds a whole-program table (init_order)." >&2
    over=1
  fi

  # SHAPE, not level: per-link cost measured again over a chain twice as long.
  local obj_growth sb_growth
  obj_growth=$(( (100 * obj_per2) / obj_per ))
  sb_growth=$(( (100 * sb_per2) / sb_per ))
  echo "==> $name growth at 2x chain length: objects ${obj_growth}/100, arena bytes ${sb_growth}/100;" \
       "flat is 100/100, quadratic 200/100"
  if [ "$obj_growth" -gt "$MAX_GROWTH_PCT" ] || [ "$sb_growth" -gt "$MAX_GROWTH_PCT" ]; then
    echo "FAIL: per-link $name cost GREW with chain length (objects ${obj_growth}/100, bytes" >&2
    echo "      ${sb_growth}/100; budget ${MAX_GROWTH_PCT}/100), so compile cost is superlinear in" >&2
    echo "      the length of the chain. $growth_hint" >&2
    over=1
  fi
}

# Per link, first delta, stage-2 with fnspec on (the default), 2026-12-27: 5970 objects and
# 278370 arena bytes, growth 101/100; with SPROUT_OPT_OFF=fnspec, 5392 and 252691. The
# whole-environment walk per lambda read 21464 and 797229 (2026-10-05, 3.6x and 2.9x the
# observation); pairwise SCC reachability overshot the old ceilings 7x and 19x, on fixtures
# without the lambda. A may-trigger summary that moved one call edge per round read 7181 and
# 337648 at 109/100 (ir_rooting.solve_may).
# Ceilings at twice the observation, floors at half: "cheap" and "compiled nothing" are the
# same number to a ceiling.
price_family "scc" scc_chain 11900 557000 2975 139000 \
  "Suspect a whole-program pass that searches the call graph per function or per pair: Phase B's SCC pass did (ast_to_ir.pb_hetero_sccs), as Phase A's mutual_reaches did per same-arity tail edge."

# Per link, stage-2, fnspec on (after scalar_copies), 2026-12-27: 5532 objects and 257535 arena
# bytes, growth 103/100; with SPROUT_OPT_OFF=fnspec, 5504 and 256228. Ceilings at about twice
# that, floors at about half.
price_family "let order" let_chain 11700 543000 2930 136000 \
  "Suspect a pass in init_order that rebuilds a whole-program table per node or searches the graph per let."

# Effect rows (docs/effect-handlers-v0.md §6.10), 20 -> 40 -> 80 links, stage-2 2026-12-02.
# Independent functions calling through a `let` local, an `if`-joined local and a parameter:
# stage-2 with fnspec on, 2026-12-27: 5716 objects and 231839 arena bytes per link, growth
# 103/100; with SPROUT_OPT_OFF=fnspec, 4937 and 196836. Ceilings at twice that, floors at half.
price_family "effect rows" effect_rows_fn 11400 464000 2860 116000 \
  "Suspect the root walk in unifier.effect_at_floor_unreached, or a variable kept in rows that no later call resolves."

# One group of N unannotated members, each folding a list: every call may walk the group's
# placeholders, 3N roots. Stage-2 with fnspec on, 2026-12-27: 7284 objects and 346318 arena bytes
# per link, growth 104/100; with SPROUT_OPT_OFF=fnspec, 6350 and 302570. The walk allocates nothing per root, so this arm sees what the walk
# or the rows make grow.
price_family "effect rows group" effect_rows_group 14600 693000 3640 173000 \
  "Suspect the root walk, or rows that keep every member's variable."

if [ "$over" -ne 0 ]; then exit 1; fi
echo "==> scc-cost-gate: within budget"
