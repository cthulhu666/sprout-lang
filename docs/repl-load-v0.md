# REPL `:load` and `:reload` — v0

Status: implemented. The REPL is outside `docs/spec-v0.md`: nothing here changes the language.
No source syntax is added; a loaded file is reached through a bundler-internal open import that
no program can write.

## 1. Problem

A REPL session starts empty. To try a function of a file you had to `import` its module, which
shows only what the module exports, or paste its text. A private helper could not be called at
all.

## 2. Goals and non-goals

Goals:

- `:load FILE` makes every top-level name of the file callable at the prompt, private ones
  included. `main` is a function there; loading does not run it.
- TAB after `:load` / `:l` completes the path: directories and `.sprout` / `.spr` files, dotfiles
  only after a typed `.`.
- `:reload` checks the loaded file again, after an edit.
- Prompt imports and declarations survive a `:reload` and a `:load` of the same file. A `:load`
  of a different file, or the first load, clears them (GHCi's rule) and says what it cleared.
- The file is its real module, so `import demo.mathy` at the prompt names the same file.

Non-goals (v0):

- `:instances` does not work while a file is loaded (BACKLOG: session op).
- Tab completion does not offer a loaded file's names (BACKLOG).
- More than one loaded file. A second `:load` replaces the first.
- Any syntax for this in source files, and any effect on the CLI or the LSP.

## 3. Mechanism

`bundler.LoadEnv` carries an optional open target. When one is set, the bundler adds a synthetic
`ImportOpen` to the session buffer's imports. It binds every entry of the opened module's local
value, type and class names, so private functions, constructors, record constructors and class
methods are in scope unqualified. The opened module's own imports are applied with it. The
opened module's private externs count as the buffer's own.

Only the analysis service sets the target, so the CLI, the LSP and the `*_in_source` ops never
see an open import. Nothing is memoised under it.

Three smaller parts keep a loaded file from breaking the prompt:

- **Eval wrapper.** The question is resolved before eval's `main` is added, and the print call
  names the prelude's `print`. So `main()` at the prompt calls the loaded `main`, not the
  wrapper, and a loaded `print` does not take the output.
- **Records.** A record of the opened module is not abstract in the entry module, which is the
  session buffer and the question (`@opens:<module>` marker, `infer.record_is_abstract_here`):
  the prompt acts as if it were inside the module. A module the prompt imports is not the entry,
  so it does not read the opened module's records. A linear private type is constructible from
  the prompt. A question is typed in the entry module (`infer.typecheck_question`), as the
  buffer's declarations are, so with an empty buffer another module's record is abstract at the
  prompt too. The entry module is named by the buffer's header (`@entry_module`, supplied by
  `bundler.entry_module_markers`); a buffer with no declarations has nothing to read it off.
- **`:type NAME`.** A bare name is looked up by the name the bundler resolved it to, so a loaded
  `min` reports the loaded type and not the prelude's.

### Name precedence

Highest first:

1. the session buffer's own declarations,
2. the session's explicit imports,
3. the opened file's own declarations,
4. the opened file's own imports,
5. the prelude.

A name the file declares beats a name it imports, as in the file itself. An explicit session
import wins over both without an "imported twice" error. A loaded name shadows a prelude name
at the prompt. Each pair is tested in `tests/stdlib/compiler/test_load_open.spr`.

### What is opened, and the package root

The client makes the path absolute against `PWD`. The service reads the file and its header and
decides by `module_loader.plan_load`, which the client calls too so that what `:load` prints is
what the service did:

| File | Opened as | Package root |
|---|---|---|
| header `stdlib.x` at its path | module `stdlib.x`, through the stdlib root | the directory above `stdlib/` |
| any other header that matches the path (`/x/demo/mathy.sprout`, `module demo.mathy`) | the path, under the header's name | `/x` |
| header does not match (`module main` in a test) | the path, under the header's name | the REPL's working directory |
| no header | the path, under the synthetic name `$loaded` | the file's directory |
| `module app.session` | rejected | none |

The root is where the file's own imports and the prompt's `import` lines resolve. `:load`
prints the module and the root it used.

A user file opens by its path, never by name: a short name such as `json` resolves to the
stdlib's file, which would open the wrong module. Under a matching header `root/demo/mathy.sprout`
is the loaded path itself, so a later `import demo.mathy` is the same module and no definition
repeats. When the header does not match and the working directory already holds a file at that
header's path, the load is refused: `import <header>` would bundle two modules of one name.

### Session state and atomicity

`SessionState` holds the imports, the declarations and the loaded file (`LoadPlan`: target, root,
path). Every session op passes the root and the open target. `load` and `reload` commit only if
the whole session checks with the file open, so a failed load leaves the previous file open.
`reload` plans the stored path again, as the client does and as a `load` of the same path does
(it keeps the prompt state), so an edit to the header is followed. It fails when nothing is
loaded.

A `:load` of a different file clears the prompt's imports and declarations: the absolute path
differs from the loaded one, or nothing was loaded. `module_loader.load_replaces` decides, and
both the service (`session_with_load`) and the client call it, so the client's mirrors (used for
completion and `:instances`) clear with the server's state. A declaration that needed the old
file therefore cannot block the replacing load. `:reload` and a `:load` of the same path keep
them. The clearing is part of the candidate: a load that fails leaves the old file and the old
declarations. `:load` prints what it cleared, e.g. `; cleared prompt declarations and imports`,
and nothing when nothing was dropped. It gives no counts: the client's mirror appends a
redefinition the server replaced, so its length is not the server's.

The file is read from disk by every op, so an edit shows without `:reload`; `:reload` is the
check that says whether it still compiles.

### Errors

A diagnostic carries a position and no file. A type error in the loaded file reads `5:19`
exactly as one in the buffer does; a parse or import error in the file has its position zeroed
and its path in the message. So when an op fails while a file is loaded, the service checks the
file the way the session sees it: opened under an empty session buffer, where every position is
its own. Not as the entry: the entry rules, such as `main`'s signature, would fire on a legal
library and replace every prompt error. If that fails the error is reported as
`path:line:col: message`; if not, the original error stands. The session check
decides what is accepted; this only places the error. A type error inside one of the file's
own imports is still positioned in that file's text, as it is on the command line.

## 4. GHCi

Checked against the GHC User's Guide (`ghci.html`).

| | GHCi | Here |
|---|---|---|
| `:load` and earlier modules | "All previously loaded modules, except package modules, are forgotten" | one file; a new `:load` replaces it |
| bindings made at the prompt | "Temporary bindings introduced at the prompt only last until the next `:load`, `:reload`, `:add` or `:unadd` command" | cleared by a `:load` of a different file; kept by `:reload` and a `:load` of the same path |
| private names | `:module *M` gives "the full top-level scope" of an interpreted module | `:load` opens the full top-level scope, always |

Keeping the prompt's declarations across `:reload` is a choice, not GHCi's rule (GHCi clears
them). It saves redefining everything after each edit. A different file clears them, as in GHCi,
because a declaration written against the old file's names has no meaning against the new one.

## 5. Limits

- A header `module stdlib.x` opens the service's own stdlib file of that name, which is not the
  loaded file when the two are different copies of the stdlib.
- The refusal of a second module of one name looks only in the working directory's root. A
  mismatched header that is a short stdlib name (`module json` in a test) opens by path, and a
  prompt `import json` then resolves to the stdlib's file beside it.
- A file directly under `/` has root `/`, which `package_file` joins as `//demo.sprout`, a
  different string from the loaded path.
- The relative path is resolved against `PWD`, not the process's working directory; an unset
  `PWD` fails a relative `:load` and a header that does not match its path.
- A path is the whole text after `:load `, so it can hold spaces but has no quoting.
