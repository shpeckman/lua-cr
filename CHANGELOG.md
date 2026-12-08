# Changelog

## Unreleased

### Added

- An exposed class converts to a table whose `new` calls its constructors:
  `lua["Point"] = Point; lua.eval("return Point.new(1, 2)")`.
- `State#gc_uncounted` (for engines) leaves memory an engine allocates for
  itself out of `collectgarbage("count")` and the collector's pacing.

### Changed

- A table filled as a list doubles its array part when a key extends it by
  one, without counting its keys first: storage runs 28% faster.

## 0.1.22 (2026-12-08)

### Added

- Benchmark results of 0.1.21 in `bench/results/0.1.21.json`, the first
  from three builds.
- Extension point for a second execution tier such as a JIT compiler
  (`:nodoc:`): `State#engine` takes a `Lua::Engine`, which the
  interpreter hands each Lua call at its start, at returns to it and at
  loop starts and back edges while no hook or execution limit is active;
  `Coroutine#execute_step` runs one instruction, `Proto#engine_skip`
  throttles the hand-offs. Without an engine the interpreter runs as
  before.
- `Lua::CLI` lives in `src/lua/cli.cr` so other shards can reuse the
  standalone interpreter; `CLI.banner` and `CLI.prepare` (`:nodoc:`) set
  its `-v` name and prepare its state.
- `LUA_TESTS_LIMIT` sets the instruction limit of `make official`; 0 runs
  without one.

## 0.1.21 (2026-12-08)

### Added

- Benchmark results of 0.1.20 in `bench/results/0.1.20.json`.

### Changed

- `make bench`, `bench-compare` and `bench-release` run every benchmark on
  three builds of lua-cr from different directories and keep the fastest
  (`BUILDS` sets the number): code placement alone moved tight loops by up
  to 15 % between builds, which made 0.1.20 look 2.5 % slower than 0.1.19.

## 0.1.20 (2026-12-08)

### Added

- Benchmark results of 0.1.19 in `bench/results/0.1.19.json`.

### Changed

- Fewer allocations: growing a table no longer allocates, and a table
  object takes 64 bytes instead of 80 (Havlak allocates 19% less).

### Fixed

- `collectgarbage("count")` no longer jumps by kilobytes after a single
  small allocation; the official `gc.lua` test failed now and then since
  0.1.19.

## 0.1.19 (2026-12-08)

### Changed

- Faster table access with constant string keys: a state shares one string
  object among equal short constants of loaded chunks and the names of
  globals and library fields (Richards 10% and Json 9% faster).

## 0.1.18 (2026-12-07)

### Added

- Benchmark results of 0.1.17 in `bench/results/0.1.17.json`.

## 0.1.17 (2026-12-07)

### Added

- `lua-cr` takes `-eSTAT`, `-lMOD`, `-l g=mod`, `-E`, `LUA_INIT_5_5` and
  `LUA_INIT`, like the reference `lua`.

### Changed

- `error` and `assert` caught by a `pcall` or `xpcall` up the same call
  chain no longer unwind through a Crystal exception: about 20 times
  faster, now on par with Lua 5.5.1.
- Error positions reuse the formatted chunk name of each function, and new
  strings from `..`, `string.rep` and error messages skip zero-filling
  their buffer.
- Coroutines allocate their list of to-be-closed variables on first use.

### Fixed

- `lua-cr` reports errors like the reference `lua`: through `__tostring`,
  `(error object is a nil value)` for `error()`, and tracebacks that end
  in `[C]: in ?` rather than `(...tail calls...)`.
- Modules `lua-cr` finds through `LUA_PATH` load as `@./mod.lua` and get
  the file name as second argument; a missing module lists the files
  tried.
- Benchmarks: binaries rebuild after any change under `src/`, build
  targets create `bin/`, `bench-compare` picks the newest result by
  version number, and lua-cr is timed by processor time, as the
  references are.

## 0.1.16 (2026-12-07)

### Added

- `lua-cr` executable target: a standalone interpreter with the options
  of the reference `lua`, without the REPL.
- Benchmarks: Are We Fast Yet, a Benchmarks Game subset, library and
  embedding micro benchmarks, run in separate pinned processes with
  median, spread, allocation and collector figures and ratios to Lua 5.5.1
  and LuaJIT; `make bench`, `bench-ref`, `bench-release`, `bench-compare`
  and `bench-sizes`, results per release in `bench/results/`.
- Profiling targets: `make profile-cpu` (perf), `profile-alloc`
  (heaptrack on a build without collector), `profile-gc` (collector
  trace summary) and `profile-pages` (massif).

### Removed

- `bench/bench_helper.cr` and `bench/lua/array_bench.cr`, replaced by the
  `tables` benchmark and `make bench-sizes`.

## 0.1.15 (2026-12-07)

### Added

- The `io` library, in the sandbox: the standard files read and write
  the streams of the state, other files come from `State#file_system=`.
- `Lua::FileSystem` with `FileSystem::Host` (optionally confined to a
  root directory and read only) and `FileSystem::Memory`; without one,
  files fail to open with `Permission denied`.
- `dofile`, `loadfile`, `os.remove`, `os.rename`, `os.tmpname`,
  `os.getenv` (over `State#env`), `os.setlocale` (the "C" locale) and
  `os.exit`, which raises `Lua::ExitError` that `pcall` cannot catch.
- `Lua::Library::Process`, opt-in: `io.popen` and `os.execute`.
- The official suite runs `files.lua`.

## 0.1.14 (2026-12-07)

### Fixed

- `State#call` and `#eval` from a proc run in the coroutine that called
  the proc, as `lua_call` does: `coroutine.running`, `status`,
  `isyieldable` and `close`, hooks, `debug.getinfo`, `getlocal`,
  tracebacks and `error` levels see that coroutine, not the main one.
- Errors pass through nested calls from Crystal without being caught:
  the message handler of `xpcall` runs before `__close` methods and sees
  the whole stack, and `RuntimeError#cause` and `#traceback` survive any
  number of nested calls, also from `__close` methods and hooks.
- Nested calls, coroutines and the parser share one C stack budget:
  deep recursion through procs, coroutines or `load` readers raises
  `C stack overflow` instead of crashing the process.
- `instruction_limit=`, `time_limit=` and `memory_limit=` set from a
  proc take effect for the rest of the running call, and a limit error a
  proc rescued no longer fails the calls that follow.

## 0.1.13 (2026-12-07)

### Added

- `State#stdout=`, `#stderr=` and `#stdin=` redirect `print`, warnings
  and `debug.debug` to any `IO`.

### Changed

- `table.sort` counts its comparisons against `instruction_limit` and
  checks `time_limit`.
- Storing into an empty slot of a table's array part takes the fast
  path when the table has no `__newindex`; filling an array is up to
  twice as fast. Lua function calls are about 5% faster.

## 0.1.12 (2026-12-07)

### Added

- `require` and `package` (`Library::Package`, in `Sandbox`): modules come
  from `package.preload` and from `State#module_loader=`, which returns
  their Lua source; no file access.
- `os.clock`, `os.date`, `os.difftime` and `os.time` (`Library::Os`, in
  `Sandbox`).

### Changed

- Pattern matching (`string.find`, `match`, `gmatch`, `gsub`) counts its
  steps against `instruction_limit` and checks `time_limit`, so a slow
  pattern can no longer outrun the limits.
- A limit exceeded inside a `pcall` that ends the call now raises
  `LimitError` even when the chunk returns normally.
- Collections free the unused part of coroutine stacks.

## 0.1.10 (2026-12-07)

### Added

- Weak tables (`__mode` with `k`, `v` or both, ephemerons included) and
  finalizers (`__gc`, called newest first, errors reported as warnings).
  Collections are full; they start from `collectgarbage` or automatically
  after table, closure and concatenation allocations, and are skipped
  while stopped.
- The official `gc.lua` and `gengc.lua` tests run in `make official`.

### Changed

- `collectgarbage("count")` estimates the Lua values in use instead of
  reporting the Crystal heap; `collectgarbage` fails inside a finalizer.

## 0.1.9 (2026-12-07)

### Changed

- `load` in Lua refuses binary chunks, whatever its mode, unless the state
  has the new `Lua::Library::BinaryChunks` flag, which `Sandbox` leaves out.
  `State#load` still accepts them.

## 0.1.8 (2026-12-07)

### Added

- Memory limit (`State#memory_limit=`): a call during which the values
  reachable from the state grow past the limit raises `Lua::LimitError`
  with `memory limit exceeded`.

## 0.1.7 (2026-12-07)

### Added

- The `utf8` library, opened by the new `Lua::Library::Utf8` flag and
  included in `Sandbox`. The official suite runs `utf8.lua`.

## 0.1.6 (2026-12-07)

### Changed

- CI runs the official Lua 5.5.1 test suite (`make official`) and ameba
  (`make lint`) on the latest Crystal release.
- ameba is a development dependency: `make lint` installs and builds it
  into `bin/ameba`.

## 0.1.4 (2026-12-07)

### Changed

- `make official` verifies the downloaded test suite against its published
  SHA-256 and never leaves a partial download behind.
- The official suite run checks what `calls.lua`, `locals.lua`,
  `events.lua` and `verybig.lua` return, fails when a test reaches
  `os.exit`, runs `big.lua` outside soft mode, and includes the checks
  the suite marks non-portable (`%a` of infinities and NaN, `0^-n`,
  `math.fmod` with infinities).
- The standard library guide says that `debug.upvalueid` and the `nups`
  field of `debug.getinfo` see no upvalues in Crystal functions.

## 0.1.3 (2026-12-07)

### Added

- `make official` downloads the official Lua 5.5.1 test suite and runs 23
  of its files, from source and as `string.dump` round trips.
- The standard library guide notes that there is no light userdata.

## 0.1.2 (2026-12-06)

### Changed

- Table array parts use Lua 5.5's compact layout (8-byte payload plus a
  1-byte tag per slot instead of a 16-byte value): about 44% less memory
  for array-like tables.

## 0.1.0 (2026-12-02)

### Added

- Lua 5.5 ported to pure Crystal: compiler, VM, coroutines and the `base`,
  `coroutine`, `string`, `table`, `math` and `debug` libraries. Bytecode,
  `string.dump` output and error messages match reference Lua 5.5.1.
- `Lua::State` with selectable libraries (`Lua::Library`), `#eval`, `#load`,
  `#call` and global access.
- Instruction and time limits (`State#instruction_limit=`,
  `State#time_limit=`) raising `Lua::LimitError`.
- Conversions between Crystal and Lua values (`as:` on `#eval`, `#call` and
  `#[]`), Crystal procs as Lua functions, and `@[Lua::Expose]` classes as
  userdata.
