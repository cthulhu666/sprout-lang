#!/usr/bin/env bash
# Generates the linear misuse grid (docs/linearity-bound-retro-2026-10-20.md §5 T2).
# Usage: scripts/gen_linear_grid.sh <out-root>
#   reject cells: <out-root>/tests/conformance/linear_grid/<path>__<misuse>.{spr,err}
#   accept cells: <out-root>/tests/conformance/run/linear_grid_<path>__<case>.{spr,out}
#   parse-time rejections: <out-root>/tests/conformance/parse_error/linear_grid_decl__<name>.{spr,err}
# A .err is a substring the `--phase check` output must contain.
#
# Rows (reach paths): direct, body, annsib, unannsib, inst, instb, method, mbound, ext,
# ctor, exist, tlet. Columns: copy, drop, step (discarded do-step), wild (`_ <-`), pass (to
# an unbounded generic), mode (a borrowing function where a consuming one is expected,
# §6.6), lend (ACCEPT: a lambda passed to `list_fold` reads a borrowed linear value, and the
# owner releases it after the call), comp (a list comprehension, which elaborates to
# `list_fold`, consumes a captured linear value), wildarm (a whole-arm `_` over the owned
# linear value), wildfield (a tuple component `_` over it), wildok (ACCEPT: a tuple component
# `_` over an `Int`, the linear component consumed; docs/linear-wildcard-v0.md), handle (a
# `handle` whose branch reads a linear value, effect-handlers-v0.md §6.4: REJECT when the
# operand consumes it, ACCEPT when the owner releases it after the `handle`), lmode (a lambda
# parameter's mode on a type it cannot apply to, in a program that may have no linear
# type; rows `body`, `annsib`, `unannsib`, `inst`, `ctor`, `tlet`, plus `nested`, a lambda
# inside a lambda). `_nolin`
# rows declare no linear type anywhere in the program. `mode`, `comp`, `wildarm`,
# `wildfield`, `handle` and `lmode` cells mark the line their error is reported on with `#~^ ERROR`
# (scripts/error_line_marker.sh).
# `inst` also holds one cell per way a dictionary reaches an instance: nested context,
# superclass, tuple head, method value, an enclosing bound, an instance method's bound.
# Every cell on the linear ADT header repeats as `w_<name>` on a linear wrap (HDR_W).
#
# N/A cells (not generated):
#   - direct/inst/method/ext/ctor/exist/tlet _nolin: they need a linear value to reach
#     the generic; with no linear type there is none.
#   - exist pack without the bound: type_error/linear_bound_existential_pack, which carries
#     the hint's fixed file.
#   - ctor pass of a bound variable: a data parameter takes no bound (§6.1).
#   - method/ext mode: an unbounded variable is never linear, so the modes coincide there;
#     its misuse is the `pass` cell's. An extern has no body to hold the pair.
#   - ext lend/comp: an extern has no body to hold a lambda or a comprehension.
#   - method lend/comp: the method's own variable is unbounded, so never linear; a linear
#     value reaching its body is the `inst` row's. `mbound` is the bounded form.
#   - any _nolin lend/comp: no linear value to borrow or consume.
#   - inst, ctor, exist, tlet, direct lend/comp: hosted on a concrete `L` (or a holder of
#     one), since an unbounded variable cannot be linear there. So are the same rows'
#     wildarm/wildfield/wildok, where `wild` pins the call-site error instead.
#   - method wildarm/wildfield/wildok: the method's own variable is unbounded, so never
#     linear; a linear value reaching its body is the `inst` row's.
#   - ext/method handle: an extern has no body to hold a `handle`, and the method's own
#     variable is unbounded, so never linear; `mbound` is the bounded form.
#   - any _nolin handle: no linear value for a branch to read.
#   - lmode outside direct with the linear header: there the pass runs whatever the
#     body holds, so the `_nolin` cells are the ones that test the gate. instb/mbound/
#     exist/method/ext: an instance or class method body is the `inst` cell's host, and
#     an extern has no body.
#   - inst, ctor, exist, tlet, direct handle: hosted on a concrete `L` (or a holder of one).
#   - ext wildok: an accept cell must link, and no runtime extern is generic over a linear
#     value; ext wildarm/wildfield declare the extern with `where linear a`.
#   - annsib wild*: both members carry `where linear a`, so the `_` in the second one is
#     the rule's, not the unbounded sibling's call-site error that `wild` pins.
set -euo pipefail

OUT="${1:?usage: gen_linear_grid.sh <out-root>}"
R="$OUT/tests/conformance/linear_grid"
A="$OUT/tests/conformance/run"
P="$OUT/tests/conformance/parse_error"
rm -rf "$R"; rm -f "$A"/linear_grid_* "$P"/linear_grid_*
mkdir -p "$R" "$A" "$P"

HDR_L='module main

type linear L = L Int

fn close(l: L) -> Int = match l with | L n -> n

fn dup(z: b) -> (b, b) = (z, z)
'
# The same `L` as a linear wrap: every HDR_L cell runs again under it as `w_<name>`,
# since `L(1)` and `| L n ->` read the same either way (docs/linear-wrap-v0.md §8).
HDR_W='module main

wrap linear L = Int

fn close(l: L) -> Int = match l with | L n -> n

fn dup(z: b) -> (b, b) = (z, z)
'
HDR_N='module main

fn dup(z: b) -> (b, b) = (z, z)
'
HDR_B='module main
'

# emit <dir> <prefix> <ext> <hdr> <name> <expected>  (program body on stdin)
emit() {
  local body
  body="$(cat; printf x)"; body="${body%x}"
  { printf '%s\n' "$4"; printf '%s' "$body"; } > "$1/$2$5.spr"
  printf '%s\n' "$6" > "$1/$2$5.$3"
  if [ "$4" = "$HDR_L" ]; then
    { printf '%s\n' "$HDR_W"; printf '%s' "$body"; } > "$1/$2w_$5.spr"
    printf '%s\n' "$6" > "$1/$2w_$5.$3"
  fi
}
# rej <hdr> <name> <err>: a reject cell.
rej() { emit "$R" "" err "$@"; }
# rejp <hdr> <name> <err>: rejected at parse time, so it lives in parse_error/, which
# the pre-commit lint skips (a file that must not parse cannot be linted).
rejp() { emit "$P" linear_grid_ err "$@"; }
# acc <hdr> <name> <stdout>: an accept cell.
acc() { emit "$A" linear_grid_ out "$@"; }
# bound_msg <callee var> <bounded fn>: the obligation error's key phrase.
bound_msg() {
  printf 'takes `%s` as a value it may copy or drop, and `%s`'"'"'s `a` is linear under its `where linear a`' "$1" "$2"
}

TAKES='takes `a` as a value it may copy or drop'
# inst_msg <class> <head> <var> <reason>: the dictionary walk's error (§6.7).
inst_msg() {
  printf 'the `%s` instance for `%s` takes `%s` as a value it may copy or drop, and %s; if the instance uses its `%s` exactly once, add `where linear %s` to its head' "$1" "$2" "$3" "$4" "$3" "$3"
}
LIN='`L` is linear'

# ── direct: unbounded generic called at a linear type ─────────────────────────
rej "$HDR_L" direct__copy "$TAKES" <<'EOF'
fn g(x: a) -> (a, a) = (x, x)

fn main() -> Unit !{IO} = match g(L(1)) with | (p, q) -> print(int_to_string(close(p) + close(q)))
EOF
rej "$HDR_L" direct__drop "$TAKES" <<'EOF'
fn g(x: a, y: Int) -> Int = y

fn main() -> Unit !{IO} = print(int_to_string(g(L(1), 2)))
EOF
rej "$HDR_L" direct__step "$TAKES" <<'EOF'
fn g(x: a) -> Int =
  do
    x
    1

fn main() -> Unit !{IO} = print(int_to_string(g(L(1))))
EOF
rej "$HDR_L" direct__wild "$TAKES" <<'EOF'
fn g(x: a) -> Int !{IO} =
  do
    _ <- after(print("w"), x)
    1

fn main() -> Unit !{IO} = print(int_to_string(g(L(1))))
EOF
rej "$HDR_L" direct__pass "$TAKES" <<'EOF'
fn g(x: a) -> (a, a) = dup(x)

fn main() -> Unit !{IO} = match g(L(1)) with | (p, q) -> print(int_to_string(close(p) + close(q)))
EOF

# ── body: a declaration's own `where linear a` ────────────────────────────────
body_cells() { # suffix hdr value show
  local s="$1" h="$2" v="$3" show="$4"
  rej "$h" "body${s}__copy" "is used up twice" <<EOF
fn g(x: a) -> (a, a) where linear a = (x, x)

fn main() -> Unit !{IO} = match g($v) with | (p, q) -> print(int_to_string($show(p) + $show(q)))
EOF
  rej "$h" "body${s}__drop" "is never used" <<EOF
fn g(x: a, y: Int) -> Int where linear a = y

fn main() -> Unit !{IO} = print(int_to_string(g($v, 2)))
EOF
  rej "$h" "body${s}__step" "is referenced as a statement" <<EOF
fn g(x: a) -> Int where linear a =
  do
    x
    1

fn main() -> Unit !{IO} = print(int_to_string(g($v)))
EOF
  rej "$h" "body${s}__wild" '`_` drops a linear value' <<EOF
fn g(x: a) -> Int !{IO} where linear a =
  do
    _ <- after(print("w"), x)
    1

fn main() -> Unit !{IO} = print(int_to_string(g($v)))
EOF
  rej "$h" "body${s}__pass" "$(bound_msg b g)" <<EOF
fn g(x: a) -> (a, a) where linear a = dup(x)

fn main() -> Unit !{IO} = match g($v) with | (p, q) -> print(int_to_string($show(p) + $show(q)))
EOF
}
body_cells "" "$HDR_L" 'L(1)' close
body_cells _nolin "$HDR_N" 1 ''

# ── annsib: annotated binding-group sibling, no bound of its own ──────────────
annsib_cells() { # suffix hdr value show
  local s="$1" h="$2" v="$3" show="$4"
  local E="$(bound_msg a ping)"
  rej "$h" "annsib${s}__copy" "$E" <<EOF
fn ping(x: a, n: Int) -> (a, a) where linear a = pong(x, n)

fn pong(y: a, n: Int) -> (a, a) = if n > 0 then ping(y, n - 1) else (y, y)

fn main() -> Unit !{IO} = match ping($v, 2) with | (p, q) -> print(int_to_string($show(p) + $show(q)))
EOF
  rej "$h" "annsib${s}__drop" "$E" <<EOF
fn ping(x: a, n: Int) -> Int where linear a = pong(x, n)

fn pong(y: a, n: Int) -> Int = if n > 0 then ping(y, n - 1) else 1

fn main() -> Unit !{IO} = print(int_to_string(ping($v, 2)))
EOF
  rej "$h" "annsib${s}__step" "$E" <<EOF
fn stmt(y: a) -> Int =
  do
    y
    1

fn ping(x: a, n: Int) -> Int where linear a = pong(x, n)

fn pong(y: a, n: Int) -> Int = if n > 0 then ping(y, n - 1) else stmt(y)

fn main() -> Unit !{IO} = print(int_to_string(ping($v, 2)))
EOF
  rej "$h" "annsib${s}__wild" "$E" <<EOF
fn ping(x: a, n: Int) -> Int !{IO} where linear a = pong(x, n)

fn pong(y: a, n: Int) -> Int !{IO} =
  if n > 0 then ping(y, n - 1)
  else
    do
      _ <- after(print("w"), y)
      1

fn main() -> Unit !{IO} = print(int_to_string(ping($v, 2)))
EOF
  rej "$h" "annsib${s}__pass" "$E" <<EOF
fn ping(x: a, n: Int) -> (a, a) where linear a = pong(x, n)

fn pong(y: a, n: Int) -> (a, a) = if n > 0 then ping(y, n - 1) else dup(y)

fn main() -> Unit !{IO} = match ping($v, 2) with | (p, q) -> print(int_to_string($show(p) + $show(q)))
EOF
}
annsib_cells "" "$HDR_L" 'L(1)' close
annsib_cells _nolin "$HDR_N" 1 ''

# ── unannsib: unannotated sibling handed the bounded variable ─────────────────
unannsib_cells() { # suffix hdr value show
  local s="$1" h="$2" v="$3" show="$4"
  rej "$h" "unannsib${s}__copy" "is used up twice" <<EOF
fn ping(x: a, n: Int) -> (a, a) where linear a = pong(x, n)

fn pong(y, n: Int) = if n > 0 then ping(y, n - 1) else (y, y)

fn main() -> Unit !{IO} = match ping($v, 2) with | (p, q) -> print(int_to_string($show(p) + $show(q)))
EOF
  rej "$h" "unannsib${s}__drop" "is used in some branches but not others" <<EOF
fn ping(x: a, n: Int) -> Int where linear a = pong(x, n)

fn pong(y, n: Int) = if n > 0 then ping(y, n - 1) else 1

fn main() -> Unit !{IO} = print(int_to_string(ping($v, 2)))
EOF
  rej "$h" "unannsib${s}__step" "is referenced as a statement" <<EOF
fn ping(x: a, n: Int) -> Int where linear a = pong(x, n)

fn pong(y, n: Int) =
  if n > 0 then ping(y, n - 1)
  else
    do
      y
      1

fn main() -> Unit !{IO} = print(int_to_string(ping($v, 2)))
EOF
  rej "$h" "unannsib${s}__wild" '`_` drops a linear value' <<EOF
fn ping(x: a, n: Int) -> Int !{IO} where linear a = pong(x, n)

fn pong(y, n: Int) =
  if n > 0 then ping(y, n - 1)
  else
    do
      _ <- after(print("w"), y)
      1

fn main() -> Unit !{IO} = print(int_to_string(ping($v, 2)))
EOF
  rej "$h" "unannsib${s}__pass" "$(bound_msg b ping)" <<EOF
fn ping(x: a, n: Int) -> (a, a) where linear a = pong(x, n)

fn pong(y, n: Int) = if n > 0 then ping(y, n - 1) else dup(y)

fn main() -> Unit !{IO} = match ping($v, 2) with | (p, q) -> print(int_to_string($show(p) + $show(q)))
EOF
}
unannsib_cells "" "$HDR_L" 'L(1)' close
unannsib_cells _nolin "$HDR_N" 1 ''

# ── inst: an instance head's variable, reached through a dictionary (§6.7) ─────
rej "$HDR_L" inst__copy "$(inst_msg Dup2 'Maybe a' a "$LIN")" <<'EOF'
class Dup2 t
  fn dup2(x: t) -> (t, t)

instance Dup2 (Maybe a)
  fn dup2(x: Maybe a) -> (Maybe a, Maybe a) = (x, x)

fn eat(m: Maybe L) -> Int = match m with | Just l -> close(l) | Nothing -> 0

fn main() -> Unit !{IO} = match dup2(Just (L(1))) with | (p, q) -> print(int_to_string(eat(p) + eat(q)))
EOF
rej "$HDR_L" inst__drop "$(inst_msg Drop2 'Maybe a' a "$LIN")" <<'EOF'
class Drop2 t
  fn drop2(x: t) -> Int

instance Drop2 (Maybe a)
  fn drop2(x: Maybe a) -> Int = 1

fn main() -> Unit !{IO} = print(int_to_string(drop2(Just (L(1)))))
EOF
rej "$HDR_L" inst__step "$(inst_msg Count 'Maybe a' a "$LIN")" <<'EOF'
class Count t
  fn count(x: t) -> Int

fn first(m: Maybe a) -> a = match m with | Just v -> v | Nothing -> panic("none")

instance Count (Maybe a)
  fn count(x: Maybe a) -> Int =
    do
      first(x)
      0

fn main() -> Unit !{IO} = print(int_to_string(count(Just (L(1)))))
EOF
rej "$HDR_L" inst__wild "$(inst_msg Count 'Maybe a' a "$LIN")" <<'EOF'
class Count t
  fn count(x: t) -> Maybe Int

instance Count (Maybe a)
  fn count(x: Maybe a) -> Maybe Int =
    do
      _ <- x
      Just(0)

fn main() -> Unit !{IO} =
  print(match count(Just (L(1))) with | Just n -> int_to_string(n) | Nothing -> "none")
EOF
rej "$HDR_L" inst__pass "$(inst_msg Dup2 'Maybe a' a "$LIN")" <<'EOF'
class Dup2 t
  fn dup2(x: t) -> (t, t)

instance Dup2 (Maybe a)
  fn dup2(x: Maybe a) -> (Maybe a, Maybe a) = dup(x)

fn eat(m: Maybe L) -> Int = match m with | Just l -> close(l) | Nothing -> 0

fn main() -> Unit !{IO} = match dup2(Just (L(1))) with | (p, q) -> print(int_to_string(eat(p) + eat(q)))
EOF

TAKER='class Taker t
  fn take(x: t) -> Int

instance Taker L
  fn take(x: L) -> Int = close(x)

type Box a = | Box a

type Wrap a = | Wrap a
'
# A context dictionary: `Box` is bounded, the `Wrap` inside it is not.
rej "$HDR_L" inst__nested_ctx "$(inst_msg Taker 'Wrap a' a "$LIN")" <<EOF
$TAKER
instance Taker (Box a) where linear a, Taker a
  fn take(x: Box a) -> Int = match x with | Box y -> take(y)

instance Taker (Wrap a) where Taker a
  fn take(x: Wrap a) -> Int = match x with | Wrap y -> take(y)

fn main() -> Unit !{IO} = print(int_to_string(take(Box (Wrap (L(1))))))
EOF
# A superclass dictionary, packed beside the one the call names.
rej "$HDR_L" inst__super "$(inst_msg Base 'Maybe a' a "$LIN")" <<'EOF'
class Base t
  fn base(x: t) -> Int

class Sub t where Base t
  fn sub(x: t) -> t

instance Base (Maybe a)
  fn base(x: Maybe a) -> Int = 0

instance Sub (Maybe a) where linear a
  fn sub(x: Maybe a) -> Maybe a = x

fn main() -> Unit !{IO} = print(int_to_string(match sub(Just (L(1))) with | Just l -> close(l) | Nothing -> 0))
EOF
rej "$HDR_L" inst__tuple "$(inst_msg Taker '(a, b)' a "$LIN")" <<EOF
$TAKER
instance Taker (a, b)
  fn take(x: (a, b)) -> Int = 0

fn main() -> Unit !{IO} = print(int_to_string(take((L(1), 2))))
EOF
# A method passed as a value: its dictionary is built where it is named.
rej "$HDR_L" inst__method_ref "$(inst_msg Taker 'Box a' a "$LIN")" <<EOF
$TAKER
instance Taker (Box a) where Taker a
  fn take(x: Box a) -> Int = match x with | Box y -> take(y) + take(y)

fn apply(f: Box L -> Int, b: Box L) -> Int = f(b)

fn main() -> Unit !{IO} = print(int_to_string(apply(take, Box (L(1)))))
EOF
# The enclosing declaration's own bound makes its `a` linear at the dictionary.
rej "$HDR_L" inst__fwd_bounded "$(inst_msg Taker 'Box a' a '`wrapit`'"'"'s `a` is linear under its `where linear a`')" <<EOF
$TAKER
instance Taker (Box a) where Taker a
  fn take(x: Box a) -> Int = match x with | Box y -> take(y) + take(y)

fn wrapit(x: a) -> Int where linear a, Taker a = take(Box(x))

fn main() -> Unit !{IO} = print(int_to_string(wrapit(L(1))))
EOF
# The instance head's own bound makes its `a` linear at a dictionary in its body.
rej "$HDR_L" inst__head_bounded "$(inst_msg Taker 'Wrap a' a '`Taker (Box a)`'"'"'s `a` is linear under its `where linear a`')" <<EOF
$TAKER
instance Taker (Wrap a) where Taker a
  fn take(x: Wrap a) -> Int = match x with | Wrap y -> take(y) + take(y)

instance Taker (Box a) where linear a, Taker a
  fn take(x: Box a) -> Int = match x with | Box y -> take(Wrap(y))

fn main() -> Unit !{IO} = print(int_to_string(take(Box (L(1)))))
EOF
# An instance method's own bound, spelled as the instance writes it.
rej "$HDR_L" inst__method_bound "$(inst_msg Taker 'Box a' a '`m`'"'"'s `b` is linear under its `where linear b`')" <<EOF
$TAKER
instance Taker (Box a) where Taker a
  fn take(x: Box a) -> Int = match x with | Box y -> take(y) + take(y)

class K t
  fn m(s: t, x: c) -> Int where linear c, Taker c

instance K Int
  fn m(s: Int, x: b) -> Int where linear b, Taker b = take(Box(x))

fn main() -> Unit !{IO} = print(int_to_string(m(0, L(1))))
EOF
# Prelude instances that cannot take the bound: each drops a value on some path.
rej "$HDR_L" inst__prelude_eq_maybe "$(inst_msg Eq 'Maybe a' a "$LIN")" <<'EOF'
instance Eq L
  fn eq(x: L, y: L) -> Bool = close(x) == close(y)

fn main() -> Unit !{IO} = print(if Just(L(1)) == Just (L(2)) then "eq" else "ne")
EOF
rej "$HDR_L" inst__prelude_list_eq "$(inst_msg Eq 'List a' a "$LIN")" <<'EOF'
instance Eq L
  fn eq(x: L, y: L) -> Bool = close(x) == close(y)

fn main() -> Unit !{IO} = print(if [L(1)] == [L(2)] then "eq" else "ne")
EOF

# ── instb: an instance head's own `where linear a` ────────────────────────────
instb_cells() { # suffix hdr value type eat-body
  local s="$1" h="$2" v="$3" ty="$4" eat="$5" jv
  # `Just` applied as fmt writes it: spaced before a call, not before a literal.
  if [[ "$v" == *"("* ]]; then jv="Just ($v)"; else jv="Just($v)"; fi
  rej "$h" "instb${s}__copy" "is used up twice" <<EOF
class Dup2 t
  fn dup2(x: t) -> (t, t)

instance Dup2 (Maybe a) where linear a
  fn dup2(x: Maybe a) -> (Maybe a, Maybe a) = (x, x)

fn eat(m: Maybe $ty) -> Int = $eat

fn main() -> Unit !{IO} = match dup2($jv) with | (p, q) -> print(int_to_string(eat(p) + eat(q)))
EOF
  rej "$h" "instb${s}__drop" "is never used" <<EOF
class Drop2 t
  fn drop2(x: t, n: Int) -> Int

instance Drop2 (Maybe a) where linear a
  fn drop2(x: Maybe a, n: Int) -> Int = n

fn main() -> Unit !{IO} = print(int_to_string(drop2($jv, 1)))
EOF
  rej "$h" "instb${s}__step" "is referenced as a statement" <<EOF
class Count t
  fn count(x: t) -> Int

instance Count (Maybe a) where linear a
  fn count(x: Maybe a) -> Int =
    do
      x
      0

fn main() -> Unit !{IO} = print(int_to_string(count($jv)))
EOF
  rej "$h" "instb${s}__wild" '`_` drops a linear value' <<EOF
class Count t
  fn count(x: t) -> Int !{IO}

instance Count (Maybe a) where linear a
  fn count(x: Maybe a) -> Int !{IO} =
    match x with
    | Just y ->
      do
        _ <- after(print("w"), y)
        0
    | Nothing -> 0

fn main() -> Unit !{IO} = print(int_to_string(count($jv)))
EOF
  rej "$h" "instb${s}__pass" "$(bound_msg b 'Dup2 (Maybe a)')" <<EOF
class Dup2 t
  fn dup2(x: t) -> (t, t)

instance Dup2 (Maybe a) where linear a
  fn dup2(x: Maybe a) -> (Maybe a, Maybe a) = dup(x)

fn eat(m: Maybe $ty) -> Int = $eat

fn main() -> Unit !{IO} = match dup2($jv) with | (p, q) -> print(int_to_string(eat(p) + eat(q)))
EOF
}
instb_cells "" "$HDR_L" 'L(1)' L 'match m with | Just l -> close(l) | Nothing -> 0'
instb_cells _nolin "$HDR_N" 1 Int 'maybe_with_default(0, m)'

# ── method: a class method's own variable, unbounded ──────────────────────────
rej "$HDR_L" method__copy "$TAKES" <<'EOF'
class K t
  fn m(s: t, x: a) -> (a, a)

instance K Int
  fn m(s: Int, x: a) -> (a, a) = (x, x)

fn main() -> Unit !{IO} = match m(0, L(1)) with | (p, q) -> print(int_to_string(close(p) + close(q)))
EOF
rej "$HDR_L" method__drop "$TAKES" <<'EOF'
class K t
  fn m(s: t, x: a) -> Int

instance K Int
  fn m(s: Int, x: a) -> Int = s

fn main() -> Unit !{IO} = print(int_to_string(m(0, L(1))))
EOF
rej "$HDR_L" method__step "$TAKES" <<'EOF'
class K t
  fn m(s: t, x: a) -> Int

instance K Int
  fn m(s: Int, x: a) -> Int =
    do
      x
      s

fn main() -> Unit !{IO} = print(int_to_string(m(0, L(1))))
EOF
rej "$HDR_L" method__wild "$TAKES" <<'EOF'
class K t
  fn m(s: t, x: a) -> Int !{IO}

instance K Int
  fn m(s: Int, x: a) -> Int !{IO} =
    do
      _ <- after(print("w"), x)
      s

fn main() -> Unit !{IO} = print(int_to_string(m(0, L(1))))
EOF
rej "$HDR_L" method__pass "$TAKES" <<'EOF'
class K t
  fn m(s: t, x: a) -> (a, a)

instance K Int
  fn m(s: Int, x: a) -> (a, a) = dup(x)

fn main() -> Unit !{IO} = match m(0, L(1)) with | (p, q) -> print(int_to_string(close(p) + close(q)))
EOF

# ── mbound: a class method's own variable with `where linear a` ───────────────
mbound_cells() { # suffix hdr value show
  local s="$1" h="$2" v="$3" show="$4"
  rej "$h" "mbound${s}__copy" "is used up twice" <<EOF
class K t
  fn m(s: t, x: a) -> (a, a) where linear a

instance K Int
  fn m(s: Int, x: a) -> (a, a) where linear a = (x, x)

fn main() -> Unit !{IO} = match m(0, $v) with | (p, q) -> print(int_to_string($show(p) + $show(q)))
EOF
  rej "$h" "mbound${s}__drop" "is never used" <<EOF
class K t
  fn m(s: t, x: a) -> Int where linear a

instance K Int
  fn m(s: Int, x: a) -> Int where linear a = s

fn main() -> Unit !{IO} = print(int_to_string(m(0, $v)))
EOF
  rej "$h" "mbound${s}__step" "is referenced as a statement" <<EOF
class K t
  fn m(s: t, x: a) -> Int where linear a

instance K Int
  fn m(s: Int, x: a) -> Int where linear a =
    do
      x
      s

fn main() -> Unit !{IO} = print(int_to_string(m(0, $v)))
EOF
  rej "$h" "mbound${s}__wild" '`_` drops a linear value' <<EOF
class K t
  fn m(s: t, x: a) -> Int !{IO} where linear a

instance K Int
  fn m(s: Int, x: a) -> Int !{IO} where linear a =
    do
      _ <- after(print("w"), x)
      s

fn main() -> Unit !{IO} = print(int_to_string(m(0, $v)))
EOF
  rej "$h" "mbound${s}__pass" "$(bound_msg b m)" <<EOF
class K t
  fn m(s: t, x: a) -> (a, a) where linear a

instance K Int
  fn m(s: Int, x: a) -> (a, a) where linear a = dup(x)

fn main() -> Unit !{IO} = match m(0, $v) with | (p, q) -> print(int_to_string($show(p) + $show(q)))
EOF
}
mbound_cells "" "$HDR_L" 'L(1)' close
mbound_cells _nolin "$HDR_N" 1 ''

# ── ext: an extern that takes the variable without a bound ────────────────────
rej "$HDR_L" ext__copy "$TAKES" <<'EOF'
extern fn ext_dup(x: a) -> (a, a)

fn main() -> Unit !{IO} = match ext_dup(L(1)) with | (p, q) -> print(int_to_string(close(p) + close(q)))
EOF
rej "$HDR_L" ext__drop "$TAKES" <<'EOF'
extern fn ext_drop(x: a) -> Int

fn main() -> Unit !{IO} = print(int_to_string(ext_drop(L(1))))
EOF
rej "$HDR_L" ext__step "this step discards a linear value" <<'EOF'
extern fn ext_id(x: a) -> a

fn main() -> Unit !{IO} =
  do
    ext_id(L(1))
    print("x")
EOF
rej "$HDR_L" ext__wild '`_` drops a linear value' <<'EOF'
extern fn ext_io(x: a) -> a !{IO}

fn main() -> Unit !{IO} =
  do
    _ <- ext_io(L(1))
    print("x")
EOF
rej "$HDR_L" ext__pass "$(bound_msg a g)" <<'EOF'
extern fn ext_id(x: a) -> a

fn g(x: a) -> a where linear a = ext_id(x)

fn main() -> Unit !{IO} = print(int_to_string(close(g(L(1)))))
EOF

# ── ctor: a constructor stores its argument; containment tracks the holder ────
rej "$HDR_L" ctor__copy "is used up twice" <<'EOF'
type Box a = Box a

fn eat(b: Box L) -> Int = match b with | Box l -> close(l)

fn main() -> Unit !{IO} =
  do
    let b = Box(L(1))
    print(int_to_string(eat(b) + eat(b)))
EOF
rej "$HDR_L" ctor__drop "is never used" <<'EOF'
type Box a = Box a

fn main() -> Unit !{IO} =
  do
    let b = Box(L(1))
    print("x")
EOF
rej "$HDR_L" ctor__step "this step discards a linear value" <<'EOF'
type Box a = Box a

fn main() -> Unit !{IO} =
  do
    Box(L(1))
    print("x")
EOF
rej "$HDR_L" ctor__wild '`_` drops a linear value' <<'EOF'
type Box a = Box a

fn main() -> Unit !{IO} =
  do
    _ <- after(print("w"), Box (L(1)))
    print("x")
EOF
rej "$HDR_L" ctor__pass "$TAKES" <<'EOF'
type Box a = Box a

fn ident(x: a) -> a = x

fn main() -> Unit !{IO} = match ident(Box (L(1))) with | Box l -> print(int_to_string(close(l)))
EOF

# ── exist: a constructor's `where linear a`, and what a match unpacks ─────────
# The bound makes `Boxed` linear whatever it carries; the unpacked `x` is linear too.
EXB='class Taker a
  fn take(x: a) -> Int

instance Taker L
  fn take(x: L) -> Int = close(x)

instance Taker Int
  fn take(x: Int) -> Int = x

type Boxed = | exists a. Boxed a where linear a, Taker a

fn unbox(b: Boxed) -> Int = match b with | Boxed x -> take(x)
'
UNPACKED='`Boxed`'"'"'s `a` is linear under its `where linear a`'
rej "$HDR_L" exist__copy "is used up twice" <<EOF
$EXB
fn main() -> Unit !{IO} =
  do
    let b = Boxed(L(1))
    print(int_to_string(unbox(b) + unbox(b)))
EOF
rej "$HDR_L" exist__drop "is never used" <<EOF
$EXB
fn main() -> Unit !{IO} =
  do
    let b = Boxed(L(1))
    print("x")
EOF
rej "$HDR_L" exist__step "is referenced as a statement" <<EOF
$EXB
fn g(b: Boxed) -> Int =
  do
    b
    1

fn main() -> Unit !{IO} = print(int_to_string(g(Boxed (L(1)))))
EOF
rej "$HDR_L" exist__wild '`_` drops a linear value' <<EOF
$EXB
fn g(b: Boxed) -> Int !{IO} =
  do
    _ <- after(print("w"), b)
    1

fn main() -> Unit !{IO} = print(int_to_string(g(Boxed (L(1)))))
EOF
rej "$HDR_L" exist__pass 'takes `b` as a value it may copy or drop, and `main.Boxed` is linear' <<EOF
$EXB
fn main() -> Unit !{IO} = match dup(Boxed (L(1))) with | (p, q) -> print(int_to_string(unbox(p) + unbox(q)))
EOF
rej "$HDR_L" exist__nonlinear_copy "is used up twice" <<EOF
$EXB
fn main() -> Unit !{IO} =
  do
    let b = Boxed(1)
    print(int_to_string(unbox(b) + unbox(b)))
EOF
rej "$HDR_L" exist__unpack_copy "is used up twice" <<EOF
$EXB
fn twice(b: Boxed) -> Int = match b with | Boxed x -> take(x) + take(x)

fn main() -> Unit !{IO} = print(int_to_string(twice(Boxed (L(1)))))
EOF
rej "$HDR_L" exist__unpack_drop "is never used" <<EOF
$EXB
fn none(b: Boxed) -> Int = match b with | Boxed x -> 0

fn main() -> Unit !{IO} = print(int_to_string(none(Boxed (L(1)))))
EOF
rej "$HDR_L" exist__unpack_pass "takes \`b\` as a value it may copy or drop, and $UNPACKED" <<EOF
$EXB
fn pass(b: Boxed) -> Int = match b with | Boxed x -> match dup(x) with | (p, q) -> take(p) + take(q)

fn main() -> Unit !{IO} = print(int_to_string(pass(Boxed (L(1)))))
EOF
rej "$HDR_L" exist__unpack_dict "$(inst_msg Taker 'Box a' a "$UNPACKED")" <<EOF
$EXB
type Box a = | Box a

instance Taker (Box a)
  fn take(x: Box a) -> Int = 0

fn viabox(b: Boxed) -> Int = match b with | Boxed x -> take(Box(x))

fn main() -> Unit !{IO} = print(int_to_string(viabox(Boxed (L(1)))))
EOF
rej "$HDR_L" exist__let_unpack_copy "is used up twice" <<EOF
$EXB
let k: Int = match Boxed(L(1)) with | Boxed x -> take(x) + take(x)

fn main() -> Unit !{IO} = print(int_to_string(k))
EOF
rej "$HDR_L" exist__let_unpack_drop "is never used" <<EOF
$EXB
let k: Int = match Boxed(L(1)) with | Boxed x -> 0

fn main() -> Unit !{IO} = print(int_to_string(k))
EOF

# ── tlet: a top-level `let` is generalized and takes no bound ─────────────────
TLET='a top-level `let` takes no bound'
rej "$HDR_L" tlet__copy "$TLET" <<'EOF'
let dupl = \x -> (x, x)

fn main() -> Unit !{IO} = match dupl(L(1)) with | (p, q) -> print(int_to_string(close(p) + close(q)))
EOF
rej "$HDR_L" tlet__drop "$TLET" <<'EOF'
let konst1 = \x -> 1

fn main() -> Unit !{IO} = print(int_to_string(konst1(L(1))))
EOF
rej "$HDR_L" tlet__step "$TLET" <<'EOF'
let stmt1 = \x ->
  do
    x
    1

fn main() -> Unit !{IO} = print(int_to_string(stmt1(L(1))))
EOF
rej "$HDR_L" tlet__wild "$TLET" <<'EOF'
let wild1 = \x ->
  do
    _ <- after(print("w"), x)
    1

fn main() -> Unit !{IO} = print(int_to_string(wild1(L(1))))
EOF
rej "$HDR_L" tlet__pass "$TLET" <<'EOF'
let fwd = \x -> dup(x)

fn main() -> Unit !{IO} = match fwd(L(1)) with | (p, q) -> print(int_to_string(close(p) + close(q)))
EOF

# ── mode: a borrowing function where a consuming one is expected (§6.6) ─────────
# The pair is decided at the declaration that holds it, so each cell marks that line.
MODE='these differ only in how the parameter is taken, and a `borrowing` parameter'"'"'s convention must match exactly in either direction: a borrowing function standing in for a consuming one leaves the value unreleased, and a consuming one standing in for a borrowing one releases a value its caller still owns'
MODEL='fn peek(l: borrowing L) -> Int = match l with | L n -> n

fn run(f: L -> Int, x: L) -> Int = f(x)
'
MODEA='fn peek_a(r: borrowing a) -> Int where linear a = 1

fn run_a(f: a -> Int, x: a) -> Int where linear a = f(x)
'
rej "$HDR_L" direct__mode "$MODE" <<EOF
$MODEL
fn g(x: L) -> Int = run(peek, x)
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(L(1))))
EOF
rej "$HDR_L" body__mode "$MODE" <<EOF
$MODEA
fn g(x: a) -> Int where linear a = run_a(peek_a, x)
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(L(1))))
EOF
rej "$HDR_L" annsib__mode "$MODE" <<EOF
$MODEL
fn ping(x: L, n: Int) -> Int = if n > 0 then pong(x, n - 1) else close(x)

fn pong(y: L, n: Int) -> Int = if n > 0 then ping(y, n) else run(peek, y)
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(ping(L(1), 2)))
EOF
rej "$HDR_L" unannsib__mode "$MODE" <<EOF
$MODEL
fn ping(x: L, n: Int) -> Int = if n > 0 then pong(x, n - 1) else close(x)

fn pong(y, n: Int) = if n > 0 then ping(y, n) else run(peek, y)
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(ping(L(1), 2)))
EOF
rej "$HDR_L" inst__mode "$MODE" <<EOF
$MODEL
class Use a
  fn use(x: a) -> Int

instance Use L
  fn use(x: L) -> Int = run(peek, x)
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(use(L(1))))
EOF
rej "$HDR_L" instb__mode "$MODE" <<EOF
$MODEA
class Use t
  fn use(x: t) -> Int

instance Use (Maybe a) where linear a
  fn use(x: Maybe a) -> Int = run_a(peek_a, x)
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(use(Just (L(1)))))
EOF
rej "$HDR_L" mbound__mode "$MODE" <<EOF
$MODEA
class K t
  fn m(s: t, x: a) -> Int where linear a

instance K Int
  fn m(s: Int, x: a) -> Int where linear a = run_a(peek_a, x)
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(m(0, L(1))))
EOF
rej "$HDR_L" ctor__mode "$MODE" <<EOF
$MODEL
type Taker = Taker(L -> Int)

fn mk() -> Taker = Taker(peek)
#~^ ERROR

fn main() -> Unit !{IO} = match mk() with | Taker f -> print(int_to_string(f(L(1))))
EOF
rej "$HDR_L" tlet__mode "$MODE" <<EOF
$MODEL
let k: Int = run(peek, L(1))
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(k))
EOF
rej "$HDR_L" exist__mode "$MODE" <<EOF
$MODEA
type Lent = | exists a. Lent a where linear a

fn g(b: Lent) -> Int = match b with | Lent x -> run_a(peek_a, x)
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(Lent (L(1)))))
EOF

# ── lmode: a lambda parameter's written mode, validated like a `fn` parameter's ──
# The pass is skipped for a program with no linear type unless something writes a mode,
# so the cells are `_nolin`: each host must open that gate itself. `direct` keeps the
# linear header, where the pass runs anyway.
LMODE='`borrowing`/`consuming` is only allowed on a parameter of a linear type (parameter '"'"'a'"'"')'
LAPPLY='fn apply1(f: Int -> Int, x: Int) -> Int = f(x)
'
rej "$HDR_L" direct__lmode "$LMODE" <<EOF
$LAPPLY
fn g(x: Int) -> Int = apply1(\ (a: borrowing Int) -> a + 1, x)
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(close(L(1)))))
EOF
rej "$HDR_N" body_nolin__lmode "$LMODE" <<EOF
$LAPPLY
fn g(x: Int) -> Int = apply1(\ (a: borrowing Int) -> a + 1, x)
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(1)))
EOF
rej "$HDR_N" annsib_nolin__lmode "$LMODE" <<EOF
$LAPPLY
fn ping(x: Int, n: Int) -> Int = if n > 0 then pong(x, n - 1) else x

fn pong(y: Int, n: Int) -> Int = if n > 0 then ping(y, n) else apply1(\ (a: borrowing Int) -> a + 1, y)
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(ping(1, 2)))
EOF
rej "$HDR_N" unannsib_nolin__lmode "$LMODE" <<EOF
$LAPPLY
fn ping(x: Int, n: Int) -> Int = if n > 0 then pong(x, n - 1) else x

fn pong(y, n: Int) = if n > 0 then ping(y, n) else apply1(\ (a: borrowing Int) -> a + 1, y)
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(ping(1, 2)))
EOF
rej "$HDR_N" inst_nolin__lmode "$LMODE" <<EOF
$LAPPLY
class Use a
  fn use(x: a) -> Int

instance Use Int
  fn use(x: Int) -> Int = apply1(\ (a: borrowing Int) -> a + 1, x)
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(use(1)))
EOF
rej "$HDR_N" ctor_nolin__lmode "$LMODE" <<EOF
type Taker = Taker(Int -> Int)

fn mk() -> Taker = Taker(\ (a: borrowing Int) -> a + 1)
#~^ ERROR

fn main() -> Unit !{IO} = match mk() with | Taker f -> print(int_to_string(f(1)))
EOF
rej "$HDR_N" tlet_nolin__lmode "$LMODE" <<EOF
let bump = \ (a: borrowing Int) -> a + 1
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(bump(1)))
EOF
rej "$HDR_N" nested_nolin__lmode "$LMODE" <<EOF
$LAPPLY
fn g(x: Int) -> Int = apply1(\b -> apply1(\ (a: borrowing Int) -> a + b, b), x)
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(1)))
EOF

# ── wildarm, wildfield, wildok: a `_` pattern over a linear value (docs/linear-wildcard-v0.md) ──
# `wildarm` (reject): a whole-arm `_` over the row's owned linear value (§4 rule 2).
# `wildfield` (reject): a tuple component `_` over it, `match (x, 0) with | (_, n) -> n`
# (rule 1). `wildok` (accept): the same tuple with the `_` over the `Int` component and the
# linear value consumed. Each reject cell marks the `_`'s line. `direct`, `inst` and `tlet`
# host the value on a concrete `L`, as `mode` does: an unbounded variable is never linear,
# and the `wild` cell there pins the call-site error. `annsib` bounds both members, so the
# `_` sits in the second one and the error must name that member.
WV='`_` drops a linear value'
WF='`_` drops a linear field'
# wild_shown <show> <expr>: `show(expr)`, or `expr` when there is no show function.
wild_shown() { if [ -n "$1" ]; then printf '%s(%s)' "$1" "$2"; else printf '%s' "$2"; fi; }

# direct: a plain function over a concrete `L`.
rej "$HDR_L" direct__wildarm "$WV" <<'EOF'
fn g(x: L) -> Int = match x with | _ -> 0
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(L(1))))
EOF
rej "$HDR_L" direct__wildfield "$WF" <<'EOF'
fn g(x: L) -> Int = match (x, 0) with | (_, n) -> n
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(L(1))))
EOF
acc "$HDR_L" direct__wildok '3' <<'EOF'
fn g(x: L) -> Int = match (x, 0) with | (y, _) -> close(y)

fn main() -> Unit !{IO} = print(int_to_string(g(L(3))))
EOF

# body: a declaration's own `where linear a`.
wild_body_cells() { # suffix hdr value show
  local s="$1" h="$2" v="$3" show="$4"
  rej "$h" "body${s}__wildarm" "$WV" <<EOF
fn g(x: a) -> Int where linear a = match x with | _ -> 0
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g($v)))
EOF
  rej "$h" "body${s}__wildfield" "$WF" <<EOF
fn g(x: a) -> Int where linear a = match (x, 0) with | (_, n) -> n
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g($v)))
EOF
  acc "$h" "body${s}__wildok" '1' <<EOF
fn g(x: a) -> a where linear a = match (x, 0) with | (y, _) -> y

fn main() -> Unit !{IO} = print(int_to_string($(wild_shown "$show" "g($v)")))
EOF
}
wild_body_cells "" "$HDR_L" 'L(1)' close
wild_body_cells _nolin "$HDR_N" 1 ''

# annsib and unannsib: the `_` sits in the second member, in the `else` arm of `pong`.
wild_sib_cells() { # suffix hdr value show
  local s="$1" h="$2" v="$3" show="$4" kind sib okb
  for kind in annsib unannsib; do
    if [ "$kind" = annsib ]; then
      sib='fn pong(y: a, n: Int) -> Int where linear a ='
      okb='fn pong(y: a, n: Int) -> a where linear a ='
    else
      sib='fn pong(y, n: Int) ='
      okb='fn pong(y, n: Int) ='
    fi
    rej "$h" "${kind}${s}__wildarm" "$WV" <<EOF
fn ping(x: a, n: Int) -> Int where linear a = pong(x, n)

$sib
  if n > 0 then ping(y, n - 1)
  else match y with | _ -> 0
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(ping($v, 2)))
EOF
    rej "$h" "${kind}${s}__wildfield" "$WF" <<EOF
fn ping(x: a, n: Int) -> Int where linear a = pong(x, n)

$sib
  if n > 0 then ping(y, n - 1)
  else match (y, 0) with | (_, k) -> k
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(ping($v, 2)))
EOF
    acc "$h" "${kind}${s}__wildok" '1' <<EOF
fn ping(x: a, n: Int) -> a where linear a = pong(x, n)

$okb
  if n > 0 then ping(y, n - 1)
  else match (y, 0) with | (z, _) -> z

fn main() -> Unit !{IO} = print(int_to_string($(wild_shown "$show" "ping($v, 2)")))
EOF
  done
}
wild_sib_cells "" "$HDR_L" 'L(1)' close
wild_sib_cells _nolin "$HDR_N" 1 ''

# inst: the instance is on a concrete `L`, since an unbounded head variable is never linear.
rej "$HDR_L" inst__wildarm "$WV" <<'EOF'
class Use t
  fn use(x: t) -> Int

instance Use L
  fn use(x: L) -> Int = match x with | _ -> 0
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(use(L(1))))
EOF
rej "$HDR_L" inst__wildfield "$WF" <<'EOF'
class Use t
  fn use(x: t) -> Int

instance Use L
  fn use(x: L) -> Int = match (x, 0) with | (_, n) -> n
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(use(L(1))))
EOF
acc "$HDR_L" inst__wildok '3' <<'EOF'
class Use t
  fn use(x: t) -> Int

instance Use L
  fn use(x: L) -> Int = match (x, 0) with | (y, _) -> close(y)

fn main() -> Unit !{IO} = print(int_to_string(use(L(3))))
EOF

# instb: an instance head's own `where linear a`.
wild_instb_cells() { # suffix hdr value type eat-body
  local s="$1" h="$2" v="$3" ty="$4" eat="$5" jv
  if [[ "$v" == *"("* ]]; then jv="Just ($v)"; else jv="Just($v)"; fi
  rej "$h" "instb${s}__wildarm" "$WV" <<EOF
class Count t
  fn count(x: t) -> Int

instance Count (Maybe a) where linear a
  fn count(x: Maybe a) -> Int = match x with | _ -> 0
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(count($jv)))
EOF
  rej "$h" "instb${s}__wildfield" "$WF" <<EOF
class Count t
  fn count(x: t) -> Int

instance Count (Maybe a) where linear a
  fn count(x: Maybe a) -> Int = match (x, 0) with | (_, n) -> n
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(count($jv)))
EOF
  acc "$h" "instb${s}__wildok" '1' <<EOF
class Take t
  fn take(x: t) -> t

instance Take (Maybe a) where linear a
  fn take(x: Maybe a) -> Maybe a = match (x, 0) with | (y, _) -> y

fn eat(m: Maybe $ty) -> Int = $eat

fn main() -> Unit !{IO} = print(int_to_string(eat(take($jv))))
EOF
}
wild_instb_cells "" "$HDR_L" 'L(1)' L 'match m with | Just l -> close(l) | Nothing -> 0'
wild_instb_cells _nolin "$HDR_N" 1 Int 'maybe_with_default(0, m)'

# mbound: a class method's own variable with `where linear a`.
wild_mbound_cells() { # suffix hdr value show
  local s="$1" h="$2" v="$3" show="$4"
  rej "$h" "mbound${s}__wildarm" "$WV" <<EOF
class K t
  fn m(s: t, x: a) -> Int where linear a

instance K Int
  fn m(s: Int, x: a) -> Int where linear a = match x with | _ -> s
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(m(0, $v)))
EOF
  rej "$h" "mbound${s}__wildfield" "$WF" <<EOF
class K t
  fn m(s: t, x: a) -> Int where linear a

instance K Int
  fn m(s: Int, x: a) -> Int where linear a = match (x, s) with | (_, k) -> k
  #~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(m(0, $v)))
EOF
  acc "$h" "mbound${s}__wildok" '1' <<EOF
class K t
  fn m(s: t, x: a) -> a where linear a

instance K Int
  fn m(s: Int, x: a) -> a where linear a = match (x, s) with | (y, _) -> y

fn main() -> Unit !{IO} = print(int_to_string($(wild_shown "$show" "m(0, $v)")))
EOF
}
wild_mbound_cells "" "$HDR_L" 'L(1)' close
wild_mbound_cells _nolin "$HDR_N" 1 ''

# ext: an extern whose result is the owned value. It is bounded, so the `_` is the only
# error: an unbounded extern called at `L` is rejected at the call too.
rej "$HDR_L" ext__wildarm "$WV" <<'EOF'
extern fn ext_id(x: a) -> a where linear a

fn main() -> Unit !{IO} = match ext_id(L(1)) with | _ -> print("x")
#~^ ERROR
EOF
rej "$HDR_L" ext__wildfield "$WF" <<'EOF'
extern fn ext_id(x: a) -> a where linear a

fn main() -> Unit !{IO} = match (ext_id(L(1)), 0) with | (_, n) -> print(int_to_string(n))
#~^ ERROR
EOF

# ctor: a holder of the linear value. `Box` is not declared linear; it holds one.
rej "$HDR_L" ctor__wildarm "$WV" <<'EOF'
type Box a = Box a

fn g(b: Box L) -> Int = match b with | _ -> 0
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(Box (L(1)))))
EOF
rej "$HDR_L" ctor__wildfield "$WF" <<'EOF'
type Box a = Box a

fn g(b: Box L) -> Int = match (b, 0) with | (_, n) -> n
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(Box (L(1)))))
EOF
acc "$HDR_L" ctor__wildok '3' <<'EOF'
type Box a = Box a

fn eat(b: Box L) -> Int = match b with | Box l -> close(l)

fn g(b: Box L) -> Int = match (b, 0) with | (c, _) -> eat(c)

fn main() -> Unit !{IO} = print(int_to_string(g(Box (L(3)))))
EOF

# exist: `Boxed` is linear by its constructor's bound.
rej "$HDR_L" exist__wildarm "$WV" <<EOF
$EXB
fn g(b: Boxed) -> Int = match b with | _ -> 0
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(Boxed (L(1)))))
EOF
rej "$HDR_L" exist__wildfield "$WF" <<EOF
$EXB
fn g(b: Boxed) -> Int = match (b, 0) with | (_, n) -> n
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(g(Boxed (L(1)))))
EOF
acc "$HDR_L" exist__wildok '3' <<EOF
$EXB
fn g(b: Boxed) -> Int = match (b, 0) with | (c, _) -> unbox(c)

fn main() -> Unit !{IO} = print(int_to_string(g(Boxed (L(3)))))
EOF

# tlet: the body of a top-level `let` holds the value.
rej "$HDR_L" tlet__wildarm "$WV" <<'EOF'
let k: Int = match L(1) with | _ -> 0
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(k))
EOF
rej "$HDR_L" tlet__wildfield "$WF" <<'EOF'
let k: Int = match (L(1), 0) with | (_, n) -> n
#~^ ERROR

fn main() -> Unit !{IO} = print(int_to_string(k))
EOF
acc "$HDR_L" tlet__wildok '3' <<'EOF'
let k: Int = match (L(3), 0) with | (y, _) -> close(y)

fn main() -> Unit !{IO} = print(int_to_string(k))
EOF

# ── lend and comp: a lambda at a `local` combinator slot ──────────────────────
# `lend` (accept): a lambda passed to `list_fold` reads a borrowed value; the owner releases
# it after the call. `comp` (reject): a comprehension elaborates to `list_fold`, whose
# lambda may not consume a captured linear value. Both go through
# `linear_check.lin_slot_lambda`; each row hosts them in its own declaration form.
# comp_msg <var>: the comprehension error, whole.
comp_msg() {
  printf "linear value '%s' cannot be used inside a comprehension (a comprehension elaborates to a fold, and higher-order linearity is deferred: the step function runs once per element, so the compiler cannot yet prove '%s' is consumed exactly once); consume it before the comprehension and use the result inside" "$1" "$1"
}
# direct: a plain function holding the value (an unbounded variable is never linear).
acc "$HDR_L" direct__lend '33' <<'EOF'
fn peek(l: borrowing L) -> Int = match l with | L n -> n

fn g(l: L) -> Int =
  let n = list_fold(\ (acc, i) -> acc + i + peek(l), 0, [1, 2])
  in n + close(l)

fn main() -> Unit !{IO} = print(int_to_string(g(L(10))))
EOF
rej "$HDR_L" direct__comp "$(comp_msg l)" <<'EOF'
fn g(l: L) -> List Int = [i + close(l) for i in [1, 2]]
#~^ ERROR

fn main() -> Unit !{IO} = print("x")
EOF
# body
acc "$HDR_L" body__lend '15' <<'EOF'
fn peek_a(r: borrowing a) -> Int where linear a = 1

fn g(x: a) -> (a, Int) where linear a =
  let n = list_fold(\ (acc, i) -> acc + i + peek_a(x), 0, [1, 2])
  in (x, n)

fn main() -> Unit !{IO} = match g(L(10)) with | (l, n) -> print(int_to_string(n + close(l)))
EOF
rej "$HDR_L" body__comp "$(comp_msg x)" <<'EOF'
fn give(z: a) -> a where linear a = z

fn g(x: a) -> List a where linear a = [give(x) for i in [1, 2]]
#~^ ERROR

fn main() -> Unit !{IO} = print("x")
EOF
# annsib: the lambda sits in the sibling that loops back.
acc "$HDR_L" annsib__lend '15' <<'EOF'
fn peek_a(r: borrowing a) -> Int where linear a = 1

fn ping(x: a, n: Int) -> (a, Int) where linear a = pong(x, n)

fn pong(y: a, n: Int) -> (a, Int) where linear a =
  if n > 0 then ping(y, n - 1)
  else
    let s = list_fold(\ (acc, i) -> acc + i + peek_a(y), 0, [1, 2])
    in (y, s)

fn main() -> Unit !{IO} = match ping(L(10), 2) with | (l, n) -> print(int_to_string(n + close(l)))
EOF
rej "$HDR_L" annsib__comp "$(comp_msg y)" <<'EOF'
fn give(z: a) -> a where linear a = z

fn ping(x: a, n: Int) -> List a where linear a = pong(x, n)

fn pong(y: a, n: Int) -> List a where linear a =
  if n > 0 then ping(y, n - 1)
  else [give(y) for i in [1, 2]]
  #~^ ERROR

fn main() -> Unit !{IO} = print("x")
EOF
# unannsib
acc "$HDR_L" unannsib__lend '15' <<'EOF'
fn peek_a(r: borrowing a) -> Int where linear a = 1

fn ping(x: a, n: Int) -> (a, Int) where linear a = pong(x, n)

fn pong(y, n: Int) =
  if n > 0 then ping(y, n - 1)
  else
    let s = list_fold(\ (acc, i) -> acc + i + peek_a(y), 0, [1, 2])
    in (y, s)

fn main() -> Unit !{IO} = match ping(L(10), 2) with | (l, n) -> print(int_to_string(n + close(l)))
EOF
rej "$HDR_L" unannsib__comp "$(comp_msg y)" <<'EOF'
fn give(z: a) -> a where linear a = z

fn ping(x: a, n: Int) -> List a where linear a = pong(x, n)

fn pong(y, n: Int) =
  if n > 0 then ping(y, n - 1)
  else [give(y) for i in [1, 2]]
  #~^ ERROR

fn main() -> Unit !{IO} = print("x")
EOF
# inst: an instance head's variable is unbounded, so the instance is on `L` itself.
acc "$HDR_L" inst__lend '33' <<'EOF'
fn peek(l: borrowing L) -> Int = match l with | L n -> n

class Use t
  fn use(x: t) -> Int

instance Use L
  fn use(x: L) -> Int =
    let n = list_fold(\ (acc, i) -> acc + i + peek(x), 0, [1, 2])
    in n + close(x)

fn main() -> Unit !{IO} = print(int_to_string(use(L(10))))
EOF
rej "$HDR_L" inst__comp "$(comp_msg x)" <<'EOF'
class Use t
  fn use(x: t) -> List Int

instance Use L
  fn use(x: L) -> List Int = [i + close(x) for i in [1, 2]]
  #~^ ERROR

fn main() -> Unit !{IO} = print("x")
EOF
# instb
acc "$HDR_L" instb__lend '15' <<'EOF'
fn peek_a(r: borrowing a) -> Int where linear a = 1

class Use t
  fn use(x: t) -> (t, Int)

instance Use (Maybe a) where linear a
  fn use(x: Maybe a) -> (Maybe a, Int) =
    match x with
    | Just y ->
      let n = list_fold(\ (acc, i) -> acc + i + peek_a(y), 0, [1, 2])
      in (Just(y), n)
    | Nothing -> (Nothing, 0)

fn eat(m: Maybe L) -> Int = match m with | Just l -> close(l) | Nothing -> 0

fn main() -> Unit !{IO} = match use(Just (L(10))) with | (m, n) -> print(int_to_string(n + eat(m)))
EOF
rej "$HDR_L" instb__comp "$(comp_msg x)" <<'EOF'
fn give_m(z: Maybe a) -> Maybe a where linear a = z

class Use t
  fn use(x: t) -> List t

instance Use (Maybe a) where linear a
  fn use(x: Maybe a) -> List (Maybe a) = [give_m(x) for i in [1, 2]]
  #~^ ERROR

fn main() -> Unit !{IO} = print("x")
EOF
# mbound
acc "$HDR_L" mbound__lend '15' <<'EOF'
fn peek_a(r: borrowing a) -> Int where linear a = 1

class K t
  fn m(s: t, x: a) -> (a, Int) where linear a

instance K Int
  fn m(s: Int, x: a) -> (a, Int) where linear a =
    let n = list_fold(\ (acc, i) -> acc + i + peek_a(x), s, [1, 2])
    in (x, n)

fn main() -> Unit !{IO} = match m(0, L(10)) with | (l, n) -> print(int_to_string(n + close(l)))
EOF
rej "$HDR_L" mbound__comp "$(comp_msg x)" <<'EOF'
fn give(z: a) -> a where linear a = z

class K t
  fn m(s: t, x: a) -> List a where linear a

instance K Int
  fn m(s: Int, x: a) -> List a where linear a = [give(x) for i in [1, 2]]
  #~^ ERROR

fn main() -> Unit !{IO} = print("x")
EOF
# ctor: the value is unpacked from a holder (`borrowing` needs a declared linear type).
acc "$HDR_L" ctor__lend '33' <<'EOF'
type Box a = Box a

fn peek(l: borrowing L) -> Int = match l with | L n -> n

fn g(b: Box L) -> Int =
  match b with
  | Box l ->
    let n = list_fold(\ (acc, i) -> acc + i + peek(l), 0, [1, 2])
    in n + close(l)

fn main() -> Unit !{IO} = print(int_to_string(g(Box (L(10)))))
EOF
rej "$HDR_L" ctor__comp "$(comp_msg b)" <<'EOF'
type Box a = Box a

fn eat(b: Box L) -> Int = match b with | Box l -> close(l)

fn g(b: Box L) -> List Int = [i + eat(b) for i in [1, 2]]
#~^ ERROR

fn main() -> Unit !{IO} = print("x")
EOF
# exist
acc "$HDR_L" exist__lend '15' <<EOF
$EXB
fn peek_boxed(b: borrowing Boxed) -> Int = 1

fn g(b: Boxed) -> Int =
  let n = list_fold(\ (acc, i) -> acc + i + peek_boxed(b), 0, [1, 2])
  in n + unbox(b)

fn main() -> Unit !{IO} = print(int_to_string(g(Boxed (L(10)))))
EOF
rej "$HDR_L" exist__comp "$(comp_msg b)" <<EOF
$EXB
fn g(b: Boxed) -> List Int = [i + unbox(b) for i in [1, 2]]
#~^ ERROR

fn main() -> Unit !{IO} = print("x")
EOF
# tlet: the body of a top-level `let` holds the value.
acc "$HDR_L" tlet__lend '33' <<'EOF'
fn peek(l: borrowing L) -> Int = match l with | L n -> n

let k: Int = match L(10) with | l -> list_fold(\ (acc, i) -> acc + i + peek(l), 0, [1, 2]) + close(l)

fn main() -> Unit !{IO} = print(int_to_string(k))
EOF
rej "$HDR_L" tlet__comp "$(comp_msg l)" <<'EOF'
let k: List Int = match L(10) with | l -> [i + close(l) for i in [1, 2]]
#~^ ERROR

fn main() -> Unit !{IO} = print("x")
EOF

# ── handle: a branch reads a linear value (effect-handlers-v0.md §6.4) ─────────
# A branch is a closure at a plain `local` slot: what it reads is lent for the whole `handle`.
# `handle` (reject): the operand consumes the value a branch reads. `handle` (accept): the
# owner releases it after the `handle`. Each row hosts them in its own declaration form.
# handle_msg <var>: the operand-consumes-a-lent-value error, whole.
handle_msg() {
  printf "'%s' is lent to branch \`draw\` of \`Gfx\` for the whole \`handle\` and cannot be consumed in its operand: the branch may run after the operand consumed '%s'; consume '%s' after the \`handle\`, or pass the branch what it needs before it" "$1" "$1" "$1"
}
# direct
rej "$HDR_L" direct__handle "$(handle_msg l)" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek(l: borrowing L) -> Int = match l with | L n -> n

fn eat_draw(l: L) -> Int !{Gfx} = draw(1) + close(l)

fn g(l: L) -> Int =
  handle eat_draw(l) with Gfx
  #~^ ERROR
  | draw(x) -> peek(l)

fn main() -> Unit !{IO} = print("x")
EOF
acc "$HDR_L" direct__handle "20" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek(l: borrowing L) -> Int = match l with | L n -> n

fn g(l: L) -> Int =
  let n = handle draw(1) with Gfx
          | draw(x) -> peek(l)
  in n + close(l)

fn main() -> Unit !{IO} = print(int_to_string(g(L(10))))
EOF
# body
rej "$HDR_L" body__handle "$(handle_msg x)" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek_a(r: borrowing a) -> Int where linear a = 1

fn give_draw(z: a) -> a !{Gfx} where linear a = if draw(1) > 0 then z else z

fn g(x: a) -> a where linear a =
  handle give_draw(x) with Gfx
  #~^ ERROR
  | draw(k) -> peek_a(x)

fn main() -> Unit !{IO} = print("x")
EOF
acc "$HDR_L" body__handle "11" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek_a(r: borrowing a) -> Int where linear a = 1

fn g(x: a) -> (a, Int) where linear a =
  let n = handle draw(1) with Gfx
          | draw(k) -> peek_a(x)
  in (x, n)

fn main() -> Unit !{IO} = match g(L(10)) with | (l, n) -> print(int_to_string(n + close(l)))
EOF
# annsib: the `handle` sits in the sibling that loops back.
rej "$HDR_L" annsib__handle "$(handle_msg y)" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek_a(r: borrowing a) -> Int where linear a = 1

fn give_draw(z: a) -> a !{Gfx} where linear a = if draw(1) > 0 then z else z

fn ping(x: a, n: Int) -> a where linear a = pong(x, n)

fn pong(y: a, n: Int) -> a where linear a =
  if n > 0 then ping(y, n - 1)
  else
    handle give_draw(y) with Gfx
    #~^ ERROR
    | draw(k) -> peek_a(y)

fn main() -> Unit !{IO} = print("x")
EOF
acc "$HDR_L" annsib__handle "11" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek_a(r: borrowing a) -> Int where linear a = 1

fn ping(x: a, n: Int) -> (a, Int) where linear a = pong(x, n)

fn pong(y: a, n: Int) -> (a, Int) where linear a =
  if n > 0 then ping(y, n - 1)
  else
    let s = handle draw(1) with Gfx
            | draw(k) -> peek_a(y)
    in (y, s)

fn main() -> Unit !{IO} = match ping(L(10), 2) with | (l, n) -> print(int_to_string(n + close(l)))
EOF
# unannsib
rej "$HDR_L" unannsib__handle "$(handle_msg y)" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek_a(r: borrowing a) -> Int where linear a = 1

fn give_draw(z: a) -> a !{Gfx} where linear a = if draw(1) > 0 then z else z

fn ping(x: a, n: Int) -> a where linear a = pong(x, n)

fn pong(y, n: Int) =
  if n > 0 then ping(y, n - 1)
  else
    handle give_draw(y) with Gfx
    #~^ ERROR
    | draw(k) -> peek_a(y)

fn main() -> Unit !{IO} = print("x")
EOF
acc "$HDR_L" unannsib__handle "11" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek_a(r: borrowing a) -> Int where linear a = 1

fn ping(x: a, n: Int) -> (a, Int) where linear a = pong(x, n)

fn pong(y, n: Int) =
  if n > 0 then ping(y, n - 1)
  else
    let s = handle draw(1) with Gfx
            | draw(k) -> peek_a(y)
    in (y, s)

fn main() -> Unit !{IO} = match ping(L(10), 2) with | (l, n) -> print(int_to_string(n + close(l)))
EOF
# inst: an instance head's variable is unbounded, so the instance is on `L` itself.
rej "$HDR_L" inst__handle "$(handle_msg x)" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek(l: borrowing L) -> Int = match l with | L n -> n

fn eat_draw(l: L) -> Int !{Gfx} = draw(1) + close(l)

class Use t
  fn use(x: t) -> Int

instance Use L
  fn use(x: L) -> Int =
    handle eat_draw(x) with Gfx
    #~^ ERROR
    | draw(k) -> peek(x)

fn main() -> Unit !{IO} = print("x")
EOF
acc "$HDR_L" inst__handle "20" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek(l: borrowing L) -> Int = match l with | L n -> n

class Use t
  fn use(x: t) -> Int

instance Use L
  fn use(x: L) -> Int =
    let n = handle draw(1) with Gfx
            | draw(k) -> peek(x)
    in n + close(x)

fn main() -> Unit !{IO} = print(int_to_string(use(L(10))))
EOF
# instb
rej "$HDR_L" instb__handle "$(handle_msg x)" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek_a(r: borrowing a) -> Int where linear a = 1

fn give_m(z: Maybe a) -> Maybe a !{Gfx} where linear a = if draw(1) > 0 then z else z

class Use t
  fn use(x: t) -> t

instance Use (Maybe a) where linear a
  fn use(x: Maybe a) -> Maybe a =
    handle give_m(x) with Gfx
    #~^ ERROR
    | draw(k) -> peek_a(x)

fn main() -> Unit !{IO} = print("x")
EOF
acc "$HDR_L" instb__handle "11" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek_a(r: borrowing a) -> Int where linear a = 1

class Use t
  fn use(x: t) -> (t, Int)

instance Use (Maybe a) where linear a
  fn use(x: Maybe a) -> (Maybe a, Int) =
    match x with
    | Just y ->
      let n = handle draw(1) with Gfx
              | draw(k) -> peek_a(y)
      in (Just(y), n)
    | Nothing -> (Nothing, 0)

fn eat(m: Maybe L) -> Int = match m with | Just l -> close(l) | Nothing -> 0

fn main() -> Unit !{IO} = match use(Just (L(10))) with | (m, n) -> print(int_to_string(n + eat(m)))
EOF
# mbound
rej "$HDR_L" mbound__handle "$(handle_msg x)" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek_a(r: borrowing a) -> Int where linear a = 1

fn give_draw(z: a) -> a !{Gfx} where linear a = if draw(1) > 0 then z else z

class K t
  fn m(s: t, x: a) -> a where linear a

instance K Int
  fn m(s: Int, x: a) -> a where linear a =
    handle give_draw(x) with Gfx
    #~^ ERROR
    | draw(k) -> peek_a(x)

fn main() -> Unit !{IO} = print("x")
EOF
acc "$HDR_L" mbound__handle "11" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek_a(r: borrowing a) -> Int where linear a = 1

class K t
  fn m(s: t, x: a) -> (a, Int) where linear a

instance K Int
  fn m(s: Int, x: a) -> (a, Int) where linear a =
    let n = handle draw(1) with Gfx
            | draw(k) -> peek_a(x)
    in (x, n)

fn main() -> Unit !{IO} = match m(0, L(10)) with | (l, n) -> print(int_to_string(n + close(l)))
EOF
# ctor: the value is unpacked from a holder.
rej "$HDR_L" ctor__handle "$(handle_msg l)" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

type Box a = Box a

fn peek(l: borrowing L) -> Int = match l with | L n -> n

fn eat_draw(l: L) -> Int !{Gfx} = draw(1) + close(l)

fn g(b: Box L) -> Int =
  match b with
  | Box l ->
    handle eat_draw(l) with Gfx
    #~^ ERROR
    | draw(k) -> peek(l)

fn main() -> Unit !{IO} = print("x")
EOF
acc "$HDR_L" ctor__handle "20" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

type Box a = Box a

fn peek(l: borrowing L) -> Int = match l with | L n -> n

fn g(b: Box L) -> Int =
  match b with
  | Box l ->
    let n = handle draw(1) with Gfx
            | draw(k) -> peek(l)
    in n + close(l)

fn main() -> Unit !{IO} = print(int_to_string(g(Box (L(10)))))
EOF
# exist
rej "$HDR_L" exist__handle "$(handle_msg b)" <<EOF
$EXB
effect Gfx
  fn draw(x: Int) -> Int

fn peek_boxed(b: borrowing Boxed) -> Int = 1

fn unbox_draw(b: Boxed) -> Int !{Gfx} = draw(1) + unbox(b)

fn g(b: Boxed) -> Int =
  handle unbox_draw(b) with Gfx
  #~^ ERROR
  | draw(k) -> peek_boxed(b)

fn main() -> Unit !{IO} = print("x")
EOF
acc "$HDR_L" exist__handle "11" <<EOF
$EXB
effect Gfx
  fn draw(x: Int) -> Int

fn peek_boxed(b: borrowing Boxed) -> Int = 1

fn g(b: Boxed) -> Int =
  let n = handle draw(1) with Gfx
          | draw(k) -> peek_boxed(b)
  in n + unbox(b)

fn main() -> Unit !{IO} = print(int_to_string(g(Boxed (L(10)))))
EOF
# tlet: the body of a top-level `let` holds the value.
rej "$HDR_L" tlet__handle "$(handle_msg l)" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek(l: borrowing L) -> Int = match l with | L n -> n

fn eat_draw(l: L) -> Int !{Gfx} = draw(1) + close(l)

let k: Int =
  match L(10) with
  | l ->
    handle eat_draw(l) with Gfx
    #~^ ERROR
    | draw(x) -> peek(l)

fn main() -> Unit !{IO} = print("x")
EOF
acc "$HDR_L" tlet__handle "20" <<'EOF'
effect Gfx
  fn draw(x: Int) -> Int

fn peek(l: borrowing L) -> Int = match l with | L n -> n

let k: Int =
  match L(10) with
  | l ->
    let n = handle draw(1) with Gfx
            | draw(x) -> peek(l)
    in n + close(l)

fn main() -> Unit !{IO} = print(int_to_string(k))
EOF

# ── decl: misuses in declarations ─────────────────────────────────────────────
rejp "$HDR_B" decl__class_header_bound 'takes no `linear` bound' <<'EOF'
class C a where linear a
  fn c(x: a) -> Int

fn main() -> Unit !{IO} = print("x")
EOF
rej "$HDR_B" decl__method_bound_on_class_var 'names the class'"'"'s own type variable' <<'EOF'
class Taker a
  fn take(x: a) -> Int where linear a

instance Taker Int
  fn take(x: Int) -> Int = x + x

fn main() -> Unit !{IO} = print(int_to_string(take(2)))
EOF
rejp "$HDR_B" decl__extern_class_constraint 'takes only `where linear` bounds' <<'EOF'
extern fn ext_show(x: a) -> String where ToString a

fn main() -> Unit !{IO} = print("x")
EOF
rej "$HDR_B" decl__extern_redecl_drops_bound 'is declared more than once with different `where linear` bounds' <<'EOF'
extern fn give_up(msg: String) -> a where linear a
extern fn give_up(msg: String) -> a

fn main() -> Unit !{IO} = print("x")
EOF
rej "$HDR_B" decl__extern_redecl_adds_bound 'is declared more than once with different `where linear` bounds' <<'EOF'
extern fn give_up(msg: String) -> a
extern fn give_up(msg: String) -> a where linear a

fn main() -> Unit !{IO} = print("x")
EOF
rejp "$HDR_B" decl__bound_on_concrete_type '`where linear` takes a type variable' <<'EOF'
fn f(x: Int) -> Int where linear Int = x

fn main() -> Unit !{IO} = print(int_to_string(f(1)))
EOF
rejp "$HDR_B" decl__bound_on_applied_var '`where linear` takes a type variable' <<'EOF'
fn f(x: g a) -> g a where linear g a = x

fn main() -> Unit !{IO} = print("x")
EOF
rejp "$HDR_B" decl__bound_bare '`where linear` takes a type variable' <<'EOF'
fn f(x: a) -> a where linear = x

fn main() -> Unit !{IO} = print("x")
EOF
rej "$HDR_B" decl__bound_var_not_in_signature 'which does not appear in the signature of `ident`' <<'EOF'
fn ident(x: a) -> a where linear b = x

fn main() -> Unit !{IO} = print(int_to_string(ident(1)))
EOF
rej "$HDR_B" decl__extern_borrowing_unbounded 'needs `where linear` on it' <<'EOF'
extern fn peek_any(x: borrowing a) -> Int

fn main() -> Unit !{IO} = print("x")
EOF
rej "$HDR_B" decl__fn_borrowing_unbounded 'needs `where linear` on it' <<'EOF'
fn peek_any(x: borrowing a) -> Int = 1

fn main() -> Unit !{IO} = print(int_to_string(peek_any(1)))
EOF
rej "$HDR_B" decl__instance_method_omits_bound 'instance method `wrap1` omits `where linear a`' <<'EOF'
class Wrap f
  fn wrap1(x: a) -> f a where linear a

type One a = One a

instance Wrap One
  fn wrap1(x: a) -> One a = One(x)

fn main() -> Unit !{IO} = print("x")
EOF
rej "$HDR_B" decl__instance_method_adds_bound 'adds `where linear a`, which the class declaration does not declare' <<'EOF'
class Wrap f
  fn wrap1(x: a) -> f a

type One a = One a

instance Wrap One
  fn wrap1(x: a) -> One a where linear a = One(x)

fn main() -> Unit !{IO} = print("x")
EOF
rej "$HDR_B" decl__instance_bound_not_in_head '`where linear b` names `b`, which does not appear in the instance head `Taker (Box a)`; a bound lets a variable of the head be linear' <<'EOF'
class Taker a
  fn take(x: a) -> Int

type Box a = | Box a

instance Taker (Box a) where linear b
  fn take(x: Box a) -> Int = 0

fn main() -> Unit !{IO} = print("x")
EOF

# ── accept cells ──────────────────────────────────────────────────────────────
acc "$HDR_L" annsib__mode_nonlinear '1' <<EOF
$MODEA
fn run_i(f: Int -> Int, x: Int) -> Int = f(x)

fn ping(n: Int) -> Int = if n > 0 then pong(n - 1) else 0

fn pong(n: Int) -> Int = if n > 0 then ping(n - 1) else run_i(peek_a, n)

fn main() -> Unit !{IO} = print(int_to_string(ping(3)))
EOF
acc "$HDR_L" direct__bounded_generic $'3\n2' <<'EOF'
fn ident(x: a) -> a where linear a = x

fn main() -> Unit !{IO} =
  do
    print(int_to_string(close(ident(L(3)))))
    print(int_to_string(ident(2)))
EOF
acc "$HDR_L" direct__unbounded_nonlinear $'2\n1\n3' <<'EOF'
fn konst(x: a, y: b) -> a = x

fn main() -> Unit !{IO} =
  do
    match dup(1) with | (p, q) -> print(int_to_string(p + q))
    print(int_to_string(konst(1, "s")))
    print(int_to_string(list_length([1, 2, 3])))
EOF
acc "$HDR_L" body__swap $'5\n3' <<'EOF'
fn swap(p: (a, b)) -> (b, a) where linear a, linear b = match p with | (x, y) -> (y, x)

fn main() -> Unit !{IO} =
  match swap((L(3), L(5))) with
  | (m, n) ->
    do
      print(int_to_string(close(m)))
      print(int_to_string(close(n)))
EOF
acc "$HDR_L" body__borrow $'7\n5' <<'EOF'
fn view(x: borrowing a) -> Int where linear a = 7

fn main() -> Unit !{IO} =
  do
    let l = L(5)
    print(int_to_string(view(l)))
    print(int_to_string(close(l)))
EOF
acc "$HDR_L" annsib__both_bounded '4' <<'EOF'
fn ping(x: a, n: Int) -> a where linear a = pong(x, n)

fn pong(y: a, n: Int) -> a where linear a = if n > 0 then ping(y, n - 1) else y

fn main() -> Unit !{IO} = print(int_to_string(close(ping(L(4), 2))))
EOF
acc "$HDR_L" unannsib__once '4' <<'EOF'
fn ping(x: a, n: Int) -> a where linear a = pong(x, n)

fn pong(y, n: Int) = if n > 0 then ping(y, n - 1) else y

fn main() -> Unit !{IO} = print(int_to_string(close(ping(L(4), 2))))
EOF
acc "$HDR_L" unannsib__pass_to_bounded '4' <<'EOF'
fn keep(z: b) -> b where linear b = z

fn ping(x: a, n: Int) -> a where linear a = pong(x, n)

fn pong(y, n: Int) = if n > 0 then ping(y, n - 1) else keep(y)

fn main() -> Unit !{IO} = print(int_to_string(close(ping(L(4), 2))))
EOF
acc "$HDR_N" unannsib_nolin__once '4' <<'EOF'
fn ping(x: a, n: Int) -> a where linear a = pong(x, n)

fn pong(y, n: Int) = if n > 0 then ping(y, n - 1) else y

fn main() -> Unit !{IO} = print(int_to_string(ping(4, 2)))
EOF
acc "$HDR_N" unannsib_nolin__pass_to_bounded '4' <<'EOF'
fn keep(z: b) -> b where linear b = z

fn ping(x: a, n: Int) -> a where linear a = pong(x, n)

fn pong(y, n: Int) = if n > 0 then ping(y, n - 1) else keep(y)

fn main() -> Unit !{IO} = print(int_to_string(ping(4, 2)))
EOF
acc "$HDR_L" inst__nonlinear_head_copy '4' <<'EOF'
class Dup2 t
  fn dup2(x: t) -> (t, t)

instance Dup2 (Maybe a)
  fn dup2(x: Maybe a) -> (Maybe a, Maybe a) = (x, x)

fn eat(m: Maybe Int) -> Int = match m with | Just n -> n + 1 | Nothing -> 0

fn main() -> Unit !{IO} = match dup2(Just(1)) with | (p, q) -> print(int_to_string(eat(p) + eat(q)))
EOF
acc "$HDR_L" inst__consume_once '6' <<'EOF'
class Take t
  fn take(x: t) -> t

instance Take (Maybe a) where linear a
  fn take(x: Maybe a) -> Maybe a = x

fn main() -> Unit !{IO} = print(int_to_string(match take(Just (L(6))) with | Just l -> close(l) | Nothing -> 0))
EOF
acc "$HDR_L" inst__nested_bounded '5' <<EOF
$TAKER
instance Taker (Box a) where linear a, Taker a
  fn take(x: Box a) -> Int = match x with | Box y -> take(y)

instance Taker (Wrap a) where linear a, Taker a
  fn take(x: Wrap a) -> Int = match x with | Wrap y -> take(y)

fn main() -> Unit !{IO} = print(int_to_string(take(Box (Wrap (L(5))))))
EOF
# An unbounded head variable is non-linear: discarding one is fine (§6.4).
acc "$HDR_L" inst__head_var_discard '0' <<'EOF'
class Count t
  fn count(x: t) -> Int

fn first(m: Maybe a) -> a = match m with | Just v -> v | Nothing -> panic("none")

instance Count (Maybe a)
  fn count(x: Maybe a) -> Int =
    do
      first(x)
      0

fn main() -> Unit !{IO} = print(int_to_string(count(Just(1))))
EOF
acc "$HDR_L" inst__head_var_wild '0' <<'EOF'
class Count t
  fn count(x: t) -> Maybe Int

instance Count (Maybe a)
  fn count(x: Maybe a) -> Maybe Int =
    do
      _ <- x
      Just(0)

fn main() -> Unit !{IO} = print(match count(Just(1)) with | Just n -> int_to_string(n) | Nothing -> "none")
EOF
acc "$HDR_L" instb__once $'3\n4' <<'EOF'
class Take t
  fn take(x: t) -> t

instance Take (Maybe a) where linear a
  fn take(x: Maybe a) -> Maybe a = match x with | Just y -> Just(y) | Nothing -> Nothing

fn main() -> Unit !{IO} =
  do
    print(int_to_string(match take(Just (L(3))) with | Just l -> close(l) | Nothing -> 0))
    print(int_to_string(match take(Just(4)) with | Just n -> n | Nothing -> 0))
EOF
acc "$HDR_N" instb_nolin__once '4' <<'EOF'
class Take t
  fn take(x: t) -> t

instance Take (Maybe a) where linear a
  fn take(x: Maybe a) -> Maybe a = match x with | Just y -> Just(y) | Nothing -> Nothing

fn main() -> Unit !{IO} = print(int_to_string(match take(Just(4)) with | Just n -> n | Nothing -> 0))
EOF
# The prelude instances that take the bound, at a linear type: `ToString` over
# `Maybe`, `Result` and tuples, and `try` with a linear error.
acc "$HDR_L" inst__prelude_opt_ins $'Just(L)\n(L, 2)\nOk(L)\n4' <<'EOF'
instance ToString L
  fn to_string(x: L) -> String = match x with | L _ -> "L"

fn ok(l: L) -> Result String L = Ok(l)

fn bump(r: Result L Int) -> Result L Int =
  let n = try r
  in Ok(n + 1)

fn main() -> Unit !{IO} =
  do
    print(to_string(Just (L(1))))
    print(to_string((L(1), 2)))
    print(to_string(ok(L(3))))
    print(match bump(Err (L(4))) with | Ok n -> int_to_string(n) | Err l -> int_to_string(close(l)))
EOF
acc "$HDR_L" method__own_var_discard '3' <<'EOF'
class Apply t
  fn ap1(x: t, g: Int -> a) -> Int

instance Apply Int
  fn ap1(x: Int, g: Int -> a) -> Int =
    do
      g(x)
      x

fn main() -> Unit !{IO} = print(int_to_string(ap1(3, \n -> n + 1)))
EOF
acc "$HDR_L" mbound__once $'3\n4' <<'EOF'
class Wrap f
  fn wrap1(x: a) -> f a where linear a

instance Wrap Maybe
  fn wrap1(x: a) -> Maybe a where linear a = Just(x)

fn main() -> Unit !{IO} =
  do
    print(int_to_string(match wrap1(L(3)) with | Just l -> close(l) | Nothing -> 0))
    print(int_to_string(match wrap1(4) with | Just n -> n | Nothing -> 0))
EOF
acc "$HDR_N" mbound_nolin__once '4' <<'EOF'
class Wrap f
  fn wrap1(x: a) -> f a where linear a

instance Wrap Maybe
  fn wrap1(x: a) -> Maybe a where linear a = Just(x)

fn main() -> Unit !{IO} = print(int_to_string(match wrap1(4) with | Just n -> n | Nothing -> 0))
EOF
acc "$HDR_L" ext__panic_at_linear '2' <<'EOF'
fn pick(n: Int) -> L = if n > 0 then L(n) else panic("neg")

fn main() -> Unit !{IO} = print(int_to_string(close(pick(2))))
EOF
acc "$HDR_B" ext__borrowing_decl 'ok' <<'EOF'
extern fn peek_any(x: borrowing a) -> Int where linear a

fn main() -> Unit !{IO} = print("ok")
EOF
acc "$HDR_B" ext__redeclared_same 'ok' <<'EOF'
extern fn give_up(msg: String) -> a where linear a
extern fn give_up(msg: String) -> a where linear a

fn main() -> Unit !{IO} = print("ok")
EOF
acc "$HDR_B" ext__chan_select '5' <<'EOF'
import stdlib.task as task
import stdlib.chan as chan

type linear L = L Int

fn eat(l: L) -> Int = match l with | L n -> n

fn first_ready(s: task.Scope) -> Int !{IO} =
  do
    let Ok a = chan.chan_new(s, 1) else Err e -> panic(chan.chan_error_message(e))
    let Ok b = chan.chan_new(s, 1) else Err e -> panic(chan.chan_error_message(e))
    chan.chan_send(b, L(5))
    chan.chan_close(a)
    match chan.chan_select([b, a]) with
    | (i, chan.Got l) -> i + eat(l)
    | (_, chan.Closed) -> -1

fn main() -> Unit !{IO} = print(int_to_string(task.with_scope(first_ready)))
EOF
acc "$HDR_L" ctor__consume_once $'6\n7' <<'EOF'
type Box a = Box a

fn main() -> Unit !{IO} =
  do
    print(int_to_string(match Box(L(6)) with | Box l -> close(l)))
    print(int_to_string(match Just(L(7)) with | Just l -> close(l) | Nothing -> 0))
EOF
acc "$HDR_L" exist__bounded_once $'4\n5' <<EOF
$EXB
fn main() -> Unit !{IO} =
  do
    print(int_to_string(unbox(Boxed (L(4)))))
    print(int_to_string(unbox(Boxed(5))))
EOF
acc "$HDR_L" exist__let_unpack_once '6' <<EOF
$EXB
let k: Int = match Boxed(L(6)) with | Boxed x -> take(x)

fn main() -> Unit !{IO} = print(int_to_string(k))
EOF
acc "$HDR_L" exist__nonlinear '2' <<'EOF'
class Taker a
  fn take(x: a) -> Int

instance Taker Int
  fn take(x: Int) -> Int = x

type Boxed = | exists a. Boxed a where Taker a

fn unbox(b: Boxed) -> Int = match b with | Boxed x -> take(x)

fn main() -> Unit !{IO} =
  do
    let b = Boxed(1)
    print(int_to_string(unbox(b) + unbox(b)))
EOF
acc "$HDR_L" tlet__nonlinear_and_fn $'2\n5' <<'EOF'
let dup0 = \x -> (x, x)

fn ident(x: a) -> a where linear a = x

fn main() -> Unit !{IO} =
  do
    match dup0(1) with | (p, q) -> print(int_to_string(p + q))
    print(int_to_string(close(ident(L(5)))))
EOF
