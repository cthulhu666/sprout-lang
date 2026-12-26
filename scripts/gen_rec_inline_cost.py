#!/usr/bin/env python3
"""Source of a block of N record lets for scripts/rec_inline_cost_gate.sh.

usage: gen_rec_inline_cost.py <do|let> <n>

Every let binds a literal of `P` and its variable is only read by field, so every let splits and
`rec_inline` does all it does to a record let N times.

  do    a `do` block: a record let, then a step that reads it. The reads are near the let.
  let   one `let..in` chain, then a sum of every field read at the end: every variable is read
        at the bottom of the block, beyond all the lets after it.
"""
import sys

if len(sys.argv) != 3 or sys.argv[1] not in ("do", "let"):
    sys.exit(__doc__)
shape, n = sys.argv[1], int(sys.argv[2])

print("type P = (x: Int, y: Int)\n")
if shape == "do":
    print("fn main() -> Unit !{IO} =\n  do")
    for i in range(n):
        print(f"    let v_{i} = P(x = {i}, y = {i + 1})")
        print(f"    print(int_to_string(v_{i}.x + v_{i}.y))")
    print("    ()")
else:
    print("fn f() -> Int =")
    for i in range(n):
        print(f"  let v_{i} = P(x = {i}, y = {i + 1}) in")
    print("  " + " + ".join(f"v_{i}.x + v_{i}.y" for i in range(n)))
    print("\nfn main() -> Unit !{IO} = print(int_to_string(f()))")
