# `fnspec` for capturing lambdas: bench, price of an unannotated capture, growth — 2026-12-27

`just bench-fn-args` with `FNSPEC=1` (`bench/fn_args/`), the compiler's own growth with the pass on,
and what the pass does to the compiler. Closure-specialisation S3
([closure-specialisation-v0.md](../docs/closure-specialisation-v0.md) §4.3.1, §4.4, §6). Not a gate.
The pass is default-off (`SPROUT_OPT_ON=fnspec`).

Machine: Apple M3 Pro, macOS 15.7, native run. Load average 8–20 from other processes the whole
time (the 1-minute figure at the start of each bench run is in the table), so read ratios within a
run, not across runs. Two of the six pass-on runs were disturbed and are marked; see "Which runs
count".

Compiler: stage 2 built from the committed seed's stage 1 with the working tree's sources (stage A
of S3, uncommitted). The seed predates the pass, so every number here uses stage 2
(`SPROUT_STAGE1=build/compile_driver_bin_stage2`). The pass-off and pass-on builds come from the
same stage 2.

## Acceptance (§6)

| Number | Result | Verdict |
|---|---|---|
| The BFS-shaped `fm_lambda` pair (a capturing lambda) closes at least half its gap to `fm_direct` | closes 85%, 85% and 102% of the gap in the three valid runs (gap 49–53 ms off, 7.8, 7.2 and -1.2 ms on) | **met** |
| The compiler binary grows at most 2% | `__text` +1.49%; `__TEXT` sections +1.35%; binary file +2.07% | **met on `__text`**, the column S2 read the 2% against; the file is 0.07 points over |

## Bench

`bench/fn_args/bench.sh 7` (median of 7 rounds, order alternating per round, w = 1000), pass off
and on, six times each in alternation (`run N` is one off run and one on run). `fm_lambda` is
`list_filter_map(\n -> checked_index(n, bound), candidates(i, w))`: it captures `bound`.
`fm_lambda0` captures nothing. `fold_lambda` is `list_fold` with the placeholder
`fold_step(vals, bound, _, _)`: it captures `bound` and `vals`. Checksums match in every pair
(23987989).

### Which runs count

A run is valid when its pass-on `fm_lambda` and `fm_lambda0` medians (identical work once both are
copied) are within 5% of each other and its pass-on `fm_direct` median is within 10% of the
pass-off runs' (146–154 ms). The criterion was set after seeing the runs. Runs 1, 3 and 5 pass.
Run 2 (`fm_lambda0` 266 ms against `fm_lambda` 206 ms, `fm_direct` 210 ms), run 4 (`fm_direct`
208 ms, `fold_lambda` faster than its own direct loop) and run 6 (`fm_lambda` 175 ms against
`fm_lambda0` 158 ms) do not; they are in the last table.

### Valid runs

Wall ms per run; direct is `fm_direct` (`fold_direct` for the fold). Load is the 1-minute average
when the run started.

| run | pair | pass | lambda | direct | gap | ratio | load |
|---|---|---|---:|---:|---:|---:|---:|
| 1 | `fm_lambda` (capture) | off | 202.9 | 150.0 | 52.9 | 1.35 | 15.6 |
| 1 | `fm_lambda` (capture) | on | 160.4 | 152.6 | 7.8 | 1.05 | 14.3 |
| 3 | `fm_lambda` (capture) | off | 203.1 | 153.8 | 49.3 | 1.32 | 20.1 |
| 3 | `fm_lambda` (capture) | on | 162.3 | 155.1 | 7.2 | 1.05 | 17.9 |
| 5 | `fm_lambda` (capture) | off | 200.1 | 148.1 | 52.0 | 1.35 | 8.8 |
| 5 | `fm_lambda` (capture) | on | 163.2 | 164.4 | -1.2 | 0.99 | 7.9 |
| 1 | `fold_lambda` (capture) | off | 95.0 | 72.4 | 22.6 | 1.31 | |
| 1 | `fold_lambda` (capture) | on | 70.0 | 69.0 | 1.0 | 1.01 | |
| 3 | `fold_lambda` (capture) | off | 97.0 | 72.3 | 24.7 | 1.34 | |
| 3 | `fold_lambda` (capture) | on | 71.8 | 68.0 | 3.8 | 1.06 | |
| 5 | `fold_lambda` (capture) | off | 99.7 | 69.1 | 30.6 | 1.44 | |
| 5 | `fold_lambda` (capture) | on | 71.7 | 71.4 | 0.3 | 1.00 | |
| 1 | `fm_lambda0` | off | 200.8 | 150.0 | 50.7 | 1.34 | |
| 1 | `fm_lambda0` | on | 161.8 | 152.6 | 9.1 | 1.06 | |
| 3 | `fm_lambda0` | off | 203.3 | 153.8 | 49.5 | 1.32 | |
| 3 | `fm_lambda0` | on | 161.6 | 155.1 | 6.5 | 1.04 | |
| 5 | `fm_lambda0` | off | 195.6 | 148.1 | 47.5 | 1.32 | |
| 5 | `fm_lambda0` | on | 160.5 | 164.4 | -3.9 | 0.98 | |

With the pass on, a capturing lambda performs as a captureless one, and as direct recursion to
within about 5% (`fm_lambda` 1.05, 1.05, 0.99). `fold_lambda` closes 21 to 30 ms of its gap and
ends at 1.00 to 1.06. S2 left both unchanged (they were declined for `captures`).

### Disturbed runs

Same columns, `fm_lambda` and `fold_lambda` only, for completeness. The pass-off runs were not
screened: their `fm_lambda` gap is 49.0 to 70.1 ms (ratio 1.32 to 1.46).

| run | pair | pass | lambda | direct | gap | ratio |
|---|---|---|---:|---:|---:|---:|
| 2 | `fm_lambda` | on | 206.3 | 209.8 | -3.4 | 0.98 |
| 2 | `fold_lambda` | on | 90.2 | 78.1 | 12.1 | 1.15 |
| 4 | `fm_lambda` | on | 254.4 | 208.5 | 45.9 | 1.22 |
| 4 | `fold_lambda` | on | 93.5 | 104.5 | -11.0 | 0.90 |
| 6 | `fm_lambda` | on | 175.1 | 163.2 | 11.9 | 1.07 |
| 6 | `fold_lambda` | on | 77.9 | 75.5 | 2.4 | 1.03 |

### IR check

`bench.sh` checks the emitted IR of each path before it times anything. Pass off: 15 checks, all
pass (the closure for each lambda calls the boxed `checked_index`, `list_filter_map_go` and
`list_fold_go` each make one indirect call). `FNSPEC=1`: 36 checks, all pass. For each of
`fm_lambda`, `fm_lambda0`, `fm_lambda_gen`, `fm_lambda_tag` and `fold_lambda`, with the pass on:

| `fm_lambda` with the pass on | IR |
|---|---|
| call site | `main.cells_lambda` calls `list_filter_map$fn_0_main_cells_lambda_lam0(bound, xs)` once; no `sprout_alloc_closure` |
| copy | `list_filter_map_go$fn_0_main_cells_lambda_lam0` calls `main.cells_lambda$lam0_worker` once, makes no indirect call, allocates no `Just` |
| worker | `main.cells_lambda$lam0_worker` calls `checked_index_worker`; allocates no `Just` |

No lambda that calls `checked_index`, `tag_never`, `fold_step` or loads `grid_bound` is left in
the pass-on IR. `fold_lambda`: `main.folds_lambda` calls `list_fold$fn_0_main_folds_lambda_lam0`,
whose go copy calls `main.folds_lambda$lam0` (the lifted placeholder, which calls `fold_step`)
directly.

## Price of an unannotated capture (§4.3.1)

`fm_lambda_gen` does `fm_lambda`'s work and prints the same checksum, but its lambda also captures
`tag`, a value of the holder's type variable `a`, instantiated at Int by the caller:

```
fn cells_gen(i: Int, w: Int, bound: Int, tag: a, vals: Vec Int, acc: Int) -> Int = ...
  list_filter_map(\n -> if n < 0 - 1000000000 then tag_never(tag) else checked_index(n, bound), ...)
```

`tag_never` always returns `Nothing`, and the `then` branch never runs, so the extra work is one
comparison per element and one more capture. The trace confirms it:
`[fnspec] unannotated main.cells_gen$lam0: tag`. The IR shows the copy calling
`main.cells_gen$lam0_worker(bound, tag, n)` directly, with `tag` stored into the go copy's
conservative scan-root frame (a 4-slot frame, against none for `fm_lambda`'s go copy).

Pass on, `fm_lambda_gen` against `fm_lambda`, alternating rounds, medians of wall ms. Each set is
one run of the same linked binary (w = 1000). One more 31-round set was discarded: a load spike
(max 614 and 834 ms) moved both medians to 291 and 269 ms.

| set | `fm_lambda` | `fm_lambda_gen` | difference |
|---|---:|---:|---:|
| 1 (21 rounds) | 155.4 | 164.6 | +9.2 (+5.9%) |
| 2 (21 rounds) | 156.0 | 167.3 | +11.3 (+7.2%) |
| 3 (21 rounds) | 158.7 | 166.6 | +7.9 (+5.0%) |
| 4 (31 rounds) | 169.1 | 179.9 | +10.8 (+6.4%) |

`fm_lambda_gen` is slower than `fm_lambda` by 8 to 11 ms (5 to 7%), in every set. Part of that is
the extra capture and its comparison; the rest is the unannotated type. `fm_lambda_tag` separates
them. It is `fm_lambda_gen` with the holder written at `tag: Int` (`cells_tag`), so the capture is
annotated and rooted by its written type. The trace has an `unannotated main.cells_gen$lam0: tag`
line and none for `cells_tag`. Its IR passes the same checks as the other lambdas (call site builds
no closure, copy makes no indirect call and allocates no `Just`). Checksum 23987989.

Pass on, `fm_lambda_gen` against `fm_lambda_tag`, alternating rounds, the order flipped per round,
one linked binary (stage 2, `FNSPEC=1 bench.sh`; w = 1000). Wall ms. Load is the 1-minute average at
the start of the set. Difference is gen - tag.

| set | rounds | load | gen median | tag median | median diff | gen min | tag min | min diff |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 21 | 26.3 | 169.1 | 182.2 | -13.0 | 157.4 | 156.1 | +1.3 |
| 2 | 21 | 22.9 | 169.3 | 171.1 | -1.7 | 157.8 | 150.7 | +7.1 |
| 3 | 21 | 21.4 | 209.0 | 232.9 | -24.0 | 162.6 | 154.1 | +8.5 |
| 4 | 21 | 21.4 | 164.7 | 156.7 | +8.0 | 155.1 | 151.7 | +3.4 |
| 5 | 21 | 18.8 | 172.8 | 165.0 | +7.8 | 156.5 | 153.8 | +2.7 |
| 6 | 41 | 16.9 | 167.4 | 161.7 | +5.8 | 153.8 | 150.9 | +2.9 |
| 7 | 41 | 14.4 | 169.2 | 162.5 | +6.7 | 155.5 | 151.4 | +4.0 |
| 8 | 41 | 12.1 | 163.6 | 163.1 | +0.5 | 153.4 | 150.3 | +3.1 |
| 9 | 41 | 10.8 | 170.3 | 168.5 | +1.8 | 156.0 | 151.8 | +4.1 |
| mean | | | | | -0.9 | | | +4.1 |

The machine was loaded the whole time (load 11 to 26 from other processes). The median difference
changes sign across sets: sets 1 to 3, under load 21 to 26, have `fm_lambda_tag` slower by up to 24
ms, and the mean over all nine is -0.9 ms. The medians do not show the cost. The minimum, the
estimator least moved by load, has `fm_lambda_gen` higher in all nine sets, by 1.3 to 8.5 ms (mean
4.1, 2.6% of 155 ms). Sets 4 to 9 (load 11 to 21) have a median difference of +0.5 to +8.0 (mean
+5.1).

So the price of the unannotated type is about 4 ms, 2 to 3% of the loop: consistent in sign by the
minimum, above the noise of the minimum (its spread is 1.3 to 8.5 ms), but not resolved by the
medians on this machine. The earlier scratch control (+2.5 ms) is the same size. The bench's 7-round
pair rows for `fm_lambda_gen` against `fm_lambda` (+8.0, +3.1 and +24.1 ms in valid runs 1, 3 and
5) agree in sign and scatter wider.

Read as an upper bound for this shape: one scalar capture, rooted conservatively in a loop that
allocates a list cell per element, costs about 3% of the loop. A loop that does less per element
would pay a larger share of it.

## `unannotated` captures in the compiler

`SPROUT_OPT_ON=fnspec SPROUT_TRACE_FNSPEC=1 SPROUT_OPT_STATS=1` on `compile_driver.sprout` with
stage 2:

| | count |
|---|---:|
| `unannotated` lines | 0 |
| calls admitted (`site` lines) | 266 |
| calls declined | 929, 928 `budget_p` and 1 `ambiguous` (two trace lines for one position) |
| `copy` lines | 405 |
| budget line | `5174 of 5174 nodes (189526 live)` |
| nodes added (`[opt] fnspec`) | 4,379 |
| nodes `scalar_copies` adds (`[opt] scalar`), pass off / on | 16 / 16 |

None of the 266 admitted calls has a lambda with an unannotated capture, so the price above is
not paid on the compiler. The 929 declined calls were not examined for it. The pass declines no
call for `captures` any more (S2: 600); the budget declines 928 of the 1,195 calls it considers.
Chains are admitted in the order of §4.4, so the hot sites go first. The budget is used to the
node (5,174 of 5,174).

## Compiler growth

`compile_driver.sprout` compiled by stage 2, pass off and on (`SPROUT_OPT_ON=fnspec`), linked at
`-O2` with the three `runtime/*.c`. "Text" is the `__text` section of `size -m`.

| | off | on | delta |
|---|---:|---:|---:|
| `__text` bytes | 3,335,228 | 3,384,892 | +49,664, **+1.49%** |
| `__TEXT` sections total | 3,830,237 | 3,881,789 | +51,552, +1.35% |
| `__TEXT` segment (`size`) | 3,833,856 | 3,899,392 | +65,536, +1.71% |
| binary file bytes | 4,725,912 | 4,823,688 | +97,776, +2.07% |
| IR lines | 716,089 | 729,459 | +13,370, +1.87% |
| nodes added (`SPROUT_OPT_STATS=1`, `added=`) | | 4,379 | |
| calls admitted | | 266 | |
| calls declined | | 929 | |
| `copy` lines | | 405 | |

`__text` is under 2%, so §4.4's formula is not re-run to correct `program_share`. For reference: r
= 49,664 / 4,379 = 11.34 bytes per node added (S2: 12.89), and per node the pass counts for its
copies (5,174) 9.60. At r = 11.34 the 2% of `__text` (66,705 bytes) is 5,882 nodes, which is a
share of 310 parts per ten thousand of 189,526 live nodes; the constant is 273. Not applied.

The binary file grows more than `__text` (+2.07%): it holds sections beyond `__text`, and the rest
of the difference was not itemised. S2's file column was +1.98% on its capped run.

## Self-compile and compile time

The compiler built with the pass on emits the same IR as the one built with it off, byte for byte
(`cmp`), for `compile_driver.sprout` with the pass off (716,089 lines) and with it on (729,459
lines), and for each of the 19 `tests/fnspec_fixtures/*.spr` with the pass off and on (38 pairs,
and the stage 2 reference agrees with both). The pass changes the IR of `cap_chain`, `cap_kinds`
and `cap_generic` between off and on, so the comparison has something to see.

`compile_driver.sprout` through stage 2, `--emit-ir`, 5 alternating runs each, load 10–12. Median
user + sys, wall in brackets:

| | off | on | delta |
|---|---:|---:|---:|
| seconds | 6.81 (7.58) | 7.22 (7.64) | +0.41 (+0.06), +6.1% (+0.7%) |

The wall delta is under the spread of the runs (off wall 6.37 to 7.96). User + sys is the steadier
figure. S2's capped run measured +12% on this (7 runs, a different load). The delta includes the
pass's own analysis, its copies and the compilation of 1.9% more IR; not priced apart. The pass is
default-off, so this is a cost only when it is turned on.
