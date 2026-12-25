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
