# Sprout Specification v0

This is the normative v0 specification for Sprout core.

It is the source of truth for the v0 language surface described here. A feature
that is implemented but not specified in this document is not part of v0 until it
is specified here or in another normative spec document.

## 1. Scope

Sprout v0 is a statically typed, functional-first language with:

- Hindley-Milner style type inference (§7 rule 16 states where an annotation is
  still required).
- Immutable bindings by default.
- Algebraic data types and pattern matching.
- Strict evaluation with deterministic order.
- Modules and imports (§3).
- Typeclasses (§8.5) and derived instances (§8.6).
- Linear types (§5.8).

Out of scope for v0:

- A package system.
- Laziness by default.
- Classes/object inheritance.

## 2. Lexical Structure

- Identifiers: `[a-zA-Z_][a-zA-Z0-9_]*`
- A `.` **extends** an identifier token, so a qualified name (`string.trim`) and a
  dotted field path (`p.x`, `line.from.x`) are each a **single** token — including a
  trailing dot, which is retained so that `p.` reports a missing field name rather
  than two adjacent expressions. The one exception is `..`: an identifier token
  **ends** before it, so the range operator needs no surrounding spaces and
  `lo..hi` is three tokens (`lo`, `..`, `hi`), never one. Ranges therefore lex
  uniformly whatever their endpoints are — `0..n`, `lo..hi`, `p.x..p.y`,
  `first(xs)..last(xs)` — and `a..b` is the canonical spelling the formatter emits.
- Keywords: `export`, `fn`, `let`, `type`, `class`, `instance`, `where`, `match`,
  `with`, `do`, `if`, `then`, `else`, `in`, `true`, `false`, `extern`,
  `deriving`, `wrap`, `for`, `try`, `handle`, `effect`. All are **hard** keywords —
  reserved everywhere, never usable as an identifier. The implementation list is
  `is_keyword` in `stdlib/compiler/lexer.sprout` and this list must match it exactly.
- Literals: integer, boolean, string, unit (`()`)
- Integer literals are decimal (`255`), hexadecimal (`0xFF`), or binary (`0b1010`).
  The `0x`/`0b` prefix and hex digits are case-insensitive, so `0XFF`, `0xff` and
  `0xFF` are the same literal. The digit run after a prefix must be non-empty; `0x`
  alone is not an integer literal. There is **no** digit separator — `1_000` is the
  literal `1` followed by the identifier `_000`. All three forms denote the same
  kind of value and are interchangeable in expressions and patterns.
  A *hexadecimal or binary* literal denotes a 64-bit pattern, read as signed
  two's-complement; every pattern is writable and no pattern is rejected
  (`0xFFFFFFFFFFFFFFFF` is `-1`, `0x8000000000000000` is `INT_MIN`). This is what
  makes every 64-bit pattern writable as a mask. A run wider than 64 *significant*
  bits denotes no pattern and is **rejected at compile time**, with the same
  message the decimal case gives: `0x10000000000000000` is an error, not `0`.
  Leading zeros are not significant, so `0x0000FFFFFFFFFFFFFFFF` is `-1`.
  A *decimal* literal denotes a mathematical value and is **rejected at compile
  time** if it does not fit in `Int`, naming `BigInt.from_string` as the
  alternative. The one carve-out: a decimal literal that is **the next token
  after** a `-` is checked against
  `[-2^63, 2^63-1]` rather than `[0, 2^63-1]`, so `-9223372036854775808`
  (`INT_MIN`) is a valid literal even though its bare magnitude,
  `9223372036854775808`, is not. The leading `-` is a separate unary operator,
  not part of the literal token, so the literal itself never carries the sign;
  the carve-out is purely syntactic and does not extend through parentheses —
  `-(9223372036854775808)` is rejected, same as the bare positive form.
  It is a rule about **tokens**, not about source adjacency: whitespace and a
  line break between the `-` and the literal are invisible to it, so
  `- 9223372036854775808` is accepted. Rust and Java both behave this way, each
  matching on the parsed operand of unary minus rather than on layout.
  Decided and rationale: `docs/bigint-v0.md` §5.3.
- Comments: line comments start with `#` and continue to end of line

### 2.1 Layout

Indentation delimits blocks. This section is the one statement of the rule; the
constructs below refer to it. Rationale and prior art: `docs/layout-v0.md`.

**Blocks.** `do`, `let` (other than a top-level declaration), the `with` of a
`match`, the label after the `with` of a `handle`, and a function body's `where`
each open a block at the next token; its column is the block's **item column**.
The top level is a block with item column 1, and a line in it that begins with a
declaration keyword starts a declaration at any column. A class, instance or
effect body opens at
the first line that begins with `fn` right of the declaration's first token; a
`fn` on the head line is rejected. A block whose first token is at or left of the
enclosing block's limit is empty, and a `do` needs its first step on a later line
than the `do`. The limit is the item column of the top level, a `do` or match
block (match arms and `handle` branches, which start with `|`, may open on it),
or the floor of a
`let` or `where` group or a class body. A group's floor is the limit it opened
over, and 0 directly inside brackets; a class body's floor is its declaration's
column.

**Line starts.** Outside brackets, the first token of a line is compared with
the innermost open block:

| Block | Ends when the line starts | Next item when the line starts |
|---|---|---|
| `do` | left of the item column | at it, with a token that can head an expression |
| match arms, `handle` branches | left of it, or at it with anything but `\|`, `then`, `else` | — (`\|` separates arms) |
| `let` | left of its floor, or at it with an item start | right of the floor, reading `<pattern> =` |
| `where` | left of its floor, or with a declaration keyword at any column | at or right of the floor, reading `<pattern> =` |
| class / instance / effect body | at or left of the declaration's column, unless it is a member's `where`; or with a declaration keyword other than `fn` | a `fn` at its column |

In its floor column, a `let` group ends only on a line that starts an
item there (a step, a `|`, a declaration); a line starting with `else` or an
operator continues it. A `where` group ends at a line starting with a
declaration keyword, at any column, and at no other line in that column, so its
bindings may sit in the declaration's own column. A `where` followed by a
declaration keyword is empty. A declaration keyword (`fn`, `type`, `class`,
`instance`, `effect`, `extern`, `export`) ends every `do`, match, `let` and `where` block
opened on its line or before it, and begins a declaration or member wherever it
sits on its line. So does a `let` right after an operand on the same line.

Any other line continues the current item, and so does every line after a token
that cannot end one: `->`, `=`, `<-`, a binary or prefix operator, `if`, `then`,
`else`, `in`, `match`, `handle`. A line starting with the `then`, `else` or `with`
that an open `if`, `match` or `handle` still waits for continues it at any column.
So a step continues on a line at the
block column that starts with `else`, `then`, `|`, an operator or a closing
bracket; a binding's right-hand side may start on the next line left of the
binding; and match arms may sit in the column of the block around the `match`.
A `fn` in a class, instance or effect body that is neither at the member column nor at or
left of the declaration is rejected (`Unexpected indentation in class body`,
resp. `… instance body`, `… effect body`). A line starting with `in` never ends a `let` group; the
`in` does. A `match` is no operand, so a binary operator right after its last
arm (`|> g` in the arm column) is rejected; put the `match` in parentheses.

**Closers.** A token that closes something opened before a block closes the
block on its own line. None reaches past an enclosing bracket.

- `)`, `]`, `}`, `,` and the end of a template or interpolation close every block
  opened inside the bracket.
- A comprehension's `for`, and an `if` right after an operand in a bracket's own
  expression, not in a `do` opened inside it (a guard), close
  one-line `match` blocks above them.
- `in` closes blocks down to and including the innermost `let` group.
- `then` and `else` close the `match` blocks opened after their `if`, so in an
  arm's column they end an `if` inside the arm or one around the `match`.
- `with` after a `match` scrutinee opens the arms; `r with (f = …)` is a record
  update. The `with` after a `handle` operand is always the handler's: the
  branches open at the token after its label.
- A function body's `where` closes every block opened in the body.

Lines directly inside brackets are not compared: the lines of a bracketed
expression may sit at any column. A block opened inside the brackets, such as a
`do` lambda passed as an argument, compares its own lines as usual.

## 3. Program Structure

A source file is a sequence of top-level declarations:

1. `type`, `type alias` and `wrap` declarations (§5.6)
2. `fn` and `extern fn` declarations
3. top-level `let` declarations
4. `class` and `instance` declarations (§8.5)
5. `effect` declarations (§8.7)

Imports (below) and an optional `module` header also appear at the top of a file.

Execution starts from `main`.

At top level, `let` initializers must be pure in v0. Effectful work is expected
to be placed inside functions and triggered from `main` or other function
calls.

### Imports

A file's `module` and `import` declarations form a header block before the
first ordinary declaration. An import is one of:

```sprout
import stdlib.compiler.ast as ast          # aliased: names reached as `ast.<name>`
import stdlib.collections (Vec, vec_get)   # selective: the listed names, unqualified
```

A **selective list may span lines**. The list continues until its closing
parenthesis, however many lines that takes, and the continuation lines need no
marker:

```sprout
import stdlib.math (pi, sin,
                    cos, sqrt)
```

A `#` comment ends the scan for the line, so a parenthesis inside a trailing
comment does not extend the list. Import lists get long — a real module carries
over a hundred imports, several past 200 columns — and requiring one line made
them unformattable.

An aliased import binds the module name's **last segment** as its prefix, so
`import demo.a.b` is reached as `b.<name>`; `as` overrides that.

**The stdlib owns its top-level names.** They are the stems of the `*.sprout`
files and the names of the subdirectories directly under the stdlib root
(`math`, `list`, `fs`, `tui`, `unicode`, `prelude`, ...). `stdlib.<path>` resolves
under the stdlib root, and so does a name whose first segment is one of those
names, so `import math.int` means `stdlib.math.int` and `import string` means
`stdlib.string`. Any other name, dotted or bare, resolves under the first package
root (`--package-root`). An import keeps the spelling it was written with: `import
stdlib.math.int as m` and `import math.int as m` in one file bind one prefix to one
module, which is not a conflict, while two different modules under one prefix are.

**An import must name a file that exists.** An import with no file behind it is
rejected at its line, naming the module and the path tried — as is a name the
stdlib does not own when no package root is configured. It used to be dropped, and
the first sign was an unknown name at some later use. The stdlib root must be
listable; a build whose stdlib root cannot be read fails, naming the root.

**A short import cannot reach a package module.** Both cases are rejected at the
import line, name `stdlib.<name>` as the explicit spelling, and say to rename the
package directory to reach the package's own module:

- the short form resolves to a stdlib file, and the same relative path exists under
  the package root (`import math.int` with both `stdlib/math/int.sprout` and
  `<root>/math/int.sprout`): the two files are ambiguous, and neither wins;
- the short form names a stdlib module that does not exist, and the file exists
  under the package root (`<root>/tui/nothing.sprout`): `tui` is a stdlib name, so
  the package directory has to be renamed.

A file cannot import itself, so when the package file is the importing file
(`json.sprout` with `import json`, its directory the package root) neither case
applies and the import is the stdlib module. The two paths are compared after a
relative one is made absolute against the working directory and both are lexically
normalised. When the package root is the stdlib root there is no second file, so neither case
applies. The two roots are compared after lexical normalisation (`stdlib`, `./stdlib`
and `stdlib/` match); a symlink, or an absolute path against a relative one, is not
recognised as the same directory.

**Upgrade consequence.** A package whose root has a top-level directory or file
named like a stdlib top-level module cannot import its own modules under that name:
the import is an error. A stdlib release that adds a top-level module can make a
package fail the same way, so a package should keep its modules under a name of its
own (`myapp.util`, not `util`). Go's standard library likewise takes paths with no
dot in the first element, and its `go` command does not resolve such a path from a
network source (go.dev/ref/mod, "Module paths").

**Every listed name must be exported by the module it is listed under.** A name
that module does not export — including one it declares without `export` — is
rejected, naming both. The two cases are worded differently because the fix
differs: a declared-but-unexported name says so, and points at the declaration.
A method of an unexported class points at the class instead, since a method is
exported with its class (§8.5); an operation of an unexported effect points at the
effect, since an operation is exported with its effect (§8.7).

**A listed name is a bare name.** A parenthesised group after one — `T(..)`,
`T(C1)`, and the same spellings with a space before the group — is rejected. `(..)` is declaration-side (§5.6.1), and naming a type
already imports its constructors, so the group is both invalid and redundant.
Naming a class likewise imports its methods; a method may also be named alone, and
a whole-module import reaches one as `alias.method`. Naming an effect likewise imports
its operations (§8.7).
The rejection is stated because the alternative was silence: the list scan ended
at the group's closing parenthesis, so every name after it was dropped, and a
bare use of a dropped name resolved to whatever else was in scope.

**One unqualified name is bound at most once per file.** Two imports that bind
the same name to two different symbols are rejected; binding the *same* symbol
twice is not an error, so listing a name twice, or reaching it by two routes,
stays legal. The rule covers names that appear in no import list: importing a type
by name brings the type's constructors with it when its declaration exports them with
`(..)` (§5.6.1), so importing two such types whose constructors share a name collides;
an abstract type's constructors do not come along. Two whole-module imports sharing a prefix
collide the same way — `import demo.a` beside `import other.a` — and `as`
resolves it.

Both rules exist because the failure was silent. An unexported name bound
nothing, so an import line outlived the declaration it named; and a name bound
twice kept the last binding, so which symbol a bare name meant depended on import
order, with the only symptom a type error elsewhere naming neither import.

**An import is the only way to reach another module.** A compiled program is one
flat namespace in which every symbol is named `<module>.<name>`, exported or not;
writing such a name in source is rejected, whether or not the module is imported
and whether or not the name is exported:

```sprout
import demo.sealed as sealed

sealed.unseal(v)            # the only spelling
demo.sealed.unseal(v)       # rejected: a canonical name, not a path
```

Without this, a name that `export` or `(..)` deliberately withheld was reachable
by anyone who knew the convention, and visibility was advisory. Haskell and Go
draw the line in the same place — a qualified name is legal only through an
import, and only for an exported symbol. Rust, Java and OCaml instead admit a
full path but check visibility along it; Sprout's alias-based imports make the
first rule the coherent one, and admitting paths later would be additive.

The short form of a stdlib name is a canonical name too: after `import math.int`,
`math.int.product(xs)` is rejected exactly as `stdlib.math.int.product(xs)` is. Write
`int.product(xs)`. A short form whose head is an import alias is read through that
alias, not as a canonical name: after `import stdlib.string as string`, `string.helper`
for a `helper` the module does not export is an unknown name, not a canonical-name error.

This is a rule about spelling, applied before visibility: the diagnostic names
the module to import rather than discussing exports. A dotted name that is *not*
a canonical name is untouched, so field-access chains (`opts.look.normal`,
§5.6.4) are unaffected.

### 3.1 Prelude scope

**The prelude is available in every file, unconditionally.** Its declarations are
prepended to every bundle. Rationale and migration: `docs/prelude-scope-v0.md`.

What is in scope from every file is asymmetric:

- the prelude's **exported** `fn` and `let` names;
- **all** its type names, with or without `(..)`;
- the **constructors** of each type whose declaration carries `(..)`: `Maybe`, `List`,
  `Result`, `TemplatePart`, `StringTemplate`, `DivByZero`, `IntRange` and `ControlFlow`,
  so `Just`, `Cons` and `Ok` are usable unqualified in any file. The prelude is prepended
  rather than imported, so no export list filters it; `(..)` is read per name, as §5.6.1
  reads it for a module. `Vec`, `Dict`, `Set` and `ListBuilder` are declared without it, and
  their constructors are private to the prelude;
- its externs, which are outside the module system (§ Externs).

An **unexported** prelude `fn` or `let` is private to the prelude, except that a stdlib
module listed for that name in the compiler's grant list (`source.prelude_internal_users`,
(module, name) pairs by module name) may name it. Naming it from any other module, bare or
as `prelude.<name>`, is an error: `` `<name>` is private to the prelude``. A top-level
declaration or a local binder of the same name shadows it as usual. The rule binds source text only: every name the compiler writes after bundling
(deriving's `eq`, `to_string` and `compare`; desugarings) is exported.

A **constructor of a prelude type declared without `(..)`** is private to the prelude in
the same way. Naming it from any other module, to construct or in a pattern, bare or as
`prelude.<Name>`, is an error: `` the constructor `DictBin` is private to the prelude: `Dict` is declared without `(..)` ``.
The message names the type the constructor belongs to, which for `Dict` (constructors `DictTip` and `DictBin`)
and `Set` (a `wrap`, constructor `Set`) is not always the constructor's own name.
The type's name stays in scope, in a type position and as `prelude.<Name>`. A top-level
declaration or an import that declares the same name shadows it as usual.
The rule binds source text only: the constructors the compiler writes (`Just` and
`Nothing` from deriving, `Break` and `Continue` from `try`, `StringTemplate` parts) belong
to open types. Of the stdlib, only `stdlib.linvec` may write a sealed constructor, and only
`Vec`'s: the compiler lists (module, type) pairs by module name, and `stdlib.*` is reserved for
files under the stdlib root.

The consequence for a library author is that a prelude type declared without `(..)`
is **abstract**: only the prelude (and, for `Vec`, `stdlib.linvec`) can build one or take it
apart, so an invariant its representation carries, as `ListBuilder` holds its elements
reversed, is enforced and not only documented. ([prelude-sealing-v0.md](prelude-sealing-v0.md).)

**A `module` header is required on any imported file; only the entry file may omit
it.** An imported file without one is rejected at bundle time, naming the file.

A headerless entry file receives a compiler-synthesised module name, so its
declarations are qualified like any other module's and may freely **shadow**
prelude names:

```sprout
type Maybe a deriving (ToString) =   # shadows the prelude's Maybe
  | Nothing
  | Just a

fn main() -> Unit !{IO} = print(Just(3))   # prints `Just(3)`
```

The synthesised name is never shown to a user. In rendered values this needs no
special rule: constructors render unqualified whatever their module (§8.5
`ToString` instances), so the synthetic name drops out with every other module
prefix. Diagnostics do keep real module prefixes, so there the synthetic name is
removed specifically. It is also unwritable — it begins with `$`, which no Sprout
identifier may contain (§2) — so no source file can declare a module that
collides with it.

**Built-in syntax means the prelude's names.** String templates, `Vec` literals and
comprehensions are defined in terms of prelude functions (`to_string`,
`vec_from_list`, …), and no local of the same name changes them: a parameter named
`to_string` is not what `` `${n}` `` calls. This is the Haskell Report's rule, the
opposite of GHC's `RebindableSyntax`. List and dict literals, list patterns and
`>>`/`<<` are the exception, listed below.

**`prelude.X` names the prelude's own `X`**, in an expression, a pattern or a type,
whatever the file declares or imports:

```sprout
type Step = Continue | Stop          # this file's own Continue

type Box a = Full a | Empty

instance Propagate Box
  fn branch(value: Box a) -> ControlFlow (Box b) a where linear a, linear b =
    match value with
    | Full v -> prelude.Continue(v)  # the prelude's
    | Empty -> Break(Empty)
```

A local, an import alias or a top-level value named `prelude` takes precedence, in
every position, as for any dotted head. `prelude.X` where the prelude has no `X` is
an unknown name. A compile resolves `prelude.X` and keeps locals off the names the
compiler writes (prelude values, externs, and names starting with `__`);
checking one module on its own, without the rest of the program, does neither yet.
Rationale: `docs/prelude-name-identity-v0.md`.

Shadowing has two known limits, both because the construct resolves by
*unqualified* name:

- A redefined type cannot be bound with `<-`: do notation picks the monad family by
  bare name.
- List and dict literals, list patterns and `>>`/`<<` are built from the bare names
  `Cons`, `Nil`, `dict_empty`, `dict_set`, `rcompose` and `lcompose`. A file's own
  declaration of one of them, or a local named like one of the four lowercase names
  (a local cannot be capitalised, §5.3), is what they use.

Both predate this rule and apply equally to a named module; use `no_prelude`
for a file that needs either. A class method is qualified like a function (§8.5),
so a method named like a prelude function is not what built-in syntax calls.

#### The `no_prelude` opt-out

A file whose header block contains the bare line `no_prelude` receives no
prelude. It is a header line, like `module` and `import`, and so must appear
before the first ordinary declaration; the whole line must be the directive.

```sprout
no_prelude

fn twice(n: Int) -> Int = n + n
```

A `no_prelude` file keeps its declarations **unqualified** — there is no prelude
to be shadowed, and staying bare is what makes the two limits above go away.

The opt-out is whole-file. Selective hiding (`hiding(null)`) is not provided.

A `no_prelude` file gets nothing from the prelude: no types, classes, functions or
externs. The built-in types (`Int`, `String`, …) remain. It declares the externs it uses itself (§"Externs are outside the module
system"), as in

```sprout
no_prelude

extern fn print_str(s: String) -> Unit !{IO}

fn main() -> Unit !{IO} = print_str("hi")
```

Naming anything it did not declare, a prelude function, type, class or extern, is an
`Unknown variable` error from the typechecker, reported with a source position.

The compiler trusts a declared extern's signature as written. It does not check it against the C
function, so a wrong declaration (`extern fn str_len(s: String) -> String`) compiles and
misbehaves at run time; `scripts/check_extern_abi.sh` compares a program's declarations with its
C files and headers. Copy the signature from `stdlib/prelude.sprout`.

With no prelude types, classes or instances, the file's own `Maybe`, `Cons`/`Nil` and
`class` declarations have nothing to collide with. Two consequences follow from the same
rule: `++` resolves through the `Semigroup` class and is therefore unavailable (declare
and use `str_concat`), and a `` `${…}` `` template lowers to `string_concat_many` and
`to_string`, which a declared extern does not supply. `examples/no_prelude_core.sprout` is
a complete program written this way.

### Externs are outside the module system

An `extern fn` declaration is **not a qualifiable name**. It is never qualified
and never renamed, and it never enters a module's exported set. It resolves by
its **bare name**, like a linker symbol. What a module controls is whether other
modules may reach it:

- An extern is **private** to its declaring module unless the declaration is
  written `export extern fn`. A private extern may be called only from a module
  that declares it. A reference from any other module is a compile error that
  names the declaring module and the fix, as in
  `vector_mutset` is private to `stdlib.mutable`. Mark it `export extern fn`
  there, or declare it in this module. When several modules declare it privately,
  the error names the first in bundle order, where a module's imports come before it.
- Exportedness is decided per **name** across the build. An extern is exported if
  any module that declares it writes `export extern fn`. The prelude follows the same
  rule: its externs are exported only where it writes `export`. One module's private
  redeclaration cannot hide another module's exported extern from a third.
- A prelude extern written without `export` is also reachable from every module under the
  stdlib root, the standard library's own modules, and from no other. The reference from
  an application or a package module is a compile error that names the replacement where
  there is one, as in
  `str_find` is private to the prelude; use `string.find` from `stdlib.string`.
  An extern whose signature writes `local` (below) is not reachable this way.
- `module stdlib` and `module stdlib.<name>` are **reserved**. A file outside the stdlib
  root that declares one, whether the entry or an imported package module, is a compile
  error, so a header alone does not give a file the stdlib's access, or `unsafe_pure` (§6).
  Paths are compared lexically, so an entry file spelled relative to an absolute root also
  counts when it ends in the root's directory name and the path its module name gives
  (`stdlib/compiler/token.sprout` for `stdlib.compiler.token`). A file deliberately placed at
  such a path is not defended against (a non-goal, `docs/unsafe-primitives-v0.md`).
- An **exported** extern is reachable by its bare name from anywhere its declaring
  module is part of the build. Importing the module — under any alias, or
  selectively for some unrelated name — is what puts it there.
- A selective import list has no bearing on an extern either way. Naming one is
  accepted and does nothing; omitting one does not hide it. Given
  `export extern fn raw_read` and `export fn read_text` in a module `m`, both
  `import m (raw_read)` and `import m (read_text)` compile, and under either
  one a bare `raw_read(…)` call resolves.
- **Exception:** an extern whose signature writes `local` anywhere — a
  parameter, or an arrow inside a parameter or return type, including through a
  type alias or the fields of a sum type, record or `wrap` it names — stays
  private whether or not `export` is written, and `export` on one is a compile
  error. Its `local` is a promise the compiler cannot check, kept only by that
  module's own callers.
- Several modules may declare the same extern only with the **same signature**
  (types, parameter modes and effects, up to renaming of type variables);
  otherwise it is a compile error. Each module's own declaration is its own, so
  a module that declares an extern itself may always call it, exported or not.

Privacy does not stop a module from declaring another module's private extern
itself, with the same signature, and calling it. That is deliberate FFI, visible
in the source. Gating the declaration is not part of this rule, except for `unsafe_pure` (§6),
`double_sqrt` (§8.1.1) and the `stdlib.foreign` intrinsics. Those are compiler intrinsics lowered
inline by name, so a declaration of one outside its module, with whatever signature, would be
trusted: it is a compile error that names the declaring module. The `stdlib.foreign`
intrinsics are the peeks (`unsafe_peek_*`), the pokes (`unsafe_poke_*`), `unsafe_copy`,
`unsafe_fill`, `c_callback`, `c_listener`, `c_closure_slot`, `c_closure_set`, `c_closure_replace`,
`c_handle_new`, `c_handle_get`, `c_handle_free`, `c_handle_live` and the lend `unsafe_lend_bytes`, which is never exported, so `export` on
its declaration is a compile error whatever its signature says about `local`.

An extern argument or result crosses to C in the class of its type. A `Double`, or a `wrap` or
`type alias` that stands for one, is a C `double`. A `Unit` result, through the same, is a C
`void`; a `Unit` parameter is an `i64`. The abstract `wrap`s of `stdlib.foreign` name the other C
scalars: `F32` is a C `float`; `I8`, `I16`, `I32` are `int8_t`, `int16_t`, `int32_t` and `U8`, `U16`,
`U32` the unsigned ones. A type that stands for one of them, through any `wrap` or `type alias`, has its
class: resolution stops at the boundary type and does not go on to the `Double` or `Int` it wraps.
Only the canonical `stdlib.foreign` names count; a type of the same name in another module is an
`i64`. The caller extends a narrow integer argument (`signext` or `zeroext`) and extends a narrow
result itself, from its own width, so the bits C leaves above it never reach Sprout. An integer
type holds its range wherever it is: `u8(300)` is a runtime error, `u8_wrapping(300)` is 44, and
the constructors of the `wrap`s are not exported. An `F32` stores a `Double`; the call rounds it to
the nearest `float`, and one C returns is exact. Every other type is an `i64` at run time. On a 64-bit target that has a pointer's size and register class, so a `stdlib.foreign.Ptr` (a `wrap` of
`Int`) crosses to C as a `void*`. A `Double` or boundary type nested in another type (`Vector Double`,
a function type) is a heap value, so an `i64`. `Bool` and `Char` stay `i64`: a C `bool` result is
declared `U8`. 32-bit targets are not supported. The compiler does not check
that the C function takes the types declared; `just extern-abi-check` does, for the C files it is
given.

An `extern fn` may take or return an extern type (§5.6.4) by value. With a target it can be called:
the compiler classifies the signature for the C ABI of `--target` (x86-64 and arm64 on Linux, macOS
and Windows), and every route to the extern (a call, a use as a value, a CPR worker) goes through one
generated shim (the record shim, or the flat shim when a record literal is passed, both built by one builder) that copies each struct argument's fields into C layout, calls the extern with the
struct passed as that ABI says, and builds the result record from the struct C returns
(`docs/c-structs-v0.md` §4.5). The fields convert as an `extern fn` scalar does: a narrow integer
field is truncated on the way in and extended from its own width on the way out, an `F32` field is
rounded to a `float` and widened back. A struct extern the program does not reference is dead code
and is dropped. The module then references the marker symbol of the ABI it was classified for, so an
object classified for another ABI does not link. With no usable target a reference to a struct
extern is a compile error from code generation: ``by-value struct `V` in `f` needs `--target` `` with
none, and ``target `t` is not one of the supported C ABIs`` for a triple that is not x86-64 or arm64
on Linux, macOS or Windows; `--phase check`, the LSP and the IDE give no error. One that is kept
without being referenced (`--declare-all-externs`, or a program with no `main`) is classified and
declared with its types the same way.

**C callbacks.** `c_callback(f)` (`stdlib.foreign`, a compiler intrinsic) is the C function pointer
of the top-level function `f`, a `Ptr Const Unit` (`docs/c-callbacks-v0.md`). It is a call, not a
value: `let g = c_callback` is a compile error. It takes a function by name, and the checker holds
`f` to what C can call, each rule a compile error reported at the call:

- `f` is a top-level `fn`, not a lambda, a local or parameter, a constructor, an extern, a class
  method or a partial application: `c_callback needs a top-level function name`. It is not the
  entry's `main`: `` `main` cannot be a C callback ``.
- Every parameter and the result are annotated: ``c_callback `f`: parameter `x` needs a C type
  annotation`` / ``c_callback `f`: the result needs a C type annotation``.
- The signature is monomorphic, with no type variable and no `where` constraint: ``c_callback `f` is
  generic: a C callback needs concrete types``.
- Each parameter, and the result, has a type an extern type's field may have (`Int`, `Double`, a
  `stdlib.foreign` scalar or `Ptr`, an extern type by value, through an alias or a non-linear
  `wrap`), but not a `wrap` of an extern type, as for an `extern fn`; the result may also be `Unit`
  (C `void`). A `Bool`, `Char`, `String`, other heap type, tuple, function, `Unit` parameter or
  linear `wrap` is rejected with the extern-type field's message and its hint
  (``c_callback `f`: parameter `x` has type `Bool`, which C cannot hold; use `U8` ``).
- The declared effect row is empty or `{IO}`: ``c_callback `f` has effect `{E}`; a C callback may only
  have `{IO}` ``.

`c_callback(f)` has `f`'s effect row, so a pure function cannot take the pointer of an `{IO}`
callback (the ordinary "performs IO but is declared pure" error). `local` and `once` need no rule
of their own: they apply only to function-typed parameters, which the type rule rejects.

The pointer is that of a thunk with the C signature of `f`: it converts the arguments as an extern
result is converted (a narrow integer extended from its own width, an `F32` widened) and the result
as an extern argument is (truncated, rounded to `float`), and is valid for the life of the process.
A by-value struct parameter or result (an extern type, through an alias too) is passed in the
registers or memory the target C ABI uses, as for an `extern fn`: it needs `--target`, and a struct
position with no target or an unsupported one is the extern's own error (``by-value struct `V` in
`f` needs `--target` ``), naming the first struct position, parameters left to right and then the
result, and `f` without its module. The callback receives each struct as a record built from C's copy;
a struct result is written back into C's return slot. A callback with only scalar and `Ptr` positions
needs no target. At run time
the callback runs on the stack of the task whose foreign call C is in. A runtime operation that may
park the task stops the program inside a callback, even when it would not have parked, with
``runtime error: callback cannot park: `op` `` and exit status 1; `op` is the runtime function's name,
without a leading `__`. They are:
- the scheduler: `chan_send`, `chan_recv`, `chan_select`, `task_await`, `task_sleep`, `task_yield`,
  `scope_join` (the join that ends every `with_scope`) and `await_deadline` (the deadline await of
  `with_timeout`);
- the sockets: `tcp_accept` (`accept`), `tcp_connect`, `tcp_read_exact` (`read_exact`), `tcp_write`
  and `tcp_write_all` (`write_all`);
- `http_request` and `proc_run_raw` (`proc_run` and its variants);
- three that park only for a positive wait and trap only for one: `tcp_wait` (the deadline forms of
  socket reads and writes), `tcp_write_all_timeout` (`write_all_timeout`) and `term_read_avail`
  (the terminal input wait, `read_avail`);
- `c_listener_wait`, on entry whatever `ms` is and whether or not a call is queued, so the trap does
  not depend on the state of the queue (`c_listener_poll` never parks, but runs `f`, and `f` traps
  if it parks).

The calls that never park run normally: `try_accept` (`tcp_accept` with `park` false), `read_some`,
`write_some`, the three above with a wait of zero or less, and `with_timeout` with `ms <= 0`, which
returns `Expired` without running its body. A parking entry missing from this list is still stopped,
at the park itself, and then `op` is `park`. A panic or other runtime failure
inside a callback flushes standard output and error, restores the terminal and leaves through
`_Exit(1)`. C calling the
callback from a thread the runtime did not start prints ``runtime error: callback called from a
thread the runtime did not start; a callback C calls from its own threads needs `c_listener` `` and
exits with status 70.

**C value handles.** A Sprout value reaches a callback through a handle, a number that fits a
`void*` and names a slot of a runtime table (`docs/c-handles-v0.md`). `stdlib.foreign` exports the
phantom `CHandle a`, `CHandleError = Stale | WrongType`, and four compiler intrinsics, all `!{IO}`:

- `c_handle_new(v: a) -> Ptr Const (CHandle a)` stores `v` and keeps it, and what it reaches, alive
  across any number of collections until it is freed. `cast_ptr` turns the handle into the binding's
  pointer type; the number is never peeked or poked, and `0` is never one.
- `c_handle_get(p: Ptr m (CHandle a)) -> Result CHandleError a` reads it back. A freed, forged or
  other-kind number is `Err Stale`; a live handle made at another type is `Err WrongType`.
- `c_handle_free(p: Ptr m (CHandle a)) -> Result CHandleError Unit` frees by pointer, in a callback
  too. A second free is `Err Stale`; a wrong-typed one is `Err WrongType` and frees nothing.
- `c_handle_live() -> Int` counts the live handles, so a test can assert none leaked.

A handle's type is exact: its key is the type's canonical name and arguments, with each function
parameter's ownership and each closed effect row, so `T -> U` and `borrowing T -> U`, or a pure and
an `!{IO}` function, are two types. An alias is its expansion; two modules' same-named types are two.
`c_handle_new` keys the type the result names, so a pure function stored where the pointer says
`!{IO}` is an `!{IO}` handle. The reader names the exact stored type, through an annotated helper
if need be. These rules are compile errors, reported at the call once the enclosing function is solved:

- `a` is ground: no type variable, skolem or open effect row, so no generic code calls the three
  (``c_handle_new: the value's type `List t` is not concrete; give it a type with an annotated
  helper``; for get and free, ``the handle's type `a` is not concrete; name it in the pointer's
  annotation``, `a` being the name the signature wrote and `t` a variable it did not).
- `a` is not linear (``c_handle_new: the value's type `File` is linear; C may call back any number
  of times``; the same for get and free).
- The three are calls, not values: ``c_handle_new is no value: call it as `c_handle_new(v)` ``, and
  likewise `c_handle_get(p)` and `c_handle_free(p)`. `c_handle_live` is an ordinary function.
- The target has 64-bit pointers (``c_handle_new needs 64-bit pointers: target `i686-…` has narrower
  ones``, for each of the four); a handle `(generation << 32) | index` does not fit a 32-bit `void*`.
  A triple the compiler cannot read counts as 32-bit only when its architecture or environment
  names a 32-bit one (`i686`, `armv7`, `wasm32`, `nvptx`, an `x32` or `n32` ABI), in any case.

A handle is not a capability: a forged number that equals a live handle of the right type reads it.
`c_handle_get` returns an `i128` as the unboxed-result externs do, which Windows x64 returns
differently; the runtime does not link there yet.

**C listeners.** A C library may call back from threads of its own: a pool, an audio thread, a signal
helper. `c_listener(f, capacity)` (`stdlib.foreign`, a compiler intrinsic, `!{IO}`) returns a
`CListener` whose `c_listener_fn(l)` is a C function pointer any thread may call. The call is queued
(arguments copied, nothing of Sprout run on the calling thread) and the program runs `f` later, on its
own task, in `c_listener_poll` or `c_listener_wait` (`docs/c-listeners-v0.md`). `stdlib.foreign`
exports:

- `type linear CListener`, closed exactly once; `CListenerStop`, a plain copyable token;
  `CListenerError = ListenerBusy | ListenerCapacity Int | ListenerResources`;
  `CWait = WaitRan Int | WaitTimedOut | WaitStopped` (prefixed: `stdlib.task.TaskStatus` has a
  `TimedOut`); `CListenerClosed = (dropped: Int, refused: Int, late: Int)`.
- `c_listener(f, capacity) -> Result CListenerError CListener !{IO}`. `f` meets every rule of
  `c_callback` above, and two more, each a compile error at the call: the result is `Unit` (``c_listener
  `f`: the result must be `Unit`; C gets nothing back from a listener``) and no parameter is a struct
  by value (``c_listener `f`: parameter `v` is a struct by value; a listener takes scalars and
  pointers``). A parameter holding a pointer is the library's, valid for the duration of the C call
  only: the queued call runs later, so `f` may not read through it unless the library keeps it alive.
  It is a call, not a value (``c_listener is not a value: call it as `c_listener(f, capacity)` ``).
  `capacity` below 1, or above 2^32, is `Err(ListenerCapacity capacity)`; a failed allocation or pipe is
  `Err ListenerResources`.
- One listener per function is open at a time: a second `c_listener(f, ..)` is `Err ListenerBusy`
  until the first is closed. Every open and close starts a new generation, which `CListenerStop`
  carries. A call made for one open that arrives after the next open of the same function runs under
  the next, so a program that reopens gives each round its own value handle as userdata and frees it
  at close (`c_handle_get` then answers `Err Stale` to the late call).
- `c_listener_fn(l: borrowing CListener) -> Ptr Const Unit`: the thunk's address, the same for every
  listener of `f`. A thread that calls it before the first open, or after the close, is counted in
  `c_listener_unheard() -> Int !{IO}`, never run.
- `c_listener_poll(l: borrowing CListener) -> Int !{IO}` runs the calls queued when it starts, oldest
  first, without parking, and returns how many ran; calls queued while `f` runs wait for the next
  entry. `c_listener_wait(l: borrowing CListener, ms: Int) -> CWait !{IO}` does the same; with none
  queued it parks until a call arrives, the listener is stopped or `ms` milliseconds pass, then runs
  what is queued. `WaitRan n` for `n > 0` calls run, `WaitStopped` once stopped with nothing queued,
  else `WaitTimedOut`. A timeout never leaves a queued call unrun, and `ms <= 0` never parks. Calls
  of one listener run in the order they arrived, so each thread's calls run in its own order; there is
  no order across two listeners.
- `c_listener_stopper(l: borrowing CListener) -> CListenerStop` and `c_listener_stop(t) -> Unit
  !{IO}`: the stop, from any task, makes every later call count as late and wakes a waiter; calls
  queued before it still run. A token whose listener was closed does nothing. A drain that another
  task must end is stopped, not cancelled: a cancelled task that holds the `CListener` loses it, and
  the function stays busy for the rest of the process.
- `c_listener_close(l: CListener) -> CListenerClosed !{IO}` stops the listener if no one did, frees
  its queue and pipe and returns the calls still queued and not run (`dropped`), the calls refused
  for a full queue (`refused`) and the calls that arrived after the stop (`late`). It never parks and
  runs no user code. The function's state block stays for the life of the process, so a stale
  `CListenerStop` and a late post are safe. `c_listener_refused(l)` and `c_listener_late(l)` read
  the last two while open.
- `f` runs inside `poll` and `wait`, on the caller's task. Called from inside a `c_callback` it runs at
  callback depth, so a `f` that parks traps there (``runtime error: callback cannot park: `op` ``), and
  `c_listener_wait` itself traps on entry. `wait` parks through the poller, so it returns only once the
  scheduler reaches the poller: while another task loops on `task_yield` a parked `wait` is not
  woken and its deadline does not fire, and `poll`, which never parks, is the entry that works there.
- A call made when the runtime thread is itself inside a foreign call (a C function that calls the
  pointer directly) is queued too, not run in place.
- At process exit queued calls are not run. A foreign thread posting while the process exits is the C
  library's to stop first.

**C closures.** A C API that takes a function pointer and no userdata (`qsort`, a process-wide hook)
cannot reach program state through `c_callback`. A *closure slot* is a top-level `let` that gives one
C function pointer a Sprout closure to run, which the program installs, replaces and clears
(`docs/c-closures-v0.md`):

```
let near_slot: CClosureSlot (Ptr Const I32 -> Ptr Const I32 -> I32 !{IO}) = c_closure_slot()
```

`stdlib.foreign` exports `CClosureSlot t` (copyable; `t` is the slot's C signature as a function
type), `CClosureError = SlotBusy` and:

- `c_closure_slot() -> CClosureSlot t`, a compiler intrinsic that is the whole initializer of a
  top-level `let` (``c_closure_slot needs a top-level `let` of its own``). The `let` is annotated, or
  rejected by the value restriction (§5.2). Its type must be a function type whose parameters and
  result are what a `c_callback` parameter may be, structs by value included (a struct needs
  `--target`), with no parameter mode, and each arrow's effect row empty or `{IO}`: ``closure slot
  `near_slot`: parameter 1 has type `String`, which C cannot hold; use `Ptr` ``, ``closure slot
  `near_slot`: parameter 1 is `borrowing`; C passes plain values``, ``closure slot `near_slot` has
  effect `{Async}`; a C closure may only have `{IO}` ``. A slot nothing refers to is dropped with its
  word and thunk.
- `c_closure_set(s, f) -> Result CClosureError Unit !{IO}` stores `f` in an empty slot, else
  `Err SlotBusy`; `c_closure_replace(s, f) -> Maybe t !{IO}` stores `f` and answers the closure it
  displaced; `c_closure_clear(s) -> Unit !{IO}` empties the slot, `c_closure_held(s) -> Bool !{IO}`
  says whether it is full and `c_closure_fn(s) -> Ptr Const Unit !{IO}` is the pointer C calls, the
  same for the life of the slot. A pure `f` is accepted where the slot's arrows say `!{IO}`. The slot's
  type is concrete at each install (``c_closure_set: the slot's type `t` is not concrete; give the
  helper a slot of one signature``). The three intrinsics are calls, not values (``c_closure_set is
  not a value: call it as `c_closure_set(s, f)` ``).
- The slot holds the closure until it is cleared or replaced, so a closure nothing else refers to
  stays alive. A Sprout function type does not fix a closure's arity (`\(x, y) -> e` and
  `\x -> \y -> e` share one type), so an install checks `f` takes the C arity per call: at compile
  time for a lambda, a top-level function or a `_` partial written at the call (``closure slot
  `near_slot` takes 2 arguments per call; this function takes 1: write `\(a, b) -> …` ``), else at
  run time with the standard arity message, which is a failure on the callback path when the
  install runs inside a callback. C calling a slot's pointer while it is empty stops the process
  (``runtime error: C called an empty closure slot `near_slot` ``). The thunk is a callback in
  every other respect: it stops a foreign thread, and a parking operation in the closure stops the
  program.

The consequence for diagnostics is worth stating plainly, because it differs from
the rule for type names above: a missing import for an extern produces **no
import-related error**. Nothing checks value references against the import graph,
so, for an exported extern, the failure surfaces later and elsewhere — as
`Unknown variable` from the typechecker, or as an undefined symbol at link
time.

Where a builtin is declared therefore decides whether a program can reach it.
The governing rule:

> An extern is declared in the prelude if the prelude's own code calls it, if it
> is a hardcoded compiler intrinsic, or if it is language core. Otherwise it is
> declared in the module that owns its surface — but only if that module is a
> **leaf**, or one its consumers would import anyway.

**The leaf qualifier no longer has a cost basis.** It was normative rather than
stylistic because there was no cross-module dead-code elimination — importing a
module emitted every definition in it and in everything it imported, called or
not — so homing an extern in a module its consumers did not otherwise want made
every one of them carry that module's whole body. That stopped being true on
2026-08-27: `dce.elim_unreachable` drops every declaration the entry point cannot
reach, so an unused import contributes nothing. The measurement that made the
qualifier normative, 247 extra lines of IR for one `env_get` in `stdlib.process`,
no longer reproduces.

The qualifier is left in the rule above pending a decision to remove it, because
repealing a normative rule is a design change rather than a correction. Tracked
in `BACKLOG.md` on the closed cross-module-DCE item.

## 4. Types

Built-in types:

- `Int`
- `Double`
- `Bool`
- `String`
- `Char`
- `Unit`
- `Bytes`

`Int` is a machine word integer; `Double` is an IEEE 754 double-precision float
(§4.1). A `Char` is a Unicode scalar value: a code point from 0 to 0x10FFFF, surrogates
(0xD800 to 0xDFFF) excluded. `char_from_codepoint` rejects any other value, so every `Char`
encodes to valid UTF-8; `Char` 0 is a valid `Char` but cannot be in a `String`. A `String` value is always valid UTF-8 and contains no NUL byte. `Bytes` is an immutable byte string with no encoding invariant; its operations are in `stdlib.bytes`. Builtins
that construct a `String` from raw external bytes (e.g. `bytes.to_string`) validate the
input and report malformed content through their error channel rather than
producing an invalid `String`. The process arguments, the environment and a
terminal line arrive as `Bytes` (`argv_get_bytes`, `env_get_bytes`,
`term_read_line_bytes`); their `String` forms (`argv.get`, `argv.all`, `env.get`,
`terminal.term_read_line`) decode with `bytes.to_string` and answer
`Err Utf8Error` for input that is not valid UTF-8, with the outer `Result`
reporting validity and the inner `Maybe` presence. Nothing stops a program at
startup over a bad argument; the program decides what to do with the `Err`.

Effect annotations are attached to function types rather than encoded as an
ordinary type constructor.

Type forms:

- Type variable: `a`, `b`, `t`
- Function type: `a -> b`
- Effectful function type: `a -> b !{IO}`, or over declared effects (§8.7) `a -> b !{Gfx}`,
  `a -> b !{IO, Gfx}`
- Restricted effect-polymorphic function type: `a -> b !{e}`
- Parameterized type: `Maybe a`, `Result e a`
- Tuple type: `(a, b, c)`

For this v0 milestone, an effect annotation is one of:

- a closed row of labels: `!{IO}`, a declared effect (`!{Gfx}`, §8.7), or several
  distinct labels (`!{IO, Gfx}`)
- pure: `!{}`, or an omitted annotation where the declaration writes a return type
  (§7 rule 8)
- a single effect variable: `!{e}`

A label beside a variable (`!{IO, e}`) and two variables in one row (`!{e, f}`) are
rejected, as is a signature that names more than one effect variable anywhere (§7
rule 9).

**Type names must resolve.** A type name written in any type position — a
parameter or return annotation, a constructor field, a record field, an alias
right-hand side, a constraint, a lambda parameter — must name a type or class
that is *in scope at that point*: declared in the same module, brought in by an
import, or supplied by the prelude. A name that resolves to nothing is an error
reported at the declaration that writes it. It is **not** admitted as a fresh
opaque type.

A lowercase name in a type position is a type variable and is always in scope;
this rule concerns uppercase names only. The qualified spelling is subject to the
same rule: `mod.Name` must name an exported type of a module imported under the
alias `mod`.

The distinction that makes this worth stating is between *declared somewhere* and
*in scope here*. A type exported by a module that the current module imports
**for some other name** is not in scope: importing `mod (make)` does not bring
`mod.T` into scope, and writing bare `T` is an error even though `mod.T` exists.
Where the compiler can identify a module exporting a matching name, the
diagnostic says which one.

Type inference:

- Let-bound values are inferred.
- Ordinary function parameters and returns may be inferred.
- Explicit annotations are still allowed wherever they improve readability or diagnostics.
- Recursive declarations should infer when constraints are sufficient, but annotations may still be required in difficult or ambiguous cases.

### 4.1 `Double`

`Double` is IEEE 754 binary64.

- **Literals.** A decimal digit run, `.`, and a decimal digit run: `3.14`, `0.5`,
  `100.0`. Both runs are required, so `.5` and `5.` are not `Double` literals. There
  is no exponent form (`1.5e3`), no hexadecimal form and no digit separator. A
  literal denotes the `Double` nearest its decimal value. It carries no sign: `-1.5`
  is negation (§5.3b) applied to `1.5`. A literal too large for `Double`, or nonzero
  but too small to be represented, is rejected at compile time.
- **Arithmetic.** `+` `-` `*` `/` take two operands of one type, `Int` or `Double`,
  and give that type. On `Double` they are the IEEE 754 operations, rounded to
  nearest, and never panic: overflow gives `±inf`, and `0.0 / 0.0` gives NaN. There
  is no `%` operator.
- **No implicit conversion.** `1 + 1.5` is a type error. `to_double : Int -> Double`
  converts to the nearest `Double`; `stdlib.math.to_int : Double -> Maybe Int`
  truncates toward zero and gives `Nothing` for NaN or a value outside `Int`.
- **Defaulting.** An operand whose type nothing else fixes is `Int`: `fn twice(x) =
  x + x` has type `Int -> Int`, so `twice(1.5)` is a type error. Annotate the
  parameter to get `Double`.
- **Comparison.** The operators `==` `!=` `<` `<=` `>` `>=` are the IEEE 754 ordered
  comparisons, false whenever an operand is NaN. The `Eq` and `Ord` instances give a
  total order instead, with NaN equal to itself and above every number (§8.5, *`Eq`
  and `Ord` on `Double`*).
- **Text.** `to_string` gives a decimal of 15 to 17 significant digits that reads
  back to the same value (§8.5, *`ToString` instances*). `parse_double : String ->
  Maybe Double` is correctly rounded up to 15 significant digits and at most 5 ULP
  off beyond that, so it is not an exact inverse of `to_string`.
- **Math.** `stdlib.math` holds the functions on `Double`; an out-of-domain argument
  gives NaN or `±inf` (§8.2).

## 5. Declarations and Expressions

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

### 5.5 Match expression

```sprout
match m with
| Just x -> x
| Nothing -> 0
```

Patterns are checked top-to-bottom; first match wins.

A `match` must be **exhaustive**: the branch patterns must cover every value of
the scrutinee type, or it is a compile error. Coverage is checked per field
position ("column"): a constructor is covered when, for each of its fields, the
union of the sub-patterns appearing at that position covers the field's type;
`Bool` requires both `true` and `false` (or a catch-all); `Unit` requires the
unit pattern; the unbounded scalar domains (`Int`, `String`, `Char`) are covered
only by a catch-all. Because coverage is checked one column at a time,
non-exhaustiveness that arises only from a *combination* of field values —
e.g. `(true, true) | (false, false)` on `(Bool, Bool)` — is not yet rejected in
v0 (a full usefulness matrix is future work); everything else is.

Unreachable top-level branches are a compile error when they are
shadowed by one earlier branch that covers the scrutinee's type on its own,
repeat an earlier top-level literal pattern, repeat an earlier top-level
constructor branch that already covers that constructor completely, or appear
after both `true` and `false` on a `Bool`, or after all constructors of an ADT
have already been covered. A pattern covers a type on its own when it is `_` or
a variable; `()` for `Unit`; a tuple pattern whose every element pattern covers
its element type on its own (so `(a, (b, c))` covers `(Int, (Int, Int))`); or a
constructor pattern for an ADT's only constructor whose sub-patterns each cover
their field's type on their own. `Bool`, `Int`, `String`, `Char`, type
variables and function types are covered on their own only by `_` or a
variable. "Covers completely" for a constructor is not the exhaustiveness
notion above: it means a single earlier branch whose sub-patterns each cover their
field's type, not the union of several (a union would flag a reachable `_` in
`| P(Nothing, _) | P(_, Nothing) | _`). The same holds for a tuple:
`| (true, _) | (false, _) | _` on `(Bool, Int)` is accepted. More advanced
nested-pattern subsumption is not part of the v0 contract.

Tuple expressions use comma-separated elements inside parentheses:

```sprout
(x, y, z)
```

`(x)` remains ordinary grouping, not a 1-tuple.

The unique value of `Unit` is written `()`:

```sprout
()
```

Tuple patterns are positional and arity-sensitive:

```sprout
match pair with
| (x, y) -> x
```

A tuple pattern against a value that is not a tuple of its length is a compile error naming
the value's type: "this pattern is a 2-tuple, but the value has type `Int`".

`()` is the unit pattern and matches only the `Unit` value.

**A pattern binds each name at most once.** `(a, a)` and `Pair(a, (b, a))` are
compile errors, reported at the second occurrence: "`a` is bound more than once in
this pattern; rename one, or use `_` for the one you do not read". `_` binds nothing
and may repeat. The rule holds in every pattern position: a `match` branch, a `let`
or `where` binding (§5.1, §5.2.1), a `let … else` pattern (§5.2.2), a `<-` bind
(§5.9) and a comprehension generator (§5.10). Binding one name in two scopes is not
a repeat: an inner pattern shadows an outer one (`| (a, b) -> match b with | a -> …`),
and a `do` `let` group that binds `a` in two of its bindings is sequential
(§5.2.1a).

**A pattern binds unqualified names.** A qualified lowercase name such as `m.x` is a
parse error, "`m.x` is not a binder: a name bound by a pattern is unqualified". A qualified
capitalised name stays a constructor pattern.

**A capitalised name in a pattern is a constructor.** One that is bound but is not a
constructor, such as a top-level `fn Make`, is a compile error, "`Make` is not a constructor".
A constructor written with the wrong number of fields is one too: "`Just` takes 1 field, but
this pattern gives it 0". The rule holds in every pattern position. In a lambda slot (§5.3)
that is one bare capitalised name, these two and "Unknown constructor: Acc" end with "If `Acc`
is meant as a parameter name, rename it: a parameter name starts with a lowercase letter or
`_`".

Composition operators desugar to `rcompose` and `lcompose` from the prelude:

- `f >> g` desugars to `rcompose(f, g)`, meaning `\x -> g(f(x))` — apply `f` first, then `g`
- `f << g` desugars to `lcompose(f, g)`, meaning `\x -> f(g(x))` — apply `g` first, then `f`

They associate to the right, so `f >> g >> h` means `\x -> h(g(f(x)))`.
`rcompose` and `lcompose` are first-class functions and can be passed as values.
So is the prelude's `identity(x: a) -> a where linear a`, which returns its argument,
linear or not. `map(identity, xs)` is `xs`, `filter_map(identity, xs)` drops the
`Nothing`s and `traverse(identity, xs)` is `sequence(xs)`.

The pipe operator is a binary operator that threads a value into the final
argument position of the expression on its right:

- `value |> f` means `f(value)`
- `value |> g(a, b)` means `g(a, b, value)` — with no placeholder, the piped value
  is appended as the final argument (data-last convention).
- `value |> g(a, _)` means `g(a, value)` — a `_` placeholder in the piped call
  fills at the hole's position instead of the final position (§5.3), the explicit
  way to thread a value into a non-final argument. Append and hole-fill coincide
  only when the hole is last.

It associates to the left, so `x |> f(a) |> g(b)` means `g(b, f(a, x))`.

### 5.5.1 `List` lowering in a `Vec`-expected context

A list literal `[e1, …, en]` and a list comprehension `[e for x in src]` each
normally denote a `List a`. When either appears in a position whose expected type
is `Vec a` — a function argument for a `Vec`-typed parameter, or a function/method
body whose return type is `Vec a` — the elaborator wraps it in `vec_from_list(…)`,
so it denotes a `Vec a` without an explicit conversion:

```sprout
fn takes_vec(v: Vec Int) -> Int = vec_length(v)

takes_vec([1, 2, 3])                # ≡ takes_vec(vec_from_list([1, 2, 3]))
takes_vec([x * x for x in 1..3])    # ≡ takes_vec(vec_from_list([x * x for x in 1..3]))

fn squares(n: Int) -> Vec Int = [i * i for i in 1..n]   # return position, likewise
```

The lowering is **syntax-directed**, and applies to exactly the expression forms
that are provably a `List` *before* type inference runs — today, a list literal
and a comprehension (§5.10, whose value is always a `List` whatever the generator
ranges over). A `List`-typed **variable**, or any other `List`-valued expression,
is *not* coerced and remains a type error (a pre-existing `List` vs `Vec`
mismatch): the pass has no inferred types, so it cannot tell a `List`-typed name
from a `Vec`-typed one, and wrapping unconditionally would turn the ordinary
`f(vec_empty())` into `vec_from_list(vec)`. That boundary is a soundness
requirement, not a conservatism.

The expected type propagates through `if` and `match` to the branches, so
`takes_vec(if c then [1, 2] else [])` lowers in both arms. Empty `[]` in a
`Vec`-expected context denotes an empty `Vec`. Plain `List`-expected and
inference-driven contexts are unaffected. This parallels the `StringTemplate`
lowering of §5.7 (both are context-directed lowerings).

The wrap costs exactly what writing `vec_from_list(…)` by hand costs — the `List`
is built, then walked once — so the sugar adds no runtime cost over the explicit
form. It also does not *save* the intermediate: a comprehension targeting a `Vec`
still builds cons cells first. A zero-intermediate lowering is deferred.

Rationale and prior art: `docs/coercions-and-literals-v1-draft.md` (Case A);
the comprehension extension is D8 of `docs/list-comprehensions-v0.md`.

### 5.5a Handle expression

*Specified by `docs/effect-handlers-v0.md` §4.2, §5 and §6.3. A program with a `handle`
compiles and runs (§8.7).*

```sprout
handle frame() with gfx.Gfx
| shader_load(vs, fs) -> wgpu_shader(device, vs, fs)
| frames() -> 0
```

```
HandleExpr   ::= "handle" PostfixExpr "with" QUName NEWLINE HandleBranch+
HandleBranch ::= "|" LName "(" ((LName | "_") ("," (LName | "_"))*)? ")" "->" Expr
```

A `handle` is an expression at `match`'s level (§5.5). Its branches follow the layout of match
arms (§2.1).

- **The operand is a postfix expression**, as `try`'s is (§5.9.1): a name, a field, a call or a
  parenthesised expression. Any other operand — `match`, `if`, `do`, `try`, another `handle`, a
  lambda, a prefix or infix expression — is a parse error that says to parenthesise it, and so
  is an infix operator right after the operand.
- **`with` after the operand is the handler's.** A record update is not a postfix expression, so
  `handle p with (x = 1) with Gfx` is a parse error that says to parenthesise the update:
  `handle (p with (x = 1)) with Gfx`.
- **The label** after `with` is a name, qualified or not (`Gfx`, `gfx.Gfx`), whose last
  component starts with an uppercase letter. It resolves as a label in an effect annotation does
  (§8.7); one nothing declares is the `unknown effect` error.
- **A branch** is `| op(a, b) -> expr`, or `op()` with no parameters. The operation name is
  unqualified and starts with a lowercase letter. A parameter is a plain name (§5.3): lowercase
  or `_`-led and unqualified, no pattern, no annotation. It binds in its branch's body,
  shadowing as a lambda's parameter does. A name twice in one branch is a parse error,
  reported at the second; `_` binds nothing and may repeat.
- **At least one branch** is required.
- **A `handle` is no operand.** An infix operator after the last branch is a parse error that
  says to parenthesise the `handle`, as it does after a `match`.

**Typing.**

- **The type** of `handle e with …` is `e`'s type. A return type or annotation reaches `e` as
  it reaches a branch of `if` (§5.5.1), so a list literal operand converts to a `Vec`.
- **The row** is `e`'s row without the handled label, joined with every branch body's row. It
  is settled at the end of the binding group, once every row in it is known, so the order of
  the `handle`s and of the functions does not change the answer. An instance method and a
  top-level `let` are each a group of one. A function that handles `Gfx` does not declare it; a
  label the `handle` does not cover stays, and the enclosing function declares it (§7 rule 8).
  A variable a branch performs, one a caller can fill, joins the row, so a limit on the row
  limits it. A variable the operand performs adds nothing: if it is still a variable at the end,
  the `handle` is an error below. A row that inference has merged with a parameter's row stays
  as open as that parameter, so a `handle` whose operand reaches it is the second error below.
- **Three errors**, each at the `handle`. The operand's row does not contain the label: the
  message names what the operand performs, or says it is pure. The operand's row contains an
  effect variable that counts as rigid, one the enclosing signature names or that generalisation
  would quantify: a caller could pass a function that performs the
  label for it, and the handler would catch it while the type says it reaches the caller; handle
  in the caller, or close the operand's row. An operand that lacks the label but holds such a
  variable gets this error, not the first. The `handle`'s row holds more than the place that
  uses it allows (§7 rule 8, as for a function that is passed where a narrower one is required).
- **Each branch** names one operation of the effect, binds its parameters at the types the
  operation declares for them, and sees the enclosing scope as a lambda body does. Its body
  has the operation's result type, and that type is the body's expected type as a function's
  return type is (§5.5.1): a list literal in a branch of an operation returning `Vec Int`
  converts to a `Vec`. A branch may run any number of times, interleaved with the operand. It is
  checked as a lambda at a `local` parameter that is not `once` (§5.8): it may borrow a value
  it captures, and may not consume one it did not bind; the error names the branch. A value a
  branch reads is lent for the whole `handle`, so the operand may not consume it; that error
  names the value, the branch and the `handle`. In a function that declares a `local`
  parameter, a branch may call it; a `once` parameter may not be called in a branch.
- **Every operation has exactly one branch.** An error is reported for a branch naming no
  operation of the effect (listing the effect's operations), for two branches of one
  operation (at the second), for a branch whose parameter count differs from the operation's,
  for a body whose type is not the operation's result type, and, at the `handle`, for
  operations with no branch (naming each). When several apply, they are reported in that order,
  the body types in source order.
- **`IO` has no operations**, so `handle … with IO` is an error.

**Evaluation.**

- **Which handler runs.** A call of an operation of `L` (a perform) evaluates its arguments left
  to right, then runs the branch of the innermost `handle … with L` that is active on the running
  task when the call executes. Where the call is written does not matter: a function value
  performs through the handler around the call that runs it, not the one around the place that
  made it.
- **Active.** A `handle` is active from the start of its operand until the operand returns.
  Branches run inside that extent, interleaved with the operand. A task starts with no active
  `handle`.
- **The branch's value** is the perform's value. The value of `handle e with …` is `e`'s.
- **A branch runs with the handlers that were active outside its `handle`**, so a branch that
  performs `L` reaches the next `handle` for `L` outward. When the branch returns, the handlers
  that were active at the perform are active again.

### 5.6 ADT declaration

```sprout
type Maybe a =
  | Nothing
  | Just a
```

**A type declaration's binders are distinct names.** Its binders are its parameters and, for
each constructor, that constructor's `exists` variables (below) together with those
parameters. `type T a a = | C(a)` is a compile error: "type parameter `a` of `T` is declared
more than once; rename one, or use `_` for the one you do not read". So are
`type B = | exists a a. B (a)` and `type B a = | exists a. B (a)`: "existential `a` of `B`
repeats a name already bound by the type head or an earlier `exists`; rename one". `_` binds
nothing and may repeat, as in a `fn` parameter list (§5.1): `type T _ _ = | C (Int)` is
accepted. The rule covers an ADT, a record (§5.6.4), a `wrap` (§5.6.1) and a `type alias`
(§5.6.2), and reports at the declaration. `_` is not a type: writing it where a type goes (a
field, a signature, an alias) is a compile error, "unknown type `_` in `<decl>`: nothing in scope
declares that name".

A constructor carries at most **255 fields**; exceeding it is a compile error
naming the constructor. Records share the ceiling (§5.6.4). The limit is the
width of the runtime object header's field-count byte, not a design rule; it is
far above any practical product type.

Every type name referenced in a constructor field, record field, or type alias
RHS must be either:

- A locally-declared type (in the same module bundle).
- A built-in primitive type (`Int`, `Double`, `Bool`, `String`, `Char`, `Unit`,
  `Bytes`).
  > `IntRange` was in this list until 2026-08-19. It is now an ordinary type
  > declared in the prelude (§8.3), so it satisfies the *first* bullet instead —
  > and since the prelude is unconditional (§3.1), every file has it locally
  > declared.
  >
  > Until 2026-08-20 this note described a special case for a file that received
  > no prelude: the bundler admitted the prelude's exported *type names* so a
  > signature mentioning `Maybe` would not be rejected, while `a..b` still lowered
  > to a `call i64 @range_up` with no `define` and no `declare` — invalid IR,
  > rejected by the IR parser as `error: use of undefined value '@range_up'`. The
  > admit-the-names workaround is gone with the condition that motivated it. The
  > dangling-call shape survives only behind the explicit `no_prelude` opt-out
  > (§3.1); it is NOT the extern case described above, since an extern always gets
  > a `declare` emitted and so really does survive to link time.
- A lowercase type variable (e.g. `a`, `b`) bound by the enclosing type
  declaration's parameter list.

Referencing an undeclared uppercase type name is a compile error at definition
time, in every position that writes a type: a constructor or record field, an alias
or `wrap` right-hand side, a function, lambda or `let` annotation, a class method
signature, an effect operation, an instance head and an instance or `where` constraint:

```
unknown type `Baz` in `Foo`: nothing in scope declares that name
```

When another module exports the name, the message adds that module's import hint.

A lowercase type variable the parameter list does not bind (and, in a constructor,
no `exists` prefix introduces) is a compile error at the declaration, in every
position listed below:

```
type-validation: type variable `a` in a field of `T` is not one of `T`'s parameters
```

The message names the part: `a field` (a constructor or record), `the definition` (an alias)
or `the wrapped type` (a `wrap`).

Forward references between mutually recursive ADTs within the same module are
allowed — validation runs after all type names in the module have been
registered.

**Positions checked for an unbound type variable:** `TypeDecl` constructor fields,
`RecordDecl` field types, `AliasDecl` RHS, `WrapDecl` inner type.  A lowercase name in a
function or class-method annotation is an ordinary quantified variable, not an
error; an instance context that names a variable absent from the instance head is
rejected ("the instance context `ToString c` names `c`, which does not appear in the
instance head").

**A one-constructor type may not name its constructor after another type in
scope.** Without `alias`, `type Pairs = List (String, Int)` declares a new type
with one constructor named `List` taking a tuple. It reads as an alias (§5.6.2)
and is not one. So it is a compile error when a type has **exactly one**
constructor, that constructor's name differs from the type's own, and the name
resolves to a type in that module:

- written bare: a primitive type, a runtime type (`Vector`,
  `Ref`, `Builder`), a prelude type, a type of the same module, or one imported
  by name — unless a class the module declares or imports has that name, which
  hides the primitive, runtime or prelude type;
- written qualified: a type an import alias exports (`json.Json` after
  `import stdlib.json as json`).

```
type `Pairs` has one constructor, `List`, which is also the name of a type in scope: this declares a new sum type, not an alias. Write `type alias Pairs = …` for an alias or `wrap Pairs = …` for a distinct type; to keep the sum type, rename the constructor
```

The suggested fix keeps the type's parameters: `type Box a = List a` is told
`type alias Box a = …`. A leading `|` does not exempt it. A constructor named
after its own type (`type Box = | Box Int`), a type with several constructors
(`| JsonArray JsonArray` in `stdlib/json.sprout`), and a bare name that is a type
only in another module (`JsonArray` after `import stdlib.json as json`) are all
unaffected.
A constructor named after a record or a `wrap` (`| Circle Int | Sq Int` beside
`type Circle = (label: String)`) is a second declaration of that name and is
rejected (§5.1). When it is the type's **only** constructor (`| Circle Circle`),
the rule above reports it instead.

#### Existential constructors

A constructor may bind an **existential** type variable with a constructor-level
`exists` prefix. The variable scopes over the constructor's fields but is
**absent from the type head**, so constructing a value *hides* the field's type:

```sprout
type Boxed = | exists a. Boxed a

# Each element's type (Int / String / Bool) is hidden behind `Boxed`, so this
# heterogeneous list typechecks as `List Boxed`:
let row = [Boxed(1), Boxed("hi"), Boxed(true)]
```

**Construction (pack).** `Boxed(v)` accepts a value of any type; the bound
variable is instantiated to that type and then hidden — it does not appear in the
result type `Boxed`.

**Match (unpack).** Matching `Boxed x` binds `x` to a fresh **abstract** type,
distinct from every concrete type and from every other unpacked existential.
`x` may be moved, ignored, or re-packed, but it **must not be used at a concrete
type or unified with a different existential** — doing so is a compile error:

```
existential type escapes its scope: a hidden `exists`-bound type cannot be used
at a concrete or a different hidden type
```

So `match b with | Boxed x -> x` returned at a concrete type, `x + 1`, and
merging two separately-unpacked existentials are all rejected; re-packing
(`Boxed x -> Boxed(x)`) and ignoring (`Boxed _ -> ...`) are allowed.

The hidden type must also not **outlive the unpack**. It may not appear in the
match arm's result type, in the type of any binding made outside the arm, or in
the type of the enclosing declaration, whether that type was written or
inferred. The arm is checked as it ends, and the error is reported at the
constructor pattern:

```
existential type escapes its scope: `f` has a type hidden by `Shape`, and it would
outlive this match arm (through the arm's result or a binding from outside the arm).
Use it inside the arm, or re-pack it.
```

The error names the binding that escaped. When the hidden type escapes inside a
named type that wraps it (a record `Holder a` with a field `a -> Int`), it
names every binding of the pattern that shares the hidden type, joined by `or`.

The check runs again once the declaration's deferred field reads are settled. A
field read on a value whose type is not yet known (`o.cell`, where `o` is a lambda
parameter) is typed at the end of the declaration, and that can bind an outer type
to the hidden one after the arm has ended.

Omitting the annotation is not an exception, and neither is routing the value
through something that is not itself a declaration —

```
fn unbox(b: Boxed) = match b with | Boxed x -> x       # rejected: x is the arm's result
let leaked = match Boxed("hi") with | Boxed x -> x     # rejected: x is the arm's result
[(x, f) for Shape x f in shapes]                       # rejected: the head is the arm's result
```

and a type variable created outside the arm counts as outside: a `Ref` made
before the arm, a fold accumulator, and a lambda parameter all have one type for
every iteration, so storing a hidden-typed value in one is rejected. Because a
local `let` is monomorphic, so is a lambda bound by `let` outside the arm and
applied to the unpacked value:

```sprout
type Shown = | exists a. Shown a where ToString a

fn two(x: a, n: Int) -> String where ToString a = to_string(x) ++ int_to_string(n)

# rejected: `g`'s parameter type is fixed to the hidden type
fn go_outside(s: Shown) -> String =
  let g = \z -> two(z, 9)
  in match s with | Shown v -> g(v)

# accepted: `g` is bound inside the arm
fn go_inside(s: Shown) -> String =
  match s with | Shown v -> let g = \z -> two(z, 9) in g(v)
```

The hidden type is one static type, but a match arm runs once per value, and each
run unpacks a different hidden type. If it could reach a type that outlives the
arm, two unpacks would meet at that one static type: a function from one
element's hidden type would be applied to another element's value. This is the
per-unpack freshness the rule above depends on.

**Runtime.** Zero cost — the same tagged representation as an ordinary
constructor; the hidden type is erased.

**Constrained existentials via `any C`.** A constructor field written `(any C)`
hides a value of any type that has an instance of the class `C`, and makes that
instance available on the unpacked value:

```sprout
type Shown = | Shown (any ToString)     # ≡ hides a value with a ToString instance

let cells = [Shown(42), Shown("hi"), Shown(true)]   # : List Shown

fn render(s: Shown) -> String =
  match s with
  | Shown x -> to_string(x)             # dispatches on the packed witness
```

Construction resolves the class instance at the value's concrete type and **packs
its dictionary** into the constructor; constructing with a type that has no
instance is rejected at the construction site with the usual "No instance of `C`
for `T`" error (§8). Matching binds the value at the abstract existential type
(as above), but the packed dictionary is in scope, so a call to a `C` method on it
dispatches through the packed witness — each element renders as its own concrete
type would. A **multi-method** class packs one witness per method, and a class
**with superclasses** packs its transitive-superclass methods too, so an inherited
(superclass) method also dispatches on the unpacked value. A method of class `C` on the
unpacked value, whether called, passed as a value, or required by an instance context
(`to_string([x])` needs `ToString` for `x`), is accepted only when the constructor packs
`C` or a class with `C` as a superclass; otherwise it is rejected with "No instance of `C`
for the unpacked existential value".

**Explicit `exists … where` prefix.** The same feature is also spelled with an
explicit constructor-level `exists` prefix and a trailing **`where`** constraint
clause; `(any C)` is single-field sugar for it:

```sprout
type Shown  = | exists a. Shown a where ToString a     # ≡ Shown (any ToString)
type Q      = | exists a. Q a where ToString a, Eq a   # several constraints on one var
type Bag    = | exists a. Bag (List a) where Describe a # hidden var nested in a field
```

The prefix scopes over **all** the constructor's fields, so it additionally
expresses a hidden variable spanning several fields (shared hidden state) and a
constrained variable that appears only nested inside a compound field. The `where`
keyword matches every other constraint site in the language; `=>` is not used. A
`where` clause is valid only on an existential: each constraint applies its class to
one variable bound by the `exists` prefix (a constraint applies its class to exactly
one type, §8.5), or is `linear` on one (§5.8) — otherwise it is a parse error (it must
not constrain a head parameter).

The packed dictionaries belong to the constructor pattern, so a field may be matched
by any pattern: a variable, `_`, a tuple or a nested constructor
(`| Boxed((x, n)) -> take(x) + n`). Each constrained variable keeps its own
dictionary, including two variables of one constructor. The constructor pattern may
itself be nested, in a tuple or another constructor, in any form that matches
(`match`, `let`, `<-`, a comprehension generator): each unpack binds its own
dictionaries (`| (Shown x, Shown y) -> …`).

**Runtime.** The packed dictionary is the class's method function-pointer(s)
stored as hidden constructor fields (traced by the GC); a method call on the
unpacked value forwards them. No new runtime mechanism — the existing
dictionary-passing path is redirected into the heap value.

**Known gaps.** Full GADTs (index refinement) are out of scope. Design and staging:
`docs/gadts-v0.md`.

### 5.6.1 `wrap` declaration

```sprout
wrap Age = Int
wrap UserId = Int
wrap BodyEnv = Dict String types.Scheme
wrap Boxed a = List a
wrap Tagged u = Int
```

A `wrap` declaration introduces a **zero-cost distinct type**. `wrap Foo = T`
declares:

- A type `Foo` that is distinct from `T` and from every other `wrap` over `T`.
- A single constructor `Foo(x: T) -> Foo` named after the type.
- A destructor pattern `Foo x` usable in `match` expressions.

The runtime representation of `Foo` is identical to that of `T`. Construction
`Foo(x)` and destruction `match v with | Foo inner -> ...` are identity at the
LLVM IR level: no allocation, no field load, no tag check. The compiler emits
no `@sprout_register_ctor` call for wrap constructors and no boxing call for
construction. This guarantees that wrapping does not affect garbage-collection
behavior of the underlying value — a `wrap` over a heap-typed value remains
heap-typed at the same SSA register. For GC rooting a `wrap` is classified as
its inner type: one over `Int`, `Bool`, `Char` or `Double` is rooted only where
that type itself would be.

Restrictions:

- The right-hand side is a single type expression (no `|` alternatives).
- The constructor name and type name are identical and cannot be set separately.
- A `wrap` may derive `Eq`, `Ord` and `ToString` (§8.6); `Enum` is rejected.
  Any other class membership needs an explicit `instance` declaration.

**Type parameters.** `wrap Name p1 p2 ... = T` binds type parameters on the wrap
itself, in the slot and with the arity rules an ADT uses (§5.6): parameters
precede the `(..)` marker, and every use of the type must supply them all.

```sprout
wrap Boxed a = List a           # a generic distinct type over List
wrap Tagged u = Int             # `u` is phantom: erased, indexes nothing stored
```

A parameter the right-hand side never mentions is a **phantom parameter**. It
exists only in the type, so `Tagged Metres` and `Tagged Feet` are distinct types
over one representation and neither costs anything at runtime — both lower to a
bare `i64`. This is the mechanism behind compile-time units, typed handles and
state-indexed resources; §5.8's rules for phantom positions apply unchanged.

Choosing between a parameterized wrap and a family of monomorphic ones, and the
four patterns this enables: `docs/wrap-type-params-v0.md`, with a runnable file
per pattern in `examples/wrap_*.sprout`.

`deriving` on a parameterized wrap goes through the ADT path (§8.6), so the
generated context constrains the parameters the right-hand side **stores** (§5.8).
The RHS is the one field there is: `wrap Boxed a = List a deriving (Eq)`
yields `Eq a => Eq (Boxed a)`, while the phantom `wrap Tagged u = Int deriving
(Eq)` yields an unconstrained `Eq (Tagged u)` and so may be used at any `u`,
including a bare tag type with no instances of its own.

**Export.** Because the type and its constructor share one name, `export` alone
publishes the **type only**: the constructor, and with it the destructor
pattern, stay module-private. `export wrap Foo (..) = T` publishes both. The
marker sits between the type parameters and the `=` — the same slot an ADT
carries it in (§5.6), and so ahead of any trailing `deriving` clause.

```sprout
export wrap Age (..) = Int deriving (Eq, Ord)   # callers may write Age(30)
export wrap Token = String                      # abstract: callers cannot forge one
```

An abstract wrap is built through a function the module exports — a smart
constructor — which is what lets it carry an invariant its inner type cannot,
as in a `Path` that rejects the empty string. Opacity is a property of the
boundary, not of the declaration: inside the declaring module the constructor
and the pattern are ordinary. Records carry the same marker with the same
meaning (§5.6.4).

Reaching for a hidden constructor is an unknown-name error — `Unknown
variable` in expression position, `Unknown constructor` in a pattern.
Where the compiler can identify the declaring module it adds a note naming
it and this marker, so the case stays distinguishable from a misspelling;
the note is advisory and withheld when that module cannot be confirmed.
The prelude's boundary is the prelude itself, since no file imports it. A prelude type
declared without `(..)` hides its constructor from every other file, and the refusal
differs from a module's: it names the constructor and the type, in expression and in
pattern position alike (§3.1).

**Linear wraps.** `wrap linear Name params = T` declares a wrap
that is also a linear type (§5.8): its representation is `T`'s, unchanged, and
its values follow every §5.8 rule a linear ADT does. The marker sits between
`wrap` and the name, as on `type linear`.

```sprout
export wrap linear Fd = Int           # abstract: importers cannot build or unwrap one
wrap linear Handle s = Int            # `s` phantom, as on a plain wrap
```

Matching `Fd n` binds `n` at `T`, which is tracked only if `T` is itself linear.
So the guarantee holds only as far as the constructor reaches, and publishing it
is refused unless `T` is tracked: `export wrap linear Fd (..) = Int` is an error
(§5.8, *Publishing a linear type*). An abstract linear wrap is unwrapped only by
its own module. Design: `docs/linear-wrap-v0.md`.

Wrap types primarily enable **mistake-prevention without runtime cost**: types
like `Metres` vs `Seconds`, `UserId` vs `OrderId`, or the `BodyEnv` /
`GlobalEnv` distinction in the self-hosted compiler can be enforced by the
typechecker while sharing the underlying representation.

`wrap` is distinct from `type alias`, which is transparent: `type alias Foo =
Int` makes `Foo` interchangeable with `Int` everywhere. A `wrap` is opaque to
callers and requires explicit construction or pattern matching.

### 5.6.2 `type alias` declaration

```sprout
type alias Names = List String
type alias Pair m = (m, Int)
type alias Handler a = Int -> a !{IO}
```

A `type alias` introduces a **transparent name for a type**. It declares no new
type: every use is replaced by the right-hand side, so an alias and the type it
names are the same type in every position — a signature, a record or
constructor field, an annotation inside a body.

The `alias` keyword is what makes it one. `type Names = List String` declares an
ADT with a constructor named `List`, which is rejected (§5.6).

An alias may take parameters. `type alias F a b = T` is applied as `F X Y`, and
the use expands to `T` with `a` and `b` replaced by `X` and `Y`. The body may be
of any shape: a type application, a tuple, an arrow, or another alias.

- **Arity is exact.** An alias declared with *k* parameters must be applied to
  exactly *k* arguments. A zero-parameter alias is exempt, because its body may
  itself be a partially applied type constructor: `type alias E = Result String`
  may be written `E Int`. A mismatch is reported where it is written in a
  declaration or a signature; in an annotation *inside* a function body it is
  reported instead as a type mismatch naming the alias.
- **An alias may not be part of a cycle**, whether it refers to itself or
  reaches itself through other aliases. Expansion is substitution at the use
  site, so a cycle has no finite expansion; it is rejected at the declaration.
- **A name may be declared as an alias only once** in a module, including at
  different arities.
- **Declaration order does not matter.** An alias is visible to declarations
  written above it, as a type declaration is.

### 5.6.3 Type identity

Two types are equal **iff they have the same canonical identity assigned by name
resolution** — not iff their unqualified names match. Name resolution maps every
surface type reference to the declaration it denotes, using the current module,
its imports, and the prelude, with the current module taking precedence (a
module-local type shadows a prelude type of the same short name). A bare name is a
resolution convenience, never an identity.

Consequently, two type declarations that share a short name in different modules
are **distinct types**: their values do not unify, each has its own constructor
set for exhaustiveness, and each may carry its own typeclass instances. A program
that redefines a prelude/stdlib type name gets a genuinely new type, not the
stdlib one.

> The v0 implementation realizes canonical identity as the module-qualified name
> (e.g. `main.Maybe`; the prelude, having no module header, canonically owns the
> unqualified name). That representation is an implementation choice — the
> normative rule is that identity is canonical and resolver-assigned, which leaves
> room for a future generative identity (functors / path-dependent types) without
> a spec change.

### 5.6.4 Record declaration

```sprout
type Point = (x: Int, y: Int)
```

A **record** is a `type` declaration whose right-hand side is a parenthesised,
labelled field list. It introduces a nominal product type with a fixed, ordered
set of named, heterogeneously-typed fields known at compile time. Records join
the parenthesis family (`(a, b)`, `f(a)`, `Just(x)`); the `label: Type` form uses
`:` because a field is a **type annotation**, the same `:` as a function
parameter. A parenthesised list distinguishes a record type from a tuple type by
its labels: `(x: Int, y: Int)` is a record, `(Int, Int)` is a tuple. Records may be
**parametric** (`type Boxed a = (value: a, tag: String)`); construction infers the
type arguments (`Boxed(value = 5, tag = "n")` has type `Boxed Int`) and a field
declared `a` reads back at the record's instantiated argument. A parametric record's
type variable is shared across its fields, so two fields declared `a` must receive
the same type. Records may be **used across module boundaries** when the
declaration publishes its representation — see **Export** below.

**Extern types.** `extern type P = (x: Int, y: U8)` declares a record that C sees as a struct
with C's layout: each field at the next multiple of its alignment, the size rounded up to
the largest one (`I8`/`U8` 1, `I16`/`U16` 2, `I32`/`U32`/`F32` 4, `Int`/`Double`/`Ptr` 8; a nested
extern type by its own layout). The right-hand side is always a field list, so a sum has no
`extern type` form. Construction, `.field`, `with`, `export extern type P (..)` and cross-module use
are those of any record. A field's type is `Int`, `Double`, a `stdlib.foreign` C scalar, a
`stdlib.foreign.Ptr`, another extern type, or a non-linear `wrap` or `type alias` of one of those.
Rejected, each as a type error at the declaration: a `Bool`, `Char`, `String`, any other heap
type, a tuple, a function or a type variable as a field; a field that reaches a `linear` `wrap`;
type parameters; `linear`; no fields; a cycle through nested fields. In memory an extern type is
a heap record like any other; its fields hold Sprout words (an `F32` field holds a `Double`, a
`U8` an `Int`). An extern type may appear by value as an `extern fn` parameter or result, directly
or through an alias, but not through a `wrap` of it. See `docs/c-structs-v0.md`.

**Construction** is tag-prefixed, with `=` (a value binding, the same `=` as
`let`):

```sprout
fn origin() -> Point = Point(x = 0, y = 0)
```

Every field must be supplied exactly once; there are no defaults, no partial
construction, and no positional construction. The `:` (declaration) / `=`
(construction) split is deliberate: `:` means *has type*, `=` means *has value*.

**Export.** `export type P = (...)` publishes the **type only**. `export type P
(..) = (...)` publishes the type *and* its representation: the constructor
`P(x = ...)`, field access `p.x`, and `with` update. All three are gated
together, because they are three ways to the same thing — a module that hands
out one value of an abstract record would otherwise have handed out every other,
since `v with (x = ...)` rebuilds from any value in hand.

```sprout
export type Caret (..) = (row: Int, col: Int)   # importers may build and read one
export type Buffer = (lines: List String)       # abstract: reached only through this module
type Scratch (..) = (n: Int)                    # abstract too — `(..)` publishes nothing alone
```

Publishing takes **both** keywords. `(..)` on a declaration that is not
`export`ed publishes nothing, which matters because a value of an unexported
type still escapes through an exported function's return type — the type is
unnameable outside, but a value of it is not. This is how the marker already
behaves on a sum, whose constructors are collected only from `export`ed
declarations.

A `linear` record may be published only if every field is tracked (§5.8,
*Publishing a linear type*).

This is the same marker, in the same slot, that an ADT (§5.6) and a `wrap`
(§5.6.1) carry; a record simply has fields where those have constructors. Inside
the declaring module an abstract record is ordinary — opacity is a property of
the boundary, not of the declaration.

A published record's constructor shares the value namespace with every other
constructor, so the one-unqualified-name-per-file rule (§3) covers it, and inside
its own module the one-declaration rule (§5.1) does: a sum constructor, a `wrap` or
another record of the same name is rejected where it is declared. Selectively
importing a `(..)` record named `Box` alongside a sum whose `(..)` brings a
constructor named `Box` is a collision, and is rejected. Import one of them, or
import the modules whole and qualify.

Reaching the constructor of an abstract record is an unknown-name error, with
the same note §5.6.1 describes. Reading or updating a field is a distinct
diagnostic, because the name resolved and the rule is about the type:

```
`demo.recop.Opaque` is abstract here: `demo.recop` does not publish its
representation (`export type ... (..)`), so field `x` is readable only inside it
(spec-v0 §5.6.4)
```

**An `instance` method is not gated.** An instance declaration introduces no
name, so there is nothing to attribute it to a module with; a method body may
read *and* `with`-update any record's fields — the full representation, not a
read-only view. Attributing it to the type in its head was tried and
does not work — a prelude-headed instance (`instance Label Int`) names no
module, so the module that wrote it could not read its own records inside it —
and would not have bought anything: an instance written *for* an abstract record
resolves to that record's own module either way, so "declare a class, instance
it for the foreign type, read the fields" stays open regardless. Closing it
needs an orphan-instance rule, which v0 does not have.

**Field access** is dot access on a variable chain:

```sprout
fn manhattan(p: Point) -> Int = p.x + p.y
```

Because the lexer absorbs `.` into identifiers, `p.x` and `p.from.x` lex as a
single dotted token, resolved by a name-resolution rule: split on `.`; if the
head is an in-scope value the name is a field-access chain on it, otherwise it is
a module qualification through an import alias (`string.length` after
`import stdlib.string as string`; canonical names such as `stdlib.string.length` are
rejected, §3). A local binding wins over a
same-named module in head position. An **in-scope value** is any binding the name
resolves to — a parameter, a local, *or* a module-level binding, whether declared
by a top-level `let` in the current module or imported from another. Access is
**total** — `p.x` always yields the field's value (no `Maybe`), in contrast to
`dict_get`.

`.field` is **also a postfix operator**, so the receiver need not be a bare
variable: `f(x).field`, `(e).field` and `Point(x = 1, y = 2).x` are all
well-formed. A dot is read as this operator exactly when it does not continue an
identifier — `p.x` and `string.length` are still single tokens settled by
the resolution rule above. The two spellings agree: both build the same
field-access chain, so `let p = f(x) in p.y` and `f(x).y` are equivalent.

Postfix `.field` binds as tightly as call application and record update, and the
three may be interleaved, associating left to right: `f(x).y.z(w)` and
`(p with (x = 1)).x` both parse. A `.` not followed by an identifier is a parse
error.

A **function-typed field may be called inline** — `p.render(x)` loads the closure
from the field and applies it, using the same head-first resolution (`p` an
in-scope value ⇒ field-call; otherwise a module-qualified function call).

**Typing.** Because records are nominal and Sprout has no row polymorphism, a
field name does not name a type: `.x` is only typeable once the type of the value
it reads from is known. That type does **not** have to be known at the point the
access is written — inference runs left to right, so a later expression in the
same declaration may be what determines it, and both orders must give the same
answer:

```sprout
fn early(p) = string.length(p.x) + zero(p)   # `.x` read before `zero` pins `p` to `P`
fn late(p)  = zero(p) + string.length(p.x)   # `zero` first — same program, same verdict
```

Both are rejected, for the same reason: `P.x` is an `Int`, not a `String`. (The
wording of the two diagnostics differs — one is reported against the call, the
other against the field read — but neither program compiles.) What is required is
that the receiver's type be determined *somewhere in the declaration*.
When nothing determines it, the access is an error rather than an open obligation:

```sprout
fn coerce(p) = p.x   # error: cannot infer the record type of `.x`
```

Annotating the parameter (`fn coerce(p: Point) = p.x`) resolves it. Accepting the
unannotated form would make `coerce` a function from any type to any type, since
the field's type would be free to be generalized.

"Somewhere in the declaration" includes the **declared return type** and a `let`
annotation, not only a parameter or a call — `fn f(p) -> Point = if p.x > 0 then p
else p` is accepted, the return type being the only thing that determines `p`.

Once the receiver's type IS known, the field must exist on it. A deferred access
whose receiver turns out to lack the field — or not to be a record at all — is an
error for the same reason, since leaving it untyped would generalize its result:

```sprout
fn missing(p) = (zero(p), p.zzz)   # error: Unknown record type or field: Point.zzz
```

**Semantics.** Records are nominal (two records with identical fields but
different names are distinct types), immutable, and strict (field values are
evaluated eagerly at construction). Field scoping is per-record: a field `x` of
`Point` is unrelated to a field `x` of another type. At runtime a record is a
boxed single-constructor product laid out at fixed field offsets, sharing the ADT
object model (and therefore ordinary garbage-collection behavior).

Records are distinct from `Dict k v` (one key type, homogeneous-valued, open,
partial `dict_get -> Maybe v`) on every axis and are not interchangeable with it.

**Functional update.** `base with (field = value, ...)` produces a **new** record
with the named fields replaced and all others copied from the base; the base is
unchanged (records are immutable). `with` reuses the match keyword — update-`with`
follows a value expression, match-`with` follows `match`, and they are
distinguished by the token after `with` (`( ident =` is an update, never a match
branch). The base is evaluated once; updates chain left-to-right
(`p with (x = 1) with (y = 2)`). Only declared fields may be named — an unknown
field is a compile error. A `..`-spread is rejected (`..` is the range operator).

```sprout
fn shift_right(p: Point) -> Point = p with (x = p.x + 1)
```

A record is read by field access (`p.x`) or `with` update; it has no constructor
pattern, so `match` and a binding cannot destructure one.

Restrictions (v0): no row polymorphism or extensible records, no structural
subtyping, and no field punning or defaults. (Records *do* support `deriving` —
see §8.6.)

Records work across module boundaries. Construction, field access, `with`
update, parametric instantiation at differing type arguments, nested records,
function-typed fields, use as an ADT constructor's field, and derived-instance
resolution all hold for an imported record, as does the linear-record
consumption rule; `tests/stdlib/test_imported_records.spr` covers each.

A record carries at most **255 fields**, the same ceiling an ADT constructor's
field list has (§5.6); exceeding it is a compile error naming the record. The
limit is the width of the runtime object header's field-count byte, not a design
rule; it is far above any practical record.

### 5.7 Template literals

Design rationale: `docs/string-interpolation-v1.md`.

Grammar:

```
template_literal  ::= "`" template_content* "`"
template_content  ::= template_char
                    | escape_seq
                    | "${" expr "}"
template_char     ::= any character except "`", "\", and "${"
escape_seq        ::= "\`" | "\$" | "\n" | "\t" | "\\"
```

A template literal `` `Hello, ${name}!` `` is a primary expression.  Each `${expr}`
slot requires a `ToString` instance for the type of `expr`.  Its type is **`String`**
unless its position names `StringTemplate` in the source, in which case it is a
`StringTemplate` whose parts flow through unchanged.  Those positions are: an
argument of a call to a named function whose parameter is annotated
`StringTemplate`; the body of a function or instance method whose written return
type is `StringTemplate`, through `if`, `match`, `let..in` and `handle` arms; and
the initializer of a top-level `let` annotated `StringTemplate`.  The choice is made
by syntax before type inference, as for the `Vec` lowering (§5.5.1), so a template
bound with an unannotated `let` is a `String`, and passing it where a
`StringTemplate` is expected is a type error.  In a `String` position the slots are
rendered with `to_string` and concatenated; there is no implicit coercion between
the two types.  `template_to_string : StringTemplate -> String` is an ordinary
prelude function, called explicitly.  Plain `"..."` string literals are unaffected.

`\$` writes a literal `$`, so `\${` is a literal `${` and not a slot; a `$` not followed by
`{` needs no escape.

Only the five `escape_seq` forms above are valid after a backslash inside a
template literal; there is no raw pass-through. A backslash followed by any other
character (e.g. `\r`, `\0`, `\z`) is a lexical error, mirroring how string and
char literals reject unsupported escapes.

### 5.8 Linear types

Design rationale and the deferred items live in
`docs/linear-types-m4-scoping-2026-08-01.md`,
`docs/linear-types-m4.2-enforcement-2026-08-06.md`,
`docs/linear-borrowing-v0.md` and `docs/one-shot-closures-v0.md`.

A type declaration may carry the contextual modifier `linear`, written between
`type` and the type name (mirroring `type alias`), or between `wrap` and the
name. It applies to ADT, record and wrap (§5.6.1) declarations:

```
type linear File = File Int
type linear Pos = (x: Int, y: Int)
wrap linear Fd = Int
```

`linear` is recognized only in those two positions; it remains an ordinary
identifier everywhere else (no reserved word).

**Semantics — consume exactly once.** A value of a linear type must be used
*exactly once* in a function body: not zero times (a leaked resource), and not
more than once (use-after-consume). "Use" means any reference to the binding,
including as the base of a field access (`p.x` uses `p`) — except a bare reference
in non-final `do`-statement position, which does nothing with the value and is
rejected as a discard (see **Discarded result** below). Enforcement covers every
binder that can hold a linear value — **function parameters**, **do-block `let`**,
**match-arm pattern variables** (a variable pattern aliases the whole linear
scrutinee; a constructor/tuple sub-pattern binds a linear field), and **`<-`
do-bind** variables — in `fn`, top-level `let`, and instance-method bodies, and is
checked on every control-flow path. A pattern binds each name at most once (§5.5), so
`(a, a)` cannot name one of two linear values and drop the other.

*Non-normative:* the reuse, use-after and leak diagnostics call a consumed value "used up"
(other linear diagnostics still say "consumed"). They name the call that used it up when the
author wrote one and the diagnostic is sure which (``the call to `net.close` used it up at
8:19``); the callee may appear in its module form (`net.close`) rather than as written. Where
it is not sure, they say only that the value was used up.

*Non-normative:* an owned linear value has no other reference, so an implementation may reuse
the memory of a consumed linear cell for a value of the same type it builds next. Reuse is not
observable (`docs/linear-reuse-v0.md`).

A **top-level `let` may not hold a linear value**, nor one that contains one: every
function can name a module binding, so no scope holds it to one use. A function
that makes one (`let mk = \(n: Int) -> File(n)`) holds nothing and is accepted.

A binder carries the obligation when its type **is** a linear type or **contains**
one — as a type argument, as a tuple component, or as a type the declaration
**stores in a field**. `let m = Just(File(1))` is bound by the rules below even
though `Maybe File` is not itself a linear type, and so is a user-declared
container (`Box File`), and so is a wrapper with no type parameter at all
(`type Crate = | Crate File`) — the test is structural, not a list of known
containers, and it does not depend on whether the linear type was written at the
use site or fixed by the declaration. A **function type is not descended**:
`Unit -> File` is a recipe for a resource rather than a resource, so binding one
and never calling it leaks nothing. Containment does not make the containing type
linear; it decides which *bindings* are tracked (see "Containment virality" under
Deferred, below). In particular `Crate` above is still not a linear type, so
`consuming Crate` remains an error while `let c = Crate(File(1))` must still be
used exactly once.

Field containment is transitive and terminates on a declaration that stores
itself or cycles through a sibling: `type Mid = | Mid File` and
`type Outer = | Outer Mid` both carry the obligation, naming `File`.

**Containment reads the declaration, not the type application.** Both halves of
the test ask what the declaration stores. A concrete field type counts because
the declaration stores it outright; a type argument counts only at a position the
declaration actually **stores** — one where the parameter appears in some
constructor field or record field type, outside an arrow. At a *phantom* position
the declaration holds no value of that type:

```
type Chan a = | Chan Int          # `a` is phantom: only an Int handle is stored

fn worker(ch: Chan File) -> Int   # `ch` stores no File; no obligation attaches
```

This is what lets a handle to a shared queue of linear values be passed around
freely while the values themselves stay tracked: `chan_recv(ch)` returns a
`Recv File`, whose declaration *does* store its parameter, so the binder that
receives it carries the obligation. The rule applies to **every** binder
uniformly — parameter, `let`, pattern variable and `<-` bind alike — so the
same value does not change status with the form that binds it. The test reads
one declaration deep, so a parameter stored inside another type that itself
drops it (`type Outer a = | Outer (Chan a)`) is still counted — over-strict,
never unsound.

**The limit this draws.** "Stores" is a statement about the *declaration*, not
about the program's runtime state. A `Chan File` is an Int handle into a queue
that really does hold `File` values, and `chan_send` discharges the obligation
of each value it moves in; after that, nothing relates the channel's own
liveness to what is still queued inside it. Abandoning a channel holding
unconsumed linear values is therefore **not** a diagnosed leak. Relating the
two needs a notion of runtime ownership that linearity as specified here does
not have, and the alternative — treating every phantom position as storing —
reports leaks for values a declaration provably does not hold.

The rules:

- **Reuse** — a linear binding referenced more than once along a path is rejected.
- **Leak** — a linear binding referenced zero times in its scope is rejected.
- **Branch convergence** — in an `if`/`match`, a linear binding defined outside it
  must be used either zero times in the whole construct, or exactly once in *every*
  branch; using it in some branches but not others is rejected.
- **Discarded result** — a `do`-block statement in non-final position is rejected
  when its value is linear, *contains* a linear value as a type argument or tuple
  component (`Maybe File`), or has a bare type-variable type that may be linear. The
  three rules above are keyed on binders, so a
  linear value that is never bound carries no obligation for them to find
  unfulfilled: a `do` block whose statements are `task_fork(s, w)` and then `7` would
  otherwise drop the handle in silence. The **final** statement is exempt — it is the
  block's result, so the obligation passes to the caller.

  Containment is checked here for a reason of its own: in a `Maybe`/`Result` block
  *every* statement has type `Maybe X`/`Result E X`, so a rule reading only the
  type's head could never fire in a short-circuiting block at all. It is the same
  containment the binder rules use, and one predicate answers for both — they
  disagreed until 2026-09-07, which made `Maybe File` a leak in statement position
  and not in binder position. A function's type variable counts only under `where linear`
  (**Type variables**, below): without the bound no caller can instantiate it at a
  linear type, so a `do` block with the statements `x` (with `x: a`) and then `1` is
  accepted, and so is the same step at an instance head's variable without the
  instance's bound.
- **Wildcard** — a `_` pattern at an *owned* position is rejected when it can match a
  value that holds linear content (the containment test above). Use is syntactic, so
  `match f with | _ -> 0` references `f` exactly once and the binder rules see no leak;
  this rule closes it, for `match`, `let..in`, `let..else`, `<-` and `try` alike.
  A `_` nested in a constructor field or a tuple component is rejected iff that
  position's type contains a linear type (`Wrap _`, `(_, n)` over `(File, Int)`).
  A `_` that is a whole arm — also `let _ = e`, `_ <- e` and the implicit arm of
  `let..else` — is rejected iff the scrutinee's type contains a linear type, with one
  refinement: over a non-linear ADT it is rejected only if some constructor it can
  still match has a field whose type contains one. An earlier arm rules a constructor
  out when it names it with only irrefutable sub-patterns (a variable, `_`, unit, or
  a tuple of those); `| Filled v -> … | _ -> Blank` over `Slot File` is accepted.
  A linear type, a tuple, a record or a type variable gets no refinement. A `_` over a
  **borrowed** value consumes nothing and is accepted (`Pg _ session` on a
  `borrowing Pg`), as is a `_` over a field of non-linear type (`File _` over an
  `Int` field), which is how a linear type's own module consumes it.

A linear ADT is consumed once by matching it (`match f with | File n -> …`) or by
passing it to a function. A linear record is read via field access, which consumes
it — so an *owned* linear record supports reading a single field or being passed
once; reading two fields (`p.x + p.y`) is a reuse (records have no destructuring
pattern). A `borrowing` parameter lifts that restriction (see below). A field read
or a `with` update that would drop another linear field is an error: `p.a` when
`p.b` is linear, or `p with (a = v)` when the old `a` is linear. Declare a record with
several linear fields as a constructor type and `match` it, so every field is taken.
For a value meant to be read freely, do not declare it `linear`.

#### Publishing a linear type

A pattern binds each field at its own type, so a field whose type holds no linear
value is not tracked: it may be copied or dropped. Inside the declaring module
that is trusted code. Outside it, the constructor would let any module copy such
a field out of a linear value, or build one around a value it shares — a second
owner of a file descriptor, or of an array written in place.

So a linear type whose representation is **published** may only have fields whose
type **is** linear: a linear type, whose own declaration guards what it holds, or
a variable of its constructor's `where linear`, which is linear where a pattern
unpacks it. Containing a linear type is not enough: a pattern takes a tuple or a
`Maybe` apart and binds each part at its own type, so `(File, Vector Int)` would
hand out its `Vector`. Aliases are expanded first. Published means `export` with
`(..)` (§5.6.1, §5.6.4), or declared in the prelude, `(..)` or not: the prelude is
checked as if every type were published, so keeping a prelude constructor private
(§3.1) relaxes nothing. Every field of every constructor is checked, and the
error is reported at the declaration:

```sprout
export wrap linear LinVec a (..) = Vector a        # error: `Vector a` is not linear
export type linear W (..) = | W (File, Vector Int)   # error: not itself a linear type
export type linear Pair (..) = | Pair File File  # accepted: both fields are linear
export type Boxed (..) = | exists a. Boxed a where linear a   # accepted
export wrap linear LinVec a = Vector a             # accepted: abstract
```

The rule is stricter than it must be: `(File, File)` and `Maybe File` hold nothing
untracked, and are rejected too. The fix is the abstract form: drop `(..)` and
export functions that build and take the type apart. A linear type that is not
published is not checked.

**Records are covered by the rule, not by the guarantee.** An `instance` method
can read an abstract record's fields from any module (§5.6.4), so an abstract
linear record's untracked field is still reachable that way. Wraps and ADTs are
not affected: an instance cannot name an abstract constructor. Design:
`docs/linear-publish-v0.md`.

#### Type variables and `where linear`

A type variable a piece of code is generic over admits only types that hold no
linear value at a stored position — the containment test above. That covers a
function's and an extern's variables, a class method's own variables, a top-level
`let`'s generalized ones, and an existential's `exists` variables. Two kinds are
unbounded: a data declaration's parameters (a constructor stores its argument and
copies nothing, so `Maybe File` and `Ok(conn)` stay legal) and a class's own
variable (an instance at a linear type is concrete code, checked as such), which
takes no `where linear`, in the class header or in a method's `where`.

`where linear v` lifts the restriction on `v`, in the same `where` list as class
constraints; an `extern fn` takes a `where` that holds only these, and a redeclared extern
must repeat them. Each bound names one
type variable: `where linear Int`, `where linear g a` and a bare `where linear` are parse
errors. The body is then
checked as if `v` were linear: a binder of type `v`, or one storing a `v`, must be
used exactly once, and `borrowing v` is allowed. The non-linear types still fit.

```
fn ident(x: a) -> a where linear a = x       # ident(L(1)) and ident(1) both compile
fn dup(x: a) -> (a, a) = (x, x)              # dup(L(1)) is rejected
```

The restriction is checked where a variable is **instantiated** — a call, a value
reference such as `list_map(dup, xs)`, a constructor pack — once the declaration's
types are known; in a mutually recursive group, once the group's are. A variable
bounded by `where linear` counts as linear there, so it
cannot be passed on to code that has not opted in. In a group it counts as linear in
every member, so an unannotated member handed one cannot copy, drop or pass it on. A variable that occurs only at a
phantom position is not exempt: `detach(task: Task a)` discards a task whose result
nobody receives, so `detach` at a `Task File` is rejected.

```
`dup` takes `a` as a value it may copy or drop, and `main.L` is linear; if `dup` uses its `a` exactly once, add `where linear a` to it
```

The error names the variable as the callee's signature writes it. A callee whose
signature writes no type variable for it is told to annotate its parameters first, and
a top-level `let`, which takes no `where`, to become a `fn`, and a constructor to bound
its `exists` variable. Inside a bounded declaration, every linearity error prints a
bounded variable under its written name.

A class method may declare the bound on its own variables; each instance method
restates it under its own names, as it restates a class constraint, and its body is
held to it. `pure` (on `a`) and `branch` (on `a` and `b`) do, so a `Result e L`
block can end in `pure(l)` and use `try`.

An instance head takes the bound on its variables, `instance Taker (Box a) where
linear a, Taker a`, and each method body is checked with them linear. Without it, a
head variable admits no linear type, and the rule is checked at each dictionary: a
call or a method used as a value that selects a generic instance, through its
context and its superclasses, must not instantiate an unbounded head variable at a
type holding a linear value, and a bounded variable of the enclosing declaration
counts as linear. So `take(Box(L(1)))` is rejected when the `Box` instance has no
bound:

```
the `Taker` instance for `Box a` takes `a` as a value it may copy or drop, and `L` is linear; if the instance uses its `a` exactly once, add `where linear a` to its head
```

The prelude's `ToString` instances over `Maybe`, `Result` and tuples, and `Propagate
(Result e)`, take the bound. Its `Eq` and `Ord` instances and those over `List` do
not: each drops a value on some path, so they are rejected at a linear type.

A constructor takes the bound on its `exists` variables, `type Boxed = | exists a.
Boxed a where linear a, Taker a`, and its type is then linear whatever a value holds:
`Boxed(1)` is used exactly once too. A value a pattern unpacks from a bounded variable
is linear in its arm, so `match b with | Boxed x -> take(x) + take(x)` is rejected, and
so is passing `x` on to code that has not opted in:

```
`dup` takes `a` as a value it may copy or drop, and `Boxed`'s `a` is linear under its `where linear a`; if `dup` uses its `a` exactly once, add `where linear a` to it
```

Without the bound, the pack is rejected:

```
`Boxed` takes `a` as a value it may copy or drop, and `main.L` is linear; add `where linear a` to the constructor, which makes its type linear
```

#### Borrowing (Milestone 4.5)

A resource is often **acquire → use N times → release once**; a socket is read and
written repeatedly, then closed. Strict use-exactly-once cannot express that at
all — the first use would consume it. A **borrow** is a use that does *not* claim
the value's one consuming use.

A parameter whose type is linear may carry an ownership modifier between the `:`
and the type:

```
export fn write_all(conn: borrowing TcpConnection, payload: Bytes) -> Result TcpError Int !{IO} = …
export fn close(conn: consuming TcpConnection)                     -> Unit               !{IO} = …

conn <- connect(host, port)
_    <- write_all(conn, request)  # borrows; conn stays live and still owes its use
data <- read_some(conn, 128)      # borrows again
close(conn)                       # the single consuming use
```

- `borrowing` — a non-consuming use. The consume obligation stays with the
  **caller**, so the parameter may be used zero or many times inside the function
  and must **not** be consumed there.
- `consuming` — the explicit spelling of the default. An unmodified linear
  parameter is already consuming, so this is redundant, but it documents the
  contract at an API boundary. No existing program changes meaning.

- `once` — see **One-shot closure parameters** below. It sits in the same slot but
  constrains a different thing: not how the parameter is taken, but how often the
  callee may invoke it.

- `local` — see **Non-escaping closure parameters** below.

All four are **contextual keywords**: `borrowing`, `consuming`, `once` and `local` remain
ordinary identifiers everywhere else, including as type names (`x: borrowing` is
the type named `borrowing`, since no type follows the word).

`borrowing` and `consuming` are accepted only on a parameter of a linear type, and `once`
only on a function-typed one; anywhere else the modifier is an error. This holds for a lambda
parameter as for a declared one, including a pattern slot
(`\ ((a, b): borrowing (Int, Int)) -> …`, reported as "this lambda's pattern parameter") and a
mode written inside an arrow in its annotation. A type variable cannot be written in a lambda
parameter annotation, so `where linear` has no lambda case.

**Where a use is a borrow.** A reference to a linear binding is a borrow when it
sits at a `borrowing` parameter position, or when the binding it names is itself a
`borrowing` parameter and the reference merely *reads through* it — as the base of
a field access or as a `match` scrutinee. Every other reference consumes. So
`p.x + p.y` is legal for `p: borrowing Pos` and remains a reuse for an owned `p`.

**Rules.**

- **Leak is unchanged and strict** — a borrow never discharges the once-only
  obligation, so an omitted `close` is still rejected. That is the point of the
  feature.
- **Use after consume** — a borrow may not follow the consume along a path
  (`close(conn); write(conn, …)` is rejected). Borrow-then-consume is the normal
  order and is fine. Evaluation order is the one fixed in §6.
- **A borrow lasts the whole call.** A value passed at a `borrowing` position may
  not be consumed by another argument of the same call: with
  `f(b: borrowing File, c: File)`, `f(x, x)` is rejected, since `f` could read `b`
  after consuming `c`. Borrowing one value at two positions is fine.
- **Branch convergence** applies to consumes only; arms need not agree on borrows.
- **Borrowed contents** — destructuring a borrowed value binds every field that is
  or holds a linear value as borrowed, so they cannot be consumed out from under
  the owner. For the same reason a **field that is or holds a linear value may not
  be read out of a borrowed value** (`w.inner` where `w: borrowing Wrap` and
  `inner` is `File`, `Maybe File` or `(File, Int)`): the result would be an owned
  value its real owner will still release. A field that holds no linear value
  reads freely.
- **A consume may not follow a fallible bind.** A `<-` bind whose right-hand side is
  `Maybe` or `Result` short-circuits (§5.9), so the steps after it are conditional.
  Consuming a binding from outside the block there would be skipped on the failure
  path and the value leaked, so it is rejected; consume before the first fallible
  `<-`, or branch explicitly with `match`. The condition is the **bind's** type, not
  the block's, and `!{IO}` does not exempt it: an effect row and a short-circuit are
  orthogonal, so an `!{IO}` block containing a fallible bind does *not* run every
  step. A block whose own type is `Maybe`/`Result` but whose binds are all
  non-fallible is likewise unaffected — nothing in it can end the block early.
  The same holds after a `try` (§5.9.1), and the error names the `try`.
- A `borrowing` parameter may not be consumed or returned.
- An argument at a `borrowing` position must be a **variable reference**; a
  freshly-built value that is or holds a linear value there would never be
  consumed.
- The modifiers are **erased**: they reach no IR pass and emitted code is
  byte-identical with and without them.

**Ownership is part of the function type (Milestone 4.6).** `(borrowing T) -> U`
and `T -> U` are **different types**, and the ownership is carried on the arrow
alongside the effect row. A `borrowing` function may therefore be bound, passed
and called as a value, and class and instance methods may carry modifiers — the
mode is readable wherever the type is.

The two conventions are **invariant**: neither substitutes for the other, in
either direction. Supplying a consuming function where a borrowing one is expected
means the value is released by a call whose caller still owns it (double consume);
supplying a borrowing one where consuming is expected discharges the caller's
obligation through a call that releases nothing (leak). A mismatch is a type
error. One between `borrowing` and consuming is decided once types are known
(below), so it is reported at the declaration that holds it.

**On a type holding no linear value the two coincide.** The modes are erased, and
such a type has nothing to own, so `(borrowing Int) -> Int` is the type
`Int -> Int`. The rule is decided once the parameter's type is known, not when the
two arrows meet: `apply(peek_it, 40)` with `peek_it: (borrowing a) -> Int` and
`apply(f: b -> Int, x: b)` compiles, since `b` is `Int`; with `where linear b` on
`apply`, `apply(peek_it, L(1))` is a mismatch. A `where linear` variable counts as
linear. This is the `borrowing` axis
only: `once` and `local` must still match exactly. A function type inside an
instance method's signature, in a parameter or the return type, is compared with
the class's before any type is known to be linear, so there its modes must match
exactly.

Two consequences follow:

- **An instance method's modifiers must match its class declaration's.** A call
  dispatches through the class signature, so an instance that borrows where the
  class consumes would leak, and one that consumes where the class borrows would
  release a value its caller still owns. Compared as *ownership*, not as written
  text: `consuming` on the instance against an unmodified class parameter agrees,
  since both consume, and on a parameter type holding no linear value any two of
  them agree (`fn peek(r: Int)` implements `fn peek(r: borrowing a)` at `Int`). A
  class method's signature takes the modifier rules a function's does, except that
  the class's own variable may be borrowed, since an instance may put a linear type
  there.
- **An UNMARKED arrow type means consuming.** Passing a borrowing function to a
  parameter annotated `(T) -> U` is an ownership mismatch. To accept one, mark
  the arrow's parameter: `(borrowing T) -> U`. The modifier is written inside the
  parentheses, which are then the parameter's own rather than a grouping, and the
  reading is taken only when an `->` follows the closing paren — `borrowing`,
  `consuming` and `once` are ordinary identifiers everywhere else, so `(borrowing a)`
  with no arrow after it is an ordinary type application, exactly as `x: borrowing`
  is the type named `borrowing`.

  The same rules apply as on a declared parameter, and are enforced where the
  modifier is WRITTEN rather than at some later use: a modifier on a non-linear or
  type-variable parameter is rejected, in a return type as well as a parameter
  type, and at any depth — inside a type argument (`List ((borrowing a) -> Int)`)
  or a tuple component, not only on the outermost arrow. `consuming` is checked
  too, although it denotes the same ownership an unmarked arrow has: the rule is
  about what the author wrote, not about what the type system kept.

  This is what makes the with-resource combinator expressible:

  ```
  fn with_file(path: String, work: (borrowing File) -> Int) -> Int
  ```

  `work` borrows, so `with_file` still owns the `File` and is the one that closes
  it — the release cannot be forgotten by a caller.

  **A lambda may fill such a slot.** A lambda parameter whose mode is unwritten
  takes the slot's **`borrowing`**, so `with_file(p, \c -> peek(c))` and the
  `_`-hole spelling `with_file(p, scaled(_, 5))` both mean a borrowing parameter.
  A **written** mode is never overridden and must match. The push-down is a
  checking rule, so it reaches a lambda written *at* the argument; one bound by a
  `let` first must spell the mode.

  Only `borrowing` is taken this way. **`once` is never inferred for a lambda
  parameter**: it is a promise about how often the parameter is invoked, and a
  promise must be written — so an unannotated lambda whose own parameter sits at
  a `once` slot stays an ownership mismatch. Written
  (`\(w: once Unit -> Int) -> w(())`), it is checked as a declared function's is
  (below): at most one run per path, and no escape to a slot without the promise.
  This is about the lambda's *own* parameter, not the slot the lambda itself
  fills: passing an unannotated lambda **to** a `once` parameter is the one-shot
  move below, and compiles.

  This is the one case in which a linear lambda parameter is accepted — **a
  lambda may take a linear parameter iff it borrows it.** A borrow carries no
  consume obligation, so the 0..n run count that defers the rest of higher-order
  linearity is silent about it. The body is held to the rule any `borrowing`
  parameter is held to: it may read the value, not release it, and returning it
  counts as releasing it. What the lambda **captures** is unaffected — a captured
  linear value, owned or borrowed, is still rejected.

**A modifier on a non-linear parameter is an error**, as is one on a
type-variable parameter without `where linear` (reported distinctly): an unbounded
variable is never linear, so the modifier would mean nothing. Under the bound
`borrowing a` is allowed. Swift SE-0427 draws the same line, making generic
parameters `Copyable` by default and requiring `<T: ~Copyable>` to opt out.
`extern fn` signatures are checked the same way even though they have no body. This diverges deliberately from Swift, whose
`borrowing`/`consuming` apply to any parameter because under ARC they still change
retain/release traffic. Sprout has a tracing GC and erases the modifiers, so on a
non-linear parameter they would carry no meaning at all; rejecting them keeps them
from reading as enforcement that is not there.

**One-shot closure parameters (`once`, Milestone 4.4a).** A parameter may be
declared `once`:

```
export fn task_spawn(scope: Scope, work: once Unit -> Unit !{IO}) -> Unit !{IO} = …
```

This is a promise by the **callee**: it invokes `work` **at most once**, and does
not store or return it. The promise is **checked, not assumed** — a function, or
a lambda, declaring `once p` may use `p` at most once along any path, counted per
control-flow path, so `if c then p(x) else p(x)` is one invocation and is legal
while `p(x) + p(x)` is not. Zero uses are legal: the bound is from above, so one
path may invoke and another not (`if c then p(x) else 0`, or an invocation after
a fallible `<-`).

Every use of `p` other than a call must hand it to a position that makes the
same promise. `p` may be passed at a `once` (or `once local`) position, or
captured by a lambda that itself sits at one, whose result then counts as
returned. Returning `p`, storing it, binding it with `let`, or passing it at an
ordinary or plain `local` position is an error, because the receiver could
invoke it again.

`once` is only meaningful on a **function-typed** parameter; elsewhere it is an
error. In particular it is rejected on a **type-variable** parameter, and for a
reason of its own — not the universe argument that rejects `borrowing a`. The
licence `once` grants rests on the callee being able to *invoke* the parameter,
which it cannot do when the type is not known to be a function, while the value
would remain freely returnable and duplicable. `once a` is therefore strictly
worse than a concrete parameter whose promise is merely wrong.

The promise licenses one thing at the **caller**: a lambda passed at a `once`
position may **move** linear values into itself. A moved capture is consumed *at
the call*, so it is discharged there and any later use is a reuse:

```
conn <- accept(listener)
task_spawn(scope, \_ -> handle_conn(conn))   # conn is MOVED into the closure
                                              # any use of conn after this is rejected
```

- Each moved value must be consumed **exactly once inside the closure body**, on
  every path. The body is checked by the ordinary rules, so branch convergence and
  reuse detection apply unchanged within it. Reading the moved value before
  consuming it inside the same closure is a normal borrow-then-consume and is
  allowed — a closure whose `do` body writes `c` and then closes it (`write_all(c, x)`,
  then `close(c)`) is the intended shape.
- A value the closure only **borrows** — reads without consuming — may not be
  captured at a `once` parameter alone: the closure may run after the owner has
  consumed the value. Declaring the parameter `local` (below) supplies the
  missing non-escaping promise.
- A **consuming** linear lambda parameter is still rejected: `once` bounds how
  often the closure runs, not what may be handed to it on each run. A
  **borrowing** one is accepted, here as at any other position (§5.8).
- `once` is **erased**, like the ownership modifiers, and is part of the function
  type, so it is compared invariantly at unification.

**Non-escaping closure parameters (`local`).** A parameter may be declared
`local`, alone or as `once local`; the mode is function-typed only:

```
export fn with_timeout(ms: Int, body: local Unit -> a !{IO}) -> TimeoutResult a !{IO} = …
export fn with_scope(body: once local Scope -> a !{IO}) -> a !{IO} = …
```

- **Callee promise, checked.** The closure does not outlive the call. In the
  callee the parameter may only be called, passed at another `local` (or
  `once local`) position, or captured by a lambda that itself sits at a `local`
  position, whose result then counts as returned. Returning it, storing it,
  binding it with `let`, passing it at an ordinary position or capturing it in
  an ordinary lambda is an error. The closure may be called any number of times
  unless it is also `once`. A `once local` parameter must satisfy both rules, so
  it may be passed on only at a `once local` position.
- **Caller licence.** A lambda at a `local` position may capture **borrowed**
  values: a `borrowing` parameter, or an owned linear binding it only reads. The
  borrow lasts for the whole call, so the value may not be consumed by another
  argument of that call. Moves into the closure are accepted only at
  `once local`, as at `once`; at plain `local` the closure may run many times.
  A `handle` branch (§5.5a) is such a closure, and what it reads is borrowed for the whole
  `handle`.
- **Restrictions.** `local` is rejected on a non-function parameter and on a
  type-variable parameter, for the reason given for `once`. It is never accepted
  on a lambda's own parameter and never inferred onto one, because the callee
  check runs only over declared functions.
- `local` is **erased** and is part of the function type, so it is compared
  invariantly at unification.
- **In the standard library.** The concrete combinators (the prelude's `range_*`, `list_*`,
  `vec_*`, `string_fold`, `result_*`, `when_ok`, `when_error`; `stdlib.mutable`'s `mutvec_*` and
  `mutmatrix_*`; `stdlib.linvec`'s `linvec.accum`; `stdlib.list`'s `map_adjacent`), the
  `Foldable` methods and the generic functions over them (`fold`, `fold_while`, `any`,
  `all`, `find`, `find_index`, `find_map`, `count`, `fold_indexed`, `min_by`, `max_by`), `Zip`'s
  method with `zip_with`, and `stdlib.sort`'s `Sort` method with `sort_by`, take their
  function `local`, so a lambda passed to them may read a borrowed value, comprehensions
  included. `Functor`, `Filterable`, `Applicative`, `Monad`
  and `Traversable`, and `map`, `filter`, `filter_map`, `partition`, `map2`..`map5`,
  `and_then`, `traverse`, `concat_map`, do not: an instance for a function-shaped type (a
  parser, state or reader monad, a lazy functor) keeps the function, and `local` in the class
  would forbid it. A `Foldable` returns the final accumulator, so it has no use for keeping
  `step`; a `Zip` instance applies `g` while it builds the result, so neither does it. A `_` hole
  inside the function argument (`list_fold(step(c, _, _), 0, xs)`) is a lambda at the `local`
  slot and lends; a `_` for the data argument (`xs |> list_each(f, _)`) is an ordinary lambda
  around the whole call and does not, so use the direct call there. Because `local` is part of
  the function type, two kinds of program that compiled before are now rejected: a user `instance
  Foldable` whose `fold_values` or `fold_while_values` function parameter lacks `local` (write
  `local`), and a combinator passed as a value where a plain function type is expected, such
  as `list_fold` for a `(b -> a -> b) -> b -> List a -> b` parameter (wrap it in a lambda).
  A bare name the compiler already wraps in a lambda — a `fn`, or a class method, with its
  own `where` clause — is the exception: the lambda has plain parameters, so such a name is
  accepted at a plain function type, where the same function without a `where` is rejected.
- An `extern fn`'s modes cannot be checked and are trusted. An extern whose
  signature writes `local` is therefore reachable only from its declaring module
  (§Externs). See `docs/local-closures-v0.md` §6.5.

**At most once, not exactly once.** The type system bounds invocations from above
only — matching Rust's `FnOnce` and OxCaml's `once`, both of which are also
at-most-once. Leak-freedom for a moved value therefore also depends on the
callee's runtime contract that the closure *does* run: for `stdlib.task` that is
`with_scope`'s unconditional join.

**Leak-freedom holds absent scope cancellation.** Cancelling a scope force-drops
its tasks that are parked (on I/O, `task_sleep`, a channel or `select`); a task
that has not started yet still runs. Every `with_timeout` expiry drops its body the
same way. A dropped task never finishes its closure, so a linear value it holds at
that park, whether moved in or created inside the task, is never released — while
the program still type-checks as consume-exactly-once clean. Sprout has no
destructors, so closing this requires release-on-drop in the scheduler rather than
a typing rule. Until it exists, do not cancel a scope whose tasks hold a linear
resource across a park, and do not let a `with_timeout` body create one it holds
across a park. A drain loop holds a `CListener` across the park in `c_listener_wait`,
so it is ended by `c_listener_stop`, never by cancelling its scope. Lending is safe: a
`with_timeout` body is a `local` closure, so the caller keeps a borrowed value and
releases it after either outcome.

**Deferred (rejected with a diagnostic, never silently accepted):**

- Higher-order linearity beyond the `once` case — a linear binding captured by a
  lambda at an **unannotated** parameter, and **consuming** linear lambda
  parameters, are not yet supported, nor is capturing a **borrowed** value
  at a parameter that is not `local`. The prelude's concrete `list_*`, `vec_*`, `range_*`,
  `string_fold` and `result_*` combinators and the `Foldable` functions take `local`, so
  `list_each(\x -> write(conn, x), xs)` lends `conn`; the class methods `map`, `filter`,
  `and_then` and `traverse` do not. Two shapes are no longer deferred: the
  spawn-a-handler server, a move into a one-shot closure, so `stdlib.http_server` runs on
  the linear socket API throughout; and the with-resource combinator, whose work function
  takes the resource `borrowing` (§5.8).
- Containment virality **as a property of types** — linearity is still
  *per-declaration*: a record that merely contains a linear field is not itself
  linear (contrast Austral), so `Maybe File` is not a linear type. What containment
  decides is which **bindings** carry the use-exactly-once obligation — every
  binder, parameters included (above). Making linearity itself containment-computed
  would further reach parameter *modes*, `borrowing` filters and field reads, and
  stays deferred. It no longer waits on a linearity bound for type parameters:
  the case that motivated that (`Chan a`) is a phantom parameter, which containment
  now declines to descend on its own. See `docs/linearity-virality-v0.md`.

#### `LinVec`: a pure vector with in-place writes

`stdlib.linvec` declares `export wrap linear LinVec a = Vector a`, abstract: only its module
builds or takes one apart. A set, push or pop consumes the vector and returns it, and linearity
guarantees no one holds the old one, so the change cannot be observed and the signature is pure. A
`LinVec` is a `Vector` at runtime (§5.6.1), so a set allocates nothing. They are written qualified
here, as after `import stdlib.linvec as linvec`. `linvec.set`, `linvec.push` and `linvec.pop` wrap
the module's private functions `linvec_set`, `linvec_push` and `linvec_truncate`. Each calls an
`!{IO}` writer (`vector_mutset`, `vector_push`, `vector_truncate`) inside `unsafe_pure` (§6).

```
linvec.new(n: Int, x: a) -> LinVec a                     # n copies of x
linvec.get(i: Int, v: borrowing LinVec a) -> Maybe a     # Nothing out of range
linvec.set(i: Int, x: a, v: LinVec a) -> LinVec a        # traps out of range
linvec.length(v: borrowing LinVec a) -> Int
linvec.empty() -> LinVec a                               # a fresh vector of length 0
linvec.from_list(xs: List a) -> LinVec a                 # a fresh vector of the list's elements
linvec.from_vec(v: Vec a) -> LinVec a                    # a fresh copy; `v` is unchanged
linvec.push(x: a, v: LinVec a) -> LinVec a               # amortised O(1)
linvec.pop(v: LinVec a) -> (Maybe a, LinVec a)           # the last element and the rest
linvec.freeze(v: LinVec a) -> Vec a                      # O(1); the vector's life ends
linvec.drop(v: LinVec a) -> Unit
linvec.scatter(is: List Int, x: a, v: LinVec a) -> LinVec a
linvec.accum(f: local a -> b -> a, pairs: List (Int, b), v: LinVec a) -> LinVec a
```

- `linvec.set` out of range, and `linvec.scatter` or `linvec.accum` with an index out of range,
  stop the program with a runtime error, as `mutvec_set` does. `linvec.get` out of range is
  `Nothing`, as `vec_get` is.
- `linvec.push` appends, doubling the storage when it is full. `linvec.pop` removes the last
  element and returns it with the rest; on an empty vector it returns `(Nothing, v)`, the vector
  unchanged. The capacity never shrinks.
- `linvec.scatter` sets `x` at each index in order; `linvec.accum` sets `f(old, y)` for each
  `(i, y)` in order, so a repeated index folds.
- Every path must consume the vector: return it, pass it on, or end it with `linvec.freeze` or
  `linvec.drop`. Otherwise the leak rule (above) fires. A set
  inside a lambda is rejected: a lambda may not consume a linear parameter. Use explicit
  recursion or the bulk operations. A lambda may READ a `LinVec` it captures inside a
  combinator that takes `local`: `list_fold(\ (n, c) -> … linvec.get(c, seen) …, 0, cells)`.
- `LinVec (LinVec a)` is rejected where it is built, by the bound on `linvec.new`'s `a`.

Design and measurements: `docs/persistent-array-v0.md` §5.3.

### 5.9 The fallible `<-` bind

Inside a `do` block, `<pat> <- <e>` is an **effectful bind** when `e`'s type is
anything other than `Maybe`/`Result`, and a **fallible bind** when it is one of those
two. `Maybe` and `Result` are the only short-circuiting families; the behaviour is
not user-extensible.

**The kind is decided at the bind**, from `e`'s type as inferred from `e` and the steps
before it. If the head of that type is still unknown there, as in `x <- pure(1)`, whose
type constructor only the tail or the signature fixes, the bind is effectful and binds
the whole value. If the head later turns out to be `Maybe` or `Result`, that is a
**type error**, since the bind would have had to unwrap. Give `e` a known type at the
bind. As with comprehension sources (§5.10), the type must be known where it is used.

A fallible bind `x <- e` where `e : Result E A` binds `x : A` on success. On failure
it **ends the enclosing `do` block**, whose value is the failure; when that block is
the function body, the function returns it. A failure in a nested block ends only that
block, and a `do` inside a lambda is the lambda's own block. `Maybe` behaves the same
way with `Nothing` in place of `Err`.

Because the failure becomes the block's value, a fallible bind is well-typed only
where the block's type can carry it:

| Right-hand side | Block's type must be | On failure |
| --- | --- | --- |
| `Result E A` | `Result E B` — same error type `E` | the block is `Err e`, unchanged |
| `Maybe A` | `Maybe B` | the block is `Nothing` |

Anything else is a **type error**, including a non-fallible block type (`Int`,
`String`, `Unit`, …), the other family, and the same family with a different error
type. Convert at the bind with `map_error` to change `E`, or handle the failure in
place — see the discard form below — rather than propagating it.

The binder does not affect propagation: `_ <- e` short-circuits exactly as `x <- e`
does, and is subject to the same rule. To run a fallible expression and **continue**
regardless, use it as a bare statement, which discards the whole `Maybe`/`Result`:

```sprout
do
  x <- may_fail(a)       # want the value; failure propagates (block must be fallible)
  _ <- may_fail(b)       # ignore the value; failure still propagates
  may_fail(c)            # run it, discard the Result, CONTINUE
  done(x)
```

Only one family may short-circuit within a single block; mixing `Maybe` and `Result`
binds is rejected. The block's own type is the type of its **last** step and is not
implicitly wrapped: a `Result`-returning function whose `do` block ends in a bare `A`
is a type error, not an implicit `Ok`.

Effects are orthogonal. `!{IO}` describes *what a step may do*, not whether the block
can exit early, so an `!{IO}` block containing a fallible bind still short-circuits
and its later steps are still conditional (see §5.8's consume rule).

### 5.9.1 `try`

`try e` passes a failure on and gives the success. It replaces the fallible `<-`
once the migration in `docs/try-propagate-v0.md` §8 completes; until then both work.

```sprout
fn sum_pos(a: Int, b: Int) -> Result String Int =
  let x = try check_pos(a)
      y = try check_pos(b)
  in Ok(x + y)
```

**Where.** `try` starts the right-hand side of a `let` (in `let … in` and in `do`,
alone or in a group), a `where` binding or a `<-` bind, or a `do` statement. Inside
parentheses it may also head a right-hand side followed by a field, a call or a
record update: `(try load()).x`, `(try load()) with (x = 1)`. Anywhere else, and in a
top-level `let`, which has no block to end, it is an error.

**The operand** is a name, a field, a call (a constructor's included) or a
parenthesised expression. An operator, a pipe, a lambda, `-`, `!`, `if`, `match`,
`do` or `let` needs parentheses: `try (s |> parse)`.

**Meaning.** `let p = try e` followed by the rest of its block means

```
match branch(e) with
| Continue p -> <rest of the block>
| Break f -> f
```

with the prelude's `branch`, `Continue` and `Break` (§8.5), never a module's own or a
local of that name. `e` runs once. `p` may be any pattern a `let` takes; a refutable
one without `else` is a non-exhaustive match. `x <- try e` runs `e`'s effect and binds
the success: it never unwraps a second time, so `e : Result E (Maybe A)` binds a
`Maybe A`. `x <- (try e).f` binds the success, then runs `<-` on its `.f` as on any
value: a `Maybe` or `Result` there is unwrapped. A `do` statement `try e` means
`_ <- try e`: it passes a failure on and drops the success. As a block's last step
`try` is an error, since the block ends there anyway.

**Typing.** `e : t a` with an instance `Propagate t`; the binding gets `a`. The
failure `f : t b` becomes the value of the enclosing `let … in` or `do` block, the
function's when that block is its body, so the block's type must unify with `t b`:
a `Maybe` failure in a `Result` block, or `Result String _` in a `Result Int _` block,
is an error at the `try`. When the declaration returns the failure's type, a block
value of another type is the error instead, at that value. A failure in a nested block ends only that block; a `do`
inside a lambda is the lambda's own block.

**Reserved.** No `else` and no `with` directly after a `try` operand. For `let..else`
on the success write `let Just y = (try e) else …`; for a record update write
`(try e) with (…)`.

**Linear values.** A consume after a `try` in its block is rejected, as after a
fallible bind (§5.8): the failure path skips it.

**Cost.** When `e`'s type has an instance whose `branch` is one `match` on its
parameter, with one `Continue(v)` arm and every other arm `Break(…)`, every arm's
pattern a constructor and no other arm the `Continue` arm's, and the instance has
no `where` context, the compiler puts that `match` in place of the `branch` call.
Accepted programs and their results are the same either way. The result is the `match` written by hand: no call and no
`ControlFlow` value. Otherwise, and in generic code (`where Propagate t`), `try`
calls `branch` and allocates a `ControlFlow`. The type must be known at the `try`
for the first case, the `try` must be in a function or instance method, and the
instance and what its `Break` arms call must be checked before that function:
declared after it without a dependency, or in a binding group with it, they are
not, and `try` calls `branch`. The instance itself is in scope anywhere in its
module, and in a module that imports it.

### 5.10 List comprehensions

```
comprehension ::= '[' expr 'for' generator { ',' generator } ']'
generator     ::= pattern 'in' expr { 'if' expr }
```

Generators are separated by commas; a guard attaches to the generator on its
left with **no** comma, and a generator may carry several guards. `for` is a hard
keyword (§2), so a comprehension is distinguished from a list literal by a single
token of lookahead and `[a, b | rest]` still parses as a tail pattern.

The value of a comprehension is always a `List`, whatever the generator ranges
over. In a `Vec`-expected position it is wrapped in `vec_from_list(…)`, the same
context-directed lowering a list literal gets — being always a `List` is exactly
what puts it inside that rule's soundness boundary (§5.5.1).

**Generator sources.** The source expression must have type `List a`, `IntRange`,
`Vec a` or `String`; the element has type `a`, `Int` for an `IntRange`, `a` for a
`Vec`, which is walked in increasing index order, and `Char` for a `String`, which
yields its Unicode scalar values in text order. A combining sequence or a
multi-scalar emoji gives each of its scalars, not one grapheme. This set is **closed for now**: there is no
`Generator` class, and widening it is a separate design
(`docs/iterable-v0.md`). The source type must be *known* at the generator: its
head constructor must be solved, whatever its arguments, so `[x for x in []]` and
`[x for x in vec_empty()]` are accepted with the element type unsolved. A wholly
unsolved type is an error, not a deferred constraint, so `fn f(xs) = [x for x in
xs]` is rejected until `xs` is annotated.

**Generator patterns must be irrefutable.** A pattern that can fail to match is
rejected; it is *not* a filter that silently drops non-matching elements. This is
the same judgement `match` exhaustiveness uses (§5.5), so a single-constructor
pattern — tuple, `wrap`, one-variant ADT (a record has no pattern, §5.6.4) — is accepted and `Just x` is
not. To drop elements, say so with `list_filter_map`. The pattern binds each name at
most once (§5.5): `for (a, a) in xs` is an error, reported at the second `a`.

**Guards** must have type `Bool`. A guard is evaluated only when every guard to
its left, on the same generator, has passed. A comprehension guard is this `if`
syntax, not the prelude's `guard` function (§8.5), which builds a `Result`.

**Evaluation order and multiplicity.** Generators nest left-to-right, the
leftmost being outermost, and results are produced depth-first: for two
generators the second varies fastest. The first generator's source expression is
evaluated **once**; every later generator's source is evaluated **once per
iteration of the generators enclosing it**, so an effectful inner source runs
repeatedly. A failing guard skips the generators to its right entirely. The
element expression is evaluated once per surviving combination, in result order.

Effects in the element, the guards and the sources are those of the comprehension
as a whole, and occur in the order above.

**Linear types.** A comprehension may not bind a linear value in a generator, nor
consume one from the enclosing scope in its element or guards (§5.8). Both are
rejected; higher-order linearity is deferred, and the number of iterations is not
known statically.

Equivalent to a fold that accumulates in reverse and reverses once at the end, so
a comprehension over any source runs in constant stack space:

```sprout
[e for x in src if p]
# ≡  list_reverse(list_fold(\(acc, x) -> if p then Cons(e, acc) else acc, Nil, src))
```

The accumulator is a compiler-generated binder that cannot capture, or be
captured by, any user name.

A `let` qualifier and parallel (zip) generators are deliberately
absent; see `docs/list-comprehensions-v0.md` and `docs/iterable-v0.md` for the
rationale and open questions.

## 6. Evaluation Semantics (Strict)

1. Function application: evaluate callee, then args left-to-right.
   A call to a known function must supply exactly its parameters: supplying fewer is a
   compile error (`'f' expects N arguments, got M`, §5.3), and so is supplying more.
   A call to a function **value** (a `let`-bound lambda, for one) is counted at run
   time, after its arguments are evaluated: a count other than the value's arity, fewer
   or more (up to what its type takes, counting every arrow), stops with `runtime error:
   this function value expects N arguments, got M`. More arguments than the value's type
   takes is a type error. To bind some arguments now, use a `_` placeholder (§5.3),
   which builds a closure that captures the supplied ones.
2. Lambda expression: evaluating a lambda produces a closure that captures the current lexical environment.
3. Function-local `where` bindings evaluate in source order after function parameters are bound, with each binding extending the environment for later bindings and the final body.
4. `let`: evaluate RHS immediately, then bind. A `let` runs even if its name is never used: a pure RHS can still panic.
5. Binary operators: evaluate left operand, then right operand.
   - Integer division `/`: dividing by zero **panics** with a runtime error
     (`division by zero`) rather than producing an undefined result. `INT_MIN / -1`
     also panics, for the same reason: it is the one input for which the mathematical
     quotient does not fit in `Int`. For a total, non-panicking division use
     `safe_div : Int -> Int -> Result DivByZero Int`, which returns `Err(DivByZero)`
     in exactly those two cases.
   - `Int` addition, subtraction, multiplication, and unary negation **panic** on
     overflow, with a source-located message naming the operator; see §8.1. `Int`
     never silently yields a wrong value. `BigInt` (`docs/bigint-v0.md`) is the
     escape hatch for values that do not fit in 64 bits.
   - `Double` operators never panic; they give IEEE 754 results (§4.1).
6. Short-circuiting:
- `a && b`: evaluate `b` only if `a` is `true`.
- `a || b`: evaluate `b` only if `a` is `false`.
7. `if`: evaluate condition, then exactly one branch.
8. `match`: evaluate scrutinee once, then patterns in order, evaluate first matching branch.
9. Constructors and tuples evaluate fields left-to-right before construction.
10. Top-level `let` initializers run in dependency order (§5.2), imported modules first.
11. `do` block: statements evaluate top to bottom, and a `let` or `<-` binding is in
    scope for the statements below it. The block's value is its last statement's,
    unless a fallible bind (§5.9), a failing `try` (§5.9.1) or a refutable binding's
    `else` (§5.2.2) ends it first.

Effect note for v0:

- Calling a function typed with `!{IO}` behaves like any other strict function call.
- Effects happen when the call expression is evaluated.
- Host-implemented builtins participate in effect checking exactly like ordinary
  functions; their declared function type is the language contract. A builtin has
  no Sprout body to infer from, so its declaration is taken on trust and is the
  one place the effect discipline rests on an assertion rather than a check —
  which is why the rule below is stated normatively and `runtime/APPROVED_BUILTINS`
  requires a justification per entry.
- **`unsafe_pure`** is the second such place. `stdlib.unsafe` declares
  `unsafe_pure(action: local Unit -> a !{IO}) -> a where linear a`, which runs `action(())` and gives its result a
  pure type. The caller asserts that, apart from a trap, the action's effects are observable only
  through its result. It is a compiler intrinsic with no C symbol, reserved for the stdlib
  modules the compiler lists (`stdlib.linvec`; module names under `stdlib` belong to the stdlib
  root, §"Externs are outside the module system"): a reference from any other module, a declaration
  outside `stdlib.unsafe` and `export` on it are compile errors. Its argument must be a lambda
  literal, and the name cannot be used as a value. Design: `docs/unsafe-primitives-v0.md`.
- A builtin uses `!{IO}` when evaluating the call may interact with runtime or
  external state such as terminal IO, files, environment, network, randomness,
  or host-backed analysis services **in a way the rest of the program can
  observe**. The qualifier is normative: the test is whether a *continuation* can
  tell the call happened, not whether the implementation touches a descriptor.
  The two readings differ only on builtins that abort, covered below.
- A builtin stays pure when it only computes or transforms values, even if its
  result type is `Maybe ...` or `Result ...`.
- **Aborting the program is not an effect.** A builtin that may terminate the
  process stays pure. An abort has no continuation, so no Sprout expression can
  observe it, and no caller behaves differently for having called a function that
  might abort — if it aborts, the caller does not run.

  This is not a new exemption; it is what the prelude has always done.
  `sprout_fail` writes `runtime error: <msg>` to stderr and calls `exit(1)`, and
  over 200 of its call sites sit behind builtins that are overwhelmingly declared
  **pure**: `vector_length : Vector a -> Int` aborts on a null vector, as do
  `vector_get`, `str_len` and most of the rest.
  Under the descriptor-touching reading every one of them would be `!{IO}`.

  `panic : String -> a` is the only builtin whose *sole purpose* is to abort, and
  until 2026-08-16 it was the only one annotated `!{IO}` for it. That made it the
  odd one out rather than the exception, so it is now declared pure like the rest.
  Its bottom-shaped return type `a` already carries the only information a caller
  can act on: this does not come back.

  The cost was measured in both directions: as `!{IO}` it made nine functions in
  `stdlib/compiler/` — pure in every case where they return, ending in
  `| _ -> panic("… (internal error)")` — report as effect gaps. It also matches
  every language surveyed; Java, Swift and Zig each track recoverable failure in a
  signature and each deliberately exempt the abort, and Koka, the one language
  that tracks it, tracks it as `exn`, a separate weaker effect inside its own
  `pure` alias rather than folded into `io`. Rationale and primary sources:
  `docs/effect-enforcement-v0.md` §6.

  Note this does **not** generalise to "diverging calls are pure". An infinite
  loop is not an abort; a Sprout function that never returns but keeps running
  can still perform observable I/O, and its effects are tracked as usual. The
  exemption is for termination of the whole program, which is why it covers
  exactly one builtin.
- v0 provides only restricted effect polymorphism via a single effect variable
  per signature, such as `!{e}`.
- v0 does not provide delayed execution or open effect rows (a label beside an
  effect variable). Effect handlers exist only as `handle` over a declared
  effect (§5.5a, §8.7).
- Because top-level `let` bindings must be pure, imported modules do not perform
  effectful initialization merely by being loaded.

> **Enforced.** A top-level `let` whose initializer's resolved effect is not pure is a
> compile error, reported with the §7 rule 8 post-pass: `let boom = print("at load time")`
> is rejected, and so is `let x = loud()` for a user `!{IO}` function. An unresolved
> effect variable counts as not pure. `--phase effects` prints such a `let` as `LET`.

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

## 8. Standard Library Math Modules

Sprout splits its math surface by numeric type, one module each, so that both can
use plain unprefixed names:

- **`stdlib.math.int`** — the normative integer math module. Its exports and
  semantics are specified below.
- **`stdlib.math`** — the `Double` (§4.1) layer. Its surface is documented in
  `docs/stdlib-reference.md` and `docs/math-transcendental-v0.md` rather than fixed
  here.

Sprout has no overloading, so a single name cannot serve both types. The split is
what lets `abs`, `clamp` and `pow` mean the obvious thing in each module instead of
one of them carrying a C-style marker prefix (`fabs`, `fclamp`). Import qualified
when a module needs both:

```sprout
import stdlib.math as math
import stdlib.math.int as imath
```

### 8.1 `stdlib.math.int`

Exports:

- `abs(x: Int) -> Int`
- `min(x: Int, y: Int) -> Int`
- `max(x: Int, y: Int) -> Int`
- `clamp(x: Int, lo: Int, hi: Int) -> Int`
- `sign(x: Int) -> Int`
- `pow(base: Int, exp: Int) -> Maybe Int`
- `mod(x: Int, n: Int) -> Maybe Int`
- `gcd(x: Int, y: Int) -> Int`
- `lcm(x: Int, y: Int) -> Int`
- `is_even(x: Int) -> Bool`
- `is_odd(x: Int) -> Bool`
- `sum(xs: c Int) -> Int where Foldable c`
- `sum_by(f: local a -> Int, xs: c a) -> Int where Foldable c`
- `product(xs: c Int) -> Int where Foldable c`
- `product_by(f: local a -> Int, xs: c a) -> Int where Foldable c`

Semantics:

- `stdlib.math.int` does not introduce additional numeric types.
- `sum` and `product` are left folds over any `Foldable`, first element to last, from `0`
  and `1`. An empty structure gives `0` and `1`; neither returns a `Maybe`. `sum_by(f, xs)`
  and `product_by(f, xs)` apply `f` to each element first. Each is O(n). They trap on
  overflow at the first partial sum or product that overflows, under the trapping rule below.
  `stdlib.math` and `stdlib.math.bigint` export the same four names over `Double` and
  `BigInt` (`docs/stdlib-reference.md`).
- `mod(x, n)` uses Euclidean modulo.
- If `n > 0`, `mod(x, n)` returns `Just r` where `0 <= r < n`.
- If `n <= 0`, `mod(x, n)` returns `Nothing`.
- `pow(base, exp)` returns `Nothing` when `exp < 0`; otherwise it returns
  `Just` of the integer power.
- `Int` is a 64-bit two's-complement integer that **traps on overflow**: `+`, `-`, `*`
  and unary negation panic with a source-located message rather than wrapping, and `/`
  panics on a zero divisor and on `INT_MIN / -1`. This is the decided, long-term
  meaning of `Int` (`docs/bigint-v0.md` §4), not a placeholder for a future
  arbitrary-precision `Int`.
- `BigInt` is the arbitrary-precision type, in `stdlib.math.bigint`. It is a separate
  type, not a wider `Int` — see `docs/bigint-v0.md` for the representation, the API
  surface, and why the alternative (making `Int` itself arbitrary-precision) lost.
  Sprout hardwires `+`/`-`/`*` to `Int`, so `BigInt` arithmetic is named functions
  (`bigint.add(a, b)`) until the numeric classes land.
- `abs`, `pow`, `gcd`, and `lcm` panic rather than return a silently wrong result once
  computation leaves the representable range, per the trapping rule above.
- The presence of `pow` and `mod` in `stdlib.math.int` does not imply implicit
  numeric coercions or fractional arithmetic for `Int`. Fractional arithmetic is
  the separate `Double` type (§4.1); `Int` and `Double` never implicitly coerce.

### 8.1.1 Double bit access

Two functions in `stdlib.math` expose the raw IEEE 754 binary64 encoding of a
`Double`. They are not in the prelude: reinterpreting a `Double`'s bits is a
deliberate reach for the math module, and `to_double` remains the globally
available numeric bridge. Import `stdlib.math` to call them.

```sprout
double_to_bits(x: Double) -> Int
double_from_bits(bits: Int) -> Double
```

Both are **total** and are **reinterpretations, not conversions**:
`double_to_bits(1.0)` is `4607182418800017408`, not `1`. `to_double` remains the
numeric bridge. The round trip is exact in both directions for every bit pattern,
including both zeros — bit access is the only way to distinguish `-0.0` from `0.0`,
since IEEE compares them equal — and every NaN payload, which is never
canonicalised.

Like `to_double`, both are compiler intrinsics rather than runtime
functions. They may be passed to a higher-order function (`map(double_to_bits, xs)`),
but only where the argument types are known at the reference: an intrinsic has no
symbol of its own, so the wrapper the compiler synthesises for a first-class
reference lowers the operation itself rather than calling one. A reference whose
argument type is still a type variable — inside a function generic in that type — is
therefore rejected at compile time.

Rationale, the prior-art survey, and the rejected alternatives are in
`docs/double-bit-access-v0.md`.

`stdlib.math` declares one more intrinsic, `extern fn double_sqrt(x: Double) -> Double`,
without `export`: it is private to the module and `sqrt` is the API. The compiler lowers a
call to it to a single `llvm.sqrt.f64` — the IEEE 754 correctly rounded root, so `sqrt` of
a negative is `NaN`, of `-0.0` is `-0.0` and of `+inf` is `+inf`. It has no runtime symbol
and no `runtime/APPROVED_BUILTINS` entry. Because a call is lowered by name, declaring an
`extern fn double_sqrt` in any other module is a compile error.

### 8.1.2 Bitwise integer operations

`stdlib.bits` provides bitwise operations on `Int`. They are **functions, not
operators**: `>>` and `<<` are function composition (§5), and `&`, `^` and `~` are
not tokens of the language.

```sprout
bit_and(a: Int, b: Int) -> Int
bit_or(a: Int, b: Int) -> Int
bit_xor(a: Int, b: Int) -> Int
bit_not(a: Int) -> Int
bit_shl(x: Int, n: Int) -> Int      # left shift
bit_shr(x: Int, n: Int) -> Int      # arithmetic right shift (sign-filling)
bit_shr_zf(x: Int, n: Int) -> Int   # logical right shift (zero-fill)
```

Like `to_double` and the two functions above, these are compiler
intrinsics: each lowers to a single machine instruction. They may be passed as
values (`list_fold(bit_xor, 0, xs)`); the compiler builds a wrapper that lowers the
instruction, as for the two functions above. Being
`extern` declarations they are also **never module-qualified** (§"Externs are
outside the module system") — `import stdlib.bits` puts them in the build and they
are then called by bare name. They are written `export extern fn`. A parameter or
local binding with one of these names (or `to_double`,
`double_to_bits`, `double_from_bits`, `double_sqrt`) is an ordinary binding: a call through
it calls the bound function.

`bit_not(x)` is `-x - 1`: it flips every bit, so `bit_not(0)` is `-1`. It is the
integer complement, not the boolean `!`.

**Shift count.** A count of `0..63` shifts as expected. A count `>= 64` saturates to
the limit of the mathematical definition — `0` for `bit_shl` and `bit_shr_zf`, and
all sign bits (`0` or `-1`) for `bit_shr`. A **negative** count is an error: it
panics at run time, and a negative *literal* count is rejected at compile time.

**Shifted-out bits are discarded, and that is not an error.** `bit_shl` is `x * 2^n`
within a 64-bit window, so `bit_shl(1, 63)` is `-9223372036854775808` and
`bit_shl(2, 63)` is `0`, both total. This is deliberately independent of any
overflow policy for `*` (§6 item 5, §8.1).

**Width.** `bit_and`, `bit_or`, `bit_xor`, `bit_not` and `bit_shr` are defined
without reference to a width. `bit_shl` and `bit_shr_zf` are defined on the
64-bit two's-complement representation and stay that way — `Int` is not becoming
arbitrary-precision (§8.1; `docs/bigint-v0.md` §4). See
`docs/bitwise-int-ops-v0.md` §5.1 for the per-function partition.

`rotate`, `popcount` and similar are **not** provided: they are ordinary functions
composed from the above.

Rationale, the prior-art survey and the rejected operator spellings are in
`docs/bitwise-int-ops-v0.md`.

### 8.2 Partiality

`stdlib.math.int` follows Rule 1 of the partiality convention: an out-of-domain
`Int` argument returns `Maybe` (`mod`, `pow`), because `Int` has no spare bottom
value. `stdlib.math` follows Rule 2: an out-of-domain `Double` argument returns an
IEEE `NaN` or `±inf`, detected with `math.is_nan`. The rules, the rationale, and
the prior-art survey behind them are in `docs/math-partiality-v0.md`; Rule 1's
`Maybe`-returning signatures are a standing commitment and will not be narrowed to
total functions.

### 8.3 Integer ranges

`IntRange` denotes an **inclusive interval walked in a fixed direction**. The direction
is part of the value, not inferred from which bound is larger. Design rationale and prior
art: `docs/ranges-v0.md`.

It is an ordinary algebraic data type declared in the prelude, **not** a built-in opaque
type (§5):

```sprout
export type IntRange =
  | IntRange Int Int Int   # start, end, step
```

Three consequences follow from it being an ordinary type, and all three are normative:

1. It may be **destructured**, like any ADT: `match r with | IntRange s e st -> …`.
2. The constructor is **applicable**, and therefore applicable with a step outside
   `{+1, -1}`. `range_step` is defined as the **sign** of the stored field — `-1` when it
   is negative and `+1` otherwise — so every operation sees a legal direction regardless
   of what was stored. An out-of-range step is normalized, never honoured and never an
   error.
3. It **prints like an ADT**: `print(1..4)` writes `IntRange(1, 4, 1)`, the text of its
   `ToString` instance.

Programs SHOULD read the fields through `range_start` / `range_end` / `range_step` rather
than by pattern match, because only `range_step` applies the normalization in (2).

**Construction.** Two peer constructors, neither of which is the default spelling:

- `range_up(lo, hi)` — step `+1`, enumerating `lo, lo+1, …, hi`.
- `range_down(hi, lo)` — step `-1`, enumerating `hi, hi-1, …, lo`. Arguments read in
  iteration order, so the first argument is where enumeration begins.

`lo..hi` is sugar for `range_up(lo, hi)` — a call to that prelude function, so the syntax
requires the prelude to be in scope. **There is no descending literal**: `a..b` always
builds an ascending range. Both operands are evaluated left-to-right, as for any binary
operator.

**Emptiness.** A range is empty when its end lies past its start *in its direction of
travel*:

| step | non-empty when | empty when |
|---|---|---|
| `+1` | `start <= end` | `end < start` |
| `-1` | `start >= end` | `end > start` |

Emptiness is therefore direction-relative: `range_up(5, 1)` and `range_down(1, 5)` are
both empty, while `range_up(1, 5)` and `range_down(5, 1)` both have five elements. This
is the total answer in the sense of §8.2 — an empty interval is well defined, so no
partiality arises and nothing panics.

**Contracts on an empty range.** All of the following hold, for either direction:

- `range_count` is `0`
- `range_is_empty` is `true`
- `range_contains` is `false` for every target
- `range_to_list` is `Nil`; `range_to_vec` has no elements
- `range_fold(f, init, r)` is `init`, with `f` **not applied even once**
- `range_each(f, r)` applies `f` zero times

**Bounds are stored as written.** No normalization occurs, so `range_start` and
`range_end` return the operands as given — for a descending range, `range_start` is the
larger. `to_string` reflects those bounds and does not show the direction, so a
descending range and its reversed ascending twin render alike.

**Diagnostics.** A range whose bounds are both integer *literals* and which is empty for
its direction is **rejected at compile time**, naming the fix. This mirrors the rule for
shift counts (§8.1.2): the computed case gets the total runtime answer, while a
statically-known-empty range is a program that cannot be right. A range with computed
bounds is never diagnosed — `range_up(0, n - 1)` at `n == 0` is legal and empty, and is
the ordinary spelling of a half-open `[0, n)` walk.

**Step.** `range_step` reports `+1` or `-1`. No other step is constructible in this
version; arbitrary steps are deferred (`docs/ranges-v0.md` §4).

## 8.5 Standard Prelude Typeclass Instances

The following typeclass instances are provided by `stdlib/prelude.sprout` and are
automatically available without an explicit import.

**Declaration syntax.**  A `class` or `instance` declaration is a head followed
by a body of `fn` members.  The body takes one of two forms.

*Layout form* (idiomatic) — the members are the run of `fn` declarations
indented past the `class`/`instance` keyword and aligned on a single column.
The body ends at the first token that is not a `fn` on that column, normally the
next top-level declaration:

```sprout
class Codec a
  fn from_int(n: Int) -> a
  fn to_str(x: a) -> String

instance Codec Int
  fn from_int(n: Int) -> Int = n
  fn to_str(x: Int) -> String = int_to_string(x)
```

*Brace form* — the members are enclosed in `{ … }` and their indentation is not
significant:

```sprout
class Codec a {
  fn from_int(n: Int) -> a
  fn to_str(x: a) -> String
}
```

Both forms are accepted and denote the same declaration.  The layout form is
idiomatic; the brace form is **deprecated**.  It still parses — no source is
broken by the deprecation — but the linter reports every occurrence as
`deprecated-brace-body`, anchored on the opening `{`.  A `{` in an effect
annotation within the declaration head (`instance Boxer (a !{IO})`) is not a
body brace and is not reported.

The layout rule is the one `do`, `let … in` and `match` use (§2.1).  The
first member fixes the **block column**, and the body ends at a line at or left of
the declaration's own column (its `export`, if it has one).  A member
indented past the keyword but *not* on the block column — in either direction —
is rejected with **`Unexpected indentation in class body`** (resp. **`… in
instance body`**).  A member's body may wrap onto further-indented lines without
ending the block.  An empty body is legal — the class declares no methods.

Under-indentation is an error rather than an end-of-body because an instance
member `fn f(x) = e` is syntactically identical to a top-level `fn`.  Were a
misaligned member handed back to the top-level parser it would be silently
reinterpreted as an ordinary function, leaving the instance short a method and
the program compiling with a different meaning and no diagnostic.  This is where
the layout form is deliberately stricter than `do`, which ends its block on any
dedent: a `do` block's enclosing context is an expression, so a dedented token
there is a genuine continuation of an outer block, whereas nothing at all may
appear between a body's members.

**Instance method signatures.**  An instance defines only methods its class
declares, and each one's signature is the class's with the class variable
replaced by the instance head: the same number of parameters, and each
parameter and the return type matching.  A call dispatches through the class
signature, so a method that took other types would run on values it does not
expect.  The head's variables keep the head's spelling, because an instance's
`where` reaches its methods by those names: for `instance Same (Pair a b)`, a
method taking `Pair b a` is rejected.  The method's own variables may be renamed,
and a method may be more general than its class (a variable where the class
has `Int`), as long as each method-level `where` below still constrains what the
class's does.  An arrow inside a parameter or the return type is judged by
§7's arrow rule in the direction values cross: a caller's argument flows from
the class's parameter into the method's, so a method may not declare pure a
callback the class passes as `!{IO}`; the method's result flows out to the
class's, so it may not return an `!{IO}` function where the class promises a
pure one.  An effect variable of the class stands for whatever a caller
instantiates, so it is rigid: a method must take and return it at a variable of
its own, not as pure or `!{IO}`.  A method's effect variable is one variable
wherever it appears, and its own row is judged with its parameters and result:
a variable a parameter forces to hold `IO` cannot stand under a class row that
lacks it, and a method that returns its callback under one name returns that
callback's effect.  An unannotated parameter or
return type takes the class's type at the head, and the body is checked against
it.  A class variable takes what the written slots put in its place, aliases
expanded: with the class's `g: a -> b, x: a`, a method writing `g: q -> r` and
leaving `x` bare gets `x: q`.  The renaming is simultaneous, so a method
writing `g: b -> a` gets `x: b`.  A method variable written over the class's
structure (`r` for `List a`) fixes nothing under it, and the rest of that slot
still fixes what it matches.  When written types put two different types in one
class variable's place, that variable is unsettled, and a bare slot that needs
it is an error: annotate it.  One no written slot fixes is renamed apart when
the head or a written type spells it, and otherwise keeps the class's name, so
a restated `where` reaches it.  A method-level `where` that names a class
variable the method writes under one or more other names is an error: with
`g: q -> String` and `z` bare, `z` is `q` too, so write `where ToString q`, not
`where ToString a`.  A method whose written types
do not match the class is reported as written, with `_` for each bare slot.  A
seeded arrow takes the method's effect variable when it writes one, since rule 9
allows one per signature.  The method's own effect (rule 8) and ownership modes
have their own rules.

**The dispatch type.**  A class-method call selects its instance by what the class
variable binds to at the call, wherever the variable sits in the method's
parameters — not by the head of the argument that holds it.  Given `fn total(xs:
List t) -> t`, the call `total([1, 2])` dispatches on `Int`, and `fn mk(f: Int ->
b) -> String` called with `\x -> x + 1` dispatches on `Int` too.  The first
parameter whose binding has a concrete head decides.  When none does, the first
binding is a type variable and the caller's constraint on that variable is
forwarded, so `where Summ a, Summ b` keeps `total(xs: List a)` and `total(ys:
List b)` apart.  A class variable that occurs only in the return type is dispatched
by the expected result type.

**Method-level constraints.**  A class method may end with its own `where`
clause, constraining a type variable the *method* quantifies rather than the
class variable:

```sprout
class Traversable t
  fn traverse_values(g: a -> f b, xs: t a) -> f (t b) where Applicative f
```

`t` selects the instance by dispatch; `f` is chosen per call site and its
dictionary is passed as a hidden argument, exactly as for a constrained `fn`.
The clause is positioned after the return type and any effect annotation.

An implementing method **restates** the constraint, over its own variable names,
as it already restates parameters and return type:

```sprout
instance Traversable Maybe
  fn traverse_values(g: a -> f b, xs: Maybe a) -> f (Maybe b) where Applicative f =
    …
```

On an instance member the clause sits before the `=`, which is what separates it
from the value-binding `where` that may follow the body.

The restatement must name **the same classes in the same order** as the class
declaration, and each must constrain what the class's constraint in that
position does, under the method's renaming; only the variable names are free.
Each constraint is one positional dictionary slot, so naming a different class,
omitting or adding one, listing the same classes in another order, or putting a
slot on another variable (a method that swaps `a` and `b` but keeps `where
ToString a, ToString b`) would dispatch through the wrong slot — each is
rejected, naming the class and the position.  Rationale
and the hidden-argument layout: `docs/method-level-constraints-v0.md`.

**Constraint syntax.**  A `where` clause names the **class first, then the
constrained type**: `where ToString a`, `where Applicative f`, `where Eq a, Ord b`
(*A class takes one type parameter*, below, says what the type may be).  Two
well-formedness rules are enforced at check time, both
preventing a silently-dropped constraint from lowering to an undefined class-method
call that would otherwise only fail at link time:

- A variable-first ordering (`where a ToString`) is rejected — the head token is
  read as the class name, so `a` is diagnosed as "not a class", with a hint
  suggesting the corrected order.  A superclass written so gets the same hint.
- The constrained type variable must **appear in the function's signature**
  (a parameter annotation or the return type).  A constraint on a variable that
  does not — e.g. `where ToString x` where `x` is an *unannotated value
  parameter*, or `where Eq b` where only `a` is annotated — is rejected as
  ambiguous, since no call site could ever determine the type to dispatch on.

**A class takes one type parameter, and a constraint applies its class to one
type.**  An instance is selected by one dispatch type and a dictionary is keyed on
it alone, so Sprout has no multi-parameter classes.  Four rules are checked at the
declaration, before any use:

1. A class declares exactly one type parameter.
2. Every constraint applies its class to exactly one type, wherever it is written: a
   function's `where`, a class method's `where`, an instance method's `where`, an
   instance head, an instance's context, and a constructor's `where` (§5.6).  A
   superclass is held to more: its one type must be the class's own variable, bare.
3. An instance's context names only variables of its head.  A variable a method's
   signature writes that the head does not is the method's own, which a method-level
   `where` constrains.
4. An instance's context is smaller than its head.  For each context constraint
   `C' t'` under the head `C t`, `t'` is smaller than `t`, and no type variable occurs
   more often in `t'` than in `t`.  The size of a type counts a type name or variable
   as 1, an application as the sum of its parts, a tuple as 1 plus its items, an arrow
   or thunk as 1 plus its type parts, and an effect wrapper as its inner type;
   repetitions count (after alias expansion).  So a head with no type variables
   (`instance Foo Unit`) cannot have a context.  Each resolution step then replaces a
   constraint by strictly smaller ones, which guarantees instance resolution
   terminates.  Rationale: `docs/instance-termination-v0.md`.

| declaration | rejected because |
|---|---|
| `class Foo` | it declares no type parameter |
| `class Conv a b` | it declares two |
| `fn f(x: a, y: b) -> Bool where Eq a b` | `Eq` is applied to two types |
| `fn f(x: a) -> Bool where Eq` | `Eq` is applied to none |
| `instance Sh Int Bool`, `instance Sh` | the head applies `Sh` to two types, or none |
| `instance ToString (Box a) where Eq a a` | the context applies `Eq` to two types |
| `class Sh t where Eq u`, `where Eq Int`, `where Eq (List t)` | a superclass is not the class variable, bare |
| `class Sh t where Eq t t` | the superclass applies `Eq` to two types |
| `class Sh t where t Eq` | the superclass names its class second |
| `class Sh t where u Eq` | the superclass names its class second and constrains another variable |
| `instance Foo Bar where Baz k` | `k` is not in the head `Foo Bar` |
| `instance Mk Box where Eq b`, `b` a method's own variable | the context does not reach it |
| `instance Foo (List a) where Foo (List (List a))` | the context is larger than the head |
| `instance Foo (List a) where Foo (List a)` | the context is as large as the head: it resolves to itself |
| `instance Same (Box a) where Eq (Maybe a)` | the context is as large as the head; give the head a second variable |
| `instance Eq (T a b c) where Eq (Pair a a)` | the context names `a` twice, the head once |
| `instance Foo Unit where Bar Int` | the head has no type variables, so it takes no context |

```
class `Conv` declares 2 type parameters; a class takes exactly one
`Eq a b` applies `Eq` to 2 types; a constraint applies its class to exactly one type
the instance head `Sh Int Bool` applies `Sh` to 2 types; an instance head applies its class to exactly one type
the superclass `Eq u` of `Sh` must constrain the class variable `t`
the superclass `t Eq` of `Sh` names its class second; write the class first: `where Eq t`
the superclass `u Eq` of `Sh` names its class second and must constrain the class variable `t`: `where Eq t`
the instance context `Baz k` names `k`, which does not appear in the instance head `Foo Bar`
the instance context `Eq b` names `b`, which the instance head `Mk Box` does not bind; constrain a method's own variable with a method-level `where`
the instance context `Foo (List (List a))` is not smaller than the instance head `Foo (List a)`, so instance resolution might never end; constrain the head's variables instead, as in `where Foo a`
the instance context `Eq (Pair a a)` names `a` twice and the instance head `Eq (T a b c)` names it once, so instance resolution might never end
the instance `Foo Unit` has no type variables, so it cannot have a context
```

**Ambiguous class-method dispatch.**  The two rules above are about a *declared*
`where` clause.  An expression can also be ambiguous with no `where` clause
anywhere, when a class method's dispatch type occurs only in an intermediate
value.  The canonical shape is a producer and a consumer of the same class
composed directly:

```sprout
class Codec a
  fn from_int(n: Int) -> a
  fn to_str(x: a) -> String

# rejected: nothing determines which Codec instance `from_int` should produce
fn main() -> Unit !{IO} = print(to_str(from_int(7)))
```

`a` appears nowhere but between the two calls, so every `Codec` instance
satisfies the constraint and different ones give different answers.  Sprout
rejects this with a located **`ambiguous type variable in `<method>`: nothing
determines which `<Class>` instance to use`**.  Something the call can see must
pin the type down: a declared return type, a typed parameter the value passes
through, a typed top-level `let`, or a `where Codec a` clause so the caller
decides.  Sprout has no expression type ascription and no typed local `let`.

The rule is not scoped to `fn` bodies: a top-level `let` initializer is checked
the same way, so `let s = to_str(from_int(7))` is rejected identically.

A class method **used as a value** is checked too, at the mention: `apply_int(from_int, 1)`
into a parameter nothing constrains, `let f = from_int`, or `fn pick() = from_int` used.
Such a mention is accepted when use fixes its class variable, or when the enclosing
declaration forwards that variable's instance: a `where` constraint (or a superclass of
one), the context of the instance whose method it is in, or the dictionary a `match` arm
unpacks from an existential.  A `where` clause on another variable or another class does
not count.  A method whose own type never mentions the class variable (`fn tag(n: Int) ->
String`) has no use that fixes it: its mention, or a call of it, is accepted only inside a
declaration that forwards exactly one constraint of its class, and is rejected as ambiguous
otherwise.  A mention of a method with its own `where` clause (`fn biggest(xs: f a) -> a
where Ord a`) is rewritten to a lambda that calls it, so its own dictionaries are supplied
as at any call; a zero-parameter one becomes a zero-parameter lambda of type `() -> T`.

The rule is *not* "a class-method call must dispatch on a concrete type" —
forwarding is still fine.  Inside `fn describe(x: b) -> String where Codec b`, a
call `to_str(x)` dispatches on a type variable and is accepted, because the
caller supplies the instance.  What is rejected is a class-method call whose
dispatch type is determined by **neither** a concrete type **nor** any
constraint in scope.  In particular a variable that merely *coexists* with an
unrelated `where` clause does not count: in

```sprout
# also rejected: `to_str(from_int(7))` is closed — it never mentions `b`
fn describe(witness: b) -> String where Codec b = to_str(from_int(7))
```

the `Codec b` witness must not be borrowed to resolve the closed subexpression.
Doing so would make one expression denote different values in different calls,
which is an incoherence rather than a missing diagnostic.

**Dispatch identity under several constraints of the same class.**  When more
than one constraint of the same class is in scope, an **operator** dispatches on
its own operand's type, never on whichever witness the compiler reaches first.
This holds even when the operand's type is tied to the constraint variable only
indirectly — in particular for a lambda parameter, whose type is fixed only once
the lambda is matched against the higher-order function's parameter:

```sprout
fn fold_both(xs: List a, ys: List b, sa: a, sb: b, …) -> String
  where Semigroup a, Semigroup b =
  showa(list_fold(\ (acc, x) -> acc ++ x, sa, xs))   # uses Semigroup a
  ++ "|"
  ++ showb(list_fold(\ (acc, y) -> acc ++ y, sb, ys))  # uses Semigroup b
```

The two `++` operators denote different `append` implementations, chosen by
their own operands.  Declaration order of the `where` constraints has no effect.

The same holds for a class-method call whose dispatching argument the compiler
can identify from the method's declared parameter types, including a variable
nested inside a parameter's type (`xs: List a`).  It is **not yet guaranteed**
when no argument of the call binds the constraint variable.  With several
constraints of one class in scope, such a call may still select the wrong one;
this is a known gap tracked in `BACKLOG.md`, not intended behaviour.

**Constrained functions as values.**  A `where`-constrained function may be
passed to another function without being applied, and its type there is the one
its signature declares — the dictionaries it receives are not part of it:

```sprout
fn label(x: a) -> String where ToString a = to_string(x)
fn apply(f: Int -> String, n: Int) -> String = f(n)

apply(label, 3)     # `label` has type `Int -> String` here
```

The dictionary must be determined by something the compiler can read: a
receiving parameter whose declared type fixes it, as above; a `where` clause on
the enclosing function, which supplies one to forward; a type annotation on the
binding; the declared return type of the function the mention is returned from;
or, when none of those applies, how the value is eventually **used** — the
choice is made after unification, not at the mention, so a slot that fixes
nothing does not prevent it.  The mention may appear anywhere a value may —
including bound with `let`:

```sprout
fn describe(x: b) -> String where ToString b =
  let f = label                    # forwards `describe`'s own dictionary
  in f(x)

let labeller: Int -> String = label   # the annotation fixes `ToString Int`
```

A top-level `let` is **checked against its annotation**: the declared type is
known before the right-hand side is inferred, which is what lets it determine
the instance.  Without an annotation there is nothing to determine it, and
because a top-level binding is a single value — one slot holding one closure,
where a `fn` would take its dictionary as a parameter — the choice cannot be
deferred to each use.  Such a binding is rejected:

```sprout
let labeller = label
# ambiguous typeclass binding: `labeller` needs a ToString instance, but its
# type a -> String leaves that choice open ...
```

The rule is about **generalization**, not about the receiving slot.  A slot that
fixes nothing — a record field, a list or tuple element, or a constructor
payload such as `Just(label)` — is not itself a problem, because the eventual
use still determines the instance.  What cannot work is a declaration that
*generalizes* the variable the dictionary is for: each caller may then need a
different instance, and the declaration has only the one choice to give them
all.  That is what the top-level `let` above runs into, and it is why the same
mention inside a `fn` is fine — a `fn` takes its dictionary per call.

The rule is not confined to *mentions*.  **Applying** a constrained function
inside a function that generalizes the constrained variable is rejected on the
same grounds: with no `where` clause there is no dictionary parameter to forward,
so the instance would be chosen once at definition and every caller would receive
that choice.  Adding the clause is what makes it legal.  The diagnostic names the
type the instance is missing for, which need not be a bare variable: a constraint
on a partially applied constructor is reported and suggested as one, since `where
Applicative e` over an error type `e` would not compile.  A tuple or a fully applied
type, such as `(a, b)` or `List a`, is built from its variables' instances, so the
advice names a variable: `where ToString a`.  When the variable appears
in no parameter, a `where` clause has nothing to *attach* to until the signature
names the variable somewhere, so the diagnostic asks for a declared return type
carrying the constraint, or a concrete annotation:

```sprout
fn relabel(x: a) = label(x)
# `relabel` needs a ToString instance for type variable `a`, but declares no
# `where` constraint for it ... add `where ToString a` to its signature

fn relabel(x: a) where ToString a = label(x)   # accepted: the dictionary forwards

fn try_map(f: a -> Result e b, xs: List a) -> Result e (List b) = traverse(f, xs)
# `try_map` needs an Applicative instance for `Result e`, but declares no `where`
# constraint for it ... add `where Applicative (Result e)` to its signature

fn try_map(f: a -> Result e b, xs: List a) -> Result e (List b)
    where Applicative (Result e) = traverse(f, xs)   # accepted: names the constructor

fn pick() = label
# `pick` needs a ToString instance for a type variable it generalizes, and that
# variable appears in no parameter ... declare a return type naming the variable
# and constrain it with a `where` clause, or annotate with the concrete type

fn pick() -> a -> String where ToString a = label   # accepted
fn pick() -> Int -> String = label                  # accepted, fixed at Int
```

The first accepted form is dispatched **per call**: the constraint variable is
determined by how the result is used, so `pick()(5)` and `pick()(true)` select
different instances from one declaration.  This is resolved after the call's type
is known rather than while its arguments are being inferred, since there are no
arguments to read it from.

The variable must be one the declaration **generalizes**.  A free variable it does
not is unaffected: `list_map(label, [])` inside a monomorphic function leaves an
element type undetermined, but the enclosing signature is not polymorphic and the
dictionary is never invoked, so the dead dictionary stays inert rather than
becoming an error.  A bare class method is not such a case: its mention is the
instance's implementation, so there is nothing to leave inert and an unfixed
instance is an error (*Ambiguous class-method dispatch*, above).  Coverage is
judged per variable, so a variable a `where` clause constrains is exempt here
even when the body needs a *different* class of it; that case is rejected by
dispatch verification instead.

An unannotated parameter has no variable to constrain yet, so the diagnostic names the
parameter and asks for an annotation, which creates the variable:

```sprout
fn show(x) = print(x)
# `show` needs a ToString instance for the type of parameter `x`, which has no
# annotation ... annotate it with a type variable (`x: a`) and add `where ToString a`

fn show(x: a) where ToString a = print(x)   # accepted
```

The suggested variable is never one the signature already writes, so `x: a` beside `y: a`
is not offered.  A variable inside an unannotated parameter's inferred type cannot be named
by annotating the parameter; the diagnostic asks for the type to be written out and gives the
constraint as an example, keeping the names the signature already gives its variables and
stating the obligation whole: a constructor short of its arguments as such
(`where Applicative (Result e)`, not `where Applicative e`), a compound type as
`where ToString (List (a, a))`.  A parameter that is itself the variable named by the return
type is annotated with that name (`fn f(x) -> a` asks for `x: a`).

**An instance method is held to the same rule, with two remedies.**  A method
that generalizes a type variable of its own and needs a dictionary for it is
rejected, exactly as the equivalent `fn` would be.  The remedies: constrain the
variable in the **instance head**, or give the method its own method-level
`where` clause (§8.5 *Method-level constraints*).  The `where` clause must also
appear on the class declaration — an instance method restates a class-level
constraint, it does not introduce one:

```sprout
class Renderer f
  fn render(r: f, x: a) -> String

instance Renderer Box
  fn render(r: Box, x: a) -> String = label(x)
# `render` needs a ToString instance for type variable `a`, which this method
# generalizes and nothing supplies; add `where ToString a` to the method (the
# class declaration must declare it too), constrain the variable in the
# instance head, or give the method a concrete type

instance Renderer (Pair a) where ToString a          # accepted: forwarded
  fn render(r: Pair a, x: b) -> String = label(r.l)
```

A class method whose *own* signature needs a constraint separate from the class
variable is expressible with a method-level `where` clause — see §8.5
*Method-level constraints*.

**An instance's context is needed too.**  A class method on a type that wraps a
type variable needs the instance for the wrapper *and* whatever that instance's
context needs at the variable.  `y == Just(x)` with `y: Maybe a` uses
`instance Eq (Maybe a) where Eq a`, so it needs `Eq a`, and the enclosing
declaration must supply it: a `where` clause naming it (or a class that has it as
a superclass, such as `Ord a`), the instance head, or a method-level `where`.  A
constraint of a different class on the same variable does not supply it.
Without one, the call is rejected where it is written:

```sprout
fn same(y: Maybe a, x: a) -> Bool = y == Just(x)
# the `Eq` instance for `Maybe a` needs `Eq a`, which nothing in scope supplies
# — add `where Eq a`

fn same(y: Maybe a, x: a) -> Bool where Eq a = y == Just(x)   # accepted
```

This holds however the variable reaches the call — through a lambda parameter
applied later, through a function whose own constraint is compound (`where
Eq (Maybe t)`), or through a method used as a value (`let e = eq`) — and even
when the inner comparison can never run, as in `m == Nothing`: the instance is
chosen when the program is checked, not when the comparison runs.  A callee
constraint nested past one constructor or over a tuple (`where ToString (Box (List
b))`, `where ToString (b, Int)`) is built the same way.

A forwarded compound constraint arrives whole: `where Eq (Maybe a)` supplies
`Eq (Maybe a)`, context included — and only that.  It does not supply
`Eq (Maybe b)`, `Eq (Maybe Int)`, or `Eq (Maybe t)` for an existential `t`
unpacked in the body; those take the instance and need their own context.  A
type alias in the `where` is compared expanded, so `where Eq (List (Opt a))` with
`type alias Opt a = Maybe a` supplies `Eq (List (Maybe a))`.  A superclass may
bring a second constraint of one class at the same head (`where Ord (Maybe a), Eq
(Maybe b)`): each has its own dictionary. Two such constraints written directly are
rejected ("Two constraints of one class", below).

In an instance method the context comes from the instance head, under the head's
own variable names, and reaches only the variables the head binds; a variable of
the method's own needs a method-level `where`.  A method that writes `Box2 t u` for the
head's `Box2 a b` has variables of its own, so `where Eq (Maybe a)` on the head does
not reach `Maybe t`.  An unannotated parameter — or a
type variable inside one's inferred type — has no variable to constrain until it
is annotated, and a context at an applied variable (`Eq (f a)`) cannot be supplied
by a `where` clause today; each is rejected, and the message says what to do
instead.  As above, a variable the declaration does not generalize is unaffected.

### `ToString` instances

`to_string` is defined for the following types:

| Type | Result |
|---|---|
| `Int` | decimal string, e.g. `"42"` |
| `Double` | decimal string at the **shortest precision that reads back bit-identically** — the first of `%.15g` / `%.16g` / `%.17g` whose text parses back to the same `Double`. 17 significant digits always suffice for an IEEE-754 double, so the rendering is never lossy; starting at 15 keeps tidy values tidy. A `.0` is appended when the value is integral so it never reads as an `Int`. E.g. `"3.14"`, `"1.0"`, `"0.1"`, and `to_string(0.1 + 0.2) == "0.30000000000000004"` |
| `Bool` | `"true"` or `"false"` |
| `String` | identity |
| `(a, b)` | `"(s_a, s_b)"` where `s_x = to_string(x)` — requires `ToString a`, `ToString b` |
| `(a, b, c)` | `"(s_a, s_b, s_c)"` — requires `ToString a`, `ToString b`, `ToString c` |
| `(a, b, c, d)` | `"(s_a, …, s_d)"` — requires `ToString` on all four element types |
| `(a, b, c, d, e)` | `"(s_a, …, s_e)"` — requires `ToString` on all five element types |
| `List a` | `"[s_0, s_1, …]"` — requires `ToString a` |
| `Maybe a` | `"Nothing"` or `"Just(s)"` — requires `ToString a` |
| `Char` | the character as a one-character `String` |
| `Result e a` | `"Ok(s)"` or `"Err(s)"` — requires `ToString e`, `ToString a` |
| `Vec a` | `"[s_0, s_1, …]"` — requires `ToString a` |
| `Dict k v` | `"{k_0: s_0, k_1: s_1, …}"` — requires `ToString k`, `ToString v` |
| `Set a` | `"{e_0, e_1, …}"` — requires `ToString a` |
| `IntRange` | `"IntRange(start, end, step)"` |

Tuple instances format nested tuples recursively.  A 6-tuple or larger has no
`ToString` instance in the current prelude; adding one requires an explicit
instance declaration.  `Unit` has none either.

`print : a -> Unit !{IO} where linear a, ToString a` is an ordinary prelude function: it
writes `to_string(x)` and a newline.  A user type prints only through a `ToString` instance,
written or `deriving (ToString)` (§8.6).  A function value, `Unit`, and a 6-tuple or larger
have no instance, so printing one is a compile error.  The missing-instance error for a
program-declared type with no function-typed field names the fix.  In a headerless file it
reads `No instance of ToString for Answers in function main`, with the hint
``add `deriving (ToString)` to `Answers` ``; under `module main` the type is qualified
(`main.Answers`) and the function still reads `main`.

**A constructor renders under its source-form name, never a module-qualified
one.**  A ctor declared in `module main` renders `Apple(3)`, not `main.Apple(3)`,
and this holds for every module — a named one, a headerless entry file (§3.1), and
the prelude alike.  The one surface that renders a constructor is the `ToString`
instance, written or derived (§8.6); `print` writes its text.  Nesting is uniform, so an
inner value renders bare too: `Crate(Apple(1))`.

The consequence to be aware of is that two modules' same-named constructors
render identically.  That is deliberate — the qualified name exists to
disambiguate *symbols*, and a value's rendering is not one.  **Diagnostics are the
opposite case and keep the qualification**, because there the module prefix
answers a question the reader has: a type error says `Return type mismatch in
demo.f: Type mismatch: demo.Fruit vs Int`.

**Function types have no instances.**  No class instance is provided — or
representable — for a function type `a -> b`: instance heads dispatch on a type
*constructor*, and there is no `instance C (a -> b)` form.  Requiring `C` on a
function value is therefore unsatisfiable and is rejected at the call site with
`No instance of C for a function type`.  This covers both a direct class-method
call on a function (`to_string(f)`) and a constrained regular function whose
argument forces a function-typed head — e.g. `describe(describe)` where
`describe : a -> String where ToString a` demands `ToString (b -> String)`.  A
bare method mention whose class type is a function type is covered too, at
the mention.  A
function passed beside the value dispatched on — the callback in `app(x, \n -> n * 2)`
— demands nothing of the class and is not rejected.  The
rejection is a type error, consistent with the constraint well-formedness rules
above: it prevents the obligation from being silently dropped (a codegen
under-application) or resolved to a wrong default dictionary (a silent
miscompile that reads a closure through an unrelated instance).

**An instance head must be a type constructor applied to distinct type
variables.**  The head of an `instance` declaration — the type immediately after
the class name — must be headed by a type *constructor* (`Int`, `List a`,
`Result e a`, a tuple), and each argument of that constructor must be a type
variable, with no variable repeated.  These are all rejected at the instance
declaration:

| head | rejected because |
|---|---|
| `instance C a` | a bare type variable |
| `instance C (a b)` | an applied variable head |
| `instance C (a !{IO})` | an effect annotation is dropped, leaving a variable head |
| `instance C (a -> b)` | a function type has no constructor head |
| `instance C (List Int)` | a concrete type argument |
| `instance C (Pair a a)` | the same variable used twice |
| `instance C (List (Maybe a))` | a nested type argument |

```
Instance head for C must be a concrete type, not the type variable `a`
Instance head for C must be a concrete type, not a function type
Instance head for C must be a type constructor applied to distinct type variables, but `Int` is a concrete type
Instance head for C must be a type constructor applied to distinct type variables, but `a` appears more than once
Instance head for C must be a type constructor applied to distinct type variables, but one argument is not a type variable
```

A tuple head (`instance C (a, b)`) is *accepted*: tuples have a constructor head
(`Tuple2`) applied to distinct variables — the prelude's `Eq`/`ToString` tuple
instances rely on this.  `instance C (a, a)` is not.

Both halves of the rule exist for one reason: **Sprout selects an instance by the
head constructor of the dispatch type alone, discarding its arguments.**  A
variable head names no dispatchable type, so it registers an instance no call site
can select — before this rule, `instance C a` was accepted and every use failed
with `No instance of C for T`, blaming the caller for a defect in the instance.  A
concrete argument is the mirror image, and worse: `instance Describe (List Int)`
registers `Describe`-at-`List`, which equally answers for `List String`, so a
`List String` reaches the `List Int` body and its `Int` arithmetic runs on `String`
payloads — accepted by the checker with no diagnostic at any phase.  Restricting
the head to what the key can represent is what makes selection-by-head-constructor
sound.

To write an instance at one specific argument type, give that instantiation a type
of its own, so it has a head constructor of its own:

```
type IntVec =
  | MkIntVec (Vec Int)

instance Summable IntVec
  …
```

### 8.5.1 Kinds

**A class variable and every type it is applied to have a kind, and every constraint
and instance head must respect it.**  A kind is `Type` (a type that has values) or
`k1 -> k2` (a type constructor that takes a type of kind `k1` and yields one of kind
`k2`); `Maybe` is `Type -> Type`, `Result` is `Type -> Type -> Type`.  Kinds are
inferred, never written, and there are no kind variables in programs.  A class
variable used bare (`fn describe(x: t)`) has kind `Type`, so its instance heads must be
saturated; used applied (`fn label(xs: t Int)`) it has kind `Type -> Type`, so its heads
must leave one argument off.  With one class parameter (*A class takes one type
parameter*, above), the kind of that variable is the kind of the class.

Kinds are inferred over dependency groups of `type`, `record`, `wrap`, `type alias` and
`class` declarations (Haskell 2010 §4.6).  Each type parameter, alias parameter and class
variable starts as an unknown kind.  Every constructor field, `wrap` body and method
signature has kind `Type`; an existential constraint `C t`, a method-level `where C' u`
and a superclass `S t` each require the variable's kind to equal the class's.  The
constraints of one group are unified together, and only then is each kind still unknown
defaulted to `Type`; a later group reads the defaulted kind and cannot change it.  Two
consequences:

- A phantom parameter is `Type`.  After `wrap Tagged u = Int`, `Tagged Maybe` is a kind
  error, because `Tagged` takes a type.
- A class whose variable no method mentions has kind `Type`, so only saturated heads
  are instances of it.

An alias has a kind of its own: its parameters' kinds, then its body's, which need not be
`Type`, so `type alias E = Result String` has kind `Type -> Type` and `type alias AtInt f
= f Int` has kind `(Type -> Type) -> Type`.  An alias parameter its body never mentions is
a phantom: after `type alias Const a = Int`, `Const Maybe` is a kind error.  A written type
is kinded before alias expansion, so a use of an alias is checked against the alias's kind
and a message names the alias as written.  An alias that declares parameters must be given
all of them wherever it is written: in a signature, a `let` annotation, a lambda parameter
annotation and a `where` constraint (a zero-parameter alias is exempt, and may be applied
further).  An alias in a `where` constraint or an instance head is expanded before the kind
check, so a message there names the expansion.

Each `fn`, `extern fn`, `instance` and top-level `let` is then checked alone: its type
variables get fresh kinds from its signature, and each constraint `C t`, including one whose
`t` is a variable, requires kind(`t`) = kind(`C`).  The constraints checked are those of a
`fn`, a class method, an instance method, an instance context, a superclass, an existential
(`exists … where`, `any C`) and a derived instance; an instance head `C H` requires
kind(`H`) = kind(`C`).  The signature is read first, and a clash among its parameters and
return type is reported as the signature's own; then the `where`, which may fix the kind of
a variable the signature leaves open, is checked.  The built-in
kinds are `Type` for `Int`, `Double`, `Bool`, `String`, `Char`, `Unit`, `Bytes` and
`Builder`, `Type -> Type` for `Vector` and `Ref`, and `Type` for the function,
thunk and tuple types and their arguments.

A `deriving` clause forwards the derived class over each type parameter a field stores
(§5.8), so a stored parameter of kind other than `Type` cannot be derived over (`type Wrap f a deriving
(Eq) = Wrap(f a)` would need `Eq f`); the declaration is rejected at the type.

Every type the program writes is judged.  A constructor field, a record field, a `wrap`
body, a class method signature, each parameter and the return type of a `fn`, `extern fn`
or instance method, a top-level `let` annotation and a lambda parameter annotation must
have kind `Type`, and a variable used at two kinds in one of them is an error, whatever
order the parameters come in.  An alias body must be well-kinded and need not have kind
`Type`.  Rationale and the compatibility census: `docs/kind-inference-v0.md`.

| declaration | rejected because |
|---|---|
| `class Boxed t` with `fn label(xs: t Int)`, then `instance Boxed (Tagged k v)` | the head has kind `Type`, the class wants `Type -> Type` |
| `class Plain t` with `fn describe(x: t)`, then `instance Plain (Tagged k)` | the head has kind `Type -> Type`, the class wants `Type` |
| `fn f(…) where Pretty Tagged`, `Pretty`'s variable used bare | `Tagged` has kind `Type -> Type -> Type` |
| `fn g(x: f a) -> Int where Foo f`, `Foo`'s variable used bare | `f` has kind `Type -> Type` |
| `class Tagless t` with no method mentioning `t`, then `instance Tagless Box` | `Tagless` has kind `Type` |
| `class Mixed t` with `fn one(x: t)` and `fn two(x: t Int)` | its own methods disagree |
| `class Wrapper t where Functor t` with `fn unwrap(x: t)` | it disagrees with its superclass |
| `wrap Tagged u = Int`, then `Foo (Tagged Maybe)` | `Tagged` takes a type, `Maybe` is a type constructor |
| `type T = T(Maybe)` | a field must have kind `Type`; `Maybe` takes a type |
| `fn g(…) where ToString (Box, Int)` | a tuple part must have kind `Type`; `Box` takes a type |
| `type Wrap f a deriving (Eq) = Wrap(f a)` | a derived instance constrains only parameters of kind `Type` |
| `fn f(x: Int Bool)` | `Int` takes no argument |
| `fn f(x: t Int, y: t) where Functor t` | `t` is used at two kinds |
| `type alias Const a = Int`, then `fn f(x: Const Maybe)` | `Const` takes a type, `Maybe` is a type constructor |
| `type alias Bad = Int Bool` | an alias body must be well-kinded |
| `type alias Pair a b = (a, b)`, then `let p: Pair Int = …` | an alias must be given all its arguments |

```
class `Boxed` takes a type of kind `Type -> Type` (a type constructor that takes one type), but the instance head `Tagged k v` has kind `Type`
class `Foo` takes a type of kind `Type`, but in the constraint `Foo f` the variable `f` has kind `Type -> Type` (a type constructor that takes one type)
class `Pretty` takes a type of kind `Type`, but in the constraint `Pretty Tagged` the type `Tagged` has kind `Type -> Type -> Type` (a type constructor that takes two types)
class `Mixed` uses its variable at kind `Type` in one place and `Type -> Type` (a type constructor that takes one type) in another; one class variable cannot be both
class `Wrapper` uses its variable at kind `Type`, but its superclass `Functor` takes `Type -> Type`
in the constraint `Foo (Tagged Maybe)` the type `Maybe` has kind `Type -> Type` (a type constructor that takes one type), but `Tagged` takes a type of kind `Type`
in constructor `T` the type `Maybe` has kind `Type -> Type` (a type constructor that takes one type), but it is used where a type of kind `Type` is needed
in the signature of `g` the type `f` is applied to `f`, so its kind would have to contain itself
cannot derive `Eq` for `Wrap`: its parameter `f` has kind `Type -> Type` (a type constructor that takes one type), and a derived instance can constrain only parameters of kind `Type`
in the signature of `f` the type `Int` has kind `Type` and takes no argument, but it is applied to `Bool`
in the signature of `f` the type `Maybe` has kind `Type -> Type` (a type constructor that takes one type), but `Const` takes a type of kind `Type`
in the alias `Bad` the type `Int` has kind `Type` and takes no argument, but it is applied to `Bool`
in the alias `A` the type `Box T` has kind `Type`, but the alias is used at kind `Type -> Type` (a type constructor that takes one type)
type alias `Pair` takes 2 type arguments, given 1
```

A constraint in a class method's `where` is reported with the prefix ``in method `m` of
class `C`:``, and one in an instance method's with ``in method `m`:``.  A clash in a
class method's signature is reported as ``in the signature of method `m` of class `C` …``,
in a `fn` or `extern fn` signature as ``in the signature of `f` …``, in an instance
method's as ``in the signature of method `m` …``, one in a record field as ``in the field
`f` of `R` …``, one in a `wrap` body as ``in the body of `W` …``, one in an alias body as
``in the alias `A` …``, one in a `let` annotation as ``in the annotation of `x` …`` and one
in a lambda parameter annotation as ``in a lambda parameter annotation …``.  The error is at the
declaration, since type expressions carry no position.

Type application is curried, so a head whose kind differs from the class's would leave
a different number of arguments than the dispatch type and their spines would misalign
*silently*: `instance Boxed (Tri a b c) where ToString b` bound `b` to the wrong
argument and printed a raw pointer.  Equal kinds leave equal numbers unapplied, which is
what dispatch relies on.  Rationale, prior art and the compatibility census:
`docs/kind-inference-v0.md`.

### Instance rules

**An instance defines every method its class declares.**  Classes have no default
method bodies, so an instance that leaves one out is rejected at the instance:

```
instance Two Box does not define method `two`, declared by class Two. Classes have no default method bodies, so an instance defines every method (spec-v0.md §8.5).
```

**A class method is a value of its class's module.**  It is qualified as a function
is, exported exactly when its class is, and reached through imports like any value
(§3): a method of a module the file does not import is unknown.  One module may not
declare a method name twice, nor a method and a top-level value of one name; the
second declaration is rejected:

```
`blank` is declared by class main.Blank and by class main.Sizer in this module
```

An instance names its methods through its class, so it need not import them.
Rationale: `docs/qualified-class-methods-v0.md`.

**Two instances may not share a head constructor.**  Instance selection keys on
the head constructor, so `instance C (List a)` and `instance C (List b)` both name
`C`-at-`List` and the second would silently shadow the first.  Sprout has no
overlapping-instance resolution and no instance-specificity ordering, so this is
always an error:

```
Overlapping instances for C
```

Together these rules are the Haskell 2010 Report §4.3.2 restriction that an
instance head be "a type constructor `T` applied to simple type variables … [which]
must all be distinct".  Because a legal head is a constructor applied to distinct
variables, two instances sharing a head constructor are alpha-equivalent, so the
overlap rule above is the Report's own prohibition on duplicate instances rather
than an extra Sprout restriction.

**An instance head is its type-alias expansion.**  A `type alias` is transparent
(§5.6.2), so `instance C Name` where `type alias Name = String` *is* the instance
`instance C String`: it dispatches at `String`, and declaring both is an overlap.
The head is expanded before selection, kind checking and the overlap check all
read it, so a local alias of a foreign type is not a distinct head.  `wrap` is
**not** an alias — it declares a distinct nominal type, and `instance C Tag` on
`wrap Tag = String` stays separate from `instance C String`.  An alias applied to
fewer arguments than it declares is left unexpanded and is rejected where it is written:
after `type alias Half a = Tagged a`, `instance Boxed Half` fails with ``type alias `Half`
takes 1 type argument, given 0``.
Rationale: `docs/alias-instance-heads-v0.md`.

Admitting concrete type arguments (`instance C (List Int)`) is GHC's
`FlexibleInstances` extension, which pairs the relaxation with *full-head
matching* — selecting an instance by unifying the whole head rather than its
constructor.  The two arrive together by necessity; Sprout has the
head-constructor key only, and so takes the Haskell 2010 position.  Lifting the
restriction requires widening the key first (see `BACKLOG.md`).

**A constructor-headed constraint dispatches on the parameter it names.**  Given

```
fn second_only(x: Tagged k Int, y: Tagged j Int) -> String where Boxed (Tagged j) =
  label(y)
```

the hidden dictionary is `Boxed` at `Tagged <whatever j is>`, chosen because the
constraint writes `j` — not because some parameter happens to be headed by `Tagged`.
Where the two readings differ, only this one is correct: the other supplies a witness
for a type the constraint does not mention, and the method then interprets one type's
value through another's dictionary.  An argument the constraint fixes names its
parameter just as a variable does: `where Sh (Box String)` dispatches on the `Box
String` parameter even where a `Box Bool` one precedes it.  When a constraint's
arguments are not all fixed at a call site, the caller's own identical constraint is
forwarded; failing that, the dictionary is built from the instance for the head, using the
caller's dictionaries for its context.  A context constraint on one of the caller's type
variables that the caller does not declare is a compile-time error, even when the instance
never reads that dictionary: the check goes by the declared context.

**Two constraints of one class must not differ only in their arguments.**  A `where`
clause may not carry both `Boxed (Tagged k)` and `Boxed (Tagged j)`: each gets its own
hidden dictionary, but a method used as a value in the body cannot yet tell the two
apart, so it could take either one.  This is rejected at the declaration.  Two constraints with
the same subject are not affected, and neither are two over different head
constructors or different classes.  Lifting the restriction is tracked in `BACKLOG.md`.

### `Applicative` class and `mapN` helpers

```
class Applicative f where Functor f
  fn pure(x: a) -> f a where linear a
  fn map2(g: a -> b -> c, xs: f a, ys: f b) -> f c
```

`Applicative` lifts an n-ary function over values in a context `f`.  Its primitive
is `map2` (apply a two-argument function to two wrapped values), **not** the
classic `ap`/`<*>` (`f (a -> b) -> f a -> f b`).  `ap` feeds one wrapped argument
at a time, which requires curried partial application; Sprout is n-ary with
explicit `_`-placeholder partials (§5.3), so the `map2` presentation is the
idiomatic one.  `map2` composes with fully-saturated calls only.

`pure` lifts a plain value.  Its class variable `f` appears only in the return
type, so — exactly like `Enum.from_ordinal` (§8.6) — instance selection requires
the target type to be determinable at the call site (an annotation, a typed
return, or unifying context).  A fully polymorphic `pure(x)` cannot be dispatched.

| Type | `pure` | `map2` semantics |
|---|---|---|
| `Maybe` | `Just(x)` | fail-fast — any `Nothing` collapses the result |
| `Result e` | `Ok(x)` | fail-fast — the first `Err` short-circuits (left-biased) |
| `List` | `[x]` (singleton) | cartesian product — for each `x` in `xs`, combine with every `y` in `ys` (the list-monad-consistent instance) |

Error-*accumulating* semantics (collect all failures rather than short-circuit)
need a distinct `Validation` type, since a type admits only one `Applicative`
instance; it is deferred (tracked in `BACKLOG.md`).  Pairwise combination is
`zip_with` (*`Zip` class, `zip_with` and `zip`* below); a pairwise `Applicative`
for `List` would likewise be a separate `ZipList` newtype, deferred.

`map3`, `map4`, and `map5` are free functions (`where Applicative f`) that lift 3-,
4-, and 5-argument functions:

```
map3(add3, Just(1), Just(2), Just(3))            # Just(6)
map4(mk4, Ok(1), Err("x"), Ok(3), Ok(4))         # Err("x")
```

They derive from `map2` by threading arguments through the context as tuples and
destructuring them in a final combiner (no currying is used or required).

### `Monad` class and generic `and_then`

```
class Monad m where Applicative m
  fn flat_map(f: a -> m b, xs: m a) -> m b

and_then(f: a -> m b, xs: m a) -> m b where Monad m   # = flat_map(f, xs)
```

`Monad` completes the `Functor → Applicative → Monad` tower.  Its sole method
`flat_map` is monadic bind: thread the payload of `xs : m a` into a continuation
`f : a -> m b`, short-circuiting on the empty/error case.  `pure` is inherited
from the `Applicative` superclass, so `Monad` adds only bind.  Dispatch keys on
`xs` (an ordinary argument), so — unlike `pure` — a `flat_map`/`and_then` call
needs no return-type annotation.

The exported combinator is the free function **`and_then`**, delegating to
`flat_map`; the method-vs-free-fn split mirrors `Functor.fmap`/`map` and
`Foldable.fold_values`/`fold`, keeping the class-method name out of the global
namespace.

| Type | `flat_map` semantics |
|---|---|
| `Maybe` | `Nothing` short-circuits; `Just x` feeds `x` onward |
| `Result e` | left-biased — the first `Err` short-circuits; `Ok x` feeds `x` onward |
| `List` | flatten-map — `f` is applied to every element and the results concatenated (consistent with the cartesian-product `Applicative`) |

The three Monad laws (left identity `and_then(f, pure(x)) == f(x)`, right identity
`and_then(pure, m) == m`, associativity) hold for all three instances and are
checked in `tests/stdlib/test_typeclass_laws.spr`.

`do`/`<-` already performs the same bind for `Maybe`/`Result` structurally in the
desugarer; the `Monad` class does not currently wire into `do`. Propagation through
a user-extensible class is `try` (§5.9.1); a monad-generic `do` is not part of it.

An `Alternative` class (a generic `<|>`/`or_else`) is **not** provided: the only
lawful `List` instance duplicates `Semigroup (List a)`'s `++`, so with `List`
excluded the class would have a single `Maybe` instance — ceremony with no
dispatch payoff.  The `Maybe` fallback is therefore a free function.

### `Eq` and `Ord` on `Double`

`Double` has `Eq` and `Ord` instances, and **they do not agree with the
comparison operators at NaN**.  This is deliberate and normative.

The two orderings are reached by different syntax and never by each other:

- The **operators** `==` `!=` `<` `<=` `>` `>=` on `Double` are the IEEE 754
  ordered comparisons.  NaN is unordered: `nan == nan`, `nan < x`, `nan > x` and
  `nan != nan` are all `false`.  They are lowered directly by the typechecker and
  do **not** dispatch through `Eq` or `Ord`.
- The **class methods** `eq` and `compare` define a **total** order, which is
  what `deriving`, `member`, `minimum`, `maximum`, `min_by`, `max_by`,
  `sort` (`stdlib.sort`), and `Dict` and `Set` keys use.

The class agrees with the operator on every pair the operator orders, and fills
in only the case IEEE leaves open:

| pair | `==` / `<` | `eq` / `compare` |
|---|---|---|
| `1.0`, `2.0` | `1.0 < 2.0` is `true` | `compare` is `-1` |
| `-0.0`, `0.0` | `==` is `true` | `eq` is `true`, `compare` is `0` |
| `nan`, `nan` | `==` is `false` | `eq` is `true`, `compare` is `0` |
| `nan`, any number or `inf` | all comparisons `false` | `compare` is `1` |

So NaN equals itself and sorts **above** every number, `inf` included; `sort`
places NaN last, and `minimum` over a list containing NaN returns a real number
while `maximum` returns NaN.

A total `compare` is required rather than chosen: `compare` returns `Int`, so
there is no value denoting "unordered".  The same split exists in Java
(`==` vs `Double.compareTo`) and Julia (`<` vs `isless`).  Rationale and the
prior-art survey: `docs/eq-ord-double-v0.md`.

### `Foldable`-derived extreme selection

```
min_by(f: local a -> k, xs: c a) -> Maybe a   where Foldable c, Ord k
max_by(f: local a -> k, xs: c a) -> Maybe a   where Foldable c, Ord k
minimum(xs: c a)                 -> Maybe a   where Foldable c, Ord a
maximum(xs: c a)                 -> Maybe a   where Foldable c, Ord a
```

`min_by`/`max_by` select the element whose **derived key** is least/greatest —
argmin and argmax.  They return the *element*, never the key.  `minimum` and
`maximum` are the identity-key cases, standing to `min_by`/`max_by` as
`sort` stands to `sort_by`.

`_by` takes a **key function**, not a comparator, matching `sort_by` and
`vec_sum_by`.  Sprout ships no comparator-taking form of any of the four.

All four are **total**: an empty structure yields `Nothing`, never a panic
(§8.2).  This is a deliberate divergence from Haskell's partial
`minimum`/`maximum` and follows PureScript, Rust and Elm.

**Tie-breaking is specified, not incidental.**  `min_by` keeps the **first**
element attaining the least key; `max_by` keeps the **last** attaining the
greatest.  Because `sort_by` is a stable sort, this makes the two exactly
the ends of the sorted order — for non-empty `xs`:

```
min_by(f, xs) == vec_get(0, sort_by(f, foldable_to_vec(xs)))
max_by(f, xs) == vec_get(n - 1, sort_by(f, foldable_to_vec(xs)))
```

Both identities are checked in `tests/stdlib/test_min_max.spr`.  The rule
matches Haskell's documented leftmost/rightmost choice and Rust's
`min`/`max_by_key`.

The two-argument forms follow the same rule:

```
min(x: a, y: a) -> a   where Ord a
max(x: a, y: a) -> a   where Ord a
```

On a tie `min` returns `x` and `max` returns `y`, so `(min(x, y), max(x, y))`
never holds one input twice, as in Haskell and Rust.  `stdlib.math.int`'s
`min`/`max` stay `Int`-only; a selective `import stdlib.math.int (max)` shadows
the prelude's within that file.  The generic forms call `compare` through the
`Ord` dictionary, so a hot `Int` loop is faster with `stdlib.math.int`'s
(`bench/results-2026-10-28-min-max.md`).

The key function is applied exactly once per element; the fold carries the
incumbent's key alongside it.  It is necessarily **pure** — `Foldable`'s
`fold_values` has no effect row, so an effectful key is a type error.

> **`Ord` and the comparison operators are different orderings, and these
> functions use `Ord`.**  `<` `<=` `>` `>=` accept `Int`, `Char` and `Double`
> only; the `Ord` class covers `Int`, `Char`, `Bool`, `String`, `Double`, 2–5-tuples,
> `Maybe`, `List`, `Result` and `Vec`.  For `Char`, `compare` returns `-1`, `0` or `1`
> in Unicode codepoint order, consistent with `Eq` and the comparison operators.
> **On `Double` the two orderings differ at NaN** — see *`Eq` and `Ord` on
> `Double`* above.

### `Traversable` class, `traverse` and `sequence`

```
class Traversable t
  fn traverse_values(g: a -> f b, xs: t a) -> f (t b) where Applicative f

traverse(g: a -> f b, xs: t a) -> f (t b)   where Traversable t, Applicative f
sequence(xs: t (f a))          -> f (t a)   where Traversable t, Applicative f
```

Walks the structure left to right, running one `Applicative` effect per element
and collecting a single effect over the rebuilt structure.  `t` selects the
instance; `f` is a method-level constraint (§8.5 *Method-level constraints*), so
one `Traversable` instance serves every applicative — `traverse` over a `List`
yields `Maybe (List b)` under `Maybe` and `Result e (List b)` under `Result`.
Instances: `List`, `Maybe`, `Vec`.

**The returned value short-circuits; the work does not.**  Sprout is strictly
evaluated, and the `List` and `Vec` instances both thread an accumulator —
`list_traverse_go(g, t, map2(\ (ys, y) -> Cons(y, ys), acc, g(h)))`, and
`vec_traverse_go` the same by index — strict in both of `map2`'s value arguments,
so `g` is applied to every element, and the whole spine is built, before the
closing `fmap` can discard any of it on an early `Err`/`Nothing`.  A partial function reached later in the structure still runs,
and can still panic, even though an earlier element already produced the failing
case.

The accumulator is `map2`'s **first** argument, so for a left-biased `f` the
failure reported is the **earliest** element's, matching `map2`'s own table above.

`sequence` is `traverse` with the effects already in place.  No `Functor` or
`Foldable` superclass: nothing here derives from either, and the constraint
would add an unused slot to every dictionary — the same reasoning as
`Filterable` below.

Traversal order is left to right and is part of the contract, unlike `list_map`,
whose order is deliberately unpinned (`docs/effect-polymorphism-policy-v0.md`
§5).  O(n) in elements, plus the applicative's own per-step cost, at O(1)
recursion depth for every instance.

### `Propagate` class and `ControlFlow`

```
type ControlFlow r a = Continue a | Break r

class Propagate t
  fn branch(value: t a) -> ControlFlow (t b) a where linear a, linear b
```

`branch` splits a `t a` into its value (`Continue`) or its failure (`Break`). The
failure holds no `a`, so it comes back as `t b` for any `b`: it fits a block
whose success type differs, and a failure of another type constructor does not
unify. Instances: `Maybe` and `Result e`; a user type can have one. A module that
declares its own `Continue` or `Break` writes the prelude's as `prelude.Continue`
(§3.1). A type with both `Propagate` and
`Applicative` must satisfy `branch(pure(x)) == Continue(x)`. `ControlFlow r a`
has `Eq` and `ToString` when `r` and `a` do.
`try` (§5.9.1) is written through `branch`, and at a known instance whose `branch` is
one `match` it uses that `match` directly.

### `Filterable` class and generic `filter`

```
class Filterable f
  fn filter_values(pred: a -> Bool, xs: f a) -> f a
  fn filter_map_values(f: a -> Maybe b, xs: f a) -> f b
  fn partition_values(pred: a -> Bool, xs: f a) -> (f a, f a)

filter(pred: a -> Bool, xs: c a)     -> c a         where Filterable c
filter_map(f: a -> Maybe b, xs: c a) -> c b         where Filterable c
partition(pred: a -> Bool, xs: c a)  -> (c a, c a)  where Filterable c
```

`filter` keeps the elements satisfying `pred`, in their original order, and
returns **the same container kind it was given** — filtering a `Vec` yields a
`Vec`, not a `List`.  Instances: `List`, `Vec` and `Dict`.  On a `Dict` the predicate
tests values only; a kept entry keeps its key.

That return position is why this is its own class rather than a `Foldable`
derivation.  `Foldable.fold_values` only tears a container down; a fold-derived
`filter` could rebuild just one fixed container type, so `Vec`-in would give
`List`-out and break a `|>` chain mid-pipeline.  Preserving the container needs
a class whose variable appears in the result.

The exported combinator is the free function **`filter`**, delegating to
`filter_values`, mirroring `Functor.fmap`/`map` and `Foldable.fold_values`/`fold`.
The concrete per-type forms remain available and are what the instances call:
`list_filter` for `List`, `vec_filter` for `Vec`.

`Filterable` has **no superclass**.  PureScript's `Data.Filterable` requires
`Compactable` + `Functor` and Haskell's `witherable` requires `Functor`; all three
Sprout instances are `Functor`s anyway, and the constraint would add an
unused slot to every dictionary without making a method derivable.

`pred` is necessarily **pure** — the class method carries no effect row, so an
effectful predicate is a type error, the same restriction `Foldable` imposes on
`fold`'s step.

`filter_map` drops and transforms in one pass — `Nothing` discards the element,
`Just` keeps the mapped value — and `filter` is its special case where the
function returns the element unchanged or nothing.  `partition` returns the
elements satisfying `pred` and those not, each in original order, as a **pair**
of the same container kind (Haskell, Rust, Elm and Scala all return a pair;
PureScript's `{no, yes}` record is the outlier).

Both are class **methods** rather than derivations, for reasons specific to a
strict language: deriving `filter` from `filter_map` — the PureScript and
witherable design — allocates a `Maybe` per surviving element, and deriving
`partition` from two `filter` passes applies the caller's predicate twice per
element, breaking the once-per-element guarantee `min_by`/`max_by` document.
`partition_values` therefore builds both halves in one pass.

The concrete per-container forms are `list_filter_map`/`vec_filter_map` and
`list_partition`/`vec_partition`.

### `Dict` and `Set`: order and keys

`Dict k v` and `Set a` are persistent and ordered. A key is any type with an `Ord` instance:
`String`, `Int`, `Double`, a tuple of such types, or a type with `deriving (Ord)`. `dict_get`,
`dict_member`, `dict_set`, `dict_remove`, `dict_update`, `dict_get_or`, `dict_union`,
`dict_diff`, `dict_intersection`, `dict_lookup_ge`, `dict_lookup_le`, `dict_range`,
`dict_from_list`, `set_insert`, `set_member`, `set_remove`, `set_union`, `set_diff`,
`set_intersection` and `set_from_list` require `Ord` of the key type, and a call with a key type
that has none is a type error naming the missing instance. A dict literal `{foo: 1}` has
`String` keys. Lookup, insert, update and remove are O(log n); `dict_size`, `set_size`,
`dict_is_empty` and `set_is_empty` are O(1).

The `dict_*` and `set_*` functions take the collection last (`dict_get(key, dict)`,
`dict_update(key, f, dict)`, `dict_get_or(key, fallback, dict)`, `dict_range(lo, hi, dict)`), as
`vec_get_or`. The ones with two collections take both in operand order, as `set_union`:
`dict_union(left, right)`, `dict_diff(left, right)`, `dict_intersection(left, right)`,
`set_intersection(xs, ys)`. `dict_diff` and `set_diff` put the minuend first, against the
data-last rule, as `list_diff`.

| function | result |
|---|---|
| `dict_size(d)`, `dict_is_empty(d)` | the entry count; whether it is 0 |
| `dict_get_or(k, fallback, d)` | the value bound to `k`, else `fallback` |
| `dict_update(k, f, d)` | `f` sees the value bound to `k` (`Just v`) or `Nothing`, and answers the new one: `Just w` binds `k` to `w`, `Nothing` removes `k` (or leaves it unbound) |
| `dict_fold(step, init, d)` | `step(acc, key, value)` over the entries in ascending key order |
| `dict_union(l, r)` | the entries of both; a shared key keeps `l`'s key and takes `r`'s value; the same as `l ++ r` |
| `dict_diff(l, r)` | the entries of `l` whose key is not bound in `r` |
| `dict_intersection(l, r)` | the keys bound in both: `l`'s key, `r`'s value |
| `dict_min_entry(d)`, `dict_max_entry(d)` | `Just((key, value))` of the smallest or largest key; `Nothing` when empty |
| `dict_lookup_ge(k, d)` | the entry with the smallest key `>= k` (`k` itself if bound); `Nothing` when every key is below `k` |
| `dict_lookup_le(k, d)` | the entry with the largest key `<= k` (`k` itself if bound); `Nothing` when every key is above `k` |
| `dict_range(lo, hi, d)` | a `Vec` of the entries with `lo <= key <= hi`, both bounds inclusive, in ascending key order; empty when `lo > hi` |
| `set_intersection(xs, ys)` | the elements in both; `xs`'s copy is kept |
| `set_min(s)`, `set_max(s)` | `Just` the smallest or largest element; `Nothing` when empty |
| `list.frequencies(xs)` | a `Dict k Int` (`stdlib.list`): each element of `xs` and its count, ascending |

`dict_lookup_ge`, `dict_lookup_le` and `dict_range` return the stored key. `dict_min_entry`,
`dict_max_entry`, `dict_lookup_ge`, `dict_lookup_le` and `dict_range` cost O(log n)
(`dict_range` O(log n + k) for k results), `dict_union`, `dict_diff` and `dict_intersection`
O(m log(n/m + 1)) for operands of m <= n entries, and `dict_update` one O(log n) walk.

**Order is promised.** `dict_keys`, `dict_values`, `dict_entries`, `dict_entries_with_prefix`,
`set_to_list` and `to_string` walk the keys ascending by `compare`: `Int` keys in numeric order
(`9` before `10`), tuples field by field, a `deriving (Ord)` type by constructor and then field,
`String` keys in the byte order of their UTF-8 (`"10"` before `"9"`, `"B"` before `"a"`).
`dict_entries_with_prefix` takes `String` keys: the entries sharing a prefix are one run of that
order.

**A key is kept as first stored.** `dict_set` of a key that is present replaces the value and
keeps the stored key; `set_insert` of a present element returns the set unchanged;
`dict_update` of a key that is present keeps the stored key too; `dict_from_list` and
`set_from_list` keep the first key and the last value; `++`, `dict_union` and `dict_intersection`
keep the left operand's key and take the right operand's value, and `set_union` and
`set_intersection` keep the left operand's element.
`dict_remove` and `set_remove` of an absent key return their input unchanged. Keys that compare
equal but print differently show it: `-0.0` and `0.0` are `Eq` and `Ord`-equal, so a `Dict` set at
both has the one key that was stored first. At `String`, only the values, the sizes and the order
show it.

**Every `Int` value is storable.** A value equal to the smallest `Int` reads back as present.
(The C map this replaced used that value as its "absent" marker and read it as missing.)

### `Dict` and `Set` instances

`Set a` has `Eq` (needs `Eq a`), `ToString`, `Semigroup` and `Monoid` (`Ord a`; `++` is
`set_union`, `empty()` is `set_empty()`).

`Dict k` has `Functor` and `Filterable` instances, and `Dict k v` has `Eq`, `ToString`,
`Semigroup` and `Monoid` (`Eq` needs `Eq k` and `Eq v`, `ToString` needs `ToString k` and
`ToString v`, `Semigroup` and `Monoid` need `Ord k`). `fmap` and `Filterable` do not look at a key.
`fmap` maps the values and leaves the keys alone.  `Filterable` is described above.
`empty()` is `dict_empty()`, and `concat_all` folds the list with `++`, so a later dict
wins on a shared key (the `Semigroup` is right-biased).  `fmap` and `Filterable` call
their function once per entry, in ascending key order, and are O(n).  `++` is
O(m log(n/m + 1)) for a right operand of m entries and a left of n >= m.
`Foldable`, `Traversable`, `Zip` and `Sort` have no `Dict` instance.

### `Zip` class, `zip_with` and `zip`

```
class Zip f
  fn zip_with_values(g: local a -> b -> c, xs: f a, ys: f b) -> f c

zip_with(g: local a -> b -> c, xs: f a, ys: f b) -> f c        where Zip f
zip(xs: f a, ys: f b)                            -> f (a, b)   where Zip f
```

`zip_with` applies `g` to the elements at each position of two containers of the
same kind and returns that kind.  The result is as long as the **shorter**
input; the longer one's extra elements are dropped and never reach `g`.  `g`
runs left to right, once per result element.  `zip` is `zip_with` building
pairs.  Instances: `List` and `Vec`.  `MutVec` has none: its reads are
effectful and the method is pure.  A `List` and a `Vec` passed to one call fail
to unify; convert one with `vec_to_list` or `vec_from_list`.

It is a class, not a `Foldable` derivation, for `Filterable`'s reason: the
result keeps the inputs' container.  `stdlib.list.map_adjacent(g, xs)` is
`zip_with(g, xs, drop(1, xs))`: `g` on each element and its successor.
Design: `docs/list-toolkit-v0.md` §4.2.

### `Foldable`-derived search and test combinators

```
any(pred: local a -> Bool, xs: c a)        -> Bool      where Foldable c
all(pred: local a -> Bool, xs: c a)        -> Bool      where Foldable c
find(pred: local a -> Bool, xs: c a)       -> Maybe a   where Foldable c
find_index(pred: local a -> Bool, xs: c a) -> Maybe Int where Foldable c
index_of(needle: a, xs: c a)               -> Maybe Int where Foldable c, Eq a
find_map(f: local a -> Maybe b, xs: c a)   -> Maybe b   where Foldable c
count(pred: local a -> Bool, xs: c a)      -> Int       where Foldable c
member(x: a, xs: c a)                      -> Bool      where Foldable c, Eq a
```

These **consumers** return a scalar or a `Maybe`. They are free functions
over `Foldable`, and `index_of` and `member` also use `Eq` to compare elements.

`find` returns the **first** element satisfying `pred` and `find_index` returns
its zero-based index in fold order. `find_map` returns the first `Just` that `f`
produces. `index_of` returns the first zero-based index of an element equal to
`needle`. Each returns `Nothing` on a miss or empty input.

The empty cases for the pair are asymmetric and deliberate: `any` of an empty
structure is `false` and `all` of one is **`true`** — the vacuous case, since
they are the folds of `||` and `&&` over their respective identities.  This
matches every language that ships the pair.

`member` compares by the `Eq` instance, and is the `Foldable`-generic form of
`list_member`.

> **These short-circuit the traversal**, except `count`.  `any`, `all`, `find`,
> `find_index`, `index_of`, `find_map` and `member` use `fold_while` (below) and stop at the
> deciding element. They take O(k) steps for k elements visited. `count` must
> see every element by definition and is built on `fold`.  `vec_any` and
> `vec_all` are `any`/`all` specialised to `Vec`, not faster alternatives to
> them.

`length` and `is_empty` are deliberately **not** provided in this family: a
fold-derived version would be O(n) even on `Vec`, where `vec_length` is O(1).
Providing them at the right complexity requires `Foldable` class methods with
per-instance overrides, as Haskell does (see `BACKLOG.md`).

### `fold_while` — the short-circuiting fold

```
fold_while(step: local b -> a -> b, cond: local b -> Bool, init: b, xs: f a) -> b  where Foldable f
```

`Foldable` carries **two** methods.  `fold_values` is a left fold and therefore
cannot exit early; `fold_while_values` can, and is what the combinators above
are built on.  Both are mandatory for every instance — Sprout classes have no
default method bodies.

`cond` is a **continue** condition, reading as `take_while`'s predicate does:
the fold proceeds while `cond` holds of the accumulator.

> **The law.**  `fold_while` returns the first accumulator — `init` included —
> for which `cond` answers `false`.  If no accumulator fails `cond`, it is
> exactly `fold`.

`cond` is queried on `init` before any step runs, so `fold_while(step, cond,
init, xs)` is `init` whenever `cond(init)` is false, whatever `xs` holds.  An
instance over a non-linear structure re-checks `cond` between substructures, so
`cond` must be pure and must tolerate being asked more than once about equal
values.  An effectful `cond` is a type error, the same restriction `Foldable`
imposes on `step`.

An instance that consults `cond` **less** often than every step is a conforming
`fold` but a non-conforming `fold_while`: it loses the short-circuit.  It must
not change any answer, and does not, because the combinators above latch — each
step returns a settled accumulator untouched rather than recomputing it.  A
step that discarded the accumulator would depend on the instance for its
correctness rather than only for its speed.

Rationale, prior art, and the rejected `Continue`/`Done` sentinel form:
`docs/fold-while-v0.md`.

### `Maybe`/`Result` combinator free functions

Beyond the generic `map` (`Functor`) and `and_then` (`Monad`), the prelude
provides per-type combinators covering the axes no class does:

| Function | Meaning |
|---|---|
| `maybe_with_default(fallback, m)` | `m`'s value, or `fallback` when `Nothing` |
| `maybe_or_else(fallback, primary)` | `primary` when `Just`, else `fallback`; both are evaluated. Data-last: `m \|> maybe_or_else(fb)` |
| `is_just(m)`, `is_nothing(m)` | whether `m` is `Just` / `Nothing`; no `Eq` on the payload |
| `is_ok(r)`, `is_err(r)` | whether `r` is `Ok` / `Err` |
| `result_from_maybe(err, m)` | `Ok` of `m`'s value, or `Err(err)` when `Nothing` |
| `guard(condition, err)` | `Ok(())` when `condition`, else `Err(err)` — a precondition a `do` can bind. Unrelated to a comprehension guard (§5.10), which is syntax |
| `result_map`, `result_map_error`, `result_and_then`, `result_with_default`, `result_pipe*` | the `Result` family (see prelude) |

## 8.6 Automatic Instance Derivation (`deriving`)

An ADT `type` declaration may carry a `deriving (...)` clause between the
optional `(..)` constructor-export marker and the `=` sign.  Records (§5.6.4)
and `wrap` declarations (§5.6.1) carry it **trailing**, after the right-hand
side.  The compiler synthesizes instance declarations for each listed class,
eliminating the boilerplate of hand-writing instances whose body follows from
the type's structure.

### Syntax

```
type Name (..) deriving (Class1, Class2, ...) =
  | Ctor1 ...
  | Ctor2 ...

type Rec = (f0: T0, f1: T1) deriving (Class1, Class2, ...)

wrap Wrapped (..) = T deriving (Class1, Class2, ...)
```

`deriving` is a hard keyword.  The class-name list must be parenthesized and
non-empty.  Whitespace and line breaks inside the parentheses are allowed.
Placement differs only because an ADT's `=` opens a multi-line constructor list
while a record's and a wrap's right-hand side is self-contained; the clause
itself parses identically in all three positions.  The optional `(..)`
constructor-export marker precedes the `=` on both an ADT and a wrap (§5.6.1),
so on a wrap it precedes the trailing clause as well.

### Derivable classes (this version)

| Class | Scope | Synthesized method |
|---|---|---|
| `Eq` | all ADT shapes | `eq(left, right)` — nested match: `match left`, then `match right` in each arm; a same-ctor pair compares fields with recursive `eq`, any other pair returns false.  The `==` and `!=` infix operators desugar to `Eq.eq` dispatch for all non-primitive types; `==` on `Int`, `Bool`, `Char`, `String` and `Double` uses the built-in comparison path.  For `Double` that path is IEEE and the `Eq` instance is total, so a derived `eq` over a `Double` field does **not** mean the same thing as `==` on that field at NaN — see *`Eq` and `Ord` on `Double`*. |
| `Ord` | all ADT shapes | `compare(left, right)` — constructors compared by declaration index (first-declared is least): `match compare(<index of left>, <index of right>) with \| 0 -> <same-ctor match> \| c -> c`, linear in the constructor count; same-ctor pairs compare fields lexicographically via `match compare(l0, r0) with \| 0 -> ... \| c -> c` chains. An all-nullary type is the index compare alone; a one-constructor type is the same-ctor match alone |
| `ToString` | all ADT shapes | `to_string(value)` — renders as `"CtorName"` for nullary, `"CtorName(to_string(f0), ..., to_string(fN-1))"` for N-field. `CtorName` is the **source-form** name: `deriving` expands after the bundler has qualified declarations, so the name it sees is `main.Apple`, and it emits `Apple` (§8.5) |
| `Enum` | **nullary-only ADTs** | `ordinal(v)` — `match v with` mapping each constructor to its 0-based declaration index; `from_ordinal(n)` — `if n == 0 then Just(Ctor0) else ... else Nothing`, the total-with-`Nothing` inverse |

`Enum` is restricted to types whose every constructor is nullary: `from_ordinal`
reconstructs a constructor from an integer, which is undefined for a variant that
carries fields.  Deriving `Enum` on a type with any field-bearing constructor is
an eager error at the deriving site (see Error conditions).  The ordinal is the
constructor's 0-based declaration-order index; reordering constructors renumbers
them, which is a breaking change for any persisted ordinal.

`from_ordinal : Int -> Maybe a` carries its class variable `a` only in the return
type.  Instance selection therefore requires the target type to be concrete at
the call site — through a type annotation, a typed function return, or unifying
usage context.  A fully polymorphic call (no determinable return type) cannot be
dispatched and is rejected at compile time.  In practice `from_ordinal` is
consumed through a concrete-typed wrapper (e.g. `fn tile_of(n) -> Maybe Tile =
from_ordinal(n)`), which satisfies this requirement.

For parametric types (e.g. `type Box a = | Hold a`), the synthesized instance
carries one instance constraint per type parameter the declaration **stores** —
§5.8's phantom-position test, unchanged: the parameter appears in some
constructor or record field type, outside an arrow.  So `type Box a deriving (Eq)
= | Hold a` yields `instance Eq (Box a) where Eq a`, while the phantom
`type Handle u deriving (Eq) = | Handle Int` yields an unconstrained
`Eq (Handle u)`, usable at an index type with no instances of its own — the
derived body never touches a value of that type.  The instance *head* still
carries every parameter; only the context is filtered.

The test is **syntactic**, as in §5.8: a parameter appearing as a type argument of
a stored field counts as stored, even where that type discards it.  So
`type Outer u deriving (Eq) = | Outer (Tagged u)` is constrained on `u` although
`wrap Tagged u = Int` stores nothing of it.

**Records** support `deriving (Eq, Ord, ToString)`.  The clause is **trailing**,
after the field list (a record's `= (fields)` right-hand side is a self-contained
parenthesised expression, unlike an ADT where `deriving` precedes `=`):

```sprout
type Point = (x: Int, y: Int) deriving (Eq, Ord, ToString)
type Box a = (val: a, tag: String) deriving (Eq, Ord, ToString)
```

A record is a single product (no sum, no tag), so the synthesized bodies are the
ADT same-constructor logic accessing fields by name:

- `Eq` — conjunction of per-field `eq` in declaration order (`true` for a
  field-less record).
- `Ord` — lexicographic per-field `compare` in declaration order (`0` for a
  field-less record).
- `ToString` — `"Name(f0 = v0, f1 = v1, ...)"`, mirroring record construction
  syntax so the output is (modulo unquoted `String` fields) valid source.

`Name` is the **bare** type name, whether the type is declared in the entry file or
imported (`Point(x = 1, y = 2)` for a `Point` from `app.models`), so moving a declaration
into a module does not change the output. The same holds for ADT constructor names.

`Enum` cannot be derived for a record — it requires a nullary-constructor ADT
(the ordinal↔constructor bijection), and a record is a single field-bearing
product.  `deriving (Enum)` on a record is an eager error at the deriving site.
Parametric records gain the same per-type-parameter constraints as parametric
ADTs (`type Box a = (val: a, ...) deriving (Eq)` → `instance Eq (Box a) where Eq
a`).

**Wraps** (§5.6.1) support `deriving (Eq, Ord, ToString)`.  The clause is
**trailing**, after the right-hand side, as on records:

```sprout
wrap Line = Int deriving (Eq, Ord, ToString)
wrap Name = String deriving (Eq, Ord, ToString)
```

A `wrap Foo = T` *is* a single-constructor, single-positional-field product whose
constructor is named after the type, so the synthesized bodies are the ADT
emitters over that constructor:

- `Eq` — `eq` on the inner value.
- `Ord` — `compare` on the inner value.
- `ToString` — `"Foo(inner)"`, positional (the ADT form), **not** a record's
  `"Foo(f = v)"`.

Derivation is **structural, not lifted**: `to_string(Line(3))` is `"Line(3)"`,
never `"3"`.  A derived instance therefore requires the inner type to be a member
of the class — deriving `ToString` for a `wrap` over a type with no `ToString`
instance is an error, not a fallback to the representation.  Structural
rendering keeps a `wrap` visible in output rather than reading as a transparent
`type alias`, which is the distinction `wrap` exists to draw; it also matches
Haskell's `stock` strategy and Rust's `#[derive(Debug)]`.  *Lifting* the inner
type's instances through the wrap (`Num`, arithmetic operators) is separate,
unimplemented work tracked in `BACKLOG.md`.

`Enum` cannot be derived for a `wrap`: `from_ordinal` must construct a value, and
a wrap's payload cannot be rebuilt from an `Int` alone.  `deriving (Enum)` on a
wrap is an eager error at the deriving site.  A `wrap`'s type parameters (§5.6.1)
go through this same path, so a constraint is synthesized for each parameter the
right-hand side stores and none for a phantom one, exactly as for an ADT.

Serialization (`Serialize`/`Deserialize`) and hashing (`Hash`) are intentionally
**not** in v1.  Both require design decisions the language hasn't made yet —
serialization needs a format-agnostic visitor abstraction (serde-style) rather
than baking S-expressions into a class name, and `Hash` waits on a hash map.  Both
are tracked in `BACKLOG.md`.

### Limitations (this version)

- Multiple `deriving (...)` clauses on the same type declaration are not
  supported (use one clause with all classes: `deriving (Eq, Ord, ToString)`).
- Records support `deriving (Eq, Ord, ToString)` but **not** `Enum` (a record is
  a single product, not an enumeration — see Records above).
- Wraps support `deriving (Eq, Ord, ToString)` but **not** `Enum` (a wrap always
  carries one payload — see Wraps above). Derivation is structural, never lifted
  through to the inner type.

### Error conditions

- Unknown class in deriving clause: eager error at the deriving site:
  ``deriving: unknown class in deriving clause for `Foo`: `Bar` (v1 supports Eq,
  Ord, ToString, Enum)``.
- `deriving (Enum)` on a type with a field-bearing constructor: eager error at
  the deriving site: ``deriving: cannot derive `Enum` for `Foo`: constructor `Bar`
  has fields; Enum requires all constructors to be nullary``.
- `deriving (Enum)` on a wrap: eager error at the deriving site: ``deriving: cannot
  derive `Enum` for `Foo`: a wrap always carries one payload, not an enumeration;
  Enum requires an ADT whose constructors are all nullary``. The wording differs from
  the ADT case because a wrap's constructor is implicit in the declaration and
  naming it would blame something the user never wrote.
- Missing field-class instance: the synthesized body references `eq(f)`,
  `to_string(f)`, etc. on each field. If the field's type has no instance of
  the derived class, the standard "no instance" error (`No instance of ToString
  for NoShow`, with a hint to derive it on the field's type) is reported at the
  type declaration, whether or not the derived method is ever used. It comes
  from checking the synthesized instance body, not from a separate check at the
  `deriving` clause.

### See also

- `docs/deriving-v1-draft.md` — full design rationale, including the
  rejected alternatives (`Generic`-based approach, compile-time handler
  approach) and the trajectory toward v2 user-defined deriving.
- `docs/deriving-records-v0.md`, `docs/deriving-wrap-v0.md` — the record and
  `wrap` extensions, including the structural-vs-lifted decision for wraps and
  the prior-art survey behind it.
- `BACKLOG.md` §1, §5 — companion items: strict type-name validation
  (improves deriving's phantom-type diagnostics), `HashMap k v`
  (unblocks `deriving (Hash)`), field-bearing Ord, format-agnostic
  serialization design.

## 8.7 Effect declarations

*Specified by `docs/effect-handlers-v0.md` (stage S3b-1). The `handle` expression is §5.5a. A
program that declares an effect compiles and runs.*

### Syntax

```sprout
export effect Gfx
  fn shader_load(vs: String, fs: String) -> Shader
  fn draw_cube(x: Double, y: Double, z: Double, size: Double, c: Color) -> Unit
```

```
EffectDecl ::= ["export"] "effect" UName NEWLINE INDENT EffectOp+ DEDENT
EffectOp   ::= "fn" LName "(" Params ")" "->" TypeExpr
```

`effect` is a declaration keyword (§2.1). The body is in layout form only: it starts on the line
after the head, as a class body does, and holds at least one operation; there is no brace form.
A member indented differently from the first is rejected (`Unexpected indentation in effect
body`), as is one on the head line (`An effect body starts on the line after its head`). An
operation takes no `!{...}` annotation: its effect is the declaring label. The effect name starts
with an uppercase letter, since a lowercase `!{e}` is an effect variable: `effect gfx` is a parse
error.

### Operations

Each operation is a top-level function of its module with the effect `!{m.Gfx}`, where `m.Gfx` is
the declaring module's label. Its named parameters fix its arity, even when its result is an
arrow. An operation name that repeats a function's, a class method's or another operation's name
in the module is the duplicate-declaration error of §5.

An operation has no body, so its signature is judged as an `extern fn`'s is, with stricter limits:

- no effect variable on any arrow, through aliases (as §7 rule 9 for an extern); a label is
  allowed on an arrow, the operation's own or another declared one, where an extern names none;
- no type variable, and no parameter left without a written type;
- no parameter mode (`borrowing`, `consuming`, `once`, `local`);
- no linear type among the parameters or the result.

`effect IO` is rejected: `IO` is the built-in effect.

### Namespace, export and import

An effect label lives in a namespace of its own beside types and classes. Naming a label where a
type is expected is an error (`` `Gfx` is an effect, not a type ``) only when no type or class of
that name is in scope: a local effect never hides an imported or prelude type. A module may not declare an
effect and a type or class of one name, since a selective import `(Gfx)` must name one thing.

`export effect` exports the label and all its operations together; there is no way to export one
without the other. `import m as g` reaches them as `g.Gfx` and `g.draw_cube`. A selective import
`(Gfx)` binds the label and its operations, as naming a class binds its methods; an operation may
also be named alone.

A label is written in any effect annotation (§7 rule 9): bare (`!{Gfx}`) where it is declared or
imported selectively, and through an alias as `!{g.Gfx}`. The name resolves as a type name does,
through the module's own declarations, its imports and its aliases. A label nothing in scope
declares is rejected (`unknown effect`).

An effect declared in a file with no `module` header belongs to the file's synthetic module, and is
a label like any other.

### Private labels

An exported declaration whose type names a label that its module declares but does not export is
rejected. The declarations are a function, a top-level `let`, a class method (through its
signature) and an operation of an exported effect (through another effect's label). An importer
could neither write that label in an annotation nor handle it, so the type would be one it cannot
use. The type is the committed one, written or inferred, after inference has finished, and the
error is reported at the declaration:

```sprout
module m

effect Tick
  fn tick() -> Int

export fn ticks() = tick()    # error: exported `ticks` performs `Tick`, which its module does not export
```

The message names the declaration and the label and asks for `export effect Tick`. A function
that is not exported may perform the label: only an exported type is judged. A label of another
module reached this module through an import, so that module exported it. A file with no
`module` header is a module like any other.

A label reaches a type through inference, as in `ticks` above, or written in an annotation (§7
rule 9). The same rule judges an exported type alias and the fields of an exported record or
`wrap` whose constructor is exported (`(..)`), as every constructor of a sum type is judged. The
expanded type is judged, not the one as written: an alias that names another alias holds that
alias's labels. A type exported without `(..)` hides its fields, so they are not judged.

### Compilation

A program that declares an effect compiles and runs on every path: `--emit-ir`, `--phase lower`
and an eval in the REPL. A call of an operation is a perform (§5.5a). An operation used as a
value, as in `list_each(gfx.shader_bind, shaders)`, is a closure that performs when called. A
perform that finds no active `handle` for its label stops the program with an internal error. The
rows (§7 rule 8) are what keep a program from it; the stop is a guard.

## 9. Errors

Compiler diagnostics must include:

1. What failed.
2. Where it failed (line/column).
3. A concrete likely fix.

Prefer one clear root-cause error over cascading follow-up errors.

## 10. Canonical Examples

### 10.1 Basic function

```sprout
fn inc(x: Int) -> Int = x + 1
```

### 10.2 Inferred let

```sprout
let x = 10
let y = x + 5
```

### 10.3 Boolean short-circuit

```sprout
fn safe_div_ok(a: Int, b: Int) -> Bool =
  b != 0 && (a / b) > 0
```

### 10.4 If expression

```sprout
fn sign(n: Int) -> String =
  if n > 0 then "positive" else "zero-or-negative"
```

### 10.5 ADT + match

```sprout
type Maybe a =
  | Nothing
  | Just a

fn with_default(m: Maybe Int, d: Int) -> Int =
  match m with
  | Just x -> x
  | Nothing -> d
```

### 10.6 Tuple match

```sprout
fn swap(pair: (Int, Bool)) -> (Bool, Int) =
  match pair with
  | (x, y) -> (y, x)
```

### 10.6a Generic map over Maybe

```sprout
fn map(f: a -> b, m: Maybe a) -> Maybe b =
  match m with
  | Just x -> Just(f(x))
  | Nothing -> Nothing
```

### 10.7 Recursive function

```sprout
fn fact(n: Int) -> Int =
  if n == 0 then 1 else n * fact(n - 1)
```

### 10.8 Lambda with capture

```sprout
fn make_adder(base: Int) -> Int -> Int =
  \(x) -> base + x
```

### 10.9 Top-level binding order

```sprout
let a = 1
let b = a + 1
```

### 10.10 Main entrypoint

```sprout
fn main() -> Unit !{IO} =
  print("hello")
```

`main` is the conventional program entrypoint in v0. An executable entrypoint must
be a zero-argument `fn main() -> Unit !{IO}` or `fn main() -> Int !{IO}`, after
module qualification is resolved. Pure `main` definitions and effect-polymorphic
`main` definitions are rejected at the executable boundary. Helper functions
may still use shapes such as `Maybe a !{IO}` or `Result e a !{IO}` and be
handled explicitly from `main`.

The entrypoint signature must be written out: the gate reads the **declared**
signature, not the inferred type, so `fn main() = print("hi")` is rejected even
though its body is well-typed.

These rules are enforced at type-check for any **defined** `main` (a function
named `main` in the entry file; an imported module's `main` is an ordinary function
and is not gated), as a final well-formedness gate that runs only once the body
itself typechecks — so a broken `main` body reports its own error first. The diagnostics are:
`Executable entrypoint \`main\` must take zero arguments`,
`… must declare its return type and effect` (an unannotated `main`),
`… must return Unit or Int`, `… must declare the {IO} effect` (a pure `main`),
`… must not be effect-polymorphic`, and `… performs \`Gfx\`, which nothing handles` (a row
holding a declared effect, §8.7, written as `main`'s module writes it). Each carries the accepted signature as
a trailing hint — `; write \`fn main() -> Unit !{IO}\`, or \`fn main() -> Int
!{IO}\` to set the process exit code` — so one edit resolves the diagnostic
rather than each rejected field revealing the next. A **missing** `main` is not yet
diagnosed: at type-check the compiler cannot distinguish a library check from an
executable build (a library module legitimately defines no `main`), so requiring
one awaits an explicit executable-vs-library compile mode.

A `Unit`-returning `main` always exits the process with code `0`. An
`Int`-returning `main`'s return value becomes the process exit code
(truncated to the platform's native exit-code width, mirroring C's `int
main(void)` convention):

```sprout
fn main() -> Int !{IO} =
  do
    ok <- run_checks()
    if ok then 0 else 1
```

### 10.11 Non-exhaustive match (compile error)

```sprout
type Maybe a =
  | Nothing
  | Just a

fn bad(m: Maybe Int) -> Int =
  match m with
  | Just x -> x
```

The compiler rejects this with a non-exhaustive-match error (see §5.5).

### 10.12 Unreachable match branch (compile error)

```sprout
type Maybe a =
  | Nothing
  | Just a

fn bad(m: Maybe Int) -> Int =
  match m with
  | Just x -> x
  | Nothing -> 0
  | _ -> 1
```

The compiler rejects the final branch as an unreachable match branch (see §5.5).

### 10.13 Using the math modules

Integer math comes from `stdlib.math.int`:

```sprout
import stdlib.math.int as imath

fn wrap_index(idx: Int, size: Int) -> Maybe Int =
  imath.mod(idx, size)
```

(The function is named `wrap_index`, not `wrap`: `wrap` is a reserved keyword — see §5.)

`Double` math comes from `stdlib.math`, which uses the same plain names for the
`Double` versions. A module needing both imports both under distinct aliases:

```sprout
import stdlib.math as math
import stdlib.math.int as imath

# Stefan-Boltzmann radiant emittance, j = sigma * T^4. `pow` with an integer
# exponent multiplies rather than going through exp/ln, so it avoids that path's
# truncation error (it is exact when every intermediate product is exactly
# representable, and within about an ulp otherwise).
fn emittance(kelvin: Double) -> Double =
  0.00000005670374419 * math.pow(kelvin, 4.0)

fn even_bucket(idx: Int) -> Bool =
  imath.is_even(idx)
```
