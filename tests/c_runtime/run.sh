#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sprout-c-runtime-tests.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

CLANG_EXTRA=()
if [[ "$(uname)" == "Darwin" ]]; then
  CLANG_EXTRA=(-framework Security -framework CoreFoundation)
fi
# Cases that #include runtime/sprout_runtime.c pull in libc headers first, too late for the
# runtime's own _GNU_SOURCE (accept4, pipe2).
if [[ "$(uname)" == "Linux" ]]; then
  CLANG_EXTRA=(-D_GNU_SOURCE)
fi

# SPROUT_C_RUNTIME_SANITIZE=1 builds every case with ASan+UBSan, runs it with halt_on_error, and
# turns the "sanitizer build unavailable" fallbacks into failures. `just c-runtime-test-asan`.
SAN=()
if [[ "${SPROUT_C_RUNTIME_SANITIZE:-}" == 1 ]]; then
  read -ra SAN <<< "${SPROUT_C_RUNTIME_SAN_FLAGS:--O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer}"
  export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0:halt_on_error=1}"
  export UBSAN_OPTIONS="${UBSAN_OPTIONS:-halt_on_error=1:print_stacktrace=1}"
fi

sanitizer_fallback() {
  if [[ "${SPROUT_C_RUNTIME_SANITIZE:-}" == 1 ]]; then
    echo "  sanitizer build failed and SPROUT_C_RUNTIME_SANITIZE=1 forbids the unsanitized fallback" >&2
    exit 1
  fi
  echo "  sanitizer build unavailable; using unsanitized fallback"
}

# Link EVERY runtime translation unit, not just sprout_runtime.c. When the runtime was
# split (sprout_scheduler.c, sprout_poll.c) this harness was not updated, so every case
# here failed to link — "symbol(s) not found: _scheduler_park_on_fd" and friends — and
# nothing noticed, because `just c-runtime-test` is referenced by no aggregate recipe and
# no CI job. Every assertion in this directory was silently unrunnable, including the one
# that documented term_read_key's abort contract.
compile() {
  local src="$1"
  local out="$2"
  shift 2
  clang "$@" ${SAN[@]+"${SAN[@]}"} "$ROOT"/runtime/*.c "$ROOT/tests/c_runtime/$src" "${CLANG_EXTRA[@]}" -o "$out"
}

# compile_sanitized <src> <out>: sanitized build; else the fallback (an error in sanitize mode) at -O0.
# In sanitize mode compile() already adds the flags, so none are passed here.
compile_sanitized() {
  if [[ "${SPROUT_C_RUNTIME_SANITIZE:-}" == 1 ]]; then
    compile "$1" "$2" || sanitizer_fallback
  elif ! compile "$1" "$2" -O1 -g -fsanitize=address,undefined; then
    sanitizer_fallback
    compile "$1" "$2" -O0 -g
  fi
}

# C listener queues (docs/c-listeners-v0.md): threads post, the runtime thread takes. listeners.c
# includes sprout_scheduler.c to read the state block, so the runtime and the poller link around it.
# Its `park` mode runs a task, and ThreadSanitizer does not follow a stack switch, so a TSan run
# (`just c-runtime-test-tsan`) covers the `queue` mode only.
run_listeners() {
  echo "==> c runtime: C listener queues (docs/c-listeners-v0.md): post from any thread, take, stop, close"
  local L="$TMP_DIR/listeners" modes=(queue park)
  clang "$ROOT/tests/c_runtime/listeners.c" "$ROOT/runtime/sprout_runtime.c" "$ROOT/runtime/sprout_poll.c" \
    "${CLANG_EXTRA[@]}" -O1 -g ${SAN[@]+"${SAN[@]}"} -o "$L"
  if [[ "${SPROUT_C_RUNTIME_SAN_FLAGS:-}" == *thread* ]]; then modes=(queue); fi
  local mode
  for mode in "${modes[@]}"; do
    "$L" "$mode" > "$TMP_DIR/listeners.out" 2> "$TMP_DIR/listeners.err" || {
      echo "  listeners ($mode) failed:" >&2
      cat "$TMP_DIR/listeners.out" "$TMP_DIR/listeners.err" >&2
      exit 1
    }
    test "$(cat "$TMP_DIR/listeners.out")" = "listeners-$mode"
  done
}

# SPROUT_C_RUNTIME_ONLY=listeners runs that case alone (the TSan recipe).
if [[ "${SPROUT_C_RUNTIME_ONLY:-}" == listeners ]]; then
  export TSAN_OPTIONS="${TSAN_OPTIONS:-halt_on_error=1:second_deadlock_stack=1}"
  run_listeners
  echo "==> c runtime tests passed (listeners only)"
  exit 0
fi

echo "==> c runtime: fs_read_bytes keeps Ok payload alive under stress GC"
printf "abcdef" > "$TMP_DIR/input.txt"
compile_sanitized fs_read_bytes_gc.c "$TMP_DIR/fs_read_bytes_gc"
ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$TMP_DIR/fs_read_bytes_gc" "$TMP_DIR/input.txt" > "$TMP_DIR/fs_read_bytes_gc.out"
test "$(cat "$TMP_DIR/fs_read_bytes_gc.out")" = "6"

echo "==> c runtime: fs / io Strings leave headered (HDRCHECK)"
mkdir "$TMP_DIR/fs_io"
compile fs_io_strings.c "$TMP_DIR/fs_io_strings" -O0 -g
printf 'hel\0o' | "$TMP_DIR/fs_io_strings" "$TMP_DIR/fs_io" > "$TMP_DIR/fs_io_strings.out"
test "$(cat "$TMP_DIR/fs_io_strings.out")" = "fs-io-strings"

echo "==> c runtime: fs_list_dir returns Err for an entry name that is not valid UTF-8"
# Needs a filesystem that accepts such a name: Linux does, macOS APFS does not (the case then
# prints "...-invalid-skipped"). So the Linux CI job and `just linux-smoke` are where it bites.
mkdir "$TMP_DIR/fs_list_utf8"
compile fs_list_dir_utf8.c "$TMP_DIR/fs_list_dir_utf8" -O0 -g
"$TMP_DIR/fs_list_dir_utf8" "$TMP_DIR/fs_list_utf8" > "$TMP_DIR/fs_list_dir_utf8.out"
grep -Eq '^fs-list-dir-utf8(-invalid-skipped)?$' "$TMP_DIR/fs_list_dir_utf8.out" || {
  echo "fs_list_dir utf8 test did not reach a known outcome:" >&2
  cat "$TMP_DIR/fs_list_dir_utf8.out" >&2
  exit 1
}
if [[ "$(uname)" == "Linux" ]]; then
  test "$(cat "$TMP_DIR/fs_list_dir_utf8.out")" = "fs-list-dir-utf8" || {
    echo "fs_list_dir utf8 test skipped its invalid-name case on Linux" >&2
    exit 1
  }
fi

echo "==> c runtime: constructor metadata fails before table overflow"
compile ctor_meta_capacity.c "$TMP_DIR/ctor_meta_capacity" -O0 -g
if "$TMP_DIR/ctor_meta_capacity" > "$TMP_DIR/ctor_meta_capacity.out" 2> "$TMP_DIR/ctor_meta_capacity.err"; then
  echo "constructor registration unexpectedly succeeded past capacity" >&2
  exit 1
fi
grep -q "constructor metadata table full" "$TMP_DIR/ctor_meta_capacity.err"

echo "==> c runtime: ctor builders fall back to the registered tags (Maybe, Result, Recv)"
compile ctor_tag_fallback.c "$TMP_DIR/ctor_tag_fallback" -O0 -g
"$TMP_DIR/ctor_tag_fallback" > "$TMP_DIR/ctor_tag_fallback.out"
test "$(cat "$TMP_DIR/ctor_tag_fallback.out")" = "ctor-tag-fallback"

echo "==> c runtime: process buffer keeps old pointer on realloc failure"
grep -q 'unsigned char\* grown = (unsigned char\*)realloc' "$ROOT/runtime/sprout_runtime.c"
if grep -q 'b->data = (unsigned char\*)realloc' "$ROOT/runtime/sprout_runtime.c"; then
  echo "proc_buf_append overwrites b->data with unchecked realloc" >&2
  exit 1
fi

echo "==> c runtime: SIGPIPE is ignored so broken-pipe writes return EPIPE"
compile sigpipe_ignored.c "$TMP_DIR/sigpipe_ignored" -O0 -g
"$TMP_DIR/sigpipe_ignored" > "$TMP_DIR/sigpipe_ignored.out"
test "$(cat "$TMP_DIR/sigpipe_ignored.out")" = "sigpipe-ignored"

echo "==> c runtime: every descriptor the runtime creates is close-on-exec"
# cloexec_fds.c includes sprout_runtime.c (like str_writers.c), so only the other TUs link.
clang "$ROOT/tests/c_runtime/cloexec_fds.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$TMP_DIR/cloexec_fds"
"$TMP_DIR/cloexec_fds" > "$TMP_DIR/cloexec_fds.out"
test "$(cat "$TMP_DIR/cloexec_fds.out")" = "cloexec-fds"

echo "==> c runtime: the analysis service log opens only a regular file we own that others cannot write"
mkdir "$TMP_DIR/service_log"
clang "$ROOT/tests/c_runtime/analysis_service_log.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$TMP_DIR/analysis_service_log"
"$TMP_DIR/analysis_service_log" "$TMP_DIR/service_log" > "$TMP_DIR/analysis_service_log.out"
test "$(cat "$TMP_DIR/analysis_service_log.out")" = "analysis-service-log"

echo "==> c runtime: pump_loop switches back to task 0's roots after freeing a task"
compile pump_roots_reset.c "$TMP_DIR/pump_roots_reset" -O0 -g
"$TMP_DIR/pump_roots_reset" > "$TMP_DIR/pump_roots_reset.out"
test "$(cat "$TMP_DIR/pump_roots_reset.out")" = "pump-roots-reset"

echo "==> c runtime: C value handles (docs/c-handles-v0.md): round trip, keys, stale, GC roots"
# value_handles.c includes sprout_runtime.c (like gen_check.c), so only the other TUs link. The
# second run turns GENCHECK on, which checks old->young edges reached from the handles. It cannot
# see a root source missing from sprout_gc_mark_roots (its reach check starts from the same roots);
# the plain run's content checks (heap_roots, growth) guard that.
VH="$TMP_DIR/value_handles"
clang "$ROOT/tests/c_runtime/value_handles.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$VH"
for mode in plain gencheck; do
  ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$VH" "$mode" > "$TMP_DIR/value_handles.out" 2> "$TMP_DIR/value_handles.err" || {
    echo "  value_handles ($mode) failed:" >&2
    cat "$TMP_DIR/value_handles.out" "$TMP_DIR/value_handles.err" >&2
    exit 1
  }
  test "$(cat "$TMP_DIR/value_handles.out")" = "value-handles"
done

echo "==> c runtime: a value slot at generation UINT32_MAX is retired, not reused"
# value_handles_retired.c includes sprout_scheduler.c to reach the static handle table, so the
# runtime and the poller link around it.
clang "$ROOT/tests/c_runtime/value_handles_retired.c" "$ROOT/runtime/sprout_runtime.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$TMP_DIR/value_handles_retired"
"$TMP_DIR/value_handles_retired" > "$TMP_DIR/value_handles_retired.out"
test "$(cat "$TMP_DIR/value_handles_retired.out")" = "value-handles-retired"

echo "==> c runtime: sprout_fail is declared noreturn (analyzer-signal guard)"
# Both sites must carry it: the definition, and the declaration in
# sprout_scheduler.h that the poll and scheduler TUs compile against.
if ! grep -Eq '__attribute__\(\(noreturn\)\) void sprout_fail\(const char\* msg\) \{' "$ROOT/runtime/sprout_runtime.c"; then
  echo "sprout_fail's definition is not noreturn; static analysis will report phantom UAF/double-free" >&2
  exit 1
fi
if ! grep -Eq '__attribute__\(\(noreturn\)\) void sprout_fail\(const char\* msg\);' "$ROOT/runtime/sprout_scheduler.h"; then
  echo "sprout_fail's declaration in sprout_scheduler.h is not noreturn" >&2
  exit 1
fi
# The old name was TCP-specific archaeology; it must not come back.
if grep -q 'tcp_fail' "$ROOT"/runtime/*.c "$ROOT"/runtime/*.h; then
  echo "tcp_fail reintroduced in runtime/; the fatal path is sprout_fail" >&2
  exit 1
fi

echo "==> c runtime: UTF-8 walkers reject truncated multibyte with a clean panic"
compile_sanitized utf8_walker_oob.c "$TMP_DIR/utf8_walker_oob"
for sel in len char_at slice; do
  if ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$TMP_DIR/utf8_walker_oob" "$sel" \
       > "$TMP_DIR/utf8_oob.out" 2> "$TMP_DIR/utf8_oob.err"; then
    echo "  walker '$sel' did not abort on truncated UTF-8" >&2
    cat "$TMP_DIR/utf8_oob.out" >&2
    exit 1
  fi
  grep -q "truncated or malformed UTF-8" "$TMP_DIR/utf8_oob.err" || {
    echo "  walker '$sel' aborted without the expected clean panic (OOB or wrong message):" >&2
    cat "$TMP_DIR/utf8_oob.err" >&2
    exit 1
  }
done

echo "==> c runtime: char_to_string / char_from_codepoint reject invalid codepoints"
compile char_codepoint_validate.c "$TMP_DIR/char_codepoint_validate" -O0 -g
for sel in neg toobig surrogate from_neg; do
  if "$TMP_DIR/char_codepoint_validate" "$sel" > "$TMP_DIR/cc.out" 2> "$TMP_DIR/cc.err"; then
    echo "  codepoint case '$sel' did not abort" >&2
    cat "$TMP_DIR/cc.out" >&2
    exit 1
  fi
  grep -q "out of Unicode range" "$TMP_DIR/cc.err" || {
    echo "  codepoint case '$sel' aborted without the expected message:" >&2
    cat "$TMP_DIR/cc.err" >&2
    exit 1
  }
done
if "$TMP_DIR/char_codepoint_validate" nul > "$TMP_DIR/cc.out" 2> "$TMP_DIR/cc.err"; then
  echo "  codepoint case 'nul' did not abort" >&2
  cat "$TMP_DIR/cc.out" >&2
  exit 1
fi
grep -q "char_to_string: NUL cannot be in a String" "$TMP_DIR/cc.err" || {
  echo "  codepoint case 'nul' aborted without the expected message:" >&2
  cat "$TMP_DIR/cc.err" >&2
  exit 1
}
test "$("$TMP_DIR/char_codepoint_validate" nul_char)" = "nul-char-ok"
"$TMP_DIR/char_codepoint_validate" ok > "$TMP_DIR/cc_ok.out"
test "$(cat "$TMP_DIR/cc_ok.out")" = "char-codepoint-validated"

echo "==> c runtime: term_read_key returns fresh, validated Strings"
compile term_read_key_safety.c "$TMP_DIR/term_read_key_safety" -O0 -g
printf 'AB' | "$TMP_DIR/term_read_key_safety" alias > "$TMP_DIR/trk.out"
test "$(cat "$TMP_DIR/trk.out")" = "term-read-key-distinct"
# A complete multi-byte keypress must arrive as one whole character. Before this,
# term_read_key aborted on any byte >= 0x80, so typing an accented character killed
# the REPL and lost the session.
printf '\303\251' | "$TMP_DIR/term_read_key_safety" multibyte > "$TMP_DIR/trk_mb.out"
test "$(cat "$TMP_DIR/trk_mb.out")" = "term-read-key-multibyte"
# 3- and 4-byte sequences back to back: the continuation count must come from the
# lead byte, not be assumed to be one.
printf '\346\227\245\360\237\214\261' | "$TMP_DIR/term_read_key_safety" wide > "$TMP_DIR/trk_wide.out"
test "$(cat "$TMP_DIR/trk_wide.out")" = "term-read-key-wide"
# A truncated sequence (lead byte, then EOF) must yield U+FFFD, NOT abort and NOT an
# invalid 1-byte String. Exit status is checked as well as output, since the previous
# contract here was a non-zero exit.
printf '\303' | "$TMP_DIR/term_read_key_safety" badbyte > "$TMP_DIR/trk_bad.out"
test "$(cat "$TMP_DIR/trk_bad.out")" = "term-read-key-replacement"
# An invalid continuation must also yield U+FFFD, and must not swallow the byte that
# follows: that byte is the next keystroke.
printf '\303A' | "$TMP_DIR/term_read_key_safety" badcont > "$TMP_DIR/trk_cont.out"
test "$(cat "$TMP_DIR/trk_cont.out")" = "term-read-key-badcont-keeps-next"
# A NUL byte must yield U+FFFD, not a String that holds a NUL. HDRCHECK is on so a
# String whose header length disagrees with its text also aborts.
printf '\000A' | SPROUT_GC_HDRCHECK=1 "$TMP_DIR/term_read_key_safety" nul > "$TMP_DIR/trk_nul.out"
test "$(cat "$TMP_DIR/trk_nul.out")" = "term-read-key-nul"

echo "==> c runtime: terminal Strings leave headered (HDRCHECK)"
compile term_strings.c "$TMP_DIR/term_strings" -O0 -g
printf '\001\002\004\005\006\014\010\177\033\n\r\tx\303\251\303A\377' \
  | "$TMP_DIR/term_strings" key > "$TMP_DIR/term_strings_key.out"
test "$(cat "$TMP_DIR/term_strings_key.out")" = "term-strings-key"
printf 'first\r\n\na\0b\n\xff\nsecond' | "$TMP_DIR/term_strings" line > "$TMP_DIR/term_strings_line.out"
test "$(cat "$TMP_DIR/term_strings_line.out")" = "term-strings-line"
printf 'abc' | "$TMP_DIR/term_strings" avail > "$TMP_DIR/term_strings_avail.out"
test "$(cat "$TMP_DIR/term_strings_avail.out")" = "term-strings-avail"
# The pty case SKIPs (exit 0, marker "term-strings-tty-skipped") if the sandbox has no pty.
"$TMP_DIR/term_strings" tty > "$TMP_DIR/term_strings_tty.out" < /dev/null
grep -Eq '^term-strings-tty(-skipped)?$' "$TMP_DIR/term_strings_tty.out"
echo "  $(cat "$TMP_DIR/term_strings_tty.out")"

echo "==> c runtime: EMFILE accept sheds the backlog instead of hot-spinning"
# Deterministic coverage of finding 9. tcp_accept's EMFILE path used to park-and-retry without
# draining — a 100% CPU spin, since accept() under EMFILE does not dequeue the pending connection.
# This drives accept_shed_backlog directly under a lowered RLIMIT_NOFILE (no scheduler, no timing)
# and asserts the shed drains the backlog and re-arms the reserve. It SKIPs cleanly (still exit 0,
# marker "emfile-shed-skipped") if the sandbox does not enforce the rlimit; the assertion path prints
# "emfile-shed-drained". The end-to-end survival half is tests/task_io_smoke/http_accept_exhaustion.spr.
compile emfile_accept_shed.c "$TMP_DIR/emfile_accept_shed" -O0 -g
"$TMP_DIR/emfile_accept_shed" > "$TMP_DIR/emfile_accept_shed.out"
grep -Eq '^emfile-shed-(drained|skipped)$' "$TMP_DIR/emfile_accept_shed.out" || {
  echo "emfile shed test did not reach a known outcome:" >&2
  cat "$TMP_DIR/emfile_accept_shed.out" >&2
  exit 1
}

echo "==> c runtime: accept shed is bounded per call so it cannot freeze the pump"
# The shed runs on the single scheduler thread with no park in it, so an unbounded drain blocks every
# other green task — including the handlers whose completion frees the descriptors it is waiting on.
# See the file header for why this needs no EMFILE and why it does not hardcode the cap.
compile accept_shed_bounded.c "$TMP_DIR/accept_shed_bounded" -O0 -g
"$TMP_DIR/accept_shed_bounded" > "$TMP_DIR/accept_shed_bounded.out"
grep -Eq '^accept-shed-bounded(-skipped)?$' "$TMP_DIR/accept_shed_bounded.out" || {
  echo "accept shed bound test did not reach a known outcome:" >&2
  cat "$TMP_DIR/accept_shed_bounded.out" >&2
  exit 1
}
# The behavioural test above deliberately asserts the PROPERTY, not the number. Pin the constant's
# existence separately, so removing the bound cannot pass by being retuned to something enormous.
grep -q '#define ACCEPT_SHED_MAX_PER_CALL' "$ROOT/runtime/sprout_runtime.c" || {
  echo "ACCEPT_SHED_MAX_PER_CALL is gone; the accept shed is unbounded again" >&2
  exit 1
}

echo "==> c runtime: with_timeout re-classifies a runnable body instead of awaiting it unbounded"
# Source invariant, because the behaviour is not reachable from a test. __await_deadline's `in_rq`
# branch is entered only when the deadline timer and the child's fd readiness land in the SAME poll
# batch AND the batch lists the timer first — a sub-microsecond window no test can schedule.
#
# The old code read `in_rq` as "one tick from done" and re-awaited the child with no timer left, so a
# body doing `read A; read B` hung FOREVER whenever A's readiness hit that window: with_timeout's one
# guarantee, silently void. The fix yields (rq_push(owner)) and re-classifies, so the child is either
# done or parked-and-droppable by the next visit. That rq_push is the whole fix and appears nowhere
# else in the scheduler, which makes it a precise witness.
grep -q 'rq_push(owner);' "$ROOT/runtime/sprout_scheduler.c" || {
  echo "__await_deadline no longer yields before re-classifying a runnable child;" >&2
  echo "with_timeout can hang past its deadline again (green-threads review, finding 1)" >&2
  exit 1
}

echo "==> c runtime: the poller treats EINTR as retryable, not fatal"
# Both backends used to sprout_fail on ANY negative return from the wait, EINTR included — a delivered
# signal taking down the whole process and every in-flight connection with it. One guard per backend.
test "$(grep -c 'errno == EINTR' "$ROOT/runtime/sprout_poll.c")" = "2" || {
  echo "sprout_poll_wait does not handle EINTR on both backends (kqueue + epoll)" >&2
  exit 1
}

echo "==> c runtime: the GC temp-root stack marks its whole live range"
# The roots of a context are pool[0..pool_top). Marking only the newest, or only the
# current context, frees a value something still holds — corruption that surfaces far
# from the cause. Under GC stress each case collects on every allocation; see the file
# header for what each selector pins.
GRS="$TMP_DIR/gc_root_stack"
compile_sanitized gc_root_stack.c "$GRS"
for sel in survive other_context pop_frees; do
  ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$GRS" "$sel" > "$TMP_DIR/grs.out" 2> "$TMP_DIR/grs.err" || {
    echo "  root-stack case '$sel' failed:" >&2
    cat "$TMP_DIR/grs.out" "$TMP_DIR/grs.err" >&2
    exit 1
  }
done
# The bound: popping one past the live range must abort. Checked by message, not exit
# status — the case reports "not-caught" with a failing status too.
if ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$GRS" underflow > "$TMP_DIR/grs.out" 2> "$TMP_DIR/grs.err"; then
  echo "  popping past the live range did not abort" >&2
  exit 1
fi
grep -q "root stack underflow" "$TMP_DIR/grs.err" || {
  echo "  popping past the live range aborted without the underflow guard:" >&2
  cat "$TMP_DIR/grs.out" "$TMP_DIR/grs.err" >&2
  exit 1
}

echo "==> c runtime: the documented per-task root-pool size matches the code"
# One number, quoted in prose in four files, derived from two constants nothing
# checked. When RootNode shrank 32 -> 24 bytes all four went stale together and
# no test could see it. Derive it here and grep for it, so the next size change
# names the files it invalidated.
clang tests/c_runtime/root_pool_size.c "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$TMP_DIR/root_pool_size"
node_bytes="$("$TMP_DIR/root_pool_size")"
slots="$(sed -nE 's/^#define SPROUT_TASK_ROOT_SLOTS[[:space:]]+([0-9]+).*/\1/p' "$ROOT/runtime/sprout_scheduler.c")"
[ -n "$slots" ] || { echo "  could not read SPROUT_TASK_ROOT_SLOTS from sprout_scheduler.c" >&2; exit 1; }
pool_kib=$(( node_bytes * slots / 1024 ))
for f in docs/green-task-pool-v0.md stdlib/http_server.sprout bench/http_worker_pool/spawn_server.sprout; do
  grep -q "${pool_kib} KiB" "$ROOT/$f" || {
    echo "  $f does not mention the actual root-pool size (${pool_kib} KiB" \
         "= ${node_bytes}-byte RootNode x ${slots} slots); it has gone stale" >&2
    exit 1
  }
done
echo "  root pool is ${pool_kib} KiB (${node_bytes} x ${slots}); all three documents agree"

echo "==> c runtime: every nullary constructor is interned, keyed on its tag"
# Interning used to be a strcmp allowlist of four names, so every other nullary ctor —
# `Nil` among them, which terminates every list — allocated on each construction.
#
# LINEAGE is in the matrix, not just STRESS, and it is what makes case_weak bite: it
# POISONS a reclaimed slot instead of letting the allocator reuse it, so a singleton
# cache left pointing at freed memory aborts in sprout_tag rather than reading back
# whatever the next occupant happens to hold. Verified by mutation — with
# sprout_holes_sweep_singletons (the sweep's clearing of a dead singleton) stubbed to
# `return;`, `weak` fails in all four combinations below (exit 1 on the plain runs, 134 on
# the poison abort), while the real runtime passes all sixteen. The plain runs' second
# phase fails on the live-slot check alone: the tag readback of an untouched dead slot
# still reads 7.
NCI="$TMP_DIR/nullary_ctor_interning"
clang "$ROOT/tests/c_runtime/nullary_ctor_interning.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$NCI"
for sel in intern distinct arity weak; do
  for stress in 0 1; do
   for lineage in 0 1; do
    SPROUT_GC_STRESS="$stress" SPROUT_GC_LINEAGE="$lineage" \
    ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" \
      "$NCI" "$sel" > "$TMP_DIR/nci.out" 2> "$TMP_DIR/nci.err" || {
      echo "  interning case '$sel' failed (SPROUT_GC_STRESS=$stress SPROUT_GC_LINEAGE=$lineage):" >&2
      cat "$TMP_DIR/nci.out" "$TMP_DIR/nci.err" >&2
      exit 1
    }
   done
  done
done

echo "==> c runtime: the intern table is reported, and computed strings do not grow it"
# The only account of a permanent, off-arena allocation. See the file header for
# why the assertion is a DIFFERENCE between two runs rather than an absolute.
compile intern_table_report.c "$TMP_DIR/intern_table_report" -O0 -g
intern_of() {
  SPROUT_DEBUG_ALLOC=1 "$TMP_DIR/intern_table_report" "$1" \
    > "$TMP_DIR/intern_$1.out" 2> "$TMP_DIR/intern_$1.err"
  grep -q "^intern-probe-$1$" "$TMP_DIR/intern_$1.out" || {
    echo "  the '$1' probe did not run to completion:" >&2
    cat "$TMP_DIR/intern_$1.out" "$TMP_DIR/intern_$1.err" >&2
    exit 1
  }
  # Anchored TWICE: on the report line, then on the separating space. The line
  # anchor is not optional -- SPROUT_DEBUG_GC=1 in the environment adds an
  # `offheap: intern=` census line per cycle, and without it this returns one
  # number per cycle plus the total, which `$(( ))` then dies on.
  grep '^\[sprout alloc\]' "$TMP_DIR/intern_$1.err" | tail -1 \
    | sed -n 's/.*[[:space:]]intern=\([0-9]*\).*/\1/p'
}
d=$(intern_of distinct)
r=$(intern_of repeated)
[ -n "$d" ] && [ -n "$r" ] || {
  echo "  could not read intern= from the alloc report (distinct='$d' repeated='$r')." >&2
  echo "  The runtime stopped reporting the intern table, so nothing accounts for it." >&2
  cat "$TMP_DIR/intern_distinct.err" >&2
  exit 1
}
# 2000 computed strings against one reused string: the table must not grow with
# them, so the gap stays near 0, not near 1999.
gap=$(( d - r ))
if [ "$gap" -gt 50 ]; then
  echo "  intern= grew by $gap between 2000 distinct strings and one repeated string" >&2
  echo "  (distinct=$d repeated=$r); expected ~0. int_to_string is interning its result." >&2
  exit 1
fi
# The census reports the table too, on its own line and labelled off-heap, so a
# reader cannot add it to the live set.
SPROUT_DEBUG_GC=1 "$TMP_DIR/intern_table_report" repeated > /dev/null 2> "$TMP_DIR/intern_gc.err"
grep -q "offheap: intern=" "$TMP_DIR/intern_gc.err" || {
  echo "  the GC census does not report the intern table on an offheap line" >&2
  exit 1
}
echo "  intern= grew by $gap (distinct=$d repeated=$r)"

echo "==> c runtime: SproutStr exits check the header; the new writers reject NULL and arena Strings"
# str_writers.c includes sprout_runtime.c (like root_pool_size.c), so only the other TUs link.
SW="$TMP_DIR/str_writers"
clang "$ROOT/tests/c_runtime/str_writers.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$SW"
# sw_aborts <selector> <message fragment>: the case exits non-zero and says why on stderr.
sw_aborts() {
  if "$SW" "$1" > "$TMP_DIR/sw.out" 2> "$TMP_DIR/sw.err"; then
    echo "  str_writers '$1' did not abort" >&2
    cat "$TMP_DIR/sw.out" >&2
    exit 1
  fi
  grep -qF -- "$2" "$TMP_DIR/sw.err" || {
    echo "  str_writers '$1' aborted without '$2':" >&2
    cat "$TMP_DIR/sw.err" >&2
    exit 1
  }
}
# sw_prints <selector> <stdout line>
sw_prints() {
  "$SW" "$1" > "$TMP_DIR/sw.out" 2> "$TMP_DIR/sw.err" || {
    echo "  str_writers '$1' failed:" >&2
    cat "$TMP_DIR/sw.out" "$TMP_DIR/sw.err" >&2
    exit 1
  }
  test "$(cat "$TMP_DIR/sw.out")" = "$2" || {
    echo "  str_writers '$1' printed '$(cat "$TMP_DIR/sw.out")', want '$2'" >&2
    exit 1
  }
}
sw_aborts headerless "headerless String leaving leaves_headerless"
sw_aborts of_word_headerless "headerless String entering enters_headerless"
sw_prints headerless_off headerless-off-ok
sw_prints writer_ok writer-ok
sw_aborts intern_null "sprout_str_intern: null input"
sw_aborts register_null "sprout_str_register: null input"
sw_aborts dup_null "sprout_str_dup: null input"
sw_aborts dup_slice_null "sprout_str_dup_slice: null input"
sw_aborts adopt_null "sprout_str_adopt: null input"
sw_aborts register_arena "sprout_str_register: arena String"

# run_hdrcheck_case <name> <marker>: build tests/c_runtime/<name>.c and run it plain (prints
# <marker>) and as "stress" (prints <marker>-stress). The case includes sprout_runtime.c, so only
# the other TUs link, as in str_writers.c.
run_hdrcheck_case() {
  local name="$1" marker="$2" bin="$TMP_DIR/$1" stress mode want
  clang "$ROOT/tests/c_runtime/$name.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
    "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$bin"
  for stress in 0 1; do
    if [ "$stress" = 1 ]; then mode=stress; want="$marker-stress"; else mode=""; want="$marker"; fi
    # shellcheck disable=SC2086 # an empty mode must pass no argument
    "$bin" $mode > "$TMP_DIR/$name.out" 2> "$TMP_DIR/$name.err" || {
      echo "  $name failed (stress=$stress):" >&2
      cat "$TMP_DIR/$name.out" "$TMP_DIR/$name.err" >&2
      exit 1
    }
    test "$(cat "$TMP_DIR/$name.out")" = "$want" || {
      echo "  $name printed '$(cat "$TMP_DIR/$name.out")', want '$want' (stress=$stress)" >&2
      exit 1
    }
  done
}

echo "==> c runtime: string builders leave headered (HDRCHECK), also under GC stress"
run_hdrcheck_case str_strings str-strings

echo "==> c runtime: bytes and crypto values leave well-formed (HDRCHECK), also under GC stress"
run_hdrcheck_case bytes_crypto bytes-crypto

echo "==> c runtime: tcp, http, env, argv and proc values leave well-formed (HDRCHECK), also under GC stress"
run_hdrcheck_case io_edge_strings io-edge

echo "==> c runtime: json and regex values leave well-formed (HDRCHECK), also under GC stress"
run_hdrcheck_case json_regex_strings json-regex

echo "==> c runtime: analysis result builders leave well-formed (HDRCHECK), also under GC stress"
run_hdrcheck_case analysis_strings analysis

echo "==> c runtime: vectors, closures and tuples leave well-formed (HDRCHECK), also under GC stress"
run_hdrcheck_case container_words containers

echo "==> c runtime: the generational write barrier records an old object once; age saturates at 15"
# gen_barrier.c includes sprout_runtime.c to reach the static remembered set, so only the other TUs link.
GB="$TMP_DIR/gen_barrier"
clang "$ROOT/tests/c_runtime/gen_barrier.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$GB"
"$GB" > "$TMP_DIR/gen_barrier.out" 2> "$TMP_DIR/gen_barrier.err" || {
  echo "  gen_barrier failed:" >&2
  cat "$TMP_DIR/gen_barrier.out" "$TMP_DIR/gen_barrier.err" >&2
  exit 1
}
test "$(cat "$TMP_DIR/gen_barrier.out")" = "gen-barrier"

echo "==> c runtime: minor collections, and GENCHECK aborts on a store that skipped the barrier"
# gen_check.c includes sprout_runtime.c (like gen_barrier.c). The abort is the verifier's whole
# job, so it is checked by exit status AND message: a verifier that checks nothing fails here.
GC="$TMP_DIR/gen_check"
clang "$ROOT/tests/c_runtime/gen_check.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$GC"
if ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$GC" missing_barrier > "$TMP_DIR/gc_mb.out" 2> "$TMP_DIR/gc_mb.err"; then
  echo "  GENCHECK did not abort on an unbarriered old->young store" >&2
  exit 1
fi
grep -q "GENCHECK: a minor collection would free a reachable object" "$TMP_DIR/gc_mb.err" || {
  echo "  missing_barrier failed without the GENCHECK message:" >&2
  cat "$TMP_DIR/gc_mb.out" "$TMP_DIR/gc_mb.err" >&2
  exit 1
}
grep -q "owner: kind=REF .* field=0" "$TMP_DIR/gc_mb.err" || {
  echo "  GENCHECK did not name the owner and field:" >&2
  cat "$TMP_DIR/gc_mb.err" >&2
  exit 1
}
# A case that must abort: nonzero exit, and stderr matches the regex.
#   abort_check <case binary> <tag> <message regex> [<args for the binary>, default: the tag]
# The output goes to $TMP_DIR/<binary name>_<tag>.{out,err}; ABORT_NOTE=<text> replaces the
# "did not abort" line.
abort_check() {
  local bin="$1" tag="$2" want="$3"
  shift 3
  local args=("$@")
  [[ ${#args[@]} -eq 0 ]] && args=("$tag")
  local label out err
  label="$(basename "$bin")"
  out="$TMP_DIR/${label}_$tag.out"
  err="$TMP_DIR/${label}_$tag.err"
  if ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$bin" "${args[@]}" > "$out" 2> "$err"; then
    echo "  ${ABORT_NOTE:-$label '$tag' did not abort}" >&2
    exit 1
  fi
  grep -q "$want" "$err" || {
    echo "  $label '$tag' failed without the message '$want':" >&2
    cat "$out" "$err" >&2
    exit 1
  }
}
ABORT_NOTE="a bad SPROUT_GC_MAJOR_EVERY did not abort with the mode on" \
  abort_check "$GC" bad_every_on "SPROUT_GC_MAJOR_EVERY: expected non-negative integer"
# The bad value must fail at startup, not inside the atexit collection after the program ran.
ABORT_NOTE="a bad SPROUT_GC_MAJOR_EVERY did not abort with the mode on (no collection before exit)" \
  abort_check "$GC" bad_every_late "SPROUT_GC_MAJOR_EVERY: expected non-negative integer"
if grep -q "after-alloc" "$TMP_DIR/gen_check_bad_every_late.out"; then
  echo "  a bad SPROUT_GC_MAJOR_EVERY was reported only at exit, after the program ran" >&2
  exit 1
fi
ABORT_NOTE="a bad SPROUT_GC_MINOR did not abort at startup" \
  abort_check "$GC" bad_minor "SPROUT_GC_MINOR: expected 0 or 1"
for sel in barrier minor_keeps_old major_every promoted_rule no_check bad_every_off default_on empty_on; do
  ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$GC" "$sel" > "$TMP_DIR/gc_$sel.out" 2> "$TMP_DIR/gc_$sel.err" || {
    echo "  gen_check '$sel' failed:" >&2
    cat "$TMP_DIR/gc_$sel.out" "$TMP_DIR/gc_$sel.err" >&2
    exit 1
  }
  test "$(cat "$TMP_DIR/gc_$sel.out")" = "gen-check-$sel"
done

echo "==> c runtime: effect-handler frames and the per-task handler list (docs/effect-handlers-v0.md §8)"
# effect_frames.c includes sprout_runtime.c (like gen_check.c). The trap cases are checked by exit
# status and message; the GC cases also run with HDRCHECK and GENCHECK on, which show the label and
# code-pointer words of a frame are tolerated and the write barrier is called.
EF="$TMP_DIR/effect_frames"
clang "$ROOT/tests/c_runtime/effect_frames.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$EF"
abort_check "$EF" lookup_none "unhandled effect Test.B"
abort_check "$EF" lookup_empty "unhandled effect Test.C"
abort_check "$EF" lookup_address "unhandled effect Test.A"
abort_check "$EF" pop_not_head "Test.A"
abort_check "$EF" pop_empty "Test.C"
abort_check "$EF" unmask_none "handler unmask: no handler is masked"
for sel in order lookup mask unmask_clears gc old_mask old_push; do
  for checks in "" "SPROUT_GC_HDRCHECK=1" "SPROUT_GC_GENCHECK=1" "SPROUT_GC_HDRCHECK=1 SPROUT_GC_GENCHECK=1"; do
    # shellcheck disable=SC2086
    env $checks ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$EF" "$sel" > "$TMP_DIR/ef_$sel.out" 2> "$TMP_DIR/ef_$sel.err" || {
      echo "  effect_frames '$sel' ($checks) failed:" >&2
      cat "$TMP_DIR/ef_$sel.out" "$TMP_DIR/ef_$sel.err" >&2
      exit 1
    }
    test "$(cat "$TMP_DIR/ef_$sel.out")" = "effect-frames-$sel"
  done
done

echo "==> c runtime: GENCHECK, SPROUT_FL_VERIFY, HDRCHECK and SPROUT_GC_LINEAGE pass on a real heap, walk holes by slotmap, keep lineage corpses, and abort on each corrupted map, count, buffer list, cursor, tail list, header and corpse"
# holes_check.c includes sprout_runtime.c (like gen_check.c). Each corrupting case must abort
# with its own message: a check that tests nothing fails here.
HC="$TMP_DIR/holes_check"
clang "$ROOT/tests/c_runtime/holes_check.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$HC"
FLV="FL_VERIFY cycle=[0-9]* holes: "
HDR="HDRCHECK: holes walk: "
GCK="GENCHECK: "
abort_check "$HC" bad_slotmap_outside_occ "${GCK}slotmap bit outside occ"
abort_check "$HC" bad_youngmap_outside_occ "${GCK}youngmap bit outside occ"
abort_check "$HC" bad_extent_outside_occ "${GCK}live extent outside occ"
abort_check "$HC" bad_oldocc_extra "${GCK}oldocc differs from the old objects' extents"
abort_check "$HC" bad_oldocc_missing "${GCK}oldocc differs from the old objects' extents"
abort_check "$HC" bad_markocc "${GCK}markocc not zero between collections"
abort_check "$HC" bad_color_young "${GCK}colour set on a young object"
abort_check "$HC" bad_color_old "${GCK}colour clear on an object in oldocc"
abort_check "$HC" bad_buf_missing "${GCK}buffer owner missing from its list"
abort_check "$HC" bad_buf_twice "${GCK}buffer owner listed twice"
abort_check "$HC" bad_buf_young_on_old "${GCK}young buffer owner on the old list"
abort_check "$HC" bad_fl_cursor_backward "${FLV}cursor moved backward"
abort_check "$HC" bad_fl_tail_twice "${FLV}tail listed twice"
abort_check "$HC" bad_fl_tail_not_in_occ "${FLV}listed tail is not in occ"
abort_check "$HC" bad_fl_tail_slotmap "${FLV}listed tail has a slotmap bit"
abort_check "$HC" bad_fl_tail_oldocc "${FLV}listed tail has an oldocc bit"
abort_check "$HC" bad_fl_tail_take_unlisted "${FLV}tail taken but not listed"
abort_check "$HC" bad_fl_alloc_in_occ "${FLV}allocation over granules already in occ"
abort_check "$HC" bad_fl_tails_at_sweep "${FLV}tail list not empty when the sweep starts"
abort_check "$HC" bad_fl_cursor_not_reset "${FLV}cursor not reset after a collection"
abort_check "$HC" bad_hdr_too_long "${HDR}header too long"
abort_check "$HC" bad_hdr_too_short "${HDR}header too short"
abort_check "$HC" bad_hdr_free "${HDR}unknown header kind"
abort_check "$HC" bad_bit13_before_major "${GCK}remembered bit set before a major"
abort_check "$HC" bad_corpse_not_in_oldocc "${GCK}corpse outside oldocc"
abort_check "$HC" bad_corpse_count "${GCK}poison count"
abort_check "$HC" bad_poison_no_lineage "${GCK}poison header"
abort_check "$HC" bad_total_class "${GCK}old buffer carry, scanned"
abort_check "$HC" bad_total_corpse_as_scanned "${GCK}live scanned bytes"
abort_check "$HC" bad_total_large_class "${GCK}live scanned bytes"
abort_check "$HC" bad_total_old_carry "${GCK}old buffer carry, scanned"
abort_check "$HC" bad_total_old_gran "${GCK}old granule count"
abort_check "$HC" bad_total_old_part "${GCK}old part, unscanned"
for sel in positive positive_verify scribble scribble_verify scribble_hdrcheck tail_retained counter_charges \
           positive_lineage scribble_lineage lineage_corpses tail_release_trace large_free_trace \
           hole_find_ref hole_fit_edges; do
  ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$HC" "$sel" > "$TMP_DIR/hc_$sel.out" 2> "$TMP_DIR/hc_$sel.err" || {
    echo "  holes_check '$sel' failed:" >&2
    cat "$TMP_DIR/hc_$sel.out" "$TMP_DIR/hc_$sel.err" >&2
    exit 1
  }
  test "$(cat "$TMP_DIR/hc_$sel.out")" = "holes-check-$sel"
done

echo "==> c runtime: the inline allocation fast path is taken and verified, places exactly as the slow path does, every hook mode still sees each allocation, and sprout_alloc_obj aborts on a bad arity"
# alloc_fast_path.c includes sprout_runtime.c (like holes_check.c), built with
# SPROUT_C_TEST_ALLOC_COUNTERS so it can count fast-path allocations.
AF="$TMP_DIR/alloc_fast_path"
clang "$ROOT/tests/c_runtime/alloc_fast_path.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$AF"
abort_check "$AF" bad_obj_arity_256 "sprout_alloc_obj: arity 256 out of 0..255 range"
abort_check "$AF" bad_obj_arity_neg "sprout_alloc_obj: arity -1 out of 0..255 range"
abort_check "$AF" bad_closure_size_neg "sprout_alloc_closure: size must be >= 0"
abort_check "$AF" bad_closure_arity_neg "sprout_alloc_closure: arity must be >= 0"
abort_check "$AF" bad_closure_arity_big "sprout_alloc_closure: arity exceeds the header's arity field"
for sel in fast_taken placement_minor placement_major hooks_lineage hooks_stress hooks_debug_alloc collect_due_obj collect_due_closure; do
  ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$AF" "$sel" > "$TMP_DIR/af_$sel.out" 2> "$TMP_DIR/af_$sel.err" || {
    echo "  alloc_fast_path '$sel' failed:" >&2
    cat "$TMP_DIR/af_$sel.out" "$TMP_DIR/af_$sel.err" >&2
    exit 1
  }
  test "$(cat "$TMP_DIR/af_$sel.out")" = "alloc-fast-path-$sel"
done

echo "==> c runtime: a sweep releases its freed regions in one pass (table work bounded by the table, not by regions freed times table size)"
# region_release.c includes sprout_runtime.c (like alloc_fast_path.c), built with
# SPROUT_C_TEST_ALLOC_COUNTERS so it can count table entries moved and chunk-map reindexes.
RR="$TMP_DIR/region_release"
clang "$ROOT/tests/c_runtime/region_release.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$RR"
for sel in release_plain release_verified; do
  ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$RR" "$sel" > "$TMP_DIR/rr_$sel.out" 2> "$TMP_DIR/rr_$sel.err" || {
    echo "  region_release '$sel' failed:" >&2
    cat "$TMP_DIR/rr_$sel.out" "$TMP_DIR/rr_$sel.err" >&2
    exit 1
  }
  test "$(cat "$TMP_DIR/rr_$sel.out")" = "region-release-$sel"
done

echo "==> c runtime: a Builder allocated into a reused slot has no chunk table until set_chunks"
BS="$TMP_DIR/builder_slot_zeroed"
clang "$ROOT/tests/c_runtime/builder_slot_zeroed.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$BS"
ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$BS" zeroed_on_reuse > "$TMP_DIR/bs.out" 2> "$TMP_DIR/bs.err" || {
  echo "  builder_slot_zeroed failed:" >&2
  cat "$TMP_DIR/bs.out" "$TMP_DIR/bs.err" >&2
  exit 1
}
test "$(cat "$TMP_DIR/bs.out")" = "builder-slot-zeroed-zeroed_on_reuse"

echo "==> c runtime: promotion age, the remembered rule and the nursery rule, and GENCHECK aborts on an unremembered old->young edge"
# promote_age.c includes sprout_runtime.c (like gen_check.c). The corrupting cases, the retired
# switches and the bad share values must abort with their message: a check that tests nothing
# fails here.
PA="$TMP_DIR/promote_age"
clang "$ROOT/tests/c_runtime/promote_age.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$PA"
abort_check "$PA" unremembered_edge "GENCHECK: old→young edge not remembered" bad_unremembered_edge
grep -q "owner: kind=REF .* field=0" "$TMP_DIR/promote_age_unremembered_edge.err" || {
  echo "  promote_age: the check did not name the owner and field:" >&2
  cat "$TMP_DIR/promote_age_unremembered_edge.err" >&2
  exit 1
}
abort_check "$PA" stray_bit13 "GENCHECK: remembered bits differ from the remembered set" bad_stray_bit13
# A retired switch exits 1 at startup with a removal message, at any value and with minors off too.
abort_check "$PA" retired_age "SPROUT_GC_PROMOTE_AGE was removed: promotion age is fixed at 3" bad_env SPROUT_GC_PROMOTE_AGE 2
abort_check "$PA" retired_nursery "SPROUT_GC_NURSERY was removed: .*SPROUT_GC_NURSERY_SHARE" bad_env SPROUT_GC_NURSERY 1
abort_check "$PA" retired_survive "SPROUT_GC_NURSERY_SURVIVE was removed: the survivor floor is fixed at 2" bad_env SPROUT_GC_NURSERY_SURVIVE 4
abort_check "$PA" retired_minors_off "SPROUT_GC_PROMOTE_AGE was removed" bad_env SPROUT_GC_MINOR 0 SPROUT_GC_PROMOTE_AGE 2
abort_check "$PA" retired_holes_0 "SPROUT_GC_HOLES was removed: the occupancy-map collector is the only one" bad_env SPROUT_GC_HOLES 0
abort_check "$PA" retired_holes_1 "SPROUT_GC_HOLES was removed: the occupancy-map collector is the only one" bad_env SPROUT_GC_HOLES 1
abort_check "$PA" retired_region_lists "SPROUT_GC_REGION_LISTS was removed: the occupancy-map collector is the only one" bad_env SPROUT_GC_REGION_LISTS 1
SHARE_MSG="SPROUT_GC_NURSERY_SHARE: expected a number in (0, 4]"
abort_check "$PA" bad_share_abc "$SHARE_MSG" bad_env SPROUT_GC_NURSERY_SHARE abc
abort_check "$PA" bad_share_0 "$SHARE_MSG" bad_env SPROUT_GC_NURSERY_SHARE 0
abort_check "$PA" bad_share_5 "$SHARE_MSG" bad_env SPROUT_GC_NURSERY_SHARE 5
# The size variables need a unit and the weight lies in [0, 1] (docs/gc-byte-trigger-v0.md §4.5).
abort_check "$PA" bare_threshold "SPROUT_GC_THRESHOLD=4096: needs a unit (B, KiB, MiB, GiB), e.g. 4MiB; 0 or off collects only at exit" bad_env SPROUT_GC_THRESHOLD 4096
abort_check "$PA" bad_threshold_unit "SPROUT_GC_THRESHOLD=4MB: expected a positive size with a unit" bad_env SPROUT_GC_THRESHOLD 4MB
abort_check "$PA" bare_cap "SPROUT_GC_ADAPT_CAP=4096: needs a unit (B, KiB, MiB, GiB), e.g. 4MiB; 0 means no cap" bad_env SPROUT_GC_ADAPT_CAP 4096
abort_check "$PA" bad_weight_2 "SPROUT_GC_UNSCANNED_WEIGHT=2: must be between 0 and 1" bad_env SPROUT_GC_UNSCANNED_WEIGHT 2
abort_check "$PA" bad_weight_neg "SPROUT_GC_UNSCANNED_WEIGHT=-0.5: must be between 0 and 1" bad_env SPROUT_GC_UNSCANNED_WEIGHT -0.5
for sel in age2 age3 age_large remember holes_remember_old_child major_rule bad_major good_major defaults nursery_sizing nursery_share_half nursery_small_heap nursery_min_binds nursery_pinned nursery_floor_before_major nursery_floor_binds nursery_survive nursery_survive_major nursery_survive_off minors_off share_read share_ignored_minors_off holes_census holes_census_minors_off census_large; do
  ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$PA" "$sel" > "$TMP_DIR/pa_$sel.out" 2> "$TMP_DIR/pa_$sel.err" || {
    echo "  promote_age '$sel' failed:" >&2
    cat "$TMP_DIR/pa_$sel.out" "$TMP_DIR/pa_$sel.err" >&2
    exit 1
  }
  test "$(cat "$TMP_DIR/pa_$sel.out")" = "promote-age-$sel"
done
# The cycle line carries a census only at a major: 2 of holes_census's 4 collections and
# the atexit one, and all 5 of the minors-off run's and the atexit one.
for want in holes_census:3 holes_census_minors_off:6; do
  got=$(grep -c "types: " "$TMP_DIR/pa_${want%%:*}.err" || true)
  test "$got" = "${want##*:}" || {
    echo "  promote_age '${want%%:*}': $got census lines, expected ${want##*:}" >&2
    exit 1
  }
done

echo "==> c runtime: NOSCAN vectors are not scanned, keep the bit through set/append/concat/push, and skip the barrier"
# vec_noscan.c includes sprout_runtime.c (like gen_check.c). Each case is its own process.
VN="$TMP_DIR/vec_noscan"
clang "$ROOT/tests/c_runtime/vec_noscan.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$VN"
for sel in retention inherit empty_set push_out barrier_noscan barrier_scan; do
  ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$VN" "$sel" > "$TMP_DIR/vn_$sel.out" 2> "$TMP_DIR/vn_$sel.err" || {
    echo "  vec_noscan '$sel' failed:" >&2
    cat "$TMP_DIR/vn_$sel.out" "$TMP_DIR/vn_$sel.err" >&2
    exit 1
  }
  test "$(cat "$TMP_DIR/vn_$sel.out")" = "vec-noscan-$sel"
done

echo "==> c runtime: bytes_alloc_zeroed fails for n < 0, returns a fresh owner for n = 0, charges its bytes"
# bytes_alloc_zeroed.c includes sprout_runtime.c. Each case is its own process.
BZ="$TMP_DIR/bytes_alloc_zeroed"
clang "$ROOT/tests/c_runtime/bytes_alloc_zeroed.c" "$ROOT/runtime/sprout_scheduler.c" "$ROOT/runtime/sprout_poll.c" \
  "${CLANG_EXTRA[@]}" -O0 -g ${SAN[@]+"${SAN[@]}"} -o "$BZ"
for sel in empty charged zeroed layout; do
  ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$BZ" "$sel" > "$TMP_DIR/bz_$sel.out" 2> "$TMP_DIR/bz_$sel.err" || {
    echo "  bytes_alloc_zeroed '$sel' failed:" >&2
    cat "$TMP_DIR/bz_$sel.out" "$TMP_DIR/bz_$sel.err" >&2
    exit 1
  }
  test "$(cat "$TMP_DIR/bz_$sel.out")" = "bytes-alloc-zeroed-$sel"
done
if ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}" "$BZ" negative > "$TMP_DIR/bz_neg.out" 2> "$TMP_DIR/bz_neg.err"; then
  echo "  bytes_alloc_zeroed(-1) returned instead of failing" >&2
  exit 1
fi
grep -q "runtime error: bytes_alloc_zeroed" "$TMP_DIR/bz_neg.err" || {
  echo "  bytes_alloc_zeroed(-1) failed with the wrong message:" >&2
  cat "$TMP_DIR/bz_neg.err" >&2
  exit 1
}

run_listeners

if [[ "${SPROUT_C_RUNTIME_SANITIZE:-}" == 1 ]]; then
  echo "==> c runtime: the sanitizer is live (a headerless String read by str_eq is reported)"
  # Positive control. Unsanitized, asan_control exits 0, so only a live ASan can fail it. Without
  # this case a build that dropped the flags would pass every other case here.
  compile asan_control.c "$TMP_DIR/asan_control" -O0 -g
  if "$TMP_DIR/asan_control" > "$TMP_DIR/asan_control.out" 2> "$TMP_DIR/asan_control.err"; then
    echo "  asan_control exited 0: the sanitizer did not report a headerless String" >&2
    exit 1
  fi
  grep -q "heap-buffer-overflow" "$TMP_DIR/asan_control.err" && grep -Eq "sprout_hdr_of|str_eq" "$TMP_DIR/asan_control.err" || {
    echo "  asan_control failed without the expected ASan report:" >&2
    cat "$TMP_DIR/asan_control.err" >&2
    exit 1
  }
fi

echo "==> c runtime tests passed"
