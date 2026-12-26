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

# <off.defs> <on.defs> <on.ll> -> prints each added define the rules reject, one per line.
#   - a name with `$spec_`: allowed when its base (text before `$spec_`) is a pass-off define.
#     Decided by this arm only, so it runs first: a clone of a lifted function is checked too.
#   - `__sprout_ir_*` (lambdas, eta and op wrappers, handler branches, unresolved-dict thunks): allowed;
#     ast_to_ir names all of them from one counter, so a wrapper the pass removes renumbers the rest.
#     It runs before the worker arm: a branch for an operation named `…worker` ends in `_worker`.
#   - `X_worker` (CPR follows tail calls, so a clone's worker gives the plain fn X one): allowed
#     when X is in both the off and the on IR, and `X_worker` is called from a `$spec_` define
#     or from an `_worker` already allowed (fixpoint, so chains work).
#   - `X_argw` (argument CPR sends a plain fn's call of a consumer to its argw when an argument
#     arrives as a clone's worker's two words): allowed when X is in both the off and the on IR
#     and some caller of `X_argw` is a copy (`$spec_`, `$fn_`, `$lam<k>`), an accepted worker or
#     argw, or also calls a copy's `_worker`. Same fixpoint. `X_argw_worker` ends in `_worker`, so
#     the worker arm decides it (X_argw must then be an off define); copy names and `__sprout_ir_*`
#     are decided by their own arms and skipped here.
spec_added_rejects() {
  local off="$1" on="$2" ll="$3" w n c changed
  w="$(mktemp -d "${TMPDIR:-/tmp}/sprout_speccorpus_rule_XXXXXX")"
  comm -13 "$off" "$on" > "$w/added"
  call_pairs "$ll" | LC_ALL=C sort -u > "$w/pairs"
  : > "$w/ok"
  changed=1
  while [ "$changed" -eq 1 ]; do
    changed=0
    while IFS= read -r n; do
      case "$n" in
        *'$spec_'*) continue ;;
        *_worker) ;;
        *) continue ;;
      esac
      grep -qxF -- "$n" "$w/ok" && continue
      grep -qxF -- "${n%_worker}" "$off" || continue
      grep -qxF -- "${n%_worker}" "$on" || continue
      while IFS= read -r c; do
        case "$c" in
          *'$spec_'*) : ;;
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
      *'$spec_'*) grep -qxF -- "${n%%\$spec_*}" "$off" && continue ;;
      __sprout_ir_*) continue ;;
      *_worker) grep -qxF -- "$n" "$w/ok" && continue ;;
      *_argw) grep -qxF -- "$n" "$w/ok" && continue ;;
    esac
    printf '%s\n' "$n"
  done < "$w/added"
  rm -rf "$w"
}
