#!/usr/bin/env bash
# Median table from measure.sh's rows: one line per (workload, minors, arm), then each later arm's
# delta against the workload's first arm, per axis, in percent of the medians.
# A delta carries `>>` (worse) or `<<` (better) when the two arms' min-max ranges do not overlap, so
# an unmarked delta is inside run spread. rc != 0 rows are listed once under their workload.
#
#   bench/gc_trigger/summarize.sh rows.txt
set -uo pipefail
[ $# -eq 1 ] || { echo "usage: $0 rows.txt" >&2; exit 2; }

awk '
function isnum(s) { return s ~ /^-?[0-9.]+$/ }
function put(key, col, v,   n) {
  if (!isnum(v)) return
  n = ++cnt[key, col]; val[key, col, n] = v
}
function sorted(key, col, out,   n, i, j, t) {
  n = cnt[key, col]
  for (i = 1; i <= n; i++) out[i] = val[key, col, i]
  for (i = 2; i <= n; i++) { t = out[i]; for (j = i - 1; j >= 1 && out[j] > t; j--) out[j + 1] = out[j]; out[j + 1] = t }
  return n
}
function med(key, col,   a, n) { n = sorted(key, col, a); if (n == 0) return "-"; return (n % 2) ? a[(n + 1) / 2] : (a[n / 2] + a[n / 2 + 1]) / 2 }
function lo(key, col,   a, n) { n = sorted(key, col, a); return n ? a[1] : "-" }
function hi(key, col,   a, n) { n = sorted(key, col, a); return n ? a[n] : "-" }
function delta(wm, base, arm, col,   b, m, bhi, blo, mhi, mlo, d, mark) {
  b = med(wm SUBSEP base, col); m = med(wm SUBSEP arm, col)
  if (b == "-" || m == "-") return "-"
  bhi = hi(wm SUBSEP base, col); blo = lo(wm SUBSEP base, col)
  mhi = hi(wm SUBSEP arm, col); mlo = lo(wm SUBSEP arm, col)
  d = (b > 0) ? (m - b) * 100 / b : 0
  mark = ""
  if (mlo > bhi) mark = " >>"; else if (mhi < blo) mark = " <<"
  return sprintf("%+.1f%%%s", d, mark)
}
/^#arms / { for (i = 2; i <= NF; i++) order[$i] = i; next }
/^#/ || /^workload / || NF == 0 { next }
{
  w = $1; m = $2; a = $3; wm = w SUBSEP m; key = wm SUBSEP a
  if (!(w in seenw)) { seenw[w] = 1; wl[++nw] = w }
  if (!((w, m) in seenm)) { seenm[w, m] = 1; ml[w, ++nm[w]] = m }
  if (!((wm, a) in seena)) { seena[wm, a] = 1; al[wm, ++na[wm]] = a }
  if ($5 != 0) bad[w] = bad[w] " " a "=" $5
  put(key, "wall", $6); put(key, "rss", $7); put(key, "fp", $8)
  put(key, "colls", $9); put(key, "min", $10); put(key, "maj", $11); put(key, "gc", $13)
}
END {
  for (x = 1; x <= nw; x++) for (y = 1; y <= nm[wl[x]]; y++) {
    wm = wl[x] SUBSEP ml[wl[x], y]
    for (i = 2; i <= na[wm]; i++) { t = al[wm, i]; for (j = i - 1; j >= 1 && ord(al[wm, j]) > ord(t); j--) al[wm, j + 1] = al[wm, j]; al[wm, j + 1] = t }
  }
  print "| workload | minors | arm | n | wall s med (min-max) | RSS MiB | footprint MiB | colls | minors | majors | GC ms |"
  print "|---|---|---|---|---|---|---|---|---|---|---|"
  for (x = 1; x <= nw; x++) {
    w = wl[x]
    for (y = 1; y <= nm[w]; y++) {
      m = ml[w, y]; wm = w SUBSEP m
      for (z = 1; z <= na[wm]; z++) {
        a = al[wm, z]; key = wm SUBSEP a
        printf "| %s | %s | %s | %d | %.2f (%.2f-%.2f) | %s | %s | %s | %s | %s | %s |\n", w, m, a, cnt[key, "wall"],
          med(key, "wall"), lo(key, "wall"), hi(key, "wall"), fmt1(med(key, "rss")), fmt1(med(key, "fp")),
          fmt(med(key, "colls")), fmt(med(key, "min")), fmt(med(key, "maj")), fmt(med(key, "gc"))
      }
    }
    if (bad[w] != "") printf "| %s | nonzero exit:%s | | | | | | | | | |\n", w, bad[w]
  }
  print ""
  print "| workload | minors | arm vs first | wall | RSS | footprint | colls | GC ms |"
  print "|---|---|---|---|---|---|---|---|"
  for (x = 1; x <= nw; x++) {
    w = wl[x]
    for (y = 1; y <= nm[w]; y++) {
      m = ml[w, y]; wm = w SUBSEP m
      for (z = 2; z <= na[wm]; z++) {
        a = al[wm, z]
        printf "| %s | %s | %s | %s | %s | %s | %s | %s |\n", w, m, a, delta(wm, al[wm, 1], a, "wall"),
          delta(wm, al[wm, 1], a, "rss"), delta(wm, al[wm, 1], a, "fp"), delta(wm, al[wm, 1], a, "colls"),
          delta(wm, al[wm, 1], a, "gc")
      }
    }
  }
}
function ord(a) { return (a in order) ? order[a] : 999 }
function fmt1(v) { return (v == "-") ? "-" : sprintf("%.1f", v) }
function fmt(v) { return (v == "-") ? "-" : sprintf("%.0f", v) }
' "$1"
