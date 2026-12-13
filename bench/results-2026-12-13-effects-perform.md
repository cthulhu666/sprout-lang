# Cost of a perform on compiled Sprout — 2026-12-13

`just bench-effects-perform` (`bench/effects_perform/`), compiler at `11b7a69a` (stage 1 built
from the committed seed), no compiler or runtime change. The measurement
[effect-handlers-v0.md](../docs/effect-handlers-v0.md) §7 defers to S5: the 2026-11-29 table was a C
microbenchmark, this is compiled Sprout.

Machine: Apple M3 Pro. macOS: native run, load average about 5 from other processes, so read ratios
before absolutes; run to run the numbers move by up to 10%. Linux: `just linux-run
bench-effects-perform`, an aarch64 glibc container in a 2-CPU VM on the same machine. It is not
x86_64, and the VM adds its own noise.

Build: stage-1 `--emit-ir`, `clang -O2` with the three `runtime/*.c` as separate translation units,
so a runtime call is a real call, as in `just test`. Each path is one binary run of N calls
(0.6–1.0 s on macOS, 0.7–1.2 s on Linux), best of 5, ns per call. The argument is `i mod 1024`, so
it varies per iteration; every result feeds an accumulator that is printed. Each loop is a self tail
call that the compiler turns into a `tco_loop` jump, so the call under test runs once per iteration;
the `handle`s around a loop run once.

## Results

| Path | N | macOS ns | Linux ns |
|---|---:|---:|---:|
| base: the loop, no call | 2000M | 0.32 | 0.41 |
| 1 c_call: C extern, not inlined (`char_from_codepoint`, one compare on its result) | 700M | 0.98 | 1.18 |
| 2 closure: lambda through a parameter, arity-checked | 300M | 2.55 | 2.54 |
| 3 perform: pure branch, unmasked | 300M | 2.40 | 2.59 |
| 4 masked_idle: masked branch, its label perform never taken | 150M | 5.61 | 6.08 |
| 4 masked_perform: masked branch that performs an outer label | 100M | 7.41 | 7.79 |
| 5 maybe: `Maybe Int` operation, unmasked branch | 70M | 10.93 | 11.58 |
| 5 maybe_closure: same body called through a closure | 70M | 12.14 | 14.29 |
| 6 wide: 200-operation effect, one op performed | 400M | 2.60 | 2.51 |
| 7 walk, k = 0 (= path 3) | | 2.40 | 2.59 |
| 7 walk, k = 4 | 150M | 4.86 | 5.43 |
| 7 walk, k = 16 | 100M | 10.22 | 12.41 |

Path 1 is the same C call the 2026-11-29 table priced at 0.82–0.93 ns; the loop adds the rest.

## IR check

`bench.sh` asserts these on the emitted IR before it links; all 26 pass on both platforms.

| Path | What the IR shows |
|---|---|
| base | no `sprout_*` or extern call in the loop |
| 1 | one direct `call @char_from_codepoint`; no lookup |
| 2 | one `sprout_closure_arity_check`, then a load of word 0 and an indirect call |
| 3 | one `sprout_handler_lookup`, a load of the code pointer at word 4, one indirect call; no arity check; the branch has no `sprout_handler_mask` or `unmask` |
| 4 | the branch calls `sprout_handler_mask` first and `sprout_handler_unmask` before `ret`; `masked_perform`'s branch also looks up `Bas`; the outer `Bas` branches have neither call |
| 5 | one lookup; the branch builds a boxed `Just` (`sprout_alloc_obj(1, 1)`) per perform; no mask; `maybe_closure` has the arity check |
| 6 | one frame of 4 + 200 words (`sprout_alloc_closure(1632, 0)`); the loop reads word 4 + 99 for `o100` |
| 7 | one lookup in the loop; `walk4_frames` pushes 4 frames and `walk16_frames` 16, all above the `Tgt` frame; the `Pad` branches are unmasked |

## Reading

- A perform costs about 2.1 ns over the empty loop on macOS, 3.2 times the direct C call's 0.66 ns
  and the same as an ordinary closure call (2.2 ns): the arity check a closure pays is under the
  noise, so skipping it buys nothing measurable. The 2026-11-29 C figure for this path was 1.38 ns.
- Masking costs 3.2 ns (`masked_idle` minus `perform`), 1.5 times the perform itself. A masked
  branch that does perform an outer label adds about 1.8 ns for that perform. The C
  microbenchmark put the whole masked path at 2.2–3.7 ns.
- The lookup is linear in the frames it walks past: 0.5–0.7 ns per frame on both platforms
  (macOS 0.62 at k = 4, 0.49 at k = 16). Sixteen frames of other labels cost four times a perform.
- A 200-operation handler costs the same as a one-operation one (2.60 against 2.40, inside the
  noise): the frame is one object and an operation is a slot index.
- A `Maybe`-returning operation costs 8.5 ns more than an `Int` one on macOS (10.9 against 2.4):
  the boxed `Just`, its allocation and the caller's match. A closure returning the same `Maybe`
  costs 1.2 ns more than the perform on macOS and 2.7 ns more on Linux.
- Linux is 0–20% slower per path (path 6 is 3% faster); the paths rank the same.
