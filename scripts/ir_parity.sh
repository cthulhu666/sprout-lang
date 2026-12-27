#!/usr/bin/env bash
#
# IR parity gate (docs/lambda-patterns-v0.md §13): a lambda pattern slot compiles to the same
# IR as the hand-written workaround, modulo the synthesized parameter's name.
#
# Each tests/ir_parity/<n>_workaround.spr is the twin of tests/ir_parity/<n>.spr. The two are
# laid out so that every lambda, and every operator whose overflow message carries a
# position, sits on the same line.
#
# Usage: ir_parity.sh <compile_driver> <stdlib-root>
set -euo pipefail
BIN="$1"
STDLIB="$2"
TARGET="$(clang -print-target-triple)"
TMPD=$(mktemp -d /tmp/sprout_ir_parity_XXXXXX)
trap 'rm -rf "$TMPD"' EXIT

failed=0
total=0
# A fixture without its twin proves nothing, so it fails as the twin without a fixture does.
for sugar in tests/ir_parity/*.spr; do
  [ -f "$sugar" ] || continue
  [[ "$sugar" == *_workaround.spr ]] && continue
  if [[ ! -f "${sugar%.spr}_workaround.spr" ]]; then
    echo "  ORPHAN $(basename "$sugar") has no $(basename "${sugar%.spr}")_workaround.spr"
    failed=$((failed + 1)); total=$((total + 1))
  fi
done
for twin in tests/ir_parity/*_workaround.spr; do
  [ -f "$twin" ] || continue
  sugar="${twin%_workaround.spr}.spr"
  name="$(basename "$sugar" .spr)"
  total=$((total + 1))
  if [[ ! -f "$sugar" ]]; then
    echo "  ORPHAN $(basename "$twin") has no $(basename "$sugar")"; failed=$((failed + 1)); continue
  fi
  for f in "$sugar" "$twin"; do
    out="$TMPD/$(basename "$f" .spr).ll"
    if ! "$BIN" --emit-ir --target "$TARGET" "$STDLIB" "$f" > "$out" 2>"$TMPD/err" || grep -q 'ERROR' "$out" "$TMPD/err"; then
      echo "  FAILED: $f does not compile: $(grep -hm1 'ERROR' "$out" "$TMPD/err")"; failed=$((failed + 1)); continue 2
    fi
  done
  # Normalised: the twin names its parameter `lp` where the sugar's is `$lp_<index>`, and an
  # overflow message carries the column of its operator, which a longer `let` prefix moves.
  for f in "$name" "${name}_workaround"; do
    sed -E 's/\$lp_[0-9]+/lp/g; s/column [0-9]+\)/column N)/' "$TMPD/$f.ll" > "$TMPD/$f.norm.ll"
  done
  if diff "$TMPD/$name.norm.ll" "$TMPD/${name}_workaround.norm.ll" > "$TMPD/diff"; then
    echo "  OK $name"
  else
    echo "  FAILED: $name's IR differs from its workaround:"; head -20 "$TMPD/diff"; failed=$((failed + 1))
  fi
done
[ "$total" -gt 0 ] || { echo "ir-parity: no fixtures" >&2; exit 1; }
[ "$failed" -eq 0 ] || { echo "==> ir-parity FAILED" >&2; exit 1; }
echo "==> ir-parity ✓"
