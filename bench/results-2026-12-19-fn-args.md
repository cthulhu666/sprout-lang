# A `Maybe`-returning function as an argument — 2026-12-19

`just bench-fn-args` (`bench/fn_args/`), compiler at `ebcc47817` (stage 1 built from the committed
seed), no compiler or runtime change. The before-reference for a closure-specialisation pass
([closure-specialisation-v0.md](../docs/closure-specialisation-v0.md) S0). Not a gate.

Machine: Apple M3 Pro, macOS, native run, load average 4.9–6.3 from other processes, so read
ratios before absolutes. Build: stage-1 `--emit-ir`, `clang -O2` with the three `runtime/*.c` as
separate translation units. Every `SPROUT_*` variable is cleared for the timed runs.

Kernel: all 1000 x 1000 cells; each cell takes four candidate indices (`i-1`, `i+1`, `i-w`,
`i+w`), checks them against the grid size with a top-level `checked_index(n, bound) -> Maybe Int`,
and sums the `Vec Int` values at the ones in range. It has the BFS neighbour step's shape but no
queue, no visited set and no wall hash, and it reads an immutable `Vec`, not a `LinVec`. Every
result is a checksum; A and B of a pair print the same one (23987989) or the run fails. The timed
region includes building the value vector, the same for all paths. Wall time per run, median of 7
rounds, A and B swapping order every round.

## Results

| pair | A: lambda ms | B: direct ms | gap A-B ms | A/B |
|---|---:|---:|---:|---:|
| filter_map: `list_filter_map(\n -> checked_index(n, bound), cs)` against a recursive helper matching `checked_index(n, bound)` | 195.4 | 144.9 | 50.5 | 1.35 |
| fold: `list_fold(fold_step(vals, bound, _, _), …)`, where `fold_step` matches `checked_index(...)`, against a recursive loop doing the same | 97.9 | 67.0 | 30.9 | 1.46 |

With `SPROUT_GC_THRESHOLD=50000000B` (the setting §5.7 used), 7 rounds: filter_map 209.0 / 153.6
ms (gap 55.3, 1.36); fold 94.6 / 67.1 ms (gap 27.5, 1.41). Peak RSS of one run (`fm_lambda`,
`fm_direct`): 60.2 MB, 62.1 MB.

## IR check

`bench.sh` asserts these on the emitted IR before it links; all 12 pass.

| Path | What the IR shows |
|---|---|
| `checked_index` | allocates a boxed `Just` (`sprout_alloc_obj(1, 1)`); `checked_index_worker` (returns `i128`) allocates none |
| filter_map B | `neighbours_direct` calls `checked_index_worker` once, never `checked_index` |
| filter_map A | the lambda calls the boxed `checked_index`, no worker; `list_filter_map_go` makes one indirect call on the closure and names no `checked_index` |
| fold B | `fold_loop` calls the worker once |
| fold A | `fold_step` matches at the call site, so it calls the worker; the placeholder closure calls `fold_step`; `list_fold_go` makes one indirect call on the closure |

The fold pair therefore measures the closure call (arity check, indirect call, environment load,
scan-root push) with no boxed `Just`. The filter_map pair measures that plus the `Just`.

## Against §5.7

[persistent-array-v0.md](../docs/persistent-array-v0.md) §5.7 measured 415 ms (neighbours through
`list_filter_map`) against 335 ms (direct recursion), a gap of 80 ms and a ratio of 1.24, on a
real BFS (a queue, a mutable `LinVec` visited set, walls by hash, 750,001 cells reached). The gap
reproduces in direction: here A is slower than B by 50.5 ms (1.35x), 55.3 ms (1.36x) at the same
GC threshold. In absolute terms the two do not compare: this kernel does less work per cell (no
queue, no writes), so both sides are faster, and the gap is 50–55 ms against 80. The ratio is
higher here because the shared work is smaller. The fold pair, which has no boxed `Just`, still
shows a 30.9 ms gap (27.5 at the larger threshold), about half the filter_map gap. That suggests the
closure call, not the box, is about half of it; the two loops differ in shape (the fold builds no
result list), so this bench does not separate them exactly.
