# `fnspec` on by default: bench, growth and compile time — 2026-12-27

`bench/fn_args/` with the pass on (the default) and off (`FNSPEC=0`, `SPROUT_OPT_OFF=fnspec`), the
compiler's own growth, and what the pass costs the compiler. Closure-specialisation S4
([closure-specialisation-v0.md](../docs/closure-specialisation-v0.md) §4.4, §6). Not a gate.

Machine: Apple M3 Pro, macOS 15.7.5, native run. The machine was loaded by other processes the
whole time: the 1-minute load average was 8 to 57 across the runs below (each table gives it).
Read ratios within a run, not across runs. Wall time is the least reliable column; user + sys is
steadier but not immune.

Compiler: stage 2 built from the committed seed's stage 1 with the working tree's sources
(`just build-stage2`). Stage 2 runs `fnspec` by default. `program_share` is 273 and
`max_chain_nodes` 200, both unchanged from S3. Sources: master at `d2fc147f9` plus this change. `SPROUT_STAGE1=build/compile_driver_bin_stage2` for
the bench.

**Pass order.** `scalar_copies` runs before `fnspec` (docs/closure-specialisation-v0.md §4.1). The
compiler growth and trace tables, and the bench check at the end ("Bench, `scalar_copies` before
`fnspec`"), are measured with that order. The run-time, compile-cost, `test-stdlib-compiler-stage1`,
six-run bench and `bench/optpasses` sections were measured with `fnspec` before `scalar_copies`
and have not been repeated.

## Acceptance (§6)

| Number | Result | Verdict |
|---|---|---|
| The BFS-shaped `fm_lambda` pair closes at least half its gap to `fm_direct` | closes 100%, 104%, 104%, 124%, 87% and 84% of the gap in six runs before the reorder (minimum 84%); 89% in the one run after it (3 rounds, load 14) | **met** |
| `__text` of the compiler grows at most 2% | +1.49% (+51,136 bytes) | **met** |
| The stripped compiler binary grows at most 2% | +1.78% (+75,568 bytes) | **met** |
| `program_share` stays 273 | unchanged (`fnspec.program_share = 273`; the diff against HEAD does not touch it) | **met** |

The binary file with symbols grows +2.03%. It is not an acceptance line.

## Compiler growth

`stdlib/compiler/compile_driver.sprout` emitted by stage 2, default and `SPROUT_OPT_OFF=fnspec`,
linked with `clang -O2 <ll> runtime/*.c -framework Security -framework CoreFoundation`, then copied
and `strip`ped. "Text" is the `__text` section of `size -m`.

| | off | on | delta |
|---|---:|---:|---:|
| `__text` bytes | 3,422,984 | 3,474,120 | +51,136, **+1.49%** |
| stripped binary bytes | 4,239,008 | 4,314,576 | +75,568, **+1.78%** |
| binary file bytes | 4,842,488 | 4,940,584 | +98,096, +2.03% |
| `__TEXT` sections total | 3,928,435 | 3,982,427 | +53,992, +1.37% |
| `__TEXT` segment (`size`) | 3,932,160 | 3,997,696 | +65,536, +1.67% |
| `__unwind_info` | 66,232 | 67,560 | +1,328 |
| `__eh_frame` | 196,104 | 197,632 | +1,528 |
| `__LINKEDIT` segment | 884,736 | 917,504 | +32,768 |
| symbols (`nm \| wc -l`) | 11,011 | 11,281 | +270 |
| IR lines | 734,945 | 748,678 | +13,733, +1.87% |

`SPROUT_TRACE_FNSPEC=1 SPROUT_OPT_STATS=1` on the same compile:

| | count |
|---|---:|
| calls admitted (`site` lines) | 270 |
| calls declined | 929: 927 `budget_p`, 2 `ambiguous` |
| `copy` lines | 415 |
| `unannotated` lines | 0 |
| budget line | `5289 of 5303 nodes (194273 live)` |
| nodes added (`[opt] fnspec`) | 4,480 |
| nodes `scalar_copies` adds (`[opt] scalar`), pass off / on | 22 / 22 |

Bytes of `__text` per node added: 51,136 / 4,480 = 11.41. The `__text` growth is the figure the
2% is read against, as in S2 and S3. The off column is larger than in the earlier runs because the
compiler's own source has grown since.

The equality check of the earlier run (stage 2 and the binary it emitted agreeing byte for byte)
was not repeated for this build.

## Run time of the pass-built compiler

The "on" and "off" binaries above, each compiling `stdlib/compiler/compile_driver.sprout` with
`--emit-ir` in the default environment (so each runs `fnspec`), interleaved on, off, on, off, ...,
9 pairs (`/usr/bin/time -p`). Load average before and after: 57.5 / 36.2 / 27.7 and 44.9 / 43.9 /
36.3.

| | binary | min | median |
|---|---|---:|---:|
| wall s | built with the pass | 15.52 | 21.32 |
| wall s | built without | 14.80 | 20.44 |
| user + sys s | built with the pass | 9.36 | 10.03 |
| user + sys s | built without | 9.14 | 10.23 |

User + sys: +2.4% at the minimum, -2.0% at the median. The sign changes between the two
statistics, and the wall times of single runs range from 14.8 to 50.2 s under the load, so this
does not separate the two binaries. §6 sets no target for it; specialisation-v0 M2 read the same
comparison against a 2.2% noise floor.

## Compile-time cost of the pass

One binary (the "on" binary), default environment against `SPROUT_OPT_OFF=fnspec`, interleaved,
9 pairs, the same compile. Load average before and after: 48.4 / 44.6 / 36.6 and 29.1 / 36.1 / 35.5.

| | env | min | median |
|---|---|---:|---:|
| wall s | default (pass on) | 15.74 | 19.01 |
| wall s | `SPROUT_OPT_OFF=fnspec` | 14.14 | 18.12 |
| user + sys s | default (pass on) | 9.32 | 10.13 |
| user + sys s | `SPROUT_OPT_OFF=fnspec` | 8.41 | 9.07 |

User + sys: +10.8% at the minimum, +11.7% at the median; wall: +11.3% and +4.9%. `on` is higher
than `off` in user + sys in all nine pairs (the `off` values are 8.41 to 10.34, the `on` values
9.32 to 10.53; the ranges overlap). The delta holds the pass's
analysis, its copies and the compilation of 1.87% more IR; not priced apart. S3 measured +6.1%
on user + sys over 5 runs and S2 +12% over 7, at other loads.

## `just test-stdlib-compiler-stage1`

The recipe is `bootstrap-from-seed` plus `_test-stdlib build/compile_driver_bin_stage1
tests/stdlib/compiler`. Its body was run as `just _test-stdlib build/cd_s4_on tests/stdlib/compiler`,
`cd_s4_on` being a copy of the "on" binary, once with the default environment and once with
`SPROUT_OPT_OFF=fnspec` exported (checked to reach the recipe through `mise exec`). The suite has
207 files.

| run | result | wall | load average (start, end) |
|---|---|---:|---|
| default (pass on) | All suites PASSED | 538 s | 33.2 → 25.7 |
| `SPROUT_OPT_OFF=fnspec` | All suites PASSED | 681 s | 22.0 → 41.2 |

Both pass. The times are not comparable: the load differed by a factor of two to three between
them, and the slower run is the pass-off one. Each run was done once. S2's `spec` flip measured
109 to 110 s off and 111 to 126 s on for this recipe (specialisation-v0.md §7 M2).

## Bench

`bench/fn_args/bench.sh 7` (median of 7 rounds, order alternating per round, w = 1000), six runs,
each one pass-off run (`FNSPEC=0`) and then one pass-on run, in alternation. `fm_lambda` is
`list_filter_map(\n -> checked_index(n, bound), candidates(i, w))`: it captures `bound`.
`fm_lambda0` captures nothing. `fold_lambda` is `list_fold` with a placeholder that captures
`bound` and `vals`. Checksums match in every pair (23987989). No run was dropped. Run 1's pass-off
run ran at load 38.6 and its `fm_direct` took 295.7 ms against 154 to 174 ms in the others; it is
kept, and its gap (253.6 ms) is the largest. Wall ms; gap is lambda minus direct; closed is
(off gap - on gap) / off gap of the same run number. Load is the 1-minute average printed when
the timed section started.

### `fm_lambda` (capture)

| run | load off / on | off lambda | off direct | off gap | on lambda | on direct | on gap | closed |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| 1 | 38.6 / 36.1 | 549.3 | 295.7 | 253.6 | 167.7 | 167.3 | 0.4 | 100% |
| 2 | 30.8 / 25.5 | 202.2 | 154.1 | 48.1 | 158.9 | 160.6 | -1.8 | 104% |
| 3 | 21.5 / 17.5 | 222.6 | 174.5 | 48.1 | 162.4 | 164.5 | -2.1 | 104% |
| 4 | 15.4 / 13.6 | 203.6 | 162.0 | 41.5 | 158.9 | 168.7 | -9.9 | 124% |
| 5 | 12.0 / 11.3 | 207.4 | 159.3 | 48.1 | 165.8 | 159.6 | 6.2 | 87% |
| 6 | 10.7 / 9.9 | 218.2 | 171.8 | 46.3 | 165.5 | 158.2 | 7.3 | 84% |

### `fm_lambda0` (no capture)

| run | off lambda | off gap | on lambda | on gap | closed |
|---|---:|---:|---:|---:|---:|
| 1 | 487.5 | 191.8 | 171.3 | 4.0 | 98% |
| 2 | 194.1 | 40.0 | 169.0 | 8.4 | 79% |
| 3 | 210.7 | 36.3 | 178.9 | 14.4 | 60% |
| 4 | 218.4 | 56.4 | 162.8 | -6.0 | 111% |
| 5 | 208.0 | 48.7 | 172.9 | 13.3 | 73% |
| 6 | 203.8 | 32.0 | 162.1 | 3.9 | 88% |

### `fold_lambda` (captures `bound` and `vals`)

| run | off lambda | off direct | off gap | on lambda | on direct | on gap | closed |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1 | 142.6 | 116.4 | 26.2 | 70.5 | 70.0 | 0.5 | 98% |
| 2 | 97.9 | 72.1 | 25.8 | 70.8 | 72.3 | -1.5 | 106% |
| 3 | 114.3 | 74.6 | 39.7 | 73.0 | 72.1 | 0.9 | 98% |
| 4 | 102.1 | 70.5 | 31.6 | 69.8 | 72.2 | -2.5 | 108% |
| 5 | 105.7 | 73.4 | 32.3 | 78.5 | 76.6 | 1.8 | 94% |
| 6 | 115.0 | 92.3 | 22.7 | 73.0 | 80.9 | -7.9 | 135% |

Every pair against its acceptance line: the BFS-shaped `fm_lambda` pair closes 84% to 124% of its
gap (the line is 50%), in all six runs. With the pass on, its ratio to direct recursion is 1.00,
0.99, 0.99, 0.94, 1.04 and 1.05. `fm_lambda0` closes 60% to 111% and `fold_lambda` 94% to 135%
(no acceptance line). The values over 100% are within the run-to-run noise of the direct loop
(`fm_direct` on 158 to 169 ms).

### `fm_lambda_gen` (an unannotated capture)

`fm_lambda_gen` against `fm_lambda_tag` (the same holder written at `tag: Int`), gen minus tag,
wall ms of the pair medians, pass on: -41.8 (run 1, load 36), -4.1, +4.9, +3.7, +7.2, +3.8. The pass-on
`fm_lambda_gen` against `fm_lambda`: -0.6, +13.9, +8.2, +10.1, +12.4, +6.2. The pass off: `gen`
minus `tag` -17.4 to +15.5 and `gen` minus `fm_lambda` -52.6 to +24.5. S3 priced the unannotated
capture in detail (about 4 ms, 2 to 3%, by the minimum); this run does not repeat that, and
the pair medians alone do not resolve it.

### IR check

`bench.sh` checks the emitted IR of each path before it times anything. Pass off (`FNSPEC=0`): 15
checks, all `ok`, in each of the six runs. Pass on: 36 checks, all `ok`, in each of the six runs.
With the pass on, no lambda site builds a closure, each copy calls the lifted lambda directly, and
none allocates a `Just`; with it off, each lambda is a closure called through `list_filter_map_go`
and `list_fold_go`.

### Bench, `scalar_copies` before `fnspec`

`bench/fn_args/bench.sh 3` against the rebuilt stage 2 (`SPROUT_STAGE1=build/compile_driver_bin_stage2`),
once with `FNSPEC=0` and once with the default, one after the other. The load average was 14.1
at the start of the first and 14.3 at the start of the second, so the absolute times are noisy: the
direct loop took 212.0 ms in one run and 304.5 ms in the other. Checksums match (23987989).
IR check: 15 of 15 `ok` with `FNSPEC=0`, 36 of 36 `ok` with the pass on.

| pair | off lambda | off direct | off gap | on lambda | on direct | on gap | closed |
|---|---:|---:|---:|---:|---:|---:|---:|
| `fm_lambda` vs `fm_direct` | 399.9 | 212.0 | 187.9 | 324.7 | 304.5 | 20.1 | 89% |
| `fm_lambda0` vs `fm_direct` | 307.9 | 212.0 | 96.0 | 331.5 | 304.5 | 27.0 | 72% |
| `fold_lambda` vs `fold_direct` | 144.7 | 151.0 | -6.3 | 116.5 | 165.8 | -49.3 | no gap off |

One run does not replace the six-run table above; it shows the BFS-shaped pair still closes more
than half its gap, and that every emitted-IR check holds with the new order.

## `bench/optpasses/bench.sh`

`bench/optpasses/bench.sh fnspec` as committed reads `build/compile_driver_bin_stage1`, which is the
seed's stage 1 and has no `fnspec`, so no row changes: 0 nodes added on every program, `IR-on` equal
`IR-off`, and the script prints its own note that the pass did nothing. The same script with only
the compiler path changed to stage 2 (a copy outside the repository) works and shows the pass, 4
runs per timing, minimum reported, load average 8.4 at the start:

| program | nodes | removed | added | IR-on | IR-off | cc-on s | cc-off s | run-on s | run-off s |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| astar | 8,413 | 0 | 0 | 1,959 | 1,959 | 0.16 | 0.14 | 0.01 | 0.01 |
| nqueens | 6,622 | 0 | 42 | 1,264 | 1,273 | 0.15 | 0.16 | 1.42 | 1.49 |
| math_transcendental | 8,803 | 0 | 0 | 3,635 | 3,635 | 0.16 | 0.20 | 0.17 | 0.19 |
| unboxed_read | 7,872 | 0 | 0 | 858 | 858 | 0.30 | 0.24 | 0.05 | 0.04 |
| digit_recognizer | 13,860 | 0 | 82 | 7,260 | 7,086 | 0.52 | 0.72 | 0.37 | 0.49 |
| compile_driver | 206,765 | 0 | 4,380 | 729,775 | 716,404 | 7.65 | 6.68 | | |

The harness reports the pass's `added=` for the two programs where it fires and the compiler's
4,380, which was the figure of the earlier order (4,480 with `scalar_copies` first, above).
