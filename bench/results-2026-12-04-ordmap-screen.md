# `OrdMap` against the C `Dict`, per operation — 2026-12-04

Stage 1b of [ordmap-v0.md](../docs/ordmap-v0.md), §6.4 and §6.5. `bench/ordmap/bench.sh run 9` on
`8e1c6f93`, after `bench.sh build` (the bench was deleted in PR #1000; `git show 8e1c6f93:bench/ordmap/bench.sh`
recovers it). Machine: Apple M3 Pro, `just compile-native`. Load 3.80 at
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

The full table, with `nospec` rows and spreads, is under "Full table" below.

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

## Profile of a `String` hit, n = 1e3

`sample` over 4 s of `ordmap str hit 1000` and of `dict str hit 1000` on the `spec` binary, about
3,400 samples each; self time by function, as a share of the row's 118 ns and 77 ns.

| where | `OrdMap` | `Dict` |
|---|---:|---:|
| `strcmp` and its stubs | 42% | 88% |
| `__tc_Ord_String_compare`: two GC root pushes, null checks | 16% | — |
| `get$spec_String` and its worker | 17% | 9% (`bst_get`, inlined) |
| `sprout_tag`, out of line | 10% | — |
| `Just` allocation and GC | 11% | — |

The causes, read from the machine code: `str_compare` is not on `ir_rooting`'s non-allocating
list, so its wrapper roots both arguments and `get` roots `key` around it; the unboxed worker
recurses through the boxed wrapper, so each level re-tags and a hit allocates; `sprout_tag` keeps
an out-of-line `SPROUT_GC_LINEAGE` check, so it is never inlined.

## Full table

| row | unit | min | median | spread |
|---|---|---:|---:|---:|
| dict int hit 1000 spec | ns/op | 100.2 | 105.9 | 5.7% |
| dict int hit 100000 spec | ns/op | 298.9 | 460.4 | 54.0% |
| dict int insert 1000 spec | ns/op | 356.2 | 370.7 | 4.1% |
| dict int insert 100000 spec | ns/op | 961.4 | 1070.6 | 11.4% |
| dict pair hit 1000 spec | ns/op | 185.6 | 191.1 | 3.0% |
| dict pair hit 100000 spec | ns/op | 445.2 | 531.5 | 19.4% |
| dict pair insert 1000 spec | ns/op | 469.7 | 485.1 | 3.3% |
| dict pair insert 100000 spec | ns/op | 1063.1 | 1151.6 | 8.3% |
| dict str hit 1000 spec | ns/op | 75.9 | 77.1 | 1.6% |
| dict str hit 100000 spec | ns/op | 330.6 | 527.1 | 59.4% |
| dict str insert 1000 spec | ns/op | 324.2 | 338.4 | 4.4% |
| dict str insert 100000 spec | ns/op | 1007.9 | 1067.4 | 5.9% |
| dict str miss 1000 spec | ns/op | 86.0 | 86.9 | 1.0% |
| dict str miss 100000 spec | ns/op | 412.2 | 535.5 | 29.9% |
| dict str prefix 1000 spec | ns/op | 775.9 | 818.7 | 5.5% |
| dict str prefix 100000 spec | ns/op | 2798.7 | 3149.0 | 12.5% |
| ordmap int hit 1000 nospec | ns/op | 58.0 | 59.9 | 3.3% |
| ordmap int hit 1000 spec | ns/op | 35.6 | 37.9 | 6.5% |
| ordmap int hit 100000 nospec | ns/op | 162.1 | 174.0 | 7.3% |
| ordmap int hit 100000 spec | ns/op | 125.8 | 149.3 | 18.7% |
| ordmap int insert 1000 nospec | ns/op | 233.5 | 251.1 | 7.5% |
| ordmap int insert 1000 spec | ns/op | 224.5 | 230.4 | 2.6% |
| ordmap int insert 100000 nospec | ns/op | 638.5 | 685.3 | 7.3% |
| ordmap int insert 100000 spec | ns/op | 663.2 | 693.4 | 4.6% |
| ordmap pair hit 1000 nospec | ns/op | 154.6 | 161.5 | 4.5% |
| ordmap pair hit 1000 spec | ns/op | 122.8 | 126.7 | 3.2% |
| ordmap pair hit 100000 nospec | ns/op | 371.0 | 426.7 | 15.0% |
| ordmap pair hit 100000 spec | ns/op | 313.0 | 350.5 | 12.0% |
| ordmap pair insert 1000 nospec | ns/op | 394.3 | 403.7 | 2.4% |
| ordmap pair insert 1000 spec | ns/op | 371.5 | 379.5 | 2.2% |
| ordmap pair insert 100000 nospec | ns/op | 814.7 | 993.2 | 21.9% |
| ordmap pair insert 100000 spec | ns/op | 809.7 | 928.4 | 14.7% |
| ordmap str hit 1000 nospec | ns/op | 128.6 | 136.3 | 6.0% |
| ordmap str hit 1000 spec | ns/op | 114.4 | 117.9 | 3.1% |
| ordmap str hit 100000 nospec | ns/op | 374.0 | 479.8 | 28.3% |
| ordmap str hit 100000 spec | ns/op | 314.4 | 464.7 | 47.8% |
| ordmap str insert 1000 nospec | ns/op | 386.5 | 398.4 | 3.1% |
| ordmap str insert 1000 spec | ns/op | 377.3 | 380.9 | 1.0% |
| ordmap str insert 100000 nospec | ns/op | 1025.8 | 1143.9 | 11.5% |
| ordmap str insert 100000 spec | ns/op | 1006.8 | 1210.5 | 20.2% |
| ordmap str miss 1000 nospec | ns/op | 129.5 | 135.1 | 4.3% |
| ordmap str miss 1000 spec | ns/op | 112.7 | 115.9 | 2.8% |
| ordmap str miss 100000 nospec | ns/op | 460.8 | 527.7 | 14.5% |
| ordmap str miss 100000 spec | ns/op | 380.6 | 511.4 | 34.4% |
| ordmap str prefix 1000 nospec | ns/op | 438.5 | 452.6 | 3.2% |
| ordmap str prefix 1000 spec | ns/op | 436.2 | 452.4 | 3.7% |
| ordmap str prefix 100000 nospec | ns/op | 887.2 | 1070.7 | 20.7% |
| ordmap str prefix 100000 spec | ns/op | 933.1 | 1071.9 | 14.9% |
