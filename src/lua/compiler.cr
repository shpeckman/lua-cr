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
    # returns until it returns `nil` or an empty piece.
    #
    # Raises `SyntaxError` when the text is not valid Lua.
    def self.compile(source : Bytes, chunkname : Str, reader : Proc(Bytes?)? = nil) : Proto
      Parser.parse(source, chunkname, reader)
    end
  end
end
