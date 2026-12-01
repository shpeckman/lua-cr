module Lua
  # Loader of binary chunks ('lundump.c').
  #
  # Like C Lua, it checks the header and that the input is long enough, but
  # not that the code is valid.
  private class Undump
    # Name of the chunk in error messages.
    @name : String
    # Current piece of input and the position in it; the signature byte was
    # read.
    @pos = 1
    # Position from the beginning of the chunk, for alignment.
    @offset = 1_i64
    # Strings loaded so far, by index - 1, for reuse ('h').
    @strings = [] of Str

    # Creates a loader of the binary chunk named *chunkname* whose bytes are
    # *buf*, starting with the signature byte, followed by the pieces
    # *reader* returns ('luaU_undump').
    def initialize(@buf : Bytes, chunkname : Str, @reader : Proc(Bytes?)?)
      name = chunkname.to_slice
      if nul = name.index(0_u8)
        name = name[0, nul]
      end
      @name = if name.size > 0 && (name[0] == '@'.ord || name[0] == '='.ord)
                String.new(name[1..])
              elsif name.size > 0 && name[0] == Dump::SIGNATURE[0]
                "binary string"
              else
                String.new(name)
              end
    end

    # Returns the main function of the chunk, its upvalues not yet created.
    # Raises `SyntaxError` when the chunk is malformed.
    def load : Closure
      check_header
      nupvalues = load_byte
      f = Proto.new
      load_function(f)
      error("corrupted chunk") if nupvalues != f.upvalues.size
      Closure.new(f)
    end

    private def error(why : String) : NoReturn
      raise SyntaxError.new("#{@name}: bad binary format (#{why})")
    end

    # Makes the next piece of input current; returns `false` at the end of
    # the input ('luaZ_fill').
    private def fill : Bool
      reader = @reader || return false
      piece = reader.call
      return false if piece.nil? || piece.empty?
      @buf = piece
      @pos = 0
      true
    end

    # Returns the next *size* bytes, read across pieces ('loadBlock').
    private def load_block(size : Int64) : Bytes
      if size <= @buf.size - @pos
        block = @buf[@pos, size.to_i32]
        @pos += size.to_i32
      else
        error("truncated chunk") unless @reader
        io = IO::Memory.new
        need = size
        loop do
          take = Math.min(need, (@buf.size - @pos).to_i64).to_i32
          io.write(@buf[@pos, take])
          @pos += take
          need -= take
          break if need == 0
          error("truncated chunk") unless fill
        end
        block = io.to_slice
      end
      @offset += size
      block
    end

    # Skips the padding up to a multiple of *align* ('loadAlign').
    private def load_align(align : Int32) : Nil
      padding = align - @offset % align
      load_block(padding) if padding < align
    end

    private def load_byte : UInt8
      error("truncated chunk") if @pos == @buf.size && !fill
      b = @buf.unsafe_fetch(@pos)
      @pos += 1
      @offset += 1
      b
    end

    # Reads an MSB-first varint, failing if it exceeds *limit* ('loadVarint').
    private def load_varint(limit : UInt64) : UInt64
      x = 0_u64
      limit >>= 7
      loop do
        b = load_byte
        error("integer overflow") if x > limit
        x = (x << 7) | (b & 0x7f)
        break if b & 0x80 == 0
      end
      x
    end

    private def load_size : Int64
      load_varint(Int64::MAX.to_u64).to_i64
    end

    private def load_int : Int32
      load_varint(Int32::MAX.to_u64).to_i32
    end

    private def load_var(type : T.class) : T forall T
      IO::ByteFormat::SystemEndian.decode(type, load_block(sizeof(T).to_i64))
    end

    # Decodes the signed integer coding of `Dump` ('loadInteger').
    private def load_integer : Int64
      cx = load_varint(UInt64::MAX)
      cx & 1 != 0 ? (~(cx >> 1)).to_i64! : (cx >> 1).to_i64!
    end

    # Reads a string written by `Dump`, which may be `nil` or a string loaded
    # before ('loadString').
    private def load_string : Str?
      size = load_size
      if size == 0
        idx = load_varint(UInt64::MAX)
        return nil if idx == 0
        error("invalid string index") if idx > @strings.size
        return @strings[idx - 1]
      end
      size -= 1
      s = Str.new(load_block(size + 1)[0, size.to_i32])
      @strings << s
      s
    end

    # Returns a capacity for an array of *n* elements read from the input,
    # bounded by the bytes at hand (each element takes at least one byte).
    private def capacity(n : Int32) : Int32
      Math.min(n, @buf.size - @pos)
    end

    private def load_code(f : Proto) : Nil
      n = load_int
      load_align(sizeof(UInt32))
      bytes = load_block(n.to_i64 * sizeof(UInt32))
      code = Array(UInt32).new(n, 0_u32)
      bytes.copy_to(code.to_unsafe.as(UInt8*), bytes.size)
      f.code = code
    end

    private def load_constants(f : Proto) : Nil
      n = load_int
      k = Array(Value).new(capacity(n))
      n.times do
        k << case load_byte
        when Dump::VNIL    then nil
        when Dump::VFALSE  then false
        when Dump::VTRUE   then true
        when Dump::VNUMFLT then load_var(Float64)
        when Dump::VNUMINT then load_integer
        when Dump::VSHRSTR, Dump::VLNGSTR
          load_string || error("bad format for constant string")
        else
          error("invalid constant")
        end
      end
      f.k = k
    end

    private def load_protos(f : Proto) : Nil
      n = load_int
      protos = Array(Proto).new(capacity(n))
      f.p = protos
      n.times do
        p = Proto.new
        protos << p
        load_function(p)
      end
    end

    private def load_upvalues(f : Proto) : Nil
      n = load_int
      upvalues = Array(UpvalDesc).new(capacity(n))
      n.times do
        instack = load_byte != 0
        idx = load_byte
        upvalues << UpvalDesc.new(nil, instack, idx, load_byte)
      end
      f.upvalues = upvalues
    end

    private def load_debug(f : Proto) : Nil
      n = load_int
      bytes = load_block(n.to_i64)
      f.lineinfo = Array(Int8).new(n) { |i| bytes.unsafe_fetch(i).to_i8! }
      n = load_int
      if n > 0
        load_align(sizeof(Int32))
        bytes = load_block(n.to_i64 * sizeof(AbsLineInfo))
        f.abslineinfo = Array(AbsLineInfo).new(n) do |i|
          pc = IO::ByteFormat::SystemEndian.decode(Int32, bytes[i * 8, 4])
          line = IO::ByteFormat::SystemEndian.decode(Int32, bytes[i * 8 + 4, 4])
          AbsLineInfo.new(pc, line)
        end
      end
      n = load_int
      locvars = Array(LocVar).new(capacity(n))
      n.times do
        varname = load_string || Str.new(Bytes.empty)
        startpc = load_int
        locvars << LocVar.new(varname, startpc, load_int)
      end
      f.locvars = locvars
      n = load_int
      n = f.upvalues.size if n != 0
      n.times { |i| f.upvalues[i].name = load_string }
    end

    private def load_function(f : Proto) : Nil
      f.linedefined = load_int
      f.lastlinedefined = load_int
      f.numparams = load_byte
      f.flag = load_byte & ~ProtoFlag::FIXED
      f.maxstacksize = load_byte
      load_code(f)
      load_constants(f)
      load_upvalues(f)
      load_protos(f)
      f.source = load_string
      load_debug(f)
    end

    private def check_literal(s : Bytes, msg : String) : Nil
      error(msg) if load_block(s.size.to_i64) != s
    end

    private def check_num(value : T, tname : String) : Nil forall T
      error("#{tname} size mismatch") if load_byte != sizeof(T)
      error("#{tname} format mismatch") if load_var(T) != value
    end

    private def check_header : Nil
      check_literal(Dump::SIGNATURE[1..], "not a binary chunk")
      error("version mismatch") if load_byte != Dump::VERSION
      error("format mismatch") if load_byte != Dump::FORMAT
      check_literal(Dump::DATA, "corrupted chunk")
      check_num(Dump::CHECK_INT.to_i32, "int")
      check_num(Dump::CHECK_INST, "instruction")
      check_num(Dump::CHECK_INT.to_i64, "Lua integer")
      check_num(Dump::CHECK_NUM, "Lua number")
    end
  end
end
