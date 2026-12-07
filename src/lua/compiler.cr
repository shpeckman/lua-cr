require "./value"
require "./str"
require "./numbers"
require "./bytecode/opcodes"
require "./bytecode/proto"
require "./chunk_id"
require "./compiler/code"
require "./compiler/lexer"
require "./compiler/parser"

module Lua
  # Translator of Lua source code into function prototypes.
  private module Compiler
    # Returns the prototype of the main function of the chunk named
    # *chunkname* whose text is *source* followed by the pieces *reader*
    # returns until it returns `nil` or an empty piece. Nested constructs
    # count toward the C calls of *co*, the running coroutine.
    #
    # Raises `SyntaxError` when the text is not valid Lua.
    def self.compile(source : Bytes, chunkname : Str, co : Coroutine, reader : Proc(Bytes?)? = nil) : Proto
      Parser.parse(source, chunkname, co, reader)
    end
  end
end
