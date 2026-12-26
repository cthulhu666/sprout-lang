#!/usr/bin/env bash
# Rules of spec_corpus_check.sh check B, sourced by it and by test_spec_corpus_rule.sh.
# Functions only. bash 3.2 safe: no associative arrays, no mapfile.

defs() { # <ll> -> sorted defined function names
  grep '^define ' "$1" | sed -n 's/^[^@]*@\([^(]*\)(.*/\1/p' | sed 's/^"\(.*\)"$/\1/' | LC_ALL=C sort -u
}

# <ll> -> "caller<TAB>callee" per call: which define body each `call ... @name(` sits in.
call_pairs() {
  awk '
    /^define / {
      cur = ""
      if (match($0, /@("[^"]*"|[-A-Za-z$._0-9]+)\(/)) {
        cur = substr($0, RSTART + 1, RLENGTH - 2); gsub(/"/, "", cur)
      }
      next
    }
    /^}/ { cur = ""; next }
    cur != "" && /call / {
      s = $0
      while (match(s, /@("[^"]*"|[-A-Za-z$._0-9]+)\(/)) {
        callee = substr(s, RSTART + 1, RLENGTH - 2); gsub(/"/, "", callee)
        print cur "\t" callee
        s = substr(s, RSTART + RLENGTH)
      }
    }' "$1"
}

# <base> <off.defs> <on.defs> -> 0 when <base>, the text before a `$fn_` or `$lam`, is an off define
# (the entry point's `$entry.main` is emitted as `__sprout_user_main[_int]`), or a `$spec_` clone
# that is an on define of an off define.
copy_base_ok() {
  local base="$1" off="$2" on="$3"
  grep -qxF -- "$base" "$off" && return 0
  case "$base" in
    '$entry.main') grep -qxF -e __sprout_user_main -e __sprout_user_main_int "$off" ;;
    *'$spec_'*) grep -qxF -- "$base" "$on" && grep -qxF -- "${base%%\$spec_*}" "$off" ;;
    *) return 1 ;;
  esac
}

# <off.defs> <on.defs> <on.ll> -> prints each added define the rules reject, one per line.
#   - a name with `$fn_` (fnspec's copy of a function): allowed when its base (text before `$fn_`)
#     passes `copy_base_ok`. Decided by this arm only, and before the `$spec_` arm: a `$spec_`
#     base is judged here, not accepted because the generic function is an off define. A scalar
#     copy of such a copy (`<g>$fn_<keys>$<scalars>`) is judged as `<g>$<scalars>`.
#   - a name with `$lam<k>` (fnspec's lifted lambda): the same on the text before `$lam`. A
#     `<x>$lam<k>_worker` is allowed when `<x>$lam<k>` is an on define the rule allows.
#   - a name with `$spec_`: allowed when its base (text before `$spec_`) is a pass-off define.
#     Decided by this arm only, so it runs next: a clone of a lifted function is checked too.
#   - `__sprout_ir_*` (lambdas, eta and op wrappers, handler branches, unresolved-dict thunks): allowed;
#     ast_to_ir names all of them from one counter, so a wrapper the pass removes renumbers the rest.
#     It runs before the worker arm: a branch for an operation named `…worker` ends in `_worker`.
#   - `X_worker` (CPR follows tail calls, so a clone's worker gives the plain fn X one): allowed
#     when X is in both the off and the on IR, and `X_worker` is called from a `$spec_`, `$fn_` or
#     `$lam<k>` define or from an `_worker` already allowed (fixpoint, so chains work).
#   - `X_argw` (argument CPR sends a plain fn's call of a consumer to its argw when an argument
#     arrives as a clone's worker's two words): allowed when X is in both the off and the on IR
#     and some caller of `X_argw` is a copy (`$spec_`, `$fn_`, `$lam<k>`), an accepted worker or
#     argw, or also calls a copy's `_worker`. Same fixpoint. `X_argw_worker` ends in `_worker`, so
#     the worker arm decides it (X_argw must then be an off define); copy names and `__sprout_ir_*`
#     are decided by their own arms and skipped here.
spec_added_rejects() {
  local off="$1" on="$2" ll="$3" w n c changed rest
  w="$(mktemp -d "${TMPDIR:-/tmp}/sprout_speccorpus_rule_XXXXXX")"
  comm -13 "$off" "$on" > "$w/added"
  call_pairs "$ll" | LC_ALL=C sort -u > "$w/pairs"
  : > "$w/ok"
  changed=1
  while [ "$changed" -eq 1 ]; do
    changed=0
    while IFS= read -r n; do
      case "$n" in
        *'$spec_'*|*'$fn_'*|*'$lam'[0-9]*) continue ;;
        *_worker) ;;
        *) continue ;;
      esac
      grep -qxF -- "$n" "$w/ok" && continue
      grep -qxF -- "${n%_worker}" "$off" || continue
      grep -qxF -- "${n%_worker}" "$on" || continue
      while IFS= read -r c; do
        case "$c" in
          *'$spec_'*|*'$fn_'*|*'$lam'[0-9]*) : ;;
          *) grep -qxF -- "$c" "$w/ok" || continue ;;
        esac
        printf '%s\n' "$n" >> "$w/ok"; changed=1; break
      done < <(awk -F'\t' -v n="$n" '$2 == n { print $1 }' "$w/pairs")
    done < "$w/added"
    while IFS= read -r n; do
      case "$n" in
        *'$spec_'* | *'$fn_'* | *'$lam'[0-9]* | __sprout_ir_*) continue ;;
        *_argw) ;;
        *) continue ;;
      esac
      grep -qxF -- "$n" "$w/ok" && continue
      grep -qxF -- "${n%_argw}" "$off" || continue
      grep -qxF -- "${n%_argw}" "$on" || continue
      while IFS= read -r c; do
        case "$c" in
          *'$spec_'* | *'$fn_'* | *'$lam'[0-9]*) : ;;
          *)
            if ! grep -qxF -- "$c" "$w/ok" &&
              ! awk -F'\t' -v c="$c" '$1 == c && ($2 ~ /\$spec_.*_worker$/ || $2 ~ /\$fn_.*_worker$/ || $2 ~ /\$lam[0-9].*_worker$/) { f = 1 } END { exit !f }' "$w/pairs"; then
              continue
            fi ;;
        esac
        printf '%s\n' "$n" >> "$w/ok"; changed=1; break
      done < <(awk -F'\t' -v n="$n" '$2 == n { print $1 }' "$w/pairs")
    done < "$w/added"
  done
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    case "$n" in
      *'$fn_'*)
        copy_base_ok "${n%%\$fn_*}" "$off" "$on" && continue
        # A scalar copy of a copy, `<g>$fn_<keys>$<scalars>`, stands for the pass-off `<g>$<scalars>`.
        rest="${n#*\$fn_}"
        case "$rest" in
          *'$'*) copy_base_ok "${n%%\$fn_*}\$${rest#*\$}" "$off" "$on" && continue ;;
        esac ;;
      *'$lam'[0-9]*_worker)
        grep -qxF -- "${n%_worker}" "$on" && copy_base_ok "${n%%\$lam*}" "$off" "$on" && continue ;;
      *'$lam'[0-9]*) copy_base_ok "${n%%\$lam*}" "$off" "$on" && continue ;;
      *'$spec_'*) grep -qxF -- "${n%%\$spec_*}" "$off" && continue ;;
      __sprout_ir_*) continue ;;
      *_worker) grep -qxF -- "$n" "$w/ok" && continue ;;
      *_argw) grep -qxF -- "$n" "$w/ok" && continue ;;
    esac
    printf '%s\n' "$n"
  done < "$w/added"
  rm -rf "$w"
}
