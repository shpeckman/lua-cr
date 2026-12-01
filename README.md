# lua-cr

[Lua 5.5](https://www.lua.org/manual/5.5/) ported to pure Crystal, for embedding
Lua in Crystal programs. No C library: the compiler and virtual machine are
Crystal code, and Lua values are Crystal objects managed by Crystal's garbage
collector.

The compiler produces the same bytecode as the reference implementation (Lua
5.5.1), and error messages match it.

## Installation

```yaml
dependencies:
  lua-cr:
    github: shpeckman/lua-cr
```

```crystal
require "lua-cr"
```

## Usage

```crystal
lua = Lua::State.new
lua.eval("return 6 * 7") # => 42

lua["limit"] = 10_i64
lua.eval(<<-LUA)
  function count(n)
    local total = 0
    for i = 1, n do total = total + i end
    return total
  end
  LUA
lua.call(lua["count"], lua["limit"]) # => [55]
```

A `Lua::State` is an independent interpreter with its own global variables. It
is not thread-safe: use it from one fiber at a time.

- `.new(libraries = Lua::Library::Sandbox)` creates a state with the selected
  standard libraries (see [Sandboxing](#sandboxing)).

- `#eval(source, chunkname = nil)` runs a chunk and returns its first result,
  or `nil`.
- `#load(source, chunkname = nil)` compiles a chunk into a `Lua::Function`
  without running it. *source* is a `String` or `Bytes`.
- `#call(function, *args)` calls any callable value and returns all its results
  as an `Array(Lua::Value)`.
- `#[](name)` and `#[]=(name, value)` read and write global variables, without
  metamethods. `#globals` returns the table of globals.

`#call` and `#[]=` convert Crystal values, and `eval`, `call` and `[]` take an
`as:` type to convert results: see [Embedding](#embedding).

### Chunk names

*chunkname* names the chunk in error messages:

| chunkname     | shown as                  |
| ------------- | ------------------------- |
| `"=input"`    | `input:1: ...`            |
| `"@main.lua"` | `main.lua:1: ...`         |
| `nil`         | `[string "source..."]:1:` |

Any other string is treated as source text, like `nil`.

## Values

`Lua::Value` is the union of every Lua value:

| Lua type   | Crystal type                    |
| ---------- | ------------------------------- |
| `nil`      | `Nil`                           |
| `boolean`  | `Bool`                          |
| `number`   | `Int64` (integer), `Float64`    |
| `string`   | `Lua::Str`                      |
| `table`    | `Lua::Table`                    |
| `function` | `Lua::Function`                 |
| `userdata` | `Lua::Userdata`                 |
| `thread`   | `Lua::Coroutine`                |

Lua integers are always `Int64`: write `10_i64`, not `10`, where a
`Lua::Value` is expected (a `Table` key, say). The converting API of
[Embedding](#embedding) takes any integer.

`Lua::Str` is an immutable byte string; Lua strings need not be valid UTF-8.
`Str.new("text")` creates one, `#to_s` converts back, `#to_slice` gives the
bytes, and `==` compares with both `Str` and `String`.

`Lua::Table` gives raw access, without metamethods:

```crystal
t = Lua::Table.new
t[1_i64] = Lua::Str.new("one")
t[Lua::Str.new("key")] = 2.5
t.size                    # => 1 (the border, like the # operator)
t.each { |key, value| p key, value }
t.metatable = Lua::Table.new
```

Setting a `nil` or NaN key raises `ArgumentError`, as does a negative size in
`Table.new`. Float keys with an integer
value are stored as integers, as in Lua.

`Lua::Userdata.new(object, metatable)` wraps a Crystal reference for Lua code;
`#object?(Type)` returns it back, or `nil` when it is not a `Type`.

`Lua.type_name(value)` returns the Lua type name, and `Lua.truthy?(value)`
whether Lua treats the value as true.

## Errors

| Exception          | Raised when                                     |
| ------------------ | ----------------------------------------------- |
| `Lua::SyntaxError` | source does not compile                         |
| `Lua::RuntimeError`| running Lua code fails                          |

Both inherit `Lua::Error`. `RuntimeError#value` is the error object Lua code
raised, which may be any value; `#message` is its string form:

```crystal
begin
  lua.eval("error({code = 7})")
rescue ex : Lua::RuntimeError
  ex.value.as(Lua::Table)[Lua::Str.new("code")] # => 7
  ex.message                                     # => "(error object is a table value)"
end
```

`RuntimeError#traceback` holds the Lua stack traceback of the error, in the
format of `debug.traceback`:

```crystal
begin
  lua.eval("local function f() error('boom') end\nf()", "=chunk")
rescue ex : Lua::RuntimeError
  ex.message   # => "chunk:1: boom"
  ex.traceback # => "stack traceback:\n\t[C]: in global 'error'\n\tchunk:1: in local 'f'\n\tchunk:2: in main chunk"
end
```

`Lua::LimitError`, a `RuntimeError`, reports an exceeded
[execution limit](#execution-limits).

A state stays usable after an error.

## Sandboxing

`Lua::State.new` takes the standard libraries to open as `Lua::Library`
flags:

| Flag        | Opens                                     |
| ----------- | ----------------------------------------- |
| `Base`      | the basic functions (`print`, `pcall`, ...) |
| `Coroutine` | `coroutine`                               |
| `Table`     | `table`                                   |
| `String`    | `string` and the string metatable         |
| `Math`      | `math`                                    |
| `Debug`     | `debug`                                   |
| `Sandbox`   | `Base`, `Coroutine`, `Table`, `String`, `Math` |
| `All`       | every library                             |
| `None`      | nothing                                   |

The default, `Sandbox`, holds the libraries that cannot reach the host system
or break the encapsulation of Lua code. `debug` can read and change any local
variable, upvalue or metatable, so it is opt-in:

```crystal
Lua::State.new(Lua::Library::Sandbox | Lua::Library::Debug)
Lua::State.new(Lua::Library::Base | Lua::Library::Math)
```

### Execution limits

Two limits stop runaway code. Each applies to every `#call` and `#eval`
separately, and covers the coroutines and nested calls they run:

```crystal
lua.instruction_limit = 1_000_000 # VM instructions
lua.time_limit = 100.milliseconds
lua.eval("while true do end") # raises Lua::LimitError
lua.instruction_limit = nil   # no limit
```

Exceeding a limit raises `Lua::LimitError` with the message
`instruction limit exceeded` or `time limit exceeded`. Lua code cannot catch it:
`pcall` and `xpcall` pass it on. A library function written in Crystal, such
as `string.rep`, counts as one instruction and finishes before the time limit
applies.

Memory use cannot be limited.

## Embedding

Crystal values convert to Lua with `#to_lua(state)` and back with
`.from_lua(value, state)`, in the style of `JSON::Serializable`. The state API
uses them:

```crystal
lua = Lua::State.new
lua["limit"] = 10                                   # any Crystal value
lua["add"] = ->(a : Int64, b : Int64) { a + b }      # a proc becomes a function
lua.eval("return add(limit, 1)", as: Int32)          # => 11
lua.eval("return 'a', 2", as: Tuple(String, Int64))  # => {"a", 2}
lua["limit", as: Float64]                            # => 10.0
lua.call(lua["add"], 1, 2, as: Int64)                # => 3
```

`as: Tuple(...)` takes one result per element (missing results are `nil`);
any other type takes the first result.

### Conversions

| Crystal                                   | Lua                                        |
| ----------------------------------------- | ------------------------------------------ |
| `Nil`, `Bool`                             | `nil`, boolean                             |
| `Int8`..`Int128`, `UInt8`..`UInt128`      | integer                                    |
| `Float32`, `Float64`                      | float                                      |
| `String`, `Char`, `Bytes`, `Symbol` (out) | string                                     |
| `Array`, `Deque`, `Tuple`, `Indexable`    | sequence `{v1, v2, ...}`                   |
| `Hash`, `NamedTuple`                      | table                                      |
| `Proc`                                    | function                                   |
| `@[Lua::Expose]` classes                  | userdata                                   |
| `Lua::Value` members                      | themselves                                 |

From Lua to Crystal the rules are Lua's own:

- Integers convert to any integer type if in range (`value out of range`
  otherwise); floats with an exact integer value convert too (`3.0`), others
  fail with `number has no integer representation`.
- Strings convert to numbers as in arithmetic (`"10"`, `"0x10"`, `" 1.5 "`),
  and numbers to `String` as `tostring` does. `Bool` and `Nil` are strict:
  no truthiness.
- `Array(T)` and `Deque(T)` need a proper sequence: keys `1..n` and nothing
  else (`table is not a sequence`). `Tuple(...)` reads keys `1..n`;
  `NamedTuple(...)` reads its keys (missing ones are `nil`); `Hash(K, V)`
  converts every entry. Extra keys are ignored by tuples.
- A union (`Int32?`, `Int32 | String`) converts to the member that matches
  the Lua type exactly (`String` for a string, `Int64` for an integer, ...),
  else to the first member that accepts the value, trying number members
  first for numbers and last for other values.
- `Proc(*T, R)` wraps a Lua function or a table with `__call`; calling it
  converts the arguments with `to_lua` and the results to `R` (a `Tuple` for
  several results).
- Crystal integers that do not fit in an `Int64` (`UInt64::MAX`) and hash keys
  that are `nil` or NaN raise on the way in.

Failures raise `Lua::ConversionError` (a `Lua::Error`) naming the expected
type, the actual Lua type (or its `__name`) and where in nested data:

```crystal
lua.eval("return {1, 'x'}", as: Array(Int32))
# raises Lua::ConversionError: number expected, got string at [2]
```

A type takes part by defining both methods; raising `Lua::ConversionError`
from `from_lua` gives the standard error messages:

```crystal
record Money, cents : Int64 do
  def to_lua(state : Lua::State) : Lua::Value
    cents.to_lua(state)
  end

  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    new(Int64.from_lua(value, state))
  end
end
```

### Functions

A proc becomes a Lua function that converts its arguments to the parameter
types:

```crystal
lua["divmod"] = ->(a : Int64, b : Int64) { {a // b, a % b} }
lua.eval("return divmod(7, 2)", as: Tuple(Int64, Int64)) # => {3, 1}
lua.eval("divmod(7, 'x')")
# raises Lua::RuntimeError: [string "divmod(7, 'x')"]:1: bad argument #2 to 'divmod' (number expected, got string)
```

- A `Nil` result returns nothing, a `Tuple` several values, anything else one
  value.
- Missing arguments are `nil`, so they fail unless the parameter is nilable;
  extra arguments are ignored. A `Lua::Value` parameter takes any value.
- Bad arguments raise the standard `bad argument #n to 'name' (...)` Lua
  error, which `pcall` catches.
- An exception raised by the proc becomes a Lua error whose value is the
  exception message (no position), which `pcall` catches. Uncaught, it
  reaches the host as a `Lua::RuntimeError` whose `#cause` is the exception.

### Exposing classes

Objects of a class annotated with `@[Lua::Expose]` convert to userdata that
Lua code uses like the object:

```crystal
@[Lua::Expose]
class Counter
  property count = 0
  getter? done = false

  def add(n : Int32 = 1) : self
    @count += n
    self
  end

  @[Lua::Member(ignore: true)]
  def reset : Nil
    @count = 0
  end
end

counter = Counter.new
lua["c"] = counter
lua.eval("c:add():add(2); c.count = c.count * 10; return c.done") # => false
counter.count                                                     # => 30
lua["c", as: Counter].same?(counter)                              # => true
```

- Methods are the public instance methods the class declares or inherits
  from exposed ancestors, except those taking a block, operators,
  `initialize` and the methods every class has (`to_s`, `==`, `hash`, ...).
  Lua calls them with `obj:name(args)`; arguments convert as for procs.
- A getter of an instance variable (`getter`, `property`, `getter?`, minus the
  `?`) reads as a field, `obj.count`; a `name=` method makes it writable,
  `obj.count = 1`. Other fields cannot be assigned.
- `@[Lua::Member(name: "other")]` renames a member, `ignore: true` hides it,
  and `property: true` reads a method without arguments as a field. On
  `property` and `getter` the annotation goes on the instance variable line
  as usual.
- Default arguments may be omitted. Overloads are selected by argument count,
  then by the types the arguments convert to, in Crystal's overload order.
  Parameters need type restrictions; splats, double splats and free
  variables are compile errors (hide such methods with `ignore: true`).
- `tostring(obj)` calls `to_s`, `==` calls `==`, and the metatable's
  `__name` (used in error messages) is the class name. Each state builds one
  metatable per class, at first use. Each conversion makes a new userdata:
  two for the same object are `==` but different table keys.
- Subclasses of an exposed class convert with the members of their nearest
  exposed ancestor; annotate them to add their own. Generic classes work.
- Only public classes can be exposed; structs cannot (they are copied).

## Standard library

The basic functions are loaded: `assert`, `collectgarbage`, `error`,
`getmetatable`, `ipairs`, `load`, `next`, `pairs`, `pcall`, `print`, `rawequal`,
`rawget`, `rawlen`, `rawset`, `select`, `setmetatable`, `tonumber`,
`tostring`, `type`, `warn`, `xpcall`, `_G` and `_VERSION`.

The `coroutine`, `string`, `table` and `math` libraries are loaded in full,
including string patterns, `string.format`, `string.pack`/`unpack` and the
arithmetic coercion of numeric strings (`"10" + 1` is `11`). Strings have a
metatable, so `("x"):upper()` works. Coroutines yield across `pcall`,
metamethods and iterators, as in reference Lua.

The `debug` library is loaded on request (`Lua::Library::Debug`).

### Binary chunks

`string.dump` produces the same bytes as reference Lua 5.5 on a 64-bit
little-endian machine, and `load` and `State#load` accept binary chunks from
either implementation. A chunk dumped with `strip` set has no line numbers or
local names, so its errors read `?:?: ...`.

Like reference Lua, the loader checks the header but not the code: a
corrupted or crafted binary chunk can crash the process. Load binary chunks
only from trusted sources. When running untrusted Lua code, restrict its
`load` to text chunks:

```crystal
lua.eval(<<-LUA)
  local load = load
  _G.load = function(chunk, name, mode, ...)
    return load(chunk, name, "t", ...)
  end
LUA
```

Differences from the reference implementation:

- `dofile` and `loadfile` are absent: Lua code cannot read files.
- `collectgarbage` reports and stores its settings, but Crystal's collector
  does the work: `"collect"` and `"step"` run a full collection, `"count"`
  returns the heap in use in KiB, and the other options have no effect on collection.
- Weak tables (`__mode`) hold their keys and values strongly, and finalizers
  (`__gc`) never run.
- `print` writes to `STDOUT`; `warn` (after `warn("@on")`) writes to `STDERR`.
- `string.upper`, `string.lower` and the pattern character classes use the
  "C" locale.
- Each state seeds `math.random` from a secure random source; after
  `math.randomseed(x)` the sequence equals the reference implementation's.
- Functions written in Crystal have no upvalues for `debug.getupvalue`, and
  userdata have no user values (`debug.getuservalue` returns `nil`).
- Hooks set with `debug.sethook` belong to the coroutine, not to a registry
  table (`debug.getregistry()._HOOKKEY` does not exist).
- Tracebacks end at the outermost Lua call; they have no `[C]: in ?` line for
  the host program.
- `debug.debug` reads commands from `STDIN` and writes to `STDERR`.

The `utf8`, `io`, `os` and `package` libraries are not available yet.

## License

MIT. Lua is Copyright © 1994–2025 Lua.org, PUC-Rio.
