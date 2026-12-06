module Lua
  # Writer of binary chunks ('ldump.c'). The layout constants are shared with
  # `Undump` ('lundump.h').
  private class Dump
    # First bytes of every binary chunk ('LUA_SIGNATURE').
    SIGNATURE = "\eLua".to_slice
    # Major and minor version, one nibble each ('LUAC_VERSION').
    VERSION = 0x55_u8
    # The official format ('LUAC_FORMAT').
    FORMAT = 0_u8
    # Bytes that catch conversion errors ('LUAC_DATA').
    DATA = "\x19\x93\r\n\x1a\n".to_slice
    # Integer that checks the `int` and Lua integer formats ('LUAC_INT').
    CHECK_INT = -0x5678
    # Instruction that checks the instruction format ('LUAC_INST').
    CHECK_INST = 0x12345678_u32
    # Float that checks the Lua number format ('LUAC_NUM').
    CHECK_NUM = -370.5

    # Type tags of constants ('ttypetag').
    VNIL    = 0x00_u8
    VFALSE  = 0x01_u8
    VTRUE   = 0x11_u8
    VNUMINT = 0x03_u8
    VNUMFLT = 0x13_u8
    VSHRSTR = 0x04_u8
    VLNGSTR = 0x14_u8

    # Size of the buffer of `#dump_varint`: 7 bits per byte ('DIBS').
    private DIBS = (64 + 6) // 7

    @io = IO::Memory.new
    # Strings already written, with their 1-based indices ('h').
    @strings = {} of Str => UInt64

    # Creates a writer; with *strip* it leaves out the debug information.
    def initialize(@strip : Bool)
    end

    # Returns the binary chunk of the function whose prototype is *f*
    # ('luaU_dump').
    def dump(f : Proto) : Bytes
      dump_header
      dump_byte(f.upvalues.size)
      dump_function(f)
      @io.to_slice
    end

    private def dump_byte(x : Int) : Nil
      @io.write_byte(x.to_u8!)
    end

    private def dump_var(x : Int32 | UInt32 | Int64 | Float64) : Nil
      @io.write_bytes(x, IO::ByteFormat::SystemEndian)
    end

    # Writes zeros until the position is a multiple of *align* ('dumpAlign').
    private def dump_align(align : Int32) : Nil
      padding = align - @io.pos % align
      padding.times { @io.write_byte(0_u8) } if padding < align
    end

    # Writes *x* in MSB-first groups of 7 bits, the high bit marking all but
    # the last group ('dumpVarint').
    private def dump_varint(x : UInt64) : Nil
      buff = uninitialized UInt8[DIBS]
      n = 1
      buff[DIBS - 1] = (x & 0x7f).to_u8
      x >>= 7
      while x != 0
        n += 1
        buff[DIBS - n] = ((x & 0x7f) | 0x80).to_u8
        x >>= 7
      end
      @io.write(buff.to_slice[DIBS - n, n])
    end

    private def dump_int(x : Int32) : Nil
      dump_varint(x.to_u32!.to_u64)
    end

    # Writes *x* so that small values stay small: a non-negative x as 2x, a
    # negative x as -2x - 1 ('dumpInteger').
    private def dump_integer(x : Int64) : Nil
      u = x.to_u64!
      dump_varint(x >= 0 ? 2_u64 &* u : (2_u64 &* ~u) &+ 1)
    end

    # Writes *s* as its size plus one and its bytes with a terminating zero,
    # or, when it was already written, as a zero size and its index; `nil` is
    # index 0 ('dumpString').
    private def dump_string(s : Str?) : Nil
      if s.nil?
        dump_varint(0_u64)
        dump_varint(0_u64)
      elsif idx = @strings[s]?
        dump_varint(0_u64)
        dump_varint(idx)
      else
        dump_varint(s.bytesize.to_u64 + 1)
        @io.write(s.to_slice)
        @io.write_byte(0_u8)
        @strings[s] = @strings.size.to_u64 + 1
      end
    end

    private def dump_code(f : Proto) : Nil
      code = f.code
      dump_int(code.size)
      dump_align(sizeof(UInt32))
      @io.write(Slice.new(code.to_unsafe.as(UInt8*), code.size * sizeof(UInt32)))
    end

    private def dump_constants(f : Proto) : Nil
      dump_int(f.k.size)
      f.k.each do |o|
        case o
        when Float64
          dump_byte(VNUMFLT)
          dump_var(o)
        when Int64
          dump_byte(VNUMINT)
          dump_integer(o)
        when Str
          dump_byte(o.short? ? VSHRSTR : VLNGSTR)
          dump_string(o)
        when Bool
          dump_byte(o ? VTRUE : VFALSE)
        else
          dump_byte(VNIL)
        end
      end
    end

    private def dump_protos(f : Proto) : Nil
      dump_int(f.p.size)
      f.p.each { |p| dump_function(p) }
    end

    private def dump_upvalues(f : Proto) : Nil
      dump_int(f.upvalues.size)
      f.upvalues.each do |uv|
        dump_byte(uv.instack? ? 1 : 0)
        dump_byte(uv.idx)
        dump_byte(uv.kind)
      end
    end

    private def dump_debug(f : Proto) : Nil
      n = @strip ? 0 : f.lineinfo.size
      dump_int(n)
      @io.write(Slice.new(f.lineinfo.to_unsafe.as(UInt8*), n))
      n = @strip ? 0 : f.abslineinfo.size
      dump_int(n)
      if n > 0
        dump_align(sizeof(Int32))
        f.abslineinfo.each do |info|
          dump_var(info.pc)
          dump_var(info.line)
        end
      end
      n = @strip ? 0 : f.locvars.size
      dump_int(n)
      n.times do |i|
        var = f.locvars[i]
        dump_string(var.varname)
        dump_int(var.startpc)
        dump_int(var.endpc)
      end
      n = @strip ? 0 : f.upvalues.size
      dump_int(n)
      n.times { |i| dump_string(f.upvalues[i].name) }
    end

    private def dump_function(f : Proto) : Nil
      dump_int(f.linedefined)
      dump_int(f.lastlinedefined)
      dump_byte(f.numparams)
      dump_byte(f.flag)
      dump_byte(f.maxstacksize)
      dump_code(f)
      dump_constants(f)
      dump_upvalues(f)
      dump_protos(f)
      dump_string(@strip ? nil : f.source)
      dump_debug(f)
    end

    private def dump_header : Nil
      @io.write(SIGNATURE)
      dump_byte(VERSION)
      dump_byte(FORMAT)
      @io.write(DATA)
      dump_byte(sizeof(Int32))
      dump_var(CHECK_INT.to_i32)
      dump_byte(sizeof(UInt32))
      dump_var(CHECK_INST)
      dump_byte(sizeof(Int64))
      dump_var(CHECK_INT.to_i64)
      dump_byte(sizeof(Float64))
      dump_var(CHECK_NUM)
    end
  end
end
