#!/bin/bash
# Size of the self-compile binary linked whole-program (scripts/link_whole_program.sh), with and
# without __attribute__((always_inline)) on sprout_alloc_obj and sprout_alloc_closure.  Both
# builds link the same IR; only the runtime copy differs.  Needs clang, llvm-as and llvm-link,
# and build/compile_driver_bin_stage1 unless an emitted .ll is passed in (emitted IR is
# target-neutral, so one emitted on another OS will do).
# usage: wp_size.sh [EMITTED.ll]
# env: ALLOC_SPAN_WORK  scratch dir (default ${TMPDIR:-/tmp}/alloc_span); nothing is written into the repo.
# Prints the two byte sizes, their ratio, the platform and the clang version.
set -euo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
R="$(cd "$D/../.." && pwd)"
W="${ALLOC_SPAN_WORK:-${TMPDIR:-/tmp}/alloc_span}/wpsize"
FW=""
[ "$(uname)" = Darwin ] && FW="-framework Security -framework CoreFoundation"
[ "$(uname)" = Linux ] && FW="-D_GNU_SOURCE"
rm -rf "$W/with" "$W/without"
mkdir -p "$W"

if [ "$#" -ge 1 ]; then
  LL="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
else
  LL="$W/cd.ll"
  "$R/build/compile_driver_bin_stage1" --emit-ir "$R/stdlib" "$R/stdlib/compiler/compile_driver.sprout" > "$LL"
fi

# The script finds the runtime relative to itself, so each variant gets its own tree.
for v in with without; do
  mkdir -p "$W/$v/scripts"
  cp -R "$R/runtime" "$W/$v/"
  cp "$R/scripts/link_whole_program.sh" "$W/$v/scripts/"
done

# "with": always_inline back on the two entries.
sed -E -i.bak 's/^long long (sprout_alloc_obj|sprout_alloc_closure)\(/__attribute__((always_inline)) long long \1(/' \
  "$W/with/runtime/sprout_runtime.c"
rm -f "$W/with/runtime/sprout_runtime.c.bak"
n=$(grep -c '^__attribute__((always_inline)) long long sprout_alloc_\(obj\|closure\)(' "$W/with/runtime/sprout_runtime.c" || true)
if [ "$n" -ne 2 ]; then
  echo "wp_size: expected to mark 2 entries always_inline, marked $n" >&2
  exit 1
fi
if grep -q '^__attribute__((always_inline)) long long sprout_alloc_' "$W/without/runtime/sprout_runtime.c"; then
  echo "wp_size: the tree already marks an entry always_inline; the two builds would not differ" >&2
  exit 1
fi

for v in with without; do
  # shellcheck disable=SC2086 # FW splits on purpose
  bash "$W/$v/scripts/link_whole_program.sh" "$LL" "$W/$v/cd" $FW
done

a=$(wc -c < "$W/with/cd" | tr -d ' ')
b=$(wc -c < "$W/without/cd" | tr -d ' ')
echo "always_inline:    $a bytes"
echo "not always_inline: $b bytes"
echo "ratio with/without: $(awk -v a="$a" -v b="$b" 'BEGIN { printf "%.3f", a / b }')"
echo "platform: $(uname -sm)"
echo "clang: $(clang --version | head -1)"
