#!/usr/bin/env bash
# `stdlib.ordmap` (Sprout weight-balanced tree) against the prelude's C-backed `Dict`, per operation
# and key type; every ordmap row also with the `spec` pass off. Rows run interleaved. Prints min,
# median and spread per row, as bench/codepoint_to_string/bench.sh does.
#
# usage: bench.sh build             build bin/spec and bin/nospec (SPROUT_OPT_OFF=spec)
#        bench.sh run [rounds]      run every row (default 9)
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
BIN="$DIR/bin"
OUT="$BIN/samples.tsv"
CHK="$BIN/checks.tsv"
mkdir -p "$BIN"

# impl keys op n iters
ROWS=()
for n in 1000 100000; do
  for impl in dict ordmap; do
    for op in hit miss prefix; do ROWS+=("$impl str $op $n 2000000"); done
    ROWS+=("$impl str insert $n 1000000")
    for keys in int pair; do
      ROWS+=("$impl $keys hit $n 2000000" "$impl $keys insert $n 1000000")
    done
  done
done

case "${1:-}" in
  build)
    cd "$REPO"
    mise exec -- just compile-native "$DIR/ordmap_bench.sprout" "$BIN/spec" > /dev/null
    SPROUT_OPT_OFF=spec mise exec -- just compile-native "$DIR/ordmap_bench.sprout" "$BIN/nospec" > /dev/null
    ;;
  run)
    ROUNDS="${2:-9}"
    : > "$OUT"
    : > "$CHK"
    echo "load: $(uptime | sed 's/.*load averages*: //')" >&2
    for r in $(seq 1 "$ROUNDS"); do
      echo "==> round $r/$ROUNDS" >&2
      for row in "${ROWS[@]}"; do
        impl="${row%% *}"
        variants="spec"
        [ "$impl" = ordmap ] && variants="spec nospec"
        for v in $variants; do
          # shellcheck disable=SC2086
          "$BIN/$v" $row | awk -v v="$v" -v chk="$CHK" '{
            split($NF, t, "="); split($(NF-1), c, "=")
            printf "%s %s %s %s %s\t%s\t%s\n", $1, $2, $3, $4, v, "ns/op", t[2]
            printf "%s %s %s %s %s\t%s\n", $1, $2, $3, $4, v, c[2] >> chk }' >> "$OUT"
        done
      done
    done
    echo "load: $(uptime | sed 's/.*load averages*: //')" >&2
    # Every impl and variant of one (keys, op, n) must return the same checksum.
    awk -F'\t' '{ split($1, f, " "); k = f[2] " " f[3] " " f[4]
                  if (k in want && want[k] != $2) { print "check mismatch: " $1 " = " $2 ", expected " want[k] > "/dev/stderr"; bad = 1 }
                  want[k] = $2 }
                END { exit bad }' "$CHK"
    sort -t$'\t' -k1,1 -k3,3g "$OUT" | awk -F'\t' '
      { k = $1; unit[k] = $2; v[k, ++c[k]] = $3; if (!(k in seen)) { seen[k] = 1; order[++m] = k } }
      END {
        printf "| row | unit | min | median | spread |\n|---|---|---:|---:|---:|\n"
        for (i = 1; i <= m; i++) {
          k = order[i]; n = c[k]
          med = (n % 2) ? v[k, (n + 1) / 2] : (v[k, n / 2] + v[k, n / 2 + 1]) / 2
          printf "| %s | %s | %.1f | %.1f | %.1f%% |\n", k, unit[k], v[k, 1], med, (med - v[k, 1]) * 100 / v[k, 1]
        }
      }'
    ;;
  *)
    echo "usage: bench.sh build | run [rounds]" >&2
    exit 2
    ;;
esac
