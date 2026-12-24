# By-value struct call against two scalars - 2026-12-24

Two tables: before stage 3D (a record built for each call) and after (a record literal is not built).
The second is at the end.

## Before 3D

`bench/struct_call/bench.sh 9`, on `73493c4bc` plus stage 3C. The measurement
[c-structs-v0.md](../docs/c-structs-v0.md) §6.1 asks for: what does a `wgpuDeviceSetLabel`-shaped
call cost with `StringView = (data: Ptr, length: Int)` passed by value, against the same call with
`data` and `length` as two scalars?

Machine: Apple M3 Pro, Homebrew clang 23.1.8, target `arm64-apple-darwin24.6.0`. Load average about 6
during the runs, so read the ratios. 50,000,000 calls per run in a self-tail-recursive loop, the C
functions (`struct_call.c`) in their own translation unit adding into a volatile global, linked at
`-O2`. Nine runs per path, order rotated per round. The C-side sums agree with the program's.

Paths:
- `scalar` - `set_label2(device, data, length)`.
- `struct` - `set_label(device, StringView(data, length))`, a record built for each call.
- `struct_reuse` - the same call with one record built before the loop.

| path | min ns/call | median ns/call | median / scalar |
|---|---:|---:|---:|
| scalar | 0.80 | 0.83 | 1.00x |
| struct | 7.58 | 7.78 | 9.39x |
| struct_reuse | 0.85 | 1.11 | 1.34x |

## Reading

- The shim is not the cost. `struct_reuse` is 1.3x `scalar`, and the `-O2` IR of the shim has no
  `alloca`: SROA turned the slot into SSA values, with the slot addressed through `inttoptr` of the
  `ptrtoint`, so no lowering change was needed (`scripts/check_struct_sroa.sh`).
- The record is. `struct` pays ~7 ns per call for `sprout_alloc_obj`, the GC root push and pop and the
  stack save and restore around the call. A caller that builds a `StringView` per call pays it.
- The fix is to not build the record when a literal is passed straight to a struct extern
  Done in stage 3D, below.

## After 3D - 2026-12-24

`bench/struct_call/bench.sh 9`, on `a4987419b` plus stage 3D. Same machine, same program and C file,
same 50,000,000 calls and nine runs per path; load average about 9, so read the ratios. The `struct`
path is the same source as before, `set_label(device, StringView(data, length))`; it now takes the flat
shim (`__sprout_cshim_flat$set_label`), which receives `data` and `length` and builds no record. The
IR check in `bench.sh` pins that: no `sprout_alloc_obj` in the loop, one call of the flat shim, one C
call in each shim.

| path | min ns/call | median ns/call | median / scalar |
|---|---:|---:|---:|
| scalar | 0.82 | 0.83 | 1.00x |
| struct | 0.82 | 0.92 | 1.11x |
| struct_reuse | 0.81 | 0.83 | 0.99x |

### Reading

- `struct` went from 7.78 to 0.92 ns/call (9.39x to 1.11x of `scalar`). The record allocation, the
  root push and pop and the stack save and restore are gone; the flat shim's slot is SROA'd as the
  record shim's was (`scripts/check_struct_sroa.sh` on `tests/extern_abi/struct_literals.spr`).
- `struct_reuse` (the record route, a record built once) has the same code as before: its minimum was
  0.85 ns then and is 0.81 now, and the medians (1.11 and 0.83) differ by run-to-run noise on a loaded
  machine. Do not read the difference between the two tables as a change to the record shim.
