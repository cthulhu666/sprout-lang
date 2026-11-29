# Quotation, macros and staging (v0) — design

**Status:** parked, 2026-11-29 (design exploration of 2026-11-21). **Non-normative.** Nothing
here is in `docs/spec-v0.md`, so none of it is part of v0. Needs approval per stage before code.
Stage 1 comes after `docs/typed-template-holes-v0.md`.

---

## 1. Problem

Three things Sprout cannot do today, and one mechanism that covers all three:

1. **Translation.** A query written as a Sprout expression cannot be handed to a library as a tree.
   The only options are a `String` or a smart-constructor EDSL, which costs
   `and_(gt(age, lit(18)), active)` per call site (`docs/embedded-sql-v0.md` §5: no operator
   overloading, no GADTs).
2. **Macros.** Code that writes code at compile time. `deriving` is a closed, compiler-internal
   version of this (`stdlib/compiler/deriving.sprout`); `docs/deriving-v1-draft.md` §v2 already
   plans user functions of shape `ast.TypeDecl -> ast.InstanceDecl` run by the compiler.
3. **Staging.** Generating specialised code from data known later (a parser from a grammar, a
   kernel from a shape) and running it at native speed.

**Quotation** is the shared base: `quote e` makes a value that *represents* `e` instead of
computing it; `splice c` puts such a value back into a quote.

## 2. Goals and non-goals

**Goals**

- One type, `Code t`, for all three uses. A `Code t` built today can be translated, spliced by a
  macro, or (later) run — the producer does not pick the consumer.
- Typed: `quote e : Code t` when `e : t`; a well-typed quote yields well-typed code.
- Hygienic: no accidental capture in either direction.
- Inspectable, so translation (§1.1) is possible.
- Keywords, not sigils.
- **Runtime staging can be added later without breaking any program written against stages 1–2**
  (§6).

**Non-goals**

- Runtime staging itself (stage 3). Designed for, not built.
- Untyped token-level macros (Rust-style). They give up the type guarantee for flexibility Sprout
  does not need first.
- Compile-time I/O in macros.
- New syntax defined by users (reader macros, custom operators).

## 3. Prior art

Every row checked against the linked primary source on 2026-11-21.

| | Quote / splice | Typed? | Inspect? | Runs at | Cross-stage values | Scope extrusion |
|---|---|---|---|---|---|---|
| **Template Haskell** [1] | `[\| e \|]` : `Quote m => m Exp`; `[\|\| e \|\|]` : `Quote m => Code m a`; `$x`, `$$x` | both forms | yes, `Exp` has public constructors | compile time only; `runIO` allowed | `Lift` (`lift`, `liftTyped`), derivable | — |
| **MetaOCaml** (BER N153) [2] | `.< e >.` : `t code`; `.~e` | yes | **no** — "purely generative … cannot take it apart" | runtime: `Runcode.run : 'a code -> 'a` compiles and links back | persisted automatically (by value or by reference) | **dynamic** check since N101: splice/print/run of escaped code raises |
| **Scala 3** [3] | `'{ e }` : `Expr[T]`; `${ e }`; quote needs a given `Quotes` | yes | yes: quoted patterns and `quotes.reflect` | macros at compile time **and** `staging.run` at runtime — "using the same quotation abstractions" | static "level consistency": a local is usable only at its own level, else lift with `ToExpr` (`Expr(x)`) | **dynamic** check at splice |
| **F#** [4] | `<@ e @>` : `Expr<'T>`; `<@@ e @@>` : `Expr`; `%`, `%%` | both | yes: active patterns in `Quotations.Patterns` | runtime; FSharp.Core evaluates a subset (`LeafExpressionConverter.EvaluateQuotation`) | — | — |
| **Elixir** [5] | `quote do … end` (AST as plain data); `unquote` | no | yes, plain tuples | compile time (`defmacro`) | — | hygienic by default; `var!` opts out |
| **Rust** proc macros [6] | none; `TokenStream` in, out | no | tokens only | compile time, "the same resources that the compiler has" | — | — |
| **Zig** [7] | none; `comptime` interprets ordinary code | n/a | n/a | compile time | n/a | n/a |

Where they diverge, and what Sprout takes:

- **One type for macros and staging.** Scala 3 is the only one here that does both with one
  abstraction. That is the property §6 depends on. Taken.
- **Inspection vs. pure generation.** MetaOCaml forbids taking code apart, which makes its
  guarantees easy; TH, Scala and F# allow it, which translation needs. Taken: inspectable, but
  through a view (§4.4) so the representation stays private.
- **Cross-stage values.** MetaOCaml persists any value implicitly; Scala rejects a level-0 local at
  level 1 unless lifted. Taken: Scala's strict rule now. Relaxing it later accepts more programs;
  tightening it later would break them.
- **Scope extrusion.** MetaOCaml and Scala both check at run time; MetaOCaml calls replacing a type
  error with a dynamic one "regrettable". Sprout has effect rows, so it can rule extrusion out
  statically for pure splices (§4.3).
- **Where a macro may be defined.** TH: "only … if it is imported from another module"; Rust: a
  separate `proc-macro` crate; Scala: same project, by staged compilation; Elixir: the module
  must be `require`d first. Taken: TH's rule — it matches Sprout's module loader order.
- **Compile-time I/O.** TH (`runIO`) and Rust allow it; Zig forbids global runtime side effects at
  comptime. Taken: forbidden — macros are pure (`!{}`), so builds stay deterministic and cacheable.

## 4. Design

### 4.1 Syntax

Two new hard keywords, `quote` and `splice`, both prefix forms taking one expression:

```sprout
fn adults_over(min_age: Int) -> Code (User -> Bool) =
  quote (fn u -> u.age > splice lift(min_age))
```

A quote's **level** is one more than its context; a splice's is one less. Program text is at
level 0. `splice` at level 0 is a macro call (§5).

### 4.2 Typing

- `e : t` at level n+1 ⟹ `quote e : Code t` at level n.
- `c : Code t` at level n ⟹ `splice c : t` at level n+1.
- **Level consistency.** A local bound at level n is usable only at level n. Using a level-0 local
  inside a quote is an error; the fix is `lift(x)`, from class `Lift a` with
  `fn lift(x: a) -> Code a`. `Lift` instances for primitives, `List`, `Maybe`, tuples; derivable.
  **`Code` has no `Lift` instance**, and `deriving (Lift)` rejects a type with a `Code` anywhere
  in its fields (§4.3 needs this).
- Top-level functions, constructors and top-level `let` values are usable at any level; they are
  referenced by canonical qualified name (§4.5).
- **The quoted expression is pure.** `quote print("x")` is rejected; effectful code is quoted as a
  function, `quote (fn () -> print("x")) : Code (() -> Unit !{IO})`. This keeps `Code t` meaning
  "an expression of type `t`" with no hidden effect row.
- **"Pure" here is the strict rule spec §6 uses for top-level `let`:** the resolved effect must
  be empty, and an unresolved effect variable counts as not pure. The general rule (spec §7, "an
  unresolved effect variable is accepted") is too weak: `quote f(1)` with `f : Int -> Int !{e}`
  would pass and `e` could later be `IO`.

### 4.3 Splices are pure — and why that removes the extrusion check

The expression under `splice` must be pure in the strict sense of §4.2. Open code such as
`quote x` inside `quote (fn x -> splice f(quote x))` could leave its scope three ways:

1. **Through `f`'s return value.** It is spliced back in scope. Safe.
2. **Through an effect** — a ref, a channel, I/O (all `!{IO}` in Sprout). Closed by the purity
   rule. The strict rule matters: with the general one, an effect-polymorphic callback
   `k: Code Int -> Unit !{e}` passes as pure and the caller instantiates `e` at `IO`.
3. **As a constant inside the result** — `splice lift(quote x)` would embed the open term in the
   generated code. Closed by "no `Lift` for `Code`" (§4.2); without a primitive, nothing else can
   produce a `Code (Code a)` from an open term.

Premises 2 and 3 together give the corollary: every `Code t` reachable outside a splice is
**closed**. Stage 3's `run` therefore needs no `ClosedCode` type (§6).

Inside a splice body, open code is visible to `code_view`: a variable bound by an enclosing quote
shows as `Outer n` (the n-th enclosing quote binder), never as a name.

This is a claim the stage-1 implementation must test (§9), not a proof.

### 4.4 Representation and inspection

`Code t` lives in a new module `stdlib.code`. It wraps a private ADT, `CodeRep`, which is **not**
`typed_ast.TypedExpr`: that type has named binders, a `SourcePos` on every node and evidence
values, and linking it would pull `stdlib/compiler/` into every program that quotes. The compiler
lowers each quote, at the quote site, from `TypedExpr` into code that builds a `CodeRep`. A quote
with no splices becomes a constant; one with splices allocates a tree each time it is evaluated —
a predicate quoted inside a request handler costs one tree per request. Not measured yet.

`Code t` gets no `Eq`, `ToString` or `deriving` instances in stage 1. Adding one later is
compatible; choosing its meaning now would constrain what §6 row 2 lets stage 3 add.

Inspection goes through a small, stable view:

```sprout
fn code_view(c: Code t) -> CodeTerm
```

`CodeTerm` is an untyped public ADT: bound variables, `Outer n` (§4.3), literals, applications,
lambdas, binary and unary operators, field access, records and record update, constructors, `if`,
`match`, `let`, and references to globals. Forms that desugar earlier (templates, ranges,
comprehensions, `let..else`) appear as their desugaring. `do` blocks are rejected inside a quote:
a quoted expression is pure (§4.2). The list is closed, so a translator can match it
exhaustively. A translator walks `CodeTerm`; the `t` on
`Code t` already guaranteed the tree is well-typed, so the walk needs no GADT. Constructing code
goes through `quote`/`splice`/`lift` only — there is no `CodeTerm -> Code t`, so the type guarantee
cannot be bypassed.

### 4.5 Names and hygiene

- References to globals are stored as canonical qualified names (`stdlib.list.list_map`),
  resolved at the quote site. A user binding named `list_map` at the splice site cannot capture
  them.
- Binders inside a quote are stored without names (locally nameless). Concrete names are chosen
  only when code is printed, spliced into a program, or compiled. So `quote` needs no name supply
  and no compiler state: it is an ordinary pure expression that works the same at compile time and
  at run time.
- **Canonical names cannot be written in source** (spec §3: `demo.sealed.unseal(v)` is
  rejected). So `code_to_source` prints a self-contained module: one generated
  `import <module> as <fresh alias>` per referenced module, then the code using those aliases. A
  reference to a non-exported global cannot be printed that way, so `code_to_source` returns
  `Result CodeError String`. Splicing (stage 2) is unaffected: the compiler resolves canonical
  names internally.

### 4.6 Type classes inside a quote

`quote (xs == ys)` at a concrete type resolves its evidence at the quote site. Evidence is a tree,
not a name: at `List Int` it is `EvInstance "Eq" List [EvInstance "Eq" Int []]`, and lowering
assembles the dictionary per site (`lowering.sprout`). So `CodeRep` stores evidence trees, and
whoever compiles the code later rebuilds the dictionaries from them.

A quote that uses a method on a type variable carries a hidden level-0 dictionary parameter
(`EvForward`) at level 1. That covers `Code (a -> Bool)` and also any quote inside a `where C a`
function, e.g. `fn show(x: a) -> Code String where Lift a, ToString a =
quote to_string(splice lift(x))`. **Open question:** treat the dictionary as an implicit `lift`,
or reject such quotes in stage 1. Rejecting is the strict choice and can be relaxed later.

### 4.7 Implementation overview (stage 1)

- `lexer.sprout`: `quote`, `splice` in `is_keyword`.
- `parser.sprout` / `ast.sprout`: `QuoteExpr`, `SpliceExpr` nodes (an AST arity change, so
  `tests/` sweeps too).
- `infer.sprout`: a level on every local binding; the two typing rules; level-consistency
  errors; the strict purity check on quote and splice bodies, as a post-pass like spec §7 rule 8.
- A new lowering step: quote → `CodeRep` construction, splice holes filled at run time, constant
  quotes hoisted.
- `stdlib/code.sprout`: `Code`, `CodeRep`, `CodeTerm`, `code_view`, `Lift` and its instances,
  `code_to_source` (new printer work; `formatter.sprout` formats source text, not trees).
- Cost: compiler-source change, so a reseed and every compiler gate. Not estimated further.

## 5. Stages

**Stage 1 — quotes as values (translation).** `quote`, `splice` inside quotes, `Code t`, `Lift`,
`code_view`, and `code_to_source` (§4.5). No compile-time evaluation, no runtime support. This
alone serves `docs/embedded-sql-v0.md` design C (§7).

**Stage 2 — macros.** `splice` at level 0 evaluates its expression **during compilation** and
splices the result. Rules:

- The function called must come from an imported module, not the current one. Imports cannot form
  a cycle (the bundler rejects one), so this order is always well-founded.
- It is pure in the strict sense of §4.2; no compile-time I/O.
- The evaluator is the in-Sprout interpreter over `TypedExpr` planned for the REPL (`BACKLOG.md`,
  "In-Sprout tree-walking interpreter for REPL eval"). One evaluator, two users. **That item is
  unbuilt, so stage 2 is blocked on it.**
- `panic` is pure (spec §6), so a macro may panic or loop. The evaluator turns a panic into a
  diagnostic at the splice site and runs under a step budget; the compiler and the LSP process
  hosting it must survive both. Both are requirements on the interpreter item.
- Errors in spliced code point at the splice site and name the macro.
- **2b — declaration macros.** A `Decls` value and top-level `splice` producing declarations.
  User classes become derivable through a declaration macro registered by the class, in place of
  the `derive_impl` clause of `docs/deriving-v1-draft.md` §v2. The five built-in derivable
  classes keep the compiler's own emitter (`stdlib/compiler/deriving.sprout`): the prelude
  derives them for its own types and has no imports, and the compiler source uses them, so moving
  them onto macros would break the rule above and §8's bootstrap rule.

**Stage 3 — runtime staging. Out of scope.** `code_run : Code t -> t !{IO}`. Three possible
backends, none chosen: the stage-2 interpreter (cheap, slow — defeats most uses), an embedded LLVM
JIT (`BACKLOG.md`, "LLVM MCJIT/ORC JIT for REPL eval"; a large runtime dependency and a builtin
approval), or offline (`code_to_source`, then compile — MetaOCaml's print-to-file route).

## 6. Keeping stage 3 possible

Each rule below holds from stage 1. Stage 3 needs it, and it cannot be retrofitted without breaking
programs or the type guarantee:

| Rule (from) | Why stage 3 needs it | Cost of adding it later |
|---|---|---|
| One `Code t` for every use (§2) | a macro's code and a runtime-built code are the same value, so `code_run` accepts both | a second type splits every library in two |
| `Code t` abstract; inspection only by `code_view` (§4.4) | the runtime backend may need extra data in the value (environment, compiled cache) | changing a public representation breaks every consumer |
| Quote builds a pure value with no compiler state (§4.5) | quotes run in the program at run time, where there is no compiler context | an effect or context on `quote` would change every quoting signature |
| Globals by canonical name (§4.5) | a runtime linker resolves them against the running binary | textual names cannot be resolved after the fact |
| Strict level consistency + `Lift` (§4.2) | defines exactly which values cross stages | starting loose and tightening later rejects working programs |
| Strict purity + no `Lift (Code a)` ⟹ all outside code closed (§4.3) | `code_run` needs closed code; this gets it without a new type | — |
| Evidence stored as trees (§4.6) | the backend rebuilds composed dictionaries | a name-only reference cannot be expanded later |

Stage 3 may then **relax** two rules, each accepting strictly more programs: implicit persistence
of non-liftable values by reference (MetaOCaml's model; only meaningful in-process), and
effectful generators (MetaOCaml's let-insertion style), which would bring back a dynamic
extrusion check for the effectful case only. It will also need the binary to keep every global a
`Code` value names, including top-level `let` values with their initialised contents. Two passes
drop them today: `elim_unreachable` (`stdlib/compiler/dce.sprout`) removes declarations the entry
point cannot reach, and `specialise.sprout` retargets calls to specialised copies so the generic
version can become unreachable. The fix is a keep-alive root for every canonical name a quote
mentions; stage 1 can record the set at no cost.

## 7. Consumers

**Embedded SQL** (`docs/embedded-sql-v0.md`). Quotation and tagged templates do different jobs:

- A **tagged template** quotes text in *another* language. Sprout cannot type-check SQL text; a
  template only keeps holes apart from text, which is what injection safety needs. It stays the
  answer for SQL written as SQL (design B). Its open gap (§4: a hole arrives as `String`) is
  closed by holes that keep a class-constrained value — constrained existentials (spec §5.6)
  already provide the packing. That needs no quotation.
- **Quotation** quotes Sprout code. A predicate written as `quote (fn u -> u.age > splice lift(n))`
  is translated to SQL by walking `CodeTerm`. This is design C without its two costs: operators are
  Sprout's own, and the compiler has typed the quote, so no GADT is needed. It is the right tool for
  queries whose shape is decided at run time.

**HTML templates** (`docs/template-engine-v0.md`). Escaping by default is the same hole-vs-text
split as SQL, so typed template holes serve both. A stage-2 macro could also parse and check a
template at compile time instead of at run time.

**`deriving`** becomes a declaration macro (stage 2b).

## 8. Impact

- **Syntax:** two hard keywords. Spec §2 keyword list and `is_keyword` (`lexer.sprout`) change
  together.
- **Types:** levels in the checker; `Code t`; class `Lift`; the purity rule on splices.
- **Errors:** new diagnostics — level-0 local used in a quote (suggest `lift`), effectful quote
  (suggest quoting a function), effectful splice (including through an effect variable), `Lift`
  of a type containing `Code`, `do` inside a quote, macro from the current module, and a quote
  needing a forwarded dictionary (§4.6, stage 1).
- **Compatibility:** hard keywords have no deprecation path; renames land in the same change.
  `quote` is an identifier today in exactly one place, `examples/twelve_dollar_server/app/store.sprout`
  (`fn quote`); no current use of `splice`. Downstream repos (repbit, sprout-postgres,
  sprout-sqlite, uncharted-suns) to be grepped again at implementation time.
- **Bootstrap:** the compiler's own source must not use macros until stage 2 has been stable for a
  release; otherwise the seed fixed point depends on the interpreter.
- **Tooling:** the LSP must run stage-2 macros to type-check spliced code.

## 9. Tests (stage 1)

- Parser: `quote`/`splice` nesting, precedence with application and pipes.
- Typechecker success: `Code t` inference, nested splices, `lift`, globals inside quotes.
- Typechecker failure: each diagnostic in §8.
- Executable: `code_view` shape of representative quotes, including `Outer n` inside a splice;
  `code_to_source` output compiles as a module and its value has the quote's type;
  `code_to_source` of a non-exported reference returns an error.
- Hygiene: a quote referencing `list_map`, spliced where `list_map` is shadowed, still calls the
  global.
- Extrusion (§4.3): attempts to leak `quote x` out of a splice are rejected statically — through a
  ref, a channel, a closure, **an effect-polymorphic callback the caller instantiates at `IO`**,
  `lift(quote x)`, and a `deriving (Lift)` record holding a `Code`.
- Stage 2 (when it comes): a panicking and a looping macro each give a diagnostic at the splice
  site.

## 10. Spec and docs

Stage 1 lands with a new spec section (quotation, levels, `Code`), the keyword list, and an
`idiomatic-sprout.md` entry. `docs/embedded-sql-v0.md` §3 design C points here.

## References

1. GHC User's Guide 9.14.1, Template Haskell —
   <https://downloads.haskell.org/ghc/latest/docs/users_guide/exts/template_haskell.html>;
   `Language.Haskell.TH.Syntax` (template-haskell 2.24) —
   <https://hackage.haskell.org/package/template-haskell/docs/Language-Haskell-TH-Syntax.html>
2. BER MetaOCaml — <https://okmij.org/ftp/ML/MetaOCaml.html>
3. Scala 3 reference, Metaprogramming —
   <https://docs.scala-lang.org/scala3/reference/metaprogramming/macros.html>,
   <https://docs.scala-lang.org/scala3/reference/metaprogramming/staging.html>
4. F# code quotations —
   <https://learn.microsoft.com/en-us/dotnet/fsharp/language-reference/code-quotations>;
   `LeafExpressionConverter` —
   <https://fsharp.github.io/fsharp-core-docs/reference/fsharp-linq-runtimehelpers-leafexpressionconverter.html>
5. Elixir `quote/2` — <https://hexdocs.pm/elixir/Kernel.SpecialForms.html#quote/2>; macros guide —
   <https://hexdocs.pm/elixir/macros.html>
6. Rust reference, procedural macros — <https://doc.rust-lang.org/reference/procedural-macros.html>
7. Zig language reference, comptime — <https://ziglang.org/documentation/master/#comptime>
