#!/usr/bin/env bash
# The struct-call shim's slots vanish at -O2 (docs/c-structs-v0.md §4.6). A struct extern is called
# through a shim that stores each argument into an `alloca [N x i8]` slot and loads the coerced value
# back; SROA must replace the slot with SSA values, or every call pays a stack round trip. This runs
# clang -O2 over the emitted IR and fails if any `alloca [N x i8]` is left.
#
# Use it on IR whose struct calls are all passed in registers on the host (a `DirectSplit`,
# `DirectAgg` or `DirectInt`): a `byval`, `sret` or indirect pointer needs a real slot, so those stay.
# The input must have a slot to begin with, so a stale fixture cannot pass by having nothing to check.
# On a Windows host a struct of this size is passed by address, so the check is skipped there.
#
# usage: check_struct_sroa.sh <emitted.ll>
set -euo pipefail

[[ $# -eq 1 && -f "$1" ]] || { echo "usage: $0 <emitted.ll>" >&2; exit 2; }
ll="$1"
slot='alloca \[[0-9]+ x i8\]'

triple="$(clang -print-target-triple)"
case "$triple" in
  *windows*|*mingw*|*msvc*) echo "check_struct_sroa: skipped on $triple (a Windows x64 struct is passed by address)"; exit 0 ;;
esac

before="$(grep -cE "$slot" "$ll" || true)"
if (( before == 0 )); then
  echo "check_struct_sroa: $ll has no struct slot to check (the fixture no longer calls a struct extern?)" >&2
  exit 1
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/sprout_sroa_XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
clang -O2 -Wno-override-module -S -emit-llvm "$ll" -o "$tmp/o2.ll" 2>"$tmp/err" \
  || { echo "check_struct_sroa: clang -O2 failed for $ll" >&2; cat "$tmp/err" >&2; exit 1; }

after="$(grep -cE "$slot" "$tmp/o2.ll" || true)"
if (( after != 0 )); then
  echo "check_struct_sroa: $after struct slot(s) left at -O2 in $ll ($before before) on $triple:" >&2
  grep -nE "$slot" "$tmp/o2.ll" >&2
  exit 1
fi
echo "check_struct_sroa: ok ($before slot(s) in $ll, none at -O2, $triple)"
