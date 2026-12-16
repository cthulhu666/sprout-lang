# The GC trigger counts bytes (v0, 2026-12-15)

Design doc for `BACKLOG.md` **"GC trigger is object-count-blind, not byte-aware"** (`P2`). Status:
Approved 2026-12-15; steps 1 to 3 of §11 landed. Companion to [gc-trigger-v0.md](gc-trigger-v0.md), which owns the policy (factor, damped
footprint floor), and [gc-generational-v0.md](gc-generational-v0.md) §11, which measured the defect
and two fixes that fail (a count cap livelocks, §11.3; moving the floor buys nothing, §11.4). This
doc changes the policy's **unit** from objects to bytes. The rules and their ratios stay.

Prerequisite for [foreign-memory-v0.md](foreign-memory-v0.md): a GC-owned byte buffer of any size
is one object to today's trigger.

---

## 1. Problem

`sprout_gc_maybe_collect_threshold` fires on `g_managed_heap_count >= g_gc_threshold`. Each object
counts 1 whatever its size. Measured on master 2026-12-15, macOS arm64, `-O2`, one run each. The
repros move to `bench/gc_bytes/` in step 1 (§11).

| Program | Live | Peak RSS | Collections (excl. atexit) |
|---|---|---|---|
| 300 × 1 MB `Bytes` built and dropped | ~2 MB | **445 MB** | 1 |
| 300 × 1 MB `String` built and dropped | ~2 MB | **533 MB** | 1 |
| one live 1M-element `MutVec Int` + small churn | 8 MB | 12 MB | 1,468; 1.4 ms of GC |
| one live 1M-element `MutVec (List Int)` + churn | ~3M objects | 223 MB | 9 |
| compile a 1,600-element `Vec Int` literal | — | 41 MB | — |

The defect is **under-collection**: a dropped buffer is one object, so the garbage it holds is
invisible. It hits off-heap payloads (`Bytes`, out-of-line vectors, `Builder` chunk tables) and
large regions (a string, tuple or closure whose slot exceeds 4,096 bytes).

Two older readings did not reproduce:

- The 3,188 MB `Vec` literal compile (gc-generational-v0 §11.1, 2026-09-06, before inline
  vectors and minors).
- The over-collection of one big live array. Not re-run here: persistent-array-v0 §3.2's BFS
  kernel (868 collections, 1.2 s of 1.4 s) is not in the repo. The proxy row above, a live
  NOSCAN `MutVec Int` with churn, costs 1.4 ms across 1,468 collections: mark skips NOSCAN data,
  and minors skip old objects.

The design must not bring either back.

## 2. Goals / non-goals

**Goals**

- Every allocated byte counts toward the next collection: slots, large regions, payloads.
- The garbage budget is set by what a collection costs, the bytes it scans. Live bytes it never
  reads count in the heap but license no garbage by default. A program can weight them back in
  (`SPROUT_GC_UNSCANNED_WEIGHT`, §4.5).
- Live totals are exact, recomputed where the sweep already visits each owner, and checked by an
  independent walk (§6).
- No regression on wall time or RSS for the workloads in §5.2.
- Allocation fast path: one add.

**Non-goals**

- **Sweep cost.** A collection still costs mark(live) + sweep(footprint) (gc-trigger-v0 §3).
- **Memory the runtime did not allocate.** C memory reached through `Ptr` is invisible, as in Go
  and Boehm. A reporting API (.NET `AddMemoryPressure`) has no caller: Sprout has no finalizers,
  so no Sprout object owns C memory.
- **A hard memory limit** (GOMEMLIMIT, Java's `MaxDirectMemorySize`).
- **`malloc` slack.** Counted sizes are requested sizes, as in Lua.
- **Interned strings and literals.** Permanent, outside the heap, uncounted today and after.

## 3. Prior art

Verified against source; quotes in §12.

| Runtime | Unit | Live total | Live bytes the GC does not scan | Outside memory |
|---|---|---|---|---|
| Go | bytes | `heapLive` = kept by last GC + allocated since; `heapMarked` from mark | full weight in the goal; only `heapScan` (assist pacing) omits them | not counted |
| Lua 5.4 | bytes | `totalbytes + GCdebt`; the allocator adjusts `GCdebt` | full weight | `luaM_*` only |
| V8 | bytes | old gen + embedder + `external_memory()` | full weight | `ExternalMemoryAccounter`; ArrayBuffer automatic |
| Boehm | bytes | `N = 2 × traced + untraced + roots` | **half** the weight of traced | atomic bytes counted |
| OCaml 5 | words | major heap | outside bytes never enlarge the budget; their **dead** part is bounded by `custom_major_ratio`, a % of the major heap | `caml_alloc_custom_mem` |
| .NET | bytes | managed heap | native pressure has its own budget, at least managed heap / 3 | `AddMemoryPressure` (explicit) |
| Java | bytes | heap | direct memory has its own cap; `Bits.reserveMemory` runs `System.gc()` only when the cap is hit | automatic for direct buffers |
| GHC | blocks | nursery + large-object words | pinned bytes live **in** the GC heap and count as large blocks | `mallocForeignPtr` family |
| CPython | objects | refcount | — | not counted |

Two families on live unscanned bytes: count them fully (Go, Lua, V8) or keep them out of the
garbage budget (OCaml, .NET, Java). Boehm uses a fixed half. None exposes the weight as a
setting; §4.5's knob is this design's own, and its ends match the two families. GHC's pinned
arrays are the nearest model for a GC-owned FFI buffer. Only CPython counts objects, and
reference counting frees most memory without its trigger.

## 4. Design

### 4.1 One allocation counter, exact live totals from the sweep

| Quantity | Meaning | Kept by |
|---|---|---|
| `g_gc_alloc_bytes` | every byte allocated since the last collection, all classes | + at slot, large-region, payload and growth allocation |
| `live_scanned` | ordinary live slots; one header granule per large region; large TUPLE and CLOSURE bodies; `Builder` tables; scanned vector data | recomputed at each collection (§4.2) |
| `live_unscanned` (`U`) | large CSTR bodies; `Bytes` data; NOSCAN vector data | recomputed at each collection |
| `live_corpse` | lineage corpses (`SPROUT_GC_LINEAGE`) | the sweep's poisoning loop |

After a collection, the policy (§4.4) sets a **budget** in bytes. The trigger is
`g_gc_alloc_bytes + pending >= budget`, where `pending` is the payload an allocator is about to
take (§4.3). The hot check reads one counter. The live totals feed only the policy and the log,
where `heap_bytes = live_scanned + U + live_corpse + g_gc_alloc_bytes`.
`g_managed_heap_count` stays for the census, `GENCHECK` and the log.

**Why the class is decided at the sweep, not at allocation.** A vector's NOSCAN bit is written
*after* its data is allocated. `sprout_vec_set_noscan` writes it in C, and `IRVecNoscan`
(`lower_vec_noscan`) writes it inline after `vector_empty`, `vector_from_list` and
`vec_make_filled`. A class chosen at the `malloc` would charge one total and credit the other. At
the sweep the bit is final, so the allocation counter needs no class.

**Why there are no per-free credits.** The counter resets at each collection, and the live totals
are recomputed. A payload freed outside an owner, as on `base64_decode_bytes`'s error paths,
inflates `g_gc_alloc_bytes` until the next collection and no further.

### 4.2 What the sweep recomputes

The eager sweep already visits what it keeps:

- **Ordinary slots.** `sprout_holes_sweep_region` sums surviving granules (`occ_n` →
  `r->occ_gran`), corpses included. A new per-region corpse-granule count, added in the
  poisoning loop, takes them out: `live_scanned` gets `(occ_gran − corpse_gran) × 16` and
  `live_corpse` gets the rest.
- **Large regions.** Each region records its class (from its kind, fixed at
  `sprout_gc_alloc_block_slow`). `sprout_holes_recount`, which walks every region at every
  collection, sums kept large regions by class: one header granule to `live_scanned`, the body to
  its class. Promotion and minors need no carry here.
- **Buffer owners.** `sprout_holes_sweep_buffers` visits every young owner at every collection
  and every old owner at a major. Today it reads a header only for a dead owner, so reading each
  kept owner's header and size field is **new work per surviving owner per sweep**. Each kept
  owner adds `len`, `count × 8`, or `cap × 8` (out of line, non-NULL) to the class its header
  names.
- **Old owners a minor does not visit.** Each region keeps `old_buf_scanned` and
  `old_buf_unscanned` beside `buf_old`. A major recomputes them. A minor changes them in two places:
  - **promotion**: an owner moved to `buf_old` adds its payload;
  - **old growth**: `sprout_vec_grow` (§4.3) on an owner with the colour bit set adds the delta:
    `(new_cap − old_cap) × 8`, or `new_cap × 8` when the elements leave the slot.

  An old empty vector's first buffer goes straight onto `buf_old` (`sprout_holes_note_buffer`), so
  it is old growth too. A minor frees no old owner, because `buf_old` is walked only at a major.

### 4.3 Charging

| Event | Where | `g_gc_alloc_bytes` |
|---|---|---|
| ordinary slot | `sprout_alloc_commit` | + `needed_slot` (the one fast-path add) |
| large region | `sprout_gc_alloc_block_slow` | + `r->cap` |
| payload | the owner's setter (below) | + size |
| vector growth | `sprout_vec_grow` | + delta, as in §4.2 |

**Setters.** Every write of a payload pointer or size field goes through one function per owner
type:
- `sprout_bytes_set_data(b, data, len)`;
- `sprout_builder_set_chunks(b, chunks, count)`;
- `sprout_vec_set_data(v, data, cap)`, used at creation;
- `sprout_vec_grow(v, new_cap)`, which reallocs or moves out of line, charges the delta and
  updates the old carry.

The charge sits in the setter, not in `sprout_alloc_counted`, so data decoded before its owner
exists (`crypto_base64_decode`) is charged once, when it is attached. A setter takes data from
any source, so a future allocator such as foreign-memory-v0's `bytes_alloc_zeroed` is charged by
construction.

**`Builder` tables are charged.** `bytes_builder_append` allocates a fresh table of
`left.count + right.count` on every append, so n appends allocate ~n²/2 words.

**The allocator writes `len`.** `sprout_alloc_bytes_val(pending, ctx)` sets `len = 0` and
`data = NULL`. The sweep now reads `len` on kept owners, so a half-built `Bytes` must read as
empty.

**Check first, with pending.**
- The allocators that know the payload size pass it as `pending`: `sprout_alloc_bytes_val` and
  `sprout_alloc_builder_val` take it as an argument, `sprout_alloc_vector_sized` derives it from its
  count. It is 0 when the data already exists, as in `crypto_base64_decode`.
- Large strings: `str_concat`, `sprout_str_join_list`, `str_slice`, `str_slice_bytes` and
  `bytes_to_utf8` call the check before `sprout_str_alloc` and pass the slot size (`bytes_to_utf8`
  and the two slices gained the call in step 3). So do `sprout_alloc_tuple_blob` and
  `sprout_alloc_closure`.
- The check runs where it runs today, before the header exists, so no caller needs new roots.
- A collection run for a pending charge starts the next budget after that charge, so a payload
  larger than the budget does not cause a second collection.
- Where the data is allocated after the check, a dead buffer is freed before the next one is
  allocated. Elsewhere, as with data copied from a temporary or callers of `sprout_str_alloc`
  without a check, the overshoot is one payload.

**Size guards first.** `sprout_alloc_vector_data`'s and `sprout_realloc_vector_data`'s
`count > SIZE_MAX / 8` guards run before any charge.

**Growth: charge after.** `vector_push` runs no collection today, so its arguments need no
rooting, and the charge keeps that. One push can overshoot by one regrowth: at most the vector's
own size.

### 4.4 Policy

Let `w` = `SPROUT_GC_UNSCANNED_WEIGHT` (default 0) and the **budget base**
`B = live_scanned + w × U`, with `U` taken **after** the sweep. After each collection:

```
budget, minors off:  max((factor − 1) × B, base − B, floor_term)
budget, minors on:   max(nursery, base − B, floor_term if floor_on)
nursery            = max(share × B, survive × m, base / factor)
floor_term         = (slot_live + free_bytes) / k      slot_live = ordinary live slot bytes
pinned (SPROUT_GC_THRESHOLD set): base = the pinned value; budget = max((factor − 1) × B, base − B),
                                   minors on or off: no floor_term, no nursery term
frozen (SPROUT_GC_ADAPT_RATIO=0): budget = base, never re-derived
cap (SPROUT_GC_ADAPT_CAP set):    budget ≤ max(cap − B, base / factor)
```

- At `w = 0`, a live 1 GB buffer adds nothing to the budget. At `w = 1`, `B` includes it, and
  the budget scales with it, as in Go.
- The cap bounds the budget, not `heap_bytes`: it is a pacing bound, not a memory limit. Its floor
  of `base / factor` stops the livelock a cap below the live set causes today
  (gc-generational-v0 §11.3).

| Term | Today (objects) | Bytes |
|---|---|---|
| survivor floor `m` | `g_gc_marked_count` of the last minor | the class-weighted young survivors of the last minor, read at the sweep: `B` after it minus the old part of `B` before it. No new mark-side work |
| footprint floor | `(heap + free_slots) / k` | `(slot_live + free_bytes) / k`: sweep work over free slots, which large regions and payloads do not add to |
| next major | `last_live > 2 × baseline`, or 19 minors | see below |
| livelock efficiency | `(before − after) / before` | `freed / (alloc_bytes + B_before)`. Cycles where `U` grew are not counted. The warning names `SPROUT_GC_UNSCANNED_WEIGHT` |
| base floor | 4,096 objects | `g_gc_base_bytes` (§5.3) |

**Next major.** Old garbage can only be freed by a major, so the rule has to see dead old
buffers. That is why it is not a `B` term. Run a major when the bytes promoted since the last
major, all classes at full weight, exceed `max(B at the last major, base)`. The 19-minor rule
stays as a backstop.

A buffer that is promoted and still live would then trigger repeated majors that free nothing:
a program reading 1 GB into a list would run a major every `base` bytes. So a major that frees
less than half the bytes promoted since the one before it is **bad**: with `P` the bytes promoted
since the previous major and `F` the bytes it freed, it is good when `F ≥ P / 2`. The runtime keeps
`streak_bytes`: a bad major adds its `P`, a good one resets it to 0. The next major runs when the
bytes promoted since the last one exceed `max(streak_bytes, B at the last major, base)`; the
19-minor rule stays as a backstop. A streak that promoted `S` bytes without freeing them waits for
`S` more, and the first good major restores the plain rule. The log shows `streak_bytes=` on
majors.

Prior art. Lua 5.4's `genstep` keeps minors running if a major "collected at least half of memory
growth since last major collection", and otherwise marks it "bad" and calls `setpause`, which puts
the next collection at `estimate × pause`: a wait on total live bytes. Here the wait is the bytes
the bad streak promoted, so after a large live promotion the overshoot is that promotion, once.
Go's heap target is `live heap + (live heap + GC roots) × GOGC / 100`, about 2× marked live at the
default `GOGC=100` (go.dev/doc/gc-guide).

Measured on the three rules and on master (the object trigger), medians of interleaved runs, macOS.
*Live doubles* waits until all live bytes double after a bad major; *none* never backs off; *streak*
is the rule above; *master* has no promoted-bytes rule and no `major=` field.

| Workload | Live doubles | None | Streak | Master |
|---|---|---|---|---|
| accumulate 256 MiB: majors / wall | 36 / 0.05 s | 239 / 0.05 s | 37 / 0.05 s | 2 / 0.04 s |
| accumulate 1 GiB: majors / wall | 102 / 0.15 s | 812 / 0.31 s | 104 / 0.17 s | 2 / 0.15 s |
| accumulate 4 GiB: majors / wall | 172 / 0.74 s | 1,487 / 1.08 s | 173 / 0.72 s | 3 / 0.72 s |
| window: peak footprint MiB / majors | 187 / 26 | 107 / 31 | 163 / 27 | 139 / 16 |
| small-record heap: major ms / wall | 658 ms / 4.55 s | 380 ms / 4.38 s | 395 ms / 4.38 s | 992 ms / 5.12 s |

On read-and-keep workloads (the accumulate rows, 3,379 collections at 4 GiB) the 19-minor backstop
sets the major spacing: both backoff rules run one major per 19 minors, and the count grows with
collections, not with the bytes kept. The backoff's job is to suppress the promoted-bytes trigger,
which without it runs 8.6× the majors and 1.5× the wall at 4 GiB. Between the two backoff rules the
difference is the window row: waiting for live bytes to double leaves 24 MiB more footprint than
waiting for the streak, and on the small-record heap, whose majors are slow, the streak rule's
majors cost 395 ms against 658 ms.

- `free_bytes = (bumped − occupied) × 16`, from `sprout_holes_recount`. `sprout_holes_free_slots`
  stays for `free=` in the log, `sprout_gc_check_sweep` and the ALLOCTRACE `E` record. The
  policy stops reading it.
- Factor (3.0), `k` (3), `nursery_share` (1.0) and `nursery_survive` (2.0) have no unit and stay.
  Their knees were measured where objects are small and similar in size. There, a ratio of `B`
  tracks a ratio of objects. §5.2 checks this.
- **Large strings.** Each is one header granule of `B` plus a mark visit and a region-table step.
  Today each costs 1 against the count. A heap of many large strings collects less often than
  today. §5.2 has a string-heavy row.

### 4.5 Knobs and the log line

- **`SPROUT_GC_THRESHOLD` and `SPROUT_GC_ADAPT_CAP` take a unit**: `B`, `KiB`, `MiB`, `GiB` (the
  suffixes Go's GOMEMLIMIT accepts). Go makes the unit optional; here it is required, so an old
  `SPROUT_GC_THRESHOLD=4096` fails at startup instead of silently meaning 4 KB. `0`, `off` and
  `false` keep their meaning without a unit: `SPROUT_GC_THRESHOLD=0` collects only at exit
  (`sprout_gc_threshold_maybe_enable`), `SPROUT_GC_ADAPT_CAP=0` means no cap. The names and their
  semantics stay: pinning still turns off the footprint floor and the nursery rule
  (gc-trigger-v0 §12 Q5).
- **`SPROUT_GC_UNSCANNED_WEIGHT`** in [0, 1], default 0. It sets how much live unscanned data
  licenses garbage: 0 keeps it out of the budget (OCaml, .NET, Java), 1 counts it fully (Go, V8,
  Lua). It trades RSS for fewer collections in programs that hold large buffers. It never changes
  what counts toward the next collection, so the under-collection fix holds at any value. A value
  outside [0, 1] fails at startup.
- **`SPROUT_DEBUG_GC` cycle line.** `threshold=` is dropped. Added: `budget_bytes=`, `major=good|bad` and `streak_bytes=` (majors only),
  `heap_bytes_before=`, `heap_bytes_after=`, `scanned=`, `unscanned=`, `corpse=`, `alloc_bytes=`,
  `free_bytes=`. Kept: the object fields, including `free=`. A reader that summed `threshold=`
  must be changed: awk reads a missing field as 0 without an error (`summarise` in
  `bench/gc_trigger/measure.sh`). §7 lists each reader.

### 4.6 Alternatives by layer

- **Representation: `Bytes` data in the GC heap** (in the slot or a large region, as CSTR and
  small vectors already are). Slot bytes would then cover `Bytes`, and one `malloc` per `Bytes`
  would go. It does not remove payload accounting: vectors grow by `realloc`, and `Builder` tables
  stay off-heap. It is independent of this change and filed as its own `BACKLOG.md` entry.
- **Caller: ask programs to avoid big transient buffers.** No: every I/O path returns them.
- **A separate pacer for outside bytes only** (.NET shape). Rejected 2026-12-15: large regions
  would stay counted as 1.
- **Classify at allocation with running ± totals.** Rejected: NOSCAN is written after the payload
  (§4.1), and free paths outside an owner would leave permanent drift.
- **Count survivors at mark** (`granules × 16` beside `g_gc_marked_count++`). Rejected: it adds a
  kind switch to the mark path and weighs a large string at `r->cap`, where the sweep reads it
  class-weighted for free.

## 5. Measurement plan

All before landing, on the build. Two arms: master's runtime and the branch's. The compiler and
the IR do not change, so each workload's IR is linked against both. The A/B runs **unpinned**:
`SPROUT_GC_THRESHOLD` means objects in one arm and bytes in the other. Both axes on every row:
wall, peak RSS, collections, GC ms. **Minors on (the default) and off.** 11 reps interleaved for
wall (gc-trigger-v0 §9 item 2: a −5.0% at 5 reps was +0.5% at 11). `bench/gc_trigger/measure.sh`
gains the arm switch, the minors switch, the byte fields and the workloads below. It stops
pinning minors off and stops passing `SPROUT_GC_THRESHOLD=4096`.

1. **The defect.** The §1 churn rows, plus `Builder` and out-of-line-vector churn. Pass: peak RSS
   below 64 MB (today 445 and 533 MB). The bound does not depend on the base floor, whose sweep
   stays at or under 4 MiB.
2. **No regression.**
   - Workloads: nqueens, `gc_roots`, http_log_middleware, math_transcendental,
     digit_recognizer, `rotate_classes`, the two big-`MutVec` rows of §1, a heap of many large
     strings, and the game scenes of gc-trigger-v0 §9 item 4.
   - Pass: wall and RSS within run spread.
   - **The compiler** (`ast_to_ir.sprout` emit): predicted to drop in RSS, because `ir_lowering`
     builds large strings (`BACKLOG.md` "`ir_lowering` assembles IR text with `++`"). Wall time
     within spread.
3. **The base floor.** Sweep `g_gc_base_bytes` over 64 KiB, 128 KiB, … 4 MiB on the four
   floor-pinned workloads of gc-trigger-v0 §9 item 2, and pick the knee on both axes. Go's 4 MiB
   is not copied: a raised floor cost nqueens 3.2× RSS and +5.3% wall (gc-trigger-v0 §6.5).
4. **Fast path.** `bench/alloc_span/` A/B for the extra add in `sprout_alloc_commit`. Its GC-off
   arms (`SPROUT_GC_THRESHOLD=4000000000000000000`) become `SPROUT_GC_THRESHOLD=0`. The scripts
   check the exit status, so a startup failure is not timed as a fast run.
5. **The weight.** The big-live-buffer row at `w = 0` and `w = 1`.
6. **Accumulation and windows** (§4.4 next-major rule): 1 GB read in 64 KiB chunks into a list
   kept live; a sliding window of four 64 MB buffers beside a 1 GB live buffer. Collections,
   majors (good and bad), wall and RSS, at `w = 0` and `w = 1`.

## 6. Tests

Written first and confirmed red where they test the defect.

**Peak-memory gate, `just gc-bytes-check`.**
- It runs each program under `/usr/bin/time` and reads one metric per OS. macOS reads "peak
  memory footprint" from `time -l` (bytes). Max RSS on macOS swings 19 to 97 MiB between runs of
  `test_gc_vec_churn` while the footprint stays near 11 MiB: libmalloc's medium allocator returns
  freed pages lazily with `MADV_FREE` (`medium_madvise_free_range_no_lock` in `magazine_medium.c`,
  libmalloc-792.80.2), and RSS counts them until the kernel reclaims them. Linux reads max RSS from
  `time -v` (KiB). No new extern.
- Bound: < 64 MB for the churn rows, a loose ratio below today's readings that does not depend on
  the base. The Linux readings were taken in the `just linux-smoke` image.
- Programs:
  - `test_gc_bytes_churn`: red today, 445 MB.
  - `test_gc_string_churn`: red today, 533 MB.
  - `test_gc_builder_churn`: repeated `bytes_builder_append`.
  - `test_gc_vec_churn`: out-of-line vectors grown by `vector_push` and dropped. Bound 64 MB.
  - `test_gc_big_live_buffer`: one live 64 MB `Bytes` plus small churn. At `w = 0`, RSS under
    64 MB above live and collections under a bound. At `w = 1`, fewer collections, and RSS
    within `factor × live` plus a bound. A second arm holds a 64 MB `String` instead.
  - `test_gc_buffer_window`: a 64 MB live `Bytes` beside a window of four 8 MB buffers, each
    promoted, then dropped. Dead old buffers trigger majors. The first major sees the live buffer
    promoted and frees nothing, so it is bad and the next waits for the bytes it promoted. Bound
    192 MB = live 64 + one streak wait up to 64 + window 4 × 8 + 32 slack (160 + 32); 163 to 164
    measured on macOS (footprint) and 162.7 on Linux (RSS). This row is a regression guard, not a
    defect test: the object trigger reads 131 to 139 on macOS and 138 on Linux, under the bound, and
    the byte trigger reads 163 to 164, higher. The log check (at least three `major=good` lines)
    reads a field only the new runtime prints, so it checks the new rule's property, not the defect.
  - `test_gc_accumulate`: 256 MB read in 64 KiB chunks, kept live. A guard on the new rule, not a
    defect test: the object trigger runs 3 collections and 2 majors there, and prints no `major=`
    field. Bad majors back off, there is no livelock warning, and the majors stay near the 19-minor
    backstop's rate (37 in 651 collections, against 239 for the promoted-bytes rule alone). The streak
    wait alone would be logarithmic in the bytes kept; the backstop, which stays, makes it one major
    per 20 collections.

**Exact-total walk under `SPROUT_GC_GENCHECK`.** Its own function, called outside the `gen_on`
gate: the existing young-bit and young-count checks fail with minors off, so it cannot extend
them.
- After every sweep, an independent walk recomputes `live_scanned`, `live_unscanned` and
  `live_corpse` and compares them with the totals. It covers every slotmap start, every region
  and every buffer list, old and young.
- At a minor this checks the old carry, promotion and old-vector growth. At a major it checks
  the recomputation.
- `GENCHECK` is read with minors off too, for this walk only: today `sprout_gc_gen_init`
  returns before reading it, so a minors-off arm would pass unchecked.
- Run over the `gc-gen-check` programs and the churn programs above, plus new `tests/gc_gen/`
  programs:
  - an old vector growing under minors;
  - an old inline vector pushed past capacity;
  - NOSCAN vectors born out of line through each creation path (`vector_empty` + push,
    `vector_from_list`, `vec_make_filled`, `vector_set`, `vector_append`, `vector_concat`);
  - large CSTR, TUPLE and CLOSURE;
  - a failing `crypto_base64_decode`;
  - an old empty vector's first push;
  - `Bytes` and `Builder` owners promoted, then a further minor;
  - a large region promoted, then a further minor;
  - a `SPROUT_GC_LINEAGE=1` arm.

  Each program asserts from the `SPROUT_DEBUG_GC` line that a minor ran after the promotion it
  tests, so the case cannot pass because no minor ran.
- **Mutation cases** in `tests/c_runtime/holes_check.c` style test the comparison: a total off
  by one class, a corpse counted as scanned. The corrections (promotion, old growth) are tested
  by the programs above, which fail if either add is deleted.

**Setter lint.** In `runtime/*.c`, assignments to `->data`, `->chunks`, `->cap`, `->len` and
`->count` may appear only inside a fixed list of functions: the setters of §4.3, the creators that
call them, and the non-owner buffers (`ProcBuf`, the HTTP read buffer), each named.
`sprout_realloc_vector_data` has exactly one caller, `sprout_vec_grow`. A grep cannot see types,
so the list is by function: adding one is a reviewed change, and a new `p = calloc(n);
out->data = p` anywhere else fails. This is how a missed charge is caught, since the counter keeps
no per-object record.

**Units.**
- `SPROUT_GC_THRESHOLD=4096` exits non-zero naming the accepted forms.
- `4MiB` works.
- `0` and `off` still collect only at exit.
- `SPROUT_GC_UNSCANNED_WEIGHT=2` exits non-zero.

**Restated, same purpose.**
- `tests/c_runtime/promote_age.c`, `alloc_fast_path.c`, `nullary_ctor_interning.c`,
  `holes_check.c`, `container_words.c`, `gen_check.c` and `vec_noscan.c`: whatever reads the
  threshold or the counters.
- `tests/gc_gen/region_empty_minor.spr`, `test_gc_root_cross_task.spr`,
  `test_frame_slot_rooting.spr`, `test_gc_exact_size_objs`, `test_gc_freelist_reuse`,
  `test_gc_region_release` and `test_gc_shadowed_scalar_name`.
- Gates:
  - `gc-adapt-check`: property 3 reads `alloc_bytes` over the prior `B`.
  - `gc-trigger-check`: `free_bytes + heap_bytes_after`.
  - `gc-ageprof-check`, `gc-gen-check` and `gc-alloctrace-check` (the `E` record).
  - Every pin gains a unit, and each probe unsets the variables it does not set. Exact cycle
    counts are re-derived, not copied.
- **Vacuity gate, `just gc-vacuity-check`**, run after the base is chosen (§11 step 4) and kept
  in `ci-fast-gates`. A committed list names the tests that must show at least one non-atexit
  collection under `SPROUT_DEBUG_GC=1`. The rooting tests are on it:
  `test_frame_slot_rooting.spr` says its 10,000 objects must outrun the threshold, and at a
  512 KiB base they would not. A later base change re-runs it.

## 7. Compatibility and migration

- **Programs:** none. Collection timing is not specified (`docs/spec-v0.md` is silent).
- **Environment:** `SPROUT_GC_THRESHOLD` and `SPROUT_GC_ADAPT_CAP` need a unit unless 0 or off. A
  bare number fails at startup.
- **`SPROUT_DEBUG_GC` and trace readers:**
  - `bench/gc_trigger/measure.sh`, `bench/gc_minor/ab.sh`, `bench/gc_pause/pause_stats.py`,
    `bench/gc_pause/bench.sh`, `bench/gc_place/run.sh`;
  - the policy replay in `bench/gc_place/replay.c`, which recomputes the floor in slots;
  - `bench/alloc_span/check.sh` and `time.sh` (§5.4);
  - the `rotate_classes*.sprout` headers;
  - the justfile gates in §6.
- **Downstream:** the private consumer repos mention the variables only in docs. Updated in the
  same arc.

**Error messages.** Two new startup messages:
- `SPROUT_GC_THRESHOLD=4096: needs a unit (B, KiB, MiB, GiB), e.g. 4MiB; 0 or off collects only at exit`;
- `SPROUT_GC_UNSCANNED_WEIGHT=2: must be between 0 and 1`.

## 8. Docs, spec, backlog

- Not spec-affecting.
- `docs/gates.md` (new gate, changed pins), `debugging.md`, `development.md` (the variable table),
  `compiler-internals.md`, and `alloc-span-v0.md` §6.4 (spans are capped on the distance to the
  threshold): units and log fields. `docs/archive/` stays as written.
- gc-trigger-v0, gc-generational-v0 §11 and persistent-array-v0 §3.2: a one-line pointer here.
  Their measurements stay.
- `BACKLOG.md`:
  - delete the P2 entry on landing;
  - file "`Bytes` data in the GC heap" (§4.6);
  - fix the variable mentions in the two other entries that name them.

## 9. Risks

- **The ratios may not carry over** where scanned garbage and scanned live data differ in size.
  §5.2 measures it. If they do not, the fix is in the constants.
- **A large live unscanned set beside heavy small churn** collects at today's rate at `w = 0`.
  Each collection skips the unscanned bytes. `test_gc_big_live_buffer` and the `MutVec Int` row
  measure it.
- **The old buffer carry** is the one total a minor carries rather than recomputes. It is exact
  under the premises below and checked by the walk.
- **Premises** (checked 2026-12-15; the setter lint keeps the first three):
  - a `VectorVal`'s `cap` changes only at creation and in `sprout_vec_grow`;
  - `BytesVal.len` and `BuilderVal.count` are written only at creation;
  - payload pointers change only through the setters;
  - NOSCAN is set only on a fresh vector: in C right after `sprout_alloc_vector_sized`, and by
    `IRVecNoscan` right after the three `is_vector_creator` calls. So it is never set on an old
    vector.

  An in-place `Bytes` resize or reserve, as foreign-memory-v0 may want, breaks the second premise
  and must go through a setter that updates the carry.

## 10. Open questions

1. `g_gc_base_bytes` (§5.3), after the sweep.

## 11. Implementation order

1. ~~Red tests, the RSS gate, the setter lint and the setters themselves (behaviour-neutral)
   (§6). Repros in `bench/gc_bytes/`.~~ Landed.
2. ~~Counter, sweep totals and the `GENCHECK` walk (§4.1–4.3), with the old trigger still deciding.
   The log gains the byte fields. The walk goes green.~~ Landed. The `total_*` programs in
   `tests/gc_gen/` and the `bad_total_*` cases in `tests/c_runtime/holes_check.c` test the walk.
3. ~~Switch the trigger and policy (§4.4), units and log (§4.5). Restate gates and readers.~~ Landed.
   `g_gc_base_bytes` is provisional at 512 KiB until step 4. Findings: §6 notes where a bound moved.
4. Measure (§5), set the base, add the vacuity gate and resize what it flags, update docs, land.

## 12. Sources

- **Go**
  - `src/runtime/mgcpacer.go`: "heapLive is the number of bytes considered live by the GC. That
    is: retained by the most recent GC plus allocated since then"; "heapMarked is the number of
    bytes marked by the previous GC"; "heapScan is the number of bytes of 'scannable' heap.
    This is the live heap (as counted by heapLive), but omitting no-scan objects".
  - `defaultHeapMinimum = (goexperiment.HeapMinimum512KiBInt)*(512<<10) +
    (1-goexperiment.HeapMinimum512KiBInt)*(4<<20)`, scaled by GOGC/100.
  - `src/runtime/debug/garbage.go`: "memory allocated by C code" is excluded; the memory limit is
    "a numeric value in bytes with an optional unit suffix".
- **Lua 5.4**
  - `lgc.c` `genstep`: "collected at least half of memory growth since last major collection;
    keep doing minor collections", else "bad collection" and `setpause(g)`, which sets the next
    threshold at `estimate * pause`.
  - `lstate.h`: "GCdebt; bytes allocated not yet compensated by the collector";
    `#define gettotalbytes(g) cast(lu_mem, (g)->totalbytes + (g)->GCdebt)`.
  - `lmem.c`: `g->GCdebt = (g->GCdebt + nsize) - osize;`.
- **V8**
  - `src/heap/heap.cc`: `OldGenerationSizeOfObjects() + EmbedderSizeOfObjects() + external_memory()`.
  - `include/v8-external-memory-accounter.h`: "V8 uses this to decide when to perform garbage
    collections".
- **Boehm** `include/gc/gc.h`: "N is twice the number of traced bytes, plus the number of untraced
  bytes (i.e. bytes in the 'atomic' objects)".
- **OCaml 5**
  - `runtime/custom.c`: `caml_heap_size(...) / 150 * … caml_custom_major_ratio` (default 44).
  - `stdlib/gc.mli`, `custom_major_ratio`: "Target ratio of floating garbage to major heap size
    for out-of-heap memory held by custom values located in the major heap".
  - `runtime/memory.c`: `if (Caml_state->extra_heap_resources > 0.2){ … caml_request_major_slice`.
- **.NET** `System.Private.CoreLib/src/System/GC.cs`: `minBudget` 4 MB on 64-bit (3 MB on
  32-bit), `MaxGCMemoryPressureRatio = 10`, `heapOver3 = GetCurrentObjSize() / 3`.
- **Java**
  - `java/nio/Bits.java`: `reserveMemory` calls `System.gc()` when the direct-memory cap is
    reached, "OOME will be thrown after 0.5 s of trying".
  - `jdk/internal/foreign/SegmentFactories.java`: reserve, then allocate.
- **GHC**
  - `GHC/Internal/ForeignPtr.hs`, on `mallocForeignPtr`: "uses pinned memory in the garbage
    collected heap"; `mallocPlainForeignPtrBytes` → `newPinnedByteArray#`.
  - `rts/sm/Storage.c` `calcNeeded`: `blocks += … n_large_blocks`.
- **CPython** `gc` docs: "When the number of allocations minus the number of deallocations exceeds
  threshold0, collection starts".
