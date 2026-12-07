#!/usr/bin/env bash
# Runs ON the benchmark VM (Ubuntu, normal user with passwordless sudo); started by bench_vm.sh.
#
#   BENCH_ROUNDS=9 bash bench_vm_remote.sh base.tar head.tar <base-sha> <head-sha>
#   bash bench_vm_remote.sh --gc tree.tar <sha> <arms> [ab.sh args...]
#   BENCH_ROUNDS=9 bash bench_vm_remote.sh --workloads base.tar head.tar <base-sha> <head-sha>
#
# Compiler mode builds A from base's committed seed and runtime and B from head's: each tree's own
# compiler, codegen and runtime ABI, as that tree ships them. Then checks their IR, times both
# compiling base's compiler, and writes ~/results.txt.
# --gc builds the one tree's compiler from its seed and runs its bench/gc_minor/ab.sh with
# `-a <arms>`, writing ~/gc_out.tgz (results.tsv, runs/, build.log, env.txt; no binaries).
# --workloads builds each tree's workloads and compiler three ways, checks A's output against B's,
# times both interleaved, and writes ~/results.txt and ~/diffs.tgz. A is base, B is head.
set -euo pipefail

# ── parsing helpers (unit-tested by scripts/test_bench_vm.sh) ───────────────

# Wall seconds from a GNU `time -v` report: "... (h:mm:ss or m:ss): 1:02:03.50".
time_wall_secs() {
  awk '/Elapsed \(wall clock\)/ {
    t = $0; sub(/.*\): /, "", t)
    n = split(t, p, ":")
    s = (n == 3) ? p[1] * 3600 + p[2] * 60 + p[3] : p[1] * 60 + p[2]
    printf "%.2f\n", s
  }' "$1"
}

# Peak resident set size in KiB from a GNU `time -v` report.
time_rss_kb() {
  awk '/Maximum resident set size/ { print $NF }' "$1"
}

# User + system CPU seconds from a GNU `time -v` report.
time_cpu_secs() {
  awk '/User time \(seconds\)/ { u = $NF } /System time \(seconds\)/ { s = $NF } END { printf "%.2f\n", u + s }' "$1"
}

# Seconds between two `date +%s%N` readings, millisecond resolution. `time -v` reports wall time in
# centiseconds, which is 2% of a half-second run: the whole margin of the gate.
elapsed_secs() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.3f\n", (b - a) / 1e9 }'; }

# Median / min / max of the numbers on stdin; two decimals, or $1 of them.
stat_median() {
  sort -n | awk -v p="${1:-2}" '{ a[NR] = $1 } END {
    if (NR == 0) exit 1
    f = "%." p "f\n"
    if (NR % 2) printf f, a[(NR + 1) / 2]
    else printf f, (a[NR / 2] + a[NR / 2 + 1]) / 2
  }'
}
stat_min() { sort -n | awk -v p="${1:-2}" 'NR == 1 { printf "%." p "f\n", $1 }'; }
stat_max() { sort -n | awk -v p="${1:-2}" '{ v = $1 } END { if (NR) printf "%." p "f\n", v }'; }

# Change of B against A in percent, signed, two decimals; "n/a" when A is 0 or either is not a number.
delta_pct() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    if (a !~ /^[0-9.]+$/ || b !~ /^[0-9.]+$/ || a + 0 == 0) { print "n/a"; exit }
    printf "%+.2f%%\n", (b - a) * 100 / a
  }'
}

# Replaces what differs between two runs of one workload, so a diff shows only real changes. Exact
# patterns, no \b: nqueens "(8.0 ms)", gc_roots "time_us=540365", http_log_middleware " 55 ns/op",
# "dur_us=1" and an ISO-8601 "2026-12-06T14:01:29Z" timestamp. Works with GNU and BSD sed.
mask_timings() {
  sed -E \
    -e 's/[0-9]+(\.[0-9]+)? ms\)/<T> ms)/g' \
    -e 's/time_us=[0-9]+/time_us=<T>/g' \
    -e 's/dur_us=[0-9]+/dur_us=<T>/g' \
    -e 's/[0-9]+ ns\/op/<T> ns\/op/g' \
    -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z/<TS>/g'
}

# Side-by-side counters from two files holding the runtime's SPROUT_DEBUG_ALLOC line
# (one stderr line, printed at exit: "[sprout alloc] sprout_obj=N closure=N ... closure_apply=N").
alloc_table() {
  awk 'FILENAME == ARGV[1] { f = 1 } FILENAME == ARGV[2] { f = 2 }
    /^\[sprout alloc\]/ {
      for (i = 3; i <= NF; i++) {
        split($i, kv, "=")
        if (!(kv[1] in seen)) { seen[kv[1]] = 1; order[++n] = kv[1] }
        v[f, kv[1]] = kv[2]
      }
    }
    END { for (i = 1; i <= n; i++) printf "%-16s %14s %14s\n", order[i], v[1, order[i]], v[2, order[i]] }' "$1" "$2"
}

install_packages() { # install_packages [extra apt packages...]
  echo "==> installing packages"
  # A fresh image runs apt jobs in the background: they hold the dpkg lock and load the machine.
  sudo systemctl stop unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
  sudo apt-get -o DPkg::Lock::Timeout=300 update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y -qq clang llvm time "$@"
  LLVM_BINDIR="$(ls -d /usr/lib/llvm-*/bin 2>/dev/null | sort -V | tail -n1 || true)"
  if [ -n "$LLVM_BINDIR" ]; then PATH="$LLVM_BINDIR:$PATH"; fi
  export PATH
}

# Emitted IR needs a clang that lowers __int128 returns as i128; without it the results skew.
check_clang() { # check_clang <tree>
  echo "==> checking clang"
  (cd "$1" && bash scripts/check_clang_cpr.sh)
}

# Emitted IR linked at -O2 against a tree's own runtime.
link_ir() { # link_ir <tree> <ir.ll> <out>
  clang "$2" "$1"/runtime/*.c -O2 -o "$3"
}

# A tree's compiler from its committed seed and its runtime, as that tree ships them.
build_seed_compiler() { # build_seed_compiler <tree> <out>
  link_ir "$1" "$1/bootstrap/compile_driver.ll" "$2"
}

# The builds load the machine themselves; let the 1-minute average settle before timing.
wait_load_settle() {
  echo "==> waiting for load to settle"
  for _ in $(seq 1 24); do
    if awk '{ exit !($1 <= 0.5) }' /proc/loadavg; then break; fi
    sleep 5
  done
}

# ── --gc: one tree, bench/gc_minor/ab.sh with named env arms ─────────────────
# galaxy_client needs raylib and a display: UNSUNS and CATALOG point nowhere, so ab.sh drops it.
gc_main() { # gc_main <tree.tar> <sha> <arms> [ab.sh args...]
  local tar="$1" sha="$2" arms="$3" out="$HOME/gc_out" rc=0
  shift 3
  cd "$HOME"
  install_packages python3 perl
  echo "==> extracting"
  rm -rf tree "$out" gc_out.tgz
  mkdir tree "$out"
  tar -xf "$tar" -C tree
  check_clang tree
  echo "==> building the compiler from the seed"
  mkdir -p tree/build
  build_seed_compiler tree tree/build/compile_driver_bin_stage1
  wait_load_settle
  {
    echo "sha   $sha"
    echo "cpus  $(nproc)"
    echo "model $(lscpu | awk -F: '/Model name/ { gsub(/^ +/, "", $2); print $2; exit }')"
    echo "uname $(uname -r)"
    echo "clang $(clang --version | head -n1)"
    echo "load before $(cut -d' ' -f1-3 /proc/loadavg)"
    echo "arms  $arms"
    echo "args  $*"
  } > "$out/env.txt"
  echo "==> ab.sh"
  (cd tree && UNSUNS=/nonexistent CATALOG=/nonexistent bash bench/gc_minor/ab.sh -a "$arms" -o "$out" "$@") || rc=$?
  echo "load after  $(cut -d' ' -f1-3 /proc/loadavg)" >> "$out/env.txt"
  tar -C "$out" --exclude=./bin -czf "$HOME/gc_out.tgz" .
  echo "==> wrote $HOME/gc_out.tgz (ab.sh exit $rc)"
  return "$rc"
}

# ── --workloads: each tree's workloads and compiler, A (base) against B (head) ──────────────────
# Rows are "<name>.<mode>": name is self (the compiler compiling a tree) or a workload; mode is
#   sep     IR linked with `clang -O2` against the tree's runtime/*.c
#   wp      linked as one module by the tree's scripts/link_whole_program.sh
#   nospec  IR emitted under SPROUT_OPT_OFF=spec, linked like wp. Recorded, not gated.
# Each side's compiler is built from its own seed, and compiles its own stdlib and workload source.
WL_NAMES="nqueens gc_roots http_log_middleware dict_update_int dict_update_string dict_ops"
WL_MODES="sep wp nospec"
wl_src() { # wl_src <workload>: its source, relative to a tree
  case "$1" in
    nqueens) echo examples/nqueens.sprout ;;
    gc_roots) echo bench/gc_roots/gc_roots_bench.sprout ;;
    http_log_middleware) echo bench/http_log_middleware/http_log_middleware_bench.sprout ;;
    dict_update_int) echo bench/dict_update/dict_update_int_bench.sprout ;;
    dict_update_string) echo bench/dict_update/dict_update_string_bench.sprout ;;
    dict_ops) echo bench/dict_ops/dict_ops_bench.sprout ;;
    *) return 1 ;;
  esac
}

link_wp() { bash "$1/scripts/link_whole_program.sh" "$2" "$3"; } # link_wp <tree> <ir.ll> <out>

# The self-compile input is HEAD's tree for both sides: head's compiler can reject base's tree (it
# refuses a prelude name that head removed, e.g. a C type that moved into Sprout). Base's compiler
# can fail on head's tree too (new syntax in stdlib/compiler); the self rows are then skipped and
# reported. Run from head's tree, so the root argument is the literal `stdlib`.
wl_self_args() { echo "--emit-ir stdlib stdlib/compiler/compile_driver.sprout"; }

wl_build_side() { # wl_build_side <A|B> <tree>: every binary of one side
  local s="$1" t="$2" w src comp="$WL/bin/${1}_self_sep"
  echo "==> building side $s: compiler from the seed (sep, wp, nospec)"
  build_seed_compiler "$t" "$comp"
  link_wp "$t" "$t/bootstrap/compile_driver.ll" "$WL/bin/${s}_self_wp"
  (cd "$t" && SPROUT_OPT_OFF=spec "$comp" --emit-ir stdlib stdlib/compiler/compile_driver.sprout) > "$WL/ll/${s}_self_nospec.ll"
  link_wp "$t" "$WL/ll/${s}_self_nospec.ll" "$WL/bin/${s}_self_nospec"
  for w in $WL_NAMES; do
    src="$(wl_src "$w")"
    echo "==> building side $s: $w (sep, wp, nospec)"
    (cd "$t" && "$comp" --emit-ir stdlib --package-root "$t" "$src") > "$WL/ll/${s}_${w}.ll"
    link_ir "$t" "$WL/ll/${s}_${w}.ll" "$WL/bin/${s}_${w}_sep"
    link_wp "$t" "$WL/ll/${s}_${w}.ll" "$WL/bin/${s}_${w}_wp"
    (cd "$t" && SPROUT_OPT_OFF=spec "$comp" --emit-ir stdlib --package-root "$t" "$src") > "$WL/ll/${s}_${w}_nospec.ll"
    link_wp "$t" "$WL/ll/${s}_${w}_nospec.ll" "$WL/bin/${s}_${w}_nospec"
  done
}

wl_bin() { echo "$WL/bin/${1}_${2%.*}_${2##*.}"; } # wl_bin <side> <row>

# Runs one row's binary of one side; the binary's stdout and stderr are discarded. Self rows run in
# head's tree with the compiler's arguments.
wl_exec() { # wl_exec <side> <row> [time -v args...]: prefix is run before the binary
  local side="$1" row="$2"
  shift 2
  if [ "${row%.*}" = self ]; then
    (cd "$WL_HEAD" && "$@" "$(wl_bin "$side" "$row")" $(wl_self_args))
  else
    "$@" "$(wl_bin "$side" "$row")"
  fi
}

# Stdout of one run, timings masked, then the exit status: a crash on one side shows as a diff.
wl_masked_out() { # wl_masked_out <side> <row>
  local rc=0 tmp="$WL/out/raw.txt"
  wl_exec "$1" "$2" env > "$tmp" 2>/dev/null || rc=$?
  mask_timings < "$tmp"
  echo "exit=$rc"
}

# A run that exits nonzero is counted in the row's .fail file and skipped; the script goes on.
wl_time_row() { # wl_time_row <side> <row>: appends wall and cpu seconds to the row's sample files
  local side="$1" row="$2" tf="$WL/out/time.txt" t0 t1 rc=0
  t0="$(date +%s%N)"
  wl_exec "$side" "$row" /usr/bin/time -v -o "$tf" > /dev/null 2>&1 || rc=$?
  t1="$(date +%s%N)"
  if [ "$rc" -ne 0 ]; then
    echo "bench_vm_remote: $side $row failed (exit $rc) in the timing loop" >&2
    echo "$rc" >> "$WL/samples/${side}_$row.fail"
    return 0
  fi
  elapsed_secs "$t0" "$t1" >> "$WL/samples/${side}_$row.wall"
  time_cpu_secs "$tf" >> "$WL/samples/${side}_$row.cpu"
}

# One `[sprout alloc]` line of a run; stderr is filtered because http_log_middleware logs a million lines.
wl_alloc() { # wl_alloc <side> <row>
  { wl_exec "$1" "$2" env SPROUT_DEBUG_ALLOC=1 2>&1 > /dev/null | grep -a '^\[sprout alloc\]' || true; } > "$WL/alloc/${1}_$2.txt"
}

# One statistic of a sample file, or "-" when it holds no samples (every run of the row failed).
wl_stat() { # wl_stat <median|min|max> <file> <decimals>
  local v
  v="$("stat_$1" "$3" < "$2" 2> /dev/null)" || v=""
  echo "${v:--}"
}

wl_fails() { # wl_fails <side> <row>: how many timed runs of the row exited nonzero
  if [ -f "$WL/samples/${1}_$2.fail" ]; then wc -l < "$WL/samples/${1}_$2.fail" | tr -d ' '; else echo 0; fi
}

# A row with failed runs shows the statistics of the runs that succeeded ("-" if none) and, per
# side, how many of the WL_ROUNDS runs failed.
wl_table() { # wl_table <title> <wall|cpu> <decimals>: per row, A and B median, delta, min, max
  local row ma mb fa fb note side k
  echo "$1"
  printf '%-28s %9s %9s %9s   %9s %9s   %9s %9s\n' row "A med" "B med" "delta" "A min" "A max" "B min" "B max"
  for row in $WL_ROWS; do
    fa="$WL/samples/A_$row.$2"; fb="$WL/samples/B_$row.$2"
    ma="$(wl_stat median "$fa" 6)"; mb="$(wl_stat median "$fb" 6)"
    note=""
    if [ "${row##*.}" = nospec ]; then note="  recorded, not gated"; fi
    for side in A B; do
      k="$(wl_fails "$side" "$row")"
      if [ "$k" -gt 0 ]; then note="$note  FAILED $side ($k/$WL_ROUNDS runs)"; fi
    done
    printf '%-28s %9s %9s %9s   %9s %9s   %9s %9s%s\n' "$row" \
      "$(wl_stat median "$fa" "$3")" "$(wl_stat median "$fb" "$3")" "$(delta_pct "$ma" "$mb")" \
      "$(wl_stat min "$fa" "$3")" "$(wl_stat max "$fa" "$3")" "$(wl_stat min "$fb" "$3")" "$(wl_stat max "$fb" "$3")" "$note"
  done
}

# Both sides' compilers compile head's tree in mode $1. If either fails, its stderr stays in
# diffs/self_<m>_<side>.err, the failure is the output, and the status is 1. Otherwise the IR is
# compared: informational, since base may emit runtime declares that head no longer has.
wl_self_check() { # wl_self_check <mode>: prints the results line(s)
  local m="$1" rcA=0 rcB=0 n
  wl_exec A "self.$m" env > "$WL/ll/self_$m.A.ll" 2> "$WL/diffs/self_${m}_A.err" || rcA=$?
  wl_exec B "self.$m" env > "$WL/ll/self_$m.B.ll" 2> "$WL/diffs/self_${m}_B.err" || rcB=$?
  if [ "$rcA" -eq 0 ]; then rm -f "$WL/diffs/self_${m}_A.err"; fi
  if [ "$rcB" -eq 0 ]; then rm -f "$WL/diffs/self_${m}_B.err"; fi
  if [ "$rcA" -ne 0 ] || [ "$rcB" -ne 0 ]; then
    if [ "$rcA" -ne 0 ]; then
      printf "self rows skipped: A failed to compile head's tree, %s mode (exit %s); see diffs/self_%s_A.err\n" "$m" "$rcA" "$m"
    fi
    if [ "$rcB" -ne 0 ]; then
      printf "self rows skipped: B failed to compile head's tree, %s mode (exit %s); see diffs/self_%s_B.err\n" "$m" "$rcB" "$m"
    fi
    rm -f "$WL/ll/self_$m.A.ll" "$WL/ll/self_$m.B.ll"
    return 1
  fi
  if cmp -s "$WL/ll/self_$m.A.ll" "$WL/ll/self_$m.B.ll"; then
    printf 'A vs B compiling head tree %-6s identical IR\n' "$m"
  else
    diff -a "$WL/ll/self_$m.A.ll" "$WL/ll/self_$m.B.ll" > "$WL/diffs/self_$m.diff" || true
    n="$(grep -a -c '^[<>]' "$WL/diffs/self_$m.diff" || true)"
    printf 'A vs B compiling head tree %-6s IR DIFFERS (%s lines)\n' "$m" "$n"
  fi
  rm -f "$WL/ll/self_$m.A.ll" "$WL/ll/self_$m.B.ll"
}

workloads_main() { # workloads_main <base.tar> <head.tar> <base-sha> <head-sha>
  local base_tar="$1" head_tar="$2" base_sha="$3" head_sha="$4" rounds="${BENCH_ROUNDS:-9}"
  local w m row side order r verdict out_lines="" round_lines="" load_before load_after load_busy r0
  local self_ok=1 alloc_rows="nqueens.sep gc_roots.sep http_log_middleware.sep dict_update_int.sep dict_update_string.sep dict_ops.sep"
  cd "$HOME"
  install_packages

  echo "==> extracting"
  rm -rf base head wl diffs.tgz
  mkdir base head
  tar -xf "$base_tar" -C base
  tar -xf "$head_tar" -C head
  WL="$HOME/wl"
  WL_HEAD="$HOME/head"
  mkdir -p "$WL"/{bin,ll,out,samples,alloc,diffs}
  check_clang base
  check_clang head

  wl_build_side A "$HOME/base"
  wl_build_side B "$HOME/head"

  WL_ROUNDS="$rounds"

  echo "==> output checks"
  for w in $WL_NAMES; do
    for m in $WL_MODES; do
      wl_masked_out A "$w.$m" > "$WL/out/${w}_$m.A"
      wl_masked_out B "$w.$m" > "$WL/out/${w}_$m.B"
      if diff -a "$WL/out/${w}_$m.A" "$WL/out/${w}_$m.B" > "$WL/diffs/${w}_$m.diff"; then
        verdict="same"
      else
        verdict="DIFFER"
      fi
      out_lines="$out_lines$(printf 'output %-20s %-6s %s (timings masked)' "$w" "$m" "$verdict")
"
    done
  done
  for m in $WL_MODES; do
    out_lines="$out_lines$(wl_self_check "$m")
" || self_ok=0
  done
  printf '%s' "$out_lines"
  # A side that cannot compile head's tree drops every self row, in all modes.
  WL_ROWS=""
  if [ "$self_ok" -eq 1 ]; then
    WL_ROWS="self.sep self.wp self.nospec"
    alloc_rows="self.sep $alloc_rows"
  fi
  for w in $WL_NAMES; do for m in $WL_MODES; do WL_ROWS="$WL_ROWS $w.$m"; done; done
  for row in $WL_ROWS; do
    for side in A B; do : > "$WL/samples/${side}_$row.wall"; : > "$WL/samples/${side}_$row.cpu"; done
  done

  wait_load_settle

  echo "==> timing ($rounds interleaved rounds)"
  load_before="$(cut -d' ' -f1-3 /proc/loadavg)"
  load_busy="$(awk '{ print ($1 > 0.5) ? 1 : 0 }' /proc/loadavg)"
  r=1
  while [ "$r" -le "$rounds" ]; do
    if [ $((r % 2)) -eq 1 ]; then order="A B"; else order="B A"; fi
    r0="$(cut -d' ' -f1-3 /proc/loadavg)"
    for row in $WL_ROWS; do
      for side in $order; do wl_time_row "$side" "$row"; done
    done
    round_lines="$round_lines$(printf 'round %2d  order %s  load %s -> %s' "$r" "$(echo "$order" | tr -d ' ')" "$r0" "$(cut -d' ' -f1-3 /proc/loadavg)")
"
    r=$((r + 1))
  done
  load_after="$(cut -d' ' -f1-3 /proc/loadavg)"

  echo "==> allocation counters"
  for row in $alloc_rows; do
    wl_alloc A "$row"
    wl_alloc B "$row"
  done

  {
    echo "base  $base_sha"
    echo "head  $head_sha"
    echo "A = base, B = head. delta = B median against A median; a gate allows +2% on sep and wp."
    echo "cpus  $(nproc)"
    echo "model $(lscpu | awk -F: '/Model name/ { gsub(/^ +/, "", $2); print $2; exit }')"
    echo "uname $(uname -r)"
    echo "clang $(clang --version | head -n1)"
    echo "load before  $load_before"
    echo "load after   $load_after"
    if [ "$load_busy" -eq 1 ]; then echo "WARNING: load ${load_before%% *} at start, machine not quiet"; fi
    echo
    printf '%s' "$out_lines"
    echo
    echo "$rounds rounds, odd rounds A then B, even rounds B then A; self = compiling head's tree"
    printf '%s' "$round_lines"
    echo
    wl_table "wall (s), measured around /usr/bin/time -v" wall 3
    echo
    wl_table "cpu (s), user + sys from /usr/bin/time -v (10 ms resolution)" cpu 2
    echo
    for row in $alloc_rows; do
      printf '%-16s %14s %14s   (%s)\n' "alloc counter" "A" "B" "$row"
      alloc_table "$WL/alloc/A_$row.txt" "$WL/alloc/B_$row.txt"
      echo
    done
  } > "$HOME/results.txt"
  tar -C "$WL/diffs" -czf "$HOME/diffs.tgz" .
  echo "==> wrote $HOME/results.txt and $HOME/diffs.tgz"
}

if [ -n "${BENCH_REMOTE_LIB_ONLY:-}" ]; then return 0; fi

# ── main ─────────────────────────────────────────────────────────────────────
if [ "${1:-}" = "--gc" ]; then
  shift
  : "${1:?tree tarball}" "${2:?sha}" "${3:?arms}"
  gc_main "$@"
  exit $?
fi

if [ "${1:-}" = "--workloads" ]; then
  shift
  : "${1:?base tarball}" "${2:?head tarball}" "${3:?base sha}" "${4:?head sha}"
  workloads_main "$@"
  exit $?
fi

BASE_TAR="${1:?base tarball}"
HEAD_TAR="${2:?head tarball}"
BASE_SHA="${3:?base sha}"
HEAD_SHA="${4:?head sha}"
ROUNDS="${BENCH_ROUNDS:-9}"

cd "$HOME"
install_packages

echo "==> extracting"
rm -rf base head
mkdir base head
tar -xf "$BASE_TAR" -C base
tar -xf "$HEAD_TAR" -C head

check_clang base

echo "==> building A (base's seed and runtime) and B (head's)"
build_seed_compiler base A
build_seed_compiler head B

echo "==> IR identity"
IR_LINES=""
for input in base head; do
  ./A --emit-ir "$input/stdlib" "$input/stdlib/compiler/compile_driver.sprout" > "ir_A_$input.ll"
  ./B --emit-ir "$input/stdlib" "$input/stdlib/compiler/compile_driver.sprout" > "ir_B_$input.ll"
  if cmp -s "ir_A_$input.ll" "ir_B_$input.ll"; then verdict="identical IR"; else verdict="IR DIFFERS"; fi
  IR_LINES="$IR_LINES$(printf 'A vs B compiling %-4s compiler: %s' "$input" "$verdict")
"
done

WORK_ARGS=(--emit-ir base/stdlib base/stdlib/compiler/compile_driver.sprout)
run_timed() { # run_timed <A|B> <time-file>
  local err="$2.err"
  if ! /usr/bin/time -v -o "$2" "./$1" "${WORK_ARGS[@]}" > /dev/null 2> "$err"; then
    cat "$err" >&2
    echo "bench_vm_remote: compiler $1 failed on the timed workload" >&2
    return 1
  fi
}

wait_load_settle

echo "==> timing ($ROUNDS interleaved rounds)"
LOAD_BEFORE="$(cut -d' ' -f1-3 /proc/loadavg)"
LOAD_BUSY="$(awk '{ print ($1 > 0.5) ? 1 : 0 }' /proc/loadavg)"
: > walls_A; : > walls_B; : > rss_A; : > rss_B
ROUND_LINES=""
r=1
while [ "$r" -le "$ROUNDS" ]; do
  if [ $((r % 2)) -eq 1 ]; then order="A B"; else order="B A"; fi
  for x in $order; do
    run_timed "$x" "time_$x.txt"
    time_wall_secs "time_$x.txt" >> "walls_$x"
    time_rss_kb "time_$x.txt" >> "rss_$x"
  done
  ROUND_LINES="$ROUND_LINES$(printf 'round %2d  order %s  A %8s s  B %8s s' "$r" "$(echo "$order" | tr -d ' ')" "$(tail -n1 walls_A)" "$(tail -n1 walls_B)")
"
  r=$((r + 1))
done
LOAD_AFTER="$(cut -d' ' -f1-3 /proc/loadavg)"

echo "==> allocation counters"
SPROUT_DEBUG_ALLOC=1 ./A "${WORK_ARGS[@]}" > /dev/null 2> alloc_A.txt
SPROUT_DEBUG_ALLOC=1 ./B "${WORK_ARGS[@]}" > /dev/null 2> alloc_B.txt

rss_median_mib() { sort -n "$1" | awk '{ a[NR] = $1 } END {
  m = (NR % 2) ? a[(NR + 1) / 2] : (a[NR / 2] + a[NR / 2 + 1]) / 2
  printf "%.1f\n", m / 1024 }'; }

{
  echo "base  $BASE_SHA"
  echo "head  $HEAD_SHA"
  echo "cpus  $(nproc)"
  echo "model $(lscpu | awk -F: '/Model name/ { gsub(/^ +/, "", $2); print $2; exit }')"
  echo "uname $(uname -r)"
  echo "clang $(clang --version | head -n1)"
  echo "load before  $LOAD_BEFORE"
  echo "load after   $LOAD_AFTER"
  if [ "$LOAD_BUSY" -eq 1 ]; then echo "WARNING: load ${LOAD_BEFORE%% *} at start, machine not quiet"; fi
  echo
  printf '%s' "$IR_LINES"
  echo
  echo "workload: compile base's compiler ($ROUNDS rounds, odd rounds A then B, even rounds B then A)"
  printf '%s' "$ROUND_LINES"
  echo
  printf '%-12s %10s %10s\n' "wall (s)" "A" "B"
  printf '%-12s %10s %10s\n' "median" "$(stat_median < walls_A)" "$(stat_median < walls_B)"
  printf '%-12s %10s %10s\n' "min" "$(stat_min < walls_A)" "$(stat_min < walls_B)"
  printf '%-12s %10s %10s\n' "max" "$(stat_max < walls_A)" "$(stat_max < walls_B)"
  printf '%-12s %10s %10s\n' "med RSS MiB" "$(rss_median_mib rss_A)" "$(rss_median_mib rss_B)"
  echo
  printf '%-16s %14s %14s\n' "alloc counter" "A" "B"
  alloc_table alloc_A.txt alloc_B.txt
} > "$HOME/results.txt"
echo "==> wrote $HOME/results.txt"
