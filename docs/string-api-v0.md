# String API: one surface, one visibility rule, one argument order (v0, 2026-12-02)

**Status:** end state (§3) approved 2026-12-02; stdlib access to prelude-private externs (§3.1)
decided 2026-12-02: option (a). Per-function order (§4) and migration (§6) approved 2026-12-02.
Steps 1 (#954), 2a (#956), 2b, 2c and 3 landed, in sprout and downstream. Step 3 is Rule 1
(#963), the floor removal (#959) and Rule 2.

**Spec impact:** changes spec §"Externs are outside the module system" and the spec section on the
`no_prelude` floor. Also changes `docs/guidelines.md` §6.

**Related:**
- `docs/stdlib-review-2026-12-02.md` §4 (PR #950), which raised this;
- [extern-visibility-v0.md](extern-visibility-v0.md), whose goal "prelude externs and the floor
  are exported implicitly" §3.1 reverses;
- [no-prelude-core-v0.md](no-prelude-core-v0.md), superseded by §3.2 once it lands;
- [collections-surface-v0.md](collections-surface-v0.md) R2.

## 1. Problem

Sprout has two string APIs with opposite conventions.

- **Overlapping pairs.**
  - Five are plain aliases: `str_len`/`string.length`, `str_slice`/`slice`,
    `str_concat`/`concat`, `str_char_at`/`char_at`, `str_starts_with`/`starts_with`.
  - `str_find` returns -1; `string.find` returns `Maybe Int`.
  - Inside `stdlib.string` and against the prelude: `str_byte_len`/`byte_length`,
    `split_words`/`words`, `char_to_string`/`string_from_char`.
  - `stdlib.bytes` exports `bytes_get(b, i)` and `bytes_slice(b, start, count)` beside `get` and
    `slice`.
- **The docs contradict each other.**
  - `stdlib/string.sprout`'s header and `stdlib/prelude.sprout` (around line 2258) chose to keep
    `str_*` "beginner-facing … globally reachable".
  - `docs/builtins-reference.md` says application code should use `stdlib.string`, and that
    `str_*` is reserved for `stdlib.*` modules.
- **Argument order.**
  - Guidelines §6 says `string`/`bytes` take the receiver first "throughout"; `join(sep, xs)` and
    `replace_all(from, to, s)` do not.
  - Receiver-first does not pipe. `|>` fills the last argument (spec §5.3), so
    `s |> string.starts_with("x")` runs `starts_with("x", s)` and compiles, both being `String`.
  - Every pipe into a multi-argument `string` function in the repo today targets `replace_all` or
    `join`, the two data-last ones.

## 2. Goals and non-goals

Goals:
- One string API for application code: `stdlib.string`.
- One extern visibility rule, with the prelude and floor exceptions removed.
- Data-last argument order for `stdlib.string` and `stdlib.bytes`, with deviations argued at
  their definitions.

Non-goals:
- **Qualifying exported externs.** Names declared `export extern fn` are still reached by bare
  name.
- **Prelude externs outside the string family.** `vector_*`, `map_*`, `ref_*`, `print_str`,
  `int_to_string` and the rest keep their visibility via an explicit `export`.
- **Other modules with receiver-first public functions:**
  - `stdlib.unicode.utf8`: `codepoint_at(b, i)`, `decode_at`;
  - `stdlib.math.bigint`: `test_bit`, `shl`, `shr`;
  - `stdlib.json`: `json_get_field`;
  - `stdlib.mutable`: `mutvec_*`.

  These get a BACKLOG entry. Guidelines §6 names them as not yet migrated instead of silently
  violating it.

## 3. End state

### 3.1 Rule 1: one visibility rule

An extern is private to its declaring module unless it is written `export extern fn`. The prelude
follows this like any module, with one addition: a prelude extern without `export` is also
reachable from every `stdlib.*` module (option (a) below).
- Every prelude extern outside the string family gains an explicit `export`.
- These stay private: `str_concat`, `str_len`, `str_slice`, `str_char_at`, `str_find`,
  `str_compare`, `str_starts_with_at_byte`, `str_byte_at` and `string_concat_many`. Users write
  `mconcat(xs)` instead of `string_concat_many(xs)`. `instance Monoid String` defines
  `concat_all` as `string_concat_many`; `mconcat` first copies the list through
  `foldable_to_list` (fold, then reverse), so it adds O(n) cons cells to the O(total size)
  concatenation (BACKLOG "`mconcat` and `string.join` copy a `List`"). Templates lower to
  it directly after bundling, which privacy does not affect. Elm
  (`concat : List String -> String`) and Haskell `Data.Text` (`concat :: [Text] -> Text`) keep
  this operation in their string module, not the prelude.
- `str_starts_with` is removed from the prelude. It is an ordinary `export fn`, not an extern,
  so (a) does not cover it.
  - Its 4 prelude uses (`dict_prefix_from`, `parse_exponent`, `parse_double`) call
    `str_starts_with_at_byte(s, 0, p)` directly.
  - `string.starts_with` calls that extern too, so it costs the same as today's
    `str_starts_with`.
  - Its 60 stdlib uses in 16 files become `string.starts_with` in step 1, in the same order.
    `regex.sprout` gains the import. They then flip in step 2 with the other `string` calls.
- `str_byte_len` and `str_slice_bytes` move from `stdlib.string` back into the prelude, without
  `export`, next to `str_byte_at`.
  - They are real primitives. One reads the string header in O(1); the other allocates a string
    from a byte range. Sprout can do neither without an O(n) scan or a round-trip through
    `Bytes`.
  - Their callers (`hex`, `json`, `log`, `unicode/lookup`, `uuid`, and the compiler's lexer path)
    reach them under (a) unchanged.
  - Commit 91c19d31 moved them out of the prelude to keep byte-level primitives out of the
    global namespace. Rule 1 makes the prelude no longer mean global, and private prelude
    externs keep that intent more strictly.

**How `stdlib.string` and other stdlib modules reach the private ones (decided: (a)).** A symbol
may be declared only once (`just check-extern-signatures`, `scripts/check_extern_signatures.sh`), and
the gate exists for a reason. A second copy of `str_find` with its parameter names swapped would
typecheck, because extern signatures match up to renaming (spec, "up to renaming"). So
`stdlib.string` cannot redeclare them. Users of these externs:

| Users | Sites |
|---|---|
| `stdlib.*` modules (compiler 207, others 82) | ~289 |
| tests | 465 |
| bench | 24 |
| examples | 10 |
| repbit | 25 |
| repbit-cards | 5 |

The `str_byte_at` and `str_starts_with_at_byte` callers have no `string.*` equivalent. They are
in `stdlib.json`, `stdlib.uuid` and the compiler's `source`, `iface_codec` and `bundler`, and
mostly rely on `ast_to_ir`'s direct-call unboxing of `match str_byte_at(…)`.

Options:
- **(a) Stdlib-internal.** A non-exported prelude extern is reachable from any `stdlib.*` module.
  - This is what `builtins-reference.md` already claims.
  - It matches Kotlin `internal` ("visible everywhere in the same module", a module being "a set of
    Kotlin files compiled together") and Rust `pub(crate)`.
  - Kotlin also lets the `test` source set see `main`'s internals, which would be the answer for
    tests that exercise the externs.
  - The compiler and stdlib keep calling `str_*` directly: no wrapper cost, nothing for the 289
    stdlib sites to migrate.
  - Also Go `internal/` ("only by code in the directory tree rooted at" its parent), Elm kernel
    code (`isKernel`: packages authored by `elm` or `elm-explorations`), Rust `core::intrinsics`
    ("should not be used outside of the standard library").
  - Closed. An import of `stdlib.*` resolves only under the stdlib root
    (`module_loader.sprout`, `stdlib_file`), but an entry file could declare `module stdlib.x`.
    The bundler now refuses `module stdlib` and `module stdlib.*` in any file outside the stdlib
    root, entry or imported; tests in §6 step 3.
- **(b) Named users list,** like `unsafe_pure_users` (`stdlib/compiler/source.sprout`). One
  declaration, reachable from listed modules. Finer-grained, but every new stdlib module that
  needs one is a reviewed edit, and the compiler alone is about 20 modules. Prior art: Java
  qualified exports (`exports jdk.internal.misc to` 16 modules), C# `InternalsVisibleTo`. In
  Sprout this suits `unsafe_pure`, where misuse breaks type soundness, better than `str_*`.
- **(c) Allow identical redeclarations,** with the gate tightened to match parameter names too.
  Every user module declares what it uses. This weakens the gate's guarantee, and the compiler
  would carry about 20 extern blocks. Prior art: OCaml `external`; `%string_length` is declared
  separately in `string.ml`, `bytes.ml` and `stdlib.ml`.

### 3.2 No floor

A `no_prelude` file starts with nothing in scope and declares the externs it uses.
- **Untested.** No current `no_prelude` file declares a floor name itself. The only `extern fn`
  among them is the fake `__priv_add`, and that fixture calls `print_str` through the floor. A
  passing fixture that declares all 14 floor names comes before the removal: `panic` (linear type
  variable), `to_double` (an intrinsic with no symbol), and a `Bool` result.
- **Compiler impact.** Removes `bundler.prelude_floor` and its type walk (`floor_type_names`
  through `prelude_floor`, about 100 lines with comments). The compiler-written names
  (`string_concat_many` for templates, `to_string`, `eq`) are inserted after bundling
  (`checker.sprout`), so they never meet the privacy guard.
- **Why the floor survey no longer decides.** `no-prelude-core-v0.md` §3 found that every
  surveyed language with a prelude opt-out has a floor. Sprout's floor was a fixed set because a
  `no_prelude` file had no other way to reach a runtime function. Spec §"Externs are outside the
  module system" now lets any module declare one, so the floor only saves a few lines in a mode
  meant for experts. Meanwhile it keeps the second exportedness exception that Rule 1 removes.

### 3.3 Rule 2: one string API

`stdlib.string` is the string API for application code. The prelude keeps the class-based
operations `++`, `<`/`compare`, `show` and `${…}`.
- No prelude `str_*` name is public.
- `stdlib.string` ends with no externs of its own. Landed.
  - `str_byte_len` and `str_slice_bytes` move to the prelude (§3.1).
  - `str_split_lines` and `split_words` stop being externs. In C they were one byte scan each
    (for `\n`; for ASCII space, tab, `\n`, `\r`) building a list of slices. In Sprout they are a
    byte loop plus `str_slice_bytes`, still O(n): `string.words`, and `string.split("\n", _)`
    (which `string_lines` builds on) for the lines. Both C functions and their
    `APPROVED_BUILTINS` entries are gone.
  - Their stdlib callers (3 compiler files; `tui/text` has a `split_words` of its own and is
    unaffected) call the `string.*` function, and so does uncharted-suns (#543). Timed first,
    on `infer.sprout` (753 KB), the largest compiler source: `--phase check` and `--emit-ir` end
    to end are within noise of the C version (medians 0.95 s and 2.1 s on a loaded machine);
    `lint` is about 8% slower.
- `stdlib.bytes`'s externs (`bytes_length`, `bytes_get`, `bytes_slice`, `bytes_from_utf8`) lose
  `export` and stay private to `stdlib.bytes`. Landed.
  - No other stdlib module calls them. Callers outside the stdlib (tests, uncharted-suns #542) moved
    to `bytes.length`, `get`, `slice` and `from_string`.
  - This also removes a public `bytes_get(b, i)` that would sit opposite `bytes.get(i, b)` after
    step 2.

### 3.4 Rule 3: data-last, with argued deviations

In `stdlib.string` and `stdlib.bytes`, the thing acted on goes last. A function whose operation
has an established operand order keeps it, with the reason written at its definition, as
`list_diff`, `list_append`, `safe_div` and `ord_*` already do.

## 4. Argument order, per function

Prior art (§5) splits by pipe direction. Languages whose pipe fills the last argument (Elm,
Haskell, F#, and OCaml's labelled functions) put the string last. Gleam, whose pipe fills the
first, puts it first. Sprout's pipe fills the last.

### 4.1 `stdlib.string`

| Function | Now | Proposed | Prior art | Sites |
|---|---|---|---|---|
| `take`, `drop` | `(raw, count)` | `(count, raw)` | Elm `left`/`dropLeft n s`; Haskell `take n t`; OCaml `take_first n s` | 30, 31 |
| `take_last`, `drop_last` | `(raw, count)` | `(count, raw)` | Haskell `takeEnd n t`; OCaml `take_last n s` | 7, 11 |
| `slice` | `(raw, start, count)` | `(start, count, raw)` | prelude `vec_slice(start, count, vec)`. OCaml `sub s pos len` is string-first | 89 |
| `slice_between` | `(raw, start, stop)` | `(start, stop, raw)` | Elm `slice i j s` (start and end index) | 19 |
| `find` | `(raw, needle)` | `(needle, raw)` | Elm `indexes sub s`; OCaml `find_first ~sub s` | 40 |
| `starts_with`, `ends_with` | `(raw, affix)` | `(affix, raw)` | Elm `startsWith`; Haskell `isPrefixOf`; OCaml `starts_with ~prefix s` | 406, 65 |
| `contains` | `(raw, needle)` | `(needle, raw)` | Elm `contains`; Haskell `isInfixOf`; OCaml `includes ~affix s` | 1108 |
| `strip_prefix`, `strip_suffix` | `(raw, affix)` | `(affix, raw)` | Haskell `stripPrefix p t` | 29, 10 |
| `split` | `(raw, sep)` | `(sep, raw)` | Elm `split sep s`; Haskell `splitOn`; OCaml `split_all ~sep s` | 80 |
| `split_once`, `rsplit_once`, `substring_after_last` | `(raw, sep)` | `(sep, raw)` | Haskell `breakOn needle t`; OCaml `split_first ~sep s` | 89, 19, 6 |
| `char_at` | `(raw, index)` | `(index, raw)` | **split:** Haskell `index t i` and OCaml `get s i` are string-first; Elm, F# and Gleam have none. Prelude `vec_get(index, vec)` is index-first | 8 |
| `char_at_or`, `byte_at_or` | `(raw, index, fallback)` | `(index, fallback, raw)` | prelude `vec_get_or(index, fallback, vec)` | 52, 21 |
| `repeat` | `(s, n)` | `(n, s)` | Elm `repeat n s`; Haskell `replicate n t`; F# `replicate count str` | 47 |
| `concat` | `(left, right)` | **keep** | Elm and Haskell `append a b`, OCaml `cat s1 s2`, Gleam `append(first, second)`: left operand first everywhere; same as `list_append` | — |
| `join` | `(sep, xs)` | keep | Elm `join`, Haskell `intercalate`, F# `concat`, OCaml `concat`: separator first | — |
| `replace_all` | `(from, to, s)` | keep | Elm `replace`, Haskell `replace`, OCaml `replace_all ~sub ~by s` | — |

Unary functions (`length`, `trim*`, `words`, …) are unaffected. 2167 call sites flip (including the 60 former `str_starts_with` sites from step 1), and 1852 of
those are `String`/`String` flips that still compile if missed.

### 4.2 `stdlib.bytes`

| Function | Now | Proposed | Sites |
|---|---|---|---|
| `get` | `(value, index)` | `(index, value)` | 77 |
| `get_or` | `(value, index, fallback)` | `(index, fallback, value)` | 123 |
| `slice`, `slice_between` | `(value, a, b)` | `(a, b, value)` | 107, 10 |
| `take`, `drop`, `take_last`, `drop_last` | `(value, count)` | `(count, value)` | 35, 32, 28, 16 |
| `find` | `(haystack, needle)` | `(needle, haystack)` | 18 |
| `find_from` | `(haystack, needle, start)` | `(needle, start, haystack)` | 9 |
| `find_byte_from` | `(hit, value, start)` | `(hit, start, value)` | 13 |
| `append`, `builder_append` | `(left, right)` | keep, as `string.concat` | — |

468 call sites flip; 27 of them (`find`, `find_from`) are `Bytes`/`Bytes` flips.

**How the sites were counted:** qualified calls through each file's own import alias, plus bare
calls after a selective import (`import stdlib.string (contains)`). The repos covered are this
one, repbit, repbit-cards, sprout-postgres, sprout-sqlite, sprout-db and uncharted-suns.
sprout-postgres sits in repbit's build through a symlink; it has 68 flipped `string` sites (48 `String`/`String`) and 96 `bytes` sites.

## 5. Prior art

Sources, read 2026-12-02:
- Elm: `elm/core` 1.0.5, `src/String.elm`;
- Haskell: `text` 2.1.5, `Data.Text`;
- F#: FSharp.Core `String` module docs;
- OCaml: 5.5 `String` API;
- Gleam: `gleam_stdlib` 1.3.0, `gleam/string`;
- Kotlin: visibility modifiers;
- Rust: reference, "Visibility and privacy".

- **Elm.** The string goes last everywhere except `join`, which takes the separator first.
  `startsWith : String -> String -> Bool` is documented as "the second string starts with the
  first".
- **Haskell `Data.Text`.** Pattern or count first, text last: `take :: Int -> Text -> Text`,
  `isPrefixOf`, `splitOn`, `replace needle rep haystack`. Exception:
  `index :: Text -> Int -> Char`.
- **F#.** The `String` module is small and puts the string last (`replicate count str`). Its
  examples pipe the string in (`"Do it!" |> String.replicate 3`). Most string operations are .NET
  methods instead.
- **OCaml.** `sub`, `get` and `cat` take the string first. The labelled functions take it last:
  `starts_with ~prefix`, `find_first ~sub`, `split_first ~sep`, `replace_all ~sub ~by`. So do
  `take_first n s` and `drop_first n s`.
- **Gleam.** The string goes first (`starts_with(string, prefix)`, `split(string, on)`), matching
  a pipe that fills the first argument.
- **Everywhere.** Concatenation takes its left operand first.

## 6. Migration

Each step is its own PR. Every step that edits `stdlib/` is reseeded, golden-IR-checked and
passes the full CI battery, not just `just dod`: `dod` skips task-io-smoke, the http_client and
argv smokes, and `compile-bench`, and these all hold flipped sites.

1. **Callers outside `stdlib.*` move from `str_*` to `string.*`, keeping the same argument
   order.** Landed in sprout in #954. It removes nothing: `str_starts_with` and
   `string.string_from_char` stayed until step 3, since downstream repos still called them.
   - This covers tests, bench, examples and the downstream repos.
   - It is a pure rename for every function except `str_find`. Golden IR can check it, and the
     rename cannot misorder arguments.
   - `str_find` (146 test sites, among others) becomes `string.find` returning `Maybe`. Each site
     is reviewed by hand against what its -1 branch meant. A rewrite like
     `str_find(ir, "x") < 0` → `!string.contains(ir, "x")` must keep the test's meaning.
   - Stdlib callers of `str_starts_with` (60 sites, 16 files) become `string.starts_with`, in the
     same order (§3.1). The other `str_*` stdlib sites stay as they are, under (a).
2. **Data-last for `string` and `bytes`, with a compile-time net across every repo.**
   - **2a, sprout.** Each flipped function gets a temporary name in the new order, and the old
     name is deleted. Every caller in the repo is rewritten to the temporary name. Landed: 20
     `string` and 11 `bytes` functions, 1256 sites.
   - **2b, downstream.** PRs migrate repbit, repbit-cards, sprout-postgres, sprout-sqlite,
     sprout-db and uncharted-suns to the temporary names. Until they land, those repos fail to
     compile, loudly; uncharted-suns CI tracks sprout master.
   - **2c, rename back.** A rename-only PR restores the names in sprout and downstream. Landed
     in sprout, with the docs in the new order.
   - **How the rewrite works.** It runs on the AST via the existing parser, or failing that on a
     lexer that skips string, char and template literals and comments. It refuses a call whose
     arity does not match. At least 94 `String`/`String` sites pass a literal containing `(`, `)`
     or `,`.
   - **Reviewed by hand:**
     - the 9 `_`-placeholder sites;
     - the files that use a selective import;
     - code generators that print calls inside string literals: `tools/gen_unicode_tables.sprout`
       (lines 319, 336 and 351) and `scripts/gen_p256_vectors.py:85`.
   - **Lint.** The `literal-haystack` rule flags a string literal in the last argument of
     `contains`, `starts_with`, `ends_with`, `find`, `split*`, `strip_*` and
     `substring_after_last`, reached through a `stdlib.string` import (`docs/lint-rules-v0.md`
     §9). A call with a literal first argument too is skipped; bind a real literal haystack to a
     name. `just lint` runs it, and it stays after 2c. Run it on every repo and every open
     branch: a branch that kept an old-order call through the whole window would compile after
     2c.
3. **Rule 1, Rule 2 and the floor removal:**
   - Landed. Spec and `bundler.sprout`, including the decided access path from §3.1. A file
     outside the stdlib root cannot declare `module stdlib` or `module stdlib.*`
     (`type_error/reserved_module_name*`, `package_resolution/app_reserved_module_import`). The
     `export extern fn unsafe_pure` rule moved to `tests/stdlib/compiler/test_unsafe_pure_declaration.spr`,
     since an entry file can no longer take `stdlib.unsafe`;
   - Landed. `export` marks on the prelude externs: all but the nine private ones (eleven since Rule 2);
   - Landed. `str_byte_len` and `str_slice_bytes` moved to the prelude; `str_split_lines` and
     `split_words` rewritten in Sprout and deleted from the runtime; `bytes_*` un-exported (§3.3).
     `str_byte_len` joins `prelude_extern_replacement` (`string.byte_length`);
     `str_slice_bytes` has no `string` form, so its message gives no replacement
     (`type_error/private_prelude_extern_byte_len`, `private_prelude_extern_slice_bytes`);
   - Landed. For a prelude-private extern, the private-extern diagnostic reads only
     "`str_find` is private to the prelude; use `string.find` from `stdlib.string`", with the
     replacement for each of the nine (`type_error/private_prelude_extern_reached`);
   - ~~the same-signature check also compares parameter names, in order~~. Dropped 2026-12-03:
     all callers are in our repos, tests catch most swaps, and externs keep moving into Sprout.
     A copy with swapped same-typed parameters (`str_find(needle, haystack)`) still compiles
     and runs backwards;
   - Landed. `to_double` has no C symbol. A file's own declaration reaches the same name-keyed
     intrinsic in `ast_to_ir`; `run/no_prelude_declares_externs` proves it;
   - Landed. `stdlib/repl.sprout` `prelude_completion_names` offers only the exported prelude
     externs, pinned by `tests/stdlib/compiler/test_repl_completion_surface.spr`;
   - Landed. `scripts/package_resolution_gate.sh`: `app_prelude_extern_reachable` keeps
     `vector_length`, and `app_prelude_extern_private` expects the new message for `str_len`;
     `app_no_prelude_floor_extern` is now `app_no_prelude_undeclared_extern`;
   - Landed. The 22 `no_prelude` files: 13 gain 1–5 `extern fn` lines; the 7 floor tests are
     deleted or rewritten as nothing-in-scope tests;
   - Landed. Tests and benches that exercise a primitive itself redeclare the extern with the
     prelude's signature (the rest use `string.*`). Step 1 left them on the private names on
     purpose:
     `test_mconcat` (compares `mconcat` with `string_concat_many`), `test_prelude_name_identity`,
     `test_unboxed_just_literal_runtime`, `test_match_tuple_scrutinee` and
     `compiler/test_unboxed_maybe_shadow` (the unboxed `match str_char_at(…)` path), and the
     line-pinned `bind_census` canaries (`canaries.spr`, `collide/dep.sprout`, re-pinned);
   - Landed. `str_starts_with` and `string.string_from_char` removed, with the latter's
     stdlib-reference entry. No downstream repo called either;
   - Landed. Floor comments in `ast.sprout`, `parser.sprout`, `source.sprout` and
     `compiler.sprout`, and the old-visibility-rule comments in them, the prelude's string-extern
     comment and the `stdlib/string.sprout` header.

   This step needs no 2-step bootstrap, because step 1 leaves no compiler source calling a
   now-private name from outside `stdlib.*`.

## 7. Impact

- **Syntax:** none.
- **Typing:** none.
- **Visibility (spec §"Externs are outside the module system"):**
  - Rule 1 replaces the prelude and floor exceptions.
  - A prelude extern without `export` is reachable from `stdlib.*` modules only.
- **`no_prelude` (spec):** the floor is removed; such a file declares what it uses.
- **Errors:**
  - A prelude-private extern gets the error with a `string.*` hint.
  - A program that used `str_find`'s -1 must handle `Nothing` instead; rewriting the name alone
    is not enough.
- **Compatibility:** breaking for application code that calls `str_*`, `string_concat_many`,
  `string_from_char`, the `bytes_*` externs, or any flipped `string`/`bytes` function. All known
  callers are in this repo and the six downstream repos §6 migrates.

## 8. Tests

- **Step 1:** the full suite. Golden IR changes only by call renames (`str_starts_with` →
  `string.starts_with` or `str_starts_with_at_byte`, `string_from_char` → `char_to_string`),
  example strings moved to templates, and renumbering.
- **Step 2:**
  - a pipe test for each flipped function (`s |> string.starts_with("x")`);
  - `test_string.spr` and the `bytes` tests rewritten for the new order;
  - one test per argued deviation (`concat`, `join`, `replace_all`, `append`) that pins its
    order.
- **Step 3:**
  - Landed. type_error: an app calling `str_len` gets the private-extern error with the
    `string.length` hint;
  - Landed. run: a `stdlib.*`-internal caller still works (under option (a)): the whole stdlib
    and compiler call the private externs;
  - Landed. type_error: `module stdlib.*` in an entry file; package_resolution: in an imported
    package file, and a package module reaching a private prelude extern;
  - Landed. run: a `no_prelude` file declaring all 14 former floor names itself, `to_double`
    included;
  - Landed. type_error: a `no_prelude` file calling `print_str` without declaring it;
  - Landed. package_resolution: `app_no_prelude_floor_extern` inverted;
    `app_prelude_extern_reachable` keeps the exported `vector_length`;
  - Landed. Rule 2: `test_string_words` (tabs, CR, LF, runs, UTF-8) and
    `test_string_split_newline` (trailing newline, CRLF, lone CR, UTF-8) pin the splitters. Both
    were run against the C functions first, case by case, before it was deleted. The C-side
    `str_strings` cases for the two went with them;
  - Landed. type_error: an app calling `str_byte_len` gets the `string.byte_length` hint, and
    `str_slice_bytes` the no-public-form message;
  - Landed. The `bytes_*` externs are private: the REPL completion and module-surface tests use
    `stdlib.mutable`'s exported extern where they used `bytes_length`, and
    `test_repl_completion_surface` checks `bytes_length` is not offered to an importer.

## 9. Docs

- `docs/spec-v0.md`:
  - §"Externs are outside the module system";
  - §`no_prelude`;
  - the examples around lines 1726 and 2748 that call `str_len`.
- `docs/guidelines.md` §6: carve-out removed; deviations and not-yet-migrated modules named.
- `docs/builtins-reference.md` (string section) and `docs/stdlib-reference.md` (the
  `stdlib.string` signatures).
- `docs/idiomatic-sprout.md`.
- The `stdlib/string.sprout` header and the prelude comment around line 2258.
- `docs/extern-visibility-v0.md` and `docs/no-prelude-core-v0.md`: superseded notes.

## 10. Open questions

1. ~~§3.1: the access path for stdlib modules~~ — decided 2026-12-02: (a), stdlib-internal.
2. ~~`char_at`, `char_at_or`, `byte_at_or`, `bytes.get`, `bytes.get_or`: index or value
   first?~~ Decided 2026-12-02: index first, as `vec_get`/`vec_get_or`/`dict_get`; no
   deviation. Haskell `index t i` and OCaml `get s i` go the other way (subscript order).
3. ~~`string_concat_many`: exported or private?~~ Decided 2026-12-02: private
   (stdlib-internal); users write `mconcat` or templates. Step 1 migrates its 37 sites outside
   the stdlib (examples 13, tests 20, bench 4), and `idiomatic-sprout.md` (lines 555, 776)
   drops it.
4. ~~`char_to_string` vs `string.string_from_char`~~ Decided 2026-12-02: `string_from_char` is
   removed. Its 25 sites move to `char_to_string` or `to_string` in step 1; the definition goes
   in step 3. `char_to_string`
   stays with `int_to_string` and `double_to_string`. Elm keeps all three conversions in
   `String` (`fromChar`, `fromInt`, `fromFloat`); whether Sprout's `*_to_string` family moves is
   out of scope.
