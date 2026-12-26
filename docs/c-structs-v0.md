# C structs v0: `extern type` and by-value structs at the `extern fn` boundary

Status: **design approved; stage 1 landed (`extern type`: parse, format, check, layout); stage 2A landed (target plumbing, struct externs are not DCE roots); stage 2B landed (classifier, declares, marker symbols, the gate's struct mode); stage 3A landed (`IRCSlot`, `IRCCall`, lowering); stage 3B landed (shims, name resolution, end-to-end tests); stage 3C landed (REPL and analysis-service target, the measurement and the SROA check, `extern-abi-e2e` in the macOS job); stage 3D landed (a record literal argument is not built). Stage 3 is done; stage 4 is open.** Issue: #925. Siblings: #923 (C scalars, landed,
docs/extern-c-abi-v0.md), #924 (`stdlib.foreign`, landed, docs/foreign-memory-v0.md), #926 (C
calling Sprout, parked until this lands; notes on the issue).

## 1. Problem

An `extern fn` passes each argument as one C scalar (docs/extern-c-abi-v0.md §4.2). A C function
that takes or returns a struct by value cannot be called without C glue.

How a struct crosses depends on the target. One prototype,
`SV f(SV s, Info40 i, V2 v)` with `SV = {const char*, uint64_t}`, a 40-byte `Info40` and
`V2 = {float, float}`, lowers in clang 22 (`clang --target=<t> -O1 -S -emit-llvm`) to:

| Target | LLVM signature clang emits |
|---|---|
| x86-64 Linux | `{ptr, i64} @f(ptr, i64, ptr byval(Info40), <2 x float>)` |
| aarch64 Linux | `[2 x i64] @f([2 x i64], ptr, [2 x float] alignstack(8))` |
| arm64 macOS | `[2 x i64] @f([2 x i64], ptr, [2 x float])` |
| x64 Windows | `void @f(ptr sret(SV), ptr, ptr, i64)` |
| arm64 Windows | `[2 x i64] @f([2 x i64], ptr, [2 x float])` |

LLVM does not do this classification; clang does it in its frontend (LangRef §Parameter
Attributes defines `byval`, `sret`, `byref` as mechanisms only; clang's `ABIArgInfo` records the
per-target choice). A frontend emitting LLVM IR has to do it itself.

What it blocks, from `webgpu.h`: `WGPUStringView` (16 B) by value in 30 functions, the 40-byte
`*CallbackInfo` on every async call, `WGPUFuture` returned by 9. Also any C API with a small
struct parameter or result (`div_t div(int, int)` in libc).

Struct layout matters by pointer too: 50 of `webgpu.h`'s functions take a struct pointer.
`stdlib.foreign` can build one with `unsafe_poke_*` once the offsets are known; today they are
computed by hand.

## 2. Goals and non-goals

Goals:
- Declare a C struct in Sprout; the compiler computes its size, alignment and field offsets.
- Pass and return it by value through `extern fn` with the target's C ABI: x86-64 Linux and
  macOS, aarch64 Linux, arm64 macOS, x64 and arm64 Windows.
- The classifier is checked against clang for all five ABIs (six triples) on one machine, on
  fixtures.
- No new runtime builtin. One runtime data symbol for the mismatch guard (§4.3), approved.

Non-goals (v0):
- Unions, bitfields, packed structs, fixed-size array fields (`T x[N]`), flexible array members.
  None appears in a `webgpu.h` by-value struct; each can be added without breaking v0.
- Variadic C functions (they differ again on Apple arm64 and Windows arm64).
- Parsing C headers (bindgen, cgo). Declarations are written by hand, and a declaration that
  disagrees with the real header is not caught in v0 (§10).
- ~~Structs in callbacks (C calling Sprout, #926).~~ Built, with the same classifier:
  [c-callbacks-v0.md](c-callbacks-v0.md) §7.2.
- Executing the Windows lowerings: nothing builds the runtime for Windows yet
  (compiler-internals.md §CPR extern ABI). They are checked against clang's text only.
- The CPR width-2 path (`IRCallUnboxed2`) and its Windows x64 gap stay as they are.
- 32-bit targets (spec §3).

## 3. Prior art

| Language | Layout declared by | By-value classification | Restrictions |
|---|---|---|---|
| Rust | `#[repr(C)]`, computed by rustc | own code: `rustc_target/src/callconv/{x86_64,aarch64,x86_win64}.rs` | bitfields not in the Reference |
| Zig | `extern struct`, computed by the compiler | own code: `src/codegen/x86_64/abi.zig` (`classifySystemV`, `classifyWindows`), `src/codegen/aarch64/abi.zig` | translate-c demotes bitfield records to opaque |
| Julia | user mirrors the C struct with an `isbits` struct | own code: `src/abi_x86_64.cpp`, `abi_aarch64.cpp`, `abi_win64.cpp` | no packed structs or unions |
| Java FFM | user-built `StructLayout` with explicit padding | own code: `jdk/internal/foreign/abi/x64/sysv/TypeClass.java`, `x64/windows/CallArranger`, `aarch64/CallArranger` | may reject packed layouts |
| Swift | imported from C via Clang | Clang in-process (`lib/IRGen/GenCall.cpp`) | — |
| Go cgo | from the C compiler's DWARF | the C compiler: a generated wrapper unpacks an argument struct (`cmd/cgo/out.go`) | bitfields omitted; no variadics |
| GHC | `Storable` + `hsc2hs` offsets | **none**: no by-value structs (GHC issue #9700, open) | pointers only |
| Lean 4 | boxed `lean_object*` | **none**: "not yet possible" (Lean reference, FFI) | — |

Sources: the Rust Reference §The C Representation; Zig `doc/langref.html.in` §extern struct;
Julia manual §Calling C and Fortran Code; Java 25 `Linker` javadoc; cgo `pkg.go.dev/cmd/cgo`;
Haskell 2010 ch. 8; the files named in the table. LLVM's in-tree ABI library (`llvm/lib/ABI`) is
C++ only, has no Windows x64 target, and is used by clang only behind
`-fexperimental-abi-lowering`; it is not usable from Sprout.

What Sprout takes: an explicit C-layout declaration (Rust, Zig), and its own classifier per
target (Rust, Zig, Julia, Java), checked against clang.

### 3.1 ABI rules

Primary sources: x86-64 psABI §Parameter Passing and §Returning of Values; AAPCS64 §Parameter
passing (B.3–B.5, C.2–C.3, C.12–C.13) and §Result return; Apple "Writing ARM64 code for Apple
platforms"; Microsoft "x64 calling convention" and "ARM64 ABI conventions"; clang 22
`clang/lib/CodeGen/Targets/X86.cpp` (`X86_64ABIInfo`, `WinX86_64ABIInfo`) and `AArch64.cpp`
(`AArch64ABIInfo::classifyArgumentType`).

- **x86-64 SysV** (Linux and macOS lower alike). Over 16 bytes, or a misaligned field: MEMORY,
  passed on the stack (`byval`) and returned through a hidden pointer in `%rdi` (`sret`).
  Otherwise each eightbyte is INTEGER if any integer or pointer field overlaps it, else SSE, and
  clang passes the eightbytes as separate arguments (`ptr, i64`). If the registers left cannot
  hold every eightbyte, the argument goes on the stack: `byval`, except that clang passes a
  struct of at most 8 bytes as a plain `iN` (six `long`s then `{int}` is `i32`).
- **AAPCS64.** A homogeneous floating-point aggregate (1–4 members of one FP type, nesting
  flattened) goes in consecutive FP registers. Other composites up to 16 bytes go in one or two
  X registers; over 16 bytes, the caller copies it and passes a pointer, and the callee may write
  the copy. Never split between registers and stack, which clang gets by passing **one**
  array-typed argument (`[2 x i64]`, `[4 x double]`): the backend allocates an array argument
  whole. On Linux every HFA argument carries `alignstack(8)` (four doubles included).
- **Apple arm64.** Same for structs, except empty structs are ignored and no `alignstack` on HFAs
  (Apple packs stack arguments).
- **Windows x64.** Size 1, 2, 4 or 8 bytes: passed as an integer of that size. Otherwise a pointer
  to a caller copy, which "must be 16-byte aligned". Results of 1/2/4/8 bytes in `RAX`, otherwise
  a caller buffer passed first.
- **Windows arm64.** Non-variadic functions follow AAPCS64.

Clang's exact coerced types go further than the summaries (an x86-64 `{int, int, int}` is
`(i64, i32)`; an aarch64 3-byte struct is passed as `i64` and returned as `i24`; a 12-byte
integer struct is `[2 x i64]`, wider than the struct). **The reference is clang's output**, up to
the normalisations §4.8 lists, each argued safe there. A form that differs in more than spelling
can differ in register allocation (an array versus a first-class struct on aarch64).

**What clang showed that the notes above lack** (stage 2B; fixture `tests/extern_abi_struct/`,
six triples, clang 23.1.1 locally against clang 22 in CI; the gate compares by ABI argument, so
spelling differences between the two do not matter, but a clang that changes a rule would fail it):
- *SysV eightbyte types.* An INTEGER eightbyte is `ptr` for a lone pointer, `i64` for a lone 8-byte
  integer, the plain `i8`/`i16`/`i32` for a lone 1/2/4-byte integer with nothing else in that
  eightbyte (`{u32, double}` is `(i32, double)`), and otherwise an `iN` of 8 x min(size - start, 8)
  bits: `{float, u32}` is `i64`, three bytes `i24`, three `u16`s `i48`, nine bytes `(i64, i8)`,
  fifteen `(i64, i56)`, `{u32, u32, u32}` `(i64, i32)`. An SSE eightbyte is `double`, `float`, or
  `<2 x float>` for two floats (hence `LlFloat2`). A result of two eightbytes is a literal
  `{ t0, t1 }`.
- *MEMORY alignment.* `byval` is `align max(8, struct align)`; an `sret` result is `align` the
  struct's own (a 17-byte struct of bytes: `byval align 8`, `sret align 1`).
- *Registers.* 6 integer and 8 SSE; an `sret` result takes the first integer register. A struct
  that does not fit in the registers left goes through `getIndirectResult`: with no integer
  register left and at most 8 bytes it is a plain `iN` of its size (six `long`s then a lone
  pointer: `i64`, not `ptr`); otherwise `byval`. A failed fit does not consume registers: five
  `long`s, a 16-byte-aligned struct (stack), then a `long` puts the `long` in the sixth register.
- *Windows x64.* Exactly 1/2/4/8 bytes is an `iN`, whatever the fields (`float` is `i32`, two
  floats `i64`, a lone pointer `i64`), for the result too. Every other size is a pointer to a
  caller copy (`ptr align <struct align>`) and an `sret` result of that alignment.
- *AAPCS64.* A non-HFA of at most 8 bytes is an `i64` argument and an `iN` result (`i24`, `i40`,
  `i48`, `i56` occur); 9 to 16 bytes is `[2 x i64]` both ways; over 16 bytes is a pointer
  (`align` the struct's) and an `sret` of that alignment. An HFA argument is `[N x float|double]`,
  with `alignstack(8)` on Linux only (not Apple, not Windows arm64, which is Apple-style); its
  result is the literal struct. Nesting is flattened in the argument; in a result clang writes
  the nested braces, `{ {float, float}, {float, float} }`. We declare it flat, which is the same
  code: the gate compiles both spellings at all three arm64 triples and compares the assembly.
  There is no register counting on aarch64.
- *Pointers.* clang 23 writes a pointer-only struct as `ptr` or `[2 x ptr]` on aarch64; we emit
  `i64` and `[2 x i64]` (the target-neutral spelling Sprout uses for `Ptr`), and the gate reads
  `ptr` as `i64` inside a type.

## 4. Design

### 4.1 Surface

```sprout
import stdlib.foreign (Ptr, Mut, Const, U8, U32)

extern type StringView = (data: Ptr Const U8, length: Int)
extern type Future = (id: Int)
extern type RequestAdapterCallbackInfo =
  (next: Ptr Const Unit, mode: U32, callback: Ptr Const Unit, userdata1: Ptr Mut Unit,
   userdata2: Ptr Mut Unit)

extern fn wgpuDeviceSetLabel(d: Ptr Mut Unit, label: StringView) -> Unit !{IO}
extern fn wgpuInstanceRequestAdapter(i: Ptr Mut Unit, opts: Ptr Const Unit,
                                     info: RequestAdapterCallbackInfo) -> Future !{IO}
```

- `extern type T = (f: A, …)` is a record (spec §5.6.4) with C layout. Construction, `.field`,
  `with`, `export type T (..)` and cross-module use work as for any record. Fields are in C order.
- A field's type is a C scalar as #923 classifies it (`Int`, `Double`, `F32`, `I8`…`U32`,
  `Ptr m a`, or a non-linear `wrap`/alias of one) or another `extern type`. `Int` is `int64_t`,
  `Ptr` is a pointer. Rejected: `Bool`, `Char`, `String`, a type variable, any other heap type,
  a `linear` wrap (no ownership rule for a value copied into C and back).
- Not parametric, not `linear`, at least one field, no cycle through nested fields.
- An `extern type` may appear as an `extern fn` parameter or result, by value. Anywhere else it
  is an ordinary record value: it lives on the heap like any record, and its fields hold Sprout
  words (an `F32` field holds a `Double`, a `U8` an `Int`), converted at the boundary.

### 4.2 Layout

C's rule, the same on all five targets for these field types: each field at the next multiple of
its alignment; size rounded up to the struct's alignment, the largest field alignment. Sizes and
alignments: `I8`/`U8` 1, `I16`/`U16` 2, `I32`/`U32`/`F32` 4, `Int`/`Double`/`Ptr` 8; a nested
struct by its own layout. Computed in the compiler from the declaration, resolving wraps and
aliases with the table `c_class_of` uses.

### 4.3 Target

The compiler emits target-neutral IR today (`ir_lowering.ir_header` writes
`target triple = "unknown-unknown-unknown"`), and clang picks the target at link time. A
by-value struct makes the call target-specific:

- `Target` is a parsed (arch, OS) pair; the driver's argument is a `TargetArg` (`NoTarget`,
  `UnknownTarget raw` or `KnownTarget`), so an unreadable triple survives to the error that names it.
  `ir_pipeline` gains `compile_program_streaming_for(target, externs, prog)`, where `externs` says
  whether every extern is a DCE root (`--declare-all-externs`); the existing
  `compile_program_streaming(prog)` is it with `NoTarget`, so its 17 callers (15 in `tests/`) do not
  change. The batch path, `ast_to_ir.translate_program_for`, takes the target the same way. It lands
  in `ProgEnv.target`.
- Who supplies it: `compile_driver --target <triple>`; `sprout build`/`run`; the REPL and the
  analysis service (`analysis_service_driver.link_eval` already runs clang) ask
  `clang -print-target-triple` once per session; `just test-file` and the struct recipes.
- Triples are parsed, never compared as strings (`arm64-apple-darwin24.6.0` from
  `-print-target-triple`, `arm64-apple-macosx15.0.0` in clang's modules). The parser is tested on
  `arm64-apple-darwinNN`, `arm64-apple-macosxNN`, `x86_64-apple-darwin`, `x86_64-pc-linux-gnu`,
  `aarch64-linux-gnu`, `aarch64-unknown-linux-gnu`, `x86_64-pc-windows-msvc`,
  `aarch64-pc-windows-msvc`.
- **Lazy.** A struct extern is classified and declared only for a target the classifier knows
  (`KnownTarget`). With `NoTarget` or an `UnknownTarget` it is left out of the declares, with no
  error: an uncalled one costs nothing, including in a module with no `main`, where DCE keeps
  everything; a called one gets codegen's call error (§4.5), as before stage 2. The exception is
  `--declare-all-externs`, which asks for every extern to be declared: a struct extern then needs a
  known target and is an `Err` otherwise, never a panic: "by-value struct `StringView` in
  `wgpuDeviceSetLabel` needs `--target`" with none, "target `riscv64-unknown-linux-gnu` is not one
  of the supported C ABIs" with an unsupported one. `infer`, `--phase check`, the LSP and the IDE
  never see a target. `sprout build` passing `--target` on a host outside the five is harmless.
- **Every other module is byte-identical**, header included. Importing a binding module whose
  struct externs are never called changes nothing.

**Mismatch guard.** Clang overrides a module's triple and continues (`warn_fe_override_module`,
then `setTargetTriple`, in clang 22 `CodeGenAction.cpp`), and emitted IR is compiled on dozens of
paths, some with `-Wno-override-module`, some rewriting the triple (`instrument_ll.sh`). A header
check cannot cover them. Instead a module with a classified struct call references one marker
symbol per ABI, `@__sprout_abi_sysv_x86_64`, `@__sprout_abi_aapcs64`, `@__sprout_abi_aapcs64_apple`,
`@__sprout_abi_win_x64` or `@__sprout_abi_win_arm64`, through a used internal global:

```llvm
@__sprout_abi_sysv_x86_64 = external global i8
@__sprout_abi_ref = internal global ptr @__sprout_abi_sysv_x86_64
@llvm.used = appending global [1 x ptr] [ptr @__sprout_abi_ref], section "llvm.metadata"
```

The pointer's relocation is what leaves an undefined symbol in the object. Naming the marker in
`@llvm.used` directly does not: compiled `-c -O2`, `nm` shows no undefined marker for
`x86_64-unknown-linux-gnu` or `x86_64-pc-windows-msvc`, only for `arm64-apple-macosx`. With the
indirection all three show `U __sprout_abi_sysv_x86_64`, and a macOS host link without the
marker fails, `-dead_strip` included. The runtime defines
exactly one, chosen by `#if` on the compiler's predefined macros. IR classified for one target and
linked for another fails to link, naming the ABI, on every path that links the runtime. This is a
runtime addition (five `const char` data symbols, one compiled in), not a callable builtin;
approved under AGENTS.md Collaboration rule 6.

Premise: nothing the compiler, the prelude, the examples or the smoke shapes call is a struct
extern, so the seed and the golden IR stay neutral. Stdlib may declare struct externs (unused
ones change nothing), but a stdlib *call* of one makes every program that reaches it need a
target.

### 4.4 Classification

`CClass` gains `CStruct Layout`. Per target, a classifier maps the parameter list and the result
to (the subset of clang's `ABIArgInfo` these targets need):

```
StructPass = DirectSplit (List LlType)  # several arguments            (SysV eightbytes)
           | DirectAgg LlType Bool      # one array argument, alignstack(8)?     (AAPCS64)
           | DirectInt Int              # one iN (Win x64 1/2/4/8 B; AAPCS64 <= 8 B; SysV <= 8 B out of regs)
           | ByVal Int Int              # stack copy: size, align      (SysV MEMORY)
           | Indirect                   # `ptr align A` to a caller copy (AAPCS64 > 16 B, Win x64)
StructRet  = RetDirect LlType           # {ptr, i64}, [2 x i64], i64, i24, {float, float, float}
           | RetSret Int Int            # hidden result pointer, first argument
```

SysV classification depends on the registers the earlier arguments used (6 integer, 8 SSE), so
it runs over the whole parameter list, scalars included; an `sret` result takes the first integer
register. An HFA result is the literal struct type clang's named `%struct.X` stands for.

As built (`stdlib/compiler/c_abi.sprout`, `c_layout.shape_of`): `LlType` gains `LlFloat2`
(`<2 x float>`); a register-passed SysV struct is always a `DirectSplit`, even for one eightbyte;
`DirectInt` carries the width in bits. An `Indirect` parameter is declared `ptr align A`, with A
the struct's alignment: clang's `dead_on_return` and `noalias` are left out (they only license
optimisations and an older LLVM may not read them), and the `align` is what tells the gate an
indirect struct from a split pointer. The gate does not compare it with clang's (§4.8). Classification runs in `ast_to_ir.collect_extern_decls`,
for the streaming and the batch path, and only when the program has a struct extern. Under
`--declare-all-externs` a struct extern with no `--target` is `by-value struct `V` in `f` needs
`--target``, and an unsupported one `target `raw` is not one of the supported C ABIs (x86-64 and
arm64 Linux, macOS, Windows)`; otherwise a target the classifier cannot use leaves the extern
undeclared (§4.3, Lazy). The batch path lowers with `ir_lowering.lower_program_for(target, prog)`
and the target `translate_program_for` was given, so it writes the marker too.
A call of a struct extern is a call of its shim (§4.5), so `ir_lowering.struct_call_error` (from
`ir_pipeline.emit_one_fn_rooted`; the batch path panics like a header conflict) is now only the structural check
of §4.5, never reached by a program that went through `ast_to_ir`.

### 4.5 The shim of a struct extern: record or flat

All marshalling for an extern lives in one synthesized Sprout function, its **shim**: the record
shim, or the flat shim when a record literal is passed (§4.5, the flat shim); one builder makes
both, so every route to the extern goes through the same code. An `extern fn f` with a struct parameter or
result is a *struct extern*.

- **The marshalled set** is computed once, into `ProgEnv`: the struct externs, minus names a
  Sprout `fn` defines (`ast_to_ir.defined_fn_names`) and `ir_lowering.extern_skip_names`, the
  same exclusions `extern_abi_table` applies. Both `ast_to_ir` and lowering read it; neither
  recomputes it.
- **Name resolution.** For a name in the set, the callee and value resolution of `ast_to_ir`
  (direct calls, `eta_wrapper_for` over `build_fn_arities`, the CPR worker path that
  `synth_extern_body` feeds) resolves `f` to the shim `__sprout_cshim$f`, an ordinary
  `i64 (i64 …)` Sprout function. Records go in, a record comes out. An extern used as a value,
  passed to `list_map` or bound by `let g = f`, gets the shim too.
- **The shim body**, built as IR blocks in `ast_to_ir`, so `ir_rooting` sees every allocation and
  read. One new op, `IRCSlot slot size align`: a stack slot whose address is the i64 SSA `slot`.
  - Argument: read each leaf field (`IRGetField`, nesting followed) and store it into a slot at
    its offset with `IRStore` and a `MemChunk` of its C width (the #923 conversion: truncate,
    round to `float`).
  - Call: a second new op, `IRCCall r f args`, carries the slot addresses in struct positions and
    the result slot as a hidden operand. Only a shim emits it.
  - Result: `IRLoad` each leaf field from the result slot (sign- or zero-extended, widened from
    `float`) and build the record through `finish_make_ctor`, inner structs first; each
    allocation is a visible trigger, so the inner record is rooted across the outer one's.
- **Slot size** is the larger of the struct's size and the coerced type's size, alignment the
  larger of both, raised to 16 for an `Indirect` or `RetSret` slot on Windows x64. Every slot is
  zero-filled before its stores, per call.
- **Detectable mistakes.** Lowering rejects, as an `Err`, an `IRCall` whose callee is in the
  marshalled set, and an `IRCCall` whose callee is not.
- **DCE.** A struct extern's declaration is not a root (`dce.sprout` roots every
  `TExternFnDecl` today); its shim is an ordinary function, live when referenced, and the extern
  is declared and classified only when a live shim calls it.
- `IRCall` does not change. `ir_rooting` gets arms for the two ops in its five exhaustive matches
  (`op_triggers_gc`, `op_produces_simple_heap`, `op_uses`, `op_def`, `op_exposes_operands`):
  `IRCSlot` is a non-trigger with a non-heap result, `IRCCall` a trigger like any extern call.
  So do `sprout_ir.op_direct_callee`, `print_op` and every other exhaustive `IROp` match.

As built (`ast_to_ir.sprout`; stage 3B):

- **The marshalled set** is `ProgEnv.marshalled`, `Dict String Marshal`, the second result of
  `collect_extern_decls`. A `Marshal` is the `ExternAbi` and, per parameter and for the result, a
  `MarshalPos`: `MPStruct c_layout.MarshalPlan` for an extern type, `MPScalar kind` for anything else,
  the kind being what a direct `IRCall` of the extern would carry. `c_layout.marshal_plan` is the plan:
  the record's name, size, alignment and fields in declaration order, each an `MScalar offset chunk`
  or an `MNested offset plan`, from the same `placed_in` walk as `layout_of`. `collect_extern_decls`
  keeps only what `ir_lowering.extern_abi_table` keeps, so the set and lowering's table agree. Both
  builders (`translate_program_after_classify`, `ir_pipeline.compile_reachable`) call it once and bind
  the final `ProgEnv` once, so the alloc-summary pre-pass, the per-decl stream, the workers and
  `__sprout_init_globals` all read it.
- **The shim** is `__sprout_cshim$<f>`, built by `build_shim` from IR ops (no typed AST). It is minted
  by `shim_for` at the first reference, into the referencing function's lifted list, and memoised in
  `eta_wrappers_ref` under the extern's own name, so `with_fresh_refs` covers the pre-pass. Its next free
  `%t$N` index is registered in `lifted_idx_ref`. Parameters are `a0`, `a1`, ...: a struct one is heap,
  a scalar one has the kind its annotation gives. A struct argument is an `IRCSlot` sized by
  `ir_lowering.slot_extent`, then per field an `IRGetField`, an `IRConst` of the absolute offset and an
  `IRStore` of the field's chunk. A struct result gets a slot, the `IRCCall`, then `IRLoad`s and one
  `IRMakeCtor` per record, inner first. `IRMakeCtor` is built directly, not through `finish_make_ctor`: an
  extern type is never linear, so no reuse token can apply, and only its arity check (`boxed_arity_error`) is
  needed.
- **Name resolution.** A call (`translate_struct_extern_call`) checks the argument count, mints the shim and
  emits an `IRCall` of it through `finish_direct_call`. A value (`translate_struct_extern_value`) is the
  closure of `eta_wrapper_for` over the shim. A struct extern outside `marshalled` is an `Err`: with a known
  target its name is one the runtime header declares (`ir_lowering.header_conflict_message`), otherwise the
  target error of §4.3. No CPR worker is planned for a struct extern (`cpr_result` is false), and
  `emit_worker_for` keeps `reject_struct_extern` as an internal-error backstop; a Sprout fn whose worker body
  calls one reaches it through the direct call path.
- **Tests.** `tests/extern_abi/struct_*.spr` (run, with a C fixture, by `just extern-abi-e2e` at `-O0`
  and `-O2`, with `--target` the host's and `check_extern_abi.sh --struct`): every shape on both sides, a
  struct beside narrow scalars and a `Unit` result, the five exhaustion prototypes, the three routes of
  premise 1, a nested result (the recipe runs every fixture under `SPROUT_GC_STRESS=1`, premise 2) and a
  loop of 10^6 struct calls in a 1 MiB task (premise 4). Premise 7 and the arity check are
  `tests/stdlib/compiler/test_struct_extern_ir.spr`; the shim's streaming run, and the missing-target errors
  by every route, `just test-target-flags`.

- **The flat shim** (stage 3D). The record shim costs a call and an argument record per call, and
  LLVM cannot remove a GC allocation. So a struct extern has a second shim,
  `__sprout_cshim_flat$<f>`, that takes each struct parameter as its scalar leaves, depth-first in
  field order (a nested extern type flattened), instead of a record handle. A leaf parameter has the
  kind of its field (`fk.fk_at`); a scalar parameter is as in the record shim.
  - **One builder.** `build_shim` makes both. They differ only in `LeafSrc`, where a leaf comes from:
    `FromRecord` reads field `k` of the record parameter with `IRGetField` (the record shim);
    `FromParams` takes the next of its own leaf parameters, minted as it goes (the flat one).
    `shim_args`, the slot (`slot_extent`), `store_fields`, the `IRCCall` and the result rebuild are
    shared, so the marshalling, the one chokepoint, is the same code on both routes.
  - **The call site.** `translate_struct_extern_call` takes the flat route for a direct, saturated call
    where at least one struct position holds a record literal of that extern type
    (`typed_ast.TRecord` whose name is the position's). Per struct position (`flat_args`): a literal
    contributes its field expressions, translated and ordered by `record_literal_exprs`, the one
    function the record literal's own translation also uses, with no `IRMakeCtor`; a nested field
    that is itself a literal of an extern type is flattened the same way, any other nested value is
    translated and read leaf by leaf with `IRGetField` (`record_leaves`). Any other expression at a
    struct position is translated as an argument is, then its leaves are read with `IRGetField` at that
    point. The call is an `IRCall` of the flat shim with the leaves. A value use (the eta wrapper) and a
    call with no literal argument keep the record shim.
  - **Evaluation order.** The call's arguments left to right, as for any call; within a literal its
    fields in declaration order, whatever order the source wrote them in (the order the record
    literal evaluates in, `record_literal_exprs`), a nested literal's fields where the nested field
    sits. The record route gives the same order, so a program prints the same either way.
  - **Memo.** The flat shim is memoised in `eta_wrappers_ref` under `"flat$" ++ f` (the record shim's
    key is `f`, its eta wrapper's the shim's name), with its own `lifted_idx_ref` entry, and is
    minted on first use, so a program that never passes a literal has none and every existing
    program's IR is unchanged.
  - **What does not take it.** A record with a bare use besides the call (stored, returned, passed
    at a parameter that is not field-only): the call is the record route. A record let-bound and only
    passed (`let sv = R(..) in f(sv)`, or the same as a `do` step), and a builder call (`f(mkv(n))`),
    do take it: `rec_inline` splits the let or inlines the builder and the call gets a literal
    ([record-sra-v0.md](record-sra-v0.md) §10). Not split: a builder written as a field of a literal at
    the position, a branch written at the position (both split when another position of the call holds a
    builder call: every non-trivial argument is then let-bound), a struct extern used as a value.

### 4.6 Lowering

- **Slots.** `lower_fn_with_abis` (the streaming path's per-function lowering; `lower_fn` is the
  batch wrapper over it) collects a function's `IRCSlot`s and emits each `alloca [N x i8], align
  A` after the entry label, before `IRTcoEntry`'s `stacksave`, so SROA, which scans the entry
  block, can see it. The op lowers to a `ptrtoint`; the zero fill is a `memset` at the op.
- **Calls.** The `IRCCall` arm passes each struct position by its `StructPass`:
  `DirectSplit`/`DirectAgg`/`DirectInt` load the coerced value(s) from the slot; `ByVal` passes
  `ptr byval([N x i8]) align A`; `Indirect` passes the pointer; `RetDirect` stores the returned
  value into the result slot; `RetSret` passes it first as `ptr sret([N x i8]) align A`. Scalar
  positions convert as #923 does. The `declare` has the same types and attributes.
- **Datalayout.** The module has no `target datalayout`; clang applies the target's at link
  time. Field accesses do not depend on it: every slot access uses a byte-offset
  `getelementptr i8` and an explicit `align`, as the `stdlib.foreign` ops do (`mem_store_int`),
  and no struct-typed `getelementptr` is emitted. Coerced loads and the `RetDirect` store do: a
  typed load or store of `{i64, i32}` moves its target alloc size (16 bytes on x86-64), not the
  struct's 12. The slot-size rule (§4.5) is computed in Sprout from the same ABI rules and must
  match that alloc size; premise 3's tests check it on the required job and on macOS.
- **SROA is checked, not assumed.** Slots are addressed through `inttoptr` of the `ptrtoint`, as
  every `IRLoad`/`IRStore` is (`mem_addr_ir`). The acceptance check of §6.1's measurement is no
  `alloca` left in the `-O2` IR of a `DirectSplit` call; if one is, the slot ops address the
  alloca pointer directly. As built (3C): no `alloca [N x i8]` is left at `-O2` in the fixtures that
  pass every struct in registers, so the slot ops keep the `inttoptr` form; see §6.1 and
  `scripts/check_struct_sroa.sh`, which `just extern-abi-e2e` runs.

### 4.7 Type checking and errors

- A forbidden field: "field `name` of extern type `T` has type `String`, which C cannot hold;
  use `Ptr`". Same shape for `Bool`, `Char`, a type variable and a linear wrap.
- A parametric, linear, empty or cyclic `extern type`: rejected at the declaration.
- In an `extern fn` signature, an `extern type` or an alias of one is by value; a `wrap` of one is
  rejected in v0.
- A struct call with no target, or an unrecognised one: a codegen `Err` (§4.3).

### 4.8 The gate

`just extern-abi-check` compares each `declare` with clang's view on the host
(docs/extern-c-abi-v0.md §4.5). It grows a struct mode over a fixture, run for six triples
(`x86_64-unknown-linux-gnu`, `x86_64-apple-darwin`, `aarch64-unknown-linux-gnu`,
`arm64-apple-macosx`, `x86_64-pc-windows-msvc`, `aarch64-pc-windows-msvc`): C prototypes compiled
by `clang --target=<t> -S -emit-llvm`, against the same prototypes declared in Sprout and
compiled with `--target <t> --declare-all-externs`. The flag keeps today's DCE rule for the gate's
build only (every extern a root, as the scalar mode already relies on), so fixtures are declared
and classified without being called. The fixture has struct shapes (all-integer of sizes 1–24, HFAs of
1–5 floats and doubles, mixed, nested, pointer-only of 8 and 16 bytes, the three `webgpu.h`
structs) and register-exhaustion prototypes (six integers then an 8-byte struct; five integers
then 16 bytes; seven doubles then two doubles; an `sret` result with six integers; seven integers
then 16 bytes on aarch64).

`check_extern_abi.sh --struct` learns three things and normalises two spellings (it also reads
`ptr` as `i64` in any type, and flattens nested braces):
- `byval`, `sret`: compares the pointee's size and the `align`, not its spelling. The backend
  uses only size and alignment for both, so `[32 x i8]` and `%struct.D4` of 32 bytes, both
  `align 8`, are the same argument.
- `alignstack(n)`: compared.
- A named struct type (`%struct.F12`) is resolved through clang's type definitions to its
  literal body before comparing.
- An indirect parameter (`ptr align N` here, `ptr dead_on_return` or `byref` in clang, with or
  without an `align`) is compared as indirect, not by its `align`: that `align` is an optimiser fact
  about the pointee, which clang 22 omits and clang 23 writes. A plain pointer is `i64` here and a
  bare `ptr` in clang.

`just extern-abi-struct-check` (`scripts/extern_abi_struct_gate.sh`, in `just dod` and
`ci-fast-gates`) runs all of it; the checker's accept and reject fixtures are
`tests/extern_abi_gate/struct/`. Besides the classifier it checks, per triple, the undefined
marker symbol in the object (`nm`), and on the host that the IR of a host-ABI program links and
the IR of another ABI does not, with the linker naming the marker (§5, premise 5).

Each fixture module is also compiled `clang -c --target=<t>` for all six triples, so every
lowering passes the verifier and the backend even where it is not run. The layout check:
`--emit-c-layouts` dumps each fixture struct's size, alignment and offsets, and a generated C file
`_Static_assert`s them against `sizeof` and `offsetof` per triple. It cannot check a user's
declaration against a header it does not name (§11).

**Execution.** `just extern-abi-e2e` adds struct calls through a C fixture, at `-O0` and `-O2`.
The required Linux job runs SysV. The `macos` job (arm64, advisory) gains `extern-abi-e2e`. aarch64
Linux (a release target) and both Windows ABIs are compiled but not executed; aarch64 Linux
differs from Apple only in `alignstack`, which the text gate compares.

## 5. Premises

1. Every emitted call of a struct extern is marshalled: direct, through an eta wrapper, through
   the CPR worker. Structural: name resolution yields the shim, and lowering rejects an `IRCall`
   to a marshalled name. Tests: each of the three routes, `U32` and `F32` fields, struct result.
   Stage 3's lift of stage 2's rejection rests on this premise.
2. Rooting sees every allocation of a struct result (§4.5). Test: a nested result under
   `SPROUT_GC_STRESS=1`.
3. A slot is never smaller than what is loaded from or stored to it. Tests: x86-64
   `{int, int, int}` (result `{i64, i32}`, 16 bytes stored for a 12-byte struct), on the required
   job; aarch64 3- and 12-byte structs, argument and result.
4. A slot is allocated once per activation, not per loop iteration. The slot lives in the shim,
   which never loops, so it holds by construction; the entry-block hoisting is pinned by
   `test_cslot_lowering.spr` ("the allocas come first in the entry block"). Test: a self-TCO loop
   of 10^6 struct calls in a 1 MiB green task, which guards the task stack at `-O2`, where the
   shim is inlined into the loop.
5. IR classified for one target is never linked for another (§4.3 mismatch guard). Tests: `nm`
   shows the undefined marker in objects for all six triples (needs no sysroot); link a
   SysV-classified module for `aarch64` and expect the missing-symbol error.
6. The seed and golden IR stay neutral. Test: `verify-bootstrap-fixed-point` and
   `ir-golden-diff`, unchanged.
7. A shadowed name is never marshalled: a Sprout `fn` named like a struct extern is called as a
   Sprout function. Test.
8. The classifier matches clang on every fixture prototype and triple (§4.8).

## 6. Alternatives

- **Generated C stub (cgo model).** Rejected by decision: a second file through every build path.
- **Marshal inside `lower_extern_call`**, as #923 does for scalars. Rejected: lowering runs after
  `ir_rooting`, so a result record built there is unrooted, and a nested one needs two
  allocations (premise 2).
- **Marshal at each call site in `ast_to_ir`.** Rejected: the eta wrapper and the CPR worker
  call an extern without passing through the call site, so a struct extern used as a value
  would hand record handles to C (premise 1). The shim is the one chokepoint.
- **Emit ABI-equivalent canonical types freely.** Rejected: on aarch64 an array argument and a
  first-class struct differ in whether the backend may split them. Only the two normalisations
  in §4.8, each argued, are allowed.
- **Header-triple check in build scripts.** Rejected: clang overrides the triple and continues,
  and most compile paths are not scripts (§4.3).
- **Structs as tuples, or any scalar-field record.** Rejected by decision (implicit C layout).

## 6.1 Design invariants

- No silent drop of a linear value: neither an `extern type` nor a field of one can be linear.
- Failure is a value: a missing target and a bad field are compile errors; a target mismatch is
  a link error.
- No new abort: none.
- Explicit over implicit: C layout only where `extern type` says so.
- Typical workloads: C APIs with small structs (graphics, audio, libc); unions and arrays are the
  next gap.
- Performance: measured before stage 3 lands, on a `wgpuDeviceSetLabel`-shaped call in a loop at
  `-O2`, against the same call through a C shim taking two scalars; with the SROA check of §4.6.
- Cited theorem: none.

**As measured.** `bench/struct_call/bench.sh 9`, Apple M3 Pro, clang 23.1.8,
`arm64-apple-darwin24.6.0`; 50,000,000 calls per run, medians of nine runs
(`bench/results-2026-12-24-struct-call.md`). `set_label(device, StringView(data, length))` against
`set_label2(device, data, length)`, the C side adding into a volatile global in its own translation
unit. Stage 3C, before the flat shim (load average about 6), then stage 3D (about 9):

| path | 3C ns/call | 3C / scalar | 3D ns/call | 3D / scalar |
|---|---:|---:|---:|---:|
| `scalar`: two scalars | 0.83 | 1.00x | 0.83 | 1.00x |
| `struct`: a record literal in the call | 7.78 | 9.39x | 0.92 | 1.11x |
| `struct_reuse`: one record, built before the loop | 1.11 | 1.34x | 0.83 | 0.99x |

A record that is bound (`let..in` or a `do` step) or built by a function, then passed, costs what the
record route does until `rec_inline` splits it ([record-sra-v0.md](record-sra-v0.md) §10, 3D did not):
median ns per call, same program and machine type, load 13 to 25
(`bench/results-2026-12-26-struct-sinks.md`):

| path | before §10 | after §10 |
|---|---:|---:|
| `struct_let`: `let label = StringView(..)` in the loop, passed | 8.62 (9.7x) | 0.83 (0.99x) |
| `struct_do_let`: the same as a `do` step | 8.93 (10.0x) | 0.90 (1.08x) |
| `struct_builder`: `view(data, length)` returns the record | 8.48 (9.5x) | 0.85 (1.01x) |

In 3C the record allocation dominated, not the shim: reusing the record left 1.3x, so the `struct` path
was 9.4x, above the 2x the design allows. Stage 3D removed it: a record literal passed to a struct extern
is not built (§4.5, the flat shim), and `struct` is 1.1x. The record shim is unchanged and still serves a
record that exists already, as `struct_reuse` shows. SROA acceptance (§4.6): the slot is gone from the
`-O2` IR, in both shims and where they are inlined into the loop, so the slot ops still address the
`ptrtoint` through `inttoptr`. Checked here on AAPCS64 Apple (`DirectAgg`), where `[2 x i64]` is the
passing form; the SysV `DirectSplit` form is checked by the same recipe on the Linux CI job and has not
been run on this machine.

## 7. Compatibility

No existing program changes: `extern type` is new syntax, `extern` is already a keyword, and IR
without by-value structs is byte-identical. A struct-passing program needs a target, which the
launcher and the REPL supply.

## 8. Tests

- Parser and formatter: `extern type` forms round-trip; a sum (`extern type T = | A | B`) is
  rejected.
- Type errors: each forbidden field type, a linear wrap field, a parametric, linear, empty and
  cyclic `extern type`, a `wrap` of an `extern type` in a signature.
- Layout: size, alignment and offsets of padded, nested and single-field structs.
- Classification, per triple, against clang's text (§4.8); triple parsing (§4.3).
- `ir_rooting` classification of `IRCSlot` and `IRCCall`, as
  `tests/stdlib/compiler/test_ir_mem_ops.spr` does for the memory ops.
- Lowering: IR text for every `StructPass` and `StructRet` case; slots after the entry label;
  16-byte alignment of Windows x64 `Indirect` and `RetSret` slots; lowering's two rejections.
- E2E: a C fixture taking and returning each shape, including the exhaustion prototypes: five
  integers, a 16-byte struct, then one integer, which must land in `r9`.
- DCE: a program that imports a struct extern and never calls it compiles without a target, and
  its IR is unchanged.
- Premises 1–8 as listed in §5.
- Missing target: the codegen error, and none from `--phase check`.

## 9. Stages

1. ~~`extern type`: parse, format, check, layout. Any reference to a struct extern (call or value)
   is an `Err` in `ast_to_ir`, and no struct extern is declared, so no record handle reaches C.~~
   Landed. `stdlib/compiler/c_layout.sprout` holds the rules and the layout; the check runs in
   `checker.typecheck_enforced`, on bundled declarations only (it compares canonical names), so
   the unbundled `check_program_with_env` does not run it.
2. Target plumbing; a struct extern's declaration stops being a DCE root (`dce.sprout` roots
   every `TExternFnDecl` today), with the import-only test of §8, before any struct extern is
   declared; the classifier for all five ABIs, declares for struct externs, the gate's
   struct mode and the mismatch guard. References still rejected.
   - 2A, landed: `target.sprout`, `--target` and `--declare-all-externs` on `compile_driver`,
     `ProgEnv.target`, the launcher and `just test-file` supplying the target, struct externs not
     DCE roots (`dce.ExternRoots`), the import-only test (`just test-target-flags`). Emitted IR is
     byte-identical for every existing program.
   - 2B, landed: the classifier (`c_abi.sprout`), struct-extern declares, the marker symbols
     (`runtime/sprout_runtime.c`, `target.abi_marker`), the gate's struct mode, the missing-target
     and unsupported-target errors, `--emit-c-layouts`, `just extern-abi-struct-check`.
3. ~~Shims, `IRCSlot`, `IRCCall`, lowering; references now resolve to the shim; e2e tests; the
   measurement. The REPL (`sproutd`) and the analysis service supply the target here: until a
   shim exists no path there can classify a struct call, so 2A leaves them on `NoTarget`.~~ Landed
   in three parts.
   - 3A, landed: `IRCSlot` and `IRCCall` (`sprout_ir`), their `ir_rooting` classification, their
     lowering (entry-block slot allocas, per-`StructPass` loads and operands, `RetDirect` store and
     `RetSret`), `ir_lowering.slot_extent` and the two rejections in `struct_call_error`. No producer
     yet: `ast_to_ir` emits neither op, so every existing program's IR is unchanged.
   - 3B, landed: `c_layout.marshal_plan`, `ProgEnv.marshalled`, the shim, and name resolution through it
     for a direct call, a value and a CPR worker (§4.5, as built); the end-to-end tests of §8 under
     `tests/extern_abi/`. A struct extern can be called, by every route, when the program has a target.
   - 3C, landed: `compiler.compile_question_ir` takes a `target.TargetArg`; the analysis service
     (`analysis_service_driver.build_startup_state`, so `sproutd`'s REPL too) asks
     `clang -print-target-triple` once and keeps the parsed target in `StartupState`, `NoTarget` when
     clang cannot be run, and passes it to every eval; the eval link stays without `--target`, so the
     two agree. `compile_full_ir` keeps `NoTarget`. The measurement and SROA check of §6.1
     (`bench/struct_call/`, `scripts/check_struct_sroa.sh` run by `extern-abi-e2e`); `extern-abi-e2e` in
     the `macos` CI job. Tests: `tests/stdlib/compiler/test_eval_question.spr` calls libc's `div` through
     the service and checks the value, `test_repl_eval_typed.spr` checks the shim and the ABI marker per
     target at `compile_question_ir`.
   - 3D, landed: the flat shim (§4.5): a record literal passed to a struct extern is not built. The
     measurement of §6.1 moved the `struct` path from 9.4x to the figure there. Tests:
     `tests/stdlib/compiler/test_struct_extern_ir.spr` (the call, the two shims' shared ops, the order),
     `tests/extern_abi/struct_literals.spr` (reordered and nested literals, side effects, mixed
     literal and variable, allocating fields) and a record-route call for every shape of
     `struct_shapes.spr`, `tests/target_flags/shim_once.spr` (one of each shim) and the SROA check on
     `struct_literals`.
4. By pointer: read and write a whole `extern type` at an offset, and size, alignment and offset
   queries. Surface designed in that stage.

## 10. Docs and CI

spec §3 (extern boundary) and §5.6.4 (records); docs/extern-c-abi-v0.md and
docs/foreign-memory-v0.md non-goals; docs/windows-port-v0.md §1.1 (target-neutral IR) and its
x86-64-only non-goal; docs/llvm-value-types-v0.md §2; compiler-internals.md §Extern calls convert
per C class (the shim is the chokepoint for struct externs); gates.md (struct mode, mismatch
guard); stdlib-reference; README §Limits; AGENTS.md's raw single-file line (`--target` for struct
tests); `runtime/APPROVED_BUILTINS` or its equivalent for the marker symbols. CI: `extern-abi-e2e`
in the `macos` job.

## 11. Open questions

- Checking a declaration against the real header: it needs the C type's name
  (`extern type StringView as "WGPUStringView"`?) and the header at build time.
- Stage 4's surface: Sprout has no type-level `sizeof(T)`; a query needs a value or a proxy.
- `Bool` as a C `bool` field (1 byte) rather than rejected.
- `sprout build` cannot pass link flags (`-lwgpu`), so a program using a C library is linked by
  hand; a separate backlog item.
