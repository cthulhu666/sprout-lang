# alloc_span

Step 0 measurements for the allocation-span design: `docs/alloc-span-v0.md` §1.

Arms (runtime variants, each linked whole-program from a copy of `scripts/link_whole_program.sh`):
- stock:  the repo runtime as is.
- master: `MASTER_REF`'s runtime (default `master`). `build.sh master`, then
  `ARMS="master_on stock_on master_off stock_off" time.sh` A/Bs a branch's fast path against it.
- eager:  `eager_patch.py` — stage 1 prototype (§5): the hole kept as hp/limit, eager maps.
- nospan: `nospan_patch.py` — today's in-word fast case as an always_inline fast path, header
  fusion, inline entries; no span. Isolates the span's share of the eager win.
- oracle: `oracle_patch.py` — pure bump allocator, GC unusable. A floor, not a candidate.
Each is timed with GC on (`_on`) and GC off (`_off`: `SPROUT_GC_DISABLE=1 SPROUT_GC_THRESHOLD=0`,
huge arena).
Workloads: bench (uncharted-suns `bench_body_stack`), nq (`examples/nqueens.sprout`),
cd (self-compile), json (the #942 probe).

Run order (needs `build/compile_driver_bin_stage1`, an LLVM toolchain, macOS):
1. `python3 gen_json.py 343533 $ALLOC_SPAN_WORK/data/synth.json` (the json input, 74 MB)
2. `UNSUNS=<checkout> ./emit.sh`, then `./build.sh [stock eager nospan oracle]`
3. `./check.sh`, `./debugcheck.sh`, `./mutants.sh`: output equality, GC-debug runs, mutants abort
   `./gc_log_check.sh [ref]`: the landed runtime's `SPROUT_DEBUG_GC=1` logs, timing masked, equal
   stock's (the merge base, or `ref`) on nqueens and the self-compile (needs no emit or build step)
4. `ROUNDS=7 ./time.sh > $ALLOC_SPAN_WORK/logs/time.log`, then `python3 sum.py <time.log>`
5. `./slowcount.sh`, `./inline_count.sh`: fast-path exits, allocator call sites
6. `./wp_size.sh [emitted.ll]`: whole-program self-compile size with and without `always_inline`
   on the alloc entries (step 2); runs on Linux too

Env vars:
- `UNSUNS`: uncharted-suns checkout (required by `emit.sh`).
- `ALLOC_SPAN_WORK`: scratch dir for arms, bin, ir, logs, data.
  Default `${TMPDIR:-/tmp}/alloc_span`. Nothing is written into the repo.
- `WORKLOADS`: workloads `build.sh` builds (default `bench nq cd json`).
- `ROUNDS`: timing rounds (`time.sh`, default 7).

Results:
- `results-2026-12-12-laptop/`: taken at load 7-10, so noisy. Read the cycle and instruction
  columns, not wall time.
- `results-2026-12-12-vm-<A>-vs-<B>.txt`: `just bench-vm-workloads A B`, where each non-stock side
  was a local probe commit of the runtime its patch produces (not pushed). Stock is the commit
  this directory landed on.
- `results-2026-12-12-vm-master-vs-stage1.txt`: stage 1 against the master it was rebased onto.
  The claimed rows' ranges are disjoint except `dict_update_int.sep`, where one slow B run
  reaches A's max (1.418 s); its median is 4.4% faster and its `wp` row is disjoint.
- `results-2026-12-13-vm-inline-vs-noinline.txt`: step 2. A is master with `always_inline` on
  `sprout_alloc_obj` and `sprout_alloc_closure`, B a local probe without it. `sep` is flat; `wp`
  is 1–6% slower without it.
- `results-2026-12-13-wp-size-{linux,macos}.txt`: `wp_size.sh`, the whole-program self-compile
  with and without the attribute, same IR: 10,945,464 against 5,964,728 bytes on Linux aarch64
  (+84%), 11,068,944 against 5,981,072 on macOS arm64 (+85%). A slim wrapper that inlined only the
  fast path (a probe, not committed) measured 9,450,328 on macOS (+58%). The bar is 25%.
