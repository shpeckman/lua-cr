require "spec"
require "../src/lua-cr"

# Libraries of a sandbox whose `load` accepts binary chunks.
BINARY = Lua::Library::Sandbox | Lua::Library::BinaryChunks

alias Plain = Bool | Int64 | Float64 | String | Lua::Table | Lua::Function | Lua::Userdata | Lua::Coroutine?

# Converts Lua strings in *values* to Crystal strings for easy comparison.
def plain(values : Array(Lua::Value)) : Array(Plain)
  values.map { |v| v.is_a?(Lua::Str) ? v.to_s : v.as(Plain) }
end

# Runs *source* in a fresh state with *libraries* and returns all results.
def run(source : String, libraries = Lua::Library::Sandbox) : Array(Plain)
  lua = Lua::State.new(libraries)
  plain(lua.call(lua.load(source, "=spec")))
end

# Runs *source* and returns the message of the `Lua::RuntimeError` it raises.
def run_error(source : String, libraries = Lua::Library::Sandbox) : String
  expect_raises(Lua::RuntimeError) { run(source, libraries) }.message.to_s
end
