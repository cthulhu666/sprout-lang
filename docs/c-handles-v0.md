# C handles v0: a Sprout value in C userdata

Stage 2A of `docs/c-callbacks-v0.md` (#926), its D5b/D5c. Decisions: H3a, H1a, H2a, H4a (approved 2026-12-26). Landed:
the runtime in #1097, the compiler side in the change that added `chandle_key.sprout`; the spec's §Externs has the rules.

## 1. Problem

A callback is a static function; C hands it a raw `void*` userdata. Stage 1 (D5a) lets that pointer
name only foreign memory: the caller mallocs a buffer, the callback pokes bytes, the caller peeks
them. Sprout has no global mutable state (spec §5.2), so a callback cannot reach any Sprout value.

That is enough for a one-shot status and a handle, not for:
- a callback that fires many times and updates Sprout state (WebGPU device-lost and
  uncaptured-error handlers, a GLFW key callback, an `sqlite3_exec` row callback that builds a
  `List`);
- one userdata per request, made and freed at a data-dependent rate (one per `wgpuBufferMapAsync`);
- state that is a Sprout value, not bytes: a `Dict`, a `List String`, a `Ref` of a record.

## 2. Goals and non-goals

Goals:
- A Sprout value of any non-linear type crosses to C as a `Ptr` and comes back in a callback.
- The value stays alive while the handle is live, across any number of collections.
- A stale pointer (used after free), a number naming another kind's slot and a pointer to another
  type's handle are values the callback sees, not undefined behaviour. Out of reach: a live handle
  of the right type passed to the wrong callback, and a forged number that happens to equal one
  (handles are guessable: the first is `0x100000000`). This is a safety check, not a capability.
- A handle can be freed where it is last needed, including inside the callback (Go's documented use,
  Dart's `close` "inside the callback").
- Mutation goes through the existing `Ref a`.

Non-goals (stage 2A):
- Calls from a foreign thread: the thunk still stops them (D4a). The queue (stage 2B) drains on the
  runtime thread, so the table is touched only there and needs no lock.
- Closures as C function pointers (2C, landed: `docs/c-closures-v0.md`), weak handles (Node-API count 0), C-visible names (2D).
- A handle of a linear value: C may call any number of times and so could duplicate it.
- Signalling a task from a callback: `chan_send` traps in a callback even when buffered (D3a). A
  `Ref` written by the callback and read after the C call is the channel back.

## 3. Premises, checked in the source

1. The GC is non-moving mark-sweep (`docs/compiler-internals.md` §Non-moving GC).
2. Root sources the collector scans every cycle: the permanent roots (`register_root_slot`, kinds
   `SPROUT_ROOT_I64` / `_PTR` / `_SCAN`; compiled code registers only `i64` globals,
   `sprout_gc_register_i64_root`), and the C builtins' fixed table `g_handle_table` (1024 slots,
   scanned in `sprout_gc_mark_roots`), and the scheduler's root blocks (`sprout_roots_new` /
   `sprout_roots_set_scan` / `sprout_roots_free`, `runtime/sprout_scheduler.h`, which root
   `Chan.buffer`). A permanent root has no unregister; a scheduler root block does.
   `sprout_gc_mark_roots` is `static inline` in `sprout_runtime.c`, and `g_handles` is `static` in
   `sprout_scheduler.c`: H1a crosses that boundary (§7).
3. A root slot needs no write barrier. Minor and major collections both call
   `sprout_gc_mark_roots` (`docs/gc-generational-v0.md` §14.7 premise 3); `sprout_gc_barrier` reads
   a heap header at `payload - 8`, so it does not apply to table memory; `sprout_handle_set` already
   writes a root slot unbarriered.
4. Generics are not monomorphized: one body serves every instance (`ast_to_ir`, the comment on
   `cpr_result`). A type is known at compile time only where the site's type is ground.
5. All Sprout code runs on the runtime thread; a callback off it never reaches Sprout (D4a).
6. `Ref a` exists: `ref_new`, `ref_read`, `ref_write`, all `!{IO}` (`stdlib/prelude.sprout`).
7. The scheduler already has a generation-checked handle table: `handle_alloc` / `handle_lookup` /
   `handle_release` in `runtime/sprout_scheduler.c`, a handle `(gen << 32) | idx`, never 0,
   growable, a slot whose generation would wrap retired, so a stale handle is always caught. It is
   not scanned by the collector; its entries are C objects. Its liveness test is `ptr == NULL`, its
   `handle_lookup` aborts on a wrong kind or a stale handle, and `handle_release` checks nothing.
   Starts empty (`g_handles` NULL, grown lazily); `realloc` there is no GC point.
8. `c_layout` classifies a `Ptr` by its head alone, so `Ptr Const T` for any ground `T` is a C
   pointer type for a callback parameter (`c_layout.sprout`, `LeafPtr`).
9. Pointers are 64 bits on every target the runtime links for today (x86-64, AArch64; the COFF IR
   targets of `windows-ir-gate` too). A handle `(gen << 32) | idx` fits a `void*` only there. The
   compiler rejects the four intrinsics on a target with 32-bit pointers (``c_handle_new needs
   64-bit pointers``) until a 32-bit encoding is designed.

## 4. Prior art (primary sources)

| | Typed on return | Use after free / double free | Freed by | Representation |
|---|---|---|---|---|
| Go `cgo.Handle` | `any`, checked type assertion | panic, always (IDs never reused) | `Delete`, in the callback in both doc examples | counter ID → `sync.Map` |
| GHC `StablePtr` | phantom `a`, unchecked `castPtrToStablePtr` | undefined; slots reused | `freeStablePtr` | table index + 1 |
| JNI global ref | `jobject`, `IsInstanceOf` | unspecified | `DeleteGlobalRef` | opaque |
| OCaml global root | untyped `value` | stale read undefined | explicit remove | address of a C cell |
| Lua `luaL_ref` | untyped, `lua_type` | silent: slot reused | `luaL_unref` | int key in registry |
| Node-API ref | `napi_value` | collected → NULL (weak) | `napi_delete_reference` | opaque |
| Dart `NativeCallable` | state in the closure | undefined after `close`; `close` safe inside the callback | `close` | function pointer |
| Rust `Box::into_raw` | unsafe cast | undefined (double free) | `from_raw` + drop | raw pointer |
| Swift `Unmanaged` | unchecked `fromOpaque` | undefined | `release` | raw pointer |

Sources: go.dev/src/runtime/cgo/handle.go; hackage base `Foreign.StablePtr`, `rts/StablePtr.c`;
the JNI 21 spec; the OCaml manual §interfacing C, `runtime/globroots.c`; Lua 5.4 manual §4.3,
`lauxlib.c`; nodejs.org/api/n-api.html; the Dart FFI API docs; doc.rust-lang.org `Box`; Swift
`stdlib/public/core/Unmanaged.swift`. The Go, GHC and Dart rows were rechecked against the source
by a second reader; the others are from one reading.

None of them owns the handle statically. Where they diverge: a table index allows a validity check,
a raw pointer does not; reused IDs hide a stale handle (GHC, Lua) unless a generation guards the
slot; only Go checks the type on the way back.

## 5. Design decisions

### H3. Lifetime: who frees a handle (decided first: it fixes the API's shape)

- **H3a. Free by pointer, checked (chosen).** `c_handle_new(v) -> Ptr Const (CHandle a)` gives
  the pointer itself; `c_handle_free(p) -> Result CHandleError Unit` frees by pointer anywhere,
  including in the callback. Stale and double frees are `Err(Stale)` (H1); `c_handle_free` checks
  the key as `c_handle_get` does, so a wrong-typed pointer is `Err(WrongType)` and frees nothing,
  and its `a` must be ground too. A forgotten free leaks
  the entry and what it reaches; `c_handle_live() -> Int` counts live entries so a test can assert
  zero. Go's model with the panic replaced by a value.
- **H3b. A linear owner, plus detach.** `c_handle_new(v) -> CHandle a` is linear and must reach
  `c_handle_free(h)`; `c_handle_ptr(h: borrowing CHandle a)` lends the pointer (borrowing works on an
  argument that is a variable, spec §5.8). A per-request or callback-made handle cannot live as a
  linear owner — a linear value fits in no `Ref`, `Dict` or top-level `let` (spec §5.8) — so it
  needs `c_handle_detach(h) -> Ptr Const (CHandle a)` and H3a's free-by-pointer as well. Two ways
  to free one handle. The leak check holds only for the owner kept in scope, and not under
  `scope_cancel` ("leak-freedom holds absent scope cancellation", spec §5.8).
- **H3c. Scoped only.** `with_c_handle(v, \p -> ...)` frees at scope exit. Cannot serve a callback
  that fires after the scope; at most an addition to H3a.

### H1. Representation and stale detection

- **H1a. The scheduler's scheme, one table (chosen).** Add a value kind to the scheduler's
  `handle_alloc` table (premise 7), scan that kind's entries from `sprout_gc_mark_roots`, and keep
  its generation check and wrap retirement. O(1) lookup. One handle mechanism in the runtime.
  What the value kind changes in that table:
  - **Liveness of its own.** A value slot holds a Sprout word, which may be 0 (`0`, `()`, `false`,
    `0.0`, `null_ptr`), so `ptr == NULL` cannot mean free. A value slot is live iff its kind is the
    value kind and its generation matches. `c_handle_free` clears the kind **before** calling
    `handle_release`, because that returns early for a retired slot (`gen == UINT32_MAX`) and code
    after it would not run on that path.
  - **A non-failing find.** `handle_find(handle, kind)` checks `idx < len`, `gen != 0`, the kind,
    the generation and liveness, and returns NULL on any miss. The chandle builtins use only it, and
    release only after it succeeds. A number that names a live Scope, Task or Chan slot (C, or
    `cast_ptr(ptr_from_int(n))` in safe code, can forge one) is another kind: `Err(Stale)`, never
    an abort and never a release of that slot. The existing `handle_lookup` keeps its aborts for
    the scheduler's own kinds.
  - **The key.** The slot gains a `const void* key` field, set by `c_handle_new`.
  - **A dense list of live value slots.** The table grows to the peak count of tasks, scopes and
    channels and never shrinks, so scanning it costs that peak at every collection while any value
    handle lives. A separate growable array holds the indices of live value slots; each value slot
    records its position in it, and free swap-removes. The scan walks only this list: O(live value
    handles). Its length backs `c_handle_live`.
  - **The scan.** `sprout_scheduler.c` exports `sprout_sched_visit_value_handles(visit)`, called from
    `sprout_gc_mark_roots` beside its three sources, so minor and major collections and the
    GENCHECK verifier all see the values. A value slot needs no pointer/scalar tag:
    `sprout_gc_mark_root` passes the raw word and `sprout_heap_lookup_region` rejects a
    non-pointer.
  - **Messages.** `handle_alloc`'s "scheduler: out of handles" and its out-of-memory fail are now
    reachable from `c_handle_new`; they name the handle table, not the scheduler.
- **H1b. A separate value table, same scheme.** As H1a, but its own array in
  `sprout_runtime.c` beside the collector. Keeps GC code out of the scheduler; two copies of the
  generation logic.
- **H1c. Counter IDs in a hash map (Go).** Never reused, so always caught; a hash probe per lookup.
  No advantage over H1a once the generation check exists.

The `Ptr` C holds is the handle number, not an address: rooting stays in the table, and D5b's raw
address (which an `Int`, an interned nullary constructor and a missing unregister rule out) is
dropped.

### H2. Getting the type back

- **H2a. A type key, checked at lookup (chosen).** The handle's type rides in `Ptr`'s phantom
  pointee: `c_handle_new(v: a) -> Ptr Const (CHandle a)` and
  `c_handle_get(p: Ptr m (CHandle a)) -> Result CHandleError a`. At `c_handle_get` the type comes
  from the callback's own parameter annotation, ground by `c_callback`'s rule. At `c_handle_new`
  the `a` of the call's result type must be ground. It is the key, not the argument's own type:
  effect subsumption lets a pure function stand where the result says `!{IO}`, and the reader's
  pointer type is the `!{IO}` one.
  - **The rule.** At every call of `c_handle_new`, `c_handle_get` and `c_handle_free`, `a` is ground
    once the enclosing binding group is solved. It is checked after solving, not when the call is
    inferred: a post-pass over the solved typed AST (`checker.enforce_c_handles`), as the callback
    rules are. (Landed so, not as a `BoundObligation`, which would park and consume at four
    declaration boundaries in `infer` for the same observable behaviour.) These three take a key and are refused in
    value position (`let g = c_handle_new`, `list_map(c_handle_get, ps)`), as `c_callback` is
    (`callback_not_a_value_msg`). `c_handle_live` takes no key and has no type to check; it is an
    ordinary extern, usable as a value.
  - **The key is exact type identity.** A dedicated encoder over `types.Type`, not the diagnostic
    printer: fully parenthesised; canonical names (`type_id_name`, which for a file with no `module`
    header or a REPL `:load` start with `$`: `$entry.Job`, `$loaded.Job`); phantom arguments kept; every
    `TFunc`'s `Ownership` kept (parameter ownership is invariant, `unifier.unify_tfunc_owned`, so
    erasing it would let a `File -> Unit` come back as `borrowing File -> Unit` and close a file
    twice); closed effect rows kept in `types.effect_row` order (erasing them would launder an
    `!{IO}` or `!{Ask}` closure as pure); `TThunk` distinct from `TFunc Unit`; tuples, records and
    wraps by name and arguments. An open row variable, a type variable or a skolem is not ground.
    Subsumption does not apply through a handle: the reader names the exact type the creator stored,
    through an annotated helper if needed (§6).
  - **Where it is computed.** In `ast_to_ir`, from the pointer's final type (the call's result for
    `new`, its argument for `get` and `free`), with the same encoder; a
    non-ground type there is an `Err` backstop for paths that skip the post-pass (`:type`).
  - **Its symbol.** One global per key, `@"__sprout_chandle.<key>" = linkonce_odr constant`, never
    `unnamed_addr`: the address is the identity, as for effect labels (`effect_label_global`). The
    table stores the creator's key address; a lookup with another address is `Err(WrongType)`.
  Cost: no generic code can call any of the three (premise 4). A binding library stores a ground
  type, typically a closure such as `Row -> Unit !{IO}` capturing the user's state, and makes the
  handle at a concrete site.
- **H2b. Unchecked.** `c_handle_get` trusts the annotation, as GHC and Swift do. Generic wrappers
  work; a mismatched userdata corrupts memory.

### H4. Where the table lives

- **H4a. In the C runtime (chosen; builtins approved).** Four builtins, named `sprout_chandle_new` / `_get` /
  `_free` / `_live` (the `sprout_handle_*` names are taken by `g_handle_table`). A new runtime
  builtin needs approval (AGENTS.md "Builtin vs Stdlib"): the table is process-wide mutable state
  scanned as a root, which Sprout cannot express.
- **H4b. In Sprout, over one compiler-made global.** The compiler emits one process-wide `Ref` slot
  registered as a permanent root, reachable only through a private intrinsic; `stdlib.foreign`
  keeps the table in it. No runtime builtin, but it is the first global mutable state, an escape
  hatch other stdlib code could ask for, and a `Dict` lookup per callback.

### 5.5 Design invariants

- *No silent drop of a linear value.* `a` may not be linear; the exact key keeps parameter
  ownership, so a stored function cannot come back with another ownership.
- *Failure is a value.* Stale and wrong-type lookups and frees are `Result`s. A wrong type is a
  program bug, which the scheduler's `handle_lookup` treats as fatal; here it stays a value because
  the callback, not the runtime, knows whether to ignore it, as stage 1 keeps ordinary failures in
  a callback as values.
- *No new abort.* A forged or wrong-kind number is `Err(Stale)` (H1a). The only process exits are
  the table's existing out-of-handles and out-of-memory fails, renamed.
- *One mechanism per job.* H3a frees one way; H1a keeps one handle table.
- *Typical workloads.* Per-request handles, program-lifetime handlers and per-row callbacks.
- *Performance is measured.* The GC scan is O(live value handles) (H1a's dense list); the lookup is an array index, a generation compare, a key pointer
  compare and a `Result`; measured per call on an `sqlite3_exec`-shaped row callback against the
  stage-1 foreign-memory version: 2.6 ns against 20.8 ns median, so a callback that only counts
  rows costs about 18 ns more through a handle; and the minor-collection pause after 10^5 tasks each
  made and freed a handle is the same with one live handle as with none (p50 6 us; roots 9), so the
  scan follows live handles only (`bench/results-2026-12-27-chandle.md`).

## 6. Semantics (with H3a, H1a, H2a, H4a)

```
export type CHandle a = | CHandle        # phantom marker, never built; as `Mut` / `Const` are
export type CHandleError = | Stale | WrongType

c_handle_new(v: a) -> Ptr Const (CHandle a) !{IO}
c_handle_get(p: Ptr m (CHandle a)) -> Result CHandleError a !{IO}
c_handle_free(p: Ptr m (CHandle a)) -> Result CHandleError Unit !{IO}
c_handle_live() -> Int !{IO}
```

`a` is ground at every call (H2a) and not linear. A handle `Ptr` is a number, not an address: never
peek or poke it. `0` is never a handle. A stale, forged or other-kind number is `Err(Stale)`; a live
handle of another type is `Err(WrongType)`, and `c_handle_free` then frees nothing.

A WebGPU error handler and device-lost handler sharing one handle (`webgpu.h`: both callbacks start
with `WGPUDevice const * device` and end with two userdata pointers). The binding declares the
`*CallbackInfo` userdata fields `Ptr Const Unit` (c-callbacks D1a), so the handle goes in with
`cast_ptr` and the callbacks name its type in their own parameter:

```
type alias Errors = Ref (List String)

fn why(e: CHandleError) -> String =
  match e with
  | Stale -> "stale handle"
  | WrongType -> "wrong handle type"

# A ground type at `c_handle_new`: a do-block `let` takes no annotation (spec §5.2).
fn new_errors() -> Errors !{IO} = ref_new([])

# `StringView` is the binding's extern type for `WGPUStringView`; `view_text` copies it (D5a).
fn on_error(device: Ptr Const Unit, kind: U32, msg: StringView,
            u1: Ptr Const (CHandle Errors), u2: Ptr Const Unit) -> Unit !{IO} =
  match c_handle_get(u1) with
  | Ok errs -> ref_write(errs, Cons(view_text(msg), ref_read(errs)))
  | Err e -> eprint("on_error: " ++ why(e))

fn on_lost(device: Ptr Const Unit, reason: U32, msg: StringView,
           u1: Ptr Const (CHandle Errors), u2: Ptr Const Unit) -> Unit !{IO} =
  match c_handle_free(u1) with
  | Ok _ -> ()
  | Err e -> eprint("on_lost: " ++ why(e))

fn open_device(adapter: Ptr Const Unit) -> Errors !{IO} = do
  let errs = new_errors()
  let h = c_handle_new(errs)
  request_device(adapter,
                 error_info(c_callback(on_error), cast_ptr(h)),
                 lost_info(c_callback(on_lost), cast_ptr(h)))
  errs
```

The caller keeps `errs` and reads it after each `wgpuInstanceProcessEvents`; the handle dies in
`on_lost`. (`request_device`, `error_info` and `lost_info` are the binding's.)

Checker errors, reported at the call:
- ``c_handle_new: the value's type `List t` is not concrete; give it a type with an annotated helper``
- ``c_handle_get: the handle's type `a` is not concrete; name it in the pointer's annotation``, and
  the same for `c_handle_free` (`a` is the name the function's signature wrote; `t` for a variable it
  did not)
- ``c_handle_new: the value's type `File` is linear; C may call back any number of times``, and the
  same for `c_handle_get` and `c_handle_free` (not the generic "add `where linear a`" advice, which
  spec §5.8's phantom rule would otherwise print for a stdlib intrinsic)
- ``c_handle_new is no value: call it as `c_handle_new(v)` ``, and the same for `c_handle_get` and
  `c_handle_free`

## 7. Implementation overview

Landed in #1097 (runtime): the value kind, the dense list, `find`, the visitor in
`sprout_gc_mark_roots`, and the four builtins in `sprout_scheduler.c`, declared in
`sprout_scheduler.h`. Landed with the compiler side: the `APPROVED_BUILTINS` entries with the
declares, the intrinsics, the key encoder, the smoke shape, and the e2e tests. The declares take the
key as an `i64` (the address of its global through `ptrtoint`), which `check_extern_abi.sh` reads as the
`const void*` it is, and are written per module by a module that has a handle op, not in the
permanent header, so no other program's IR changed.

- Names: the Sprout names are `c_handle_*`; the C symbols `sprout_chandle_*`. An extern resolves by
  its bare name (spec §Externs), so all four join `foreign_intrinsic_set` (`source.sprout`). `new`,
  `get` and `free` are lowered at the call with the key as a hidden argument; `c_handle_live` maps
  to `sprout_chandle_live()` with no key. A user `extern fn c_handle_*` is caught by
  `bundler.foreign_decl_error`; a user `extern fn sprout_chandle_*` by the
  `callback_runtime_names` / `extern_header_conflict` guard in `ir_lowering`. A user's own
  `fn c_handle_new` in another module is unaffected.
- Checker: the groundness obligation, the linear and value-position errors, beside `c_callback`.
- IR: the key globals (H2a); `sprout_chandle_get` returns a `SproutUnboxed2` (status in the tag
  word: 0 found, 1 stale, 2 wrong type; the value in the payload word), and the IR builds the
  `Result`, so the runtime allocates nothing and the constructors stay out of
  `SPROUT_RUNTIME_CTORS`. `sprout_chandle_free` returns the status alone. The IR builds the result, so
  `sprout_chandle_get` is in `ir_rooting.is_nonallocating_unboxed_read` (it runs no collection; the
  `Ok` after it is the allocation). A 32-bit target is read off the triple (`target.has_narrow_pointers`),
  so an architecture the C classifier does not know is refused only when its name says 32-bit.
- Runtime (landed, runtime: #1097, except the `APPROVED_BUILTINS` entries and names): H1a's changes in `sprout_scheduler.c`, which defines the four builtins; the visitor call
  in `sprout_gc_mark_roots`; the four in `APPROVED_BUILTINS` with justifications, and the Sprout
  names in its "DELIBERATELY ABSENT" note and in spec §Externs' intrinsic list.
- Gates: a smoke shape that uses all four, added to the `extern-abi-check` and
  `check-approved-builtins` passes with `--require` (as `16_c_callback.spr` is), which triggers
  DoD #12; `just linux-smoke` (a scheduler edit).
- Compatibility: new exports from `stdlib.foreign` (`CHandle`, `CHandleError`, `Stale`,
  `WrongType`, the four functions). No existing program changes.

## 8. Tests and gates

- e2e in `tests/extern_abi`: a C library that stores userdata and calls back later, many times; one
  handle per request, freed in its callback; a re-entrant callback using the same handle; a forced
  collection between store and callback; a handle made in a task or a callback and used after it
  ends; growth past 64 slots with live handles, then a collection; word-0 values (`0`, `()`,
  `false`) across a collection; stale, double free and wrong-type `Err`s; get and free on a number
  equal to a live channel's handle, then the channel still works; `c_handle_live` back to 0.
- `tests/c_runtime` (landed, runtime: #1097): a value slot at generation `UINT32_MAX` (retired) is
  stale, which 2^32 frees cannot reach from Sprout; `value_handles.c` for the four builtins.
- GENCHECK run of `value_handles.c` (landed, runtime: #1097) with live handles across minor and
  major collections.
- Keys: `T -> U` against `borrowing T -> U`, and a pure against an `!{IO}` function, give
  `WrongType`; an alias and its expansion give one key; nested applications; two modules' same-named
  types give `WrongType`; one type created in one module and read in another matches; a skolem and
  an open row are rejected.
- Type errors: each checker error in §6.
- Measurement: per-call cost on an `sqlite3_exec`-shaped row callback, against the stage-1
  foreign-memory version; and minor-collection pause with one live value handle after 10^5 tasks
  have come and gone, against the same run with none, to show the scan follows live handles only.
- A 32-bit target rejects the intrinsics (premise 9).

## 9. Stages

1. 2A — this design; its implementation is the BACKLOG entry **Implement C value handles**.
2. 2B (foreign-thread queue): `docs/c-listeners-v0.md`. 2C (closures as C function pointers):
   `docs/c-closures-v0.md`, landed. 2D (C-visible names and embedding): a BACKLOG entry.

## 10. Docs on landing

`docs/spec-v0.md` §Externs; `docs/stdlib-reference.md`; the header comment of `stdlib/foreign.sprout`;
`docs/c-callbacks-v0.md` §11 item 5 struck through (D5 already points here); `docs/compiler-internals.md` and
`docs/gc-generational-v0.md` §14.7 (the new root source); `docs/gates.md` (the smoke shape's
passes); README §Limits.
