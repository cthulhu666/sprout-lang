# `Dict` on the tree, whole programs: stage 2 — 2026-12-05

Stage 2 of [ordmap-v0.md](../docs/ordmap-v0.md), §6.1–6.3 and §6.6. The prelude's `Dict v` and
`Set` swapped to a weight-balanced `DictTree String v` on the scratch branch
`scratch/ordmap-stage2` (never merged), every `dict_*`/`set_*` signature unchanged. Apple M3 Pro.
Each binary was built from a `git archive` of its branch: the seed with `clang -O2` and the
runtime (separate link, how `just bootstrap-from-seed` and the release build it), or through
`scripts/link_whole_program.sh` (whole-program). `nospec` is the same source emitted with
`SPROUT_OPT_OFF=spec`: the self-compile's `nospec` build is a separate link, the workloads'
whole-program. Median `cycles elapsed` and wall time from `time -l` over 9 interleaved rounds.

**Same work on both sides.** The self-compile runs both compilers on master's own source tree:
the IR they emit is byte-identical in all three builds. The workloads are each built from their
branch's prelude. Their outputs print timings and timestamps, so they cannot be byte-identical
as §6 asks; they agree once the `(… ms)`, `time_us=`, `ns/op`, `dur_us=` fields and the log
timestamps are removed.

## Run 1: the swap alone (`1ec57ec3` on `e94dd18d`)

| self-compile, Gcycles | C `Dict` | tree | Δ median (Δ min) |
|---|---:|---:|---:|
| separate link | 15.325 | 16.341 | **+6.6%** (+4.7%) |
| whole-program | 14.520 | 14.754 | +1.6% (+1.3%) |
| `nospec`, separate | 15.351 | 17.175 | +11.9% |

The workloads were within −3% to +1%. Load 3.0 rising to 9.8. **§6.1 failed** on the separate
link, the one the release ships.

**Profile** (`sample`, separate link, self-compile): `sprout_tag` 5.6% of samples against 3.0%,
one out-of-line call per tree step, which whole-program linking inlines. And the tree lookup had
no CPR worker: `dict_get` returns `dtree_get(...)`, and a callee got a worker only when some
caller matched on it, so every hit allocated a `Just`, re-tagged it and rooted the key and map
around the call. #983 closes the worker set over tail calls.

## Run 2: after #983 (`3654565b` on `105eccf9`)

| row, Gcycles | C `Dict` | tree | Δ median (Δ min) |
|---|---:|---:|---:|
| self-compile, separate | 15.971 | 16.112 | **+0.9%** (−0.5%) |
| self-compile, whole-program | 14.932 | 14.819 | **−0.8%** (−1.4%) |
| self-compile, `nospec` | 15.852 | 17.319 | +9.3% |
| `nqueens`, separate / whole / `nospec` (whole) | 4.516 / 3.546 / 3.558 | 4.511 / 3.528 / 3.509 | −0.1% / −0.5% / −1.4% |
| `gc_roots`, separate / whole / `nospec` (whole) | 1.908 / 1.535 / 1.755 | 1.899 / 1.531 / 1.770 | −0.5% / −0.3% / +0.9% |
| `http_log_middleware`, separate / whole / `nospec` (whole) | 23.313 / 20.776 / 20.697 | 22.983 / 21.051 / 21.268 | −1.4% / +1.3% / +2.8% |

Wall time, median seconds, C `Dict` → tree (`time -l` reports 10 ms steps): self-compile
4.54 → 4.64 separate, 4.23 → 4.23 whole-program; `nqueens` 1.27 → 1.25 and 0.99 → 0.97;
`gc_roots` 0.55 → 0.52 and 0.43 → 0.42; `http_log_middleware` 6.70 → 6.40 and 5.93 → 5.96.

Spreads 0.4–4.7% for cycles. **Load broke §6's rule in both runs**: run 2 ran at 3.6–5.3, above
the bound of 4 for most rounds, and the machine did not get below it that day. The C `Dict`
self-compile itself moved from 15.325 to 15.971 Gcycles between run 1 and run 2 (+4.2%, twice
the +2% bound), so numbers from different runs cannot be compared. Within a run the rows are
interleaved, and the gaps are read only within one run.

**§6.1 passes** in both link modes within run 2: every workload's median is within +2%. Given
the load, the self-compile's +0.9% (separate) says the tree costs at most about 2%, not that it
costs 0.9%. `nospec` (§6.2, not gated) costs 9% on the self-compile: an unspecialised caller
pays for the dictionary-passing `compare`.

## Allocation (§6.3), run 2, `SPROUT_DEBUG_ALLOC`, separate link

| self-compile | C `Dict` | tree |
|---|---:|---:|
| `sprout_obj` | 47.28M | 66.15M |
| `map` | 20.48M | 0 |
| `sprout_obj` + `map` | 67.76M | 66.15M |
| `arena_bytes` | 3.117G | 3.044G (−2.3%) |
| GC cycles | 135 | 137 |

Run 1 had 145 cycles against 130: the `Just` per hit. The workloads allocate the same in both.

## Gates (§6.6), on the scratch branch

`just scc-cost-gate` and `just o2-codegen-smoke` pass. **§6.6 fails on `just
rooting-cost-gate`**, on its `map` floor alone: the gate prices compiling a long block by the C
maps the compiler allocates, and with `Dict` on the tree there are none (0 per element against a
floor of 60). Its other arms (swept, arena bytes, objects) pass. The failure is accepted for
stage 2 because the arm measures the representation being replaced, not a cost; stage 3 must
replace the `map` arm with one that prices the tree before it can land. The full suite passes
(634 suites); 70 of 75 golden IR files change.
