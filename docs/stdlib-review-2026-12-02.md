# Stdlib review — API consistency, friendliness, docs, gaps (2026-12-02)

Scope: every `stdlib/*.sprout` module and `fs/`, `math/`, `crypto/`, `unicode/`, `linalg/`.
Not `compiler/` or `tui/`. Builds on [collections-surface-v0.md](collections-surface-v0.md)
(unapproved proposal), [leetcode-survey-2026-10-27.md](leetcode-survey-2026-10-27.md) and
[list-toolkit-v0.md](list-toolkit-v0.md). Each finding names a definition or a probe.
"Tracked" names the `BACKLOG.md` entry; everything else is untracked.

## 1. Top findings by user impact

1. **`|>` silently picks the wrong argument on primary-first two-input functions.**
   `x |> f(y)` is `f(y, x)`, so `"abc" |> string.starts_with("a")` runs `starts_with("a", "abc")`
   and is `False`; both are `String`, so it type-checks. `str_starts_with` and 11 `stdlib.string`
   functions share the shape (design: `docs/string-api-v0.md`, #953).
   `range_contains(range, x)` is receiver-first, so the pipe form is a type error. *Since:*
   `maybe_or_else` takes `(fallback, primary)` (#952, F#'s `Option.orElse` order); `list_diff`,
   `set_diff`, `list_append`, `safe_div` and `ord_*` keep conventional order, argued at each
   definition, since every language checked reads `diff(a, b)` as a minus b.
   *Status 2026-12-03:* the `string` side is fixed (`docs/string-api-v0.md`). `range_contains`
   moves to the P3 receiver-first BACKLOG entry: its parameter types differ, so a wrong pipe is a
   type error, not a silent swap. The proposed lint (public functions whose first two parameters
   share a type; the hazard is really the last two, the slot `|>` fills) was dropped. It cannot
   tell which parameter is the data, so every correct data-last function of that shape
   (`string.starts_with(prefix, s)`, `string.ends_with(suffix, s)`, …) would need an exemption
   beside the argued deviations, and that noise is not worth it. The argued deviations keep the
   swap by design: `x |> list_diff(y)` is y minus x, as the comment at each definition says, and
   the lint would have exempted them too.
2. **HTTPS works only on macOS.** `http_request` is `#ifdef __APPLE__`; Linux, the release
   platform, returns `Err(HttpNetwork "https unsupported on this platform")`. Not in
   `stdlib-reference.md`.
3. **The reference is unreliable.** ~70 prelude exports, 20 `stdlib.string` exports (`split`,
   `join`, `replace_all`, `repeat`), the Double→Int functions (`to_int`, `round`, `truncate`) and
   `eprint` are missing. Wrong entries: `string.find -> Int` (it is `Maybe Int`), `split_ints`,
   `pipe`, a `Show` class (none exist), `import stdlib.collections (Vec, …)` (fails), the
   `parse_int` example (does not type-check). No section: `args`, `bits`, `http_middleware`,
   `mutable`, `process`, `repl`, `rng`, `stamped`, `task`, `template`, `test`, `version`, and
   nested `unicode.*`, `math.modular`, `math.bigint`, `crypto.p256`.
4. **Two string APIs with opposite conventions.** Prelude `str_find` returns -1, `stdlib.string.find`
   returns `Maybe`. `string.sprout` calls `str_*` beginner-facing; `builtins-reference.md` says
   apps should not use it.
5. **Out-of-range writes behave four ways.** `vec_set` returns an unchanged copy (runtime
   `vector_set`), `mutmatrix_set` does nothing, `mutvec_set`/`linvec.set` trap, `mutvec_insert`
   returns `Bool`. An off-by-one in `vec_set` is silent.
6. **No cheap size/emptiness on `List`/`Dict`.** No `list_is_empty`, `dict_size`, `dict_get_or`;
   callers write `list_length(xs) == 0` or `vec_length(dict_keys(d))`. Private copies sit in
   `compiler/lint_rules` and `compiler/bundler`.
7. **Exported functions that abort on plausible input.** `net.tcp_write` aborts on a send failure
   (peer reset kills the process); `http_server.serve*` panics on accept failure or bad config while
   `serve_pooled_with` returns `Result`; `regex_find_match` and `json_stringify` are exported
   externs that skip their safe wrappers.

## 2. Status of earlier findings

**collections-surface §6.** Stage 1 (specialisation) landed 2026-11-02. Stage 2 (re-measure,
`bench/generic_vs_concrete/`) has not started, and no rename, addition or move has landed:
`vec_append`→`vec_push`, `range_count`→`range_length`, `mutvec_len`→`mutvec_length`, `vec_each`,
`vec_flat_map`, `list_is_empty`, `vec_is_empty`, `dict_size`, `dict_get_or`, the `list_*` set
algebra move, `stdlib.vector`, `list.get`/`index_of`/`last`. Done in part: `sum`/`sum_by` exist
per type; `vec_sum*` wait on sum-product D5.

**leetcode-survey §2.** Done: prelude `min`/`max`, `zip`/`zip_with`/`map_adjacent`, list sort
(`Sort List`, behind `import stdlib.sort`), `transpose`, `sum`/`product`. Open: `abs_diff`,
`enumerate`, `scanl`, `vec_at`, non-`String` keys, `dict_update`/`group_by`/`frequencies`,
`Ord Char`, `Char -> Int`, total remainder, fast self-referencing table, `fold1`, right fold,
bisect, `popcount`, heap `push_pop`, `zip_longest`, `common_prefix`, FIFO queue.

**Stale BACKLOG entries, corrected with this review.** "14 stdlib modules have no section" — the
gate lists 12; `chan` and `log` have sections now. "Prelude O(n²) audit" listed `vec_map`/
`filter`/`filter_map`/`reverse`/`slice`; each is one pass now.

The untracked findings below are filed in `BACKLOG.md`, mostly under **Stdlib API consistency**.

## 3. Naming

- **Prefix repeats the module:** `string.string_lines`, `json.json_get_int`, `rng.rng_next`,
  `process.proc_run`, `chan.chan_send`, `task.task_spawn`, `http_client.http_get`. Same modules
  also use bare names (`json.parse`, `task.detach`).
- **Two names for one function:** `json.parse`/`json_parse`; `string.words`/`split_words`;
  `bytes.length`/`bytes_length` (and `get`, `slice`); `string.byte_length`/`str_byte_len`;
  `terminal.write`/`term_write`; `result_pipe*` aliasing `result_and_then`/`map`/`map_error`.
- **`args` vs `argv`** differ by one letter and neither points to the other.
- **Membership is two verbs:** `range_contains`, `string.contains` vs `member`, `list_member`,
  `set_member`, `dict_member`. **Defaults are two suffixes:** `vec_get_or`, `mutmatrix_at_or` vs
  `maybe_with_default`, `result_with_default`.
- **`list_dedup` is Haskell `nub`** (removes every repeat, O(n²)), not Rust `dedup`.
- **`stdlib.collections`** holds one function (`vec_singleton`). Tracked.
- **`bigint.ParseError`** is generically named beside `HexError`, `JsonError`, `RegexError`.
- **`stdlib.http`** has `http_response(status, body) -> String` (a server reply) next to the
  client `HttpResponse` type, and clashes with `http_server.response`.

## 4. Argument order

- Guidelines §6 says `stdlib.string`/`bytes` are receiver-first throughout. False:
  `string.replace_all(from, to, s)` and `join(sep, xs)` are data-last beside `split(raw, sep)`.
- Mixed inside one module: `log` (`with_field(k, v, lg)` vs `info(lg, msg)`), `stdlib.mutable`
  (access receiver-first, `mutvec_each`/`fold`/`sort_by` data-last,
  `mutmatrix_row_zip_fold(step, init, m, r, v)` neither).
- Same name, opposite order: `string.take_last(raw, n)` vs `list.take_last(n, xs)`.
- Prelude string globals are receiver-first (`str_starts_with(s, prefix)`), against §6's rule for
  unqualified names.

## 5. Error model

- **No shared IO error type.** `fs.read_text` returns `Result String _`; the rest of `fs` returns
  `FsError`. `env.get`, `argv.get`, `term_read_line` return `Result Utf8Error (Maybe String)`
  (three match arms per call). Each net/process module has its own ADT.
- **Message helpers are uneven:** `fs_error_message`, `proc_error_message`, `utf8_error_message`,
  `json_error_message`, `scram.error_message`; `HttpError`, `RegexError`, `TemplateError` and the
  crypto errors have nothing (`examples/http_get_cli.sprout` writes its own).
- **Maybe vs Result mixed for parse:** `uuid.parse`, `parse_int` → `Maybe`; `hex.decode`,
  `bigint.from_string` → `Result`.
- **Sentinels:** `str_find` -1, `str_compare` Int, `bigint.cmp` -1/0/1 (no `Ord BigInt`),
  `lookup.b62_digit_value` 0, `rng_below` 0 for n≤0.
- **Wrong error kind:** `url.percent_decode` reports `%zz` as `Utf8DecodeError`; `http_client`
  reports a bad header name as `HttpDecode`.
- **No locations (guidelines §5):** `JsonDecode("invalid JSON")`, `TemplateParseError String`,
  `RegexInvalidPattern String`; `FsError` buries the path in a `String`.
- **Silent defaults:** `args.arg_int` gives the default for `--port=abc` (tracked);
  `fs.exists`/`is_dir`/`is_file` give `false` on any error (documented).
- **`int.sprout`'s Rule 1** says out-of-domain input gives `Maybe`, but `pow`/`abs`/`lcm` trap on
  overflow. That is the language's overflow policy (`int-overflow-policy-decision.md`); only the
  module header wording is off.

## 6. Friendliness traps

- `IntRange` is not `Foldable`: `any(f, range_up(1, 5))` fails with a type mismatch, `Int vs IntRange`.
- `rng_below` never returns ≥ 32768 (tracked). No shuffle, choice or random `Double`.
- `--name world` parses as flag `name=""` plus positional `world`. No short flags, no `--help`.
- A failing test suite exits 0; only the runner's grep sees `SUITE FAILED` (tracked).
- `task_sleep` lives in `task`, not `time`. Time units are bare `Int` (ms here, µs there) where
  guidelines §7 recommends `wrap`.
- `process.proc_run` returns `Ok` on non-zero exit; you must call `proc_ok`.
- `term_read_line` blocks the OS thread, so every green task stalls.
- Regex recompiles the pattern per call; no find-all, no captures (tracked).
- JSON: no `Double`/`List`/`Maybe` encoders, arrays walked one step at a time,
  `object_from_dict` emits keys reversed.
- Costs: `vec_slice` is O(start + count); `dict_values`/`dict_entries` O(n log n) vs `dict_keys`
  O(n); `string.char_at` O(i) (tracked).
- Sorting needs `import stdlib.sort`; `minimum`/`maximum` are in the prelude.
- Stale comments: `fs`, `env`, `time`, `terminal` say `export` on an `extern fn` is inert; the spec
  says the opposite.

## 7. Missing "usual stuff"

Each absence was grepped across `stdlib/`. (T) = tracked.

| Area | Missing |
|---|---|
| Collections | `Dict`/`Set` with non-`String` keys (T), `dict_update`, `group_by`, `frequencies` (T), set intersection, `Eq Set`, deque/FIFO queue, `chunks`/`windows`, `unzip`, `intersperse`, `scanl` (T), `enumerate` (T), `fold1`, right fold, binary search, `vec_each`, `vec_at` (T), `Monoid (Vec a)`, `MutVec`↔`Vec`/`List`, `LinVec.to_list`, `LinHeap.is_empty` |
| Text | `to_upper_ascii`, pad left/right, `rfind`, `parse_int` with radix, format `Double` to N places, Int to hex string, percent-encode, Unicode case mapping, `Ord Char` (T), `Char -> Int` (T) |
| Math | total remainder (T), `isqrt`, `abs_diff`, `popcount`, exported `is_finite`/`inf` (T), Double `min`/`max`/`sign` (T), `BigInt` `pow`/`gcd`/`Ord` |
| Encoding/crypto | base32, sha1/sha512, hkdf, exported pbkdf2 (private in `scram`), CSV |
| Files/OS | append, copy, directory walk, glob, streaming/line fold (T), temp file (T), cwd/chdir, signals, `exit(n)`, stderr write without newline, child cwd/env, spawn/kill |
| Time | dates, time zones, parsing, `Duration`; only UTC `format_iso8601`, which lives in `log` (T) |
| HTTP client | TLS on Linux, redirects, error body at ≥ 400, binary request body, response-header accessor, idle timeout (T) |
| Concurrency | `chan_select` send cases and default |
| Test | `check_ne`, `check_ok`, property tests, filter, source locations (T) |

## 8. Docs coverage

- Doc-comment-less exports (line above is not `#`): `terminal` 21, `string` 20, `json` 19,
  `bigint` 16, `math.int` 14, `math` 13, `http_server` 13, `scram` 12, `fs` 11, `log` 10, and ~22
  prelude ones (`vec_set`'s out-of-range no-op is undocumented).
- No module header: `bytes`, `regex`, `json`, `uuid`, `scram`, `crypto`.
- `vec_singleton`'s comment says O(n); it copies an empty vector.
- `test.check_approx2` names "the system-view plane" — app code in the stdlib.
