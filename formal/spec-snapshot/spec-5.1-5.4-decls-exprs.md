### 5.1 Function declaration

```sprout
fn add(x: Int, y: Int) -> Int =
  x + y
```

Parameter and return annotations are optional for ordinary functions in v0 when
the typechecker can infer them.

Multiple parameters in a declaration are surface syntax for a function whose
type is written with nested arrows. For example, `fn add(x: Int, y: Int) ->
Int` has type `Int -> Int -> Int`.

**A parameter list names each parameter at most once.** `fn f(a: Int, a: Int)` is a
compile error: "parameter `a` of `f` is declared more than once; rename one, or use `_`
for the one you do not read". `_` names nothing and may repeat, as in `fn first(a: Int,
_: Int, _: Int)`. The rule covers a `fn`, an `extern fn`, a class method signature, an
instance method and a lambda (§5.3). An error on a declaration names the function, and a
class method or instance method reports at its class or instance; on a lambda, which has
no name, a name in two slots reads "parameter `a` is declared more than once" and reports at the
lambda. A name repeated inside one pattern slot is the pattern's own error (§5.5), at the repeat.

A declaration that writes a return type and no effect annotation is pure. A declaration that
writes no return type has its effect row inferred from its body (§7 rule 8). An instance
method's omitted row is pure, and an `extern fn` writes its row. In v0, the only built-in
effect label is `IO`.

**A name may be declared at most once at a module's top level.** A second `fn`
with the same name is rejected at that second declaration:

```
`twice` is defined more than once in this module
```

The rule is keyed on the **name alone, not on (name, arity)**: Sprout has no
overloading, so `fn scale(x: Int)` and `fn scale(x: Int, y: Int)` in one
module are two definitions of one name, not two overloads. Imported definitions
do not participate — every module's definitions carry their module prefix, so a
local `map` and the prelude's `map` are distinct names and coexist.

This is a well-formedness rule about the module, so it is reported at the
duplicate declaration. Before it existed, a duplicate lowered to two `define`
blocks for one symbol, which the front end accepted and only the LLVM verifier
rejected — and where the arities differed, the second declaration shadowed the
first, so a *caller* was blamed with an arity error for a defect in the module.

Constructors count. A sum constructor, a `wrap`'s constructor and a record's
constructor (named after its type, §5.6.4) share the one namespace, so a name
declared by two of them, or twice by one, is rejected at the second declaration:

```
`Circle` is defined more than once in this module: a constructor of `Shape` and a record constructor
```

A top-level `fn` or `let` named like a constructor of the same module is the same
clash and is rejected the same way (`Sq` is defined more than once in this module:
a constructor of `Shape` and a function).

Rename one side. A sum *type's* own name is not a constructor, so it may match one
(§5.6).

Functions may also end with a local `where` block:

```sprout
fn score(n: Int) -> Int =
  x + y
where
  x = n + 1
  y = x * 2
```

Local `where` bindings in v0 follow these rules:

- They are allowed only on `fn` declarations.
- They are value bindings only; local type annotations are not part of v0.
- Binding patterns may be either a single name or a tuple pattern built from names, `_`, and nested tuples.
  A name appears at most once in a pattern (§5.5): `where (a, a) = e` is an error.
- Multiple bindings are allowed and are evaluated in source order, one per line
  (§2.1): `where a = 1 b = 2` is a parse error.
- Each binding may use function parameters and earlier local bindings.
- Self-reference, mutual recursion, and forward reference are not part of v0.
- **A binding's type is determined by its right-hand side**, not by how the body
  uses it. For a tuple pattern the right-hand side's element types are distributed
  positionally. `where` and `let … in` (§5.2.1) are the same binding construct and
  are specified to type identically: both desugar to a single-arm `match` on the
  bound value, so a `where`-bound `Double` needs no help from the body to be a
  `Double`. (This is normative because the reverse direction is a real hazard: an
  earlier implementation desugared `where` to an applied lambda with an inferred
  parameter, so a binding whose body use was ambiguous defaulted to `Int` and
  `where a = 2.5` failed to type-check.)

### 5.2 Let binding

```sprout
let answer = 42
```

Bindings are immutable.
At top level, `let` initializers must be pure, and this is enforced: `let boom = print("x")`
is rejected with ``top-level `let boom` performs IO when its module loads, but top-level
bindings must be pure``. Binding a function that performs IO is pure — the effect stays on
its arrow and fires when it is called (`let shout = \(s: String) -> print(s)`).

**Initialisation order.** Top-level initializers run in dependency order: a `let` runs after
every `let` it *reaches*, wherever each is written. A declaration reaches what its body or
initializer names, closure bodies included, and what those reach. A call of a class method
whose instance is known reaches that method, and the methods of the instances its context
needs. A dictionary passed on as a value reaches every method of its instance, of the
instances its context needs and of its superclass instances. A `let` that reaches itself is
an error naming the path (`` `l` is read while it is being initialised: l → f → l ``), the
cycle of §7 rule 16, reported against the `let` on the cycle whose name sorts first, at its
initializer. The fix is to pass the value to `f` as a parameter; writing `l` as a `fn` helps
only when `f` does not read `l` while `l` is computed, and otherwise recurses. A module whose source order is already a dependency order keeps
it. Imported modules initialise first.

**Type annotation.** A top-level `let` binding may carry an optional type annotation
between the name and `=`:

```sprout
let answer : Int = 42
```

The initializer is checked against the written type: its inferred type must
unify with the annotation, or it is a compile error
(`type annotation mismatch for \`<name>\`: …`).
It resolves the same type names a `fn` signature in that module does.
The annotation is applied before
generalization, so it narrows the binding's type — and, like a function
parameter/return annotation, it drives the same expected-type-directed literal
lowering, so `let xs : Vec Int = [1, 2, 3]` yields a `Vec` (§5.5.1) at the
binding site. Free lowercase names in the annotation are ordinary type variables
(`let id_pair : (a, a) = …`).

**Generalization (the value restriction).** A top-level `let` generalizes only when its
initializer is a *syntactic value*: a literal (Int, Double, Bool, String, Char, Unit); a
variable, including a constructor named on its own (`Nothing`, `Nil`); a lambda; a tuple of
syntactic values; a constructor applied to syntactic values; a record literal whose fields
are syntactic values (`Box(items = Nil)`); or a field read of a syntactic value (`cfg.items`,
`(cfg).items`; the two spellings agree, §5.6.4). A constructor name starts with an ASCII
uppercase letter, so `_mk(1)` is a function call. A list literal is `Nil`/`Cons` calls, so
`[]` and `[Nil]` are values. Every other initializer (a call of a function, `if`, `match`,
`do`, `let … in`, an operator, `!`, a record update `r with (…)`) is not generalized. If the
type of such a binding still has a free type variable after inference and the annotation, it
is a compile error: `` value restriction: non-value binding '<name>' has an ambiguous
polymorphic type <T>; bind a value or add a concrete type annotation ``, where `<T>` shows
its free variables as `a`, `b`, …. A type variable written in the annotation does not help:
it is an ordinary inferable variable. A non-value whose type has no free variable is bound at
that type.

```sprout
type Box a = (items: List a)

let e = Nil                            # forall a. List a
let b = Box(items = Nil)               # forall a. Box a
let r1 = list_reverse(Nil)             # error: value restriction
let r2 : List Int = list_reverse(Nil)  # ok: List Int
```

A syntactic value still has to pass the class-dictionary rule: a generalized constrained
variable that nothing resolves is rejected (*An undetermined dictionary in a top-level
binding is an error*, below; §8.5 *Constrained functions as values*).

A top-level `let` is one value of one type, computed once; this rule stays sound if a pure
way to allocate mutable state is ever added. `c_closure_slot()` (§Externs, *C closures*) is the one
such allocation: it is the whole initializer of a top-level `let`, which names the cell it allocates,
and the `let`'s type is fixed by its annotation, so the cell holds closures of one type.

**The annotation is evidence, not just a check.** When the initializer is a
function literal, its parameters take their types from the annotation *before*
the body is inferred — the same direction §5.1 makes normative for `where`
bindings, and for the same reason: information flows from the declaration into
the body, never backwards. This is observable wherever the body needs a type to
be known rather than merely consistent, typeclass dispatch being the case that
motivated it (§8): in `let labeller : Int -> String = label`, the annotation is
what makes the instance `ToString Int`.

A function's **declared return type** is evidence in the same way and for the
same reason.  Where the body is a function literal, its parameters take their
types from the declared return type before the body is inferred, so in
`fn pick() -> Int -> String = label` the return type is what makes the instance
`ToString Int`.  These two — an annotated `let` and a declared return type — are
the positions that carry a written type; elsewhere a function literal is typed
against the parameter it is passed to.

**A position that fixes nothing still determines the instance.** Expected-type
propagation is how a function *literal* learns its parameter types, and it
reaches only the positions above. Instance selection for a `where`-constrained
function used as a **value** does not depend on it: the dictionary is chosen
after unification, by locating the constraint's own variable in the callee's
declared type walked alongside the type the call instantiated it to. Whatever
the value was sitting in when it was written is irrelevant, so a constructor
payload, a list or tuple element, a record field of polymorphic type, and a
local `let … in` all dispatch to the instance the eventual use requires. The
choice is per call, so the same constrained function reached through the same
position from two callers yields two different dictionaries:

```sprout
fn label(x: a) -> String where ToString a = to_string(x)

fn describe(n: Int) -> String =
  match Just(label) with          # `Just`'s payload type is `a`; it fixes nothing
  | Just(f) -> f(n)               # ... and this still selects `ToString Int`
  | Nothing -> "?"
```

**An undetermined dictionary in a top-level binding is an error.** A top-level
`let` is a single value, so a typeclass dictionary its initializer needs is
chosen once, at the binding, and every use gets that choice — unlike a `fn`,
which receives its dictionary per call. If the binding's type still quantifies
over a type variable that a dictionary depends on, nothing determines the
choice and the binding is rejected (`ambiguous typeclass binding: …`) rather
than resolved by guesswork. Adding an annotation that fixes the variable is the
remedy. A dictionary the binding's type does not quantify over is unaffected:
`let empty = list_map(label, [])` has type `List String`, quantifies nothing,
and its never-invoked dictionary stays inert.

This version annotates **top-level** `let` bindings only; annotations on
`let … in` (§5.2.1), function-local `where` bindings, and do-block `let` steps
are not yet part of the language. See `docs/binding-annotations-v0.md`.

### 5.2.1 `let … in` binding block

In pure expression position, a `let … in` block introduces one or more local
bindings before a body expression. Bindings are layout-aligned under `let` (§2.1);
`in` — on the same line, or starting any later line — closes the block:

```sprout
fn first_or(xs: List Int, dflt: Int) -> Int =
  let Cons h _ = xs else dflt
  in h
```

Each binding is `<pattern> = <expr>` (irrefutable, no `else`),
`<pattern> = <expr> else <expr>` (**constant else**), or
`<pattern> = <expr> else <residual-pat> -> <handler>` (**binding-else** — the
residual pattern names the refuted value). A binding must account for **its whole
line**: a token after the end of a binding (or after its `else` clause) is a
compile error, not a second statement and not something to ignore — one binding
per line, as one step per line in a `do` block. Writing
`let a = 1 print("hi")` is rejected rather than quietly dropping the call. Bindings are **sequential**: each is
in scope for later bindings and the body (a binding's own right-hand side sees
the *previous* meaning of any name it rebinds). With continuation `<rest>` (the
remaining bindings and body), a binding desugars to a single `match`:

```
<pat> = <e> else <fb>            →  match <e> with | <pat> -> <rest> | _      -> <fb>
<pat> = <e> else <rpat> -> <h>   →  match <e> with | <pat> -> <rest> | <rpat> -> <h>
<pat> = <e>                      →  match <e> with | <pat> -> <rest>
```

Thus a non-matching refutable pattern short-circuits the whole block to that
binding's `else`.

Rules:

- The right-hand side has **any** type — refutability is a property of the
  pattern versus its type, so `Result`/`Maybe` and bare-ADT bindings compose
  uniformly; no wrapper is required. It must be **pure** (an effectful RHS is an
  error; use `do`).
- A **refutable** pattern **requires** an `else`; a refutable pattern without one
  is a non-exhaustive match (error). An `else` on an **irrefutable** pattern is
  an error (its wildcard arm is unreachable). An irrefutable pattern without an
  `else` is an ordinary local binding.
- Each `else` supplies its own value, so distinct bindings may fail to distinct
  results. A **binding-else** (`else <residual-pat> -> <handler>`) matches the
  refuted value against `<residual-pat>`, a full pattern spliced verbatim into the
  second arm: `else Err msg -> use(msg)` names the failing payload, and a bare
  variable binds the whole scrutinee (no failure constructor is ever injected).
  The residual is checked for exhaustiveness like any match arm — a residual that
  leaves cases uncovered is a non-exhaustive-match error. Constant vs binding-else
  is disambiguated on the `->` after the else. (Propagation without an `else` is
  `try`, §5.9.1.)
- Every `else` and the body must unify to the block's result type; a mismatch is
  reported at the `else` value and names both types, since either side may be the
  wrong one. At least one binding is required.
- `let … in` is an ordinary expression (usable anywhere), and **complements**
  `where`: a function may use both, with `where` as the outer scope (its bindings
  are visible in a `let … in` RHS/body; `let … in` bindings are not visible in
  `where`).
- "Anywhere" includes a step of a `do` block, where the whole `let … in` is one
  expression step. Up to its `in` it is written exactly like the multi-name `let`
  *statement* of §5.2.1a, so the `in` is what distinguishes them — see §5.2.1a.

### 5.2.1a Multi-name `let` as a `do` statement

A `let` statement in a `do` block may carry **several bindings**, layout-aligned
under the first one exactly as in `let … in` (§5.2.1), and binds every name:

```sprout
do
  let a = 1
      b = a + 1
      c = b + 1
  print(to_string(a + b + c))
```

Bindings are **sequential**, matching §5.2.1: each is in scope for the ones below
it and for the rest of the block. The statement is equivalent to writing one
`let` statement per binding, and the split between bindings uses the same layout
rule the expression form uses (§2.1), so a right-hand side may span lines.

Each binding may be any binding `let … in` accepts: a pattern, with or without an
`else` (§5.2.2). A binding that fails ends the block with its `else` value, so the
bindings below it and the rest of the block do not run:

```sprout
do
  let base = 100
      Just a = lookup(k) else base     # the block's value; sees `base`
      (b, c) = split(a)
  a + b + c
```

**Statement or expression: the `in` decides.** A step beginning with `let` is
this statement form *unless* an `in`, dedented to the `let` column, closes the
binding group — then the step is one `let … in` expression (§5.2.1) and nothing
here applies to it. The two are written identically up to that point, so the
reading is not fixed by the `let`: it is fixed by whether the step turns out to
be a whole `let … in`.

```sprout
do
  let a = 1          # statement: `a` stays in scope for the steps below
      b = a + 1
  print(to_string(a + b))

  let c = 1          # expression: `c` and `d` scope over the body only,
      d = c + 1      # and the step's value is that body
  in print(to_string(c + d))
```

**One step per line.** A `do` step must consume the whole of its line (and any
continuation lines indented under it). Trailing tokens are an error — they used
to be discarded in silence, so a second statement written on the same line as
the first simply never ran.

**Where a step ends.** By the layout rule (§2.1). A step runs up to the next line
that both starts at the block's indentation column and begins with a token that
can head an expression: an identifier, a literal of any kind, an opening
`(`/`[`/`{`, a `\` lambda, a prefix `-` or `!`, a backtick template, or one of
`let`/`if`/`match`/`do`/`true`/`false`. A line indented further — or one starting
at the block column with a token that cannot head an expression, such as an
operator or a `|` match arm — continues the step above it, as does any line after
a token that cannot end one (`->`, `=`, an operator). A step also ends at a token
that closes an enclosing bracket, so a `do` block may be a call argument.

**The last step is the block's value**, so it must be an expression. A `<-` or `let`
there, with any pattern and with or without an `else` (§5.2.2), binds names nothing
can read and leaves the block with no value; it is an error.

### 5.2.2 Refutable binds in `do` blocks

Inside a `do` block, both the effectful bind (`<pattern> <- <e>`) and the pure
local bind (`let <pattern> = <e>`) may carry a refutable pattern with an `else`,
using the same constant/binding-else forms as §5.2.1:

```sprout
fn infer_range(…) -> InferResult !{IO} =
  do
    InferOk lo s1 _ _ <- infer_expr(env, e_lo) else InferErr p e -> InferErr(p, e)
    let Ok s2 = unify_int(s1, lo) else Err e -> InferErr(pos, `not Int: ${e}`)
    InferOk(build(lo), s2, …)
```

A refutable `do` step short-circuits the block to its `else`; the remaining steps
form the success continuation. With continuation `<rest>` (the following steps as a
nested `do`), a step desugars to a single `match`:

```
<pat> <- <e> else <fb | rpat -> h>   →   __t <- <e>
<rest>                                    match __t with | <pat> -> do <rest> | <else-arm>
let <pat> = <e> else <fb | rpat -> h>  →  match <e> with | <pat> -> do <rest> | <else-arm>
```

The effectful form runs `<e>`'s effect exactly once (via the ordinary `<-`) before
the branch; the pure form matches the value directly. Exhaustiveness is enforced by
the same non-exhaustive-match rule (a residual leaving cases uncovered is an error).
A refutable step with **no following step** has no success continuation; it is the
last-step error of §5.2.1a. RHS effect handling is inherited from `<-` and is
unchanged: inference applies the rewrite before typing the step
(`docs/effectful-let-else-v0.md`). Propagation without an
`else` is `try` (§5.9.1).

An **irrefutable** pattern needs no `else`, and per §5.2.1 that is decided against
the pattern's *type*, not its syntax. A `wrap` or single-constructor ADT pattern is
therefore destructured directly in either form:

```sprout
Cents(c) <- earn()       # single-constructor: total, no `else`
let Boxed(n) = stash(7)
```

Both desugar to the same single `match` shown above, carrying one branch. A
genuinely refutable pattern with no `else` reaches that match with cases uncovered
and is rejected as a non-exhaustive match, naming the constructors it missed.

### 5.3 Lambda expression

```sprout
\(x: Int, y: Int) -> x + y
```

Lambda expressions are anonymous functions.

- Syntax: `\(` parameter-list `)` `->` expression
- Single-parameter shorthand: `\x -> expression`. An annotation requires the
  parenthesized form, `\(x: T) -> expression`, because the annotation's own type
  may contain `->` and `\x: A -> B -> e` has no readable parse without them. The shorthand
  takes a name only: a pattern goes in the parenthesized form, `\((a, b)) -> …`.
- A **slot** of the parameter list is `pattern [: [borrowing|consuming] Type]`. A lowercase
  name or `_` is a parameter, with the modes a lambda parameter takes (`once`, `borrowing`,
  `consuming`; no lambda parameter takes `local`). Any other pattern at slot `i` is the
  parameter `$lp_i` plus `let pattern = $lp_i in body`, slot 0 outermost, so it follows the
  rules of `let`: linearity, borrowing and effects. `\((a, b)) -> a + b` is
  `\p -> let (a, b) = p in a + b`. On a pattern slot `once` is a parse error, "`once` applies to
  a parameter name, not to a pattern", and so is `local`, "`local` cannot be written on a lambda
  parameter: …", the message a name gets when checked. An annotation types the whole pattern: `\((a, b): (Int, Int)) -> …`. `\(a, b) -> …` is still
  two parameters, not one pair.
- **A pattern in a slot must always match.** Otherwise the compile error is "a lambda parameter
  pattern must always match, and this one does not match `Nothing`. Take a name and match on it
  in the body". The judgement is `match` exhaustiveness (§5.5): a tuple, a `wrap` or a
  constructor of a one-constructor type with irrefutable fields is accepted, nested too;
  `Just x` is not.
- **A capitalised head is a constructor pattern**, so `\(Ok) -> e` is a pattern, not a
  binder. `\Ok -> e` is a parse error, "`Ok` is not a parameter name: a parameter name starts
  with a lowercase letter or `_`. Rename it, or, for a constructor pattern, write `\(Ok)`".
  A keyword in a slot is a parse error, "Expected parameter name, but 'match' is a reserved
  keyword".
- The parenthesized parameter list must contain at least one parameter, and names
  each name at most once across all slots, patterns included (`\(a, a) -> a` and
  `\((a, _), (a, _)) -> a` are errors; `_` may repeat, §5.1). A name repeated inside one slot,
  `\((a, a)) -> a`, reads as it does in a `let`: "`a` is bound more than once in this pattern".
- **A parameter annotation is unified with the type the parameter already has** —
  the callee's parameter slot in argument position, an unconstrained variable
  anywhere else. A disagreement is a **compile error** (`type annotation mismatch
  for 'x'`; a pattern slot reads "for this lambda's pattern parameter"). Outside argument
  position, where nothing else determines the parameter, the annotation is what fixes it, so
  a `let`- or `where`-bound lambda can be given a type its body alone would leave ambiguous.

  Because the annotation is believed, a conflicting *use* is what gets reported
  outside argument position: the lambda is inferred first and the call is then
  checked against the signature written. In argument position the slot is known
  before the body is inferred, so the mismatch is reported at the annotation.
- **A type variable in a lambda parameter annotation is rejected in v0**
  (`type variable 'a' is not allowed in a lambda parameter annotation`). Sprout has
  no lexically scoped type variables, so the `a` in `\(x: a) -> …` could not mean
  the enclosing signature's `a`; it would be a separate variable that merely
  happens to unify. Rejecting keeps the spelling free for scoped type variables to
  later give it the meaning readers already assume. See
  `docs/lambda-parameter-annotations-v0.md`.
- Lambdas capture surrounding lexical bindings by value.
- A lambda with parameters `x, y` has function type `tx -> ty -> tr`.
- **In argument position a lambda's parameter types come from the callee.** The
  checker resolves a call's non-lambda arguments before inferring any lambda body,
  so a slot fixed by a *later* argument is still known in time:

  ```sprout
  # `acc` is fixed by the seed, `b` by the list element -- both before the body
  # is inferred, so `.volume_m3` resolves and `+` picks Double rather than Int.
  list_fold(\(acc, b) -> Hold(volume_m3 = acc.volume_m3 + b.volume_m3), no_hold, bays)
  ```

  A lambda in any other position (a `let` initializer, a `where` binding, a record
  field) has no such slot. Its parameters are then ordinary inference variables,
  solved by everything that constrains them — the body **and any use of the
  binding**:

  ```sprout
  # `s` is fixed by the USE, not the body: `${s}` alone leaves `ToString s`
  # ambiguous, and this resolves only because `f` is applied to a String.
  let f = \s -> `<${s}>`
  in f("hi")
  ```

  A top-level `let` is the case with no use in scope to help: there the binding
  generalizes on its own, so a body whose class constraint nothing resolves is
  rejected as ambiguous.
- Function application is **n-ary**: a call saturates its callee. **Under-application
  of a known function** — supplying fewer arguments than its declared arity — is a
  **compile error** (`'f' expects N arguments, got M`); use a `_`-placeholder partial
  (below) to partially apply. A function whose declared return type is itself a
  function (e.g. `-> Int -> Int`) is not under-application: it is saturated at its own
  parameter count and returns that function. A call to a function **value** — a
  `let`-bound lambda, say — is not checked against its arity: a count other than the
  value's arity, fewer or more (up to what its type takes, counting every arrow),
  compiles and stops at run time (`runtime error: this function value expects N
  arguments, got M`). More arguments than the value's type takes is a type error.
- A **data constructor is a function value when named without parentheses**, and
  under-applying one is the same compile error as under-applying a function. A
  constructor `C` of arity N>0 mentioned in value position denotes exactly
  `C(_, …, _)` — the N-parameter lambda that constructs — so `list_map(Just, xs)`
  is legal and means `list_map(\x -> Just(x), xs)`. This holds for every
  constructor form: an ADT constructor, a `wrap`'s constructor, and an
  existential one (whose hidden witnesses are resolved at the implied call, as at
  a written one). A **nullary** constructor is a plain value, not a function:
  `Nothing` is a `Maybe a`, never `\-> Nothing`. A record's constructor is written
  only as a call with named fields, `P(x = 1)`; the bare name `P` is not bound as a
  value (`Unknown variable: P`), though the name still sits in the value namespace
  for the clash checks of §5.1 and §3 (§5.6.4). One restriction: a
  constructor with a **linear** field cannot be used as a function value in either
  spelling, because the implied lambda would take a linear parameter and
  higher-order linearity is deferred (§5.8); construct it with a written call.
  A **parameter name** starts with a lowercase letter or `_` and is unqualified, in
  every parameter list: `fn` and `extern fn`, class and effect signatures, instance
  methods, lambdas and handler branches. A capitalised name reads as a constructor, as
  in a pattern, so `fn f(Just: Int)` and `\Ok -> …` are parse errors; the diagnostic
  suggests a lowercase name, and also `x: Type` where the name stands alone in a slot that
  takes an annotation (`extern fn f(Int)`). In a lambda's parenthesized list a capitalised
  head is a constructor pattern instead (above). A name bound by a pattern is unqualified too:
  `m.x` is not a binder. So a local never takes a constructor's name, and no local shadows
  the `Cons` and `Nil` a list literal uses.
- **Applying a function-typed *value* is checked at run time, not compile time.** A
  function type does not determine how many arguments one application consumes: a
  two-parameter lambda `\ (x, y) -> …` and a nested pair of one-parameter lambdas
  `\x -> \y -> …` both have type `Int -> Int -> Int`. So where the callee is a value
  rather than a name with a declared arity — a parameter, a `let` binding, an element
  of a data structure — the compiler cannot decide the question, and the argument count
  is compared against the value's actual arity when the application runs. A mismatch in
  either direction **aborts with a diagnostic and a non-zero exit status**; it is never
  silently completed, and never a partial application. Both spellings below are
  well-typed, and each is an error for the other's callee:

  ```sprout
  fn pair_add() -> Int -> Int -> Int = \ (x, y) -> x + y   # one application, two args
  fn nested_add() -> Int -> Int -> Int = \x -> \y -> x + y # two applications, one each
  ```

  Making this a *compile* error instead requires function types to carry their arity;
  that is a follow-up — see `BACKLOG.md`.
- **A lambda or named function with several parameters, passed where one argument arrives, is a
  compile error.** It applies when a call's callee is a function name with a declared arity, or a
  constructor (see the exemption below), and the callee's own parameter type for an argument,
  after alias expansion, is a function type with exactly one arrow:
  - A lambda the user wrote with `n ≥ 2` parameters is rejected, whether or not the slot's
    parameter type has resolved. A callee that applies the parameter does so with one
    argument, which aborts. A callee that only stores or returns the parameter is rejected
    too, since the rule reads the callee's declared type, not its body. The message depends on
    what is known about the resolved slot:
    - its parameter is an `n`-tuple: the unpacking. `list_map(\ (_, n) -> n, pairs)` is
      rejected, and `list_map(\ ((_, n)) -> n, pairs)` is the fix;
    - its result is neither a type variable nor a function type: no hint, since no `n`-ary
      lambda can have the slot's type;
    - otherwise: `\a -> \b -> …`, which takes one argument per call; when the parameter is
      still a type variable, the unpacking comes first.

    When another argument fails to match, the slot does not resolve, and that call mismatch
    is reported instead. A `_`-hole lambda (`add(_, _)`) is reported as a partial application
    with `n` holes.

    A rewrite of the parameter list prints each slot as written, binders included: for
    `\ (x, (a, b)) -> …` the tuple rewrite is `\((x, (a, b))) -> …` and the curried one is
    `\x -> \((a, b)) -> …`. Only names, `_`, `()` and tuples of those print; annotations and
    modes are not reprinted. When a slot is any other pattern (a constructor, a literal, a list),
    the rewrites keep their lead-in and show the shape, `\((…, …)) -> …` and
    `\(…) -> \(…) -> …`, with `…` for each slot. A printed rewrite can still fail to
    type-check when a slot's pattern does not fit the element type of the slot.
  - A bare function name, or a constructor named as a value, of declared arity `m ≥ 2` is
    rejected: `list_map(add, xs)` with `add(a, b)` fails with `'add' takes 2 arguments, but
    'list_map' calls it with one. To pass it one argument, fill the others with _`. When the
    slot's parameter is an `m`-tuple, the message says so and suggests unpacking it. This
    check runs after the call's other arguments are inferred, so their own errors come first.

  Names print as the compiler resolves them: `'main.add'` in `module main`,
  `'stdlib.string.join'` for an imported function. The unpacking hint calls the function by the
  short name (`add(a, b)`) only when this module can write it: its own function, a prelude
  function or a local. For an imported one it says `f`, "where `f` is this argument". A fold step `\ (acc, x) -> …` is not rejected
  even when `acc` is a pair: its slot has two arrows, and so does `list_fold(add, 0, xs)`.

  The rule covers a lambda written at the call and a bare function or constructor name; any
  other function value, such as a `let`-bound lambda, keeps the run-time check. The callee can
  apply a parameter of one arrow to one argument only: a written result variable is rigid
  (§7 rule 15), and an inferred slot applied to two arguments would have two arrows. So
  `\a -> \b -> …` is always right for the callee, and its result is applied one argument per
  call. An n-parameter function is right only when the callee never applies it and code outside
  the callee applies it to all n.

  A constructor callee stores its argument, so it is exempt unless the slot's result, after the
  call's other arguments are matched, is neither a type variable nor a function type:
  `Box(\ (x, y) -> x + y)` (slot `a -> b`) is called later with both, but `W(\ (a, b) -> a + b)`
  and `W(add)` with slot `(Int, Int) -> Int` can never fit and are rejected. The message then
  says the constructor `expects a function of one argument` (or `of one n-tuple`). Callees that
  are local bindings or other function-typed values keep the run-time check above.

  The same rejection applies to a lambda the user wrote at a written declared type: a `fn`'s
  return type or a top-level `let` annotation that is one arrow over an `n`-tuple.
  `fn adder() -> (Int, Int) -> Int = \ (a, b) -> a + b` is rejected, and
  `\ ((a, b)) -> a + b` is the fix. The same applies to an `instance` method's
  declared return type. At a call, when adapting one argument makes the call type-check, the
  mismatch also names that argument and the adapter: an `n`-parameter argument for a slot the
  callee declares with one parameter, or an argument over one `n`-tuple for a slot declared
  with `n` parameters:
  `\((a, b)) -> g(a, b)`, or the other way `\ (a, b) -> g((a, b))`, where `g` is the
  argument as written when it is a plain variable, else `f` ("where `f` is this argument").
  A bare type-variable slot, or one of another width, gets no hint. `g` is a plain variable
  only when this module can write its short name, as for a named function above.

- **The reverse slip: one tuple pattern where the callee passes several arguments.** A lambda
  whose only slot is a tuple pattern of `k` elements, in a slot the callee declares with `k`
  arrows whose first parameter is resolved to a type that is neither a tuple nor a variable, is
  a compile error: `list_fold(\ ((acc, x)) -> acc + x, 0, xs)` reports "this lambda takes one
  2-tuple, but 'list_fold' calls it with 2 arguments. To take them as parameters, drop the inner
  parentheses: \(acc, x) -> …". The rewrite prints each element as written when every element is
  a name, `_`, `()` or a tuple of those (`\((acc, (a, b)))` gets `\(acc, (a, b)) -> …`), and is
  left out otherwise; a constructor callee reads "expects a function of 2 arguments", and a declared type "its
  declared type `Int -> Int -> Int` takes 2 parameters". A lambda that returns a function,
  `\ ((a, b)) -> \ c -> …` at `(Int, Int) -> Int -> Int`, is no slip and is accepted.

**Placeholder partial application.** A bare `_` in a call-argument position is a
*hole*. A call containing one or more holes desugars, at parse time, to a lambda
that binds the holes left-to-right:

```sprout
add(_, 3)      # ≡ \p -> add(p, 3)
add(1, _)      # ≡ \p -> add(1, p)  (any position, not only leftmost)
add3(_, _, 3)  # ≡ \(p, q) -> add3(p, q, 3)  (multiple holes -> multi-param lambda)
```

- A `_` binds to the **innermost enclosing call**: in `f(g(_), 3)` the hole
  belongs to `g`, giving `f(\p -> g(p), 3)`.
- Multiple holes in one call produce a multi-parameter lambda, one parameter per
  hole, in source order.
- Non-hole arguments are captured by expression and re-evaluated on each call.
- A `_` outside call-argument position — in function position (`_(x)`), as a
  bare expression, or inside a list/record/tuple literal — is not a placeholder
  and is rejected. Operator sections (`_ + 1`) are not part of v0.
- The result is an ordinary lambda: placeholders add no type-system, evaluation,
  or runtime semantics beyond the desugaring.
- Composed with the pipe operator, a placeholder gives **positional** control:
  because `f(a, _)` is already a lambda, `x |> f(a, _)` applies it to `x`, i.e.
  `f(a, x)` — the piped value fills the hole rather than being appended as the
  final argument. Bare multi-argument pipe stays append (§5.5); `_` is the
  explicit way to place the piped value elsewhere. This settles the `|>` multi-arg
  question of `docs/currying-and-pipe-decision-v1.md`.

### 5.3b Prefix operators

Two prefix operators are built in:

- `!e` — logical negation. The operand must have type `Bool`, and the result has
  type `Bool`. `! 3` is a type error (the operand is not `Bool`).
- `-e` — arithmetic negation. The operand must have type `Int` or `Double`, and
  the result has that same type. `- true` is a type error.

The operand type is checked, not inferred through: applying a prefix operator to
an operand of the wrong type is rejected at compile time. (`!` and `-` are
compiler primitives in v0; `docs/operators-v0.md` proposes giving all operators
first-class signatures.)

### 5.4 If expression

```sprout
if n > 0 then "pos" else "non-pos"
```

Both branches must type-check to the same type. That type is a common one neither
branch owns — as for a `match` result (§5.5) — so writing the branches in the other
order cannot change whether the expression type-checks. This is what makes the effect
rule of §7 rule 8 reach a join.

