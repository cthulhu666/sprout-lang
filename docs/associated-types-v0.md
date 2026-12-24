# Associated types — demand, costs and prior art

Status: **parked** (2026-12-24). Research only; nothing here is designed or implemented. This is
the evidence base for the Design Change Process doc that `docs/typeclass-policy-v0.md` requires
before associated types can be added. Reopen when a caller needs one of the uses in §2 and the
cheaper fixes in §6 do not cover it.

## 1. The feature

An associated type is a type each class instance chooses. Today a class has one parameter, which
selects the instance. An associated type adds an output type that the instance fixes:

```sprout
# hypothetical syntax (docs/iterable-v0.md §7 option B)
class Iterable s
  type Element
  fn iter_fold(step: local b -> Element s -> b !{e}, init: b, xs: s) -> b !{e} where linear b

instance Iterable String
  type Element = Char
```

`Foldable f` needs the element type as a parameter of the container (`f a`). `String`, `IntRange`
and `Bytes` have it built in (kind `*`), so they cannot be instances. An associated type lets the
instance name it. `docs/typeclass-policy-v0.md` keeps multi-parameter classes and functional
dependencies out, and leaves associated types as the one route for an instance-determined type.

## 2. Demand

Counted 2026-12-24 over this repo and the downstream Sprout code we maintain.

**Iteration over types with a built-in element — strong.**
- About 16 passages say it cannot be expressed: `docs/iterable-v0.md` (§1, §6 item 1, §7, §9),
  `docs/list-comprehensions-v0.md` ("A generator class"), `docs/ranges-v0.md` §2 item 5 and
  Appendix D, `docs/sum-product-v0.md`, `docs/stdlib-review-2026-12-02.md` §6,
  `docs/overloaded-literals-v0.md` (`FromList` cannot cover `Bytes` or `Dict`).
- BACKLOG: "`IntRange` is not `Foldable`" and "Comprehensions take only four built-in sources".
- The compiler hard-codes the table: `resolve_comprehension_source` maps `IntRange → Int` and
  `String → Char`.
- About 45 stdlib functions in about 15 per-type families: `*_fold` over 6 types, `*_to_list`,
  `*_from_list`, `*_get` over 4 each; `stdlib.string` and `stdlib.bytes` mirror about 8 functions.
- Downstream: about 110–160 call sites build a list from a range only to pass it to `all`, `any`,
  `find`, `zip`, `count` or a fold.

**Numeric — one recorded case.** `Integer.pow -> Maybe a` and `Real.pow -> a` cannot be one
method (`docs/numeric-types-v1-draft.md`, `docs/math-transcendental-v0.md`). About 3 functions
need a per-type result; about 17 others (`abs`, `sum`, `product`, `clamp`) need only an ordinary
single-parameter class.

**Per-type error types — possible, not asked for.** About 8 parse functions return different
error types (`bigint.from_string`, `bytes.to_string`, `json.parse`, `hex.decode`, …): the
`FromStr::Err` shape. No doc or BACKLOG entry asks for it.

**Indexing, handles, stores, widgets — none.** Solved with existentials or `wrap`, or covered by a
single-parameter class.

**No demand for an input second parameter** (multi-parameter classes, fundeps), in-repo or
downstream. Downstream code declares no classes at all; its demand is for stdlib generics to
accept more types.

## 3. Prior art

Primary sources only.

| Use | Example | Source |
|---|---|---|
| Element type | Rust `Iterator::Item`, `IntoIterator::Item`; Swift `Sequence.Element`, `Collection.Index`; Haskell `Collects`/`Elem` | Rust std docs; swiftlang `Sequence.swift`; Chakravarty, Keller, Peyton Jones, "Associated Type Synonyms", ICFP 2005 |
| Operator result | Rust `Add::Output`, `Index::Output`, `Deref::Target` | Rust std docs; Rust Book §20.2 |
| Per-impl error | Rust `FromStr::Err`, `TryFrom::Error` | Rust std docs |
| Computation result | Rust `Future::Output` | Rust std docs |
| Specialised layout | unboxed/bit-vector arrays, generic tries, `Graph` with `Vertex`/`Edge` | Chakravarty, Keller, Peyton Jones, Marlow, "Associated Types with Class", POPL 2005 |
| Type-level computation | type-indexed `printf`, Peano `Add` | ICFP 2005 |

- **Input vs output** ([RFC 0195](https://rust-lang.github.io/rfcs/0195-associated-items.html)):
  "An 'input' type parameter is used to determine which impl to use. An 'output' type parameter is
  uniquely determined by the impl." Rust's `FromIterator<T>` keeps `T` as an input, because one
  collection is built from several element types.
- **Versus fundeps** (ICFP 2005 §6): fundeps break type substitution
  (`bar :: C Bool b => Bool -> b` is rejected), refer to parameters by position, and lose
  abstraction; "no language would want both". POPL 2005 adds that fundeps make every associated
  type an extra class parameter.
- **Swift** has associated types on every collection protocol; **Scala** uses abstract type
  members, and restricts general projection `T#A` to concrete `T` because it "turns out to be
  unsound" with other Scala 3 features.

## 4. Costs

**General, from primary sources.**
1. **Equality needs reduction.** The checker must reduce `Element String` to `Char` before
   comparing. rustc's old solver normalised eagerly, and "it was a frequent occurrence that
   normalization calls would be missing" (rustc-dev-guide, Normalization). The Rust types team
   reports soundness bugs still "blocked on the next-generation trait solver"; most also involve
   lifetimes and higher-ranked types, which Sprout lacks.
2. **Non-injectivity.** `Element s = Char` does not determine `s`. ICFP 2005 §3.4: each method must
   mention the class variable outside an associated type. GHC needed a separate extension for
   injective families; checking injectivity "is surprisingly subtle" and the algorithm "is not fully
   complete" (Stolarek, Peyton Jones, Eisenberg, "Injective Type Families for Haskell").
3. **Termination and overlap.** Reduction must terminate and instances must not overlap; for GHC
   this is "not only a matter of consistency, but one of type safety" (GHC User's Guide, type
   families).
4. **Existentials.** A function over an existential and a type family can have infinitely many
   types and no principal one (Vytiniotis et al., "OutsideIn(X)", JFP 2011, §2). Swift could not
   use a protocol with an associated type as an existential before 5.7 (SE-0309), and still hides
   members that take the associated type as an argument.
5. **Saturation.** An associated type cannot be partially applied, so it cannot instantiate `f` in
   `Foldable f` (Sulzmann et al., "System F with Type Equality Coercions", §3.6).
6. **Runtime: none.** Types and coercions erase (System FC).

**Specific to Sprout.**
1. The open questions in `docs/iterable-v0.md` §7 option B: dispatch from the source type only,
   projections in instance contexts, projections over unpacked existentials, `List`'s `linear a`
   through a projection, and codegen and GC rooting for an unresolved `Element s` without boxing.
2. `docs/instance-termination-v0.md` assumes no type families; the argument must be redone.
3. Dictionaries are flattened into hidden per-method parameters (`docs/binding-annotations-v0.md`),
   so there is no reified dictionary to carry a type-level member.
4. `Foldable` (31 `where Foldable` exports in `stdlib/`) either migrates to the new class or the two
   coexist for one job.
5. A new stdlib instance for a built-in type can collide with a downstream one, as `Eq Bytes` did.
6. Type-aware passes (specialisation, GC rooting) must run after projections are reduced.

## 5. Theory and premises

The calculus is System FC: System F with explicit type-equality witnesses and top-level equality
axioms (Sulzmann, Chakravarty, Peyton Jones, Donnelly, TLDI 2007). Soundness assumes the axioms
are consistent; confluent, terminating, non-overlapping rewrite rules give that (§5.5). ICFP 2005
proves inference sound; completeness is conjectured.

| Premise | In Sprout |
|---|---|
| No overlapping instances | Holds: overlap is an unconditional error (`docs/typeclass-policy-v0.md`). |
| Terminating reduction | To prove: extend `docs/instance-termination-v0.md`. |
| Saturated type functions | Holds if associated types cannot be partially applied. |
| No local let generalisation (OutsideIn(X)'s recommendation) | Holds: a local `let` is monomorphic (spec §5.6). |

## 6. Cheaper fixes that overlap

- **Ranges**, the largest downstream cost, can join generic consumers without associated types:
  `docs/ranges-v0.md` Appendix D, option 1 (an opaque `RangeView`).
- **`length`, `is_empty`, `get` families** are blocked as much by the lack of default method bodies
  (BACKLOG, "Default method bodies") as by element types.
- **`List Char` → `String`**: a `Foldable`-generic `string_from_chars(chars: f Char) -> String`
  works today. A return-type-dispatched `class FromChars t` with the element fixed to `Char` also
  works today; full `collect` needs this feature.

## 7. Reopening

Reopen when one of these holds:
- a user type needs to be a comprehension source or a generic-consumer argument, and an adapter
  will not do (BACKLOG, "Comprehensions take only four built-in sources");
- the numeric class hierarchy is built and `pow` must be one method;
- the §6 fixes land and the remaining duplication is still measured as a cost.

The next step is then the Design Change Process doc `docs/typeclass-policy-v0.md` asks for:
syntax, the checker's reduction and ambiguity rules, the termination proof, the §4 Sprout-specific
questions, and the `Foldable` migration.
