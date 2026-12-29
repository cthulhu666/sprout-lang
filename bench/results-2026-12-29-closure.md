# C closure slots: qsort comparator cost - 2026-12-29

`bench/c_closure/bench.sh 7`, on stage 2C of [c-closures-v0.md](../docs/c-closures-v0.md) (#926). The
measurement §5.5 asks for: what C pays per call to a Sprout closure behind a slot, against a `c_callback`
function and a C function.

Machine: Apple M3 Pro, Homebrew clang 23.1.8, target `arm64-apple-darwin24.6.0`, linked at `-O2`.
Load average 4 at the start of the run (an earlier run at load 19 gave c 5.14, callback 9.20, slot 8.80
median ns, the same order of paths). Seven runs per path in a rotating order. libc `qsort` over 10^6
pseudo-random `I32`, 20 881 073 comparisons per sort. The slot's closure is the same named function
`compare` that the `c_callback` path passes, applied as a closure: two `unsafe_peek_i32` loads and a
three-way compare.

| path | min ns/comparison | median ns/comparison | median / c |
|---|---:|---:|---:|
| c | 3.70 | 3.75 | 1.00x |
| callback | 4.94 | 5.45 | 1.45x |
| slot | 5.29 | 5.45 | 1.45x |

## Reading

- The slot comparator costs 1.70 ns more per comparison than the C one, the same as `c_callback`.
  On the minimums the slot is 0.35 ns above `c_callback`; on the medians they are equal.
- What a slot adds to a `c_callback` call is a load of the word, a compare with zero and a call of the
  dispatch that applies the closure; the apply has no arity check (it was paid at install). What
  `c_callback` adds over C is the thread check, the depth counter, the conversions and the call.
  Both Sprout paths pay the second set, so the first is under the noise here.
- The closure is applied through its code pointer, an indirect call, where `c_callback` calls the
  function directly: the equal medians say the indirect call costs nothing measurable beside the
  thunk's own work.
