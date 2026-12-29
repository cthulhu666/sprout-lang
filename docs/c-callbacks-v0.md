# C callbacks v0: C calling Sprout

Status: **design approved (D1a, D2a, D3a, D4a with the `sprout_callback_foreign_thread` builtin, D5a); stage 1 landed: 1A (the checker rule), 1B (scalar callbacks), 1C (struct parameters and results).** Issue: #926. Siblings: #923 (C scalars, landed,
docs/extern-c-abi-v0.md), #924 (`stdlib.foreign`, landed, docs/foreign-memory-v0.md), #925 (C structs
by value, landed, docs/c-structs-v0.md).

## 1. Problem

User C cannot call Sprout. A Sprout function has no C-callable address; the only C that calls a
Sprout closure is the scheduler running a task body (`sprout_task_invoke`). Every C API that takes a
function pointer needs a C shim per callback shape, written and linked by hand.

WebGPU (`webgpu.h`, wgpu-native) is the driving case. Every async call takes a `*CallbackInfo` struct
by value that holds a function pointer and two `void*` userdata fields: adapter and device requests,
buffer mapping, pipeline creation, error scopes, the uncaptured-error handler. The shapes differ in
their leading parameters:

- `(status, handle, message, u1, u2)`: adapter and device requests, pipeline creation.
- `(status, message, u1, u2)`: buffer map, queue work done.
- `(status, type, message, u1, u2)`: pop error scope.
- `(device*, reason or type, message, u1, u2)`: device lost, uncaptured error.

`message` is a `WGPUStringView` (`{const char* data; size_t length}`) passed **by value**, so a
callback takes a struct parameter, not only scalars. Measured in the issue (not re-run here):
wgpu-native fires the adapter and device callbacks *inside* the request call, so C calls Sprout from
inside a foreign call Sprout made.

Other users: `qsort`/`bsearch` comparators, SQLite's `sqlite3_exec` row callback and custom
functions, GLFW input callbacks.

## 2. Goals and non-goals

Goals:
- A Sprout function gets a C function pointer that C can call with the C ABI, for scalar and
  by-value struct parameters and results (#923's and #925's classes, reversed).
- No hand-written C per callback shape.
- The callback runs as ordinary Sprout: it may allocate, call externs, and re-enter C, which may call
  back again.
- The two misuses the compiler cannot see, parking inside a callback and a call from a foreign
  thread, fail at their first occurrence with a message, not later and elsewhere.

Non-goals (stage 1):
- A closure as a C function pointer made at run time (GHC `"wrapper"`, Java `upcallStub`, Dart
  `NativeCallable`). Stage 2C gives one declared slot per pointer instead (`docs/c-closures-v0.md`).
- A GC-safe handle for a Sprout value in userdata (Go `cgo.Handle`, GHC `StablePtr`): stage 2, D5.
- Calls from an OS thread the runtime did not start (stage 2: a queue drained on the runtime thread,
  as Node-API's `napi_call_threadsafe_function` or Dart's `NativeCallable.listener`).
- A C-visible symbol name: C code that calls Sprout by name, or a C `main` embedding Sprout (needs a
  runtime init entry, as GHC's `hs_init`).
- Entry from a signal handler or after `exit` began. Not detected.
- Non-local exit across a callback: `longjmp` or a C++ unwind through Sprout frames. A Sprout panic
  does not unwind (premise 4).
- Variadic callbacks.

## 3. Premises, checked in the source

1. **The collector never scans the machine stack.** Roots are the current task's root stack
   (`g_current_roots`, switched by `sprout_roots_switch`) and frame arrays. C frames between two
   Sprout frames hold no Sprout roots and need no registration.
2. **Every user extern call is a GC point.** `ir_rooting.calls_nonallocating_extern` allow-lists a
   fixed set of runtime functions (`is_nonallocating_read`: reads, `vector_push`, `vector_mutset`,
   `print_str`, `eprint`, the handler ops), none of which calls user C. Any other extern is a
   trigger, so values live across it are rooted before it, and a callback that allocates during it
   finds them rooted.
3. **The GC does not move objects** (`docs/compiler-internals.md` §Non-moving GC).
4. **No non-local exit.** No `setjmp`/`longjmp` in `runtime/*.c`; `panic` is `sprout_fail`, which
   calls `exit(1)`.
5. **Sprout runs on one OS thread.** Tasks are stackful green threads on it (`SPROUT_TASK_STACK_BYTES`,
   1 MiB, and `SPROUT_TASK_ROOT_SLOTS`, 16384 root slots, per task). The runtime's helper pthreads
   (`proc_helper_thread`, `dns_resolver_thread`) never run Sprout. Runtime state has no
   `thread_local`. A foreign thread may post a call to a C listener (`docs/c-listeners-v0.md`):
   it copies arguments into a queue under a mutex and never touches the GC or a task, and the
   runtime thread runs the call later. It still never runs Sprout.
6. **A callback runs on the calling task's stack.** No user C is called from the pump, the poller or
   the GC; the runtime has no finalizers. So C runs only inside a foreign call a task made, and a
   callback arrives on that task's green stack with its roots current.
7. **Effect handlers only resume.** Abortive handlers are a non-goal (`docs/effect-handlers-v0.md`
   non-goal 2), so a perform never unwinds past a frame.
8. **Write barrier.** Stores into managed objects in compiled code go through
   `sprout_gc_write_barrier`; a callback is compiled code.
9. **`park_to_pump` is the only way a running task gives up the CPU.** `sprout_ctx_switch` has
   three callers: `park_to_pump`, `pump_loop`, and the end of `task_trampoline`.
10. **A dropped task's C frames are not unwound.** `force_drop_task` frees the green stack of a task
    parked by `__scope_cancel` or `__await_deadline` without unwinding it (the `Task.park_cleanup`
    comment). A task parked inside a callback would lose the library's frames mid-call, with its
    locks held. D3 must hold from the first stage that mints a callback.
11. **`exit` runs handlers.** `sprout_fail`'s `exit(1)` runs every Sprout atexit handler
    (`sprout_gc_collect`, `term_restore_on_exit`, `sprout_at_flush`, `sprout_debug_alloc_report`,
    `sprout_close_analysis_service`) and the C library's own; in a callback, the library's call is
    mid-flight when they run. `_Exit` runs none and flushes no stdio buffer: stdout is line-buffered
    (`setvbuf(stdout, NULL, _IOLBF, 0)`), so a `term_write` with no newline would be lost. §6.2
    handles both.

Unrelated hardening seen on the way, a separate change: `pump_loop` freed a finished
fire-and-forget task's roots (`sprout_roots_free`) and reset `g_current_task`, but not
`g_current_roots`. It now switches the roots back to task 0 as well. Nothing read the dangling
pointer before the next `sprout_roots_switch` (only `sprout_poll_wait` or `sprout_fail` run in
between, and the collector scans the registry), so no Sprout program can observe it. The C
runtime test `tests/c_runtime/pump_roots_reset.c` observes it from an atexit handler on the
deadlock exit.

## 4. Prior art

Every cell is from a primary source; "n.v." is not verified.

| | How a function becomes C-callable | The pointer; capturing closures | Unwind at the boundary | Foreign OS thread | Blocking inside |
|---|---|---|---|---|---|
| Rust | `extern "C" fn` on the definition; the ABI is in the fn-pointer type | a fn item coerces; non-capturing closures coerce | since 1.81 a panic leaving `"C"` aborts | no runtime | no runtime |
| Zig | `export fn`, or `@export` of a `callconv(.c)` fn | `*const fn` | `@panic` is `noreturn`; no unwinding | n.v. | async removed in 0.11 |
| Swift | `@c` on a global fn (SE-0495, 6.3); `@convention(c)` on the type | a global fn or a non-capturing closure converts | `throw` does not unwind | n.v. | n.v. |
| Go | `//export` directive on the definition | the exported fn's address; state as `cgo.Handle`, freed with `Delete` | a panic unwinds through the C frames | supported (`needm`) | runs on a goroutine locked to the thread |
| GHC | `foreign export ccall` declaration | `"wrapper"` makes any closure a `FunPtr`, freed with `freeHaskellFunPtr` | undefined (Report §8.4.4) | needs `-threaded` | each call-in is a new Haskell thread |
| Java FFM | runtime `Linker.upcallStub` | any `MethodHandle`; freed when its `Arena` closes | the JVM terminates | attached as daemon (HotSpot source) | the virtual thread is pinned |
| OCaml | runtime `Callback.register`; C calls `caml_callback` | no C pointer to a closure | propagates past the C frames | `caml_c_thread_register` | an effect cannot cross `caml_callback` |
| Lua 5.4 | C calls `lua_call` on a `lua_State` | registry ref | `longjmp` through C | n.v. | yielding across a C call is an error unless `lua_callk` |
| Dart | expression `Pointer.fromFunction<T>(f)`, C signature in `T` | "only accepts static or top level functions"; `NativeCallable.isolateLocal` takes closures, freed with `close()` | returns `exceptionalReturn` | "will abort the process" | n.v. |
| Julia | expression `@cfunction(f, Ret, (Args...,))` | static `f`; `$f` makes a closure, a GC handle | "should not throw errors" | n.v. | n.v. |

Sources: Rust Reference (items/functions §extern-function-qualifier, §unwinding;
types/function-pointer; types/closure), Rust 1.81 release notes; Zig language reference (master,
§export-fn, §@export, §Functions, §@panic, §Async Functions); The Swift Programming Language
(Attributes §c, §convention; Error Handling), SE-0495; `cmd/cgo`, `runtime/cgo.Handle`,
`runtime/cgocall.go`, `runtime/proc.go` (`needm`); Haskell 2010 Report ch. 8, `Foreign.Ptr`, GHC
User's Guide §FFI multi-threading; `java.lang.foreign.Linker` (JDK 25), HotSpot `upcallLinker.cpp`,
JEP 444, JEP 491; OCaml manual "Interfacing C with OCaml", "Effect handlers" §limitations; Lua 5.4
manual §4.4, §4.5; `dart:ffi` `Pointer.fromFunction`, `NativeCallable` (api.dart.dev); Julia manual
"Calling C and Fortran Code", `Base.@cfunction` docstring.

Where they agree: none turns a capturing closure into a C pointer without an explicit free, arena or
GC handle. None lets a callback suspend across a C frame by default: Lua errors, Java pins the
carrier thread, OCaml rejects an effect at the boundary. Where they split: languages with static
exports and symbol names (Rust, Zig, Swift, Go, GHC) mark the definition; managed runtimes that hand
out a pointer at run time (Dart, Julia) take it with an expression over a static function. Dart's
`fromFunction` is the closest match to stage 1: static functions only, process abort on another
thread.

## 5. Design decisions

### D1. Surface: how a Sprout function gets a C pointer

- **D1a. An expression form (recommended).** `c_callback(f)` in `stdlib.foreign`, a compiler
  intrinsic. `f` must name a top-level function whose signature qualifies (§6.1). The result is a
  `Ptr Const Unit`, the type a `*CallbackInfo` field already uses (`docs/c-structs-v0.md` §4). One
  new name, no syntax change; `f` stays an ordinary Sprout function, callable from Sprout. Dart and
  Julia state the C signature at the expression; here it comes from `f`'s own annotations, because a
  Sprout signature already names C classes (`I32`, `F32`, extern types) and the extern direction
  derives its classes the same way.
- **D1b. A marker on the definition.** `extern fn on_map(status: U32, ...) -> Unit !{IO} = body`: an
  `extern fn` with a body is defined in Sprout with the C ABI. Matches the static-export languages
  and gives the C name a later embedding stage needs (externs are already unqualified C names, spec
  §Externs). But it still needs an address-of form, so two new things where D1a is one; `export
  extern fn` already means visibility; and a C-visible name equal to a libc symbol (`write`)
  interposes it on ELF for every caller, the runtime included, so stage 1 would emit it `internal`
  anyway.
- **D1c. Typed function pointers.** A `CFn (I32, Ptr Const Unit) I32` pointer type. C cannot check
  it (no headers), and `*CallbackInfo` fields are declared `Ptr Const Unit` today; it can be added
  over D1a later.

D1a keeps D1b open: a stage that needs a C name adds the marker and keeps `c_callback`.

### D2. Stage-1 scope: struct parameters and results

- **D2a. Scalars and structs (recommended).** Every WebGPU callback takes `WGPUStringView` by value,
  so scalars alone unblock none of the driving cases. The reverse marshalling reuses #925's
  `c_layout.marshal_plan` and the shim builder's `load_record` and `store_fields` (§7.2).
- **D2b. Scalars only.** Smaller; `qsort` and SQLite work; WebGPU stays blocked.

### D3. Parking inside a callback

Inside a callback the C frames sit on the task's green stack. Parking there is unsafe for two
reasons: another task may call into the library while it is mid-call (re-entrancy it may not allow,
or a lock it holds, which stops the one OS thread), and a task dropped while parked loses the
library's frames (premise 10).

- **D3a. Trap at the entry of every operation that may park (recommended).** The thunk increments a
  runtime counter `sprout_callback_depth` on entry and decrements it on return. Each runtime
  function that may park checks it **on entry**, before its fast path, and fails with ``callback
  cannot park: `chan_send` `` when it is non-zero: `__chan_send`, `__chan_recv`, `__chan_select`,
  `__task_await`, `__await_deadline`, `__scope_join`, `__task_sleep`, `task_yield`, the parking
  `tcp_*` calls, the process, DNS and HTTP waits, and the stdin timeout read. An entry with a
  caller-chosen mode that never parks (`tcp_wait` with `ms <= 0`, `tcp_write_all_timeout` with
  `idle_ms <= 0`, `term_read_avail` with `ms <= 0`) checks only for the waiting mode. `park_to_pump`
  checks too, as a backstop for an entry point the list misses; it names the operation `park`.
  Checking at entry makes the failure independent of data: `__chan_send` returns without parking while the buffer has room, and
  `tcp_read_exact` parks only on `EAGAIN`, so a check in `park_to_pump` alone would pass every test
  and exit in production when a buffer filled. Prior art: Lua's error on yield across C. Runtime
  code, no new function: the counter is a data symbol, as the ABI markers are.
- **D3b. Allow it.** Matches Go. Here one OS thread runs everything, so a lock the library holds
  stops every task, and a cancelled task loses the library's frames. The failure is an occasional
  hang or corruption, not an error.

### D4. A call from a foreign thread

A thread the runtime did not start has no task and no root stack. A callback there would push roots
onto the running task's stack and race it.

- **D4a. Detect and stop (recommended).** A runtime `_Thread_local` flag set in
  `sprout_scheduler_init`, read by the thunk before anything else (before any root push, §7.2). On a
  foreign thread the thunk calls one new noreturn runtime function,
  `sprout_callback_foreign_thread`, that writes ``callback called from a thread the runtime did not
  start`` to stderr with `write(2, …)` and calls `_exit(70)`. `_exit`, not `exit`: `exit` would run
  the atexit collection on the wrong thread. It does not `fflush`: the runtime thread may hold a
  stdio lock mid-call, so buffered output is lost on this path. This is a new runtime builtin (AGENTS.md "Builtin vs Stdlib" 6:
  correctness, not speed); declaring `write` and `_exit` from compiled code instead collides with a
  user `extern fn write` (`ir_lowering.extern_header_conflict`). Dart's `fromFunction` does the
  same: "will abort the process if invoked on any other thread". Cost: one TLS load and branch per
  callback.
- **D4b. `llvm.trap` instead of the function.** No builtin and no symbol, but no message: the
  process dies with `SIGILL`/`SIGTRAP` and the user sees nothing that names the cause.
- **D4c. Document it only.** Free; the failure is heap corruption far from the cause.

### D5. How a callback reaches Sprout state

A callback is a static function and its userdata is a raw `Ptr`. Sprout has no global mutable state:
a top-level `let` must be pure (spec §5.2; `let t = mutvec_new(4, 0)` is a compile error). A
callback can read pure top-level lets and build values, but it cannot store a value anywhere the rest
of the program reads.

- **D5a. Foreign memory only, in stage 1 (recommended).** The caller allocates a buffer with a plain
  `extern fn malloc`, passes its address as userdata and frees it when C can no longer call back; the
  callback pokes its results into it, and the caller peeks them. A lent `Ptr`
  (`unsafe_with_bytes_ptr`) is not userdata: its escape is unchecked (`docs/foreign-memory-v0.md`
  §4.6), it is a `Ptr Const`, and an async callback (WebGPU buffer map, fired from a later
  `wgpuInstanceProcessEvents`) runs after the lend has closed and the GC may have freed the block. Enough for the WebGPU requests (status and a handle), `qsort`, and an error
  handler that prints; a `WGPUStringView` message is copied into the buffer with `unsafe_copy`.
- **D5b. Scoped handles.** `with_handle(v, \h -> ...)` keeps `v` rooted for the scope and gives its
  address as a `Ptr` (premise 3); `handle_value(h)` turns it back. No runtime change, but unchecked:
  a handle used after its scope reads freed memory, and address-to-value is an unchecked cast.
- **D5c. A handle table (Go `cgo.Handle`).** A rooted table indexed by an `Int`, with an explicit
  free; a stale handle is a checked error. Needs a root the runtime scans: a runtime builtin.

D5b and D5c are stage 2A, designed in `docs/c-handles-v0.md` (a checked handle table, not D5b's
raw address).

### 5.6 Design invariants

- *No silent drop of a linear value.* §6.1 rejects `linear` and `once` parameters and a `linear`
  wrap, so C, which may call any number of times, never receives or duplicates a linear value.
- *Failure is a value the caller sees.* A misuse inside a callback has no Sprout caller to return to:
  the caller is C. D3a and D4a end the process with a message instead; within the callback, ordinary
  failures stay values.
- *No new process abort for a condition a program can meet in normal use.* D3a and D4a abort only
  on a program error (parking in a callback, a foreign-thread call) and do so on its first
  occurrence, independent of data; D3a's entry check exists to keep "normal use" (a buffer that
  happens to fill) out of it. A runtime failure in a callback exits as it does anywhere, through
  `_Exit` after a flush (§6.2).
- *Explicit over implicit; one mechanism per job.* One intrinsic, one thunk builder; the extern
  type rule (`c_layout.classify`) decides what crosses in both directions.
- *Typical workloads.* `qsort`, SQLite and GLFW callbacks are scalar or pointer callbacks on the
  calling thread; WebGPU adds structs; all are covered. Foreign-thread APIs wait for stage 2.
- *Performance is measured.* The thunk adds a TLS load, a counter increment and decrement, and the
  conversions; struct parameters build a record (an allocation per call). Measured in 1B and 1C on
  a `qsort` of 10^6 elements against a C comparator.
- *Cited premises.* Each prior-art row is a fact about that language, not a theorem relied on.

## 6. Semantics (with D1a, D2a, D3a, D4a, D5a)

### 6.1 Which functions qualify

`c_callback(f)` is accepted when all hold; otherwise it is a compile error naming the first that
fails:
- `f` names a top-level function directly (not a local, lambda, constructor, class method, extern,
  or a variable holding a function): ``c_callback needs a top-level function name``.
- `f` is not `main` (emitted as `__sprout_user_main`, with `@main` the C entry shim):
  ```main` cannot be a C callback``.
- Every parameter and the result are annotated, and the type is monomorphic, with no class
  constraint: ``c_callback `f`: parameter `x` needs a C type annotation`` /
  ``c_callback `f` is generic: a C callback needs concrete types``.
- Each parameter type is one the extern-type field rule accepts: `Int`, `Double`, a
  `stdlib.foreign` scalar (`F32`, `I8`..`U32`), a `Ptr`, or an extern type by value; the result one
  of these or `Unit` (C `void`). The rule is `c_layout.classify` and `classify_head` (resolution
  through `type_kind.c_terminus`, which only follows `wrap`s and aliases and rejects nothing),
  `reject_hint` (`Bool`, `Char`, `String`, a `linear` wrap, with the `U8` hint) and
  `wrapped_extern` (a `wrap` of an extern type); 1A factors them so that both callers use one copy
  (`unholdable_message` builds the message of a type C cannot hold): ``c_callback `f`: parameter `x`
  has type `Bool`, which C cannot hold; use `U8` ``. `Bool` and `Char` cross as `i64` (spec
  §Externs), and C passes a `bool` in 8 bits with the rest unspecified.
- No parameter is `local` or `once`: C may keep and call the pointer any number of times. Needs no
  rule of its own: both apply only to function-typed parameters (`linear_check`), which the type
  rule above rejects, so a `local` function parameter gets that rule's message.
- Its effect row is empty or `{IO}`.
- `c_callback` itself is not a value: `let g = c_callback` is rejected, as the lend is
  (`lend_not_a_value_msg`).

`c_callback(f)` has `f`'s effect row: a pointer to an `{IO}` callback can be taken only in `{IO}`
code. The address is a constant, but C runs `f` inside whatever foreign call receives it, and that
call must be ordered with the rest of the program's IO; a pure `c_callback` would let a pointer to
an `{IO}` comparator reach an extern declared pure (`qsort` without `!{IO}`), whose call the checker
and the optimiser may drop, duplicate or move. Tested: a pure function taking `c_callback(f)` of an
`{IO}` `f` is a type error.

### 6.2 Run-time behaviour

- The callback runs on the stack of the task whose foreign call C is in (premise 6), with that
  task's roots. It may allocate, call externs and re-enter C; C may call back again, as deep as the
  calling task's stack and root pool allow: 1 MiB and 16384 slots in a spawned task; the process
  stack and the 131072-slot pool (`sprout_roots_main`) on task-0.
- Arguments convert as an extern result does: a narrow integer is extended from its own width, an
  `F32` widened, a struct built as a record. The result converts as an extern argument does: a narrow
  integer truncated, a `Double` rounded to `float`, a record copied to C layout.
- Every runtime failure in a callback, not only `panic`: `sprout_fail` (a panic, D3a's trap, a
  deadlock, out of memory, any runtime check) and `sprout_abort_match` test
  `sprout_callback_depth`. When it is non-zero they write the message, `fflush(stdout)` and
  `fflush(stderr)`, restore the terminal, and call `_Exit(1)`, so no atexit handler runs while the
  library is mid-call (premise 11). Lost on this path: the `SPROUT_GC_ALLOCTRACE` tail
  (`sprout_at_flush`), the debug allocation report, the exit collection. Outside a callback nothing
  changes.
- Parking traps on entry to the parking operation (D3a), except in a mode of an entry that never
  parks (the list, and those modes, are in spec §3 "C callbacks"). A foreign-thread call exits
  (D4a).
- The pointer is valid for the life of the process; there is nothing to free.

### 6.3 Measured cost

`bench/c_callback/bench.sh`: libc `qsort` over 10^6 `I32`, a Sprout comparator against a C one behind
the same pointer, `-O2`, Apple M3 Pro (`bench/results-2026-12-25-c-callback.md`).

| path | median ns/comparison | median / c |
|---|---:|---:|
| c | 3.71 | 1.00x |
| sprout | 5.06 | 1.36x |

A Sprout callback costs about 1.3 ns more per call than a C one: the thread-flag check, the depth
counter on each side of the call and the parameter and result conversions.

Stage 1C adds a struct callback to the same script: a `{ptr, size_t}` view by value and an `I32`
result, called from a C loop 5 x 10^7 times, against the same function in C.

| path | min ns/call | median ns/call |
|---|---:|---:|
| view_c | 0.84 to 0.89 | 0.93 to 1.10 |
| view_sprout | 9.8 to 13.6 | 15.8 to 20.5 |

A struct parameter costs far more than a scalar one. What the call adds: the thunk stores the
registers into a slot, and the inner function builds one heap record per struct parameter
(`sprout_alloc_obj`). A one-struct-parameter inner function roots nothing; a root appears from the
second struct parameter on. The C function is a few instructions behind the same pointer (0.9 ns per
call), so the ratio is large; the absolute cost is about 9 to 13 ns. The split among the slot stores,
the allocation and the call was not profiled. The runs were on a loaded machine
(load average 9 to 17), so the spread is wide; read the minimum. A hot callback should take its
fields as scalars; a struct is for event-style callbacks such as WebGPU's.

## 7. Implementation overview

### 7.1 Checker

`c_callback` is a `stdlib.foreign` intrinsic (`source.foreign_callback_name`, in
`foreign_intrinsic_set`); declaring it outside `stdlib.foreign` is the existing error
(`bundler.foreign_decl_error`). The checks of §6.1 split in two, because some need the bundle's
declarations:

- **`infer`, at the call**, with `unsafe_pure` as the precedent for an intrinsic the checker
  recognises: not a value, the argument is a top-level function name (an `@sig:` and an `@arity:`
  marker in the env), not the entry's `main`, and the call's row is `f`'s own (`arrows_effect` of
  `f`'s instantiated scheme, merged as the callee's effect). It records `(f, the position of the
  `c_callback` name, the `fn` holding the call)` in `InferState.callback_sites`; the post-pass
  attributes its errors to that `fn` (`in function <name>`) as `infer` does.
- **`checker.enforce_c_callbacks`, a post-pass** beside `c_layout.check_decls`, over the recorded
  sites and a table of the bundled `FnDecl`s: annotations, monomorphic, the C type of each position,
  the effect row. It compares canonical names, as the extern-type rules do. The class of each
  position comes from the annotation through the functions `c_layout.check_decls` applies to
  extern-type fields, which 1A exports (`classify`, `FieldClass`, `unholdable_message`, `type_text`,
  `wrapped_extern`, `tables_of`) with `is_unit` for a `void` result. `ast_to_ir.c_class_of` is not
  reused for the check: it maps every non-boundary type, and a missing annotation, to `i64`.

Stage 1B does not read the site list: the call is translated where it stands, and the thunk is
built from `f`'s own `TFnDecl`. `typecheck_bundle_question` (the REPL's `:type`)
infers its question after the post-pass, so `:type c_callback(f)` skips the signature rules; a
question is only typed, never lowered, so it cannot reach code generation. Eval goes through
`compile_question_ir`, which bundles the question as a `main` and takes every rule.

### 7.2 IR and lowering

**As built.** `ast_to_ir` translates `c_callback(f)` at its call site (`translate_callback_call`): it
reads `f`'s `TFnDecl` from `env.prog.plan.decls`, finds the first by-value struct position
(parameters left to right, then the result) with `c_layout.extern_type_of`, aliases included, and
emits `IRCFnPtr r f abi`, the op carrying the C signature. With no struct position the classes come
from `extern_abi_of` and the one thunk is text only (1B, below). With one, they come from
`struct_extern_abi`, with the target of `--target` and `required = true`, so a missing or unsupported
target is the struct extern's own error (``by-value struct `V` in `f` needs `--target` `` or
``... target `T` is not one of the supported C ABIs``), naming that first position and `f` without
its module. `ProgEnv.callback_tables` holds the extern-type tables, built only when the program
declares `c_callback`. Lowering writes `r = ptrtoint ptr @f$cb to i64` and, from
`walk_blocks_for_globals` (both the batch and the streaming path, once per `f` per module), the
thunk, and once per module `declare void @sprout_callback_foreign_thread() noreturn`,
`@sprout_callback_depth = external global i64` and `@sprout_callback_thread_ok = external
thread_local global i8`. The conversions are the mirror of an extern call's, written by the same
helpers (`extern_result_conv` for a parameter, `extern_arg_conv` for the result). A user `extern fn`
of one of the three runtime names is a compile error, since the module would declare it twice.

A scalar-only callback is one text-only thunk with no inner function; its IR is byte-identical to
1B's and needs no target. A struct callback is split in two, so that rooting sees every allocation
and the foreign-thread check runs before any root push:

- **Outer, text-only:** `define internal <cret> @"f$cb"(<cparams>)` with the C signature, written by
  lowering. Its parameter list is the one `struct_pass_entries` and `sret_entries` give a struct
  extern's `declare`: a `DirectSplit` struct is its registers, `DirectAgg` and `DirectInt` one
  coerced register value, `ByVal` and `Indirect` the incoming pointer. It does, in order: the slot
  allocas (an 8-aligned `[N x i8]` per `Direct` struct parameter and one for a `RetDirect` result, at the top of
  `entry` so they are static allocas); the D4a TLS check; `sprout_callback_depth` += 1; each `Direct`
  struct argument's registers stored into its slot; each narrow integer extended with an explicit
  `sext`/`zext` (parameters carry **no** `signext`/`zeroext`: on a definition LLVM reads them as a
  promise that the caller extended, which `docs/extern-c-abi-v0.md` §3.2 does not grant), each
  `float` widened; a `RetDirect` result slot zero-filled (a `RetSret` result is written into the caller's
  buffer, whose padding is left as the caller had it); the call
  `call i64 @__sprout_cb$f(i64 …)` with slot addresses for structs; the decrement; the result: a
  `RetDirect` struct loaded from its slot in the coerced return form, a `RetSret` one already written
  through the caller's hidden first parameter (`ret void`), a narrow integer truncated with its
  `define` result carrying `signext`/`zeroext`, which on a return value makes the code generator
  extend it.
- **Inner, an ordinary `IRFunction`** (struct callbacks only): `__sprout_cb$f(i64 …)` takes one `i64`
  per position of `f` and, for a struct result, one more last, the result slot's address. Each
  struct position is a slot address (the pointer to the C caller's copy: its own slot, or the
  incoming `byval`/indirect pointer); the body builds its record with `load_record` (the record
  shim's result path), calls `f`, and for a struct result writes the fields with `store_fields` into
  the result slot and returns 0. A scalar result is `f`'s result, returned as it is. `ir_rooting`
  roots the records as it roots any value: every parameter is `IRTScalar(type_kind.struct_call_result)`
  (an address into the C stack, never traced), the first record is rooted across the second's
  allocation and across the call, and nothing is rooted across the field stores, which allocate
  nothing. `IRFunction` is unchanged.
- `ast_to_ir` mints the inner function per `f` (`callback_inner_for`, `build_callback_inner`),
  memoised in `eta_wrappers_ref` under `"cb$" ++ f` and registered in `lifted_idx_ref` under
  `ir_lowering.callback_inner_name(f)`, as the shims are. `IRCFnPtr r f abi` gives the outer thunk's
  address (`ptrtoint`). The outer thunks reach lowering as the program's `statics` set on both the
  batch and the streaming paths, so a thunk is written once per module however many sites name `f`.
- The inner function calls `f`'s entry, whose signature is `i64` per parameter. Tests pin that this
  holds when `f` is self-tail-recursive (`tests/extern_abi/callback_structs.spr`, `tail`).
- A struct thunk references the ABI marker of its target: lowering records the key
  `@sprout_callback_struct` in `statics`, `collect_module_consts` returns it, and
  `abi_marker_globals` emits the marker when it is set, so a module whose only struct crossing is a
  callback is guarded too (`has_struct_thunk`, threaded through `ir_pipeline.assemble_result`).
  The marker is emitted once, however many struct callbacks and struct externs the module has.

### 7.3 Runtime

- `sprout_callback_depth` (a `long long` data symbol), the entry checks of D3a, the `park_to_pump`
  backstop, and the callback exit path of §6.2 in `sprout_fail` and `sprout_abort_match`.
- The `_Thread_local` runtime-thread flag and `sprout_callback_foreign_thread` (D4a), listed in
  `runtime/APPROVED_BUILTINS` with its justification; `sprout_callback_depth` goes in that file's
  "DELIBERATELY ABSENT" note beside the ABI markers.

## 8. Tests and gates

- `tests/extern_abi/callback_*`, run by `just extern-abi-e2e` at `-O0` and `-O2` on every target job:
  - `qsort` with a Sprout comparator (libc; two `Ptr` parameters, an `I32` result).
  - A C library calling back with every scalar class (`I8`..`U32`, `F32`, `Double`, `Int`, `Ptr`),
    checking extension and rounding both ways, with garbage above the narrow width on the way in.
  - Struct parameters and results in each `StructPass`/`StructRet` form, a `WGPUStringView`-shaped
    `{ptr, size_t}` among them.
  - Re-entry: Sprout calls C, C calls back, the callback calls C, which calls back again.
  - Allocation in a callback under `SPROUT_GC_STRESS`, with values live in the outer Sprout frame.
  - `f` self-tail-recursive, and in a mutual-TCO group (`tail`, `mutual`), and `f` calling a
    function that has a CPR worker (`helper_worker`). `f` itself cannot have a CPR worker: its
    result is a scalar or an extern struct, and workers are for ADT results.
- `just extern-abi-struct-check` extended to the outer thunks' `define`s (callee-side `byval`,
  `sret`, `DirectAgg`, `Indirect`) on all six triples: `tests/extern_abi_struct/callbacks.spr`
  against `shapes.c`, by `check_extern_abi.sh --callbacks` (`docs/gates.md` §Extern ABI, by-value
  structs). Landed.
- Compile errors, one fixture per §6.1 rule (`tests/conformance/type_error/c_callback_*`), and a
  test that a user's own `fn c_callback` in another module does not clash.
- Traps: each D3a entry check (a buffered `chan_send` that would not park traps too), a call from a
  `pthread` (D4a), a panic and a failed match in a callback (`_Exit`, a `term_write` with no newline
  before it still printed, terminal restored); exit status and message.
- A pure function taking `c_callback(f)` of an `{IO}` `f` is a type error (§6.1).
- `just linux-smoke` for the scheduler edits (AGENTS.md verification notes).

## 9. Compatibility

No existing program changes. `extern fn c_callback` declared outside `stdlib.foreign` becomes a
compile error (`bundler.foreign_decl_error`); no file in this repo declares one. A user function
named `c_callback` is tested in §8. IR without callbacks is byte-identical.

## 10. Open questions

1. Windows: the IR side compiles for COFF x64/arm64 (`windows-ir-gate`); the link and `_exit` are
   unverified until the runtime links on Windows. D4b is the fallback.
2. ~~`--target`: a scalar-only callback does not need the classifier's target; a struct one does, as a
   struct extern does. Same error text as the extern's.~~ Built so (§7.2).

## 11. Stages

1. ~~**1A** — the checker rule and errors (§6.1, §7.1); `c_callback` reaching code generation is an
   `Err` until 1B.~~ Landed.
2. ~~**1B** — scalar thunks, `IRCFnPtr`, D3a (counter, entry checks, backstop), D4a, the panic path;
   struct signatures rejected until 1C. `qsort` and scalar e2e; the measurement.~~ Landed.
3. ~~**1C** — struct parameters and results (D2a), the ABI marker, the struct gate extension.~~
   Landed.
4. ~~**Separate PR** — the `pump_loop` hardening (§3).~~ Landed.
5. ~~**Stage 2A** — userdata handles (D5b/D5c): `docs/c-handles-v0.md`.~~ Landed. ~~**2B** the
   foreign-thread queue: `docs/c-listeners-v0.md`.~~ Landed. ~~**2C** closures:
   `docs/c-closures-v0.md`.~~ Landed. **2D** C-visible names: a BACKLOG entry, a separate design.

## 12. Spec and docs

- `docs/spec-v0.md` §Externs: `c_callback`, §6.1's rules and errors, §6.2's behaviour.
- `docs/stdlib-reference.md`: `stdlib.foreign.c_callback`.
- `docs/extern-c-abi-v0.md`, `docs/c-structs-v0.md`: the non-goal pointing here becomes a link.
- `docs/compiler-internals.md`: the two thunks, `IRCFnPtr`, the depth counter.
- `docs/gates.md`: the struct gate's thunk mode (done).
- `README.md` §Limits: C calling Sprout, with the stage-2 limits.
