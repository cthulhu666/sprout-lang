# Calling past pure forwarders — v0

Status: implemented; on unless `SPROUT_OPT_OFF=fwd`.

## 1. Problem

A pure forwarder is a function whose body is one direct call that passes only the function's own
parameters and returns the call's result. Specialisation and the class surface make chains of
them. `imath.sum` on a `List Int` runs

```
sum$spec_List -> fold$spec_List -> __tc_Foldable_List_fold_values -> list_fold -> list_fold_go
```

and each of the three middle hops pushes three GC roots around a call whose operands are dead
after it. `opt -O2` inlines one hop (`fold$spec_List` into `sum$spec_List`) but keeps its pushes,
which are runtime calls: `sum$spec_List` holds 4 after it. `docs/sum-product-v0.md` §6 retargeted
`sum$spec_List` to `list_fold` by hand in the emitted IR, removing two hops: 52.6 ns per 8-element
call became 47.0 (`Vec Int`: 40.7 → 34.4).

On the compiler-bundle golden (`tests/smoke_shapes/11_compiler_bundle.spr`), 72 of 1,153
functions are pure forwarders, with 372 direct call sites and 128 root pushes between them. 66 sit
alone, 5 chains are 2 deep, 1 is 3 deep, and 17 reorder or drop parameters. The most-called ones
end at runtime builtins: `__tc_Semigroup_String_append -> str_concat` (84 calls),
`string.length -> str_len` (35).

These counts come from the emitted LLVM text. Some forwarders found there are not `IRCall`
forwarders in the IR: `__tc_Semigroup_String_append`, `string.concat` and `string.slice` lower
from `IRStrConcat` and `IRStrSlice` ops, so the pass does not see them. Their bodies push no
roots (`tests/golden/ir/tests__smoke_shapes__11_compiler_bundle.spr.ll`).

With the pass on, 1,010 direct calls across the 49 changed golden files name a different
callee, 244 of them in the compiler bundle. The most common: `bytes.length -> bytes_length`
(120), `string.length -> str_len` (76), `repl.trim -> string.trim` (57),
`fold$spec_List -> list_fold_go` (32), `list_fold -> list_fold_go` (24). No `musttail` changes;
the bundle keeps 84.

## 2. Goals and non-goals

- A direct call of a pure forwarder calls the end of its chain, with the arguments mapped through
  each hop.
- The rewrite happens before rooting, so the hops' pushes are never emitted on that path.
- Not: inlining small bodies that are not forwarders (`sum$spec_List` passes a constant closure and
  `0`); closure calls, so a forwarder used as a value still pays; the CPR call forms; forwarders
  whose call is an IR op rather than an `IRCall` (`IRStrConcat`, `IRStrSlice`); narrowing which
  operands a call roots (BACKLOG P2 "Calls to Sprout functions root their operands").
- No language change. `docs/spec-v0.md` does not specify call frames or roots.

## 3. Prior art

Primary sources only.

| | Mechanism | Stage |
|---|---|---|
| GHC | `tryEtaReduce` turns `\x y. f x y` into `f` when the result is trivial; `uncondInline` inlines a function no bigger than its call at every saturated call; worker/wrapper wrappers get a stable unfolding (`mkWrapperUnfolding`) | Core simplifier (`GHC/Core/Opt/Arity.hs`, `GHC/Core/Unfold.hs`, `GHC/Core/Unfold/Make.hs`) |
| OCaml Flambda | wrappers are `stub = true` functions, inlined at direct applications when `stub_inlining_allowed`; recursion through stubs is the exception | middle end, after closure conversion (`middle_end/flambda/inlining_decision.ml`) |
| LLVM | no forwarder pass; the cost-model inliner removes them. MergeFunctions folds only equivalent functions and itself writes thunks (`writeThunkOrAliasIfNeeded`) | IPO |
| Julia, LLVM statepoints | GC roots are placed late "to make more aggressive optimizations around code that requires GC roots" | after optimisation (julialang.org devdocs/llvm; llvm.org/docs/Statepoints.html) |

GHC's eta-reduction renames; Flambda and LLVM inline the body. All of them do it before GC
lowering. This design keeps that order and renames: the IR is emitted one function at a time
(`ir_pipeline.sprout`, the streaming emit), so a callee's body is not at hand at its call, but a
table of names and argument maps is. Flambda's exception for recursion through stubs is §4.4's.

## 4. Design

### 4.1 What is a forwarder

An `IRFunction` with one block whose ops are exactly `IRCall r k g args` and whose terminator is
`IRRet r`, where every element of `args` is one of the function's parameters. The map is the
position of each argument in the parameter list: `fold$spec_List(step, init, xs)` calling
`fold_values(step, init, xs)` has map `[0, 1, 2]`. A parameter may be dropped or repeated. A
literal or any other op disqualifies the function, and so does:

- a name that occurs twice in the pre-pass output;
- a `g` that never returns (`ir_rooting.is_noreturn_extern`): retargeting would change which of
  the caller's blocks rooting treats as noreturn, for a cold call.

Soundness: if `f = λx̄. g(x̄[m])`, then `f(ā)` and `g(ā[m])` are equal by β-reduction. The
arguments at a call are already evaluated SSA values, so nothing is evaluated in a different
order and no effect moves.

### 4.2 The table

The alloc-summary pre-pass (`build_alloc_summary`) already translates every function once and
keeps a compact per-function record. It also records each forwarder as `name -> (g, map, arity)`.
Like the summary, a function the pre-pass misses is not a forwarder, so a failed pre-pass
retargets nothing.

### 4.3 The rewrite

In `emit_one_fn`, before the mutual-TCO rewrite and rooting, an `IRCall r k f args` in function
`c` is rewritten when `f` is in the table and `args` has `f`'s arity. The chain is followed one hop
at a time, composing maps, and stops:

- at a function that is not a forwarder;
- **before a hop whose target is `c` itself.** A direct self-call makes `mutual_tco_rewrite_fn`
  skip `c` (`mutual_has_self_call`). Phase B's trampoline for a cycle's widest member is
  `f(params) = f$u(params)`, a forwarder, and `f$u`'s non-tail calls go through it on purpose
  (`tests/codegen_o2/musttail_phase_b_self_calls.spr`); a user cycle `c -> f -> c` is the same;
- at a function already visited (a cycle of forwarders).

The result kind `k` is the caller's and is kept. A target may be a runtime builtin: the `IRCall`
lowering arm looks the callee's ABI up by name (`ir_lowering.sprout`, `abis`), so the call is
lowered as the forwarder's own call was. Forwarder definitions are still emitted, with their
current linkage; they may be used as values.

The batch path (`translate_program` then `insert_roots`), which some IR tests drive, is unchanged.
Tests of this pass go through `--emit-ir`, the streaming path.

### 4.4 The two summaries

The pre-pass `raw` list feeds two consumers (`finalize_summaries`):

- **Mutual TCO** reads `edges`. `ir_forward.retarget_edges` adds the end of each forwarder chain
  to a function's `edges`, with the same stop rules as §4.3, before `mutual_build_eligible`. The
  original edge stays. A cycle `c -> f -> g -> c` then has the edge `c -> g` too, the call `c`
  now makes; built from the old edges alone, that call finds no eligible edge and loses its
  `musttail`. Replacing the edge instead would cost a Phase B trampoline its in-cycle callers:
  it leaves the cycle and loses its `musttail` (on the compiler bundle 84 became 83, at
  `scan_template_content`). The union is safe: an extra edge can only make a real tail call
  eligible for `musttail`, and a call that does not exist is not rewritten.
- **The GC summary** reads `gc_callees` and is left alone. A forwarder's own block has no trigger
  but its call, so `may_trigger(f) = may_trigger(g)`, and a caller's entry is the same whether it
  names `f` or `g`. At the rewritten call, rooting reads `g`'s entry, which is `f`'s; a runtime `g`
  gets operand roots as before (`op_exposes_operands`).

### 4.5 Switch

An `opt_config` pass `fwd`, on by default; `SPROUT_OPT_OFF=fwd` turns it off.

## 5. Premises and tests

`ir_forward` is `tests/stdlib/compiler/test_ir_forward.spr`; `run` is
`tests/stdlib/test_forwarder_retarget.spr`; `gate` is `scripts/check_fwd_retarget.sh`, run by
`just fwd-gate` on `tests/fwd_fixtures/retarget.spr`.

| Premise | Test |
|---|---|
| A retargeted call to an allocating runtime builtin still roots its heap operands | `tests/stdlib/test_stress_forwarder_retarget.spr`, under `SPROUT_GC_STRESS` in `just test-stress` |
| No retarget creates a direct self-call | `ir_forward` (self-target stop); `run` (Phase B trampoline and a user `c -> f -> c`, deep) |
| Mutual tail calls through a forwarder keep `musttail` | `ir_forward` (`retarget_edges`); `run` (3-cycle through a forwarder, deep) |
| Only plain `IRCall` changes | `ir_forward`; `gate` (closure call left as it was) |
| An extern target with a non-`i64` ABI lowers the same | `tests/extern_abi/forwarder_double.spr` |
| Reordered, dropped and repeated parameters map correctly; an arity mismatch is left alone | `ir_forward`; `run`; `gate` |
| A noreturn target and a repeated name are left alone | `ir_forward` |
| Chains compose; a cycle of forwarders terminates | `ir_forward` |

## 6. Measurement

- `bench/sum_product`, one build, A/B with `SPROUT_OPT_OFF=fwd`, absolute ns per call. The bench's
  hand fold calls `list_fold`, itself a forwarder, so it moves too and is no fixed comparator.
- Root pushes and direct calls to forwarders in the compiler-bundle golden, before and after.
  Static root-push counts barely move: a forwarder's body keeps its pushes. Across the golden
  corpus 6 fewer are emitted, none in the bundle, where a call now reaches a builtin that does
  not allocate. The saving is in the hops a call no longer takes.

  `bench/sum_product`, 8 elements, 20M calls, 9 interleaved rounds, load 5–15, ns per call:

  | Variant | off min / median | on min / median | median |
  |---|---:|---:|---:|
  | `imath.sum` on `List Int` | 41.11 / 43.16 | 29.50 / 30.72 | −29% |
  | `imath.sum` on `Vec Int` | 26.57 / 28.22 | 18.82 / 19.48 | −31% |
  | `math.sum` on `Vec Double` | 33.59 / 35.50 | 23.75 / 25.06 | −29% |
  | `imath.sum` in a `where Foldable c` fn | 28.25 / 30.32 | 18.88 / 19.78 | −35% |
  | `fold` with a lambda, same | 26.87 / 27.76 | 19.15 / 19.30 | −30% |
  | hand `list_fold` | 8.90 / 9.34 | 8.57 / 9.08 | −3% |
  | hand `vec_fold` | 0.73 / 0.99 | 0.63 / 0.88 | within noise |
  | `vec_sum` | 0.76 / 0.87 | 0.29 / 0.83 | within noise |

  The rows through `fold$spec_*` lose about a third. `imath.sum` on a list still costs about
  three hand folds per call; this bench does not say where the rest goes.

- `just rooting-cost-gate`, `just scc-cost-gate`: compile cost.
- Golden IR diff, read in full.

## 7. Alternatives

- **Lower a forwarder's own call as a tail call.** `IRTailCall` roots nothing, needs no table, and
  covers forwarders used as values. It keeps each hop as a jump, cannot reach a C builtin with a
  different prototype (the most-called forwarders end at one), and puts `noinline` on every call
  of the forwarder (`ir_lowering.direct_call_attr`).
- **Skip roots inside a forwarder.** Narrows `op_exposes_operands` for parameters passed through.
  Keeps the hops, and needs the GC-safety argument the BACKLOG entry asks for first.
- **Resolve in `specialise`.** Points `fold$spec_List` at `list_fold` when it copies. Covers only
  forwarders made by dictionaries; `list_fold -> list_fold_go` and user wrappers stay.
- **An IR inliner before rooting.** Covers small non-forwarding bodies too (§2). Needs callee
  bodies at each call, which the streaming emit does not hold.

## 8. On landing

- ~~`docs/compiler-internals.md`: a section on the rewrite and its stop rule.~~
- ~~`docs/mutual-tco-v0.md`, `docs/mutual-tco-phase-b-v0.md`: the eligible graph is built after it.~~
- ~~`docs/opt-passes-v0.md`, `docs/debugging.md`: the `fwd` pass and its escape hatch.~~
- ~~Delete the BACKLOG entry.~~
