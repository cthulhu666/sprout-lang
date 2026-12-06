# `OrdMap`: an ordered map with any `Ord` key (v0, 2026-12-04)

**Status:** approved 2026-12-04 for stages 1a, 1b and 2. Not normative until stage 3 lands in
[spec-v0.md](spec-v0.md). The design for the `BACKLOG.md` P2 **`Dict`/`Set` take only `String`
keys**; if stage 3 lands, it withdraws [sorted-dict-v0.md](sorted-dict-v0.md).
A hash map is a later, separate design (§11).

## 1. Problem

`Dict v` and `Set` are a C persistent AVL tree (`Map v`, `bst_get`/`bst_insert_node` in
`runtime/sprout_runtime.c`) keyed by `strcmp`. Keys must be `String`:

- An `Int` key costs an `int_to_string` per access, and `dict_entries` lists `"10"` before `"9"`.
  6 of 31 LeetCode survey problems paid for this (`docs/leetcode-survey-2026-10-27.md`).
- Tuple, `Char` and user-type keys must be encoded into a string by hand.
- Nothing generic over the key can be written: `get_or`, `update`, `frequencies` and `group_by`
  wait on this.

The C tree cannot compare a generic key without calling Sprout's `compare` per step. A
pure-Sprout tree can, and specialisation (landed 2026-11-02, `docs/specialisation-v0.md`) turns
`compare` at a known flat key type into a direct call.

[dict-representation-v0.md](dict-representation-v0.md) §2 ruled out moving `Dict` to Sprout "as it
is", because it keeps every C cost and adds Sprout's. Specialisation removes the dictionary cost
but not the per-step ones: each `match` calls `sprout_tag` (`ir_lowering.sprout`), and `compare` at
`String` is a call to `str_compare` around `strcmp`. `Dict` is 19.8% of a self-compile, so a tree
R times as slow costs about 0.198 × (R − 1). Stages 1b and 2 measure R before anything relies on
it, and §6 fixes the bound first.

## 2. Goals and non-goals

Goals:

- `OrdMap k v where Ord k` and `OrdSet a where Ord a`: persistent, sealed, O(log n) lookup, insert
  and remove, iteration in ascending key order **by promise**.
- If stage 2 passes: `Dict` and `Set` become this tree, the C map and its externs are deleted, and
  every caller migrates once.

Non-goals:

- A hash map (§11).
- New literal syntax. `{foo: 1}` takes an identifier and desugars to `dict_set("foo", …)`
  (`collect_dict_entries`, `desugar_dict_entries` in `parser.sprout`), so literals stay
  `String`-keyed. Allowing expression keys would silently turn `{foo: 1}` into the variable `foo`.
- Making the compiler faster. It must not get slower (§6).

## 3. Prior art

Checked against source, 2026-12-04:

| library | structure | key constraint | `size` |
|---|---|---|---|
| Haskell `containers` `Data.Map` | weight-balanced: `Bin !Size !k a !(Map k a) !(Map k a) \| Tip`, `delta = 3`, `ratio = 2` (Adams 1993; Hirai and Yamamoto 2011) | `Ord k` per function | O(1), stored |
| OCaml `Map.Make(Ord)` | height-balanced, heights differ by at most 2 (`bal`), node stores `h` | functor argument | O(n) (`cardinal` walks) |
| Elm `Dict` | red-black: `RBNode_elm_builtin NColor k v …` | `comparable` on `get`/`insert`/`remove` | — |
| Rust `BTreeMap` | B-tree, not persistent | `K: Ord` | O(1) |
| Scala 2.13 `TreeMap` | red-black | implicit `Ordering[K]` at construction | — |

`containers` implements `union` and `difference` by `split` and `link`, with bound
O(m log(n/m + 1)) for m ≤ n (Blelloch, Ferizovic and Sun, "Parallel Ordered Sets Using Join"),
says its performance depends on specialising on the `Ord` instance, and exports `valid` under
"Debugging" (`Data/Map/Lazy.hs`).

## 4. Design

**Tree.** Weight-balanced, as `containers`, with `delta = 3`, `ratio = 2`. Fields are written side
by side, so the node is one 5-field object, not a constructor over a tuple:

```
export type OrdMap k v =
  | Tip
  | Bin Int k v (OrdMap k v) (OrdMap k v)   # size, key, value, left, right
```

Exported without `(..)`, so other modules cannot build or take apart a node and break the order or
the sizes. The stored size gives O(1) `size` and positional access; `link`/`split` give union and
difference in O(m log(n/m + 1)), where `set_union` and `set_diff` insert or remove one key at a
time today. The node is 40 bytes, like the C `BSTNode`, which is also a GC object
(`sprout_alloc_bst_node`), so allocation per insert does not change.

**Modules.** `stdlib/ordmap.sprout` and `stdlib/ordset.sprout`, outside the prelude, so stage 1
changes neither the seed nor any golden IR. Unprefixed names used qualified (`ordmap.get`), per
`docs/guidelines.md`; data last, as `dict_get`.

| `OrdMap`, shared with `Dict` | `OrdMap`, ordered only |
|---|---|
| `empty`, `singleton`, `get`, `get_or`, `member`, `set`, `remove`, `update`, `size`, `is_empty`, `from_list`, `keys`, `values`, `entries`, `fold`, `union`, `difference`, `intersection`, `frequencies`, `group_by` | `min_entry`, `max_entry`, `lookup_ge`, `lookup_le`, `range(lo, hi)`, `entries_with_prefix` (`String` keys) |

`keys`, `values` and `entries` are one in-order walk, O(n); today's `dict_values` and
`dict_entries` are O(n log n) (`map_nth_*` per index). `valid(m) -> Bool` checks order, sizes and
balance, and is exported, as `Data.Map` does, since a test file cannot reach an unexported name.

`OrdSet a` is `wrap OrdSet a = OrdMap a Unit`, sealed. Its instances are written by hand, since
there is no `Eq Unit` or `ToString Unit` to derive through. It mirrors the map: `insert`,
`member`, `remove`, `size`, `from_list`, `to_list`, `union`, `difference`, `intersection`,
`min`, `max`, `valid`.

**Instances.** `Eq (OrdMap k v) where Eq k, Eq v` (equal sizes and equal in-order entries),
`ToString`, `Semigroup` and `Monoid` (union where the right map wins a shared key, as `Dict`
today), and `Functor`, `Foldable`, `Filterable` on `OrdMap k`. These touch values only, so they
need no `Ord k`, and the head leaves one argument off, as `Functor (Result e)` does. No `Ord`
instance until a caller wants one.

## 5. Stages

**Stage 1a: the modules.** `ordmap.sprout`, `ordset.sprout`, their tests (§7) and docs, plus the
two names in `repl.sprout`'s module list, which changes one golden IR snapshot (the compiler
bundle's string literals). The seed gate sees a staged `stdlib/*.sprout`; the compiler's IR is
unchanged, so this takes the `verify-bootstrap-fixed-point` then `seed-fp-ack` path.
Usable at once: `Int` and tuple keys stop paying for `int_to_string`.

**Stage 1b: the screen.** §6.4's per-operation bench on `OrdMap String Int` against C `Dict Int`.
A cheap check before stage 2: if R is far outside what §6.1 allows, stop here and record the lever
(for example an inline tag load in place of the `sprout_tag` call), without a prelude swap.

*Result, 2026-12-04* (`bench/results-2026-12-04-ordmap-screen.md`): §6.5 passes, `Int` and
`(Int, Int)` keys 1.2–3× faster than `int_to_string` plus `Dict`. `String` lookups on a 1e3 map
are 1.3–1.5× slower, about 1× at 1e5; the self-compile's maps are small, so this projects +3% to
+6% against §6.1's +2%. ~~Stage 2 waits on the per-step lever: profile `get` at `String` and
fix the largest cost in the compiler, then screen again.~~ Done; see the rescreen below.

*Rescreen, 2026-12-05* (`bench/results-2026-12-05-ordmap-rescreen.md`), after three compiler
levers: `str_compare` stopped rooting (#974), the result worker loops on its own tail calls
(#978) and returns constructor exits unboxed (#980). `String` lookups on a 1e3 map are now 0.95×
(hit) and 1.02× (miss) the C map; inserts stay 1.12×. Weighted by the 63% miss rate, that
projects about +0.7% against §6.1's +2%. Load was 4.1–5.7, above §6's bound; the 1e3 rows that
decide it have 3–6% spread. The screen passes; stage 2 is next.

**Stage 2: the swap, on a scratch branch never merged.** Copy the tree into the prelude, with
constructors named `DictTip`/`DictBin` so they cannot clash with a user's `Tip` or `Bin`, and
redefine `Dict v` as `Dict (OrdMap String v)`, keeping every `dict_*` signature, so no caller
changes. Reseed, then measure against §6. The numbers go into this doc whichever way they fall.

*Result, 2026-12-05* (`bench/results-2026-12-05-ordmap-stage2.md`, branch
`scratch/ordmap-stage2`). The first run failed §6.1: the separate-link self-compile, the one the
release ships, was +6.6%. The tree lookup had no CPR worker, so every hit allocated a `Just`;
#983 closed the worker set over tail calls. Rerun on top of it: self-compile +0.9% (separate) and
−0.8% (whole-program), every workload within −1.4% to +1.3%, compiler output byte-identical.
§6.1 passes. Both runs broke §6's load bound, and the baseline drifted 4.2% between them, so the
+0.9% bounds the cost at about 2% rather than measuring it. §6.6 fails on `rooting-cost-gate`'s
`map` floor alone: that arm counts C maps, and the tree allocates none. Accepted for stage 2;
stage 3 must replace the arm before it lands. `nospec` costs 9%. The tree is generic
`DictTree k v`, a type the prelude does not export, but its `DictTip`/`DictBin` constructors are
global (§10). **Stage 2 passes on speed**; stage 3 waits on §10, decided 2026-12-05: per-name
export filtering for the prelude first, then seal `Dict`, `Set` and `Vec`.

**Stage 3: the migration, only if stage 2 passes and §10 is decided.**

- **Order of commits.** `just refresh-seed` links the committed seed against the current runtime,
  and the seed calls the `map_*` externs. So commit A migrates and reseeds with the C map still
  present; commit B deletes the C map. `just pr-rebase` keeps working across both.
- **Prelude.** `Dict` and `Set` are the tree; every `dict_*`/`set_*` gains the key variable and
  `where Ord k`; `dict_entries_with_prefix` takes `Dict String v`. `stdlib/ordmap.sprout` and
  `ordset.sprout` are deleted, or become the prelude's names (§10).
- **Callers.** A token-aware rewrite in type positions only: `Dict X` → `Dict String X`, including
  the unspaced `Dict(…)` form (`ast_to_ir.sprout`, `variance.sprout`); `Set` → `Set String`, but
  not in comments, where it is often the English word; `instance Functor Dict` →
  `Functor (Dict k)`.
  About 2,500 matching lines in `stdlib/compiler` (`Dict` ~2,170, `Set` ~380), plus tests,
  examples, `json.object_from_dict`, `http_server` and three downstream repos (counted at stage 3).
- **Compiler.** Drop `map_get`/`map_nth_*` from the unboxed-call lists (`ast_to_ir`,
  `ir_rooting`, `ir_lowering`), and the `"Map"` type name in `bundler`, `infer` and `variance`.
- **Runtime (commit B).** The 8 `map_*` externs, the 3 `_unboxed` twins, the `bst_*` code,
  `SPROUT_HEAP_MAP`, their `APPROVED_BUILTINS` lines, and the C tests that use them
  (`tests/c_runtime/container_words.c`, `map_key_survival.c`, `intern_table_report.c`) and the
  `map_set` interning check in `tests/c_runtime/run.sh`.
- **Golden IR.** 70 of the 75 snapshots change (stage 2's count). Read the full diff before
  regenerating (AGENTS.md DoD #12).
- **Spec and docs.** The prelude-names list, the `Dict` instances section and every `Dict v` in
  the spec; `docs/stdlib-reference.md`; the order promise for `Dict` and `Set`.
- **Gate again.** Stage 2 measures `Dict (OrdMap String v)`, where every call runs at a concrete
  `String`. In stage 3, `Semigroup` union on `Dict k v` and every generic `dict_*` caller that
  specialisation does not reach (it does not copy instance bodies) call `compare` through a
  dictionary. So §6.1 runs again on the stage-3 PR and gates it.
- **Closes.** `sorted-dict-v0.md` is withdrawn; the BACKLOG P2 **`Dict`/`Set` take only `String`
  keys**, P2 **`Dict` order is relied on but never promised** and P3 **`Dict` and `Set` box their
  map** are deleted.

**If stage 1b or 2 fails**, stage 1a stands as the generic map, `Dict` stays the `String` map on
C, and this doc records the numbers and the lever.

## 6. Pass criteria, fixed before any run

Machine: the stage-3 comparison runs `just bench-vm-workloads <master> <head>` on the GCE VM
(`docs/bench-vm.md`). The earlier screens ran on macOS arm64, with `uptime` load below 4 before
each series: at load 9.6 the native-runtime spread went from 1.8–6.8% to 14–19%
(`docs/native-sprout-runtime-v0.md` Phase 0). Both compilers compile **head's** tree, not master's:
a later stage removes prelude names, so head's compiler rejects master's tree. Outputs must be equal
with timings masked, or the runs measure different work.

1. **Self-compile and the Phase 0 workloads** (`nqueens`, `http_log_middleware`, `gc_roots`).
   Wall time, 9 interleaved runs per binary, both link modes (`sep`, `wp`); CPU time is recorded.
   **Pass:** each row's median wall time at most **+2%** over the C `Dict` build. A fixed bound,
   not the noise floor: a floor of up to 6.8% would let through a regression larger than the 4–5%
   gain dict-representation-v0 §6 judged not worth chasing.
2. **The same with `SPROUT_OPT_OFF=spec`.** Recorded, not gated: what an unspecialised caller pays.
3. **Allocation.** `SPROUT_DEBUG_ALLOC`, summing the `map=` and `sprout_obj=` counts
   (`docs/debugging.md`), and the GC cycle count. Recorded.
4. **Per operation.** ns per lookup, hit and miss separately, against the C map measured the
   same way (dict-representation §6 has 53–81 ns per walk, split by first and repeat walk),
   per insert, per `dict_entries_with_prefix`. Recorded; stage 1b's screen.
5. **Generic keys.** `Int` and `(Int, Int)` keys on `OrdMap` against `int_to_string` plus C `Dict`,
   at 1e3 and 1e5 entries. **Pass:** `OrdMap` is faster at both sizes.
6. **Gates.** `just rooting-cost-gate`, `just scc-cost-gate` and `just o2-codegen-smoke` pass.

## 7. Tests

- `tests/stdlib/test_ordmap.spr` and `test_ordset.spr`: every function; `Int`, `String`, tuple and
  `deriving (Ord)` keys; empty maps, duplicate inserts, removing a missing key; the ordered-only
  queries at their boundaries (empty prefix, no match, a prefix that is a whole key).
- A model test: a seeded corpus of inserts, removes, `union`, `difference`, `intersection` and
  `filter`, applied to `OrdMap Int Int` and to a sorted association list. The entries agree and
  `valid` holds after every step. `link`/`split` bugs live in the bulk operations, not in insert.
- A differential test: the same corpus on `OrdMap String Int` and C `Dict Int`; `entries` and
  `dict_entries` agree.
- A type-error fixture: an `OrdMap` keyed by a type with no `Ord` instance names the missing
  instance.
- Stage 3: a conformance fixture for the order promise; the existing `Dict`/`Set` suites run with
  only their annotations changed.

## 8. Impact

- **Syntax:** none.
- **Semantics:** stage 3 promises ascending key order for `Dict` and `Set`.
- **Types:** `Dict` and `Set` each gain a parameter; every annotation changes. `Ord Char` is
  missing, so `Char` keys wait on that BACKLOG entry.
- **Errors:** a key type without `Ord` reports a missing `Ord` instance at the call.
- **Builtins:** stage 3 removes 11 runtime functions and adds none.

## 9. Alternatives

At each layer:

- **Caller:** keep encoding keys as strings. Rejected: it is the cost in §1, and it sorts `Int`
  keys wrongly.
- **Function:** a C tree that takes a comparator closure (the runtime can call one, as
  `sprout_task_invoke` does). Rejected: an indirect call per step that nothing can inline, no faster
  for `String` than today, and a builtin change without a measured need (AGENTS.md §Builtin vs
  Stdlib #6).
- **Representation:** this doc.
- **A hash map as the plain `Dict`**, which [sorted-dict-v0.md](sorted-dict-v0.md) §3 leaned
  towards, as Rust, Java and Gleam do. Rejected for now: the type environment's prefix queries
  need order (13 `dict_entries_with_prefix` calls in `infer`, `linear_check`, `variance`), the
  bound on a hash map's gain is 4–5%, and Haskell, Elm and OCaml give the plain name to the tree.
  A hash map can still arrive as `HashMap` (§11).

## 10. Open before stage 3

**Sealing in the prelude.** Landed: per-name constructor export for the prelude
([prelude-sealing-v0.md](prelude-sealing-v0.md)). `Dict`, `Set`, `Vec` and `ListBuilder` are declared
without `(..)`, so no file but the prelude (and `stdlib.linvec`, for `Vec`) can build or match them. Before it,
every constructor the prelude declares was visible to every file (spec-v0.md §3.1). A forged
`Dict(raw)` was harmless, because `raw` is an opaque C `Map`; a tree in the prelude forged as
`Bin 9 "z" v Tip Tip` would have made `dict_get` miss silently. `Tip` and `Bin` would be sealed
names, so a file's own `Bin` still resolves to its own
(`tests/codegen_o2/musttail_inlined_through_tail_edge.spr` declares one). Options:

- Land per-name export filtering for the prelude first, then seal `Dict`, `Set` and `Vec`.
  **Chosen, 2026-12-05; landed.**
- Accept forging, with constructor names no one writes by accident (`DictTip`, `DictBin`), and say
  so in the spec.
- `type alias Dict v = OrdMap String v`, with `OrdMap` kept in its own sealed module and the
  bundler prepending it before the prelude. This needs no annotation rewrite, but it keeps two names
  for one type, and the prelude does not import today.

## 11. Later: a hash map

A `HashMap k v where Hash k, Eq k` can sit beside the ordered map, as in Rust (`BTreeMap`,
`HashMap`), Java and Scala. It needs a `Hash` class with `deriving (Hash)`, wrapping arithmetic
(the BACKLOG P2 entry; `*` traps today, and every common hash multiplies mod 2^64), a `popcount`
for the trie's bitmaps, and a choice between a fixed hash and a per-process seed. It would use the
same function names in its own module rather than a class: Sprout classes take one parameter and a
method-level `where` must match the class's exactly, so one class cannot ask `Ord k` of one map and
`Hash k` of the other. `Functor`, `Foldable` and `Filterable` already work over both. It gets its
own design doc, after wrapping arithmetic.
