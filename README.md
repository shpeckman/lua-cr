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

Requires Crystal 1.22 or later.

## Usage

```crystal
lua = Lua::State.new
lua.eval("return 6 * 7") # => 42

lua["add"] = ->(a : Int64, b : Int64) { a + b }
lua["limit"] = 10
lua.eval("return add(limit, 1)", as: Int32) # => 11

begin
  lua.eval("return nil + 1", "=input")
rescue ex : Lua::RuntimeError
  ex.message # => "input:1: attempt to perform arithmetic on a nil value"
end
```

## Command line

`shards build --release lua-cr` builds `bin/lua-cr`, a standalone interpreter that
takes the options of the reference `lua` except its interactive mode:

```sh
bin/lua-cr [-e stat] [-l [g=]mod] [-v] [-E] [-W] [script [args]]
```

It opens every library, reads and writes the host's files, reads the
process environment, runs `LUA_INIT_5_5` or `LUA_INIT` and finds modules
through `LUA_PATH_5_5` or `LUA_PATH` (default `./?.lua;./?/init.lua`);
`-E` ignores those variables.

## Performance

Measurements of each release against Lua 5.5.1 and LuaJIT live in
`bench/results/`; `bench/README.md` describes the benchmarks and how to
run and profile them.

## Guides

- [The state](guides/state.rst): running code, globals and chunk names.
- [Values](guides/values.rst): `Lua::Value`, strings, tables and userdata.
- [Errors](guides/errors.rst): syntax, runtime, limit and conversion errors,
  and tracebacks.
- [Sandboxing](guides/sandboxing.rst): choosing libraries, memory and
  execution limits and untrusted code.
- [Embedding](guides/embedding.rst): converting values both ways, custom
  types and Crystal functions.
- [Exposing classes](guides/exposing.rst): Crystal objects as userdata with
  methods, fields and constructors.
- [Standard library](guides/standard_library.rst): available libraries,
  binary chunks and differences from reference Lua.

## Caveats

- A state is not thread-safe: use it from one fiber at a time.
- The default libraries exclude `debug` and the commands of `io.popen`
  and `os.execute`; files come only from `State#file_system=`, `os.getenv`
  reads `State#env`, and `require` finds modules only in `package.preload`
  and through `State#module_loader=`.
- Binary chunks are not verified, so `load` in Lua refuses them unless the
  state has `Lua::Library::BinaryChunks`; `State#load` always accepts them.
- The collector only sees values reachable from Lua: a value held only by
  Crystal code can be cleared from weak tables, and its `__gc` can run.

## License

MIT. Lua is Copyright © 1994–2025 Lua.org, PUC-Rio.
