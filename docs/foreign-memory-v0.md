# Foreign memory v0: `stdlib.foreign`

Status: **stage 1 landed.** Stage 2 (checked access, §8) is a `BACKLOG.md` entry, as are the linear
lend and `ByteBuf`.
Issue: #924. Siblings: #923 (extern C ABI for floats and sized integers), #925 (C struct
layout), #926 (C calling Sprout). Prerequisite, landed: the byte-aware GC trigger
(docs/gc-byte-trigger-v0.md).

## 1. Problem

Sprout has no pointer type, and no way to read or write memory it does not own. A C pointer can
be held as an `Int`, and an extern can already reach libc: `extern fn malloc(n: Int) -> Int !{IO}`
lowers to `declare i64 @malloc(i64)`. What no extern can do is load or store at an address: no
libc function returns the value at a pointer, and Sprout cannot address a `Bytes`' data.

What that blocks, from driving WebGPU (`webgpu.h`, wgpu-native):

- Reading a mapped GPU buffer. `wgpuBufferGetConstMappedRange` returns `void*`.
- Building any struct passed by pointer. 50 of `webgpu.h`'s 202 functions take one.
- Uploading data: `wgpuQueueWriteBuffer` takes a `const void*` to bytes Sprout holds.

## 2. Goals and non-goals

Goals:
- An opaque `Ptr` that says in its type whether Sprout may write through it; loads and stores of
  every C scalar width at a byte offset; bulk copy and fill.
  Every unchecked operation is named `unsafe_…`, so `grep unsafe_` finds them all.
- Memory Sprout hands to C is owned by the GC: no `free`, no leak when a task is cancelled, no
  use-after-free unless an address escapes its callback.
- No runtime builtin on the access path: a load or store is one LLVM instruction; a copy or fill
  is one `llvm.memmove` or `llvm.memset`, which LLVM inlines for small constant sizes and
  otherwise calls libc for.
- One new builtin, for allocation.

Non-goals:
- Manual `malloc`/`free`. A C API that keeps a pointer past the call (it takes ownership, or
  stores it, as sqlite's `SQLITE_STATIC`) needs it; adding it later breaks nothing.
- A pure, linear byte buffer (`ByteBuf`, docs/byte-buffer-v0.md §5.1): its own design.
- 32-bit targets. A `Ptr` is an `i64`, as every Int-class extern argument is (§4.7).
- Pointers into GC heap slots. Scanned slots hold pointers the collector reads, and a write from
  C would bypass the write barrier (#926). Unscanned data in a slot would need only that an overrun
  cannot reach a neighbouring header; §4.9 premise 1 records what this design fixes instead.
- C struct layout and by-value structs (#925); float and sized-integer extern arguments (#923).
- Checked access (stage 2, §8).

## 3. Prior art

| Language | Pointer, null | Checks on access | Unsafety marked by | GC-owned allocation | Lending GC memory to C | Copy (overlap) |
|---|---|---|---|---|---|---|
| Haskell | `Ptr a`; `nullPtr` a value | none | nothing: `Foreign.*` is Safe Haskell "Safe" | `mallocForeignPtrBytes` (pinned, in the GC heap) | `withForeignPtr` | `copyBytes` (no), `moveBytes` (yes) |
| Java FFM | `MemorySegment`; `NULL` a zero-length segment | bounds, liveness, thread, alignment | restricted `reinterpret`; `--enable-native-access` | `Arena.ofAuto()` | a segment is its own address | `MemorySegment.copy` (yes) |
| Rust | `*const T`/`*mut T`; `null()` | none; unaligned is UB | `unsafe` to dereference | none (ownership instead) | `as_ptr` on a borrow | `copy_nonoverlapping` (no), `copy` (yes) |
| Go | `unsafe.Pointer`; `nil` | none on `*T`; `unsafe.Slice` bounds-checked | package name `unsafe` | Go memory | cgo pins call arguments for the call; `runtime.Pinner` past it | `copy` (yes) |
| Swift | `UnsafeRawPointer`; null is `Optional` | alignment in debug only | `Unsafe…` names | none (`allocate`/`deallocate`) | `withUnsafeBytes` | `copyMemory` (yes) |
| OCaml ctypes | `'a ptr`; `ptr_opt` maps null to `None` | raw `!@` none; `CArray` bounds-checked | not marked | `allocate`, `allocate_n` (calloc, zero-filled), freed by the GC | the `ptr` is the address | — |

Sources: base-4.22.1.0 haddock (`Foreign.Ptr`, `Foreign.ForeignPtr`, `Foreign.Marshal.Utils`);
bytestring (`Data.ByteString.Internal.unsafeCreate`, `Data.ByteString.Unsafe.unsafeUseAsCString`);
Java 25 javadoc (`MemorySegment`, `Arena`); doc.rust-lang.org (`primitive.pointer`, `ptr::copy`,
`ptr::copy_nonoverlapping`); Go 1.25.1 `src/unsafe/unsafe.go`, `src/runtime/pinner.go`,
`src/runtime/mfinal.go` (`KeepAlive`), pkg.go.dev/cmd/cgo (implicit pinning); learn.microsoft.com
(`GC.KeepAlive`); swiftlang/swift `stdlib/public/core/UnsafeRawPointer.swift`, `Span`;
ocaml-ctypes `src/ctypes/ctypes.mli` (`allocate`, `allocate_n`), `ctypes_types.mli` (`ptr_opt`);
OCaml stdlib `Bytes.unsafe_to_string`; GHC issues #17746 and #17760; LLVM `MemCpyOptimizer.cpp`
(`processMemMove`).

What Sprout takes:
- **Ownership.** GC-owned by default, as OCaml ctypes, Java's automatic arena and Haskell's
  `mallocForeignPtrBytes`. Sprout needs no pinning: a `Bytes`' data is a `malloc` block the
  collector never moves (§4.4).
- **Lending.** A scoped lend, as `withForeignPtr` and `withUnsafeBytes`.
- **Checks.** None in stage 1 (Haskell, Rust, Go); a checked layer over the buffer's known length
  in stage 2 (Java).
- **Marking.** By name (`unsafe_…`, Go and Swift), with the declaration gated (§4.3).
- **Alignment.** Loads promise nothing (`align 1`), so there is one operation, not Rust's and
  Swift's aligned/unaligned pair.
- **Copy.** One copy that allows overlap (`memmove`), as Java, Go and Swift. LLVM may turn a
  `memmove` into a `memcpy` when alias analysis proves the ranges disjoint (`processMemMove`).
- **Keep-alive.** Go's `runtime.KeepAlive` and .NET's `GC.KeepAlive` are point markers. GHC's
  optimiser could drop a `touch#` behind a callback it proved diverges, and GHC replaced it with
  a scope, `keepAlive#` (#17760; Note [keepAlive# magic] in GHC's source). Sprout emits the marker
  inside one intrinsic, so no source code places it (§4.5).
- **Empty.** Rust's `Vec::as_ptr` returns a dangling pointer valid for zero-sized reads when
  nothing was allocated. Sprout lends one static sentinel (§4.1).

## 4. Stage 1 design

### 4.1 Surface

```sprout
import stdlib.foreign

export type Mut = | Mut       # capability markers; abstract, so no importer builds a value
export type Const = | Const
export wrap Ptr m a = Int     # abstract; `m` (Mut or Const) and `a` are phantom, an i64 at run time
export wrap Buffer = Bytes    # abstract; mutable bytes owned by the GC
```

All are abstract (spec §5.6.1): a `wrap` costs nothing and is never boxed. A `Ptr` converts to and
from `Int` through named functions. A `Buffer` has no conversion that shares: importers can
neither build one from a `Bytes` nor unwrap it without a copy (§4.6). None derives `Eq`, `Ord` or
`ToString`.

**Capability.** `m` says whether Sprout may write through the pointer. Loads take any `Ptr m a`;
stores, `unsafe_copy`'s destination and `unsafe_fill` take `Ptr Mut a`. A `Ptr Mut` comes only
from a `Buffer` lend, from `unsafe_bytes_create`, from an extern whose declared type says `Mut`,
or from the explicit `unsafe_ptr_to_mut`, so every write to memory Sprout did not mark writable
greps to one name. An extern whose return type leaves `m` free grants both capabilities, so an
extern author writes `Mut` or `Const` explicitly; `null_ptr` is `Ptr Const a` for that reason.
Rust (`*const T`, `*mut T`, `cast_mut`) and Swift (`UnsafeRawPointer`,
`UnsafeMutableRawPointer(mutating:)`) split pointers the same way. C can still cast `const` away;
no FFI checks that.

The pointer or buffer comes last in every operation (docs/guidelines.md §6), so
`p |> unsafe_peek_u32(16)` reads.

**Pointers.** Total, pure helpers:
- `null_ptr: Ptr Const a`, `ptr_is_null(p)`, `ptr_to_int(p)`; `null_ptr` is read-only, so a store
  through it needs `unsafe_ptr_to_mut`;
- `ptr_from_int(n) -> Ptr Const a`: an address from C or arithmetic is read-only until a
  declaration or `unsafe_ptr_to_mut` says otherwise;
- `ptr_add_bytes(n, p: Ptr m a) -> Ptr m b` and `cast_ptr(p: Ptr m a) -> Ptr m b` keep `m`, and
  return a fresh `b`, as Haskell's `plusPtr` does: a byte offset rarely lands on another `a`;
- `ptr_to_const(p: Ptr m a) -> Ptr Const a`, which only gives up a capability;
- `unsafe_ptr_to_mut(p: Ptr m a) -> Ptr Mut a`, the one way to gain one.

**Loads and stores**, all `!{IO}`, offset in bytes; loads take `p: Ptr m a`, stores
`p: Ptr Mut a`:

| Load | C type | Result |
|---|---|---|
| `unsafe_peek_u8/u16/u32(off, p)` | `uint8_t`…`uint32_t` | `Int`, zero-extended |
| `unsafe_peek_i8/i16/i32(off, p)` | `int8_t`…`int32_t` | `Int`, sign-extended |
| `unsafe_peek_i64(off, p)` | `int64_t`, `uint64_t` | `Int`; a `uint64_t` ≥ 2^63 reads negative |
| `unsafe_peek_f32(off, p)` | `float` | `Double`, exact |
| `unsafe_peek_f64(off, p)` | `double` | `Double` |
| `unsafe_peek_ptr(off, p)` | `T*` | `Ptr Const b` |

| Store | Writes |
|---|---|
| `unsafe_poke_8/16/32/64(off, v: Int, p)` | the low 8…64 bits of `v` |
| `unsafe_poke_f32(off, v: Double, p)` | `v` rounded to nearest `float` |
| `unsafe_poke_f64(off, v: Double, p)` | `v` |
| `unsafe_poke_ptr(off, q: Ptr k b, p)` | `q` |

**Bulk**, `!{IO}`; both do nothing for `n <= 0`:
- `unsafe_copy(n, src: Ptr m a, dst: Ptr Mut b)`: copies `n` bytes; the ranges may overlap.
- `unsafe_fill(n, byte: Int, p: Ptr Mut a)`: writes the low 8 bits of `byte` to `n` bytes.

**Buffers.** A negative `n` counts as 0, as in `bytes.slice` and the bulk operations. Out of
memory aborts, as for every `Bytes` and `Vec`. All are total (docs/guidelines.md §2).

| Function | Meaning |
|---|---|
| `buffer_alloc(n) -> Buffer !{IO}` | `n` zeroed bytes |
| `buffer_length(b) -> Int` | its length, pure: it never changes |
| `buffer_from_bytes(x: Bytes) -> Buffer !{IO}` | a copy |
| `buffer_to_bytes(b) -> Bytes !{IO}` | a copy |
| `unsafe_with_ptr(f: local Ptr Mut Unit -> c !{IO}, b: Buffer) -> c !{IO}` | lends `b`'s address to `f` |
| `unsafe_with_bytes_ptr(f: local Ptr Const Unit -> c !{IO}, x: Bytes) -> c !{IO}` | lends `x`'s address to `f`, read-only |
| `unsafe_bytes_create(n, f: local Ptr Mut Unit -> Unit !{IO}) -> Bytes !{IO}` | fills `n` fresh zeroed bytes through `f` and returns them as a `Bytes`, no copy |

A lent address is never null, because some C APIs read a null data pointer as "absent"
(sqlite3's `sqlite3_bind_blob` binds SQL NULL). Every empty owner lends the same sentinel: the
address of a zero-length string constant, outside the GC heap, in read-only memory, so a write
through it faults instead of corrupting anything. The constant is per lend site, so every lending
function goes through one private `lend` in `stdlib.foreign`.

The copies are `!{IO}` all the way: `buffer_from_bytes` allocates, lends both, and runs
`unsafe_copy`; `buffer_to_bytes` does the same into a fresh `Bytes`. Neither reads the mutable
buffer through a pure `Bytes` function. The same shape moves bytes between C and Sprout:
`unsafe_bytes_create(n, \d -> unsafe_copy(n, p, d))` reads `n` bytes from C, and
`unsafe_with_bytes_ptr(\s -> unsafe_copy(n, s, p), x)` writes them to C.

### 4.2 Lowering

The peeks, pokes, `unsafe_copy`, `unsafe_fill` and the private lend `unsafe_lend_bytes` are
compiler intrinsics with no C symbol, like `stdlib.bits` and `double_sqrt`
(`ast_to_ir.is_call_site_intrinsic`). The three lending functions of §4.1 are Sprout functions
over the lend.

- **Loads and stores** lower to one generic IR op, `IRLoad` or `IRStore`, carrying a width and a
  kind (unsigned, signed, float). `ir_lowering` writes `inttoptr`, a `getelementptr i8` (not
  `inbounds`: the address is foreign), and a `load` or `store` with `align 1`, then a
  `zext`/`sext`/`fpext` or `trunc`/`fptrunc`. `align 1` makes any address legal; arm64 and
  x86-64 access unaligned addresses in hardware with the same instruction.
- **Copy and fill** lower to two new ops, `IRMemMove` and `IRMemSet`, each in one basic block:
  `icmp sgt` and `select` clamp `n` to `max(n, 0)`, then one call to `llvm.memmove.p0.p0.i64` or
  `llvm.memset.p0.i64` with `isvolatile` false. A zero length is a no-op and its pointers may be
  anything, so no branch is needed. A branch would open a block inside `lower_op` and leave a
  downstream phi naming the wrong predecessor (`ir_lowering`, the `IRApplyClosure` note).
  `llvm.memset.p0.i64` is already declared (`runtime_declares`); `llvm.memmove.p0.p0.i64` is new.
- **The lend** lowers as in §4.5.

`ir_rooting` classifies `IRLoad`, `IRStore`, `IRMemMove` and `IRMemSet` as non-triggers: they
allocate nothing. A `Ptr` held in a scanned slot is harmless: `sprout_gc_mark_ptr` ignores a word
outside every heap region, and no lent address is inside one.

In value position (`list_map(\o -> unsafe_peek_u8(o, p), offs)`), a load, store, copy or fill
goes through `synthesize_intrinsic_eta_closure`, as the bits operations do. The lend intrinsic is
private and has no value position (§4.3).

The compiler emits no TBAA, `noalias` or `readonly` attribute, so LLVM treats each store as
clobbering any memory and each load as reading any.

### 4.3 The declaration gate

Intrinsics are dispatched by bare name, and any module may declare an extern with any signature
(spec §3). Without a gate, a file could write `extern fn unsafe_peek_i64(p: Int, off: Int) -> Int`,
pure, with no `Ptr` and no import, and get an inline load. So only `stdlib.foreign` may declare
these names, as only `stdlib.unsafe` may declare `unsafe_pure` (docs/unsafe-primitives-v0.md
§4.2). `source.foreign_intrinsic_set` lists every peek and poke, `unsafe_copy`, `unsafe_fill`,
`c_callback` (docs/c-callbacks-v0.md) and the lend, `unsafe_lend_bytes`. The gate is a visibility rule, so spec §3 states it beside
`unsafe_pure`'s.

The peeks, pokes, copy and fill are exported externs, called by bare name from any module that
imports `stdlib.foreign`. The lend is private. Its `local` parameter already keeps it so (spec
§3, `bundler.export_local_error_of`), but the gate states the ban itself:
`foreign_decl_error_of` rejects `export` on `unsafe_lend_bytes`, so relaxing the `local` rule
cannot make the lend public. The three lending functions in §4.1 are exported Sprout functions
over it; a `local` parameter may pass to another `local` position, as `task.fork_local` does.

### 4.4 Ownership

A `Buffer` is a `BytesVal`: `{ len, data }`, where `data` is a separate `malloc` block that the
sweep frees with its owner. The collector never moves either, so the address `f` receives stays
valid while the owner is live, with no pinning.

- **Allocation** is one builtin, `bytes_alloc_zeroed(n) -> Bytes !{IO}`. It takes zeroed memory
  from `calloc`, counts it in the same debug counter as `sprout_alloc_bytes_data`, and attaches it
  through `sprout_bytes_set_data`, so the byte trigger charges it (docs/gc-byte-trigger-v0.md
  §4.3). Any module may declare it, so it calls `sprout_fail` for `n < 0`; `buffer_alloc` clamps
  first. It returns a fresh owner for every call, including `n = 0` (data NULL).
- **Why `!{IO}`.** A `Buffer` is written after it is made, so two allocations must never be one
  value. Merging two `!{IO}` calls would drop an effect, which no pass may do, so each call is a
  distinct buffer. Two equal pure calls are distinct only because no pass merges calls today: CSE
  was declined, not ruled out (docs/unsafe-primitives-v0.md §4.4).
- **Cancellation** frees nothing by hand: a task dropped by `with_timeout` or a scope cancel
  leaves its buffers to the collector.
- **The trigger.** Buffers are unscanned data, counted at weight 0.1 once live
  (docs/gc-byte-trigger-v0.md §4.4), so a loop that allocates and drops large buffers collects by
  their bytes.

### 4.5 Lending an address

Rooting follows liveness (`ir_rooting`): once the `data` word is read, nothing keeps the owner
alive, and if `f` allocates, a collection can sweep it and free the bytes `f` is using. So
`ast_to_ir` emits the lend intrinsic `unsafe_lend_bytes(f, x)` as three steps together:

1. `IRLoadWord` of `x`'s `data` field (offset 8), then the sentinel when it is 0, with existing
   ops and no branch: `data | (sentinel & -(data == 0))`, as `IRICmp`, `IRZextI1ToI64`, `IRINeg`,
   `IRIAnd` and `IRIOr`, one LLVM instruction each, with the sentinel from `IRStrConst("")`;
2. `IRApplyClosure(f, address)`;
3. `IRKeepAlive(x)`: a use of `x` that emits no code.

`IRApplyClosure` triggers collection, and `x` is used after it, so `x` is rooted across the call.
No Sprout source orders these steps, so no edit to the stdlib can put the use before the call.

Without `IRKeepAlive` no end-to-end test fails: Sprout-compiled loads are not ASan-instrumented,
and a caller already roots its arguments across a call that triggers. The regression test is the IR
test in `tests/stdlib/compiler/test_ir_mem_ops.spr`: the owner is pushed as a root with the
keep-alive and not without it.

`IRKeepAlive` is new and emitted only by the lend. `op_uses`, `op_triggers_gc`,
`op_exposes_operands`, `op_produces_simple_heap` and `op_direct_callee` have no catch-all, so it
and the two bulk ops fail to compile until classified; `op_def` has one, so the bulk ops get
explicit arms there, as `IRLoad` and `IRStore` have.

docs/compiler-internals.md says the data load and its use are adjacent, with nothing that can
allocate between them. The lend is the one exception, and that doc gains it.

### 4.6 What stays unchecked

As in Haskell (`unsafeCreate`, `unsafeUseAsCString`), Go (`unsafe.String`, `unsafe.SliceData`) and
OCaml (`Bytes.unsafe_to_string`):
- **Escape.** The address can outlive `f`: `local` constrains the closure, not the pointer it
  receives. Rust's lifetimes and Swift's `Span` (`~Escapable`) prevent this in the type. Sprout
  can, with a linear lend (§8); stage 1 does not.
- **Writes to immutable `Bytes`.** `unsafe_with_bytes_ptr` lends a `Ptr Const`, so Sprout writes to
  a `Bytes` only after `unsafe_ptr_to_mut`. What stays open: that cast; C writing through a
  `const` pointer; and a write through `unsafe_bytes_create`'s `Ptr Mut` after it returns, which
  the linear lend closes. Such a write changes a `Bytes` other values may share: `bytes.take`,
  `drop`, `take_last` and `drop_last` return their argument unchanged when the count covers it,
  and `bytes.builder_bytes` holds its `Bytes` by reference.
- **Bounds.** No operation checks an offset against a length.

A `Buffer` cannot alias a `Bytes` or another `Buffer`: it is abstract, each allocation is fresh
(§4.4), and both conversions copy.

### 4.7 The extern ABI premise

A `Ptr` crosses to C as `void*` because an Int-class extern argument or return (`Int`, `Ptr`, a
heap handle) is an `i64`, which on a 64-bit target has a pointer's size and register class. Spec §3
states this premise in this change.
Externs now carry a C class per scalar type (`Double`, `F32`, the fixed-width integers, a `Unit`
result): [extern-c-abi-v0.md](extern-c-abi-v0.md). A `Ptr` stays `i64`.

### 4.8 Bounds-check elimination

`bce.sprout` treats a function that reaches an `!{IO}` extern outside `safe_io_externs` as
unanalysable. The foreign operations stay outside that list: adding them would rest on "a store
through a `Ptr` never hits a vector's header or length", which nothing checks.

### 4.9 Premises

The lend relaxes the adjacent data-load rule, so each premise it rests on is a test in §6.

1. **A `Bytes`' data does not move while its owner lives, and is not in a slot.** No path
   reallocates it, and the collector does not move. Since `unsafe_with_bytes_ptr` lends any
   `Bytes`, this fixes every `Bytes`' data outside the slots: `BACKLOG.md` "`Bytes` data lives in
   a `malloc` block, outside the GC heap" may move it to a large region, not into a slot, unless
   it also keeps an overrun from reaching a neighbouring header. That entry gains this note.
2. **`data` is at offset 8 of a `BytesVal`.** The lend's load and `bytes_get`'s inline path both
   read it there.
3. **No pass after `ast_to_ir` drops or reorders `IRKeepAlive`.** Today they are the self-TCO
   rewrite (`tco_filter_call_and_term`), `mutual_tco_rewrite_fn`, rooting and
   `drop_unused_stack_resets`; each keeps ops it does not rewrite.

### 4.10 Alternatives

- **Caller: a scoped `malloc`/`free` bracket** (Haskell's `allocaBytes`). It needs no keep-alive,
  but leaks when a task is cancelled, since a dropped task never runs its `free`; returns a freed
  pointer through `local`'s gap; and costs two builtins. Its `free` also rests on `f` leaving only
  by returning, which holds today (no unwinding; handlers are tail-resumptive) but an extern may
  `longjmp`. Rejected.
- **Keep-alive: a dead load.** An `IRLoadWord(_, x, 0)` after the call is a use of `x` with no new
  op, and LLVM deletes it. It is also exactly what an IR dead-code pass would remove first, so it
  rests on no such pass existing. Rejected for `IRKeepAlive`, which no pass has reason to drop.
- **Keep-alive: a C builtin lend** that roots `x` and calls the closure, as the scheduler calls
  closures. One more symbol, and a call LLVM cannot inline. Rejected.
- **Function: copy and fill as two C builtins** marked `is_nonallocating_read`, about ten lines
  of C. It adds two runtime symbols, and a call LLVM cannot inline for a small constant size. The
  IR ops add no symbol. Rejected for the fewest builtins.
- **Function: build zeros in Sprout.** Doubling a `Builder` of one 4 KiB zero chunk, then one
  build, needs no builtin. It is distinct per call only under §4.4's pass premise, and costs 2.3
  to 2.8 times the builtin at 1 MiB (§5). Rejected.
- **Representation: a NOSCAN vector from `vec_make_filled`.** Zeroed, GC-owned and charged
  already, but sized in 8-byte elements, with the byte length kept beside it, and a small
  vector's data is inline in its GC slot (`vec_data_is_inline`), which the lend would expose to C.
  Rejected.
- **Capability: two pointer types** (`Ptr a`, `ConstPtr a`), as Swift. Every load would exist
  twice, or need a class. One phantom parameter gives one set of loads. Rejected.
- **Representation: a new heap kind.** It would repeat `BytesVal`'s sweep and charge paths, and
  `unsafe_bytes_create` would need a conversion to `Bytes`. Rejected.

### 4.11 Impact

- **Spec.** `stdlib.foreign`'s API is not part of the normative spec, like the rest of the stdlib
  (`docs/stdlib-reference.md` documents it). Spec §3 gains the `i64` premise and the declaration
  gate, beside `unsafe_pure`'s and `double_sqrt`'s. No syntax, typing or evaluation-order rule
  changes: `Ptr` and `Buffer` are ordinary `wrap`s.
- **Diagnostics.** Declaring a gated name outside `stdlib.foreign`, or exporting the lend, is an
  error naming the module, as for `unsafe_pure`.
- **Compatibility.** A new module; nothing on master changes behaviour.

## 5. Measurements

**The builtin.** `bytes_alloc_zeroed`'s `calloc` against zeros built in Sprout. macOS arm64,
`-O2`, 3 runs, µs per buffer; all sizes are powers of two, so `bytes.take` returns its argument:

| n | `bytes.append` doubling | `Builder` doubling of a 4 KiB chunk | `calloc` | `calloc` + one write per page |
|---:|---:|---:|---:|---:|
| 4 KiB | < 1 | < 1 | < 1 | < 1 |
| 1 MiB | 84–108 | 14 | < 1 | 5–6 |
| 64 MiB | 7,078–14,705 | 4,657–5,901 | < 1 | 2,889–5,359 |

The `Builder` build copies `n` bytes once; its peak footprint at 64 MiB was 72–75 MiB. The
builtin is 2.3 to 2.8 times faster at 1 MiB; at 64 MiB the ranges overlap over 3 runs. It is the
only allocation whose freshness the effect rules give (§4.4). Speed alone would not justify it
(AGENTS.md, Builtin vs Stdlib rule 6); freshness of a mutable buffer does, and the surveyed
languages allocate zeroed memory with a runtime primitive (Go `make`, Rust `alloc_zeroed`, ctypes
`allocate_n`).

**Copies.** `unsafe_copy` lowers to `llvm.memmove`; its cost against `memcpy` is measured on a
4 MB copy in both directions when it lands.

## 6. Tests

- **Rooting.** The IR test in `tests/stdlib/compiler/test_ir_mem_ops.spr`: the lend's ops with
  `IRKeepAlive` push the owner as a root, and without it they do not (§4.5). That is the one test
  that fails without the keep-alive. `tests/stdlib/test_foreign_rooting.spr` covers the lend shapes
  around it under `just test-stress` and the ASan gates: a lend in tail position, an owner held by a
  closure capture, and `unsafe_bytes_create`, each with a collection forced inside `f`.
- **Address stability** (premise 1): lend a `Buffer` twice with a forced collection between, and
  compare the addresses.
- **`ir_rooting` unit test**: the owner is rooted across the lend's `IRApplyClosure`.
- **Declaration gate**: a `type_error` case for each new gated name declared outside
  `stdlib.foreign`; the lend's export ban at bundler level, as
  `tests/stdlib/compiler/test_unsafe_pure_declaration.spr` tests `unsafe_pure`'s.
- **Abstraction**: `type_error` cases for `Buffer(x)` and for the pattern `Buffer b` in an importer.
- **Capability**: `type_error` cases for a poke, `unsafe_fill` and `unsafe_copy`'s destination on a
  `Ptr Const`, including the pointer `unsafe_with_bytes_ptr` lends and one from `ptr_from_int`;
  `ptr_add_bytes` and `cast_ptr` keep `Const`; `unsafe_ptr_to_mut` makes a poke typecheck.
- **Aliasing**: write after `buffer_from_bytes(x)` and check `x`; write after `buffer_to_bytes(b)`
  and check the result; both at full length (where `bytes.take` would share) and empty.
- **Behaviour**: `buffer_alloc` with `n < 0`, `0` and large `n`; every empty owner, including
  `bytes.empty()`, lends the same non-null sentinel; `c = Maybe Int` through a lend; `unsafe_copy` with overlapping ranges both ways and
  `n <= 0`; `unsafe_fill` writing the low 8 bits; `buffer_length`.
- **Codegen**: IR tests that `IRMemMove` and `IRMemSet` lower to the clamp and the LLVM intrinsic
  in one block, including inside an `if` arm, in `tests/stdlib/compiler/test_ir_mem_ops.spr` and
  `tests/stdlib/test_ir_codegen_foreign.spr`; an `-O2` round trip in `tests/codegen_o2/`.
- **Runtime** (`tests/c_runtime/`): `bytes_alloc_zeroed` fails for `n < 0`, returns a fresh owner
  for `n = 0`, and its bytes appear in `g_gc_alloc_bytes`; `offsetof(BytesVal, data) == 8`.
- **GC**: a `gc-bytes-check` row for a loop of large `buffer_alloc`s, and a GENCHECK total-walk
  program with a `bytes_alloc_zeroed` owner.
- **Rewrites**: `tests/stdlib/test_foreign.spr`, `tests/codegen_o2/foreign_roundtrip.spr` and
  `tests/conformance/run/foreign_intrinsic_as_value.spr` move from `ffi_alloc`/`unsafe_free` to
  `buffer_alloc` and lends; `tests/stdlib/compiler/test_repl_module_list.spr` gains `foreign`.

## 7. Implementation

Landed with stage 1: the §4.1 surface in `stdlib/foreign.sprout`, the five ops from `sprout_ir`
through `ir_lowering`, the gate in `source` and `bundler`, and `bytes_alloc_zeroed` in the runtime.
`ffi_alloc`, `ffi_alloc_raw` and `unsafe_free` are gone.

## 8. Stage 2 sketch: checked access

- Range-checked loads and stores on a `Buffer`, using its length: `buffer_get_u32(off, b) ->
  Maybe Int !{IO}` and the matching stores. They stay `!{IO}`: a `Buffer` is mutable.
- They need intrinsics of their own, each an `IRLoadWord` of `data` next to the access, which the
  adjacency rule already allows. Written over the lend, each access would allocate a closure.
- `mem_from_address(len, p: Ptr m a) -> Maybe Mem`, the one unchecked entry for memory C owns,
  such as a mapped range; `Nothing` on null. Its loads stay `!{IO}`: a C call can write that
  memory by address, and docs/unsafe-primitives-v0.md §4.4 rule 4 orders calls on the same value
  only.
- **A linear lend** closes the escape: `f` receives a `borrowing` linear pointer token with no
  conversion to `Int`. A `borrowing` parameter cannot be consumed or returned, and a lambda may
  capture it only at a `local` position (spec, "Non-escaping closure parameters"), so the token
  cannot leave `f` inside Sprout. Open: whether an extern may take a `borrowing` parameter, which
  passing the token to C needs, and how an offset pointer stays tied to the same borrow. It adds
  safe functions beside the `unsafe_` ones, so stage 1 callers do not change.

## 9. Docs and spec

Spec §3 states the `i64` premise of §4.7 and the declaration gate of §4.3. The rest is in
`docs/stdlib-reference.md`, `docs/builtins-reference.md`, `docs/compiler-internals.md`,
`docs/unsafe-primitives-v0.md`, `stdlib/bytes.sprout` and `runtime/APPROVED_BUILTINS`. Stage 2, the
linear lend (§8) and `ByteBuf` (docs/byte-buffer-v0.md §5.1) are `BACKLOG.md` entries, and the
"`Bytes` data lives in a `malloc` block" entry carries premise 1 of §4.9.
