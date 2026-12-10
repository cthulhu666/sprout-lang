# tree-sitter-sprout

This directory is a scaffold for a future Sprout tree-sitter grammar.

The goal is to give `codebase-memory-mcp` a parser it can use to index `.sprout`
files for declarations, imports, exports, and symbol spans.

Current status (2026-08-18):

1. `grammar.js` covers nine top-level declaration forms — `module`, `import`,
   `export`, `type`, `class`, `instance`, `effect`, `fn`, `let` — plus common expression and
   pattern forms. It is deliberately conservative; see its header comment.
2. layout-sensitive tokens are external scanner hooks (`newline`, `indent`, `dedent`)
3. `src/scanner.c` implements them, and generated artifacts are checked in:
   `src/parser.c`, `src/grammar.json`, `src/node-types.json`
4. `queries/highlights.scm` and `queries/tags.scm` exist; `test/corpus/effects.txt` and
   `test/corpus/handle.txt` are the corpus `tree-sitter test` runs. `test/corpus/basic.txt`
   has no test-name headers, so `tree-sitter test` does not read it

Still open: indexer tests that confirm `.sprout` files produce graph nodes, and the
`codebase-memory-mcp` extension entry — both live outside this repo.

Sprout is indentation-sensitive in places, so a production grammar will need an
external scanner or an equivalent layout-token strategy.

The self-hosted parser in `stdlib/compiler/parser.sprout` is the reference for
syntax and precedence. (An earlier Python parser was removed in May 2026.)

After editing `grammar.js`, regenerate with `mise exec -- tree-sitter generate` in this
directory and run `mise exec -- tree-sitter test`. A blank line between a layout body (a
class or effect body) and the next declaration is not yet scanned, so corpus
cases put the next declaration on the line after the body.
