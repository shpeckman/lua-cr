require "benchmark"
require "../src/lua-cr"

# Compiles *source* once in a fresh state and returns a block that runs it.
def lua_job(source : String) : Proc(Nil)
  lua = Lua::State.new
  fn = lua.load(source, "=bench")
  -> { lua.call(fn); nil }
end

# Returns the heap growth in bytes caused by running *source* and keeping
# its result alive.
def lua_heap_growth(source : String) : Int64
  lua = Lua::State.new
  GC.collect
  before = GC.stats.heap_size.to_i64 - GC.stats.free_bytes.to_i64
  lua["keep"] = lua.eval(source)
  GC.collect
  after = GC.stats.heap_size.to_i64 - GC.stats.free_bytes.to_i64
  lua["keep"] = nil
  after - before
end
