# C listeners v0: a callback C may call from any thread

Stage 2B of `docs/c-callbacks-v0.md` (#926). Builds on the value handles (`docs/c-handles-v0.md`).
Status: **decisions L1a, L2a, L3a, L4a, L5a, L6a approved (2026-12-27)**, with the eight runtime
builtins of §7.

## 1. Problem

A stage-1 callback (`c_callback(f)`) runs on the stack of the task whose foreign call C is in. A
thread the runtime did not start has no task and no root stack, so the thunk checks a thread-local
flag and exits the process (D4a): ``callback called from a thread the runtime did not start``.

That shuts out the APIs that report work from their own threads: thread pools and job systems
whose completion callback runs on a worker (`void (*done)(void* ctx, int status)`), async I/O and
database libraries with internal worker threads, platform APIs that call back on a queue of their
own.

The runtime is one OS thread: one scheduler, one GC that is not thread-safe, one root stack per
task (premises 1–2). A foreign thread cannot run Sprout code. It can only hand data to the runtime
thread.

## 2. Goals and non-goals

Goals:
- A C function pointer any thread may call, any number of times, the runtime thread included.
- Each call's arguments reach a Sprout function that runs on the runtime thread, in call order for
  each calling thread.
- The program decides where and when those calls run; nothing runs behind its back.
- A call the listener accepts is run, or reported at close; a call it cannot accept is counted, and
  the counts are readable while the listener is open.
- No listener operation deadlocks or aborts on a condition a correct program meets; a drain loop
  can be stopped from outside; a wait has a deadline, honoured as every timed park in Sprout is
  (only once the pump reaches the poller, premise 6).
- The foreign thread's cost is bounded: a short critical section under a mutex the runtime thread
  also takes (it can wait while the runtime thread holds it, never for a Sprout call to run), a copy
  of the arguments into a preallocated slot, at most one `write`. No allocation.

Non-goals (stage 2B):
- A result returned to the foreign thread (L1c). This rules out audio callbacks (PortAudio's
  `PaStreamCallback` returns `int`, fills its output buffer before returning and must not allocate)
  and any other API that needs an answer from the call.
- Running Sprout on the foreign thread (L1b).
- Structs by value as listener parameters (L5b), so WebGPU's callbacks, which all take a
  `WGPUStringView` by value, stay on `c_callback` with `wgpuInstanceProcessEvents`.
- Entry from a signal handler: the thunk takes a mutex, not async-signal-safe (libuv's
  `uv_async_send` is; this is not).

## 3. Premises, checked in the source

1. One OS thread runs every task: `sprout_scheduler_init` sets `sprout_callback_thread_ok` on that
   thread only (`runtime/sprout_scheduler.c`), and no runtime path starts a second Sprout thread.
2. The GC is not thread-safe: `sprout_gc_alloc_block` and the root stack take no lock
   (`runtime/sprout_runtime.c`).
3. A helper thread can wake a parked task through a pipe: `async_resolve` (`runtime/sprout_runtime.c`)
   parks on the read end of a pipe its resolver thread writes one byte to. That path has one writer,
   one byte and a blocking `read`; 2B adds many writers, a pipe that lives across many parks, and a
   non-blocking read end.
4. Poller registration is one-shot and reports readiness that already exists when it is added
   (`sprout_poll_add`: kqueue `EV_ADD|EV_ONESHOT`, epoll `EPOLL_CTL_ADD`/`MOD`, `runtime/sprout_poll.c`),
   and the poller keeps one token per descriptor: a second waiter on one descriptor replaces the first.
5. `scheduler_park_on_fd` parks on a descriptor a handle owns and a force-drop does not close it;
   `scheduler_park_on_fd_timeout` returns 0 when its deadline wins and resumes the task instead of
   dropping it, "the only one that composes with linearity here" (`runtime/sprout_scheduler.c`).
6. The pump polls only when no task is runnable (`pump_loop`; open BACKLOG P2 "The pump only polls
   when the ready queue is empty"). A task that parks lets the others run and, once none is
   runnable, the poller.
7. `with_timeout` force-drops a body parked on I/O and fails the process if the body is blocked in a
   nested `with_scope` or `task_await` (`runtime/sprout_scheduler.c`, "cannot time out a body
   blocked in a nested scope/await"). It is not a safe way to bound a wait whose body runs user code.
8. Linear types are enforced: a value of a `linear` type is consumed exactly once (spec §5.8). A
   spawned task's closure is `once` and cannot capture a borrowed value (spec §5.8 captures). No
   linear value lives in a top-level `let`. Leak-freedom holds absent cancellation (spec,
   "Leak-freedom holds absent scope cancellation").
9. A stage-1 callback already has the signature rules (spec §Externs "C callbacks",
   `c_layout.classify`) and the thunk builder (`translate_callback_call`, `IRCFnPtr`). Inside a
   stage-1 callback `sprout_callback_depth` is non-zero and a parking entry traps
   (`sprout_no_park_check`, `runtime/sprout_scheduler.h`).
10. The runtime forks only to `exec` and makes its pipes with `sprout_cloexec_pipe`.
11. Windows has no pipe a readiness poller can watch; `async_resolve`'s comment and
    `docs/windows-port-v0.md` name the loopback socket pair that replaces one.

## 4. Prior art (primary sources)

Checked 2026-12-27. Two families:

| System | Foreign-thread call | Result to caller | Where the body runs | Close | Full queue |
|---|---|---|---|---|---|
| Node-API thread-safe function | queued | none | main thread, `call_js_cb`, ≤ 1000 per dispatch | refcount; after abort a caller gets `napi_closing` and must not use the function again; items left at finalize go to `call_js_cb` with a null env so their data can be freed | `max_queue_size` (0 = none); blocking waits, nonblocking `napi_queue_full` |
| Dart `NativeCallable.listener` | queued (SendPort) | none, `void` only | owning isolate, later | `close()`, safe inside the callback; a call after close is UB; keeps the isolate alive | not documented |
| Dart `NativeCallable.isolateLocal` | process abort | sync | owner thread | — | — |
| libuv `uv_async_send` | wake only, no payload; async-signal-safe | none | loop thread | `uv_close`; ref/unref | coalesces: 5 sends may be 1 callback |
| GHC `hs_try_putmvar` | async put | none | an MVar put, later | frees its StablePtr | full MVar: no effect |
| Java FFM upcall | thread attached (source only) | sync | calling thread | arena frees the stub | — |
| Go cgo export | extra M borrowed (source only) | sync | calling thread | lives forever | — |
| GHC `-threaded` export | allowed after `hs_init` | sync | calling thread | `freeHaskellFunPtr` | — |
| OCaml | after `caml_c_thread_register` | sync, domain lock | calling thread | unregister before exit | — |
| Python | `PyGILState_Ensure` | sync, the GIL | calling thread | hangs during finalization | — |

Every system that runs the body on the foreign thread has a runtime built to be entered by several
threads: a GIL, a domain lock, capabilities, or a multi-threaded GC. Sprout has none (premises 1–2).
Every system that queues to the owner gives the caller no result. Divergences that matter here: only
Node bounds the queue and caps a dispatch (to prevent "event loop starvation"); neither Node nor
Dart defines a call after close; Node hands items left at close to the callback rather than
dropping them.

Sources: Node-API, https://nodejs.org/api/n-api.html#asynchronous-thread-safe-function-calls and
`src/node_api.cc` (`ThreadSafeFunction::Push`, `Finalize`, `EmptyQueue`, `kMaxIterationCount`);
Dart, https://api.dart.dev/dart-ffi/NativeCallable-class.html and its `listener`, `isolateLocal`,
`keepIsolateAlive` and `close` pages; libuv, https://docs.libuv.org/en/v1.x/async.html; GHC,
https://downloads.haskell.org/ghc/latest/docs/users_guide/exts/ffi.html; Java,
https://docs.oracle.com/en/java/javase/22/docs/api/java.base/java/lang/foreign/Linker.html and
hotspot `prims/upcallLinker.cpp` ("When an upcall is invoked from a thread that is not attached to
the VM, we need to attach it"); Go, https://pkg.go.dev/cmd/cgo and `runtime/proc.go` (`needm`);
OCaml, https://ocaml.org/manual/latest/intfc.html §12; Python,
https://docs.python.org/3/c-api/threads.html; PortAudio,
https://www.portaudio.com/docs/v19-doxydocs/portaudio_8h.html.

## 5. Design decisions

### L1. Execution model (decided first: it fixes the rest)

- **L1a. Queue to the runtime thread (recommended).** The thunk copies its arguments into a queue
  slot and returns `void` at once; the runtime thread runs `f` per queued call later (L2). Node's,
  Dart's and libuv's model; the pipe hand-off of `async_resolve` (premise 3).
- **L1b. Attach the foreign thread.** Run `f` on the calling thread under a global runtime lock.
  Every GC entry, the scheduler and the poller made lockable, and a task and root stack per foreign
  thread: a rewrite of the runtime for one feature, and the runtime thread stalls at each call.
- **L1c. Queue and wait.** As L1a, but the foreign thread blocks until `f` has run and returned a
  result. Deadlocks when the runtime thread is inside the C call that waits for the foreign thread
  (`join`, `flush`, `stop` of a pool); no queue-family system offers it.

### L2. Who runs the queued calls

- **L2a. The program runs them, in its own task (recommended).** Two entries run calls, each at most
  the calls queued when it starts (a bound, as Node's 1000 per dispatch, so a steady producer cannot
  keep one entry running forever):
  - `c_listener_poll(l)` runs them without parking and returns how many ran. For a loop that owns the
    thread, a frame loop, which may never reach the poller (premise 6).
  - `c_listener_wait(l, ms)` runs the calls already queued, if any, without parking; with none, it
    parks on the listener's pipe through the poller with a deadline (`scheduler_park_on_fd_timeout`,
    premise 5) and then runs the calls queued at wake. It returns `WaitRan n`, `WaitTimedOut` or
    `WaitStopped` (L3). The deadline bounds the park only, never `f`, so it needs no `with_timeout`
    (premise 7). Like every timed park, the park returns only once the pump reaches the poller: while
    another task loops on `task_yield`, a parked `wait` is not woken and its deadline does not fire
    (premise 6, BACKLOG P2). `poll`, which never parks, is the entry that works in such a loop.
  `f` runs inside these entries, on the caller's task. Outside a `c_callback` it may park. Inside
  one (a C event loop calling a Sprout tick that polls) it runs at callback depth and a park traps
  (premise 9); the spec says so. A background drain is a loop the program writes, with the listener
  moved into the task; it ends when `wait` returns `WaitStopped` (§6).
- **L2b. A hidden drain task per listener, in a scope.** Rejected after review: its behaviour under
  `scope_cancel` and `with_timeout` depends on where the task is at that moment (parked on the pipe,
  parked inside `f`, or runnable); the program cannot fall back to a non-parking `poll` when a task
  loops on `task_yield` (premise 6); a close that waits for it deadlocks when `f` waits on the closer; a lost listener hangs the scope's
  join with no deadlock message.
- **L2c. Calls arrive on a channel.** The C signature then has no Sprout function to come from, and
  a channel's element must still be built on the runtime thread by some step. A program that wants a
  channel gets one from L2a: `f` sends to a channel it reaches through a value handle.

### L3. Stopping and closing

- **L3a. Stop, drain, close (recommended).** Three steps, Node's order (finish the queue, then free):
  - `c_listener_stopper(l: borrowing CListener) -> CListenerStop` gives a plain, copyable token.
    `c_listener_stop(t)`, from any task, marks the listener stopped under its mutex, so every later
    post counts as late, and wakes a waiter. A stale token (its listener already closed: close bumps
    the generation as open does) does nothing, so it cannot write to a closed or reused pipe.
  - After the stop, `wait` and `poll` still run the calls queued before it. `wait` returns
    `WaitStopped` once the queue is empty and the listener is stopped.
  - `c_listener_close(l: CListener) -> CListenerClosed !{IO}` consumes the listener. It stops it if
    no one did, bumps the generation, frees the ring, closes the pipe and returns `(dropped, refused,
    late)`: calls still queued at close and not run, calls refused for a full queue while open, and
    calls that arrived after this listener was stopped. It never
    parks and runs no user code. After stop, drain and close, `dropped` is 0.
  A forked drain is stopped from outside with the token, which is why the token is not linear; the
  drain task ends and closes its listener itself.
- **L3b. Close runs the remaining calls.** Close would run user code and could park. Stop-then-drain
  gives the same result with the user code in the program's own loop.
- **L3c. Close discards, with no stop.** A post between the last poll and the close is dropped (a
  callback that must free its argument then leaks it). Kept only as the fallback inside close for a
  program that skips the stop.
- **L3d. A call after close aborts.** A late call is a race a correct program meets. Rejected by
  "no new process abort".

### L4. How the thunk finds its listener

A C function pointer carries no closure: the thunk is a static function per `f` (premise 9).

- **L4a. One state block per function, never freed (recommended).** The compiler emits per listener
  function `@"__sprout_listener.<f>" = linkonce_odr global ptr null` (one slot across linked
  modules, as the c-handle key globals are; not `constant`) and the thunk `@"<f>$listen"`, also
  `linkonce_odr`, so every module gets one address. The first `c_listener` of `f` allocates the state block and publishes it
  with a release store; later opens reuse it; it is never freed, so a foreign thread that loaded the
  pointer can never touch freed memory. A second open while one is open is `Err(ListenerBusy)`. Each
  open and each close bumps the block's generation, which `CListenerStop` tokens carry, so a stale
  token does nothing.
  Limits, which the spec states: one open listener per function, so a binding cannot serve two
  pools with one `on_done` at once; and a call made for listener N that arrives after N closed and
  N+1 of the same function opened runs under N+1. A program that reopens gives each round its own
  value handle as userdata and frees it at close; such a late call then gets `Err(Stale)` from
  `c_handle_get`. A callback with no userdata cannot detect it. A `CListener` lost to a cancelled task
  (premise 8) leaves `f` busy for the rest of the process.
- **L4d. Routed by a userdata parameter.** The listener function declares which `Ptr` parameter is
  its route (a parameter of type `Ptr Const CListenerRoute`); `c_listener_route(l)` gives the value to
  pass as that userdata, an index and generation into a never-freed runtime table. Many open
  listeners per function and exact late detection, with no handle needed. Costs a new type, a check
  that the parameter exists, and a table lookup per post; useless for an API with no userdata. Can be
  added after L4a without changing L4a programs.
- **L4b. Refcounted state per listener.** Still needs L4d's route to find the block; L4d without the
  refcount is simpler.
- **L4c. Closure thunks.** A thunk per closure rather than per function. Stage 2C
  (`docs/c-closures-v0.md`, landed) gives runtime-thread closures one declared slot and thunk each, with
  no executable memory written; a listener over such a slot is not designed.

### L5. Parameter types

- **L5a. Scalars and pointers (recommended).** Each parameter is one word: the stage-1 integer,
  `Double`, `F32` and `Ptr` positions. A pointer is copied as an address; what it points to is the C
  side's to keep valid until `f` has run (Dart: "must be valid until the call completes"). A
  `const char* msg` the library frees on return is dangling by then; the spec says so. State goes
  through a value handle in a pointer parameter.
- **L5b. Structs by value.** The slot copies the struct's bytes. A copied view (`WGPUStringView`)
  still points at bytes the library frees on return, so the copy promises a safety it does not give.
- **L5c. Copy a view's bytes.** For a parameter of a declared view type (pointer and length), the
  thunk copies the pointed-to bytes. Serves the WebGPU messages, at the cost of a "this struct is a
  view" annotation and variable-size slots. A later stage if a library needs it.

### L6. Queue storage and bound

- **L6a. A ring of `capacity` slots, allocated at open; a full ring refuses and counts
  (recommended).** `c_listener(f, capacity)` allocates `capacity × max(n, 1)` words once, the size
  computed with an overflow check: a `capacity` whose ring would not fit in a `size_t` (or exceeds
  2^32 slots) is `Err(ListenerCapacity n)`, never a short allocation. A post copies into
  the next slot or, when the ring is full, counts a refusal. No allocation on the foreign thread, no
  allocation failure to handle there, one free at close. Memory is fixed up front: `capacity` 1024
  with 3 parameters is 24 KiB.
- **L6b. A `malloc`'d node per call, bounded by a count.** Memory only for queued calls, but an
  allocation on the foreign thread, a failure arm, and a free per call; on Linux with the default
  overcommit a `malloc` failure is rare, so the count is the real bound anyway.
- **L6c. Unbounded.** Node's default and Dart's. A consumer slower than the producer grows memory
  until the kernel kills the process, with nothing counted.
- **L6d. Bounded, the foreign thread blocks when full.** Node's blocking mode. A runtime-thread call
  on a full queue would block the thread that must drain it, and the foreign thread's wait becomes as
  long as the program's slowest drain, not one critical section.

### 5.7 Design invariants

- *No silent drop of a linear value.* `CListener` is linear; `c_listener_close` consumes it. `f`
  has the stage-1 rules, which reject `linear` and `once` parameters. Cancellation follows premise 8.
- *Failure is a value the caller sees.* `c_listener` returns a `Result`; `wait` returns
  `WaitTimedOut` and `WaitStopped` as values; refused and late calls are readable while open
  (`c_listener_refused`, `c_listener_late`) and with the dropped count at close; calls to a function
  with no open listener are counted process-wide (`c_listener_unheard`). C gets `void`.
- *No new process abort for a condition a program can meet in normal use.* A late call, a full
  ring and a busy function are values or counts. Close never parks; `wait`'s deadline never drops a
  task. D4a stays for a `c_callback` pointer called from a foreign thread, a program error; its
  message gains a hint to use `c_listener`.
- *Explicit over implicit; one mechanism per job.* `c_callback` for calls on the runtime thread
  inside a foreign call; `c_listener` for calls from anywhere, run where the program runs them.
- *Typical workloads.* Completion callbacks of thread pools, job systems and async libraries (one
  call per job, scalars and a userdata pointer). Not audio, not struct-view callbacks (non-goals).
- *Performance is measured.* §8: post cost on the foreign thread, latency to `f`, the cost of
  parking per `wait` batch. Measured (`bench/results-2026-12-27-listener.md`, Apple M3 Pro): a post
  is 5.6 ns; post to `f` is p50 15 us and p99 136 us with the runtime thread idle in `wait`, p50 27 us
  and p99 75 us with it busy in 50 us slices and polling; a `wait` loop ran 17.5 x 10^6 calls/s
  against 10.7 x 10^6 for a `poll` loop, in bursts of 100.
- *Cited premises.* The prior-art rows are facts about those systems; none is relied on as a theorem.

## 6. Semantics (with L1a, L2a, L3a, L4a, L5a, L6a)

```sprout
module main

import stdlib.foreign (Ptr, Const, CHandle, CListener, CListenerClosed, CWait, c_listener,
                       c_listener_fn, c_listener_wait, c_listener_close, c_handle_new, c_handle_get,
                       c_handle_free)

# A C pool runs `job` on a worker and calls `done(job, ctx)` from that worker when it finishes.
extern fn pool_submit(job: Int, done: Ptr Const Unit, ctx: Ptr Const (CHandle Int)) -> Unit !{IO}

fn done(job: Int, ctx: Ptr Const (CHandle Int)) -> Unit !{IO} =
  match c_handle_get(ctx) with
  | Ok base -> print(`job ${job} done, base ${base}`)
  | Err _ -> print(`late call for job ${job}`)

# Run calls until `left` have been seen, waiting at most 1 s at a time.
fn drain(l: borrowing CListener, left: Int) -> Unit !{IO} =
  if left <= 0 then ()
  else match c_listener_wait(l, 1000) with
       | WaitRan n -> drain(l, left - n)
       | WaitTimedOut -> print(`still waiting for ${left}`)
       | WaitStopped -> ()

fn main() -> Unit !{IO} =
  do
    let Ok l = c_listener(done, 1024) else Err _ -> print("cannot listen on done")
    let ctx = c_handle_new(100)
    pool_submit(1, c_listener_fn(l), ctx)
    pool_submit(2, c_listener_fn(l), ctx)
    drain(l, 2)
    let closed = c_listener_close(l)
    let freed = c_handle_free(ctx)       # after the close: no call can run `done` any more
    print(`dropped ${closed.dropped}, refused ${closed.refused}, late ${closed.late}`)
```

A forked drain stops from outside: the owner keeps `let stop = c_listener_stopper(l)`, moves `l`
into `task_spawn(s, \_ -> drain_until_stopped(l))`, whose loop closes `l` when `wait` returns
`WaitStopped`, and calls `c_listener_stop(stop)` when the pool has shut down.

- `c_listener(f, capacity) -> Result CListenerError CListener !{IO}`: `f` as for `c_callback`
  (`docs/c-callbacks-v0.md` §6.1), plus result `Unit` and every parameter a scalar or `Ptr` (L5a). Not
  a value. Errors: ``c_listener `f`: the result must be `Unit`; C gets nothing back from a
  listener``, ``c_listener `f`: parameter `v` is a struct by value; a listener takes scalars and
  pointers``. `capacity < 1` is `Err(ListenerCapacity n)`; a failed allocation or pipe is
  `Err(ListenerResources)`.
- `c_listener_fn(l: borrowing CListener) -> Ptr Const Unit`: the thunk's address, the same for every
  listener of `f`.
- **The pipe invariant**, kept under the mutex: the pipe holds one byte exactly when the ring is
  non-empty or the listener is stopped. A post that makes the ring non-empty writes the byte; a take
  that empties it reads it back unless the listener is stopped; a stop writes it if absent. So
  `EAGAIN` on the write cannot occur, a waiter is always woken when there is work, and a `wait` that
  parks with work queued returns at the next poll.
- **The thunk**, on any thread: no GC call, no root push, no thread check, no allocation. It converts
  its arguments to words in a stack array and calls `sprout_listener_post(&slot, words)`. That loads
  the state (acquire); a null state adds 1 to the process-wide `_Atomic` unheard count. Otherwise,
  under the mutex: closed adds 1 to the unheard count; stopped adds 1 to the listener's `late`; a full
  ring adds 1 to its `refused`; else it copies the words into the next slot and keeps the pipe
  invariant. The write and close's `close(2)` are under
  the same mutex, so no write reaches a closed or reused descriptor.
- **`c_listener_poll(l: borrowing CListener) -> Int !{IO}`:** reads the queued count `k` under the
  mutex, then k times: under the mutex take the oldest slot's words into a stack buffer of the
  dispatch (keeping the pipe invariant), release it, call `f`. Calls queued while `f` runs wait for
  the next entry. `f` may post to its own listener; it may not reach `l` itself (it is borrowed by
  the caller, and a top-level `f` captures nothing).
- **`c_listener_wait(l: borrowing CListener, ms: Int) -> CWait !{IO}`:** in order: run as `poll`
  does; if that ran `n > 0` calls, return `WaitRan n`. Else, if the listener is stopped, return
  `WaitStopped`. Else, if `ms <= 0`, return `WaitTimedOut` without parking. Else park on the read end
  with `scheduler_park_on_fd_timeout(fd, READ, ms)` without holding the mutex (a post after the check
  leaves a byte that registration sees, premise 4); then, whether the fd or the timer won (or the
  timer could not be armed), run as `poll` does and return `WaitRan n` for `n > 0`, `WaitStopped` if
  stopped, else `WaitTimedOut`. A timeout therefore never leaves queued calls unrun. A parking entry
  (`sprout_no_park_check`, spec §3 list): it traps inside a `c_callback`. The listener comes first,
  not last, as in `stdlib.net`'s `read_avail_timeout(conn, timeout_ms)`: the borrowed linear
  resource leads.
- **One waiter per listener.** Only the task holding or borrowing the linear `CListener` can call
  `poll` or `wait`, and a borrowed value cannot reach a second task (premise 8), so at most one task
  waits on the pipe (premise 4's one token per descriptor).
- **Cancellation.** A task dropped while parked in `wait` holds no slot; one dropped while `f` runs
  has already taken its slot, so nothing is lost but the call being run. A dropped task holding the
  `CListener` loses it (premise 8): the program should not cancel a drain; it stops it.
- **Counts.** Per listener, reset at open: `refused` (ring full) and `late` (posted after stop),
  read while open with `c_listener_refused(l)` and `c_listener_late(l)` (both `borrowing`), and
  returned by close in `CListenerClosed (..) = (dropped: Int, refused: Int, late: Int)`.
  Process-wide: `c_listener_unheard() -> Int !{IO}`, posts to a function with no open listener
  (never opened, or closed), an `_Atomic` counter.
- **Order.** FIFO per listener, so each calling thread's calls run in its order. No order across two
  listener functions.
- **Exit.** At process exit queued calls are not run; state blocks are reclaimed with the process. A
  foreign thread mid-post at exit is the C library's to stop first, as for any C API.

## 7. Implementation overview

- **stdlib/foreign.sprout:** `type linear CListener` (state address, generation, thunk address,
  dispatch closure), `CListenerStop` (state address, generation), `CListenerError (..) =
  ListenerBusy | ListenerCapacity Int | ListenerResources`, `CWait (..) = WaitRan Int |
  WaitTimedOut | WaitStopped` (prefixed: `stdlib.task.TaskStatus` exports a `TimedOut`, and two
  imported constructors of one name are an error), `CListenerClosed (..)`, and `c_listener`
  (intrinsic), `c_listener_fn`, `c_listener_poll`, `c_listener_wait`, `c_listener_stopper`,
  `c_listener_stop`, `c_listener_refused`, `c_listener_late`, `c_listener_unheard`,
  `c_listener_close`. `poll` and `wait` are Sprout loops calling the dispatch.
- **Compiler:** `translate_listener_call` beside `translate_callback_call`: the checks of §6; the slot
  global (`linkonce_odr`); the outer thunk (text only: a scalar `c_callback` thunk without the TLS
  check and depth counter, ending in `sprout_listener_post`); and a dispatch per `f`, a lifted
  function `Int -> Bool !{IO}` that allocas the words, calls `sprout_listener_take(state, words)`,
  and when it got a call converts the words as an extern result is converted and calls `f`. The
  `CListener` holds the dispatch as an ordinary function value.
- **Runtime (eight builtins, approved):** `sprout_listener_open(slot, nwords, capacity)`,
  `sprout_listener_post(slot, words)` (any thread), `sprout_listener_queued(state)`,
  `sprout_listener_take(state, words)` (runtime thread, non-parking), `sprout_listener_park(state,
  ms)`, `sprout_listener_stop(state, generation)`, `sprout_listener_count(state, which)` (refused,
  late, stopped, or with a null state the process-wide unheard count), `sprout_listener_close(state,
  generation, out3)`. Return encodings, which stage 2 lowers against (declared in
  `runtime/sprout_scheduler.h`):
  - `open` returns the new generation (>= 1), or a negative code: `-1` `ListenerBusy`, `-2`
    `ListenerCapacity` (`capacity` < 1 or > 2^32, a negative `nwords`, or a ring size that overflows
    `size_t`), `-3` `ListenerResources` (the ring, the state block or the pipe). It publishes the
    state block in `*slot`, so the compiled code reads the state from the slot it already owns.
  - `take` returns 1 and fills `words`, or 0. `park` returns the timed park's 1 (the pipe was
    readable) or 0 (the deadline won, or it could not be armed). `stop` returns 1 if it stopped the
    listener, 0 for a stale token, a closed listener or one already stopped.
  - `count`'s `which`: 0 refused, 1 late, 2 process-wide unheard (state may be null), 3 stopped
    (`wait` needs it: "is it stopped"); another value is -1.
  - `close` fills `out3` with `{dropped, refused, late}` and returns 1, or zeroes it and returns 0
    for a stale generation. `generation` is a 64-bit word in each, as `Int` is.
  The state block: mutex, ring, head and count, the pipe (`sprout_cloexec_pipe`, both ends
  non-blocking), generation, `open`, `stopped`, `refused`, `late`. `open` checks the ring size for
  overflow and allocates `max(nwords, 1)` words per slot, so a listener with no parameters works. Compiled code declares
  neither `malloc` nor `free` (a user's own `extern fn malloc` would conflict).
- **Windows:** a loopback socket pair per open listener in place of the pipe (premise 11) and an
  `SRWLOCK` in place of the mutex; unverified until the runtime links there.
- **D4a's message** gains ``; a callback C calls from its own threads needs `c_listener` ``. The
  spec quotes it and tests pin it: both change.

## 8. Tests and gates

- C runtime test, no tasks, so TSan applies: threads post, main takes. 8 threads x 10^5 posts to one
  listener; every call taken once, per-thread order; ring-full refusals counted; stop and close while
  threads post; late and unheard calls counted; two listener functions and a never-opened one posting
  at once (the shared unheard counter); a stop token after close (no write); a capacity whose ring
  overflows `size_t`; a listener with no parameters; the pipe invariant after each step. Run plain,
  under ASan (`c-runtime-test-asan`) and under a new `c-runtime-test-tsan` recipe
  (`SPROUT_C_RUNTIME_SAN_FLAGS=-fsanitize=thread`, this test only), added to `just dod` and CI.
- e2e `tests/extern_abi/listener_pool.{spr,c,out}`: a C pool of 4 threads, 10^4 jobs, drained with
  `wait` and with `poll`; at -O0, -O2 and under GC stress.
- Behaviour: a call from the runtime thread inside a foreign call; a post in the window between
  `wait`'s check and its park; `WaitTimedOut`, `ms <= 0`, and a timeout with calls queued; stop from
  another task ending a forked drain; `f`
  posting to its own listener during `poll`; `ListenerBusy`; `ListenerCapacity`; reopen with a late
  call (the stale handle path); a stale stop token; a steady producer with a drain loop while a
  timer task still fires (no starvation); `poll` inside a `c_callback` with an `f` that parks (traps);
  `wait` inside a `c_callback` (traps); `proc_run` while threads post (premise 10).
- Type errors: non-`Unit` result, struct parameter, `c_listener` as a value, a `CListener` not
  closed, `task_spawn` capturing a borrowed `CListener`, `c_handle_new` of a `CListener`; the
  remaining `c_callback` signature errors under `c_listener`.
- A user's own type named `CListener` in another module still compiles.
- Measurements, `bench/results-2026-12-27-listener.md` (`bench/c_listener/bench.sh`): post cost on a
  foreign thread (median ns), latency from post to `f` with an idle and a busy runtime thread (p50,
  p99), and calls per second through a `wait` loop against a `poll` loop. Numbers in §5.
- Stage 2 only (`check-approved-builtins` fails on a name no `extern fn` or `declare` uses, so the
  entries cannot land with the runtime alone): the eight `APPROVED_BUILTINS` entries; a smoke shape
  `18_c_listener.spr` added to the header-IR inputs of the `check-approved-builtins` recipe, as
  `16_c_callback.spr` and `17_c_handle.spr` are, and to `extern-abi-check --require`; a golden IR
  snapshot. Both stages: `just linux-smoke` (epoll against kqueue).
- `CWait` imported beside `stdlib.task.TaskStatus` compiles.

## 9. Stages

1. ~~Runtime: state block, ring, post, take, park, stop, close; the C runtime test (one PR).~~
   Landed in the runtime change that added the listener queues (`sprout_listener_*` in
   `runtime/sprout_scheduler.c`). Deviations: `sprout_cloexec_pipe` (was `cloexec_pipe`) lost its
   `static` so `sprout_scheduler.c` can make the pipe with it (the `cloexec-gate` allows no raw
   `pipe`); `count` gained `which` 3 (stopped); `sprout_listener_park` returns 0 without parking on a
   closed listener or for `ms <= 0`; on Windows `open` returns the Resources code until the loopback
   pair lands. `just c-runtime-test-tsan` runs the post-from-threads test under ThreadSanitizer
   (`tests/c_runtime/listeners.c`, `queue` mode; the `park` mode runs in the plain and ASan runs).
2. ~~Compiler and stdlib: the intrinsic, thunk, dispatch, poll, wait, stop, e2e, type errors, docs.~~
   Landed. Deviations from §7:
   - **The thunk converts the words fully.** `§7` had the dispatch convert each word "as an extern
     result is converted". The thunk does it (`callback_param_convs`, the same conversion a
     `c_callback` thunk makes), so the stack array holds Sprout `i64`s and the dispatch only loads
     them and calls `f`. One conversion routine, and no C class in the dispatch.
   - **Three of the eight builtins are compiler-declared, five are private externs.** `open`, `post`
     and `take` are `declare`s the module writes itself (`listener_runtime_text`; a user `extern fn`
     of one of the names is `extern_header_conflict`); `queued`, `park`, `stop`, `count` and `close`
     are `extern fn`s in `stdlib/foreign.sprout`, not exported.
   - **`wait` always calls `sprout_listener_park(st, 0)` first.** `park` runs
     `sprout_no_park_check("c_listener_wait")` before its `ms <= 0` shortcut, so the call is the entry
     check: `wait` traps in a callback whatever `ms` is and whether or not a call is queued, as a
     parking entry must (D3a), instead of only when it would have parked.
   - **`close` reads its counts through a `Buffer`.** `out3` is a 24-byte `buffer_alloc` lent with
     `unsafe_with_ptr` and read with `unsafe_peek_i64`: no runtime change was needed.
   - **`IRListenerAddr`** is the one new IR op: the address of a function's slot global or of its
     thunk. Lowering writes the slot, the thunk and the three declares the first time a module meets
     the function. The dispatch is an ordinary lifted function (`__sprout_listen$<f>`), memoised in
     `eta_wrappers_ref` under `ls$<f>`, and `CListener` holds it as a static closure.
   - Measurements: `bench/results-2026-12-27-listener.md`.

## 10. Compatibility and docs

New exports of `stdlib.foreign` (`CListener`, `CListenerStop`, `CListenerError`, `CWait`,
`CListenerClosed`, the `c_listener*` functions), with the module's `c_` prefix and clear of
`stdlib.net`'s `TcpListener` and `close_listener`; nothing existing changes except the D4a message
text. On landing: spec §Externs "C listeners", the parking-entry list and the cancellation note
(§5.8) with the drain rule; stdlib-reference; README §Limits; `docs/c-callbacks-v0.md` premise 5
amended (foreign threads post to a listener; they still never run Sprout) and §11 item 5 (2B)
struck; the comments that list the runtime's non-socket parks and cross-thread wakes (the Windows
comment in `runtime/sprout_poll.c`, `async_resolve`'s "two places" comment) and
`docs/windows-port-v0.md`'s list of pipes to replace; compiler-internals (no new root source: slots are not GC memory);
gates.md; the BACKLOG entry removed.
