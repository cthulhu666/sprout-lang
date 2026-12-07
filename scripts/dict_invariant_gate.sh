#!/usr/bin/env bash
# Gate: the prelude's `Dict` and `Set` tree keeps its invariants, and an absent-key remove
# or an unbound-key update that leaves it unbound allocates nothing.
#
# Every `Dict` and `Set` in the language, the compiler's own included, is the prelude's
# weight-balanced tree (stdlib/prelude.sprout, `dtree_*`). A wrong stored size feeds `dtree_balance`
# and its panic arms; a degenerate tree recurses to its height. Neither shows in a test that
# checks entries, so this checks the tree itself.
#
#   corpus  a stand-in stdlib root: a copy of the real one whose prelude has a test-only
#           `dict_valid` and `set_valid` appended (tests/dict_invariant/valid.fragment). Nothing
#           is exported by the shipped prelude for this, and the code under test is the shipped
#           code, not a copy of it. tests/dict_invariant/corpus.spr runs a seeded model corpus
#           against a sorted association list (`dict_set`, `dict_remove`, `++`, `dict_from_list`,
#           `fmap`, the `Filterable` functions, `set_insert`, `set_remove`, `set_union`,
#           `set_diff`, `set_from_list`) and after every step checks order, every stored size and
#           the balance bound, the entries, `get` on every model key, and the size.
#   order   the callbacks of `fmap`, `filter_values`, `filter_map_values` and `partition_values` run
#           in ascending key order (tests/dict_invariant/callback_order.spr, a callback that panics
#           on the second value it sees).
#   alloc   `dict_remove` and `set_remove` of an absent key, `set_insert` of a present item, and
#           `dict_update` of an absent key that `f` leaves absent, return their input: the
#           runtime's SPROUT_DEBUG_ALLOC counters match across two runs that differ only in the
#           number of calls (0 and 1000). A path copy or a wrapper box per call would show.
#
# SPROUT_DICT_GATE_PLANT=size|balance|rotation breaks the stand-in prelude on purpose, to show the
# corpus goes red; the gate then exits nonzero, as it should. Used by hand, never by CI.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=test_lib.sh
source "$ROOT/scripts/test_lib.sh"
BIN="${SPROUT_DICT_GATE_BIN:-$ROOT/build/compile_driver_bin_stage1}"
STDLIB="${SPROUT_DICT_GATE_STDLIB:-$ROOT/stdlib}"
CC_EXTRA="${SPROUT_DICT_GATE_CC_EXTRA:-}"
FIX="$ROOT/tests/dict_invariant"
PLANT="${SPROUT_DICT_GATE_PLANT:-}"
TMPD=$(mktemp -d /tmp/sprout_dict_gate_XXXXXX)
trap 'rm -rf "$TMPD"' EXIT
fail=0

bad() { echo "dict-invariant-gate: FAIL $*" >&2; fail=1; }

if [ ! -x "$BIN" ]; then
  echo "ERROR: $BIN not found; run: just dict-invariant-gate" >&2
  exit 1
fi

# The runtime is compiled once (each source -> its own .o); every build links the set.
mkdir -p "$TMPD/rtobj"
for src in "$ROOT"/runtime/*.c; do
  # shellcheck disable=SC2086
  clang -c "$src" -O2 $CC_EXTRA -o "$TMPD/rtobj/$(basename "$src" .c).o" 2> "$TMPD/rt.err" \
    || { echo "dict-invariant-gate: runtime compile failed ($src)" >&2; cat "$TMPD/rt.err" >&2; exit 1; }
done

# build <source> <stdlib root> <out binary> <-O level>
build() {
  "$BIN" --emit-ir "$2" --package-root "$ROOT" "$1" > "$3.ll" 2> "$3.err" \
    || { echo "dict-invariant-gate: emit-IR failed for $1" >&2; cat "$3.err" >&2; return 1; }
  # shellcheck disable=SC2086
  clang "$3.ll" "$TMPD"/rtobj/*.o "$4" $CC_EXTRA -o "$3" 2> "$3.err" \
    || { echo "dict-invariant-gate: link failed for $1" >&2; cat "$3.err" >&2; return 1; }
}

# --- corpus ---
STAND="$TMPD/stdlib"
cp -R "$STDLIB" "$STAND"
cat "$FIX/valid.fragment" >> "$STAND/prelude.sprout"

# plant <exact text> <replacement>: break the stand-in's prelude, and fail if it did not change.
plant() {
  local before
  before=$(cksum < "$STAND/prelude.sprout")
  PLANT_FROM="$1" PLANT_TO="$2" perl -0pi -e 's/\Q$ENV{PLANT_FROM}\E/$ENV{PLANT_TO}/' "$STAND/prelude.sprout"
  if [ "$before" = "$(cksum < "$STAND/prelude.sprout")" ]; then
    echo "dict-invariant-gate: plant '$PLANT' matched nothing: the prelude text it breaks has moved" >&2
    exit 1
  fi
}
case "$PLANT" in
  "") ;;
  size) plant 'DictBin(dtree_size(l) + dtree_size(r) + 1,' 'DictBin(dtree_size(l) + dtree_size(r) + 2,' ;;
  balance) plant 'else if sr > 3 * sl then dtree_rotate_left' 'else if sr > 6 * sl then dtree_rotate_left' ;;
  rotation) plant 'if dtree_size(rl) < 2 * dtree_size(rr) then' 'if dtree_size(rl) < 9 * dtree_size(rr) then' ;;
  *) echo "dict-invariant-gate: unknown SPROUT_DICT_GATE_PLANT '$PLANT' (size, balance or rotation)" >&2; exit 1 ;;
esac

if build "$FIX/corpus.spr" "$STAND" "$TMPD/corpus" -O0; then
  limited "$(test_timeout 600)" "$TMPD/corpus" > "$TMPD/corpus.out" 2> "$TMPD/corpus.err"
  status=$?
  summary=$(grep '^dict corpus: ' "$TMPD/corpus.out" | tail -1)
  if [ "$status" -eq 0 ] && grep -Eq '^dict corpus: [1-9][0-9]* steps, 0 failures$' "$TMPD/corpus.out"; then
    echo "dict-invariant-gate: $summary"
  else
    bad "the corpus failed (exit $status): ${summary:-no summary line}"
    cat "$TMPD/corpus.out" >&2
    head -5 "$TMPD/corpus.err" >&2
  fi
else
  bad "the corpus did not build"
fi

# --- alloc ---
field() { sed -n "s/.*\[sprout alloc\].* $2=\([0-9]*\).*/\1/p" "$1"; }

# measure <rounds>: build and run the fixture with that many absent removes and updates.
measure() {
  local src="$TMPD/absent_$1.spr"
  sed "s/^let rounds = 1000\$/let rounds = $1/" "$FIX/absent_remove.spr" > "$src"
  if [ "$1" != 1000 ] && cmp -s "$src" "$FIX/absent_remove.spr"; then
    echo "dict-invariant-gate: the fixture has no 'let rounds = 1000' line to vary" >&2
    return 1
  fi
  build "$src" "$STDLIB" "$TMPD/absent_$1" -O2 || return 1
  SPROUT_DEBUG_ALLOC=1 "$TMPD/absent_$1" > "$TMPD/absent_$1.out" 2> "$TMPD/absent_$1.alloc" || return 1
  grep -q '\[sprout alloc\]' "$TMPD/absent_$1.alloc"
}

if measure 0 && measure 1000; then
  few="$TMPD/absent_0.alloc"; many="$TMPD/absent_1000.alloc"
  if ! cmp -s "$TMPD/absent_0.out" "$TMPD/absent_1000.out"; then
    bad "the two runs printed different results; the removes changed the dicts"
  fi
  for counter in sprout_obj closure vector arena_bytes; do
    a=$(field "$few" "$counter"); b=$(field "$many" "$counter")
    if [ -z "$a" ] || [ -z "$b" ]; then
      bad "counter '$counter' missing from the alloc report"
    elif [ "$a" != "$b" ]; then
      bad "1000 absent-key removes and updates, and present-item inserts, allocated $((b - a)) more $counter (a path copy or a box per call)"
    fi
  done
  echo "dict-invariant-gate: 0 and 1000 absent removes and updates and present inserts both allocate $(field "$few" sprout_obj) objects, $(field "$few" arena_bytes) arena bytes"
else
  bad "the absent-remove fixture did not build or run"
fi

# --- order ---
# The callbacks of `fmap` and the `Filterable` functions run in ascending key order: each build of
# tests/dict_invariant/callback_order.spr panics on the second value its callback sees.
for which in 0 1 2 3; do
  src="$TMPD/order_$which.spr"
  sed "s/^let which = 0\$/let which = $which/" "$FIX/callback_order.spr" > "$src"
  if [ "$which" != 0 ] && cmp -s "$src" "$FIX/callback_order.spr"; then
    bad "callback_order.spr has no 'let which = 0' line to vary"
    break
  fi
  if build "$src" "$STDLIB" "$TMPD/order_$which" -O0; then
    "$TMPD/order_$which" > /dev/null 2> "$TMPD/order_$which.err"
    if ! grep -q 'second-value=2$' "$TMPD/order_$which.err"; then
      bad "callback order $which: the callback's second value was not the second smallest key's: $(head -1 "$TMPD/order_$which.err")"
    fi
  else
    bad "the callback-order fixture did not build"
  fi
done
echo "dict-invariant-gate: fmap and the Filterable callbacks run in ascending key order"

[ "$fail" -eq 0 ] && echo "==> dict-invariant gate: OK" || echo "==> dict-invariant gate: FAILED"
exit $fail
