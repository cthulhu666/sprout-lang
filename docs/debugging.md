# Debugging Tools

Tools and protocols to reach for **when something is broken** in the Sprout compiler or bootstrap pipeline. For invariants to know before editing codegen, see [compiler-internals.md](compiler-internals.md). For the stage pipeline and trust chain, see [bootstrap-chain.md](bootstrap-chain.md).

## Diagnostic Phases (`--phase` CLI option)

| Phase | What it does |
|---|---|
| `scan-info <stdlib> <file>` | Calls `bundler.scan_source_info` and prints `module:`, `export:`, `ctor:` lines. Diagnoses module-name extraction bugs without running the full bundler pipeline. |
| `dump-qualify <stdlib> <file>` | Runs full collection + qualify and prints original→qualified name mapping per module, plus `ctx: EMPTY` or `ctx: populated` for each. A `ctx: EMPTY` line means `build_resolve_ctx` failed to find the module's path in `all_symbols` — all names stay unqualified, triggering the `[assert]` error. |
| `bundle <stdlib> <file>` | Runs the full bundle phase and prints qualified decl names. Gold standard for detecting qualify-stage regressions; `just bundle-smoke` runs it on three corpus files and rejects empty output and dot-prefixed qualified names. |
| `check <stdlib> <file>` | Bundles and type-checks, then prints `OK` and the typed names. Stops before lowering. |
| `lower <stdlib> <file>` | As `check`, after typeclass dictionary-passing lowering. |
| `recheck <stdlib> <file>` | As `lower`, after re-type-checking the lowered AST so typed nodes carry resolved types. |
| `ir-typed <stdlib> <file>` | What `--emit-ir` runs: LLVM IR on stdout, with no `=== <file> ===` header. |
| `cse-census`, `cse-keys` | Counts of shareable repeated pure calls; see [below](#where-is-a-program-repeating-itself---phase-cse-census---phase-cse-keys). |
| `spec-census`, `spec-keys` | How many calls specialising constrained functions would copy, and what the copies add; see [below](#what-would-specialisation-copy---phase-spec-census---phase-spec-keys). |
| `fn-census`, `fn-keys` | Which calls passing a function would get a copy per function argument, and which rule declines each of the rest; see [below](#what-would-a-copy-per-function-argument-reach---phase-fn-census---phase-fn-keys). |
| `effects <stdlib> <file>` | Prints one line per declaration — declared effect vs the effect its body was inferred to perform — plus a summary. Reports, never rejects — deliberately. Since 2026-08-16 an ordinary compile DOES enforce spec §7 rules 8 and 9 (`checker.enforce_effects`); this phase calls the un-enforcing entry point directly so the census instrument survives enforcement, which matters most while migrating a codebase against it. Read the count as a **lower bound**; nothing writes an inferred effect back to the env, so a mis-declared callee is flagged but its callers are not until it is annotated. Calibrated by `just effect-report-smoke` against `tests/effects/canaries.spr`; see `docs/effect-enforcement-v0.md`. |
| `bind-census <stdlib> <file>` | The `try` migration's worklist (docs/try-propagate-v0.md §8 step 1a). One tab-separated line per site in the **entry file only**, sorted by position: `bind path:l:c <plain\|Maybe\|Result> rhs=<pure\|effectful\|unknown> pat=<shape> try=<no\|head\|chain>` for every `<-`; `discard path:l:c <Maybe\|Result>` for a fallible non-final `do` statement; `let path:l:c <do-let\|let-in\|top-level> <family> rhs=… pat=… try=<yes\|no>` for a `let` that is not pure or that discards a failure (`let _ = e`). `pat` is `name`, `wildcard`, `unit`, `tuple`, `destructure` or `destructure-else`. A `where` binding reports as `let-in`. Positions: `bind` and pattern `let`s at the statement start; `discard` and a plain `do`-`let` at the expression's own position, which is inside the statement but not its start (a call's is its `(`). Reports, never rejects. Calibrated by `just bind-census-smoke` against `tests/bind_census/canaries.spr` and `collide.spr` (an imported instance of the same class at the same offset must not leak into the entry's list). |

An unrecognised phase is an error, reported once before any file is read, and the
run exits 1 even with no files. A typo cannot run something else and look like it
worked.

**Troubleshooting `BundleErr("[assert] qualify_decl: FnDecl starts with '.'...")`:**
1. Run `--phase scan-info` to confirm `scan_source_info` returns a valid non-empty module name.
2. If the name looks correct, run `--phase dump-qualify` to find which module has `ctx: EMPTY`.

## Typeclass dictionary dispatch (`SPROUT_TRACE_DISPATCH`)

**Reach for this when a program SIGSEGVs or corrupts inside typeclass-generic
code** (a `where Ord k` / `Eq a` function, `to_string`, `++`/`mconcat`) — the
symptom of a *mis-resolved dictionary*: the wrong instance is threaded for a
constraint, so a value is dereferenced through the wrong type's dict. Dispatch is
unenforced, so this is a runtime crash, not a type error (see
[retro-dict-dispatch-soundness-2026-07-13.md](retro-dict-dispatch-soundness-2026-07-13.md)).

Set the env var and recompile; the compiler prints one line per constrained call
site to **stderr** (compile-time, not the program's output). Zero cost when unset.

```
SPROUT_TRACE_DISPATCH=1 ./build/compile_driver_bin_stage1 --emit-ir stdlib prog.spr >/dev/null
```

```
[dispatch] callee=vec_sort_by class=Ord var=$t680 $t677->Tuple2 $t680->Int path=precise-just -> Ord Int
```

Read it as: constraint `Ord` on var `$t680` (which resolved to `Int`) picked the
`Ord Int` dict via the `precise-just` branch. The `<var>-><resolved>` map shows
each constraint var's concrete type — an element-vs-key mismatch (e.g. the dict
head is `Ord Tuple2` while the key var resolved to `Int`) is the smoking gun.
A path tag ending in `(guess)` marks the order-dependent heuristic that is left
(`first_concrete_arg`) — a `(guess)` on a constraint that should have resolved
precisely is the soundness-hole signature.
The trace covers the parametric (`C k`) constraint arm of `inject_constrained_fn_dicts`.

**No loud net.** The order-dependent `scan_prog_to_fresh_for_instance` guess was deleted
(commit `3be38a18f`) after a corpus sweep found it dead, along with the hard error and the
`SPROUT_DISPATCH_STRICT_OFF` escape hatch that went with it. A path tag of
`first_concrete_arg(guess)` is the one heuristic left, the legitimate concrete-constructor case.

**A runtime panic `dispatched through an unresolved typeclass dictionary for
ToString__ (line 24, column 42)`** names the dictionary's key and the call site that
left it unresolved. The key is the class, then the head (`_` is a head nobody
resolved, and a head can be module-qualified), and sometimes then the method
a found dictionary lacks: `Two_$entry.Box_two` is class `Two`, head `$entry.Box`,
method `two`. Either way it is a compiler bug: a dictionary the compiler judged never
used was used, or a dictionary lacked a method. An instance missing a method is
rejected at the instance (spec §8.5), so the second form means something else built
an incomplete dictionary.

**Automated guard.** The dict-passing verifier (`verify_dispatch.sprout`, run in
the check phase, `compiler.sprout`) turns this class of bug into a **compile
error**: it re-derives each constraint var's type from the callee's SOURCE
signature (its written params + `where`-clause, matched against the concrete arg
types — independent of the resolver) and rejects a call whose injected dictionary
head disagrees. Default-fatal; **escape hatches:**

- `SPROUT_VERIFY_DISPATCH_OFF=1` — downgrade a finding to a warning (for an
  uncovered false positive in the wild; please file it).
- `SPROUT_VERIFY_DISPATCH_STATS=1` — print `verified=N skipped=M mismatched=K`
  per compile. `verified` counts checked calls; `skipped` are the legitimately
  unverifiable ones (polymorphic/forwarded dict, no source signature, callee not
  a plain name). A resolver bug shows up as `mismatched>0` with a located error.

**Scope (phase 1 + phase 2a)** — it catches mis-resolution where a constraint
variable is fixed to a concrete type by either **the call's value arguments**
(phase 1 — e.g. #176's projected key `k = Int`) **or the call-site return type**
(phase 2a — `verify_call`/`build_theta_ret` match the callee's declared return
`TypeExpr` against the concrete `TCall` type, so return-type dispatch is now in
scope). It deliberately does NOT flag (skips, never a false alarm):

- forwarded/polymorphic dicts inside a generic function (the #141 shape — the
  constraint's truth is still a type variable);
- a constraint var pinned by neither the params nor the return (genuinely
  underdetermined → skip);
- class-method return dispatch via `TMethodRef` — the sig table is `TFnDecl`-based
  and the walker keys `TVar` callees, so method-ref return dispatch is uncovered;
- a *lowering*-discard bug (the historical `++`/`mconcat` null-fill), where the
  resolved dict is correct but dropped during IR emission — a lowering fault a
  post-resolve pass structurally cannot see.

The last (lowering-discard) motivates the pending IR-level **phase 2b** (BACKLOG
"Dispatch Soundness & Diagnostics" item 1).

## Is an optimisation pass to blame? (`SPROUT_OPT_OFF`, `SPROUT_OPT_STATS`)

Bisect a miscompile against the Sprout-level passes without rebuilding the compiler
(docs/opt-passes-v0.md §M0):

- `SPROUT_OPT_OFF=spec,bce` — comma list of passes to **disable** (`bce`, `spec`, `wsi`, `scalar`, `rec_inline`, `fnspec`, `fwd`); unset means all on.
  Two warnings guard the misdiagnosis this knob invites: an unrecognised name
  ("no such pass") and a name that is declared but not yet implemented — `cse`
  and `licm` today ("not implemented yet … nothing was disabled"). Neither can
  silently "fix" the bug you are chasing. A third warns that `SPROUT_OPT_ON`, the old
  switch for default-off passes, was removed; a non-empty value is ignored.
- `SPROUT_OPT_OFF=fnspec` — turns function specialisation
  ([closure-specialisation-v0.md](closure-specialisation-v0.md)) off. `just refresh-seed` and
  `just verify-bootstrap-fixed-point` refuse to run while `SPROUT_OPT_OFF` is set.
- `SPROUT_OPT_OFF=fwd` — turns off the retargeting of calls past pure forwarders
  ([forwarder-retarget-v0.md](forwarder-retarget-v0.md)). `just fwd-gate` checks the switch.
- `SPROUT_TRACE_FNSPEC=1` — with `fnspec` on, a stderr line per call admitted
  (`[fnspec] site <g> at L:C in <holder>`), per copy made (`[fnspec] copy <copy> for the call at
  L:C in <holder>`) and per argument declined beyond the census verdicts
  (`[fnspec] declined <g> at L:C in <holder>: <reason>`, a reason being `constrained`,
  `ambiguous`, `budget_g`, `name` or `budget_p`), per lifted lambda that leaves a capture
  unannotated (`[fnspec] unannotated <lambda>: <names>`: a capture whose type has a type variable
  or is a function type), and a last line
  `[fnspec] budget <used> of <B_p> nodes (<live> live)`: `B_p` is `fnspec.program_share` parts
  per ten thousand of the live nodes, at least `fnspec.max_chain_nodes`. Only calls in functions
  that survive dead-declaration elimination are considered, as in the census.
- `SPROUT_OPT_OFF=spec` — turns specialisation of constrained functions at concrete instances
  ([specialisation-v0.md](specialisation-v0.md)) off. A dispatch-verify finding inside a copy names the
  generic function, the call that made the copy and the function holding that call.
  `just refresh-seed` and `just verify-bootstrap-fixed-point` refuse to run while it is set.
- `SPROUT_TRACE_SPEC=1` — with `spec` on, one stderr line per copy made
  (`[spec] copy main.bigger$spec_Int of main.bigger for the call at 12:5`) and per key declined
  (`[spec] declined main.nest at 3:9: evidence grows on its path`), with the reason: the growth
  check, a copy-name clash, or a copy that would keep a dictionary no slot fills.
- `SPROUT_OPT_OFF=bce` — bounds-check elimination (`stdlib/compiler/bce.sprout`). It runs in
  `ir_pipeline`, below the seam, and the switch reaches it. `SPROUT_TRACE_BCE=1` prints one
  `[bce] versioned <fn>` or `[bce] kept <fn>: <reason>` line per loop it looked at, on stderr.
- `SPROUT_OPT_OFF=wsi` — wrapper store inline (`stdlib/compiler/wsi.sprout`). A scalar
  `mutvec_set` then keeps its call to the wrapper and the write barrier. Also in `ir_pipeline`.
- `SPROUT_OPT_OFF=rec_inline` — record let splitting and builder inlining (`stdlib/compiler/rec_inline.sprout`,
  [record-sra-v0.md](record-sra-v0.md)). A `let` bound to a record literal then builds the record
  again, and `vec3`-style builders stay calls. Also in `ir_pipeline`.
- `SPROUT_OPT_OFF=scalar` — scalar copies ([pointer-free-vectors-v0.md](pointer-free-vectors-v0.md)
  §4.3, `stdlib/compiler/scalar_copies.sprout`). The switch disables the copies: a vector built
  through a generic wrapper (`vec_from_list`, `mutvec_new`) stays scanned, while a direct call to
  a creating extern at a scalar type is still flagged. `SPROUT_TRACE_SCALAR=1` prints one
  `[scalar] copy <name> of <fn> for the call at <line>:<col> in <holder> nodes=<n>` line per copy
  made on stderr, then `[scalar] keys=<k> nodes=<total>`: the copies and the nodes they add. It
  runs before dead-code elimination, so the copies of an unreachable prelude function count.
- `SPROUT_OPT_STATS=1` — one `[opt] <pass> on|off nodes=N removed=R added=A` line per
  compile on stderr: the typed-AST node delta the pass produced, split by sign.

```
SPROUT_OPT_STATS=1 ./build/compile_driver_bin_stage1 --emit-ir stdlib prog.spr >/dev/null
```

If a program misbehaves with a pass on and behaves with it off, that is a pass bug and
the IR diff between the two runs is the whole evidence. A pass can legitimately change
nothing on a given program, so a zero delta is not itself a sign the switch failed to take;
the `on`/`off` word in the line is.

## Where is a program repeating itself? (`--phase cse-census`, `--phase cse-keys`)

Counts repeated pure calls per function body — an optimisation census, and equally a way to
find a function that re-derives the same value several times:

```
compile_driver_bin_stage1 --phase cse-keys stdlib prog.spr
cse-census bodies=3637 pure_calls=17493 candidate_keys=829 dup_occurrences=2114 region_dups=673
  x118 (call v:29:stdlib.compiler.parser.tok_at v:6:tokens v:1:i)
```

`region_dups` is the figure to read: repeats within one straight-line region, so two arms of
the same `if` do not count. `cse-keys` lists what is behind it, most useful sorted by count.

Do not read a large number as a speed-up waiting to happen — it is a **static** count, and
`bench/results-2026-09-11-cse-census.md` records what happened when one was cashed in.

## What would specialisation copy? (`--phase spec-census`, `--phase spec-keys`)

The Dictionaries and Growth axes of `docs/specialisation-v0.md` §7 M0a. It runs on the
resolved program, before dictionary lowering, and rewrites nothing:

```
compile_driver_bin_stage1 --phase spec-keys stdlib prog.spr
spec-census concrete_calls=8 direct_keys=7 closed_keys=8 declined=0 devirt_multi=1 devirt_context=2 closed_nodes=60 program_nodes=5040
  $entry.same [Eq_Bool] <- $entry.same_both
  $entry.same [Eq_Int] <- direct
```

A **key** is a constrained top-level function and the evidence for each of its constraints,
`EvInstance` all the way down. The listing shows the evidence: `Ord_List([Ord_Int Eq_Int])` is
`Ord (List Int)`, the brackets group one constraint's classes, superclasses included.

- `concrete_calls`: calls in the original program to a constrained function with concrete
  evidence. A forwarded, unresolved or missing piece anywhere in it excludes the call.
- `direct_keys`: distinct keys among those calls.
- `closed_keys`: the closure, which adds each key a copy's body would call once its forwarded
  dictionaries are the caller's. `spec-keys` lists them, each with `direct` or the function
  whose copy produced it.
- `declined`: keys the growth backstop refuses. Nonzero when a binding-group peer is called at a
  larger type (a self-call cannot grow).
- `devirt_multi`, `devirt_context`: method calls inside the copies that devirtualisation cannot
  finish (a method with its own constraint, so two leading dictionaries) or that dispatch into
  an instance with context dictionaries. A call can be in both.
- `closed_nodes` against `program_nodes`: what the copies add, and what they add to.

The counts show reach, not time. Instance method bodies are not copied, so the closure walks
constrained top-level functions only. Calibrated by `just spec-census-smoke` against
`tests/spec_census/dicts.spr`; the prelude adds no keys today, so only a concrete constrained
call inside the prelude would move the expected file. `program_nodes` is masked there, since it
counts the whole prelude.

## What would a copy per function argument reach? (`--phase fn-census`, `--phase fn-keys`)

The S1 census of `docs/closure-specialisation-v0.md` §6. It runs on the program the pass will see
(§4.1): the resolved program after `specialise` and `scalar_copies`, prelude and stdlib included, so
a lambda in a dictionary copy (`f$spec_Int`) carries concrete evidence and a function value at a
scalar names its scalar copy (`vec_from_list$Int`). It rewrites nothing. The verdicts are
`fn_admit`'s, the rules the pass will admit calls by (§4.2), so the numbers are the pass's:

```
compile_driver_bin_stage1 --phase fn-keys stdlib prog.spr
fn-census sites=7 lambda=4 named=1 param=1 other=1 callee_method=0 callee_closure=0 ok=4 arity=0 escapes=1 evidence=0 capture=0 effects=0 depth=0 keys=6 closed_nodes=31 program_nodes=53 hot_ok=0
  $entry.main 30:18 keep arg0=lambda callee=top escapes depth=- nodes=- hot=0 live=1
  __tc_Sz_Bool_size 17:35 apply1 arg0=lambda callee=top ok depth=1 nodes=4 hot=0 live=0
  key apply1[0=helper_live$lam0] chain=apply1 nodes=3
```

**Liveness.** A function is live when it survives `dce.elim_unreachable` on the lowered program,
which is what is emitted, so a function reached only through an instance method stays live. With
no `main` everything is live. The summary counts live sites only, and `program_nodes` is the
nodes of the live declarations, specialised and not lowered, as `closed_nodes` counts them; each
line keeps its site, marked `live=0|1`, so a script can still see the dead ones.

A **site** is a call with a function-typed argument, a `() -> T` one included (arity 0), in a
function body, a top-level `let` value or an instance method body. An instance method's holder is
the name it has after lowering (`__tc_<Class>_<Type>_<method>`), which is what liveness reads. Each
such argument is a line: `lambda`, `named` (a top-level function not shadowed locally), `param` (a
parameter of an enclosing function or lambda) or `other`. The callee is `top` (a top-level
function), `method` or `closure` (anything else: a local, an extern, a constructor); an instance
method is never a callee.

- **Verdict.** A lambda or named argument to a `top` callee gets the first rule of §4.2 that
  fails: `arity` (the parameter is called with another argument count), `escapes` (used other
  than called or passed on; passed on to a function whose parameter escapes counts), `evidence`
  (the lambda body forwards a dictionary), `capture` (a `local`, `once` or `borrowing` parameter,
  a binder over one, or a linear value), `effects` (an open row), `depth` (a chain longer than 3
  functions, `fn_admit.max_depth`), else `ok`. Everything else is `n/a`.
- **`depth` and `nodes`** are printed for `ok` and `depth` lines. The depth is the number of
  functions a copy of the chain holds: the longest path through the functions the parameter is
  passed to, with each cycle of passes counted once at the number of distinct functions in it,
  since a copy of one of them copies all (`ping` and `pong` are 2, a self loop is 1). It is
  computed once per program over the strongly connected components, so a dense cycle costs no
  more than a chain. `nodes` is the chain's functions plus the lambda's body.
- **`key` lines** are the distinct copies the `ok` arguments make, one per function and
  `position=function` pair, `chain=` the functions their copies call and `nodes=` the key's own
  function. `keys` and `closed_nodes` count them, with each lifted lambda once.
- **`hot`** is a site in a function that calls itself in tail position; `hot_ok` counts `ok`
  arguments there.

A script that dedupes the prelude's lines across files keys on the holder and the position, since
the position names no file. A fixture it cannot build: a `borrowing` capture, which the checker
rejects before the census. Calibrated by `just fn-census-smoke` against `tests/fn_census/args.spr`;
the prelude holds sites of its own, so the summary counts are masked there and only the fixture's
lines are kept. `tests/fn_census/pinned.spr` has a `no_prelude` header, so its summary and its
liveness are pinned unmasked, and `tests/fn_census/scc.spr` is nine functions that pass a
function to each other, pinned at depth 9 and run in a blink.

## What did a program allocate? (`SPROUT_DEBUG_ALLOC=1`, `SPROUT_DEBUG_GC=1`)

`SPROUT_DEBUG_ALLOC=1` prints one line at exit: totals for the run. `SPROUT_DEBUG_GC=1` prints
**two or three** lines per collection — the cycle, a live census by heap kind (majors only), and an
`offheap:` line.

One compile of `tests/cost/rooting_block_small.sprout` (`SPROUT_DEBUG_ALLOC=1 SPROUT_DEBUG_GC=1
compile_driver_bin_stage1 --emit-ir stdlib tests/cost/rooting_block_small.sprout`): one major cycle,
then the exit totals. Every line but the first is verbatim — the cycle line is elided at each `...`,
since its timings never repeat.

```
[sprout gc] cycle=41 reason=threshold budget_bytes=9437728 ... live=83104 ... swept=205112 elapsed_us=2719 arena_regions=11 overflow_regions=0 walked=10292 ...
[sprout gc]   types: obj=70895 closure=0 vec=1 ref=16 cstr=11590(73.1KB) bytes=1 builder=1 tuple=600
[sprout gc]   offheap: intern=0(0.0KB)
[sprout alloc] sprout_obj=1703005 closure=107498 vector=3561 bytes=227 builder=1 arena_bytes=69227520 offarena_bytes=415000 intern=0 intern_bytes=0 gc_swept=1941907 gc_cycles=45 gc_walked=144656 closure_apply=377953
```

The exit line ends in `closure_apply=<n>`: closure values applied. `closure=` counts allocations, and a
capture-free closure is a static constant that never allocates.

The marker counts the census, so it is printed at majors only; a minor's cycle line has no
`types:` line. Live large objects, which have a region of their own, are counted too.

**The trigger reads bytes, and the cycle line shows them.** `budget_bytes` is the budget that
triggered this cycle and `alloc_bytes` what had been allocated (`alloc_bytes` near `budget_bytes` is
a cycle the trigger asked for). The line ends `scanned unscanned corpse alloc_bytes free_bytes
heap_bytes_before heap_bytes_after`: the live bytes the collector reads, those it never reads
(large String bodies, `Bytes`, NOSCAN vectors), lineage corpses, the bytes allocated since the last
collection, the slot granules no object holds, and the heap's bytes before (live plus allocated)
and after. A major's line says `major=good` or `major=bad` (it freed under half the bytes promoted
since the major before; the next then waits for the bytes the run of bad majors promoted, shown as
`streak_bytes=`). Many `major=bad` lines in
a row mean a program that keeps what it promotes; `SPROUT_GC_UNSCANNED_WEIGHT` and the livelock
warning are the knobs for it. See [gc-byte-trigger-v0.md](gc-byte-trigger-v0.md) §4.4, §4.5.

**Does a test collect at all?** Count the cycle lines whose `reason=` is not `atexit`: at the
default 1 MiB budget a program that allocates under a megabyte collects only at exit, so a test
about rooting or sweeping can pass without ever collecting. `just gc-vacuity-check` fails when a
program in `tests/gc_vacuity.list` stops collecting before exit; add yours to the list.

**`walked` is what the sweep cost, `swept` is what it bought.** `walked` counts the bitmap words
the sweep reads: for each region it sweeps, the words below the region's bump mark, plus one per
large region. No dead slot is visited, so it is not a count of slots, and live and free slots cost
the same. A major sweeps every region, so a heap pinned by a few survivors still costs words in
proportion to its bump marks (`test_gc_walk_sparse.spr` is that shape in miniature); a minor
sweeps only the regions holding a young object or a freed inline tail. Under `SPROUT_GC_LINEAGE=1`
a dead OBJ stays as a POISON corpse through minors and majors, and its granules are not
counted in `free`.

**Read the two byte totals before concluding anything from the counts.** Every other field on that
line is a COUNT, and a count cannot see a shape bug: right-nested `++` and `string_concat_many`
allocate the same number of objects and differ only in bytes copied. That is not hypothetical — it
cost 1.8 GB of compile memory while `sprout_obj` and `gc_swept` both stayed flat
([compiler-internals.md](compiler-internals.md) §Render IR text).

**The two are different allocators, and each sees only its own.** `arena_bytes` is the GC arena:
every block `sprout_gc_alloc_block` hands out, 16-byte rounding and header included. `offarena_bytes`
is the plain `malloc` behind `sprout_alloc_counted` — Vector element arrays, `Bytes` payloads and
Builder chunk arrays, whose *headers* live in the arena but whose payloads do not. A blowup in a
`Bytes` or `Builder` workload moves `offarena_bytes` and leaves `arena_bytes` flat, so reading one
and not the other reproduces the same blind spot one allocation class over. On a realloc,
`offarena_bytes` adds the requested size, so a buffer regrown n times scores the sum of its sizes:
doubling stays near 2n, a quadratic regrowth does not.

**A `Dict`/`Set` entry is one `obj=` in the census** (a `DictBin` node of the prelude's
tree), so a resident dictionary's mark cost is its entry count at ~100 ns apiece. But `obj=` counts
every ADT node (`List` cells, `Maybe`, user types, `DictBin`), and the census has no per-type
split, so a climbing `obj=` does not say a `Dict` is the cause. The check that exists is in the
program: print the entry count (`dict_size` or `set_size`) next to `obj=` and see whether they
move together. A census dominated by `obj` that is *flat cycle to cycle* is resident data, not
churn; one that climbs and resets is a shape bug. Same field, opposite diagnosis.

**`intern` is not in the census's universe, which is why it has its own line.** Interned strings
(env, argv, terminal key tokens) live in a permanent malloc'd table outside the arena, so they are
invisible to every count above — to `cstr` in particular. Dict and Set keys are ordinary heap
strings and are counted in `cstr`; they used to be interned too, which is why the galaxy client's
census read `cstr=111(9.2KB)` while the program held 75,640 Dict keys
([gc-generational-v0.md](gc-generational-v0.md) §13.6). A flat number is a boot-time load.

For wall time on a quiet machine, `just bench-vm` runs a compiler A/B on a throwaway cloud VM and
prints these counters beside the timings: [bench-vm.md](bench-vm.md).

## `just llvm-where <ll_file> <line>` — map an error line to its Sprout function

When `opt --passes=verify` (or clang) reports a malformed-IR error at line N of a large `.ll` file, this tool walks the file up from line N to the nearest enclosing `define` and prints the Sprout qualified name.

```
$ just llvm-where build/stage2.ll 130912
line 130912 in: @stdlib.compiler.ir_lowering.lower_fn
```

Lambda wrappers also include the source comment header:

```
$ just llvm-where bootstrap/compile_driver.ll 263090
line 263090 in: @__sprout_lambda_1680_vec_sum_by  (header: ; __sprout_lambda_1680_vec_sum_by (in vec_sum_by))
```

Lines before the first `define` (module-level constant table):

```
$ just llvm-where bootstrap/compile_driver.ll 42
line 42 in: <module-level section — before first define>
```

**When to use it:** any time `opt --passes=verify` or `clang` emits an error with a raw line number and the IR file is too large to inspect manually. The `just refresh-seed` and `_build-stage` recipes both run `opt --passes=verify` before linking; failures there typically look like:

```
error: unable to create block named 'entry'
```

or phi/insertvalue type mismatches. Run `just llvm-where <ll_file> <N>` to identify the offending Sprout function, then search for it in the compiler source.

**Implementation:** `scripts/llvm_diag.sh` — single-pass awk; O(n) in file size, no temp files.

## A hung or spinning process — `sample(1)` names the Sprout function

A Sprout binary that stops responding does not need print-statement archaeology. Sprout
compiles to LLVM with **real, fully-qualified function names**, so the OS sampler reports
the Sprout call stack directly:

```
ps -o pid,stat,time,%cpu,rss -p <pid>          # spinning, or blocked?
sample <pid> 2 -mayDie -f /tmp/stack.txt       # macOS; use perf/gdb on Linux
grep -A 40 "Call graph" /tmp/stack.txt
```

The output reads as ordinary Sprout:

```
stdlib.compiler.lsp_driver.lsp_loop$u
  stdlib.compiler.compiler.compile_source_with_roots
    stdlib.compiler.checker.check_program_with_env
      stdlib.compiler.infer.infer_call_var
        stdlib.compiler.unifier.instantiate_with_vars
          stdlib.compiler.unifier.apply_full_subst      <- repeating
```

**Read `%CPU` and `RSS` together — they separate three different bugs:**

| `%CPU` | `RSS` | reading |
|---|---|---|
| ~100 % | flat | cycling a fixed structure — e.g. a cyclic substitution an occurs check should have prevented. Not runaway recursion; that grows the stack |
| ~100 % | climbing | genuine runaway recursion or unbounded allocation |
| ~0 % | flat | blocked on I/O — a read that will never be satisfied, or a deadlock |

This is what identified the 2026-08-18 LSP wedge: 99.7 % CPU, 15 min of CPU in 15 min of
wall time, RSS pinned at 2.4 MB, looping in `apply_full_subst`. `ps` alone said "alive",
the client's log said "no response in 10000 ms", and neither named the cause.

For a server reading stdin, drive it from a script and sample the child while it is stuck
(see `scripts/front_end_agreement.sh` for the timeout-bounded variant used as a gate) —
sampling the editor's own server process works too, and needs no rebuild.

## Stack-overflow panic + backtrace

Compiled Sprout programs catch native stack overflow and report it instead of
dying with a silent `SIGSEGV`. The runtime installs its crash handler on an
**alternate signal stack** (`sprout_install_crash_handlers` in
`runtime/sprout_runtime.c`), which is what lets the handler run *after* the
thread stack is exhausted — without it the handler re-faults and the process
exits 139 with no output. On overflow you get:

```
[sprout] fatal: stack overflow - unbounded or too-deep recursion
0   prog   ... sprout_crash_handler
1   ...    ... _sigtramp
2   prog   ... stdlib.compiler.lexer.tokenize_from + 800
3   prog   ... stdlib.compiler.lexer.tokenize_from + 800
...
```

The repeated frame names the **recursing function** — the usual culprit is a
self-recursive function that the code generator failed to turn into a TCO loop
(it overflows only for large inputs, so small smoke tests pass). This is the
first thing to read when a large program crashes at exit 139; it pinpoints in
one run what an `lldb` backtrace cannot (the overflow faults mid-prologue, so
`lldb` typically can't unwind the blown stack at all).

**Notes:**
- macOS symbolises frames from the symbol table automatically; on **Linux**,
  named (vs bare-address) frames require linking the program with `-rdynamic`.
- Detection compares the fault address against the stack bounds captured at
  startup; a genuine wild-pointer fault falls through to a generic
  `[sprout] SIGSEGV` message plus the same backtrace.
- A green task's stack (1 MiB) has a 64 KiB `PROT_NONE` guard at its low end
  (`runtime/sprout_context.h`). A fault in the running task's guard (or the
  pump's) prints `stack overflow in a green task` and exits 128+signal (138 on
  macOS, 139 on Linux). The check runs before the main-thread one, because a
  task stack lies outside the main-thread bounds. A frame larger than the guard
  can jump it; none in generated code or the runtime comes close. On Windows,
  fibers carry an OS guard page already and the handler does not classify it.
- Destroyed task stacks are cached (16, matched by size) and reused by the next
  spawn, so a spawn burst keeps up to 16 stacks resident.
- Each live green task holds two kernel mappings (the RW stack and its
  `PROT_NONE` guard). Linux caps mappings per process at `vm.max_map_count`
  (default 65530), so about 32k tasks can be live at once; past that the spawn
  fails with `cannot map green task stack` or `cannot protect guard page`. Raise
  it with `sysctl -w vm.max_map_count=262144`. macOS has no such limit.
- Regression: `just stack-overflow-smoke` (`tests/stack_overflow_smoke/`);
  `task_deep_recursion.spr` is the green-task case.

## Typed-codegen TCO gate (`just tco-runtime-smoke`)

The typed-codegen flip has landed: `--emit-ir` (the default) *is* typed codegen,
so the standalone flip meters (`tco-diff`, `flip-smoke`, `flip-readiness`) are
retired. The surviving guard for the "self-tail-recursion regresses only at
runtime scale" bug class — which the parity corpus structurally cannot catch (it
runs only small files) — is:

- **`just tco-runtime-smoke`** — compiles a deep tail-recursive fixture via
  `--use-ir-codegen` and requires it to *run to completion*. A non-TCO'd typed
  build either exhausts the GC root pool or overflows the native stack (one frame
  per iteration). This is a hard CI gate. When it fails, the runtime's
  stack-overflow panic names the recursing culprit on stderr (see
  `sprout_install_crash_handlers`).

The end-to-end "typed-built compiler self-compiles to a fixed point" property the
old `flip-readiness` checked is now covered by `just verify-bootstrap-fixed-point`
(the seed *is* typed-codegen output) plus `just build-stage2` + the stage-2 tests.

## 2-Step Bootstrap Protocol

**When this applies:** the committed seed (`bootstrap/compile_driver.ll`) predates a parser change. `just refresh-seed` calls `just bootstrap-from-seed` internally, which rebuilds the binary from the committed seed. If that seed has the old parser, the rebuilt binary cannot parse source files that use the new syntax — a catch-22.

**Why the protocol works:** by temporarily reverting the files that *use* new syntax (but not `parser.sprout` itself), you can run the current stage-1 binary (which has the old parser and can still parse old syntax) to compile a `compile_driver.sprout` that includes the new parser in its output IR. That IR becomes the updated seed, which has the new parser baked in.

**Steps:**

1. Temporarily revert the files that *use* the new syntax to old syntax on disk. Do **not** revert `parser.sprout`:
   ```
   git checkout master -- stdlib/compiler/compile_driver.sprout stdlib/compiler/lowering.sprout stdlib/prelude.sprout
   ```
   Adjust the file list to match what you changed.

2. Emit intermediate IR using the current stage-1 binary (which can parse the old syntax):
   ```
   ./build/compile_driver_bin_stage1 --emit-ir stdlib stdlib/compiler/compile_driver.sprout > /tmp/intermediate.ll
   ```

   > **Verify success before proceeding:** check that `/tmp/intermediate.ll` starts with `; Generated by sprout ir_lowering.sprout`.
   >
   > Current compilers report source errors on **stderr** and exit **nonzero**, so `set -e` or a `$?` check catches a failure here. Keep checking the first line anyway: in a 2-step bootstrap the binary doing the emitting is deliberately an *older* stage, and any stage built before 2026-08-07 writes errors to **stdout and exits 0** — which would put the error text into `/tmp/intermediate.ll` and then into the seed. The first-line check is the one indicator that works for both generations.

   Copy the verified output to the seed:
   ```
   cp /tmp/intermediate.ll bootstrap/compile_driver.ll
   ```

3. Restore the HEAD files reverted in step 1:
   ```
   git checkout HEAD -- <files reverted in step 1>
   ```

4. Run `just refresh-seed` — now succeeds because the seed contains the updated parser:
   ```
   scripts/memwatch.sh 4096 1 -- just refresh-seed
   git add bootstrap/compile_driver.ll
   ```

## Recovering from a miscompiling pass

`SPROUT_OPT_OFF=<pass>` changes what a compiler emits. It cannot repair a compiler the pass
already miscompiled, and reverting the seed commit lasts only until master reseeds. Rebuild from
the last good seed instead:

1. `git show <good-commit>:bootstrap/compile_driver.ll > /tmp/good.ll`, then
   `clang /tmp/good.ll runtime/*.c -O2 -o build/compile_driver_bin_stage1` (on macOS add
   `-framework Security -framework CoreFoundation`). The binary is newer than the seed and the
   runtime, so `bootstrap-from-seed` keeps it.
2. Make `opt_config.enabled` return `false` for the pass.
3. `just refresh-seed`, then fix the pass and turn it back on.

This needs the good seed to parse today's compiler source. After a parser change since then, use
the 2-step protocol above with the good seed as its step 1.

## Builtin-Removal Bridge Protocol

**When this applies:** removing a `long long`/`SproutUnboxed2` builtin from
`runtime/sprout_runtime.c` that the **committed seed** (`bootstrap/compile_driver.ll`)
still calls. This is the builtin-removal analogue of the 2-Step Bootstrap Protocol
above — that one covers new *syntax*; this one covers *removed runtime symbols*.

**Why it's a catch-22:** `just bootstrap-from-seed` links the old seed against the
new runtime. If the old seed still calls the removed builtin, linking fails with
`Undefined symbols: _<builtin>` — and a failed bootstrap can delete the existing
`build/compile_driver_bin_stage1`, removing your only working binary.

**The fix — a transitional bridge runtime** that temporarily holds BOTH the old
(being-removed) builtins and any new ones the new source needs:

1. Prefer to make the change additively first: refresh the seed BEFORE removing old
   builtins, whenever the ordering allows it. (Removing first is the mistake that
   triggers this protocol.)
2. If already removed: temporarily re-add the old C functions (keep the new ones)
   → `just bootstrap-from-seed` now links (the old seed's symbols resolve) →
   produces a bridge stage-1.
3. Emit the new seed with the bridge binary — it compiles the new *source* from
   disk, and the new source doesn't call the old builtins, so the new seed won't
   reference them:
   ```
   ./build/compile_driver_bin_stage1 --emit-ir stdlib stdlib/compiler/compile_driver.sprout > /tmp/seed.ll
   ```
   Verify: first line is `; Generated by sprout ir_lowering.sprout` (or whatever the
   current codegen header is), `grep -c '<old_builtin>' /tmp/seed.ll` == 0, and
   `grep -c '<new_builtin>' /tmp/seed.ll` > 0.
4. `cp /tmp/seed.ll bootstrap/compile_driver.ll`; remove the bridge C functions
   again; `rm build/compile_driver_bin_stage1`; `just bootstrap-from-seed` now
   links (new seed + final runtime). Then `just refresh-seed` to fixed point.

**Two traps:**

- Remove **every** re-added bridge function, not just the obvious one. Leftover
  bridge functions are dead (the seed has 0 references, so `just test` passes
  green), and no gate catches dead C (BACKLOG **Dead runtime functions**).
- `check-approved-builtins` is a **CI gate**, not part of `just test`. Run it
  locally for any runtime change: `mise exec -- just check-approved-builtins`. It
  requires `runtime/APPROVED_BUILTINS` to equal the runtime functions Sprout can
  call (an `extern fn` or a compiler `declare`). It trips on the old builtin's
  entry once nothing names it, not on the leftover C itself.

## GC rooting-bug oracle (`SPROUT_GC_STRESS`)

**Reach for this when a typed-codegen program SIGSEGVs, aborts with
`non-exhaustive match`, or corrupts a value intermittently** — the signature of an
unrooted (or under-rooted) heap value being swept mid-use. `just test` runs
only at the **default GC budget**, where a
use-after-free rooting bug can pass by timing luck (a false green); there is no
stress pass in the default suite.

**The oracle:** `SPROUT_GC_STRESS=1` (runtime `g_gc_stress`) collects on *every*
allocation, collapsing the timing window and turning a latent rooting bug into a
deterministic crash.

```
SPROUT_GC_STRESS=1 ./myprog
```

`SPROUT_GC_LINEAGE=1` (combine with `SPROUT_GC_STRESS=1`) poisons swept object
payloads (tag → sentinel) and stashes the free backtrace in the corpse; the next
read of a poisoned pointer aborts and dumps that backtrace — the alloc that
triggered the fatal collection, i.e. the unrooted-live-across site. In-process,
exact keying, no `lldb` needed. Build the runtime `-O1 -g` for readable frames. It also works
on the default collector, where a corpse is a `slotmap` start kept in `oldocc` through majors.
This supersedes `just gc-trace`'s `lldb`-based free-trace below for most cases (its
history-keying is unreliable); `just gc-trace` remains for cases `SPROUT_GC_LINEAGE`
doesn't cover (it only poisons `SPROUT_HEAP_OBJ`; closures/vectors free via
`free()` directly).

**Diagnosis flow — is it a rooting bug or a value miscompile?**

```
SPROUT_GC_DISABLE=1 ./myprog   # true no-collect mode
```

`SPROUT_GC_DISABLE=1` truly disables the collector — unlike
`SPROUT_GC_THRESHOLD=<huge>GiB`, which does **not** disable it (it still fires with
reason "threshold"; relying on a huge budget as a substitute for "GC off" is a
known misdiagnosis trap; `0` or `off` collects only at exit). Crash under `SPROUT_GC_STRESS=1` **and** pass under
`SPROUT_GC_DISABLE=1` ⇒ a rooting bug, not a value miscompile. If it crashes under
both, or under neither, look elsewhere (value miscompile or an unrelated fault).

**Method for a typed-vs-direct-era divergence:** build the failing file both ways,
link, run each under `SPROUT_GC_STRESS=1`. If one path passes and the other
crashes, diff the two emitted ILs for the offending function — the passing path is
the reference for what rooting the failing path is missing.

**Tooling:** `just test-stress` runs a curated set of rooting-exercising typed
tests under `SPROUT_GC_STRESS=1` (wired into CI); `ir_rooting.op_triggers_gc` /
`op_produces_simple_heap` / `op_exposes_operands` are exhaustive over `IROp` (no
`_` catch-all), so a new IR op is a compile error until its GC properties are
classified — this prevents the silent-default class of rooting bug that hid
earlier gaps.

## String-invariant oracle (`SPROUT_GC_HDRCHECK`) — and why local green ≠ CI green

`SPROUT_GC_HDRCHECK=1` also asserts, after each sweep, a walk of each run of `occ` by headers
against the slotmap — a header whose step passes a recorded slot start or the run's end, or
stops short of it, aborts with `HDRCHECK: holes walk: header too long …` or `… header too short …`,
and a VECTOR whose header aux
disagrees with where `->data` points aborts with `VECTOR aux/data disagree`. Those are the
failure mode every `aux` invariant exists to prevent and they otherwise corrupt in
silence; see `docs/compiler-internals.md` for what each one pins.

`SPROUT_GC_HDRCHECK=1` asserts, on every `str_byte_len` call, that a CSTR header's
recorded byte length equals `strlen` of the payload (`runtime/sprout_runtime.c`
`str_byte_len`). Since the header stores an explicit length, the two can only differ when
a String contains an **interior NUL** — so this is the executable form of the
`docs/spec-v0.md` invariant *"A `String` value is always valid UTF-8 and contains no NUL
byte"*. A violation aborts with, e.g.:

```
[sprout] HDRCHECK: str_byte_len aux=53 strlen=50
```

**It is OFF by default and ON in CI.** That asymmetry has already produced one wasted
review cycle: a fully green local run — `just test`, `task-io-smoke`, `c-runtime-test`,
`gc-safety-check`, examples, canary, golden IR, fixed point — followed by a red CI on this
assertion alone (PR #66, 2026-08-11). **Any change that alters what a `String` may hold, or
that routes external bytes through one, must be run locally under
`SPROUT_GC_HDRCHECK=1` before pushing.**

Reading it as a diagnosis rather than a flake: the abort names a producer, not a consumer.
`aux > strlen` means some builtin built a String from raw bytes without validating —
the W2 R2 class (external bytes made into a String without validating). The fix belongs at the
producer, which per decision D4 means returning `Bytes` and letting `bytes_to_utf8` be the single
validating choke point —
*not* making the downstream consumer tolerate the invalid value, which merely moves the
violation out of sight.

Every producer of that class now returns `Bytes` (`tcp_read_some`, `tcp_read_exact`, `proc_run`, `env_get_bytes`,
`term_read_line_bytes`, `argv_get_bytes`, `stdin_read_bytes`), and the String forms decode with
`bytes_to_utf8`, so a bad value is an `Err` at the producer rather than a `str_utf8` panic in
whichever walker touches it first. A repro of the class therefore needs a new producer: if
HDRCHECK or a `str_utf8` panic names one, that builtin is the bug.

What the old repro looked like, for the shape:

```
proc_run(["printf", "a\000b"])   # was: byte_length 3, length 1
SPROUT_GC_HDRCHECK=1 ./prog      # was: HDRCHECK: str_byte_len aux=3 strlen=1
```

`tests/argv_smoke/` pins the current producers end to end (`just argv-smoke`): an argument, an
environment value and a stdin line that are not valid UTF-8 each give `Err`, and the Bytes forms
keep every byte, NUL included.

## Debugging self-hosted compiler-source miscompiles

Applies when the **stage-1 compiler compiling `stdlib/compiler/` source itself**
aborts (e.g. `runtime error: non-exhaustive match`) and the backtrace is
misleading or the fault is otherwise hard to localize.

**Rebuild the offending IR at `-O0 -g` for accurate frames.** A backtrace captured
against an `-O2`-optimized self-compile binary can be misleading: `clang -O2` can
place the symbol for the function *ending just before* the real culprit at the
crash address (`fn + 0` resolves to the wrong function — the next one in the
binary). Regenerate the self-hosted IR at the point of interest (e.g.
`./build/compile_driver_bin_stage1_or_stage2 --emit-ir stdlib
stdlib/compiler/compile_driver.sprout > /tmp/self.ll`) and link/run it at
`-O0 -g`; frames then point at the actual crashing function.

**Culprit-vs-victim isolation.** When several functions share one code path (e.g.
several call sites all routed through the same worker-emission or repack logic)
and only one of them is at fault, don't assume the function *named* in the crash
backtrace is the bug — it may be a **victim** reading corrupted state that a
sibling function (the **culprit**) wrote earlier. To isolate: exclude one suspect
function from the shared routing/transform at a time (e.g. drop it from the
"wanted" set that triggers the shared code path) and re-run; if the crash moves or
disappears, that excluded function was the culprit, not the one in the backtrace.
Combine with `SPROUT_GC_DISABLE=1` (see the GC rooting-bug oracle above) to first
rule out a rooting bug before chasing a value-miscompile hypothesis.

## Debugging compiled programs (lldb)

Compiled Sprout programs can be loaded into `lldb` (or `gdb`). The compiler emits **no
Sprout debug info**: there is no DWARF for `.sprout` source, so no source-file or line
breakpoints and no `fr v`. What works is symbol-level debugging of the generated code. Source-level
DWARF is open work (see `BACKLOG.md`, "source-level DWARF"; design in
[debugger-v1-draft.md](./debugger-v1-draft.md)).

**Building a debug binary**

```
mise exec -- just build-debug myprog.sprout ./myprog_dbg
```

This compiles `myprog.sprout` and links with `clang -g -O0`. `-g` records only the generated
LLVM IR's own lines and the C runtime's; nothing maps back to `.sprout` files. (`--emit-ir
--debug` is a no-op, and the recipe does not pass it.) The binary loads directly into `lldb`:

```
lldb ./myprog_dbg
```

**Launching under lldb directly** (one-liner):

```
mise exec -- just debug-run myprog.sprout
```

This builds an unoptimised binary and opens `lldb` in one step.

**Starting a debug session**

```
(lldb) br set -n '$entry.fact'      # break at a function by symbol name
(lldb) run                          # start the program
(lldb) bt                           # backtrace with Sprout symbol names
(lldb) register read x0             # first argument (arm64; `rdi` on x86_64)
(lldb) continue                     # resume execution
```

Function symbols are the qualified Sprout name: `$entry.fact` for a function in the file
you compile (the entry module is named `$entry`), `<module>.<fn>` for other modules. List them with `image lookup -r -s 'entry\.fact' <binary>` (without the binary it also matches system libraries). Quote the name in the shell only.

**Inspecting values with the LLDB helper script**

Load `tools/sprout.lldb` for convenience aliases:

```
(lldb) command source tools/sprout.lldb
(lldb) br set -n '$entry.fact'
(lldb) run
(lldb) register read x0        # first arg as raw i64 (arm64; `rdi` on x86_64)
(lldb) call sprout_debug_adt($x0)   # print ADT constructor name + fields (depth 4)
(lldb) call sprout_debug_int($x0)   # print an Int/Bool value
```

`sprout_debug_adt` uses the per-constructor `field_kinds` table (populated at startup)
to decode each field:

```
Cons(42, Cons(1, Nil))
Just("hello")
True
```

**What works**

- Breakpoints by function name: `br set -n '$entry.fact'`, or `br set -r 'entry\.fact$'`
- Backtraces in `bt`: frame names are qualified Sprout function names (`$entry.add`; the entry's `main` is `__sprout_user_main`, called from the runtime's `main`)
- Instruction-level `si` / `ni`
- `call sprout_debug_adt($x0)` / `call sprout_debug_int($x0)` for value inspection

**Known limitations**

- **No source attribution**: no `file.sprout:N` breakpoints, no source listing, no `fr v`. Inspect arguments with `register read` and `sprout_debug_adt`.
- **Stdlib frames**: they show no source either, like user frames; stdlib sources are not distributed with binaries.


## Running one test file

```
./build/compile_driver_bin_stage1 --emit-ir stdlib tests/stdlib/test_foo.spr > /tmp/t.ll \
  && clang /tmp/t.ll runtime/*.c -O2 -o /tmp/t && /tmp/t
```

Three details this line gets wrong if you shorten it. The root argument is the literal path
`stdlib` — `stdlib_root` is the justfile *variable's* name, and passing it verbatim fails with
``ERROR: bundle: cannot list the stdlib root stdlib_root: stdlib_root: No such file or directory``. The runtime is **three** `.c` files, so
`runtime/*.c`; naming only `sprout_runtime.c` link-fails on `_http_park` / `_async_resolve`. On
macOS the link also needs `-framework Security -framework CoreFoundation` (the justfile's
`clang_extra`).

**A test that declares a struct extern wants `--target`.** `just test-file` passes
`--target "$(clang -print-target-triple)"`; on the raw line add it. Without one the extern is left
out of the IR with no error; `--declare-all-externs` with none stops at
``by-value struct `V` in `f` needs `--target` `` (docs/c-structs-v0.md §4.3).

**A test that imports `testsupport.*` needs `--package-root`.** `just test-file` passes it
(`--package-root "{{justfile_directory()}}"`), as `_test-stdlib` does, so
`mise exec -- just test-file tests/stdlib/test_foo.spr` runs such a test alone. The raw line above
does not: without a package root a `testsupport.*` import resolves to nothing and is rejected with
``import testsupport.<mod>: unknown module — its first segment `testsupport` is not a stdlib name, and no package root is configured`` — including in
`tests/stdlib/test_imported_records.spr`, which is green in CI. When driving the compiler by hand,
add the flag:

```
./build/compile_driver_bin_stage1 --emit-ir <repo-root>/stdlib --package-root <repo-root> \
  tests/stdlib/test_foo.spr
```
