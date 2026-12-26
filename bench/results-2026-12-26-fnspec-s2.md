# `fnspec` for captureless lambdas: bench, growth and B_p — 2026-12-26

`just bench-fn-args` with `FNSPEC=1` (`bench/fn_args/`), plus the compiler's own growth with the pass
on. Closure-specialisation S2 ([closure-specialisation-v0.md](../docs/closure-specialisation-v0.md)
§4.4, §6). Not a gate. The pass is default-off (`SPROUT_OPT_ON=fnspec`).

Machine: Apple M3 Pro, macOS 15.7, native run. Load average 11–12 from other processes the whole
time (one earlier run 8–9, another 25), so read ratios within a run, not across runs: `fm_lambda`
is not touched by the pass and still moved 198 to 229 ms between the two runs below.

Compiler: stage 2 built from the committed seed's stage 1 with these sources. The seed predates the
pass, so every number here uses stage 2 (`SPROUT_STAGE1=build/compile_driver_bin_stage2`). Both
bench builds and both compiler builds come from the same stage 2, pass off and on.

## Bench

`fm_lambda0` is `list_filter_map(\n -> checked_index(n, grid_bound), cs)` with a top-level
`let grid_bound = 1000000`: no capture, same checksum as `fm_direct` (23987989). It runs at
w = 1000 only. 1000 x 1000 grid, wall time per run, median of 7 rounds, order alternating per
round. `fm_direct` is timed in both `fm` pairs, so its median is over 14 runs.

Pass off, then on (second run of each, the one the IR check ran against):

| pair | pass | lambda ms | direct ms | gap ms | ratio |
|---|---|---:|---:|---:|---:|
| `fm_lambda` (capture) | off | 198.1 | 151.7 | 46.4 | 1.31 |
| `fm_lambda` (capture) | on | 229.0 | 155.0 | 74.0 | 1.48 |
| `fm_lambda0` | off | 192.0 | 151.7 | 40.3 | 1.27 |
| `fm_lambda0` | on | 160.9 | 155.0 | 5.9 | 1.04 |
| `fold_lambda` (capture) | off | 98.7 | 70.2 | 28.5 | 1.41 |
| `fold_lambda` (capture) | on | 100.8 | 70.0 | 30.8 | 1.44 |

`fm_lambda0` closes 34 of 40 ms of its gap to direct recursion (85%); `fm_lambda` and `fold_lambda`
capture, so the pass declines them (`captures`) and their rows differ only by noise. The first run
of the same commands, at load 8–9, with the pass on built uncapped (`B_p` large): `fm_lambda0`
261.8 off against 171.6 on (direct 174.5 and 164.3: gap 87.3 to 7.3, ratio 1.50 to 1.04);
`fm_lambda` 227.2 / 215.5; `fold_lambda` 113.4 / 105.7. The off value of 261.8 is an outlier.

IR check: with the pass off, the 12 earlier checks hold and one new one passes (13): the
`fm_lambda0` lambda calls the boxed `checked_index`. With `FNSPEC=1`, that one is replaced by the
five below (17). All pass.

| `fm_lambda0` with the pass on | IR |
|---|---|
| call site | `main.cells_lambda0` calls `list_filter_map$fn_0_main_cells_lambda0_lam0` once; no closure is built |
| copy | `list_filter_map_go$fn_0_main_cells_lambda0_lam0` calls `main.cells_lambda0$lam0_worker` once, makes no indirect call, allocates no `Just` |
| worker | `main.cells_lambda0$lam0_worker` calls `checked_index_worker`; allocates no `Just` |

The bench's `B_p`: 808 live nodes, so the share is 22 nodes; the floor (`B_g`, 200) applies and
the chain, 36 nodes, is admitted.

## Compiler growth

`compile_driver.sprout` compiled by stage 2, pass off and on, linked at `-O2` with the three
`runtime/*.c`. "Text" is the `__text` section of `size -m` (machine code, the column the 2% is
read against); the page-rounded `__TEXT` segment of plain `size` moves in 16 KiB steps and is
listed for reference.

| | off | on, no cap | on, capped |
|---|---:|---:|---:|
| `__text` bytes | 3,317,116 | 3,472,508 (+155,392, +4.68%) | 3,370,940 (+53,824, +1.62%) |
| `__TEXT` sections total | 3,810,608 | 3,981,344 (+4.48%) | 3,867,080 (+1.48%) |
| `__TEXT` segment (`size`) | 3,817,472 | 3,997,696 (+4.72%) | 3,883,008 (+1.72%) |
| binary file bytes | 4,705,656 | 4,980,280 (+5.84%) | 4,798,648 (+1.98%) |
| IR lines | 711,858 | 751,627 (+5.59%) | 726,345 (+2.03%) |
| nodes added (`SPROUT_OPT_STATS=1`, `added=`) | | 12,054 | 4,286 |
| calls admitted (of 586 live calls S2 can copy) | | 586 | 275 |
| calls declined `budget_p` | | 0 | 311 |
| `copy` lines | | 1,005 | 420 |
| nodes the pass counts for its copies | | 14,978 | 5,124 of 5,142 |

Declined before the cap: 600 `captures`, 2 `ambiguous`.

### r and the share

- r = Δ`__text` / Δnodes added = 155,392 / 12,054 = **12.89 bytes per node** (capped: 53,824 /
  4,286 = 12.56).
- T = 3,317,116. 2% of T = 66,342 bytes, so 66,342 / 12.89 = 5,146 nodes.
- N = 188,353, the live nodes as the pass counts them (the census's `program_nodes`).
- share = 5,146 / 188,353 = 0.02732, stored as **273 parts per ten thousand**
  (`fnspec.program_share`). B_p = floor(188,353 x 273 / 10,000) = 5,142 nodes.

The pass's budget counts the nodes of everything it copies, lambda bodies included (14,978 for the
uncapped run); `added=` counts the change in the program, where a lifted lambda moves and does not
grow it (12,054). Per budget node r is 155,392 / 14,978 = 10.37, so the same 2% would allow a
share of about 339. The cap is set from `added=` as specified, so it is the tighter of the two.

The cap admits the hot sites first. The compiler has 77 live hot `ok` sites: 45 are admitted, 32 are declined
for `captures`, and `budget_p` declines none.

B_p is never below `B_g`: a small program's share is under one chain (the bench's 22 nodes, a
fixture's 1 to 9), and the share alone declined every call in them.

## Compile time

`compile_driver.sprout` through stage 2, `--emit-ir`, median of 7 alternating runs (user + sys; wall
in brackets), load 10–12:

| | off | on (capped) | delta |
|---|---:|---:|---:|
| seconds | 6.19 (6.40) | 6.96 (7.51) | +0.77 (+1.11), +12% |

The on run includes the pass's extra `lower_program` and dead-declaration elimination (to know
which calls are live), the census's node count, the copying, and downstream compilation of 2% more
IR. Not priced apart. As a proxy, `--phase fn-census` (which runs the same lowering, elimination and
count) takes 3.9 s user against 3.45 for `--phase lower` and 3.15 for `--phase check` (3 runs each),
so about 0.45 s of the 0.77 is analysis the pass repeats. An earlier uncapped, loaded measurement
(3 runs, load 13–25) showed +1%; it was noise. The pass is default-off, so this is a cost
only when it is turned on.
