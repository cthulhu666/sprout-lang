#!/usr/bin/env bash
# GC trigger arms × workloads × minors — docs/gc-byte-trigger-v0.md §5, docs/gc-trigger-v0.md §9.
#
# One run per row, one at a time, arms interleaved per rep (order rotated each rep) so drift lands on
# every arm. Nothing is pinned: no SPROUT_GC_THRESHOLD, and minors are a column (MINORS), not a
# constant. Both axes on every row: wall, peak RSS and (macOS) peak footprint from a run with no
# debug output, and collections, minors, majors, GC ms from a second run with SPROUT_DEBUG_GC=1.
#
#   bench/gc_trigger/measure.sh [reps] [workload...] > rows.txt     # summarise: summarize.sh rows.txt
#
# Arms (ARMS, space separated), each `name[=<runtime dir>][+VAR=val[,VAR=val...]]`:
#   master   the runtime of MASTER_REF (default master), exported with git archive
#   branch   this checkout's runtime/
#   name=dir a runtime directory of your own (a base sweep, a patched build)
#   +VAR=val environment for that arm only, e.g. branch+SPROUT_GC_UNSCANNED_WEIGHT=1
# Every arm links the same IR, so the arms differ only in the runtime.
# MINORS: `on` (default collector) and/or `off` (SPROUT_GC_MINOR=0); default "on off".
# GC_REPS: how many reps also get the SPROUT_DEBUG_GC pass (default 3); later reps print `-`.
# Workloads: see `workload_spec`. `compiler` is the seed compiler emitting stdlib/compiler/ast_to_ir.sprout;
# `galaxy` and `system` are two scenes of a game checkout (GAME_DIR, GAME_CATALOG; a display and a GPU).
# GC cost for the game is per allocation, because its allocation volume varies several-fold per run.
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
OUT="${OUT:-${TMPDIR:-/tmp}/sprout_gc_trigger}"
REPS="${1:-3}"; shift || true
WORKLOADS=("$@"); [ ${#WORKLOADS[@]} -gt 0 ] || WORKLOADS=(compiler)
ARMS="${ARMS:-master branch}"
MINORS="${MINORS:-on off}"
GC_REPS="${GC_REPS:-3}"
MASTER_REF="${MASTER_REF:-master}"
# Game cycles before this are the catalog load, not the steady state.
GAME_SKIP=16
mkdir -p "$OUT/arm" "$OUT/ir" "$OUT/logs"

case "$(uname -s)" in
  Darwin) TIME_FLAG=-l; LINK_EXTRA=(-framework Security -framework CoreFoundation) ;;
  *)      TIME_FLAG=-v; LINK_EXTRA=(-lm -lpthread) ;;
esac
COMPILER="$REPO/build/compile_driver_bin_stage1"
[ -x "$COMPILER" ] || { echo "ERROR: $COMPILER missing; run: just bootstrap-from-seed" >&2; exit 1; }

# <workload> -> "<source>|<kind>" and sets WL_ARGS. kind: ok (exit 0 expected) or any (a known trap).
WL_ARGS=()
workload_spec() {
  WL_ARGS=()
  case "$1" in
    compiler)         WL_ARGS=(--emit-ir "$REPO/stdlib" "$REPO/stdlib/compiler/ast_to_ir.sprout")
                      echo "bootstrap/compile_driver.ll|ok" ;;
    churn_bytes)      echo "bench/gc_bytes/churn_bytes.sprout|ok" ;;
    churn_string)     echo "bench/gc_bytes/churn_string.sprout|ok" ;;
    churn_builder)    echo "tests/gc_bytes/test_gc_builder_churn.spr|ok" ;;
    churn_vec)        echo "tests/gc_bytes/test_gc_vec_churn.spr|ok" ;;
    mutvec_int)       echo "bench/gc_bytes/live_mutvec_int.sprout|ok" ;;
    mutvec_list)      echo "bench/gc_bytes/live_mutvec_list.sprout|ok" ;;
    many_strings)     echo "bench/gc_bytes/many_large_strings.sprout|ok" ;;
    big_live)         echo "tests/gc_bytes/test_gc_big_live_buffer.spr|ok" ;;
    big_live_string)  echo "tests/gc_bytes/test_gc_big_live_buffer_string.spr|ok" ;;
    accumulate_256m)  echo "tests/gc_bytes/test_gc_accumulate.spr|ok" ;;
    accumulate_1g)    echo "bench/gc_bytes/accumulate_1g.sprout|ok" ;;
    window)           echo "tests/gc_bytes/test_gc_buffer_window.spr|ok" ;;
    nqueens)          echo "examples/nqueens.sprout|ok" ;;
    gc_roots)         echo "bench/gc_roots/gc_roots_bench.sprout|ok" ;;
    http_log)         echo "bench/http_log_middleware/http_log_middleware_bench.sprout|any" ;;
    math)             echo "bench/math_transcendental/math_transcendental_bench.sprout|ok" ;;
    digit)            echo "examples/digit_recognizer/recognizer.sprout|ok" ;;
    rotate_classes)   echo "bench/gc_trigger/rotate_classes.sprout|ok" ;;
    galaxy|system)    echo "-|game" ;;
    *) echo "ERROR: unknown workload $1" >&2; return 1 ;;
  esac
}

# --- arms -------------------------------------------------------------------------------------
# An arm directory holds runtime/ (sources), obj/ (compiled once), and the links a game checkout
# needs to treat it as SPROUT_ROOT: build/, stdlib/, scripts/. Keyed on the runtime's content.
ARM_NAMES=(); ARM_DIRS=(); ARM_ENVS=()
tree_key() { cat "$1"/*.c "$1"/*.h | cksum | cut -d' ' -f1; }
prepare_arms() {
  local tok name rest envs src key adir
  for tok in $ARMS; do
    envs=""; rest="${tok%%+*}"; [ "$rest" != "$tok" ] && envs="${tok#*+}"
    name="${rest%%=*}"; src=""; [ "$rest" != "$name" ] && src="${rest#*=}"
    if [ -z "$src" ]; then
      src="$OUT/src-$name"
      rm -rf "$src"; mkdir -p "$src"
      case "$name" in
        master) git -C "$REPO" archive "$MASTER_REF" runtime | tar -x -C "$src"; src="$src/runtime" ;;
        *)      mkdir -p "$src/runtime"; cp "$REPO"/runtime/*.c "$REPO"/runtime/*.h "$src/runtime/"; src="$src/runtime" ;;
      esac
    fi
    key=$(tree_key "$src"); adir="$OUT/arm/$key"
    if [ ! -d "$adir/obj" ]; then
      mkdir -p "$adir/runtime" "$adir/obj" "$adir/build"
      cp "$src"/*.c "$src"/*.h "$adir/runtime/"
      local f
      for f in "$adir"/runtime/*.c; do
        clang -c "$f" -O2 -o "$adir/obj/$(basename "$f" .c).o" 2>"$adir/cc.err" \
          || { echo "ERROR: runtime compile failed ($name: $f)" >&2; cat "$adir/cc.err" >&2; rm -rf "$adir/obj"; exit 1; }
      done
      ln -sfn "$REPO/stdlib" "$adir/stdlib"; ln -sfn "$REPO/scripts" "$adir/scripts"
      ln -sfn "$COMPILER" "$adir/build/compile_driver_bin_stage1"
    fi
    ARM_NAMES+=("$name"); ARM_DIRS+=("$adir"); ARM_ENVS+=("${envs//,/ }")
    echo "# arm $name runtime=$key ${envs:+env=$envs}" >&2
  done
}

# <workload> -> $BIN_<arm index> in BINS; builds the IR once, links it against every arm.
BINS=()
build_workload() {
  local w="$1" spec src kind ir key i bin
  spec=$(workload_spec "$w") || exit 1
  src="${spec%%|*}"; kind="${spec##*|}"
  BINS=()
  [ "$kind" = game ] && return 0
  if [ "$src" = bootstrap/compile_driver.ll ]; then ir="$REPO/$src"
  else
    key=$(cat "$COMPILER" "$REPO/$src" | cksum | cut -d' ' -f1); ir="$OUT/ir/$w-$key.ll"
    [ -s "$ir" ] || "$COMPILER" --emit-ir "$REPO/stdlib" --package-root "$REPO" "$REPO/$src" > "$ir" 2> "$OUT/logs/$w.emit.err" \
      || { echo "ERROR: compile failed: $src" >&2; tail -3 "$OUT/logs/$w.emit.err" >&2; rm -f "$ir"; exit 1; }
  fi
  for i in "${!ARM_NAMES[@]}"; do
    key=$(cksum < "$ir" | cut -d' ' -f1)
    bin="$OUT/arm/$(basename "${ARM_DIRS[$i]}")/bin-$w-$key"
    [ -x "$bin" ] || clang "$ir" "${ARM_DIRS[$i]}"/obj/*.o -O2 "${LINK_EXTRA[@]}" -o "$bin" 2> "$OUT/logs/$w.link.err" \
      || { echo "ERROR: link failed: $w ${ARM_NAMES[$i]}" >&2; tail -3 "$OUT/logs/$w.link.err" >&2; exit 1; }
    BINS+=("$bin")
  done
}

# --- readers ----------------------------------------------------------------------------------
# <time output> -> "wall_s rss_mb footprint_mb"
time_fields() {
  if [ "$TIME_FLAG" = -l ]; then
    awk '/ real / { w = $1 } /maximum resident set size/ { r = $1 / 1048576 } /peak memory footprint/ { f = $1 / 1048576 }
         END { printf "%.2f %.1f %.1f\n", w, r, f }' "$1"
  else
    awk -F': ' '/Elapsed \(wall clock\)/ { n = split($2, p, ":"); w = p[n] + (n > 1 ? p[n-1] * 60 : 0) }
                /Maximum resident set size/ { r = $2 / 1024 } END { printf "%.2f %.1f -\n", w, r }' "$1"
  fi
}

# <log> <skip> -> "colls minors majors allocs gc_ms us_per_1k_alloc mean_pause_us max_regions mean_budget_bytes"
# `budget_bytes=` exists in the byte runtime only; master's row has `-`. atexit lines are not collections.
summarise() {
  awk -v skip="$2" '
    /^\[sprout gc\] cycle=/ {
      delete v
      for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
      if (v["cycle"] == 1) { c = mi = ma = a = us = th = reg = 0; nb = 0 }
      if (v["reason"] == "atexit" || v["cycle"] < skip) next
      if (!("alloc_since_gc" in v) || !("elapsed_us" in v)) { print "ERROR: cycle line lacks alloc_since_gc or elapsed_us" > "/dev/stderr"; bad = 1; exit 1 }
      c++; a += v["alloc_since_gc"]; us += v["elapsed_us"]
      if (v["kind"] == "minor") mi++; else if (v["kind"] == "major") ma++
      if ("budget_bytes" in v) { th += v["budget_bytes"]; nb++ }
      if (v["arena_regions"] + v["overflow_regions"] > reg) reg = v["arena_regions"] + v["overflow_regions"]
    }
    END {
      if (bad) exit 1
      if (c == 0) { print "0 0 0 0 0 0 0 0 -"; exit }
      printf "%d %d %d %d %.1f %.1f %d %d %s\n", c, mi, ma, a, us / 1000, (a > 0 ? us * 1000 / a : 0), us / c, reg, (nb > 0 ? sprintf("%d", th / nb) : "-")
    }' "$1"
}

# --- runs -------------------------------------------------------------------------------------
# Environment every run starts from: the tunables unset, then the minors column and the arm's own.
run_env() { # <minors> <arm index> -> sets RUN_ENV
  RUN_ENV=(env -u SPROUT_GC_THRESHOLD -u SPROUT_GC_MINOR -u SPROUT_GC_ADAPT_RATIO -u SPROUT_GC_ADAPT_CAP -u SPROUT_GC_UNSCANNED_WEIGHT)
  [ "$1" = off ] && RUN_ENV+=(SPROUT_GC_MINOR=0)
  if [ -n "${ARM_ENVS[$2]}" ]; then
    local e; for e in ${ARM_ENVS[$2]}; do RUN_ENV+=("$e"); done
  fi
}

run_program() { # <workload> <minors> <arm index> <rep> <kind>
  local w="$1" m="$2" i="$3" rep="$4" kind="$5" tag="$OUT/logs/$1.$2.${ARM_NAMES[$3]}.$4" rc gcf="-" t
  run_env "$m" "$i"
  # An exec'd arm cannot cd; programs that read files read them relative to the repo root.
  (cd "$REPO" && "${RUN_ENV[@]}" /usr/bin/time "$TIME_FLAG" -o "$tag.time" "${BINS[$i]}" ${WL_ARGS[@]+"${WL_ARGS[@]}"} > "$tag.out" 2> "$tag.err")
  rc=$?
  if [ "$rc" != 0 ] && [ "$kind" = ok ]; then
    echo "ERROR: $w ${ARM_NAMES[$i]} minors=$m rep=$rep exited $rc" >&2; tail -3 "$tag.err" >&2; return 1
  fi
  t=$(time_fields "$tag.time")
  if [ "$rep" -le "$GC_REPS" ]; then
    (cd "$REPO" && "${RUN_ENV[@]}" SPROUT_DEBUG_GC=1 "${BINS[$i]}" ${WL_ARGS[@]+"${WL_ARGS[@]}"} > /dev/null 2> "$tag.gc")
    gcf=$(summarise "$tag.gc" 0) || return 1
    rm -f "$tag.gc"
  else gcf="- - - - - - - - -"; fi
  rm -f "$tag.out" "$tag.err"
  echo "$w $m ${ARM_NAMES[$i]} $rep $rc $t $gcf"
}

run_game() { # <scene> <minors> <arm index> <rep>
  : "${GAME_DIR:?set GAME_DIR to the game checkout}"
  : "${GAME_CATALOG:?set GAME_CATALOG to a star catalog directory}"
  local log="$OUT/logs/$1.$2.${ARM_NAMES[$3]}.$4.gc" flags=()
  [ "$1" = system ] && flags=(--system=00232 --ship-view)
  run_env "$2" "$3"
  # `mise exec -- env` so SPROUT_ROOT here wins over one the game checkout's mise config sets.
  (cd "$GAME_DIR" && mise exec -- "${RUN_ENV[@]}" SPROUT_ROOT="${ARM_DIRS[$3]}" SPROUT_AUDIO_MUTE=1 SPROUT_DEBUG_GC=1 \
    SPROUT_GFX_MAX_FRAMES=1200 just run-gfx game/app.sprout "$GAME_CATALOG" ${flags[@]+"${flags[@]}"}) > "$log" 2>&1 \
    || { echo "ERROR: game run failed ($1 ${ARM_NAMES[$3]} $4)" >&2; tail -3 "$log" >&2; return 1; }
  grep -q ' free=' "$log" || { echo "ERROR: $log has no free= field — the game linked another runtime" >&2; return 1; }
  echo "$1 $2 ${ARM_NAMES[$3]} $4 0 - - - $(summarise "$log" "$GAME_SKIP")"
}

prepare_arms
echo "#arms ${ARM_NAMES[*]}"
echo "workload minors arm rep rc wall_s rss_mb footprint_mb colls minors_n majors allocs gc_ms us_per_1k_alloc mean_pause_us max_regions mean_budget_bytes"
NA=${#ARM_NAMES[@]}
for w in "${WORKLOADS[@]}"; do
  spec=$(workload_spec "$w") || exit 1
  kind="${spec##*|}"
  build_workload "$w"
  workload_spec "$w" > /dev/null
  # One discarded run per arm: a fresh binary's first run reads cold.
  if [ "$kind" != game ]; then
    for i in $(seq 0 $((NA - 1))); do
      (cd "$REPO" && "${BINS[$i]}" ${WL_ARGS[@]+"${WL_ARGS[@]}"} > /dev/null 2>&1)
    done
  fi
  for rep in $(seq 1 "$REPS"); do
    echo "# $w rep $rep: $(uptime | sed 's/.*load averages*: //')" >&2
    for m in $MINORS; do
      for k in $(seq 0 $((NA - 1))); do
        i=$(( (k + rep) % NA ))
        case "$kind" in
          game) run_game "$w" "$m" "$i" "$rep" ;;
          *)    run_program "$w" "$m" "$i" "$rep" "$kind" ;;
        esac || exit 1
      done
    done
  done
done
