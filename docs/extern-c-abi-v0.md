# Extern C ABI v0: C scalar types at the `extern fn` boundary

Status: **landed** (all stages in §9). Open work is in `BACKLOG.md` (§10).
Issue: #923. Siblings: #924 (`stdlib.foreign`, landed, docs/foreign-memory-v0.md), #925 (C struct
layout; its struct externs are declared per target, docs/c-structs-v0.md §4.4), #926 (C calling Sprout).

## 1. Problem

Every `extern fn` argument and result is an `i64` at run time (spec §3). The compiler keeps only an
extern's name and arity: `ast_to_ir.collect_extern_decls` returns `(name, arity)`, and
`ir_lowering.lower_extern_decls_loop` writes `declare i64 @f(i64, …)`. Each call writes
`call i64 @f(i64 …)`.

That is right for an `Int`, a pointer and a heap handle. It is wrong for the rest of C:

- **`double`.** A `Double` crosses as its IEEE bits in an integer register. A C function taking
  `double` reads an FP register and gets whatever is there. Today the C side must take
  `long long` and `memcpy` the bits, so no C library with a `double` parameter can be called
  directly.
- **`float`.** There is no way to pass one: a C `float` parameter called with `Double 1.5` received
  bits `0x9` (macOS arm64; `1.5f` is `0x3FC00000`).
- **Narrow integer results.** A `uint32_t` result is read as `i64`, but its upper 32 bits are
  unspecified on x86-64 SysV and on AAPCS64 (§3.2). Today's `_Bool` rule in
  `compiler-internals.md` (§"Bool-returning externs must be defined `long long`") is this bug for
  one width.
- **Narrow integer arguments.** Apple arm64 requires the caller to extend an argument narrower
  than 32 bits, and the callee may rely on it (§3.2).
- **`void` results.** An extern returning `Unit` is declared `i64`; a C `void` function leaves the
  return register undefined, and the declaration does not match the definition.

## 2. Goals and non-goals

Goals:
- An extern signature states each C scalar type, and the compiler passes it with the C ABI:
  FP registers for `double`/`float`, the right width and extension for small integers, `void`
  for `Unit`.
- No glue: a C function taking `float`, `uint32_t` or `double`, or returning `void`, is called
  directly.
- One convention for user externs and the runtime's own.
- A mismatch between a declaration and the C function is caught by a gate, not at run time.

Non-goals:
- Sized number types in the language. The boundary types carry no arithmetic.
- Structs by value (#925, `docs/c-structs-v0.md`), callbacks into Sprout (#926, `docs/c-callbacks-v0.md`), variadic C functions.
- Targets other than x86-64 and aarch64 (32-bit is unsupported, spec §3).

## 3. Prior art

### 3.1 How a signature names a C scalar

| Language | How the type is written | Narrowing out of range | Source |
|---|---|---|---|
| Haskell 2010 | Native types; `CInt`/`CFloat` are newtypes, and a newtype of a marshallable type is marshallable | user `fromIntegral`, wraps | [Report §8.4.2](https://www.haskell.org/onlinereport/haskell2010/haskellch8.html); [`Foreign.C.Types`](https://hackage.haskell.org/package/base/docs/Foreign-C-Types.html) |
| OCaml | `external` + `[@unboxed]`/`[@untagged]`; float → `double`, int → `intnat`. No f32: a C `float` needs a C stub | C stub | [manual §11.1](https://ocaml.org/manual/5.3/intfc.html) |
| Lean 4 | `@[extern]` with `UInt8..64`, `Float` (`double`), `Float32`; unboxed at the boundary | `toUInt8` truncates | [Lean reference, FFI](https://lean-lang.org/doc/reference/latest/Run-Time-Code/Foreign-Function-Interface/); `lean.h` |
| Go cgo | Separate boundary types `C.int`, `C.float` | conversion wraps | [`cmd/cgo`](https://pkg.go.dev/cmd/cgo); [spec §Conversions](https://go.dev/ref/spec#Conversions) |
| Java Panama | `FunctionDescriptor` of `ValueLayout`s; Java types unchanged | user cast wraps; the linker widens sub-int args | [`Linker`](https://docs.oracle.com/en/java/javase/22/docs/api/java.base/java/lang/foreign/Linker.html) |
| Rust | Native `f32`/`i32`; `c_int`, `c_float` are aliases | `as` wraps, `try_from` checks | [`core::ffi::c_int`](https://doc.rust-lang.org/core/ffi/type.c_int.html); [Reference, `as`](https://doc.rust-lang.org/reference/expressions/operator-expr.html) |
| Zig | Native `c_int`, `f32` | `@intCast` is checked illegal behaviour, `@truncate` wraps | [reference 0.14.0, §C Type Primitives, §@intCast](https://ziglang.org/documentation/0.14.0/) |
| Swift | Aliases `CFloat = Float`, `CInt = Int32` | `Int32(x)` traps, `truncatingIfNeeded` wraps | [`CFloat`](https://developer.apple.com/documentation/swift/cfloat); [`BinaryInteger`](https://developer.apple.com/documentation/swift/binaryinteger) |

Two findings drive the design:
- **The language's `double` always crosses as a C `double`.** Haskell `Double`, Lean `Float`, OCaml
  unboxed `float`, Rust `f64`, Java `JAVA_DOUBLE`. None passes it as integer bits.
- **Where the language has no type for a C width, it adds one at the boundary** (Haskell's
  newtypes, Go's `C.` types). Only OCaml has none, and it pays with a C stub.

### 3.2 ABI facts

- **Apple arm64:** "The caller of a function is responsible for signing or zero-extending any
  argument with fewer than 32 bits" ([Writing ARM64 code for Apple platforms](https://developer.apple.com/documentation/xcode/writing-arm64-code-for-apple-platforms)).
  [AAPCS64](https://github.com/ARM-software/abi-aa/blob/main/aapcs64/aapcs64.rst) leaves the
  unused bits of a register-passed value unspecified, results included.
- **x86-64 SysV:** the bits of an INTEGER-class value beyond its memory size are unspecified when
  passed or returned; "the consumer side of those values needs to extend them"
  ([psABI](https://gitlab.com/x86-psABIs/x86-64-ABI)). Older clang assumed extended arguments
  in the callee; recent clang extends in the caller and does not assume it, except on Darwin,
  PlayStation and Windows ([clang release notes](https://clang.llvm.org/docs/ReleaseNotes.html)).
- **LLVM:** `signext`/`zeroext` on a call argument tells the code generator to extend it as the
  target ABI requires; on a call-site *result* it *assumes* the callee extended, and is undefined
  behaviour otherwise ([LangRef, Parameter Attributes](https://llvm.org/docs/LangRef.html#parameter-attributes)).

So the rule that is safe against every callee: **extend narrow arguments in the caller; never
assume a narrow result is extended.**

Checked on macOS arm64: an IR file with the `unknown-unknown-unknown` triple Sprout emits, compiled
by clang, passes a `float` in `s0`, a `double` in `d1`, and sign-extends an `i8 signext`
argument (`sxtb`). Clang overrides the module triple with the host's.

## 4. Design

### 4.1 Surface

`Double` in an extern means C `double`. `Unit` as a result means `void`. The other C scalars are
abstract `wrap`s in `stdlib.foreign`:

```sprout
export wrap F32 = Double      # C float
export wrap I8 = Int          # int8_t      (and I16, I32)
export wrap U8 = Int          # uint8_t     (and U16, U32)

export fn u8(n: Int) -> U8 =                # panics when n is outside 0..255
export fn u8_wrapping(n: Int) -> U8 =       # keeps the low 8 bits, two's complement
export fn u8_to_int(x: U8) -> Int =
# … the same three for I8, I16, I32, U16, U32

export fn f32(x: Double) -> F32 =
export fn f32_to_double(x: F32) -> Double =
```

- **An integer wrap holds its range.** A `U8` holds 0..255 wherever it is, not only at a call, so
  the boundary only truncates and extends. Out of range is a panic naming the function, the
  value and the range, matching `Int`'s trap-on-overflow rule (spec §8). `panic` carries no source
  location (it prints `runtime error: <msg>`), so the message carries the value.
- **An `F32` is rounded where it meets C.** `f32` stores the `Double`; the call's `fptrunc` rounds
  to nearest, as `unsafe_poke_f32` already does. An `F32` returned by C holds an exact float.
  Rounding at construction would need a new intrinsic (no LLVM intrinsic rounds through
  `float`, and the `MemFloat 32` path goes through memory), so it is left out. Out of range is
  ±inf and NaN stays NaN, by IEEE rules; nothing traps.
- **`int64_t`, `size_t`, pointers and handles stay `Int`** (or `Ptr m a`). `uint64_t` is `Int` with
  the same bits: a value at or above 2^63 reads negative, as it does today.
- **`Bool` and `Char` keep today's `i64` convention.** A C `bool` result is declared `U8`.
- The wraps get no class instances in v0. `unsafe_poke_f32` keeps taking `Double`: it is a store,
  not a call.

Example, from `webgpu.h`:

```sprout
extern fn wgpuRenderPassEncoderSetViewport(e: Ptr Mut Unit, x: F32, y: F32, w: F32, h: F32,
                                           lo: F32, hi: F32) -> Unit !{IO}
extern fn wgpuAdapterHasFeature(a: Ptr Const Unit, f: U32) -> U32 !{IO}
```

### 4.2 Classification

Each top-level parameter type and the result get a C class:

```
CClass = CI64 | CDouble | CFloat | CInt Int Bool    # width 8/16/32, signed
       | CVoid                                      # result only
```

`ast_to_ir` classifies from the extern's `TypeExpr`s with `type_kind`'s table, the way
`cpr_result_lowerable_typeexpr` and `scalar_copies.add_creator` already read them:

1. A `stdlib.foreign` boundary wrap (`F32`, `I8`…`U32`, matched by canonical name) → `CFloat` or
   `CInt`. Resolution stops here.
2. Otherwise follow aliases and user wraps to what they stand for. `Double` → `CDouble`; a `Unit`
   result → `CVoid`.
3. Anything else → `CI64`.

So `wrap Radians = Double` passes a `double`, as a Haskell newtype of `Double` does, and
`type alias Px = F32` passes a `float`. A user type that merely shares a name (`F32` in another
module) is not a boundary wrap, the same rule `type_kind.prim_code` uses for `Double`. A
boundary type nested in a parameter (`Vector F32`, `F32 -> Unit`) is a heap value, so `CI64`.

`ExternAbi` (the parameter classes and the result class) is defined in `sprout_ir`.
`collect_extern_decls` returns `List (String, ExternAbi)`; `TExternFnDecl` does not change.
Same-name redeclarations must have alpha-equal schemes already, so all copies classify alike.

### 4.3 IR and lowering

`IRCall` does not change, and no new op is added. `ir_lowering` gets a `Dict String ExternAbi`,
threaded like the string table, and `lower_op`'s `IRCall` arm converts when the callee has one.
Every path to an extern ends in `IRCall` (`finish_direct_call`, the eta wrapper
`synthesize_eta_wrapper`, the CPR worker built from `synth_extern_body`), so all of them convert
with no change of their own; `ir_rooting`, the IR printer and every pass that matches `IRCall`
see the op they see today.

| Class | `declare` type | argument (`i64 %a` →) | result (→ `i64`) |
|---|---|---|---|
| `CI64` | `i64` | as is | as is |
| `CDouble` | `double` | `bitcast` | `bitcast` |
| `CFloat` | `float` | `bitcast`, `fptrunc` | `fpext`, `bitcast` |
| `CInt w s` | `iw` | `trunc`; param attr `signext`/`zeroext` | `sext`/`zext` from `iw`; **no** result attr |
| `CVoid` | `void` | — | `0` (the `Unit` constant) |

Narrow arguments carry `signext`/`zeroext` on both the `declare` and the call. The result
attribute is left off on purpose: the caller truncates to `iw` and extends itself, which is
correct whether or not the callee extended (§3.2).

Call-site intrinsics (`to_double`, `double_sqrt`, the peeks and pokes, …) have no C symbol, so
they get no `declare`: `collect_extern_decls` skips every name `is_call_site_intrinsic` accepts.

### 4.4 Runtime

- `double_to_string` is the only runtime function an extern reaches with a `Double`. It becomes
  `long long double_to_string(double x)` and loses its `memcpy`. The seed never calls it (only
  declares it), so no two-step bootstrap is needed.
- The 26 runtime functions behind a `-> Unit` extern (`print_str`, `ref_write`, `vector_mutset`,
  `vector_push`, …; the other `-> Unit` externs are intrinsics) become `void`. Each returns only
  `0` today. The declare then matches the definition exactly, which `link_whole_program.sh`
  needs for inlining (`docs/gates.md` §CPR declares).

`APPROVED_BUILTINS` names do not change.

### 4.5 The ABI check

`scripts/check_extern_abi.sh` compares each `declare` in a Sprout IR file with clang's view of the
same symbol, compiled `-O0 -S -emit-llvm` for the host:

- **Definitions:** C files passed on the command line give `define` lines (the runtime, a
  project's glue).
- **Headers:** for each header passed, the script writes a C file that takes the address of every
  extern name the IR declares and is not defined; clang then emits a `declare` with the types the
  header gives. This covers library functions (libm, `webgpu.h`), the case with no glue.
- **Rules.** Parameter count and types must match, with `ptr` equal to `i64` (one register class).
  The result type must match, `ptr` again equal to `i64` (a C pointer result is one register). A
  C `_Bool` (`i1`) matches `i8`, as a result or as a `zeroext` parameter. On an `i8`/`i16`
  parameter where clang writes `signext`/`zeroext`, the Sprout side must write the same one, so
  `I8` against a `uint8_t` is caught. A clang parameter with `byval`, `sret`, `inalloca`,
  `preallocated`, `byref` or `dead_on_return` is an aggregate through a hidden pointer and never
  matches. A narrow result carries no attribute on the Sprout `declare`, so its sign is checked at
  the call sites: where clang writes `signext`/`zeroext`, each call must be extended by the
  matching `sext`/`zext`. Attribute lists are parsed with balanced parentheses.

`just extern-abi-check` runs it on an IR file that declares every `extern fn` under `stdlib/`,
against `runtime/*.c`; `just test-check-extern-abi` runs the `tests/extern_abi_gate/` fixtures.
CI runs both in `ci-fast-gates`, and the first again on arm64. It generalizes
`scripts/cpr_declare_check.sh`, which checks `*_unboxed` only. It runs for the host, so a type
whose width differs by target (`long` on Win64) is checked on the host only. On today's runtime
it also enforces the `_Bool` rule mechanically.

### 4.6 Premises

Removing the "every extern is `i64`" premise. What it rests on, each with a test:

1. A `Double` SSA value is its IEEE bits in an `i64` (`lower_float_binop`), so `bitcast` is the
   whole conversion. Test: a C `double` round trip returns the same bits, NaN payload included.
2. No extern reaches a C function that takes `Double` bits as `long long`. Runtime: §4.4 and the
   gate. Projects: §8.
3. `Unit` is `IRConst 0` (`translate_expr`'s `TUnit` arm) and no caller reads a Unit returned from
   C. Test: a `void` C function called, its result passed to a polymorphic function.
4. Same-name externs classify alike. Test: two modules declaring one extern, one through an alias
   of `F32`.
5. Lowering is the only place an extern's ABI is applied. Structural: `lower_op` converts every
   `IRCall` to a name in the dictionary, so no path can skip it.
6. A Sprout `fn` that shares an extern's name and signature wins, and its calls keep `i64`.
   Calls converted for the extern would still pass the LLVM verifier, so both lowering paths
   drop every `fn` name from the dictionary (`ast_to_ir.defined_fn_names` on the streaming
   path). Instance methods and class wrappers lower to `__tc_*`/`__cm_*` and cannot collide.
   Test: X13 in `test_ir_codegen_extern_abi.spr`.
7. A name in `extern_skip_names` keeps the header's declaration and its `i64` calls. It must not
   be an extern with a non-`i64` class. Structural: `ir_lowering.extern_header_conflict` fails
   the streaming compile (and panics the batch `lower_program`) for such an extern. Tests: X26
   and X29 in `test_ir_codegen_extern_abi.spr`; X21 finds no prelude `-> Unit` extern in the
   header; `extern-abi-check` rejects a header `declare` that disagrees with the C definition.

### 4.7 Alternatives

- **Type aliases** (`type alias F32 = Double`): no constructors at call sites, but an alias of an
  alias of `Double` cannot be told from `Double` itself, so `F32` would need to be a stop
  point anyway, and narrowing would be silent.
- **An annotation per parameter** (`x: Double as f32`): new syntax in the parser, formatter, LSP and
  spec, for what a type already says. Panama and OCaml's model.
- **Sized number types in the language**: what Rust, Zig, Lean and Swift do, and far larger than
  the boundary needs.
- **Keeping `Double` as bits and adding `F64`**: nothing breaks, but the natural spelling stays
  wrong for every new C binding, and there are two conventions.
- **Checking range at the call**: the type promises nothing until the call, and every call pays a
  compare. **Wrapping silently**: contradicts `Int`'s trap-on-overflow rule.
- **A new `IRCallC` op**: carries the ABI on the op, but `IRCall` is matched in about two dozen
  places (`ir_rooting`, `sprout_ir`, passes), several ending in `_ -> false`. Each would silently
  treat the new op as "not a call"; `ir_rooting.calls_nonallocating_extern` would turn
  `vector_mutset` into a GC trigger. A name-keyed lookup in lowering touches one arm.
- **Classifying in `infer`** and storing it on `TExternFnDecl`: changes a node matched about 24
  times in the compiler and 9 in tests, and `infer`'s schemes do not resolve wraps.

## 5. Impact

- **Syntax:** none. **Types:** seven abstract wraps and their functions in `stdlib.foreign`.
- **Semantics:** an extern with a `Double` parameter or result now passes a C `double`. Any C
  definition that took `long long` bits must change. This is silent at run time; the gate is the
  signal.
- **Diagnostics:** the range panics; the gate's mismatch report.
- **IR:** golden IR moves in three separate ways, one stage each (§9): intrinsic `declare`s
  disappear; `double_to_string`'s `declare` and calls; every `-> Unit` extern's `declare` and
  call become `void`. `scripts/linvec_smoke.sh` and `tests/stdlib/test_ir_print_dispatch.spr`
  match `call i64 @vector_mutset(` and `call i64 @print_str(i64` and change with the last.
- **Performance:** a conversion is one or two instructions at the call; an integer constructor is
  one compare; C glue loses its `memcpy`.

## 6. Tests

- **IR codegen** (`tests/stdlib/test_ir_codegen_extern_abi.spr`): `declare` and call text for each
  class, the param attributes, no result attribute, the eta wrapper, a nullary extern, an extern
  returning an ADT matched on (the CPR worker path), intrinsics not declared. It drives
  `bundler.bundle_source_with_roots`, as `test_bundle_stdlib_module_paths.spr` does, since the
  boundary wraps are matched by canonical name.
- **End to end** (`tests/extern_abi/`: `.spr` + `.c` + `.out`, linked and run at `-O0` and `-O2`):
  `double` and `float` both ways, NaN bits, each `CInt` width and signedness at both ends of the
  range, a `void` function, an extern used as a value, `wrap Radians = Double`. Garbage above a
  narrow result: C `unsigned long long f(void)` returns `0xFFFFFFFF000000FF`, declared `-> U8`,
  must read 255. The caller's extension: C `long long g(long long x)` declared `(x: I8) -> Int`
  returns `x` masked to 32 bits, and `i8(-1)` must read `0xFFFFFFFF`.
- **GC:** a heap value live across `double_to_string` under `SPROUT_GC_STRESS=1`; root elision
  still applies around `vector_mutset` (the `is_nonallocating_read` allow-list).
- **Constructors:** each `u8`/`i32`/… at both bounds (`tests/stdlib/test_foreign_ctypes.spr`) and
  one past a bound (a panic, pinned by message in `tests/overflow_smoke/foreign_*_range.spr`), the
  `_wrapping` forms, `f32` and `f32_to_double`.
- **Type errors:** an `Int` where a `U8` is expected; `U8(n)` outside `stdlib.foreign`.
- **Gate:** hand-written `.ll` + `.c` fixture pairs it must reject (`double` against `long long`;
  `i8 signext` against `uint8_t`; `i64` result against `void`) and accept (`i8` result against
  `_Bool`; a header-only libm function).
- **Windows:** a smoke shape with `float` and `iN` declares, so `just windows-ir-gate` compiles one
  for the Win64 targets.

## 7. Spec and docs

- Spec §3: replace "Every extern argument and result is an `i64`" with the class table, the
  boundary types and the `void` rule; §`no_prelude`'s "Nothing checks it against the C function"
  points to the gate.
- `compiler-internals.md`: the Bool-returning section narrows to `Bool`; a note on the ABI
  dictionary in lowering.
- `gates.md`: the new gate, beside `cpr-declare-check` and `check-extern-signatures`; the
  `ci-fast-gates` list and `gate-audit`.
- `windows-port-v0.md` §1.1 and `llvm-value-types-v0.md` §2: the uniform-`i64` claims gain the
  exception.
- `foreign-memory-v0.md` §4.7 points here. `stdlib-reference.md` lists the new functions.

## 8. Migration

Every C definition behind an extern with a `Double` changes from `long long` + `memcpy` to
`double`, and every one behind a `-> Unit` extern must become `void` (the gate rejects an `i64`
definition against a `void` declare), in each Sprout project, in the same step as the compiler change. Each project runs the gate on its own IR and glue to find
the ones missed. In sprout_lang that is `double_to_string` and the 26 `Unit` functions.

## 9. Stages

Each stage leaves golden IR either unchanged or changed in one way.

1. ~~**Gate**, green on today's runtime, with its fixtures.~~
2. ~~**Drop intrinsic `declare`s.**~~
3. ~~**`ExternAbi` plumbing**, everything `CI64`: `ir-golden-diff` must be empty.~~
4. ~~**`CDouble`** and `double_to_string`.~~
5. ~~**`CVoid`** and the 26 runtime functions.~~
6. ~~**Boundary types**: `stdlib.foreign` wraps, `CFloat`, `CInt`, the end-to-end tests.~~
7. ~~**Docs and spec** (§7), with each stage's own doc lines landing in that stage.~~

## 10. Open questions

Each is a `BACKLOG.md` entry:

- **No `U64` boundary type**: `uint64_t` above 2^63 reads negative in `Int`.
- **`Bool` still crosses an extern as `long long`**: a `CBool` class would retire that rule.
- **An extern cannot call a variadic C function correctly**: Apple arm64 passes variadic
  arguments on the stack.
