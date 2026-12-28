# Specialising functions at a known function argument — v0

Status: **approved 2026-12-19; S0 to S4 landed: on by default, `SPROUT_OPT_OFF=fnspec` turns it
off.** Extends `docs/specialisation-v0.md`,
which copies a function per known dictionary and leaves function arguments to its own design (its
§2, "Function values").

## 1. Problem

A function that returns `Maybe` or `Result`, called directly with the result matched at the call,
gets a CPR worker: `@f_worker` returns the tag and payload in an `i128`, and the caller builds no
`Just` (`docs/compiler-internals.md` §Argument CPR). Reached through a function value it does not.
`list_filter_map_go` does `match f(x) with`; `f` is a parameter, so the call is an
`IRApplyClosure`, which returns one `i64` (`ast_to_ir.translate_closure_call`), and
`collect_wc_scrutinee` accepts only a scrutinee `TCall(TVar name)` with `name` top level. Every
element whose lambda returns `Just` allocates one.

Measured outside the repository (`docs/persistent-array-v0.md` §5.7, 2026-10-24, `-O2`): a BFS
over 1,000 x 1,000 cells ran 415 ms with neighbours through `list_filter_map` and a capturing
lambda, 335 ms with direct recursion over `match`. The harness was a scratch port and is not in
the repository, so §6's S0 rebuilds it before anything else.

The list and vector functions that take a function mostly wrap a recursive helper that passes the
function on unchanged: `list_filter_map` → `list_filter_map_go`, `list_fold` → `list_fold_go`,
`range_fold` → `range_fold_go` (at another position). Not all: `list_fold_while` recurses
directly, `vec_any` wraps `pred` in a second lambda, `dict_update` is not tail recursive.

## 2. Goals and non-goals

**Goals.**
- A direct call of a top-level function that passes a lambda literal, or a top-level function by
  name, for a function parameter runs a copy of the callee in which that parameter is a known
  function called directly. In the copy `match f(x)` becomes a direct call, which the existing
  CPR router unboxes, and the closure is never built.
- The chain through a wrapper is followed (`list_filter_map` → `list_filter_map_go`).
- Code growth is bounded by a node budget, and the pass landed off by default, then flipped after
  an on/off equality check, as dictionary copies did (`docs/specialisation-v0.md` M1–M2).

**Non-goals.**
- **Function values that are not literals at the call**: a parameter, a field, a `let`-bound
  closure. They stay `IRApplyClosure`.
- **Calls through a class method.** `fold`, `map`, `filter_map`, `count`, `member` and `any` reach
  `list_fold` through `Foldable`'s method, which becomes a direct call only in
  `lowering.try_devirt_concrete`, after this pass, and lands on an instance method. Their chains
  are also 3–4 deep, and `count`'s and `any`'s lambdas capture a `local` `pred`. v0 reaches the
  concrete `list_*`/`vec_*` calls only; §8 lists what the generic surface needs.
- **The closure ABI and the return convention of a closure call** (§7, alternative R).
- **Language changes.** This is an optimisation. `docs/spec-v0.md` does not specify allocation,
  so the spec does not change.

## 3. Prior art

Verified 2026-12-19 against each compiler's documentation or source.

| Compiler | How a lambda's `Some`/`Just` goes away | Trigger | An unknown function value |
|---|---|---|---|
| GHC | `mapMaybe` is rewritten by RULES to `foldr`/`build` and `mapMaybeFB` is `INLINE`; case-of-known-constructor removes `Just` (`ghc-internal` `GHC/Internal/Data/Maybe.hs`) | rules, pragmas | boxed: CPR gives an unknown callee no signature ("we don't know anything about `g`", User's Guide, `-fcpr-anal`) |
| OCaml flambda1 | a recursive function is specialised on an invariant argument: "f is specialised to the constant closure print_int" (manual, Flambda §specialisation) | heuristic, `[@specialise]` | boxed: "indirect calls … will still cause boxing" (flambda2 `docs/unboxed_params.md`) |
| Lean 4 | `@[specialize]` marks function parameters fixed in recursion (`.fixedHO`, `LCNF/SpecInfo.lean`); copies cached per module by key (`LCNF/Specialize.lean`); `simpCasesOnCtor?` folds a case on a known constructor (`LCNF/Simp/Main.lean`) | attribute | not copied |
| Swift | the closure-specialisation pass clones a callee taking a closure, passes the captures as extra arguments, only if the closure is called in the callee, to depth 2 (`SwiftCompilerSources/.../ClosureSpecialization.swift`) | automatic | `Optional` is a value type, never on the heap |
| Rust | each closure has its own type (Reference `[type.closure.intro]`), so `filter_map` is monomorphised per closure (rustc-dev-guide, Monomorphization) | type system | `Option` is a value; through `dyn Fn` no inlining, but no heap |
| MLton | closure conversion by defunctionalisation: a function value is an element of a sum type whose variant says which function it is (`doc/guide/src/Closure.adoc`, `ClosureConvert.adoc`); `KnownCase` simplifies a `Case` whose constructor is known (`KnownCase.adoc`) | automatic | a call dispatches over the known set of functions |

**Where they diverge.** GHC and OCaml inline the combinator; Lean, Swift, flambda1 and Rust copy
it per function argument; MLton turns every function value into a known set. Among the compilers
that heap-allocate an option, none changes the return convention of an unknown call: GHC's CPR and
flambda2's unboxed returns need a known callee. Sprout does have one such convention, for effect
operations (§7, alternative R). This design copies: Sprout's combinators are recursive, which rules
out inlining alone, and `specialise.run` already makes copies on the typed tree.

## 4. Design

### 4.1 Where it runs

A new pass after `specialise.run` and `scalar_copies` (`compiler.sprout` `lower_passes`), on
the typed tree. There a call `TCall(TVar "list_filter_map", [TLambda …, xs])` still holds the
callee's name and the lambda's body; lambdas are lifted later, in `ast_to_ir.translate_lambda`.
CPR worker collection (`build_worker_plan`) runs after all three, so it sees the copies with no
change. It runs after dictionary copies so that a lambda inside a `$spec_` copy already carries
concrete evidence.

It runs after `scalar_copies` because a function value at a scalar type is first retargeted to
its scalar copy: `list_map(vec_from_list, xss)` at Int passes `vec_from_list$Int`, so the copy
`list_map$fn_0_vec_from_list_Int` binds a concrete creator and its body keeps the NOSCAN write
(pointer-free-vectors-v0 §4.2). Run the other way round, the copy of `list_map` keeps `list_map`'s
generic signature, the creating type variable is hidden behind it and `scalar_copies` no longer
sees the `Vec Int`. The copy name is the bound function's sanitised name, so a user function whose
sanitised name equals a scalar copy's (`main.build$Int` and `main.build_Int`) is declined with
`name` (fixture `scalar_copy_names`).

### 4.2 What gets a copy

A call `g(a_1, …, a_n)`, admitted as a whole chain (§4.4), where:
1. **`g`** is a top-level `TFnDecl`: not a method, an operation or an `extern`.
2. **The argument** `a_i` is a known function: a `TLambda` literal, or a `TVar` naming a top-level
   function that is not bound locally anywhere in `g`.
3. **The parameter** `p_i` is used in `g`'s body only:
   - called, `p_i(args)`, with exactly as many arguments as the lambda has parameters (or the
     named function's declared arity). A count that differs, which a closure call checks at run
     time (`sprout_closure_arity_check`) and a direct call cannot, declines the call; or
   - passed as an argument at some position `j` of a call to a function `h` whose parameter `j`
     meets this rule in turn (`h` may be `g`, and `j` may differ from `i`, as in `range_fold`).

   Stored, returned, captured by a lambda or passed anywhere else, it declines.
4. **The lambda body** holds no forwarded evidence (`spec_keys.ev_has_forward` on every `TDict`
   and `TMethodRef`). A lambda that dispatches through the enclosing function's dictionary cannot
   become a constraint-free function. Inside a `$spec_` copy the evidence is concrete, so this
   declines only generic bodies, which DCE drops when nothing reaches them.
5. **The captures** (the lambda's free locals) are not `local`, `once` or `borrowing` bindings,
   not bound by a pattern over such a binding, and not of a type `linear_check` treats as linear
   (`ast.ctors_multiplicity`, constructor bounds included).
6. **The lambda's effect row** is closed: a set of labels with no effect variable.

A callee with two function parameters (`list_fold_while`) is keyed on every position whose
argument is known. An unknown one stays a closure parameter of the copy.

`fnspec` declines further, each with a trace reason: a named function with class constraints
(`constrained`; inference already wraps such a function in a lambda, so this is a guard); two calls
that share a holder, position and callee (`ambiguous`); a copy name an earlier key holds (`name`);
and the budgets of §4.4 (`budget_g`, `budget_p`). A local that shares a named function's name
cannot capture the direct call in a copy: the bundler renames a local that equals a prelude name,
and every other top-level name is module-qualified.

### 4.3 The copy

1. **Lift the lambda**, once per lambda site, to a top-level function `<holder>$lam<k>`. `<holder>`
   is the IR name of the declaration holding the lambda, `$spec_` suffix included, and `<k>` the
   lambda's ordinal within it. Adding a site elsewhere renumbers nothing.
   - Its parameters are the captures, then the lambda's parameters. The captures are the
     distinct free locals, sorted by name (`fn_admit.Known.captures`); the lifted function, the
     copy and the call all read that one list, so their orders cannot differ. A capture keeps
     its name: the body already uses it.
   - Every parameter, capture or the lambda's own, gets mode `borrowing`, so none is in the owned
     set and in-place reuse never fires on a cell the caller still holds, such as a list element
     `list_map` passes. A closure body has no owned parameters today (`closure_tx_env`); a
     top-level function owns its default-mode ones (`owned_param_ssas`), so without this the move
     would turn reuse on (`docs/linear-reuse-v0.md`).
   - Written types: a parameter is annotated with its inferred type when that type is closed, and
     left unannotated otherwise. Unannotated is rooted conservatively, which over-roots a scalar
     but never under-roots a pointer. The price, measured on the BFS shape: one unannotated scalar
     capture costs about 4 ms of 155 (2.6%): `fm_lambda_gen` against `fm_lambda_tag` (the same
     holder written at `tag: Int`), by minimum wall time, higher in all nine sets (1.3 to 8.5 ms).
     Above the noise of the minimum, not resolved by the medians under load; the rest of the 8 to 11 ms
     the variant is slower than `fm_lambda` is the extra capture and its comparison
     ([bench/results-2026-12-27-fnspec-s3.md](../bench/results-2026-12-27-fnspec-s3.md)). The
     compiler pays none: the trace has no `unannotated` line for any of the 266 calls admitted
     there. The trace names each lambda's unannotated captures
     (`[fnspec] unannotated <lambda>: <names>`); a capture of a function type is one, whatever its
     type (`fnspec.closed` is false for every function type), so it is named too.
   - Written effects: `Just(labels)` from the lambda's row, `Just([])` when it is pure. A missing
     row on an effectful lambda would read as pure to BCE (`bce.sprout`, unsafe-call graph) and
     `rec_inline.pure_name`.
2. **Copy `g`** as `g$fn_<binds>`, named by its key: `<i>_<f>` per bound position, joined by
   `_`, with every character of `f` outside `[A-Za-z0-9_]` written `_`, since no `.` may follow
   the `$` (`fnspec.copy_name`, `fnspec.sanitise`). A name an earlier key holds declines the later
   key. Parameter `p_i` is replaced in place by one `borrowing` parameter per capture,
   `$c<i>_<name>`, the capture's raw name. `g` binds no name that starts `$c` (the bundler's
   renames start `$l_`), so a capture `x` cannot be shadowed by `g`'s own `Cons x rest`; `i` keeps
   two bound positions that capture one name apart. The name is not sanitised, which would merge
   the bundler's `$l_x` with a local `_l_x`. A parameter is annotated by the rule of §4.3.1.
3. In the copy, rewrite `p_i(args)` to `<holder>$lam<k>(caps…, args)`, and a pass-through
   `h(…, p_i, …)` at position `j` to the copy for key `(h, j ↦ f)` with the captures in place
   of `p_i`. A self call becomes a call of the copy.
4. Point the original call at the copy, passing the captured values. They are evaluated at the
   call, where the closure would have been built, so evaluation order does not change.

No type variable of `g` is substituted, so `g`'s own parameters keep their rooting kinds. That is
the trap `docs/specialisation-v0.md` §4 avoids by substituting only constrained variables.

CPR then fires as it does for any direct call: `list_filter_map_go`'s arms pass
`tier2_worker_shape`, and `<holder>$lam<k>`, whose body type is `Maybe T`, passes
`cpr_result_known`. The `Just` goes away when the lambda's body ends in a constructor or a
chainable call; any other tail is built and repacked, as in a named function.

### 4.4 Keys, admission and budget

- **Key.** `(g, [(i, f_i)])`, where each `f_i` is a top-level name or a lambda site
  `<holder>$lam<k>`. Two dictionary copies of one generic function have different holders, so
  their lambdas, which carry different evidence, never share a copy. A named function shares one
  copy across call sites.
- **Admission by chain.** Before a call is rewritten, its whole pass-through chain is checked: every
  `h` it reaches meets §4.2, and the chain fits the depth limit and the budget. If any link fails,
  the call is declined at its root. A copy never holds a pass-through to an uncopied function,
  because it has no closure to pass.
- **Depth.** At most `D` = 3 functions in a chain. A chain's depth is counted on the strongly
  connected components of the pass graph: a component weighs the functions in it, since copying
  a cycle copies all of them. `list_filter_map` is 2 deep; `mutvec_sort_with` is 5 and declines.
  §10: 3 admits 98.8% of the sites the other rules admit.
- **Budget.** The node count of everything copied (`fn_admit.FnInfo.nodes` counts a body). It is
  capped per chain at `B_g` = 200 nodes, which no admitted chain in §10 exceeds, and per program
  at `B_p`. Copying every admitted call grows the compiler by 15% of its nodes (§10), against the
  2% binary growth §6 accepts, so `B_p` binds. S2 set `B_p` from text bytes per copied node, on
  calls without captures: 12.9 bytes. Calls are admitted in a fixed order: sites in a
  self-tail-recursive function first, then by chain size, smallest first, ties by bundle order and
  source order. The copies are deterministic, and a cap keeps the loops. Over budget, a call is
  declined and counted. `B_g` is `fnspec.max_chain_nodes`. `B_p` is a share of the program's live
  nodes, `fnspec.program_share` = 273 parts per ten thousand (2.73%; live nodes as the census's
  `program_nodes`), and never less than `B_g`: a small program's share is under one chain.
  - S2, no captures: the cap admits 275 of the compiler's 586 copyable calls, the hot ones first,
    and its 12.9 text bytes per node added make 1.6% growth of the compiler's code. Measurement
    and the arithmetic:
    [bench/results-2026-12-26-fnspec-s2.md](../bench/results-2026-12-26-fnspec-s2.md).
  - S3, captures: the same share admits 266 of 1,195 calls and adds 4,379 nodes. Bytes per node
    added are 11.3, `__text` grows 1.49% and the binary file 2.07%. At 11.3 the 2% would allow a
    share of 310; it stays 273.
    [bench/results-2026-12-27-fnspec-s3.md](../bench/results-2026-12-27-fnspec-s3.md).
  - S4, on by default, `scalar_copies` before `fnspec`: 270 calls admitted, 4,480 nodes added,
    `__text` grows 1.49% and the stripped binary 1.78%; the share stays 273.
    [bench/results-2026-12-27-fnspec-s4.md](../bench/results-2026-12-27-fnspec-s4.md).
- **Switch.** The `opt_config` pass `fnspec` is on by default since S4 (it was off in S2 and S3);
  `SPROUT_OPT_OFF=fnspec` turns it off. S2 re-added the default-off set and `SPROUT_OPT_ON`,
  which specialisation-v0 M1 had and M2 removed, with M1's guard that `just refresh-seed`
  refuses to run while either is set. S4 removed both again, as M2 did, and the guard keeps
  only `SPROUT_OPT_OFF`.
- **Keys and code.** The key scheme is new: `spec_keys` keys by evidence text and its callee table
  holds constrained functions only. Its worklist shape is reused, but not its code. BACKLOG
  "Fold the scalar-copy key into `specialise`'s key" already counts two schemes. This is a third,
  and S2 records that in the entry.

### 4.5 Interaction with existing passes

- **`scalar_copies`** runs first (§4.1): a function argument at a scalar type is its scalar copy
  when `fnspec` sees it, and the copy binds that. The copies `fnspec` makes come after it, so
  `scalar_copies` never sees them: a lambda lifted by `fnspec` is not copied per scalar. A lambda's
  type variables are not written into the copy under the caller's names, so no variable is named
  twice.
- **Linearity** is checked before this pass. §4.2.5 keeps linear and borrowed captures out, and
  §4.3.1 makes every capture `borrowing`, so the checked program and the copied one agree on
  ownership.
- **Effects.** The lifted function's row is the lambda's (§4.3.1). The copy's row is `g`'s with
  its effect variables bound by the call, as at any call.
- **Rooting.** A capture moved from a closure word to a parameter is rooted as a parameter: by its
  written type when annotated, conservatively when not.
- **Compile cost.** Two quadratic costs came out only with the pass on by default, and both are
  fixed.
  - `fn_admit` numbered each lambda by counting the lambdas in the callee and the earlier
    arguments at every call, a walk of each subtree. A list literal is a chain of nested calls, so
    each element was counted by every call above it, and the analysis was quadratic in the length of
    such a chain. The count is now read off the traversal. Numbers: `docs/gates.md` §Compiling one
    long block, "`fnspec` was a fourth".
  - `ir_rooting`'s may-trigger summary moved one call edge per round, so a chain of k functions
    that do not allocate took k rounds, and the admitted copies lengthen such chains. It is now one
    reverse-edge walk from each function that triggers a collection (`ir_rooting.solve_may`).
    Numbers: `docs/gates.md` §Compiling many functions.

## 5. Impact

- **Syntax, semantics, typing, diagnostics:** none. A program that declines (§4.2) compiles as
  today, closure call and run-time arity check included.
- **Code size:** bounded by `B_p`, and measured on the compiler binary and the examples.
- **Compatibility:** none. Only allocation and call shapes change.

## 6. Plan

Each stage is one PR, tests first. The acceptance numbers are fixed when this doc is approved:
- the S0 bench's BFS case closes at least half the gap to direct recursion;
- the compiler binary grows at most 2%, on `__text` and on the stripped binary, each.

- **S0 bench.** Add `bench/fn_args/`:
  - a BFS-shaped neighbour filter through `list_filter_map` with a capturing lambda, against
    direct recursion over `match`, rebuilding the §1 measurement from its description;
  - one `list_fold` with a lambda, against a hand-written loop.

  Record numbers on master. The collections-surface re-measure (BACKLOG,
  `bench/generic_vs_concrete/`) is a different bench and stays open.
- ~~**S1 census.**~~ Landed: `--phase fn-census` and `--phase fn-keys`, with the §4.2 rules in
  `fn_admit`, which S2 calls. Results and the `D` and `B_g` it set: §10.
- ~~**S2 named functions and captureless lambdas, default off.**~~ Landed: `fnspec`
  (`SPROUT_OPT_ON=fnspec`), `fnspec-gate` and the `fnspec` mode of `spec-corpus-check`. It set
  `B_p` (§4.4); the bench and the compiler's growth with the pass on:
  [bench/results-2026-12-26-fnspec-s2.md](../bench/results-2026-12-26-fnspec-s2.md).
- ~~**S3 captures, default off.**~~ Landed: `fnspec` copies calls whose lambda captures plain
  locals, with tests for captures of each rooting kind, a capture named like a parameter or pattern
  variable of `g`, a bundler-renamed local beside a local named like its rename, a rebuild of a
  capture (the borrowing premise) and `SPROUT_GC_STRESS=1` (`tests/fnspec_fixtures/cap_*`,
  `decl_captures`). It priced the over-rooting of unannotated captures (§4.3.1). The BFS-shaped
  `fm_lambda` pair closes 85% to 102% of its gap to direct recursion, and `__text` grows 1.49%
  (the binary file 2.07%):
  [bench/results-2026-12-27-fnspec-s3.md](../bench/results-2026-12-27-fnspec-s3.md).
- ~~**S4 flip.**~~ Landed: `fnspec` runs unless `SPROUT_OPT_OFF=fnspec`, and `SPROUT_OPT_ON` is gone.
  The pass runs after `scalar_copies` (§4.1). With that order the BFS-shaped `fm_lambda` pair
  closes 89% of its gap in one run of 3 rounds, at a load average of 14; before the reorder it
  closed 84% to 124% in six runs. `__text` grows 1.49% and the stripped binary 1.78%, with
  `program_share` still 273. `test-stdlib-compiler-stage1` passed with the pass on and off before
  the reorder. The `scc-cost-gate` floors and ceilings were re-derived, and two
  quadratic costs the flip exposed were fixed (§4.5, Compile cost):
  [bench/results-2026-12-27-fnspec-s4.md](../bench/results-2026-12-27-fnspec-s4.md).

**Docs on landing**, all done:
- ~~delete the BACKLOG P3 entry "A `Maybe` returned by a lambda is boxed"~~;
- ~~`docs/specialisation-v0.md` §2 points here~~;
- ~~`docs/compiler-internals.md` gets a section on copies at function arguments~~;
- ~~`docs/gates.md`~~.

## 7. Alternatives

| Layer | Option | Why it loses |
|---|---|---|
| Caller | Write direct recursion over `match`, as the 335 ms run did | Moves the cost to every user and contradicts `docs/idiomatic-sprout.md`, which recommends the combinators |
| Function | Inline small combinators before CPR (`rec_inline`) | The `_go` helpers are recursive, so inlining the wrapper leaves `match f(x)` in place. `rec_inline` also refuses `local` parameters, generics and lambdas |
| Function | Collapse pure forwarders (`fwd`, [forwarder-retarget-v0.md](forwarder-retarget-v0.md)) | Removes the wrapper hop, not the closure call in `_go` |
| Representation (R) | Give a closure whose result is a width-2 ADT a second, unboxed entry point, as handler frames have for effect operations (`IRPerformUnboxed2`) | It would cover non-literal function values with no copies. But every closure would need the second word or a header flag, along with closure creation, the static closures, the arity check and the GC walk; a closure built without the twin needs a fallback at every call. A handler frame knows its operation's result type when the frame is built; a closure parameter `local a -> Maybe b` does not know which closure arrives. Kept as the route for non-literal values if S1 shows they dominate |

## 8. Later

- **The generic surface** (`fold`, `map`, `filter_map`, `count`, `member`, `any`) needs concrete
  method evidence resolved to the instance method in this pass, instance methods admitted as `g`,
  and a depth of 4. `count` and `any` also need a `local` capture admitted (§4.2.5) and a parameter
  captured by a lambda passed on (§4.2.3). The consumers built on a fold, `count` and
  `member` among them, cost 1.6 to 2.5 times a hand-written loop per element
  (`docs/collections-surface-v0.md` §4).
- **Captures that are `local`, `borrowing` or linear**: the rule for carrying the mode into the
  copy, with a test per premise of `docs/linear-reuse-v0.md`.
- **Open effect rows** on the lambda.
- **A call that forwards a bound parameter and is an admitted lambda site.** Inside a copy it keeps
  the lambda as a closure: `fnspec.rw_top_call` consults the admitted sites only when no bound
  parameter is passed. Specialising it needs `key_closure` to build a merged key. The lifted
  lambda is still charged to `B_p`. On `compile_driver.sprout` none is wasted: all 76 lifted
  lambdas are defined and called, and none of the 216 functions that hold an admitted site is
  itself copied, so no site there is one.

## 9. Automatic or annotated

Automatic, as for dictionary copies (`docs/specialisation-v0.md` §9): the program is whole and the
pass needs no syntax. Lean uses an attribute because its library is large and copies are made per
module. The budget is what keeps growth bounded here; §10 shows it binds.

## 10. Census (S1)

`--phase fn-keys` over 591 files: `examples/`, `bench/`, `tests/stdlib/` and
`stdlib/compiler/compile_driver.sprout`, at the commit that adds this section. Each run counts the
whole program, prelude included, so the rows are deduplicated by holder, position and argument.
A site counts when any run reaches it from `main`: 4,316 of 4,463 function-typed arguments.
Sites in instance methods and top-level `let` values count, and so do `() -> T` arguments.

| Argument | Callee | Verdict | Arguments |
|---|---|---|---:|
| lambda | top-level | ok | 1,491 |
| named | top-level | ok | 670 |
| lambda | top-level | escapes | 731 |
| named | top-level | escapes | 549 |
| parameter | top-level, other | — | 451 |
| other | any | — | 98 |
| any | class method | — | 158 |
| lambda, named | other callee | — | 68 |
| lambda | top-level | capture | 53 |
| lambda, named | top-level | depth (> 3) | 27 |
| lambda | top-level | evidence | 15 |
| lambda, named | top-level | effects | 5 |

- **Depth** of the 2,188 ok-or-too-deep chains: 1 for 413, 2 for 1,720, 3 for 28, 4 for 5,
  5 or more for 22. `D` = 3 admits 2,161.
- **Chain size**, copied nodes plus the lambda: 68 at most 10, 591 at 11–25, 1,296 at 26–50,
  161 at 51–100, 67 at 101–200, and 5 above 200, all `mutvec_sort_with` chains of depth 5, which
  `D` declines. `B_g` = 200.
- **Reach.** `list_map` (522), `list_fold` (465), `list_filter` (119), `list_filter_map` (99),
  `range_fold` (86) and `list_flat_map` (85) take most ok sites. 86 ok sites are in a
  self-tail-recursive function, both of `bench/fn_args/`'s among them.
- **Escapes** come from the generic surface after dictionary copies: `find_map`, `any`, `find`,
  `fold`, `all` and `count` at `List`, `map` and `and_then` at `Maybe` capture their function
  parameter in an inner lambda (§8). `task_spawn`, `task_fork` and `unsafe_with_ptr` store theirs,
  correctly.
- **Growth.** On the compiler, the 2,042 keys copy 27,226 nodes against 185,174 live ones (15%),
  both counted on the specialised program before lowering. The lifted lambdas' 4,558 nodes move
  rather than grow. Most keys are a wrapper and its helper, `list_map` + `list_map_go` and
  `list_fold` + `list_fold_go`, at about 23 nodes a pair.
