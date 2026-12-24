#!/usr/bin/env bash
# The `sprout` command of an installed Sprout. It finds everything relative to itself:
#   <prefix>/bin/sprout                    this script
#   <prefix>/bin/sproutd                   the REPL
#   <prefix>/libexec/sprout/compile_driver the stage-1 compiler
#   <prefix>/lib/sprout/runtime/*.o        the runtime, compiled once at install
#   <prefix>/stdlib/                       the standard library
# Links with $SPROUT_CLANG, else `clang` on PATH. The flake sets SPROUT_CLANG to clang 22.
set -euo pipefail
unset CDPATH

usage() {
  cat <<'EOF'
usage:
  sprout                         start the REPL
  sprout repl                    start the REPL
  sprout run <file> [args...]    compile <file> and run it
  sprout build <file> [-o out]   compile <file> to a native binary (default: file name without extension)
EOF
}

self="${BASH_SOURCE[0]}"
while [ -L "$self" ]; do
  link="$(readlink "$self")"
  case "$link" in /*) self="$link" ;; *) self="$(dirname "$self")/$link" ;; esac
done
prefix="$(cd "$(dirname "$self")/.." && pwd)"
driver="$prefix/libexec/sprout/compile_driver"
clang="${SPROUT_CLANG:-clang}"

case "$(uname -s)" in
  Darwin) frameworks=(-framework Security -framework CoreFoundation) ;;
  *) frameworks=() ;;
esac

# Temp paths, removed on any exit, Ctrl-C included.
cleanup=()
trap 'rm -rf ${cleanup[@]+"${cleanup[@]}"}' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# compile <file> <out>: emit IR, then link it against the prebuilt runtime objects.
# The file's directory is the package root: `import util` reads util.sprout beside it.
# The emitted IR is target-neutral and a wrapped clang adds C include flags; both warnings
# are expected, so they are off. The driver is told the target clang will link for: a by-value
# struct call is classified per C ABI (docs/c-structs-v0.md §4.3), and no other program reads it.
compile() {
  local dir root triple
  [ -f "$1" ] || { echo "sprout: no such file: $1" >&2; return 1; }
  root="$(cd "$(dirname "$1")" && pwd)"
  triple="$("$clang" -print-target-triple)"
  dir="$(mktemp -d "${TMPDIR:-/tmp}/sprout_XXXXXX")"
  cleanup+=("$dir")
  "$driver" --emit-ir --target "$triple" "$prefix/stdlib" --package-root "$root" "$1" > "$dir/prog.ll"
  "$clang" "$dir/prog.ll" "$prefix"/lib/sprout/runtime/*.o -O2 \
    -Wno-override-module -Wno-unused-command-line-argument \
    ${frameworks[@]+"${frameworks[@]}"} -o "$2"
  rm -rf "$dir"
}

# Where `run` keeps its binaries: the user cache, since TMPDIR may be mounted noexec.
run_dir() {
  local cache="${XDG_CACHE_HOME:-${HOME:-/nonexistent}/.cache}/sprout/run"
  if mkdir -p "$cache" 2>/dev/null && [ -w "$cache" ]; then echo "$cache"; else echo "${TMPDIR:-/tmp}"; fi
}

if [ "$#" -eq 0 ]; then
  echo "sprout: compile with 'sprout run <file>' or 'sprout build <file>'; 'sprout help' for more" >&2
fi
cmd="${1:-repl}"
[ "$#" -gt 0 ] && shift
case "$cmd" in
  repl)
    exec "$prefix/bin/sproutd" "$@"
    ;;
  run)
    [ "$#" -ge 1 ] || { usage >&2; exit 2; }
    file="$1"; shift
    [ -f "$file" ] || { echo "sprout: no such file: $file" >&2; exit 1; }
    # One binary per source path, replaced by rename so a copy already running is untouched.
    # exec, not a child: the program gets Ctrl-C and SIGTERM itself, and its status is ours.
    base="$(basename "$file")"
    sum="$(printf '%s' "$(cd "$(dirname "$file")" && pwd)/$base" | cksum | cut -d' ' -f1)"
    bin="$(run_dir)/${base%.*}-$sum"
    tmp="$(mktemp "$bin.XXXXXX")"
    cleanup+=("$tmp")
    compile "$file" "$tmp"
    mv -f "$tmp" "$bin"
    exec "$bin" "$@"
    ;;
  build)
    [ "$#" -ge 1 ] || { usage >&2; exit 2; }
    file="$1"; shift
    base="$(basename "$file")"
    out="${base%.*}"
    [ -n "$out" ] || out="$base"
    if [ "$#" -gt 0 ]; then
      [ "$1" = "-o" ] && [ "$#" -eq 2 ] || { usage >&2; exit 2; }
      out="$2"
    fi
    [ -f "$file" ] || { echo "sprout: no such file: $file" >&2; exit 1; }
    if [ -e "$out" ] && [ "$out" -ef "$file" ]; then
      echo "sprout: output $out is the source file; pass -o <out>" >&2
      exit 2
    fi
    compile "$file" "$out"
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    echo "sprout: unknown command '$cmd'" >&2
    usage >&2
    exit 2
    ;;
esac
