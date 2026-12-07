require "./lua/value"
require "./lua/str"
require "./lua/numbers"
require "./lua/call_info"
require "./lua/error"
require "./lua/opcodes"
require "./lua/proto"
require "./lua/table"
require "./lua/function"
require "./lua/tm"
require "./lua/coroutine"
require "./lua/debug"
require "./lua/debug_info"
require "./lua/hook"
require "./lua/vm"
require "./lua/api"
require "./lua/compiler"
require "./lua/dump"
require "./lua/undump"
require "./lua/state"
require "./lua/convert"
require "./lua/callable"
require "./lua/expose"
require "./lua/state_api"
require "./lua/gc"
require "./lua/memory"
require "./lua/lib/base"
require "./lua/lib/coroutine"
require "./lua/lib/table"
require "./lua/lib/string"
require "./lua/lib/math"
require "./lua/lib/debug"
require "./lua/lib/utf8"

# Lua 5.5, ported to Crystal, for embedding Lua in Crystal programs.
#
# ```
# require "lua-cr"
#
# lua = Lua::State.new
# lua.eval("x = 6 * 7")
# lua["x"] # => 42
# ```
module Lua
end
