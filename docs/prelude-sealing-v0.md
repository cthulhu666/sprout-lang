# Prelude sealing v0 — per-name constructor export for the prelude

Status: approved 2026-12-05 (draft 2, after design review). Unblocks ordmap-v0 stage 3 (§10, decided
2026-12-05: per-name export filtering for the prelude first).

## 1. Problem

spec-v0 §3.1: every prelude type's constructors are in scope in every file, with or without
`(..)`. The prelude is prepended, not imported, so no export map filters it (bundler.sprout:921
builds it as `ParsedModule("", …)`; `guard_prelude_value` :1893 checks only unexported fns and
lets). Any file can take apart or forge `Vec`, `Dict`, `Set` and `ListBuilder`:

```sprout
fn steal_raw(d: Dict Int) -> Map Int = match d with | Dict raw -> raw
fn forge() -> Dict Int = Dict(map_set(map_empty(), "k", 1))
```

(As written at approval. Since ordmap stage 3 A1 `Dict` is a tree and `Map` is gone, so the program
is `match d with | DictBin size _ _ _ _ -> size` and `DictBin(9, "k", 1, DictTip, DictTip)`; the
fixtures and `scripts/package_resolution_gate.sh` use that form.)

(docs/archive/collections-facade-soundness-analysis-2026-07-12.md §3B; BACKLOG P2 "`(..)` is
unenforced for everything the prelude declares"). Harmless today only because `Map` is opaque C.
Stage 3 of ordmap-v0 makes `Dict` a Sprout tree: a forged `DictBin 9 "z" v …` breaks order and
sizes and `dict_get` misses silently. `ListBuilder` (elements held reversed) documents the same
hole in its header comment (prelude.sprout:337-340).

## 2. Goals and non-goals

Goals: the prelude obeys §5.6.1 per name: `(..)` publishes a type's constructors to every file,
no marker keeps them private to the prelude. Seal `Vec`, `Dict`, `Set`, `ListBuilder`. Keep
`Maybe`, `List`, `Result` and the rest open. One generic error.

Non-goals: an import boundary for the prelude; any change to fn/let/extern privacy; hiding type
names; sealing `IntRange`, whose constructor the spec makes applicable (spec-v0 §8.3); defending
against a user file that claims a reserved stdlib module name by its path (already a non-goal,
spec-v0 :447-450).

## 3. Prior art (primary sources, fetched 2026-12-05)

| language | what is sealed, and where | how a trusted library reaches the internals |
|---|---|---|
| Haskell | `Prelude` exports `Maybe(Nothing, Just)` but `IO` without its constructor: one export list, per name ([Prelude.hs](https://github.com/ghc/ghc/blob/master/libraries/base/src/Prelude.hs)). `Data.Map` exports `Map` without `(..)` ([Strict.hs](https://github.com/haskell/containers/blob/master/containers/src/Data/Map/Strict.hs)) | a named `Data.Map.Internal` exporting `Map(..)`, no stability promise ([Internal.hs](https://github.com/haskell/containers/blob/master/containers/src/Data/Map/Internal.hs)) |
| Elm | default imports tagged per name: `typeOpen` for `Maybe`/`Result`, `typeClosed` for `String`, `Cmd`, … ([Imports.hs](https://github.com/elm/compiler/blob/master/compiler/src/Elm/Compiler/Imports.hs)); `Dict` is not a default import and exposes `Dict` without `(..)` ([Dict.elm](https://github.com/elm/core/blob/master/src/Dict.elm)) | none: core modules only |
| Rust | prelude re-exports `Option::{self, None, Some}` ([v1.rs](https://github.com/rust-lang/rust/blob/master/library/std/src/prelude/v1.rs)); `Vec` hides `buf`/`len` as private fields ([vec/mod.rs](https://github.com/rust-lang/rust/blob/master/library/alloc/src/vec/mod.rs)) | `pub(crate)`: visibility by named crate ([reference](https://doc.rust-lang.org/reference/visibility-and-privacy.html)) |
| OCaml | `option`/`list` built into the initial environment ([predef.ml](https://github.com/ocaml/ocaml/blob/trunk/typing/predef.ml)); `Map.S`'s `'a t` abstract in its signature ([map.mli](https://github.com/ocaml/ocaml/blob/trunk/stdlib/map.mli)) | — |
| Gleam | `Result`/`Bool` constructors in the prelude ([prelude.rs](https://github.com/gleam-lang/gleam/blob/main/compiler-core/src/type_/prelude.rs)); `pub opaque type` ([tour](https://tour.gleam.run/advanced-features/opaque-types/)) | — |

Reading: open sum types are open everywhere in all five. Haskell and Elm choose open or closed
per name at the default-import layer, which is what this design gives Sprout's `(..)`. In both,
though, the sealed collections live in their own modules, not in the prelude; Sprout keeps them in
the prelude (decided, ordmap-v0 §10). Trusted access goes by **name**, never by file location
(Haskell `.Internal`, Rust `pub(crate)`), so the exemption below is a named list.

## 4. Design

1. **Rule.** A prelude type's constructors are in scope in every file only when its declaration
   carries `(..)`. Without it they are private to the prelude: naming one outside the prelude, to
   construct or in a pattern, bare or as `prelude.Vec`, is an error. The type name stays in scope
   everywhere, in type positions and as `prelude.Vec`.
2. **Prelude.** Add `(..)` to `Maybe`, `List`, `Result`, `TemplatePart`, `StringTemplate`,
   `DivByZero`, `IntRange`, `ControlFlow` (8 of the 12 type declarations). `Vec`, `Dict`, `Set`,
   `ListBuilder` stay without.
3. **Bundler.** A new `PreludeNames.sealed_ctors: Set`: the constructors of every prelude type
   absent from the prelude's `ctor_types` (already parsed, bundler.sprout:921, unused).
   `guard_prelude_value` (:1893) and `qualify_var` (:1848, dotted heads) check it beside
   `unexported`, which this design leaves as it is. (Later, `source.prelude_internal_users`
   removes granted names from `unexported` per module, as `sealed_for` does for constructors:
   `docs/prelude-layering-v0.md`.) Inside the prelude the set is empty, as
   `prelude_seen_from` (:1375) does for `unexported`.
4. **Named exemption.** `source.sealed_ctor_users = [("stdlib.linvec", "Vec")]`, a list of
   (module, type) pairs next to `unsafe_pure_users` (source.sprout:316) and protected the same
   way: a listed module sees the constructors of the listed type unsealed, and every other sealed
   constructor stays sealed for it. Adding a pair is a reviewed edit. `stdlib.linvec` writes
   `Vec` only (`Vec(raw)` in `freeze`, `let Vec(raw) = v` in `from_vec`), so it cannot forge a
   `Dict`, a `Set` or a `ListBuilder`. After ordmap stage 3 the trusted base for `Dict`'s
   invariants is the prelude alone.
5. **Representation unchanged.** `representation_of` keeps returning `Published` for every
   prelude type, so the linear-publish field check (infer.sprout:8157) keeps applying to the
   prelude: no check is relaxed. Only the stated reason in spec §5.8 changes.
6. **Diagnostic.** One message for every sealed constructor, no per-type table:
   `` the constructor `Dict` is private to the prelude: `Dict` is declared without `(..)` ``.
   It goes through the existing private-name marker (source.sprout:405), with its own wording.
7. **Tools.** REPL completion (repl.sprout:337-362) gates prelude constructors on
   `surface_ctor_types`, its stated reason for the loose gate being gone. LSP hover and `:type`
   on a sealed name in a type position keep resolving it as the type, not as a private value
   (lsp_driver.sprout:267-272, compiler.sprout:314-336).
8. **Compiler-written names.** As for fns, the rule binds source text only. The compiler writes
   `Just`/`Nothing` (deriving), `Break`/`Continue` (ast.sprout:427-432) and `StringTemplate`
   parts (desugar_ctx.sprout:441), all of open types.

## 5. Impact

- **Syntax:** none. **Typing:** none: name resolution only; representation unchanged.
- **Breaks:** building or matching the four sealed constructors outside the prelude and
  `stdlib.linvec`. In this repo: `tests/stdlib/test_linear_wrap.spr:33` and
  `tests/conformance/type_error/linear_wrap_consume_borrowed.spr:10` (`Vec(raw)`; rewrite on a
  local wrap), `tests/stdlib/test_list_builder.spr:29-31` (forges `ListBuilder` on purpose;
  becomes a type_error fixture), `docs/persistent-array-v0.md:556`. Downstream repos are grepped
  for the four constructors before landing.
- **REPL/LSP:** completion stops offering sealed constructors; hover and `:type` on a sealed type
  name unchanged.
- **IR:** none expected; the seed changes only through prelude and bundler source.

## 6. Tests (failing first)

- type_error fixtures: construct and match each of `Vec`, `Dict`, `Set`, `ListBuilder`, from an
  entry file and from a named module; `prelude.Vec(…)` as a value and as a pattern; the §1
  `steal_raw`/`forge` program.
- Exemption width: `stdlib.linvec` compiles and its tests pass; a module on the list still gets
  `` `min_int` is private to the prelude`` (unless `source.prelude_internal_users` grants it that
  name, which `stdlib.linvec` is not), and still gets the sealed message for `Dict`, `Set`
  and `ListBuilder` (the exemption is per type); a stdlib module *not* on the list is rejected.
- Shadowing: a user module declaring or importing its own `Vec`/`Bin` constructor resolves to it.
- Type position: `prelude.Vec Int` and `Dict String Int` as types still check.
- Open types from a named non-stdlib module: `try`, `for`/`break`, a typed template, `Just`, `Ok`,
  `IntRange(1, 6, 4)`.
- REPL completion surface (test_repl_completion_surface.spr) and an `lsp_smoke.sh` hover on a
  sealed type name.

## 7. Spec, docs and comments

spec-v0 §3.1 (the asymmetry list; the "abstract wrap cannot live in the prelude" paragraph);
§5.6.1 (`:1522-1526`: the prelude's hidden-constructor error differs from a module's); §5.8's
"Published" sentence (`:2030-2032`) with `just lean-spec-snapshot` in the same commit (gates.md
§lean). Docs: guidelines.md:214, idiomatic-sprout.md:559, linear-publish-v0.md:21,64,120-129,
linear-wrap-v0.md:77, persistent-array-v0.md:310-311,556, non-empty-v0.md:96,
typed-template-holes-v0.md:85, module-surface-authority-v0.md:244-246,
constructor-namespacing-v0.md:348-354. Comments: prelude `ListBuilder`/`IntRange` headers,
ast.sprout:597,640, bundler.sprout:157-159,1378-1380,2304-2306, infer.sprout:8129,
test_list_builder.spr:8-12. BACKLOG P2 entry deleted; ordmap-v0 §10 points here. Specified: yes,
this changes normative §3.1 text.

## 8. Alternatives, by layer

- **Callers:** leave forging possible and document "don't" (ordmap-v0 §10 option 2): rejected
  2026-12-05; a forged tree fails silently.
- **Module layout:** move `Vec`/`Dict`/`Set` out of the prelude into modules (Elm, Gleam,
  Haskell): sealing by the normal `(..)` rules, but every file then imports them and the prelude's
  `vec_*`/`dict_*` move too. Larger break for the same guarantee.
- **Alias to a sealed module prepended before the prelude** (ordmap-v0 §10 option 3): sealing by
  module rules without moving names, but two names for one type in errors, and a new bundler
  prepend path.
- **Representation:** a hard-coded seal list in the compiler: `(..)` already says the same in
  source; a hidden rule.
- **Exemption by stdlib root** (draft 1): all of `stdlib/` (compiler, tui, http, …) becomes the
  trusted base, and a file claiming a stdlib module name by its path forges freely. The named
  list costs one line per user.

## 9. As built

- Openness is read from the `(..)` on the declaration, not from the export list:
  `parser.marked_type_names` scans the prelude's tokens, and `parse_prelude` passes the result as
  the prelude's `ctor_types`. The parser drops `(..)` before the AST, and `surface_ctor_types`
  means `export` and `(..)`, which would have sealed an unexported prelude `type T (..)` with a
  false message.
- `PreludeNames.sealed_ctors` is a `Dict` from constructor to its type, not a bare `Set`: the
  message names the type (§4.6), and a `Set` cannot carry it. Membership is the check.
- The marker is the existing `@prelude_private:` prefix with payload `<constructor>:<type>`
  (`source.mark_sealed_ctor`); `source.prelude_private_message` picks the wording by the payload
  shape. `qualify_var`, `guard_prelude_value` and the pattern path all read the one table.
- The REPL completion gate moved from the export set to `surface_ctor_types` for every module,
  not the prelude alone. The bundler already rejects `ns.Ctor` for a type without `(..)`, so the
  old gate offered names an importer could not write.
- Hover on a sealed type name in a type position answers null, as it does for `Maybe`, whose
  name is no constructor's. Hover reads the word as an expression, and before the seal `Dict`
  answered its constructor's scheme. `:type Dict` is refused with the §4.6 message.
- Three of the four sealed types name a constructor after the type (`Vec`, `ListBuilder`, and
  `Set`, now a `wrap`), so completion cannot tell those from the type name: both are offered. `Dict`
  has `DictTip` and `DictBin` since ordmap stage 3 A1, which the gate does hide. The completion
  test pins the gate on a stand-in module with a multi-constructor type.
- After ordmap stage 3 A1 the message for `Dict` reads `` the constructor `DictBin` is private to
  the prelude: `Dict` is declared without `(..)` ``: the constructor is named, and the type is the
  one that lacks `(..)`. `Set` is a `wrap` over `Dict Unit`, constructor `Set`, so its message
  is unchanged. The `type_error` fixtures `prelude_sealed_{dict,set}_{construct,match}` and
  `prelude_sealed_steal_and_forge` forge and match those constructors, as does `seal_case` in the
  package-resolution gate.
- `for`/`break` in §6 is `try`, a `ControlFlow` match and `Break`/`Continue` in the package-module
  fixture (`demo.open_prelude_types`): the language has no loop statement.
