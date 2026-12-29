# C closures v0: a Sprout closure as a C function pointer

Stage 2C of `docs/c-callbacks-v0.md` (#926). Builds on stage 1 (`c_callback`) and the value
handles (`docs/c-handles-v0.md`). Status: **landed (2026-12-29)** with decisions K1a, K2a, K3a, K4a;
no new runtime builtin. §11 lists where the implementation differs from the text above it.

## 1. Problem

`c_callback(f)` takes a top-level function name and gives one address per function. C cannot tell
two uses of it apart, so per-use state must come through the API's own userdata argument, as a
value handle (stage 2A). Some C APIs take a function pointer and no userdata:

- `qsort` and `bsearch` (C17 7.22.5): the comparator gets the two elements only. The variants
  with a context argument differ by platform: POSIX.1-2024 and glibc 2.8 have
  `qsort_r(base, n, size, cmp(a, b, arg), arg)`, macOS has
  `qsort_r(base, n, size, thunk, cmp(thunk, a, b))` (its `qsort(3)` page), Windows `qsort_s`.
- Libraries with a process-wide hook and no userdata: error and log handlers, installed once and
  sometimes replaced.

Sprout has no mutable globals, so a top-level callback for such an API sees no program state at
all. A closure can carry that state in its captures, but no closure can become a C pointer today.

## 2. Goals and non-goals

Goals:
- A function value of a declared C signature, a capturing lambda or a partial application
  included, can stand behind a C function pointer that the runtime thread may call any number of
  times.
- Which closure stands behind a pointer is explicit: the program installs it, replaces it and
  clears it; an install that would silently displace another is an `Err`.
- No executable memory is written at run time, so it works where W^X, the macOS hardened runtime
  or iOS forbid it.
- Calls behave as `c_callback` calls do: runtime thread only, the D3a parking trap, the D4a
  foreign-thread exit, the panic path (c-callbacks §6.2).

Non-goals:
- Calls from threads the runtime did not start: `c_listener` (stage 2B) serves those.
- Entry while `exit` runs (`atexit` handlers, library teardown): c-callbacks §2 already excludes
  entry after `exit` began, undetected. A slot left full may be called then; one cleared while C can
  still call it traps (§6.2).
- A number of live closures not known when the program is written (K1; BACKLOG).
- APIs with a userdata argument: `c_callback` and a value handle are cheaper and unbounded.

## 3. Premises, checked in the source

1. The GC never moves an object (`docs/compiler-internals.md` "Non-moving GC"). A closure keeps its
   address while it is reachable, so a C pointer only has to keep its closure rooted.
2. A closure env holds the code pointer in word 0 and the captures after it; the header packs the
   arity, fixed at allocation (`sprout_alloc_closure`, `sprout_closure_aux`). A capture-free
   closure is a static constant with the same header (`emit_static_closure_global`), outside the
   heap, so the root walk skips it (`sprout_heap_lookup` answers NULL).
3. Applying a function value checks its arity at run time (`IRApplyClosure` always emits
   `sprout_closure_arity_check`, which fails through `sprout_fail`): `\x -> \y -> e` and
   `\(x, y) -> e` share the type `Int -> Int -> Int` but take one and two arguments per call.
4. A zero-parameter function type exists: `() -> T` is `types.TThunk`, distinct from `Unit -> T`
   (`docs/nullary-type-collapse-v0.md`).
5. A permanent root is visited at every collection, minor or major (`sprout_gc_mark_roots` walks
   `g_root_nodes`); compiled code registers one with `sprout_gc_register_i64_root` (approved,
   emitted by `IRRegisterGlobalRoot` inside `@__sprout_init_globals`). A top-level `let` whose
   initializer is not an `Int`, `Bool` or `Unit` literal is a runtime `let`
   (`eval_const_expr_ir`, `classify_let_decls_ir`), so a slot `let`, initialised by a call, always
   has an init function to register its word in.
6. Compiler passes translate or copy a function body more than once: the CPR worker
   (`emit_worker_fn`), the allocation summary pre-pass (`ir_pipeline.build_alloc_summary`),
   `specialise.make_copy`, `bce` (`f$chk`, `f$fast`). A source expression is not a stable identity;
   a top-level name is (the listener slot is keyed on one, `ir_lowering.listener_slot_global`), and
   no pass copies a `TLetDecl` (`make_copy` yields `TFnDecl`s only). Every top-level `let` is a
   dead-code root (`dce.is_rooted_decl`), unlike an unreferenced struct extern.
7. `c_callback`'s rule set reads annotations: `checker.enforce_c_callbacks` reads an `ast.FnDecl`,
   and `c_layout.classify` takes an `ast.TypeExpr` and resolves an alias only at a position's head.
   `typed_ast.TLetDecl` keeps no annotation, and an alias can hide arrows
   (`type alias Cmp = A -> B -> R`), so the slot's C signature is read from the initializer's
   inferred type after alias expansion, turned back into `ast.TypeExpr`s by
   `typed_ast.type_to_type_expr`, for the checker and the lowering alike.
8. A parameter that is neither `local` nor `once` cannot receive a lambda that captures a linear or
   a borrowed value (spec §5.8 "Deferred").
9. A linear value fits in no `Ref`, `Dict` or top-level `let` (c-handles H3b), which is why
   c-handles chose a checked free by pointer (H3a) over a linear owner.
10. A top-level `let` whose initializer is not a syntactic value is never generalised (spec §5.2,
    the value restriction): `let s = c_closure_slot()` with a free type variable is rejected before
    any 2C rule runs, with the value-restriction message. §5.2 notes the rule stays sound if a pure
    way to allocate mutable state is added; `c_closure_slot()` is one, and the restriction is what
    keeps one slot from being used at two types.
11. `unsafe_poke_64` stores an `Int` and nothing turns a value of type `t` into one, so installing a
    closure cannot be Sprout over the pokes; it is an intrinsic, as `c_handle_new` is.
12. A minor collection marks every permanent root before the remembered set
    (`sprout_gc_collect`), so storing a young closure in the root word needs no write barrier.

## 4. Prior art (primary sources)

Sources are listed after the table and were read on 2026-12-28.

| | Capturing closure → C pointer | How the address is made; limit | Lifetime; call after free | Foreign thread |
|---|---|---|---|---|
| GHC | yes, `foreign import ccall "wrapper"` | native adjustors on i386/x86-64 (`rts.cabal`), libffi elsewhere; the pool writes a code page from a template, patches each slot's context, then freezes it (`AdjustorPool.c`: `allocateExecPage`, `memcpy`, `freezeExecPage`) | `freeHaskellFunPtr`, "otherwise, the storage it uses will leak"; after free not stated | allowed with `-threaded` |
| Dart | yes, `NativeCallable.isolateLocal` | VM trampoline pages, duplicated rather than written on iOS AOT (`ffi_callback_metadata.h`) | `close()`; "further calls … undefined behavior" | `isolateLocal` aborts; `listener` queues |
| Java FFM | yes, `Linker.upcallStub` | generated at run time into the code cache | owned by an `Arena`; after close not stated | attaches the thread |
| ctypes | yes, `CFUNCTYPE(...)(callable)` | libffi closures | GC: "keep references … or they may be garbage collected, crashing your program" | allowed, GIL taken |
| LuaJIT | yes, `ffi.cast` of a Lua function | a slot table in one machine-code area written at run time, "limited number … (500 - 1000)"; overflow is an error | `cb:free()`; `cb:set()` replaces the function behind a pointer; implicit ones "permanent" | not stated |
| libffi | yes, `user_data` | run-time code, or static trampolines (code table + parameter table) on Linux, `vm_remap` of a prebuilt page on Apple | `ffi_closure_free`; "not safe to free a closure while it may still be invoked" | embedder's job |
| Mono AOT | (trampolines for managed code, not user closures) | fixed counts compiled ahead of time, `ntrampolines = 4096` by default (`init_options`); on Apple mobile (not amd64) a page that "can be remapped in process multiple times so we can get an unlimited number" | — | — |
| Emscripten | (function pointers into a wasm table) | 2.0.1 replaced a fixed `RESERVED_FUNCTION_POINTERS` with table growth: "We needed the old option for fastcomp, which could not support growth" | — | — |
| Swift | no: `@convention(c)` "carries no context" | build time | none | — |
| Rust | no: only non-capturing closures coerce to `fn` | build time | the user unregisters before drop | allowed, user synchronises |
| OCaml ctypes | yes, `funptr`, `dynamic_funptr` | libffi | GC finalizer (`CallToExpiredClosure` after); `dynamic_funptr` explicit `free` | thread registration |

Sources. GHC: users guide `exts/ffi.html` (9.14),
https://hackage.haskell.org/package/base-4.22.1.0/docs/Foreign-Ptr.html,
`rts/adjustor/AdjustorPool.c` and `rts/rts.cabal` in https://github.com/ghc/ghc. Dart:
https://api.dart.dev/dart-ffi/NativeCallable (`isolateLocal`, `listener`, `close`),
`runtime/vm/ffi_callback_metadata.h` in
https://github.com/dart-lang/sdk. Java:
https://docs.oracle.com/en/java/javase/25/docs/api/java.base/java/lang/foreign/Linker.html,
`hotspot/share/prims/upcallLinker.cpp` in https://github.com/openjdk/jdk. ctypes:
https://docs.python.org/3/library/ctypes.html, `Modules/_ctypes/callbacks.c` in
https://github.com/python/cpython. LuaJIT: https://luajit.org/ext_ffi_semantics.html,
`src/lj_ccallback.c` (v2.1). libffi: `doc/libffi.texi`, `src/closures.c`, `src/tramp.c` in
https://github.com/libffi/libffi. Mono: `src/mono/mono/mini/aot-compiler.c` (`init_options`,
`arch_emit_specific_trampoline_pages`) in https://github.com/dotnet/runtime. Emscripten:
`ChangeLog.md` at tag 2.0.5, entry 2.0.1, in https://github.com/emscripten-core/emscripten. Swift:
`TSPL.docc/ReferenceManual/Attributes.md` in https://github.com/swiftlang/swift-book. Rust:
`src/type-coercions.md` in https://github.com/rust-lang/reference, `src/ffi.md` in
https://github.com/rust-lang/nomicon. OCaml ctypes: `src/ctypes-foreign/foreign.mli` in
https://github.com/yallop/ocaml-ctypes.

Where they agree: each system that turns a capturing closure into a C pointer gives each live
pointer its own code address, and ends it by an explicit call, an arena, a GC finalizer, or never
(GHC's leak, LuaJIT's permanent casts). None makes a call after the end safe. Where they diverge:
how the address is made. Java, GHC, LuaJIT and libffi's default write code at run time; libffi's
static trampolines, Dart and Mono on Apple mobile remap a prebuilt page beside a data page, which
takes per-architecture stubs and per-OS mapping calls. A count fixed at build time appears where
code cannot be made later: Mono's AOT trampolines, Emscripten under fastcomp. None of them has a
declared, named slot; K1a below is new, built from Sprout's own listener design (L4a) and LuaJIT's
`cb:set()`.

## 5. Design decisions

### K1. How a pointer gets its own address (decided first: it fixes the rest)

C passes nothing hidden to a plain function pointer, so the address itself must name the closure.

- **K1a. A declared slot (chosen).** A top-level declaration names a slot and its C
  signature:
  `let near_slot: CClosureSlot (Ptr Const I32 -> Ptr Const I32 -> I32 !{IO}) = c_closure_slot()`.
  The compiler gives each such `let` one GC-rooted word and one thunk. The thunk's address is the C
  pointer; the thunk loads the word and applies the closure in it.
  - Pros: the identity is a top-level name, which no pass copies or merges (premise 6);
    installing a closure type-checks against the slot's declared type with no new rule; no code is
    written at run time; one thunk per declaration, no pool key and no stub forwarding.
  - Cons: one declaration per closure that may be live at once, so a count not known when the
    program is written (one closure per object in a collection) is not served; a library function
    that installs into its own slot serves one caller at a time (a nested use gets `SlotBusy`, or
    saves and restores through `c_closure_replace`, K2a); one extra line per use.
- **K1b. One slot per `c_closure` call site.** No declaration. Cons: the site is not a stable
  identity (premise 6): a CPR worker, specialisation or `bce` copy gives one source site two slots,
  so `Busy` results depend on optimisation unless an id is pinned before those passes; extracting
  two sites into one helper silently merges them. (Both K1a and K1b read the C signature from an
  inferred type through `type_to_type_expr`, premise 7.)
- **K1c. A compiled pool of N per signature.** N stubs, each passing slot `i` to a shared dispatch;
  pool globals keyed by the exact type (`chandle_key.key_of`) and merged with `linkonce_odr`. Prior
  art: Mono's AOT counts. Cons: N stubs of code per signature used; N fixed at build time;
  exhaustion is a new failure; a leak costs 1 of N rather than a named slot.
- **K1d. Run-time trampolines.** Write or remap code at run time (GHC, libffi, Dart). Unbounded.
  Cons: per-architecture stubs (x86-64 SysV, Win64, AArch64); per-OS mapping (`vm_remap` on Apple,
  a file or `memfd` mapped twice on Linux, `VirtualAlloc` on Windows); SELinux and PaX fallbacks
  (libffi `closures.c`); breaks the "no code written at run time" goal on iOS-class targets.
- **K1e. Depend on libffi.** Cons: a new external dependency on every target, Windows included; a
  generic `ffi_cif` dispatcher beside the ABI lowering Sprout already does; `ffi_closure_alloc`
  "will fail" where security settings forbid its mappings (libffi.texi).
- **K1f. No closures.** Cons: §1 stays out of reach.

K1c and K1d stay open as the way to an unbounded count (a BACKLOG entry); K1a's API does not block
either.

### K2. Who owns what a slot holds

- **K2a. The slot itself, by checked operations (chosen).** `c_closure_set(slot, f)` installs
  `f` and fails with `SlotBusy` if the slot holds one; `c_closure_replace(slot, f)` installs `f`
  whatever it held and returns the closure it displaced (`Maybe t`), so a nested user restores it
  (C's synchronous calls nest last in, first out; LuaJIT `cb:set()` replaces without returning);
  `c_closure_clear(slot)` empties it. The slot is a plain, copyable value, so any code can clear or
  replace it: a hook can be swapped, and a slot left full by a cancelled task can be recovered. The
  c-handles precedent: a checked operation on a named thing (H3a), chosen over a linear owner for
  storage (premise 9). Costs: the checker does not make the program clear a slot, so a forgotten
  clear keeps one closure, and its captures, alive in that one slot; a bare `c_closure_set(...)`
  statement discards its `Result` (spec §5.9), so on `SlotBusy` the program runs on with another
  owner's closure and its later clear empties that owner's slot.
- **K2b. A linear `CClosure` from `c_closure`, freed or kept.** The checker makes the program free
  it or keep it for good. Cons: a linear value fits in no `Ref`, `Dict` or top-level `let`
  (premise 9), so a long-lived hook must be kept, and a kept slot can never be replaced or cleared;
  a cancelled task loses its `CClosure`, and the slot stays busy for the process.
- **K2c. Scoped: `with_c_closure(slot, f, body)`.** Installs for the body, restores the previous
  closure after. Pros: no forgotten clear and no discarded `Err`; the closure could be a `local`
  argument and read borrowed values (spec §5.8). Cons: a hook kept beyond a scope is not served, so
  it cannot be the only form. Can be added later on top of K2a, as an intrinsic.
- **K2d. Freed by the GC.** Sprout has no finalizers, and C may keep the pointer after the Sprout
  value is gone (ctypes' "crashing your program").

### K3. A call through an empty slot

C calls the pointer after a clear, or before any set.

- **K3a. Trap (chosen).** The thunk tests the word after its depth increment, so the failure
  takes the callback panic path (`panic` → `sprout_fail` → `_Exit(1)` through
  `sprout_callback_exit`; no atexit handler runs mid-call):
  ``runtime error: C called an empty closure slot `near_slot` ``. c-listeners L3d rejected an abort
  for a late call because foreign threads race the close; here every call is synchronous on the
  runtime thread, so a call through an empty slot is a program bug. Cost: a library that calls its
  hook from its own teardown, with no way to unset the hook, turns a cleared slot into exit
  status 1; the program must leave such a slot full (§6.2).
- **K3b. Count it; return zero for a non-`Unit` result.** Cons: zero is an invented answer (a
  comparator returning 0 means "equal").
- **K3c. Count it for a `Unit` result, trap for the rest.** As `c_listener` counts late calls, for
  the case where nothing is invented; it serves the teardown log hook above. Cons: two behaviours
  for one mistake, chosen by the result type; a lost log line passes silently; leaving the slot full
  already serves that hook.

### K4. A closure whose arity does not match the slot

`\x -> \y -> e` fits a two-parameter slot's type but takes one argument per call (premise 3).

- **K4a. Check at install with the existing builtin (chosen).** The set and replace
  intrinsics (premise 11) call the approved `sprout_closure_arity_check(f, n)` before the store, so
  a mismatch fails at install for every value: on the normal failure path, or on the callback panic
  path when the install itself runs inside a callback. A compile error comes first where the arity
  is visible: a lambda, a named function or a `_` partial passed directly. Since a closure's arity
  is fixed at allocation (premise 2), the dispatch applies the closure without a second check (§7),
  so a C call pays none. No new builtin.
- **K4b. A new builtin that reads the arity; an `Err` at install.** `sprout_closure_arity(h)` (the
  header split has one copy in emitted IR, premise 2), and `ClosureArity` in `CClosureError`. Pro:
  the only option where the mismatch is a value. Cost: one builtin, and an `Err` arm on every
  install for a mistake that is a bug in the program.
- **K4c. The check at the first call only.** The dispatch's `IRApplyClosure` check. Cons: fails
  inside C at callback depth (`_Exit(1)` mid-`qsort`).

### 5.5 Design invariants

| invariant | K1a | K1b | K1c | K1d | K1e | K2a | K2b | K2c | K3a | K3b | K3c | K4a | K4b | K4c |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| no silent linear drop | ok | ok | ok | ok | ok | n/a | ok | ok | — | — | — | — | — | — |
| failure is a value | `SlotBusy` | `Busy` | full pool | ok | ok | ok; a bare statement discards it | ok | ok | trap (bug) | invents 0 | mixed | trap at install | `Err` | trap in C |
| no abort in normal use | ok | ok | ok | ok | ok | ok | ok | ok | ok (bug only) | ok | ok | ok (bug only) | ok | ok (bug only) |
| explicit over implicit | ok | sites merge silently | ok | ok | ok | ok | ok | ok | ok | silent 0 | silent count | ok | ok | ok |
| typical workloads | known count only | known count only | N per sig | unbounded | unbounded | ok | no long hooks | no long hooks | teardown cost | — | — | ok | ok | ok |
| performance | one load | one load | one load | one load | `ffi_cif` | — | — | — | — | — | — | one check at install, none per call | one call at install, none per call | one check per call |

Prior art transfers only where its premises hold: no surveyed system has a declared slot; the shape
comes from L4a, whose premise (a top-level name is a stable identity) holds here (premise 6).

## 6. Semantics (with K1a, K2a, K3a, K4a)

```
export type CClosureSlot t                     # a slot for closures of C signature `t`; copyable
export type CClosureError (..) = | SlotBusy
export extern fn c_closure_slot() -> CClosureSlot t                          # intrinsic
# intrinsic
export extern fn c_closure_set(s: CClosureSlot t, f: t) -> Result CClosureError Unit !{IO}
export extern fn c_closure_replace(s: CClosureSlot t, f: t) -> Maybe t !{IO}  # intrinsic
export fn c_closure_fn(s: CClosureSlot t) -> Ptr Const Unit !{IO}
export fn c_closure_clear(s: CClosureSlot t) -> Unit !{IO}
export fn c_closure_held(s: CClosureSlot t) -> Bool !{IO}
```

`c_closure_fn` is `!{IO}` as `c_callback(f)` carries `f`'s row (c-callbacks §6.1): the pointer runs
whatever the slot holds, which `set` and `clear` change under `{IO}`, so a pure call to it could be
moved past a `clear`. The slot comes first in `set` and `replace`, as in `ref_write(r, v)` and
`chan_send(ch, v)`, and the order carries meaning: the slot fixes `t` and `f` is then checked
against it with effect subsumption, so a pure closure fits an `{IO}` slot.

### 6.1 Which declarations qualify

`let s: CClosureSlot T = c_closure_slot()` is accepted at the top level of a module when all hold;
otherwise a compile error names the first that fails:
- The call is the whole initializer of a top-level `let`: ``c_closure_slot needs a top-level `let`
  of its own``. An unannotated or generic slot is rejected earlier by the value restriction
  (premise 10), with its own message.
- `T` is a function type with no class constraint and no effect variable.
- Its C parameters are its arrows, after alias expansion, read up to a result that is not a
  function: `A -> B -> R` is `R (*)(A, B)`; `() -> R` is `R (*)(void)` (premise 4) only as the whole type
  of the slot: after an arrow it is the result, a function, and is refused as one. Each parameter
  and the result pass the `c_callback` type rule, structs by value included, with its messages and
  hints, a parameter named by position: ``closure slot `near_slot`: parameter 1 has type `String`,
  which C cannot hold; use `Ptr` ``. A parameter mode on an arrow is rejected:
  ``closure slot `near_slot`: parameter 1 is `borrowing`; C passes plain values``.
- Every arrow up to the C arity has an empty or `{IO}` row (`types.attach_arrow_effect` puts the
  row on the inner arrow): ``closure slot `near_slot` has effect `{Async}`; a C closure may only
  have `{IO}` ``.
- `c_closure_slot`, `c_closure_set` and `c_closure_replace` are not values:
  ``c_closure_set is not a value: call it as `c_closure_set(s, f)` ``.

At `c_closure_set(s, f)` and `c_closure_replace(s, f)`, `f` checks against `t` as any argument does.
When `f` is a lambda, a named function or a `_` partial written at the call, its arity must equal
the C arity: ``closure slot `near_slot` takes 2 arguments per call; this function takes 1: write
`\(a, b) -> …` ``. Any other value is checked at run time (K4a). A captured linear or borrowed
value is rejected by the existing rule (premise 8).

### 6.2 Run-time behaviour

- A call runs on the stack of the task whose foreign call C is in, exactly as a `c_callback` call
  (c-callbacks §6.2): conversions, depth counter, D3a, D4a, the panic path.
- The closure stays reachable while its slot holds it, whatever the program drops.
- `c_closure_set` on a full slot returns `Err(SlotBusy)` and leaves the slot as it was;
  `c_closure_replace` and `c_closure_clear` never fail. A value whose arity differs from the C
  arity fails `set` and `replace` with the standard arity message: on the normal failure path, or
  on the callback panic path when the install runs inside a callback.
- Any of the three may run inside a call through the same slot: the running call keeps the closure
  it loaded (the dispatch roots its closure argument).
- An empty slot traps (K3a). A slot that holds a later closure runs that closure with whatever C
  passes, the same bug C has with a stale `void*`; the Sprout heap is not corrupted, since the
  closure has the slot's type.
- Clear a slot only after C can no longer call it: unregister the pointer in the library first. A
  library with no way to unregister keeps calling until the process ends, during `exit` included;
  leave its slot full.
- Cancellation: a task cancelled between a set and its clear leaves the slot full; the next set
  answers `SlotBusy` until some code clears or replaces it.
- An unreferenced slot is dropped with its thunk (§7), so a binding module's slots cost a program
  only the ones it uses.

### 6.3 Example

```
import stdlib.foreign (Ptr, Mut, Const, I32, i32, unsafe_peek_i32)
import stdlib.foreign (CClosureSlot, CClosureError, c_closure_slot, c_closure_fn, c_closure_set,
                       c_closure_clear)

extern fn qsort(base: Ptr Mut I32, n: Int, size: Int, cmp: Ptr Const Unit) -> Unit !{IO}

let near_slot: CClosureSlot (Ptr Const I32 -> Ptr Const I32 -> I32 !{IO}) = c_closure_slot()

fn distance(x: Int, pivot: Int) -> Int = if x < pivot then pivot - x else x - pivot

# Sort `n` keys by their distance from `pivot`: the comparator captures `pivot`, which `qsort`
# has no argument for.
fn sort_near(base: Ptr Mut I32, n: Int, pivot: Int) -> Result CClosureError Unit !{IO} =
  do
    try c_closure_set(near_slot, \(a: Ptr Const I32, b: Ptr Const I32) ->
          i32(compare(distance(unsafe_peek_i32(0, a), pivot),
                      distance(unsafe_peek_i32(0, b), pivot))))
    cmp <- c_closure_fn(near_slot)
    qsort(base, n, 4, cmp)
    c_closure_clear(near_slot)
    Ok(())
```

## 7. Implementation overview

- `stdlib/foreign.sprout`: `CClosureSlot t` (a constructor of two words, the root word's address
  and the thunk's, `t` phantom as in `Ptr`), `CClosureError`; `c_closure_slot`, `c_closure_set` and
  `c_closure_replace` as intrinsic `extern fn`s joining `source.foreign_intrinsic_set` and the spec
  §Externs intrinsic list, refused in value position like `c_handle_new`; `c_closure_fn`,
  `c_closure_clear` and `c_closure_held` in Sprout over `unsafe_peek_i64` / `unsafe_poke_64`.
- Checker: the declaration rules of §6.1 on the slot's inferred type through
  `typed_ast.type_to_type_expr` and `c_layout.classify` (premise 7); `callback_tables_of` builds the
  extern-type tables when a slot is declared; the static arity check at direct `set` and `replace`
  calls.
- DCE: an unreferenced slot `let` is not a root, so `dce.is_rooted_decl` drops it, its word, its
  thunk and its root. This relaxes premise 6's "every top-level `let` is a root" for one case; its
  premise is that the initializer has no effect anyone can observe (it builds the slot value and
  registers a root for a word nothing else reads), tested by an IR test that an unused slot leaves
  no word, thunk or registration and an e2e test that a used one still works.
- Lowering, per slot `m.s`:
  - `internal global i64 0`, the word, and the thunk `m.s$cl`;
  - in `synthesize_init_body_loop`: two `IRClosureSlotAddr` ops (a new op, as `IRListenerAddr`,
    with its arms in the `ir_rooting` tables), one `IRMakeCtor` for the slot value, the
    `IRStoreGlobal`, and `IRRegisterGlobalRoot` for the word;
  - the thunk (text, like `listener_thunk_text`): the `c_callback` prologue, the conversions
    (`callback_param_convs`), the word load, the K3a trap (its own message constant) when zero, and
    a call to the dispatch; a struct signature sets `callback_struct_key` for the ABI marker;
  - a dispatch `IRFunction` `__sprout_cl$m.s(closure, words…)` that builds struct records as
    `__sprout_cb$f` does and applies the closure through the closure call without the arity check
    (an `IRApplyClosure` flag or a sibling op; install proved the arity), so rooting stays in the
    normal pass;
  - `set` at a call: `sprout_closure_arity_check(f, n)`, the load, the zero test, the store, the
    `Result`. `replace`: the arity check, the load of the old word as a heap-typed value the
    rooting pass sees, the `Maybe` of it allocated, and only then the store, so the old closure is
    never held by nothing while an allocation can collect.
- No new runtime builtin.

## 8. Tests and gates

- Type errors, one per §6.1 message, each `.err` pinned whole, a `.fixed.spr` for each hint: a slot
  call that is not a whole top-level initializer, the value-restriction text for an unannotated and
  a generic slot, a `String` parameter, a `borrowing` parameter, an `{Async}` row, an effect
  variable, a lambda of the wrong arity at `set`, each intrinsic as a value, an `{IO}` lambda into
  a pure slot, `c_closure_fn` in pure code.
- Accepted: a pure lambda into an `{IO}` slot, directly, through a helper and through a `_`
  partial; a slot whose type is an alias hiding both arrows.
- e2e (`tests/extern_abi/`), at -O0, -O2 and GC stress: libc `qsort` with a capturing comparator
  (collections between calls keep the closure); a capture-free lambda and a named function in a
  slot; two slots live at once; a slot declared in one module and used from another; a
  struct-by-value signature; `() -> Unit` through a C helper that stores and calls a hook;
  `SlotBusy` on a full slot and success after a clear; `c_closure_replace` swapping a hook and
  restoring the returned one, and under GC stress replacing a young closure and calling the one
  returned; a closure that clears its own slot, forces a collection and then reads
  a heap capture; `c_closure_held`; `sort_near` called where CPR gives its caller a worker and
  from a specialised function (one slot either way; `closure_spec.spr` and IR test `C12`); an unreferenced slot with a struct signature
  in an imported module, compiled without `--target`.
- Traps (`c-callback-traps`): a call through an empty slot (scalar and struct thunk); a
  foreign-thread call; a park inside the closure; a curried closure held in a variable failing at
  `set` with the arity message.
- IR tests: one word, one thunk and one root registration per used slot, none for an unused one;
  internal linkage; the arity check before the store.
- Measurement: `qsort` over 10^6 `I32` with a slot against `c_callback` and a C comparator.
- Gates: `extern-abi-check` and `check-approved-builtins` with a smoke shape `19_c_closure.spr`; the
  struct gate's thunk mode extended to a slot per shape.

## 9. Stages

One compiler PR (K4a adds no builtin, so no runtime PR comes first).

## 10. Compatibility and docs

Additive: new names in `stdlib.foreign` only. Docs: spec §Externs "C closures" and its intrinsic
list, stdlib-reference, README Limits, c-callbacks §2 (the closure non-goal) and §11 item 5,
c-handles and c-listeners stage lists, compiler-internals (the slot), gates, and
`runtime/APPROVED_BUILTINS` notes for the three intrinsics (no C definition, as `c_handle_new` and
`c_listener`). The BACKLOG 2C entry
is deleted on landing; "a count of live closures known only at run time" (K1c or K1d) becomes a P3
entry, and K2c if not built. Spec §5.2 gains `c_closure_slot` as the allocation its soundness note
anticipates.

## 11. As landed

The implementation follows §6 and §7. Where it differs or fills a gap:

- **The unchecked apply is a sibling op**, `IRApplyClosureUnchecked`, not a flag on `IRApplyClosure`: the
  existing op's pattern has no spare field, and a flag would have touched every arm that matches it.
  The arity check is a second new op, `IRClosureArityCheck`, because `sprout_closure_arity_check`
  returns `void` (an `IRCall` of it is ill-typed) and an op that opened a block would break the phi
  after it.
- **The static arity check reaches fewer functions than §6.1 says.** A named function with fewer
  parameters than the slot has arrows (`fn f(a: Int) -> Int -> Unit`) or a lambda written
  `\a -> \b -> e` has the slot's type and gets the arity message. A named function with more
  parameters than the slot has arrows has another type, and `infer` reports the plain type mismatch
  before the post-pass runs. The `_` partial is a lambda by then.
- **A slot whose type is a thunk** (`() -> Unit !{IO}`) is a `TThunk`, not a `TFunc`, in the checker's
  type, and is read as a function of no parameters. Only the slot's whole type is read so: a `() -> R`
  after an arrow is the result (`CClosureSlot (Int -> () -> Int !{IO})`), a function C cannot hold,
  refused with ``the result has type `a function` ``. `checker.closure_arrow_error`,
  `ast_to_ir.closure_slot_arrows` and `checker.closure_arity_of` agree on it.
- **The arity hint names every parameter** of the slot, a to z, then a1 and on, so it can be pasted
  (the runtime's trap message elides past four).
- **DCE** drops an unreferenced slot, as designed; the IR test (`C11`) and the e2e test
  (`tests/stdlib/test_c_closure_modules.spr`, an unused slot with a struct signature in an imported
  module) pin it. A module with a struct-signature slot compiles without `--target` until the slot is used.
- **The struct gate** runs a second callee-side fixture, `tests/extern_abi_struct/closures.spr`, with a slot
  per prototype of `shapes.c` (206), in the same loop as `callbacks.spr`.

### Measurement (§5.5)

`bench/c_closure/bench.sh 7`: libc `qsort` over 10^6 `I32` (20.9 x 10^6 comparisons), linked at `-O2`,
the comparator a C function, a `c_callback` function and a slot's closure doing the same work. Numbers
are in `bench/results-2026-12-29-closure.md`. The slot's thunk and dispatch are the callback's plus a
word load and a zero test, and the apply has no arity check, so the two Sprout paths agree: at load 4 the median was 3.75 ns per
comparison for C and 5.45 ns for both `c_callback` and the slot.

