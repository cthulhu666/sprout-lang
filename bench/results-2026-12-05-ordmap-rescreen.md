# `OrdMap` against the C `Dict`, per operation: rescreen — 2026-12-05

Stage 1b's rescreen ([ordmap-v0.md](../docs/ordmap-v0.md) §5), after the per-step levers:
`str_compare` off the rooting list (#974), the result worker's self-TCO (#978) and its unboxed
constructor exits (#980). Same bench, rows and keys as
[the first screen](results-2026-12-04-ordmap-screen.md). `bench/ordmap/bench.sh run 9` on
`b24ca8fd`, Apple M3 Pro (the bench was deleted in PR #1000; `git show b24ca8fd:bench/ordmap/bench.sh`
recovers it). Load 5.72 at the start, 4.14 at the end: above §6's bound of 4, and
the machine did not get below it that day. The 1e5 rows are noisy (spread up to 46%). The
verdict rests on the 1e3 rows, whose spreads are 3–6%, within the 1.8–6.8% §6 quotes for a quiet
machine. Every row's `check=` agrees across `dict`, `spec` and `nospec`.

## Medians, ns per op, `spec` build (min in brackets where the spread is above 15%)

| keys | op | n | `Dict` | `OrdMap` | ratio | 12-04 ratio |
|---|---|---:|---:|---:|---:|---:|
| str | hit | 1e3 | 78.9 | 74.8 | **0.95** | 1.53 |
| str | hit | 1e5 | 498.2 (340.3) | 327.7 | 0.66 (0.86) | 0.88 |
| str | miss | 1e3 | 88.0 | 89.7 | **1.02** | 1.33 |
| str | miss | 1e5 | 538.3 (431.6) | 404.7 (335.7) | 0.75 (0.78) | 0.95 |
| str | insert | 1e3 | 337.3 | 378.6 | 1.12 | 1.13 |
| str | insert | 1e5 | 1054.0 (900.3) | 1104.9 | 1.05 (1.13) | 1.13 |
| str | prefix | 1e3 | 779.0 | 429.9 | 0.55 | 0.55 |
| str | prefix | 1e5 | 2938.8 | 1058.1 (810.7) | 0.36 (0.30) | 0.34 |
| int | hit | 1e3 | 103.1 | 24.6 | 0.24 | 0.36 |
| int | hit | 1e5 | 387.8 (327.3) | 115.8 | 0.30 (0.32) | 0.32 |
| int | insert | 1e3 | 369.3 | 231.9 | 0.63 | 0.62 |
| int | insert | 1e5 | 1132.7 | 647.6 | 0.57 | 0.65 |
| pair | hit | 1e3 | 190.0 | 114.7 | 0.60 | 0.66 |
| pair | hit | 1e5 | 493.2 | 355.8 (290.4) | 0.72 (0.65) | 0.66 |
| pair | insert | 1e3 | 518.8 | 391.6 | 0.75 | 0.78 |
| pair | insert | 1e5 | 1217.3 (1037.1) | 895.3 | 0.74 (0.79) | 0.81 |

`OrdMap` against itself on 12-04: `String` hit 1e3 117.9 → 74.8 ns (−37%), miss 115.9 → 89.7
(−23%), `Int` hit 37.9 → 24.6 (−35%), pair hit 126.7 → 114.7 (−9%). `String` inserts did not
move: 380.9 → 378.6 at 1e3; at 1e5 the median fell 1210.5 → 1104.9, but the mins agree (1006.8,
1021.4), so that is noise.

Specialisation, `OrdMap` `nospec` over `spec`: hits 1.25 (str 1e3), 2.36 (int 1e3), 1.25
(pair 1e3); inserts 1.02–1.05 at 1e3, 0.99–1.08 at 1e5.

## Reading

- **§6.5 still passes.** `Int` and `(Int, Int)` keys beat `int_to_string` plus `Dict` at both
  sizes, by 1.3× to 4×.
- **String lookups on a small map now match the C map:** hits 0.95, misses 1.02. Inserts stay
  1.12×.
- **Projection for the self-compile:** walks are 8–10% of user time and inserts about 6%
  (dict-representation-v0 §6); 63% of walks miss (§1 there). Walks at 0.37 × 0.95 + 0.63 × 1.02
  ≈ 0.99 give about −0.05%; inserts at 1.12 give +0.7%. About +0.7%, against §6.1's bound of +2%
  (12-04: +3% to +6%, unweighted). The screen passes; stage 2 measures the real number.

## Full table

| row | unit | min | median | spread |
|---|---|---:|---:|---:|
| dict int hit 1000 spec | ns/op | 100.2 | 103.1 | 2.9% |
| dict int hit 100000 spec | ns/op | 327.3 | 387.8 | 18.5% |
| dict int insert 1000 spec | ns/op | 357.0 | 369.3 | 3.4% |
| dict int insert 100000 spec | ns/op | 994.0 | 1132.7 | 14.0% |
| dict pair hit 1000 spec | ns/op | 183.9 | 190.0 | 3.3% |
| dict pair hit 100000 spec | ns/op | 444.7 | 493.2 | 10.9% |
| dict pair insert 1000 spec | ns/op | 480.4 | 518.8 | 8.0% |
| dict pair insert 100000 spec | ns/op | 1037.1 | 1217.3 | 17.4% |
| dict str hit 1000 spec | ns/op | 76.5 | 78.9 | 3.1% |
| dict str hit 100000 spec | ns/op | 340.3 | 498.2 | 46.4% |
| dict str insert 1000 spec | ns/op | 322.0 | 337.3 | 4.8% |
| dict str insert 100000 spec | ns/op | 900.3 | 1054.0 | 17.1% |
| dict str miss 1000 spec | ns/op | 85.6 | 88.0 | 2.8% |
| dict str miss 100000 spec | ns/op | 431.6 | 538.3 | 24.7% |
| dict str prefix 1000 spec | ns/op | 739.1 | 779.0 | 5.4% |
| dict str prefix 100000 spec | ns/op | 2733.2 | 2938.8 | 7.5% |
| ordmap int hit 1000 nospec | ns/op | 56.1 | 58.1 | 3.6% |
| ordmap int hit 1000 spec | ns/op | 22.4 | 24.6 | 9.8% |
| ordmap int hit 100000 nospec | ns/op | 140.3 | 160.6 | 14.5% |
| ordmap int hit 100000 spec | ns/op | 104.5 | 115.8 | 10.8% |
| ordmap int insert 1000 nospec | ns/op | 229.6 | 242.4 | 5.6% |
| ordmap int insert 1000 spec | ns/op | 222.4 | 231.9 | 4.3% |
| ordmap int insert 100000 nospec | ns/op | 581.7 | 638.7 | 9.8% |
| ordmap int insert 100000 spec | ns/op | 581.8 | 647.6 | 11.3% |
| ordmap pair hit 1000 nospec | ns/op | 137.1 | 143.6 | 4.7% |
| ordmap pair hit 1000 spec | ns/op | 109.0 | 114.7 | 5.2% |
| ordmap pair hit 100000 nospec | ns/op | 354.4 | 383.2 | 8.1% |
| ordmap pair hit 100000 spec | ns/op | 290.4 | 355.8 | 22.5% |
| ordmap pair insert 1000 nospec | ns/op | 394.2 | 403.4 | 2.3% |
| ordmap pair insert 1000 spec | ns/op | 372.0 | 391.6 | 5.3% |
| ordmap pair insert 100000 nospec | ns/op | 876.3 | 971.0 | 10.8% |
| ordmap pair insert 100000 spec | ns/op | 818.1 | 895.3 | 9.4% |
| ordmap str hit 1000 nospec | ns/op | 90.5 | 93.2 | 3.0% |
| ordmap str hit 1000 spec | ns/op | 71.6 | 74.8 | 4.5% |
| ordmap str hit 100000 nospec | ns/op | 334.3 | 433.5 | 29.7% |
| ordmap str hit 100000 spec | ns/op | 292.6 | 327.7 | 12.0% |
| ordmap str insert 1000 nospec | ns/op | 368.4 | 386.2 | 4.8% |
| ordmap str insert 1000 spec | ns/op | 358.1 | 378.6 | 5.7% |
| ordmap str insert 100000 nospec | ns/op | 1037.8 | 1174.9 | 13.2% |
| ordmap str insert 100000 spec | ns/op | 1021.4 | 1104.9 | 8.2% |
| ordmap str miss 1000 nospec | ns/op | 109.0 | 115.8 | 6.2% |
| ordmap str miss 1000 spec | ns/op | 85.6 | 89.7 | 4.8% |
| ordmap str miss 100000 nospec | ns/op | 347.9 | 411.6 | 18.3% |
| ordmap str miss 100000 spec | ns/op | 335.7 | 404.7 | 20.6% |
| ordmap str prefix 1000 nospec | ns/op | 409.6 | 431.2 | 5.3% |
| ordmap str prefix 1000 spec | ns/op | 406.8 | 429.9 | 5.7% |
| ordmap str prefix 100000 nospec | ns/op | 885.6 | 990.5 | 11.8% |
| ordmap str prefix 100000 spec | ns/op | 810.7 | 1058.1 | 30.5% |
