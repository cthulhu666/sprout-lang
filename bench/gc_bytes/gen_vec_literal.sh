#!/usr/bin/env bash
# Writes the 1,600-element `Vec Int` literal program to stdout: the compiler's own peak RSS on it
# is the row in docs/gc-byte-trigger-v0.md §1. run.sh calls this; nothing is committed.
set -euo pipefail
printf 'module main\n\nfn big() -> Vec Int = ['
seq 0 1599 | paste -sd, - | sed 's/,/, /g' | tr -d '\n'
printf ']\n\nfn main() -> Unit !{IO} = print(to_string(vec_length(big())))\n'
