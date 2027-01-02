# Language Server Roadmap

This document outlines a pragmatic plan for adding a Sprout language server for
editor and IDE support.

> **Status (2026-05-26): partially superseded.** A minimal LSP layer landed
> as **sproutd M4** in `stdlib/compiler/lsp_driver.sprout`: handles
> `initialize`, `textDocument/didOpen|didChange|didClose|hover`, full-sync
> document state, and stub completion. Launched via
> `build/sproutd --lsp <stdlib_root>`. The remaining "Python file map" near the
> bottom of this doc (`sprout/lsp_server.py`, `sprout/diagnostics.py`, etc.)
> is **obsolete** — those files never shipped; the LSP is implemented entirely
> in `stdlib/compiler/lsp_driver.sprout` on top of the existing self-hosted
> compiler API (`stdlib/compiler.sprout`). The same applies to every other
> Python reference below (§4 "reuse the existing Python implementation", §11
> "Build the Server in Python First" and its premise "the compiler is already
> written in Python"): the compiler was self-hosted and the Python pipeline
> removed in May 2026, so those are historical rationale, not live advice.
>
> **Status (2026-08-17): measured, and two claims below were wrong.** The server is now
> driven by `scripts/lsp_smoke.sh` (`just lsp-smoke`) with real framed messages. Its pure
> helpers were already unit-tested (`tests/stdlib/compiler/test_lsp_driver.spr`), but
> nothing had ever exercised the **transport**: no test and no recipe ran `--lsp`, so the
> protocol behaviour was known only by hand-driving the binary. What that run established:
>
> - **Diagnostic positions are already precise and per-diagnostic.** The old claim
>   "full-range first-error only" was wrong. The actual defect is narrower: `diag_range`
>   sets `end == start`, so every range is zero-width.
> - **`compiler.type_of_in_source` exists** (`stdlib/compiler.sprout`), contradicting the
>   in-file comment that said hover was blocked on it. Hover is unwired, not unblocked.
>   (Later correction: it exists, but it is the wrong door — see the hover entry below.)
> - `initialize` now advertises **only** `textDocumentSync`. It previously claimed
>   `hoverProvider` and `completionProvider` while returning null and `[]` — an editor
>   renders that as a broken feature rather than an absent one. Each capability goes back
>   in the change that wires its handler, and the smoke gate asserts that implication.
>
> Open follow-up work:
>
> - widen diagnostic ranges past zero-width (a token's extent; full spans need §5.1)
> - ~~definition~~ **done**: `compiler.declaration_position` over the shared
>   `ast.decl_value_scopes` + `ast.decl_type_names` authorities; resolves same-file,
>   qualified cross-file, and selectively-imported names, including an effect operation or
>   class method named through its imported label or class (`bundler.selective_import_binds`).
>   Locals and parameters are out of scope — no position is recorded for them
> - ~~hover~~ **done**: `compiler.type_of_expr_in_source`, and note the API — **not**
>   `compiler.type_of_in_source`, despite the name. That one is a `declare` into the C
>   runtime which talks to a co-process launched as
>   `sproutd --analysis-service <stdlib_root>`, a command line carrying **no package
>   roots**, so hover routed through it would fail on precisely the projects whose
>   diagnostics succeed. The mechanism lives once in `compiler.sprout`; the analysis
>   service calls it instead of keeping its own two copies
> - ~~hover reported every nullary effectful function as pure~~ **done**: a bare name now
>   answers with the `Scheme` the env holds under *its own key*, and only a non-name
>   expression is typed. Typing a name types a **reference** to it, and referencing a
>   value is pure, so a declared effect living only on the `Scheme` was lost — which is
>   every zero-parameter function, since it had
>   no arrow to carry the effect (`types.scheme_effect_suffix`; a nullary function has had
>   one since the 2026-09-08 `TThunk` change). Every `main` in the tree
>   hovered as plain `Unit`. Not hover-only: the REPL's `:type` and the analysis service
>   read the same function. Measured on the real server, `fn main() -> Unit !{IO}` before
>   and after: `Unit` → `Unit !{IO}`
> - ~~a constrained name could not be asked about at all~~ **done**: the question was a
>   synthesized top-level `let`, so it answered to the rules a top-level `let` answers to —
>   including `infer.let_dict_ambiguity_msg`, which rejects one that generalizes a type
>   variable it needs a class dictionary for. Right for a module, wrong for a question:
>   `:type minimum` answered "a top-level binding holds a single value, so the instance
>   cannot be picked per use", describing a binding nobody wrote, and every constrained
>   prelude name (`minimum`, `maximum`, `min_by`) was unaskable — evaluating one was an
>   error rather than the `<fn: …>` display that already existed for it. A bare name is
>   now answered from its own scheme. A same-file constrained name never hit this — every
>   reproduction references a name from another module
> - ~~the type question answered to a module binding's rules~~ **done**: the expression is
>   parsed alone, its names resolved in the buffer's scope
>   (`bundler.bundle_source_with_question`), and typed after the buffer's declarations
>   (`infer.typecheck_question`), never appended to it. The value restriction, the
>   one-dictionary rule and linearity no longer apply, and no name is reserved. A skolem
>   and an open dictionary are still refused, since neither has a type to report: Sprout
>   infers no `where` clause, so `:type \xs -> minimum(xs)` is refused. A class method at
>   an open type (`\x -> to_string(x)`, `pure(1)`) has no dictionary argument to mark it,
>   so the question also passes the dispatch verifier
>   (`verify_dispatch.verify_question`). The type carries the expression's effect:
>   `print("hi")` is `Unit !{IO}`, where it read `Unit`. Eval asks the same way: it adds
>   a `main` around the parsed expression to the buffer (`compiler.compile_question_ir`)
>   instead of appending source text, so a linear value can be evaluated and a buffer
>   with its own `main` is refused as a duplicate
> - ~~a rendered scheme dropped its constraints~~ **done**: `types.scheme_to_string` now
>   emits the `where` clause, so `minimum` reads `forall a b. a b -> Maybe b where
>   Foldable a, Ord b` instead of `forall a b. a b -> Maybe b` — a higher-kinded
>   application with nothing to explain it. Head tokens decode against the *renamed*
>   binders, so the clause names the variables the type does. Only the quantified branch
>   renders it: a monomorphic scheme's rendering is sniffed by
>   `analysis_service_driver.eval_main_for` for a trailing effect, and a constraint on
>   a concrete head is already discharged
> - ~~a class method dropped its constraints too~~ **done**: the clause above renders
>   `Scheme`'s constraint list and a class method's is empty — nothing fills one, and its
>   calls dispatch off the `@class:` marker instead — so `fmap` still read
>   `(b -> c) -> a b -> a c` while `map`, an ordinary function over the same class, read
>   `(a -> b) -> c a -> c b where Functor c`. `compiler.env_scheme` now recovers the clause
>   from the marker for display only; the same list is read by
>   `infer.inject_constrained_fn_dicts_via_field` at call sites, so a method must not carry
>   one in the env. The head is POSITIONAL, so it survives whatever the binder is renamed to
> - ~~a rendered variable was not the one the author wrote~~ **done**: `build_var_rename`
>   lettered every binder a, b, c… by its position in `scheme_vars`, but that list is
>   assembled differently per declaration kind — a class method's class parameter is
>   prepended (`infer.register_class_method`) and a constructor's come from the type
>   declaration (`infer.register_one_ctor`). So `fmap` read `(b -> c) -> a b -> a c where
>   Functor a` while `map`, the same class, read `(a -> b) -> c a -> c b where Functor c`;
>   and `Ok`/`Err` disagreed about what `Result a b` named. Only a `$t` binder is renamed
>   now — `$` cannot open a user identifier, so the test is exact — and a generated one
>   skips any letter a source binder already spells. Matches GHC, which prints
>   `fmap :: Functor f => (a -> b) -> f a -> f b`. Effect variables still leak `$e14`
>   (BACKLOG)
> - ~~unimplemented methods~~ **done**: every JSON-RPC *request* now gets a reply
>   (`-32601` when the method is not implemented); notifications stay silent. It used to
>   end in `else ()`, dropping requests too. A real client sends four such methods on the
>   first file it opens, so the minimal smoke conversation was hiding it — drive the
>   server with a realistic exchange, not a hand-written minimal one
> - ~~server is invisible~~ **done**: `window/logMessage` on `initialize` reports the
>   stdlib root and package roots in effect, so the IDE's own log shows the server the way
>   it shows every other one. Before this, answering "is it even running?" needed `ps`
> - wire the remaining three whose compiler API already exists: formatting
>   (`formatter.format_source`), document symbols (`symbol_inventory_in_source`),
>   completion (`complete_in_state`). The same caution applies to each — check whether
>   the API is in-process or across the analysis-service fork
> - ~~hold a cache in `LspState`~~ **done**: a `bundler.LoadEnv` lives for the session, so
>   imports and the prelude are parsed once instead of per request. Measured on the real
>   server: first check 0.25s, every later full re-check 0.04s — against 0.08s and 0.08s
>   before, when each hover built a fresh cache. **No longer so:** on 2027-01-02 a repeat
>   check took 0.48 s to 2.79 s of CPU, about what a first one does
>   (`docs/ide-highlight-diagnostics-v0.md` §3). Invalidation is by construction rather
>   than by policy: the edited buffer goes through the LoadEnv's source OVERLAY, and
>   overlay paths are never memoised
> - ~~the LSP typechecked differently from the compiler~~ **done**: `compile_source_*` now
>   bundles, sharing `check_bundled` with `--phase check`. It used to build an environment
>   of imported schemes — a second answer to the same question, which on the example corpus
>   produced a false `Vec vs List`, unknown imported constructors, unresolved qualified
>   names, and one file whose check never terminated and wedged the whole session. Guarded
>   by `scripts/front_end_agreement.sh` in `just test`. **Message shape changed on this
>   path**: a syntax error now reads `bundle: Parse error in <path>: …` rather than
>   `parse: …`; positions are unchanged and still in original-file coordinates
> - ~~package roots~~ **done**: `sproutd --lsp <root> --package-root <dir>` (repeatable);
>   resolution goes through the same `resolve_module_path` the bundler uses
> - workspace-wide symbol search, rename
>
> §2 and §11 below predate self-hosting and describe reusing the original host-language
> implementation; that is historical context, not a plan.
>
> The high-level direction below remains valid.

Status:

- This is an implementation-planning document.
- It does not change the normative language contract.
- Any language-server support shipped from this plan should be labeled
  experimental until the feature set and protocol surface stabilize.

## 1. Problem Statement

Sprout already has the core ingredients needed for IDE support:

- tokenizer
- parser
- module loader
- typechecker
- formatter
- `sprout.analysis_completion_backend` for completion helpers

However, those pieces are currently optimized for batch CLI execution and
human-readable diagnostics. A language server needs:

- persistent workspace state
- in-memory handling of unsaved editor buffers
- structured diagnostics with precise source ranges
- symbol and type queries at arbitrary positions
- incremental re-analysis after edits
- an LSP protocol adapter

The main gap is not parsing or type inference. The main gap is turning the
compiler pipeline into a persistent analysis service.

## 2. Goals

- Reuse the existing Python implementation where practical.
- Keep language-semantics changes out of the language-server project.
- Deliver a useful MVP quickly.
- Make diagnostics, hover, and definition quality good enough to be trusted.
- Build internal APIs that remain useful even if the transport or editor
  integration changes later.

## 3. Non-Goals

- No language-surface expansion as part of the language-server effort.
- No native-backend integration requirement for the MVP.
- No requirement for full fine-grained incremental type inference in the first
  milestone.
- No commitment to shipping every advanced LSP feature before an initial
  release.

## 4. Proposed Architecture

The implementation should be split into four layers.

### 4.1 Analysis Layer

Add a reusable compiler-service layer, for example split backend modules such
as `sprout.analysis_snapshot_backend` and `sprout.analysis_execution_backend`,
with `sprout.analysis` kept as a compatibility facade:

- accepts source text and file/module context
- parses and typechecks programs
- returns structured diagnostics
- returns symbol metadata and definition locations
- returns inferred type information for queried nodes
- exposes formatting and completion helpers

This layer should be callable from tests, the CLI, REPL integrations, and the
language server.

**The LSP front-end calls the compiler in-process — it does not use the REPL's
analysis daemon.** `sproutd --lsp` invokes `stdlib/compiler.*` directly, in the same
process; it never talks to the forked analysis-service daemon that the interactive
REPL uses for its transport. The consequence for where to invest: work on the
daemon transport benefits the REPL only, whereas work on the shared *compiler core*
(this Analysis Layer) compounds across REPL + daemon + LSP. Prioritize the shared
core.

### 4.2 Workspace Layer

Add a workspace/document manager, for example `sprout.workspace`, that:

- stores open-document contents
- resolves imports against editor buffers first and the filesystem second
- tracks module dependencies
- invalidates and recomputes affected analysis results on change
- indexes exported names, types, constructors, and modules

This is the main stateful layer needed to avoid re-running the entire compiler
pipeline on every LSP request.

### 4.3 Protocol Layer

Add an LSP-facing module, for example `sprout.lsp_server`, that:

- handles JSON-RPC/LSP message flow
- converts file URIs to workspace paths
- translates editor positions to internal spans and back
- publishes diagnostics
- answers hover, definition, completion, and formatting requests

This layer should remain thin. It should not own core semantic logic.

### 4.4 Source Metadata Layer

The existing AST and diagnostics machinery should be upgraded so that:

- relevant nodes carry full source spans, not just ad hoc line and column data
- identifiers and declarations can be linked reliably
- diagnostics carry machine-readable ranges and optional related locations

This is the key prerequisite for high-quality editor features.

## 5. Required Refactors in the Current Codebase

### 5.1 Standardize Source Spans

Current state:

- tokens carry line and column
- AST nodes can receive location attributes dynamically
- most code paths do not preserve full start/end ranges

Needed:

- introduce a `Span` model or equivalent start/end range representation
- attach spans to declarations, expressions, patterns, type expressions, and
  import clauses
- preserve spans through parse, name resolution, and typechecking

Without this, hover and go-to-definition quality will remain fragile.

### 5.2 Introduce Structured Diagnostics

Current state:

- parser, module-loader, and typechecker failures are largely surfaced as
  formatted exception strings

Needed:

- a shared diagnostic model with severity, message, primary range, and optional
  related locations
- adapters from existing error paths to that diagnostic model
- preservation of current human-readable error quality for CLI output

The CLI can still print readable messages, but the internal representation
should stop being string-only.

### 5.3 Build Symbol and Definition Metadata

Current state:

- `sprout.analysis_snapshot_backend` now owns `symbol_locations_in_source(...)`
  and `symbol_metadata_in_source(...)` for top-level declarations and explicit
  imports in a single checked snapshot, including definition-site locations for
  imported symbols when the provider declaration is available in the checked
  module bundle
- `sprout.analysis_snapshot_backend` also owns
  `structured_diagnostics_in_source(...)` with severity/stage/location records,
  while the builtin-facing diagnostics query still uses the older tuple bridge
- `sprout.analysis` remains a compatibility facade over those snapshot helpers,
  which is enough for early symbol indexing experiments, but not yet for
  locals, full definition links, or range-accurate editor features

Needed semantic information includes:

- local bindings
- top-level declarations
- imported names and their origin modules
- type constructors
- exported module members
- later, class and instance metadata

This likely means creating explicit symbol-table/index structures instead of
reconstructing definitions from raw syntax on demand.

### 5.4 Make Module Loading Workspace-Aware

Current state:

- module loading is primarily filesystem-oriented

Needed:

- support for unsaved editor buffers
- import resolution that can read from open documents
- dependency tracking and invalidation

### 5.5 Split Editor Completion from REPL Completion

Current state:

- the repository already contains REPL completion support

Needed:

- a reusable completion engine aware of lexical scope, imports, constructors,
  module members, and keywords
- protocol-neutral completion data that the REPL and LSP can both consume when
  appropriate

## 6. MVP Feature Set

The initial language-server milestone should ship only the highest-value
features.

### 6.1 Diagnostics

- parse errors
- module/import errors
- type errors

This should be the first shipped capability.

### 6.2 Document Formatting

Use the existing formatter to support `textDocument/formatting`.

### 6.3 Hover

Hover should show:

- inferred type
- declared type when present
- effect annotation when relevant
- declaration origin when helpful

### 6.4 Go to Definition

Support:

- local bindings
- top-level names
- imported names
- constructors
- type declarations

### 6.5 Completion

Support:

- keywords
- in-scope locals
- top-level names
- imported names
- module-qualified names
- constructors

## 7. Later Features

After the MVP is stable, add:

- document symbols
- workspace symbols
- find references
- rename
- signature help
- semantic tokens
- code actions such as missing-import suggestions
- inlay hints for inferred types

These should come only after spans, symbol metadata, and workspace invalidation
are proven reliable.

## 8. Actual File Layout (as implemented)

The minimal LSP layer that shipped (sproutd M4, 2026-05-26) lives entirely in
self-hosted Sprout code:

- `stdlib/compiler/lsp_driver.sprout` — LSP transport (Content-Length framing,
  JSON-RPC dispatch), `LspState` (open documents + shutdown flag), and request
  handlers for `initialize`, `textDocument/didOpen|didChange|didClose|hover`,
  and stub `completion`.
- `stdlib/compiler.sprout` — the *public* compiler API the LSP consumes
  (`diagnostics_in_source`, `type_of_in_source`, etc.). Internal compiler modules
  (`bundler`, `infer`, `checker`, `lowering`, `codegen`) are not touched by the
  LSP directly; this avoids the qualified-name path through self-hosted
  internals.
- `runtime/sprout_runtime.c` — adds `stdin_read_bytes(n)` for LSP body framing
  and `sproutd_init_with_root(stdlib_root)` for the `--lsp <stdlib_root>` entry.

Future features (workspace symbols, rename, semantic tokens) extend the same
module; semantic logic stays outside the transport layer either way.

## 9. Testing Strategy

The language-server work should add tests alongside implementation changes.

Recommended coverage:

- span/source-range tests
- structured diagnostic snapshot tests
- workspace dependency invalidation tests
- hover tests
- definition tests
- completion tests
- LSP protocol smoke tests

Where practical, analysis tests should exercise internal APIs directly rather
than going through full JSON-RPC round trips.

## 10. Delivery Phases

### Phase 1: Analysis Foundations

- add source-span support
- add structured diagnostics
- extract reusable analysis APIs
- add tests

This phase should end before any real LSP transport work starts.

### Phase 2: Workspace Model

- add document store
- add in-memory module loading
- add dependency graph and invalidation
- add symbol indexing

### Phase 3: LSP MVP

- add server bootstrap and capabilities
- wire diagnostics
- wire formatting
- wire hover
- wire go-to-definition

### Phase 4: Completion and Index Features

- add completion
- add document symbols
- add workspace symbols

### Phase 5: Advanced Editor Features

- references
- rename
- semantic tokens
- signature help
- code actions

## 11. Tradeoffs

### Build the Server in Python First

This is the pragmatic default because:

- the compiler is already written in Python
- there is no need to bridge across languages or processes to reach semantic
  logic
- MVP iteration speed should be much higher

### Keep the Internal APIs Transport-Neutral

Even if the first language server is written in Python, the analysis and
workspace layers should not be tightly coupled to JSON-RPC details. That keeps
future migration options open.

### Avoid Semantics Work in the Tooling Track

The language server should not become a vehicle for sneaking in language
semantics changes. Tooling should reflect the current language contract rather
than widen it implicitly.

## 12. Risks

- Source-location metadata may need a broader refactor than first expected.
- Typechecker internals may need restructuring to expose node-level type data.
- Module resolution for unsaved buffers can become subtle once imports,
  stdlib-loading rules, and experimental features interact.
- Completion quality can look poor if symbol indexing is incomplete or
  diagnostics are too lossy.

The strongest mitigation is to invest early in spans, diagnostics, and
workspace-aware analysis before shipping the transport layer.

## 13. Recommended First Change Set

The first implementation slice should be:

1. Add a proper span model across AST and parser output.
2. Add structured diagnostics shared by parser, module loader, and typechecker.
3. Extract reusable backend-owned analysis APIs, starting with
   `sprout.analysis_snapshot_backend` and keeping `sprout.analysis` as a
   compatibility facade.
4. Add tests for spans and diagnostics.
5. Review that foundation before starting protocol work.

This keeps the first milestone small, reviewable, and aligned with the
project's preference for root-cause fixes over workarounds.
