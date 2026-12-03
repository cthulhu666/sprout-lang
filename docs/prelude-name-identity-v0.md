# Prelude names the compiler writes, and `prelude.X` (v0)

**Status: implemented 2026-10-08.** The normative rule is spec §3.1. Prerequisite for `try`
(`docs/try-propagate-v0.md` §9 Q9).

Implementation changed two things:

1. **The parser half was dropped** (§5, *Not done*). Writing `prelude.Cons` for list sugar broke
   `no_prelude` files, whose literals must use their own `List`, and every path that type-checks a
   module without bundling it (`module_loader`, `type_driver`, `compiler.compile_source`), where
   nothing resolves the name. `module_loader` drops a failed check silently, so the IDE's prelude
   schemes would have vanished with one unit test as the only sign.
2. **One more capture**: a linear parameter named `to_string` was reported as "never used",
   because its uses were read as the class method's. Renaming fixes it;
   `tests/conformance/type_error/renamed_local_in_diagnostic.spr` pins it.

## 1. Problem

The compiler writes references to prelude names as bare strings: list literals and patterns
(`Cons`, `Nil`), dict literals (`dict_empty`, `dict_set`), string templates (`to_string`,
`string_concat_many`), `Vec` literals (`vec_from_list`), comprehensions (`list_reverse`), and
soon `try` (`branch`, `Continue`, `Break`). User code captures them. Each row below was compiled
on 2026-10-08:

| Construct | Captured by | Result |
|---|---|---|
| `[1, 2]`, `[x \| _]` | the module's own `Cons`/`Nil` | type error |
| `{a: 1}` | the module's own `dict_empty`/`dict_set` | type error |
| `` `${n}` `` | a parameter named `to_string` | **wrong output**: the parameter is called |
| a `Vec` literal | a parameter named `vec_from_list` | type error |
| `[x for x in xs]` | a parameter named `list_reverse` | type error |
| `do` with a user `Just`/`Nothing`; `deriving (Enum)` | — | correct |

Two causes:

1. **Module level.** The parser writes `Cons` before the bundler runs, and the bundler resolves a
   bare name to the module's own declaration first. Names written after bundling are safe from
   this: the module's `Cons` is `main.Cons` by then.
2. **Locals.** After bundling, user globals are qualified (`main.f`) and prelude names are not.
   Locals are not either, so a local and a prelude name can be the same string. Every later pass
   resolves names by string, locals first.

A third gap: a module that declares its own `Continue` cannot name the prelude's at all, so it
cannot write a `Propagate` instance (`stdlib/repl.sprout`, `stdlib/tui/app.sprout`).

## 2. Goals and non-goals

Goals: every name the compiler writes reaches the prelude's declaration, whatever the user
declares or binds; a user can name a shadowed prelude declaration; no change for code that
does not collide.

Non-goals: `RebindableSyntax`-style rebinding; the two limits spec §3.1 already lists (do
notation picks the monad family by bare name; the class-method wrapper symbol); qualifying the
prelude's own declarations (§4, option 2).

## 3. Prior art

Checked against primary sources on 2026-10-08.

| Language | Built-in syntax resolves to | Naming a shadowed library item | Source |
|---|---|---|---|
| Haskell / GHC | the Prelude's names: "the literal "1" means "`Prelude.fromInteger 1`", which is what the Haskell Report specifies"; `RebindableSyntax` switches to "whatever is in scope" | `Prelude.null`: the implicit `import Prelude` brings in qualified and unqualified names (§5.3.2, §5.6.1) | GHC User's Guide, *Rebindable syntax*; Haskell 2010 Report ch. 5 |
| OCaml | — | `Stdlib.x`: Stdlib "is automatically opened at the beginning of each compilation", and its components keep their qualified names | OCaml manual, module `Stdlib` |
| Rust | — | `$crate::path` in a macro refers to the defining crate's items, whatever is in scope at the call | Rust Reference, *Macros by example*, `$crate` |

All three keep library syntax independent of the user's scope, and all give the library a name
that cannot be shadowed by a local. Sprout follows Haskell: built-in syntax means the prelude's
names, and `prelude.X` is the qualified spelling.

## 4. Options

1. **Bundler hygiene (chosen).** `prelude.X` resolves to the prelude's `X`, and the bundler
   renames a local whose name is a prelude value (and, §5, an extern or a `__` name), so no
   local equals a name a pass writes after bundling. One pass changes, and every rewrite
   written after bundling, present or future, is correct by construction.
2. **Qualify the prelude's declarations** (`prelude.Cons` everywhere). The root cause, but it
   moves every type name in messages, every IR symbol, and every place that matches `"Just"`,
   `"Cons"` or `"to_string"` by string.
3. **Fix each construct's lookup.** Many passes, no writable spelling, and the next construct
   repeats the bug.

## 5. Design

**`prelude.X`.** In the bundler, a dotted name whose head is `prelude` resolves to the prelude's
`X`, in value, constructor-pattern and type positions, skipping the module's own declarations and
its imports. A local, an import alias or a top-level value named `prelude` wins over it in every
position, as for any dotted head. `prelude.X` where the prelude has no `X` stays unresolved, and
inference reports it as an unknown name. Under `no_prelude` there is no prelude, so `prelude.X` never resolves.

Both halves live in the bundler only: a module checked without bundling neither resolves
`prelude.X` nor renames its locals.

**Locals.** The bundler renames a binder, and every use of it, to `$l_<name>` (§5.1) when its
name is any of:

1. a prelude value or class method;
2. the name of an extern declared anywhere in the bundle. Externs are one global namespace, so
   a bare extern outside the prelude (`vector_mutset` in `stdlib.mutable`) is as reachable as
   a prelude one;
3. in the compiler's reserved namespace: it starts with `__` (`source.is_compiler_spelling`).

Rules 2 and 3 cover names passes write after bundling that rule 1 does not: BCE's
`__sprout_vec_get/set/len/live` pseudo-callees, lowering's `__tc_<Class>_<i>_<m>` dict slots,
`__tc_<Class>_<types>_<m>` instance functions and `__cm_<Class>_<m>` wrappers, inference's
`__cmp_*` and `__do<l>_<c>` binders, and the extern a CPR worker calls. A local spelled like
one used to capture it: a segfault for the BCE, instance-function and wrapper names, a duplicate
LLVM argument for a dict slot, a type error for a comprehension or `do` binder.

The invariant: after bundling no local equals a top-level a pass may name, or a `__` name. A
pass that writes a name after bundling writes a top-level's name or a `__` name, or a local
containing `$`, which no source identifier can (`rec_inline` binds split record fields as
`x$f$N$ri`, inlined arguments and binders (match arm variables too) as `p$N$ri`, the scrutinee
of a branch it splits as `c$N$ri` or `s$N$ri`).

The rename is a pure function of the name, so nested shadowing keeps its structure and no map
is needed. Binders: function and lambda parameters, instance-method parameters, extern
parameters, class method signature parameters, `VarPattern` in `match`, `let`, `do` and
comprehension patterns, `do`-`let` names. A dotted name whose head is a renamed local renames
the head. An extern's parameters are locals because its CPR worker body is `name(p0, ...)` over
them. A class method signature's parameters are locals too: the method's `__cm_` wrapper takes
them beside its `__tc_` dictionary slots, and a prelude constraint class (or `no_prelude`) makes
a slot name spellable.

The parser writes the `_`-hole parameter before bundling, so it must not start with `__`:
`ast.placeholder_param_prefix` is `$ph_`, which no identifier can spell and the bundler leaves
alone.

### 5.1 The renamed spelling

`$` makes it unforgeable (spec §2: identifiers are `[A-Za-z_][A-Za-z0-9_]*`), as the entry
module's `$entry` does, and LLVM accepts it. No dot, since a dotted local reads as a field chain
in inference. Spelling: `$l_<name>`, so `__tc_X` becomes `$l___tc_X`. `source.strip_entry_names`,
the render-boundary strip, also removes `$l_`, so no diagnostic shows it.

**Not done**, each listed in spec §3.1 and `BACKLOG.md`:

- **Names the parser writes.** List and dict literals, list patterns and `>>`/`<<` use bare
  `Cons`, `Nil`, `dict_empty`, `dict_set`, `rcompose` and `lcompose`, written before the bundler
  runs, so a module's own declaration or a local of that name captures them. Pinned by
  `tests/conformance/type_error/own_cons_captures_list_literal.spr`. Lifting it needs a spelling
  the unbundled checking paths can resolve.
- **User class methods** kept bare names after bundling, so a method named like a prelude
  function captured comprehensions and `try`. Lifted by `docs/qualified-class-methods-v0.md`;
  `tests/conformance/run/class_method_captures_*.spr` pin it.

A `no_prelude` entry's own names also stay bare, so a local of that name is not renamed. A pass
that copies code across scopes cannot lean on the rename there: `rec_inline` checks the names bound
above each call itself (`Ctx.locals`), pinned by
`tests/conformance/run/rec_inline_local_shadows_top_level.spr`.

## 6. Impact

- **Syntax.** `prelude` becomes a reserved qualifier, not a keyword: `prelude` is still a legal
  local or alias, and then wins. The four repos use `prelude` only as a local (4 test files).
- **Semantics.** Code that does not collide is unchanged. A local that collided either failed to
  compile or, for templates, was silently called; the construct now gets the prelude's name.
- **Types.** None.
- **Diagnostics.** Renamed locals never appear. `prelude.nosuch` is reported as unknown.
- **IR.** Renamed locals change local names in IR, so the seed and golden IR move by name only.

## 7. Tests

`tests/stdlib/test_prelude_name_identity.spr`: the three local rows of §1, a local named like an
extern, `do`-`let` and `let..else` residual binders, a field chain on a renamed local, `prelude.X`
in an expression, a pattern, a type and a constraint, an extern through `prelude.X`, an instance
using `prelude.Continue` beside a user `Continue`, a local named `prelude`. Conformance:
`prelude.nosuch` rejected; a diagnostic about a renamed local shows its source name; an import
alias, a top-level value and a local named `prelude` each win, the last two in a pattern too;
both limits in §5.

`tests/stdlib/compiler/test_bundle_local_rename.spr`, on the bundle: parameters named like a
non-prelude extern, a `__` name, a prelude extern and the module's own extern are renamed, a
near miss (`_x`, `a__b`) is not, an extern's parameters follow the same rule, and a `_`-hole
parameter keeps `$ph_0`. Conformance (`tests/conformance/run/`), one per name family:
`local_named_like_bce_callee`, `local_named_like_instance_fn`, `local_named_like_dict_slot`,
`local_named_like_dispatch_wrapper`, `local_named_like_comprehension_binder`,
`local_named_like_do_temp`, `extern_param_named_like_extern`.
