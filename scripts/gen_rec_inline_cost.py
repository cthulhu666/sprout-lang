#!/usr/bin/env python3
"""Source of a block of N record lets for scripts/rec_inline_cost_gate.sh.

usage: gen_rec_inline_cost.py <do|let|special> <n>

Every let binds a literal of `P` and its variable is only read by field, so every let splits and
`rec_inline` does all it does to a record let N times.

  do    a `do` block: a record let, then a step that reads it. The reads are near the let.
  let   one `let..in` chain, then a sum of every field read at the end: every variable is read
        at the bottom of the block, beyond all the lets after it.
  special
        for tests/cost/rec_inline_unbundled.sprout, a program nobody bundled (no prelude, no `print`):
        a `let..in` chain like `let` with two record lets named like a callee, `scale` at the top and
        `sum_p` at the bottom. The bundler renames a local that has the name of a prelude value or an
        extern, and a program's own functions are dotted, so only an unbundled program has such a
        binder. Both are callees (`main` calls them, and the probe counts the calls that are left).
        Every let but those two splits as in `let`, so the cost per let is `let`'s.
"""
import sys

if len(sys.argv) != 3 or sys.argv[1] not in ("do", "let", "special"):
    sys.exit(__doc__)
shape, n = sys.argv[1], int(sys.argv[2])

print("type P = (x: Int, y: Int)\n")
if shape == "special":
    print("fn scale(p: P) -> Int = p.x * 2")
    print("fn sum_p(p: P) -> Int = p.x + p.y + scale(p)\n")
    print("fn f() -> Int =")
    print("  let scale = P(x = 0, y = 1) in")
    for i in range(n):
        x = "scale.x + scale.y" if i == 0 else str(i)
        print(f"  let v_{i} = P(x = {x}, y = {i + 1}) in")
    print("  let sum_p = P(x = 3, y = 4) in")
    print("  " + " + ".join(["sum_p.x + sum_p.y"] + [f"v_{i}.x + v_{i}.y" for i in range(n)]))
    print("\nfn main() -> Int !{IO} = f() + sum_p(P(x = 1, y = 2)) + scale(P(x = 3, y = 4))")
elif shape == "do":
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
