# Record scalar replacement: inline record builders, split record lets (v0)

Status: stages 1 to 3 landed (stages 1 and 2 in PR #915; stage 3, §9: `if`/`match` in callees,
branch builders, the re-split of a record field, in PR #962); §10 (do-step lets, struct extern
arguments) landed after; the rest in §8.
Issue #913. A compiler optimisation: no syntax, semantics, typing or diagnostic change, so
nothing here is normative and `docs/spec-v0.md` is untouched.

## 1. Problem

A record built and consumed at once is heap-allocated. `stdlib.linalg.vec3.Vec3` is
`(x: Double, y: Double, z: Double)`; every `vec3` op builds a fresh one. Stage1 IR today
(`--emit-ir`, verified):

- `vec3.add(a, b)` loads 6 fields with `sprout_field`, then calls `vec3.new`, which calls
  `sprout_alloc_obj(16, 3)` and stores 3 words.
- uncharted-suns `loam/quat.sprout`:
  ```
  q_mul(a, b) = Quat(w = (a.w * b.w) - vec3.dot(a.v, b.v),
                     v = vec3.add(vec3.add(vec3.scale(a.w, b.v), vec3.scale(b.w, a.v)),
                                  vec3.cross(a.v, b.v)))
  q_rot(q, u) = let t = vec3.scale(2.0, vec3.cross(q.v, u))
                in vec3.add(vec3.add(u, vec3.scale(q.w, t)), vec3.cross(q.v, t))
  ```
  `q_mul` allocates 5 `Vec3` and keeps 1; `q_rot` allocates 6 and keeps 1. Each intermediate is
  held in a GC root across the next call.

Shipped scalar replacement (`scalar-replacement-v0`, `arg-cpr-v0`) covers tuples and width-2
ADTs consumed by `match`. Records are consumed by `.field` and by being passed on, and
`cpr_result_known` rejects every record, so none of it fires.

**Measured.** Local bench (2M iterations of `q_mul` + `q_rot`, `-O2`, stage1): boxed 400–495 ms,
hand-expanded 110–119 ms, identical output. uncharted-suns `bench_body_stack.spr`: 281 µs boxed,
194 µs with those two hand-expanded (issue #913).

## 2. Goals and non-goals

Goals:
1. `q_mul` and `q_rot`, unchanged, allocate only the records they return.
2. Local bench within 15% of hand-expanded; uncharted-suns bench at or below 194 µs.
3. No IR op, ABI, rooting or runtime change. Every rewrite is typed AST to typed AST.
4. Inline only where a record allocation goes away. No other call site changes.

Non-goals (follow-ups, each with a negative test):
- A general inliner.
- ~~`do`-block `let` (`TDoLetStep`). v0 handles `let..in` / `where` only.~~ (§10)
- ~~Splitting through `if` or `match`~~ (§9: a branch builder read by field splits through its
  branches; a result that escapes does not).
- Records that cross a call that does not inline, or are stored in a structure.
- Generic or constrained callees.

## 3. Alternatives, by layer

- **Caller:** hand-expand (the 194 µs figure). Loses: unreadable; every user learns a codegen rule.
- **Function, by field-wise worker copies** (`f$flat`, drafted and reviewed first). Loses: a
  second symbol per function that every router must agree on (the #631 class), and
  `cpr_result_known` rejects records, so the shared gate has to be rebuilt.
- **Function, by extending the do-block SRA map** in `ast_to_ir` (`translate_do`, `sra_core_eligible`)
  to records. Loses: it only splits a binding whose producer is a routable worker call, so it
  needs record workers anyway (the previous bullet).
- **Function, by a demand-driven inliner + let splitting** (this design). Costs code growth at
  sites where an allocation goes away; nowhere else.
- **Representation:** records as values everywhere (C/Rust structs; OCaml stores an all-`float`
  record flat). Loses: breaks the one-word uniform ABI that generics, the GC and the runtime use.
- **Pipeline, dropping callees inlined at every call site** (rejected, measured 2026-11-28).
  The experiment wraps `split_records_if` in a second `dce.elim_unreachable` in
  `ir_pipeline.compile_program_streaming` and counts `define` lines, with and without it. The
  compiler's self-compile emits 6671 functions with it and 6672 without (`spec_keys.close`);
  all 97 examples 5088 and 5091 (`records_demo`'s derived `Server` eq, `tui_files`'
  `zipper_at` and `zipper_to_display_col`); the `q_mul` bench 15 and 18 (`vec3.add`, `cross`,
  `scale`). Self-compile time: within noise. What goes dead is the few small builders a program
  reaches only through inlined calls, so a cheaper re-check of just those callees saves no more.
  Re-measure when the BACKLOG **`rec_inline` gaps** land: they inline more callees.

## 4. Design

New module `stdlib/compiler/rec_inline.sprout`, one entry `expand_program`, called in
`ir_pipeline.compile_program_streaming` **after** `dce.elim_unreachable` (the program is ~98%
dead before it; a builder that no longer has callers stays emitted, which costs only size).
Gated by `opt_config.Pass` `RecInline` (`rec_inline`, on by default), so
`SPROUT_OPT_OFF=rec_inline` turns it off for A/B and bisecting.

### 4.1 Eligible callee

A top-level `TFnDecl f` is *eligible* when all hold:
- the name need not be dotted: a prelude callee inlines too. The pass runs on any program,
  bundled or not, and does not lean on the bundler's local rename
  (`docs/prelude-name-identity-v0.md` §5): that rename leaves a `no_prelude` entry's own names
  bare, and an unbundled program has none. The walk keeps `locals`, every name a binder above
  the current point binds (declaration parameters, lets, match arms, lambda parameters, `do`
  steps), and every inlining decision goes through one lookup, `callee_at`, which checks two
  things against it. (1) The call target: a call of `f` where a local binds `f` is not a call
  of the top-level `f`, so it never inlines. (2) The copy's free names: each callee records the
  top-level names its prepared body reads, the call targets included and the calls already
  inlined into it too, and the call stays when any of them is in `locals`, since the copy would
  read the local. `splittable`, `builder_call` and `flat_arg` use the same lookup, so a let is
  expected to split only if its calls would be allowed. A let whose builder call stays is not
  flat (§4.2);
- every parameter and the return are annotated, and the annotations name closed types (no type
  variable); no parameter is a lowered dictionary (`__tc_`);
- pure: no effect row, or an empty one (`vec_wrappers.is_pure_decl`);
- not in a recursive group (`scc.call_graph`, the graph `scc.recursive_groups` indexes) and not
  mentioning itself;
- its result type is a non-linear single-constructor record, or `Int`/`Double`/`Bool`/`Char`.
  Never an ADT or tuple: CPR routes those by the shape of the call, and an inlined call is no
  longer a call;
- its body, after its own calls are prepared (§4.5), holds only the forms of §9.1 (stage 3 added
  `if` and `match`; lambda, `do`, tuple, range, dictionary references and record updates still end
  eligibility); at most `K = inline_limit = 192` nodes (§9.7).

A *builder* is an eligible callee whose tail, past its leading lets, is one `TRecord`; a *branch
builder* one whose tail branches into literals, variables and constants (§9.1).

A parameter is *field-only* when each occurrence in the body is the base of a `TGetField`, or an
argument at a field-only parameter of an eligible callee, or (§10) the whole argument at a struct
position of a struct extern. Computed callee-first, so
`length(v) = sqrt(length_squared(v))` and `length_squared(v) = dot(v, v)` both have `v`
field-only.

### 4.2 Demand-driven trigger

The walk carries a demand, `OnlyFields` (the value is only read by field) or `AsValue`, and a
set of *flat* variables: those bound by a let that is about to split.
- `let x = e in b`, where `e` is a record literal or a builder call and `x` is *splittable* in `b`:
  `x` is flat. Splittable (`splittable`) is a syntactic check on `b` that allocates nothing and
  does not depend on what inlines: every occurrence of `x` is a `TGetField` base or an argument
  at a field-only parameter of an eligible callee that gets every parameter. Walk order: `e`
  walks first, under `OnlyFields`; then `b`, with `x` flat only if the walked `e` ends in a record
  literal (past pass-made lets), since a builder call the budget kept from inlining leaves `x` an
  allocated result and nothing may inline on it; then the split (§4.4) runs on what the walk
  produced. A call in `b` that takes the flat `x` at a field-only parameter inlines by the
  next rule. This breaks the cycle "`t` splits iff `scale(q.w, t)` inlines iff `t` is flat"
  with one walk. A let that is not expected to split walks `e` under `AsValue`, and `x` is not
  flat in `b`.
- `f(args)` under `OnlyFields`, `f` a builder: inline.
- `f(args)`, `f` eligible, under either demand: inline if some field-only parameter `k` gets a
  *flat argument*: a builder call, a literal of a non-linear record, or a flat variable.
- Either way the inline needs the budget (§4.5).
- When `f` inlines, each argument that is not a variable or literal is let-bound first (§4.3).
  That let is an ordinary let: the walk decides its demand by the first rule, so a builder-call
  argument at a field-only parameter is walked under `OnlyFields` and its let splits, and any
  other argument is walked as a value.

Nothing else inlines. `dot(a.v, b.v)` stays a call (its arguments are field loads, not flat).
`add(a, b).x` stays a call (v0 does not fold a projection of a call).

### 4.3 Inlining a call

`f(a_1..a_n)` becomes the body with each parameter replaced:
- an argument that is a variable, a literal or a field read (`a.v`, §9.2) substitutes directly. This keeps a split variable
  visible to §4.4 (`scale(q.w, t)` puts `t.x` in the body, not `let v = t`);
- any other argument is let-bound first, in argument order, to a fresh `p_i$N`.

**Every binder in the copied body is renamed** to a fresh `$N` name per site; `N` is a pass-wide
counter and `$` cannot occur in a user identifier, so no copy can capture or be captured.
Arguments evaluate once each, left to right, before the body: the call's order. Inlined nodes
keep the callee's source positions, so a trap reports the same line as before.

### 4.4 Splitting a record let

`let x = e in b` splits when:
- `e`, after the walk, is zero or more lets then `R(f_1 = e_1, …)`, `R` a non-linear
  single-constructor record. Leading lets float out first:
  `let x = (let y = e0 in r) in b` → `let y = e0 in let x = r in b`. Safe because the floated
  binder is fresh (§4.3); a user-named inner let does not float and blocks the split;
- every free occurrence of `x` in `b` is the base of a `TGetField`, or an argument at a field-only
  parameter of a call §4.2 will inline. The walk is scope-aware: it stops below a pattern,
  lambda parameter or `do` step that rebinds `x`.

The split emits `let x$f$N$ri = e_f` for each field **in declaration order** (the order
`record_exprs_in_decl_order` lowers a literal in today), with a fresh `N` per split, and
rewrites each `TGetField x f` to `TVar x$f$N$ri` at the field's type. A lambda that read `x.f` now
captures the scalar; closure conversion handles it like any local. User lets split too
(`q_rot`'s `t`).

A chain of lets (or the steps of a `do`) is walked in one pass, not one let at a time: one scan for
every record let's variable, the walk of the values, then the decisions innermost first and one
substitution (§10.7). The decisions are the ones above.

### 4.5 Order and budget

Callee bodies are prepared callee-first (their own eligible calls processed) and cached. A callee
whose result is a record is prepared with `OnlyFields` demand, so a tail call to a builder inlines
(`vec3.add`'s tail `new(..)` becomes its record literal). Each caller body is walked once: §4.2
decides, §4.3 inlines, §4.4 floats and splits on the way back up.

The copy of an inlined body is walked again, so the callees it calls inline in turn, and a chain
of callees that each call the next several times grows exponentially: with `h1 = h0 + h0 + h0`
down to `h6`, one flat call to `h6` would become 3^6 copies of `h0`. Growth is therefore bounded
by a budget per declaration (and per instance method, and per callee preparation) of
`inline_budget = 512` nodes (§9.7). An inline spends the node count of the callee's prepared body;
a call the remaining budget cannot cover does not inline and stays a call. A let that expected the
call to inline then keeps a bare use, so its record stays boxed: always correct, and the budget
only costs the allocation it would have removed. `q_mul`, `q_rot` and `distance` fit.

A callee whose raw body exceeds `2 * inline_limit` nodes is not prepared: the walk shrinks a body
only a little (a split drops a record literal and its field reads), so it would stay over
`inline_limit` and be refused anyway.

### 4.6 What it does to the targets

`q_rot`: `t` is used as `scale(q.w, t)` and `cross(q.v, t)`, both field-only, so `t` is
splittable and `scale(2.0, cross(q.v, u))` is walked with `OnlyFields`: `scale` inlines (builder),
its `v` argument `cross(..)` inlines (builder under `OnlyFields`). The outer `add` gets the flat
`add(u, scale(q.w, t))` and `cross(q.v, t)`; both inline, and so does the outer `add`. Its tail
`Vec3(..)` is the one result. 6 → 1.

`q_mul`: the outer `add`'s arguments are builder calls, so it inlines, and so do both inner
`scale`s, the inner `add` and `cross`. `dot` stays a call. The final `Vec3` literal is the
`Quat` field. 5 `Vec3` → 1.

`vec3.distance(a, b) = length(sub(a, b))`: `length` is eligible, `v` field-only, `sub(..)` is a
builder: inlines, no allocation.

## 5. Prior art (verified against primary sources)

- HotSpot C2 (`src/hotspot/share/opto/escape.hpp`, `macro.cpp`): an object is `NoEscape` when it
  "does not escape method or thread and it is not passed to call. It could be replaced with
  scalar"; one passed to a call is `ArgEscape`. `PhaseMacroExpand::eliminate_allocate_node` runs
  `scalar_replacement` only for an allocation escape analysis left scalar-replaceable. This
  design's order is the same: remove the call (inline), then split.
- GHC: `-fcpr-anal` "enables the worker/wrapper transformation … to unbox the result of a
  function"; `-fworker-wrapper` covers "unboxing strict arguments" (user's guide,
  using-optimisation). The worker route §3 rejects.
- OCaml: "records whose fields all have static type float are represented as arrays of
  floating-point numbers" (manual, *Interfacing C with OCaml* §3.2). The representation route.

## 6. Impact

- Syntax, typing, semantics, diagnostics: none. Field values and arguments keep their evaluation
  order (§4.3, §4.4), so traps and effects happen in the same order with the same text.
  Linearity is checked in inference only; linear records are excluded.
- Code size: grows only where a split happens.
- Compiler self-compile: the compiler builds `SourcePos` and other small records, so expect some
  seed change, at sites where a record no longer allocates. Read the seed diff; run
  `rooting-cost-gate` and `scc-cost-gate`.
- Docs: this file as `docs/record-sra-v0.md`; `docs/opt-passes-v0.md` row; `opt_config`
  (`pass_name`, `pass_from_name`, `all_passes`, `implemented`); `docs/compiler-internals.md`
  pass list; `docs/prelude-name-identity-v0.md` §5 (a post-bundling pass now writes `$` locals);
  `scalar-replacement-v0` follow-ups.
- BACKLOG: narrow P2 **Unbox small fixed-shape numeric records** to what stays boxed; file
  `do`-let splitting and splitting through `if`.

## 7. Tests (written first, confirmed failing)

IR shape runs through the bundler (a fixture under `tests/`, `--emit-ir`). Capture by a local that
shares a top-level's name: `tests/conformance/run/rec_inline_local_shadows_top_level.spr` (a
`no_prelude` entry, where the names are bare) and, on typed ASTs of an unbundled program,
`tests/stdlib/compiler/test_rec_inline_pass.spr`.
- `q_mul`/`q_rot` copies: exactly one `sprout_alloc_obj(_, 3)` each, no call to
  `vec3.add/scale/cross`; `dot` still called. `distance`: no allocation.
- No change: a builder whose result escapes (`let v = add(a, b) in [v]`), `add(a, b).x`,
  `match g(add(a, b))` with `g -> Maybe Double` (still routes to `@g_worker`).

Behaviour, results identical with `SPROUT_OPT_OFF=rec_inline`:
- nested ops; a user let used twice; used under a lambda;
- shadowing: by a match arm, by a lambda parameter, **by a same-name let**
  (`let t = V(..) in let t = V(x = t.y, ..) in t.x`);
- a literal written out of declaration order whose fields trap differently;
- an effectful argument's order; a trap inside an inlined body reports the callee's line;
- nested callees past the budget (`h6` calling `h5` three times, down to `h0`): the result is
  exact and the caller's IR stays small (`b1-gate`, `fixture_rec_inline_blow.spr`);
- a `do` step that rebinds `t` hides it from the steps after it only (`fixture_rec_inline_do.spr`);
- a builder with an empty effect row `!{}` inlines.

Negatives (still a call): recursive, unannotated generic, constrained (dict param), effectful,
over `K`, a branch builder whose result escapes (`neg_if_tail`), linear record, partial
application. (`do`-let was a negative until §10.) Stage 3's tests are in §9.6. `specialise` runs
before this pass, so a constrained function called at a concrete type is a closed copy with no
dictionary and does inline; the constrained negative needs a polymorphic caller.

Then smoke shape, golden IR (read the diff), GC stress, reseed, `just dod`, bench.

## 8. Stages

1. ~~**Split only** (§4.4 without inlining): user `let`s bound to a record literal.~~ Landed.
2. ~~**Inliner** (§4.1–4.3, 4.5) on top: reaches `q_mul`, `q_rot`, `distance`.~~
   Landed. `q_mul`'s prepared body is over `K`, so it is not itself a callee. The bench ran
   (2M iterations of `q_mul` + `q_rot`, -O2, 9 interleaved runs, best/median) 374/383 ms with
   `SPROUT_OPT_OFF=rec_inline`, 125/127 ms with the pass, 104/104 ms hand-expanded. The compiler's
   self-compile time does not move outside noise (4.1–4.3 s either way; IR +0.15%). The gap is
   repeated `q.v` loads: `sprout_field` was an opaque call, so LLVM could not merge them.
   Declaring it `memory(read)` in the emitted IR gave 87.6 ms for both.
3. ~~`if`/`match` in callee bodies, branch builders, the re-split of a record field~~ (§9),
   ~~`do`-let~~ (§10). The rest, `with` updates, is the BACKLOG entry **`rec_inline` gaps**.
   The `q.v` reload gap is closed: field reads lower to an inline load, which LLVM merges. Same
   bench: 126/128 → 62/64 ms with the pass, hand-expanded 104/106 → 62/64 ms.

## 9. Stage 3: `if` and `match` in callees, branch builders, the re-split

Motivation, from a game's quaternion code: a callee with an `if` (`unit_of`, `v_norm`) or a
`match` (`weighed`) was refused, so a record built for it stayed on the heap; and a `Vec3` that is
a field of a split `Quat`, built by a call, stayed boxed.

### 9.1 Admitted forms

`body_size` admits: variables, literals, `TBinary`, `TUnary`, `TGetField`, `TRecord`, calls of a
top-level name, **`TIf`** and **`TMatch` with any number of arms and any patterns** (a let is a
one-arm match on a variable). A `match` or `if` costs its scrutinee or condition, every arm, and
one. Stage 3 left `K` and `inline_budget` as they were; §9.7 raised them. Still refused: lambda,
`do`, tuple literal, range, dictionary reference, record update.

An eligible callee's `Callee.builder` is a `Build`:
- `BuildLit R`: past its leading lets the tail is a literal of `R` (§4.1);
- `BuildBranch R`: the tail is an `if` or a `match` that is not a let, and every tail below it
  (through nested branches and one-arm lets) is a literal of `R`, a variable (a parameter, a local
  or a top-level constant such as `q_id`) or a field chain off one (`q_id.v`), with one literal at
  least, and the whole can be copied (§9.3);
- `BuildNone`.

A `BuildBranch` callee inlines like a builder, where its result is read by field (`OnlyFields`).
A `BuildNone` callee inlines only when a field-only parameter gets a flat argument
(`has_flat_arg`), and its result is built as written.

The walk carries its demand into the branches: under `OnlyFields` a builder call at the tail of a
branch inlines, so a prepared body's tails are literals, and a let's value after the walk is
branches that end in literals.

### 9.2 Copy safety: arm binders

`inst` renames every binder of the copied body to `y$N$ri`, one name per arm variable per copy
(`rename_pattern`, exhaustive over `ast.Pattern`: a variable, a constructor or tuple pattern, nested
to any depth; literals and `_` bind nothing). The new name replaces the old one in `env` for that
arm's body alone (`Rename`; the occurrence keeps its own type and position, since a pattern
variable has no type of its own). So:
- an argument that is substituted directly (a variable, a literal or a field read `a.v`) and
  mentions a caller variable `q` cannot be captured by an arm `| Just q -> ..`: the arm's `q` is
  `q$N$ri`;
- a parameter an arm rebinds is the arm's own there: `env` maps the name to the rename, not to the
  argument (`| Just v -> v * 2.0` in a callee that also has a parameter `v`).

`free_names` treats an arm's variables as bound in that arm only, so `captures` stays exact, not
over-refusing. `splittable` and `subst` already stopped below an arm that rebinds the variable
(`branch_splittable`, `subst_branch`); `walk_branch` already adds the arm's names to `Ctx.locals`.

A field read `a.v` of a variable is substituted for a parameter like a variable (`is_field_read`)
rather than let-bound: it is a load with no effect or trap, and a let of it (`let p = a.v`) would
turn into `let p = a$v` after `a` splits, a bare use that stops `a$v` splitting in turn.

### 9.3 Splitting through branches

`let x = <value> in b`, `x` read by field in `b` (or at a field-only parameter), is expected to
split when `<value>`, past pass-made lets, is a literal, a builder call of either kind, or an `if`
or `match` whose tails are such (`record_source`; a tail that is a builder call counts, since
walking the value under `OnlyFields` makes it a literal). It is split when the walked value ends
in literals and atoms (`split_value_cost`), with one literal at least, and `split_branch` can copy it.

**Prediction.** The expectation is made before the walk, so a builder call at a branch tail counts
as a literal only if it will inline to a tail a copy can repeat (`tail_builder_call`). Inlined at a
tail, an argument that is not a variable, literal or field read is let-bound in the arm
(`bind_args`), and a builder's own leading lets stay there; each is a one-arm match whose scrutinee
must be call-free. So every argument must be atomic, a field read or call-free (`flat_size`), and
the callee's own body must pass the non-soft tail check (`Callee.flat_tail`, computed once). A call
that fails this is not counted, so `let r = if c then mk(sqrt(a)) else mk(b) in r.x` keeps both
calls instead of inlining them and splitting nothing.

`split_branch` binds the scrutinee or condition once to a fresh `c$N$ri` / `s$N$ri` let, unless it
is a variable or literal, then binds one let per field `x$f$N$ri`, in declaration order, each the
same branches with every tail replaced by that field (`branch_field`): a literal's expression for
`f`, `v.f` for a variable or field chain `v`. The field's type is the one the first literal's
expression has. `branch_field` renames every arm variable and arm let as `inst` does (it uses
`inst` and `rename_pattern`), so each copy has its own names. An arm whose tail is `let t = e in
R(..)` has its lets copied into each field's branch.

**Order.** The original evaluates the scrutinee, the chosen arm's own lets, then the fields in
declaration order. The split evaluates the scrutinee once, then for each field in declaration order
the chosen arm's lets and that field. The arm's lets run once per field, so what a copy repeats is
restricted: the conditions, scrutinees and arm lets below the outermost may hold **no call**, only
variables, literals, field reads and arithmetic or comparisons (`flat_size`). Repeating that is
arithmetic: the same values, no trap the first run did not give, and a cost the budget sees. A
call stays where it runs once: in the outermost scrutinee or condition, which is bound once, and
in a field expression, which sits in one copy only. So the first trap is the original's: the
scrutinee's; else the arm let's, which sits in the first field's copy before that field; else the
first field's in declaration order. `fixture_rec_inline_branch_scrut.spr` ("scrut"),
`_prefix.spr` ("prefix") and `_fields.spr` ("x", with the literal written `y` first) pin it.

Why no call, even a pure one. Effect rows do not tell the whole story: `stdlib.linvec`'s `push`,
`set` and `pop` mutate in place behind `unsafe_pure` (`stdlib/compiler/bce.sprout` notes it), and
have no effect row. A copied call would run the mutation once per field
(`tests/stdlib/test_rec_inline.spr`, `grow`). And a call is unbounded in cost, which the node
budget cannot see. A field expression may hold a call of a pure top-level function (`copy_size`);
a lambda, `do` or constructor call is not moved at all (`neg_copy`).

**Budget.** A copy repeats the scrutinees, conditions and arm lets of the branches once for each
field after the first, and the literal field expressions once each, so the let spends
`(fields - 1) * skeleton_size` nodes of the declaration's budget; if that does not fit the let
stays. A branch builder inlined to be split is charged that too, up front (`Callee.split`,
`split_extra`), unless a flat argument already justifies the inline: a split the budget cannot pay
is not started, so no copy of the body is left behind.

**The reservation is held, not only checked.** `walk_call` walks the copy of a branch builder with
`budget - size - split`, so an inline inside the copy cannot spend the split's share, and adds the
split back to the budget it returns; the split spends it. `walk_let` does the same for a let whose
walked value is a branch: it computes the split's cost (`split_spend`, shared with `split_branch`),
and if the budget cannot pay it `x` is not flat, so no call in the body inlines on `x`'s account and
the let stays. Otherwise the body walks with the budget less that cost, which is handed back before
the split. A literal value costs nothing to split.

### 9.4 The re-split

After `split_let`, a field let whose value is itself a record source (a `Vec3` built by a call or
a literal, or a branch of them) and whose variable is read only by field or at a field-only
parameter is expected to split like a source let. When a field value is a record source,
`walk_let` walks the generated field lets (and the body under them; not the pass-made lets floated
out of the value) again, once, as source lets: the value walks under `OnlyFields`, and the rest,
which read it through a call that needed a flat argument, now inlines. A split inside that walk
walks its own field lets the same way.

That walk covers the new lets and the body under them, which the first walk did too, so a chain of
`n` such lets walked its scope `n` times (compile time quadratic in `n`). It runs only when what it
walks is no larger than the budget left (`rewalk_split`, `capped_size` stops counting once past the
budget, so the check is no dearer than that); otherwise the split stays plain. Each walk is at most
`inline_budget` nodes plus the inlines it spends, so a chain costs linear time. The walk is not
charged to the budget: charging the body's size too left the `blend` and `unit_read` trees short of
budget for their last inlines (`test_rec_inline_pass.spr`).

This ends. A step replaces a record-valued let by lets of its fields, whose values are
sub-expressions of the original (or per-field copies of its branches, which spend budget); the
record literals in a finite expression are finite, and each step removes one. A walk that finds no
field let to split does not walk again.

### 9.5 What it does not do

- `(q_conj(q)).w` stays a call: a projection of a call is not folded (§4.2).
- A result that escapes stays boxed and the call stays: a branch builder under `AsValue` is not
  split (`esc`, `esc_list`).
- A branch with a call a copy cannot repeat (effectful, a constructor) is not split.
- `r with (f = e)` is untouched: an update is not a callee-body form and not a record source.
- ~~`do`-block `let` is untouched.~~ It splits (§10).

### 9.6 Tests

Typed ASTs (`tests/stdlib/compiler/test_rec_inline_pass.spr`) and IR (`scripts/b1_gate.sh`,
`tests/b1_fixtures/fixture_rec_inline_gaps.spr`): `weighed` (a `match` builder) read by field has no
call, no record literal and one `match` per scalar field; `v_norm` (`if`, a constant branch) read
by field builds nothing; an arm-local let is copied; `blend` and the `unit_of` tree over
`sum_turns` lose every `vec3.add`, `scale` and `length_squared` call and build only what they
return; an escaping result keeps its call; a branch with a constructor call keeps its literal; arm
binders are renamed; the split reservation is held through the copy walk (`hold_split`) and the body
walk (`hold_body`), a nested re-walk over the budget is skipped (`rewalk_skipped`), and a builder
call with a call argument or a leading call at a branch tail is not counted (`arg_call`,
`lead_let`), each failing without its fix. Output equality (`tests/stdlib/test_rec_inline.spr`):
the same cases against the arithmetic written out, and the same text with `SPROUT_OPT_OFF=rec_inline`.

### 9.7 Choosing K and the budget

`K = inline_limit` and `inline_budget` were swept on uncharted-suns
`tests/loam/bench_body_stack.spr` (best of 8 interleaved runs, us per figure; consumer IR in
lines). The prepared bodies of `loam.quat.q_mul`, `q_rot` and `q_axis` fall between 160 and 192
nodes.

| K / budget | additive | full solve | +aim | +curl | IR lines |
|---|---|---|---|---|---|
| 64 / 256 (old) | 22.2 | 119.9 | 68.6 | 51.2 | 21.3k |
| 160 / 1024 | 21.7 | 118.8 | 68.5 | 48.8 | 31.2k |
| **192 / 512** | 20.6 | 110.1 | 59.2 | 47.2 | 35.2k |
| 192 / 1024 | 20.3 | 109.7 | 59.0 | 46.3 | 41.1k |
| 1024 / 16384 (every pure record callee inlines) | 20.3 | 107.3 | 57.8 | 45.9 | 51.6k |

A cap is a cliff: a callee just over K gains nothing, so 160 gains almost nothing over 64 and 192
gains most of what unlimited inlining gives. The budget moves little past 512. The 63 `examples/`
compile to the same IR line counts at every setting, the compiler's self-compile time does not move
(4.2 to 4.4 s), and the consumer's `clang -O2` time goes from 0.25 to 0.30 s.

## 10. Do-step lets and struct extern arguments

Closes BACKLOG **A struct extern argument that is not a literal is still built**, and the do-let part
of **`rec_inline` gaps**. A compiler optimisation: no syntax, typing, semantics or diagnostic change.

### 10.1 Problem

- A `do` step `let x = R(..)` (or a builder call) was never split, though `let..in` is: the shape
  every effectful function has stayed boxed.
- A struct extern (c-structs §4.5) takes the allocation-free flat shim only for a record literal
  written in the call. A record bound by a `let` and passed, or a builder call at the position, was
  built and read back by the record shim. The literal-in-call figure was 7.78 against 0.92 ns per call
  (c-structs §6.1); the let, do-let and builder paths cost as much as the record route (§10.6).

### 10.2 Design

- **Do-step lets.** `walk_steps` treats `let x = e` followed by steps as `let x = e in <the steps>`
  (`walk_let_step`): the walk, the split and its order and budget rules are `walk_let`'s, and the lets
  it makes come back as steps (the floated ones first, then one per field in declaration order). `x`
  is expected to split under `split_expected`, with the later steps as the body, scoped as
  `subst_steps` scopes them (a later `let`, `<-` pattern or arm pattern that rebinds `x` hides it from
  what follows). A use inside a lambda is a capture: a field read splits, the whole record is a bare use.
- **Struct sinks.** A call of a struct extern is a field-only consumer at each struct position: `x` as
  the whole argument counts like an argument at a field-only parameter (§4.1), so a parameter of a
  Sprout function that is only passed at struct positions is field-only too (`third(v) = probe_len(v)`
  inlines where it gets a flat argument). The position is known from the program's struct externs
  (`c_layout.struct_externs`, the set `ast_to_ir` marshals, passed to `expand_program`) and holds when
  every parameter is passed and no local has the extern's name. A literal of the position's type is read
  leaf by leaf, so `x` as a field of it, at a nested extern type's position, counts too.
- **The rewrite.** When `x` splits, `subst` rewrites each occurrence of `x` at a struct position to the
  literal `R(f_1 = x$f_1.., ..)` of its fields' variables, in declaration order, at the occurrence's
  position, with each field's type taken from the split value. It holds variables only, so it evaluates
  nothing; `ast_to_ir` takes the flat shim for a literal and builds no record. `subst` tracks binders
  as `splittable` does, so it rewrites exactly where `splittable` counted.
- **Builders at a position.** A struct extern call with a builder call at a struct position is
  rewritten `f(a, mk(b))` to `let p1 = a in let p2 = mk(b) in f(p1, p2)`: each argument that is not a
  variable, literal or field read is bound in argument order, as an inlined call's are, so arguments
  still evaluate once, left to right, before the call. The let of the builder then splits. A builder
  the budget refuses leaves a variable at the position: the record route, as before.

### 10.3 What stays built

A record with any other bare use (stored, returned, passed at a parameter that is not field-only,
captured whole); a builder refused by eligibility or the budget; a builder written as a field of a
literal at a struct position (`f(Outer(a = .., i = inner_of(..)))`: hoisting it would run it before the
fields declared before it); a branch written directly at a struct position (the same value let-bound
does split). Those two stay built only when no other struct position of the call holds a builder call;
when one does, `bind_sink_args` let-binds every non-trivial argument, left to right, and the bound
branch or literal splits too (`tests/stdlib/compiler/test_rec_inline_pass.spr`, `bl_branch_bound`,
`bl_nested_bound`). Also built: a struct extern used as a value (eta: the record shim); `x <- e` bind
steps; the record a struct extern returns. A record captured under a `_` partial application
(`probe_mix(v, 2, _)`) is a struct position of a full call in the lambda it desugars to, so it splits.
No width cap: a split record a lambda captures becomes one capture per field (LLVM's `argpromotion`
refuses more than three operands, to protect call ABI width; no call's ABI changes here).

### 10.4 Premises of the struct sink

- P1. A direct saturated call of a struct extern reaches `translate_struct_extern_call` and takes the
  flat route when a struct position holds a `TRecord` named as the position's type.
- P2. The set `rec_inline` reads is the set `ast_to_ir` marshals: both from `c_layout.struct_externs`.
- P3. No pass between `rec_inline` and `ast_to_ir` (BCE, Phase B) rewrites a `TRecord`.
- P4. A literal's name and the position's type are the same canonical record name.

If P1 or P2 failed, each use site would build its own record: N allocations where there was one, with no
error. `tests/target_flags/struct_sinks.spr` (`just test-target-flags`) reads the IR for it: a split
record used at two call sites and under a lambda emits no record and calls only the flat shim.
A linear record is never split (`record_entry`), as before.

### 10.5 Tests

`tests/stdlib/compiler/test_rec_inline_pass.spr` (typed ASTs): do-let splits (literal, builder, later
`let` and `<-` rebinding, after a `Maybe` bind, in a lambda, nested), and its negatives (whole capture,
non-field-only argument); struct sinks (`let..in`, do-let, two positions and a lambda, read and passed,
through an alias, a branching let, nested extern types, a Sprout `fn` named like the extern, value use, a
`_` partial, the `third` wrapper, builders with an effectful argument beside them, a budget-refused
builder, a builder nested in a literal or a branch at the position, alone and beside a builder), and a
local named like the extern (unbundled). `tests/extern_abi/struct_sinks.spr`: evaluation order and GC
stress; `just extern-abi-e2e` also builds it with `SPROUT_OPT_OFF=rec_inline` (at -O0) and expects the
same output. `tests/stdlib/test_rec_inline.spr`: do-let values.

### 10.6 Measurement

`bench/struct_call/bench.sh 9` on `StringView` (c-structs §6.1), median ns per call, before and after
(load average 13 to 25, read the ratios; `bench/results-2026-12-26-struct-sinks.md`):

| path | before | after | after / scalar |
|---|---:|---:|---:|
| `struct_let`: `let..in` record, passed | 8.62 | 0.83 | 0.99x |
| `struct_do_let`: do-step record, passed | 8.93 | 0.90 | 1.08x |
| `struct_builder`: `view(data, length)` at the call | 8.48 | 0.85 | 1.01x |

The general do-step split changes no IR in this tree: the compiler's self-compile and all 98 `examples/`
emit byte-identical IR (and the 80 golden IR files have 0 differences), so there is no do-step record
read only by field to split there; the self-compile time is unchanged (noise) and both cost gates report
the same object and arena-byte counts. The cases are the fixtures of §10.5.

### 10.7 Compile cost of the split on a long block

`walk_let` asked `split_expected` over the whole rest of the block for each record let, then `subst`
copied the rest: a block of N record lets, each read only by field, cost N^2 scans and copies. Each
binder also filtered `Ctx.flat`, a list, so the scans paid that per binder too: cubic. Profile (stage 1,
`sample`): 82% of a block of A's shape in `flat_without`, 7% in `cx_bind_names`, which the scans call at
every binder. Stage 1 `--emit-ir`, user seconds (median of 3) and allocation counts from
`SPROUT_DEBUG_ALLOC=1` (`sprout_obj`: exact repeats), one program per row: A is a `do` block of N
`let v_i = P(x = i, y = i + 1)` steps, each followed by `print` of its fields; B is N nested `let v_i =
P(..) in` read by field in a tail sum; C is A with `SPROUT_OPT_OFF=rec_inline`.

| shape | N | before s | before sprout_obj | after s | after sprout_obj |
|---|---:|---:|---:|---:|---:|
| A do-block | 250 | 0.99 | 37.3 M | 0.30 | 2.75 M |
| A | 500 | 6.72 | 267.6 M | 0.44 | 3.61 M |
| A | 1000 | 48.11 | 2065 M | 0.88 | 5.75 M |
| B `let..in` | 250 | 1.03 | 31.4 M | 0.88 | 13.1 M |
| B | 500 | 6.11 | 181.1 M | 2.37 | 44.7 M |
| B | 1000 | 33.28 | 1217 M | 11.45 | 169.6 M |
| C pass off (A) | 250 / 500 / 1000 | 0.18 / 0.24 / 0.51 | 2.7 M / 3.5 M / 5.6 M | same | same |
| B with the pass off | 250 / 500 / 1000 | 0.56 / 1.7 / 6.3 | 8.4 M / 26.0 M / 95.1 M | same | same |

On A the pass now costs what it costs off: 2.75 M against 2.71 M objects at 250, 5.75 M against 5.56 M at
1000. B is still above linear, and that is not this pass: with `rec_inline` off B allocates 8.4 / 26.0 /
95.1 M, quadratic from the passes after it (the BACKLOG entry for chained `let`s), and the split only
adds the scalar lets they then walk. The pass's own share of B is what `just rec-inline-cost-gate`
measures, with the later passes left out.

**The chain walk** (`walk_chain_let` for a `let..in` chain, `walk_do` for the steps of a `do`, both over
`walk_spine`) takes the same decisions, in the same order, as the one-let walk, and rewrites once:

1. One scan of the chain (`occ`, rule `Expect`) says, for every record let's variable at once, whether
   `split_expected` would say yes. `occ` carries an environment of the candidate variables in scope and
   shadows a name where it is rebound, as `splittable` did for one.
2. Forward, each link's value is walked with the same `Gen`, `flat` and held budget as `walk_let`
   gives it.
3. Backward, innermost first, each link is decided as `split_let` decides it. A literal splits when
   nothing after it holds a use of its variable that `subst` would refuse (`occ`, rule `Walked`; the
   refusals accumulate as the walk passes each link). A split is not rewritten then: it leaves its field
   lets and the variable they replace, and one scan of the finished chain (`sub_all`, which replaces
   every split variable at once) applies all the rewrites.
4. A link that splits through branches, or whose fields are record sources in turn, is done the old way
   (`back_barrier`): the part after it is rebuilt, the let is split by `split_let` and `rewalk_split`
   walks the result.

**Special binders.** The scans read `locals` for a name that heads a call (a callee, a struct extern) and
for the top-levels a callee reads (`captures`): `Ctx.special` holds those names. The batched scan of a
record let's variable `x` has `x` itself in `locals` below the let, which `split_expected` does not, so the
two disagree when `x` is special (`let base = mk(n) in addb(base)`, where `addb` reads the top-level `base`:
`split_expected` says yes, the batched scan no, and the answer decides whether `mk(n)` is walked as fields).
Every other binder is in `locals` in both at the same places, a special one that binds no record let too.
So a record let with a special variable is decided alone: `prescan_go` asks `splittable` of its body once,
keeps it out of the batched scan's variables, and `forward` gives the link `RBarrier`, which `back_barrier`
does as the one-let walk does (assemble what follows, `split_let`, `rewalk_split`). A chain with S such lets
costs S scans and assemblies of the rest of the block more, so linear for a bounded S. Before this, one
special binder anywhere in a chain sent the whole chain to the one-let walk, quadratic in the lets before
the last of them. The bundler renames a local named like a prelude value or an extern (`$l_` prefix) and a
program's own functions are dotted, so a bundled program has no special binder; only an unbundled one does
(the typed ASTs of `test_rec_inline_pass.spr`, `tests/stdlib/compiler/test_unbundled_main.spr`).

`Ctx.flat` is a `Set`, so a binder removes its name in log time. The output is the one-let walk's: all of
`tests/stdlib/compiler/test_rec_inline_pass.spr` and `tests/stdlib/test_rec_*.spr` pass unchanged, and the
compiler's self-compile, all `examples/` and the corpus of §10.5 emit byte-identical IR. The special-binder
cases (record lets named like a callee at the start, middle and end of a chain, two of them, a scalar one) are
the `sb_*` functions of `test_rec_inline_pass.spr`, with the results of the one-let walk.

**Guard.** `just rec-inline-cost-gate` ([gates.md](gates.md) §Splitting record lets): the pass alone,
over a `do` block and a `let..in` chain of N record lets at N = 100, 200, 400, and an unbundled chain with
two special record lets. Per record let: 316 / 287 / 398 objects and 13.7 / 12.3 / 18.2 KB of arena (`do` /
`let` / special), growth 104/100 at 2N. The same gate on the one-let walk reads 156 K objects per let at the
first size and 380/100 growth, and 25 K and 205/100 on the special chain. Real code is far from
this: the 98 examples and the compiler show no change in compile time (§10.6).
