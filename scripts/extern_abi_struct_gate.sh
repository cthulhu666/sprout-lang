#!/usr/bin/env bash
# Gate: the by-value struct classifier against clang, for the six triples of docs/c-structs-v0.md
# §4.8. Run by `just extern-abi-struct-check`.
#
#   Classifier:  tests/extern_abi_struct/shapes.spr declares the structs and prototypes of shapes.c.
#                For each triple the compiler emits IR (`--target <t> --declare-all-externs`, which
#                keeps every extern a root without calling it) and check_extern_abi.sh --struct
#                compares each `declare` with the lowering clang chooses for shapes.c at that target.
#   Backend:     each emitted module is also compiled `clang -c --target=<t>` at -O0 and -O2, so the
#                verifier and the backend accept every lowering even where it is not run.
#   Layout:      `--emit-c-layouts` prints each extern type's size, alignment and offsets, and a
#                generated C file `_Static_assert`s them against sizeof, _Alignof and offsetof.
#   Marker:      the object of each triple has the undefined marker of that triple's ABI, and no other
#                (docs/c-structs-v0.md §4.3, premise 5). `nm` needs no sysroot.
#   Link:        on the host, IR classified for the host's ABI links against the runtime; IR
#                classified for another ABI does not, and the linker names the marker.
#   Callbacks:   tests/extern_abi_struct/callbacks.spr has a Sprout function and a `c_callback` of it for
#                every prototype of shapes.c (docs/c-callbacks-v0.md §7.2). Per triple, the thunk of each
#                is compared with clang's `define` of that name (`check_extern_abi.sh --callbacks`, the
#                callee side of the classifier), the module is compiled `clang -c` at -O0 and -O2, and its
#                object has this ABI's undefined marker and no other, although it declares no struct
#                extern; on the host the same marker link test as above is run on it.
#   Closures:    tests/extern_abi_struct/closures.spr is callbacks.spr with a closure slot of the same name and
#                C signature for every prototype (docs/c-closures-v0.md §7). The same checks, over the thunk
#                of each slot (`<name>$cl`): against clang's `define`, `clang -c` at -O0 and -O2, the marker.
#
# env: SPROUT_STAGE1 (the compiler), CLANG, LLVM_NM, CLANG_EXTRA (host link flags), RUNTIME_SRC.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
DRV="${SPROUT_STAGE1:-$ROOT/build/compile_driver_bin_stage1}"
CLANG="${CLANG:-clang}"
LLVM_NM="${LLVM_NM:-llvm-nm}"
CLANG_EXTRA="${CLANG_EXTRA-}"
RUNTIME_SRC="${RUNTIME_SRC:-runtime/*.c}"
STDLIB="$ROOT/stdlib"
FIX="${EXTERN_ABI_STRUCT_FIX:-$ROOT/tests/extern_abi_struct}"
TMPD="$(mktemp -d /tmp/sprout_externabi_struct_XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT
fail=0
pass() { echo "PASS $1"; }
bad() { echo "FAIL $1"; fail=1; }

# triple<TAB>marker, the six of docs/c-structs-v0.md §4.8.
TRIPLES=(
  "x86_64-unknown-linux-gnu	__sprout_abi_sysv_x86_64"
  "x86_64-apple-darwin	__sprout_abi_sysv_x86_64"
  "aarch64-unknown-linux-gnu	__sprout_abi_aapcs64"
  "arm64-apple-macosx	__sprout_abi_aapcs64_apple"
  "x86_64-pc-windows-msvc	__sprout_abi_win_x64"
  "aarch64-pc-windows-msvc	__sprout_abi_win_arm64"
)

"$DRV" --emit-c-layouts --emit-ir "$STDLIB" "$FIX/shapes.spr" > "$TMPD/layouts.txt" 2> "$TMPD/layouts.err" \
  || { bad "--emit-c-layouts failed"; head -3 "$TMPD/layouts.err"; exit 1; }
# One _Static_assert group per extern type: "<name> <size> <align> <field> <offset> ...".
{
  echo '#include <stdint.h>'
  echo '#include <stddef.h>'
  echo "#include \"$FIX/shapes.c\""
  while read -r name size align rest; do
    echo "_Static_assert(sizeof($name) == $size, \"sizeof $name\");"
    echo "_Static_assert(_Alignof($name) == $align, \"alignof $name\");"
    # shellcheck disable=SC2086
    set -- $rest
    while (($# >= 2)); do
      echo "_Static_assert(offsetof($name, $1) == $2, \"offsetof $name.$1\");"
      shift 2
    done
  done < "$TMPD/layouts.txt"
} > "$TMPD/layouts.c"
if [ "$(wc -l < "$TMPD/layouts.txt")" -lt 70 ] || [ "$(grep -c _Static_assert "$TMPD/layouts.c")" -lt 300 ]; then
  bad "the layout report lists fewer than 70 extern types, or fewer than 300 assertions"
fi

# Every prototype of shapes.spr must have its C definition in shapes.c: the checker skips a name
# with no C side, so the list is passed as --require and a missing one fails.
sed -nE 's/^extern fn ([A-Za-z0-9_]+)\(.*/\1/p' "$FIX/shapes.spr" | sort -u > "$TMPD/required.names"
if [ "$(wc -l < "$TMPD/required.names")" -lt 200 ]; then
  bad "fewer than 200 extern fns found in shapes.spr"
fi

for entry in "${TRIPLES[@]}"; do
  t="${entry%%	*}"
  marker="${entry##*	}"
  ll="$TMPD/shapes_$t.ll"
  if ! "$DRV" --emit-ir --target "$t" --declare-all-externs "$STDLIB" "$FIX/shapes.spr" > "$ll" 2> "$TMPD/emit.err"; then
    bad "$t: emitting the fixture failed"; head -3 "$TMPD/emit.err"; continue
  fi
  if out=$(bash scripts/check_extern_abi.sh "$ll" --struct --require "$TMPD/required.names" --c "$FIX/shapes.c" --cflags "--target=$t -ffreestanding" 2>&1); then
    pass "$t: $out"
  else
    bad "$t: classifier disagrees with clang"; echo "$out" | head -20
  fi
  if out=$("$CLANG" --target="$t" -ffreestanding -fsyntax-only "$TMPD/layouts.c" 2>&1); then
    pass "$t: layouts match sizeof, _Alignof and offsetof"
  else
    bad "$t: layout mismatch"; echo "$out" | head -10
  fi
  for opt in -O0 -O2; do
    obj="$TMPD/shapes_$t$opt.o"
    if "$CLANG" --target="$t" "$opt" -Wno-override-module -c "$ll" -o "$obj" 2> "$TMPD/cc.err"; then
      pass "$t: clang -c $opt accepts the module"
    else
      bad "$t: clang -c $opt rejects the module"; head -5 "$TMPD/cc.err"; continue
    fi
  done
  # The undefined marker symbols of the O2 object: this ABI's, and no other. Mach-O adds a `_`.
  undefined=$("$LLVM_NM" "$TMPD/shapes_$t-O2.o" 2>/dev/null | awk '$1 == "U" && $2 ~ /sprout_abi_/ { print $2 }' | sed 's/^_\(__sprout\)/\1/')
  if [ "$undefined" = "$marker" ]; then
    pass "$t: the object references $marker and no other marker"
  else
    bad "$t: undefined markers are [$undefined], want $marker"
  fi
done

# The callee side: the thunks of callbacks.spr, a callback-only module, and of closures.spr, a module of
# closure slots only, against the `define`s of shapes.c. A callback's thunk is `<name>$cb`, a slot's `<name>$cl`.
for fixture in "callbacks cb" "closures cl"; do
fx="${fixture% *}"; suffix="${fixture#* }"
for entry in "${TRIPLES[@]}"; do
  t="${entry%%	*}"
  marker="${entry##*	}"
  ll="$TMPD/${fx}_$t.ll"
  if ! "$DRV" --emit-ir --target "$t" "$STDLIB" "$FIX/$fx.spr" > "$ll" 2> "$TMPD/emit.err"; then
    bad "$t: emitting $fx.spr failed"; head -3 "$TMPD/emit.err"; continue
  fi
  if [ "$(grep -cE "^define internal .*[$]${suffix}\"?[(]" "$ll")" -ne "$(wc -l < "$TMPD/required.names")" ]; then
    bad "$t: $fx.spr does not have one thunk per prototype"
  fi
  if out=$(bash scripts/check_extern_abi.sh "$ll" --callbacks --require "$TMPD/required.names" --c "$FIX/shapes.c" --cflags "--target=$t -ffreestanding" 2>&1); then
    pass "$t: $fx thunks: $out"
  else
    bad "$t: a $fx thunk disagrees with clang's definition"; echo "$out" | head -20
  fi
  for opt in -O0 -O2; do
    obj="$TMPD/${fx}_$t$opt.o"
    if "$CLANG" --target="$t" "$opt" -Wno-override-module -c "$ll" -o "$obj" 2> "$TMPD/cc.err"; then
      pass "$t: clang -c $opt accepts the $fx module"
    else
      bad "$t: clang -c $opt rejects the $fx module"; head -5 "$TMPD/cc.err"
    fi
  done
  undefined=$("$LLVM_NM" "$TMPD/${fx}_$t-O2.o" 2>/dev/null | awk '$1 == "U" && $2 ~ /sprout_abi_/ { print $2 }' | sed 's/^_\(__sprout\)/\1/')
  if [ "$undefined" = "$marker" ]; then
    pass "$t: the $fx-only object references $marker and no other marker"
  else
    bad "$t: $fx-only object: undefined markers are [$undefined], want $marker"
  fi
done
done

# A nested HFA is declared flat. LLVM must treat `{ {float,float}, {float,float} }` and
# `{ float, float, float, float }` alike in a return and a call, at every arm64 triple: the same
# assembly, up to the symbol names. The clang-side textual form is nested, ours is flat.
for t in aarch64-unknown-linux-gnu arm64-apple-macosx aarch64-pc-windows-msvc; do
  for form in nested flat; do
    sed "s/TRIPLE/$t/" "$FIX/hfa_$form.ll" > "$TMPD/hfa_$form.ll"
    "$CLANG" --target="$t" -O2 -Wno-override-module -S "$TMPD/hfa_$form.ll" -o "$TMPD/hfa_$form.s" 2> "$TMPD/hfa.err" \
      || { bad "$t: compiling the $form HFA module failed"; head -3 "$TMPD/hfa.err"; }
  done
  if [ -s "$TMPD/hfa_nested.s" ] && diff <(grep -v '^\s*\.\(file\|ident\)' "$TMPD/hfa_nested.s") <(grep -v '^\s*\.\(file\|ident\)' "$TMPD/hfa_flat.s") > /dev/null; then
    pass "$t: a nested HFA and its flat spelling compile to the same code"
  else
    bad "$t: nested and flat HFA differ"
  fi
done

# Target errors (docs/c-structs-v0.md §4.3): a struct extern that is declared needs a target the
# classifier knows. Without `--declare-all-externs` the same program compiles with none, because
# nothing calls the extern and it is not a root.
if "$DRV" --emit-ir --declare-all-externs "$STDLIB" "$FIX/link_probe.spr" > /dev/null 2> "$TMPD/notarget.err"; then
  bad "declared struct extern with no --target compiled"
elif grep -qF 'by-value struct `StringView` in `probe_set_label` needs `--target`' "$TMPD/notarget.err"; then
  pass "a declared struct extern with no --target is an error naming the struct and the function"
else
  bad "no --target: unexpected message"; head -3 "$TMPD/notarget.err"
fi
if "$DRV" --emit-ir --target riscv64-unknown-linux-gnu --declare-all-externs "$STDLIB" "$FIX/link_probe.spr" > /dev/null 2> "$TMPD/unknown.err"; then
  bad "declared struct extern with an unsupported target compiled"
elif grep -qF 'target `riscv64-unknown-linux-gnu` is not one of the supported C ABIs' "$TMPD/unknown.err"; then
  pass "an unsupported target is an error naming it"
else
  bad "unsupported target: unexpected message"; head -3 "$TMPD/unknown.err"
fi
if "$DRV" --emit-ir "$STDLIB" "$FIX/link_probe.spr" > "$TMPD/untargeted.ll" 2> "$TMPD/untargeted.err" \
   && ! grep -q 'probe_set_label' "$TMPD/untargeted.ll"; then
  pass "an uncalled struct extern needs no target and is not declared"
else
  bad "an uncalled struct extern with no flags"; head -3 "$TMPD/untargeted.err"
fi

# Link: the host's ABI links, another does not. A one-struct-extern program keeps its marker through
# --declare-all-externs. The marker names are `target.abi_marker`; the runtime defines the host's.
HOST_TRIPLE="$("$CLANG" -print-target-triple)"
host_marker=""
for entry in "${TRIPLES[@]}"; do
  t="${entry%%	*}"; m="${entry##*	}"
  # The triple clang prints may carry a version (`arm64-apple-darwin24.6.0`), so the host's ABI is
  # read off the architecture and OS, as the compiler does.
  case "$HOST_TRIPLE:$t" in
    x86_64-*apple*:x86_64-apple-darwin|arm64-*apple*:arm64-apple-macosx|aarch64-*apple*:arm64-apple-macosx) host_marker="$m"; host_t="$t" ;;
    x86_64-*linux*:x86_64-unknown-linux-gnu|aarch64-*linux*:aarch64-unknown-linux-gnu) host_marker="$m"; host_t="$t" ;;
  esac
done
if [ -z "$host_marker" ]; then
  echo "SKIP link: host $HOST_TRIPLE is not one of the six triples"
else
  # shellcheck disable=SC2086
  if "$DRV" --emit-ir --target "$host_t" --declare-all-externs "$STDLIB" "$FIX/link_probe.spr" > "$TMPD/host.ll" 2>"$TMPD/emit.err" \
     && "$CLANG" -Wno-override-module "$TMPD/host.ll" $RUNTIME_SRC $CLANG_EXTRA -lm -o "$TMPD/host_bin" 2> "$TMPD/link.err"; then
    pass "link: IR classified for the host ($host_t) links with the runtime"
  else
    bad "link: IR classified for the host does not link"; head -5 "$TMPD/emit.err" "$TMPD/link.err"
  fi
  for entry in "${TRIPLES[@]}"; do
    t="${entry%%	*}"; m="${entry##*	}"
    [ "$m" = "$host_marker" ] && continue
    "$DRV" --emit-ir --target "$t" --declare-all-externs "$STDLIB" "$FIX/link_probe.spr" > "$TMPD/other.ll" 2>"$TMPD/emit.err" \
      || { bad "link: emitting for $t failed"; continue; }
    # shellcheck disable=SC2086
    if "$CLANG" -Wno-override-module "$TMPD/other.ll" $RUNTIME_SRC $CLANG_EXTRA -lm -o "$TMPD/other_bin" 2> "$TMPD/link.err"; then
      bad "link: IR classified for $t linked on a $host_t host"
    elif grep -q -- "$m" "$TMPD/link.err"; then
      pass "link: IR classified for $t does not link on a $host_t host, and the linker names $m"
    else
      bad "link: IR classified for $t failed to link without naming $m"; head -5 "$TMPD/link.err"
    fi
  done
  # The same for a module whose only struct crossing is a callback.
  # shellcheck disable=SC2086
  if "$DRV" --emit-ir --target "$host_t" "$STDLIB" "$FIX/callbacks.spr" > "$TMPD/cbhost.ll" 2>"$TMPD/emit.err" \
     && "$CLANG" -Wno-override-module "$TMPD/cbhost.ll" $RUNTIME_SRC $CLANG_EXTRA -lm -o "$TMPD/cbhost_bin" 2> "$TMPD/link.err"; then
    pass "link: callback-only IR classified for the host ($host_t) links with the runtime"
  else
    bad "link: callback-only IR classified for the host does not link"; head -5 "$TMPD/emit.err" "$TMPD/link.err"
  fi
  for entry in "${TRIPLES[@]}"; do
    t="${entry%%	*}"; m="${entry##*	}"
    [ "$m" = "$host_marker" ] && continue
    "$DRV" --emit-ir --target "$t" "$STDLIB" "$FIX/callbacks.spr" > "$TMPD/cbother.ll" 2>"$TMPD/emit.err" \
      || { bad "link: emitting the callback module for $t failed"; continue; }
    # shellcheck disable=SC2086
    if "$CLANG" -Wno-override-module "$TMPD/cbother.ll" $RUNTIME_SRC $CLANG_EXTRA -lm -o "$TMPD/cbother_bin" 2> "$TMPD/link.err"; then
      bad "link: callback-only IR classified for $t linked on a $host_t host"
    elif grep -q -- "$m" "$TMPD/link.err"; then
      pass "link: callback-only IR classified for $t does not link on a $host_t host, and the linker names $m"
    else
      bad "link: callback-only IR classified for $t failed to link without naming $m"; head -5 "$TMPD/link.err"
    fi
  done
fi

[ "$fail" -eq 0 ] && echo "==> extern-abi-struct gate: OK" || echo "==> extern-abi-struct gate: FAILED"
exit $fail
