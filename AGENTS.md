# lua-cr for agents

Crystal shard embedding Lua 5.5 (pure Crystal port, no C library). Namespace
`Lua`. Bytecode and error messages match reference Lua 5.5.1.

## Install and require

```yaml
dependencies:
  lua-cr:
    github: shpeckman/lua-cr
```

```crystal
require "lua-cr"
```

Needs Crystal >= 1.22. No other dependencies.

## Entry points

- `Lua::State.new(libraries : Lua::Library = Lua::Library::Sandbox)` —
  interpreter with the selected standard libraries. `Library` is a flags enum:
  `Base`, `Coroutine`, `Table`, `String`, `Math`, `Debug`; `Sandbox` (default)
  = all but `Debug`; `All`; `None`. Combine with `|`. Not thread-safe; one
  fiber at a time.
- `State#instruction_limit=(Int | Nil)`, `State#time_limit=(Time::Span?)` —
  per-`#call`/`#eval` budgets (VM instructions / wall time), covering nested
  calls and coroutines; `nil` removes. Getters return `Int64?` /
  `Time::Span?`.
- `State#eval(source : String, chunkname : String? = nil) : Lua::Value` — runs
  a chunk, returns its first result or `nil`.
- `State#load(source : String | Bytes, chunkname : String? = nil) : Lua::Function`
  — compiles without running; also accepts binary chunks (`string.dump`
  output, from lua-cr or reference Lua 5.5).
- `State#call(function : Lua::Value, *args) : Array(Lua::Value)` — calls any
  callable value (functions, tables with `__call`), returns all results.
- `State#[](name : String) : Lua::Value`, `State#[]=(name, value)` — raw global
  access. `State#globals : Lua::Table`.
- Typed/converting variants (see Embedding):
  `State#eval(source, chunkname = nil, *, as : T.class) : T`,
  `State#call(function, *args, as : T.class) : T`,
  `State#[](name, *, as : T.class) : T` (`lua["x", as: Int32]`);
  `State#[]=(name, value)` and `State#call(function, *args)` take any
  convertible Crystal value (`lua["n"] = 10`, `lua.call(f, "a", [1, 2])`).
- `Lua.type_name(value) : String`, `Lua.truthy?(value) : Bool`.

Chunk names: `"=name"` shown verbatim, `"@file.lua"` as file name, anything
else (and `nil`) as `[string "source..."]`.

## Values

`alias Lua::Value = Nil | Bool | Int64 | Float64 | Lua::Str | Lua::Table | Lua::Function | Lua::Userdata | Lua::Coroutine`

- Integers in a `Value` are `Int64`: write `10_i64` where a `Value` is
  required (e.g. `Table#[]=`); the converting API takes any integer.
- Strings are `Lua::Str` (immutable bytes, not necessarily UTF-8), never
  `String`. Build with `Lua::Str.new("x")`; convert with `#to_s`;
  `str == "x"` works. Results from Lua contain `Str`, so `results == ["x"]`
  is false: convert first.
- `Lua::Table`: `#[]`, `#[]=`, `#size` (border, like `#`), `#each { |k, v| }`,
  `#metatable`, `#metatable=`; `Table.new(narray = 0, nhash = 0)`. All raw (no
  metamethods). `nil`/NaN key and negative `Table.new` size raise
  `ArgumentError`. `3.0` key stored as `3`.
- `Lua::Userdata.new(object : Reference? = nil, metatable : Table? = nil)`;
  `#object?(Type)` returns the wrapped object or `nil`.
- Identity checks (`should be`) need a cast: `value.as(Lua::Table)`.

## Errors

- `Lua::SyntaxError` — compile failure; message like
  `input:1: unexpected symbol near <eof>`. Malformed binary chunks:
  `name: bad binary format (truncated chunk)` (also `not a binary chunk`,
  `version mismatch`, `corrupted chunk`, ...; name is `binary string` when
  no chunk name is given).
- `Lua::RuntimeError` — run failure. `#value` is the raised Lua value (any
  type); `#message` is the string, number, or
  `(error object is a X value)`. `#traceback : String?` is the Lua stack
  traceback (`debug.traceback` format, starts with `stack traceback:`).
- `Lua::LimitError < Lua::RuntimeError` — a limit was exceeded; message
  `instruction limit exceeded` or `time limit exceeded`. `pcall`/`xpcall` in
  Lua cannot catch it. Rescue `LimitError` before `RuntimeError`.
- `Lua::ConversionError` — a value does not convert (see Embedding); message
  like `number expected, got string at items[2].v`.
- All inherit `Lua::Error`. State remains usable after any of them.
- Integer `// 0` → `attempt to divide by zero`; `% 0` → `attempt to perform 'n%0'`.

## Embedding

- Every convertible type has `#to_lua(state : Lua::State) : Lua::Value` and
  `.from_lua(value : Lua::Value, state : Lua::State)`. A user type joins by
  defining both (raise `Lua::ConversionError.new(msg)` on bad input).
- Crystal → Lua: `nil`, `Bool`, every `Int` (→ `Int64`; `UInt64::MAX` etc.
  raise `ConversionError` `"... does not fit in a Lua integer"`), `Float32/64`,
  `String`/`Char`/`Symbol`/`Bytes` (→ string), `Array`/`Deque`/`Tuple`/any
  `Indexable` (→ table 1..n; `nil` elements leave holes), `Hash`/`NamedTuple`
  (→ table; `nil`/NaN key raises), `Proc` (→ function), `@[Lua::Expose]`
  objects (→ userdata), `Lua::Value` members as-is.
- Lua → Crystal (`as:` types): ints accept exact floats (`3.0`) and numeric
  strings (`"10"`, `"0x10"`); `3.5` → `number has no integer representation`;
  out of range → `value out of range`. Floats accept numeric strings. `String`
  accepts numbers (`12` → `"12"`). `Bool`/`Nil` strict (no truthiness). `Char`
  needs a 1-byte string. `Array(T)`/`Deque(T)` need a proper sequence
  (`table is not a sequence`). `Tuple(...)` reads 1..n, `NamedTuple(...)` its
  keys (missing → `nil`), `Hash(K, V)` all entries. Unions: exact Lua type
  match first, then first member that accepts. `Proc(*A, R)` wraps a Lua
  function / `__call` table (calls raise `RuntimeError`). Exposed class →
  its object (subclasses too). No `from_lua` for `Symbol`, `Set`, structs
  other than the above.
- Results: `as: Tuple(A, B)` takes one result per element (missing → `nil`,
  bad one → `bad result #2 (...)`); other types take the first result.
  Write `Tuple(Int64, String)`, not `{Int64, String}`.
- Error messages: `<expected> expected, got <lua type or __name>` plus a path
  (` at [2]`, ` at items[2].v`, ` at ["a b"]`).
- Procs: `lua["add"] = ->(a : Int64, b : Int64) { a + b }`. Arguments convert
  to the parameter types; bad/missing → Lua error
  `bad argument #2 to 'add' (number expected, got no value)` (pcall-able).
  Missing args are `nil` (fine for nilable params); extra args ignored.
  Return `Nil` → no results, `Tuple` → several, else one. A Crystal
  exception raised inside becomes a Lua error whose value is the exception
  message (no position); uncaught, the host gets `Lua::RuntimeError` with
  `#cause` = the exception. Proc parameters may be `Lua::Value` or `Proc`s.
- `@[Lua::Expose]` on a public class (not struct, not private — compile
  error) makes its objects userdata: one metatable per state per class
  (`__name` = class name, `__index`, `__newindex`, `__tostring` → `to_s`,
  `__eq` → `==`). Lua: `obj:method(args)`; ivar getters (`getter`,
  `property`, `getter?` without `?`) read as fields `obj.x`; `x=` methods
  make them assignable (`obj.x = 1`; other fields → `cannot set field 'z' of
  Type`; bad value → `bad value for field 'x' (...)`).
- Exposed methods: public instance methods declared in the class (plus those
  of exposed ancestors), excluding block methods, operators/non-identifier
  names, `initialize`, and methods every `Reference` has (`to_s`, `==`,
  `hash`, `inspect`, ...). Default args may be omitted; overloads chosen by
  arg count then by argument types. Splat/double splat/free-var methods and
  unrestricted params are compile errors: exclude them.
- `@[Lua::Member(name: "x")]` renames, `(ignore: true)` hides,
  `(property: true)` reads a no-arg method as a field. On `property`/`getter`
  put it on the macro line. `Reference` methods are exposed only when
  annotated.
- Non-exposed subclasses use the nearest exposed ancestor's members; generic
  classes work. `lua["o", as: MyClass]` returns the same object. Each
  `to_lua` makes a new userdata: `==` in Lua, but distinct table keys.

## Available in Lua code

- Basic functions: `assert collectgarbage error getmetatable ipairs load next
  pairs pcall print rawequal rawget rawlen rawset select setmetatable tonumber
  tostring type warn xpcall _G _VERSION`.
- Full `coroutine`, `string` (patterns, `format`, `pack`/`unpack`, string
  metatable with `__index` and arithmetic coercion), `table` and `math`
  libraries.
- `debug` only with `Lua::Library::Debug` (or `All`).

Gotchas:

- No `utf8`, `io`, `os`, `package` libraries yet.
- Limits: Crystal library functions (e.g. `string.rep`) count as one
  instruction and are not interrupted by `time_limit`. No memory limit.
- `debug`: Crystal functions have no upvalues; userdata have no user values;
  hooks are per coroutine (no `_HOOKKEY` in the registry); `debug.debug`
  uses `STDIN`/`STDERR`. Tracebacks lack the final `[C]: in ?` host line.
- No `dofile`/`loadfile`/`require`.
- `string.dump(f, strip)` output is byte-identical to reference Lua 5.5
  (64-bit little-endian). Binary chunks are not verified: a crafted one can
  crash the process. For untrusted Lua code, wrap `load` to force mode `"t"`
  (see README "Binary chunks").
- `string.upper`/`lower` and pattern classes (`%a`, `%l`, ...) are ASCII
  ("C" locale).
- `math.random` is seeded randomly per `State`; call `math.randomseed(n)` for
  reproducible sequences (identical to reference Lua). `table.sort` pivots on
  arrays over 100 elements are randomized, as in C.
- `collectgarbage` emulated over Crystal's GC: `"collect"`/`"step"` run
  `GC.collect`, `"count"` reports heap KiB, mode/param calls only store values.
  Default mode is incremental.
- Weak tables (`__mode`) are strong and `__gc` finalizers never run: don't
  rely on them for caches or cleanup.
- Float parsing works under any C locale the host sets (`tostring` output
  follows that locale's decimal point, as in reference Lua).
- `print` → `STDOUT`; `warn` → `STDERR`, off until `warn("@on")`.
- Lua 5.5 syntax: `global` declarations, `<const>`/`<close>` locals, named
  varargs `function f(...t)`, read-only for-loop variables.
