# C value handles: a row callback and the collector scan - 2026-12-27

`bench/c_handle/bench.sh 7` (`SPROUT_STAGE1` set to the stage-2 compiler, which has the intrinsics),
on stage 2A of [c-handles-v0.md](../docs/c-handles-v0.md) (#926). The two measurements §8 asks for.

Machine: Apple M3 Pro, Homebrew clang 23.1.8, target `arm64-apple-darwin24.6.0`, `-O2`. The machine
was loaded: load average 16 at the start of the run, 19 near its end. Seven runs per cell, order
rotated per round.

## Per-call cost of a row callback

`handle_bench.c` calls a Sprout callback 10^7 times through a function pointer, with the
`sqlite3_exec` row-callback signature `(void* userdata, int ncols, char** values, char** names) -> int`.
Both callbacks count the rows. The stage-1 form keeps the count in a malloc'd cell and reaches it with
`unsafe_peek_i64` and `unsafe_poke_64`. The handle form keeps it in a `Ref Int` behind a handle:
`match c_handle_get(ud) with Ok r -> ref_write(r, ref_read(r) + 1)`. Both counts are checked at the end.

| path | min ns/call | median ns/call | median / foreign |
|---|---:|---:|---:|
| foreign | 2.53 | 2.58 | 1.00x |
| handle | 18.61 | 20.82 | 8.08x |

- The handle callback costs about 18 ns more per call than the foreign-memory one. What it adds:
  the `sprout_chandle_get` call, the `Ok` the IR allocates for the result, and the `Ref` read and
  write as runtime calls where the foreign form has inline loads and stores. How the 18 ns splits was
  not profiled. The foreign form's 2.5 ns is the callback thunk and one load and store.
- A callback that does real work per row (parsing a column, building a list) pays this once; one
  that only counts is the worst case for the ratio.

## Collector scan with a live handle

`churn_live` and `churn_none` start 10^5 tasks, each making and freeing one handle (the table has
grown to its peak and returned to 0 live), then make one more handle (`churn_live`) or not
(`churn_none`) and allocate 3 x 10^6 short-lived lists. `SPROUT_DEBUG_GC=1 SPROUT_GC_MINOR=1`; the
rows are the minor collections after the tasks, median over the seven runs of each statistic.

| live handles | minors | p50 us | p99 us | max us | roots at the last minor |
|---|---:|---:|---:|---:|---:|
| 1 | 262 | 6 | 55 | 266 | 9 |
| 0 | 262 | 6 | 30 | 258 | 9 |

- The median pause and the root count are the same with one live handle and none, so the scan follows
  live handles, not the 10^5 slots the table once held. The p99 differs between the two runs and the
  maxima do not: on a loaded laptop the tail is load, as `docs/gc-generational-v0.md` §13.4 says; the
  same configuration varies by that much run to run.
- The one major collection of the run falls during the task spawn, where 10^5 live tasks are
  roots (`roots=138033`); it is the same with and without the handle and is not a row here.
