# IDE highlighting and diagnostics (v0)

Status: **§4.1 B approved and §6 step 1 implemented; §5 is a proposal.** Non-normative; `docs/spec-v0.md` is
unaffected. Parent design: `docs/ide-v0.md`.

## 1. Problem

The editor pane paints every character in one style and never says whether the file compiles. The
compiler's lexer and checker are in this repo, and the IDE uses neither.

## 2. Goals and non-goals

**Goals.** Colour Sprout source as it is typed, including text that does not lex. Show the
compiler's error for the text on screen without the person saving or leaving the editor. Typing
never waits for a check.

**Non-goals for v0.** Colour by meaning (a type against a constructor of the same name); hover,
go-to-definition, completion; more than one error at a time (the checker stops at the first);
errors in files that are not open; themes.

## 3. What was measured

One machine, 12 cores, shared with other work (load average 10 to 20), so read CPU times as rough.
2027-01-02. Lexing is the best of 5 runs of 25, before §6 step 1. `--phase` is at `5a8f2cb9`;
`sproutd` is a build from 2026-12-29, and its CPU times include the small Python driver.

| CPU time | 3-line file | `ide/keymap` (1.6 KB) | `tui/widget` (17 KB) | `ide/app` (14 KB) |
|---|---|---|---|---|
| `lexer.tokenize_source` | | | 1.9 ms | 1.7 ms |
| `sproutd --lsp`, first check | 0.69 s | 0.76 s | 1.47 s | 3.01 s |
| `sproutd --lsp`, each repeat, mean of 4 | 0.48 s | 0.88 s | 1.48 s | 2.79 s |
| `--phase bundle` / `--phase check` | 0.28 / 0.88 s | 0.30 / 0.88 s | | 0.98 / 3.25 s |

- **A repeat check costs about what a first one does.** The session's `LoadEnv` keeps parsed
  modules only; `checker.typecheck_bundle` takes the whole bundle every time. So the cost follows
  the imports, not the file being edited.
- **Lexing `ide/app` repeated 4 times (1280 lines) takes 9.6 ms**, so a 3000-line file costs on the
  order of 25 ms, and more on a busy machine. Too much per keystroke; small against a check.
- **The scheduler is cooperative and single-threaded** (`runtime/sprout_scheduler.c`). A `Cmd` has
  its own task, but one that computes without parking stops the whole loop, input included.
- **`process.proc_run` parks only its own task.** A helper thread collects the child's output.
- **`lexer.tokenize` stops at the first error**, drops comments, and records where a token starts
  but not where it ends.

## 4. Highlighting

### 4.1 Options

| | Option | For | Against |
|---|---|---|---|
| A | `lexer.tokenize` over the whole file on each edit | Nothing new | One unclosed quote removes all colour; no comments; slow at 3000 lines |
| **B** | **One resumable step in the lexer; `tokenize` and the line scan both run on it** | One set of rules for the compiler, the editor and the formatter; gives comments and token ends | Changes the code every compile runs through |
| C | A line scan in `lexer.sprout` beside `tokenize`, sharing the keyword, number and operator rules | `tokenize` stays as it is | A second copy of the string, template and comment loop |
| D | A scanner of its own in `ide/` | No compiler change | A second copy of everything |
| E | Semantic tokens from the language server | Colour by meaning | Not implemented there; colour would arrive seconds late |

**B.** The loop C would copy has been copied once already, in `formatter.split_comment`, and that
copy has no case for a template: `fmt` turns `` `a#b` `` into `` `a  #b` ``, which changes the
string (reproduced; filed in `BACKLOG.md`). The IntelliJ lexer is another copy, and loses its
place after a template nested in an interpolation (`BACKLOG.md` §7.6). B also gives the language
server token ends, which closes "Diagnostic ranges are zero-width" there. Its risk is bounded by
the seed fixed point, which compiles the compiler with itself, and by a limit of 5% on lexing
time. Measured on landing: 1% to 4% slower, and the same tokens and errors over 4198 files of this
repository, the smaller ones also cut at many points.

### 4.2 The step

In `stdlib/compiler/lexer.sprout`, pure:

```sprout
export type Piece (..) = (kind: Class, text: String)
export type Class (..) = Keyword | Name | Number | Text | Comment | Symbol | Blank | Bad
export type LineState  # a stack: code, a string, a template, an interpolation with its brace depth
export fn scan_line(start: LineState, line: String) -> (List Piece, LineState)
```

- The state is a **stack**, because an interpolation may hold a string or another template.
- The pieces of a line concatenate back to that line exactly, so painting cannot lose or move a
  character. Text the lexer rejects becomes `Bad`, and the scan goes on.
- An unclosed string runs on to the next line: a Sprout string may hold a newline. So may a char
  literal and an escape.
- The pane tells a type from a value by the case of a `Name`, and colours `module` and `import`,
  which are not keywords to the lexer, only as the first word of a line.

### 4.3 Which state a line starts in

Colouring the visible rows needs the state at the top one. The pane keeps the start states of the
lines **above the caret**, nearest first, the order `buffer` keeps the lines themselves in.

An edit or a motion changes no line before `min(old row, new row)`, so the states up to there stay
valid and only the lines between are scanned. Rows below the caret are scanned at paint time, from
the caret's state down, so nothing below it is cached. An unfocused pane paints from row 0.

Undo and redo can change any line, and opening a file replaces them all. All three drop the cache
and rescan from the top. At 3000 lines that is §3's 25 ms for one ctrl-z; if it is felt, the state
moves into the buffer beside each line, where a snapshot restores it.

### 4.4 Tests

- Every `.sprout` file under `stdlib/` and `ide/`: `tokenize` gives the tokens it gave before.
- A fixture for each construct that crosses a line, closed and unclosed: string, template, string
  and template inside an interpolation, char literal, escape. The files above hold almost none.
- Splitting a text into lines and scanning them gives the pieces of scanning it whole.
- After any sequence of buffer operations, the cached states equal a scan from the top.

### 4.5 Painting

`viewport` and `paint` paint a line in one style. Both gain a form that takes a line as a list of
`(style, text)` runs, with the same window, horizontal shift and clipping. It lives in `stdlib/tui`,
names no `ide.*` type, and works with a caret and without one, so a read-only text widget can use
it too. A planned TUI application needs it for coloured JSON. The pane maps a `Class` to a `Style`.
Colours are the terminal's own palette (`style.Ansi`), so the user's theme applies.

## 5. Diagnostics

### 5.1 Options

| | Option | Why not, or why |
|---|---|---|
| A | Call the checker from a `Cmd` | Freezes typing for 0.5 s to 3 s per check |
| **B** | **One `sproutd --lsp` child per check, the buffer on its stdin** | Works today, with no new builtin; the error shows 1 s to 3 s of CPU after the pause |
| C | One long-lived `sproutd` | Saves nothing while a repeat costs what a first check does. Needs two-way pipes, a new builtin, or a loopback TCP port that any local process can reach |
| D | First make the checker keep its checked imports, then build on that | The real fix for the delay, and the language server and REPL gain too; a compiler project of its own, with an unknown gain |

**B now, D as its own design, C after D.** The child gets `initialize`, `didOpen`, `shutdown` and
`exit` in one write and answers with `publishDiagnostics`; this was run and works. The pane sees a
request and an answer under B, C and D alike, so nothing built for B is thrown away but the code
that starts the child.

D has a known trap. A second way to check against imports existed until `142471d4`, disagreed with
the batch compiler, and was retired. D has to keep one path and save its state after the imports,
not add a path that reads summaries of them.

### 5.2 When, and what happens to the answer

- The pane asks after a quiet spell, counted in ticks as autosave does, and when a file is opened.
  Independent of `--save-when`.
- One check at a time per pane. An edit during a check makes the pane due again when it answers.
- The request carries a version of its own, `checked`, which only an edit or an opened file
  advances. Not `shown`: a confirmed write advances that one, so under the default autosave every
  answer would arrive stale and no error would ever show. `docs/stale-replies-v0.md` §6 gains a row.
- An error on screen moves with its line when lines above it come or go, and is removed when its
  own line is edited. Clearing it on every key would hide it most of the time at this delay.
- Only `.sprout` and `.spr` files are checked.

### 5.3 What is shown

The line number in the gutter turns red, the token at the position is underlined, and the message
goes to the status line. The server counts columns in codepoints and the pane in grapheme clusters,
so the pane converts.

**An error in an imported file must not mark the open one.** Today the server reports a type error
there at the imported file's line, with nothing saying which file, and a parse error there at line
-1. Both were reproduced. So the diagnostic has to name its file, a compiler change already filed as
"An error inside an imported file has no position". Until then the pane would mark the wrong line.
An error elsewhere is shown in the status line only, with the file's name.

### 5.4 Finding the checker, and when it fails

`--sproutd PATH` names the binary, `--stdlib DIR` the library root and `--package-root DIR` a
package root, repeatable. The defaults are `sproutd` on `PATH`, `./stdlib` and `.`. Without a
package root, `ide/app.sprout` itself reports `unknown module`.

- **It cannot be started:** said once in the status line, and checking is off for the session.
- **It takes more than 30 s, or its answer cannot be read:** said in the status line; the next edit
  tries again. A busy machine must not turn checking off.

A check that gave no answer is never shown as "no errors". Quitting cancels the scope, which kills
the child.

## 6. Order of work

1. ~~The lexer step, `tokenize` on top of it, `scan_line`.~~ Done.
2. Styled runs in `stdlib/tui`, and the pane's states. Highlighting is usable here.
3. The formatter on the same step, replacing `split_comment`.
4. Diagnostics that name their file, with token ends.
5. `ide/check.sprout`: building the request, reading the answer. Pure, tested without a process.
6. The pane's trigger and display, the flags, and an `ide-smoke` run with a broken fixture.

Each is its own PR. Option D of §5.1 gets its own design document.

Docs to change with them: `ide-v0.md` §2, §5 and §9, `stale-replies-v0.md` §6, `BACKLOG.md` §7.6
(the two entries closed here).

To measure in step 6: building the request on the loop's thread, which JSON-encodes the buffer.

## 7. Prior art

Read from each project's source and docs on 2027-01-02; no editor was run.

| | Highlighting engine | Where it runs | Errors come from | Old errors after an edit |
|---|---|---|---|---|
| Helix | tree-sitter | [in the edit][h1], [500 ms limit][h2] | [child process][h3] | [shifted][h4] |
| Neovim | tree-sitter | [event loop, 3 ms slices][n1] | [child process][n2] | [shifted][n3] |
| VS Code | [line grammar, continues while the end state changes][v1] | [web worker by default][v2] | [servers in their own process][v3] | [shifted][v4] |
| Kakoune | [regex regions, cached by line][k1] | [the one thread][k2] | [background shell linter][k3] | [shifted][k4] |
| Zed | tree-sitter | [1 ms, then a background thread][z1] | [child process][z2] | [shifted][z3] |

- **Errors are computed in another process in all five.** §5.1 B does the same.
- **No one clears errors on an edit.** §5.2 follows them.
- **Highlighting splits** into a tree parser and a line scanner with carried state. Sprout has no
  incremental parser, so §4 takes the second, which VS Code uses.

[h1]: https://github.com/helix-editor/helix/blob/ffcec2edeb99/helix-view/src/document.rs#L1587-L1599
[h2]: https://github.com/helix-editor/helix/blob/ffcec2edeb99/helix-core/src/syntax.rs#L518
[h3]: https://github.com/helix-editor/helix/blob/ffcec2edeb99/helix-lsp/src/client.rs#L230
[h4]: https://github.com/helix-editor/helix/blob/ffcec2edeb99/helix-view/src/document.rs#L1607-L1637
[n1]: https://github.com/neovim/neovim/blob/1226150d600986a76133597bc77bb2f007ca3827/runtime/doc/treesitter.txt#L1288-L1289
[n2]: https://github.com/neovim/neovim/blob/1226150d600986a76133597bc77bb2f007ca3827/runtime/lua/vim/lsp/rpc.lua#L650
[n3]: https://github.com/neovim/neovim/blob/1226150d600986a76133597bc77bb2f007ca3827/runtime/lua/vim/diagnostic/_store.lua#L59
[v1]: https://github.com/microsoft/vscode/blob/c4648a5720cc/src/vs/editor/common/model/textModelTokens.ts#L216-L247
[v2]: https://github.com/microsoft/vscode/blob/c4648a5720cc/src/vs/editor/common/config/editorConfigurationSchema.ts#L108-L113
[v3]: https://github.com/microsoft/vscode-docs/blob/98fd20ed40df/api/language-extensions/language-server-extension-guide.md#L48
[v4]: https://github.com/microsoft/vscode/blob/c4648a5720cc/src/vs/editor/common/services/markerDecorationsService.ts#L322-L330
[k1]: https://github.com/mawww/kakoune/blob/802de6ca51d2/src/highlighters.cc#L2293
[k2]: https://github.com/mawww/kakoune/blob/802de6ca51d2/doc/design.asciidoc#L88
[k3]: https://github.com/mawww/kakoune/blob/802de6ca51d2/rc/tools/lint.kak#L76
[k4]: https://github.com/mawww/kakoune/blob/802de6ca51d2/src/highlighters.cc#L1553-L1562
[z1]: https://github.com/zed-industries/zed/blob/c9d6447b5ef5/crates/language/src/buffer.rs#L1844-L1867
[z2]: https://github.com/zed-industries/zed/blob/c9d6447b5ef5/crates/lsp/src/lsp.rs#L555-L566
[z3]: https://github.com/zed-industries/zed/blob/c9d6447b5ef5/crates/language/src/diagnostic_set.rs#L23
