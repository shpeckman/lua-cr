module Lua
  # Printable descriptions of chunk names ('luaO_chunkid').
  private module ChunkId
    # Maximum size of a description, including the terminating byte of C ('LUA_IDSIZE').
    IDSIZE = 60

    private RETS = "..."
    private PRE  = "[string \""
    private POS  = "\"]"

    # Returns the description of the chunk named *source*, as used in messages.
    def self.format(source : Str) : String
      src = source.to_slice
      bufflen = IDSIZE
      s = String.build(IDSIZE) do |io|
        if src.size > 0 && src[0] == '='.ord
          if src.size <= bufflen
            io.write(src[1..])
          else
            io.write(src[1, bufflen - 1])
          end
        elsif src.size > 0 && src[0] == '@'.ord
          if src.size <= bufflen
            io.write(src[1..])
          else
            io << RETS
            bufflen -= RETS.bytesize
            io.write(src[src.size - bufflen + 1, bufflen - 1])
          end
        else
          nl = src.index('\n'.ord.to_u8)
          io << PRE
          bufflen -= PRE.bytesize + RETS.bytesize + POS.bytesize + 1
          len = src.size
          if len < bufflen && nl.nil?
            io.write(src)
          else
            len = nl if nl
            len = bufflen if len > bufflen
            io.write(src[0, len])
            io << RETS
          end
          io << POS
        end
      end
      (nul = s.byte_index(0_u8)) ? s.byte_slice(0, nul) : s
    end
  end
end
