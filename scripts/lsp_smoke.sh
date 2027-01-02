#!/usr/bin/env bash
# Gate: the `sproutd --lsp` transport, driven with real framed JSON-RPC messages.
#
# The server's pure helpers were unit-tested, but nothing exercised the TRANSPORT before
# this script — no test, no recipe ran `--lsp`. Its protocol behaviour was known only by
# hand-driving the binary, which is how it came to advertise two capabilities it does not
# implement (see the honesty check below).
#
# Three things only a round-trip can show, which is why this is a script and not a
# `.spr` test (the pure helpers stay in tests/stdlib/compiler/test_lsp_driver.spr):
#
#   1. Content-Length framing — the server writes byte counts, and a mismatch desyncs
#      the stream rather than producing a wrong answer.
#   2. Diagnostic line/column, which is what the editor draws a squiggle under.
#   3. CAPABILITY HONESTY: every capability in the initialize result must actually
#      answer. A server that advertises `hoverProvider` and returns null gives the
#      client a broken feature rather than an absent one.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SPROUTD="$ROOT/build/sproutd"
STDLIB="${SPROUT_LSP_SMOKE_STDLIB:-$ROOT/stdlib}"
fail=0

# shellcheck source=scripts/test_lib.sh
source "$ROOT/scripts/test_lib.sh"

if [ ! -x "$SPROUTD" ]; then
  echo "ERROR: $SPROUTD not found; run: just build-sproutd" >&2
  exit 1
fi

# Frame each line of stdin as one LSP message. `length` is characters, not bytes, so
# every fixture below stays ASCII — a non-ASCII fixture would need byte length here.
frame() { awk '{printf "Content-Length: %d\r\n\r\n%s", length($0), $0}'; }

# Drive the server with the given messages and return one JSON response per line.
# Splitting on the header is what separates frames: they arrive concatenated, with no
# newline between one body and the next header.
drive() {
  printf '%s\n' "$@" \
    | frame \
    | "$SPROUTD" --lsp "$STDLIB" 2>/dev/null \
    | tr -d '\r' \
    | awk '{gsub(/Content-Length: [0-9]+/, "\n"); print}' \
    | grep '^{'
}

# Same, with an extra package root registered.
drive_with_roots() {
  local pkg_root="$1"
  shift
  printf '%s\n' "$@" \
    | frame \
    | "$SPROUTD" --lsp "$STDLIB" --package-root "$pkg_root" 2>/dev/null \
    | tr -d '\r' \
    | awk '{gsub(/Content-Length: [0-9]+/, "\n"); print}' \
    | grep '^{'
}

INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'

open_doc() { # uri, text
  printf '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"%s","text":"%s"}}}' "$1" "$2"
}
change_doc() { # uri, text
  printf '{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"%s"},"contentChanges":[{"text":"%s"}]}}' "$1" "$2"
}

check() { # label, condition-already-evaluated (0 = pass)
  if [ "$2" -eq 0 ]; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi
}

URI="file:///tmp/lsp_smoke.sprout"
GOOD='module main\n\nlet answer = 42\n'
# `nope` is undefined; it starts at line 2 (0-based), character 13.
BAD='module main\n\nlet answer = nope\n'

# --- 1. initialize ---------------------------------------------------------------
resp="$(drive "$INIT")"
has "$resp" '"id":1' && has "$resp" '"capabilities"'
check "initialize returns capabilities" $?
has "$resp" '"serverInfo"'
check "initialize identifies the server" $?

# Non-vacuity: if the server said nothing at all, every grep above would also have
# failed, and a reader could mistake that for a protocol assertion. Say it out loud.
[ "$(grep -c '^{' <<<"$resp")" -ge 1 ]
check "the server produced at least one framed response" $?

# --- 2. diagnostics --------------------------------------------------------------
resp="$(drive "$INIT" "$(open_doc "$URI" "$GOOD")")"
has "$resp" '"diagnostics":\[\]'
check "a clean document reports no diagnostics" $?

resp="$(drive "$INIT" "$(open_doc "$URI" "$BAD")")"
has "$resp" 'Unknown variable: nope'
check "an undefined name is reported" $?
has "$resp" '"severity":1'
check "a type error is reported as an error, not a warning" $?
# The column is the whole point: an editor draws the squiggle here.
has "$resp" '"start":{"line":2,"character":13}'
check "the diagnostic points at the offending token (2:13)" $?
# Zero-width today (end == start). Pinned so the M5 widening is a visible change
# rather than a silent one; flip this to a token-width end when M5 lands.
has "$resp" '"end":{"line":2,"character":13}'
check "the diagnostic range is currently zero-width (end == start)" $?

# --- 2b. `no_prelude` scope: the editor must agree with the batch compiler --------
# Two front ends decide independently what is in scope for a `no_prelude` file, and for
# a while only one of them was fixed. `compiler.check_bundled` stopped seeding the
# checker with the prelude's schemes (`469924cf`, docs/no-prelude-core-v0.md) — that is
# what turned a call to a prelude function from a clang `use of undefined value` into a
# positioned diagnostic. The analysis service is a separate front end, so "fixed in the
# batch compiler" carries no information about what an editor shows; it had to be
# driven to find out. Asserted here because nothing makes the two agree ON PURPOSE: a change to either side could split
# them, and the symptom would be an editor that accepts what the build rejects.
NP_URI="file:///tmp/lsp_smoke_no_prelude.sprout"

resp="$(drive "$INIT" "$(open_doc "$NP_URI" 'no_prelude\n\nfn main() -> Int !{IO} = range_count(range_up(1, 4))\n')")"
has "$resp" 'Unknown variable: range_count'
check "no_prelude: a prelude function is out of scope in the editor too" $?

# The control that pins the cause to the seeding. A name in NEITHER the prelude nor the
# bundle was rejected correctly throughout — so the assertion above is only evidence
# about prelude exports if this one holds too.
resp="$(drive "$INIT" "$(open_doc "$NP_URI" 'no_prelude\n\nfn main() -> Int !{IO} = totally_bogus_name(1)\n')")"
has "$resp" 'Unknown variable: totally_bogus_name'
check "no_prelude: a genuinely unknown name is rejected" $?

# `no_prelude` starts with nothing in scope, externs included (docs/string-api-v0.md §3.2).
# An extern the file declares itself resolves; one it does not is unknown. Without the
# first assertion, the second would also pass on a server that rejected every name.
resp="$(drive "$INIT" "$(open_doc "$NP_URI" 'no_prelude\n\nextern fn str_len(s: String) -> Int\n\nfn main() -> Int !{IO} = str_len(\"ab\")\n')")"
has "$resp" '"diagnostics":\[\]'
check "no_prelude: a declared extern is in scope" $?

resp="$(drive "$INIT" "$(open_doc "$NP_URI" 'no_prelude\n\nfn main() -> Int !{IO} = str_len(\"ab\")\n')")"
has "$resp" 'Unknown variable: str_len'
check "no_prelude: an extern the file did not declare is out of scope" $?

# And the whole section must be about `no_prelude`, not about the server being broken:
# with the directive removed, the prelude's exported externs resolve. (`str_len` is private
# to the prelude, so an application is refused it: docs/string-api-v0.md §3.1.)
resp="$(drive "$INIT" "$(open_doc "$NP_URI" 'module m\n\nfn main() -> Int !{IO} = vector_length(vector_empty())\n')")"
has "$resp" '"diagnostics":\[\]'
check "no_prelude: dropping the directive restores the prelude's externs" $?

# --- 3. document lifecycle -------------------------------------------------------
# didChange must re-check: opening broken and then fixing it must clear the squiggle.
resp="$(drive "$INIT" "$(open_doc "$URI" "$BAD")" "$(change_doc "$URI" "$GOOD")")"
[ "$(grep -c 'publishDiagnostics' <<<"$resp")" -eq 2 ] \
  && [ "$(grep -c '"diagnostics":\[\]' <<<"$resp")" -eq 1 ]
check "didChange re-checks the document and clears the diagnostic" $?

resp="$(drive "$INIT" "$(open_doc "$URI" "$BAD")" \
  '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":"'"$URI"'"}}}')"
[ "$(grep -c '"diagnostics":\[\]' <<<"$resp")" -eq 1 ]
check "didClose clears the document's diagnostics" $?

# --- 4. shutdown -----------------------------------------------------------------
resp="$(drive "$INIT" '{"jsonrpc":"2.0","id":9,"method":"shutdown","params":{}}' \
  '{"jsonrpc":"2.0","id":10,"method":"textDocument/hover","params":{}}')"
has "$resp" '"id":9,"result":null'
check "shutdown is acknowledged" $?
has "$resp" '"id":10' && has "$resp" '\-32600'
check "a request after shutdown is refused" $?

# --- 5. package roots ------------------------------------------------------------
# A dotted non-stdlib import resolves only when the server is given its root. Until this
# was wired, `--package-root` existed on the batch CLI alone, so an editor reported every
# name from such a module as unknown and underlined the whole project.
#
# Reuses the fixture the batch-CLI gate already has: same module, other front end.
PKG_ROOT="$ROOT/tests/conformance/package_resolution/roots"
PKG_URI="file:///tmp/lsp_smoke_pkg.sprout"
PKG_SRC='import demo.greet (greeting)\n\nlet x = greeting()\n'

resp="$(drive_with_roots "$PKG_ROOT" "$INIT" "$(open_doc "$PKG_URI" "$PKG_SRC")")"
has "$resp" '"diagnostics":\[\]'
check "a package-root import resolves when the root is registered" $?

# Negative control: without the root it must still fail. A pass here would mean the
# default search path had been widened, which is a different and worse bug. The error
# is on the import itself, not on a later use of a name it should have bound.
resp="$(drive "$INIT" "$(open_doc "$PKG_URI" "$PKG_SRC")")"
has "$resp" 'import demo.greet: unknown module'
check "the same import is unresolved with no root registered" $?

# --- 6. go to definition ---------------------------------------------------------
# Fixtures avoid `->` deliberately; `let` bindings exercise the same lookup.
DEF_URI="file:///tmp/lsp_smoke_def.sprout"
# Quotes inside the fixture must be escaped for the JSON string that carries it; an
# unescaped one makes didOpen unparseable, and the server then answers `null` to every
# definition request — which reads as "declined politely" rather than "never saw the file".
DEF_SRC='module app.d\nimport stdlib.string as string\n\nlet helper = 1\n\nlet y = helper\n\nlet z = string.trim(\" a \")\n'
def_req() { # id, line, character
  printf '{"jsonrpc":"2.0","id":%s,"method":"textDocument/definition","params":{"textDocument":{"uri":"%s"},"position":{"line":%s,"character":%s}}}' "$1" "$DEF_URI" "$2" "$3"
}

# Same file: `helper` on line 5 is declared on line 3 (0-based).
resp="$(drive "$INIT" "$(open_doc "$DEF_URI" "$DEF_SRC")" "$(def_req 21 5 9)")"
has "$resp" "\"id\":21,\"result\":{\"uri\":\"$DEF_URI\",\"range\":{\"start\":{\"line\":3,"
check "definition resolves a name declared in the same file" $?

# Across files: `string.trim` must land in stdlib/string.sprout, NOT in the open
# document. Getting the file right is the half that a same-file-only implementation
# would silently fail.
resp="$(drive "$INIT" "$(open_doc "$DEF_URI" "$DEF_SRC")" "$(def_req 22 7 16)")"
has "$resp" '"id":22,"result":{"uri":"file://.*/stdlib/string.sprout"'
check "definition follows a qualified name into the providing module" $?

# Declining is a correct answer. Locals and parameters have no recorded position, and
# guessing would send the cursor somewhere wrong — worse than saying nothing.
# Column 3 of `let helper = 1` is the space between the keyword and the name.
resp="$(drive "$INIT" "$(open_doc "$DEF_URI" "$DEF_SRC")" "$(def_req 23 3 3)")"
has "$resp" '"id":23,"result":null'
check "definition returns null rather than guessing on a non-name position" $?

# --- 7. hover --------------------------------------------------------------------
# Hover answers with the inferred type of the word under the cursor.
hov_req() { # id, uri, line, character
  printf '{"jsonrpc":"2.0","id":%s,"method":"textDocument/hover","params":{"textDocument":{"uri":"%s"},"position":{"line":%s,"character":%s}}}' "$1" "$2" "$3" "$4"
}

# `answer` on line 2 (0-based) of GOOD is bound to 42.
resp="$(drive "$INIT" "$(open_doc "$URI" "$GOOD")" "$(hov_req 31 "$URI" 2 4)")"
has "$resp" '"id":31,"result":{"contents":{"kind":"plaintext","value":"Int"}}'
check "hover reports the inferred type of a local binding" $?

# A qualified name resolves through the import, so hover must render the imported
# scheme rather than failing on the dot.
resp="$(drive "$INIT" "$(open_doc "$DEF_URI" "$DEF_SRC")" "$(hov_req 32 "$DEF_URI" 7 16)")"
has "$resp" '"id":32,"result":{"contents":.*String'
check "hover reports the type of a qualified imported name" $?

# Declining is a correct answer, same as definition: no word under the cursor.
# This one PASSES VACUOUSLY while hover is unwired (everything answers null), so it
# proves nothing on its own — it earns its keep only once the assertions above are
# green, as the guard against answering a position that holds no name.
resp="$(drive "$INIT" "$(open_doc "$URI" "$GOOD")" "$(hov_req 33 "$URI" 2 3)")"
has "$resp" '"id":33,"result":null'
check "hover returns null on a non-name position" $?

# THE DISCRIMINATING ASSERTION. Hover must honour `--package-root` exactly as
# diagnostics do. Routing hover through the `analysis_type_of_in_source` builtin
# cannot pass this: that builtin talks to a co-process started as
# `sproutd --analysis-service <stdlib_root>`, whose command line carries no package
# roots, so the import is unresolvable on the other side of the fork. An editor would
# then show correct diagnostics and a failing hover in the same file.
resp="$(drive_with_roots "$PKG_ROOT" "$INIT" "$(open_doc "$PKG_URI" "$PKG_SRC")" "$(hov_req 34 "$PKG_URI" 2 8)")"
has "$resp" '"id":34,"result":{"contents":'
check "hover resolves a name from a package-root module" $?

# A declared effect must reach the editor. Typing a *reference* to a name is pure, so
# an effect that hover reads off the reference rather than off the name's own entry is
# lost — which reported every `main` in the tree as pure `Unit`. Asserted here rather
# than only in the unit suite because hover is where a user reads it.
#
# The arrow is part of the answer: a nullary function is `() -> Unit !{IO}`, not
# `Unit !{IO}`, and hover showing it is what tells the reader `boot` is callable
# rather than a value.
EFF='module main\n\nfn boot() -> Unit !{IO} = ()\n'
resp="$(drive "$INIT" "$(open_doc "$URI" "$EFF")" "$(hov_req 35 "$URI" 2 4)")"
has "$resp" '"id":35,"result":{"contents":{"kind":"plaintext","value":"() -> Unit !{IO}"}}'
check "hover reports the effect of a nullary effectful function" $?

# The control. An effect that rides on an arrow always survived; asserting only the
# case above would not distinguish the fix from "print !{IO} everywhere".
resp="$(drive "$INIT" "$(open_doc "$URI" "$GOOD")" "$(hov_req 36 "$URI" 2 4)")"
has "$resp" '"id":36,"result":{"contents":{"kind":"plaintext","value":"Int"}}'
check "hover reports no effect for a pure binding" $?

# A stdlib file is hovered under its own path. `module stdlib.*` and the prelude's private
# externs belong to files under the stdlib root, so hover must bundle the document at the
# path the editor opened it from: bundled as a placeholder, every stdlib file was refused.
# `str_len` is private to the prelude (docs/string-api-v0.md 3.1), so the second hover also
# proves the stdlib module reaches it.
STD_URI="file://$STDLIB/lsp_smoke_hover.sprout"
STD_SRC='module stdlib.lsp_smoke_hover\n\nlet size = str_len(\"ab\")\n'
resp="$(drive "$INIT" "$(open_doc "$STD_URI" "$STD_SRC")" "$(hov_req 37 "$STD_URI" 2 4)")"
has "$resp" '"id":37,"result":{"contents":{"kind":"plaintext","value":"Int"}}'
check "hover types a name in a stdlib file, which may call a private prelude extern" $?

# The control: the same header in a file outside the stdlib root is refused, so hover
# answers null. Without it, "never refuse a reserved name in hover" would pass the above.
resp="$(drive "$INIT" "$(open_doc "$URI" "$STD_SRC")" "$(hov_req 38 "$URI" 2 4)")"
has "$resp" '"id":38,"result":null'
check "hover on a file outside the stdlib root that claims module stdlib.* answers null" $?

# A sealed prelude type's NAME in a type position (docs/prelude-sealing-v0.md §4.7). Hover reads
# the word as an expression, and `Set` as an expression is the prelude's private constructor (a
# `wrap` named after its type; `Dict`'s constructors are `DictTip` and `DictBin`, so the name
# `Dict` is no constructor's). It answers null, as it does for `Maybe`, whose name is no
# constructor's. Before the seal it answered the constructor's scheme, a value type for a type
# name. Control: with `wrap Set (..)` in the prelude of SPROUT_LSP_SMOKE_STDLIB, case 39 answers
# the scheme (checked by hand when the case was changed from `Dict` to `Set`).
SEAL_SRC='module main\n\nfn first(d: Set String, v: Vec Int) -> Int = 0\n'
resp="$(drive "$INIT" "$(open_doc "$URI" "$SEAL_SRC")" "$(hov_req 39 "$URI" 2 13)")"
has "$resp" '"id":39,"result":null'
check "hover on a sealed prelude type name in a type position answers null" $?
resp="$(drive "$INIT" "$(open_doc "$URI" "$SEAL_SRC")" "$(hov_req 40 "$URI" 2 21)")"
has "$resp" '"id":40,"result":null'
check "hover on another sealed type name answers null, with no private-name text" $?
! has "$resp" 'private to the prelude'
check "hover does not report a sealed constructor as private" $?

# --- 7b. the server announces itself ----------------------------------------------
# A `window/logMessage` on initialize is what puts the server in the IDE's own log. It
# exists because a real "go to definition does not work" report could not be diagnosed
# from the IDE at all — answering "is the server even running?" needed a process listing.
resp="$(drive "$INIT")"
has "$resp" '"method":"window/logMessage"'
check "the server announces itself on initialize" $?
# It must report the roots it was ACTUALLY given: a server running against the wrong
# stdlib or with no package roots looks identical from outside to a correct one.
resp="$(drive_with_roots "$PKG_ROOT" "$INIT")"
has "$resp" "package roots: $PKG_ROOT"
check "the announcement reports the package roots in effect" $?

# --- 8. unimplemented methods still answer ---------------------------------------
# JSON-RPC 2.0: every REQUEST must get a response. Only notifications may be dropped.
#
# This was found by driving the server with a conversation shaped like a real IDE's
# rather than the minimal one above: RubyMine sends documentSymbol, semanticTokens,
# codeAction and foldingRange on the first file it opens, and every one of them
# vanished without a reply, leaving the client waiting for a response that never came.
# The minimal smoke fixture never sent them, so nothing here noticed.
unknown_req='{"jsonrpc":"2.0","id":41,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":"'"$URI"'"}}}'
resp="$(drive "$INIT" "$(open_doc "$URI" "$GOOD")" "$unknown_req")"
has "$resp" '"id":41' && has "$resp" '\-32601'
check "an unimplemented request is answered with method-not-found" $?

# A notification has no id and MUST NOT be answered — replying to one is as wrong as
# dropping a request. `$/cancelRequest` is the one a client sends constantly.
resp="$(drive "$INIT" "$(open_doc "$URI" "$GOOD")" \
  '{"jsonrpc":"2.0","method":"$/cancelRequest","params":{"id":41}}')"
! has "$resp" '\-32601'
check "an unimplemented notification is dropped silently" $?

# The server must still be alive afterwards: an unknown method is not a fatal one.
resp="$(drive "$INIT" "$(open_doc "$DEF_URI" "$DEF_SRC")" "$unknown_req" "$(def_req 42 5 9)")"
has "$resp" '"id":42,"result":{"uri"'
check "the server keeps serving after an unimplemented request" $?

# --- 9. capability honesty -------------------------------------------------------
# Everything advertised must answer. This is the check that would have caught
# `hoverProvider: true` shipping alongside a handler that returns null unconditionally.
caps="$(drive "$INIT")"
hover_req='{"jsonrpc":"2.0","id":3,"method":"textDocument/hover","params":{"textDocument":{"uri":"'"$URI"'"},"position":{"line":2,"character":4}}}'
comp_req='{"jsonrpc":"2.0","id":4,"method":"textDocument/completion","params":{"textDocument":{"uri":"'"$URI"'"},"position":{"line":2,"character":4}}}'

if has "$caps" '"hoverProvider":true'; then
  resp="$(drive "$INIT" "$(open_doc "$URI" "$GOOD")" "$hover_req")"
  ! has "$resp" '"id":3,"result":null'
  check "hoverProvider is advertised, so hover must answer" $?
else
  echo "SKIP hover is not advertised (honest: the handler is not wired yet)"
fi

if has "$caps" '"definitionProvider":true'; then
  resp="$(drive "$INIT" "$(open_doc "$DEF_URI" "$DEF_SRC")" "$(def_req 24 5 9)")"
  ! has "$resp" '"id":24,"result":null'
  check "definitionProvider is advertised, so definition must answer" $?
else
  echo "SKIP definition is not advertised"
fi

if has "$caps" '"completionProvider"'; then
  resp="$(drive "$INIT" "$(open_doc "$URI" "$GOOD")" "$comp_req")"
  ! has "$resp" -E '"id":4,"result":(\[\]|null)'
  check "completionProvider is advertised, so completion must answer" $?
else
  echo "SKIP completion is not advertised (honest: the handler is not wired yet)"
fi

# --- 4. input that is not valid UTF-8 --------------------------------------------
# Stdin is read as bytes and decoded by the server. Text that is not valid UTF-8 is a malformed
# message like any other: it is dropped and the server keeps answering.
raw_drive() {
  "$SPROUTD" --lsp "$STDLIB" 2>/dev/null \
    | tr -d '\r' \
    | awk '{gsub(/Content-Length: [0-9]+/, "\n"); print}' \
    | grep '^{'
}
# A header line that is not valid UTF-8 is skipped; the Content-Length line after it still counts.
resp="$( { printf 'X-Bad: \377\r\n'; printf '%s\n' "$INIT" | frame; } | raw_drive )"
has "$resp" '"id":1'
check "a header line that is not valid UTF-8 is skipped" $?
# A body that is not valid UTF-8 is dropped, and the next message is answered.
resp="$( { printf 'Content-Length: 3\r\n\r\n{\377}'; printf '%s\n' "$INIT" | frame; } | raw_drive )"
has "$resp" '"id":1'
check "a body that is not valid UTF-8 is dropped, the next message is answered" $?

# --- 6. broken framing -----------------------------------------------------------
# Without a usable length there is no telling where the next message starts, so the server
# stops: a message on stderr, status 1, and no answer to anything after it.
framing() { # raw input on stdin; sets out, err, status
  local errfile
  errfile="$(mktemp)"
  out="$("$SPROUTD" --lsp "$STDLIB" 2>"$errfile")"
  status=$?
  err="$(cat "$errfile")"
  rm -f "$errfile"
}
framed_init="$(printf '%s\n' "$INIT" | frame)"
rejects() { # label, expected message, raw bytes as a printf format
  framing < <(printf "$3"; printf '%s' "$framed_init")
  { has "$err" "$2" && [ "$status" -eq 1 ] && ! has "$out" '"id":1'; }
  check "$1" $?
}
rejects "a negative length stops the server" 'invalid Content-Length' 'Content-Length: -5\r\n\r\n{}'
rejects "a length that is not a number stops the server" 'invalid Content-Length' 'Content-Length: abc\r\n\r\n{}'
rejects "a bad length next to a good one stops the server" 'invalid Content-Length' \
  'Content-Length: 2\r\nContent-Length: -5\r\n\r\n{}'
rejects "a missing length stops the server" 'no Content-Length' 'Content-Type: x\r\n\r\n{}'

for input in 'Content-Length: 50\r\n\r\n{}' 'Content-Length: 5\r\n'; do
  framing < <(printf "$input")
  { has "$err" 'ended inside a message' && [ "$status" -eq 1 ]; }
  check "input cut short is reported: $input" $?
done

# The controls: a normal end of input is silent and succeeds, a trailing newline included, and a
# header spelled another way is read.
for tail in '' '\n' '\r\n\r\n'; do
  framing < <(printf '%s' "$framed_init"; printf "$tail")
  { has "$out" '"id":1' && [ -z "$err" ] && [ "$status" -eq 0 ]; }
  check "a normal end of input is silent, after '$tail'" $?
done
framing < <(printf 'content-length:%d\r\n\r\n%s' "${#INIT}" "$INIT")
has "$out" '"id":1'
check "a header in lower case with no space is read" $?

if [ "$fail" -eq 0 ]; then echo "==> lsp smoke: OK"; else echo "==> lsp smoke: FAILED"; fi
exit $fail
