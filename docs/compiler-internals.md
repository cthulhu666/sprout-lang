# Compiler Internals

Invariants and design constraints to know **before editing** `stdlib/compiler/` or `runtime/sprout_runtime.c`. Violating these produces subtle, hard-to-diagnose bugs. For diagnostic tools to use when things are already broken, see [debugging.md](debugging.md).

## GC ABI Invariants

### Strings travel as `i64` (GC Option C)

**Intentional design — do not "correct" it.**

Throughout the IR pipeline (`ast_to_ir.sprout` → `ir_lowering.sprout`), String values are represented as `i64` at the LLVM IR level — a raw pointer cast to an integer. The GC root-tracking table stores all heap roots as `i64`; making strings travel as `i64` throughout IR means every string slot is automatically compatible with the root table without `ptrtoint`/`inttoptr` casts at each GC-safe point.

`Char` is `i64` too, but for the opposite reason: it is an **immediate Unicode codepoint**, not a pointer — `'x'` lowers to `add i64 0, 120` via `IRConst`, exactly like `TInt`. Both types being `i64` is what makes this easy to get wrong; the distinction is load-bearing for every rooting decision below.

Implications for IR-pipeline edits:
- `type_kind.type_is_non_heap_scalar` classifies `Int`/`Bool`/`Char`/`Double` as scalars; String is heap, so a String SSA value is an `i64` heap handle that must be rooted across GC-triggering ops.
- A `wrap` (spec §5.6.1) or `type alias` classifies as the type it stands for: `type_kind.transparent_table(decls)` maps each declared name to scalar, "its i-th type parameter" or heap, and every predicate takes the table (`ProgEnv.transparent`, `bce.Tables`, `wsi.Stores`). `wrap H = Int` and `wrap Box a = a` at `Box Int` are scalars; `wrap S = String`, `Box String`, tuples and functions stay heap. The primitive-only `type_kind.is_primitive` is kept for NOSCAN flags and scalar-copy keys, which are named after the exact type.
- Scalars match the **canonical name exactly**, in `type_kind` and in `field_kinds.ctor_field_kind`. A module's own `type Bool` canonicalises to `<module>.Bool`, a heap ADT; matching only the last segment would leave its values unrooted (`tests/stdlib/test_gc_shadowed_scalar_name.spr`). The CPR ctor index (`build_adt_ctor_index`) keys by canonical name for the same reason: prelude ADTs canonicalise to bare names, so a last-segment key for `<module>.Maybe` would replace the prelude `Maybe`'s tags (`tests/stdlib/test_cpr_shadowed_prelude_adt.spr`).
- String literals lower to a `str_ptr` global coerced to `i64`. Char literals do **not** — see above.
- String comparisons must coerce both operands back to `ptr` before calling `str_eq`/`str_compare` (see the `emit_ptr_comparison` lowering in `ir_lowering.sprout`).
- `str_concat`, `str_slice`, etc.: called with `i64` args, return `i64`.
- String globals size the LLVM array with `str_byte_len(s) + 1` — not `str_len`, which counts Unicode codepoints rather than UTF-8 bytes.

If you see `ll_ptr()` for a String in emitted IR, that is a regression. Canonical form is `ll_i64()`.

### Non-moving GC (mark-sweep)

**Foundational invariant — relied on by every rooting helper.**

Sprout's GC is **non-moving mark-sweep**.  Every heap object occupies a 16-byte-aligned slot inside a 1 MiB region (`SproutRegion`).  Each slot begins with an 8-byte inline header at `payload_ptr - 8`; the payload starts at `payload_ptr`.  Header layout (64 bits):

```
bits  0– 7  kind   (SproutHeapKind: FREE=0, OBJ=1, CLOSURE=2, …, CSTR=10; POISON=0xFF)
bit   8      color  ("old" while minor collections are on, the default; set by the marker at promotion)
bits  9–12  age    (saturating 4-bit count of collections survived; 0 = allocated since the last
                    sweep. Bumped by the marker, reset by any header (re)write — so
                    an in-place header edit that must preserve it masks rather than calls
                    sprout_hdr_write, as sprout_vec_release_inline_tail does)
bit  13      remembered  (set only by the write barrier, sprout_gc_write_barrier; read by
                    minor collections, cleared by `sprout_holes_begin` before a major — see gc-generational-v0 §14.4)
bits 14–63  aux    (OBJ: (tag<<8)|arity; CSTR: byte length; CLOSURE: n_caps; TUPLE: word count;
                    VECTOR: inline element capacity in the low 49 bits, NOSCAN in bit 63;
                    POISON: slot_bytes)
```

**A `Dict`/`Set` key is a GC child of its tree node.** `Dict` and `Set` are the prelude's weight-balanced tree: a key is a field of a `DictBin` node, scanned as any ADT field, so a key reachable only from a dictionary survives a collection. Static literals and interned strings are not heap slots, so the marker skips them. Pinned by `tests/stdlib/test_gc_dict_keys.spr` under `just test-stress`; `tests/c_runtime/intern_table_report.c` is not a Dict guard: it pins only that `int_to_string` results do not grow the intern table.

**CSTR byte length is the only length a byte-offset builtin may consult — never `strlen`.** Because every Sprout String is a headered CSTR block (arena strings, header-prefixed static literals from `ir_lowering.emit_str_global`, and interned strings all carry it), its byte length is an O(1) header read: `sprout_cstr_byte_len` in `runtime/sprout_runtime.c`, exposed to Sprout as `str_byte_len`. Any runtime function that indexes or scans from a **caller-supplied byte offset** must get the length from there. A single `strlen` — even just to bounds-check the offset — makes that call O(|s|), and a scanner that calls it once per position O(|s|²). This is not hypothetical: `str_slice_bytes` and `str_starts_with_at_byte` both opened with `strlen`, which made the lexer quadratic in file size (`lexer.try_ops` probes 13 operators at every token position, each one re-scanning the whole source) and cost ~37% of the test suite's CPU. The byte-offset API exists *specifically* to avoid whole-string walks; a `strlen` inside one silently cancels its reason to exist. Guarded by `tests/stdlib/test_byte_offset_cost.spr`, which pins cost as independent of string length rather than checking a wall-clock budget.

**Render IR text by collecting parts, never by right-nested `++`.** `lower_ops`,
`lower_blocks` and `lower_fns` accumulate a reversed `List String` and call
`string_concat_many` once. Written the obvious way — `lower_op(op) ++ "\n" ++
lower_ops(rest)` — each step allocates a string as long as the whole remaining
text, so rendering one block costs O(ops × text) *bytes*. One function per source
function hides this; a single 13k-op function (one long list literal, which is what
a generated vector suite is) reached ~2 GB of transient string churn that the
allocator never returns to the OS, and CI SIGKILLed it as `COMPILE FAILED` with
empty stderr. **No allocation COUNT sees this**, because the two forms allocate the
same *number* of string objects and differ only in bytes copied: reintroducing the
`++` form moved peak RSS 88 MB → 1907 MB while `gc_swept` moved 7650 → 7628 and
`map` 300 → 300. The report's `arena_bytes=` is what does see it — 249,472 bytes per
element against 1,475,716, a 5.9× separation that grows with block size — and
`just rooting-cost-gate` budgets it, so this is guarded now. `docs/gates.md`
§Compiling one long block records the wrong intermediate conclusion that `gc_swept`
covered it, which is the reason the byte arm was red-verified against the
reintroduced quadratic alone rather than against master.

**OBJ arity is an ABI invariant.** The low 8 bits of an OBJ's aux (`SPROUT_OBJ_ARITY_MASK`, max `SPROUT_MAX_OBJ_ARITY` = 255) are the GC's *only* record of that object's payload size: `slot_bytes` sizes the slot from it and `sprout_heap_child_count_payload` scans exactly that many words. A wrong value there desyncs the sweep's slot walk instead of failing loudly, so every OBJ allocation must write its true field count. The split is single-sourced through `SPROUT_OBJ_ARITY_BITS`/`_MASK`/`SPROUT_MAX_OBJ_ARITY`; widening the arity field narrows the tag (aux is 50 bits, so 8 arity bits leave 42 for the tag). `ast_to_ir.max_boxed_arity` mirrors the ceiling and rejects wider products at compile time.

**A VECTOR's aux is its INLINE element capacity, and sizes the slot the same way.** A vector whose elements fit in an ordinary slot carries them in its own block, right after the `VectorVal`; `slot_bytes` then returns `round16(8 + sizeof(VectorVal) + aux*8)`, so aux is the sweep's only record of how far to step. Every vector allocation must therefore pass the capacity it actually inlined — `sprout_alloc_vector_sized` is the single place that decides, and a new allocation site must go through it rather than calling `sprout_gc_alloc_block(SPROUT_HEAP_VECTOR, …)` directly. Passing 0 beside an inline payload desyncs the slot walk silently, exactly as a wrong OBJ arity does. Above `SPROUT_VEC_INLINE_MAX` aux is 0 and the elements live in a `malloc` buffer the `VectorVal` owns and `sprout_release_payload_extras` frees. `->cap` is the current capacity and may exceed aux after a growth; the slot never does.

**NOSCAN: the top aux bit of a VECTOR (header bit 63) says no element is a heap pointer.** `sprout_heap_child_count_payload` then returns 0, so neither the mark nor GENCHECK reads the elements, and `vector_mutset`/`vector_push` skip the barrier (`sprout_gc_on_vec_store`). Every reader of a vector's count masks with `SPROUT_VEC_AUX_COUNT_MASK`; `slot_bytes` does, so the sweep, HDRCHECK and `sprout_vec_release_inline_tail` (which keeps the bit) inherit it. `vector_set` and `vector_append` copy the bit, `vector_concat` only when both inputs carry it. The compiler sets it: `ast_to_ir.finish_direct_call` follows a direct call to `vector_empty`, `vector_from_list` or `vec_make_filled` whose result type is `Vector T`, `T` exactly `Int`/`Bool`/`Char`/`Double`, with `IRVecNoscan`, which `ir_lowering.lower_vec_noscan` writes as a load, `or` and store on the header word (SYNC WITH `SPROUT_VEC_NOSCAN_BIT`). `ir_rooting` classifies it as a non-trigger that defines nothing and uses its vector, so the vector stays live up to the write. An extern used as a value goes through an eta wrapper and is not flagged. Direct calls are rare, since the stdlib creates vectors inside generic wrappers: `scalar_copies` (after `specialise`, `SPROUT_OPT_OFF=scalar`) copies each constraint-free annotated wrapper (`vec_from_list`, `mutvec_new`, `linvec.new`, …) per scalar instantiation (`vec_from_list$Int`), so the creating call inside the copy is typed `Vector Int` and flagged. What stays scanned is in [pointer-free-vectors-v0.md](pointer-free-vectors-v0.md) §4.4. The bit is safe only if a flagged vector never holds a heap pointer — the premises are in [pointer-free-vectors-v0.md](pointer-free-vectors-v0.md) §4.5. A broken premise is a use-after-free that GENCHECK cannot see.

`SPROUT_VEC_INLINE_MAX` is 508 elements, and the slot there is *exactly* `SPROUT_LARGE_THRESHOLD` (8 + 24 + 508×8 = 4096), not under it — an ordinary slot only because `sprout_gc_alloc_block` takes the large path on `needed_slot > SPROUT_LARGE_THRESHOLD`. A `_Static_assert` beside the macro pins that, because normalising the comparison to `>=` would reroute every ceiling-sized vector through `region_table_insert` (O(live large regions)) with no test failing.

**A push out of the inline area shrinks the slot.** Growing an inline vector copies the elements to a `malloc` block, so the inline area is dead; `sprout_vec_release_inline_tail` therefore drops aux to 0. The vacated tail gets no header: it joins the list of its exact class (`sprout_holes_push_tail`) and stays in `occ` until the next sweep drops it. Without that the tail would sit inside the live vector's slot for the rest of its life, up to 4064 bytes of it (`mutvec_new(n, v)` followed by a push is the reachable case).

**Boxed products are allocated arity-generically.** `IRMakeCtor` lowers to one `@sprout_alloc_obj(tag, nfields)` call followed by a `getelementptr`/`store` pair per field — the same shape `IRMakeTuple` uses against `@sprout_alloc_tuple_blob`. The returned slots are **uninitialized** while the header already advertises `nfields`, so a collection in that window would scan garbage. It cannot happen: collections trigger only from an allocation, and codegen emits nothing but stores between the call and the last field write. **Do not introduce an allocating call into that window.**

Per-region 1-bit slotmaps track live slot starts; `sprout_heap_lookup` does a binary search over the region table, verifies the slotmap bit, and rejects FREE-kind headers — giving exact membership in O(log region_count).  Large objects (slot > 4096 bytes) are stored as single-slot dedicated `malloc` blocks registered in the region table with `is_large=1`.

`sprout_holes_sweep` in `runtime/sprout_runtime.c` is the only sweep. It is word-wise and visits no dead slot (see *Occupancy maps* below). A region left with no live and no poisoned object is released, and one is reopened if that released them all (`sprout_sweep_release_regions`, which also drops each freed large region). The release compacts the region table in one pass and repairs the chunk map once, so freeing k regions from a table of T costs O(T), not O(k × T); `tests/c_runtime/region_release.c` bounds it. Under `SPROUT_GC_LINEAGE` a dead OBJ stays as a corpse: a `slotmap` start kept in `oldocc`.

**Slot sizes.** A region holds **mixed** slot sizes where Go, TCMalloc, jemalloc, OCaml 5 and GHC's `--nonmoving-gc` hold one class per span, which is why the slotmap must record slot starts at all (a uniform span computes them by division). Allocation bumps through the holes of `occ`; only a freed inline tail is reused by exact class. Survey, the options it opens, and the census GHC ships for measuring class retention: [docs/gc-size-classes-v0.md](gc-size-classes-v0.md).

**`SPROUT_GC_HDRCHECK=1` is the oracle for header sizes**: after each sweep it walks each run of `occ` by headers (`sprout_holes_hdrcheck_walk`), and CI runs the whole suite under it. The walk's boundaries must agree with the slotmap exactly — a bit at every offset the walk stops on, and no bit strictly inside a step — plus a known kind byte, no slot past `bump`, a walk that ends exactly on `bump`, and (for a VECTOR) an aux count (NOSCAN masked off) that is non-zero exactly when `->data` points at the inline area. The two-sided slotmap check is what makes it bite: mutation-tested against four broken versions of `sprout_vec_release_inline_tail` (a tail one granule too long, a tail given a slotmap bit, a tail class one too high, a header never shrunk), HDRCHECK names three; the fourth, the slotmap bit, passes it. The other columns, measured in the same run: the test's own assertions fail on two of them and pass the other two, `SPROUT_FL_VERIFY=1` names three, including the slotmap bit, and `SPROUT_GC_STRESS=1` passes all four. `tests/stdlib/test_gc_vec_buffer_heap_elems.spr` carries the table. A 16-byte desync in particular skips exactly one small slot, and then reads as a plausible run of CSTRs that ends neatly on `bump` — kind and bound checks alone see nothing. It costs +6% on an `emit-ir` run (docs/gates.md has the measurement), paid only where the flag is set — the interior scan is skipped for one-slot steps, which are most of the heap.

**`SPROUT_FL_VERIFY=1`** checks the allocation side of the collector ([gc-stage2-v0.md](gc-stage2-v0.md) §6 premise 12): a cursor never sits behind its last allocation, an allocation takes only granules `occ` does not hold, a freed tail is listed once and taken only while listed (`SproutRegion.tailvf`), the tail lists are empty when a sweep starts and both cursors are at region 0 when it ends. A failure aborts with an `FL_VERIFY` line naming the region and granule. It is **not** enabled job-wide in CI the way `SPROUT_GC_HDRCHECK` is (it slows a compile-heavy run); never leave it on in a timing run. Two gates cover it, and both halves are needed:

- `just test-stress` sets it alongside `SPROUT_GC_STRESS=1`, which maximises the *number* of collections — but forces small heaps, where a sweep barely releases a region. Its `FL_VERIFY_SKIP` list turns the check off per-file where the combination is disproportionate; it is empty now (`test_ir_codegen_ctors`, once skipped, runs in 2s under stress and 3s with the check, measured on macOS). The step prints nothing until every file has finished, so a slow file reads as a hang rather than as slowness. Check the step duration when you add one.
- `just test-freelist-verify` (in `ci-fast-gates`) runs it at the default threshold over multi-region heaps that die wholesale, which is what exercises region release. Measured with a release counter: `test_gc_region_release.spr` drives **14** region releases against `test_gc_freelist_reuse.spr`'s 1.

Both test files are **workloads, not assertions** — their Sprout-level checks confirm the churn ran and values round-tripped. A free-slot or tail-list defect is not observable from Sprout as a wrong value, so the detection is entirely `SPROUT_FL_VERIFY`. Do not treat a green `just test` as covering this.

**Occupancy maps — the collector.** `SPROUT_GC_HOLES` and `SPROUT_GC_REGION_LISTS` are retired: set to a non-empty value, each exits 1 at startup with a message saying it was removed. Each ordinary region gains `occ`, `markocc` and `oldocc`, a bit per granule. The mark is the object's start bit in `markocc` (`gc_mark_enqueue_holes`; a large region's `large_marked`), the header colour means old only, and with minors on the marker ages the object and, at the promotion age, sets its colour and its extent in `oldocc`. The sweep is word-wise (`sprout_holes_sweep_region`): with `live = markocc | oldocc`, `slotmap &= live`, `youngmap &= markocc & ~oldocc`, and `live` becomes `occ`; no dead object is visited and no FREE header is written. A minor sweeps the regions with a young object or a freed inline tail; a major sweeps all, after emptying the remembered set and clearing bit 13 through it (`sprout_holes_begin`), so no sweep clears colour. Allocation takes a freed inline tail of the exact class, else bumps through the holes of `occ` behind a forward cursor (`sprout_holes_slot`, `sprout_holes_take`), with an overflow cursor for requests over 256 B. Malloc'd data is freed through per-region young and old buffer lists (`sprout_holes_note_buffer`, `sprout_holes_sweep_buffers`). `g_gc_free_slots` is free granules over the mean live slot size. GENCHECK walks every region by `slotmap` bits and checks the maps, counts and buffer lists; `SPROUT_FL_VERIFY=1` checks that a granule is handed out once between collections; HDRCHECK walks each run of `occ` by headers. The `SPROUT_DEBUG_GC` cycle line gains `start_regions=`, the ordinary regions held when the collection starts, and prints the `types:` census at majors only. Design: [gc-stage2-v0.md](gc-stage2-v0.md) §5.7.

**Byte accounting** (design: [gc-byte-trigger-v0.md](gc-byte-trigger-v0.md); it decides every collection). `g_gc_alloc_bytes` counts every byte allocated since the last collection: `sprout_alloc_commit` adds the slot, `sprout_gc_alloc_block_slow` a large region's block, and each payload setter (`sprout_bytes_set_data`, `sprout_builder_set_chunks`, `sprout_vec_set_data`) and `sprout_vec_grow` its payload. The trigger is `sprout_gc_maybe_collect_threshold(pending)`: `g_gc_alloc_bytes + pending >= g_gc_budget_bytes`, where `pending` is the payload an allocator is about to take (`sprout_alloc_bytes_val`, `sprout_alloc_builder_val`, a large vector, a large string, tuple or closure; 0 when the data exists). It runs before the header exists, so it adds no roots, and the collection it starts credits `pending` back so the next budget begins after the charge. The sweep recomputes `g_gc_live_scanned`, `g_gc_live_unscanned` and `g_gc_live_corpse`: ordinary slots from `occ_gran` less `corpse_gran`, large regions by the class recorded at allocation (`large_unscanned`: CSTR), and buffer owners by the class their header names (NOSCAN vector data and `Bytes` data are unscanned, a `Builder` table scanned). A minor does not visit old owners, so each region keeps their payload as a carry (`old_buf_scanned`, `old_buf_unscanned`): a major recomputes it, a minor adds each promotion in `sprout_holes_sweep_buffers`, and `sprout_vec_grow` adds the growth of an old vector. **Any new write of a payload size or pointer must go through a setter**, or the carry and the counter drift; `just gc-setter-lint` enforces it and `SPROUT_GC_GENCHECK=1` checks the totals after every sweep (`sprout_gc_check_totals`, minors on or off).

**Object age — header bits 9–12.** The gap between the colour bit and the remembered bit (bit 13; aux starts at bit 14, via `sprout_hdr_make`) holds a saturating 4-bit count of collections an object has survived, bumped by the marker (`sprout_hdr_age_bump`), and reset whenever a slot is re-initialised. The marker reads it: an object gets its colour bit (becomes old) once its age after the bump reaches `g_gen.promote_age`, so an old object's age is at least `promote_age` (fixed at 3; see Minor collections). `SPROUT_GC_AGEPROF` reads it as a measurement. **`SPROUT_GC_AGEPROF=1`** reports, per run, how much marking is spent on objects that already survived a cycle (the ceiling on what a minor collection could skip) plus, in a runtime built with `-DSPROUT_GC_AGEPROF_STORES`, the mutation traffic a write barrier would carry — `mut_calls` is deliberately separate from `ptr_stores` so a zero cannot be misread as "free" when it means "never called". Without the flag those counters print as `off`: their hook in every store kept LLVM from optimising store loops. The mark-side counters need no special build and, unlike `-DSPROUT_GC_PROFILE`, do not distort timings. Calibrated by `just gc-ageprof-check` against two workloads with known answers (`tests/stdlib/test_gc_age_retain_{all,none}.spr`); the runtime also aborts if the age histogram disagrees with `g_managed_heap_count`. The sweep visits no dead slot, so the marker counts: the age before its bump (and with minors off it bumps the age for this alone), the live histogram at a major (`live_by_age (last major)`), and freed counts from counts, freed = heap before − after and freed at age 0 = allocations since the last collection − marked at age 0. `marked_total` counts only what each collection marked; with minor collections on, a minor leaves out old objects (see the minor-collections paragraph below for the pin). Findings and the resulting recommendation: [docs/gc-generational-v0.md](gc-generational-v0.md) — note the headline is that the nursery's payoff is specific to self-hosted compilation (97% ceiling) and near-zero on the HTTP server (13%).

**Allocation trace — `-DSPROUT_GC_ALLOCTRACE`.** A runtime built with this flag and run with `SPROUT_GC_ALLOCTRACE=<path>` writes every managed allocation (kind and slot size), every object a collection frees, each inline-tail release and out-of-line vector buffer, and the start and end of every collection (the end record carries the collection's kind, heap and region counts and `walked`) and each change to the region the bump path's open-region hint names (`H`: the hint is a table index, so it moves when a region is inserted or removed below it, a large one included, and a replay needs that to place bump allocations as the runtime did), for offline replay of other placement policies ([gc-stage2-v0.md](gc-stage2-v0.md) §5.7). Ids are implicit (the count of allocation records before an object's); `SproutRegion.tr_ids` (`tr_large_id` for a large region) maps a slot to its id, and `tr_seq` numbers ordinary regions in the order they open (the `H` record's operand). The trace is flushed after the atexit collection and ends with its end record. Without the flag none of this is compiled; with it and no env var each hook returns at once. The authoritative format is the comment at the top of `bench/gc_place/replay.c`, which also decodes and validates a trace (`replay --check`); `just gc-alloctrace-check` runs it on real programs. The sweep writes each `F` from the start bits it is about to clear (`slotmap & ~live`), a freed inline tail is a `T` as before, and `E`'s free count is in the unit of `free=`. The flag costs one `uint64_t` per slot granule per region, so use it for recording, not timing.

**Minor collections — on by default.** `SPROUT_GC_MINOR=0` turns them off, `1` and unset or empty leave them on, and any other value aborts at startup. With them on, an object that has survived three collections keeps its colour bit through the sweep, so between collections colour means *old*; a younger survivor stays young and the next minor marks it again. A minor collection marks from the roots (marking stops at old objects), traces the children of each *remembered* object (an old object a store hit since the last collection; `sprout_gc_write_barrier` and the C store sites record it), then sweeps. **Barrier rule (normative):** any store of a possibly-heap value into an existing managed object must run the write barrier (`sprout_gc_write_barrier` from compiled code, the C sites in the runtime). Only a store whose static type is a non-heap scalar (`Int`, `Bool`, `Char`, `Double`) may skip it: a `vector_mutset` of such a value lowers inline (`IRVecSetD`), because a scalar creates no old-to-young edge ([scalar-store-inline-v0.md](scalar-store-inline-v0.md)). A survivor becomes old only after three collections (see *Promotion age* below), so the remembered set keeps an old object until its young children are promoted. A major marks the whole heap; it runs on the first collection, at exit, when the heap exceeds 2× its size after the last major, and every `SPROUT_GC_MAJOR_EVERY` (default 19) minors. Each collection decides the next one's kind before its sweep, from the exact post-sweep count (`sprout_gc_gen_record`); `next_major` says the next collection is a major, and no sweep clears colour (the marker sets it on promotion, and `sprout_holes_begin` clears bit 13 before a major). A store of a heap pointer into an existing object that skips the barrier would free a live object, so **`SPROUT_GC_GENCHECK=1`** runs a second, full mark before each minor's sweep and aborts, naming the object and its owner, when it reaches an object the minor would free. It also aborts when the predicted post-sweep count differs from the real one. `SPROUT_DEBUG_GC` cycle lines gain `kind=minor|major` in this mode, and `marked` counts only what that collection marked, so a minor's figure leaves out every old object. Gates that read whole-heap marks or exact cycle counts pin `SPROUT_GC_MINOR=0`. `just gc-gen-check` (`docs/gates.md`) is the test. Design, measurement and the flip: [docs/gc-generational-v0.md](gc-generational-v0.md) §14.

**Young objects** (minors on). Each `SproutRegion` keeps a `youngmap` (a bit per 16-byte granule, indexed like `slotmap`) plus `young_count` and `old_count`. `sprout_gc_alloc_block` sets the bit of every slot it hands out (a large region has no map and `young_count` 0 or 1). The bit means "live and not old": the sweep keeps it for a survivor that stays young (`youngmap &= markocc & ~oldocc`) and drops it for the dead and the promoted. A minor sweeps only the regions with `young_count > 0` or a freed inline tail and leaves old objects alone, so `walked=` counts only those regions' bitmap words. A minor's `SPROUT_DEBUG_GC` line ends ` kind=minor sweep=young`; a major ends ` kind=major`. `SPROUT_GC_GENCHECK=1` walks every region by `slotmap` bits after every sweep: the youngmap bit is set exactly on a live slot with its colour clear and the counts match. Design: [gc-stage2-v0.md](gc-stage2-v0.md) §5.3.

**Promotion age, the remembered rule and the nursery rule** (fixed with minor collections on). Design: [gc-stage2-v0.md](gc-stage2-v0.md) §5.1, §5.5. `SPROUT_GC_PROMOTE_AGE`, `SPROUT_GC_NURSERY` and `SPROUT_GC_NURSERY_SURVIVE` are retired: set to a non-empty value, with minors on or off, each exits 1 at startup with a message saying it was removed.
- **Promotion age K = 3** (`g_gen.promote_age`; a C test may set it, no environment variable does). The marker ages each object it marks and, once the age after the bump reaches K, sets its colour and its extent in `oldocc` (see *Occupancy maps*); a younger survivor stays young, its youngmap bit kept and its region's `young_count` bumped, so the next minor re-marks it. After a sweep an object is old exactly when its age is at least K, which is what lets the drain tell old from young by age alone. No sweep clears colour.
- **The remembered rule.** With K > 1 an old object can point at a young one: a remembered object whose child stays young, or an object the marker promotes whose child does not (a store into a young `Ref` takes no barrier). `sprout_gc_drain_marks` therefore remembers a parent that is old or will be old (age + 1 ≥ K) when it finds a child that stays young (age + 1 < K), through the barrier's own record path, so bit 13 and the set stay in step. At K = 1 it would never fire. Before a major `sprout_holes_begin` clears bit 13 on every remembered object and empties the set: a major marks everything, so an entry is stale, and a bit 13 left set would keep the barrier's masked compare from ever recording that object again. `SPROUT_GC_GENCHECK=1` checks both ends after each sweep: every old, unremembered object has no young child (OBJ fields `field_kinds` marks scalar are skipped; a raw word in a tuple, closure capture or unregistered OBJ equal to a young address is a false positive, reported with owner kind and field index), and before a major the set is empty and no live header has bit 13. It also counts the live headers with bit 13 and requires the count to equal the set's length: a stray bit 13 on an object outside the set would hide it from the barrier and from the edge check.
- **The nursery rule.** With minors on and no pinned threshold, every collection sets the next budget (`sprout_gc_set_budget`) to `max(g_gc_base_bytes − B, nursery)`, instead of `(factor − 1) × B`, where `nursery = max(s × B, c × m, g_gc_base_bytes / SPROUT_GC_ADAPT_FACTOR)`. `B` is `g_gc_live_scanned` plus `SPROUT_GC_UNSCANNED_WEIGHT` (0.1) times `g_gc_live_unscanned`, after this sweep, and `g_gc_base_bytes` is 1 MiB unless `SPROUT_GC_THRESHOLD` sets it; `m` is `g_gen.last_minor_bytes`, the young survivors of the last minor in bytes (`B` after it less the old part of `B` before it, which `sprout_holes_old_part` reads from per-region fields; a major leaves it alone); `c` = 2 (`g_gen.nursery_survive`, also fixed), so a nursery never falls under the young working set; `s` = `SPROUT_GC_NURSERY_SHARE`, a number in (0, 4], default 1.0, read with minors on and ignored with `SPROUT_GC_MINOR=0`. The nursery follows a shrinking live set, since it is a share of the heap rather than of the baseline ([gc-stage2-v0.md](gc-stage2-v0.md) §5.5). The footprint floor, `(g_gc_slot_live + g_gc_free_bytes) / 3`, stays a lower bound on the collection before a major and at the major, whose successors walk the free pool. A pinned threshold (`SPROUT_GC_THRESHOLD`) turns the rule off; with `SPROUT_GC_MINOR=0` the budget is `(SPROUT_GC_ADAPT_FACTOR − 1) × B`, as before the rule existed. `sprout_gc_gen_after_sweep` decides the next major from bytes: those promoted since the last major (the old part after a minor less before it) pass `max(g_gen.streak_bytes, g_gen.major_b, base)`, where `streak_bytes` sums the bytes promoted before each *bad* major (one that freed under half those bytes) and a good major empties it; `SPROUT_GC_MAJOR_EVERY` minors is the backstop.

`sprout_gc_gen_record` predicts the post-sweep object count as the old count after the previous sweep (`g_gen.old_count`, kept by each sweep) plus the marked, which equals `last_live + marked` at K = 1. `just gc-gen-check` runs every barrier program at the defaults under GENCHECK; `tests/c_runtime/promote_age.c` covers the rules, setting K and c directly.

Because objects never move, the address of a live heap object is **stable for the entire program lifetime**.

**Load-bearing invariant — registration/adoption paths must never trigger GC.** Functions that register or adopt an already-allocated object into the managed set (e.g. `sprout_str_register` and its callers) run with earlier, not-yet-rooted objects held in registers: a string builder registers freshly-built strings back-to-back while still holding the previous ones unrooted. The contract "registration itself never collects" is therefore load-bearing — **never add a `sprout_gc_maybe_collect*` call (or any operation that can) to a registration/adoption path**, or those in-flight unrooted objects get swept mid-sequence. Allocation paths may collect; registration paths may not.

**Root sources — `sprout_gc_mark_roots`, one visitor for minor, major and GENCHECK.** The permanent roots (`register_root_slot`), every task's temp-root context (`sprout_roots_new`), the C builtins' fixed `g_handle_table`, and the **C value handles**: Sprout values held for C userdata, in the scheduler's handle table (`HandleSlot`, kind `HANDLE_VALUE`, `runtime/sprout_scheduler.c`). `sprout_sched_visit_value_handles` walks only `g_vals`, the dense array of live value slots (each slot records its position; `sprout_chandle_free` swap-removes), so a collection costs the number of live value handles, not the table's peak. A value slot's liveness is its kind (a stored word may be 0), not `ptr != NULL`. The slot needs no write barrier: it is not heap memory. The word is passed to the visitor raw, as for every root. Builtins: `sprout_chandle_new` / `_get` / `_free` / `_live`, runtime thread only. Design: [c-handles-v0.md](c-handles-v0.md); test: `tests/c_runtime/value_handles.c`.

Implications for codegen / IR design:

- The "push the alloca holding an `i64` heap-address; never reload" pattern (used by `IRRoot` in `stdlib/compiler/ir_rooting.sprout`) is correct: the `i64` stored at the alloca remains a valid heap pointer for the entire function lifetime. A frame slot (`IRFrameStore`, below) is the same pattern: written once per definition, never reloaded.
- If GC ever becomes moving (copying, compacting, generational), every root push and every frame slot must be paired with a re-load *after* its trigger op, and every heap-typed SSA use after a trigger must source from the reload — a sweeping rewrite affecting `ast_to_ir.sprout`, `ir_lowering.sprout`, and `ir_rooting.sprout`. This is not currently planned.

### Region arena and address→region lookup

Regions are carved from a contiguous **reservation** of address space (`mmap(PROT_NONE)`, default 4 GiB via `SPROUT_GC_ARENA_MB`), with each 1-MiB chunk committed by `mprotect` on first use. A reservation costs no physical memory; RSS still tracks committed chunks only. This makes `region_find` a shift plus one array load instead of a binary search over the sorted region table — worth ~5–7% on a self-hosted compile, where 47 live regions made the search ~5.6 iterations deep.

Three properties are load-bearing if you touch `region_find` or `sprout_heap_lookup` in `runtime/sprout_runtime.c`:

- **Keep the inlined footprint small.** `sprout_heap_lookup` is inlined into the mark loop and the root scan *only while it stays small*. Putting the arena fast path and the binary search in one function pushed it past the inliner's threshold and cost more than the O(1) lookup saved (astar +7%, and the compiler's win cut from ~14% to 4–6%). The search lives out of line in `region_find_slow` for this reason.
- **The arena is an optimisation, never a correctness dependency.** `region_find_slow` searches a table that contains arena regions too, so *either* branch answers correctly for any address. Large objects (`slot_bytes > SPROUT_LARGE_THRESHOLD`, possibly several MiB, so not indexable by one shift) and any region opened when the arena is unavailable or exhausted stay `malloc`'d and take the search. `SPROUT_GC_ARENA_MB=0` disables the arena outright, which is how `just gc-arena-check` exercises the fallback.
- **An arena chunk must never reach `free()`.** Release paths test `arena_contains(base)` and recycle the chunk (with `madvise`, so RSS still falls) instead.

`just gc-arena-check` asserts the fast path is actually taken (`arena_regions > 1`, `overflow_regions == 0`), that disabling works, and that a deliberately undersized arena produces a *mixed* state where both lookup paths are live at once. That gate exists because a failed or mis-sized reservation silently reverts to the search while every other test still passes. Rationale, measurements, and the regressions found while building it: [gc-arena-lookup-v0.md](gc-arena-lookup-v0.md) §12.

### Closure layout: the header's `aux` carries the arity as well as the capture count

A closure env is a heap block with the code pointer at slot 0 and captures at slots 1..n. Its GC header word packs `kind` in bits 0–7 and `aux` in bits 14–63, and for `SPROUT_HEAP_CLOSURE` that 50-bit `aux` holds **two** fields: the capture count in the low 32 bits and the closure's **arity** — how many arguments one application consumes — above it. Same idiom as `SPROUT_HEAP_OBJ`'s `(tag << 8) | arity`, and chosen for the same reason: it adds a field without moving a payload slot, so the capture indices, the `(n_caps + 1) * 8` size formula, and the GC child walk all keep their existing shape. `sprout_closure_aux` / `sprout_closure_ncaps` / `sprout_closure_arity_of` in `runtime/sprout_runtime.c` know the split, with one copy in emitted IR: `emit_static_closure_global` in `ir_lowering.sprout`.

**The arity is load-bearing, not diagnostic.** A Sprout function type does not determine a value's calling convention: `\(x, y) -> …` is one two-parameter closure and `\x -> \y -> …` is two one-parameter ones, and both have type `Int -> Int -> Int`. So a call site applying a *value* cannot know statically how many arguments one application may consume. Every `IRApplyClosure` therefore emits a `@sprout_closure_arity_check(handle, n_args)` call ahead of the indirect call; without it, over-application returned the closure handle reinterpreted as the result type (exit 0, no diagnostic) and under-application dereferenced a register nothing had written (SIGSEGV). Calls to a statically-known callee lower through `translate_general_call`, are checked at compile time, and never reach the runtime guard.

Two constraints if you touch this:

- **The split has one copy in emitted IR.** `@sprout_alloc_closure(size, arity)` takes the arity as a plain int and the runtime packs it, so only `emit_static_closure_global` spells out the header word (below). It carries a SYNC comment. Changing the bit split in one place silently mis-reads every closure's arity.
- **The check must stay call-shaped, not branch-shaped.** An inline compare-and-branch would open a new basic block mid-op, and `lower_op` renders ops inside a block whose label the builder has already fixed — any downstream `IRPhi` would then name a predecessor that is no longer the real one.

**A closure with no captures is static.** `IRMkClosure` with an empty capture list (`sprout_ir.closure_is_static`) lowers to a `private unnamed_addr constant { i64 header, ptr code }`, one per code function, and the value is the address 8 bytes in: the same payload shape as a heap env. It is not a GC trigger and not a heap value, so `ir_rooting` never roots it. The runtime needs nothing for it: `sprout_heap_lookup` answers NULL outside the heap regions, so the GC never marks, sweeps or writes it, the rule static string literals already rely on. Capture-free lambdas and eta wrappers, which include each class method passed as a dictionary argument, are 70% of the compiler's closure sites. Design and measurements: [static-closures-v0.md](static-closures-v0.md).

`SPROUT_CLOSURE_ARITY_ANY` (all arity bits set) marks a closure the check waves through. Only the unresolved-dict poison thunk uses it: that thunk declares no user parameters yet is applied with the method's arguments, so a truthful arity would make the guard fire first and replace its located message with a generic mismatch.

### Handler frames

A `handle` installs one frame (`docs/effect-handlers-v0.md` §7, §8). The frame is a `CLOSURE`-kind
object from `sprout_alloc_closure(size, 0)`, so its payload starts zeroed. The runtime side is
`sprout_handler_{push,pop,lookup,mask,unmask}` in `runtime/sprout_scheduler.c`, whose
`SPROUT_HANDLER_FRAME_*` defines mirror this table. Compiled code builds a frame with `IRMkFrame`
and calls a branch with `IRPerform`, whose constant `sprout_ir.handler_frame_first_op` mirrors it
too. A perform skips `sprout_closure_arity_check` (§Closure layout): the effect declaration fixes
each operation's arity, so the call site always matches the branch. Each label is a `linkonce_odr
constant` string global emitted once per module, so a label has one address even across linked
modules. It is never `unnamed_addr`: the runtime compares the address, so it must stay unique and
significant.

| Word | Content |
|---|---|
| 0 | label: the address of a static C string, one per effect declaration, compared by address |
| 1 | `next`: the next frame of the task's list |
| 2 | `saved_head`: the list head when the frame was masked |
| 3 | `saved_masked`: the masked frame when the frame was masked |
| 4 … 4+n_ops-1 | one boxed code pointer per operation, in declaration order |
| 4+n_ops … 4+n_ops+n_twins-1 | one unboxed code pointer per operation whose result fits two words and that some `match` or `<-` bind performs, in declaration order |
| 4+n_ops+n_twins … | the captures of all the frame's branches |

The unboxed pointer is the branch's twin (below). An effect with no such operation has no twin
words, so its layout is the boxed pointers and the captures alone. The slot arithmetic lives in
`sprout_ir.handler_op_slot`, `handler_unboxed_slot`, `handler_caps_slot` and `handler_frame_words`;
`IRMkFrame` lowering, the perform sites and the capture loads of a lifted branch all take their
words from them. The runtime reads none of these words but 0..3: it never looks at the frame's size
or at a code pointer.

**Translation.** `ast_to_ir.translate_handle` emits `IRMkFrame` (the label, the boxed code functions
in declaration order then the twins in declaration order, the captures), `sprout_handler_push`, the operand's blocks, and
`sprout_handler_pop` appended to the block that produces the operand's value. Each branch is a
lifted function whose environment is the frame (`lift_handle_branch`). A branch masks, with
`sprout_handler_mask` first and `sprout_handler_unmask` just before `ret`, unless the row the checker
recorded on its `THandleBranch` is pure or exactly `{IO}`; a label or a variable masks, and so
does an unresolved raw row that holds either. The captures of all branches share one sorted slot
order; a branch's capture dict holds only its own names, so a name free in one branch and a
parameter of another stays the parameter. Operations are matched to branches through a `Dict`,
which `tests/cost/handle_ops_*` prices (`just rooting-cost-gate`).

**Why a `handle` keeps tail-call rewrites off.** The rewrites that turn a call into a jump (self
TCO, mutual TCO, the worker's) refuse a call followed by anything but terminators. The pop is an
`IRCall` after the operand's last op in the same block, and a masked branch's unmask one before
`ret`, so a call in the operand stays a call and the frame is popped. An unmasked branch's last
call has no restore after it, so a rewrite of it would be safe. No pass has `handle` code: a
change that moves the pop into its own block, or makes it another kind of op, would re-enable the
rewrite across it.
`tests/stdlib/compiler/test_ir_handle_tail.spr` pins the self call, the call through a phi, a
mutual SCC member and a CPR worker, each beside a control without a `handle` that does loop.

The unboxed exits (`ux_rewrite_worker`) rewrite a constructor, not a call. A `Just` built as a
`handle` operand is returned unboxed with the pop kept ahead of the `ret` in its block; the test
pins that against a control with no `handle`. A pop moved to a later block would be skipped by
that early return, and the test sees the label between the pop and the `ret`.

A lifted branch's last call is never a self call, so no current pass can rewrite it, and the
branch-body pin has no control: it pins that a masked branch's unmask sits between that call and the
`ret`, the order a future rewrite of non-self tail calls would depend on. A sibling case pins that an
unmasked branch has neither call. `tests/stdlib/compiler/test_ir_handle_mask.spr` pins which
branches mask.

**Unboxed twins.** An operation whose declared result is a known ADT whose constructors each hold
at most one field (`fits_two_words` over `adt_ctors_of_typeexpr`: `Maybe`, `Result`, an enum; not a
tuple, not a wider record) and that some `match` or `<-` bind performs has `OpInfo.unboxed`, set once in
`effect_op_infos_from` and read by every later site, so the frame, the perform and the branch
cannot disagree on the ABI. `new_prog_env` builds the tables twice: first with every eligible
operation, then `matched_perform_ops` (a shape-only scan for `match op(..)` with arms
`all_arms_simple_width2` and `arms_have_ctor_anchor` accept, or for `x <- op(..)` in a `do` with a
Maybe or Result bind; it ignores shadowing, so it can only over-collect) names the operations to
keep. An operation no `match` or bind performs has no twin and no frame word. A bind calls the
twin through `do_bind_unbox_target`'s `UnboxedPerform`, emitted as `IRPerformUnboxed2` by
`emit_bind_callee`, then short-circuits on the tag as it does after an `@f_worker` call. A
`let Just x = op(..) else …`, in a `let … in` block or a `do`, needs no case of its own: both
forms reach the lowering as a `match`. Its branch is lifted twice: `__sprout_ir_branch_N_op` returning the boxed `i64`,
and `__sprout_ir_branch_N_op_worker` returning the `i128` of a CPR worker (tag low, payload high),
translated by `translate_tail_unboxed` as a top-level fn's `_worker` is. A tail `Just`/`Nothing`
packs in place, a tail call to a top-level fn with a worker chains to `@g_worker`, anything else is
built boxed and repacked. `build_worker_plan` adds the tail callees of every such branch to the
worker set, which is what the twin chains against (translation ⊆ collection). A masked twin unmasks
before every `IRRetUnboxed2`, after `ux_rewrite_worker` has made them all; the chained call then has
the unmask between it and the return, so it is not a tail call.

A branch with a `handle` anywhere in its body (`contains_handle`) is not translated again: lifting
the body a second time lifts the inner branches a second time, and the code doubles per nesting
level. Its twin is an adapter with the same name and signature that calls `@<branch>` and repacks
the boxed result with `emit_repack_arms`, as a worker's catch-all does. It neither masks nor
unmasks, since the boxed branch does, and it chains to no worker, so `scan_handle_branch` skips it.

A `match op(..)` whose arms `all_arms_simple_width2` and `arms_have_ctor_anchor` accept lowers to
`IRPerformUnboxed2` (`perform_match_target`): the frame lookup of `IRPerform`, a `call i128` through
the twin's word, and the split of `IRCallUnboxed2`. The callee is a perform on the same terms as in
`translate_call`: no capture, parameter, intrinsic, top-level `let` or constructor of that name.
A `Maybe` or `Result` `<-` bind over a perform calls the twin too (above). Every other perform (its
whole result kept, an operation used as a value, other arms) stays boxed and calls the boxed word.
Rooting treats the payload as `IRCallUnboxed2`'s is.

**Why the collector tolerates it.** A `CLOSURE`'s child walk visits words `1..n_caps` and skips word
0 (`sprout_heap_child_count_payload`, `sprout_heap_child_value_payload`), so the label is never
scanned. A code pointer is scanned but `sprout_heap_lookup_region` answers NULL outside the heap
regions, which drops it: the rule static closures rely on (§Closure layout). `next`, `saved_head`,
`saved_masked` and the captures are real children. `HDRCHECK` and `GENCHECK` pass on such frames
(`tests/c_runtime/effect_frames.c`).

**The roots.** `Task.handlers` is the list head and `Task.masked` the most recently masked frame,
each a rooted slot (`task_create`, and `sprout_scheduler_init` for task-0). `mask` saves the head
and the old `masked` in the frame and links the frame in as `masked`, so the masked frames form a
chain through `saved_masked`, and every saved head hangs from it. Masking allocates nothing.
`unmask` restores both fields and zeroes the frame's save slots, so a long-lived frame does not
keep the frames above it alive.

**Barrier rule.** A frame may be old when `push` writes its `next` or `mask` writes its save slots,
so each of those stores calls `sprout_gc_write_barrier`. The `Task` fields are roots, not heap
words, and take none, nor do `unmask`'s stores of 0.

**Invariants.**
- A frame is never shared between tasks. The list lives in `Task`, and a frame is reachable only
  from its own task's fields.
- A frame is never masked twice at once, so the `saved_masked` chain does not cycle.
- A force-dropped task's fields are never read after the drop: `force_drop_task` frees the roots
  and the stack, and its frames become garbage.
- `pop` traps when the frame is not the head, `unmask` when no frame is masked, and `lookup` when
  no frame has the label. Each means a skipped restore or a missing handler, never a user error.

### Type-aware GC rooting — the `ir_rooting` pass

**Intentional design — do not root non-heap scalars.**

Rooting is a dedicated pass over the IR (`ir_rooting.insert_roots`), not a set of
per-call-site helpers. It computes per-op liveness and inserts `IRRoot` ops so that
every heap SSA value stays reachable across GC-triggering ops. Type-awareness comes
from classifying which SSA values are heap:

- `op_triggers_gc` — which non-call ops are GC-safe points (allocations, closure calls, etc.). Direct calls are classified by callee: `op_raw_callee` drops the allow-listed non-allocating externs, and `op_triggers_gc_summary` looks the rest up in the may-trigger-GC summary. The summary skips every IR block that calls a function that never returns (`panic`, `IRPanic`, `IRAbortMatch`; `ir_rooting.is_noreturn_extern`): its triggers and callees cannot affect a caller, so a `panic` arm no longer makes its function "may trigger". Per block only — a trigger on a returning path still counts. A raw entry carries two callee sets, so `raw_call_graph` hands mutual TCO every call edge, panic blocks included. This relies on nothing resuming after a panic; task-boundary panic isolation would have to remove it.
- `op_produces_simple_heap` — which op *results* are heap values that must be tracked. Scalars (`Int`/`Bool`/`Char`/`Double`, via `type_kind.type_is_non_heap_scalar`) are excluded; an `IRCall` result is rooted unless its carried return `IRType` is `IRTScalar`.
- `compute_heap_origin` / `roots_across` — track the heap-origin set (seeded with the heap parameters before the scan, so a phi of parameters is heap) and compute, for each op, the values that must be rooted across it (live-after ∪ heap operands the op exposes). It scans only `pending`, the heap values defined since the last trigger (or seeded at block entry): one passed over at a trigger is dead for the rest of the block, and one pushed is still rooted or was popped dead.
- `plan_frame` — the values that cross blocks and a trigger. A heap value live into a non-entry block and live across some trigger owns a slot in one per-function array, registered once as a scan root at entry (`IRFrameEnter`: `alloca [n x i64]`, a memset, one `sprout_gc_push_scan_root`) and popped by every exit's `IRUnroot` count; the value is stored (`IRFrameStore`) right after its definition and never pushed block by block. Everything else is block-local, rooted as before. No such value, or a single block, means no frame. Design, premises and numbers: [frame-slot-rooting-v0.md](frame-slot-rooting-v0.md).

**`IRTScalar` takes a witness.** A heap value tagged `IRTScalar` is never rooted, so a wrong tag is a
use-after-free. `IRTScalar` therefore carries a `type_kind.ScalarWhy`, exported without `(..)`: its
constructors are private to `stdlib/compiler/type_kind.sprout`, which is the only place that can
build one. A type-derived tag comes from `scalar_of_type` / `scalar_of_type_expr`; a field-code tag
from `scalar_of_field_code`; an element tested against an Int, Char or Bool literal from
`scalar_of_literal_pattern`. The other structural cases (`tuple_slot`, `ctor_tag`) are exported constants, so their
premise is checked by the caller, not by `type_kind`. To add a reason, add a constructor and its constant or function in
`type_kind` and state the invariant that makes the value non-heap in the comment above it. Tests
that hand-build IR use `testsupport.ir_fixtures.scalar`, which mints through `scalar_of_type_expr`;
`type_kind` has no test-only minting function.
`tests/conformance/type_error/scalar_witness_*.spr` pin the rejections.

**Per-op liveness is a query, not a set.** `BlockLive` indexes a block once — its
live-out plus the last op index using each name — and `live_after_at` answers "live
after op *i*?" from that. It is exact only for a name defined at or before *i*, which
is all `pending` and `rooted` ever contain; a name whose definition is still
ahead is the one case the index would answer differently. Materialising a set per op
instead cost one persistent tree per op, all alive at once, and `roots_across`
returning the whole live set for a later subtraction cost a list cell per live value
per trigger. On a 13k-op function both were quadratic.

**Frame slots, in the rewrite.** A frame value is stored right after its definition (a phi's after
the block's phi group) and is excluded from `pending` (`update_scope`, `seed_pending`), so
`roots_across` never returns it. The block-end pop stays where it was and counts the frame at an
exit: a block whose last op has no in-function successor and that does not end in a call that never
returns. A self-TCO loop keeps its heap parameter slots in the frame's first indices: `IRFrameSlot`
defines the slot name as a `getelementptr` into the frame where `IRTcoEntry` would `alloca`, and
initialises it from the incoming parameter, so `IRTcoLoad`/`IRTcoBack` are untouched and the loaded
values are rooted by the slot. Before each `IRTcoBack` an `IRFrameClear` zeroes the indices after
those slots (a frame of only TCO slots clears nothing), since every other frame value is dead there.
A stale slot costs retention, not safety: the collector looks every word up with
`sprout_heap_lookup`, so a zero or dead word is ignored or kept alive, never misread.

**Checker.** `SPROUT_VERIFY_ROOTS=1` (`just verify-roots`) runs `ir_verify.verify_rooting` on every
rooted function: it recomputes liveness over the whole CFG, then requires each heap value live
across a trigger to be rooted (on the block's root stack, or in the frame once stored), the stack
to be empty at block ends (the frame alone, at a non-exit block), and no SSA value to be live into
a TCO loop header. Details and limits: [gates.md](gates.md) §Root verifier.

**Why it matters:** rooting every `Int`-returning expression emits pointless
`alloca i64; store; sprout_gc_push_i64_root; …; sprout_gc_pop_roots(1)`. Profiling
N-queens showed 67% of CPU time in GC root calls, ~50% pure waste from Int args.
Type-aware rooting gave a measured **1.5–2.7× speedup** (N=12: ~1.5 s → 928 ms).

**Invariant:** when no source-level type is available, root conservatively (treat the value as heap). A spurious extra root is harmless; a missing root corrupts the heap. Do not treat `TVar` as non-heap — it may resolve to a heap type in monomorphized code.

**Cost shape of the emitted calls.** A context's live roots are the array slice
`pool[0..pool_top)` (`SproutRoots` in `sprout_runtime.c`), so a push is a bump and
`sprout_gc_pop_roots(n)` is one bounds check plus a subtraction — **O(1) in `n`**.
Emitting one batched pop is therefore strictly cheaper than `n` single pops, and a
deep live range costs nothing extra to pop. Only the *push* count is still linear in
the roots, and it is the largest single frame in allocation-heavy code
(bench/results-2026-09-20-gc-root-stack.md).

**The same policy applies to top-level `let` globals.** A runtime-computed `let` gets its storage slot registered as a *permanent* root in `@__sprout_init_globals` (`IRRegisterGlobalRoot`), and `ast_to_ir.global_root_ops` gates that registration on `type_is_non_heap_scalar` of the initializer's type. This gate was added later than the SSA-value one: the global path previously registered **every** `let` unconditionally, so the invariant above held for SSA values and silently did not hold for globals — `stdlib/math.sprout` alone contributed 33 permanent roots, every one an arithmetic `Double`. A permanent root is worse than a transient one: it is walked on every collection for the life of the process, and it feeds raw arithmetic bit patterns to a conservative scan. Const-eligible lets (`eval_const_expr_ir`: `TInt`/`TBool`/`TUnit` literals) never had this problem — they become `private constant` and are never stored to.

Regression tests: `tests/stdlib/compiler/test_scalar_global_no_root.spr` (globals — the four scalar types unrooted, a boxed ctor still rooted, and per-let discrimination in a mixed module); `tests/stdlib/compiler/test_ir_call_result_rooting.spr` and `test_ir_tuple_result_rooting.spr` (SSA values).

### In-place reuse — `IRReuseCtor`

Design: [linear-reuse-v0.md](linear-reuse-v0.md). `ast_to_ir` mints a token at a `match` arm over
an owned linear parameter's own cell (`TxEnv.owned` holds parameter SSA names) and the first
same-type, same-physical-field-count build on the path takes it: `IRReuseCtor dst token from_tag
ctor tag args barrier` replaces the `IRMakeCtor`. The only taker is `finish_make_ctor`.

- **Not a GC trigger; its uses are the token and the args.** The token is therefore live from
  the match to the rebuild and `ir_rooting` roots it across every trigger between them. A swept
  cell would be recycled under the rebuild. A direct caller's
  root on the argument hides a missing token root, so only a cell entered by a tail call shows
  it: `tock` in `tests/stdlib/test_linear_reuse.spr`, which fails under `SPROUT_GC_STRESS=1` if
  `op_uses` drops the token.
- **Lowering** stores the fields as `IRMakeCtor` does. Another constructor of the same type
  also rewrites the header's tag, keeping its low 14 bits and the arity
  (`ir_lowering.lower_reuse_header`, SYNC with `sprout_obj_write_tag`). A cell with a field
  that may hold a heap value then calls `sprout_gc_write_barrier`, as the `barrier` flag from
  `CtorInfo.scalar_only` says; the call allocates nothing, so `ir_rooting` does not see a trigger.
- **One token per path.** `TxEnv.reuse_ref` holds a stack of tokens. `if`, `match` and the
  unboxed-`Maybe` match push a frame, start each branch from the entry stack and leave a token
  taken after the join if any branch took it; a nested match's token sits above the outer one,
  which is the head again after the join. A construct without a frame is treated as one
  straight line, which only loses reuse.
- **A closure gets a fresh state and no owned parameters** (`closure_tx_env`). Its parameters
  resolve to the same `%p$name` as the enclosing function's, and it may run 0..n times. CPR
  result workers and the global-init body also build their `TxEnv` with no owned parameters; an
  argument worker keeps its fn's other owned parameters (§Argument CPR).
- **An inlined immediately-applied lambda is not a closure.** `translate_call` beta-reduces it
  (`let`, `where`, `|>`), binding a `borrowing` parameter to the lender's SSA, so `inline_tx_env`
  drops that SSA from `owned` for the body. The reuse state is shared; the body runs once.
- **The runtime never builds or reads a linear constructor**, so a reused cell's tag is
  invisible to it: no `SPROUT_RUNTIME_CTORS` entry names one (SYNC comment at
  `find_ctor_tag_by_name`).

### Bounds-check elimination — `stdlib/compiler/bce.sprout`

A typed-AST pass in `ir_pipeline`, after DCE and before Phase B, that clones a qualifying
self-tail-recursive loop `f` into `f` (entry test), `f$chk` (original) and `f$fast`. The clone's
accesses are the pseudo-callees `__sprout_vec_get`/`__sprout_vec_set`, lowered by `ast_to_ir` to
`IRVecGetU` and the existing `IRVecSetD`; the entry test uses `__sprout_vec_len`/`__sprout_vec_live`.
All are non-allocating, so `ir_rooting` treats them like the B1 ops: `IRVecGetU`'s result is rooted by
its `IRType` kind, and only stores of a non-heap scalar are unchecked. Switches and trace:
[debugging.md](debugging.md); design and numbers: [bounds-check-elimination-v0.md](bounds-check-elimination-v0.md).
The wrapper and projection recognisers (`wrapper_of`, `apply_wrapper`, `shape_converts`) live in
`stdlib/compiler/vec_wrappers.sprout`, shared with the next pass.

### Wrapper store inline — `stdlib/compiler/wsi.sprout`

A typed-AST pass in `ir_pipeline.compile_program_streaming`, before `dce.elim_unreachable` and so
before BCE. A call to a store wrapper (an unconstrained function whose body is one `vector_mutset`
over its parameters, each used once and in order: `mutvec_set`) is rewritten to the direct
`vector_mutset(mutvec_raw(g), i, x)` when the stored operand's type is `Int`, `Bool`, `Char` or
`Double` (`type_is_non_heap_scalar`). `ast_to_ir` then lowers it to the guard and an inline
`IRVecSetD`: no call and no write barrier, since a scalar creates no old-to-young edge. A generic
caller (`x: a`) and a heap value keep the call. The rule is the stored operand's static type after
substitution: the caller's own expression for a bare parameter, else the wrapper's node type. So a
generic wrapper that stores a sum or projection keeps its call (the type is its type variable), and
a monomorphic one (`vector_mutset(v, i, x + 1)` over `Int`) expands. A wrapper with arithmetic in an
operand expands only when every argument is a variable or a literal, so its overflow trap cannot
run ahead of a later argument's effect. A local binder cannot shadow a wrapper: wrappers are named
`module.name`, binders have no dot. `SPROUT_OPT_OFF=wsi` disables it; a direct scalar
`vector_mutset` still lowers inline. IR shape is checked by `scripts/b1_gate.sh`; design:
[scalar-store-inline-v0.md](scalar-store-inline-v0.md).

### Record let splitting and builder inlining — `stdlib/compiler/rec_inline.sprout`

A typed-AST pass in `ir_pipeline.compile_program_streaming`, after `dce.elim_unreachable` and
before BCE. `let x = R(..) in b`, with `R` a non-linear record and every free `x` in `b` the base of
a `.field` read, becomes one `let x$f$N$ri = e_f` per field in declaration order (the order a literal
lowers in), and each `x.f` reads its let: no record is built. Any bare use keeps the let. The
occurrence check (`splittable`, which allocates nothing; `subst` only rewrites) stops below a
pattern, lambda parameter or `do` step that rebinds `x` (for the steps after it only); `N` is a
program-wide counter and `$` is not an identifier character, so the new names are fresh.
The inliner (stage 2) copies the body of a small pure top-level function (at most 192 nodes after
its own calls inline, closed annotated types, pure, no dictionary parameter, not in a
recursive group and not calling itself, result a non-linear record or `Int`/`Double`/`Bool`/`Char`) when a record
allocation goes away: a record builder read by a splitting let, or a call whose field-only
parameter (read only by `.field` or passed to another field-only parameter) gets a builder call, a
record literal, or a variable bound by a splitting let. Callees are prepared callee-first over the call graph and
cached; a non-variable, non-literal argument is let-bound to `p$N$ri` in call order, every binder in
the copy is renamed to a fresh `$` name, and the copy is walked again so its own calls inline. That
re-walk would grow without bound (`h1 = h0 + h0 + h0`, down to `h6`, is 3^6 copies), so each
declaration, instance method and callee preparation has an `inline_budget` of 512 nodes: an inline
spends the callee's body size, a call the budget cannot cover stays a call, and its record stays
boxed. A callee body may hold `if` and `match` (any arms and patterns): `inst` renames every arm
variable, so a copy cannot capture, and `free_names` scopes them to their arm. A callee whose tail
branches into literals, variables and constants of its record is a branch builder (`Build`): a
let that reads its result by field is split through the branches, one let per field with the
scrutinee bound once and every arm variable and arm let renamed per copy (`split_branch`; what a
copy repeats holds no call, `branch_size`; the first trap is the call's,
[record-sra-v0.md §9.3](record-sra-v0.md)).
The lets a split makes are walked again, so a record field built by a call splits in turn. A `do` step
`let x = e` splits the same way (`walk_let_step`: the steps after it are the let's body), and a struct
extern's argument position reads its record by field: a bound record or a builder call passed there is
split and the call gets a literal of the fields' variables, which takes the flat shim
([record-sra-v0.md §10](record-sra-v0.md)). The walk keeps every name a binder above it binds (`Ctx.locals`) and checks it
in one lookup, `callee_at`: a call stays when its target is itself a local name, or when the
callee's free names (the top-levels its prepared body reads, call targets included) include a
local name at the call site. So the pass needs no bundler rename and runs on any program. Leading
pass-made lets (names ending `$ri`, never a bundler `$l_` local) float out of a split let's value.
`SPROUT_OPT_OFF=rec_inline` disables both. IR shape
and trap order are checked by `scripts/b1_gate.sh`; design: [record-sra-v0.md](record-sra-v0.md).

### GC safety linter

`just gc-safety-check` lints `runtime/sprout_runtime.c` for `const char*`/`char*` parameters live across `sprout_gc_maybe_collect_threshold()` calls. Run after editing any C builtin that allocates heap strings. Use `just gc-safety-check --strict` to fail on any finding; the default mode warns only. It finds function bodies by counting braces outside literals and comments, and exits 2 if that count drifts ([gates.md §GC safety linter](gates.md)).

## Names a pass writes after bundling

A pass that writes a name into a user body after bundling writes a top-level's name or a `__`
name, nothing else; see [prelude-name-identity-v0.md §5](prelude-name-identity-v0.md).

## Emitted SSA names: LLVM has ONE namespace for locals and block labels

`%x` and `x:` collide in LLVM's textual IR. Every compiler-minted name therefore carries a
`$`, which Sprout's lexer cannot produce in a source identifier: temporaries are `%t$N`, the
closure env pointer is `env$`, a TCO'd parameter arrives as `<p>$in`. Parameters were the
one exception — they reached the value namespace as the user wrote them, so
`fn f(entry: Int)` emitted `%entry` alongside `entry:` and clang refused the module with
`error: unable to create block named 'entry'`. The same was available for `join_N`,
`arm_i_j`, `body_i_j` and `tco_loop`, all legal Sprout identifiers.

`sprout_ir.temp_ssa` is the single source of `%t$N`; the translator and the rooting
pass both name temps through it, from one counter.

`sprout_ir.param_ssa` is now the single source of a parameter's name (`%p$<name>`). **Three modules
must agree on it** and all three go through the helper: `ast_to_ir` when it references a
param, `ir_lowering.lower_params` when it renders the `define` line, and
`ir_rooting.params_heap_origin_loop`, which keys its heap-origin set on these names — a
disagreement there is not a compile error, it silently stops seeding parameters and
under-roots them.

Only *parameters* were ever exposed. A `match` or `let` binding lowers to `%t$N`, which is
why `stdlib/fs.sprout` could always write `Ok entry`.

Two `_` parameters would share `%p$_`, and LLVM rejects a repeated argument name.
`lowering.name_wildcard_params` renames each `_` to `_$<position>` where params enter: fn
decls, instance methods, class wrappers, externs and lambdas. Renaming later, in `ast_to_ir`,
is too late: class wrappers, mutual-TCO trampolines and CPR workers forward params by name, so
each must be built from the renamed one.

Regression tests: `tests/conformance/run/param_named_after_block_label.spr` (compiles, links
and runs a function per label family), `tests/conformance/run/wildcard_params.spr`, plus T11/T11b in
`tests/stdlib/test_ir_codegen_closures.spr`.

## CPR extern ABI: width 2 only

The CPR (Constructed Product Return) path unboxes a call to a C-runtime extern
that returns a small ADT, instead of allocating it. Every such extern
(`ast_to_ir.unboxed_maybe_extern_name`) returns a `Maybe` as `SproutUnboxed2`, an
`unsigned __int128` with the tag in the low word and the payload in the high one,
declared `i128 @X_unboxed(...)`. It comes back in x0/x1 on AArch64 and rax/rdx on SysV.

It is an integer rather than a two-word struct because the declare must match clang's
IR type for the C function, not just its registers: LLVM will not inline a call whose
type differs from the callee's, so whole-program linking keeps the call. Clang spells
the struct `{ i64, i64 }` on x86_64 and `[2 x i64]` on AArch64, and `i128` on both.
On arm64, whole-program linked, the struct kept a base64 loop's reads as calls (87 ms);
`i128` inlines them (64 ms). `just cpr-declare-check` pins every declare to clang's
definition on the host ([gates.md](gates.md)). Sprout's own width-2 workers (Tier-2 and
tuple CPR) return `i128` too, since `IRCallUnboxed2` calls both kinds.

**The payload's kind comes from the producer's type** (`ast_to_ir.unboxed_payload_kind`):
`IRTScalar` only for `Maybe T` with a scalar `T` and `Just`'s field the type parameter
(`field_kinds` `"_"`), so a `Maybe Int` payload is never rooted. Every other width-2 type stays
`IRTUnknown`, `Result` included: a `do` bind's short path rebuilds `Err(val)` with an allocation,
and an `Err String` payload must stay rooted across it. `@f_argw`'s `$val` parameter takes the
same kind from the scrutinee's type.

**Arm shapes.** A `match` over a Tier-1 extern takes the unboxed path when every arm is `Nothing`,
`Just <var>`, `Just _` or `_` (`is_simple_maybe_arm`); a `Just <Int or Char literal>` arm
(`just_literal`) is also accepted when the payload kind is scalar, and lowers to a tag test block
followed by a payload test block; a tuple column takes the same arms (`bind_unboxed_field`).
Tier-2 workers and `@f_argw` do not take a literal arm
([inline-byte-reads-v0.md §4.3](inline-byte-reads-v0.md#43-the-payload-kind)).

**`bytes_get` and `str_byte_at` lower inline, not to a call.** Under a scalar payload kind,
`emit_unboxed_producer` builds the C body's checks as blocks (`ast_to_ir.emit_inline_byte_read`),
with `IRLoadWord` and `IRLoadU8`: unchecked, non-allocating loads whose scalar result `ir_rooting` never
roots. A worker whose tail is the read does the same. The `Bytes` data load
and the byte load are adjacent: nothing that can allocate sits between them, so the buffer cannot be
freed in between (`tests/stdlib/test_ir_codegen_cpr_maybe_externs.spr`). The other CPR externs stay
`IRCallUnboxed2`. Design: [inline-byte-reads-v0.md](inline-byte-reads-v0.md).

**`stdlib.foreign` lowers to five ops, none of which allocates.** `IRLoad` and `IRStore` carry a
`MemChunk` (width and unsigned, signed or float) and lower to `inttoptr`, a non-`inbounds`
`getelementptr i8` (the address is foreign) and an `align 1` `load` or `store`, widened or
truncated to `i64`. `IRMemMove` and `IRMemSet` clamp the length with `icmp` and `select`, then call
`llvm.memmove.p0.p0.i64` or `llvm.memset.p0.i64`, all in one block: a branch would open a block
inside `lower_op`. `IRKeepAlive x` is a use of `x` that emits no code; `op_uses` lists it, so `x`
stays rooted up to it. `ir_rooting` classifies all five as non-triggers.

**The lend is the one exception to the adjacent data-load rule.** `unsafe_lend_bytes(f, x)` reads
`x`'s `data` word (offset 8 of a `BytesVal`), calls `f` on it, and the address is used after `f`
allocates. So `ast_to_ir` emits `IRLoadWord`, `IRApplyClosure(f, address)` and `IRKeepAlive(x)`
together: the call triggers, `x` is used after it, so `x` is rooted across it. No Sprout source
orders these, so a stdlib edit cannot move the use before the call, and no pass may drop or
reorder the keep-alive (the TCO rewrites and `drop_unused_stack_resets` keep ops they do not
rewrite). An empty owner lends a read-only sentinel, the address of `IRStrConst("")`, which is a
constant per lend site: every lending function goes through one private `lend` in
`stdlib.foreign`. `tests/stdlib/compiler/test_ir_mem_ops.spr` checks that `x` is pushed as a root
with the keep-alive and not without it. Design: [foreign-memory-v0.md](foreign-memory-v0.md) §4.5.

**Windows x64 does not fit.** MSVC returns a 16-byte struct through `sret` and
clang returns `__int128` in XMM0 there, and `cl.exe` has no `__int128`, so neither
form matches the declare. Nothing builds the runtime for Windows yet; see `BACKLOG.md`.

**Constructor tags are a compiler-to-runtime symbol family.**
`ir_lowering.collect_ctor_globals` emits `@"sprout_tag$<name>" = constant i64 <tag>` for every
registered ctor, the name's `.` spelled `$` and the symbol quoted and escaped like `.cname`
(`sprout_tag$Just`, `sprout_tag$stdlib$chan$Got`). A name holds `$` only as the first char of
the entry module `$entry`, so the mapping cannot collide (`$entry.Just` →
`sprout_tag$$entry$Just`). The runtime names
the ctors it builds in one list, `SPROUT_RUNTIME_CTORS`, and defines each symbol **weak, hidden**
`const long long = -1`. `SPROUT_TAG(sym)` returns the constant when it is `>= 0`; else it
caches the answer of `sprout_ctor_tag_lookup`, the cold fallback and the only caller of
`find_ctor_tag_by_name`. A ctor missing from the list is an undeclared identifier at its use.
Under whole-program linking the strong definition wins and LLVM folds the tag, so an inlined
`_unboxed` read or a runtime ctor builder carries no lookup, which would otherwise push its
caller past the inline threshold. The `-1` default covers a module without the symbols: the
committed seed before a reseed, `tests/c_runtime`, a program that does not link the ctor's
module. Two emitted modules linked together would define them twice; nothing does.
These are the runtime's first weak symbols: Mach-O and ELF prefer a strong definition, COFF
differs, and Windows x64 has no CPR externs (above). `just ctor-tag-fold-check` pins it
([gates.md](gates.md)).

**There is no width-3 extern, and no lowering for one.** Clang returns a 24-byte
struct through a hidden `sret` pointer, so a `{ i64, i64, i64 }` extern declared
the direct way links, verifies and returns garbage. Adding a width-3 extern means
adding an sret declare and call path first. Sprout-to-Sprout width-3 workers (tuple CPR)
are unaffected: LLVM agrees with itself, so they return directly.

## Bool-returning externs must be defined `long long`, never `_Bool`

**ABI invariant — sibling of the CPR width mismatch above, and silent the same way.**

`extern fn f(…) -> Bool` lowers to `declare i64 @f(…)`. The caller therefore reads the **full 64-bit** return register and treats any nonzero value as `true` (Sprout's `Bool` is an `i64`; `b == true` lowers to `icmp eq i64 %b, 1`). A C definition returning `_Bool` does **not** satisfy that contract: on x86-64 SysV, `_Bool` is returned in `AL` with the upper 56 bits of `RAX` **undefined**. Clang emits `sete %al` and leaves whatever the previous call returned in the high bytes, so `false` reads back as a nonzero `i64` — as `true`.

**So: any function reached through `extern fn … -> Bool` returns `long long` 0/1.** `str_eq` is the one legitimate `_Bool` in the runtime, because it is lowered specially (`declare i1 @str_eq(ptr, ptr)` + `zext`, see `IRStrEq` in `ir_lowering.sprout`) and its declaration matches its definition.

**Why this class of bug hides so well.** Four builtins (`str_starts_with_at_byte`, `str_starts_with`, `regex_is_match`, `term_is_interactive`) were `_Bool` for their entire history:

- **Platform-conditional.** arm64 leaves the register clean in practice, so no macOS run can catch it. It is live only on x86-64 — which is what CI and the release artifacts build.
- **Input-conditional.** It bites only where the function falls through to a comparison. An early `return 0` compiles to `xorl %eax, %eax`, which zeroes all of `RAX`, so the *same function* is correct for some inputs and wrong for others.
- **It hid itself from the audit gate.** `check-approved-builtins` once grepped for `^long long <name>(`, so a `_Bool` definition was invisible to `runtime/APPROVED_BUILTINS` too — the ABI mismatch and the missing allowlist entry had one cause. The gate now builds its set from the Sprout side (every `extern fn` and every `declare` in the emitted IR header) intersected with the runtime objects' defined symbols, so the return type no longer matters.

It surfaced only when a new test called `str_starts_with_at_byte` with the first inputs in the repo's history that returned false via the comparison path.

**A C function that returns `bool` is not reached through `-> Bool`:** declare it `-> U8` (`stdlib.foreign`). The call truncates the result to `i8` and zero-extends it itself, so the upper bits of `RAX` never matter, and `extern-abi-check` accepts `i8` against clang's `i1`. The `long long` rule is for `Bool` only, whose `i64` convention has no truncation.

**How to apply:** when adding a builtin used as `extern fn … -> Bool`, write `long long` and return `? 1 : 0`. `tests/stdlib/test_bool_extern_abi.spr` asserts every such builtin returns a *canonical* Bool (`b == true || b == false`), which detects a dirty register regardless of which code path produced it — add new Bool externs there.

## Extern calls convert per C class

`ast_to_ir.collect_extern_decls` gives each `extern fn` an `ExternAbi`: a `CClass` per parameter
and one for the result (`c_class_of`, the single place the classification rule lives). Lowering
keeps them in a dictionary keyed by the extern's name (`ir_lowering.extern_abi_table`), threaded
beside the string table. A name is left out when a Sprout `fn` defines it (`ast_to_ir.defined_fn_names`
on the streaming path, the lowered functions' names on the batch path) or when `runtime_declares`
already declares it: such a name keeps `i64` calls. `IRCall` does not change; the `IRCall` arm of
`lower_op` looks the callee up and, when it is there, calls `lower_extern_call`, which converts each
argument and the result by class and writes the `declare` with the same types. Every path to an
extern ends in an `IRCall` (a direct call, the eta wrapper `synthesize_eta_wrapper`, the CPR worker),
so none of them converts on its own. A `CDouble` argument is `bitcast i64 to double` and its result
`bitcast double to i64`; a result is a scalar, so `ret_irtype` leaves it unrooted.

A `Unit` result is `CVoid` (`c_class_of` with `is_result`; a `Unit` parameter stays `CI64`). The
`declare` is `void`, the call is `call void @f(…)` with no binding, and the next line binds `%r` to
the Unit constant, `add i64 0, 0`, as `IRConst 0` lowers. `ir_rooting` runs before lowering and sees
the same `IRCall` with the same `IRType` as before, so rooting and `calls_nonallocating_extern` do
not change. `type_kind` tells Unit from other heap types with `ReprUnit`, so a `wrap` or alias of
`Unit` classifies too. The C function must be `void`: an `i64` definition fails `extern-abi-check`.

The `stdlib.foreign` boundary wraps classify by canonical name: `type_kind` resolves `F32`, `I8`…`U32`
to `ReprCScalar name` and stops there, where any other `wrap` reads through to its inner type, and
`c_class_of` maps the name to `CFloat` or `CInt width signed`. They are still non-heap scalars for
rooting and for a constructor's field code. A `CFloat` argument is `bitcast i64 to double` then
`fptrunc` to `float`, and a result `fpext` then `bitcast`. A `CInt` argument is `trunc`ated to its
width, with `signext` or `zeroext` on the parameter in the `declare` and at the call; the `declare`'s
result has no attribute, and the call `sext`s or `zext`s it from its own width, so the bits a callee
leaves above a narrow result are never read.

A name in `extern_skip_names` keeps its header `declare` and `i64` calls, so it must not be an
extern with a class other than `i64`. `ir_lowering.extern_header_conflict` finds one: the streaming
path (`ir_pipeline.assemble_result`) fails the compile, and the batch `lower_program` panics.

A **struct extern** is an `extern fn` that takes or returns an `extern type` (a record with C
layout, `stdlib/compiler/c_layout.sprout`) by value, through any alias. `c_layout.struct_externs`
finds them; `build_fn_arities` records each with `FnInfo.struct_extern` and no CPR result. The
argument of a struct extern is a record handle where C expects a struct, so nothing calls one
directly: a call (`translate_struct_extern_call`) and a use as a value (`translate_struct_extern_value`,
the `TVar` eta path) both go through the **shim** `__sprout_cshim$<f>` (`shim_for`, `build_shim`), the one
chokepoint where fields are stored to and loaded from C layout. Its `IRCSlot`/`IRCCall` ops are below; the
`Marshal` it is built from is in `ProgEnv.marshalled`, the second result of `collect_extern_decls`, which
holds exactly the struct externs `ir_lowering.extern_abi_table` keeps. A struct extern not in it
(a header name, which is a conflict; or no usable target) is an `Err` from `unmarshalled_error`. No
worker is planned for one, and `emit_worker_for` (`reject_struct_extern`) is an internal-error
backstop. The shim is an ordinary `IRFunction` pushed on the referencing function's lifted list and
memoised in `eta_wrappers_ref` by the extern's name, so the rooting pass, the streaming pre-pass and
the lowering treat it as any lifted function, and the allocations in it (a result's records) are rooted
by the ordinary rules. Both builders bind the final `ProgEnv` once, after `collect_extern_decls`.

A struct extern has a second shim, `__sprout_cshim_flat$<f>`, for a call that passes a record literal in a
struct position (stage 3D): it takes the struct's scalar leaves instead of a record handle, so the
literal is never allocated. `build_shim` makes both, and `shim_args`, `store_fields` and the slot and
`IRCCall` ops are shared; the only difference is `LeafSrc`, where a leaf comes from (`IRGetField` of the
record parameter, or the next leaf parameter). The call site is `flat_args` in
`translate_struct_extern_call`; a literal's fields come from `record_literal_exprs`, which the record
literal's own translation also uses, so declaration-order evaluation is decided once. The flat shim is
memoised in `eta_wrappers_ref` under `"flat$" ++ f`. Its leaves are scalars, so the rooting pass roots
nothing for them. A value use of the extern and a call with no literal argument keep the record shim.

`ast_to_ir.collect_extern_decls(decls, table, fn_arities, tgt, roots)` writes the `declare` of each
extern that survived DCE, a struct extern included, once per compile and only for a program that
has one (a program without a struct extern never builds the layout tables). A struct extern is
declared only for a known target; with none it is left out, and no error. Under `roots =
dce.AllExterns` it needs one: `NoTarget` is `by-value struct `V` in `f` needs `--target``, an
unsupported one `target `raw` is not one of the supported C ABIs`. The struct externs
(`c_layout.struct_externs`) are found once, in `ir_pipeline.compile_program_streaming_for`, and
handed to `dce.elim_unreachable_for` and `ast_to_ir.new_prog_env_for`; the first set is read off the
program before DCE, a superset of the second, which is enough for a lookup by name. `c_abi.classify(abi, params, result)` is the classifier. Its input is
the extern's parameters and result as scalar classes or `c_layout.CStructShape`s (size, alignment,
leaves with offsets and kinds), its output the `ExternAbi` the declare is written from:
`CStructArg` and `CStructRet` carry a `StructPass` (`DirectSplit`, `DirectAgg`, `DirectInt`,
`ByVal`, `Indirect`) and a `StructRet` (`RetDirect`, `RetSret`). SysV counts registers over the
whole parameter list, scalars included. `ir_lowering.declare_text` writes them: an `sret` pointer
first, a split struct as several parameters, `align` on an indirect pointer.
`ir_lowering.struct_call_error` rejects, per function, an `IRCall` of a declared struct extern and
an `IRCCall` of any name that is not one (streaming: an `Err` from `ir_pipeline.emit_one_fn_rooted`;
batch: a panic like the header conflict).

**`IRCSlot` and `IRCCall`** (stage 3A of `docs/c-structs-v0.md`; the shim is the only producer). `IRCSlot slot size align` is a zero-filled stack slot whose address is
the i64 SSA `slot`; `IRCCall r kind f args ret_slot` calls the struct extern `f`, with a slot
address in each struct position and the result slot (`""` for a non-struct result) as a hidden
operand. In `ir_rooting`, `IRCSlot` is a non-trigger with a never-heap result that uses nothing; a
slot address is not a heap handle, so it is never rooted. `IRCCall` is classified as `IRCall` is: a
call decided by its callee (an extern, so a trigger), a result heap iff `kind` is, operands exposed,
uses `args` and `ret_slot`. `ir_lowering.lower_fn_with_abis` hoists every `IRCSlot` of a function
into one `alloca [N x i8], align A` per slot right after the entry label, ahead of `IRFrameEnter`
and `IRTcoEntry`, so a slot is allocated once per activation; the op itself is a `memset` and a
`ptrtoint`. The `IRCCall` arm loads or passes each struct position by its `StructPass` through
`struct_pass_entries`, the function the `declare` is written from, so call and declare agree.
`ir_lowering.slot_extent(win_x64, class)` is the one size and alignment rule for a slot (the larger
of the struct and what is loaded or stored, alignment at least 8): the shim and lowering's tests
both use it. Clang's verifier does not compare a call's types with the `declare` (opaque pointers),
so `tests/stdlib/compiler/test_cslot_lowering.spr` compares them as text.

**`IRCFnPtr`** (stage 1B of `docs/c-callbacks-v0.md`; `ast_to_ir.translate_callback_call` is the only
producer). `IRCFnPtr r f abi` is the address of the C thunk of top-level function `f`, with `abi` the
C classes of `f`'s parameters and result. In `ir_rooting` it is a non-trigger with a never-heap
result that uses nothing, as `IRCSlot` is. `ir_lowering` writes `r = ptrtoint ptr @f$cb to i64`, and
`walk_blocks_for_globals` writes, once per `f` per module (a key beginning `@` in `statics`), the
thunk `define internal [signext|zeroext] <cret> @f$cb(<cty> %a0$c, ...)`: the foreign-thread check
(a load of `@sprout_callback_thread_ok`, a branch to `sprout_callback_foreign_thread`), the depth
increment, each parameter converted to `i64` (`extern_result_conv`, as a result C returned), the call
of `@f`, the decrement, the result converted back (`extern_arg_conv`). Parameters carry no
`signext`/`zeroext` (on a definition they are a promise about the caller); the result does. Once per
module, ahead of the first thunk, it also declares `sprout_callback_foreign_thread` and the two
runtime data symbols (`sprout_callback_depth`, `external global i64`; `sprout_callback_thread_ok`,
`external thread_local global i8`); a user `extern fn` of one of the three names is
`extern_header_conflict`. A program with no `c_callback` is byte-identical to before. The runtime
side is `sprout_no_park_check` (`runtime/sprout_scheduler.h`), `sprout_callback_no_park` and
`sprout_callback_exit` in `runtime/sprout_runtime.c`.

A callback with a by-value struct position (`c_callback`, #926 1C) gets the same outer thunk with a
different parameter list and body, plus an inner ordinary function. `translate_callback_call` takes
the classes from `struct_extern_abi` (so a missing `--target` is the struct extern's error) and
`callback_inner_for` mints `__sprout_cb$f` as an `IRFunction` (memoised in `eta_wrappers_ref` under
`"cb$" ++ f`, registered in `lifted_idx_ref`, one `i64` per position plus one last for a struct
result's slot address). Its parameters are all `IRTScalar(type_kind.struct_call_result)`: each is the
address of C's copy, on the C stack, which the collector must never trace. Each struct parameter is
one `load_record`, the first record rooted across the second's allocation and the call, and a struct
result is `store_fields` into the slot, which allocates nothing and needs no root. The thunk text is
`callback_thunk_text`: the parameter list is `struct_pass_entries`/`sret_entries`, `Direct` structs
are stored into entry-block allocas (static, so no stack growth per call), `ByVal` and `Indirect` use
the incoming pointer, and a `RetSret` result slot is the hidden first parameter. A scalar-only
callback stays one text thunk, byte-identical to 1B. The thunk also puts `@sprout_callback_struct`
in `statics`, which makes `abi_marker_globals` emit the ABI marker. `check_extern_abi.sh --callbacks`
reads the thunks as the C functions they implement (`docs/gates.md`).

A module with a struct extern in its `declare`s also gets an ABI marker: `abi_marker_globals` adds
`@__sprout_abi_<abi> = external global i8` and an `@llvm.used` reference to it, and the runtime
defines the host's (`runtime/sprout_runtime.c`), so IR classified for another ABI fails to link
naming the marker (`docs/c-structs-v0.md` §4.3, premise 5). The extern-type rules (`c_layout.check_decls`) run in
`checker.typecheck_enforced`, on bundled declarations, because they compare canonical names.

`dce.elim_unreachable` does not root a struct extern: it is kept only when live code names it
(`dce.ExternRoots`, `ScalarExterns`), so a binding module's unused struct externs cost nothing.
`--declare-all-externs` is `AllExterns`, today's rule of every extern a root, for the ABI gate.

The target (`stdlib/compiler/target.sprout`: `Target`, `TargetArg`, `abi_of`, `abi_marker`)
comes from the driver's `--target <triple>` and rides in `ProgEnv.target`, through
`ir_pipeline.compile_program_streaming_for` (`compile_program_streaming` is it with `NoTarget`) and
`ast_to_ir.new_prog_env_for`. Only `collect_extern_decls` and `target.marker_for` (read by
`ir_pipeline` and `ir_lowering.lower_program_for`) read it, and `infer` never sees one.
`just test-target-flags` holds both flags, the import-only case and the no-target cases;
`--emit-c-layouts` replaces the IR with each extern type's size, alignment and offsets for the
layout check of `just extern-abi-struct-check`.

### C value handles (`c_handle_*`)

Design: `docs/c-handles-v0.md`. The four names are in `source.foreign_intrinsic_set`; a call is lowered
by `ast_to_ir.translate_handle_call`, beside `c_callback`'s `translate_call_site_intrinsic`.

- **The check is a post-pass.** `checker.enforce_c_handles` walks the solved typed AST for each call of
  `c_handle_new`/`_get`/`_free`: its type is ground (`chandle_key.key_of` finds a key) and not linear
  (`linear_check.first_linear_witness`), else the design's §6 message, at the call. Not an infer-time
  `BoundObligation`: that would park and consume at four declaration boundaries. `infer.unbounded_vars`
  skips these declarations so the generic "add `where linear a`" advice does not pre-empt the linear
  message, and `infer_var` rejects the three as values (`source.handle_value_message`).
- **The key is `chandle_key.key_of`**, an exact type identity: canonical names, parenthesised, each
  function's ownership and closed effect row, a thunk apart from `() -> R`. It is not
  `types.type_to_string`, which drops modules and parentheses. `ast_to_ir` computes it from the
  pointer's final type (`chandle_key.payload_type`: the call's result for `new`, its argument for the
  others, since effect subsumption lets the argument's own type differ); a type with no key there is
  an `Err` backstop. Only a skolem or an existential head has no key among the `$` names: a file with
  no `module` header names its types `$entry.<T>`.
- **Ops.** `IRChandleKey(r, key)` is `r = ptrtoint ptr @"__sprout_chandle.<key>" to i64`; the global is
  `linkonce_odr constant i8 0`, never `unnamed_addr`, written once per module (`walk_chandle_global`),
  so every module that names a type agrees on one address. `IRChandleLive(r)` calls
  `sprout_chandle_live`. A module with either op declares the four `sprout_chandle_*` symbols once
  (`chandle_runtime_text`, tracked in `statics`), so no other program's IR changes. They are `i64`
  declares, as a pointer argument is everywhere (`check_extern_abi.sh` reads `ptr` as `i64`); `get` is
  `i128`, the `SproutUnboxed2` of the `_unboxed` externs.
- **The `Result`** is built at the block layer (`handle_result`): compare the status word with 0 and
  1, make `Ok(payload)`, `Err(Stale)` or `Err(WrongType)`, join with a phi. The constructors are not in
  `SPROUT_RUNTIME_CTORS`, so the runtime allocates nothing. `sprout_chandle_get` is in
  `ir_rooting.is_nonallocating_unboxed_read`: it runs no collection, and the `Ok` that follows is the
  allocation the rooting pass sees. The intrinsics get no CPR worker (`fn_arities_from`): a worker
  would call a symbol that is not one.
- **User names.** A user `extern fn c_handle_*` is `bundler.foreign_decl_error`; one named
  `sprout_chandle_*` is `extern_header_conflict` (`chandle_runtime_names`). A user's own `fn
  c_handle_new` in another module is a different canonical name and is untouched.
- **32-bit targets.** `translate_handle_call` and `translate_handle_live_call` refuse all four when
  the driver's target has 32-bit pointers (`target.has_narrow_pointers`, read off the lower-cased
  triple for the ones `parse_triple` does not know; `x32`, `n32` and `ilp32` triples no longer
  parse). No target, or a 64-bit one, is accepted.

### C listeners (`c_listener`)

Design: `docs/c-listeners-v0.md`. `c_listener` is in `source.foreign_intrinsic_set`; a call is lowered
by `ast_to_ir.translate_listener_call`, beside `translate_callback_call`.

- **The check is `c_callback`'s.** `infer.listener_argument_error` takes the same name rule and
  `unifier.record_callback_site` records the call with a listener flag; `checker.enforce_c_callbacks`
  runs `callback_signature_error` for it with the prefix ``c_listener `f` `` and adds the two listener
  rules (a `Unit` result, no struct parameter). No effect of `f` flows into the call: `f` runs in
  `poll` and `wait`, so `c_listener` is `!{IO}` as declared.
- **`IRListenerAddr r f slot? abi`** is the address of `f`'s slot global (`@"__sprout_listener.<f>"`) or
  of its thunk (`@"<f>$listen"`). In `ir_rooting` it is a non-trigger with a never-heap result that
  uses nothing, as `IRCFnPtr` is. `walk_listener_global` writes, once per `f` per module, the slot
  (`linkonce_odr global ptr null`, not `constant`, not `unnamed_addr`), the thunk (`linkonce_odr`, so a
  link of two modules keeps one) and, ahead of the first, `declare`s of `sprout_listener_open`, `post`
  and `take`. A user `extern fn` of one of the three is `extern_header_conflict`
  (`listener_runtime_names`).
- **The thunk is text only** (`listener_thunk_text`): a `c_callback` thunk's parameter list and
  conversions (`callback_decls`, `callback_param_convs`), each word stored into an `alloca [n x i64]`
  (`n >= 1`), then `call void @sprout_listener_post(ptr @slot, ptr %w)`. No thread check, no depth
  counter, no GC call and no root push: a foreign thread has no task and no root stack, and the code
  touches only its own stack and the runtime's queue. The conversion is the thunk's, so the words are
  Sprout `i64`s.
- **The dispatch** (`build_listener_dispatch`) is an ordinary lifted function `__sprout_listen$<f>(env,
  st)`, minted at the first reference in `listener_dispatch_for` (memo `ls$<f>` in `eta_wrappers_ref`,
  registered in `lifted_idx_ref`) and held in the `CListener` as a static closure. It `IRCSlot`s the
  words, calls `sprout_listener_take`, and on 1 loads each word with `IRLoad` and calls `f`. Its values
  are scalars (`type_kind.c_listener_word`): a state address, a count and a stack address are never
  traced, so no root is held across `f`.
- **No new root source.** The slot is a C global and the state block is C heap, neither GC memory; the
  queue holds words, not Sprout values, so a call that carries a heap pointer must name it through a
  value handle (`docs/c-handles-v0.md`). `listener_open` builds the `Result` at the block layer as
  `handle_result` does: the sign of the generation picks `Err(ListenerBusy)`, `Err(ListenerCapacity
  capacity)` or `Err(ListenerResources)`, else `Ok(CListener state generation thunk dispatch)` with the
  state read back from the slot.
- **The rest is Sprout.** `poll` and `wait` are `stdlib/foreign.sprout` over private `extern fn`s
  (`sprout_listener_queued`, `park`, `stop`, `count`, `close`); `close` reads its three counts through
  a lent `Buffer`.

### C closure slots (`c_closure_slot`)

Design: `docs/c-closures-v0.md`. The three intrinsics are in `source.foreign_intrinsic_set`; `infer` refuses
them as values (`is_declared_c_closure`).

- **The check is a post-pass**, `checker.enforce_c_closures`, over the solved typed declarations: a slot's
  type (from the `let`'s resolved type through `typed_ast.type_to_type_expr` and
  `c_layout.classify`), a stray `c_closure_slot()`, the concreteness of the slot at each install, and the
  static arity check of a lambda or top-level function written at an install. A named function with a
  different number of parameters than the slot has arrows is a type error first (`infer`); the static
  check reaches a function that returns a function.
- **The slot's `let` is a runtime `let` with a special initializer.** `synthesize_init_body_loop` sees
  `typed_ast.is_closure_slot_init` and calls `translate_closure_slot_init`: two `IRClosureSlotAddr` ops
  (the word's address and the thunk's), one `IRMakeCtor` of `CClosureSlot`, and an `IRRegisterGlobalRoot`
  for the word. `dce.is_rooted_decl` does not root such a `let`: an unreferenced slot goes with its word,
  thunk and dispatch, the one exception to "every top-level `let` is a root".
- **The word is a permanent root.** `@"__sprout_cslot.<name>"` is an `internal global i64 0` registered
  with `sprout_gc_register_i64_root`. The GC is non-moving, so a closure stored in it is marked as a root
  and needs no write barrier. A `replace` allocates its `Just` while the old closure is still in the word,
  and stores afterwards.
- **The thunk is text** (`closure_thunk_text`, written by `walk_closure_slot_global`): a `c_callback`
  thunk's prologue (thread check, depth up, conversions), then a load of the word, a zero test whose
  branch is the K3a trap (`panic`, after the depth increment, so it leaves by the callback exit path)
  and a call of the dispatch `__sprout_cl$<name>(closure, words...)`.
- **The dispatch applies without the arity check.** `build_closure_dispatch` is
  `build_callback_inner` with `IRApplyClosureUnchecked` (a sibling of `IRApplyClosure`, not a flag: the
  op has no `sprout_closure_arity_check` before the indirect call). The check is `IRClosureArityCheck`,
  emitted by `c_closure_set` and `c_closure_replace` before the store, so it is paid once per install
  and not once per call. The new ops have an arm in every `ir_rooting` table `IRListenerAddr` has
  (`IRClosureArityCheck` uses its closure, so it stays live to the check).

## Tuple-CPR and intra-function tuple SRA (scalar replacement)

Design + status: `docs/scalar-replacement-v0.md` (Appendix B, LANDED). Distinct from the
extern-CPR path above — these workers are **Sprout-defined and Sprout-called**.

- **Tuple-return CPR.** `match f(args) with (a,b[,c]) ->` over a top-level fn returning a
  scalar 2-/3-tuple routes to `@f_worker` returning the fields by value
  (`IRCallUnboxed2`/`IRRetUnboxed2` at width 2; `IRCallUnboxed3`/`IRRetUnboxed3` at width 3).
  **Width 3 returns `{i64,i64,i64}` DIRECTLY — no sret.** The sret warning above is about the
  LLVM-to-C boundary; a tuple worker never crosses it (both sides are Sprout-emitted LLVM,
  which is internally self-consistent). Adding sret here would be wrong.
- **Single width oracle.** `scalar_tuple_width(table, t) -> Maybe Int` is consulted by the router, the
  worker's declared return type, the repack tail, and the worker-chain — so the call-site op and
  the worker's `ret` type are derived from one number and cannot diverge, given one `ProgEnv.transparent`
  table (a tuple of `wrap H = Int` is a scalar tuple). A mismatch fails
  `opt --passes=verify` loudly, never a silent wrong-registers return.
- **Intra-function SRA (do-block-localized).** `let x = <producer>; …; match x with (tuple-pat)`
  is scalar-replaced: the tuple never allocates, an `if`-producer merges fields via N per-field
  phis, and fn producers become width-w workers. Worker-collection and `translate_do` share the
  shadow-free `sra_core_eligible` oracle (translation adds `worker_callee_routable`, the
  shadow check plus the `cpr_result_known` filter ⇒ translation ⊆ collection, so every worker
  called is emitted). Soundness = a **default-deny** escape check (`sra_escape_ok` over the
  exhaustive `compute_free_vars`): `x` may escape nowhere but the one
  consuming scrutinee. A `sra_rest_plain` guard bars a Maybe/Result do-bind in the continuation
  (those reset the SRA map), confining the change to `translate_do`.
- **Tuple-literal split.** `match (e1, …, en) with`, where every arm is a tuple pattern or `_`,
  builds no tuple (`split_tuple_items`): the elements are evaluated left to right and the arms
  bind them directly (`FieldSource.SplitFields`). `let`/`where`/do-`let` over a literal lower to
  this match too. The scrutinee name is a placeholder no op defines; `TxEnv.split` keys the
  elements by it, so a nested tuple match in an arm reads its own scrutinee. An arm binding the
  whole tuple (`| t ->`) keeps the boxed path, and so does an inner literal (`((a, b), c)`).
  A binder bound straight to an owned parameter is that parameter's SSA, so a nested match
  may reuse its cell. An element whose column of sub-patterns a single `match` would unbox
  (`split_column`, judged by `unboxed_maybe_match_target`) is called unboxed, `@f_worker` or
  an extern's `_unboxed`: its arms test the tag and bind the payload with no box
  (`SplitElem.UnboxedElem`), so `match (vec_get(i, xs), vec_get(i, ys))` allocates nothing.
  `collect_wc_split` puts the same columns through the emission scan, so the worker exists.

### Result-worker self-TCO

A worker tail that `translate_tail_unboxed` cannot unbox (a multi-arm match, a `let`) is the boxed
body plus a repack of its box into `{ tag, val }` (`translate_tail_catchall`), which records the box
in `TxEnv.worker_boxes`. A boxed self-call that reaches a box only through phis would have the
worker return the repack of `f(args)`, which is what `@f_worker(args)` returns, so
`tco_rewrite_worker` (called by `emit_worker_fn`, before rooting) turns it into a `tco_loop`
back-edge. It reuses the boxed pass's hit collection and assembly, and returns the worker as it was
when there is no hit, when the guard rejects a box's hits, or when a phi would lose its last
incoming.

The guard (`tco_guarded_hits`) is shared by the worker pass, the boxed `tco_rewrite` and mutual TCO
(`mutual_collect_hits_ix`), which guard their hits from each `ret` operand. A self-call reaching the
root through phis is a tail call only when nothing runs between it and the return, so a root's hits
survive only when:

- every other phi on the chain sits in a plain join: phis and one `br`. A join holding an effect
  would be jumped over: `let r = if n == 0 then 0 else f(n - 1)`, a `print_str`, then `r`
  printed only `step 0`. Each join is also the predecessor its incoming names: a phi that feeds
  another on the chain must sit in the block the incoming comes from, since a block between them
  (an effect, say) would be skipped by the jump.
- the root's block is its phis and then its consumer: `IRRet(root)` (boxed, mutual) or the repack's
  first op `IRGetTag(tag, box)`. `translate_tail_catchall` records the box with that tag in
  `TxEnv.worker_boxes`, so the repack's start is identified by name, not by label.
- no value on the way has another use, or a jump would drop it: the `+ 1` of
  `let r = if c then f(..) else b in match r with | Just v -> Just(v + 1) | Nothing -> r`.

The function-wide facts (used names, every phi) are built once per function, and only when a
candidate hit exists. Only `name == self_name` calls are hits in the worker: a mutual group's calls
stay boxed. A self-call that is a direct tail (`if c then x else f(..)`, no phi) is not a hit and
still calls the boxed `@f`. Pinned by `tests/stdlib/compiler/test_ir_worker_self_tco.spr`,
`tests/stdlib/test_cpr_worker_self_tco.spr`, `tests/stdlib/test_self_tco_shared_value.spr` and
`tests/stdlib/test_tco_join_effects.spr`.

### Result-worker unboxed exits

After the self-TCO pass, `ux_rewrite_worker` (called by `emit_worker_fn`, before rooting) returns a
constructor exit unboxed. A catch-all worker tail otherwise builds each exit's constructor, sends the
box through the join phis and reads it back in the repack (`IRGetTag`, `IRGetField`): a `Just` per
lookup and a `sprout_tag` call. An exit is a phi incoming of a recorded box, directly or through plain
joins (the TCO guard's rule: phis and one `br`, each the predecessor its incoming names), whose value is an `IRMakeCtor` of at most one field
in its predecessor block and is read by nothing but that phi. Its block loses the constructor and
its `br` and ends in `IRRetUnboxed2(tag, field)`, the shape `translate_tail_unary_ctor` emits (`"0"`
for a nullary constructor). The join's phis lose the incoming, and blocks no edge reaches any more
(the joins, and the repack once no exit is boxed) are dropped. Any other incoming stays boxed, and the
worker is returned as it was when no box has an exit. The box must sit in the repack's first block,
as for TCO. A box that is not a phi (a single exit built in the repack's own block) is not handled.
Pinned by `tests/stdlib/compiler/test_ir_worker_unboxed_exits.spr` and
`tests/stdlib/test_cpr_worker_unboxed_exits.spr` (also a stress file).

### Result-worker tail closure

A function that is only tail-called by a worker (`dtree_get` under `dict_get`) is matched by no
caller, so scanning alone gave it no worker, and `@dict_get_worker` called the boxed `dtree_get`,
which built a `Just` per hit for the repack to take apart. `build_worker_plan` closes the collected set
over tail calls (`close_over_tail_calls`, to a fixpoint, so f -> g -> h gets all three): a worker
`f`'s tail position (`tail_calls`: both `if` arms, the sole constructor arm of a non-tuple match,
the last step of a `do` whose other steps are plain binds, discarded expressions and unscalarised
lets (`tail_do_last`; a Maybe/Result bind short-circuits and keeps the `do` boxed), the positions
`translate_tail_unboxed` walks) that directly calls a top-level fn `g` adds `g`,
and `translate_tail_chain` then routes the call to `@g_worker`. `g` needs a Sprout body (an extern
gets none), a known result representation (`cpr_result_known`), a free `@g_worker` name, and a
group other than `f`'s, as the chain itself requires. The closure is shadow-free, a superset of
what the chain routes. It runs on the post-specialisation, post-Phase-B program, so it names
`dtree_get$spec_String`, and a Phase B trampoline's worker reaches `f$u` (why that is sound:
[mutual-tco-phase-b-v0.md §5b](mutual-tco-phase-b-v0.md)).
Pinned by `tests/stdlib/compiler/test_ir_worker_tail_chain.spr` and
`tests/stdlib/test_cpr_worker_tail_chain.spr`.

## Argument CPR (`_argw` workers)

Design: [arg-cpr-v0.md](arg-cpr-v0.md). `f(a, g(x))`, where `f`'s body is `match p_k with` simple
width-2 arms and `p_k` occurs in no arm, lowers to `IRCallUnboxed2` for `g` and a call to
`@f_argw`, which takes `p_k` as `(p_k$tag, IRTScalar)` and `(p_k$val, IRTUnknown)`.

- **One collection pass.** `scan_workers` walks every body once (`typed_ast.decl_bodies`, then
  `typed_ast.children`), running the node checks for matched callees, do-binds, SRA producers and
  argument sites. `matched` is filtered by `cpr_result_known` at the end.
- **Two layers, as result workers have.** `argw_shape` (shape only, full arity) feeds collection
  (`scan_workers` adds `g` to the result-worker set and `f` to `WorkerPlan.argw`);
  `argw_target` adds the shadow checks for `f` and `g` and the group rule. Translation ⊆
  collection, so a routed call names only emitted symbols.
- **Recursive groups.** `ProgEnv.groups` is the SCC of the typed-AST call graph, an edge for a
  mention in any position (`scc.recursive_groups`, shared with `rec_inline`); `TxEnv.group` is the calling fn's. A call
  into the caller's own group is never routed, since `tco_rewrite` and mutual TCO find a loop by
  the callee's name. `@f_argw` and `@f_worker` carry `f`'s group. The result-worker tail chain
  (`translate_tail_unboxed`) follows the same rule: a worker never chains into its own group, so a
  mutual pair of workers does not recurse into each other.
- **Name collisions.** A site whose `@f_argw` or Tier-2 `@g_worker` is a top-level name is not a
  site (`argw_shape`): collection and the router both drop it, and the call stays boxed.
- **Owned parameters.** `@f_argw` keeps `owned_param_ssas` of `f`'s other parameters: they arrive
  as they would to `f`, so in-place reuse still fires on them.
- **Emission order.** `worker_jobs(plan)` lists result workers, then argument workers. The
  alloc-summary pre-pass and the emit pass walk that one list, since lifted-lambda names come from
  a shared counter.

## Concrete-instance devirtualization

Design + status: `docs/devirtualization-v0.md` (LANDED). A related but distinct optimization in
`lowering.sprout` (the dictionary-passing pass), not `ast_to_ir.sprout`.

Specialisation (`specialise.sprout`, `docs/specialisation-v0.md`) extends it to calls of a
`where C a` function: when every dictionary is concrete, the call goes to a copy
`<fn>$spec_<Type>` with the dictionaries filled in, so the method calls inside it devirtualize too.
On by default; `SPROUT_OPT_OFF=spec` turns it off.

- **What.** A class-method call whose dispatch dictionary is a **statically-known concrete instance**
  is lowered to a **direct call** of the concrete `__tc_{Class}_{Type}_{method}` fn, dropping the
  runtime dictionary — no `sprout_alloc_closure`, no generic `__cm_` wrapper indirection. Before,
  every concrete class-method call built a dict of eta-closures (one per method, most dead) and called
  the generic wrapper, which then dispatched *indirectly* to the concrete fn.
- **Gate (`try_devirt_concrete`).** Fires iff the leading (and only) `TDict` is `EvClasses blocks` and
  one block is a fully-resolved **concrete** `EvInstance` *providing the method* (`ctx_inst[key]` has
  `mname`). It retargets to that concrete fn and passes `consume_inner_dicts(children)` — the instance's
  **own context dicts** — as trailing args, dropping the user-arg witness and any **sibling superclass
  blocks**. Soundness hinge: a concrete instance fn's arity is exactly `user_args + |children|` — it
  never takes superclass dicts (those live only in the `__cm_` wrapper; a concrete body resolves supers
  concretely), so the block is found *by method presence* (which also skips the super blocks) and the
  trailing dicts match by construction. Covers `Enum`/`Eq`/`ToString` (all dicts dropped), `Ord`
  (super block dropped, 2→0), and context-constrained/combined instances (inner dict forwarded).
  `EvForward`/polymorphic and unresolved inner dicts fall back. `opt --passes=verify` catches an arity
  mismatch; a dict *ordering* bug would not (all `i64`), so a multi-constraint value test guards order.
- **Composes with CPR.** The retargeted callee is a real top-level fn, so the match-site Maybe/tuple
  CPR routes it to that fn's `_worker` — the returned `Maybe`/tuple stays unboxed. This is what makes
  the rivers-demo `bake_tile` fully allocation-free (tuple SRA + devirt).

## Copies at function arguments (`fnspec`)

Design: `docs/closure-specialisation-v0.md`. `fnspec.sprout` runs after `specialise` and
`scalar_copies`, on the resolved typed tree, on by default. The order matters: a function value at
a scalar type is its scalar copy by then (`vec_from_list$Int`), so the copy binds a concrete creator
and keeps the NOSCAN write. A call of a top-level function that
passes a lambda literal or a top-level function name for a parameter the callee only calls, or
passes on, goes to a copy of the callee with that parameter bound. The closure is never built and
`match f(x)` is a direct call, which CPR routes. `fn_admit.sprout` decides which calls qualify;
`fn_census.sprout` counts the same verdicts.

- **Names.** A copy is `g$fn_<binds>`: `<i>_<f>` per bound position, joined by `_`, with every
  character of `f` outside `[A-Za-z0-9_]` written `_`. A lifted lambda is `<holder>$lam<k>`:
  `<holder>` is the IR name of the declaration holding it (`$spec_` suffix kept), `<k>` its ordinal.
- **Captures.** The lifted lambda takes its captures (sorted by name), then its own parameters, all
  `borrowing`, so in-place reuse never fires on a value the caller still holds. In the copy the
  bound parameter becomes one `borrowing` parameter per capture, `$c<j>_<name>`. A `local`, `once`,
  `borrowing` or linear capture declines the call.
- **Budget.** `B_g` = `fnspec.max_chain_nodes` per chain, depth at most 3; `B_p` =
  `fnspec.program_share` parts per ten thousand of the live nodes (never below `B_g`) per program.
  Calls in a self-tail-calling holder are admitted first, then smallest chain first; one over
  budget is declined (`budget_g`, `budget_p`).
- **Debugging.** `SPROUT_OPT_OFF=fnspec` turns the pass off; `SPROUT_TRACE_FNSPEC=1` prints a line
  per admitted call, copy and decline (`docs/debugging.md`).

## Calls past pure forwarders (`fwd`)

Design: `docs/forwarder-retarget-v0.md`. A pure forwarder is a one-block function whose only op is
an `IRCall` passing its own parameters, returned as is. `ir_forward.sprout` records each one in the
alloc-summary pre-pass (`ir_pipeline.sprout`). `emit_one_fn` then rewrites each direct `IRCall` of a
forwarder to the end of its chain, with the arguments mapped through each hop, before the
mutual-TCO rewrite and rooting. The hops' roots are never pushed on that path. On by default;
`SPROUT_OPT_OFF=fwd` turns it off.

- **Stop rules.** A call stops at a function that is not a forwarder or whose arity differs, before
  a hop whose target is the caller itself, at a noreturn target, and at a name already visited.
  A name that occurs twice in the pre-pass is not a forwarder.
- **Self calls.** A retargeted call into the caller would be a direct self-call, which makes
  `mutual_tco_rewrite_fn` skip the caller; a Phase B trampoline is a forwarder and its callers
  stay in `f$u` for that reason.
- **Mutual-TCO edges.** `retarget_edges` adds the end of each chain to a function's edges and keeps
  the original edge.
- **GC summary.** Unchanged. A forwarder's block has no trigger but its call, so it triggers
  exactly when its target does.
- **Not rewritten.** Closure calls, CPR call forms, `IRTailCall`, and ops such as `IRStrConcat`.

## A function is live only if some `TVar` names it

`dce.elim_unreachable` (`stdlib/compiler/dce.sprout`) drops every declaration the
entry point cannot reach (every `extern fn` is a root, except a struct extern: see "Extern calls
convert per C class"), and it runs on **every** emitted program — it is what
keeps a six-line `module main` at 170 lines instead of 12,992. Its notion of an
edge is exactly one thing: a `typed_ast.TVar` naming the callee.

**So if you add a way to reach a function that is not a `TVar` in the typed AST,
DCE will delete that function and the failure will surface as a link error, or as
a missing typeclass instance at runtime.** Concretely, this is a constraint on:

- **New evidence or dispatch nodes.** The pass is sound today only because
  `lowering.lower_program` runs first and leaves nothing symbolic behind: it
  expands `TDict` evidence into concrete instance-function references and
  flattens each instance into `__tc_{Class}_{mangled}_{method}` `TFnDecl`s. A new
  node that defers a reference past lowering must either be resolved before
  `ir_pipeline`, or be given an arm in `refs_expr`. `refs_expr` **panics** on
  `TDict`/`TMethodRef` rather than reporting "no references" precisely so this
  fails loudly instead of silently pruning.
- **Anything reached by a name that is a STRING LITERAL in codegen.** This is not
  hypothetical — it is the one real bug this pass shipped with. Two nodes lower
  to a prelude call whose callee name never appears as a `TVar`:

  | node | emitted callee | site |
  |---|---|---|
  | `TRange` (`a..b`) | `range_up` | `ast_to_ir` (the `"range_up"` `IRCall`) |
  | `TBinary "++"` on lists | `list_append` | `ast_to_ir` (the `"list_append"` `IRCall`) |

  `refs_expr` roots both explicitly at those nodes. **If you add a third, root it
  there too.** The failure mode is loud but arrives late: a pruned `range_up`
  surfaces as `error: use of undefined value '@range_up'` when the emitted IR is
  *parsed*, not as a compiler error — so it is caught only where test coverage
  happens to exercise the syntax. `range_up` was found by `just test`; the whole
  `examples/` + `smoke_shapes` corpus had missed it. To sweep for candidates:
  intersect the stdlib's function names with the string literals in the codegen
  modules — that comparison returns exactly these two plus `main` (the root) and
  `append` (a name predicate in `ir_lowering`, not a call target).
- **New entry points.** The root set is `source.is_entry_main`: `source.entry_main_name`
  (`$entry.main`), which the bundler gives to the entry file's `main` alone
  (`bundler.entry_main_canonical`), or a bare `main` from the unbundled front end. DCE,
  codegen (`ast_to_ir`) and the entrypoint gate (`infer`) all call it, so they cannot
  disagree about what the entry is. An imported `<module>.main` is an ordinary function.
  Adding a second entry convention means changing that one predicate.

`refs_expr` threads the names a binder has taken — lambda and declaration
parameters, match binders, do-bindings — as the free-variable check in the same
file does, both reading one classifier (`bind_pat`). A `TVar` naming a bound name
is a local, not an edge. `where` and `let … in` need no case of their own:
inference rewrites both to a match (`ast.let_bind_match`) — one arm, or two when a
`let … else` supplies a fallback, whose residual pattern binds as well — so the
match-arm case already covers every form.

It collected names **without** tracking binders until 2026-09-09, which made the
emitted program depend on what callers named their parameters — a prelude
parameter named `count` invented an edge to the `Foldable` class method of that
name and dragged `count`, `fold` and `__cm_Foldable_fold_values` into 15 of the
62 corpus files. Removing that was worth 1,671 IR lines, 0.8% of the corpus, at
no measurable compile-time cost.

The imprecision that remains is deliberate and stays: whole categories are kept
rather than reasoned about. Dropping a live declaration costs a working program,
so a construct whose scoping this pass does not model must invent the edge.

Externs and pass-through type declarations are kept unconditionally — a missing
`declare` is a link error, and constructors are reached from patterns, which
carry no `TVar` at all.

**With no entry point the pass is a no-op.** `compile_program_streaming` also
translates fragments — `test_ir_call_result_rooting` and
`test_ir_tuple_result_rooting` hand it a few functions and no `main`, then count
root pushes — and rooting from an empty set would prune those to nothing, making
both sides of a differential comparison zero. A program without an entry is not
one whose every declaration is unreachable; it is one where reachability is
undefined, so the pass claims nothing and cuts nothing.

A whole *file* can land here too, which is worth knowing before reading a golden
as evidence about pruning. `examples/sentry_api.sprout` declares no `main`, so its
snapshot keeps all 538 definitions — 228 of them referenced nowhere. That is this
rule firing, not a pruning bug, and it has been mis-filed as one before.

## Whole-program passes: `decls` holds every class and type

**Every front end bundles.** The file compile (`--phase check`, `compile_full_ir`)
and the REPL / LSP / analysis service (`compiler.compile_source_with_cache`) both
inline the prelude and every import as AST nodes, so a pass that scans
`prog.decls` sees every `TypeDecl` and `ClassDecl`. The REPL has bundled since
`142471d4`.

Before that it checked the session source alone, against an env of imported
`(name, Scheme)` pairs and `@`-prefixed markers, and a decl-scan there saw nothing.
That bit twice: a `where ToString a` using a prelude class was rejected in the REPL,
and type-name validation rejected `Vec`, `Dict` and `Result`, making 11 of 27
top-level stdlib modules unloadable there. `infer.marker_names`, which folds the
`@class:` and `@type:` markers into the decl-derived set, dates from then
([docs/repl-env-type-vocabulary-v0.md](repl-env-type-vocabulary-v0.md)).

The env path's loader, `module_loader.load_module`, is deleted (2026-10-09): every
caller passes `checker.check_program_with_env` an empty `extra`. A new pass needs no
env fallback.

Still test a pass that reads classes or types through `compile_source_with_cache`:
the failures above were invisible to `just test`'s file compiles. See
`tests/stdlib/compiler/test_repl_type_vocabulary.spr` and
`tests/stdlib/compiler/test_repl_instance_seed.spr`.

The deleted `module_loader.load_module` failed silently: it turned a module's `CheckErr` into an
empty pair list, so the error surfaced far from its cause as
`Unknown variable: <module>.<name>`.

### The stronger form: don't re-decide, consume an authority

While two front ends existed, reading `env` as well as `decls` was not enough, and
the third instance proved it.
`module_loader` was **not** missing information when it prefixed an extern with the
import alias — it pattern-matched `ExternFnDecl` and simply decided differently
from `bundler.add_decl_to_symbols`, which drops externs. Reading a fact from `env`
as well as `decls` does not help when two sites disagree about what the fact
*means*. `import stdlib.bits` then `bit_or(3, 5)` failed in the REPL, while
`bits.bit_or` typechecked there and failed to compile — no spelling worked.

**So: a question about a module's surface has one definition, and every site
consumes it.** `ast.decl_value_scopes` / `ast.NameScope` is that definition for
"which names does an importer see, and under what spelling"; `ScopeGlobal` is the
extern rule from spec-v0 §"Externs are outside the module system", including its
transitive reach and its `export` rule. `bundler` and the env path's loader (`module_loader.load_module`, since deleted) both derived
their behaviour from it rather than asserting it, and
`tests/stdlib/compiler/test_module_surface_agreement.spr` fails if they ever drift
apart again. See `docs/module-surface-authority-v0.md`.

The related question — "what does this module export?" — had the same shape and the
same fix. `parser.skip_export` discards the `export` keyword and `skip_visibility`
the `(..)` marker before either reaches the AST, so two independent raw-text line
scanners recovered them (`bundler.scan_source_info`, `repl.gather_exported_names`),
and the REPL's copy keyed on a `export ` line prefix — which an `extern fn` line
never has, so no extern was ever offered as a completion, from any module including
the prelude. `parser.scan_module_surface` is now the one definition. It is a token
scan rather than a parse (callers want a surface far more often than an AST) but
decides by CALLING the parser's own predicates, which is what removes the
text-prefix ordering hazard: the old scanner had to test `export type linear `
before `export type ` or it read the marker word `linear` as the type's name.

**When a fact is consumed by the parser and dropped, expect it to reappear as
re-derivation somewhere with worse tools.** Both of these did.

The same shape appears in dispatch. "Which type selects this dictionary?" is
answered by `infer.dispatch_type_for_vars`, which projects the CLASS VARIABLE's
binding out of the declared scheme, and `infer.concrete_dispatch_call` builds the
`TDict` from it. The return-position path consumed that; the input-position path
re-derived the answer as "the type of the argument the class variable appears in"
and the two agree only while the class variable is unapplied. Under
`fn label(xs: t Int)` the class variable `t` binds to `Tagged k` while the
argument is `Tagged k Int`, so the recorded constraint carried one type argument
too many, and `instance Boxed (Tagged k) where ToString k` printed a `String` key
through `ToString Int` — type confusion, not a wrong string. Both dispatch paths
now call `concrete_dispatch_call`.

Recording the right type was necessary but not sufficient, because the CONSUMER
had the mirror bug. `unify_type_expr` (one copy in `resolve`, one in `lowering`)
matches a curried spine pair-by-pair from the outside in, so a pattern of depth 1
against a concrete of depth 2 did not fail — it bound the pattern's variable to the
concrete's LAST argument. A list-shaped representation would have raised an arity
error here; the curried one quietly shifts every context variable by one, which is
why this had to be found by execution rather than by reading.

For a time the consumer peeled the surplus off the concrete side itself, computing
it per call as a depth difference. That is right only when the concrete side is the
deeper of the two, and it cannot be right in general: the surplus is a property of
the RECORDER, not of the pair. **The peel now lives at the recorder**, which knows
the depth because the constraint token tells it (below). Both copies of
`unify_type_expr` pair the spines as they stand.

A head whose depth cannot be reconciled with the recorded type is now rejected at
the DECLARATION, by `infer.check_instance_head_kinds` — every class and type has an
inferred kind, and every instance head and constraint must have the kind of its class
(spec §8.5, "A class variable and every type it is applied to have a kind"). Equal
kinds leave equal numbers of arguments unapplied, so the recorder's depth and the
head's agree. Kinds are inferred from the bundled `decls`, per §Whole-program passes
above; no env marker carries them.

That replaced the unbound-variable test inside `resolve.check_context_subs`, which
asked whether each context variable appeared in the head match's SUBSTITUTION —
wrong in three ways: a variable bound to `_` counted as bound, a head DEEPER than the recorded type
bound the wrong argument silently, and `instance Foo Bar where Baz k` was rejected
though it compiled before and has no arity story at all, its head taking no
arguments. Rationale: [docs/kind-inference-v0.md](kind-inference-v0.md); the history
of the argument-count check it replaced is in
[docs/instance-head-kinds-v0.md](instance-head-kinds-v0.md).
A count check alone was tried first and refuted by execution — the surplus is a
property of the RECORDER, not of the class.

`check_context_subs` asks the substitution one question again, in the other
direction: a context variable the head left unbound is EXEMPT from the forwarding
check (`check_context_constraint`, #423), never rejected. The three faults above
stay closed — `_` is skipped as unnamed, a depth mismatch is reported first, and
`Baz k` is the exempt case.

The fallible `<-` bind (spec §5.9) is the same shape. Whether a bind unwraps is
decided once, in `infer.decide_bind_mode`, from its type at the bind, and recorded
as `typed_ast.BindMode` on `TDoBindStep`. Codegen, the SRA guard, worker collection
and `linear_check` read the mode; none of them looks at the type's name. Each used
to re-decide from the FINAL type, which can differ from the type at the bind when an
unresolved head is fixed later, and `x <- pure(…)` in a `Maybe` function then
compiled to a raw pointer. A plain bind with an open head is parked and rejected at
the declaration boundary if that head becomes `Maybe`/`Result`.

### A hidden-dictionary slot is keyed by its whole constraint

A constrained function's hidden dictionary parameters are found under
`typed_ast.dict_slot_key`: the class, then each argument in full, variables by source name —
`ToString_a`, `ToString_List(a)`, `ToString_(a,b)`. `lowering.build_hidden_for_constraints`
keys `ctx_fwd` with it, `resolve`'s `EvForward` uses it, and so do the existential witness
seeding and the value-position (eta) lookups. Instance keys are a different function,
`typed_ast.constraint_key_str`, and name the head constructor only: one instance per head
is correct. They return a `typed_ast.SlotKey` and a `typed_ast.InstanceKey`, which only
`typed_ast` builds, from the class's full name (`main.Eq_Int`), and each has its own table
type: a key spelled by hand, or one kind looked up in the other's table, does not
type-check.

It was head-only once (`ToString_List`), and then a body declaring `ToString (List a)`
answered every `ToString (List …)` request from that slot — a concrete `List String`
included — and `where Ord (Maybe a), Eq (Maybe b)` had two obligations on one slot.

A variable-headed constraint (`where Monad m`) gets a slot per TRANSITIVE superclass
(`types.class_with_transitive_supers`), so `infer.superclasses_in_env` seeds `@fwd:` and
`@eta_fwd:` markers for all of them, not the direct ones. Seeding only `Applicative m` left a call
of a `Functor f` function from a `Monad m` body without a marker: the dictionary was a hole and
lowered to the `Functor__` poison thunk (the compound path, `seed_compound_marker`, already
closed over supers). `tests/conformance/run/superclass_forward_transitive.spr`.

`resolve` groups a body's slots by class and head (`Forwarded`), each with its WRITTEN
arguments, aliases expanded (`resolve.expand_aliases`, reading the `@aliasty:` markers),
and `forwarded_slot` picks the one a use means: the exact key, else the one slot whose
arguments the use does not conflict with. Only `_` and `$t…` inference variables count as
unknown — an existential (`$ex_…`, a `$sk…` skolem), an unannotated slot's placeholder or
a headerless file's own type (`$entry.Never`) is a type of its own. A use that conflicts
with every slot (`Maybe Int` beside `where Eq (Maybe a)`) takes the instance and its own
context, which the context check then requires to be supplied; one that fits two slots
forwards neither. A use fits two only through a variable nothing names, whose dictionary
is never read, so its instance gets the poison stand-in for that variable: on the call
path (`consume_block`) and for a method used as a value (`misses_named_forward`) alike.

A request finds a slot by name, so every producer names its variables:
`named_typeexpr` and `type_to_typeexpr_with_prog_vars` in `infer` (through `@fwdvar`, then
the signature variable the substitution now identifies it with, `sig_var_now_named`), and
`@eta_fwdvar` markers, one per signature variable of a function or an instance method, for the
value-position path in `resolve.method_evidence`, written after the body is inferred under both
the seeded and the final variable, and read through `types.eta_written_var`. A method
used as a value under two same-class constraints has the unification representative as its
class variable, which only this marker maps back to `a` or `b`; a variable with no marker
names no slot. An unpacked existential needs no marker: its skolem is named
`$sk<n>_<var>_<index>` after the pattern's binder, and `types.skolem_fwd_head` gives the
`$ex_` name its slot is keyed by (`resolve.named_type_expr`). `resolve` checks a method used as
a value at a signature variable as it checks a call, so a missing `where` is reported for both. A
local that shadows a method (`empty` in a `where`) is turned back into a variable first,
in `infer`'s post-pass (`resolve_dispatch_typed_expr`), or it would be checked as one.

`where Boxed (Tagged k), Boxed (Tagged j)` would get two slots, but
`infer.check_indistinct_constraints` still rejects the written pair (spec-v0 "Two
constraints of one class must not differ only in their arguments").

**A dictionary rebuilt after inference may only fill holes.** The post-pass
(`settled_constrained_dict`, `settled_dispatch_call`) rebuilds a dict whose recorded
type still has a `_` once the final substitution can name it, and keeps the rebuild
only if `dict_refines` it — same structure, differing only where the old had holes.
Comparing the head constructor alone once accepted a dictionary taken from another
argument with the same head. For the same reason a compound constraint's argument is
always built from the callee's own variable (prog_to_fresh during inference,
`find_class_var_in_type` over the call's type afterwards), never from the first
argument the head-directed scan finds.

**Only an exact path names a variable.** A dict built from the callee's own variable
renders its type with `named_typeexpr`, so a variable reads as the program name
`resolve` checks (`Eq a`). A head-directed scan (`first_concrete_arg_typeexpr_or_name_excluding`
and kin), left for a token with no head and a variable token the call cannot decode,
guesses and renders with the unnamed `type_to_typeexpr`, so its variables stay `_`: a
named guess passed `resolve` as forwarded and ran the other argument's dictionary,
while a hole lowers to the poison thunk, which fails loudly. Nested and tuple
constraints carry their arguments in the token and are never guessed
(`run/dispatch_compound_exact_not_guessed`). The post-pass never rebuilds from a scan:
a token with no head or no arguments keeps its hole (`rebuilt_constrained_dict`).

**An unpacked existential is found by position.** `infer_ctor_pattern` keeps each
constrained `exists` var's skolem in the substitution under the constructor pattern's
position and the var (`record_existential_skolems`). The post-pass re-seeds an arm's
existential givens from the final substitution; the position is still this arm's.
A dictionary rebuilt for the skolem then takes the arm's given (`skolem_given_tdict`):
a skolem has no instance. The forwarding identity both passes derive (`$ex_<binder>`,
and lowering's `$wtns_<binder>_…` slots) is positional too (`types.existential_binder`):
keyed by the var name alone, a nested arm of the same constructor handed the outer
value the inner value's dictionary. It never depends on the field sub-patterns.

**A deferred dictionary keeps its slot.** Both the post-pass
(`take_dict_for_class`) and `verify_dispatch` (`take_by_class`) pair a call's
dictionaries with the callee's constraints by class, not by position. So a
constraint inference cannot decide yet — its variable is a lambda parameter linked
only when the lambda is applied — gets `infer.hole_tdict` (every argument `_`)
rather than nothing. Nothing in its place shifted the next same-class dictionary
onto it: under `where ToString a, ToString b`, `a` took `b`'s. `verify_dispatch`
checks an unfilled hole as missing, so an ambiguous one is still reported. A class
method's own dictionary is decided this way, but its CLASS dictionary is not: a miss
there emits no dictionary. That one is placed by position, at the head of the
arguments, so `maybe_forward_input_dispatch` reads it from there — not from "the
call carries some dictionary", which a method-level `where` makes true without it.

### The compound-head constraint token

A constrained `fn`'s hidden dictionaries come from its Scheme's `(head_token, class)`
list. A compound head is stored as:

```
#app:<Head>:<t1>,<t2>,...     one token per WRITTEN argument
```

Each `<ti>` is `#pos:<k>` against the callee's generalized binder list (a source name
in a monomorphic or `.iface` scheme), a **type constructor's own name** where the
constraint fixed that argument (`where Sh (Box String)` writes `String`), a **nested**
`[<head>;<arg>;…]` for a structured argument (`where ToString (List (Maybe b))` writes
`[Maybe;#pos:1]`, and a variable head is a token too, so `List (f a)` writes
`[#pos:0;#pos:1]`; `types.nested_arg_token` — no comma, so the top-level split on `,`
holds, and no space or parenthesis, so the token stays one `.iface` atom), or `#any` for
an arrow, thunk or effect, which names no head.

`compound_head_tdict` decodes every argument at the call (`token_typeexpr`) — a variable
to what the substitution made of it, named as the enclosing declaration wrote it
(`named_typeexpr`; an existential's skolem by its witness) — and rebuilds the
constraint's own head over them: `where Boxed (Tagged j)` becomes `Tagged String`,
whichever parameter is headed by `Tagged`. Nothing is taken from "the first argument
headed by the constructor", the scan this replaced: beside `p: (a, b)`, `ToString ((c,
d))` is not `p`'s, and in `xs: List (List (Box a))` the `List (Box a)` is not `xs`'s type.
A variable still open at the call is a hole (`_`), and the post-pass rebuilds the
constraint from the same tokens once the body is inferred (`compound_from_callee`): a later
unification (a lambda parameter, say) can still make it a declared variable, and one never
bound stays `_`, whose dictionary nothing reads.
The result is taken when it has a hole, when the caller declares exactly it — `seed_compound_marker` records
each compound constraint a body declares, and each transitive superclass of it, as `@fwdhead:` plus its
slot key (`typed_ast.dict_slot_key`) — or when the class has an instance for the head, looked up
under the constraint's own spelling of it (qualified when bundled, `main.Pair`; short on
the env path, below). `resolve` then forwards the exact slot, or builds the instance from
its context: a context constraint on a variable the call named must be one the body
forwards (`check_context_constraint` rejects it otherwise), and one on `_` is never read. A
self-call's tokens are the caller's own source names already. With neither, the result is
Nothing and the call fails at codegen (BACKLOG: "A compound constraint with no instance for
its head"). Type aliases are expanded in every `where` clause before any of this
(`ast.expand_alias_constraints`), so a slot key and a rebuilt type spell one type alike.

Four producers write the token and they must agree: `constraint_pos_tokens` (and
`constraint_source_tokens`, with `Nil` binders, for the provisional scheme);
`canonicalize_constrained_constraints` (via `constraint_head_token`), whose arguments must go through
`prog_to_fresh`/`s2` as the head variable beside them does; and
`iface_codec.method_constraint_tokens` for class-method schemes, by name, since that
scheme quantifies the class parameters only.

The `.iface` wire form moved with this token: v9 added the arguments; v11 made a tuple
a compound head (`#app:Tuple2:…`, rebuilt as the tuple itself — it was `#none`, so the
first concrete argument's dictionary read the whole tuple) and nested a structured
argument where `#any` stood.

Pinned by `tests/conformance/run/dispatch_compound_*`, with `dispatch_compound_shapes`
covering every shape at once; the callers that must be rejected by
`type_error/compound_head_forward_*`, `compound_head_headed_*` and
`compound_head_nested_forward_other_var`.

## Env-path type names are SHORT, and the marker families depend on it

**The env path's loader is deleted (2026-10-09).** Every front end now bundles, so no
caller supplies imported modules as schemes, and the alias-dropping described at the end
of this section went with it. The marker table still holds for the markers the checker
writes from a module's own declarations.

On the env path a type is named by its short name — a module is checked with its
header stripped, so its own declarations are bare, and `prefix_pairs` qualifies
an aliased import's binding *keys* without touching the types inside their
schemes. **Every `@`-marker family is keyed on that short name:**

| marker | keyed by | read at |
|---|---|---|
| `@linear:<TypeName>` | short type name | `linear_check.head_type_name` |
| `@phantom:<TypeName>:<index>` | short type name | `linear_check.param_is_phantom` |
| `@ctors:<TypeName>` | short type name | `linear_check.type_ctors` |
| `@inst:<Class>:<head>` | short type head | typeclass dispatch in `infer` |
| `@class:`, `@type:` | short name (readers apply `after_last_dot`) | `infer` |
| `@tyarity:<TypeName>` | short type name | `infer.type_arity_of`, for `leaves_arguments` advice wording only; no check reads it |

The `where linear` markers are the exception, keyed by something other than a type
name (`docs/linearity-bound-v0.md` §6–§7):

| marker | keyed by | read at |
|---|---|---|
| `@linear:<id>` | a bounded variable's rigid type-variable id — never its written name, which `List`'s own `a` shares | `linear_check.head_type_name` |
| `@boundname:<id>` | the same id; holds the written name for diagnostics (`types.bound_name_marker`) | `linear_check.bound_names` |
| `@linbound:<fn>`, `@sig:<fn>`, `@toplet:<name>` | a declaration's name | `infer` (bound check and its hint) |

`@phantom:` marks a type-parameter position the declaration does **not** store, so
containment declines to descend it (`type Chan a = | Chan Int`). It is written in
`infer.mark_phantom_params` from the declaration's own name and read through the
same `head_type_name` as `@linear:`, so the two stand or fall together.

`@ctors:` lists a type's constructors in declaration order, as the marker scheme's
variables (`types.ctors_marker`), so a `_` arm can tell which constructors it can still
match (`docs/linear-wildcard-v0.md` §4). A record has none, so it gets no refinement.

`@effectops:<label>` is the exception to short names: it is keyed by the canonical label
(`m.Gfx`) and lists the effect's operations, canonical and in declaration order, as the
marker scheme's variables (`types.effect_ops_marker`); each operation's own scheme is bound
under its name. `infer.register_effect_ops` writes it, `infer.handle_operations` reads it to
check a `handle`'s branches. Every front end bundles, so an imported effect arrives as a
declaration and is registered the same way; the interface's effect table
(`iface_codec.EffectInfo`) holds the same label and operations for a loader that reads one.

**The predicate behind it is shared, and changing it moves two consumers.**
`ast.type_expr_stores` decides "stored", and `deriving` uses the same answer to
pick which type parameters an instance context constrains (spec §8.6) — a
parameter phantom to one and stored to the other is incoherent, so widening it for
linearity silently widens derived contexts too. It is syntactic and one
declaration deep: `u` in a field of type `Tagged u` counts as stored even where
`Tagged` discards it, which both consumers are conservative about on purpose.

So **introducing module-qualified type names on this path breaks marker lookups
rather than failing loudly.** A canonical-naming attempt made an imported linear
type read as `stdlib.net.TcpConnection`, missing `@linear:` and reporting the
unrelated `` `borrowing` is only allowed on a parameter of a linear type ``; the
`@inst:` breakage would have been worse, since a module-load probe does not
exercise dispatch. If you need qualified names here, every marker family has to
move with them — treat that as the scope, not as a follow-up.

This is why an alias-qualified annotation (`bytes.Utf8Error`) is resolved by
*dropping* the known alias rather than by qualifying the scheme to match it.
A prefix that is not an import alias is left verbatim, preserving T7. See
`docs/repl-env-type-vocabulary-v0.md` §11.1.

## The variance table: one per program, read by `unify_tapp`

`stdlib/compiler/variance.sprout` computes each type parameter's variance from the
`@stores:` markers (spec §7 rule 8; the Lean model's `withVariance` is the reference).
`infer.typecheck_decls` builds it once from the program's declarations, ahead of the
instance-signature seeding, and puts it in `InferState.variances`, a plain field rather
than a `Ref` so pure code can read it. Every unification takes it as its first argument,
the peer meets (`unify_join`, `unify_scrutinee`) included: an invariant argument meets in
`Exact` at every polarity, so a peer join requires each argument to pass as the other
(spec §7 rule 8). A stateless helper that reaches a unification takes a `vt` parameter from
its caller. `unifier.no_variances()` is for a caller whose types have no type argument.

`Exact` is one pass, not two directed ones: two arrow effects must be equal, a type variable
binds as written with no freshening and no bound, and an arrow's parameter and a covariant or
contravariant argument below keep it. An effect mismatch it finds is reworded to name the
invariant type (`invariant_arg_error`); the directed message points the wrong way there.

The table is empty in `new_state()`, which would read every argument as invariant. An entry
point that checks against an env (`typecheck_expr`, `typecheck_question`) calls
`with_variances`, which builds it from the env's `@stores:` markers unless the state has one
(`variance.is_built`). `typecheck_decls` builds those markers once, ahead of the registrars,
which no longer write them.

Binding a variable to a type that carries arrows (`bind_bounded`) reads the table too: a
contravariant argument's effect bounds take the opposite parity, and an invariant one is
bound exactly, with no bound recorded, so a later `if` or `match` over two such types
meets the concrete effects and rejects. Without this an `if` over `Q (Int -> Unit)` and
`Q (Int -> Unit !{IO})` joined them at `!{IO}`.

The table is keyed by the head's name as a `TConst` carries it, so it has the same
naming constraint as the marker families above. A name the table lacks is invariant.
Every module is in the bundle, so an imported type, with or without exported constructors,
is read from its declaration like any other; the interface codec is not involved.

## Driver diagnostic contract: stderr + nonzero exit

Anything in `stdlib/compiler/*_driver.sprout` that reports a problem must obey two
rules. Both are gated by `just diagnostic-stream-smoke` (fixtures in
`tests/diagnostic_stream/`).

**1. Diagnostics go to stderr; stdout is the artifact.** stdout carries LLVM IR
(`--emit-ir`, `--use-ir-codegen`), an encoded iface (`--emit-iface`), or documented
status lines (`--check-iface`). Callers redirect it to a file. A diagnostic on
stdout therefore does not merely look untidy — it *becomes* the artifact. Until
2026-08-07, `compile_driver` reported source errors via `print`, so the documented
dev loop in AGENTS.md

```
compile_driver_bin_stage1 --emit-ir stdlib f.spr | clang -x ir - runtime/*.c
```

turned a Sprout type error into a *clang* error quoting the Sprout error back:

```
error: expected top-level entity
    1 | 10:23: ERROR: check: Unknown variable: sprout_dss_undefined in function main
```

Use `report_error` (in `compile_driver.sprout`), never a bare `print`, for an error.
Bare `eprint` is correct only for a warning, which is a diagnostic but not a failure.

**2. A failed run exits nonzero.** Every `run_*` returns `Unit`, so the status is
carried by a write-1-only `Ref Int` threaded from `main` and returned as `main`'s
result — hence `fn main() -> Int !{IO}`. A `Ref` rather than a return value avoids
restructuring `run_batch`'s recursion into a fold, and write-1-only means a batch
keeps reporting every bad file while the status still survives to `main`.

**Why this went unnoticed for so long, which is the more useful lesson.** The whole
negative-test surface is *exit-status-blind by construction*: `_test-reject` runs the
driver as `2>&1 || true` and greps the combined text, because a fixture asserts a
specific *diagnostic*, and a bare nonzero status cannot distinguish the expected
rejection from a different one. That is the right design for those fixtures — but it
means 244 passing suites said nothing whatsoever about exit status, and
`just loud-fail-smoke` (which *did* check status) was structurally incapable of
firing and sat red on master unnoticed. When a signal is deliberately ignored
everywhere, add a gate that checks it *specifically*; do not assume broad coverage
implies it.

**Editing an older stage.** `_build-stage` checks both streams and captures the exit
status rather than letting `set -e` abort, so the seed bootstrap still works when
`in_bin` is a pre-2026-08-07 stage that reported on stdout and exited 0. Keep that
property if you touch it — it is what lets the seed be refreshed *across* a change
to the diagnostic contract without hand-building a compiler.
