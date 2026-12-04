# `OrdMap` against the C `Dict`, per operation — 2026-12-04

Stage 1b of [ordmap-v0.md](../docs/ordmap-v0.md), §6.4 and §6.5. `bench/ordmap/bench.sh run 9` on
`8e1c6f93`, after `bench.sh build`. Machine: Apple M3 Pro, `just compile-native`. Load 3.80 at
the start, 4.98 at the end: above §6's bound of 4 by the end, so the 1e5 rows are noisy (spread
up to 59%). One binary holds both maps; `spec` is the normal build, `nospec` is built with
`SPROUT_OPT_OFF=spec`. Every row's `check=` agrees across `dict`, `spec` and `nospec`.

Keys: `str` is `"k"` plus 7 zero-padded digits; `int` is `Int`; `pair` is `(Int, Int)` with the
first field shared by 64 keys. For `int` and `pair`, `dict` converts the key to a `String` inside
the timed loop, which is what a caller pays today.

## Medians, ns per op, `spec` build (min in brackets where the spread is above 15%)

| keys | op | n | `Dict` | `OrdMap` | ratio |
|---|---|---:|---:|---:|---:|
| str | hit | 1e3 | 77.1 | 117.9 | **1.53** |
| str | hit | 1e5 | 527.1 (330.6) | 464.7 (314.4) | 0.88 (0.95) |
| str | miss | 1e3 | 86.9 | 115.9 | **1.33** |
| str | miss | 1e5 | 535.5 (412.2) | 511.4 (380.6) | 0.95 (0.92) |
| str | insert | 1e3 | 338.4 | 380.9 | 1.13 |
| str | insert | 1e5 | 1067.4 | 1210.5 (1006.8) | 1.13 (1.00) |
| str | prefix | 1e3 | 818.7 | 452.4 | 0.55 |
| str | prefix | 1e5 | 3149.0 | 1071.9 | 0.34 |
| int | hit | 1e3 | 105.9 | 37.9 | 0.36 |
| int | hit | 1e5 | 460.4 (298.9) | 149.3 | 0.32 |
| int | insert | 1e3 | 370.7 | 230.4 | 0.62 |
| int | insert | 1e5 | 1070.6 | 693.4 | 0.65 |
| pair | hit | 1e3 | 191.1 | 126.7 | 0.66 |
| pair | hit | 1e5 | 531.5 (445.2) | 350.5 | 0.66 |
| pair | insert | 1e3 | 485.1 | 379.5 | 0.78 |
| pair | insert | 1e5 | 1151.6 | 928.4 | 0.81 |

Specialisation, `OrdMap` `nospec` over `spec`: hits 1.16 (str 1e3), 1.58 (int 1e3), 1.27
(pair 1e3); inserts 1.00–1.09.

The full table, with `nospec` rows and spreads, is the output of `bench.sh run`; this run's copy
is in the PR that added this file.

## Reading

- **§6.5 passes.** `Int` and `(Int, Int)` keys on `OrdMap` beat `int_to_string` plus `Dict` at
  both sizes, by 1.2× to 3×.
- **String lookups on a small map are 1.3–1.5× slower.** At 1e5 both maps wait on cache misses
  and the ratio is about 1. Inserts are 1.0–1.13×. Prefix queries are 2–3× faster.
- **The self-compile is the small-map case.** Its lookups average 5.5 tree steps, a map of about
  45 entries, and 63% miss (dict-representation-v0 §1). Walks are 8–10% of user time and inserts
  about 6% (§6 there). At the 1e3 ratios that projects to +3% to +6% of a self-compile, against
  §6.1's bound of +2%.
- **Where the time goes, from the IR of `get$spec_String_worker`** (not yet profiled at machine
  level): per tree step, a `sprout_tag` call, a GC root push and pop around the
  `__tc_Ord_String_compare` call, and a recursive call to the boxed `get$spec_String`, which is
  not a tail call: the worker then calls `sprout_tag` on the boxed `Maybe` and repacks it into its
  `i128` result. The C walk is one `strcmp` and a pointer load per
  step, in a loop.
