# lua-cr for agents

Crystal shard embedding Lua 5.5 (pure Crystal port, no C library). Namespace
`Lua`. Bytecode and error messages match reference Lua 5.5.1. Details live in
`guides/*.rst` (in a consuming project: `lib/lua-cr/guides/`).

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

## Command line

`shards build --release lua-cr` builds `bin/lua-cr`: the reference `lua` options
(`-e`, `-l [g=]mod`, `-v`, `-E`, `-W`, `--`, `-`, `script args`) without the
REPL. All libraries, host files, process environment; runs `LUA_INIT_5_5` or
`LUA_INIT`; `require` searches `LUA_PATH_5_5` or `LUA_PATH` (default
`./?.lua;./?/init.lua`). Errors print `lua-cr: message` and a traceback,
exit status 1; `os.exit(n)` exits with *n*.

## Entry points

- `Lua::State.new(libraries = Lua::Library::Sandbox)` — interpreter. Flags:
  `Base Coroutine Table String Math Debug Utf8 BinaryChunks Package Os Io
  Process`; `Sandbox` = all but `Debug`, `BinaryChunks` and `Process`;
  `All`; `None`. Not thread-safe; one fiber
  at a time.
- `#eval(source, chunkname = nil) : Lua::Value` — first result or `nil`.
- `#load(source : String | Bytes, chunkname = nil) : Lua::Function` — compile
  only; accepts binary chunks.
- `#call(function, *args) : Array(Lua::Value)` — any callable value.
- `#[](name)`, `#[]=(name, value)`, `#globals` — raw global access.
- `as: T` on `eval`/`call`/`[]` converts the result (`lua["x", as: Int32]`);
  `as: Tuple(A, B)` takes several results. `#[]=` and `#call` args take any
  convertible Crystal value.
- `#instruction_limit=`, `#time_limit=` — per-`eval`/`call` budgets; `nil`
  removes. Set from a proc mid-call, they apply to the rest of that call.
- `#call`/`#eval` inside a proc act like `lua_call`: same coroutine, shared
  limits and C stack, errors pass through (message handler and `__close`
  run first; `#cause` and `#traceback` kept).
- `#memory_limit=` — bytes all values of the state may take (estimate, may
  overshoot by 1/8); `nil` removes. Stays exceeded until the state holds
  less: free globals before the next call.
- `#stdout=`, `#stderr=`, `#stdin=` — any `IO` for `print`, warnings and
  `debug.debug`; default `STDOUT`, `STDERR`, `STDIN`.
- `#module_loader = ->(name : String) { source_or_nil }` or
  `#module_loader { |name| ... }` — where `require` gets Lua source for
  modules not in `package.preload`; `nil` removes. The source runs as chunk
  `"@name"`.
- `#file_system = Lua::FileSystem::Host.new(root = nil, read_only: false)`
  or `Lua::FileSystem::Memory.new({"a.lua" => "..."})` — files for `io`,
  `dofile`, `loadfile`, `os.remove`/`rename`/`tmpname`; `nil` (default)
  denies all (`Permission denied`).
- `#env` — `Hash(String, String)` `os.getenv` reads; empty by default.
- `Lua.type_name(value)`, `Lua.truthy?(value)`.

Chunk names: `"=name"` verbatim, `"@file.lua"` as file, else
`[string "..."]`. Guide: `guides/state.rst`, `guides/sandboxing.rst`.

## Values

`alias Lua::Value = Nil | Bool | Int64 | Float64 | Lua::Str | Lua::Table | Lua::Function | Lua::Userdata | Lua::Coroutine`

- Integers in a `Value` are `Int64`: write `10_i64` where a `Value` is
  required (`Table#[]=`); the converting API takes any integer.
- Strings are `Lua::Str`, never `String`: `results == ["x"]` is false;
  convert with `#to_s` or `as: String`.
- `Lua::Table` access is raw (no metamethods); `nil`/NaN keys raise
  `ArgumentError`.
- Identity checks (`should be`) need a cast: `value.as(Lua::Table)`.

Guide: `guides/values.rst`.

## Errors

All inherit `Lua::Error`; the state stays usable.

- `Lua::SyntaxError` — compile failure (`input:1: unexpected symbol near
  <eof>`), also malformed binary chunks.
- `Lua::RuntimeError` — `#value` (raised Lua value), `#message`,
  `#traceback` (`stack traceback:...`), `#cause` (Crystal exception from a
  proc).
- `Lua::LimitError < RuntimeError` — `instruction limit exceeded` /
  `time limit exceeded` / `memory limit exceeded`; `pcall` cannot catch it. Rescue it first.
- `Lua::ExitError < RuntimeError` — `os.exit` was called; `#code`.
  `pcall` cannot catch it.
- `Lua::ConversionError` — `number expected, got string at items[2].v`.

Guide: `guides/errors.rst`.

## Embedding

- Extension point: a type converts by defining
  `#to_lua(state : Lua::State) : Lua::Value` and
  `.from_lua(value : Lua::Value, state : Lua::State)`; raise
  `Lua::ConversionError.new(msg)` on bad input.
- Procs become functions: `lua["add"] = ->(a : Int64, b : Int64) { a + b }`.
  Bad args raise `bad argument #2 to 'add' (...)` in Lua.
- `@[Lua::Expose]` on a public class (not struct) makes objects userdata:
  `obj:method(args)`, getters as fields, `x=` makes them writable.
  `@[Lua::Member(name: "x")]`, `(ignore: true)`, `(property: true)`.
  Splat/double splat/free-var methods and unrestricted params are compile
  errors: ignore them. The class converts to a constructor table:
  `lua["Point"] = Point` then `Point.new(1, 2)` in Lua (nearest class's
  `initialize` overloads; `@ivar` params take the ivar's type; abstract
  classes do not compile).

Guides: `guides/embedding.rst` (conversion rules), `guides/exposing.rst`.

- Execution tier (`:nodoc:`, for shards such as lua-cr-jit): a
  `Lua::Engine` set as `State#engine` gets each Lua call at its start,
  returns to it, loop starts and back edges while no hook or limit is
  active; `Coroutine#execute_step` runs one instruction as the
  interpreter does, `Proto#engine_skip` throttles the hand-offs.
  Wrap an engine's own allocations (compiling) in
  `State#gc_uncounted { }` so `collectgarbage("count")` and the
  collector's pacing see only Lua's memory.
- Reusable CLI (`:nodoc:`): `require "lua-cr/lua/cli"`, set
  `Lua::CLI.banner` and `Lua::CLI.prepare`, then
  `exit Lua::CLI.run(ARGV)`.

## Gotchas

- `io.popen`, `os.execute` only with `Lua::Library::Process`. `io.read`
  on `#stdin` blocks beyond `time_limit`. `require` never reads files:
  `package.preload` or `module_loader`; `package.path`/`cpath` don't
  exist.
- `debug` only with `Lua::Library::Debug`.
- `memory_limit` ignores the Crystal objects behind userdata. Crystal
  library functions count as one instruction and are not interrupted by
  `time_limit`, except pattern matching (`find`, `match`, `gmatch`,
  `gsub`) and `table.sort`, which count their steps.
- Binary chunks are not verified, so `load` in Lua refuses them unless the
  state has `Lua::Library::BinaryChunks`: `attempt to load a binary chunk
  (binary chunks are disabled)`. `State#load` always accepts them.
- Collections only see values reachable from Lua: keep values held by
  Crystal in a global or table, or weak tables may drop them and `__gc` may
  run on them.
- `math.random` is seeded randomly per state; use `math.randomseed(n)` for
  reproducible runs.
- `print`, `io.write` → `#stdout`; `io.read` ← `#stdin`; `warn` →
  `#stderr`, off until `warn("@on")`.

Differences from reference Lua: `guides/standard_library.rst`.
