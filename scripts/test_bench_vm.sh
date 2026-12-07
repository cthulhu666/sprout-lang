#!/usr/bin/env bash
# Exercise scripts/bench_vm.sh against a stub `gcloud` (no network, no real cloud calls), and the
# parsing helpers of scripts/bench_vm_remote.sh against hand-made `time -v` / alloc-counter text.
# The property under test: the VM is deleted on every exit path, and only ever by its exact name.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/bench_vm.sh"
REMOTE="$ROOT/scripts/bench_vm_remote.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/sprout_bench_vm_test_XXXXXX")"
mkdir -p "$T/bin" "$T/out"

cleanup() {
  if [ -f "$T/sleep.pid" ]; then kill "$(cat "$T/sleep.pid")" 2>/dev/null || true; fi
  rm -rf "$T"
}
trap cleanup EXIT

FAILS=0
ok() { echo "ok - $1"; }
fail() { echo "FAIL - $1"; FAILS=$((FAILS + 1)); }
check() { # check <name> <command...>: ok when the command succeeds
  local name="$1"; shift
  local out
  if out="$("$@" 2>&1)"; then ok "$name"; else fail "$name"; [ -z "$out" ] || echo "$out" | sed 's/^/    /'; fi
}

# ── stub gcloud ──────────────────────────────────────────────────────────────
cat > "$T/bin/gcloud" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
kind=""
case "$*" in
  "compute instances create "*) kind=create ;;
  "compute instances delete "*) kind=delete ;;
  "compute instances list "*) kind=list ;;
  "compute ssh "*) case "$*" in *bench_vm_remote.sh*) kind=run ;; *) kind=ssh ;; esac ;;
  "compute scp "*) case "$*" in *:results.txt*|*:gc_out.tgz*|*:diffs.tgz*) kind=scp_back ;; *) kind=scp ;; esac ;;
esac
[ "${STUB_FAIL_AT:-}" = "$kind" ] && exit 1
if [ "$kind" = create ] && [ "${STUB_SLEEP_AT:-}" = create ]; then
  sleep 3
  echo create-done >> "$STUB_LOG"
fi
if [ "$kind" = scp ]; then
  # Record what the base tarball holds, for the archive-contents checks.
  for a in "$@"; do
    case "$a" in *base.tar|*tree.tar) tar -tf "$a" > "$STUB_LOG.tar" 2>/dev/null ;; esac
  done
fi
if [ "$kind" = run ] && [ "${STUB_SLEEP_AT:-}" = run ]; then
  echo $$ > "$STUB_DIR/sleep.pid"
  exec sleep 30
fi
if [ "$kind" = list ] && [ "${STUB_LEFTOVER:-}" = 1 ]; then
  for a in "$@"; do
    case "$a" in --filter=name=*) echo "${a#--filter=name=}" ;; esac
  done
fi
if [ "$kind" = scp_back ]; then
  # The destination is the positional argument after the remote source.
  take=0
  for a in "$@"; do
    if [ "$take" = 1 ]; then
      case "$*" in
        *:gc_out.tgz*)
          # The remote pack: a results.tsv in the shape ab.sh writes.
          mkdir -p "$STUB_DIR/pack" && printf '%b' "$STUB_TSV" > "$STUB_DIR/pack/results.tsv"
          echo "fake env" > "$STUB_DIR/pack/env.txt"
          tar -C "$STUB_DIR/pack" -czf "$a" . ;;
        *:diffs.tgz*)
          # The remote pack of the output and IR diffs.
          mkdir -p "$STUB_DIR/dpack" && echo "fake diff" > "$STUB_DIR/dpack/nqueens_sep.diff"
          tar -C "$STUB_DIR/dpack" -czf "$a" . ;;
        *) echo "fake results" > "$a" ;;
      esac
      break
    fi
    case "$a" in *:results.txt|*:gc_out.tgz|*:diffs.tgz) take=1 ;; esac
  done
fi
exit 0
STUB
chmod +x "$T/bin/gcloud"

# What the stub's `scp` of gc_out.tgz delivers as results.tsv (ab.sh's columns; printf %b escapes).
GC_TSV='workload\tsetting\tminor\tmajor_every\trun\tload\treal\tuser\tsys\tmax_rss_kb\tcycles\tminors\tmajors\tgc_us_total\tgc_us_steady_p50\tgc_us_steady_p90\tmarked_total\tstdout_hash\texit\tarm\n'
GC_TSV="${GC_TSV}nqueens\tarms\t0\t-\t1\t4.64\t1.44\t1.19\t0.05\t5584\t8279\t0\t8279\t354982\t41\t45\t496000\t3954a763e692\t0\t\n"
GC_TSV="${GC_TSV}nqueens\tarms\t1\t-\t1\t4.64\t1.18\t1.11\t0.04\t5392\t8319\t7855\t464\t236930\t25\t40\t323843\t3954a763e692\t0\tK2\n"

# run_case <case-name> [VAR=value | -VAR]...
# Runs bench_vm.sh HEAD HEAD with the stub first on PATH; `-VAR` unsets VAR.
# Sets CASE_RC, CASE_LOG, CASE_ERR, CASE_OUT.
run_case() {
  local name="$1"; shift
  CASE_LOG="$T/$name.log"; CASE_ERR="$T/$name.err"; CASE_OUT="$T/$name.out"
  : > "$CASE_LOG"
  (
    export PATH="$T/bin:$PATH" STUB_LOG="$CASE_LOG" STUB_DIR="$T" STUB_TSV="$GC_TSV"
    export BENCH_PROJECT=test-project BENCH_ACCOUNT=tester@example.invalid BENCH_ZONE=test-zone-a
    export BENCH_SSH_RETRY_SLEEP=0 BENCH_OUT_DIR="$T/out" BENCH_VM_CONFIG="$T/no-such-config.env"
    unset STUB_FAIL_AT STUB_SLEEP_AT STUB_LEFTOVER BENCH_MACHINE BENCH_TTL BENCH_ROUNDS
    for kv in "$@"; do
      # shellcheck disable=SC2163
      case "$kv" in
        -*) unset "${kv#-}" ;;
        *) export "$kv" ;;
      esac
    done
    bash "$SCRIPT" "${CASE_REFS[@]}" > "$CASE_OUT" 2> "$CASE_ERR"
  )
  CASE_RC=$?
}
CASE_REFS=(HEAD HEAD)

calls() { grep -c . "$CASE_LOG"; }
calls_of() { grep -c "^compute $1 " "$CASE_LOG"; }
created_name() { grep '^compute instances create ' "$CASE_LOG" | head -1 | awk '{print $4}'; }

# Every delete names exactly the instance this run created, with no other positional argument;
# nothing lists or deletes by label.
deletes_only_own_name() {
  local n; n="$(created_name)"
  [ -n "$n" ] || return 1
  local line tok count
  while IFS= read -r line; do
    count=0
    for tok in $line; do
      case "$tok" in --*) ;; *) count=$((count + 1)) ;; esac
    done
    [ "$count" -eq 4 ] || return 1
    [ "$(echo "$line" | awk '{print $4}')" = "$n" ] || return 1
  done < <(grep '^compute instances delete ' "$CASE_LOG")
  ! grep -q 'labels\.' "$CASE_LOG"
}
deleted_own_name() { # exactly one delete of the created name
  local n; n="$(created_name)"
  [ -n "$n" ] && [ "$(grep -c "^compute instances delete $n " "$CASE_LOG")" -eq 1 ] \
    && [ "$(calls_of 'instances delete')" -eq 1 ]
}
every_call_scoped() {
  [ "$(calls)" -gt 0 ] \
    && [ -z "$(grep -v -e '--project=test-project' "$CASE_LOG")" ] \
    && [ -z "$(grep -v -e '--account=tester@example.invalid' "$CASE_LOG")" ]
}

# ── 1. all three vars missing ────────────────────────────────────────────────
run_case missing -BENCH_PROJECT -BENCH_ACCOUNT -BENCH_ZONE
{ [ "$CASE_RC" -eq 2 ] && [ "$(calls)" -eq 0 ] \
  && grep -q 'BENCH_PROJECT' "$CASE_ERR" && grep -q 'BENCH_ACCOUNT' "$CASE_ERR" \
  && grep -q 'BENCH_ZONE' "$CASE_ERR" && grep -q 'no-such-config.env' "$CASE_ERR"; } \
  && ok "missing config: exit 2, no gcloud call, names vars and path" \
  || fail "missing config: exit 2, no gcloud call, names vars and path (rc=$CASE_RC)"

# ── 2. vars from a config file only ──────────────────────────────────────────
cat > "$T/file.env" <<'EOF'
BENCH_PROJECT=file-project
BENCH_ACCOUNT=filer@example.invalid
BENCH_ZONE=file-zone-a
EOF
run_case fileonly -BENCH_PROJECT -BENCH_ACCOUNT -BENCH_ZONE "BENCH_VM_CONFIG=$T/file.env"
{ [ "$CASE_RC" -eq 0 ] && grep -q '^compute instances create ' "$CASE_LOG" \
  && grep -q -e '--project=file-project' "$CASE_LOG" \
  && grep -q -e '--account=filer@example.invalid' "$CASE_LOG" \
  && grep -q -e '--zone=file-zone-a' "$CASE_LOG"; } \
  && ok "config file supplies the three vars" \
  || fail "config file supplies the three vars (rc=$CASE_RC)"

# ── 3. env overrides the file ────────────────────────────────────────────────
run_case envwins -BENCH_ACCOUNT -BENCH_ZONE BENCH_PROJECT=env-project "BENCH_VM_CONFIG=$T/file.env"
{ [ "$CASE_RC" -eq 0 ] && grep -q -e '--project=env-project' "$CASE_LOG" \
  && ! grep -q -e '--project=file-project' "$CASE_LOG" \
  && grep -q -e '--account=filer@example.invalid' "$CASE_LOG"; } \
  && ok "env value wins over config file" \
  || fail "env value wins over config file (rc=$CASE_RC)"

# ── 4. happy path ────────────────────────────────────────────────────────────
run_case happy
NAME="$(created_name)"
HEAD_SHA="$(git -C "$ROOT" rev-parse --verify 'HEAD^{commit}')"
create_line="$(grep '^compute instances create ' "$CASE_LOG" | head -1)"
has() { case "$create_line" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
[ "$CASE_RC" -eq 0 ] && ok "happy: exit 0" || fail "happy: exit 0 (rc=$CASE_RC)"
{ has --max-run-duration= && has --instance-termination-action=DELETE \
  && has --labels=purpose=sprout-bench && has --metadata=block-project-ssh-keys=true \
  && has --no-service-account && has --no-scopes && has --machine-type=c4a-standard-2 \
  && has --zone=test-zone-a; } \
  && ok "happy: create carries the safety flags" || fail "happy: create carries the safety flags"
check "happy: exactly one delete, of the created name" deleted_own_name
check "happy: delete names nothing else, no label filter" deletes_only_own_name
check "happy: every call carries --project and --account" every_call_scoped
check "happy: delete is zoned" grep -q '^compute instances delete .* --zone=test-zone-a' "$CASE_LOG"
check "happy: no call mentions config" bash -c '[ -s "$1" ] && ! grep -qw config "$1"' _ "$CASE_LOG"
check "happy: name shape" bash -c '[[ "$1" =~ ^sprout-bench-[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$ ]] && [ ${#1} -le 63 ]' _ "$NAME"
check "happy: results land under the out dir" test -s "$T/out/$NAME/results.txt"
check "happy: results printed" grep -q 'fake results' "$CASE_OUT"
check "happy: run call has rounds and both SHAs" \
  grep -q "BENCH_ROUNDS=9 bash bench_vm_remote.sh base.tar head.tar $HEAD_SHA $HEAD_SHA" "$CASE_LOG"
check "happy: leftover check ran" grep -q '^compute instances list .*--filter=name='"$NAME" "$CASE_LOG"
check "happy: default ttl scales with rounds (38m for 9)" has --max-run-duration=38m
check "happy: tarball holds seed, runtime, stdlib and the clang check" \
  bash -c 'for p in bootstrap/compile_driver.ll runtime/ stdlib/ scripts/check_clang_cpr.sh; do grep -qx "$p" "$1" || exit 1; done' _ "$CASE_LOG.tar"
check "happy: tarball has no docs/ entry" bash -c '[ -s "$1" ] && ! grep -q "^docs/" "$1"' _ "$CASE_LOG.tar"

# ── TTL, rounds and config-file knobs ────────────────────────────────────────
run_case ttl15 BENCH_ROUNDS=15
create_line="$(grep '^compute instances create ' "$CASE_LOG" | head -1)"
{ [ "$CASE_RC" -eq 0 ] && has --max-run-duration=50m; } \
  && ok "ttl: 15 rounds gives 50m" || fail "ttl: 15 rounds gives 50m (rc=$CASE_RC)"
run_case ttlexplicit BENCH_ROUNDS=15 BENCH_TTL=70m
create_line="$(grep '^compute instances create ' "$CASE_LOG" | head -1)"
{ [ "$CASE_RC" -eq 0 ] && has --max-run-duration=70m; } \
  && ok "ttl: explicit BENCH_TTL wins" || fail "ttl: explicit BENCH_TTL wins (rc=$CASE_RC)"

for bad in 0 abc 1x -3; do
  run_case "rounds_bad_$bad" "BENCH_ROUNDS=$bad"
  { [ "$CASE_RC" -eq 2 ] && [ "$(calls)" -eq 0 ] && grep -q 'BENCH_ROUNDS' "$CASE_ERR"; } \
    && ok "BENCH_ROUNDS='$bad': exit 2, no gcloud call" \
    || fail "BENCH_ROUNDS='$bad': exit 2, no gcloud call (rc=$CASE_RC)"
done

cat > "$T/all.env" <<EOF
BENCH_PROJECT=file-project
BENCH_ACCOUNT=filer@example.invalid
BENCH_ZONE=file-zone-a
BENCH_OUT_DIR="$T/cfgout"
BENCH_TTL=7m
BENCH_ROUNDS=3
EOF
run_case cfgall -BENCH_PROJECT -BENCH_ACCOUNT -BENCH_ZONE -BENCH_OUT_DIR "BENCH_VM_CONFIG=$T/all.env"
NAME="$(created_name)"
create_line="$(grep '^compute instances create ' "$CASE_LOG" | head -1)"
{ [ "$CASE_RC" -eq 0 ] && [ -s "$T/cfgout/$NAME/results.txt" ] && [ ! -e "$T/out/$NAME" ] \
  && has --max-run-duration=7m && grep -q 'BENCH_ROUNDS=3 bash' "$CASE_LOG"; } \
  && ok "config file sets BENCH_OUT_DIR, BENCH_TTL and BENCH_ROUNDS" \
  || fail "config file sets BENCH_OUT_DIR, BENCH_TTL and BENCH_ROUNDS (rc=$CASE_RC)"
run_case cfgenv -BENCH_PROJECT -BENCH_ACCOUNT -BENCH_ZONE -BENCH_OUT_DIR BENCH_TTL=9m "BENCH_VM_CONFIG=$T/all.env"
create_line="$(grep '^compute instances create ' "$CASE_LOG" | head -1)"
{ [ "$CASE_RC" -eq 0 ] && has --max-run-duration=9m; } \
  && ok "env BENCH_TTL wins over config file" || fail "env BENCH_TTL wins over config file (rc=$CASE_RC)"

# ── 5-7. failures at create / ssh readiness / run ────────────────────────────
for at in create ssh run; do
  run_case "fail_$at" "STUB_FAIL_AT=$at"
  { [ "$CASE_RC" -ne 0 ] && deleted_own_name && deletes_only_own_name; } \
    && ok "fail at $at: nonzero exit, VM deleted by its own name" \
    || fail "fail at $at: nonzero exit, VM deleted by its own name (rc=$CASE_RC)"
done
run_case fail_scp STUB_FAIL_AT=scp
{ [ "$CASE_RC" -ne 0 ] && deleted_own_name && deletes_only_own_name; } \
  && ok "fail at scp: nonzero exit, VM deleted by its own name" \
  || fail "fail at scp: nonzero exit, VM deleted by its own name (rc=$CASE_RC)"
run_case fail_scp_back STUB_FAIL_AT=scp_back
{ [ "$CASE_RC" -ne 0 ] && deleted_own_name && deletes_only_own_name; } \
  && ok "fail at scp_back: nonzero exit, VM deleted by its own name" \
  || fail "fail at scp_back: nonzero exit, VM deleted by its own name (rc=$CASE_RC)"
run_case fail_list STUB_FAIL_AT=list
{ [ "$CASE_RC" -eq 1 ] && deleted_own_name && deletes_only_own_name \
  && grep -q 'could not confirm' "$CASE_ERR"; } \
  && ok "list fails after a good run: exit 1, warning on stderr" \
  || fail "list fails after a good run: exit 1, warning on stderr (rc=$CASE_RC)"

# ── 8. signals during the remote run, and during create ─────────────────────
# `set -m` gives the background job its default signal dispositions; without it a
# non-interactive shell starts async jobs with SIGINT ignored, which cannot be trapped.
create_done_before_delete() {
  local c d
  c="$(grep -n '^create-done$' "$CASE_LOG" | head -1 | cut -d: -f1)"
  d="$(grep -n '^compute instances delete ' "$CASE_LOG" | head -1 | cut -d: -f1)"
  [ -n "$c" ] && [ -n "$d" ] && [ "$c" -lt "$d" ]
}
signal_case() { # <sig> <expected-rc> [run|create]
  local sig="$1" want="$2" stage="${3:-run}"
  local name="signal_${sig}_${stage}${CASE_TAG:-}" marker=bench_vm_remote.sh
  [ "$stage" = create ] && marker='compute instances create'
  CASE_LOG="$T/$name.log"; CASE_ERR="$T/$name.err"; CASE_OUT="$T/$name.out"
  : > "$CASE_LOG"; rm -f "$T/sleep.pid"
  set -m
  (
    export PATH="$T/bin:$PATH" STUB_LOG="$CASE_LOG" STUB_DIR="$T" STUB_SLEEP_AT="$stage" STUB_TSV="$GC_TSV"
    export BENCH_PROJECT=test-project BENCH_ACCOUNT=tester@example.invalid BENCH_ZONE=test-zone-a
    export BENCH_SSH_RETRY_SLEEP=0 BENCH_OUT_DIR="$T/out" BENCH_VM_CONFIG="$T/no-such-config.env"
    exec bash "$SCRIPT" "${CASE_REFS[@]}" > "$CASE_OUT" 2> "$CASE_ERR"
  ) &
  local pid=$! i=0
  set +m
  while ! grep -q "$marker" "$CASE_LOG" && [ $i -lt 150 ]; do sleep 0.2; i=$((i + 1)); done
  sleep 0.3
  local t0=$SECONDS
  kill "-$sig" "$pid" 2>/dev/null
  wait "$pid"; CASE_RC=$?
  # The run stub sleeps 30s: cleanup must not wait for the running gcloud to finish.
  # The create stub sleeps 3s: cleanup must wait for it to finish, then delete.
  local took=$((SECONDS - t0))
  if [ -f "$T/sleep.pid" ]; then kill "$(cat "$T/sleep.pid")" 2>/dev/null || true; fi
  local extra=true
  if [ "$stage" = create ]; then
    extra='create_done_before_delete && grep -q "waiting for create to finish before deleting" "$CASE_ERR"'
  fi
  { [ "$CASE_RC" -eq "$want" ] && [ "$took" -lt 10 ] && deleted_own_name && deletes_only_own_name \
    && eval "$extra"; } \
    && ok "SIG$sig during $stage: exit $want, VM deleted" \
    || fail "SIG$sig during $stage: exit $want, VM deleted (rc=$CASE_RC)"
}
signal_case INT 130
signal_case TERM 143
signal_case INT 130 create

# ── 9. leftover VM ───────────────────────────────────────────────────────────
run_case leftover STUB_LEFTOVER=1
NAME="$(created_name)"
{ [ "$CASE_RC" -eq 1 ] && grep -q "$NAME" "$CASE_ERR" && deleted_own_name; } \
  && ok "leftover VM: exit 1, stderr names it" \
  || fail "leftover VM: exit 1, stderr names it (rc=$CASE_RC)"

# ── 11. bad ref ──────────────────────────────────────────────────────────────
CASE_REFS=(HEAD no-such-ref-xyz)
run_case badref
{ [ "$CASE_RC" -ne 0 ] && [ "$CASE_RC" -ne 127 ] && [ "$(calls)" -eq 0 ] \
  && grep -q 'no-such-ref-xyz' "$CASE_ERR"; } \
  && ok "bad ref: nonzero exit, zero gcloud calls" \
  || fail "bad ref: nonzero exit, zero gcloud calls (rc=$CASE_RC)"

# The repo's first commit predates the seed: a ref without a shipped path fails before any gcloud call.
ROOT_SHA="$(git -C "$ROOT" rev-list --max-parents=0 HEAD | tail -n1)"
if ! git -C "$ROOT" cat-file -e "$ROOT_SHA:bootstrap/compile_driver.ll" 2>/dev/null; then
  CASE_REFS=("$ROOT_SHA" HEAD)
  run_case missingpath
  { [ "$CASE_RC" -ne 0 ] && [ "$CASE_RC" -ne 127 ] && [ "$(calls)" -eq 0 ] \
    && grep -q 'bootstrap/compile_driver.ll' "$CASE_ERR"; } \
    && ok "ref lacking a shipped path: nonzero exit, names the path, zero gcloud calls" \
    || fail "ref lacking a shipped path: nonzero exit, names the path, zero gcloud calls (rc=$CASE_RC)"
fi
CASE_REFS=(HEAD HEAD)

# ── 10. across all cases: nothing deletes anything but its own run's name ────
bad=0; creates=0
for f in "$T"/*.log; do
  CASE_LOG="$f"
  grep -q '^compute instances create ' "$f" || { grep -q '^compute instances delete ' "$f" && bad=1; continue; }
  creates=$((creates + 1))
  deletes_only_own_name || bad=1
  grep -q '^compute instances list .*labels' "$f" && bad=1
done
[ "$bad" -eq 0 ] && [ "$creates" -ge 5 ] && ok "all cases: deletes name only the run's own instance, no label filters" \
  || fail "all cases: deletes name only the run's own instance, no label filters"

# ── 12. parsing helpers of the remote script ─────────────────────────────────
cat > "$T/time1.txt" <<'EOF'
	Command being timed: "./A --emit-ir base/stdlib base/stdlib/compiler/compile_driver.sprout"
	User time (seconds): 11.20
	System time (seconds): 0.80
	Percent of CPU this job got: 99%
	Elapsed (wall clock) time (h:mm:ss or m:ss): 0:12.34
	Maximum resident set size (kbytes): 2097152
	Exit status: 0
EOF
sed 's/0:12.34/1:02:03.50/; s/2097152/1048576/' "$T/time1.txt" > "$T/time2.txt"
cat > "$T/alloc.txt" <<'EOF'
some compiler diagnostic
[sprout alloc] sprout_obj=10 closure=2 vector=3 bytes=500 builder=0 arena_bytes=600 offarena_bytes=7 intern=8 intern_bytes=9 gc_swept=1 gc_cycles=2 gc_walked=3 closure_apply=4
EOF
sed 's/sprout_obj=10/sprout_obj=12/' "$T/alloc.txt" > "$T/alloc2.txt"
lib() { BENCH_REMOTE_LIB_ONLY=1 bash -c '. "$1"; shift; "$@"' _ "$REMOTE" "$@"; }
[ "$(lib time_wall_secs "$T/time1.txt")" = "12.34" ] && ok "parse: wall m:ss.cc" || fail "parse: wall m:ss.cc"
[ "$(lib time_wall_secs "$T/time2.txt")" = "3723.50" ] && ok "parse: wall h:mm:ss.cc" || fail "parse: wall h:mm:ss.cc"
[ "$(lib time_rss_kb "$T/time1.txt")" = "2097152" ] && ok "parse: max RSS" || fail "parse: max RSS"
[ "$(printf '3.0\n1.0\n2.0\n' | lib stat_median)" = "2.00" ] && ok "parse: median odd" || fail "parse: median odd"
[ "$(printf '4.0\n1.0\n2.0\n3.0\n' | lib stat_median)" = "2.50" ] && ok "parse: median even" || fail "parse: median even"
[ "$(printf '3.0\n1.0\n2.0\n' | lib stat_min)" = "1.00" ] && ok "parse: min" || fail "parse: min"
[ "$(printf '3.0\n1.0\n2.0\n' | lib stat_max)" = "3.00" ] && ok "parse: max" || fail "parse: max"
tbl="$(lib alloc_table "$T/alloc.txt" "$T/alloc2.txt")"
{ echo "$tbl" | grep -E '^sprout_obj +10 +12$' >/dev/null && echo "$tbl" | grep -E '^closure_apply +4 +4$' >/dev/null; } \
  && ok "parse: alloc counter table" || fail "parse: alloc counter table"
: > "$T/empty.txt"
tbl="$(lib alloc_table "$T/empty.txt" "$T/alloc2.txt")"
{ echo "$tbl" | grep -E '^sprout_obj +12$' >/dev/null && echo "$tbl" | grep -E '^closure_apply +4$' >/dev/null; } \
  && ok "parse: alloc table with an empty A file keeps B in column B" \
  || fail "parse: alloc table with an empty A file keeps B in column B"
tbl="$(lib alloc_table "$T/alloc.txt" "$T/empty.txt")"
echo "$tbl" | grep -E '^sprout_obj +10 *$' >/dev/null \
  && ok "parse: alloc table with an empty B file leaves column B blank" \
  || fail "parse: alloc table with an empty B file leaves column B blank"

# ── --gc mode ────────────────────────────────────────────────────────────────
GC_ARMS='s50:SPROUT_GC_NURSERY_SHARE=0.5,SPROUT_GC_MAJOR_EVERY=5;m0:SPROUT_GC_MINOR=0'
CASE_REFS=(--gc HEAD "$GC_ARMS" -n 3 -w selfcompile,mutvec_int)
run_case gc_happy
NAME="$(created_name)"
create_line="$(grep '^compute instances create ' "$CASE_LOG" | head -1)"
OUT="$T/out/$NAME"
{ [ "$CASE_RC" -eq 0 ] && has --max-run-duration=120m && has --instance-termination-action=DELETE \
  && has --no-service-account && has --no-scopes && has --labels=purpose=sprout-bench; } \
  && ok "gc happy: exit 0, safety flags, default ttl 120m" \
  || fail "gc happy: exit 0, safety flags, default ttl 120m (rc=$CASE_RC)"
check "gc happy: exactly one delete, of the created name" deleted_own_name
check "gc happy: delete names nothing else, no label filter" deletes_only_own_name
check "gc happy: every call carries --project and --account" every_call_scoped
check "gc happy: name shape" bash -c '[[ "$1" =~ ^sprout-bench-gc-[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$ ]]' _ "$NAME"
check "gc happy: run call quotes the arms for the remote shell, passes ab.sh args" \
  grep -qF "bash bench_vm_remote.sh --gc tree.tar $HEAD_SHA s50:SPROUT_GC_NURSERY_SHARE=0.5\\,SPROUT_GC_MAJOR_EVERY=5\\;m0:SPROUT_GC_MINOR=0 -n 3 -w selfcompile\\,mutvec_int" "$CASE_LOG"
check "gc happy: results.tsv copied back" test -s "$OUT/results.tsv"
check "gc happy: env.txt copied back" test -s "$OUT/env.txt"
check "gc happy: summary.md written from results.tsv" grep -q 'nqueens' "$OUT/summary.md"
check "gc happy: summary path printed" grep -qF "summary: $OUT/summary.md" "$CASE_OUT"
check "gc happy: fetches gc_out.tgz, not results.txt" bash -c \
  'grep -q ":gc_out.tgz" "$1" && ! grep -q ":results.txt" "$1"' _ "$CASE_LOG"
check "gc happy: leftover check ran" grep -q '^compute instances list .*--filter=name='"$NAME" "$CASE_LOG"
# The tarball: what ab.sh needs, and every workload source ab.sh names (so a new workload in ab.sh
# that this script does not ship fails here, not 20 minutes into a VM run).
tarlist="$CASE_LOG.tar"
check "gc happy: tarball holds seed, runtime, stdlib, link script, ab.sh, summarize.py, testsupport" \
  bash -c 'for p in bootstrap/compile_driver.ll runtime/ stdlib/ scripts/check_clang_cpr.sh scripts/link_whole_program.sh scripts/compile_native.sh bench/gc_minor/ab.sh bench/gc_minor/summarize.py testsupport/; do grep -qx "$p" "$1" || exit 1; done' _ "$tarlist"
check "gc happy: tarball holds the digit data the workload reads" \
  bash -c 'grep -qx examples/digit_recognizer/optdigits_train.txt "$1" && grep -qx examples/digit_recognizer/optdigits_test.txt "$1"' _ "$tarlist"
check "gc happy: tarball has no docs/ entry" bash -c '[ -s "$1" ] && ! grep -q "^docs/" "$1"' _ "$tarlist"
srcs="$(grep -o 'W_SRC=[a-z][^;]*' "$ROOT/bench/gc_minor/ab.sh" | cut -d= -f2 | sort -u)"
shipped_all() {
  local s
  [ -n "$srcs" ] || return 1
  for s in $srcs; do
    [ -f "$ROOT/$s" ] || { echo "ab.sh names $s, not in the repo" >&2; return 1; }
    grep -qx "$s" "$tarlist" || { echo "ab.sh names $s, the tarball lacks it" >&2; return 1; }
  done
}
check "gc happy: every W_SRC of ab.sh is shipped" shipped_all
check "gc happy: ab.sh knows no workload this script cannot build besides galaxy_client" bash -c '
  for w in $(grep -o "^ALL_WORKLOADS=\"[^\"]*" "$1" | cut -d\" -f2); do
    [ "$w" = galaxy_client ] && continue
    grep -q "^    $w)" "$1" || exit 1
  done' _ "$ROOT/bench/gc_minor/ab.sh"

# BENCH_TTL wins; no -w / no extra args is fine.
CASE_REFS=(--gc HEAD "m0:SPROUT_GC_MINOR=0")
run_case gc_ttl BENCH_TTL=45m
create_line="$(grep '^compute instances create ' "$CASE_LOG" | head -1)"
{ [ "$CASE_RC" -eq 0 ] && has --max-run-duration=45m \
  && grep -qF -e "--gc tree.tar $HEAD_SHA m0:SPROUT_GC_MINOR=0" "$CASE_LOG"; } \
  && ok "gc: explicit BENCH_TTL wins; no extra args" \
  || fail "gc: explicit BENCH_TTL wins; no extra args (rc=$CASE_RC)"

# Argument errors exit 2 before any gcloud call and name the problem.
gc_refused() { # gc_refused <case-name> <stderr-fragment> <args...>
  local n="$1" frag="$2"
  shift 2
  CASE_REFS=("$@")
  run_case "gc_bad_$n"
  { [ "$CASE_RC" -eq 2 ] && [ "$(calls)" -eq 0 ] && grep -qF -e "$frag" "$CASE_ERR"; } \
    && ok "gc refuses $n: exit 2, no gcloud call" \
    || fail "gc refuses $n: exit 2, no gcloud call (rc=$CASE_RC)"
}
gc_refused noarms usage --gc HEAD
gc_refused emptyarms "at least one arm" --gc HEAD ""
gc_refused armnocolon "bad arm" --gc HEAD "K2"
gc_refused badlabel "bad arm label" --gc HEAD "a b:X=1"
gc_refused galaxy "galaxy_client" --gc HEAD "K1:X=1" -w selfcompile,galaxy_client
gc_refused galaxyjoined "galaxy_client" --gc HEAD "K1:X=1" -wgalaxy_client
gc_refused dashA "not with -a" --gc HEAD "K1:X=1" -a "K2:Y=1"
gc_refused dashO "-o is fixed" --gc HEAD "K1:X=1" -o /tmp/x
gc_refused dashB "-B is fixed" --gc HEAD "K1:X=1" -B
gc_refused badn "-n must be" --gc HEAD "K1:X=1" -n 0
gc_refused badoption "unknown ab.sh option" --gc HEAD "K1:X=1" -z
gc_refused strayarg "unexpected ab.sh argument" --gc HEAD "K1:X=1" -n 2 stray
gc_refused badref "no-such-ref-xyz" --gc no-such-ref-xyz "K1:X=1"
gc_refused badsetting "bad -s 'sometimes'" --gc HEAD "K1:X=1" -s sometimes
gc_refused badworkload "unknown workload 'nosuch'" --gc HEAD "K1:X=1" -w nqueens,nosuch
# -s and -w values that ab.sh accepts still run.
CASE_REFS=(--gc HEAD "K1:X=1" -s default -w nqueens,mutvec_int)
run_case gc_valid_sw
{ [ "$CASE_RC" -eq 0 ] && [ "$(calls_of 'instances create')" -eq 1 ]; } \
  && ok "gc accepts -s default -w nqueens,mutvec_int" \
  || fail "gc accepts -s default -w nqueens,mutvec_int (rc=$CASE_RC)"

# galaxy_client is not named: the default workload set reaches the VM, where ab.sh drops it
# (UNSUNS and CATALOG point nowhere). The remote script sets both.
check "gc: remote script points UNSUNS and CATALOG nowhere so ab.sh drops galaxy_client" \
  grep -q 'UNSUNS=/nonexistent CATALOG=/nonexistent bash bench/gc_minor/ab.sh' "$REMOTE"

# The VM is deleted on every exit path of the gc mode, by its own name.
CASE_REFS=(--gc HEAD "m0:SPROUT_GC_MINOR=0" -n 2)
for at in create ssh scp run scp_back; do
  run_case "gc_fail_$at" "STUB_FAIL_AT=$at"
  { [ "$CASE_RC" -ne 0 ] && deleted_own_name && deletes_only_own_name; } \
    && ok "gc fail at $at: nonzero exit, VM deleted by its own name" \
    || fail "gc fail at $at: nonzero exit, VM deleted by its own name (rc=$CASE_RC)"
done
run_case gc_fail_run_fetches STUB_FAIL_AT=run
NAME="$(created_name)"
{ [ "$CASE_RC" -ne 0 ] && [ "$(calls_of scp)" -eq 2 ] && test -s "$T/out/$NAME/results.tsv" \
  && ! test -e "$T/out/$NAME/summary.md"; } \
  && ok "gc: a failed ab.sh run still fetches the partial results, writes no summary, exits nonzero" \
  || fail "gc: a failed ab.sh run still fetches the partial results, writes no summary, exits nonzero (rc=$CASE_RC)"
run_case gc_fail_list STUB_FAIL_AT=list
{ [ "$CASE_RC" -eq 1 ] && deleted_own_name && grep -q 'could not confirm' "$CASE_ERR"; } \
  && ok "gc: list fails after a good run: exit 1, warning on stderr" \
  || fail "gc: list fails after a good run: exit 1, warning on stderr (rc=$CASE_RC)"
run_case gc_leftover STUB_LEFTOVER=1
NAME="$(created_name)"
{ [ "$CASE_RC" -eq 1 ] && grep -q "$NAME" "$CASE_ERR" && deleted_own_name; } \
  && ok "gc leftover VM: exit 1, stderr names it" \
  || fail "gc leftover VM: exit 1, stderr names it (rc=$CASE_RC)"
CASE_TAG=_gc
signal_case INT 130
signal_case TERM 143
signal_case INT 130 create
CASE_TAG=

# ── --workloads mode ─────────────────────────────────────────────────────────
CASE_REFS=(--workloads HEAD HEAD)
run_case wl_happy
NAME="$(created_name)"
create_line="$(grep '^compute instances create ' "$CASE_LOG" | head -1)"
OUT="$T/out/$NAME"
{ [ "$CASE_RC" -eq 0 ] && has --max-run-duration=75m && has --instance-termination-action=DELETE \
  && has --labels=purpose=sprout-bench && has --metadata=block-project-ssh-keys=true \
  && has --no-service-account && has --no-scopes && has --machine-type=c4a-standard-2; } \
  && ok "workloads happy: exit 0, safety flags, default ttl 75m (30 + 5 x 9 rounds)" \
  || fail "workloads happy: exit 0, safety flags, default ttl 75m (rc=$CASE_RC)"
check "workloads happy: exactly one delete, of the created name" deleted_own_name
check "workloads happy: delete names nothing else, no label filter" deletes_only_own_name
check "workloads happy: every call carries --project and --account" every_call_scoped
check "workloads happy: name shape" bash -c '[[ "$1" =~ ^sprout-bench-wl-[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$ ]] && [ ${#1} -le 63 ]' _ "$NAME"
check "workloads happy: run call has rounds, the flag, both tarballs and SHAs" \
  grep -qF "BENCH_ROUNDS=9 bash bench_vm_remote.sh --workloads base.tar head.tar $HEAD_SHA $HEAD_SHA" "$CASE_LOG"
check "workloads happy: results.txt copied back and printed" bash -c 'test -s "$1/results.txt" && grep -q "fake results" "$2"' _ "$OUT" "$CASE_OUT"
check "workloads happy: diffs unpacked next to results.txt" test -s "$OUT/diffs/nqueens_sep.diff"
check "workloads happy: leftover check ran" grep -q '^compute instances list .*--filter=name='"$NAME" "$CASE_LOG"
tarlist="$CASE_LOG.tar"
wl_paths="bootstrap/compile_driver.ll runtime/ stdlib/ scripts/check_clang_cpr.sh scripts/link_whole_program.sh examples/nqueens.sprout bench/gc_roots/ bench/http_log_middleware/ bench/dict_update/ bench/dict_ops/"
check "workloads happy: tarball holds the seed, runtime, stdlib, scripts and workloads" \
  bash -c 'for p in $2; do grep -qx "$p" "$1" || { echo "tarball lacks $p"; exit 1; }; done' _ "$tarlist" "$wl_paths"
check "workloads happy: tarball has no docs/ or testsupport/ entry" \
  bash -c '[ -s "$1" ] && ! grep -q "^docs/" "$1" && ! grep -q "^testsupport/" "$1"' _ "$tarlist"
check "workloads happy: every shipped path exists at HEAD" \
  bash -c 'for p in $2; do git -C "$3" cat-file -e "HEAD:${p%/}" || exit 1; done' _ "$tarlist" "$wl_paths" "$ROOT"
wl_sources_shipped() {
  local w src names
  names="$(lib eval 'echo "$WL_NAMES"')"
  [ -n "$names" ] || { echo "the remote script names no workloads" >&2; return 1; }
  for w in $names; do
    src="$(lib wl_src "$w")" || { echo "no source for $w" >&2; return 1; }
    [ -f "$ROOT/$src" ] || { echo "$w: $src not in the repo" >&2; return 1; }
    grep -qx "$src" "$tarlist" || { echo "$w: $src not shipped" >&2; return 1; }
  done
}
check "workloads happy: every workload source of the remote script is shipped" wl_sources_shipped

run_case wl_rounds BENCH_ROUNDS=3
create_line="$(grep '^compute instances create ' "$CASE_LOG" | head -1)"
{ [ "$CASE_RC" -eq 0 ] && has --max-run-duration=45m && grep -q 'BENCH_ROUNDS=3 bash bench_vm_remote.sh --workloads' "$CASE_LOG"; } \
  && ok "workloads: 3 rounds gives 45m" || fail "workloads: 3 rounds gives 45m (rc=$CASE_RC)"
run_case wl_ttl BENCH_ROUNDS=3 BENCH_TTL=200m
create_line="$(grep '^compute instances create ' "$CASE_LOG" | head -1)"
{ [ "$CASE_RC" -eq 0 ] && has --max-run-duration=200m; } \
  && ok "workloads: explicit BENCH_TTL wins" || fail "workloads: explicit BENCH_TTL wins (rc=$CASE_RC)"
run_case wl_rounds_bad BENCH_ROUNDS=0
{ [ "$CASE_RC" -eq 2 ] && [ "$(calls)" -eq 0 ] && grep -q 'BENCH_ROUNDS' "$CASE_ERR"; } \
  && ok "workloads: BENCH_ROUNDS=0: exit 2, no gcloud call" \
  || fail "workloads: BENCH_ROUNDS=0: exit 2, no gcloud call (rc=$CASE_RC)"
run_case wl_missing -BENCH_PROJECT -BENCH_ACCOUNT -BENCH_ZONE
{ [ "$CASE_RC" -eq 2 ] && [ "$(calls)" -eq 0 ] && grep -q 'BENCH_PROJECT' "$CASE_ERR"; } \
  && ok "workloads: missing config: exit 2, no gcloud call" \
  || fail "workloads: missing config: exit 2, no gcloud call (rc=$CASE_RC)"

wl_refused() { # wl_refused <case-name> <stderr-fragment> <args...>
  local n="$1" frag="$2"
  shift 2
  CASE_REFS=("$@")
  run_case "wl_bad_$n"
  { [ "$CASE_RC" -eq 2 ] && [ "$(calls)" -eq 0 ] && grep -qF -e "$frag" "$CASE_ERR"; } \
    && ok "workloads refuses $n: exit 2, no gcloud call" \
    || fail "workloads refuses $n: exit 2, no gcloud call (rc=$CASE_RC)"
}
wl_refused noargs usage --workloads
wl_refused onearg usage --workloads HEAD
wl_refused extraarg usage --workloads HEAD HEAD HEAD
wl_refused badref "no-such-ref-xyz" --workloads HEAD no-such-ref-xyz
wl_refused badbase "no-such-ref-xyz" --workloads no-such-ref-xyz HEAD

CASE_REFS=(--workloads HEAD HEAD)
for at in create ssh scp run scp_back; do
  run_case "wl_fail_$at" "STUB_FAIL_AT=$at"
  { [ "$CASE_RC" -ne 0 ] && deleted_own_name && deletes_only_own_name; } \
    && ok "workloads fail at $at: nonzero exit, VM deleted by its own name" \
    || fail "workloads fail at $at: nonzero exit, VM deleted by its own name (rc=$CASE_RC)"
done
run_case wl_fail_run_fetches STUB_FAIL_AT=run
NAME="$(created_name)"
{ [ "$CASE_RC" -eq 1 ] && deleted_own_name && test -s "$T/out/$NAME/results.txt" && test -s "$T/out/$NAME/diffs/nqueens_sep.diff" \
  && grep -q 'remote run failed (exit 1)' "$CASE_ERR"; } \
  && ok "workloads: a failed remote run still fetches results.txt and diffs, exits with the remote status" \
  || fail "workloads: a failed remote run still fetches results.txt and diffs, exits with the remote status (rc=$CASE_RC)"
run_case wl_fail_list STUB_FAIL_AT=list
{ [ "$CASE_RC" -eq 1 ] && deleted_own_name && grep -q 'could not confirm' "$CASE_ERR"; } \
  && ok "workloads: list fails after a good run: exit 1, warning on stderr" \
  || fail "workloads: list fails after a good run: exit 1, warning on stderr (rc=$CASE_RC)"
run_case wl_leftover STUB_LEFTOVER=1
NAME="$(created_name)"
{ [ "$CASE_RC" -eq 1 ] && grep -q "$NAME" "$CASE_ERR" && deleted_own_name; } \
  && ok "workloads leftover VM: exit 1, stderr names it" \
  || fail "workloads leftover VM: exit 1, stderr names it (rc=$CASE_RC)"
CASE_TAG=_wl
signal_case INT 130
signal_case TERM 143
signal_case INT 130 create
CASE_TAG=
CASE_REFS=(HEAD HEAD)

# ── --workloads: the remote script's helpers ─────────────────────────────────
[ "$(lib time_cpu_secs "$T/time1.txt")" = "12.00" ] && ok "parse: cpu user + sys" || fail "parse: cpu user + sys"
[ "$(lib elapsed_secs 1000000000 1537000000)" = "0.537" ] && ok "parse: elapsed ns to seconds" || fail "parse: elapsed ns to seconds"
[ "$(printf '0.5\n0.25\n' | lib stat_median 3)" = "0.375" ] && ok "parse: median with 3 decimals" || fail "parse: median with 3 decimals"
[ "$(printf '0.5\n0.25\n' | lib stat_min 3)" = "0.250" ] && [ "$(printf '0.5\n0.25\n' | lib stat_max 3)" = "0.500" ] \
  && ok "parse: min and max with 3 decimals" || fail "parse: min and max with 3 decimals"
[ "$(lib delta_pct 10.00 10.20)" = "+2.00%" ] && ok "delta_pct: +2%" || fail "delta_pct: +2%"
[ "$(lib delta_pct 0.540 0.5346)" = "-1.00%" ] && ok "delta_pct: negative" || fail "delta_pct: negative"
[ "$(lib delta_pct 0 1)" = "n/a" ] && [ "$(lib delta_pct "" 1)" = "n/a" ] && [ "$(lib delta_pct 1 x)" = "n/a" ] \
  && ok "delta_pct: n/a for zero or a non-number" || fail "delta_pct: n/a for zero or a non-number"

# Real output of the three workloads (bench/http_log_middleware's stderr log line included).
cat > "$T/wl_nq1.txt" <<'EOF'
N=1: 1  (0.1 ms)
N=8: 92  (0.5 ms)
N=13: 73712  (1084.8 ms)
exit=0
EOF
sed 's/(0.1 ms)/(0.2 ms)/; s/(1084.8 ms)/(990.1 ms)/' "$T/wl_nq1.txt" > "$T/wl_nq2.txt"
cat > "$T/wl_gc1.txt" <<'EOF'
checksum=-870000 time_us=540365

exit=0
EOF
sed 's/540365/611002/' "$T/wl_gc1.txt" > "$T/wl_gc2.txt"
cat > "$T/wl_http1.txt" <<'EOF'
-- middleware overhead (per request) --
plain (no middleware)   :  55 ns/op
with_logging noop-sink  :  2457 ns/op
2026-12-06T14:01:29Z INFO request method=GET path=/health status=200 dur_us=1
-- cost breakdown (per op) --
format_iso8601 (pure)      :  412 ns/op
exit=0
EOF
sed 's/ 55 ns/ 61 ns/; s/2457/2600/; s/14:01:29Z/14:01:31Z/; s/dur_us=1/dur_us=0/; s/ 412 / 398 /' "$T/wl_http1.txt" > "$T/wl_http2.txt"
for w in nq gc http; do
  if cmp -s <(lib mask_timings < "$T/wl_${w}1.txt") <(lib mask_timings < "$T/wl_${w}2.txt"); then ok "mask_timings: $w runs with different timings compare equal"
  else fail "mask_timings: $w runs with different timings compare equal"; fi
done
# A changed answer, or a changed exit status, must survive the mask.
sed 's/N=8: 92/N=8: 93/' "$T/wl_nq1.txt" > "$T/wl_nq3.txt"
sed 's/exit=0/exit=1/' "$T/wl_gc1.txt" > "$T/wl_gc3.txt"
sed 's/status=200/status=500/' "$T/wl_http1.txt" > "$T/wl_http3.txt"
for w in nq gc http; do
  if cmp -s <(lib mask_timings < "$T/wl_${w}1.txt") <(lib mask_timings < "$T/wl_${w}3.txt"); then fail "mask_timings: $w real difference survives"
  else ok "mask_timings: $w real difference survives"; fi
done
[ "$(echo 'x 2026-12-06T14:01:29Z y' | lib mask_timings)" = "x <TS> y" ] && ok "mask_timings: ISO-8601 timestamp" || fail "mask_timings: ISO-8601 timestamp"

# The per-row table: medians, delta from the unrounded medians, spread, and the nospec note.
mkdir -p "$T/wl/samples"
printf '1.000\n1.030\n' > "$T/wl/samples/A_nqueens.sep.wall"; printf '1.020\n1.040\n' > "$T/wl/samples/B_nqueens.sep.wall"
printf '2.000\n' > "$T/wl/samples/A_nqueens.nospec.wall"; printf '2.100\n' > "$T/wl/samples/B_nqueens.nospec.wall"
tbl="$(WL="$T/wl" WL_ROWS="nqueens.sep nqueens.nospec" BENCH_REMOTE_LIB_ONLY=1 bash -c '. "$1"; wl_table "wall" wall 3' _ "$REMOTE")"
{ echo "$tbl" | grep -E '^nqueens\.sep +1\.015 +1\.030 +\+1\.48% +1\.000 +1\.030 +1\.020 +1\.040$' > /dev/null \
  && echo "$tbl" | grep -E '^nqueens\.nospec +2\.000 +2\.100 +\+5\.00% .*recorded, not gated$' > /dev/null; } \
  && ok "wl_table: medians, delta, spread; nospec marked not gated" \
  || { fail "wl_table: medians, delta, spread; nospec marked not gated"; echo "$tbl" | sed 's/^/    /'; }

# A failed timed run: counted, not fatal; the table shows the runs that succeeded and the failures.
WLF="$T/wlf"
mkdir -p "$WLF/bin" "$WLF/samples" "$WLF/out" "$WLF/ll" "$WLF/diffs" "$WLF/head"
printf '#!/bin/sh\nexit 7\n' > "$WLF/bin/A_nqueens_sep"
chmod +x "$WLF/bin/A_nqueens_sep"
# Not `lib`: it needs WL in the sourced shell, and `time -v` exists only with GNU time (the failure is what counts).
wlf() { WL="$WLF" WL_HEAD="$WLF/head" WL_ROUNDS=3 BENCH_REMOTE_LIB_ONLY=1 bash -c '. "$1"; shift; "$@"' _ "$REMOTE" "$@"; }
wlf wl_time_row A nqueens.sep 2> "$T/wlf.err"; rc=$?
{ [ "$rc" -eq 0 ] && [ "$(wc -l < "$WLF/samples/A_nqueens.sep.fail" | tr -d ' ')" = 1 ] \
  && [ ! -s "$WLF/samples/A_nqueens.sep.wall" ] && grep -q 'A nqueens.sep failed' "$T/wlf.err"; } \
  && ok "failed timed run: returns 0, counted in the row's .fail file, no sample" \
  || fail "failed timed run: returns 0, counted in the row's .fail file, no sample (rc=$rc)"
echo 7 >> "$WLF/samples/A_nqueens.sep.fail"
: > "$WLF/samples/A_nqueens.sep.wall"; : > "$WLF/samples/A_nqueens.sep.cpu"
printf '1.000\n' > "$WLF/samples/B_nqueens.sep.wall"
printf '2.000\n3.000\n' > "$WLF/samples/A_gc_roots.sep.wall"; printf '2.000\n' > "$WLF/samples/B_gc_roots.sep.wall"
echo 7 >> "$WLF/samples/B_gc_roots.sep.fail"
tbl="$(WL_ROWS="nqueens.sep gc_roots.sep" wlf wl_table wall wall 3)"
{ echo "$tbl" | grep -E '^nqueens\.sep +- +1\.000 +n/a +- +- +1\.000 +1\.000 +FAILED A \(2/3 runs\)$' > /dev/null \
  && echo "$tbl" | grep -E '^gc_roots\.sep +2\.500 +2\.000 +-20\.00% +2\.000 +3\.000 +2\.000 +2\.000 +FAILED B \(1/3 runs\)$' > /dev/null; } \
  && ok "wl_table: no samples shows -, partial failures show FAILED side (k/n runs)" \
  || { fail "wl_table: no samples shows -, partial failures show FAILED side (k/n runs)"; echo "$tbl" | sed 's/^/    /'; }

# Self rows: a compiler that cannot compile head's tree is reported, not fatal.
printf '#!/bin/sh\necho "error: unexpected token" >&2\nexit 3\n' > "$WLF/bin/A_self_sep"
printf '#!/bin/sh\necho "define void @f()"\n' > "$WLF/bin/B_self_sep"
chmod +x "$WLF/bin/A_self_sep" "$WLF/bin/B_self_sep"
out="$(wlf wl_self_check sep 2>&1)"; rc=$?
{ [ "$rc" -eq 1 ] && echo "$out" | grep -qF "self rows skipped: A failed to compile head's tree, sep mode (exit 3); see diffs/self_sep_A.err" \
  && ! echo "$out" | grep -q 'B failed' && grep -q 'unexpected token' "$WLF/diffs/self_sep_A.err" \
  && [ ! -e "$WLF/diffs/self_sep_B.err" ]; } \
  && ok "self check: a failing side is reported with its exit status, stderr kept, status 1" \
  || fail "self check: a failing side is reported with its exit status, stderr kept, status 1 (rc=$rc: $out)"
printf '#!/bin/sh\necho "define void @f()"\n' > "$WLF/bin/A_self_sep"
out="$(wlf wl_self_check sep 2>&1)"; rc=$?
{ [ "$rc" -eq 0 ] && echo "$out" | grep -q 'identical IR'; } \
  && ok "self check: equal IR is reported identical" || fail "self check: equal IR is reported identical (rc=$rc: $out)"
printf '#!/bin/sh\necho "declare i64 @vector_get(i64)"\necho "define void @f()"\n' > "$WLF/bin/A_self_sep"
out="$(wlf wl_self_check sep 2>&1)"; rc=$?
{ [ "$rc" -eq 0 ] && echo "$out" | grep -q 'IR DIFFERS (1 lines)' && grep -q 'vector_get' "$WLF/diffs/self_sep.diff"; } \
  && ok "self check: differing IR counts the changed lines and saves the diff" \
  || fail "self check: differing IR counts the changed lines and saves the diff (rc=$rc: $out)"
# A diff with no < or > line (what plain diff prints for a file it takes as binary) must not abort.
mkdir -p "$T/fakediff"
printf '#!/bin/sh\necho "Binary files $2 and $3 differ"\nexit 1\n' > "$T/fakediff/diff"
chmod +x "$T/fakediff/diff"
out="$(PATH="$T/fakediff:$PATH" wlf wl_self_check sep 2>&1)"; rc=$?
{ [ "$rc" -eq 0 ] && echo "$out" | grep -q 'IR DIFFERS (0 lines)'; } \
  && ok "self check: a diff without < or > lines counts 0 and does not abort" \
  || fail "self check: a diff without < or > lines counts 0 and does not abort (rc=$rc: $out)"

# A throwaway repo stands in for a ref that predates ab.sh's Linux support or lacks a shipped path.
FX="$T/fx"
mkdir -p "$FX/scripts"
cp "$SCRIPT" "$FX/scripts/bench_vm.sh"
fx_write() { mkdir -p "$FX/$(dirname "$1")"; echo "$2" > "$FX/$1"; }
for p in bootstrap/compile_driver.ll runtime/a.c stdlib/a.sprout scripts/check_clang_cpr.sh \
    scripts/link_whole_program.sh scripts/compile_native.sh testsupport/a.sprout tests/stdlib/test_ir_codegen_match.spr \
    examples/nqueens.sprout examples/astar.sprout examples/digit_recognizer/a.txt \
    bench/gc_roots/a bench/http_log_middleware/a bench/dict_update/a bench/dict_ops/a bench/math_transcendental/a \
    bench/gc_trigger/a bench/gc_place/a; do
  fx_write "$p" x
done
fx_write bench/gc_minor/summarize.py 'print("summary")'
fx_write bench/gc_minor/ab.sh 'echo "ERROR: macOS only" >&2'
git -C "$FX" init -q 2>/dev/null
git -C "$FX" add -A
git -C "$FX" -c user.name=t -c user.email=t@example.invalid commit -q -m old
fx_case() { # fx_case <case-name> [script args]: run the copied script in the throwaway repo
  local n="$1"
  shift
  [ "$#" -gt 0 ] || set -- --gc HEAD "K1:X=1"
  CASE_LOG="$T/$n.log"; CASE_ERR="$T/$n.err"; CASE_OUT="$T/$n.out"; : > "$CASE_LOG"
  (
    export PATH="$T/bin:$PATH" STUB_LOG="$CASE_LOG" STUB_DIR="$T" STUB_TSV="$GC_TSV"
    export BENCH_PROJECT=test-project BENCH_ACCOUNT=tester@example.invalid BENCH_ZONE=test-zone-a
    export BENCH_SSH_RETRY_SLEEP=0 BENCH_OUT_DIR="$T/out" BENCH_VM_CONFIG="$T/no-such-config.env"
    bash "$FX/scripts/bench_vm.sh" "$@" > "$CASE_OUT" 2> "$CASE_ERR"
  )
  CASE_RC=$?
}
fx_case gc_macos_only
{ [ "$CASE_RC" -eq 2 ] && [ "$(calls)" -eq 0 ] && grep -q 'macOS-only' "$CASE_ERR"; } \
  && ok "gc: a ref with a macOS-only ab.sh is refused before any gcloud call" \
  || fail "gc: a ref with a macOS-only ab.sh is refused before any gcloud call (rc=$CASE_RC)"
fx_write bench/gc_minor/ab.sh 'echo fine'
git -C "$FX" add -A
git -C "$FX" -c user.name=t -c user.email=t@example.invalid commit -q -m linux
fx_case gc_fx_ok
{ [ "$CASE_RC" -eq 0 ] && [ "$(calls_of 'instances create')" -eq 1 ]; } \
  && ok "gc: the throwaway repo's complete tree is accepted" \
  || fail "gc: the throwaway repo's complete tree is accepted (rc=$CASE_RC)"
git -C "$FX" rm -q -r testsupport
git -C "$FX" -c user.name=t -c user.email=t@example.invalid commit -q -m drop
fx_case gc_fx_missing
{ [ "$CASE_RC" -eq 2 ] && [ "$(calls)" -eq 0 ] && grep -q 'testsupport' "$CASE_ERR"; } \
  && ok "gc: a ref lacking a shipped path is refused, names it, zero gcloud calls" \
  || fail "gc: a ref lacking a shipped path is refused, names it, zero gcloud calls (rc=$CASE_RC)"
fx_case wl_fx_ok --workloads HEAD HEAD
{ [ "$CASE_RC" -eq 0 ] && [ "$(calls_of 'instances create')" -eq 1 ]; } \
  && ok "workloads: the throwaway repo's tree is accepted (no testsupport needed)" \
  || fail "workloads: the throwaway repo's tree is accepted (rc=$CASE_RC)"
git -C "$FX" rm -q -r bench/http_log_middleware
git -C "$FX" -c user.name=t -c user.email=t@example.invalid commit -q -m drop2
fx_case wl_fx_missing --workloads HEAD HEAD
{ [ "$CASE_RC" -eq 2 ] && [ "$(calls)" -eq 0 ] && grep -q 'bench/http_log_middleware' "$CASE_ERR"; } \
  && ok "workloads: a ref lacking a shipped path is refused, names it, zero gcloud calls" \
  || fail "workloads: a ref lacking a shipped path is refused, names it, zero gcloud calls (rc=$CASE_RC)"
CASE_REFS=(HEAD HEAD)

# ── ab.sh: the /usr/bin/time report parser reads both the BSD and the GNU form ──
awk '/^time_fields\(\)/,/^}/' "$ROOT/bench/gc_minor/ab.sh" > "$T/time_fields.fn"
cat > "$T/bsd_time.txt" <<'EOF'
        1.23 real         1.00 user         0.20 sys
           2097152  maximum resident set size
                 0  average shared memory size
EOF
tf() { bash -c '. "$1"; time_fields "$2"' _ "$T/time_fields.fn" "$1"; }
[ "$(tf "$T/bsd_time.txt")" = "1.23 1.00 0.20 2048" ] && ok "ab.sh time_fields: BSD -l report" || fail "ab.sh time_fields: BSD -l report"
[ "$(tf "$T/time1.txt")" = "12.34 11.20 0.80 2097152" ] && ok "ab.sh time_fields: GNU -v report, m:ss" || fail "ab.sh time_fields: GNU -v report, m:ss"
[ "$(tf "$T/time2.txt")" = "3723.5 11.20 0.80 1048576" ] && ok "ab.sh time_fields: GNU -v report, h:mm:ss" || fail "ab.sh time_fields: GNU -v report, h:mm:ss"
check "ab.sh builds without just or mise, and uses sysctl only on Darwin" bash -c '
  ! grep -q "mise exec -- just compile-native" "$1" && ! grep "sysctl" "$1" | grep -qv Darwin' _ "$ROOT/bench/gc_minor/ab.sh"

# ── scripts parse and lint cleanly ───────────────────────────────────────────
check "bash -n bench_vm.sh" bash -n "$SCRIPT"
check "bash -n bench_vm_remote.sh" bash -n "$REMOTE"
check "bash -n ab.sh" bash -n "$ROOT/bench/gc_minor/ab.sh"
check "remote script defines the shared build steps and the gc entry" \
  bash -c 'for f in install_packages check_clang build_seed_compiler link_ir link_wp wait_load_settle gc_main workloads_main; do grep -q "^$f()" "$1" || exit 1; done' _ "$REMOTE"

echo
if [ "$FAILS" -ne 0 ]; then echo "$FAILS check(s) failed"; exit 1; fi
echo "all bench-vm checks passed"
