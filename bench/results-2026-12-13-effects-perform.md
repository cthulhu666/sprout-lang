# Cost of a perform on compiled Sprout — 2026-12-13

`just bench-effects-perform` (`bench/effects_perform/`), compiler at `11b7a69a` (stage 1 built
from the committed seed), no compiler or runtime change. The measurement
[effect-handlers-v0.md](../docs/effect-handlers-v0.md) §7 defers to S5: the 2026-11-29 table was a C
microbenchmark, this is compiled Sprout.

Machine: Apple M3 Pro. macOS: native run, load average 6.4 from other processes, so read ratios
before absolutes; a second run moved no path by more than 6%. Linux: `just linux-run
bench-effects-perform`, an aarch64 glibc container in a 2-CPU VM on the same machine, load average
0.7 inside the VM. It is not x86_64, and the VM adds its own noise.

Build: stage-1 `--emit-ir`, `clang -O2` with the three `runtime/*.c` as separate translation units,
so a runtime call is a real call, as in `just test`. Each path is one binary run of N calls
(0.5–0.8 s on both platforms), best of 5, ns per call. The argument is `i mod 1024`, so
it varies per iteration; every result feeds an accumulator that is printed. Each loop is a self tail
call that the compiler turns into a `tco_loop` jump, so the call under test runs once per iteration;
the `handle`s around a loop run once.

Environment: `bench.sh` clears every `SPROUT_*` variable for the timed runs and prints what is left
(`none` on both platforms). `just linux-run` sets `SPROUT_GC_HDRCHECK=1`, a heap walk after every
sweep, which would inflate the allocating paths.

## Results

| Path | N | macOS ns | Linux ns |
|---|---:|---:|---:|
| base: the loop, no call | 2000M | 0.27 | 0.27 |
| 1 c_call: C extern, not inlined (`char_from_codepoint`, one compare on its result) | 700M | 0.83 | 0.82 |
| 2 closure: lambda through a parameter, arity-checked | 300M | 1.90 | 1.64 |
| 3 perform: pure branch, unmasked | 300M | 1.63 | 1.64 |
| 4 masked_idle: masked branch, its label perform never taken | 150M | 4.15 | 4.18 |
| 4 masked_perform: masked branch that performs an outer label | 100M | 5.27 | 5.30 |
| 5 maybe: `Maybe Int` operation, unmasked branch | 70M | 8.24 | 7.65 |
| 5 maybe_closure: same body called through a closure | 70M | 9.77 | 9.29 |
| 6 wide: 200-operation effect, one op performed | 400M | 1.66 | 1.66 |
| 7 walk, k = 0 (= path 3) | | 1.63 | 1.64 |
| 7 walk, k = 4 | 150M | 3.67 | 3.79 |
| 7 walk, k = 16 | 100M | 8.43 | 7.81 |

Every figure includes the loop. Path 1 (0.83 ns) lies in the 0.82–0.93 ns the 2026-11-29 table gave
a direct C call. Subtracting the empty loop leaves 0.56 ns, below that range: the loop's work and
the call overlap in the pipeline, so the difference to the empty loop is not a call's own cost. The
rows below compare loop-included figures.

## IR check

`bench.sh` asserts these on the emitted IR before it links; all 27 pass on both platforms. A check
over a function that is not in the IR fails.

| Path | What the IR shows |
|---|---|
| base | every call in the loop is an `llvm.*` intrinsic, `panic` or `rem1024`: no `sprout_*` or extern call |
| 1 | one direct `call @char_from_codepoint`; no lookup |
| 2 | one `sprout_closure_arity_check`, then a load of word 0 and an indirect call |
| 3 | one `sprout_handler_lookup`, a load of the code pointer at word 4, one indirect call; no arity check; the branch has no `sprout_handler_mask` or `unmask` |
| 4 | the branch calls `sprout_handler_mask` first and `sprout_handler_unmask` before `ret`; `masked_perform`'s branch also looks up `Bas`; the outer `Bas` branches have neither call |
| 5 | one lookup; the branch builds a boxed `Just` (`sprout_alloc_obj(1, 1)`) per perform; no mask; `maybe_closure` has the arity check |
| 6 | one frame of 4 + 200 words (`sprout_alloc_closure(1632, 0)`); the loop reads word 4 + 99 for `o100` |
| 7 | one lookup in the loop; `walk4_frames` pushes 4 frames and `walk16_frames` 16, all above the `Tgt` frame; all 20 `Pad` branches (4 + 16) are unmasked |

## Reading

- A perform costs 1.63 ns on macOS and 1.64 on Linux, loop included: twice the direct C call (0.83
  and 0.82). Against a closure call it is 0.27 ns cheaper on macOS (1.90) and equal on Linux
  (1.64), so the arity check a closure pays is at most a few tenths of a ns. The 2026-11-29 C
  figure for this path was 1.38 ns.
- Masking costs 2.5 ns on both platforms (`masked_idle` minus `perform`: 4.15 − 1.63 on macOS,
  4.18 − 1.64 on Linux), 1.5 times the perform itself. A masked branch that does perform an outer
  label adds 1.1 ns for that perform (5.27 − 4.15; 5.30 − 4.18).
- Against the C microbenchmark's row "Perform into a branch that performs a label: mask and unmask
  too" (2.2–3.7 ns, so 0.8–2.3 ns over its 1.38 ns unmasked perform): the benchmark's source is not
  in the repository and its branch body is not recorded, so both compiled paths are compared on
  macOS. `masked_perform` is 1.6–3.1 ns above the row and masks at 3.6 ns over the unmasked
  perform; `masked_idle` is 0.5–2.0 ns above it and masks at 2.5 ns over. Either way it lies above
  the C range. The C row kept the save slots in a C array, which has no write barrier;
  `sprout_handler_mask` writes through one (§8 of the design). Whether that explains the gap is not
  measured.
- The lookup is linear in the frames it walks past: 0.4–0.5 ns per frame on both platforms
  (macOS 0.51 at k = 4, 0.43 at k = 16; Linux 0.54 and 0.39). A perform past sixteen frames of other
  labels costs 5.2 times a perform past none on macOS (8.43 against 1.63), 4.8 on Linux.
- A 200-operation handler costs the same as a one-operation one (1.66 against 1.63 on macOS, 1.66
  against 1.64 on Linux): the frame is one object and an operation is a slot index.
- A `Maybe`-returning operation costs 6.6 ns more than an `Int` one on macOS (8.24 against 1.63) and
  6.0 ns more on Linux (7.65 against 1.64): the boxed `Just`, its allocation and the caller's match.
  A closure returning the same `Maybe` costs 1.5 ns more than the perform on macOS and 1.6 ns more
  on Linux.
- Linux is within 14% of macOS on every path: 14% faster on closure (1.64 against 1.90), 5–7%
  faster on maybe, maybe_closure and walk16, and within 3% either way on the other seven. The paths
  rank the same except perform, wide and closure, which lie within 0.3 ns of each other (1.6–1.9 ns)
  and swap places.
