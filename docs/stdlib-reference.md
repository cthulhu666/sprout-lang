# Sprout Standard Library Reference

The surface of each `stdlib.*` module, and of the Sprout code in the prelude, one section per
module. The host builtins these modules wrap — every `extern fn` — are in
[builtins-reference.md](./builtins-reference.md); language semantics are in
[spec-v0.md](./spec-v0.md).

`just stdlib-reference` checks that every top-level `stdlib/*.sprout` module has a section here.
Modules not yet documented are listed in `scripts/stdlib_reference_gate.sh`.

## Prelude

Standard library (Sprout source in `stdlib/prelude.sprout`):

- `Maybe a` (`Just`, `Nothing`)
- `is_just(m)` / `is_nothing(m)` and `is_ok(r)` / `is_err(r)` — which constructor a `Maybe` or
  `Result` holds; O(1), no `Eq` needed. To use the payload too, `match` instead
- `map(fn, list) -> List`
- `fold(fn, init, list) -> value`
- `filter(predicate, xs) -> c a` (`where Filterable c` — `List`, `Vec` or `Dict`, container preserved; a `Dict` is tested on values, keys kept)
- `filter_map(f, xs) -> c b` (`where Filterable c` — drop and transform in one pass)
- `partition(predicate, xs) -> (c a, c a)` (`where Filterable c` — matches, then non-matches)
- `any(predicate, xs) -> Bool` / `all(predicate, xs) -> Bool` (`where Foldable c`)
- `find(predicate, xs) -> Maybe a` / `find_map(f, xs) -> Maybe b` (`where Foldable c`)
- `find_index(predicate, xs) -> Maybe Int` (`where Foldable c`) returns the zero-based index of
  the first element satisfying the predicate in fold order, or `Nothing` on a miss. It makes
  O(k) predicate calls for k elements visited and carries a single integer accumulator.
  For example, `find_index(\n -> n > 3, [1, 4, 5])` returns `Just(1)`.
- `index_of(needle, xs) -> Maybe Int` (`where Foldable c, Eq a`) returns the first zero-based
  index in fold order, or `Nothing` if absent. For `List` and `Vec`, it visits only the
  elements through the match. The cost is O(k) equality comparisons for k elements visited,
  O(n) on a miss, with a single integer accumulator.
- `count(predicate, xs) -> Int` (`where Foldable c`)
- `member(x, xs) -> Bool` (`where Foldable c, Eq a`)
- `zip_with(g, xs, ys) -> f c` / `zip(xs, ys) -> f (a, b)` (`where Zip f` — `List` or `Vec`,
  both inputs the same container; as long as the shorter)
- `min(x, y)` / `max(x, y)` (`where Ord a`; on a tie `min` returns `x`, `max` returns `y`)
- `identity(x: a) -> a` (`where linear a`) — `x` unchanged; `filter_map(identity, xs)` drops
  the `Nothing`s, `traverse(identity, xs)` is `sequence(xs)`
- `list_filter(predicate, list) -> List`, `list_filter_map`, `list_partition`
- `Char` has `Eq` and `Ord` instances. `compare` orders characters by Unicode codepoint,
  so `min`, `max`, `sort` (`stdlib.sort`), `Dict` keys and `Set` elements support `Char`.
- `char_to_string(c: Char) -> String` — a runtime extern, not Sprout source; traps on NUL
  (codepoint 0): a String holds no NUL
- `codepoint_to_string(codepoint: Int) -> String` — the UTF-8 encoding of one codepoint; traps
  outside the Unicode scalar range and on 0
- `string_fold(step, init, s: String) -> b` — O(bytes) left fold over the Unicode scalar values
  of `s` as `Char`s, in text order, in one byte walk. `step` may perform effects and `init` may be
  linear, as in `list_fold`. A comprehension over a `String` calls it
- `Vec a` plus foundational helpers:
  - `vec_empty()`
  - `vec_singleton(value)`
  - `vec_prepend(value, vec)`
  - `vec_append(value, vec)`
  - `vec_length(vec)`
  - `vec_get(index, vec) -> Maybe a`
  - `vec_get_or(index, fallback, vec)`
  - `vec_set(index, value, vec)`
  - `vec_map(f, vec)`
  - `vec_fold(f, init, vec)` (`f` may perform effects; `init` may be linear)
  - `vec_filter(pred, vec)`
  - `vec_filter_map(f, vec)`
  - `vec_any(pred, vec)`
  - `vec_all(pred, vec)`
  - `vec_count(pred, vec)`
  - `vec_slice(start, count, vec)`
  - `vec_reverse(vec)`
  - `vec_sum(vec)`
  - `vec_sum_by(f, vec)`
- `Dict k v` (any `Ord` key) plus foundational helpers:
  - `dict_empty()`
  - `dict_get(key, dict) -> Maybe v` (`where Ord k`, as `dict_member`, `dict_set`, `dict_remove`)
  - `dict_member(key, dict) -> Bool`
  - `dict_set(key, value, dict)`
  - `dict_remove(key, dict)`
  - `dict_keys(dict) -> Vec k`, ascending by `compare`
  - `dict_values(dict) -> Vec v`
  - `dict_entries(dict) -> Vec (k, v)`
  - `dict_entries_with_prefix(prefix, dict) -> Vec (String, v)` — on a `Dict String v`: the entries
    whose key starts with `prefix`, in key order; O(log n + k) for k matches
  - `dict_from_list(pairs)` — O(n log n); the first key and the last value of a repeated key
  - `dict_size(dict) -> Int`, `dict_is_empty(dict) -> Bool` — O(1)
  - `dict_get_or(key, fallback, dict) -> v` — O(log n)
  - `dict_update(key, f, dict)` where `f: Maybe v -> Maybe v` — O(log n); `f` sees the bound value
    or `Nothing`, and `Just` binds the key while `Nothing` removes it or leaves it unbound; a bound
    key keeps its stored key
  - `dict_fold(step, init, dict) -> b` — O(n); `step(acc, key, value)` in ascending key order
  - `dict_union(left, right)`, `dict_diff(left, right)`, `dict_intersection(left, right)` —
    O(m log(n/m + 1)) for m ≤ n. A shared key keeps `left`'s key and takes `right`'s value in
    `union` (the same as `left ++ right`) and `intersection`; `diff` keeps the entries of `left`
    whose key `right` lacks (`right`'s values may have another type), minuend first as `set_diff`:
    `d |> dict_diff(e)` is `e` minus `d`
  - ordered queries, O(log n) unless noted: `dict_min_entry(dict)`, `dict_max_entry(dict)` →
    `Maybe (k, v)`; `dict_lookup_ge(key, dict)` and `dict_lookup_le(key, dict)` → the entry with
    the least key at or above, or the greatest key at or below, `key`; `dict_range(lo, hi, dict) ->
    Vec (k, v)`, both ends inclusive, empty when `lo` is above `hi`, O(log n + k)
  - dict literals: `{foo: 1, "bar": 2}`, `{}`
  - `Dict k` has `Functor` and `Filterable`; `Dict k v` has `Eq`, `ToString`, `Semigroup` and
    `Monoid` (`++` is `dict_union`: the right dict wins). No `Foldable`: `dict_fold` folds the
    entries, `fold` would have to pick values or keys
- `Set a` (any `Ord` element): `set_empty`, `set_insert`, `set_member`, `set_remove`,
  `set_to_list`, `set_size`, `set_is_empty`, `set_union`, `set_diff`, `set_intersection`,
  `set_min`, `set_max` (`Maybe a`), `set_from_list`; instances `Eq`, `ToString`, `Semigroup` and
  `Monoid` (`++` is `set_union`). Costs are the `Dict` twin's. `Dict` and `Set` are one
  weight-balanced tree (`delta = 3`, `ratio = 2`), exported without its constructors
- `ToString t`, `Ord t`, `Semigroup t`, `Monoid t`, `Functor f`, `Filterable f` and `Foldable f`
- `to_string(x)` is the `ToString` operation
- `map(f, xs)` is the default `Functor` operation
- `fold(step, init, xs)` is the default `Foldable` operation
- `fmap(f, xs)` remains available as an alias for the underlying `Functor` method
- `foldable_to_vec(xs: f a) -> Vec a` where `Foldable f`
- prelude instances are currently provided for `String`, `List a`, `Vec a`, and `Dict k v` (`Dict k` has `Functor` and `Filterable`; `Dict k v` has `Eq`, `ToString`, `Monoid` and `Semigroup`, not `Foldable`)
- `left ++ right` works in the default REPL for strings and lists
- `Result e a` with helpers:
  - `after(effect, value)` sequences `effect` and returns `value` as a small
    compatibility convenience for single-step `IO`
  - `do` blocks for `Maybe`/`Result`, `IO`, and mixed `IO` plus inner `Maybe`/`Result` sequencing, for example:
    `do ... x <- mx ... y <- my ... Just((x, y))`
    The intended current model is intentionally narrow: mixed `IO` blocks use
    `<-` to unwrap an inner `Maybe`/`Result` and short-circuit on failure; code
    that needs the whole container should use explicit `match`. This is the
    preferred story for multi-step `IO` and mixed failure-aware flows.
    See `examples/do_notation_demo.sprout` for `Maybe`/`Result` and
    `examples/io_do_demo.sprout` / `examples/io_result_do_demo.sprout` for
    helper-level mixed `IO` plus `Maybe` / `Result` flows handled by a
    `Unit !{IO}` `main`.
  - forward pipe operator: `value |> f` rewrites to `f(value)`, and
    `value |> g(a, b)` rewrites to `g(a, b, value)`
  - function composition operators:
    `f >> g` rewrites to `\x -> g(f(x))`
    `f << g` rewrites to `\x -> f(g(x))`
  - `pipe_apply(f, value)` — `f(value)`; the `|>` operator does not go through it
  - `result_map(f, r)`
  - `result_map_error(f, r)`
  - `result_and_then(f, r)`
  - `result_with_default(fallback, r)`
  - `result_from_maybe(err, m)` turns `Nothing` into `Err(err)`
  - `guard(condition, err)` is `Ok(())` or `Err(err)`, for a check inside `do`
  - `result_pipe(f, r)` aliases `result_and_then` in pipeline style
  - `result_pipe_ok(f, r)` aliases `result_map` in pipeline style
  - `result_pipe_error(f, r)` aliases `result_map_error` in pipeline style
  - `when_ok(f, r)` runs `f` for `Ok` and preserves `r`
  - `when_error(f, r)` runs `f` for `Err` and preserves `r`
- `maybe_with_default(fallback, m) -> a` and `maybe_or_else(fallback, primary) -> Maybe a` (left-biased
  fallback; `fallback` is evaluated eagerly), mirroring the `result_*` family
- Printing and raw I/O: `print(value) -> Unit !{IO}` (`where linear a, ToString a`) is Sprout:
  `print_str(to_string(value))`. The externs are `print_str(s: String) -> Unit !{IO}` (stdout, with
  a newline) and `eprint(val: String) -> Unit !{IO}` (stderr). `panic(msg: String) -> a` aborts and
  is pure. `argv_get_bytes(idx: Int) -> Maybe Bytes !{IO}` and `argv_all_bytes() -> List Bytes !{IO}`
  are the unchecked arguments (`stdlib.argv` has the String forms)
- Numbers and text: `parse_int(s: String) -> Maybe Int` (total: an out-of-range digit run is
  `Nothing`); `parse_double(s: String) -> Maybe Double` (optional `-`, integer part, optional
  fraction and `e`/`E` exponent; `Nothing` on malformed input); `int_to_string(n: Int) -> String`;
  `double_to_string(x: Double) -> String`; `char_from_codepoint(cp: Int) -> Char`;
  `to_double(n: Int) -> Double` (a compiler intrinsic, `sitofp`); `negate(x: Int) -> Int`;
  `safe_div(a: Int, b: Int) -> Result DivByZero Int` (`Err DivByZero` for a zero divisor and for
  `Int` minimum divided by `-1`, where `/` panics)
- `Ref a`: `ref_new(val: a) -> Ref a !{IO}`, `ref_read(r: Ref a) -> a !{IO}`,
  `ref_write(r: Ref a, val: a) -> Unit !{IO}`
- Integer ranges, inclusive at both ends. `a..b` is `range_up(a, b)`. `IntRange` is the ordinary type
  `IntRange Int Int Int`; read it through the accessors, not the fields.
  - `range_up(lo, hi) -> IntRange`, `range_down(hi, lo) -> IntRange` — empty when the end lies past
    the start in the direction of travel
  - `range_start(r)`, `range_end(r)`, `range_step(r)` — `range_step` is `1` or `-1`
  - `range_is_empty(r) -> Bool`, `range_contains(r, target) -> Bool` — O(1)
  - `range_count(r) -> Int` — panics when the count does not fit an `Int`
  - `range_to_list(r) -> List Int`, `range_to_vec(r) -> Vec Int` — O(n)
  - `range_fold(step, init, r)` and `range_each(f, r)` — `step` and `f` may perform effects; an empty
    range returns `init` or does nothing
- `List` helpers, beside `list_filter`: `list_map(f, xs)`, `list_fold(step, init, xs)` (effects
  allowed in `step`), `list_fold_while(step, cond, init, xs)` (stops once `cond` fails on the
  accumulator; pure), `list_each(f, xs)`, `list_append(left, right)` (`left ++ right`, O(|left|)),
  `list_flat_map(f, xs)`, `list_reverse(xs)`, `list_length(xs)` (O(n)), `list_member(x, xs)`,
  `list_add_unique(x, xs)` (appends `x` when absent), `list_union(xs, ys)`, `list_diff(xs, ys)`
  (`xs` minus `ys`), `list_dedup(xs)` (O(n²)); the last five want `Eq`
- `ListBuilder a`: `list_builder_empty`, `list_builder_add(item, b)` (O(1); `item` becomes the last
  element), `list_builder_extend(items, b)`, `list_builder_build(b) -> List a`. A builder is an
  ordinary value, so building does not consume it
- `Vec` and `List`: `vec_from_list(xs)`, `vec_to_list(vec)`, `vec_partition(pred, vec)`,
  `vec_fold_while(step, cond, init, vec)`. The `Vector` externs behind `Vec`
  (`vector_empty`, `vector_length`, `vector_get`, `vector_set`, `vector_append`, `vector_concat`,
  `vector_from_list`) are listed in [builtins-reference.md](./builtins-reference.md); use `Vec`
- Generic over `Foldable`: `fold_while(step, cond, init, xs)` (stops walking once `cond` fails; with no
  such accumulator it is `fold`), `fold_indexed(f, init, xs)` (`f(acc, index, element)`, from 0),
  `min_by(f, xs)` / `max_by(f, xs) -> Maybe a` (`f` runs once per element; a tie keeps the first for
  `min_by` and the last for `max_by`), `minimum(xs)` / `maximum(xs) -> Maybe a`, `mconcat(xs) -> a`
  (`where Monoid a`; for a `List String`, one String allocation plus an O(n) copy of the elements into a list), `concat_map(f, xs)` (`map` then `mconcat`)
- Classes: `Eq`, `ToString`, `Ord`, `Enum` (`ordinal(v) -> Int`, `from_ordinal(n) -> Maybe a`),
  `Semigroup`, `Monoid`, `Functor`, `Foldable`, `Filterable`, `Zip`, `Applicative` (`pure`, `map2`),
  `Monad` (`flat_map`), `Traversable` (`traverse_values`) and `Propagate` (`branch`, behind `try`).
  Free functions: `and_then(f, xs)` (monadic bind), `traverse(g, xs)`, `sequence(xs)`,
  `map3`, `map4`, `map5` (lift a function over an `Applicative`)
- `ControlFlow r a` — `Continue a | Break r`; derives `Eq`, `ToString`
- `ord_lt(x, y)`, `ord_lte`, `ord_gt`, `ord_gte` — `compare`-based, in `<`'s operand order (`x |> ord_lt(y)`
  is `y < x`)
- `rcompose(f, g)` and `lcompose(f, g)` are what `f >> g` and `f << g` desugar to
- `TemplatePart` (`TemplateLit`, `TemplateInterp`), `StringTemplate` and
  `template_to_string`, `template_parts_to_strings` — the runtime form of a template literal
  typed as `StringTemplate`

The current `after(effect, value)` helper in `stdlib/prelude.sprout` is a
small compatibility convenience for single-step `IO` sequencing. It is still
supported, but `do` is the preferred surface for multi-step sequencing and
mixed `IO` plus `Maybe`/`Result` flows.

Example usage (as in `examples/result_demo.sprout`):

```sprout
module examples.result_demo
import stdlib.argv as argv

fn require_large(x: Int) -> Result String Int =
  if x > 10 then Ok(x) else Err("too-small")

fn compute(x: Int) -> Result String Int =
  do
    large <- require_large(x)
    Ok((large * 2) + 1)

fn main() -> Unit !{IO} =
  match argv.get(0) with
  | Ok (Just raw) -> report(raw)
  | _ -> print("usage: ... <int>")

fn report(raw: String) -> Unit !{IO} =
  let Just n = parse_int(raw) else print("not a number: " ++ raw)
  in
    match compute(n) with
    | Ok value -> print(value)
    | Err err -> print(err)
```

Runnable demo (compile to native then pass args directly):
- `mise exec -- just compile-native examples/result_demo.sprout /tmp/result_demo && /tmp/result_demo 21`
- `mise exec -- just compile-native examples/result_demo.sprout /tmp/result_demo && /tmp/result_demo 3`

## stdlib.argv

Process arguments as Strings (in `stdlib/argv.sprout`). Index 0 is the first argument after the
program name. An argument is whatever bytes the OS passed, so these answer `Err` for one that is not
valid UTF-8; the raw form `argv_all_bytes() -> List Bytes !{IO}` (prelude) never fails.

- `get(index: Int) -> Result Utf8Error (Maybe String) !{IO}` — `Ok(Nothing)` is an index past the
  last argument, `Err` an argument that is not valid UTF-8
- `all() -> Result Utf8Error (List String) !{IO}` — `Err` if any argument is invalid

## stdlib.bytes

Bytes helpers (in `stdlib/bytes.sprout`). The module's externs (`bytes_length`, `bytes_get`,
`bytes_slice`, `bytes_from_utf8`, ...) are private to it; use the functions below:

- uses foundational prelude `Maybe` and `Result`
- `Builder` opaque type for efficient packet construction
- `instance Eq Bytes` — structural `==`; O(1) on a length mismatch, else O(|left|) and
  allocation-free. Early-exits on the first differing byte, so it is not constant-time — for
  anything key-derived use `stdlib.crypto.const_time_eq`. It is declared here, not in the
  prelude, so a program gets it only with `stdlib.bytes` in its import graph
- `empty() -> Bytes`
- `singleton(value) -> Bytes`
- `length(value) -> Int`
- `get(index, value) -> Maybe Int`
- `slice(start, count, value) -> Bytes`
- `append(left, right) -> Bytes`
- `u16_be(value) -> Bytes`
- `u32_be(value) -> Bytes`
- `take(count, value) -> Bytes`
- `drop(count, value) -> Bytes`
- `slice_between(start, stop, value) -> Bytes`
- `take_last(count, value) -> Bytes`
- `drop_last(count, value) -> Bytes`
- `find(needle, haystack) -> Maybe Int`
- `find_from(needle, start, haystack) -> Maybe Int`
- `get_or(index, fallback, value) -> Int`
- `read_u16_be(value) -> Maybe Int`
- `read_u32_be(value) -> Maybe Int`
- `find_byte_from(hit, start, value) -> Maybe Int` — the byte offset of the first byte at or
  after `start` that `hit: Int -> Bool` accepts. A negative `start` scans from 0; a `start` past
  the end finds nothing. O(|value| - start)
- `all_bytes(hit, value) -> Bool` — true when `hit` accepts every byte; the empty input passes.
  O(|value|), stops at the first rejected byte
- `from_string(raw) -> Bytes`
- `to_string(value) -> Result Utf8Error String`
- `utf8_error_message(err: Utf8Error) -> String` — the decode failure's reason, as text
- `to_string_maybe(value: Maybe Bytes) -> Result Utf8Error (Maybe String)` — `to_string` for a value
  that may be absent: `Nothing` is `Ok(Nothing)`, never an error
- `c_string(raw) -> Bytes`
- `read_c_string(value) -> Result Utf8Error String`
- builder helpers:
  - `builder_empty() -> Builder`
  - `builder_bytes(value: Bytes) -> Builder`
  - `builder_byte(value: Int) -> Builder`
  - `builder_u16_be(value: Int) -> Builder`
  - `builder_u32_be(value: Int) -> Builder`
  - `builder_append(left: Builder, right: Builder) -> Builder`
  - `builder_concat(parts: List Builder) -> Builder` — joins many in order, O(k log k); use it
    instead of folding `builder_append`, which is O(k²)
  - `builder_build(value: Builder) -> Bytes`

## stdlib.chan

Channels between green tasks, tied to a `Scope` (in `stdlib/chan.sprout`):

- `chan_new(scope, capacity) -> Result ChanError (Chan a) !{IO}` — a channel that buffers at most `capacity` values (`0` is a rendezvous channel). The capacity is a bound, not an allocation: the buffer starts small and grows on demand up to it. A negative capacity is `Err (ChanNegativeCapacity n)`. Unwrap it by matching the call, `let Ok ch = chan_new(..) else Err e -> ..`, or `ch <- try chan_new(..)`; a plain `r <- chan_new(..)` unwraps the `Result` itself
- `chan_error_message(e: ChanError) -> String`
- `chan_send(ch, value)`, `chan_recv(ch) -> Recv a` (`Got v | Closed`), `chan_close(ch)`, `chan_select(chans) -> (Int, Recv a)`

## stdlib.collections

Collections module (in `stdlib/collections.sprout`):

- exports only `vec_singleton(value: a) -> Vec a`, which forwards to the prelude's
- the collection and typeclass surface (`Vec`, `Dict`, `Functor`, `Foldable`, `map`, `fold`, ...) is
  the prelude's and needs no import; an import list naming those from this module does not resolve
- prefer the unqualified prelude surface

## stdlib.compiler

Experimental compiler helper module (in `stdlib/compiler.sprout`):

- `CompilerSession` with `empty_session()`, `with_import(line, session)`, and
  `with_declaration(line, session)`
- `CompilerReport` as a Sprout-owned snapshot analysis result carrying
  validity, optional primary error text, diagnostics, and symbol inventory
- `session_source(session) -> String`
- snapshot helpers over the existing host analysis bridge:
  `analyze(session)`,
  `check(session)`, `declared_names(session)`, `exported_names(session)`,
  `type_of(session, expr)`, `eval_lines(session, expr)`,
  `symbol_inventory(session)`, `diagnostics(session)`, and
  `instances(session, query)`
- wrapper result types:
  `SymbolInventory`, `ReportEntry` (a diagnostic: message, line, column), `InstanceMatches`, and
  `CompilerReport`

Every analysis function below is `!{IO}`, except the pure accessors named as such. Each snapshot
helper has an `_in_source` twin that takes the module source in place of a `CompilerSession`:
`check_source(module_source)`, `declared_names_in_source`, `exported_names_in_source`,
`type_of_in_source(module_source, expr)`, `eval_lines_in_source(module_source, expr)`,
`instances_in_source(module_source, query)`, `symbol_inventory_in_source`,
`diagnostics_in_source`, plus `symbol_locations_in_source(module_source) -> Result String (Vec
(String, String, Int, Int))`. Results are `Result String _`, except `analyze` (a `CompilerReport`), `diagnostics`,
`diagnostics_in_source` and `diagnostics_in_session` (each a `Vec ReportEntry !{IO}`), and
`complete` / `complete_in_state` (a `(String, Vec String)` tuple).

- pure accessors: `session_imports(session) -> Vec String`, `session_declarations(session)`,
  `instance_query_type(m: InstanceMatches) -> String`, `instance_match_names(m) -> Vec String`,
  `report_is_ok(report) -> Bool`, `report_error_message(report) -> Maybe String`,
  `report_diagnostics(report) -> Vec ReportEntry`, `report_symbol_inventory(report) ->
  SymbolInventory`, `diagnostic_message(entry: ReportEntry) -> String`
- `complete(session, line_buffer) -> (String, Vec String) !{IO}` and
  `complete_in_state(line_buffer, imports, declarations)` — tab completion
- `StatefulSession` — a session held by the analysis service, with local mirrors of its imports and
  declarations: `create_session() -> StatefulSession !{IO}`,
  `session_import(session, line)` and `session_declare(session, line)` (each
  `-> Result String StatefulSession !{IO}`; the session changes only when the server accepts the line),
  `session_load(session, path) -> Result String (StatefulSession, String) !{IO}` (opens the file so
  every top-level name in it, private ones included, is usable) and
  `session_reload(session)`, `eval_in_session(session, expr) -> Result String (Vec String) !{IO}`,
  `type_of_in_session(session, expr) -> Result String String !{IO}`,
  `diagnostics_in_session(session) -> Vec ReportEntry !{IO}`, `destroy_session(session) -> Unit !{IO}`,
  and the accessors `stateful_session_imports`, `stateful_session_declarations` and
  `stateful_session_loaded(session) -> Maybe String`

## stdlib.crypto

Crypto helpers (in `stdlib/crypto.sprout`):

- `sha256(value: Bytes) -> Bytes`
- `hmac_sha256(key: Bytes, message: Bytes) -> Bytes`
- `base64_encode(value: Bytes) -> String`
- `base64_decode(raw: String) -> Result Base64Error Bytes`
- `base64url_encode(value: Bytes) -> String` — RFC 4648 §5 alphabet (`-`, `_`), no padding
- `base64url_decode(raw: String) -> Result Base64Error Bytes` — strict: only the url alphabet, padding optional, non-canonical trailing bits refused (one spelling per value)
- `bytes_xor(left: Bytes, right: Bytes) -> Result BytesOpError Bytes`
- `const_time_eq(left: Bytes, right: Bytes) -> Bool` — equality for key-derived values (an
  HMAC tag, a session token, a challenge). Reads every byte whichever way the answer goes, so
  the time taken depends on the length and not on where the values differ. Use it instead of
  `==` wherever a secret is on either side. A length mismatch is `false`, decided before
  anything is compared, so the length is not hidden
- `random_bytes(count: Int) -> Result CryptoError Bytes` (effectful; reads runtime entropy)

## stdlib.env

Environment module (in `stdlib/env.sprout`):

- `get(name: String) -> Result Utf8Error (Maybe String) !{IO}`
- `env_get_bytes(name: String) -> Maybe Bytes !{IO}` — the raw bytes, unchecked

`Ok(Nothing)` means the name is unset. A name set to the **empty string** is
`Ok(Just "")`, not `Ok(Nothing)`, matching POSIX — test the constructor, not emptiness.
`Err` means the value is set but is not valid UTF-8: the outer layer is validity, the inner is
presence.

## stdlib.foreign

Raw foreign memory (in `stdlib/foreign.sprout`): a `Ptr` that says whether Sprout may write through
it, loads and stores at a byte offset, bulk copy and fill, and a `Buffer` of GC-owned mutable
bytes. Nothing checks an offset against a length, and an address lent to a callback can outlive it
(`local` constrains the closure, not the pointer). Every unchecked operation is named `unsafe_`.
Design: [foreign-memory-v0.md](foreign-memory-v0.md).

- `Mut`, `Const` — capability markers. Abstract: no importer builds a value.
- `Ptr m a` — an address, an `Int` at run time. `m` is `Mut` or `Const`; `a` names the pointee
  and is not checked. Abstract. `Buffer` — mutable bytes owned by the GC. Abstract.
- `null_ptr: Ptr Const a`, `ptr_is_null(p)`, `ptr_to_int(p)`, `ptr_from_int(n) -> Ptr Const a`.
  An extern whose return type leaves `m` free grants both capabilities: write `Mut` or `Const`.
- `ptr_add_bytes(n, p) -> Ptr m b`, `cast_ptr(p) -> Ptr m b` — keep `m`.
- `ptr_to_const(p) -> Ptr Const a`; `unsafe_ptr_to_mut(p) -> Ptr Mut a`, the one way to gain a
  capability.
- Loads, `!{IO}`, offset in bytes, any alignment: `unsafe_peek_u8/u16/u32/i8/i16/i32/i64(off, p)
  -> Int`, `unsafe_peek_f32/f64(off, p) -> Double`, `unsafe_peek_ptr(off, p) -> Ptr Const b`.
  `unsafe_peek_i64` also reads a `uint64_t`; 2^63 or more reads negative.
- Stores, `!{IO}`, on a `Ptr Mut`: `unsafe_poke_8/16/32/64(off, v, p)` write the low bits of `v`;
  `unsafe_poke_f32/f64(off, v: Double, p)`; `unsafe_poke_ptr(off, q, p)`.
- `c_callback(f) -> Ptr Const Unit` — the C function pointer of top-level function `f`, to pass where
  C takes a callback ([c-callbacks-v0.md](c-callbacks-v0.md)). A call, not a value; `f` is a name,
  with annotated, monomorphic C-class parameters and result, and an empty or `{IO}` effect (spec §3
  "C callbacks"). A pure caller cannot take the pointer of an `{IO}` `f`. A by-value extern-type
  parameter or result is passed as C passes it on `--target`, which it then needs (spec §3 "C
  callbacks"); a scalar-only callback needs none. Inside a
  callback a parking runtime operation stops the program (spec §3 "C callbacks" lists them, and the
  never-park modes that run); a call from a foreign thread exits 70.
- C value handles, `!{IO}` ([c-handles-v0.md](c-handles-v0.md)): `c_handle_new(v) -> Ptr Const (CHandle a)`
  keeps `v` alive until freed and gives the pointer to pass as C userdata (`cast_ptr` to the binding's
  pointer type); `c_handle_get(p) -> Result CHandleError a` reads it back inside a callback;
  `c_handle_free(p) -> Result CHandleError Unit` frees it, in the callback too; `c_handle_live() -> Int`
  counts the live ones. `CHandleError` is `Stale` (freed, forged or another kind's number) or
  `WrongType` (a live handle of another type). `a` is ground and not linear at each call of the first
  three, which are calls, not values (spec §3 "C value handles"). `type CHandle a` is the phantom
  marker in `Ptr Const (CHandle a)`.
- C listeners, `!{IO}` ([c-listeners-v0.md](c-listeners-v0.md)): `c_listener(f, capacity) -> Result
  CListenerError CListener` opens a queue of calls to top-level function `f` that C may post to from
  any thread, through `c_listener_fn(l) -> Ptr Const Unit`. `f` is held to `c_callback`'s rules, its
  result is `Unit` and no parameter is a struct (spec §3 "C listeners"); a call, not a value. The
  program runs the queued calls on its own task: `c_listener_poll(l) -> Int` without parking,
  `c_listener_wait(l, ms) -> CWait` parking until a call, a stop or `ms` (`WaitRan n`, `WaitTimedOut`,
  `WaitStopped`; a parking entry, so it traps inside a callback). `c_listener_stopper(l)` and
  `c_listener_stop(token)` end a drain from another task; `c_listener_close(l) -> CListenerClosed`
  consumes the listener and returns the dropped, refused and late counts, which
  `c_listener_refused(l)`, `c_listener_late(l)` and the process-wide `c_listener_unheard()` read while
  open. `CListenerError` is `ListenerBusy` (the function already has an open listener),
  `ListenerCapacity n` or `ListenerResources`. `CListener` is linear.
- C closure slots, `!{IO}` ([c-closures-v0.md](c-closures-v0.md)): `let s: CClosureSlot (A -> B -> R !{IO}) =
  c_closure_slot()` declares a C function pointer, at the top level only, that runs a Sprout closure (a
  `c_callback` signature, structs by value included, arrows `!{IO}` or pure). `c_closure_set(s, f) ->
  Result CClosureError Unit` stores `f` in an empty slot (`Err SlotBusy` otherwise);
  `c_closure_replace(s, f) -> Maybe t` stores it and returns the displaced closure; `c_closure_clear(s)`
  empties the slot; `c_closure_held(s) -> Bool`; `c_closure_fn(s) -> Ptr Const Unit` is the pointer to hand
  to C. The three intrinsics are calls, not values. C calling an empty slot stops the program, and an
  install checks that `f` takes as many arguments per call as the signature has (spec §3 "C closures").
- `unsafe_copy(n, src, dst: Ptr Mut b)` — the ranges may overlap. `unsafe_fill(n, byte, p)` — the low
  8 bits of `byte`. Both do nothing for `n <= 0`.
- `buffer_alloc(n) -> Buffer !{IO}` — `n` zeroed bytes; a negative `n` counts as 0.
- `buffer_length(b) -> Int`; `buffer_from_bytes(x) -> Buffer !{IO}` and `buffer_to_bytes(b) ->
  Bytes !{IO}` copy.
- `unsafe_with_ptr(f, b)` and `unsafe_with_bytes_ptr(f, x)` call `f` with the address of `b`'s or
  `x`'s data (a `Ptr Mut` and a `Ptr Const`) and keep the owner alive until `f` returns. An empty
  owner lends a read-only non-null sentinel.
- `unsafe_bytes_create(n, f) -> Bytes !{IO}` — fills `n` fresh zeroed bytes through `f` and returns
  them with no copy.
- C scalar types for an `extern fn` parameter or result (spec §3; design:
  [extern-c-abi-v0.md](extern-c-abi-v0.md)): `F32` is a C `float`, `I8`, `I16`, `I32`, `U8`, `U16`,
  `U32` are the fixed-width C integers. Abstract: no importer builds a value, and each holds its range.
  Every other extern type is an `i64`, except `Double` (a C `double`) and a `Unit` result (`void`).
- `i8/i16/i32/u8/u16/u32(n: Int)` — the integer type, or a panic naming the function, the value and
  the range (`u8: 300 is outside 0..255`). `i8_wrapping`, … `u32_wrapping(n)` keep the low bits, two's
  complement; the signed ones sign-extend from the top bit, so `i8_wrapping(255)` holds -1.
  `i8_to_int`, … `u32_to_int(x) -> Int`. All pure.
- `f32(x: Double) -> F32` stores `x` as given; the call to C rounds it to the nearest `float`.
  `f32_to_double(x) -> Double`.

## stdlib.fs

Filesystem module (in `stdlib/fs.sprout`):

- `read_text(path: String) -> Result String String !{IO}`
- `write_text(path: String, content: String) -> Result String Unit !{IO}`

Named `*_text` rather than `*_file` because that is the actual contract:
`read_text` decodes the whole file as UTF-8 and reports a file that is not text
as `Err`, so this pair cannot read a binary file. Both are written in Sprout over
`read_bytes` / `write_bytes`. `Err` carries a human-readable message,
`"<path>: <reason>"` (the reason is `strerror(errno)`, `out of memory` or a UTF-8
decode reason), except for an empty path, whose `Err` is `"empty path"`. It must
not be pattern-matched on. No path is special: `"-"` names a file called
`-`; to read stdin use `terminal.read_stdin_text`.

Reads and writes accept **regular files only**. A FIFO, device or socket is
checked with `stat` before it is opened, so it is never opened, and gives
`FsIoError "<path>: not a regular file"` from `read_bytes` / `write_bytes` (the
text pair's `Err` is the String `"<path>: not a regular file"`), since opening or
reading one could block or never end. Stdin is `terminal.read_stdin_bytes` /
`read_stdin_text`.

The rest of the module is the **classified** surface, whose error is a matchable
`FsError` rather than a String. Both halves coexist; the pair above is not
deprecated.

- `list_dir(dir) -> Result FsError (List String) !{IO}` — entry names, excluding
  `.` and `..`. **Order is unspecified** (the filesystem's, not sorted). An entry name that is
  not valid UTF-8 makes the whole call `Err (FsIoError "<dir>: entry name is not valid UTF-8")`;
  no entry is skipped and no partial list is returned. `read_dir` and `remove_dir_all` list
  through the same call, so they return the same `Err`; such a file cannot be listed or removed
  through this module.
- `stat(p) -> Result FsError Entry !{IO}` — **follows** a final symlink, like
  Rust's `fs::metadata` and Go's `os.Stat`.
- `symlink_stat(p) -> Result FsError Entry !{IO}` — does **not** follow, like
  `fs::symlink_metadata` / `os.Lstat`. Only this and `read_dir` ever report
  `SymlinkEntry`.
- `read_bytes(p) -> Result FsError Bytes !{IO}` / `write_bytes(p, bytes)` — no
  UTF-8 validation in either direction. The reader for a file that is not text,
  and the only way to put an arbitrary byte sequence into one.
- `make_temp_dir(prefix) -> Result FsError String !{IO}` — makes a new empty directory under
  `TMPDIR` (or `/tmp`) named `prefix` plus 12 random bytes in base64url, and returns its path.
  The mode is at most 0700 (owner only). A name clash retries with a fresh name, up to 8 times.
  `prefix` must not contain `/` (`FsInvalidPath`). The caller removes the directory with
  `remove_dir_all`.
- `make_dir(p)` / `make_dir_all(p)` / `make_private_dir_all(p)` / `remove(p)` /
  `remove_dir_all(p)` / `rename(from, to)` — all `-> Result FsError Unit !{IO}`. `make_dir_all`
  succeeds when the tree already exists. `make_private_dir_all` is `make_dir_all` with each level
  it creates at mode at most 0700 (owner only); a level that already exists keeps its mode.
  `remove` on a non-empty directory is
  `FsDirectoryNotEmpty`, and `remove_dir_all` is what recurses.
- `read_dir(dir) -> Result FsError (List (String, Entry)) !{IO}` — names paired
  with metadata, using `symlink_stat`. An entry that disappears between the
  listing and its stat is skipped; every other error propagates.
- `exists(p)` / `is_dir(p)` / `is_file(p)` `-> Bool !{IO}` — convenience over
  `stat`, so they follow symlinks and lose the *reason* for a `false`.

`Entry` is `Entry EntryKind Int Int` — kind, size in bytes, mtime in seconds —
read through `entry_kind` / `entry_size` / `entry_mtime` / `entry_is_dir` /
`entry_is_file`. It carries **no name**: the name of a path is
`stdlib.fs.path.basename`, and a second copy of that rule in the runtime would
drift from it.

`FsError` is a closed ADT — `FsNotFound`, `FsPermissionDenied`,
`FsAlreadyExists`, `FsNotADirectory`, `FsIsADirectory`, `FsDirectoryNotEmpty`,
`FsInvalidPath`, `FsIoError` — so a `match` on it is total, unlike Rust's
`#[non_exhaustive]` `ErrorKind`. Each carries a `"<path>: <reason>"` string for
display; match the **constructor**, not the text. `fs_error_message` extracts it.

## stdlib.fs.path

Path module (in `stdlib/fs/path.sprout`) — **pure**, no builtins, no filesystem
access:

- `is_absolute(p) -> Bool`, `join(left, right) -> String`,
  `split(p) -> List String` (non-empty components)
- `basename(p) -> String`, `dirname(p) -> String` — POSIX `basename(3)` /
  `dirname(3)`, including `basename("") == "."` and `basename("/") == "/"`
- `extension(p) -> Maybe String` — **without** the dot, and `Nothing` for a
  dotfile like `.bashrc`; `stem(p) -> String` is the complement
- `normalize(p) -> String` — Go's `Clean`, applied lexically, so it does not
  resolve symlinks
- `relative_to(base, p) -> Maybe String` — Rust's `strip_prefix`; it never
  synthesises `../..`

Survey and rationale for every edge case: `docs/stdlib-fs-v0.md`.

## stdlib.hex

Hex helpers (in `stdlib/hex.sprout`) — base16, RFC 4648 §8:

- `HexError` variants (`HexOddLength`, `HexBadDigit Int` — the byte offset of the first
  non-hex byte); derives `Eq`, `ToString`
- `encode(value: Bytes) -> String` — lowercase, two digits per byte. O(n)
- `decode(raw: String) -> Result HexError Bytes` — either case, no whitespace or prefix. An
  odd length is reported before any digit is read. O(n log n)

## stdlib.http

HTTP stdlib helpers (in `stdlib/http.sprout`):

- uses foundational prelude `Maybe` and `Result`
- `HttpResponse(status, headers, body)` — `body` is **`Bytes`**, not `String`
- `HttpError` variants (`HttpTimeout`, `HttpNetwork`, `HttpBadStatus`, `HttpDecode`,
  `HttpTooLarge`, `HttpIncomplete`). `HttpTooLarge n` carries the limit that was hit (header or
  body bytes); `HttpIncomplete message` is a response that ended before its framing said it
  would. A header line that is not valid UTF-8 is read as ISO-8859-1 (each byte 0x80-0xFF
  becomes U+0080-U+00FF), so the response is still returned
- `HttpMethod` — `Get | Head | Post | Put | Patch | Delete | Options`; `method_name(m) -> String`
  is the wire name (`"GET"`, ...)
- `HttpStatus` — the statuses a server can send, one constructor each, its code in its name:
  `Ok200`, `Created201`, `Accepted202`, `NoContent204`, `MovedPermanently301`, `Found302`,
  `SeeOther303`, `NotModified304`, `TemporaryRedirect307`, `PermanentRedirect308`,
  `BadRequest400`, `Unauthorized401`, `Forbidden403`, `NotFound404`, `MethodNotAllowed405`,
  `RequestTimeout408`, `Conflict409`, `Gone410`, `ContentTooLarge413`,
  `UnprocessableContent422`, `TooManyRequests429`, `RequestHeaderFieldsTooLarge431`,
  `InternalServerError500`, `NotImplemented501`, `BadGateway502`, `ServiceUnavailable503`,
  `GatewayTimeout504`. Closed, so no response can carry a status without a status line. Derives
  `Enum`, so `from_ordinal(0..)` walks every status in code order; an ordinal is a position, not a
  code, and shifts when a status is added — store `status_code`, not `ordinal`.
- `status_code(s) -> Int`, `status_reason(s) -> String`, `status_line(s) -> String` (`"HTTP/1.1 200 OK"`)
- `status_has_content(s) -> Bool` — false for 204 and 304, which send no body, no `content-length` and no default content-type (RFC 9110 §8.6, §15.3.5, §15.4.5)
- `parse_request_line(raw) -> Maybe RequestLine` — the line up to the first CRLF, validated per RFC 9112 §3: exactly `method SP target SP version` with single SPs; the method is a token (RFC 9110 §5.6.2); the target is non-empty with no SP, control byte or DEL (bytes >= 0x80 pass); the version is `HTTP/` DIGIT `.` DIGIT. Anything else is `Nothing`, including a bare CR or LF
- `RequestLine` — `RequestLine method (RequestPathVersion path version)`, the result of
  `parse_request_line`; `request_line_to_string(req) -> String` renders `method SP path SP version`
- `target_byte(byte: Int) -> Bool` — a byte allowed in a request target: no SP, no control byte
  (RFC 9112 §3.2); bytes >= 0x80 pass
- `is_token(s) -> Bool` — RFC 9110 §5.6.2 token check, shared with `stdlib.http_server`
- `http_response(status, body) -> String` — a minimal `Connection: close` response
- `http_response_body(resp: HttpResponse) -> Bytes`
- `http_response_text(resp: HttpResponse) -> Result Utf8Error String`

A response body is `Bytes` for the same reason a request body is on the server side: an HTTP body is
a byte sequence — a PNG, a gzip stream, a protobuf message — and a Sprout `String` cannot hold one,
being valid UTF-8 and NUL-free by construction ([spec-v0.md](./spec-v0.md)). While it was a `String`
the runtime re-measured the received body with `strlen`, so a body containing `0x00` was **silently
truncated at it and returned as `Ok`** — a fetched PNG arrived as a handful of bytes with no error —
and non-UTF-8 bytes were admitted into a `String` unvalidated, which is precisely the obligation the
spec puts on a builtin constructing a `String` from raw external bytes. Text callers use
`http_response_text`, which returns a `Result`, so the decode failure surfaces where it can be
handled rather than being decided during the read. Follows Go (`http.Response.Body` is an
`io.ReadCloser`) and hyper (a `Body` of `Bytes`).
- `http_ok(body) -> String`
- `http_bad_request() -> String`
- `http_echo_response(raw_request) -> String`

## stdlib.http_client

HTTP client convenience module (in `stdlib/http_client.sprout`):

- `http_get(url, headers: Vec (String, String), timeout_ms) -> Result HttpError HttpResponse !{IO}`
- `http_post(url, headers: Vec (String, String), body, timeout_ms) -> Result HttpError HttpResponse !{IO}`
- `http_put(url, headers: Vec (String, String), body, timeout_ms) -> Result HttpError HttpResponse !{IO}`

`headers` is `(name, value)` pairs; a list literal works (`[("Accept", "*/*")]`, `[]` for none).
Inputs are checked before any network I/O, and a failure is `Err(HttpDecode message)`:

- the URL holds no byte 0x00-0x20 or 0x7F;
- a name is an RFC 9110 token (`is_token`) and is not trimmed;
- a value is trimmed of leading and trailing SP/HTAB, then holds no control byte but HTAB and no
  0x7F; empty is allowed;
- `host`, `content-length`, `transfer-encoding` and `connection` (any case) are reserved, since the
  client sets them: `reserved header: <lowercased name>`;
- a repeated name is sent once per pair, in the given order.

`https://` works only on Apple platforms. Elsewhere the request returns
`Err(HttpNetwork "https unsupported on this platform")` before opening a socket
([builtins-reference.md](builtins-reference.md), `http_request`; BACKLOG `P1` **HTTPS works only
on macOS.**).

`Host` is the URL authority exactly: `host:port` when the URL spells a port, else `host`.

`http_get`, `http_post` and `http_put` use the default limits. To set them, or to send another
method, use:

- `ClientConfig` — record `(timeout_ms, max_header_bytes, max_body_bytes)`
- `default_client_config() -> ClientConfig` — 30 s timeout (only the record default; the three
  functions above take their own), 65536 header bytes (the server's `max_header_bytes`), 16 MiB
  of body (covers API and JSON payloads). Adjust with record update
- `http_request_with(config, method: HttpMethod, url, headers, body) -> Result HttpError HttpResponse !{IO}`
  — the checks above, then the request. A `timeout_ms` or limit below 1 is `Err(HttpDecode ...)` before any I/O (`http_get`, `http_post` and `http_put` too)

Response rules, applied while the response is read:

- `max_header_bytes` caps the status line and headers, through the blank line. A head that
  grows past it before the blank line arrives stops the read: `Err(HttpTooLarge max_header_bytes)`;
- no body for a response to `HEAD`, or with status 204 or 304; `Content-Length` is ignored there
  (RFC 9112 §6.3);
- `Transfer-Encoding: chunked` wins over `Content-Length`. Chunk data that ends before the last
  chunk is `HttpIncomplete`; bad chunk syntax, or a chunk size past `size_t`, is `HttpDecode`;
- `Content-Length` must be digits and, across repeated headers and comma lists, one value;
  otherwise `Err(HttpDecode "invalid Content-Length")`. A value past `max_body_bytes` is
  `HttpTooLarge` as soon as the head is read. The read stops at that many bytes and ignores
  extra ones. EOF before them is `HttpIncomplete "body shorter than Content-Length"`;
- with neither, the body runs to EOF. On TLS, EOF without the closure alert is `HttpIncomplete`
  (a framed body ignores the alert, RFC 9112 §9.8);
- `max_body_bytes` counts the raw bytes received after the head, so chunk framing counts toward
  it. Past it: `Err(HttpTooLarge max_body_bytes)`;
- a status of 400 or more is `HttpBadStatus` and its body is not read.

## stdlib.http_server

Experimental HTTP server helpers (in `stdlib/http_server.sprout`):

- `HttpRequest` request values with accessor helpers
- `HttpServerResponse` response values built via helper functions
- `HttpServerError` variants (`HttpInvalidRequest`, `HttpRequestTimeout`, `HttpHeadersTooLarge`, `HttpBodyTooLarge`, `HttpUnsupportedTransferCoding`)
- `parse(raw) -> Result HttpServerError HttpRequest`
- `render(resp) -> String` — a byte-accurate `content-length` and a default `content-type: text/plain` on every status but 204 and 304. Those two carry no body, no `content-length` and no default `content-type` (RFC 9110 §8.6, §15.3.5, §15.4.5). A handler's own `content-length` and `transfer-encoding` are dropped: framing is the server's job
- A reply to `HEAD` is the header block a `GET` would get, `content-length` included, with no body (RFC 9110 §9.3.2)
- `response(status: HttpStatus, body) -> HttpServerResponse`
- `response_status(resp) -> Int`
- `redirect(status: HttpStatus, location) -> HttpServerResponse` — an empty body and a `location` header; `see_other(location)` is `redirect(SeeOther303, location)`
- `ok(body) -> HttpServerResponse`
- `bad_request(body) -> HttpServerResponse`
- `not_found(body) -> HttpServerResponse`
- `request_timeout(body)` (408), `headers_too_large(body)` (431), `body_too_large(body)` (413) and
  `not_implemented(body)` (501) — each `-> HttpServerResponse`, the reply the server itself gives for
  that failure
- `with_header(name, value, resp) -> HttpServerResponse` — sets `name`, removing every earlier line of it
- `add_header(name, value, resp) -> HttpServerResponse` — adds another `name` line; header lines go out in the order set
- `request_method(req) -> String`
- `request_path(req) -> String`
- `request_version(req) -> String`
- `request_body_bytes(req) -> Bytes` — the body exactly as it arrived, byte for byte; total
- `request_body(req) -> Result Utf8Error String` — the body decoded as UTF-8. A `Result` because an HTTP body is a byte sequence and nothing guarantees it is text (a PNG upload, a protobuf message, or a `Content-Length` cutting a character in half all reach a handler legitimately). Follows Go (`Body io.ReadCloser`), ASGI (`body` is a byte string) and Jakarta Servlet (`getInputStream` binary / `getReader` character) in treating bytes as the primitive. The body is fully **buffered** and capped by `max_body_bytes`, so binary payloads work up to that cap — not large file uploads, which need streaming
- `request_header(name, req) -> Maybe String`
- `header_pairs(req) -> Vec (String, String)` — every header line in the order received, the name as sent and the value trimmed. Repeats stay apart, where `request_header` folds them. Cut from the kept header block on each call
- Every `serve*` (`serve`, `serve_n`, `serve_pooled` and their `_with` forms) takes a listener the caller has bound with `net.listen_on` or `net.listen_local`, so a bind failure is the caller's `Err`
- `serve(listener, handler) -> Unit !{IO}` — `serve_n` with no connection limit; never returns in normal
  operation. `serve_with(config, listener, handler)` and
  `serve_n_with(config, listener, max_connections, handler)` take a `ServerConfig`. A `listener` is
  consumed
- `serve_n(listener, max_connections, handler) -> Unit !{IO}` — accepts up to `max_connections` connections, handling each in its own green task (a slow connection does not block others); joins all handlers before returning, so it returns when the last connection closes, which for a client holding its connection open is up to `idle_ms` after the last response
- `serve_pooled(listener, handler) -> Unit !{IO}` — a fixed pool of 8 workers and a queue 64 deep, instead of a task per connection
- `serve_pooled_with(config, listener, workers, queue_depth, handler) -> Result ServePoolError Unit !{IO}` and `serve_pooled_n_with(config, listener, workers, queue_depth, max_connections, handler)` — explicit pool shape. `workers < 1` is `Err (PoolNoWorkers workers)` and `queue_depth < 0` is `Err (PoolNegativeQueue queue_depth)`; either way the listener is closed and nothing is served. `serve_pool_error_message(e) -> String`
- HTTP/1.1 persistent connections: a connection serves request after request until a side says close. The server closes, sending `connection: close`, when the request is HTTP/1.0 or carries the `close` option, when the handler set `connection: close`, after an error reply, or when it is at capacity: `max_idle_connections` connections already waiting under `serve` (held to ¾ of `max_live_connections`, rounded down, so a live cap of 1 keeps none), or ¾ of the workers (rounded down, so a one-worker pool never keeps a connection) already holding one, or a connection queued, under `serve_pooled`. A connection counts against these from the moment its response is admitted, including while that response is being written. A `close` in any of several `Connection` lines counts. Requests sent back to back are served in order, and empty lines before a request line are skipped (RFC 9112 §2.2). A connection with no request for `idle_ms` is closed with nothing sent ([http-keep-alive-v0.md](http-keep-alive-v0.md))
- Deployment: the server is meant to run behind a reverse proxy such as nginx. `serve` and `serve_n` hold at most `max_live_connections` connections, serving or idle, one ~1.4 MiB task each. At the cap a new connection is accepted and closed at once with nothing sent, which a proxy sees as an upstream error and may retry elsewhere; a refused connection does not count toward `serve_n`'s `max_connections`. Set nginx `max_conns` below it. A value of 0 or less, or 2047 or more (the runtime's connection table, shared with outbound connects), aborts at start ([http-connection-cap-v0.md](http-connection-cap-v0.md))
- `ServerConfig` — record of per-connection bounds: `header_ms`, `body_ms`, `max_header_bytes`, `write_ms`, `max_body_bytes`, `min_rate_bps`, `idle_ms` (wait for the next request, default 65 s), `max_idle_connections` (default 256), `max_live_connections` (default 512; `serve`/`serve_n` only); `default_config()`, adjusted with record update

Request params (low-level, lossless — derived on demand from the parsed request, so pure and socket-free). Values are percent/`+`-decoded via `stdlib.url`. `_param` returns the FIRST value for a key (the Go `url.Values.Get` / Werkzeug `MultiDict.get` convention); `_param_all` returns every value; `_pairs` is the ordered, duplicate-preserving source of truth:

- `query_string(req) -> String` — the raw target substring after the first `?`, `""` if none
- `query_pairs(req) -> Vec (String, String)` — every decoded query param, in order
- `query_param(name, req) -> Maybe String`
- `query_param_all(name, req) -> Vec String`
- `form_pairs(req) -> Vec (String, String)` — decoded body params, but only when `Content-Type` is `application/x-www-form-urlencoded` (a charset parameter is allowed); any other content type yields no params
- `form_param(name, req) -> Maybe String`
- `form_param_all(name, req) -> Vec String`

Request cookies follow the same shape but **not** the same decoding — RFC 6265 gives a cookie
value no percent- or `+`-encoding, so applying the query decoder would corrupt the base64url a
session token usually is. Only a surrounding pair of double quotes comes off, which §4.1.1 makes
syntax (`cookie-octet` excludes `"`). A segment with no `=`, an empty name, or a value carrying a
byte outside `0x20..0x7e` (less `"`, `;` and `\`) is dropped — the opposite of the query layer's
choice, where `?flag` is a real shape. Cookie names are case-sensitive even though the header
name is not. Repeated `Cookie:` lines are joined with `"; "` rather than folded last-wins, which
is what RFC 9113 §8.2.3 requires of anything handing the field to a generic server:

- `cookie_pairs(req) -> Vec (String, String)` — every cookie, in order, duplicates kept
- `request_cookie(name, req) -> Maybe String` — the first value for `name`

Response cookies. A bad name or value cannot be built, so `with_cookie` and `render` never fail
on a cookie; a `;`, CR or LF in a path or domain is rendered as a space
([http-request-params-v0.md](http-request-params-v0.md) §9):

- `CookieName` — an RFC 2616 token, as RFC 6265 `cookie-name` requires; constructor hidden
- `cookie_name(raw) -> Maybe CookieName` — `Nothing` for an empty name, a separator (`=`, `;`, `,`, space, …), control or non-ASCII byte
- `cookie_name_text(name) -> String`
- `CookieValue` — a value with RFC 6265 `cookie-octet` bytes only; constructor hidden
- `cookie_value(raw) -> Maybe CookieValue` — `Nothing` for a space, comma, `"`, `;`, `\`, control or non-ASCII byte
- `cookie_value_of_bytes(data) -> CookieValue` — standard base64; total
- `cookie_value_text(value) -> String`
- `SetCookie` — record: `name`, `value`, `max_age_seconds`, `path`, `domain`, `http_only`, `same_site`, `secure`
- `SameSite` — `SameSiteStrict | SameSiteLax | SameSiteNone`; browsers drop `SameSiteNone` without `secure`
- `cookie(name, value) -> SetCookie` — `Path=/`, `HttpOnly`, `SameSite=Lax`; adjust with record update
- `expired_cookie(name) -> SetCookie` — empty value, `Max-Age=0`; set path and domain as the cookie was set
- `with_cookie(cookie, resp) -> HttpServerResponse` — one `Set-Cookie` line, replacing an earlier one of the same name

Routing. `Route method path handler` pairs an exact method and path with a
`HttpRequest -> HttpServerResponse !{IO}` handler:

- `dispatch(routes: Vec Route, req: HttpRequest) -> HttpServerResponse !{IO}` — runs the first route
  whose method equals `request_method(req)` and whose path equals `request_path(req)` up to the first
  `?`, or answers `not_found("not found")`. O(routes). It does no socket I/O, so
  `serve(listener, \req -> dispatch(routes, req))` composes, and a test can call it on a parsed
  request

Current experimental scope:

- HTTP/1.1 request line parsing plus header parsing into a `Dict String`
- `Content-Length` request bodies
- query-string and `application/x-www-form-urlencoded` body param access (see above); a merged `param`/`params` bag over both is planned
- HTTP/1.1 persistent connections; HTTP/1.0 keep-alive is not implemented
- sequential request handling per accepted connection
- no chunked transfer encoding for server responses or TLS server support yet
- no path/route params (e.g. `/users/:id`) yet — routing matches exact paths

Request framing is strict, because a parser that disagrees with the proxy in front of it is a
request-smuggling primitive rather than a lenient convenience. Four rules, each answering 400 (or 501
where noted) instead of guessing:

- **CRLF only.** Header lines are split on `\r\n`. A bare LF or bare CR left inside a line is
  rejected. RFC 9112 §2.2 permits a recipient to accept a lone LF, but the block terminator is
  matched strictly as `\r\n\r\n`, so accepting it in one place and not the other would let this
  server and an intermediary frame different requests from the same bytes. §2.2's bare-CR rule is a
  MUST ("consider that element to be invalid or replace each bare CR with SP") — silently dropping
  the CR, which is what an earlier version did, is neither.
- **`Content-Length` repeats must agree.** Differing values are invalid framing (RFC 9112 §6.3);
  identical repeats are folded, which the RFC explicitly allows.
- **One `Host`.** RFC 9112 §3.2 requires 400 for more than one `Host` field line.
  (A repeated `Cookie` is neither refused nor folded but *joined* — see the cookie accessors above.
  It is not a framing rule, so it is not one of the four.)
- **`Transfer-Encoding` is refused with 501.** No transfer coding is implemented, and consulting it
  *before* `Content-Length` is what stops a `chunked` request from silently framing as an empty body
  (and a CL+TE request from falling back to the `Content-Length`). RFC 9112 §6.1. Decoding needs the
  streaming read path filed in `BACKLOG.md` §2.

Two other repeats are joined rather than folded: `Connection` with `", "`, so a `close` on any line
survives, and `Cookie` with `"; "` (see above). Every other repeated header still folds last-wins,
which is lossy for a comma-list header sent as repeats. `header_pairs` returns every line; a lookup of
all values by name is still open (`BACKLOG.md` §2). Neither is a framing hazard.

On the response side, CR and LF in a header **name or value** are replaced with spaces before the
header reaches the wire (Go's `headerNewlineToSpace`). Without it, a handler putting request-derived
text into a header — `with_header("x-lang", query_param_or("lang", req), ok(page))`, with
`url.query_decode` resolving `%0d%0a` into real CR LF — lets the client inject headers or terminate
the header block early and supply its own body. Values are preserved, only flattened: replacing keeps
the caller's text, whereas deleting would splice `en\r\nde` into the token `ende`.

## stdlib.json

JSON stdlib helpers (in `stdlib/json.sprout`):

- `JsonError` / `Json` / `JsonArray` / `JsonObject` ADTs
- `JsonEncode a` plus `encode(value)` for directly encodable values (`Json`, `Int`, `Bool`, `String`)
- `JsonArrayStep` / `JsonObjectStep` traversal ADTs
- builder helpers: `null`, `bool(value)`, `int(value)`, `string(value)`, `array_from_list(items)`, `object_from_pairs(items)`, `object_from_dict(items)`
- `parse(raw) -> Result JsonError Json` (calls the exported `json_parse`). Input nested more than 128 arrays/objects deep is rejected with `Err(JsonDecode("invalid JSON"))`; the limit is fixed because the parser recurses once per level on a fixed-size task stack. A `\u0000` escape, a number `parse_double` reads as non-finite (`1e999`; this includes a literal within a few ULP of `DBL_MAX`, which `parse_double` misreads as `+inf`; underflow such as `1e-999` reads as `0.0`) and a repeated key within one object (compared after escape decoding) are decode errors too: a `String` holds no NUL, a `JsonFloat` must be writable, and RFC 7493 §2.3 forbids repeated names.
- `stringify(value: Json) -> Result JsonError String` (compact JSON). Returns `Err(JsonNonFinite x)`
  when the tree contains a NaN or an infinity: RFC 8259 §6 has no syntax for either, so a writer
  must choose between refusing and inventing a stand-in, and every stand-in (`null`, a quoted
  `"NaN"`) comes back a different `Json` constructor than went in. Returns
  `Err(JsonDuplicateKey key)` when one object holds the same key twice, since `parse` would refuse
  that output. The first problem in document order is the one reported.
- `json_error_message(err: JsonError) -> String` — render any `JsonError` without matching on the
  variant set
- `json_get_field(value, key) -> Maybe Json`
- `json_get_string(value) -> Maybe String`
- `json_get_int(value) -> Maybe Int`
- `json_get_bool(value) -> Maybe Bool`
- `json_get_float(value) -> Maybe Double` — accepts a float or an integer (`JsonInt` is widened)
- `json_get_array(value) -> Maybe JsonArray`
- `json_get_object(value) -> Maybe JsonObject`
- `json_array_next(array) -> Maybe JsonArrayStep`
- `json_object_next(object) -> Maybe JsonObjectStep`
- `array_to_list(array) -> List Json` — the items of a `JsonArray` (as `json_get_array` returns), in order; `array_from_list` builds one; O(n)

Example:

```sprout
import stdlib.json as json

fn payload() -> json.Json =
  json.object_from_pairs(
    [
      ("title", json.string("hello")),
      ("count", json.int(2)),
      ("items", json.array_from_list([json.string("a"), json.bool(true)]))
    ]
  )
```

## stdlib.linalg.vec3

A pure, immutable 3-vector (in `stdlib/linalg/vec3.sprout`). `Vec3` is a record of three
`Double`s; read fields as `v.x`, `v.y`, `v.z`. No op needs `IO`.

`import stdlib.linalg.vec3` and call `vec3.add(a, b)`; import the type with
`import stdlib.linalg.vec3 (Vec3)`.

- `new(x, y, z) -> Vec3`; `zero` is the zero vector
- `add(a, b)`, `sub(a, b)`, `neg(v)` -> `Vec3`
- `scale(s, v) -> Vec3` — the scalar first, the vector last
- `dot(a, b) -> Double`
- `cross(a, b) -> Vec3` — right-handed: x cross y = z
- `length_squared(v)`, `length(v)`, `distance(a, b)` -> `Double`
- `normalize(v) -> Vec3` — the zero vector normalizes to zero

## stdlib.linheap

A pure binary min-heap over `LinVec` (in `stdlib/linheap.sprout`).
Design: [linheap-v0.md](linheap-v0.md).

- `LinHeap a` abstract linear type; elements must not be linear
- `linheap.new() -> LinHeap a` — an empty heap, O(1)
- `linheap.from_list(xs) -> LinHeap a where Ord a` — O(n)
- `linheap.push(x, h) -> LinHeap a where Ord a` — O(log n) amortised
- `linheap.pop(h) -> (Maybe a, LinHeap a) where Ord a` — the least element and the rest;
  O(log n) amortised; `(Nothing, h)` on empty, the heap unchanged
- `linheap.peek(h: borrowing LinHeap a) -> Maybe a` — O(1)
- `linheap.size(h: borrowing LinHeap a) -> Int`
- `linheap.drop(h) -> Unit`

Equal elements pop in no promised order; for insertion order, put a counter in the key. Key on a
type that derives `Ord`, not a tuple: a 5-tuple key runs ~2.5× slower ([linheap-v0.md](linheap-v0.md)
§5).

## stdlib.linvec

A pure vector with in-place writes (in `stdlib/linvec.sprout`;
`import stdlib.linvec as linvec`). Spec: §5.8 *`LinVec`*; design: [persistent-array-v0.md](persistent-array-v0.md) §5.3.

- `LinVec a` abstract linear type; only the functions below build or take one apart
- `linvec.new(n, x) -> LinVec a` — n copies of `x`
- `linvec.get(i, v: borrowing LinVec a) -> Maybe a` — `Nothing` out of range
- `linvec.set(i, x, v) -> LinVec a` — O(1), in place, returns the same vector; traps out of range
  (wraps the private `linvec_set`, which writes through `unsafe_pure`)
- `linvec.length(v: borrowing LinVec a) -> Int`
- `linvec.empty() -> LinVec a` — a fresh vector of length 0
- `linvec.from_list(xs) -> LinVec a` — a fresh vector of the list's elements
- `linvec.from_vec(v) -> LinVec a` — a fresh copy of `v`, one `memcpy`; `v` is unchanged
- `linvec.push(x, v) -> LinVec a` — amortised O(1); the storage doubles when full
  (wraps the private `linvec_push`, which writes through `unsafe_pure`)
- `linvec.pop(v) -> (Maybe a, LinVec a)` — the last element and the rest; `(Nothing, v)` on an
  empty vector, which stays usable. The capacity never shrinks
  (calls the private `linvec_truncate`, which writes through `unsafe_pure`)
- `linvec.freeze(v) -> Vec a` — O(1); the vector's life ends
- `linvec.drop(v) -> Unit`
- `linvec.scatter(is, x, v) -> LinVec a` — sets `x` at each index; out of range traps
- `linvec.accum(f, pairs, v) -> LinVec a` — for each `(i, y)` in order, sets `f(old, y)` at `i`;
  out of range traps

## stdlib.list

Slicing and reshaping a `List` (in `stdlib/list.sprout`; `import stdlib.list as list`).
Data-last, so `xs |> list.take(3)` works. A count below zero acts as zero and past the end as the
end, so none fails. All run in constant stack; `take_last` and `drop_last` count the list first.

- `take(n, xs)` / `drop(n, xs)` — the first `n` elements / the rest; O(n)
- `take_last(n, xs)` / `drop_last(n, xs)` — the last `n` / all but the last `n`; O(|xs|)
- `split_at(n, xs)` — `(take(n, xs), drop(n, xs))` in one walk
- `take_while(pred, xs)` / `drop_while(pred, xs)` — the leading run where `pred` holds / the rest
- `span(pred, xs)` — `(take_while(pred, xs), drop_while(pred, xs))` in one walk; unlike
  `partition`, it stops at the first element that fails `pred`
- `map_adjacent(g, xs)` — `g` on each element and its successor, left to right; n − 1 results,
  none for fewer than two elements. `zip(xs, drop(1, xs))` gives the pairs instead
- `transpose(rows)` — rows become columns; O(cells + rows). A row that has run out is skipped, so
  ragged input does not round-trip: `transpose([[1], [2, 3]]) == [[1, 2], [3]]`

- `frequencies(xs: List k) -> Dict k Int` where `Ord k` — each element and how many times it
  occurs, ascending; O(n log k) for k distinct elements

Use the prelude's `find_index` or `index_of` to search a `List` for a position.
Use `fold_indexed` when each step needs its index, or a `Vec` to look up elements by index.

## stdlib.log

Leveled, structured logging (in `stdlib/log.sprout`; design: [logging-v0.md](logging-v0.md)). A
`Logger` is a value you thread: `stderr_logger(min)`, `logger_with_sink(min, sink)`,
`with_field(k, v, lg)`, then `debug`/`info`/`warn`/`error` and the `_f` forms that take fields.

Other exports: `Level` (`Debug | Info | Warn | Error`, in that order), `level_name(lvl) -> String`
(`"DEBUG"`, ...), `min_level(lg) -> Level`, `base_fields(lg) -> Vec (String, String)`,
`should_log(lg, lvl) -> Bool`, `log(lg, lvl, msg, fields) -> Unit !{IO}`, `debug_f` / `info_f` /
`warn_f` / `error_f(lg, msg, fields)`, `format_iso8601(micros) -> String` (`YYYY-MM-DDThh:mm:ssZ`, UTC,
whole seconds, for `micros >= 0`) and `format_line(ts, lvl, msg, fields) -> String` (one record
without its newline). `stderr_logger` writes with `eprint`.

One record is one line: `<ts> <LEVEL> <msg> k=v …`. A key or value is written bare unless it is
empty or holds a space, `=`, `"`, a byte below 0x20 or 0x7F, a C1 control (U+0080–U+009F) or
U+2028/U+2029; then it is wrapped in `"…"`. Inside the quotes `\n`, `\r`, `\t`, `\"` and `\\` are
escaped, any other control byte is `\xNN`, a C1 control is `\u00XX`, and U+2028/U+2029 are
`\u2028`/`\u2029` (all lowercase hex). The message is not quoted, but it gets the same escapes for
control bytes, C1 controls, U+2028/U+2029 and `\\`; `"` is left alone. Other non-ASCII UTF-8
(U+00A0, U+2027, é) is written as is. The escape pass is linear in the input.

## stdlib.sort

Sorting that keeps the container (in `stdlib/sort.sprout`; `import stdlib.sort (sort, sort_by)`).
Design: [list-toolkit-v0.md](list-toolkit-v0.md) §4.6.

- `Sort f` — the class; instances for `List` and `Vec`
- `sort(xs)` where `Sort f, Ord a` — ascending and stable; `List` in, `List` out, `Vec` in,
  `Vec` out. O(n log n) comparisons, constant stack
- `sort_by(key, xs)` where `Sort f, Ord k` — ordered by `key`, called once per element

Each copies its input into a fresh `LinVec`, sorts it in place and freezes it, so the input is
unchanged. About 8× faster than the list merge sort the prelude's `vec_sort` used, which it
replaces. For a `MutVec` already in hand, `mutvec_sort` sorts it where it is.

## stdlib.math and stdlib.math.int

Math modules — split by numeric type, since Sprout has no overloading and a single
name cannot serve both. Each module therefore uses plain, unprefixed names:

| module | file | type |
|---|---|---|
| `stdlib.math.int` | `stdlib/math/int.sprout` | `Int` |
| `stdlib.math` | `stdlib/math.sprout` | `Double` |

Integer math (`stdlib.math.int`) — this does not add `Float`, `Decimal`, or fixed-width
integer types to v0:

- `abs(x) -> Int`
- `min(x, y) -> Int` / `max(x, y) -> Int` — `Int`-only; the prelude's `min`/`max` are the
  generic `Ord` forms. These are the faster ones in a hot loop
  (`bench/results-2026-10-28-min-max.md`)
- `clamp(x, lo, hi) -> Int`
- `sign(x) -> Int`
- `pow(base, exp) -> Maybe Int`
- `mod(x, n) -> Maybe Int`
- `gcd(x, y) -> Int`
- `lcm(x, y) -> Int`
- `is_even(x) -> Bool`
- `is_odd(x) -> Bool`
- `sum(xs)`, `product(xs)`, `sum_by(f, xs)`, `product_by(f, xs)` — all `-> Int`, over any
  `Foldable` (`List`, `Vec`, ...); design in `docs/sum-product-v0.md`

Integer math semantics:

- `mod(x, n)` is Euclidean modulo
- when `n > 0`, `mod(x, n)` returns `Just r` with `0 <= r < n`
- when `n <= 0`, `mod(x, n)` returns `Nothing`
- `pow(base, exp)` returns `Nothing` when `exp < 0`
- `Int` is *specified* as a mathematical integer, but the only backend lowers it to machine `i64`, so a value outside `[-2^63, 2^63-1]` cannot be produced
- `+`, `-`, `*` and unary negation **panic** on overflow with a source-located message rather than wrapping (spec §8.1); `abs`, `pow`, `gcd` and `lcm` panic on the inputs whose results do not fit, rather than returning a silently wrong one
- `BigInt` (`stdlib.math.bigint`, `docs/bigint-v0.md`) is the escape hatch for values that do not fit 64 bits
- `sum` and `product` are left folds, first element to last, from `0` and `1`; an empty structure
  gives `0` and `1`, not a `Maybe`. `sum_by` / `product_by` apply `f` to each element first.
  O(n). They trap on overflow at the first partial result that overflows, like `+` and `*`

Double math (`stdlib.math`) — pure Sprout, **no C builtins**, except that `sqrt` is a compiler
intrinsic, one `llvm.sqrt.f64` (`Double`: spec §4.1):

- `pi -> Double`, `nan -> Double`, `is_nan(x) -> Bool`
- `abs(x) -> Double`, `clamp(x, lo, hi) -> Double`, `lerp(a, b, t) -> Double`
- `floor(x) -> Double`, `ceiling(x) -> Double`, `truncate(x) -> Double` (toward zero),
  `round(x) -> Double` (nearest, ties to even). `floor` and `ceiling` keep the sign of a zero
- `to_int(x: Double) -> Maybe Int` — truncates toward zero; `Nothing` for NaN and for a value outside
  the `Int` range. `to_int_or(x: Double, fallback: Int) -> Int`
- `double_to_bits(x: Double) -> Int`, `double_from_bits(bits: Int) -> Double` — raw IEEE 754 binary64
  bits (extern intrinsics; [double-bit-access-v0.md](double-bit-access-v0.md))
- `sqrt(x) -> Double`, `cbrt(x) -> Double`
- `exp(x) -> Double`, `ln(x) -> Double`
- `log2(x) -> Double`, `log10(x) -> Double`, `log(x, base) -> Double`
- `pow(x, y) -> Double`
- `exp_strided`, `ln_strided` and `cbrt_strided` are the reference implementations, exported for a
  cross-check test; use `exp`, `ln` and `cbrt`
- `sin(x)`, `cos(x)`, `tan(x)`, `atan(x)`, `atan2(y, x)`, `radians(deg)` — all `-> Double`
- `asin(x) -> Double`, `acos(x) -> Double`
- `sum(xs)`, `product(xs)`, `sum_by(f, xs)`, `product_by(f, xs)` — all `-> Double`, over any
  `Foldable`

Double math semantics:

- `sum` and `product` are naive left folds from `0.0` and `1.0`, so a result is bit-identical
  to the hand-written `fold(\ (acc, x) -> acc + x, 0.0, xs)`. Order matters: a different order
  or a compensated sum can round differently, and none is done. An empty structure gives
  `0.0` and `1.0`; a `NaN` element propagates. O(n).
- Out-of-domain arguments give IEEE `NaN` / `±inf` rather than `Maybe` (Rule 2 of
  `docs/math-partiality-v0.md`), detected with `is_nan`. So `sqrt(-4.0)` and `ln(-1.0)`
  are `NaN`, `ln(0.0)` is `-inf`, and a negative `pow` base with a fractional exponent
  is `NaN`.
- `cbrt` is defined on the whole real line — a negative argument is **in** domain
  (`cbrt(-8.0) == -2.0`), unlike `sqrt`.
- `asin`/`acos` are the Rule-2 inverse trig pair: `abs(x) > 1` is out of domain and gives
  `NaN`, never a clamped edge value. Both meet POSIX's range guarantee — `asin` returns
  within `[-pi/2, pi/2]`, `acos` within `[0, pi]` — with the endpoints *exact*:
  `acos(1.0)` is `+0.0`, `acos(-1.0)` is `pi`, `asin(±1.0)` is `±pi/2`, and `asin(±0.0)`
  keeps the sign of its zero. This matters for the common `acos(dot(u, v))` on unit
  vectors, where parallel inputs land on exactly `1.0`.
- `atan`/`atan2` are ports of FreeBSD msun `s_atan.c`/`e_atan2.c` and follow C11 Annex F.
  `atan2` returns `[-pi, pi]` and honours the sign of a zero: `atan2(±0.0, x)` is `±0.0` for
  `x` positive or `+0.0` and `±pi` for `x` negative or `-0.0`, so `atan2(-0.0, -1.0)` is `-pi`;
  `atan2(y, ±0.0)` is `pi/2` for `y > 0` and `-pi/2` for `y < 0`; infinite arguments give `±0`, `±pi/4`, `±pi/2`,
  `±3pi/4` or `±pi`; `NaN` in either argument gives `NaN`. `atan2(0.0, 0.0)` is `0.0`.
  A huge ratio gives `±pi/2`: `atan(1e155)` and `atan2(1e300, 3.0)` are `pi/2`.
- `pow(x, y)` follows C99/IEEE F.9.4.4, which differs from Python: `pow(0.0, -1.0)` is
  `+inf` rather than an error, and `pow(x, 0.0)` / `pow(1.0, y)` are `1.0` even when the
  other operand is `NaN`.
- `pow` with an integer exponent is computed by binary exponentiation rather than through
  `exp`/`ln`, so it avoids that path's truncation error. It is *exact* when every
  intermediate product is exactly representable (e.g. `pow(5772.0, 4.0)`), and within
  about an ulp otherwise — it is **not** a guarantee of equality with `t*t*t*t`, whose
  left-to-right multiplication order rounds a different number of times.
- **Accuracy is not uniform.** `sqrt` is correctly rounded (IEEE 754, bit-exact, like libm's).
  `cbrt`, `exp`, `ln`, `log2`, `log10` and `log` are
  ~1e-14 relative across the whole exponent range; `pow` with a fractional exponent is
  ~1e-13 (it composes `exp` and `ln`, inheriting both); the **trigonometric** functions
  functions are not one group. `sin` and `cos` are ~2e-8 absolute, their series being
  truncated for transform-scale use. `atan` is 0.8 ulp and `atan2` 1.3 ulp worst case over
  the whole line. `asin`/`acos` are 4.4e-16 absolute over `[-1, 1]`, and `acos` 2.2e-16
  relative as `x → 1`. **`tan` has no single
  figure**: it is `sin/cos`, so `cos`'s absolute error becomes an unbounded relative error
  as `cos → 0` — measured 4.5e-5 relative at 5e-4 from `pi/2`, 0.31 at 5e-8, 0.98 at 5e-10.
  Near a pole `tan` returns a large, plausible, arbitrarily wrong number with nothing to
  signal it, so bound your *distance* from `pi/2` rather than just avoiding the pole
  itself. Do not size a tolerance for one function from another's figure. Measurements:
  `docs/math-transcendental-v0.md`; speed against libm:
  `bench/results-2026-08-06-math-transcendental.md`.
- `log(x, base)` takes the argument first, matching the `log2`/`log10` shape:
  `log(8.0, 2.0) == 3.0`. Base 1 has no logarithm, so `log(x, 1.0)` is `±inf`.

`BigInt` math (`stdlib.math.bigint`, `docs/bigint-v0.md`) also has
`sum(xs)`, `product(xs)`, `sum_by(f, xs)` and `product_by(f, xs)` — all `-> BigInt`, over any
`Foldable`, called qualified (`bigint.sum(xs)`). Left folds from `from_int(0)` and
`from_int(1)` through the module's `add` and `mul`; an empty structure gives `0` and `1`.
O(n) calls. `product` panics where `mul` does: when both operands pass its 2047-limb ceiling.

For module code, prefer:
`import stdlib.math as math` and/or `import stdlib.math.int as imath`,
then call helpers like `imath.mod(...)`, `imath.gcd(...)`, `math.exp(...)`.

## stdlib.net

TCP client helper types (in `stdlib/net.sprout`):

- uses foundational prelude `Result`
- `TcpError` variants (`TcpInvalidArgument`, `TcpInvalidHandle`, `TcpConnectFailed`, `TcpReadFailed`, `TcpWriteFailed`, `TcpEndOfStream`, `TcpTimeout`, `TcpWouldBlock`, `TcpAcceptFailed`, `TcpAcceptExhausted`, `TcpListenFailed`)
- `TcpConnection`
- `TcpListener`

Every function below except `tcp_error_message` is `!{IO}`. A connection or listener argument is
`borrowing`, except `close` and `close_listener`, which take it `consuming`.

- `connect(host, port) -> Result TcpError TcpConnection`
- `read_exact(conn, count) -> Result TcpError Bytes` — exactly `count` bytes, with no deadline: it
  parks while the peer is silent. Memory follows the bytes received, not `count`. For a count the
  peer chose, use `read_exact_by` or lend the connection to `with_timeout`. `Err TcpEndOfStream` if
  the peer closes first; negative `count` is `Err TcpInvalidArgument`, zero is `Ok(empty)`
- `write_all(conn, payload) -> Result TcpError Int`
- `read_exact_utf8(conn, count) -> Result TcpError String`
- `write_all_utf8(conn, payload) -> Result TcpError Int`
- `close(conn) -> Unit !{IO}`
- `listen_on(host, port) -> Result TcpError TcpListener` — `host` is an IPv4 literal (`"127.0.0.1"`, `"0.0.0.0"`); a host name is `Err TcpInvalidArgument`, and so is an IPv6 literal: IPv6 is not supported yet. Port 0 lets the OS pick. A failed bind or listen is `Err TcpListenFailed`, naming the step, address, port and errno text
- `listen_local(port) -> Result TcpError TcpListener` — `listen_on("127.0.0.1", port)`
- `local_port(listener) -> Int !{IO}` — the bound port, e.g. the one the OS picked for port 0
- `accept(listener) -> Result TcpError TcpConnection !{IO}` — parks until a client arrives
- `try_accept(listener) -> Result TcpError TcpConnection !{IO}` — one accept, never parks, for a
  single-task loop such as a game's frame loop. `Err TcpWouldBlock` when no client is waiting;
  `Err TcpAcceptExhausted` under descriptor exhaustion (up to 64 queued clients shed first, while the
  reserve fd is armed) or a full handle table (the one accepted connection closed), where the caller
  may close idle connections and poll again. Pair it with `read_some` and
  `write_some`, which do not park either. Do not poll it in a `task_yield` loop beside other tasks:
  the scheduler polls I/O only when no task is runnable, so tasks parked on I/O never wake
- `read_some(conn, max_bytes) -> Result TcpError Bytes !{IO}` — one recv of up to `max_bytes` (at
  most 64 KiB), never parks. `Ok chunk` of at least one byte, `Err TcpWouldBlock` when nothing has
  arrived, `Err TcpEndOfStream` when the peer closed cleanly, `Err TcpReadFailed` on a fault. A
  `max_bytes` below 1 is `Err TcpInvalidArgument`
- `write_some(conn, data, offset) -> Result TcpError Int !{IO}` — one send from `offset`, never
  parks. `Ok n` for the n > 0 bytes taken, `Ok 0` when `offset` is the end, `Err TcpWouldBlock` when
  the kernel took none, `Err TcpWriteFailed` for a peer that is gone (never fatal: SIGPIPE is
  ignored). An `offset` outside `0..length data` is `Err TcpInvalidArgument`
- `close_listener(listener) -> Unit !{IO}`
- `tcp_error_message(err) -> String`

Deadline-bounded forms. `*_by` take an ABSOLUTE deadline in monotonic microseconds (as from
`time.now_micros`); `*_timeout` take a relative bound. An absolute deadline is what composes: a
caller spending one budget across several calls passes the same figure to each, where a relative
one silently restarts on every call.

- `read_exact_by(conn, count, deadline_us) -> Result TcpError Bytes` — `Err TcpTimeout` discards the
  bytes already read and leaves the stream mid-message, so the caller must close rather than reuse.
  `Err TcpEndOfStream` when the peer closes before `count` arrives; a short message is not a timeout.
  A negative `count` is `Err TcpInvalidArgument`, as in `read_exact`; zero is
  `Ok(empty)`. The first recv always happens and the deadline governs between recvs, so a count one
  recv can satisfy is delivered even past the deadline, and a longer one is cut off at it
- `read_exact_utf8_by(conn, count, deadline_us) -> Result TcpError String` — `count` is BYTES, and the
  decode runs after reassembly, so a multibyte character split across arrivals is handled. A decode
  failure is `Err TcpReadFailed`, never `TcpTimeout`
- `read_avail_timeout(conn, timeout_ms) -> Result TcpError Bytes` — whatever has arrived, for a
  delimited protocol that cannot name a byte count. `timeout_ms <= 0` polls once without parking
- `write_all_by(conn, payload, deadline_us) -> Result TcpError Int`
- `write_all_utf8_by(conn, payload, deadline_us) -> Result TcpError Int`
- `write_all_timeout(conn, payload, idle_ms) -> Result TcpError Int` — an IDLE bound re-armed on
  every accepted byte, so it bounds a peer that stopped reading, not the total
- `write_all_utf8_timeout(conn, payload, idle_ms) -> Result TcpError Int`

`TcpConnection` and `TcpListener` are now exported as opaque handle types; application code can use the types but cannot forge the underlying constructors outside `stdlib.net`.

`import stdlib.net` alone brings no `tcp_*` extern into the build; the raw `Int`-handle layer is
in `stdlib.net.raw`.

## stdlib.net.raw

Raw `Int`-handle TCP externs, plus one Sprout wrapper (in `stdlib/net/raw.sprout`). No release
enforcement: a forgotten `tcp_close` leaks. Prefer the linear API in `stdlib.net`. This module is
the escape hatch for two shapes that API cannot express yet: a task force-dropped by `scope_cancel` or `with_timeout` never
runs its linear `close`, and full duplex on one socket has no linear form.

Import them from `stdlib.net.raw`. Extern reach is per name across the build, so once any module
imports `stdlib.net.raw`, every module in that build can call them. The externs are described in
[builtins-reference.md](builtins-reference.md).

- `tcp_listen(host, port) -> Result TcpError Int !{IO}` — linear form: `listen_on`
- `tcp_accept(listener, park) -> Result TcpError Int !{IO}` — linear forms: `accept` (`park = true`),
  `try_accept` (`park = false`)
- `tcp_write(conn, data) -> Unit !{IO}` — aborts on a socket failure
- `tcp_write_string(conn, data) -> Result TcpError Int !{IO}` — a Sprout wrapper, not an extern:
  `tcp_write`, but a socket failure is an Err
- `tcp_connect(host, port) -> Result TcpError Int !{IO}` — linear form: `connect`
- `tcp_read_some(conn, max_bytes) -> Result TcpError Bytes !{IO}` — linear form: `read_some`
- `tcp_close(conn) -> Unit !{IO}` — linear form: `close`
- `tcp_close_listener(listener) -> Unit !{IO}` — linear form: `close_listener`

## stdlib.regex

Regex module (experimental, in `stdlib/regex.sprout`):

- `compile(pattern: String) -> Result RegexError Regex`
- `is_match(re: Regex, text: String) -> Bool`
- `find_first(re: Regex, text: String) -> Maybe Match`
- `split_first(re: Regex, text: String) -> Maybe (String, String)`
- `replace_all_literal(re: Regex, replacement: String, text: String) -> String`
- `escape(raw: String) -> String`
- `regex_find_match(pattern: String, text: String) -> Maybe Match` — the exported extern behind
  `find_first`; it takes the pattern text, not a `Regex`, so prefer `compile` and `find_first`
- `RegexError` distinguishes `RegexInvalidPattern String` from `RegexUnsupportedFeature String`
- `Match(..)` exposes `Match start end` code-point offsets
- Supported regex surface is intentionally small: literals, `.`, `*`, `+`, `?`, grouping, alternation, character classes, anchors, escaped metacharacters, and ASCII shorthands `\d`, `\w`, `\s`
- Deliberately unsupported in this milestone: counted repetition `{m,n}`, non-greedy quantifiers, extended `(?...)` group syntax, and backreferences
- Patterns are ordinary `String` literals, so backslashes must survive Sprout string parsing first; for example, write `"\\d+"` in source to pass `\d+` to the regex compiler

For module code, prefer:
`import stdlib.regex as regex`
then call helpers like `regex.compile(...)` and `regex.replace_all_literal(...)`.

## stdlib.scram

SCRAM helpers (in `stdlib/scram.sprout`):

- `no_channel_binding: String`
- `random_nonce(count: Int) -> Result CryptoError String !{IO}`
- `client_first_bare(username, nonce) -> String`
- `client_first_message(username, nonce) -> String`
- `parse_server_first(raw) -> Result ScramError ScramServerFirst` — the `i=` count must be 1 to 1,000,000, else `ScramInvalidIterationCount`. `ScramServerFirst` is opaque: this is the only way to build one
- `client_final_without_proof(channel_binding, server) -> String`
- `client_final(password, client_first_bare_raw, server, channel_binding) -> Result ScramError ScramClientFinal`
  — runs PBKDF2 once and keeps the server signature the exchange expects back
- `client_final_text(final: ScramClientFinal) -> String` — the message to send
- `verify_server_final(final: ScramClientFinal, raw) -> Result ScramError Bool` — no second PBKDF2
- `error_message(err) -> String`

The first slice is intentionally generic and SCRAM-SHA-256-focused; protocol-specific auth and wire-message flow should live in external libraries layered on top.

## stdlib.string

String module (in `stdlib/string.sprout`):

- `words(raw: String) -> List String` — splits on ASCII space, tab, CR and LF; no empty words. A Sprout byte loop, O(bytes)
- `concat(left: String, right: String) -> String`
- `length(raw: String) -> Int`
- `byte_length(raw: String) -> Int` — O(1)
- `slice(start: Int, count: Int, raw: String) -> String`
- `take(count: Int, raw: String) -> String`
- `drop(count: Int, raw: String) -> String`
- `find(needle: String, raw: String) -> Maybe Int`
- `starts_with(prefix: String, raw: String) -> Bool`
- `contains(needle: String, raw: String) -> Bool`
- `ends_with(suffix: String, raw: String) -> Bool`
- `char_at(index: Int, raw: String) -> Maybe Char`
- `char_at_or(index: Int, fallback: Char, raw: String) -> Char`
- `is_ascii_whitespace(ch: Char) -> Bool`
- `is_ascii_digit(ch: Char) -> Bool`
- `is_ascii_alpha(ch: Char) -> Bool`
- `is_ascii_lower(ch: Char) -> Bool` — case-sensitive, which `is_ascii_alpha` cannot express
- `is_ascii_upper(ch: Char) -> Bool` — the uppercase counterpart
- `is_ascii_alnum(ch: Char) -> Bool`
- `is_ident_start(ch: Char) -> Bool`
- `is_ident_continue(ch: Char) -> Bool`
- `to_lower_ascii(raw: String) -> String` — lowercases A..Z only; every other byte is unchanged
- `to_upper_ascii(raw: String) -> String` — uppercases a..z only; every other byte is unchanged
- `trim_left(raw: String) -> String`
- `trim_right(raw: String) -> String`
- `trim(raw: String) -> String`
- `is_empty(raw: String) -> Bool`
- `strip_prefix(prefix: String, raw: String) -> Maybe String`
- `strip_suffix(suffix: String, raw: String) -> Maybe String`
- `split_once(sep: String, raw: String) -> Maybe (String, String)`
- `split(sep: String, raw: String) -> List String`
- `rsplit_once(sep: String, raw: String) -> Maybe (String, String)`
- `substring_after_last(sep: String, raw: String) -> String`
- `slice_between(start: Int, stop: Int, raw: String) -> String`
- `take_last(count: Int, raw: String) -> String`
- `drop_last(count: Int, raw: String) -> String`
- `byte_at_or(i: Int, fallback: Int, s: String) -> Int`
- `repeat(n: Int, s: String) -> String`
- `string_chars(raw: String) -> Vec Char`
- `string_lines(raw: String) -> Vec String`
- `string_digits(raw: String) -> Vec Int`
- `join(sep: String, xs: f String) -> String` (`where Foldable f`) — the separator first, so
  `xs |> string.join(", ")` reads naturally; an empty `sep` is not interleaved; O(n + total bytes)
- `replace_all(from: String, to: String, s: String) -> String` — every occurrence of `from`, found
  by `split`; an empty `from` returns `s`, and so does no match, without allocating
- `after_last_dot(name: String) -> String` — the segment after the last `.`, or `name` whole
- `hex_digit_value(ch: Char) -> Maybe Int` — the value of a hex digit, either case;
  `is_hex_digit(ch: Char) -> Bool`; `is_binary_digit(ch: Char) -> Bool` (`'0'` or `'1'`; a binary
  digit's value comes from `hex_digit_value`)

For module code, prefer:
`import stdlib.string as string`
then call helpers like `string.concat(...)` and `string.length(...)`.

## stdlib.terminal

Terminal convenience module (in `stdlib/terminal.sprout`):

- `term_home() -> Unit !{IO}`
- `term_reset_screen() -> Unit !{IO}`
- `term_render_line(row, text) -> Unit !{IO}`
- `term_read_key_once() -> String !{IO}` — a byte that is not a key (a NUL, or a malformed
  UTF-8 sequence) reads as U+FFFD
- `term_read_line() -> Result Utf8Error (Maybe String) !{IO}` — one stdin line
  without its newline. `Ok(Nothing)` is end of input; `Err` is a line that is not valid UTF-8 or
  holds a NUL, which a String cannot hold (the line is consumed)
- `term_read_line_bytes() -> Maybe Bytes !{IO}` — the same line unchecked, NUL and all
- `term_is_interactive_once() -> Bool !{IO}` — whether both stdin and stdout are terminals
- `term_write(text: String) -> Unit !{IO}` — the exported extern behind `write`
- `write(text: String) -> Unit !{IO}`, `clear()`, `move(row, col)`, `hide_cursor()`, `show_cursor()`
  — all `-> Unit !{IO}`; `move` takes 1-based coordinates (`term_home` is `move(1, 1)`)
- `enter_alt_screen()`, `exit_alt_screen()`, `reset_style()`, `set_bold()`, `set_fg(r, g, b)`,
  `set_bg(r, g, b)` — all `-> Unit !{IO}`; they write ANSI escape sequences (`set_fg` and `set_bg` are
  24-bit colour)

Session surface, for a UI rather than a prompt:

- `raw_enter() -> Unit !{IO}` / `raw_exit() -> Unit !{IO}`
- `size() -> TermSize !{IO}`, with `size_rows(s) -> Int` / `size_cols(s) -> Int`
- `read_avail(max, timeout_ms) -> TermInput !{IO}`
- `read_stdin_bytes() -> Result String Bytes !{IO}` — all of stdin to EOF, byte for byte (line ends,
  NUL and non-UTF-8 bytes kept); `Err` is a read failure. Parks the task on a pipe. It reads fd 0
  directly, so bytes an earlier `term_read_line` already buffered are not seen: do not mix the two
  on one stream. `read_avail`'s one-reader rule applies
- `read_stdin_text() -> Result String String !{IO}` — the same, decoded as UTF-8; `Err` is a read
  failure or the decode reason (a NUL byte counts). If the process starts with stdin closed, the
  read fails in the runtime instead of returning `Err`

`TermInput` is total by construction — `TermBytes Bytes`, `TermIdle`,
`TermResized`, `TermEof`, `TermFailed String` — so every outcome the descriptor
can produce has a constructor and a caller cannot forget one. `TermIdle` is not
an error: it is how a UI gets its frame tick. See the `term_*` entries in
[builtins-reference.md](./builtins-reference.md) for the constraints (one parked
reader; resize reported on the next call).

These helpers follow the current sequencing style rule: use `do` for
multi-step `IO` and mixed `IO` plus `Maybe`/`Result` flows, and keep
`after(...)` only for trivial single-step convenience.

## stdlib.test

Unit-test framework (in `stdlib/test.sprout`). The justfile runner passes a suite only if it exits
0, prints a `SUITE PASSED` line and prints no `SUITE FAILED` line; both entry points below print
the same report.

- `TestCase` — one check's label, verdict and failure detail. Built by
  `check_eq(label, actual, expected)` (`where Eq a, ToString a`), `check_true(label, c)`,
  `check_false(label, c)`, `check_approx(label, actual, expected, eps)` and
  `check_approx2(label, (x, z), ex, ez, eps)`
- `run_suite(name, cases: Vec TestCase) -> Unit !{IO}` — for a flat list of pure checks
- `suite_report(name, cases: f TestCase) -> String where Foldable f` — the pure report `run_suite`
  prints: a `PASS:`/`FAIL:` line per case, `name: N passed, M failed`, then `SUITE PASSED` or
  `SUITE FAILED`
- `effect Test` with one operation, `expect(c: TestCase) -> Unit` — records a check from any code
  whose row holds `Test`, including a lambda passed to `list_each`, `list_fold` or `range_each`
- `expect_eq(label, actual, expected)` (`where Eq a, ToString a`), `expect_true(label, c)`,
  `expect_false(label, c)` and `expect_approx(label, actual, expected, eps)`, all `-> Unit !{Test}`
  — each is `expect(check_…(…))`. Use these in a `!{Test}` block: a bare `check_*` line there is a
  discarded value, so the check is dropped and a failing one can still print `SUITE PASSED`.
  `expect(check_…)` is the form for a custom `TestCase`, e.g. `check_approx2`
- `run_tests(name, suite: Unit -> Unit !{IO, Test}) -> Unit !{IO}` — handles `suite(())` with
  `Test`, then prints `suite_report` of the cases in the order they were expected. A suite that
  also performs another effect needs a handler function of its own (effect-handlers-v0.md §6.3)
- `run_tests_cases(suite: Unit -> Unit !{IO, Test}) -> List TestCase !{IO}` — the collected cases
  in order, without printing; `run_tests` prints `suite_report` of this list. For testing a suite's
  own cases or report text
- `TestState`, `new_state`, `assert_eq`, `assert_true`, `assert_false`, `summary` — the older
  effectful form; prefer the above

## stdlib.time

Time module (in `stdlib/time.sprout`) — two clocks that are **not**
interchangeable:

- `now_micros() -> Int !{IO}` — CLOCK_MONOTONIC. Unspecified epoch; only
  *differences* are meaningful. Use for elapsed time, timeouts, benchmarks.
- `wall_micros() -> Int !{IO}` — CLOCK_REALTIME, microseconds since the Unix
  epoch. Use for timestamps and civil-time rendering. **Not monotonic**: NTP
  steps can move it backwards, so never subtract two of these to measure a
  duration.

## stdlib.unsafe

`stdlib/unsafe.sprout` declares one compiler intrinsic, `unsafe_pure`. It is reserved for the
stdlib modules the compiler lists, so user code cannot call it. Design:
[unsafe-primitives-v0.md](unsafe-primitives-v0.md); spec: §6.

- `unsafe_pure(action: local Unit -> a !{IO}) -> a where linear a` — runs `action(())` and gives its
  result a pure type. The caller proves that, apart from a trap, the action's effects are observable
  only through its result. The argument must be a lambda literal, and the name cannot be used as a
  value

## stdlib.url

URL helpers (in `stdlib/url.sprout`) — percent/query decoding, decoding at the byte level so multi-byte escapes (`%C3%A9` -> `é`) join correctly and validate as UTF-8 once:

- `percent_decode(s) -> Result Utf8Error String` — resolve `%XX` escapes only (path-segment semantics; `+` left literal)
- `query_decode(s) -> Result Utf8Error String` — resolve `%XX` and map `+` to space (`application/x-www-form-urlencoded`)
- `parse_query(s) -> Vec (String, String)` — split on `&`, each segment on the first `=`, decode both sides; preserves duplicate keys and order; drops empty segments and any segment whose key or value fails to decode

## stdlib.uuid

UUID helpers (in `stdlib/uuid.sprout`) — RFC 9562:

- `Uuid` opaque type, always held lowercase 8-4-4-4-12; derives `Eq`, `Ord`.
  `instance ToString Uuid` gives that text, not `Uuid(…)`
- `parse(raw: String) -> Maybe Uuid` — either case; checks the shape only, so the Nil and Max
  ids parse and no version is required. Braces, a `urn:uuid:` prefix and missing dashes are
  rejected
- `v4_from_bytes(random: Bytes) -> Maybe Uuid` — exactly 16 bytes; sets the version and
  variant bits. Pure, so a test can pass fixed bytes
- `v4() -> Result CryptoError Uuid` (effectful; `random_bytes(16)` into `v4_from_bytes`)

## Collection costs and `MutVec`

Quick reference for the main collection types in the prelude and `stdlib`, with the cost of joining two values together. `++` is the surface operator; it desugars to the `Semigroup append` instance method where one exists.

| Type | Append operator | Complexity | Notes |
|------|-----------------|------------|-------|
| `String` | `++` (lowers to `str_concat`) | O(\|left\| + \|right\|) | Allocates a fresh buffer and copies both inputs. Best avoided in hot loops; prefer `mconcat(List String)` (one String allocation regardless of part count, plus an O(n) list copy) or a `bytes.Builder` for chunked assembly. |
| `List a` | `++` (lowers to `list_append`) | O(\|left\|) | Right side is shared structurally; the left spine is copied twice (reversed, then unreversed onto `right`), so 2\|left\| cells. Best for prepend-heavy work via `Cons`. Avoid right-folded concatenation (O(n²)); accumulate with `Cons` and reverse once instead. |
| `Vec a` | `++` (Semigroup instance) | O(\|left\| + \|right\|) | Lowers to the `vector_concat` builtin: one fresh `n+m` backing array, both element blocks copied in a single pass (no intermediate cons cells). |
| `Bytes` | `bytes.append` (`bytes_append`) | O(\|left\| + \|right\|) | Allocates a fresh contiguous buffer and copies both inputs. |
| `bytes.Builder` | `bytes.builder_append` | O(chunks\_left + chunks\_right) | Concatenates chunk tables without flattening the bytes themselves; the final `bytes.builder_build` is O(total\_bytes). The right tool for protocol packet assembly and other "many small fragments, one final blob" patterns. A loop that appends one builder per step is O(k²) in the chunk count; collect the parts in a list and join them with `bytes.builder_concat` (O(k log k)). |
| `Dict k v` | `++` (Semigroup instance, `where Ord k`) | O(m · log(n/m + 1)) for m ≤ n | Persistent: the weight-balanced tree is split at each root of `right` and the pieces are joined, so shared structure is reused (no full copy); the right dict's value wins a shared key and the left's key stays. |
| `MutVec a` (`stdlib.mutable`) | `mutvec_push` (one element) | amortised O(1) | **Mutable and in place**, unlike every other row here. Start from `mutvec_empty()` when the size is discovered at runtime; capacity doubles from 8 as it fills. See below. |
| `LinVec a` (`stdlib.linvec`) | `linvec.set` (one element, by index) | O(1) | **Linear and in place, with a pure signature.** A set consumes the vector and returns it, so there is no old version to read and nothing is copied or allocated. Reads borrow; each path returns the vector or ends it with `linvec.freeze` (O(1), gives a `Vec`) or `linvec.drop`. A set out of range traps. A set inside a lambda is rejected: thread the vector through recursion, or use `linvec.scatter` / `linvec.accum`. |

### Growing a `MutVec`

`mutvec_push` appends one element, doubling the backing capacity (starting at 8) whenever it fills. Two properties are worth knowing before you rely on it:

- **Growth is in place, so every copy of the handle sees it.** The backing array is reallocated *inside* the existing vector object, not swapped for a fresh one, so a handle already stored in a record or an ECS component column keeps working after a push — including one copied before the growth happened. This is what makes `MutVec` usable as a runtime-sized log rather than something that must guess a capacity up front.
- **`mutvec_len` counts elements, never capacity**, and `mutvec_get` / `mutvec_at` keep bounds-checking against the length. An index that lands in reserved-but-unwritten capacity misses (`Nothing`) or fails loudly, exactly as it did before the push.

Doubling means the peak allocation can be up to 2× the final length. A caller that knows the size and cares about the peak should allocate it directly with `mutvec_new(n, fill)` and write by index. Iteration takes no snapshot — `mutvec_each` / `mutvec_fold` read the length once on entry, so pushing from inside one of them is the caller's problem.

### Shrinking a `MutVec`

`mutvec_remove(v, i)` slides the tail down and returns the removed element; `mutvec_insert(v, i, x)` slides it up. Both are O(n − i). `mutvec_pop` removes the last element, `mutvec_truncate(v, n)` keeps the first `n`, and `mutvec_clear` empties without releasing the capacity, so refilling a cleared vector reuses the buffer rather than reallocating it.

Only the length change is a builtin (`vector_truncate`); the shifts are ordinary Sprout over `vector_get_direct` and `vector_mutset`. If a profile ever shows the shift dominating, that is the point to consider a `memmove` builtin — there is no measured case today.

Three things to know:

- **All five are total.** `remove` and `pop` return `Maybe a` — out of range is `Nothing`, like `mutvec_get`. `insert` returns `Bool`, `false` when the index is outside `[0, len]`; note `len` itself is in range, since inserting there is an append. `truncate` takes any `Int`: a negative `n` empties the vector and an `n` at or past the length has no effect. In every out-of-range case the vector is left untouched.
- **`truncate` and `clear` are O(len − n), not O(1).** Shrinking zeroes every slot it drops, so `clear` on a large vector is a full pass over the live region, and truncating to a *small* `n` is the expensive direction. Zeroing is what keeps spare capacity free of stale handles; if you are clearing a large vector every iteration of a loop, that pass is the cost to weigh.
- **Shrinking is in place**, like growth, so every copy of the handle sees the new length.

### Sorting a `MutVec`

`mutvec_sort(v)` (where `Ord a`) and `mutvec_sort_by(f, v)` (where `Ord k`) sort ascending, in place and stable. Each makes O(n log n) comparisons and allocates a comparator closure per call, plus one n-slot scratch vector when n > 16. `stdlib.sort`'s `sort` runs the same merge on a copy. `mutvec_sort_by` calls `f` twice per comparison, where `sort_by` computes each key once; for a costly key, sort `(key, value)` pairs. Measurements and the faster options not taken yet: [sorting-v0.md](sorting-v0.md).

If you find yourself repeatedly appending small fragments to a `String`, reach for `bytes.Builder` (collect fragments as `Bytes`, finalize once) or `mconcat` over a `List String` (one String allocation for any number of parts, plus an O(n) list copy). String interpolation with `` `pre${x}post` `` joins its parts in one allocation too.

