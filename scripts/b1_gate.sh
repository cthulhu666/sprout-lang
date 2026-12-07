#!/usr/bin/env bash
# B1-Double regression gate. Guards the four defects found in code review of the
# B1-Double change (PR #167) — behavior tests alone can't catch these because the
# numeric results are identical whether B1 fires or not.
#
#   ①/④a  real `Vector Double` kernels are inlined (vec_get_d present) — so a
#          silent regression of the optimization is caught.
#   ①      a user `type Double = <heap ADT>` (canonical `main.Double`) is NOT
#          inlined — stays a call — or IRVecGetD would load an unrooted heap
#          pointer (use-after-free under GC).
#   ②      an under-applied `vector_get_direct` on a `Vector Double` still
#          compiles (reaches partial-application, does not hard-Err).
#   ④b     an out-of-bounds `Vector Double` read hits the inline bounds guard and
#          aborts (non-zero exit + trap message).
#   stores a scalar `vector_mutset` lowers inline, directly and through a store
#          wrapper (`mutvec_set`, the `wsi` pass); any other value keeps the call.
#   rec    a `let` bound to a record literal and read only by `.field` allocates nothing
#          (the `rec_inline` pass, docs/record-sra-v0.md); any other use, or a linear
#          record, keeps the allocation; split fields keep declaration order and traps.
#   inline `vec3` builders inline where an allocation goes away (q_mul, q_rot, distance) and
#          stay calls where it does not (escape, projection, ineligible callee); arguments
#          keep their order and a trap in an inlined body still fires.
#   gaps   a callee body with `if` or `match` inlines when a field-only parameter gets a flat
#          argument; a callee that branches into record literals is split through its branches
#          where its result is read by field, and a record field of a split record splits again;
#          an escaping result is not split, and the first trap is the call's.
#
# Run: mise exec -- just b1-gate   (needs build/compile_driver_bin_stage1)
set -uo pipefail

# Honour the justfile's build_dir (the b1-gate recipe passes it) rather than hardcoding
# build/. Without this the gate cannot run under `just linux-run b1-gate`, which overrides
# build_dir so a Linux container never writes a Linux ELF into the host's build/ — it would
# have tried to exec the host's Mach-O binary instead.
STAGE1="${SPROUT_STAGE1:-build/compile_driver_bin_stage1}"
TESTS="tests/stdlib"          # runnable behaviour test (also scanned by `just test`)
FIX="tests/b1_fixtures"       # compile-only fixtures (NOT scanned by `just test`)
TMP="$(mktemp -d /tmp/sprout_b1gate_XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
fail=0

# The ④b case LINKS and RUNS a binary, so it needs the platform's link flags. These were
# hardcoded to macOS frameworks while this gate was unreachable from `gate` and CI (see
# BACKLOG, "gates that claim verification but nothing runs"); wiring it into CI without
# this would have failed to link on the Linux runner. Same conditional as
# tests/c_runtime/run.sh, and the same reason: Security/CoreFoundation exist only on Darwin.
if [[ "$(uname)" == "Darwin" ]]; then
  CLANG_EXTRA=(-framework Security -framework CoreFoundation)
else
  CLANG_EXTRA=()
fi

emit() { "$STAGE1" --emit-ir stdlib "$1" 2>/dev/null; }

# Extract one function's body from emitted IR.
#
# The two NEGATIVE assertions below must look at the FIXTURE's OWN function, not at the whole
# module. Since the prelude-extern split, `vector_get_direct` is owned by stdlib.mutable, so
# these fixtures must import it — and that module contains genuine `Vector Double` kernels
# (mutmatrix_row_dot and friends) whose inlined `vec_get_d` ops are CORRECT and have nothing
# to do with what these cases assert. A whole-module grep counts those and reports a UAF that
# is not there. Scoping to the fixture's own `define` is what the assertions always meant.
fn_body() { awk "/^define i64 @$1\(/,/^\}/"; }

# ①/④a — B1 fires on a genuine Vector Double.
if [ "$(emit "$TESTS/test_b1_double.spr" | grep -cF '$ep = getelementptr')" -gt 0 ]; then
  echo "  ok: B1 inlines real Vector Double"
else
  echo "  FAIL: B1 not firing on real Vector Double (silent optimization regression)"; fail=1
fi

# ① — shadowed heap `Double` must NOT be inlined (UAF guard).
if [ "$(emit "$FIX/fixture_b1_shadowed_double.spr" | fn_body 'main\.read_first' | grep -cEe 'vec_get_d|[$]ep = getelementptr')" -eq 0 ]; then
  echo "  ok: shadowed heap 'Double' stays a call"
else
  echo "  FAIL: B1 fired on a shadowed heap 'Double' — unrooted heap load (UAF)"; fail=1
fi

# ①' — a read of an ordinary non-Double PRIMITIVE (Vector Int) stays a call.
if [ "$(emit "$FIX/fixture_b1_nondouble.spr" | fn_body 'main\.read_first' | grep -cEe 'vec_get_d|[$]ep = getelementptr')" -eq 0 ]; then
  echo "  ok: non-Double primitive (Vector Int) stays a call"
else
  echo "  FAIL: B1 fired on a Vector Int — only Vector Double reads inline"; fail=1
fi

# ② — under-applied vector_get_direct on Vector Double compiles AND actually builds a
# closure. "Compiles" alone was the original assertion and is weaker than the property
# ② names: it would also pass if the call were silently fully applied or erased.
#
# NOTE, verified 2026-08-11 — do NOT "fix" this by asserting B1 does not fire. It DOES
# fire here, and correctly: the emitted IR contains
#     define i64 @__sprout_ir_lambda_N(i64 %p$env$, i64 %p$$ph_0)
# whose body bounds-checks (`icmp uge` → panic) and then does the inlined load indexed
# by %p$$ph_0 — the placeholder bound as the CLOSURE'S PARAMETER. That is the
# inline happening inside the closure body at call time, which is both safe (a
# `Vector Double` element is a scalar, so no unrooted heap pointer — the ① hazard does
# not apply) and desirable. What ② forbids is the arity hard-Err, not the inline.
if b1_partial_ir="$(emit "$FIX/fixture_b1_partial.spr" 2>/dev/null)" && [ -n "$b1_partial_ir" ]; then
  if grep -qEe '^define .*@__sprout_ir_lambda_[0-9]+\(.*%p[$][$]ph_0' <<<"$b1_partial_ir"; then
    echo "  ok: partial application compiles and builds a placeholder closure"
  else
    echo "  FAIL: under-applied vector_get_direct compiled but built NO placeholder closure"; fail=1
  fi
else
  echo "  FAIL: under-applied vector_get_direct on Vector Double no longer compiles"; fail=1
fi

# check_trap <fixture> <tag> <exact-text> <label> — the fixture builds, runs, exits non-zero
# and prints <exact-text> as a whole line.
check_trap() {
  local fixture="$1" tag="$2" text="$3" label="$4"
  if emit "$fixture" > "$TMP/$tag.ll" 2>/dev/null \
     && clang "$TMP/$tag.ll" runtime/*.c -O2 \
          "${CLANG_EXTRA[@]}" -o "$TMP/$tag" 2>/dev/null; then
    if "$TMP/$tag" > "$TMP/$tag.out" 2>&1; then
      echo "  FAIL: $label did NOT trap"; fail=1
    elif grep -qxF "$text" "$TMP/$tag.out"; then
      echo "  ok: $label traps with the runtime's text"
    else
      echo "  FAIL: $label trapped with the wrong text: $(head -3 "$TMP/$tag.out")"; fail=1
    fi
  else
    echo "  FAIL: could not build the $label fixture"; fail=1
  fi
}

# ④b — out-of-bounds Vector Double read traps at the inline guard.
check_trap "$FIX/fixture_b1_oob.spr" oob \
  'runtime error: vector_get_direct: index out of bounds' 'out-of-bounds read'

# Scalar stores — a direct `vector_mutset` whose VALUE is Int/Bool/Char/Double lowers inline (guard
# plus store, no call); a String value, or one typed `a`, keeps the call.
store_ir="$(emit "$FIX/fixture_b1_store_scalar.spr")"
for ty in int bool char double; do
  body="$(fn_body "main\\.store_$ty" <<<"$store_ir")"
  if [ -n "$body" ] && ! grep -qF '@vector_mutset' <<<"$body" && grep -qF 'vpanic_' <<<"$body"; then
    echo "  ok: $ty store lowers inline"
  else
    echo "  FAIL: $ty store still calls vector_mutset (or has no inline guard)"; fail=1
  fi
done
for fn in string generic; do
  body="$(fn_body "main\\.store_$fn" <<<"$store_ir")"
  if grep -qF '@vector_mutset' <<<"$body"; then
    echo "  ok: $fn store keeps the call"
  else
    echo "  FAIL: $fn store lost its vector_mutset call (barrier skipped on a heap value)"; fail=1
  fi
done

# Out-of-range Int store traps at the inline guard.
check_trap "$FIX/fixture_b1_oob_store.spr" oobs \
  'runtime error: vector_mutset: index out of bounds' 'out-of-bounds store'

# Wrapper stores — a call to a store wrapper (`mutvec_set`, or a user wrapper of the same shape)
# whose stored value is a scalar expands to the inline store: no call to the wrapper, none to
# `vector_mutset`, and the guard is present. Every other shape keeps its wrapper call.
# `has_call <sym>` reads a function body on stdin.
has_call() { grep -qF "@$1("; }

wrap_ir="$(emit "$FIX/fixture_b1_wrapper_store.spr")"
for fn in set_int set_bool set_char set_double put_int put_next_atomic put_inc_atomic set_effectful; do
  body="$(fn_body "main\\.$fn" <<<"$wrap_ir")"
  if [ -n "$body" ] && grep -qF 'vpanic_' <<<"$body" \
     && ! has_call vector_mutset <<<"$body" \
     && ! has_call stdlib.mutable.mutvec_set <<<"$body" \
     && ! has_call main.put <<<"$body"; then
    echo "  ok: $fn wrapper store expands inline"
  else
    echo "  FAIL: $fn still calls its store wrapper (or has no inline guard)"; fail=1
  fi
done
for entry in set_string:stdlib.mutable.mutvec_set set_generic:stdlib.mutable.mutvec_set \
             put_twice_int:main.put_twice put_cell_int:main.put_cell put_next_call:main.put_next; do
  fn="${entry%%:*}"; sym="${entry#*:}"
  if fn_body "main\\.$fn" <<<"$wrap_ir" | has_call "$sym"; then
    echo "  ok: $fn keeps the call to $sym"
  else
    echo "  FAIL: $fn lost its call to $sym (a store that must stay a call was expanded)"; fail=1
  fi
done
# A parameter named `mutvec_set` is the caller's own function: the call goes through the closure.
body="$(fn_body 'main\.set_shadowed' <<<"$wrap_ir")"
if [ -n "$body" ] && grep -qF 'sprout_closure_arity_check' <<<"$body" \
   && ! grep -qF 'vpanic_' <<<"$body" && ! has_call vector_mutset <<<"$body" \
   && ! has_call stdlib.mutable.mutvec_set <<<"$body"; then
  echo "  ok: a parameter named like the wrapper is not expanded"
else
  echo "  FAIL: a parameter named mutvec_set was treated as the stdlib wrapper"; fail=1
fi
# SPROUT_OPT_OFF=wsi keeps the wrapper call.
off_ir="$(env SPROUT_OPT_OFF=wsi "$STAGE1" --emit-ir stdlib "$FIX/fixture_b1_wrapper_store.spr" 2>/dev/null)"
if fn_body 'main\.set_int' <<<"$off_ir" | has_call stdlib.mutable.mutvec_set; then
  echo "  ok: SPROUT_OPT_OFF=wsi keeps the wrapper call"
else
  echo "  FAIL: SPROUT_OPT_OFF=wsi did not disable the pass"; fail=1
fi

# Out-of-range Int store through the wrapper traps with the runtime's text.
check_trap "$FIX/fixture_b1_oob_wrapper_store.spr" oobw \
  'runtime error: vector_mutset: index out of bounds' 'out-of-bounds wrapper store'
# The trap text alone cannot tell the inline guard from the C runtime, which print the same.
body="$(fn_body '__sprout_user_main' <<<"$(emit "$FIX/fixture_b1_oob_wrapper_store.spr")")"
if [ -n "$body" ] && grep -qF 'vpanic_' <<<"$body" && ! has_call stdlib.mutable.mutvec_set <<<"$body"; then
  echo "  ok: the out-of-bounds wrapper store is expanded to the inline guard"
else
  echo "  FAIL: the out-of-bounds wrapper store still calls mutvec_set (or has no inline guard)"; fail=1
fi

# Record let splitting (the `rec_inline` pass) — a `let` bound to a record literal and read only by
# `.field` allocates no record; a bare use, a mixed use and a linear record keep the allocation.
# `has_alloc` reads a function body on stdin.
has_alloc() { grep -qF '@sprout_alloc_obj('; }

rec_ir="$(emit "$FIX/fixture_rec_split.spr")"
for fn in split_fields split_twice split_lambda split_shadowed_arm; do
  body="$(fn_body "main\\.$fn" <<<"$rec_ir")"
  if [ -n "$body" ] && ! has_alloc <<<"$body"; then
    echo "  ok: $fn record let is split, no allocation"
  else
    echo "  FAIL: $fn still allocates its record (or has no body)"; fail=1
  fi
done
for fn in keep_in_list keep_passed keep_mixed keep_linear; do
  body="$(fn_body "main\\.$fn" <<<"$rec_ir")"
  if [ -n "$body" ] && has_alloc <<<"$body"; then
    echo "  ok: $fn keeps its record allocation"
  else
    echo "  FAIL: $fn lost its record allocation (a record that must stay boxed was split)"; fail=1
  fi
done
# SPROUT_OPT_OFF=rec_inline keeps the allocation.
off_ir="$(env SPROUT_OPT_OFF=rec_inline "$STAGE1" --emit-ir stdlib "$FIX/fixture_rec_split.spr" 2>/dev/null)"
if fn_body 'main\.split_fields' <<<"$off_ir" | has_alloc; then
  echo "  ok: SPROUT_OPT_OFF=rec_inline keeps the allocation"
else
  echo "  FAIL: SPROUT_OPT_OFF=rec_inline did not disable the pass"; fail=1
fi

# Split fields evaluate in declaration order, and a field nothing reads is still evaluated.
check_trap "$FIX/fixture_rec_split_order.spr" recorder \
  'runtime error: a first' 'out-of-order record literal'
check_trap "$FIX/fixture_rec_split_unused.spr" recunused \
  'runtime error: unused field' 'record literal with an unread field'

# Record builder inlining (the `rec_inline` pass, stage 2) — `vec3` builders inline where a record
# allocation goes away: q_mul keeps its Vec3 and Quat, q_rot its Vec3, and the rest build none.
# `count_alloc [width]` reads a function body on stdin: its `sprout_alloc_obj` calls, all or of one width.
count_alloc() {
  if [ -n "${1:-}" ]; then grep -cE "@sprout_alloc_obj\(i64 [0-9]+, i64 $1\)"; else grep -cF '@sprout_alloc_obj('; fi
}
vec3_ops='stdlib[.]linalg[.]vec3[.](add|scale|cross)\('

inl_ir="$(emit "$FIX/fixture_rec_inline.spr")"
body="$(fn_body 'main\.q_mul' <<<"$inl_ir")"
if [ -n "$body" ] && [ "$(count_alloc <<<"$body")" -eq 2 ] && [ "$(count_alloc 3 <<<"$body")" -eq 1 ] \
   && ! grep -qE "$vec3_ops" <<<"$body" && has_call stdlib.linalg.vec3.dot <<<"$body"; then
  echo "  ok: q_mul allocates one Vec3 and one Quat, keeps the dot call"
else
  echo "  FAIL: q_mul does not build exactly one Vec3 and one Quat without add/scale/cross calls"; fail=1
fi
body="$(fn_body 'main\.q_rot' <<<"$inl_ir")"
if [ -n "$body" ] && [ "$(count_alloc <<<"$body")" -eq 1 ] && [ "$(count_alloc 3 <<<"$body")" -eq 1 ] \
   && ! grep -qE "$vec3_ops" <<<"$body"; then
  echo "  ok: q_rot allocates only the Vec3 it returns"
else
  echo "  FAIL: q_rot does not build exactly one Vec3 without add/scale/cross calls"; fail=1
fi
body="$(fn_body 'main\.use_ro' <<<"$inl_ir")"
if [ -n "$body" ] && [ "$(count_alloc <<<"$body")" -eq 0 ] && ! has_call main.ro <<<"$body"; then
  echo "  ok: a record literal at a field-only parameter is split, no allocation or call"
else
  echo "  FAIL: use_ro still builds the literal or calls main.ro (or has no body)"; fail=1
fi
for fn in main.dist_len stdlib.linalg.vec3.distance; do
  body="$(fn_body "${fn//./\\.}" <<<"$inl_ir")"
  if [ -n "$body" ] && [ "$(count_alloc <<<"$body")" -eq 0 ] && ! has_call stdlib.linalg.vec3.sub <<<"$body"; then
    echo "  ok: $fn builds no record and does not call sub"
  else
    echo "  FAIL: $fn still builds a record or calls sub (or has no body)"; fail=1
  fi
done
for entry in keep_escape:stdlib.linalg.vec3.add keep_proj:stdlib.linalg.vec3.add keep_cpr:stdlib.linalg.vec3.add \
             keep_cpr:main.g_worker neg_recursive:main.rb neg_unannotated:main.gen_b neg_effect:main.eff_b \
             neg_over_k:main.big_b neg_if_tail:main.if_b neg_linear:main.lin_b; do
  fn="${entry%%:*}"; sym="${entry#*:}"
  if fn_body "main\\.$fn" <<<"$inl_ir" | has_call "$sym"; then
    echo "  ok: $fn keeps the call to $sym"
  else
    echo "  FAIL: $fn lost its call to $sym (an ineligible or escaping builder was inlined)"; fail=1
  fi
done
# An `if`-tailed callee read by field is split through its branches: no call, no allocation.
body="$(fn_body 'main\.pos_if_tail' <<<"$inl_ir")"
if [ -n "$body" ] && [ "$(count_alloc <<<"$body")" -eq 0 ] && ! has_call main.if_b <<<"$body"; then
  echo "  ok: pos_if_tail splits the if builder, no allocation or call"
else
  echo "  FAIL: pos_if_tail still builds a Vec3 or calls main.if_b (or has no body)"; fail=1
fi
# A constrained callee may be specialised to `con_b$spec_Double`; either spelling is a call.
if fn_body 'main\.neg_constrained' <<<"$inl_ir" | grep -qE '@main[.]con_b[($]'; then
  echo "  ok: neg_constrained keeps the call to main.con_b"
else
  echo "  FAIL: neg_constrained lost its call to main.con_b (a constrained builder was inlined)"; fail=1
fi
# A partial application is a closure over the call, never an inlined body.
if awk '/^define i64 @__sprout_ir_lambda_[0-9]+\(.*ph_0/,/^\}/' <<<"$inl_ir" | has_call stdlib.linalg.vec3.add; then
  echo "  ok: a partial application of vec3.add keeps the call"
else
  echo "  FAIL: a partial application of vec3.add was inlined"; fail=1
fi
off_ir="$(env SPROUT_OPT_OFF=rec_inline "$STAGE1" --emit-ir stdlib "$FIX/fixture_rec_inline.spr" 2>/dev/null)"
if fn_body 'main\.q_mul' <<<"$off_ir" | has_call stdlib.linalg.vec3.add; then
  echo "  ok: SPROUT_OPT_OFF=rec_inline keeps the vec3 calls"
else
  echo "  FAIL: SPROUT_OPT_OFF=rec_inline did not disable the inliner"; fail=1
fi

# An empty effect row is pure: a `!{}` builder inlines.
body="$(fn_body 'main\.pos_empty_effect' <<<"$inl_ir")"
if [ -n "$body" ] && [ "$(count_alloc <<<"$body")" -eq 0 ] && ! has_call main.pure_b <<<"$body"; then
  echo "  ok: a !{} builder inlines, no allocation"
else
  echo "  FAIL: a !{} builder was not inlined (or has no body)"; fail=1
fi

# Growth is bounded per declaration (docs/record-sra-v0.md §4.5): `run` calls an h6 that calls h5
# three times, down to h0, which would be 729 copies of h0's multiply without a bound (the
# limit refuses h4 and up; the `burn` check below is the one only the budget can explain).
blow_ir="$(emit "$FIX/fixture_rec_inline_blow.spr")"
body="$(fn_body 'main\.run' <<<"$blow_ir")"
muls="$(grep -c 'fmul' <<<"$body")"
if [ -n "$body" ] && [ "$muls" -lt 100 ]; then
  echo "  ok: run stays small under nested inlining ($muls fmul)"
else
  echo "  FAIL: run grew to $muls fmul under nested inlining (or has no body)"; fail=1
fi
# The budget alone stops `burn`: each `bl` is 143 nodes, under `inline_limit`, and three fit in
# `inline_budget` (512), so exactly two of the five calls stay.
body="$(fn_body 'main\.burn' <<<"$blow_ir")"
left="$(grep -cF '@main.bl(' <<<"$body")"
if [ -n "$body" ] && [ "$left" -eq 2 ]; then
  echo "  ok: the budget leaves $left of 5 bl calls in burn"
else
  echo "  FAIL: burn has $left bl calls left, want 2 (budget not charged or too small; or no body)"; fail=1
fi

# A do step that rebinds `t` hides it only from the steps after it: `length(t)` before the rebind
# still sees the split `t`.
do_ir="$(emit "$FIX/fixture_rec_inline_do.spr")"
body="$(fn_body 'main\.waste' <<<"$do_ir")"
if [ -n "$body" ] && [ "$(count_alloc 3 <<<"$body")" -eq 0 ] && ! has_call stdlib.linalg.vec3.length <<<"$body"; then
  echo "  ok: a do step's rebinder does not hide the split from earlier steps"
else
  echo "  FAIL: waste still builds its Vec3 or calls length (or has no body)"; fail=1
fi

# Argument order and traps survive inlining.
check_trap "$FIX/fixture_rec_inline_order.spr" recinorder \
  'runtime error: arg a' 'inlined call with trapping arguments'
check_trap "$FIX/fixture_rec_inline_body.spr" recinbody \
  'runtime error: division by zero' 'trap inside an inlined body'


# Callee bodies with `if` and `match`, result-side splitting through branches, and the re-split of
# a record field (docs/record-sra-v0.md §9). Each pair is a function and a call that must be gone
# from its body.
gap_ir="$(emit "$FIX/fixture_rec_inline_gaps.spr")"
vec3_all='stdlib.linalg.vec3'
for entry in blend:main.unit_of blend:main.sum_turns blend:$vec3_all.add blend:$vec3_all.scale \
             blend:$vec3_all.length_squared norm_sum:main.v_norm norm_sum:$vec3_all.add \
             norm_read:main.v_norm norm_read:$vec3_all.add norm_read:$vec3_all.scale \
             norm_read:$vec3_all.length use_weighed:main.weighed use_weighed:$vec3_all.scale \
             use_pick:main.pick_rot use_pick:$vec3_all.scale unit_read:main.unit_of \
             unit_read:main.sum_turns unit_read:$vec3_all.add unit_read:$vec3_all.scale \
             unit_read:$vec3_all.length_squared; do
  fn="${entry%%:*}"; sym="${entry#*:}"
  body="$(fn_body "main\\.$fn" <<<"$gap_ir")"
  if [ -n "$body" ] && ! has_call "$sym" <<<"$body"; then
    echo "  ok: $fn no longer calls $sym"
  else
    echo "  FAIL: $fn still calls $sym (or has no body)"; fail=1
  fi
done
# No record is built where the result is read by field: no Quat (width 2), no Vec3 (width 3).
for fn in norm_read use_weighed use_pick unit_read; do
  body="$(fn_body "main\\.$fn" <<<"$gap_ir")"
  if [ -n "$body" ] && [ "$(count_alloc <<<"$body")" -eq 0 ]; then
    echo "  ok: $fn builds no record"
  else
    echo "  FAIL: $fn still builds a record (or has no body)"; fail=1
  fi
done
# `norm_sum` and `blend` build what they return: one Vec3; one Vec3 and one Quat inside a Just.
body="$(fn_body 'main\.norm_sum' <<<"$gap_ir")"
if [ -n "$body" ] && [ "$(count_alloc <<<"$body")" -eq 1 ] && [ "$(count_alloc 3 <<<"$body")" -eq 1 ]; then
  echo "  ok: norm_sum allocates only the Vec3 it returns"
else
  echo "  FAIL: norm_sum does not build exactly one Vec3 (or has no body)"; fail=1
fi
body="$(fn_body 'main\.blend' <<<"$gap_ir")"
if [ -n "$body" ] && [ "$(count_alloc 3 <<<"$body")" -eq 1 ] && [ "$(count_alloc 2 <<<"$body")" -eq 1 ]; then
  echo "  ok: blend builds one Vec3 and one Quat, not the sum_turns tree"
else
  echo "  FAIL: blend does not build exactly one Vec3 and one Quat (or has no body)"; fail=1
fi
# A result that escapes is not split: the call stays. A branch with a call the copy cannot
# duplicate (a constructor) is not split either: the literal stays.
for entry in esc:main.weighed esc_list:main.weighed; do
  fn="${entry%%:*}"; sym="${entry#*:}"
  if fn_body "main\\.$fn" <<<"$gap_ir" | has_call "$sym"; then
    echo "  ok: $fn keeps the call to $sym"
  else
    echo "  FAIL: $fn lost its call to $sym (an escaping branch builder was inlined)"; fail=1
  fi
done
body="$(fn_body 'main\.neg_copy' <<<"$gap_ir")"
if [ -n "$body" ] && [ "$(count_alloc 2 <<<"$body")" -ge 1 ]; then
  echo "  ok: neg_copy keeps its Quat literal"
else
  echo "  FAIL: neg_copy lost its Quat literal (a branch with a constructor call was copied)"; fail=1
fi
off_ir="$(env SPROUT_OPT_OFF=rec_inline "$STAGE1" --emit-ir stdlib "$FIX/fixture_rec_inline_gaps.spr" 2>/dev/null)"
if fn_body 'main\.use_weighed' <<<"$off_ir" | has_call main.weighed; then
  echo "  ok: SPROUT_OPT_OFF=rec_inline keeps the weighed call"
else
  echo "  FAIL: SPROUT_OPT_OFF=rec_inline did not disable the pass on use_weighed"; fail=1
fi

# A split branch builder evaluates the scrutinee once and first, then, per field in declaration
# order, the chosen arm's own lets and that field: the first trap is the call's.
check_trap "$FIX/fixture_rec_inline_branch_scrut.spr" recbscrut \
  'runtime error: scrut' 'branch builder whose scrutinee, arm let and field all trap'
check_trap "$FIX/fixture_rec_inline_branch_prefix.spr" recbprefix \
  'runtime error: prefix' 'branch builder whose arm let and fields trap'
check_trap "$FIX/fixture_rec_inline_branch_fields.spr" recbfields \
  'runtime error: x' 'branch builder whose fields trap out of source order'

if [ "$fail" -eq 0 ]; then echo "b1-gate: PASS"; else echo "b1-gate: FAIL"; fi
exit "$fail"
