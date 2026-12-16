# Allocation spans — bump through a whole hole, defer what slotmap implies (v0, 2026-12-12)

Status: stage 1 (inline split, §5.1) landed 2026-12-12; step 2 dropped `always_inline` from the
alloc entries 2026-12-13. Stage 1b (the span, §5.2) and stage 2 (deferred maps, §6) each land only
if a quiet-VM A/B beats the stage before.
BACKLOG: "Allocation tests `occ` and writes three bitmaps per object."

## 1. Problem

Each small allocation does all of this:
- searches `occ` for the next free granules (`sprout_holes_slot`);
- sets bits in `occ`, `slotmap` and `youngmap`;
- bumps three counters;
- tests the GC threshold;
- writes the header twice.

Most of that work runs in parallel with the program, so the instruction count overstates the cost.
The ablation in `gc-stage2-v0.md` §5.7 removed only the search and bought about 1.5% of cycles.

**The bound.** An oracle runtime copy measures the most any allocator change could win. In it,
small objects are pure bumps from fresh regions. It drops the search, the bitmaps, the counters and
the threshold test, and writes the header once. It also drops the `slotmap` test in heap lookups
and makes inline-tail release a no-op.

GC is off in both arms; outputs match the GC-on run. Measured 2026-12-12 on an M3 Pro: 7
interleaved rounds, load 7–10.5, best wall time (median in parentheses).

| workload | allocations | ceiling, per-TU link | ceiling, LTO link |
|---|---|---|---|
| uncharted-suns `bench_body_stack` (figures = 1500) | 62.4M | 21.7% (22.1) | 22.0% (27.3) |
| `examples/nqueens.sprout` (N = 1..13) | 33.4M | 14.2% (6.7) | 15.8% (8.7) |
| self-compile (`compile_driver.sprout`) | 79.2M | 7.6% (8.0) | 15.7% (11.1) |

Which link a binary gets:
- **Whole-program** (`scripts/link_whole_program.sh`): `just compile-native`, `sproutd`, and
  uncharted-suns, which calls the script directly.
- **Per-TU:** `sprout run` and `sprout build` (`development.md`), `just test` and the bootstrap
  (`cross-tu-inlining-v0.md` §5.2). Which link consumers should get is the open BACKLOG decision
  "what consumers should depend on for whole-program linking".

The LTO arms stand in for the whole-program link but are not the same build. They use `clang -O2
-flto` and copy the runtime's target attributes onto the program's functions. The script does the
reverse: it strips those attributes from the runtime.

The oracle also marked `sprout_alloc_obj` `always_inline`. Without that, its inline cost (320) is
over the threshold (225).

Against the oracle, the stock allocator costs more per allocation:
- per-TU: 4.4–7.5 ns, 15–20 cycles and about 150 instructions;
- LTO: 164–186 instructions.

Limits of the bound:
- With GC off, the stock allocator never sees a fragmented hole. Its search runs in its cheapest
  case, so the bound understates the prize.
- GC off is not what users run. In step 0's cycles, nqueens is 27% slower with GC off than with GC
  on, so the percentages are taken over a larger total than a real run.
- Load was 7–10.5, and best and median differ by up to 7.5 points.
- The oracle also drops work this design keeps: the `slotmap` bit, the lookup test and the cap.

**Step 0 (2026-12-12).** Harness and data: `bench/alloc_span/`. Every arm was linked through
`scripts/link_whole_program.sh`. Three arms besides stock:
- **eager:** keeps the current hole as `hp`/`limit`, so a request that fits skips the `occ` search,
  and still writes every map and count per object (§5.2);
- **nospan:** no span; today's in-word fast case moved into an inline fast path (§5.1);
- **oracle:** a pure bump with no metadata, GC off only.

Eager and nospan also write the OBJ header once and make `sprout_alloc_obj` and
`sprout_alloc_closure` `always_inline`.

On the laptop (M3 Pro, load 7.8–10.2, 9 rounds, cycles), stock's GC-on spread was 10–17%, and the
GC-off arms' up to 22% (stock) and 36% (oracle):

| workload | ceiling, GC off (oracle) | eager, GC on | allocations per slow call, GC on |
|---|---|---|---|
| bench | 27.4% (29.1) | 5.9% (4.5) | 4.7 |
| nqueens | 18.3% (17.3) | 10.9% (10.1) | 324 |
| self-compile | 22.0% (17.2) | −2.5% (−1.6) | 4.6 |
| `json.parse`, #942 synthetic | 31.8% (30.4) | −1.3% (2.2) | 3.8 |

Best (median). Every GC-on difference was inside its arm's spread.

On a quiet VM (`just bench-vm-workloads`, c4a Neoverse-V2, load ≤ 1.0, 9 rounds, median wall time;
min–max ranges up to 3.9%, most under 1.5%), negative is faster:

| workload | nospan vs stock, `sep` / `wp` | eager vs nospan, `sep` / `wp` | eager vs stock, `sep` / `wp` |
|---|---|---|---|
| self-compile | −2.1 / −2.0 | −1.3 / −1.1 | −3.2 / −3.3 |
| nqueens | −4.9 / −7.8 | −3.3 / −3.7 | −8.1 / −11.0 |
| `gc_roots` | −8.2 / −7.9 | −2.0 / −4.8 | −9.8 / −12.3 |
| `http_log_middleware` | −6.5 / −7.7 | −2.8 / −3.0 | −8.8 / −10.2 |
| `dict_update_int` | −4.4 / −7.4 | −2.7 / −2.5 | −6.8 / −8.8 |
| `dict_update_string` | −0.8 / −1.4 | +0.6 / +1.4 | −0.6 / −2.5 |
| `dict_ops` | −0.7 / −0.5 | −0.4 / −0.1 | −0.3 / −1.6 |

Each column is its own VM run. Nospan, measured in two of them, agrees within about 1%.
Outputs were the same and the IR identical in every run.

The VM's allocation tables run under `SPROUT_DEBUG_ALLOC=1`, where neither arm takes its fast path,
so they say nothing about it. On the laptop, `SPROUT_DEBUG_GC=1` logs with timing fields masked
are identical to stock, line for line, for both nospan and eager on nqueens and the self-compile.
Per-TU builds keep most of the win, so it is not inlining into emitted code. With GC on, a hole
serves about 4–6 allocations on every workload but nqueens, which bounds what a per-span scheme can
amortise.

## 2. Goals and non-goals

- **Goal:** a small-object fast path that is inline and writes the header once (stage 1), then
  one that does not search `occ` (stage 1b), then, if it pays, one that writes only the header and
  one `slotmap` bit (stage 2). The compiler does not change.
- **Goal:** the collector sees the same counts as today. Stage 1 also keeps placement identical;
  from stage 1b, placement differs where freed tails exist.
- **Goal:** no allocation becomes a collection point that is not one today.
- **Non-goal:** moving objects. A copying nursery needs every root reloaded after each allocation
  point (`gc-generational-v0.md` §12.2).
- **Non-goal:** changing the sweep, the mark, the trigger policy or the metadata layout.
- **Non-goal:** whole-program linking for `sprout build`. That is the BACKLOG decision named in §1.
- **Non-goal:** nullary constructors. Loading the interned singleton in codegen is the BACKLOG entry
  "Expand native ADT lowering". The bench makes 134M such calls.

## 3. Prior art

Primary sources, read 2026-12-11/12: Immix (Blackburn & McKinley, PLDI 2008), Whippet `0a8c9125`,
mmtk-core v0.33.0, Mono SGen `0f53e9e1`, Go 1.27.5, OCaml 5.5.2, GHC 9.14.2, bdwgc v8.2.12 and CRuby
v3_4_13.

| collector | moves | fast path | written per object | object start for an interior word |
|---|---|---|---|---|
| Immix | opportunistically | cursor/limit bump through a hole of free lines (§3.1) | header | not needed (precise) |
| Whippet nofl (mmc) | not when conservative | `gc_allocate_small_fast_bump_pointer`, inlined | start byte and end byte (`gc_update_alloc_table`; mmc's end pattern is 32, `api/mmc-attrs.h`) | the start byte |
| MMTk Immix | opportunistically | `ImmixAllocator::alloc` bump | VO bit when enabled (`initialize_object_metadata`) | VO bit |
| Mono SGen | nursery | bump in a thread-local buffer | header (vtable) | walk headers from a per-chunk scan start (`pin_objects_from_nursery_pin_queue`) |
| Go | no | `nextFreeFast`: `ctz` over a cached alloc bitmap | heap bits for scan objects | `base + idx * size` |
| OCaml 5 | minor heap | `sub`, `cmp young_limit`, `jb` | header | not needed (precise) |
| GHC | nursery | one `Hp`/`HpLim` check per code block | info pointer | not needed (precise) |
| bdwgc | no | thread-local free-list pop | link word cleared | block map, size per block |
| CRuby 3.4 | on `GC.compact` | per-ractor free-list pop | header words | size-class arithmetic |

The collectors that bump through holes and must find object starts write the start at allocation:
Whippet writes a byte, MMTk a VO bit. This design does the same with the `slotmap` bit, and defers
only what that bit implies.

Whippet's mmc also writes an end byte, so object extents live in its metadata. Sprout takes extents
from headers (`slot_bytes`, in `gc_mark_enqueue_holes`), as it does today.

## 4. Options, by layer

- **Codegen only.** Emit today's path inline. Rejected: the search and the bitmap writes are too
  large to inline at every site.
- **Compiler-emitted fast path.** Rejected, for three reasons:
  - it would add entries to `APPROVED_BUILTINS`;
  - it puts a branch inside `IRMakeCtor`, which breaks phi predecessors;
  - emitting the fast path at every site costs what `always_inline` on the runtime entries did,
    which step 2 measured and rejected (§5.1). Inlining only at hot sites is a separate idea
    (BACKLOG: "Inline allocation only at hot call sites").
- **Byte map per granule (Whippet).** One byte store replaces three bit read-modify-writes.
  Rejected for now: it rewrites the word-wise sweep and the marker (`gc-stage2-v0.md` §5.7).
- **Defer every map behind a header walk at span close** (the first revision). Rejected:
  - it blinds HDRCHECK. `slot_bytes` returns 16 for an unknown kind, and every slot is a multiple
    of 16, so a walk that misreads one header can still land on `hp`;
  - it needs a flush in each mutator-time lookup and in `sprout_vec_release_inline_tail`.
- **Inline split (stage 1, §5.1).** Move today's in-word fast case into an inline fast path and
  write the header once. Placement and GC logs identical to stock; 2–8% on the VM on five of seven
  workloads (§1).
- **Eager span (stage 1b, §5.2).** Keep the current hole as `hp`/`limit` and write every map per
  object. A further 1–5% over stage 1 on five of seven workloads (§1), for premises about who
  writes `occ` and a changed tail order. `gc-stage2-v0.md` §5.7 measured this idea alone, without
  the inline split, at about −1.5% on `json.parse`.
- **Bump span with an eager `slotmap` bit (stage 2, §6).** Lookups and HDRCHECK check against
  `slotmap`, so it is written for every object. Everything derived from it is written a word at a
  time when the span closes.

## 5. Stage 1: inline the fast path, then a span

### 5.1 Stage 1: inline split

`sprout_gc_alloc_block` splits into an `always_inline` fast path and a `noinline` slow path, which
is today's body unchanged. The fast path takes a request only when all of these hold:
- it is small (not `SPROUT_SLOT_IS_LARGE`);
- the exact-class tail list `g_hole_tails[cls]` is empty, so tails are still taken first;
- the main cursor `g_hole_cur` is in an ordinary region and the request's granules at the cursor are
  clear within one `occ` word (`occ_clear_in_word`), the case where `hole_find` returns the cursor;
- no hook mode is on: stress, lineage, ALLOCTRACE (compile time) or `g_debug_alloc_enabled`. One
  test of the three flags guards a cold helper that resolves their lazy -1 states.

It then does today's per-object writes in today's order: the cursor granule, `occ`, `r->bump`, the
header, `slotmap`, `youngmap` and `young_count` when minors are on, and both counts. Under
`SPROUT_FL_VERIFY` it calls `sprout_holes_verify_cursor` and `sprout_holes_verify_alloc` first, as
`sprout_holes_take` does. `r` comes from `g_hole_cur.ri` on every request; nothing is cached.

Every request lands where stock puts it, so the maps, the counts, the GC logs and the tail order
are unchanged. The slow path serves 10% of nqueens' allocations and 24% of the self-compile's.

**Header fusion.** `sprout_alloc_obj` writes kind, arity and tag in one header store. Its arity
range check runs unconditionally before the store, which is why the HDRCHECK arity check in
`sprout_obj_write_tag` is not needed on this path. `sprout_obj_write_tag` keeps that check for its
other callers: `sprout_make_registered_obj`, `proc_make_raw`, `get_or_make_singleton` and the
lineage branch.

**Inlining.** `sprout_alloc_obj` and `sprout_alloc_closure` are plain calls. Stage 1 landed them
`always_inline`; step 2 (§9) measured that at 1–6% faster on `wp`, flat on `sep`, and the
self-compile's whole-program binary 84% larger on Linux aarch64 (5.96 to 10.95 MB; 85% on macOS),
from the same IR with only the attribute changed (`bench/alloc_span/wp_size.sh`). Step 0's 7.0 to
10.4 MB compared stock with the eager arm, a different runtime on an older tree. A wrapper that
inlined only the fast path was still 58% larger on macOS: the fast path copied into every call site
is most of the size. Both fail the 25% bar, so step 2 removed the attribute.

### 5.2 Stage 1b: the eager span

The allocator keeps the main cursor's hole as `hp`/`limit` and the hole's region. A small request
that fits takes the fast path. It does every write stage 1 does and skips only the `occ` search.

The slow path closes the span first, serves the request as today, and after a small request
reopens a span over the rest of the main cursor's hole (`occ_next_set` from the cursor).

- **Who closes:** the slow path, `region_table_insert` (it moves `g_regions` and the cursor's
  index), collection start, and the post-sweep cursor reset. `sprout_sweep_release_regions` moves
  `g_regions` only, between the last two closes; the reset then puts the cursor back. A close
  only clears `hp` and `limit`, since nothing is deferred. Today every caller of
  `region_table_insert` has already closed the span, so that close is defence against a future
  caller.
- **The region pointer** is derived from `g_hole_cur.ri` on each request, as in stage 1, not
  cached. That drops the stale-pointer premise.
- **No span opens** under the hook modes of §5.1. `SPROUT_FL_VERIFY` keeps spans and checks every
  object.
- **Freed tails** are taken only when a request misses the span. Today they are taken first.
- **`SPROUT_GC_SPANS=0`** keeps every span closed, read only at open, at no fast-path cost.

## 6. Stage 2: deferred maps

Lands only if a quiet-VM A/B beats stage 1b by more than its range.

### 6.1 The fast path

The allocator keeps one open span: `hp`, `limit`, `span_start`, the region's base, and a cached
pointer to that region's `slotmap`. It caches the base, not a `SproutRegion*`, because
`region_table_insert` reallocs and memmoves `g_regions`. `slotmap` is a separate `calloc` that only
the sweep frees, and the sweep runs after the span closes.

Every small kind takes the fast path inside `sprout_gc_alloc_block`: objects, closures, tuples,
vectors, bytes, builders, refs and strings. If `hp + slot <= limit`:
1. write the full header once (kind, aux and tag);
2. set the `slotmap` bit for `hp`;
3. advance `hp`;
4. return.

Otherwise it calls `sprout_alloc_slow(kind, aux, size, may_collect)`, which is `noinline`. A large
request goes to the slow path. The `SPROUT_SLOT_IS_LARGE` test folds away when the size is a
constant: a constructor, or a closure of known arity.

`always_inline` goes on `sprout_gc_alloc_block`'s fast path. The extern entries `sprout_alloc_obj`
and `sprout_alloc_closure` stay plain calls (step 2). The other wrappers inline it by size or keep
a call.
`sprout_alloc_closure` keeps its zero-fill of the environment (`tests/c_runtime/container_words.c`
pins it).

Per-object work that only a debug mode needs moves to the slow path:
- lineage padding (`sprout_obj_alloc_arity`);
- the per-kind `g_debug_alloc_*` counters.

Those modes keep `limit == hp` (§6.5), so the work still runs for every allocation.

The HDRCHECK arity check in `sprout_obj_write_tag` moves into the fused header writer, still
under HDRCHECK. That writer serves `sprout_alloc_obj`, `sprout_make_registered_obj`, `proc_run`
and `get_or_make_singleton`, so none of them loses the check.

`sprout_alloc_slow` also takes the caller's `ctx`, so the out-of-memory messages do not change.

The header is written with colour 0, which means young. The write barrier (`sprout_gc_barrier`)
and the mark read the colour in the header, not `youngmap`. Only the sweep and GENCHECK read
`youngmap` and `young_count`. So an object counts as young from its first store.

### 6.2 Opening and closing

The slow path first closes the open span. Then it serves the request as today, trying in order:
1. a freed exact-class tail;
2. the main cursor;
3. the overflow cursor;
4. a new region.

**Open.** A main-cursor hole of `n` granules at `p`, for a request of `k` granules:
- `cap = min(n, remaining)`, with `remaining` from §6.4.
- If `cap < k`, serve the request alone and open no span.
- If `cap == k`, the hole holds one object: serve it alone too. An open and a close cost more than
  one per-object allocation.
- Otherwise:
  - set `span_start = p`;
  - set `limit = p + cap * 16`, with the scan for the hole's end bounded by `cap`;
  - set `occ` over `[p, limit)` in one range write, so the overflow cursor and every other reader
    see the space as taken;
  - move `g_hole_cur.gran` to `limit`;
  - bump the request from the span as its first object.

  The close's popcount then counts that first object exactly once.

Two checks run at open:
- under GENCHECK, assert that `slotmap` and `youngmap` are zero over `[p, limit)`, a word at a
  time. That premise is what lets the close derive from `slotmap` (premise 2).
- under `SPROUT_FL_VERIFY`, assert that `occ` was clear over `[p, limit)`. This is the check
  `sprout_holes_verify_alloc` does per object today. The close then sets the verifier's bound
  (`g_hv_last[0]`) to `{base, hp}`, so a cursor moved back to `hp` is not read as moving backward.

Both asserts are gated on their env vars, not on `g_gen.check`: `sprout_gc_gen_init` stops before
reading `SPROUT_GC_GENCHECK` when minors are off, and premise 2 matters with minors off too.

A tail, an overflow hit or a large request is served alone and opens no span.

**Close.** When `span_start < hp`, the close:
- sets `youngmap |= slotmap` over `[span_start, hp)`, when minors are on;
- adds the popcount of `slotmap` over that range to `g_managed_heap_count` and
  `g_managed_alloc_since_gc`, and to `young_count` when minors are on;
- raises `r->bump`. The sweep covers only `region_bump_words(r)`, so this is required.

Then, in every case, the close:
- clears `occ` over `[hp, limit)`;
- moves `g_hole_cur.gran` back to `hp` if the cursor is still in that region;
- sets `limit = span_start = hp`.

A close of an empty span (`hp == limit == span_start`) does nothing and never calls `region_find`.

**Who closes:**
- the slow path, first;
- a large allocation, before it counts its object;
- `sprout_gc_maybe_collect_threshold`, when the span is full (§6.3);
- `sprout_gc_collect_with_reason`, first thing after the `g_gc_active` guard.

Lookups need only `slotmap` and the header (`sprout_heap_lookup_region`), and both are always
current. `sprout_vec_release_inline_tail` edits a header and leaves the tail's granules in `occ`
with no `slotmap` bit. That is right whether or not a span is open.

### 6.3 Collection points

`sprout_gc_maybe_collect_threshold()` has 20 call sites:
- 7 in the typed wrappers: `sprout_alloc_obj_raw`, `sprout_alloc_closure`,
  `sprout_alloc_tuple_blob`, `sprout_alloc_vector_sized`, `sprout_alloc_bytes_val`,
  `sprout_alloc_builder_val` and `ref_new`;
- 13 standalone, each followed by a string allocation that does not collect: `int_to_string`,
  `str_concat`, `str_slice` and the rest.

`sprout_gc_alloc_block` and `sprout_str_alloc` never collect. Runtime callers rely on that:
- `sprout_analysis_ok_string_vec_pair_result` holds an unrooted vector across
  `sprout_str_register`;
- the comment in `http_ok_response` says so.

The rules that keep that true:
- **`may_collect`.** `sprout_alloc_slow` takes it. Wrappers that test the threshold today pass 1,
  and their test moves into the slow path, after the close. Every other caller passes 0 and never
  collects. The fast path never collects.
- **The test closes a full span.** The 13 standalone tests stay where they are. Each first closes
  the span if `hp == limit`, then compares. While the span has room, the cap keeps the true count
  below the threshold (§6.4), so a test that leaves an unfull span open fires exactly when today's
  would.

### 6.4 The trigger

The trigger counts bytes ([gc-byte-trigger-v0.md](gc-byte-trigger-v0.md) §4.3): the test is
`g_gc_alloc_bytes + pending >= g_gc_budget_bytes`. An open span's objects are not charged yet, so a
span's size is capped at open by the distance to the budget, in bytes, taken in granules:

    remaining = (g_gc_budget_bytes <= 0 || gc disabled) ? n
              : max(g_gc_budget_bytes - g_gc_alloc_bytes, 0) / 16

Each object charges at least one 16-byte granule, so a span holds at most `remaining` objects. The
true charge stays below the budget until a span of one-granule objects fills exactly. That full span
is the case the threshold test closes (§6.3). The span's own bytes are added to `g_gc_alloc_bytes`
when it closes.

`cap` is a minimum taken before the multiply by 16, so a huge `SPROUT_GC_THRESHOLD` cannot
overflow.

`SPROUT_GC_DISABLE=1` gets the uncapped span. Under it the charge never drops, so a capped span
would end spans for good after one budget. `g_gc_disabled` is -1 until first read, so the open
reads it through a getter, as for `g_gc_stress`. Capped, spans would vanish in exactly the mode
that tells a rooting bug from an allocator bug (`debugging.md`).

When `cap < k` (§6.2), including `remaining == 0`, the request is served alone. A collecting caller
collects first.

A large allocation closes the span before it counts its object. Its count is then exact, and the
next open caps from it.

### 6.5 Debug and trace modes

These modes hook every allocation. They keep `limit == hp`, so every allocation takes the slow
path:
- `SPROUT_GC_STRESS`, read through its getter, because `g_gc_stress` is -1 until the first read;
- lineage;
- `SPROUT_GC_ALLOCTRACE`;
- `g_debug_alloc_enabled`.

Other modes keep spans:
- `SPROUT_FL_VERIFY` and GENCHECK check spans at open (§6.2).
- HDRCHECK still compares headers against a `slotmap` written from the requested size.
- `SPROUT_GC_DISABLE` keeps them uncapped (§6.4).

`SPROUT_GC_SPANS=0` also keeps `limit == hp`. The per-object path therefore lives on in the slow
path.

## 7. Compatibility, docs and spec

- **No language change.** Allocation order and object addresses are not specified (`spec-v0.md`).
  Emitted IR, the seed and `APPROVED_BUILTINS` do not change.
- **Per-TU binaries** (`sprout run`, `sprout build`, `just test`, the bootstrap) keep a call into
  `sprout_alloc_obj`, with the fast path inlined inside it.
- **Stage 1 changes:**
  - `gc-stage2-v0.md` §5.7: point here;
  - the comments on `sprout_gc_alloc_block`, `sprout_holes_slot` and `sprout_obj_write_tag`.
- **Stage 1b changes:**
  - `gc-stage2-v0.md` §5.7 ("Not landed") and §6 premise 12;
  - `compiler-internals.md`: "Allocation takes a freed inline tail of the exact class, else bumps
    ...", and the FL_VERIFY coverage paragraph;
  - `debugging.md`: `SPROUT_GC_SPANS`;
  - `gates.md`: the `*_nostress` paragraph, and a note that the `SPROUT_DEBUG_ALLOC` gates
    (`rooting_cost_gate.sh`, `scc_cost_gate.sh`, `json_cost_gate.sh`, `linear_reuse_smoke.sh`) run
    with no span;
  - `bench-vm.md` §Allocation: the same note;
  - the comment above `SproutHoleCursor` ("each request reads `occ` afresh").
- **Stage 2 adds:**
  - `compiler-internals.md`: a span is open between collections, and `youngmap` and the counts lag
    behind until it closes;
  - `gates.md`: the new CI shard;
  - `gc-stage2-v0.md` §6 premise 12 ("the cursors only move forward"): a close moves the main cursor
    back to `hp`, over granules no one else was handed;
  - comments above `slotmap_set`, on `SproutRegion.youngmap` ("set at allocation"), on
    `sprout_alloc_obj` ("collections are triggered only from an allocation"), the no-collect notes
    in `http_ok_response`, `sprout_err1_text` and `vector_push`, and the HDRCHECK comment in
    `ci.yml`;
  - the new shard in `tests/c_runtime/run.sh` and a justfile recipe.

## 8. Premises

Each has a check that fails when it breaks.

### 8.1 Stage 1

1. **Placement is unchanged.** CI check: `placement_minor` and `placement_major` in
   `tests/c_runtime/alloc_fast_path.c` run one workload twice in forked children, once with the
   test-only `g_test_force_slow` (every request through `sprout_gc_alloc_block_slow`) and once
   without, and compare the (region, granule) of every object. The workload reaches non-empty
   exact-class tail lists, the overflow cursor, large objects and holes after collections, with
   minor collections on and off, and the test asserts it did. Manual whole-program check:
   `SPROUT_DEBUG_GC=1` logs with timing fields masked equal stock's, line for line, on nqueens
   and the self-compile (`bench/alloc_span/gc_log_check.sh`), run before the VM A/B.
2. **The fast path is taken and verified.** Check: a C test in `tests/c_runtime/` allocates under
   `SPROUT_FL_VERIFY=1` and asserts that fast-path allocations happened (a test-only counter).
3. **The hook modes still see every allocation.** Check: under lineage, the hook count equals the
   allocation count on a C test. Under `SPROUT_DEBUG_ALLOC=1`, `arena_bytes` equals stock's.
4. **The arity range check in `sprout_alloc_obj` is unconditional.** Check: an abort test with
   arity 256.

### 8.1b Stage 1b

1. **Only the fast path hands out `[hp, limit)`.** Every other writer of `occ`, the region table or
   the cursors closes the span first. Checks:
   - FL_VERIFY on the fast path, which asserts the cursor granule and `g_hole_cur.ri` name the span;
   - under GENCHECK at collection start, every `slotmap` start's extent is in `occ` (this catches a
     dropped fast-path `occ` write, which today no check sees);
   - a C test that fills a span, then makes a request over 256 B that misses it;
   - mutants that skip `occ`, skip `slotmap`, skip `youngmap`, leave the cursor behind, or remove
     each close, each required to abort.
2. **Mode flags do not change while a span is open.** Check: the open records the flags, and the
   fast path asserts under FL_VERIFY that they still hold.
3. **Tests that need the tail path still reach it.** `tests/gc_gen/cursor_lower_nostress.spr` and
   `tests/stdlib/test_gc_vec_buffer_heap_elems.spr` would fit the span and skip the tail silently.
   Check: they force a span miss of the tail's class and assert a test-only tail-take counter is
   above zero. The mutation table in `compiler-internals.md` is re-measured.
4. **Freed tails are no longer the first choice.** Step 0 measured peak RSS with GC off at +44%
   (nqueens) and +63% (bench), and with GC on within 3%. Check: peak RSS on
   `examples/nqueens.sprout` and `tests/gc_gen/inline_tail_reuse.spr`, GC on within 5% and GC off
   within the bound this step records.
5. **Coverage.** `just test-stress` and the STRESS arms of `gc-gen-check` open no span. Check: a CI
   shard runs the suite with spans on under `SPROUT_GC_MINOR=1 SPROUT_GC_GENCHECK=1
   SPROUT_FL_VERIFY=1`.

### 8.2 Stage 2

1. **Between collections, only collection code and the threshold test read `youngmap`,
   `young_count`, `r->bump`, `g_managed_heap_count`, `g_managed_alloc_since_gc`, `g_gc_alloc_bytes`, or `occ` inside
   `[hp, limit)`.** The threshold test closes a full span first (§6.3). `g_gc_budget_bytes` is written
   only with no span open (startup and the end of a collection). Check: these fields go behind
   accessors that assert, under GENCHECK, that no span is open. The `occ` accessor is
   range-aware: it asserts that the range misses `[hp, limit)`, so `sprout_holes_verify_listing`
   (a mutator-time `occ` read on tail release) passes. Step 1 moves the existing raw reads behind
   them, the ones in `tests/c_runtime/` included, so a new raw read stands out in review.
2. **A hole has no `slotmap` or `youngmap` bits.** Check: GENCHECK at open (§6.2).
3. **No collection starts with a span open.** Check: GENCHECK asserts it.
4. **The trigger fires at the budget, never later.** Check: C tests in `tests/c_runtime/`
   with:
   - 16 B and 256 B objects;
   - 48 B objects, so `cap < k` comes up before each collection;
   - a large allocation mid-span, one that grows and reallocs `g_regions`;
   - a string-only loop through `int_to_string`;
   - `SPROUT_GC_THRESHOLD=0` (collect only at exit; `4000000000000000000` is a startup error since the
     size variables need a unit);
   - an unfull close followed by a main-cursor take, under FL_VERIFY.
5. **No allocation collects that does not collect today.** Check: a C test fills a span, calls
   `sprout_str_alloc` at the budget, and asserts that `g_gc_cycle_count` did not change.
6. **Freed tails are no longer the first choice.** A request that fits the open span never reaches
   the exact-class tail list, so mutvec workloads may hold more memory. Check: peak RSS on
   `tests/linear_reuse_smoke/` and on the bench, with spans on against spans off, within 5%. Also
   a C test that releases an inline tail inside an open span, then runs a GENCHECK collection.
7. **The new asserts fire.** Check: three abort cases in `holes_check.c`, wired through
   `abort_check` in `run.sh`. They are a `slotmap` bit planted in a hole and then allocated over, a
   collection entered with a span forced open, and an accessor read with a span open.
8. **The production path stays covered.** CI already sets HDRCHECK on every shard, and FL_VERIFY
   now keeps spans. Check: a new shard runs the suite with spans on, `SPROUT_GC_MINOR=1
   SPROUT_GC_GENCHECK=1 SPROUT_FL_VERIFY=1` and a low `SPROUT_GC_THRESHOLD`.

## 9. Steps

Each step lands with its tests and gates. Each is judged by `just bench-vm-workloads <the step
before> <this step>`, with every switch at its landing default. A step lands only if every row's
median stays within +2% (the `ordmap-v0.md` §6.1 bound), outputs are equal, and the rows its claim
names win by more than their min–max range.

0. **Re-measure the bound** (done, §1; `bench/alloc_span/`).
1. ~~**Stage 1** (§5.1): the inline split and header fusion, with premises
   8.1. The claim is §1's nospan column: nqueens, `gc_roots`, `http_log_middleware` and
   `dict_update_int` faster.~~ Landed; the VM gate is in
   `bench/alloc_span/results-2026-12-12-vm-design-vs-stage1.txt`, re-run on the landing base in
   `results-2026-12-12-vm-master-vs-stage1.txt`.
2. ~~**Inlining A/B.** `sprout_alloc_obj` and `sprout_alloc_closure` with and without
   `always_inline`, with binary sizes. Keep it only if `wp` wins by more than the range and the
   self-compile binary grows by less than 25%.~~ Done: removed. This step's own rule replaces the
   +2% row bound above, since dropping the attribute can only cost speed: the question was whether
   the speed is worth the size. `wp` rows got 1–6% slower, `sep` rows did not move, and the binary
   shrank by the amount §5.1 gives
   (`bench/alloc_span/results-2026-12-13-vm-inline-vs-noinline.txt`). With the attribute gone,
   the planned inline gate has nothing to check.
3. **Stage 1b** (§5.2), behind `SPROUT_GC_SPANS`, with premises 8.1b. It rewrites
   `bad_fl_tail_take_unlisted` in `tests/c_runtime/holes_check.c`, which assumes tail-first reuse,
   and the two tests of premise 3. The claim is §1's eager-vs-nospan column. RSS is reported with
   the A/B.
4. **Stage 2** (§6), as a probe first: a VM A/B against stage 1b on the workloads above plus the
   #942 `json.parse`. It lands, with premises 8.2, only if it wins by more than the range.
   Otherwise record the byte map (§4) in the BACKLOG.
5. **Remove `SPROUT_GC_SPANS`** once stage 1b has held for one release.

## 10. Open questions

- Stage 2's fast path does one `slotmap` read-modify-write per object. If it misses its bar, the
  byte map is the next candidate. The other is a per-span start list, written at bump and ORed into
  `slotmap` at close.
- Per-TU binaries keep a call per allocation. Whether `sprout build` should link whole-program is
  the BACKLOG decision named in §1. For the bootstrap, `cross-tu-inlining-v0.md` §5.2 measured
  whole-program linking a wash, but that was before this change.
