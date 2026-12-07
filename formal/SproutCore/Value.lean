import SproutCore.Check

/-!
# Values, value typing and pattern matching (docs/lean-model-v0.md §5 T4, §9 2b)

The values a `match` scrutinises, which type a value has, which values a pattern matches, and
when a pattern fits a type. Expressions have no semantics here (that is stage 2d): these are
the definitions the exhaustiveness theorem (`SproutCore.Useful`) and the later soundness
proofs read.
-/

namespace SproutCore

/-- A value. `opq` is a value the model does not look inside: a function, or a value at a generic
position (a type variable, or an unresolved `.mv` at match time). In
`fn f(x) = match x with | Just _ -> 1 | Nothing -> 0` the scrutinee `Maybe 'm` is made of `ctor`
values; the payload under `Just` is the one at a generic position, and is `opq`. -/
inductive Val where
  | int (n : Nat)
  | bool (b : Bool)
  | str (s : String)
  | unit
  | tup (vs : List Val)
  | ctor (c : String) (vs : List Val)
  | opq
  deriving Repr, Inhabited

/-- The types whose values the model looks inside are `Int`, `Bool`, `String`, `Unit`, tuples and
declared types; a value of any other type is `opq`. -/
def Ty.isOpaque : Ty → Bool
  | .int | .bool | .str | .unit | .tup _ | .adt .. => false
  | _ => true

mutual
/-- `ValTy tab v t`: `v` is a value of the resolved type `t`. A constructor value is typed by
the lookups `covers` makes: `n` is declared, `c` is one of its constructors, and the fields have
the field types of `c` at the arguments of `t`. As in `PatTy`, `c` builds `n` and `t` has the
declared number of arguments, so a pattern that fits `t` and a value of `t` agree on the table. The recursion is on the value, not on the type: a
field type of a recursive declared type is not smaller than the type. -/
def ValTy (tab : Table) : Val → Ty → Prop
  | .int _, .int => True
  | .bool _, .bool => True
  | .str _, .str => True
  | .unit, .unit => True
  | .tup vs, .tup ts => ValsTy tab vs ts
  | .ctor c vs, .adt n args =>
    ∃ ti ci, tab.type? n = some ti ∧ c ∈ ti.ctors ∧ tab.ctor? c = some ci ∧ ci.ty = n ∧
      args.length = ci.nparams ∧ ValsTy tab vs (ci.fields.map (instTy args.toArray))
  | .opq, t => t.isOpaque = true
  | _, _ => False

/-- A value for each type, as many as there are types. -/
def ValsTy (tab : Table) : List Val → List Ty → Prop
  | [], [] => True
  | v :: vs, t :: ts => ValTy tab v t ∧ ValsTy tab vs ts
  | _, _ => False
end

mutual
/-- spec §5.5: the pattern `p` matches the value `v`. `_` and a variable match anything; a
literal matches itself; `()` the unit value; a tuple pattern a tuple of the same length, element
by element; `c p1 … pk` the value `c v1 … vk` of the same constructor, field by field. -/
def Pat.matches : Pat → Val → Bool
  | .wild, _ => true
  | .var _, _ => true
  | .int n, .int m => n == m
  | .bool a, .bool b => a == b
  | .str s, .str u => s == u
  | .unit, .unit => true
  | .tup ps, .tup vs => Pat.matchesList ps vs
  | .ctor c ps, .ctor d vs => c == d && Pat.matchesList ps vs
  | _, _ => false

/-- Element by element; lists of different length do not match. -/
def Pat.matchesList : List Pat → List Val → Bool
  | [], [] => true
  | p :: ps, v :: vs => p.matches v && Pat.matchesList ps vs
  | _, _ => false
end

mutual
/-- `PatTy tab p t`: the pattern `p` fits the resolved type `t`, as `checkPat` judges it with no
variable left to solve: a literal needs its type, a tuple pattern a tuple type of its length, a
constructor pattern the type it builds at its declared arity, with its fields at the field types
of that type's arguments. A catch-all fits any type. It says nothing about a name bound twice
(the checker rejects that apart, spec §5.5). -/
def PatTy (tab : Table) : Pat → Ty → Prop
  | .wild, _ => True
  | .var _, _ => True
  | .int _, t => t = .int
  | .bool _, t => t = .bool
  | .str _, t => t = .str
  | .unit, t => t = .unit
  | .tup ps, t => ∃ ts, t = .tup ts ∧ PatsTy tab ps ts
  | .ctor c ps, t =>
    ∃ ci args, tab.ctor? c = some ci ∧ t = .adt ci.ty args ∧ args.length = ci.nparams ∧
      PatsTy tab ps (ci.fields.map (instTy args.toArray))

/-- A pattern for each type, as many as there are types. -/
def PatsTy (tab : Table) : List Pat → List Ty → Prop
  | [], [] => True
  | p :: ps, t :: ts => PatTy tab p t ∧ PatsTy tab ps ts
  | _, _ => False
end

end SproutCore
