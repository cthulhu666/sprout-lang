# A record bound or built, then passed to a struct extern - 2026-12-26

[record-sra-v0.md](../docs/record-sra-v0.md) §10. `bench/struct_call/bench.sh 9`, Apple M3 Pro, Homebrew
clang 23.1.8, `arm64-apple-darwin24.6.0`; 50,000,000 calls per run in a self-tail-recursive loop, the C
functions in their own translation unit adding into a volatile global, linked at `-O2`; nine runs per
path, order rotated per round. The machine was shared (load average 13 to 25), so read the ratios.
Before: the compiler before the change; after: with it. Same program and C file. The IR check in
`bench.sh` fails the run for the new paths on the "before" compiler, so the before column was taken with
`BENCH_SKIP_IR_CHECK=1`.

Paths (the first three as in [results-2026-12-24-struct-call.md](results-2026-12-24-struct-call.md)):
- `scalar`, `struct` (a literal in the call), `struct_reuse` (one record built before the loop).
- `struct_let` - `let label = StringView(..) in do set_label(device(), label); ..`.
- `struct_do_let` - `do let label = StringView(..); set_label(device(), label); ..`.
- `struct_builder` - `set_label(device(), view(text(), i))`, `view` a function returning `StringView`.

| path | before min | before median | after min | after median | after / scalar |
|---|---:|---:|---:|---:|---:|
| scalar | 0.82 | 0.89 | 0.82 | 0.84 | 1.00x |
| struct | 0.83 | 0.86 | 0.83 | 0.85 | 1.02x |
| struct_reuse | 0.83 | 0.90 | 0.82 | 0.84 | 1.01x |
| struct_let | 8.09 | 8.62 | 0.82 | 0.83 | 0.99x |
| struct_do_let | 8.23 | 8.93 | 0.83 | 0.90 | 1.08x |
| struct_builder | 7.97 | 8.48 | 0.82 | 0.85 | 1.01x |

ns per call. Before, the three new paths build a record per call and read it back through the record shim
(9.5x to 10x `scalar`); after, each takes the flat shim and `bench.sh` pins the IR: no
`sprout_alloc_obj`, one call of the flat shim, and for `struct_builder` no call of `view`. The other
three paths are the same code (min 0.82 to 0.83 either side).

## What the general do-step split moves

The compiler's self-compile and `examples/` (98 files), emitted IR with the old and the new pass on the
same source:

- Self-compile of `stdlib/compiler/compile_driver.sprout`: byte-identical IR (8517 `define`, 13373
  `sprout_alloc_obj` calls); time 5.5 to 5.7 s user either way on a loaded machine (noise).
- All 98 examples: byte-identical IR (7003 `define`, 5985 `sprout_alloc_obj` calls); the 80 golden IR
  files: 0 differences.
- `just rooting-cost-gate` and `just scc-cost-gate`: within budget, every object and arena-byte count
  equal to the run before the change.

So no `do` step `let` in the compiler or the examples is a record read only by field: the split has
no consumer in this tree yet, which BACKLOG recorded as "no measured consumer"; the cases are the
fixtures in `tests/stdlib/compiler/test_rec_inline_pass.spr`, `tests/extern_abi/struct_sinks.spr` and
`tests/target_flags/struct_sinks.spr`.
