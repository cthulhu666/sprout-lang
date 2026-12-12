#!/usr/bin/env python3
"""Summarise time.sh output.  usage: sum.py logs/time.log [allocs.txt]
allocs.txt: lines "<workload> <allocations>", for the per-allocation deltas."""
import sys, statistics as st
runs, ups = {}, []
for line in open(sys.argv[1]):
    f = line.split()
    if f and f[0] == "run":
        w, a = f[1], f[2]
        real, user, sys_, cyc, ins = map(float, f[4:9])
        runs.setdefault(w, {}).setdefault(a, []).append((real, user + sys_, cyc, ins))
    elif f and f[0].startswith("uptime"):
        ups.append((f[0], line.split("load averages:")[-1].strip()))
allocs = {}
if len(sys.argv) > 2:
    for line in open(sys.argv[2]):
        f = line.split()
        if len(f) == 2: allocs[f[0]] = float(f[1])
ARMS = ["stock_on", "eager_on", "stock_off", "eager_off", "oracle_off"]
COLS = [("wall s", 0, 1), ("cpu s", 1, 1), ("Gcycles", 2, 1e9), ("Ginstr", 3, 1e9)]
def stat(xs, how): return min(xs) if how == "best" else st.median(xs)
def pct(a, b): return 100.0 * (a - b) / a
for w in sorted(runs):
    R = runs[w]
    n = min(len(v) for v in R.values())
    print(f"== {w}  n={n}" + (f"  allocs={allocs[w]/1e6:.1f}M" if w in allocs else ""))
    for name, i, sc in COLS:
        for how in ("best", "med"):
            vals = "  ".join(f"{a}={stat([x[i] for x in R[a]], how)/sc:.3f}" for a in ARMS if a in R)
            print(f"  {name:8s} {how:4s} {vals}")
    for name, i in (("cycles", 2), ("instr", 3), ("wall", 0)):
        for how in ("best", "med"):
            g = lambda a: stat([x[i] for x in R[a]], how)
            print(f"  {name:6s} {how:4s} GC-off ceiling (stock_off-oracle_off)/stock_off={pct(g('stock_off'), g('oracle_off')):6.2f}%"
                  f"  GC-on (stock_on-eager_on)/stock_on={pct(g('stock_on'), g('eager_on')):6.2f}%"
                  f"  GC-off eager (stock_off-eager_off)/stock_off={pct(g('stock_off'), g('eager_off')):6.2f}%")
    for a in ARMS:
        if a not in R: continue
        c = [x[2] for x in R[a]]; t = [x[0] for x in R[a]]
        print(f"  spread {a:10s} cycles (max-min)/min={100*(max(c)-min(c))/min(c):5.2f}%  wall={100*(max(t)-min(t))/min(t):5.2f}%")
    if w in allocs:
        N = allocs[w]
        for how in ("best", "med"):
            g = lambda a, i: stat([x[i] for x in R[a]], how)
            print(f"  per alloc {how:4s}: on stock-eager {(g('stock_on',2)-g('eager_on',2))/N:6.2f} cyc {(g('stock_on',3)-g('eager_on',3))/N:7.2f} ins"
                  f" | off stock-oracle {(g('stock_off',2)-g('oracle_off',2))/N:6.2f} cyc {(g('stock_off',3)-g('oracle_off',3))/N:7.2f} ins"
                  f" | off stock-eager {(g('stock_off',2)-g('eager_off',2))/N:6.2f} cyc {(g('stock_off',3)-g('eager_off',3))/N:7.2f} ins")
print("== load averages (1, 5, 15 min)")
for tag, la in ups: print(f"  {tag:18s} {la}")
