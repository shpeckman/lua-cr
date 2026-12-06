# Changelog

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
