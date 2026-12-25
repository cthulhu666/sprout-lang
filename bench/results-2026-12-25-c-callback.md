# Sprout comparator called by `qsort` - 2026-12-25

`bench/c_callback/bench.sh 7`, on stage 1B of [c-callbacks-v0.md](../docs/c-callbacks-v0.md) (#926).
The measurement §6.3 asks for: what does a call from C into a Sprout function through `c_callback`
cost, against a C function behind the same pointer?

Machine: Apple M3 Pro, Homebrew clang 23.1.8, target `arm64-apple-darwin24.6.0`. Load average about 4
during the runs. One million `I32`s from a fixed xorshift sequence, sorted by libc `qsort`, linked at
`-O2`. The comparator (`compare(a: Ptr Const I32, b: Ptr Const I32) -> I32`) reads both values with
`unsafe_peek_i32` and returns -1, 0 or 1. The C comparator is in the same C file and reached through
the same function pointer. 20,881,073 comparisons per sort (counted once, in C: the comparison
results are the same on both paths). Seven runs per path, order rotated per round. Both sorts are
checked.

| path | min ns/comparison | median ns/comparison | median / c |
|---|---:|---:|---:|
| c | 3.58 | 3.71 | 1.00x |
| sprout | 4.90 | 5.06 | 1.36x |

## Reading

- A Sprout callback costs about 1.3 ns more per call than a C one on this machine, a third of the
  comparison's own cost here. What the thunk adds: one load and branch for the thread flag, a load,
  add and store of the depth counter on each side of the call, and the `i32` conversions of the
  parameters and result. The comparator allocates nothing, so there is no GC work in the number.
- A callback that allocates pays what any Sprout function pays; that is not in this measurement.

## Struct parameter (stage 1C)

The same script, on stage 1C: a callback taking `{ptr, size_t}` by value and returning an `I32`
(`view_len`: it reads the first byte through the pointer and returns the length plus that byte),
called 5 x 10^7 times from a C loop, against the same function in C (`view_c`) behind the same
pointer. Seven runs per path, order rotated per round. Two full runs on a loaded machine (load
average 9 and 17), same hardware as above:

| path | min ns/call | median ns/call |
|---|---:|---:|
| view_c | 0.84 / 0.89 | 0.93 / 1.10 |
| view_sprout | 9.80 / 13.62 | 20.49 / 15.77 |

The qsort comparator in the same two runs: 5.43 / 5.52 ns minimum, 6.24 / 6.12 median (C: 3.76 / 3.85
and 4.14 / 4.48), so the scalar path is unchanged within the noise.

- The struct callback costs about 9 to 13 ns more per call than the C one. What it adds over a scalar
  callback: the slot and the stores of its registers, and in the inner function one record
  allocation per struct parameter (`sprout_alloc_obj`), and the call. A one-struct-parameter inner
  function roots nothing; a root appears from the second struct parameter on. How the cost splits
  among them was not profiled. The C function is a few instructions behind the same
  pointer, so the ratio is large (10x to 22x); the absolute number is what matters.
- The medians sit above the minima in both runs; the machine was loaded, and the gap between them is wide in
  one run (9.80 to 20.49) and narrow in the other (13.62 to 15.77). The minimum is the better guide to the cost; the median bounds it.
