#!/usr/bin/env bash
# docs/sum-product-v0.md §6: the module `sum` against the hand-written fold and `vec_sum`.
# Two shapes, every variant run ROUNDS times, interleaved: a 1M-element structure (ns per
# element) and an 8-element one (ns per call). BigInt rows use fewer elements, as a BigInt add
# allocates. Prints min, median and spread per row, as bench/min_max/bench.sh does.
#
# usage: bench.sh [rounds]   (default 5)
set -euo pipefail

ROUNDS="${1:-5}"
DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
BIN="$DIR/bin"
OUT="$BIN/samples.tsv"
mkdir -p "$BIN"
: > "$OUT"

cd "$REPO"
mise exec -- just compile-native "$DIR/sum_product_bench.sprout" "$BIN/sum_product_bench" > /dev/null 2>&1

INT_VARIANTS="hand_vec vec_sum imath_vec hand_list imath_list vec_sum_by imath_sum_by_vec \
hand_dbl_vec math_sum_vec generic_imath generic_fold"
BIG_VARIANTS="hand_big_list big_sum_list"

# ns_per_elem for the long shape, ns_per_call for the short one.
sample() { # variant n reps shape metric
  "$BIN/sum_product_bench" "$1" "$2" "$3" \
    | awk -v shape="$4" -v metric="$5" '{
        for (i = 1; i <= NF; i++) { split($i, kv, "="); f[kv[1]] = kv[2] }
        printf "%s %s\t%s\t%s\n", $1, shape, metric, f[metric] }' >> "$OUT"
}

for r in $(seq 1 "$ROUNDS"); do
  echo "==> round $r/$ROUNDS" >&2
  for v in $INT_VARIANTS; do
    sample "$v" 1000000 200 1M ns_per_elem
    sample "$v" 8 20000000 8 ns_per_call
  done
  for v in $BIG_VARIANTS; do
    sample "$v" 10000 100 10k ns_per_elem
    sample "$v" 8 2000000 8 ns_per_call
  done
done

sort -t$'\t' -k1,1 -k2,2 -k3,3g "$OUT" | awk -F'\t' '
  { k = $1 "\t" $2; v[k, ++c[k]] = $3; if (!(k in seen)) { seen[k] = 1; order[++m] = k } }
  END {
    printf "| row | unit | min | median | spread |\n|---|---|---:|---:|---:|\n"
    for (i = 1; i <= m; i++) {
      k = order[i]; n = c[k]; split(k, p, "\t")
      med = (n % 2) ? v[k, (n + 1) / 2] : (v[k, n / 2] + v[k, n / 2 + 1]) / 2
      printf "| %s | %s | %.2f | %.2f | %.1f%% |\n", p[1], p[2], v[k, 1], med, (med - v[k, 1]) * 100 / v[k, 1]
    }
  }'
