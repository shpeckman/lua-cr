require "./lua/value"
require "./lua/str"
require "./lua/numbers"
require "./lua/runtime/call_info"
require "./lua/runtime/engine"
require "./lua/error"
require "./lua/bytecode/opcodes"
require "./lua/bytecode/proto"
require "./lua/table"
require "./lua/function"
require "./lua/runtime/tm"
require "./lua/runtime/coroutine"
require "./lua/runtime/debug"
require "./lua/runtime/debug_info"
require "./lua/runtime/hook"
require "./lua/runtime/vm"
require "./lua/runtime/api"
require "./lua/compiler"
require "./lua/bytecode/dump"
require "./lua/bytecode/undump"
require "./lua/file_system"
require "./lua/state"
require "./lua/bridge/convert"
require "./lua/bridge/callable"
require "./lua/bridge/expose"
require "./lua/state_api"
require "./lua/gc"
require "./lua/lib/base"
require "./lua/lib/package"
require "./lua/lib/coroutine"
require "./lua/lib/table"
require "./lua/lib/io"
require "./lua/lib/os"
require "./lua/lib/string"
require "./lua/lib/string/pattern"
require "./lua/lib/string/format"
require "./lua/lib/string/pack"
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
