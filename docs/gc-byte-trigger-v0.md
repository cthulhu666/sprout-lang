# The GC trigger counts bytes (v0, 2026-12-15)

Design doc for the former `BACKLOG.md` entry "GC trigger is object-count-blind, not byte-aware"
(`P2`). Status: landed. Companion to [gc-trigger-v0.md](gc-trigger-v0.md), which owns the policy (factor, damped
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
  reads count in the heap but license a tenth of the garbage a scanned byte does. A program can
  change the weight (`SPROUT_GC_UNSCANNED_WEIGHT`, §4.5).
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

Let `w` = `SPROUT_GC_UNSCANNED_WEIGHT` (default 0.1) and the **budget base**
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
  the budget scales with it, as in Go. At the default 0.1 it adds 100 MB.
- The cap bounds the budget, not `heap_bytes`: it is a pacing bound, not a memory limit. Its floor
  of `base / factor` stops the livelock a cap below the live set causes today
  (gc-generational-v0 §11.3).

| Term | Today (objects) | Bytes |
|---|---|---|
| survivor floor `m` | `g_gc_marked_count` of the last minor | the class-weighted young survivors of the last minor, read at the sweep: `B` after it minus the old part of `B` before it. No new mark-side work |
| footprint floor | `(heap + free_slots) / k` | `(slot_live + free_bytes) / k`: sweep work over free slots, which large regions and payloads do not add to |
| next major | `last_live > 2 × baseline`, or 19 minors | see below |
| livelock efficiency | `(before − after) / before` | `freed / (alloc_bytes + B_before)`. Cycles where `U` grew are not counted. The warning names `SPROUT_GC_UNSCANNED_WEIGHT` |
| base floor | 4,096 objects | `g_gc_base_bytes`, 1 MiB (below) |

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

**Defaults: `w` = 0.1, base = 1 MiB.**

*Weight.* Footprint (MiB) / collections, macOS arm64 `-O2`, minors on, base 512 KiB, medians of 5
interleaved runs against master (the object trigger). Both arms carry the batched region
release of #1039. Instructions against master: `many_strings` +9% at `w` 0, −4% at 0.1, +17% at
0.25, +34% at 0.5, +52% at 1; `big_live` +1% at 0, +2% at 0.1, +5% at 0.5 and 1.

| Row | master | `w` 0 | 0.1 | 0.25 | 0.5 | 1 |
|---|---|---|---|---|---|---|
| `many_strings` (GC ms) | 100.2 / 29 (24.9) | 53.8 / 759 (143.4) | 75.3 / 134 (40.1) | 96.3 / 59 (28.6) | 101.5 / 27 (19.4) | 96.7 / 13 (15.4) |
| `big_live`: 64 MiB `Bytes` + churn | 67.4 / 1,467 | 67.8 / 367 | 81.8 / 26 | 102.8 / 9 | 135.8 / 4 | 201.8 / 3 |
| `big_live_string` | 70.0 / 1,197 | 69.1 / 369 | 80.9 / 28 | 102.9 / 11 | 136.5 / 6 | 201.5 / 5 |
| `window` | 139.0 / 222 | 163.4 / 61 | 124.6 / 30 | 149.7 / 18 | 193.8 / 8 | 238.9 / 4 |
| `mutvec_int`: 8 MB live `MutVec Int` | 10.6 / 1,467 | 10.7 / 367 | 11.9 / 237 | 15.2 / 93 | 18.9 / 45 | 27.7 / 21 |
| `accumulate_1g` | 1,029 / 3 | 1,030 / 1,980 | 1,029 / 67 | 1,029 / 30 | 1,029 / 15 | 1,029 / 8 |
| `churn_bytes` | 392.5 / 1 | 11.9 / 900 | 5.1 / 900 | 4.8 / 900 | 6.2 / 860 | 9.5 / 632 |

At `w` = 0 a program that keeps many large strings, or reads a gigabyte into a list, collects
26 to 660 times as often as master for no gain: `many_strings` spends 143 ms in GC against 25
and runs 759 collections, and `accumulate_1g` runs 1,980. At 0.1 the collections drop to 134 and
67 (GC 40 ms on `many_strings`) and the footprint stays at or under master's. The price is on rows that hold one large unscanned buffer: +14 MiB
against master at 0.1 (+21%, on a 64 MiB buffer), +35 MiB at 0.25, +134 MiB at 1. `window` is lowest at 0.1.
Go counts noscan bytes in the heap goal (weight 1) and Boehm sizes collection from
`2 × traced + untraced` (untraced at half weight); OCaml, .NET and Java keep off-heap memory
out of the goal (weight 0). The default is the smallest nonzero value in the sweep. It cuts
the collection counts at 0 by 5.7× on `many_strings` and 30× on `accumulate_1g`. The next step, 0.25, costs +35 MiB on the one-buffer rows to take
`many_strings` from 134 to 59 collections.

*Base.* Weight 0.1, both arms with the batched region release, macOS, minors on, medians of 5.
Footprint (MiB) / collections:

| Row | master | 256 KiB | 512 KiB | 1 MiB | 2 MiB |
|---|---|---|---|---|---|
| `http_log` | 3.4 / 49,846 | 3.3 / 23,896 | 3.6 / 11,953 | 4.4 / 5,948 | 6.5 / 2,979 |
| `rotate_classes` | 6.0 / 12,397 | 3.6 / 17,281 | 3.8 / 9,586 | 4.1 / 3,896 | 5.1 / 1,776 |
| `nqueens` | 3.4 / 8,297 | 3.3 / 14,524 | 3.5 / 7,152 | 3.9 / 3,552 | 5.2 / 1,768 |
| `gc_roots` | 3.0 / 4,806 | 3.2 / 2,264 | 3.4 / 1,126 | 4.1 / 561 | 5.1 / 280 |
| `digit` | 5.1 / 54 | 5.8 / 14 | 5.7 / 18 | 6.4 / 10 | 6.3 / 6 |
| `many_strings` | 104.3 / 25 | 81.5 / 145 | 74.9 / 134 | 81.9 / 119 | 78.2 / 107 |
| `compiler` | 103.8 / 107 | 98.7 / 120 | 100.3 / 123 | 99.2 / 114 | 99.2 / 104 |
| `window` | 139.4 / 222 | 124.5 / 31 | 124.6 / 30 | 124.7 / 30 | 125.0 / 30 |

Collections fall in proportion to the base on the small-heap rows, so a base below 1 MiB collects
more than master on `rotate_classes` and `nqueens` (+39% and +75% at 256 KiB). At 1 MiB `nqueens`
and `rotate_classes` collect 57% and 69% less than master and `rotate_classes` runs 7% fewer
instructions (16.10 G against 17.29 G). 2 MiB raises the small programs' footprint further (the
worst row, `http_log`, 1.9× master: 3.4 to 6.5 MiB) for no change on the larger ones. An HTTP
server under load (a separate run at weight 0) keeps its throughput across 64 KiB to 4 MiB (16.5k
to 18.9k requests per second) and grows from 6.7 MiB at 512 KiB to 7.2 MiB at 1 MiB and 8.5 MiB
at 2 MiB.
At 1 MiB the worst footprint against master is `gc_roots` at 1.37× (+1.1 MiB), the worst
instruction count 1.07× (`rotate_classes`, minors off), and the worst GC time 1.57× (`http_log`,
BACKLOG "macOS `free()` cost").
Go's heap goal has a 4 MiB minimum and .NET's gen0 minimum budget is 4 MB on 64-bit (§12). Here
2 MiB already puts the worst footprint at 1.9× master (above), so the base is the largest value in
the sweep whose worst footprint stays under 1.4× master. A raised floor cost `nqueens` 3.2× RSS in
gc-trigger-v0 §6.5.

### 4.5 Knobs and the log line

- **`SPROUT_GC_THRESHOLD` and `SPROUT_GC_ADAPT_CAP` take a unit**: `B`, `KiB`, `MiB`, `GiB` (the
  suffixes Go's GOMEMLIMIT accepts). Go makes the unit optional; here it is required, so an old
  `SPROUT_GC_THRESHOLD=4096` fails at startup instead of silently meaning 4 KB. `0`, `off` and
  `false` keep their meaning without a unit, and so does a zero with one (`0B`, `0MiB`):
  `SPROUT_GC_THRESHOLD=0` collects only at exit (`sprout_gc_threshold_maybe_enable`),
  `SPROUT_GC_ADAPT_CAP=0` means no cap. The names and their
  semantics stay: pinning still turns off the footprint floor and the nursery rule
  (gc-trigger-v0 §12 Q5).
- **`SPROUT_GC_UNSCANNED_WEIGHT`** in [0, 1], default 0.1. It sets how much live unscanned data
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

## 5. Results

macOS arm64, `-O2`, the shipped defaults (base 1 MiB, weight 0.1) against `origin/master`'s runtime
(the object trigger). One IR per workload linked against both runtimes, nothing pinned, 7 runs
interleaved, medians; collections, minors, majors and GC ms from `SPROUT_DEBUG_GC=1` runs (5 of the
7). Both arms carry the batched region release of #1039. `bench/gc_trigger/measure.sh`. Memory is
the peak footprint (`time -l`), not max RSS, which swings with libmalloc's lazy `MADV_FREE`.
Columns are master → branch.

### 5.1 The defect rows (§1), minors on

| Row | wall s | footprint MiB | collections | GC ms |
|---|---|---|---|---|
| `churn_bytes`: 300 × 1 MB `Bytes` | 0.10 → 0.03 | 391.9 → 7.3 | 1 → 600 | 25 → 2 |
| `churn_string`: 300 × 1 MB `String` | 0.09 → 0.02 | 410.4 → 4.8 | 1 → 600 | 11 → 0 |
| `churn_builder`: 10,000 `builder_append` | 0.11 → 0.04 | 128.8 → 7.4 | 5 → 501 | 21 → 14 |
| `churn_vec`: out-of-line vectors grown and dropped | 0.16 → 0.12 | 415.8 → 10.6 | 0 → 60 | 0 → 4 |

`just gc-bytes-check` bounds each row at 64 MiB (docs/gates.md §Byte trigger repros).

### 5.2 No regression, minors on

| Row | wall s | footprint MiB | collections | GC ms |
|---|---|---|---|---|
| `big_live`: 64 MiB `Bytes` + churn | 0.06 → 0.07 | 66.9 → 80.4 | 1,467 → 26 | 1 → 2 |
| `big_live_string` | 0.07 → 0.08 | 69.6 → 81.2 | 1,197 → 28 | 3 → 4 |
| `accumulate_256m` | 0.04 → 0.04 | 259.4 → 259.3 | 2 → 46 | 0 → 0 |
| `accumulate_1g` | 0.12 → 0.13 | 1,029.0 → 1,028.9 | 3 → 61 | 0 → 1 |
| `window` | 0.04 → 0.04 | 131.1 → 124.3 | 222 → 30 | 3 → 3 |
| `many_strings` | 0.51 → 0.64 | 104.7 → 81.2 | 25 → 119 | 22 → 45 |
| `nqueens` | 1.23 → 1.20 | 3.3 → 4.0 | 8,297 → 3,552 | 25 → 17 |
| `gc_roots` | 0.48 → 0.49 | 3.1 → 4.0 | 4,806 → 561 | 7 → 3 |
| `http_log` | 6.78 → 8.19 | 3.4 → 4.3 | 49,846 → 5,961 | 241 → 354 |
| `math` | 0.27 → 0.23 | 3.3 → 3.4 | 0 → 0 | 0 → 0 |
| `digit` | 0.51 → 0.48 | 5.7 → 6.8 | 54 → 10 | 3 → 2 |
| `rotate_classes` | 1.18 → 1.32 | 6.0 → 4.9 | 12,397 → 3,896 | 87 → 57 |
| `mutvec_int`: 8 MB live `MutVec Int` | 0.07 → 0.07 | 10.8 → 12.2 | 1,467 → 236 | 1 → 1 |
| `mutvec_list`: ~3M live objects | 0.16 → 0.13 | 201.6 → 201.0 | 8 → 4 | 80 → 49 |
| `compiler`: `ast_to_ir` emit | 1.94 → 2.13 | 102.6 → 99.5 | 107 → 114 | 239 → 265 |

The two big-`MutVec` rows over-collected on master (1,467 re-scans of an 8 MB array) and no longer
do. Game scenes (`galaxy`, `system`), measured at a 512 KiB base and weight 0: collections −79% and
−80%, GC ms −76% and −79%. Not re-run at the shipped defaults.

**Regressions that remain.**
- **Footprint of small programs** is +0.7 to +1.4 MiB (`nqueens` +21%, `gc_roots` +29%, `http_log`
  +26%, `digit` +19%, `mutvec_int` +13%): the 1 MiB base lets a megabyte of garbage sit before the
  first collection.
- **One large live buffer** costs +13.5 MiB on a 64 MiB buffer (+20%) and 10 ms of wall on a 60 ms
  program, GC 1 → 2 ms: the weight's price (§4.4).
- **`http_log` GC time** is +47% on macOS (241 → 354 ms) for 8× fewer collections, wall +21%
  (spread 6.2 to 13.9 s on master, 6.7 to 13.0 on the branch). The sweep's `free` of the dead
  buffers costs more per buffer in larger batches; Linux does not show it (278 ms against 293).
  `BACKLOG.md` "macOS `free()` cost in `sprout_holes_sweep_buffers`".
- **`many_strings` GC time** is +105% (22 → 45 ms) for 4.8× the collections, wall +25% (spread 0.42
  to 1.19 s on master, 0.40 to 0.76 on the branch).
- **`test_gc_builder_churn`** runs +4% instructions against master at 1 MiB (735 M against 708 M,
  7 runs; master's spread is 655 to 779). It is 502 collections each marking the live chunk table
  (`BACKLOG.md` `bytes_builder_append`).
- **`compiler`** reads GC +11% (239 → 265 ms) and wall +10%, both inside run spread.
- **Minors off** (`SPROUT_GC_MINOR=0`, not the default), 7 runs: `compiler` wall +14% (1.91 → 2.17 s)
  and GC +30% (470 → 611 ms); `rotate_classes` wall +17% with 37% fewer collections but GC ms +41%
  (211 → 296); `nqueens` footprint +17%; `many_strings` wall +58% (0.40 → 0.63 s, spread 0.40 to
  0.75 on the branch) and GC +29%; `window` footprint +8%. GC ms and collections carry less of the
  machine's load than wall does.

### 5.3 The base and the weight

The base and the weight are chosen in §4.4: the sweeps, both tables and the prior art.

### 5.4 Fast path

`bench/alloc_span/` against master, 11 runs interleaved, one extra add in `sprout_alloc_commit`. With
the collector off (`SPROUT_GC_THRESHOLD=0`, which isolates the add) instructions are +0.7% to +1.8%
(`nqueens` +0.7%, `bench` +1.1%, `json` +1.1%, `cd` +1.8%); wall is −8% to +15%, inside the runs'
spread (slowest run over fastest of 1.5 to 5 on the same rows). With the collector on, the same programs read +1.3%, −14.1%, −0.3% and
+3.4% instructions, which is mostly the number of collections. Taken at a 512 KiB base and weight 0.

### 5.5 Accumulation and windows

The streak rule's measurements are in §4.4 "Next major". At the shipped defaults, `test_gc_accumulate`
runs 8 majors in 47 collections (16 without the wait) and `test_gc_buffer_window` peaks at 124 MiB.
At weight 0, base 512 KiB, `accumulate_1g` ran 1,980 collections for 3 on master (§4.4); at the
defaults it runs 61.

### 5.6 Caveats

- Other jobs shared the machine (load average 7 to 12 on 11 cores). The defect rows' footprint
  swings with it: `churn_bytes` branch runs read 4.6 to 17.1 MiB. Wall times carry it, so a
  conclusion rests on collections, GC ms and instructions where they exist, and on medians of 7 to 11.
- macOS footprint is not Linux RSS. The Linux numbers in this document are RSS from the
  `just linux-smoke` image; the sweeps in §4.4 were taken on macOS and the Linux base sweep (RSS)
  gave the same shape: `window` 123.5 MiB at every base from 512 KiB, `http_log` GC 293 ms on master
  and 278 ms at 1 MiB.
- The weight sweep (§4.4) was taken at a 512 KiB base and the base sweep at weight 0.1. The pair
  that ships was measured as a whole in §5.1 and §5.2 only.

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
  - `test_gc_big_live_buffer`: one live 64 MB `Bytes` plus small churn. At the default weight the
    budget adds 0.1 × 64 MiB, and the bound is live + 64 MiB: 81 MiB measured on macOS. Weight 0.5
    reads 136 and fails it, so the row also guards the default weight. A second program holds a
    64 MB `String` instead (81 MiB; 136 at weight 0.5).
  - `test_gc_buffer_window`: a 64 MB live `Bytes` beside a window of four 8 MB buffers, each
    promoted, then dropped. Dead old buffers trigger majors. The first major sees the live buffer
    promoted and frees nothing, so it is bad and the next waits for the bytes it promoted. Bound
    192 MB = live 64 + one streak wait up to 64 + window 4 × 8 + 32 slack (160 + 32); 124 measured
    on macOS (footprint) and 123.4 on Linux (RSS) at the default base and weight. This row is a
    regression guard, not a defect test: the object trigger reads 131 to 139 on macOS and 138 on
    Linux, under the bound. The log check (at least three `major=good` lines) reads a field only the
    new runtime prints, so it checks the new rule's property, not the defect. Removing the streak
    wait leaves the footprint at 124 and the good majors at 3 here, so this row bounds the wait and
    does not detect its absence; `test_gc_accumulate` does.
  - `test_gc_accumulate`: 256 MB read in 64 KiB chunks, kept live. A guard on the new rule, not a
    defect test: the object trigger runs 3 collections and 2 majors there, and prints no `major=`
    field. Bad majors back off, there is no livelock warning, and the majors stay at or under one in
    19 collections plus 10 (8 in 47, 6 of them bad; 16 for the promoted-bytes rule alone, over the
    limit of 12). The streak wait alone would be logarithmic in the bytes kept: each bad major doubles
    it, about log2(256 MiB / 1 MiB) = 8 in all. The backstop, which stays, adds one major per 20
    collections.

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
- **Vacuity gate, `just gc-vacuity-check`**, in `ci-fast-gates`. `tests/gc_vacuity.list` names the
  tests that must show at least one non-atexit collection under `SPROUT_DEBUG_GC=1` at the default
  trigger; its `--self-test` requires a program that never collects to fail it. The rooting tests
  are on it. Running every program of `tests/stdlib`, `tests/stdlib/compiler`, `tests/gc_gen` and
  `tests/gc_bytes` at the object trigger and at the byte trigger with the defaults of §4.4 found
  76 of 686 that dropped to zero collections before exit, and seven whose comments need
  collections were resized and listed (docs/gates.md §GC vacuity). A later change to the base or
  weight re-runs it.

## 7. Compatibility and migration

- **Programs:** none. Collection timing is not specified (`docs/spec-v0.md` is silent).
- **Environment:** `SPROUT_GC_THRESHOLD` and `SPROUT_GC_ADAPT_CAP` need a unit unless 0 or off (a zero
  with a unit is also off). A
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
  - the P2 entry is deleted;
  - "`Bytes` data lives in a `malloc` block, outside the GC heap" (§4.6) and "macOS `free()` cost
    in `sprout_holes_sweep_buffers` grows with the batch" (§5.2) are filed;
  - the variable mentions in the two other entries carry units;
  - the `bytes_builder_append` entry carries the `test_gc_builder_churn` evidence (§5.2).

## 9. Risks

- **The ratios may not carry over** where scanned garbage and scanned live data differ in size.
  §5.2 measures it: the small-heap rows move by collection count, not by kind of cost, and the
  `compiler` row is level. Where they do not carry over, the fix is in the constants.
- **A large live unscanned set beside heavy small churn** collects often at `w = 0` (367 times in
  `test_gc_big_live_buffer`, against 1,467 on master). Each collection skips the unscanned bytes, so
  it is cheap, and at the default 0.1 it runs 26 for +21% footprint (§4.4, §5.2).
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

None. `g_gc_base_bytes` is 1 MiB and the weight 0.1 (§4.4).

## 11. Implementation order

1. ~~Red tests, the RSS gate, the setter lint and the setters themselves (behaviour-neutral)
   (§6). Repros in `bench/gc_bytes/`.~~ Landed.
2. ~~Counter, sweep totals and the `GENCHECK` walk (§4.1–4.3), with the old trigger still deciding.
   The log gains the byte fields. The walk goes green.~~ Landed. The `total_*` programs in
   `tests/gc_gen/` and the `bad_total_*` cases in `tests/c_runtime/holes_check.c` test the walk.
3. ~~Switch the trigger and policy (§4.4), units and log (§4.5). Restate gates and readers.~~ Landed.
   `g_gc_base_bytes` was 512 KiB until step 4. Findings: §6 notes where a bound moved.
4. ~~Measure (§5), set the base and weight (§4.4), add the vacuity gate and resize what it flags
   (§6), update docs.~~ Landed.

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
