# `OrdMap`: an ordered map with any `Ord` key (v0, 2026-12-04)

**Status:** approved 2026-12-04 for stages 1a, 1b and 2; stage 3 approved 2026-12-06 and landed as PRs
A1, A2a, A2b and B (§5). A1, A2a and A2b are in [spec-v0.md](spec-v0.md) (order,
key retention, `Ord` keys, the `dict_*`/`set_*` API); B (deleting the C map) is not normative. It
closed the `BACKLOG.md` P2 **`Dict` counting helpers** (before A2a: **`Dict`/`Set` take only `String`
keys**) and withdrew [sorted-dict-v0.md](sorted-dict-v0.md). §§2 to 4 and 7 describe the stage 1
modules `stdlib.ordmap` and `stdlib.ordset` as designed; A2b deleted them and moved their API and
tests onto `Dict` and `Set`.
A hash map is a later, separate design (§11).

## 1. Problem

`Dict v` and `Set` were a C persistent AVL tree (`Map v`, `bst_get`/`bst_insert_node` in
`runtime/sprout_runtime.c`, deleted in stage 3 B) keyed by `strcmp`. Keys had to be `String`:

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
  every caller migrates once (stage 3 is four PRs; see §5).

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
time today. The node is 40 bytes, like the deleted C `BSTNode`, which was also a GC object
(`sprout_alloc_bst_node`), so allocation per insert does not change.

**Modules.** `stdlib/ordmap.sprout` and `stdlib/ordset.sprout`, outside the prelude, so stage 1
changes neither the seed nor any golden IR. Stage 3 deletes them (A2b); the prelude holds the tree. Unprefixed names used qualified (`ordmap.get`), per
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
A1 drops the arm (the objects arm prices the rooting pass now, docs/gates.md). `nospec` costs 9%. The tree is generic
`DictTree k v`, a type the prelude does not export, but its `DictTip`/`DictBin` constructors are
global (§10). **Stage 2 passes on speed**; stage 3 waits on §10, decided 2026-12-05: per-name
export filtering for the prelude first, then seal `Dict`, `Set` and `Vec`.

**Stage 3: the migration, approved 2026-12-06 after stage 2 passed and §10 landed.** Four PRs,
because the committed seed calls the `map_*` externs and `just refresh-seed` links it against the
current runtime: the C map stays until the Sprout side stops naming it (debugging.md §Builtin-Removal
Bridge, step 1).

- ~~**A1: the tree, `String` keys; every Sprout-side `Map` name goes.**~~ Landed.
  - `export type Dict v = | DictTip | DictBin Int String v (Dict v) (Dict v)` and
    `export wrap Set = Dict Unit`, neither with `(..)`, so they are sealed. The tree is the type: the
    12-byte box per update is gone. The tree code is stage 2's, ported by hand onto master. Every `dict_*`
    and `set_*` signature is unchanged, so no caller changes.
  - **Keys are kept as first stored**, as the C map did (its `bst_insert_node` kept `old->key`):
    `dict_set` of a present key replaces the value and keeps the key; `set_insert` of a present element
    returns the set; the `from_list` functions keep the first key; `++` and `set_union` keep the left key
    and `++` takes the right value. `String` keys cannot show it, so A1 tests what they can (values, sizes,
    order) and A2a adds `Double` keys, where `-0.0` and `0.0` are `Eq` and `Ord`-equal and print differently.
  - **Absent-key remove** returns its input with no path copy: one walk that answers `DictSame`
    (A1 used a member pre-check, as the C `map_remove` did).
  - **Two behaviours become promises, tested:** ascending key order, and a stored `Int` equal to
    `LLONG_MIN` reads back as present (the C map's "absent" marker made `dict_get` miss it).
  - Removed: the 8 prelude `map_*` externs, `"Map"` in `bundler`, `infer` (`c_runtime_type_names`) and
    `variance`, the `map_get`/`map_nth_*` unboxed-call lists in `ast_to_ir`, `ir_rooting` and
    `ir_lowering`, and the 11 `APPROVED_BUILTINS` lines. The C functions stayed until stage 3 B, so the reseed was additive.
  - **Invariants are gated, not exported** (`just dict-invariant-gate`, docs/gates.md): a stand-in
    prelude gets a test-only `dict_valid` appended and a seeded model corpus checks order, stored sizes and
    balance after every step. Every `Dict` and `Set`, the compiler's own included, now runs on this tree, so
    `ordmap.valid` checking the module's copy would not cover it.
  - `rooting-cost-gate` loses its `map` arm (it counted C-map allocations and reads 0); the objects arm
    prices the rooting pass now (premise test in docs/gates.md).
  - Golden IR: all 75 snapshots change. Outside the `dict_*`/`set_*`/`dtree_*` definitions and the
    removed `declare`s nothing moves, and every corpus program's output is unchanged (checked by script).
- ~~**A2a: generic keys, mechanical.**~~ Landed.
  `Dict k v` and `Set a`; every function that compares keys is `where Ord k` (or `Ord a`), and
  `Functor`/`Filterable` are on `Dict k`; `Eq`, `ToString`, `Semigroup` and `Monoid` take `Eq`, `ToString`
  and `Ord` of the key. The caller rewrite was token-aware (`Dict X` to `Dict String X`, `Set` to
  `Set String`). `dict_entries_with_prefix` stays on `Dict String v`. Tests: `Dict Int` order, `Double`
  key retention, tuple and `deriving (Ord)` keys, a key without `Ord` at `dict_set` and `set_insert`
  (type errors), and the invariant corpus again on `Int` keys. Golden IR: a `String` caller runs the
  code it ran on A1 (the `$spec_String` copy is A1's function); the unspecialised callers are the
  instance methods, which call `compare` through a dictionary. §6.1 passed (A2a results below).
- ~~**A2b: the API.**~~ Landed. `dict_size`, `dict_union`, `dict_diff`, `dict_intersection`, `dict_update`,
  `dict_fold`, `dict_min_entry`, `dict_max_entry`, `dict_lookup_ge`, `dict_lookup_le`, `dict_range`,
  `dict_get_or`, `dict_is_empty`, `set_intersection`, `set_min`, `set_max`, `set_is_empty` and `Eq`,
  `Semigroup`, `Monoid` on `Set a`; `list.frequencies`; `stdlib.ordmap` and `ordset` are deleted and their
  tests move onto `Dict` and `Set`. No `Foldable (Dict k)`: it would make `member` and `any` type-check over
  the values (`member("k", d)` silently tests values), and collections-surface-v0 lists it as a non-goal.
  `group_by` waits for list-toolkit-v0's `NonEmpty` groups. `singleton` is dropped
  (`dict_set(k, v, dict_empty())`) and `valid` is not exported (the invariant gate covers it).
  Argument order follows the prelude, collection last (`dict_update(key, f, dict)`,
  `dict_get_or(key, fallback, dict)`), and `dict_union`, `dict_diff` and `dict_intersection` take
  both operands in operand order, as `set_union`. A union or an intersection keeps the left key and
  takes the right value, as `++` does (`dict_union` is `++`). `bundler`'s private `dict_get_or` is now
  `dict_get_or_default`. `bench/ordmap` compared the module with the C `Dict`, which are now the
  same tree, so PR #1000 deleted it; the `ordmap_key_without_ord` fixture is covered by
  `dict_key_without_ord`. Tests: `test_dict_ops.spr` and `test_set_ops.spr` (the old
  `test_ordmap`/`test_ordset`, with the differential half replaced by a model of every operation),
  and the invariant corpus now checks `dict_range`, `dict_lookup_ge`/`le`, `dict_min_entry`/
  `max_entry`, `dict_size`, `dict_update` and the three bulk operations after every step.
  `dict_update` is one walk that answers `DictSame` (an unbound key `f` leaves unbound: `dict`
  itself), `DictReplaced` (a value change: same shape, no rebalance) or `DictResized` (rebalance
  up). The one-field results come back unboxed (the same `sprout_obj` count as a plain path copy);
  the invariant gate's alloc arm covers the unbound case. `dict_set`, `set_insert`, `dict_remove`
  and `set_remove` use the same result type (`dtree_put`, `dtree_add`, `dtree_delete`): one walk
  each, no `dtree_member` pre-check, and a value replace rebuilds its path without `dtree_balance`.
- ~~**B: delete the C map**~~ Landed. `bst_*`, the 11 functions, `SPROUT_HEAP_MAP`, the `map=` census
  fields and their readers, and the C tests that used them. C only, no reseed.
- ~~**If A2a fails §6.1**, A1 stays, B still lands, and generic keys wait on the lever.~~ Not needed:
  A2a passed §6.1.
- **Closes.** A1: the P3 **`Dict` and `Set` box their map** and the P2 **`Dict` order is relied on but
  never promised** (the spec promises it), and withdraws `sorted-dict-v0.md`. A2a: the keys half of the
  P2 **`Dict`/`Set` take only `String` keys**; A2b closes the other half, **`Dict` counting helpers**.

*A1 results, 2026-12-06* (`just bench-vm-workloads`, §6.1; GCE VM c4a-standard-2, Neoverse-V2, 2
CPUs, base d03c1e7b against head ba6804c7, 9 interleaved rounds, load 0.47 to 1.00). Outputs equal
with timings masked in every link mode. Median wall time in seconds, head against base:

| row | base | head | delta |
|---|---|---|---|
| self.sep | 5.746 | 5.752 | +0.10% |
| self.wp | 5.499 | 5.331 | -3.06% |
| self.nospec | 5.526 | 5.353 | -3.13% |
| nqueens.sep | 1.683 | 1.685 | +0.12% |
| nqueens.wp | 1.377 | 1.387 | +0.73% |
| nqueens.nospec | 1.378 | 1.376 | -0.15% |
| gc_roots.sep | 0.761 | 0.764 | +0.39% |
| gc_roots.wp | 0.615 | 0.615 | +0.00% |
| gc_roots.nospec | 0.692 | 0.691 | -0.14% |
| http_log_middleware.sep | 7.489 | 7.540 | +0.68% |
| http_log_middleware.wp | 6.889 | 6.879 | -0.15% |
| http_log_middleware.nospec | 6.954 | 6.952 | -0.03% |

Every gated row (`sep`, `wp`) is within +2%. Allocation, `self.sep`, base then head: `sprout_obj`
48078784 then 61344001, `map` 20745718 then 0, `arena_bytes` 3165437360 then 2958911968, `gc_cycles`
131 then 139, `gc_swept` 81846231 then 74322951, `closure` 3673539 then 3630760. The other workloads
allocate the same (`http_log_middleware.sep`: `sprout_obj` 58044883 then 58045527).

*A2a results, 2026-12-06* (`just bench-vm-workloads`, §6.1; GCE VM c4a-standard-2, Neoverse-V2, 2
CPUs, base d19d7b93 (A1) against head 01d86fc1, 9 interleaved rounds, load 0.47 to 1.00). Outputs
equal with timings masked in every link mode, and A and B compiling the head tree emit identical IR in
`sep`, `wp` and `nospec`. Median wall time in seconds, head against base:

| row | base | head | delta |
|---|---|---|---|
| self.sep | 5.814 | 5.834 | +0.34% |
| self.wp | 5.393 | 5.403 | +0.19% |
| self.nospec | 5.428 | 5.822 | +7.26% |
| nqueens.sep | 1.683 | 1.684 | +0.06% |
| nqueens.wp | 1.374 | 1.377 | +0.22% |
| nqueens.nospec | 1.378 | 1.379 | +0.07% |
| gc_roots.sep | 0.762 | 0.765 | +0.39% |
| gc_roots.wp | 0.614 | 0.613 | -0.16% |
| gc_roots.nospec | 0.692 | 0.693 | +0.14% |
| http_log_middleware.sep | 7.505 | 7.471 | -0.45% |
| http_log_middleware.wp | 6.881 | 6.908 | +0.39% |
| http_log_middleware.nospec | 6.937 | 6.930 | -0.10% |

Every gated row (`sep`, `wp`) is within +2%, so §6.1 passes. `self.nospec` is recorded, not gated: its
+7.26% is what an unspecialised caller pays, `compare` through a dictionary. Allocation, `self.sep`, is
identical in base and head: `sprout_obj` 62527829, `closure` 3716202, `arena_bytes` 3006723792,
`gc_cycles` 128, `gc_swept` 75714706.

*A2b `dict_update` results, 2026-12-07* (`just bench-vm-workloads`, same VM; base 7ad596c8, the
single-walk `dtree_update` that path-copies on a no-op and rebalances on a value replace, against
head f0fdf719, the three-way walk). A lookup-then-set form measured about +12% on the laptop and was
dropped. Outputs equal, identical IR compiling the head tree, identical allocation. Median wall time:

| row | base | head | delta |
|---|---|---|---|
| dict_update_int.sep | 1.609 | 1.313 | -18.40% |
| dict_update_int.wp | 1.449 | 1.204 | -16.91% |
| dict_update_string.sep | 1.479 | 1.196 | -19.13% |
| dict_update_string.wp | 1.287 | 1.065 | -17.25% |

Self-compile and the three Phase 0 workloads stay within -0.49% to +0.55% in `sep` and `wp`.

*Write walks, 2026-12-07* (`dict_set`, `set_insert`, `dict_remove`, `set_remove` on `DictStep`;
same VM; base 6e67fc27 against head 7548c57c). Outputs equal, identical IR compiling the head tree,
identical allocation. `dict_ops`: 1.962 to 1.730 s `sep` (-11.82%), 1.734 to 1.533 s `wp`
(-11.59%). Every other gated row is within -1.58% to +0.99%, except `dict_update_string.sep` at
+2.21% (ranges overlap, `wp` -0.24%): its IR is byte-identical in both trees, so that is noise.
That run's `dict_ops` removed its never-bound keys from an empty tree; review then moved them onto
the half-full one, so absent removes on a populated tree are not in these numbers.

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

- `tests/stdlib/test_dict_ops.spr` and `test_set_ops.spr` (stage 1: `test_ordmap.spr` and
  `test_ordset.spr`): every function; `Int`, `String`, tuple and
  `deriving (Ord)` keys; empty maps, duplicate inserts, removing a missing key; the ordered-only
  queries at their boundaries (empty prefix, no match, a prefix that is a whole key).
- A model test: a seeded corpus of inserts, removes, `union`, `difference`, `intersection` and
  `filter`, applied to `OrdMap Int Int` and to a sorted association list. The entries agree and
  `valid` holds after every step. `link`/`split` bugs live in the bulk operations, not in insert.
- A differential test: the same corpus on `OrdMap String Int` and C `Dict Int`; `entries` and
  `dict_entries` agree.
- A type-error fixture: an `OrdMap` keyed by a type with no `Ord` instance names the missing
  instance.
- Stage 3, A1: `tests/stdlib/test_dict_mutation.spr` (every mutation against a sorted association list,
  also under `just test-stress`), `test_dict_min_int_value.spr`, the invariant corpus and the absent-remove
  allocation check behind `just dict-invariant-gate`, `tests/conformance/run/dict_set_order_promise.spr`,
  the sealing fixtures rewritten to forge `DictBin`, and `Map` as an unknown type in a type position
  against a user type named `Map` that compiles. The existing `Dict`/`Set` suites run unchanged.
- Stage 3, A2a: `tests/stdlib/test_dict_generic_keys.spr` and
  `tests/conformance/run/dict_generic_keys_order.spr` (`Int`, tuple, `deriving (Ord)` and `Double` keys, `Set`
  likewise), the type-error fixtures `dict_key_without_ord` and `set_element_without_ord`, and an `Int`-keyed
  half of the invariant corpus.

## 8. Impact

- **Syntax:** none.
- **Semantics:** stage 3 promises ascending key order for `Dict` and `Set`.
- **Types:** `Dict` and `Set` each gain a parameter; every annotation changes. `Char` keys
  became available once `Ord Char` landed in the prelude.
- **Errors:** a key type without `Ord` reports a missing `Ord` instance at the call.
- **Builtins:** stage 3 removes 11 runtime functions and adds none: A1 stops naming them in Sprout and
  drops their `APPROVED_BUILTINS` lines, B deletes the C.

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
