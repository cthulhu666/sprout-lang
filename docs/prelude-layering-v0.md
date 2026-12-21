# Sharing prelude code with the standard library (proposal)

Status: **option E approved; mechanism and migration items 1 and 2 landed, 2026-12-21.**
`source.prelude_internal_users` grants `stdlib.math` `min_int` and `double_is_nan` (§5.3 item 2;
spec §3.1), and `stdlib.unicode.utf8` and `stdlib.compiler.source` the UTF-8 arithmetic (§5.3
item 1). Unblocks `String` comprehension sources (`docs/iterable-v0.md` §5.3, PR #1058).

## 1. Problem

The prelude is the bottom layer: every module sees it, and it imports nothing. Code that the
prelude and another stdlib module both need has two homes today, and both are bad:

- **A public prelude name.** It becomes API for every user program, forever.
- **A private copy in each place.** `docs/collections-surface-v0.md` states this as policy:
  "a function the prelude uses internally keeps a private copy there".

Cases in the tree:

| Code | Prelude | Elsewhere |
|---|---|---|
| UTF-8 scalar arithmetic: lead-byte width, scalar assembly, Table 3-7 second-byte bounds | none yet; `string_fold` (iterable-v0 1b) needs it | `stdlib.unicode.utf8` (`seq_length`, `cp2`–`cp4`, `second_lo*`/`second_hi*`), `stdlib.compiler.source` (`decode2`–`decode4`) |
| NaN test | private `double_is_nan` | `stdlib.math.is_nan`, same body |
| `INT_MIN` | private `min_int` | `stdlib.math.min_int`, same body |

The UTF-8 *drivers* are not copies of one another and stay apart. `utf8.decode_at` validates
`Bytes` against Table 3-7 and reports `Valid`, `Invalid k` or `Partial`.
`source.decode_codepoint_at` reads a `String` for the lexer. `string_fold` walks a `String`,
which is valid by construction. What they share is about ten lines of arithmetic, and that is
what needs one home.

## 2. Goals and non-goals

Goals: one home for code the prelude shares with named stdlib modules; no new public name; no
change for user programs; no weakening of the prelude's seals (`docs/prelude-sealing-v0.md`).

Non-goals: moving `Maybe`, `List` or `Result` out of the prelude; re-exports; sharing with
tests, `ide/` or packages outside the stdlib; the C runtime's UTF-8 code, which stays because
C cannot call Sprout and must validate every `String` (spec §4).

## 3. Prior art

| Language | Mechanism | Source |
|---|---|---|
| Haskell (GHC base 4.22) | `Prelude` is itself `NoImplicitPrelude` and imports `GHC.Internal.Base`, `GHC.Internal.Data.Maybe`, `GHC.Internal.Data.List` and others, re-exporting them. | [Prelude source](https://hackage.haskell.org/package/base/docs/src/Prelude.html) |
| Rust | `core` is "the dependency-free foundation of The Rust Standard Library"; std's prelude re-exports it. Inside a crate, "`pub(crate)` makes an item visible within the current crate"; "By default, everything is private". | [core](https://doc.rust-lang.org/core/index.html) · [visibility](https://doc.rust-lang.org/reference/visibility-and-privacy.html) |
| OCaml | `Stdlib` is compiled `-nopervasives -no-alias-deps` and names its submodules through module aliases (`module List = List`). | [stdlib/Compflags](https://github.com/ocaml/ocaml/blob/trunk/stdlib/Compflags) · [stdlib.ml](https://github.com/ocaml/ocaml/blob/trunk/stdlib/stdlib.ml) |
| Kotlin | "The `internal` visibility modifier means that the member is visible within the same module", a module being "a set of Kotlin files compiled together". | [Visibility modifiers](https://kotlinlang.org/docs/visibility-modifiers.html) |
| Sprout | Sealed constructors and `unsafe_pure` are granted to named stdlib modules by lists in the compiler (`source.sealed_ctor_users`, `source.unsafe_pure_users`). "Trusted access goes by **name**, never by file location" (prelude-sealing-v0 §3). | `stdlib/compiler/source.sprout` |

Two shapes. Haskell, Rust's `core`/`std` and OCaml put shared code below the prelude and
re-export it. Rust's `pub(crate)` and Kotlin's `internal` keep code where it is and widen its
visibility, always by an explicit marker on the item. Sprout already widens access by an
explicit, reviewed grant.

## 4. Options

Per layer (AGENTS.md rule 9):

- **Caller: keep the copies, pin them with a cross-check test.** No module change. Loses: the
  copies stay, and each new shared helper adds one more.
- **Runtime: decode in C through new externs.** One implementation in total. Loses: new
  builtins for code Sprout can express (Builtin vs Stdlib 4–6), and an extern call per scalar
  where `str_byte_at` is inlined.
- **Module system.** Options A to D below.

### A. Layer below the prelude, with re-exports

The Haskell and Rust shape. Needs re-exports, which Sprout lacks
(`docs/constructor-namespacing-v0.md`). The compiler finds prelude names by their bare
canonical name (`"Maybe"`, `"Cons"`, `"list_fold"`, `"__cm_Semigroup_append"`), which holds
only because the prelude's module name is `""`, and IR symbols are bare (`@list_fold`).
[Prelude name identity §4](prelude-name-identity-v0.md) rejected qualifying the prelude for
these reasons. A solves a bigger problem than this one.

### B. The prelude imports `no_prelude` leaf modules

Covers all three cases in §1, since the shared code is `Int`, `Double` and `Bool` arithmetic.
Loses:

- **The leaf's functions become public.** Any program can import `stdlib.unicode.utf8_core`;
  a module has no stdlib-only export.
- **`no_prelude` works on the entry file only.** `bundler.skip_prelude` reads the entry; an
  imported module's `no_prelude` line has no effect today. Per-module `no_prelude` is new
  module-system work.
- **The prelude is prepended, not walked.** `bundler.parse_prelude` gives it `Nil` import
  specs, so its imports need loader work and a reseed.

### C. Stdlib-wide internal prelude names, by location

Every unexported prelude `fn`/`let` becomes reachable from every module under the stdlib root,
as unexported prelude externs are. Rejected:

- 38 of the 122 unexported names are `dtree_*`, and several build a `Dict` with no order check
  (`dtree_insert_min`, `dtree_bin`). Prelude-sealing-v0 §8 rejected exactly this "exemption by
  stdlib root", and `is_stdlib_module` also accepts an entry file placed at a stdlib-shaped
  path (spec, Externs: "not defended against").
- It turns a typo into a silent rebind: a stdlib call to a deleted local helper falls through
  to a same-named prelude internal instead of failing.
- `scripts/package_resolution_gate.sh` asserts the opposite ("the exemption does not lift an
  unexported prelude fn").

### D. A second prelude file for shared code

A file prepended with module name `""`, whose functions are stdlib-internal. Explicit by
placement, no grammar change, bare symbols kept. Loses: every site that finds the prelude by
one path changes (`prelude_names`, `prelude_seen_from`, `extern_facts_of`, `skip_prelude`,
`repl.prelude_completion_names`), and access is still granted by file location.

### E. Named grants (recommended)

A list in the compiler, beside `sealed_ctor_users`:

```sprout
export let prelude_internal_users: List (String, String) =
  [("stdlib.unicode.utf8", "utf8_lead_width"), ("stdlib.math", "min_int"), …]
```

Module `M` may name unexported prelude `fn`/`let` `x` iff `(M, x)` is listed. Access goes by
name, as prelude-sealing requires. Each grant is a reviewed one-line edit. A granted function
is never public. A file deliberately placed at a granted module's path gets its grants, the
exposure `sealed_ctor_users` and `unsafe_pure_users` already accept
(`docs/unsafe-primitives-v0.md`).

## 5. Design (option E)

### 5.1 Semantics

Spec §3.1 changes from "An unexported prelude `fn` or `let` is private to the prelude" to:
private to the prelude, except that a stdlib module listed for a name in
`source.prelude_internal_users` may name it. Sealed constructors and `unsafe_pure` keep their
own lists.

**Type-system impact:** none. **Error messages:** unchanged. An ungranted reference still gets
`` `<name>` is private to the prelude``.

**Seal safety:** a granted name's signature mentions no sealed prelude type (`Dict`, `Set`,
`ListBuilder`; `Vec` except to `stdlib.linvec`). A test checks every entry
(`tests/stdlib/compiler/test_prelude_internal_grants.spr`, which parses the prelude, and also
fails a grant that names no unexported prelude `fn` or `let`). It is a test, not a bundler
check, because it compares two static files and so costs no compile time. Otherwise a grant
could rebuild what a seal forbids.

### 5.2 Compiler

- `source.prelude_internal_users`, a list as `sealed_ctor_users` is.
- `bundler.prelude_seen_from` removes a module's granted names from `unexported`, as
  `sealed_for` does for constructors. It already receives the module name.
- Stale comments: `prelude_seen_from`, `guard_prelude_value`.
- Gates: a bundler change. Reseed (DoD #9), then `just dod`. The grant mechanism must be in
  the committed seed before any module in the compiler's import closure uses a grant, since
  stage 1 is built from the seed. That closure is wider than `stdlib/compiler/`: it holds
  `stdlib.string` and `stdlib.unicode.utf8`. So migration item 1 lands after a seed that has
  the mechanism, never in the same commit.

### 5.3 Migration

Each is a small change after E lands:

1. **UTF-8 arithmetic. Landed.** Prelude internals `utf8_lead_width` and `utf8_cp2` to
   `utf8_cp4` (lead-byte width, scalar assembly from 2–4 bytes). `utf8_lead_width` is granted
   to `stdlib.unicode.utf8`, `utf8_cp2` to `utf8_cp4` to both it and `stdlib.compiler.source`.
   Their local copies are deleted. The Table 3-7 second-byte bounds stay in `utf8`: `decode_at`
   is their only user, so moving them dedups nothing. They move when a second user exists. The
   shared lead-byte width covers lead bytes only; what a non-lead byte (128–191, 248 and up)
   means stays with each caller.
   `utf8.seq_length` stays exported with its current results (`stdlib.string` and the TUI key
   decoder call it), now a wrapper. Each driver keeps its contract:
   `decode_at` its `Decoded` results, `decode_codepoint_at` its current acceptance (its leniency
   on leads 192–193 and 245–247 is unreachable for a valid `String`, but is not changed here).
   `string_fold` uses them too (stage 1b). Cost: `decode_codepoint_at` runs once per char
   literal (`parser.char_token_codepoint`), not per source byte; a microbenchmark and
   `--phase bundle` on 20k char literals moved by under 1%, within noise.
   The landing took two commits and two reseeds, as §5.2 says: grants first, callers second.
   Each commit changed the golden IR (the first added the unused prelude functions to programs
   that import `stdlib.unicode.utf8`).
2. **`math.is_nan` and `math.min_int`** call the prelude's (grants to `stdlib.math`).
3. Later shared helpers follow the same route. The collections-surface move of `vec_*` is
   decided in its own doc.

### 5.4 Tests

- A granted module names its grant: accepted. The same module names an ungranted internal:
  rejected with the existing message. An ungranted module, an application and a package:
  rejected.
- The `package_resolution_gate.sh` assertion (`stdlib.linvec` calling `min_int` is rejected)
  still holds, since `stdlib.linvec` gets no grant.
- A granted module's own top-level declaration of the same name still shadows the prelude's.
- Seal check: no grant's signature mentions a sealed type.
- Tests cannot name internals (they are not stdlib modules). A shared function is tested
  through its granted module's public API: the UTF-8 arithmetic through `utf8.decode_at`
  and `utf8.codepoints` (`tests/stdlib/test_utf8_decode.spr`), and through `string_fold`.
- UTF-8 agreement with C: every valid scalar (1,112,064) through `char_to_string` and back.
  It covers valid input only; rejection keeps its own tests.

### 5.5 Docs

Spec §3.1 (the sentence above); `docs/prelude-sealing-v0.md` §4 (the `unexported` set "is left
exactly as it is") and §6;
`docs/prelude-scope-v0.md` §0.1; the policy line in `docs/collections-surface-v0.md`;
`docs/compiler-internals.md` if it lists the grant lists.

## 6. Design invariants

| Invariant | Option E |
|---|---|
| No silent drop of a linear value | No typing change. |
| Failure is a value | No new failure. |
| No new process abort | None. |
| Explicit over implicit; one mechanism per job | Each grant is explicit. Stdlib-only access to prelude internals goes through one kind of list, now for constructors, `unsafe_pure` and functions. |
| Typical workloads | User programs see no change. |
| Measured performance | Migration item 1 measures the lexer; the grant itself changes no codegen. |

## 7. Compatibility

Every program accepted today is accepted after, with the same meaning: a reference reaches the
grant check only after local and import lookup miss, and today that is an error. A user
program gets no new name.
