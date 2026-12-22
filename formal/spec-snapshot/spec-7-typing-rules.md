## 7. Typing Rules (High Level)

1. Every expression has exactly one type after inference/checking.
2. `if` condition must be `Bool`.
3. Function application requires argument types to unify with parameter types.
   Arguments are checked in **two passes**: the non-lambda arguments are inferred
   and unified against their parameter slots first, then each lambda argument is
   inferred with its parameter types taken from the (now-resolved) slot. Argument
   *evaluation* order is unaffected; only the order in which the checker visits
   them differs. See §5.3.
4. Lambda expressions introduce parameter bindings for their body and infer a
   function type from parameters to body result. In argument position the
   parameter types come from the callee's parameter slot (rule 3).
5. `match` branches must have a unified result type.
6. Pattern-bound variables are scoped to their branch. A pattern binds each name at most
   once, and a repeat is a compile error (§5.5).
7. ADT constructors produce values of their declared type.
8. Effect annotations are checked on function types. An omitted annotation means purity when
   the declaration writes a return type; a declaration that writes none has its row inferred
   (below).

   **An instance method may not declare more effect than its class method.** A call
   dispatches through the class signature, so the instance's own annotation is invisible
   to callers. Declaring *less* is legal — a pure implementation of an `!{IO}` method is
   accepted, by the same subsumption that lets a pure body sit under an `!{IO}`
   signature. Purity is below an effect variable, which is below `!{IO}`: a variable on
   the class side is instantiated per call site and so cannot cover a concrete `!{IO}`
   instance, and a variable on the instance side stands for whatever a caller passes and
   so is not covered by a pure class. `!{e}` under `!{e}` is accepted however the two are
   spelled, unless a parameter forces the instance's variable to hold `IO`: the method's
   row is judged with its parameters and result (§8.5), and the class's variable does
   not cover `IO`. The same judgement covers an instance's `!{e}` under a class method's
   closed row: the instance's variable is bound only through its parameters' arrows, so a
   call through the class performs at most the labels the class writes on those arrows, at
   any depth and through aliases. The row is accepted when it holds each of them and
   rejected when one escapes it: a class `fn run(k: t, f: Unit -> Unit !{Gfx}) -> Unit !{IO}`
   rejects an instance `fn run(k: Box, f: Unit -> Unit !{e}) -> Unit !{e}`, and `!{IO, Gfx}`
   or `!{Gfx}` as the class's row accepts it.

   This compares two **declarations**. It does not subsume the first sentence, which
   checks an instance method's body against its own annotation, and neither implies the
   other: in every program this rule rejects, the body and its own annotation agree.

   **The guarantee is about the two declarations, not about what runs.** Where both sides
   declare `!{e}`, each body is judged against its own annotation by the first sentence of
   this rule, with `e` rigid (next paragraph): an instance declaring `!{e}` whose body
   performs IO is rejected. This rule compares the two declarations and neither widens nor
   narrows that check.

   **A declaration's own effect variable is rigid in its body.** This covers function
   declarations and instance methods. The body's effect is judged against the written row:
   a body performing exactly its declared `e`, or nothing, is accepted; a body performing
   IO under `!{e}` is rejected; a body performing `e` under a pure row, or under `!{IO}`, is
   rejected, since `!{IO}` does not name `e`; performing IO as well does not cover it. At a
   slot, a function performing the rigid `e` may enter a slot that names `e` or a flexible
   variable whose ceiling admits `e`; it is rejected from a pure slot, from an `!{IO}` slot, and from a slot naming a
   different rigid variable. A function performing IO is rejected from a slot naming rigid
   `e`; a pure one is accepted. A function performing both IO and `e` is judged on each
   part. In an invariant position a rigid variable equals only itself. A variable a callee brings is
   instantiated fresh and flexible, so passing `f` on to `list_each` or another `!{e}`
   combinator is unaffected. An effect variable the signature does not write — an
   unannotated parameter's, or one inference leaves in an unannotated result — is flexible,
   and is judged by its bounds (the next two paragraphs).

   **A declaration that writes no return type has its effect row inferred.** Its row is what
   its body performs, including what the members of its binding group that it calls perform,
   and it is generalised with the rest of its type, as a `let`-bound lambda's is.
   `fn go(f, x) = f(x)` checks as `forall a b e. (a -> b !{e}) -> a -> b !{e}`,
   `fn helper(x: Int) = print(x)` as `Int -> Unit !{IO}`, and
   `fn mkp(s: String) = \u -> print(s)` as `String -> a -> Unit !{IO}`. A caller passing a
   printing function to `go` has `!{IO}` in its own row, so a pure caller is rejected here.
   A declaration that writes a return type and no row is pure, as are an instance method
   with no row (bounded by its class's, above) and an `extern fn`, which writes its row.

   **A written row bounds the body's flexible variables.** A flexible effect variable in the
   body's effect whose floor holds `IO` or a rigid variable outside the written row is a
   violation of this rule; any other takes the written row as its ceiling. So
   `fn apply(f) -> Int = f(1)` checks as `(Int -> Int) -> Int`, and a caller passing an
   `!{IO}` function is rejected at the call, while
   `fn apply_io(f, x) -> Unit !{IO} = f(x)` checks as `(a -> Unit !{IO}) -> a -> Unit !{IO}`.
   The verdict does not depend on the order of a group's members. Writing a return type on a
   declaration that had none can therefore narrow its callbacks.

   **An inferred type that no signature could write is rejected.** A label beside a rigid
   effect variable, in the row or on any arrow of the inferred type, has no spelling until a
   row may hold both; `fn h3(f: Int -> Int !{e}, x) = let _ = print("x") in f(x)` is
   rejected, and the message says to write `!{IO}` on the parameter's arrow in place of
   `!{e}`. A member with a written row is judged the same way on its type:
   `fn f(g, k: Int -> Int !{e}) -> Int !{IO} = g(\x -> let _ = print("x") in k(x))` is
   rejected, since the arrow it passes to `g` holds `IO` beside `e`. A quantified variable
   may stand beside a label in an inferred type, which no signature may write:
   `fn mk(g) = \x -> let _ = print("x") in g(x)` checks as
   `(a -> b !{v}) -> a -> b !{IO, v}`, so a caller passing a pure or a printing function is
   accepted, and a caller whose own row does not cover the callback's variable is rejected
   by rule 8. A member whose type holds a rigid variable from another member's signature is
   rejected too: the member writes its own signature. A member with a written row that
   performs such a variable is rejected, and the other member writes its signature in full.

   **A function VALUE may not enter a slot that permits less effect than it performs.**
   Passing an `!{IO}` function where a pure arrow is required is rejected, in an argument
   and in a return. The reverse is accepted: a pure function is usable wherever an `!{IO}`
   one is expected, which is the same subsumption as above. The comparison is
   **directional**, and the direction reverses when descending into an arrow's parameter —
   so a function consuming a pure arrow may not stand where one consuming an `!{IO}` arrow
   is required. An effect *variable* on either side records a **bound** rather than
   rejecting — a floor from an observed value, a ceiling from a written slot — and rejects
   only where the two contradict. That is what keeps `!{e}` combinators usable at both
   purities, while a variable inference has already resolved to `!{IO}` is still caught:
   the bound, not the spelling, decides.

   **A peer join is covered too.** `if c then pure_fn else io_fn` is judged against a fresh
   result type that neither branch owns, so both are compared as values and the verdict does
   not depend on which branch is written first — the same treatment a `match` arm already
   received. A join whose branches differ in effect is rejected wherever the result is
   required to be pure, in either spelling.

   **This holds under a parameter too.** A callback slot is contravariant, so joining an
   `!{IO}` slot with a pure one leaves the slot at the pure callback *both* branches accept,
   not at whichever branch was written first. Declaring such a join to accept an `!{IO}`
   callback is rejected; declaring it to accept a pure one is legal.

   **A type ARGUMENT is judged by its parameter's variance**, read from the type's
   constructor or record fields, with aliases expanded. Mark each place the parameter
   appears in a field: the field itself is positive, an arrow's parameter reverses the
   mark, an arrow's result and a tuple element keep it, and an argument of another type
   keeps it, reverses it, gives both or gives none, as that type's parameter is marked only
   positive, only negative, both ways or not at all. A parameter applied to arguments (`f`
   in `f a`, §8.5.1) is marked both ways, and an argument of it gives both. Start with no
   marks and repeat until no mark changes; then mark every parameter still unmarked both
   ways, and repeat again until no mark changes. (The first round lets a recursive type
   pass on only what its own fields show; the second makes a type that holds an unmarked
   parameter's type, as `| S (Chan a) a` does, as strict as that parameter.) A `wrap` is
   read from its underlying type. The variance is read from the fields whether or not the
   type exports its constructors.

   A parameter marked only positive is **covariant**: the argument keeps the enclosing
   direction. One marked only negative is **contravariant**: the direction reverses, as
   under an arrow's parameter. One marked both ways is **invariant**: the argument must
   pass in both directions, so a pure arrow and an `!{IO}` one never match there, and a
   peer join requires each of the two arguments to pass as the other. A parameter the
   first round leaves unmarked ends invariant because its fields cannot show what it is
   for: `type Chan a = | Chan Int` reads and writes its `a` through the runtime. Where the head
   of a compared application is still a type variable, each argument is invariant.

   The runtime types have no fields, so their variance is given, and a given variance
   stands for its marks (covariant: positive; contravariant: negative; invariant: both).
   `Ref` and `Vector` are invariant, since `ref_write` and `vector_mutset` write into them
   in place. So `type S a = | S (a -> Unit)` is contravariant in
   `a`, and an `S (Int -> Unit)` does not pass as an `S (Int -> Unit !{IO})`; `List` and
   `Maybe` are covariant, and `Vec` and `MutVec`, which hold a `Vector`, are invariant.
9. Function types may quantify a singleton effect variable `!{e}`; use sites
   instantiate it with either purity or a concrete closed row (§4).
   **Singleton is a limit, not a description**: a signature may name at most one
   effect variable. `f: a -> Unit !{e}` beside `g: b -> Unit !{d}` is rejected
   whether or not the body ever combines them — the limit is on the signature, so
   an unused second variable violates it just as a used one does. Write the same
   variable on every effect-polymorphic parameter instead.

   An annotation is a closed row of one or more labels (`!{IO}`, a declared effect
   `!{Gfx}`, §8.7, or several, `!{IO, Gfx}`), a single effect variable (`!{e}`), the empty
   row `!{}`, or omitted. The last two both mean purity: `!{}` spells it explicitly and an
   omitted annotation is sugar for it where the declaration writes a return type. A label
   beside a variable — `!{IO, e}`, `!{Gfx, e}` — is not a form this section defines and
   is rejected wherever it is written, including on a parameter's arrow, with "declares
   the effect row `!{IO, e}`, which spec-v0.md §7 does not define". Two variables in one
   row — `!{e, d}` — are two variables, and the singleton limit above rejects them.
   Note `!{IO, e}` names only one variable and so satisfies the singleton limit
   above; it is rejected under this sentence rather than that one. An annotation admits
   each effect name once: a name repeated inside one `!{...}` — `!{IO, IO}`, `!{e, e}` —
   is a parse error.

   **The singleton limit reads the declaration as written.** An inferred row is not counted
   against it, and a declaration with no return type that names two effect variables in its
   parameters is rejected although its row is inferred.

   **A written label is `IO` or a declared effect.** A name that does not start lowercase
   is a label, and it names an effect declared in this module or imported (§8.7), written
   bare (`Gfx`) or through an import alias (`gfx.Gfx`), resolved as a type name is. Its
   canonical spelling (`main.Gfx`) is rejected as a canonical type name is (§3), and a rule 8
   hint prints the label as the reported declaration's module can write it. A
   lowercase name is a variable. A label no declaration supplies — `!{NOPE}` — is rejected
   where names are resolved, with "unknown effect `NOPE` in `f`: nothing in scope declares
   that name", in every position that can carry one: a return type, a parameter, a *lambda*
   parameter, a record field, a constructor payload, an alias, a `where` constraint and a
   class method signature alike. A decoded module interface is checked separately, at its
   own boundary. An unresolved label is rejected rather than read as a variable, which
   would bind against everything and carry IO through a pure signature unchallenged.

   **An annotation attaches to the innermost arrow, and parentheses do not move
   it.** In `a -> b -> C !{IO}` the effect belongs to `b -> C`, and
   `(a -> b -> C) !{IO}` denotes that same type. An annotation followed by a
   further `->` must itself be enclosed: write `((a -> b) !{IO}) -> C`, not
   `(a -> b) !{IO} -> C`, which does not parse. On a type with no arrow —
   `Int !{IO}` — there is no effect slot and the annotation carries no meaning.

   **A zero-parameter function has an arrow.** `fn f() -> T` has type `() -> T`,
   not `T`: an empty parameter list is an arrow with no parameter, and it carries
   the declared effect like any other. `fn main() -> Unit !{IO}` therefore has
   type `() -> Unit !{IO}`.

   `()` is not itself a type — it is only an empty parameter list, and is
   accepted in type position only directly before `->`. `() -> T` and
   `Unit -> T` are distinct types: the first names a function taking no
   arguments, the second one taking a single `Unit`. Neither is assignable to
   the other, and calling a `() -> T` requires the empty argument list `f()`.

   > **Not yet enforced (2026-09-07).** At most one annotation applies to an
   > arrow. Writing two — by nesting, `(a -> b !{e}) !{IO}`, or by annotating an
   > alias that already carries one, `type alias H = Int -> Int !{IO}` used as
   > `H !{e}` — is not a form this section defines, and is a rejection case. The
   > compiler does not reject it: the outer annotation silently replaces the
   > inner one, and in the alias spelling the replaced annotation is not visible
   > at the use site. Tracked in `BACKLOG.md`. Do not read the placement rule
   > above as licensing a second annotation.

   **An effect variable may appear only in a function type.** Writing one in a
   *stored* position — a record field, a constructor payload, or the type a
   `wrap` names — is rejected.
   The declaration quantifies the variable and then has nowhere to record what it
   was bound to, so construction discards it and reading the field back yields a
   fresh, unconstrained variable, which rule 8 admits; the effect is therefore
   unenforceable and IO can escape a pure signature. A concrete `!{IO}` in the
   same position is unaffected and remains the way to store an effectful
   function.

   **An `extern fn` signature names no effect variable and no label other than `IO`**, in
   its own row or on any arrow in a parameter or result type, at any depth. C can call a
   callback or return a closure whenever it likes and there is no body to check, so an
   extern's arrows are pure or `!{IO}`: a variable would let the caller's effect go unseen,
   and a label would be performed with no handler in reach. An effect operation's signature
   (§8.7) is the exception for labels: its arrows may name its own label and other declared
   labels.

   Both rules see through type aliases. A stored position or an `extern fn` signature
   that names an alias whose body carries an effect variable is rejected as if it wrote
   the variable, and an `extern fn` signature that names an alias whose body carries a
   label other than `IO` is rejected as if it wrote the label. The same alias in an
   ordinary function signature is unaffected.

   **A class method's row** is pure, a variable, or a closed row of labels: `!{Gfx}` and
   `!{IO, Gfx}` are allowed. A label beside a variable (`!{Gfx, e}`) is the row rejected
   above. A variable on a parameter's arrow that neither the method's row nor its result
   names is rejected at the class (rule 8's note below); the message writes the method's
   row, as its module writes it, in place of the variable when that row holds a label other
   than `IO`, and `!{IO}` otherwise.
10. `main` must use a concrete effect annotation when effectful; it may not be
    effect-polymorphic. Its row holds only `IO`: a label, alone or beside `IO`, has no
    handler above `main` and is rejected, as is a body that performs one under a row of
    only `IO`; the message is the same.
11. A pure function body may not call `!{IO}` functions unless it is allowed by
    the surrounding singleton effect variable instantiation.
12. Tuple expressions and tuple patterns use structural, exact-arity typing.
13. In a function-local `where` block, each binding is checked in order using the
    function parameters and earlier local bindings; later bindings are not in scope.
    Each binding's type comes from its right-hand side and is then available to the
    body — information flows right-hand-side to binding, never body to binding
    (§5.1). `where` and `let … in` are required to type identically.
14. Function-local `where` bindings may destructure tuples, but constructor, literal,
    and general pattern bindings are not part of v0. A tuple pattern binds the
    right-hand side's element types positionally; the elements are not unified with
    one another, so `(a, n) = (x * 1.5, 4)` binds `a : Double` and `n : Int`. The tuple
    pattern names each variable at most once (§5.5).
15. **Signature rigidity.** A type variable *written* in a function's or an instance
    method's signature is
    universally quantified: the caller, not the body, chooses what it stands for.
    The body must therefore leave it abstract, and a body that constrains it is a
    compile error — "Signature too general for its body". A written variable is
    constrained when it resolves to a type that is not a type variable
    (`fn f(x: a) -> Int = x + 1` forces `a` to `Int`; `fn f(x: a, g: b -> c) -> a = g`
    forces `a` to `b -> c`), or when two written variables resolve to the *same*
    variable (`fn f(x: a, y: b) -> a = y` forces `a = b`) — an equation the signature
    did not state. Both are rejected: a caller may still instantiate the variable at
    anything, so accepting either would let the caller and the body disagree about a
    value's representation. The rule applies only to variables the programmer wrote;
    an **omitted** parameter or return type is an inference request, not a promise,
    and inference is free to specialize it.
16. **Omitted annotations are monomorphic until inferred.** An omitted parameter
    or return type stands for **one** type variable belonging to that declaration,
    shared by every use of it. It is *not* universally quantified before the
    declaration's body is inferred, so two callers cannot resolve it to two
    different types: the first use to constrain it commits it, and a second use
    that disagrees is a compile error. Once the body is inferred, the declaration
    generalizes over whatever remains free in its own type — so
    `fn id(x) = x` is `forall a. a -> a`, usable at any type thereafter. A top-level
    `let` generalizes only when its initializer is a syntactic value (§5.2).

    **Effect variables follow the same rule.** A declaration with no return type has one
    effect variable on its innermost arrow, shared by every use of it in the group and
    quantified only when the group is judged. A scheme holds no bounds, so at that boundary
    each effect variable reads as one point of its bounds. A floor holding a label or a rigid
    variable is the reading. Without one, a ceiling is the reading where the variable occurs
    only in parameter positions of the group's types, and pure where it also occurs in a
    result. With neither, a variable in a parameter position is quantified and one only in
    result positions is pure. Positions follow the variance of each type argument (rule 8),
    and are taken over all the group's member types together, so an alias class reads one
    way in every member.

    This is Hindley-Milner's rule for a declaration group (Haskell 2010 §4.5.2):
    infer without universal quantification, then generalize at the boundary. It
    is what makes unannotated **mutual recursion** infer without annotations —
    each member sees the other's shared variable rather than a fresh copy — and
    it is why an unannotated declaration can no longer be given one type by a
    caller and a different one by its own body.

    **Declaration order is not significant.** Top-level declarations are grouped
    into binding groups — each a minimal set of mutually dependent declarations —
    and the groups are typed in dependency order, so a declaration is always
    typed after the declarations it refers to. Moving a declaration within a file
    cannot change whether the program is accepted, nor which declaration a
    conflict is reported against. A `record`'s fields are in scope throughout
    its module, as its type name is: a `fn` above the declaration may read,
    construct and update it. A `class` and an `instance` are in scope throughout
    their module too: a declaration above a class may call its methods and
    require it in a `where` clause, one above an instance may use it, and an
    instance's methods may use the instance itself, so a recursive type's `Eq`
    compares its children with the instance being declared. An instance in a
    module that imports this one is not in scope here: an imported module is
    checked first. A method named like
    a prelude function names the method throughout its module, and the function
    in the prelude. An alias is in scope throughout its module (§5.6.2). A top-level `let` is a
    declaration like any other: it may be written anywhere in its module, and a
    `fn`, `main` or another `let` may read it from above. A `let` that reaches itself
    through its initializer is an error: `let l = f(1)` with a `fn f` that reads `l`
    (§5.2 defines what a declaration reaches).

    **Polymorphic recursion requires a complete, constraint-free signature.** A
    function may call itself at a *different* type than the one it was called with
    only when every parameter is annotated, the return type is annotated, and the
    declaration has no `where` clause; then its own name is bound, inside its own
    body, to its declared quantified scheme. Omit any annotation, or add a
    constraint, and the name is bound monomorphically inside its own body — a
    self-call must then have the enclosing declaration's exact type. The
    restriction is not a v0 limitation: inference for polymorphic recursion is
    undecidable, so an annotation is required here as it is in Haskell (Report
    §4.4.1) and OCaml, while Standard ML declines the construct entirely. Mutual
    recursion is included: a group member with a complete signature is visible to
    its peers already quantified. See `docs/binding-group-inference-v0.md` §8 for
    the constraint-free condition, which is a dictionary-forwarding requirement
    rather than a typing one.

> **Enforcement of the effect rules.** Rules 8, 9, 10 and 11 are all **enforced** as of
> 2026-08-16. `fn shout(s: String) -> Unit = print(s)` is a compile error; an effect
> annotation is a checked contract. This replaces a note that stood for the whole of v0
> saying the opposite.
>
> > **A correction stood here from 2026-09-07 to 2026-09-10 saying that declared purity was
> > not enforced once a function became a value.** That was true and is no longer:
> >
> > ```sprout
> > fn pure_map(xs: List Int) -> List Int = list_map(shout, xs)   # now a compile error
> > ```
> >
> > Rule 8's arrow-position paragraph is what rejects it, and a function value entering a
> > slot — argument, return, record field, element — is checked in every one of those
> > positions. **Closed 2026-09-10** (`docs/effect-subsumption-v0.md` part 1).
> >
> > One boundary of that correction remained, verified by running: **a call through an
> > effect-variable parameter under a pure declaration.**
> > `fn pure_apply(g: Int -> Int !{e}, n: Int) -> Int = g(n)` was accepted, and passing an
> > `!{IO}` function ran the IO. The same hole reached directly — a declared `!{e}`
> > whose body performs concrete IO, `fn sneak(n: Int) -> Int !{e} = shout(n)` — was
> > accepted too. **Closed 2026-12-01:** a declaration's own effect variables are rigid in
> > its body (rule 8), so both are compile errors (`docs/effect-handlers-v0.md` §6.5).
> >
> > **Closed 2026-10-26:** a top-level `let` initializer is checked for purity (§5.2).
> > `let seeded = shout(41)` is a compile error, and `--phase effects` enumerates it.
> >
> > **Closed 2026-09-09:** an instance method could declare an effect its class signature
> > does not, so callers dispatching through the class inherited the class's weaker claim.
> > Rule 8 now compares the two declarations. This one needed no effect variable and no
> > higher-order type — it was plain typeclass code
> > (`docs/effect-subsumption-v0.md` §6.1a).
> >
> > Adjacent rather than a boundary, and **closed 2026-09-09**: an unrecognised effect
> > label used to parse as an effect *variable*, so `!{NOPE}` type-checked and laundered
> > through an unchecked variable. Rule 9 now rejects it, in every position one may be
> > written: a label no declaration supplies is an error where names are resolved.
> >
> > A further boundary escaped when this correction was first written (2026-09-07): a
> > zero-arg call on a local callee, `let t = io_thunk in t()`. The nullary type collapse
> > fix closed it — a zero-parameter function now has a `() -> T` arrow that carries its
> > effect — and the probe is rejected under rule 8 (`docs/nullary-type-collapse-v0.md`).
> >
> > All four parts of `docs/effect-subsumption-v0.md` have landed, and so has per-parameter
> > variance (§6.4): rule 8 reads each type argument's variance from the type's fields.
> >
> > **State the guarantee positively now, but not further than it goes.** A declaration is
> > checked against the effects its own body's calls infer *and* against every function
> > value crossing a slot boundary in either direction, joins included. **The channel
> > through an effect variable of an unannotated declaration is closed 2026-12-05.** It had
> > three shapes: a parameter with no annotation called in the body
> > (`fn go(f, x) = f(x)`), a callee's variable held by inference
> > (`fn pass(f, xs) = list_each(f, xs)`), and a returned lambda performing IO
> > (`fn mkp(s: String) = \u -> print(s)`). A declaration with no return type now has its
> > row inferred and generalised, and its scheme holds what its body learned about its
> > parameters' effects, so a caller passing a printing function has `!{IO}` in its own row
> > and a pure caller is rejected (rule 8; `docs/effect-handlers-v0.md` §6.13).
> >
> > A **class dispatch** is not a channel of its own: an instance may not declare more
> > effect than its class, and a class method's arrow parameter is an arrow like any other.
> >
> > Two checks keep the variable channel closed where state or a bodiless signature hides it
> > (`docs/effect-handlers-v0.md` §6.15). A local bound from an expression that is not pure,
> > whose type holds a free type or effect variable, is a call-closing root as a parameter is,
> > so a closure's call no longer reads at its floor a variable that a later write into a
> > `Ref` or `MutVec` can raise. And a class method's parameter arrow, at any depth and through
> > aliases, may name only a variable the method's own row or result type also names:
> > `fn run(x: t, f: Int -> Unit !{e}) -> Unit !{IO}` is rejected at the class, as `io_apply`
> > is rejected at its body.
>
> Which check covers which rule:
>
> - **8** and **11** are one check. Rule 11 ("a pure function body may not call `!{IO}`
>   functions…") is rule 8 stated operationally — a body calling an `!{IO}` function infers
>   `!{IO}`, which a pure signature does not admit. Its escape clause is the variable the
>   body got from a callee, which is flexible. Against a written row such a variable takes
>   the row as its ceiling, and the declaration is rejected if what the variable already holds
>   does not fit; a declaration with no return type has no written row and takes the variable
>   as its own row. A declaration's own variable is rigid, so it must be declared to be
>   performed.
>   Rule 8's instance/class sentence is a **second, separate** check: two declared effects,
>   no body and no inference. It runs as a whole-program pass over the declaration list, so
>   that an instance declared above its class is checked like any other — rule 16's "declaration
>   order is not significant" applies to it. It is keyed by class and method, so two
>   modules' same-named classes are judged separately. A **row** that rule 9 rejects (a
>   label beside a variable) is never reported as a mismatch by it, because such a row is
>   outside the order it compares. On the *instance* side the row is left to rule 9, which
>   names the instance's own signature. Such a row in a *class method* signature is
>   rejected by a separate scan over the class declarations and reported at the class,
>   because nothing else reaches one — see rule 9 below.
> - **9** has three clauses and three checks, all read from the **declared signature** and
>   never from what the body infers. The *singleton* clause — a signature may name at most
>   one effect variable, and may not write a label beside a variable. Its row half also runs over
>   **class method signatures**, from rule 8's scan above, since those record no effect
>   report; its two-variable half does not, but the same scan rejects a variable on a
>   parameter's arrow that neither the method's row nor its result names (rule 8's note above). The
>   *stored-position* clause —
>   an effect variable may not sit in a record field, constructor payload or `wrap` body.
>   And the *well-formed-label* clause — a label no declaration supplies is an error rather
>   than a variable. Unlike the other two it is decided where names are resolved rather than
>   from a declared signature, so it covers positions no declaration walk reaches: a lambda
>   parameter, and a class method signature, which records no effect report at all. The
>   signature-not-body distinction is normative for the
>   first two clauses, because the two questions
>   have different answers in both directions: a signature naming two variables whose body
>   never combines them infers no row and would pass an inference-side check, while two
>   fresh instantiations of a *single* variable — `fn f(n: Int) -> Unit !{e}` called twice —
>   do infer a row and would fail one, despite naming exactly one variable and being
>   conformant. Rule 9 constrains what the author wrote, so that is what is read: the row
>   inferred for a declaration with no return type is not.
> - **10** (`main` may not be effect-polymorphic) was already enforced, syntactically.
>
> Three properties of the check are normative, not implementation detail:
>
> 1. **The rule is subsumption, inferred ⊑ declared — not equality.** Over-declaring is
>    accepted: a pure body under an `!{IO}` signature is legal and is how a function
>    states that its result is not a function of its arguments alone. Only
>    *under*-declaration is rejected.
> 2. **An arrow's effect is compared, and the comparison is directional.** Where one side
>    is *expected* — a written slot — an `!{IO}` arrow is rejected and a pure one accepted,
>    the direction reversing under a parameter. Effect **variables** are aliased on either
>    path, never bound to a label or a row, and carry a floor and a ceiling that reject only
>    where they contradict, so acceptance does not depend
>    on effect inference reaching a particular answer mid-way: **element order, argument
>    order and branch order do not decide it.** A construct that joins peers — `if`, a
>    `match` arm — introduces a fresh result type that none of the peers owns, so no peer
>    becomes the contract for the others by being written first.
>
>    This replaces "unification of an arrow's effect is total… rejection happens at the
>    declaration boundary and nowhere else", which stood until 2026-09-10 and was the
>    normative reason a function value could launder its effect into a pure slot.
> 3. **Inference may reject a sound program; it never accepts an unsound one.** `!{e}` is
>    neither satisfied nor violated until instantiation, so a flexible effect variable is
>    judged by its bounds: a floor of what entered it, a ceiling from each slot it entered,
>    and the written row of its declaration. A declaration's own variable is not flexible
>    inside its body: it is rigid (rule 8). An imprecision in effect inference fails towards
>    accepting a program where it can. It may reject a sound one where it merges flexible
>    variables, where a variable carries a cap from another use (an `!{IO}` slot's cap stays
>    on a variable that a rigid variable later enters), and where a written row caps a
>    callback's variable, so that a caller's `!{IO}` function is rejected although the body
>    would take it.
>
>    This licenses nothing about which labels may be *written*. A label no declaration
>    supplies is an error (rule 9) — otherwise the acceptance above is an opt-out, since an
>    unresolved label would be read as a variable and inherit it.
>
> Enforcement runs as a pass over the whole program rather than aborting at the first
> offending declaration, so a codebase adopting it sees every gap in one compile.
> `compile_driver --phase effects` prints the same declared-vs-inferred census **without**
> rejecting, and shares the checker's gap predicate, so the report is an exact preview of
> what will be rejected. The census is recorded once per binding group, after its last
> member. A row inferred for a declaration with no return type prints with "(inferred)", and
> the three rejections of that judgment print their own verdicts, `group-cap`,
> `inferred-unwritable` and `sibling-rigid`, in place of `ok`.
>
> Note this note earlier said effects were "carried on `TFunc`" and "never unified"; both
> were misleading. They were carried on `Scheme` with the arrows hardcoded pure, and the
> problem was never a missing call to `unify_effects` — that is the wrong operation at a
> declaration boundary, since it accepts both directions and the rule is one-directional.
> See `docs/effect-enforcement-v0.md`.

