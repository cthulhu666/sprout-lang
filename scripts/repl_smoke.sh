#!/usr/bin/env bash
# Gate: the REPL on piped stdin: `:{ ... :}` blocks over several lines, lines that are not
# valid UTF-8, and `:load` / `:reload` of a file whose private names then work at the prompt.
#
# A `String` cannot hold such a line, so the REPL reads it as an error. Outside a `:{ ... :}` block
# the line is skipped with a message. Inside one it cancels the block: the block must not run
# without a line it could not read, so the function it declares stays undefined.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SPROUTD="$ROOT/build/sproutd"
fail=0

# shellcheck source=scripts/test_lib.sh
source "$ROOT/scripts/test_lib.sh"

if [ ! -x "$SPROUTD" ]; then
  echo "ERROR: $SPROUTD not found; run: just build-sproutd" >&2
  exit 1
fi

check() { # label, condition-already-evaluated (0 = pass)
  if [ "$2" -eq 0 ]; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi
}

T="$(mktemp -d)"
REPL_PID=""
cleanup() {
  exec 9>&- 2>/dev/null
  if [ -n "$REPL_PID" ]; then kill "$REPL_PID" 2>/dev/null; fi
  rm -rf "$T"
}
trap cleanup EXIT

# The REPL, with a runtime object cache of the script's own.
sproutd() { XDG_CACHE_HOME="$T/cache" "$SPROUTD" "$@"; }

# Control: the same block, every line readable, declares f.
out="$(printf ':{\nfn f() -> Int = 1\n:}\nf()\n' | sproutd 2>&1)"
has "$out" -x '1'
check "a block of readable lines declares its function" $?

# The block with a line that is not valid UTF-8 is cancelled, with a message.
out="$(printf ':{\nfn f() -> Int = 1\n\351\n:}\nf()\n' | sproutd 2>&1)"
has "$out" 'input line is not valid UTF-8; block cancelled'
check "an unreadable line inside a block cancels it, with a message" $?
# ... and the function is not defined: calling it is an error, not the value 1.
! has "$out" -x '1'
check "the cancelled block's function is not defined" $?
has "$out" 'Unknown variable: f'
check "the session went on and answered the later line" $?
! has "$out" 'parse'
check "the rest of the cancelled block was not read as input" $?

# Outside a block the line is skipped with a message and the session goes on.
out="$(printf '\351\n1 + 1\n' | sproutd 2>&1)"
has "$out" 'input line is not valid UTF-8; skipped'
check "an unreadable line outside a block is skipped, with a message" $?
has "$out" -x '2'
check "the line after a skipped one is evaluated" $?

# Blocks spanning several lines: a function body, a class and its instance, and blocks mixed with
# single-line submissions that use what earlier ones declared.
out="$(printf ':{\nfn fact(n: Int) -> Int =\n  if n <= 1 then 1\n  else n * fact(n - 1)\n:}\nfact(5)\n' | sproutd 2>&1)"
check "a multi-line function block runs" $?
has "$out" -x '120'
check "a multi-line function block declares its function" $?

out="$(printf ':{\nclass Sized a\n  fn size(v: a) -> Int\n:}\n:{\ninstance Sized Int\n  fn size(v: Int) -> Int = v\n:}\nsize(4)\n' | sproutd 2>&1)"
check "a class block and an instance block run" $?
has "$out" -x '4'
check "a method declared by class and instance blocks is callable" $?

out="$(printf 'let x = 1\n:{\nfn g(a: Int) -> Int =\n  a + x\n:}\ng(2)\nprint_str("hi")\n:{\nfn h() -> Int = 3\n:}\nh()\n' | sproutd 2>&1)"
check "blocks mixed with single lines run" $?
has "$out" -x '3' && has "$out" -x 'hi' && [ "$(grep -cx '3' <<<"$out")" -eq 2 ]
check "each submission sees the ones before it" $?

# --- :load / :reload ------------------------------------------------------------------------
#
# These scenarios need state across a file edit, so the REPL runs on a fifo and the script
# sends one line at a time. `:help` after each line is the marker: it prints one fixed line
# without calling the service, so the output between two markers is that line's answer.

# <cwd>: start a REPL in <cwd> reading the fifo, its output going to $T/out.
repl_start() {
  rm -f "$T/in" "$T/out"; mkfifo "$T/in"; : > "$T/out"; marks=0
  (cd "$1" && XDG_CACHE_HOME="$T/cache" exec "$SPROUTD" < "$T/in" > "$T/out" 2>&1) &
  REPL_PID=$!
  exec 9> "$T/in"
}

repl_stop() {
  exec 9>&-
  wait "$REPL_PID" 2>/dev/null
  REPL_PID=""
}

# <line>: send it, wait for the marker, leave the answer in $answer.
step() {
  printf '%s\n:help\n' "$1" >&9
  marks=$((marks + 1))
  local waited=0
  while [ "$(grep -c '^Commands:' "$T/out")" -lt "$marks" ]; do
    sleep 0.2; waited=$((waited + 1))
    if [ "$waited" -gt 900 ]; then echo "TIMEOUT waiting for: $1" >&2; break; fi
  done
  answer="$(awk -v k="$marks" '/^Commands:/ { c++; next } c == k - 1 { print }' "$T/out")"
}

# <label> <fixed text>: the last answer contains the text.
answer_has() { has "$answer" -F -- "$2"; check "$1" $?; }
answer_lacks() { ! has "$answer" -F -- "$2"; check "$1" $?; }

mkdir -p "$T/proj/demo" "$T/proj2/demo" "$T/elsewhere" "$T/my dir"
printf 'module demo.other\n\nexport fn tag() -> Int = 7\n' > "$T/proj/demo/other.sprout"
printf 'module demo.other\n\nexport fn tag() -> Int = 8\n' > "$T/proj2/demo/other.sprout"
# <dir> <multiplier>: demo.mathy with a private helper and a main that prints.
write_mathy() {
  printf 'module demo.mathy\n\nimport demo.other (tag)\n\nfn helper(n: Int) -> Int = n * %s\n\nfn main() -> Unit !{IO} = print_str("MAIN RAN")\n' "$2" > "$1/demo/mathy.sprout"
}
write_mathy "$T/proj" 2
write_mathy "$T/proj2" 100
printf 'fn spaced_helper(n: Int) -> Int = n + 1000\n' > "$T/my dir/spaced.sprout"

repl_start "$T/elsewhere"

# A path relative to a directory other than the file's, and a file whose private fn is called.
step ":load ../proj/demo/mathy.sprout"
answer_has "load reports the module and its root" "loaded demo.mathy (root $T/proj)"
answer_lacks "loading does not run the file's main" "MAIN RAN"
step "helper(21)"
answer_has "a private function of the loaded file is called" "42"
step "tag()"
answer_has "a name the loaded file imports is in scope" "7"
step "import demo.other as o"
step "o.tag()"
answer_has "a sibling module of the loaded file resolves through its root" "7"
step "main()"
answer_has "main() runs the loaded file's main" "MAIN RAN"
step ":i Int"
answer_has ":instances is refused while a file is loaded" "not available while a file is loaded"

# An edit is picked up, and a broken edit is reported with its place.
write_mathy "$T/proj" 3
step ":reload"
answer_has "reload re-checks the edited file" "loaded demo.mathy"
step "helper(10)"
answer_has "the edit is in effect" "30"
step "fn mine() -> Int = helper(1)"
# A redefinition: the server replaces the declaration, the client's list appends it.
step "fn mine() -> Int = helper(1)"
step ":reload"
answer_lacks "a reload clears nothing" "cleared"
step "mine()"
answer_has "a prompt declaration survives a reload" "3"
printf 'module demo.mathy\n\nimport demo.other (tag)\n\nfn helper(n: Int) -> Int = "s"\n' > "$T/proj/demo/mathy.sprout"
step "helper(1)"
has "$answer" -E "$T/proj/demo/mathy.sprout:5:[0-9]+: "
check "an error in the loaded file shows path:line:col" $?
step ":reload"
has "$answer" -E "$T/proj/demo/mathy.sprout:5:[0-9]+: "
check "a reload of a broken file shows path:line:col" $?
write_mathy "$T/proj" 3
step "helper(1)"
answer_has "after the fix the file works without another load" "3"

# A file that is gone.
rm "$T/proj/demo/mathy.sprout"
step ":reload"
answer_has "reload of a deleted file is an error" "error:"
step "1 + 1"
answer_has "the session goes on after a failed reload" "2"
write_mathy "$T/proj" 3

# A second load of the same file keeps the prompt's declarations and imports.
step ":load $T/proj/demo/mathy.sprout"
answer_lacks "a load of the same file clears nothing" "cleared"
step "mine()"
answer_has "a prompt declaration survives a load of the same file" "3"

# A load of a different file, under another root, replaces the first and clears the prompt's.
step ":load $T/proj2/demo/mathy.sprout"
answer_has "a second load names its own root" "(root $T/proj2)"
answer_has "and says what it cleared" "; cleared prompt declarations and imports"
step "helper(1)"
answer_has "the second file's function is the one called" "100"
step "mine()"
answer_has "a prompt declaration is gone after loading a different file" "error: check: Unknown variable: mine"
step "o.tag()"
answer_has "a prompt import is gone after loading a different file" "error: check: Unknown variable: o.tag"
step "import demo.other as o"
step "o.tag()"
answer_has "a session import now resolves under the new root" "8"
repl_stop

# A path with a space, a headerless file, and nothing to reload.
repl_start "$T"
step ":reload"
answer_has "reload with nothing loaded is an error" "nothing is loaded"
step ":load my dir/spaced.sprout"
answer_has "a headerless file loads" "no module header"
step "spaced_helper(1)"
answer_has "a path with a space loads, and its private function is called" "1001"
repl_stop

if [ "$fail" -eq 0 ]; then echo "==> repl smoke: OK"; else echo "==> repl smoke: FAILED"; fi
exit $fail
