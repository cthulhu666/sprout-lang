#!/usr/bin/env bash
# Gate: second-root (`--package-root`) module resolution.
#
#   Positive: an app importing a module from an extra package root type-checks
#             cleanly when that root is registered with --package-root.
#   Negative: the same import with NO --package-root must fail to resolve
#             (guards against accidentally widening the default search path).
#
# Uses `--phase check` (resolve + typecheck) — proving the import resolves is the
# unit under test; end-to-end compile+run of a cross-package program is covered by
# the http_pg_server demo in the sprout-postgres repo.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DRV="${SPROUT_STAGE1:-$ROOT/build/compile_driver_bin_stage1}"
STDLIB="$ROOT/stdlib"
FIX="$ROOT/tests/conformance/package_resolution"
PKG_ROOT="$FIX/roots"
APP="$FIX/app.spr"
fail=0

# Output is matched with `has` (here-strings), never `echo "$out" | grep -q`: see test_lib.sh.
# shellcheck source=scripts/test_lib.sh
source "$ROOT/scripts/test_lib.sh"

# Real diagnostics are `<pos>ERROR: ...` or `Unknown variable ...`; the check phase
# also dumps the type env (names like `result_map_error`), so match error markers
# precisely (case-sensitive `ERROR:` / `Unknown variable`), not a bare `error`.
errors() { grep -E 'ERROR:|Unknown variable' <<<"$1"; }

# Runs the stage-1 check phase on the given args; sets `out` (stdout+stderr), `rc`,
# `checked` (the args) and `noverdict` (1 when it crashed or printed no verdict line).
# A no-verdict check still passes or fails on its output: `passed` notes it on stderr,
# `failed` prints the tail.
check_out() {
  out="$("$DRV" --phase check "$STDLIB" "$@" 2>&1)"
  rc=$?
  checked="$*"
  noverdict=0
  if [ "$rc" -gt 1 ] || ! has "$out" -E '^OK$|ERROR:|Unknown variable'; then noverdict=1; fi
}

# Reports a passed check: PASS <msg>, then a stderr note if the check ended with no
# verdict, so a crash after the expected text still leaves a trace.
passed() {
  echo "PASS $1"
  if [ "$noverdict" -eq 1 ]; then
    echo "NOTE check ended with no verdict (exit $rc): $checked" >&2
    tail -5 <<<"$out" >&2
    noverdict=0
  fi
}

# Reports a failed check: the message and exit code, an optional detail line, then the
# ERROR lines if there are any, otherwise the last 5 lines of output. Reads `out` and `rc`.
#   failed <msg> [<detail>]
failed() {
  local errs
  echo "FAIL $1 (exit $rc)"
  if [ -n "${2:-}" ]; then echo "  $2"; fi
  errs="$(errors "$out" | head -5)"
  if [ -n "$errs" ]; then
    printf '%s\n' "$errs"
  else
    tail -5 <<<"$out"
  fi
  fail=1
}

# Judge `out`: PASS <pass-msg> when every needle is present (-F fixed, -G regex), else
# FAIL <fail-msg> naming the first missing needle. An empty <fail-msg> reuses <pass-msg>.
#   out_has <-F|-G> <pass-msg> <fail-msg> <needle>...
out_has() {
  local mode="$1" pass="$2" msg="$3" needle
  shift 3
  for needle in "$@"; do
    has "$out" "$mode" -e "$needle" || { failed "${msg:-$pass}" "missing: $needle"; return; }
  done
  passed "$pass"
}

# Run a check, then judge it. `--` ends expect_has's needles (fixed strings unless -G).
#   expect_clean <pass-msg> <fail-msg> <check args...>     an `OK` line and no errors
#   expect_has [-G] <pass-msg> <fail-msg> <needle>... -- <check args...>
expect_clean() {
  local pass="$1" msg="$2"
  shift 2
  check_out "$@"
  if has "$out" '^OK$' && ! errors "$out" >/dev/null; then passed "$pass"; else failed "$msg"; fi
}
expect_has() {
  local mode=-F pass msg needles=()
  if [ "$1" = -G ]; then mode=-G; shift; fi
  pass="$1" msg="$2"
  shift 2
  while [ "$1" != -- ]; do needles+=("$1"); shift; done
  shift
  check_out "$@"
  out_has "$mode" "$pass" "$msg" "${needles[@]}"
}

# Positive: registered extra root -> import resolves, check reports OK, no errors.
expect_clean "positive: second-root import resolved and type-checked" \
  "positive: --package-root did not resolve demo.greet" \
  --package-root "$PKG_ROOT" "$APP"

# Negative: no extra root -> the import of demo.greet is itself the error.
expect_has "negative: unregistered dotted import correctly failed to resolve" \
  "negative: expected an unknown-module error on the demo.greet import without --package-root" \
  'import demo.greet: unknown module' -- "$APP"

# Header check: an imported file must declare a `module` header
# (docs/prelude-scope-v0.md §4.2 step 3). The root IS registered here, so
# resolution succeeds and the header check is the only thing that can reject it.
# Asserted on the MESSAGE, not just the exit status: the whole point of the
# diagnostic is that it names the file and the cause, where the old behaviour
# reported `... is defined more than once in this module` about whichever symbol
# happened to collide with the prelude — or nothing at all.
expect_has "header: headerless imported file diagnosed by path and cause" \
  "header: expected a 'no \`module\` header' diagnostic naming headerless.sprout" \
  'no `module` header' 'headerless.sprout' \
  -- --package-root "$PKG_ROOT" "$FIX/app_headerless.spr"

# Class-name collision across roots: two modules declaring a class with the same
# SHORT name and different declared effects. Rule 8's instance/class effect check
# keys on the class, and a short-name-only key collapses the two — rejecting a
# legal program while naming a class that declares the opposite effect.
# Here because the shape needs two sibling modules, which needs a package root.
expect_clean "collision: same-short-named classes from two modules judged separately" \
  "collision: legal program rejected — class-keyed effect lookup collapsed two classes" \
  --package-root "$PKG_ROOT" "$FIX/app_class_name_collision.spr"

# The firing half of the same lookup. The assertion above is acceptance-only, so a
# key that never matches an imported class passes it; this one fails unless the
# effect declared by a class in ANOTHER module is found and enforced.
expect_has "cross-module reject: an imported class's declared effect is enforced" \
  "cross-module reject: expected a rule-8 mismatch naming demo.enc_quiet.Enc" \
  'of class `demo.enc_quiet.Enc`: declared !{IO}, but the class declares pure' \
  -- --package-root "$PKG_ROOT" "$FIX/app_cross_module_class_reject.spr"

# A wrap exported without `(..)` publishes its TYPE and not its constructor. This
# needs --package-root, so it has no home among the type_error fixtures; both halves
# live here. Construction and the destructor pattern resolve on different paths and
# report different diagnostics, so each is asserted separately — a gate on one alone
# would let an importer unwrap a value it cannot build.
#
# Rejecting it is half the job; saying WHY is the other half. Bare "Unknown
# variable" reads as a typo and sends the reader hunting for a missing
# declaration instead of a missing marker, so both halves assert the note too.
# A canonical name is not a spelling the reader may write (spec-v0 §3), so a
# diagnostic offering one would answer "how do I reach this?" with a rejected
# form. Name the module and the symbol separately.
# Runs the check on <fixture>, expects <rejection-needle>, then the note's two needles.
#   wrap_opacity <case> <pass-msg> <fixture> <rejection-needle>
wrap_opacity() {
  expect_has "$2" "" "$4" -- --package-root "$PKG_ROOT" "$3"
  out_has -F "wrap opacity ($1): the diagnostic names the module and the marker" \
    "wrap opacity ($1): expected a note naming demo.sealed and \`(..)\`" \
    'declares `Sealed`, which is not in scope here' 'exported only with `(..)`'
  if has "$out" -F 'demo.sealed.Sealed'; then
    failed "wrap opacity ($1): diagnostic leaks the canonical name"
  fi
}

wrap_opacity construct "wrap opacity: an abstract wrap's constructor is unreachable cross-module" \
  "$FIX/app_wrap_ctor_construct.spr" 'Unknown variable: sealed.Sealed'

wrap_opacity pattern "wrap opacity: the destructor pattern is hidden with the constructor" \
  "$FIX/app_wrap_ctor_pattern.spr" 'Unknown constructor: sealed.Sealed'

# A record exported without `(..)` publishes its type and not its representation.
# The two halves are settled by DIFFERENT components — construction by the bundler
# (the name is never bound), field access by inference (the name resolved; the
# type is what is private) — so one passing says nothing about the other.
expect_has "record opacity: an abstract record cannot be constructed cross-module" \
  "record opacity: expected recop.Opaque construction rejected, with the \`(..)\` note" \
  'Unknown record type or field: recop.Opaque' 'exported only with `(..)`' \
  -- --package-root "$PKG_ROOT" "$FIX/app_record_construct.spr"

expect_has "record opacity: an abstract record's field is unreadable cross-module" \
  "record opacity: expected a field read of demo.recop.Opaque to be refused" \
  'is abstract here' 'demo.recop' \
  -- --package-root "$PKG_ROOT" "$FIX/app_record_field.spr"

# A `wrap linear` is linear in its importer too, and an abstract one stays shut: its
# field is not linear, so unwrapping it would let an importer copy what it holds.
expect_has "linear wrap: an importer sees the wrap as linear" \
  "linear wrap: expected the unspent demo.linwrap.Token to be a leak" \
  "linear value 't' is never used" \
  -- --package-root "$PKG_ROOT" "$FIX/app_linear_wrap_leak.spr"

expect_has "linear wrap: an abstract linear wrap cannot be unwrapped cross-module" \
  "" \
  'Unknown constructor: linwrap.Token' \
  -- --package-root "$PKG_ROOT" "$FIX/app_linear_wrap_pattern.spr"

# A published linear type is allowed when every field is linear, and refused in
# the module that declares it when one is not (docs/linear-publish-v0.md §4).
expect_clean "linear publish: an importer destructures a published all-linear Pair" \
  "linear publish: expected demo.linpub.Pair to check clean" \
  --package-root "$PKG_ROOT" "$FIX/app_linear_publish_ok.spr"

expect_has "linear publish: a published linear wrap over Int is refused at its module" \
  "linear publish: expected demo.linpub_bad.Ticket to be refused" \
  '`Ticket` is linear, and `(..)` publishes its constructor, but its field `Int` is not linear' \
  -- --package-root "$PKG_ROOT" "$FIX/app_linear_publish_bad.spr"

# The batch CLI's half of the canonical-name rule. The env front end has its own
# (tests/stdlib/compiler/test_canonical_name_rejected.spr); the two have diverged
# before over package roots, which is why neither stands in for the other.
expect_has "canonical name: a private binding is unreachable by its bundled name" \
  "canonical name: expected demo.dup_one.hidden_helper to be rejected" \
  'is a canonical name, not a way to reach a module' \
  -- --package-root "$PKG_ROOT" "$FIX/app_canonical_name.spr"

# The stdlib owns its top-level names (spec-v0 §Imports): `import math.int` is
# `stdlib.math.int`, from the entry and from a package module alike.
expect_clean "short form: a stdlib module imports without its prefix" \
  "short form: \`import math.int\` did not resolve to stdlib.math.int" \
  "$FIX/app_short_stdlib.spr"
expect_clean "short form: a package module imports a stdlib module without its prefix" \
  "short form: demo.short_import's \`import math.int\` did not resolve" \
  --package-root "$PKG_ROOT" "$FIX/app_short_in_package.spr"

# A package whose root holds a path under a stdlib name cannot be reached by that
# spelling. Two shapes, both refused with the explicit spelling and the way out.
CLASH_ROOT="$FIX/clash_roots"
expect_has "short form clash: a stdlib file and a package file for one name is ambiguous" \
  "short form clash: expected math/int.sprout under the package root to be refused" \
  'stdlib.math.int' 'clash_roots/math/int.sprout' 'rename' \
  -- --package-root "$CLASH_ROOT" "$FIX/app_clash_shadowed.spr"
expect_has "short form clash: a package file under a stdlib name with no stdlib twin" \
  "short form clash: expected tui/nothing.sprout under the package root to be refused" \
  '`tui` is a stdlib name' 'clash_roots/tui/nothing.sprout' 'rename' \
  -- --package-root "$CLASH_ROOT" "$FIX/app_clash_missing.spr"

# A file cannot import itself: when the clashing package file is the importer, the short
# name is the stdlib's. Paths are compared absolute, so a relative entry path also matches.
SELF_ROOT="$FIX/self_clash"
expect_clean "short form clash: a file named like a stdlib module may import that module" \
  "short form clash: json.sprout's \`import json\` was judged against json.sprout itself" \
  --package-root "$SELF_ROOT" "$SELF_ROOT/json.sprout"
expect_clean "short form clash: the self exemption holds for a relative entry path" \
  "short form clash: a relative json.sprout was not recognised as the importer" \
  --package-root "$SELF_ROOT" "${SELF_ROOT#"$ROOT"/}/json.sprout"
expect_has "short form clash: another file importing the name is still refused" \
  "short form clash: other.spr's \`import json\` beside json.sprout was not refused" \
  '`json` is a stdlib name' 'self_clash/json.sprout' 'rename' \
  -- --package-root "$SELF_ROOT" "$SELF_ROOT/other.spr"

# The check has nothing to compare when both roots are one directory.
expect_clean "short form clash: skipped when the package root is the stdlib root" \
  "short form clash: a package root equal to the stdlib root was judged against itself" \
  --package-root "$STDLIB" "$FIX/app_short_stdlib.spr"

# The one-constructor clash (#422) reads the prelude's types as in scope everywhere.
# A `no_prelude` entry has the prelude's empty module name, so its own types must
# not count for a module it imports. Needs a second module, hence here.
expect_clean "no_prelude: an entry's own type does not clash with an imported constructor" \
  "no_prelude: demo.tokbar's constructor \`Token\` was judged against the entry's types" \
  --package-root "$PKG_ROOT" "$FIX/app_no_prelude_ctor_clash.spr"

# `no_prelude` is a header line, so an import after it is still read.
expect_clean "no_prelude: an import after the directive resolves" \
  "no_prelude: the import after \`no_prelude\` was dropped" \
  --package-root "$PKG_ROOT" "$FIX/app_no_prelude_then_import.spr"

# A clash inside an IMPORTED module is still reported, but without its position: a
# line:col from demo.clashdep would be read against the entry file.
expect_has -G "dependency clash: reported by module, with no position from the other file" \
  "dependency clash: expected a position-less error naming demo.clashdep.Bad" \
  '^ERROR: bundle: type `demo.clashdep.Bad` has one constructor' \
  -- --package-root "$PKG_ROOT" "$FIX/app_dep_ctor_clash.spr"

# An extern whose signature WRITES `local` anywhere is private to its module, not only
# one with a top-level `local` parameter: `local` inside the return type or a
# parameter's type lends a borrowed value to a closure the C body may keep.
for shape in return param_type; do
  expect_has "private extern ($shape): a nested \`local\` makes the extern private to its module" \
    "private extern ($shape): expected the extern to be rejected as private to demo.locext" \
    'is private to `demo.locext`' \
    -- --package-root "$PKG_ROOT" "$FIX/app_private_extern_local_in_$shape.spr"
done

# `local` reached through a type alias counts: in the extern's own module, and from
# another module through a chain of two aliases.
for shape in alias imported_alias; do
  expect_has "private extern ($shape): \`local\` behind an alias makes the extern private" \
    "private extern ($shape): expected the extern to be rejected as private" \
    'is private to `demo.alias' \
    -- --package-root "$PKG_ROOT" "$FIX/app_private_extern_local_via_$shape.spr"
done

# ...and through any type definition the signature names: a sum's constructor
# field, a record field, a wrap. The recursive type has no `local`, so its extern
# stays public: that guards the cycle check and against over-marking.
for shape in adt record wrap; do
  expect_has "private extern ($shape): \`local\` in a type definition makes the extern private" \
    "private extern ($shape): expected the extern to be rejected as private to demo.adtext" \
    'is private to `demo.adtext`' \
    -- --package-root "$PKG_ROOT" "$FIX/app_private_extern_local_in_$shape.spr"
done

expect_clean "private extern: a recursive type with no \`local\` leaves its extern public" \
  "private extern: an extern naming a recursive type with no \`local\` was rejected" \
  --package-root "$PKG_ROOT" "$FIX/app_extern_recursive_type_stays_public.spr"

# Two declarations of one extern that differ only in variable names agree.
expect_clean "extern redeclaration: renamed type and effect variables are the same signature" \
  "extern redeclaration: renamed variables were judged a different signature" \
  --package-root "$PKG_ROOT" "$FIX/app_extern_redeclare_renamed_vars.spr"

# Rule 9's stored-position walk sees through an alias declared in another module, and
# judges a name by the alias it resolves to when two imported aliases share a short name.
expect_has "effect variable via imported alias: a stored position is rejected" \
  "effect variable via imported alias: expected the stored-position rejection" \
  'writes the effect variable `!{e}` in a stored position' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_var_via_imported_alias.spr"
expect_clean "effect variable via alias: a short-name clash is judged by the resolved alias" \
  "effect variable via alias: a concrete alias was judged by a same-named variable alias" \
  --package-root "$PKG_ROOT" "$FIX/app_effect_var_alias_name_clash_ok.spr"

# An extern is private to its module unless that module writes `export extern fn`
# (docs/extern-visibility-v0.md). The `local` cases above are the special case: those
# stay private whether or not `export` is written, and `export` on one is an error.
expect_has "extern visibility: an unexported extern is private to its module" \
  "extern visibility: expected __priv_add to be rejected as private to demo.privext" \
  '`__priv_add` is private to `demo.privext`. Mark it `export extern fn` there, or declare it in this module' \
  -- --package-root "$PKG_ROOT" "$FIX/app_private_extern_general_reached.spr"

# A headerless `no_prelude` entry has module name "" but is not the prelude: its own
# extern declaration must not export the name to another module.
expect_has "extern visibility: a no_prelude entry's extern stays private" \
  "extern visibility: a no_prelude entry's extern was exported to another module" \
  '`__priv_add` is private to' \
  -- --package-root "$PKG_ROOT" "$FIX/app_no_prelude_entry_extern_stays_private.spr"

for shape in own_and_exported redeclared; do
  expect_clean "extern visibility ($shape): accepted" \
    "extern visibility ($shape): a legal use of an extern was rejected" \
    --package-root "$PKG_ROOT" "$FIX/app_private_extern_$shape.spr"
done

# Exportedness is per NAME across the build: one module's private redeclaration must
# not hide another module's exported extern from a third. Both import orders, so the
# private declaration is last in one bundle and first in the other.
for order in ab ba; do
  expect_clean "extern visibility (collision $order): a private redeclaration does not hide an exported extern" \
    "extern visibility (collision $order): the exported extern was hidden by a private redeclaration" \
    --package-root "$PKG_ROOT" "$FIX/app_extern_collision_$order.spr"
done

# A prelude extern is exported only when written `export extern fn`, like any module's.
for shape in prelude_extern_reachable; do
  expect_clean "extern visibility ($shape): accepted" \
    "extern visibility ($shape): an exported prelude extern was rejected" \
    --package-root "$PKG_ROOT" "$FIX/app_$shape.spr"
done

# One written without `export` is reachable from the stdlib's own modules only, so a package
# module is refused, with the replacement named.
expect_has "extern visibility: a package module cannot reach a private prelude extern" \
  "extern visibility: expected a package module's \`str_len\` to be refused" \
  '`str_len` is private to the prelude; use `string.length` from `stdlib.string`' \
  -- --package-root "$PKG_ROOT" "$FIX/app_prelude_extern_private.spr"

# `stdlib` and `stdlib.*` are module names for files under the stdlib root only.
expect_has "reserved module name: a package file declaring \`module stdlib.*\` is refused" \
  "reserved module name: expected the package file's \`module stdlib.reserved\` to be refused" \
  '`module stdlib.reserved` is reserved for the standard library; give this module another name' \
  'reserved_name.sprout' \
  -- --package-root "$PKG_ROOT" "$FIX/app_reserved_module_import.spr"

# A `no_prelude` file receives no externs: `str_len` is unknown until it declares it.
expect_has "extern visibility: a no_prelude app gets no extern it did not declare" \
  "extern visibility: a no_prelude app reached an extern it did not declare" \
  'Unknown variable: str_len' \
  -- --package-root "$PKG_ROOT" "$FIX/app_no_prelude_undeclared_extern.spr"

expect_has "extern visibility: \`export\` on an extern that writes \`local\` is an error" \
  "extern visibility: expected \`export\` on a \`local\` extern to be rejected" \
  '`export` on extern `__bad_export_local` has no effect: its signature writes `local`, so it is reachable only from `demo.exportlocal`. Remove `export`' \
  -- --package-root "$PKG_ROOT" "$FIX/app_export_extern_local.spr"

# An importer's instance is not in scope in the module it imports, which is
# checked first. Two halves: a method call, and a `try` whose instance is fusable.
expect_has "instance scope: an importer's instance does not reach the module it imports" \
  "instance scope: expected no ToString instance in demo.orphan_show.describe" \
  'No instance of ToString for demo.orphan_show.Foo in function demo.orphan_show.describe' \
  -- --package-root "$PKG_ROOT" "$FIX/app_importer_instance_not_in_import.spr"

expect_has "instance scope: an importer's Propagate instance does not fuse a \`try\` it imports" \
  "instance scope: expected no Propagate instance in demo.orphan_try.bump" \
  '`demo.orphan_try.Fetch Int` has no `Propagate` instance in function demo.orphan_try.bump' \
  -- --package-root "$PKG_ROOT" "$FIX/app_importer_propagate_not_in_import.spr"

# A method is reached as a value is (docs/qualified-class-methods-v0.md, rule 3):
# a module bundled but not imported gives no method, and a class import binds its
# methods, so one beside a function import of the same name is bound twice.
expect_has "method scope: a method of a module not imported here is unknown" \
  "" \
  'Unknown variable: tally' \
  -- --package-root "$PKG_ROOT" "$FIX/app_method_not_imported.spr"

expect_has "method scope: a class import binds its methods" \
  "" \
  '`tally` is imported twice in this file' \
  -- --package-root "$PKG_ROOT" "$FIX/app_class_import_method_conflict.spr"

expect_has "method scope: importing a hidden class's method names the class" \
  "method scope: expected the diagnostic to name class \`Hidden\`" \
  '`peek` is a method of class `Hidden`, which is not exported' \
  -- --package-root "$PKG_ROOT" "$FIX/app_import_hidden_method.spr"

# An operation is exported with its effect (spec-v0 §8.7), so importing one of an
# unexported effect points at the effect, and the effect's own name is not importable.
expect_has "effect scope: importing a hidden effect's operation names the effect" \
  "effect scope: expected the diagnostic to name effect \`Hidden\`" \
  '`poke` is an operation of effect `Hidden`, which is not exported' \
  -- --package-root "$PKG_ROOT" "$FIX/app_import_hidden_effect_op.spr"

expect_has "effect scope: an unexported effect cannot be imported" \
  "effect scope: expected the unexported effect to be rejected" \
  '`Hidden` is declared in module `demo.effect_hidden` but not exported' \
  -- --package-root "$PKG_ROOT" "$FIX/app_import_hidden_effect.spr"

# A label has a namespace of its own: a local effect does not hide an imported type of its name.
expect_clean "effect scope: a local effect named like an imported type leaves the type usable" \
  "effect scope: the local effect hid the imported type in a type position" \
  --package-root "$PKG_ROOT" "$FIX/app_effect_same_name_as_imported_type.spr"

# An exported declaration whose type names a label its module keeps private is rejected in
# the declaring module (docs/effect-handlers-v0.md §6.15 item 6), even when only an importer
# is checked.
expect_has "effect scope: an imported module exporting a private label is rejected" \
  "effect scope: expected the private label in an exported type to be rejected" \
  'which its module does not export, so an importer could neither name nor handle it — write `export effect Hidden`' \
  -- --package-root "$PKG_ROOT" "$FIX/app_import_private_label.spr"

# Rule 8's hint writes a label of another module bare and says how to reach it, because the
# canonical spelling is rejected (docs/effect-handlers-v0.md §6.15 item 13). The second half
# applies the hint through the import alias and must check clean.
expect_has "effect hint: a foreign label is written bare, with the way to reach it" \
  "effect hint: expected the bare label and its note" \
  '`main.spin` performs Gfx but is declared pure — add `!{Gfx}` after its return type (`Gfx` is `demo.effect_foreign`'"'"'s effect: write it through `demo.effect_foreign`'"'"'s import alias, or import it by name) (spec-v0.md §7 rule 8)' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_foreign_hint.spr"
expect_clean "effect hint: the hint applied through the import alias checks clean" \
  "effect hint: the suggested edit, written through the alias, was rejected" \
  --package-root "$PKG_ROOT" "$FIX/app_effect_foreign_hint_fixed.spr"

# An instance's report names the instance, not a module: the reach note reads the module the
# instance is DECLARED in, not the class's. `main` writes its own `Own` bare, so no note;
# the class module's `Beep` is reached through the alias, so it gets one.
expect_has "effect hint: an instance performing its own module's label gets no reach note" \
  "effect hint: expected no note for the instance module's own label" \
  '`instance speak(main.C)` performs Own but is declared pure — add `!{Own}` after its return type (spec-v0.md §7 rule 8)' \
  -- --package-root "$PKG_ROOT" "$FIX/app_instance_reach_own.spr"
expect_has "effect hint: an instance performing its class module's label gets that module's note" \
  "effect hint: expected the class module's note" \
  '`instance speak(main.C)` performs Beep but is declared pure — add `!{Beep}` after its return type (`Beep` is `demo.instance_reach_class`'"'"'s effect: write it through `demo.instance_reach_class`'"'"'s import alias, or import it by name) (spec-v0.md §7 rule 8)' \
  -- --package-root "$PKG_ROOT" "$FIX/app_instance_reach_class_module.spr"

# A module writing another module's label canonically, one it does not import, is rejected as a
# canonical value or type name is; the fixed form reaches the label through an import alias.
expect_has "effect canonical: a foreign label's canonical spelling is rejected" \
  "effect canonical: expected the canonical-name message" \
  '`demo.effect_foreign.Gfx` is a canonical name, not a way to reach a module — reach `Gfx` through `demo.effect_foreign`'"'"'s import alias, or unqualified inside it (spec-v0 §3)' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_canonical_foreign.spr"
expect_clean "effect canonical: the label reached through an import alias checks clean" \
  "effect canonical: the alias spelling was rejected" \
  --package-root "$PKG_ROOT" "$FIX/app_effect_canonical_foreign_fixed.spr"

# Rule 9's row message and a class method's row message write a label of another module bare,
# with the way to reach it, rather than as its canonical (rejected) spelling.
expect_has "effect row: a foreign label in a rejected row is written bare, with the way to reach it" \
  "effect row: expected the bare label and its note" \
  '`main.spin` declares the effect row `!{Gfx, e}`, which spec-v0.md §7 does not define' \
  '(`Gfx` is `demo.effect_foreign`'"'"'s effect: write it through `demo.effect_foreign`'"'"'s import alias, or import it by name)' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_row_foreign.spr"
expect_has "effect row: a foreign label in a class method's rejected row is written bare, with its note" \
  "effect row: expected the bare label and its note on the class method" \
  'class method `main.Draw.draw` declares the effect row `!{Gfx, e}`, which spec-v0.md §7 does not define' \
  '(`Gfx` is `demo.effect_foreign`'"'"'s effect: write it through `demo.effect_foreign`'"'"'s import alias, or import it by name)' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_class_row_foreign.spr"

# Two modules each export an effect named `Gfx`: a message naming both writes each with its
# module, so the two differ.
expect_has "effect twins: same-named labels of two modules are told apart" \
  "effect twins: expected each label to name its module" \
  'a function that performs Gfx (from `demo.effect_twin_a`) cannot be used where one performing only `!{Gfx}` (`Gfx` from `demo.effect_twin_b`) is required' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_twin_labels.spr"
expect_has "effect twins: an instance method's mismatch tells the two apart" \
  "effect twins: expected the instance message to name each module" \
  'declared !{Gfx} (`Gfx` from `demo.effect_twin_b`), but the class declares !{Gfx} (`Gfx` from `demo.effect_twin_a`)' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_twin_instance.spr"
expect_has "effect twins: an exact-match mismatch tells the two apart" \
  "effect twins: expected the exact-match message to name each module" \
  'a function performing `!{Gfx}` (`Gfx` from `demo.effect_twin_b`) and one performing `!{Gfx}` (`Gfx` from `demo.effect_twin_a`) cannot stand for each other here' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_twin_exact.spr"

# An unknown name's hint offers only a module that exports it and can be imported. The hint is
# the last thing on the line, so `$` proves its absence: not `$entry` (a headerless entry),
# not a module that keeps the name private; both halves for an effect, the second for a type.
expect_has -G "unknown name: a headerless entry's own label is not offered as an import" \
  "unknown name: expected no hint naming \$entry" \
  'unknown effect `Gfx` in `demo.effect_unknown_user.spin`: nothing in scope declares that name$' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_unknown_entry.spr"
expect_has -G "unknown name: a private effect's module is not offered as an import" \
  "unknown name: expected no hint naming the module that keeps the effect private" \
  'unknown effect `Hidden` in `demo.effect_hidden_user.spin`: nothing in scope declares that name$' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_unknown_private.spr"
expect_has -G "unknown name: a private type's module is not offered as an import" \
  "unknown name: expected no hint naming the module that keeps the type private" \
  'unknown type `Secret` in `demo.type_hidden_user.peek`: nothing in scope declares that name$' \
  -- --package-root "$PKG_ROOT" "$FIX/app_type_unknown_private.spr"
expect_has "unknown name: the module that exports the effect is offered" \
  "unknown name: expected the hint naming demo.effect_foreign" \
  '`demo.effect_foreign` exports it — add it to that module'"'"'s import list' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_unknown_hint.spr"
expect_clean "unknown name: the label written through the import alias checks clean" \
  "unknown name: the alias spelling was rejected" \
  --package-root "$PKG_ROOT" "$FIX/app_effect_unknown_hint_fixed.spr"

# `main`'s row may hold no label (§6.15 item 14). One of another module is written bare, with the
# way to reach it, as rule 8's hint writes it; the fixed form no longer performs the label.
expect_has "effect main: a foreign label in main's row is written bare, with the way to reach it" \
  "effect main: expected the bare label and its note" \
  'Executable entrypoint `main` performs `Gfx`, which nothing handles — handle it inside `main` (`Gfx` is `demo.effect_foreign`'"'"'s effect: write it through `demo.effect_foreign`'"'"'s import alias, or import it by name)' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_main_foreign.spr"
expect_clean "effect main: main without the label checks clean" \
  "effect main: the fixed form was rejected" \
  --package-root "$PKG_ROOT" "$FIX/app_effect_main_foreign_fixed.spr"

# A `c_callback` signature error comes from a post-pass, not from inference, and still names the
# function whose body holds the call: the same suffix an inference error carries.
expect_has "callback: a post-pass error names the imported function holding the call" \
  "callback: expected the signature error in function demo.callback_bad.pointer" \
  'c_callback `takes_string`: parameter `s` has type `String`, which C cannot hold; use `Ptr`' \
  ' in function demo.callback_bad.pointer' \
  -- --package-root "$PKG_ROOT" "$FIX/app_callback_imported.spr"

# The same label performed in the body of a `!{IO}` main: item 14's message, not rule 8's hint to
# widen the row (which item 14 would reject).
expect_has "effect main body: a foreign label performed by main gets item 14's message and the note" \
  "effect main body: expected item 14's message with the reach note" \
  'Executable entrypoint `main` performs `Gfx`, which nothing handles — handle it inside `main` (`Gfx` is `demo.effect_foreign`'"'"'s effect: write it through `demo.effect_foreign`'"'"'s import alias, or import it by name)' \
  -- --package-root "$PKG_ROOT" "$FIX/app_effect_main_body_foreign.spr"
expect_clean "effect main body: main without the operation checks clean" \
  "effect main body: the fixed form was rejected" \
  --package-root "$PKG_ROOT" "$FIX/app_effect_main_body_foreign_fixed.spr"

# A record's constructor is named after its type, so an abstract record and a sum
# constructor of the same name are one constructor declared twice. Rejected in the
# declaring module; without the rule the sum's exported `Token` bound to the same
# canonical name as the abstract record's constructor, and an importer could build
# the record directly.
expect_has "record ctor clash: an abstract record sharing a sum constructor's name is rejected" \
  "" \
  '`demo.recforge.Token` is defined more than once in this module' \
  -- --package-root "$PKG_ROOT" "$FIX/app_record_forge_via_ctor.spr"

# The prelude's sealed types (`Vec`, `Dict`, `Set`, `ListBuilder`): `(..)` publishes a
# prelude type's constructors to every file and these four are declared without it, so naming
# one outside the prelude is an error (docs/prelude-sealing-v0.md). The type_error corpus
# covers an entry file; the cases here are a named module, bare and as `prelude.<Name>`, and
# the one named exemption, `stdlib.linvec`, which needs a stand-in stdlib root.
SEAL_TMP="$(mktemp -d /tmp/sprout_seal_XXXXXX)"
trap 'rm -rf "$SEAL_TMP"' EXIT
SEAL_ROOT="$SEAL_TMP/roots"
mkdir -p "$SEAL_ROOT/demo"

# seal_module <file-stem> <module body>: a package module `demo.<stem>`, plus an app importing it.
seal_module() {
  printf 'module demo.%s\n\n%s\n' "$1" "$2" > "$SEAL_ROOT/demo/$1.sprout"
  printf 'module main\n\nimport demo.%s (probe)\n\nfn main() -> Unit !{IO} = print("unreachable")\n' "$1" \
    > "$SEAL_TMP/app_$1.spr"
}

# seal_case <ctor> <type name> <type> <build> <raw type> <pattern>: construct and match, bare and
# `prelude.`-qualified. The message names the TYPE, which for `Dict` is not the constructor's name:
# `<build>` is a constructor application and `<pattern>` binds its first field as `inner`.
seal_case() {
  local ctor="$1" tyname="$2" ty="$3" build="$4" raw="$5" pat="$6" stem msg
  msg="the constructor \`$ctor\` is private to the prelude: \`$tyname\` is declared without \`(..)\`"
  stem="seal_$(tr 'A-Z' 'a-z' <<<"$tyname")"
  seal_module "${stem}_build" "export fn probe() -> $ty = $build"
  expect_has "sealed prelude constructor: a package module cannot build \`$ctor\`" "" "$msg" \
    -- --package-root "$SEAL_ROOT" "$SEAL_TMP/app_${stem}_build.spr"
  seal_module "${stem}_match" "export fn probe(x: $ty) -> $raw =
  match x with
  | $pat -> inner"
  expect_has "sealed prelude constructor: a package module cannot match \`$ctor\`" "" "$msg" \
    -- --package-root "$SEAL_ROOT" "$SEAL_TMP/app_${stem}_match.spr"
  seal_module "${stem}_qualified" "export fn probe() -> $ty = prelude.$build"
  expect_has "sealed prelude constructor: \`prelude.$ctor\` is the same private name" "" "$msg" \
    -- --package-root "$SEAL_ROOT" "$SEAL_TMP/app_${stem}_qualified.spr"
}

seal_case Vec Vec "Vec Int" "Vec(vector_empty())" "Vector Int" "Vec inner"
seal_case DictBin Dict "Dict String Int" 'DictBin(1, "k", 1, dict_empty(), dict_empty())' "Int" "DictBin inner _ _ _ _"
seal_case Set Set "Set String" "Set(dict_empty())" "Dict String Unit" "Set inner"
seal_case ListBuilder ListBuilder "ListBuilder Int" "ListBuilder(Nil)" "List Int" "ListBuilder inner"

# The prelude's open types, written in source and by `try` and a template literal, stay open to
# a package module; so does a package module's own constructor named like a sealed one.
expect_clean "sealed prelude: Maybe, Result, ControlFlow, IntRange and templates stay open" \
  "sealed prelude: a package module could not use the prelude's open types" \
  --package-root "$PKG_ROOT" "$FIX/app_open_prelude_types.spr"

expect_clean "sealed prelude: an imported constructor named \`Vec\` resolves to the import" \
  "sealed prelude: an imported \`Vec\` constructor was taken for the prelude's" \
  --package-root "$PKG_ROOT" "$FIX/app_own_prelude_ctor_names.spr"

# The exemption is the named list `source.sealed_ctor_users`, by module name. A stand-in stdlib
# root: a copy of the real one in which `stdlib.linvec` is replaced and `stdlib.sealprobe`, a
# stdlib module that is not on the list, is added. Only the sealed constructors are lifted for
# the listed module: its view of an unexported prelude fn is unchanged.
SEAL_STD="$SEAL_TMP/stdlib"
cp -R "$STDLIB" "$SEAL_STD"
seal_stdlib_module() { printf 'module stdlib.%s\n\n%s\n' "$1" "$2" > "$SEAL_STD/$1.sprout"; }
seal_stdlib_app() {
  printf 'module main\n\nimport stdlib.%s (probe)\n\nfn main() -> Unit !{IO} = print(int_to_string(probe()))\n' "$1" \
    > "$SEAL_TMP/app_std_$1.spr"
}
SEAL_REAL_STD="$STDLIB"
STDLIB="$SEAL_STD"

seal_stdlib_module linvec 'export fn probe() -> Int =
  match Vec(vector_empty()) with
  | Vec raw -> vector_length(raw)'
seal_stdlib_app linvec
expect_clean "sealed prelude: stdlib.linvec, on the exemption list, builds and matches \`Vec\`" \
  "sealed prelude: stdlib.linvec was refused its own \`Vec\` constructor" \
  "$SEAL_TMP/app_std_linvec.spr"

seal_stdlib_module linvec 'export fn probe() -> Int = min_int()'
expect_has "sealed prelude: the exemption does not lift an unexported prelude fn" "" \
  '`min_int` is private to the prelude' \
  -- "$SEAL_TMP/app_std_linvec.spr"

# The exemption is per (module, type): stdlib.linvec reaches `Vec` only. The other three stay
# sealed for it, bare and as `prelude.<Name>`, in an expression and in a pattern.
# seal_linvec_case <ctor> <type name> <build> <pattern>
seal_linvec_case() {
  local ctor="$1" tyname="$2" build="$3" pat="$4" msg
  msg="the constructor \`$ctor\` is private to the prelude: \`$tyname\` is declared without \`(..)\`"
  seal_stdlib_module linvec "export fn probe() -> Int =
  match $build with
  | $pat -> 0"
  expect_has "sealed prelude: stdlib.linvec cannot build or match \`$ctor\`" "" "$msg" \
    -- "$SEAL_TMP/app_std_linvec.spr"
  seal_stdlib_module linvec "export fn probe() -> Int =
  match prelude.$build with
  | prelude.$pat -> 0"
  expect_has "sealed prelude: stdlib.linvec cannot reach \`prelude.$ctor\`" "" "$msg" \
    -- "$SEAL_TMP/app_std_linvec.spr"
}
seal_linvec_case DictBin Dict 'DictBin(1, "k", 1, dict_empty(), dict_empty())' "DictBin _ _ _ _ _"
seal_linvec_case Set Set "Set(dict_empty())" "Set _"
seal_linvec_case ListBuilder ListBuilder "ListBuilder(Nil)" "ListBuilder _"

seal_stdlib_module sealprobe 'export fn probe() -> Int =
  match Vec(vector_empty()) with
  | Vec raw -> vector_length(raw)'
seal_stdlib_app sealprobe
expect_has "sealed prelude: a stdlib module not on the exemption list is refused" "" \
  'the constructor `Vec` is private to the prelude: `Vec` is declared without `(..)`' \
  -- "$SEAL_TMP/app_std_sealprobe.spr"

# Named grants: `source.prelude_internal_users` lists (module, name) pairs, by module name, that
# may name an unexported prelude fn or let (docs/prelude-layering-v0.md §5). The stand-in
# `stdlib.math` replaces the real one; it holds the grants `min_int` and `double_is_nan`.
seal_stdlib_module math 'export fn probe() -> Int = min_int()'
seal_stdlib_app math
expect_clean "prelude grant: stdlib.math may name its granted \`min_int\`" \
  "prelude grant: stdlib.math was refused its granted \`min_int\`" \
  "$SEAL_TMP/app_std_math.spr"

seal_stdlib_module math 'export fn probe() -> Int = if double_is_nan(0.0) then 1 else 0'
expect_clean "prelude grant: stdlib.math may name its granted \`double_is_nan\`" \
  "prelude grant: stdlib.math was refused its granted \`double_is_nan\`" \
  "$SEAL_TMP/app_std_math.spr"

seal_stdlib_module math 'export fn probe() -> Int = prelude.min_int()'
expect_clean "prelude grant: the grant covers \`prelude.min_int\` too" \
  "prelude grant: stdlib.math was refused \`prelude.min_int\`" \
  "$SEAL_TMP/app_std_math.spr"

# A grant is per name: the same module still cannot reach any other internal.
seal_stdlib_module math 'export fn probe() -> Int =
  dict_size(dtree_bin(1, 1, dict_empty(), dict_empty()))'
expect_has "prelude grant: stdlib.math cannot name an ungranted internal" "" \
  '`dtree_bin` is private to the prelude' \
  -- "$SEAL_TMP/app_std_math.spr"

seal_stdlib_module math 'export fn probe() -> Int =
  dict_size(prelude.dtree_bin(1, 1, dict_empty(), dict_empty()))'
expect_has "prelude grant: stdlib.math cannot reach an ungranted internal as \`prelude.<name>\`" "" \
  '`dtree_bin` is private to the prelude' \
  -- "$SEAL_TMP/app_std_math.spr"

# A grant is per module: another stdlib module, an application and a package module are refused.
seal_stdlib_module sealprobe 'export fn probe() -> Int = min_int()'
seal_stdlib_app sealprobe
expect_has "prelude grant: a stdlib module with no grant is refused \`min_int\`" "" \
  '`min_int` is private to the prelude' \
  -- "$SEAL_TMP/app_std_sealprobe.spr"

printf 'module main\n\nfn main() -> Unit !{IO} = print(int_to_string(min_int()))\n' > "$SEAL_TMP/app_grant_main.spr"
expect_has "prelude grant: an application is refused \`min_int\`" "" \
  '`min_int` is private to the prelude' \
  -- "$SEAL_TMP/app_grant_main.spr"

seal_module grant_pkg 'export fn probe() -> Int = min_int()'
expect_has "prelude grant: a package module is refused \`min_int\`" "" \
  '`min_int` is private to the prelude' \
  -- --package-root "$SEAL_ROOT" "$SEAL_TMP/app_grant_pkg.spr"

# A granted module's own declaration of the name shadows the prelude's, and `prelude.<name>` still
# reaches the prelude's. `min_int` is a String here, so each use typechecks only if it resolved
# as intended.
seal_stdlib_module math 'fn min_int() -> String = "local"

export fn probe() -> Int = str_len(min_int())'
expect_clean "prelude grant: a granted module's own \`min_int\` shadows the prelude's" \
  "prelude grant: the prelude's \`min_int\` won over stdlib.math's own" \
  "$SEAL_TMP/app_std_math.spr"

seal_stdlib_module math 'fn min_int() -> String = "local"

export fn probe() -> Int = str_len(min_int()) + prelude.min_int()'
expect_clean "prelude grant: \`prelude.min_int\` still reaches the prelude's past a local one" \
  "prelude grant: \`prelude.min_int\` did not reach the prelude's" \
  "$SEAL_TMP/app_std_math.spr"

# Openness is read from the `(..)` on the declaration, not from the export list: the prelude has
# no importers, so a type it declares `(..)` is open whether or not it is `export`ed, and one
# declared without it is sealed whatever it exports. Two types are appended to the stand-in
# prelude. The second also shows the message names the TYPE, which is not the constructor's name.
printf '\ntype ProbeOpen (..) =\n  | ProbeOpenA Int\n\ntype ProbeShut =\n  | ProbeShutA Int\n' >> "$SEAL_STD/prelude.sprout"
printf 'module main\n\nfn main() -> Unit !{IO} =\n  print(int_to_string(match ProbeOpenA(1) with\n    | ProbeOpenA n -> n))\n' \
  > "$SEAL_TMP/app_probe_open.spr"
expect_clean "sealed prelude: an unexported prelude type declared \`(..)\` is open" \
  "sealed prelude: an unexported \`type T (..)\` in the prelude was sealed" \
  "$SEAL_TMP/app_probe_open.spr"
printf 'module main\n\nfn main() -> Unit !{IO} =\n  print(int_to_string(match ProbeShutA(1) with\n    | ProbeShutA n -> n))\n' \
  > "$SEAL_TMP/app_probe_shut.spr"
expect_has "sealed prelude: an unexported prelude type without \`(..)\` is sealed, and the message names the type" "" \
  'the constructor `ProbeShutA` is private to the prelude: `ProbeShut` is declared without `(..)`' \
  -- "$SEAL_TMP/app_probe_shut.spr"

STDLIB="$SEAL_REAL_STD"

[ "$fail" -eq 0 ] && echo "==> package-resolution gate: OK" || echo "==> package-resolution gate: FAILED"
exit $fail
