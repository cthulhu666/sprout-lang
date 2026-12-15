#!/usr/bin/env bash
# Setter lint — docs/gc-byte-trigger-v0.md §6, docs/gates.md §GC setter lint.
#
# Every GC-owned payload buffer (BytesVal.data, BuilderVal.chunks, VectorVal.data) is attached
# through one setter per owner type, so a byte charge placed there cannot be missed. A grep cannot
# see types, so the rule is by function: in runtime/*.c an assignment to ->data, ->chunks, ->cap,
# ->len or ->count may appear only in a function named for that field in ALLOW below. A new
# `p = calloc(n); out->data = p` anywhere else fails. Adding a pair is a reviewed change.
#
# Also: sprout_realloc_vector_data has exactly one caller, sprout_vec_grow.
#
#   scripts/gc_setter_lint.sh              # lint runtime/*.c
#   scripts/gc_setter_lint.sh <dir>        # lint <dir>/*.c (the self-test plants a violation in a copy)
#   scripts/gc_setter_lint.sh --self-test  # the planted violation must make the lint fail
set -uo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"

# function:field — why each is allowed. Each pair must also occur: a stale entry fails the lint.
ALLOW=(
  # The setters: the single write sites of the owner payloads.
  sprout_bytes_set_data:data sprout_bytes_set_data:len
  sprout_builder_set_chunks:chunks sprout_builder_set_chunks:count
  sprout_vec_set_data:data sprout_vec_set_data:cap
  sprout_vec_grow:data sprout_vec_grow:cap
  # BuilderVal.len is the byte total, not a payload size.
  builder_alloc:len
  # VectorVal.len is a fill count, not a payload size. Each of these writes it as the fill
  # completes (docs/gc-byte-trigger-v0.md §4.3).
  sprout_alloc_vector_sized:len
  vector_set:len vector_append:len vector_concat:len vec_make_filled:len vector_from_list:len
  vector_push:len vector_truncate:len
  sprout_analysis_diagnostics_vec_or_fail:len sprout_analysis_ok_symbol_locations_from_response:len
  # Buffers that are not GC owners: plain malloc'd memory outside the heap's accounting.
  proc_buf_append:data proc_buf_append:cap proc_buf_append:len   # ProcBuf: proc_run_raw's helper thread
  buf_init:data buf_init:len buf_init:cap                        # ByteBuf: the HTTP client buffer
  buf_reserve:data buf_reserve:cap
  buf_append_bytes:len buf_append_char:len
  # Fields of other structs that share a name.
  proc_run_raw:cap                        # ProcRequest.cap: the output limit
  sprout_wl_push:cap sprout_wl_push:len sprout_wl_free:cap sprout_wl_free:len   # mark worklist
  __chan_new:cap __chan_new:count chan_poll_take:count __chan_send:count          # channels
)

# <dir> -> prints "file:line: function: field" for each assignment to a guarded field.
scan() {
  for f in "$1"/*.c; do
    awk -v file="$(basename "$f")" '
      function strip(s) { gsub(/\/\*[^*]*\*+([^\/*][^*]*\*+)*\//, "", s); sub(/\/\/.*/, "", s); gsub(/"([^"\\]|\\.)*"/, "\"\"", s); return s }
      /^[A-Za-z_][^;]*\(/ && !/^(typedef|#)/ {
        line = $0; sub(/\(.*/, "", line); n = split(line, w, /[ \t*]+/); fn = w[n]
      }
      /^}/ { fn = "" }
      {
        s = strip($0)
        if (s ~ /^[ \t]*(\*|\/)/) next
        t = s
        while (match(t, /->(data|chunks|cap|len|count)[ \t]*(=[^=]|\+=|-=|\*=|\/=|\+\+|--)/)) {
          m = substr(t, RSTART + 2, RLENGTH - 2); sub(/[^a-z].*/, "", m)
          printf "%s:%d: %s: %s\n", file, NR, (fn == "" ? "(file scope)" : fn), m
          t = substr(t, RSTART + RLENGTH)
        }
        t = s
        while (match(t, /(\+\+|--)[A-Za-z_][A-Za-z0-9_]*->(data|chunks|cap|len|count)([^A-Za-z0-9_]|$)/)) {
          m = substr(t, RSTART, RLENGTH); sub(/.*->/, "", m); sub(/[^a-z].*/, "", m)
          printf "%s:%d: %s: %s\n", file, NR, (fn == "" ? "(file scope)" : fn), m
          t = substr(t, RSTART + RLENGTH)
        }
      }' "$f"
  done
}

lint() { # <dir> -> 0 clean, 1 violations
  local dir="$1" bad=0 hits line fn field a ok seen=" "
  hits=$(scan "$dir")
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    field="${line##*: }"; fn="${line%: *}"; fn="${fn##*: }"
    seen="$seen$fn:$field "
    ok=0
    for a in "${ALLOW[@]}"; do [ "$a" = "$fn:$field" ] && { ok=1; break; }; done
    [ $ok -eq 1 ] || { echo "gc-setter-lint: $line  (->$field written outside the allowlist)" >&2; bad=1; }
  done <<< "$hits"
  for a in "${ALLOW[@]}"; do
    case "$seen" in *" $a "*) ;; *) echo "gc-setter-lint: stale allowlist entry $a (no such write); remove it" >&2; bad=1 ;; esac
  done
  # sprout_realloc_vector_data: the definition, plus exactly one call, inside sprout_vec_grow.
  local calls
  calls=$(awk '
    function strip(s) { gsub(/\/\*[^*]*\*+([^\/*][^*]*\*+)*\//, "", s); sub(/\/\/.*/, "", s); return s }
    /^[A-Za-z_][^;]*\(/ && !/^(typedef|#)/ { line = $0; sub(/\(.*/, "", line); n = split(line, w, /[ \t*]+/); fn = w[n] }
    /^}/ { fn = "" }
    { s = strip($0); if (s ~ /^[ \t]*(\*|\/)/) next
      if (s ~ /sprout_realloc_vector_data[ \t]*\(/ && s !~ /^static/) print fn }' "$dir"/*.c)
  if [ "$calls" != "sprout_vec_grow" ]; then
    echo "gc-setter-lint: sprout_realloc_vector_data must have exactly one caller, sprout_vec_grow; found: ${calls:-none}" >&2
    bad=1
  fi
  return $bad
}

# plant <line> <out>: the runtime with <line> inserted into bytes_slice, which is on no list.
plant() {
  awk -v ins="$1" '/^  if \(c > 0\) memcpy\(out->data, value->data \+ s, c\);/ { print ins } { print }' \
    "$REPO/runtime/sprout_runtime.c" > "$2"
}

if [ "${1:-}" = "--self-test" ]; then
  TMPD=$(mktemp -d "${TMPDIR:-/tmp}/gc_setter_lint_XXXXXX"); trap 'rm -rf "$TMPD"' EXIT
  cp "$REPO"/runtime/*.c "$TMPD"/
  lint "$TMPD" || { echo "gc-setter-lint self-test: the clean copy already fails" >&2; exit 1; }
  # A payload write outside the list.
  plant '  out->data = NULL;' "$TMPD/sprout_runtime.c"
  cmp -s "$REPO/runtime/sprout_runtime.c" "$TMPD/sprout_runtime.c" && { echo "gc-setter-lint self-test: the plant did not apply" >&2; exit 1; }
  if lint "$TMPD" 2> "$TMPD/err"; then echo "gc-setter-lint self-test: a planted ->data write passed" >&2; exit 1; fi
  grep -q "bytes_slice: data" "$TMPD/err" || { echo "gc-setter-lint self-test: wrong failure:" >&2; cat "$TMPD/err" >&2; exit 1; }
  # Plant a second caller of sprout_realloc_vector_data.
  cp "$REPO"/runtime/*.c "$TMPD"/
  plant '  (void)sprout_realloc_vector_data(NULL, 1, "x");' "$TMPD/sprout_runtime.c"
  if lint "$TMPD" 2> "$TMPD/err"; then echo "gc-setter-lint self-test: a second realloc caller passed" >&2; exit 1; fi
  grep -q "exactly one caller" "$TMPD/err" || { echo "gc-setter-lint self-test: wrong failure:" >&2; cat "$TMPD/err" >&2; exit 1; }
  echo "gc-setter-lint self-test: ok"
  exit 0
fi

DIR="${1:-$REPO/runtime}"
lint "$DIR" && echo "gc-setter-lint: ok"
