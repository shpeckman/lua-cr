module Lua
  # Flags of `Proto#flag`.
  private module ProtoFlag
    # Function has hidden vararg arguments.
    VAHID = 1_u8
    # Function has a vararg table.
    VATAB = 2_u8
    # Prototype has parts in fixed memory; kept only for binary chunks.
    FIXED = 4_u8
  end

  # Kinds of variables (lparser.h); `UpvalDesc#kind` stores one of these.
  private module VarKind
    REG     = 0_u8 # regular local
    CONST   = 1_u8 # local constant
    VAVAR   = 2_u8 # vararg parameter
    TOCLOSE = 3_u8 # to-be-closed
    CTC     = 4_u8 # local compile-time constant
    GREG    = 5_u8 # regular global
    GCONST  = 6_u8 # global constant
  end

  # Description of an upvalue of a function prototype ('Upvaldesc').
  private class UpvalDesc
    property name : Str?
    # Whether the upvalue is in the enclosing function's stack (a register);
    # otherwise it is an upvalue of the enclosing function.
    property? instack : Bool
    property idx : UInt8
    property kind : UInt8

    def initialize(@name, @instack, @idx, @kind = VarKind::REG)
    end
  end

  # Description of a local variable, for debug information ('LocVar').
  private class LocVar
    property varname : Str
    property startpc : Int32
    property endpc : Int32

    def initialize(@varname, @startpc, @endpc = 0)
    end
  end

  # Absolute line of an instruction, stored every so often ('AbsLineInfo').
  private record AbsLineInfo, pc : Int32, line : Int32

  # A compiled Lua function ('Proto').
  private class Proto
    # Marks a relative line entry whose line is in `#abslineinfo`.
    ABSLINEINFO = -0x80_i8
    # Maximum number of relative entries between absolute ones.
    MAXIWTHABS = 128

    property numparams : UInt8 = 0_u8
    property flag : UInt8 = 0_u8
    property maxstacksize : UInt8 = 2_u8
    property k : Array(Value) = [] of Value
    property code : Array(UInt32) = [] of UInt32
    property p : Array(Proto) = [] of Proto
    property upvalues : Array(UpvalDesc) = [] of UpvalDesc
    property lineinfo : Array(Int8) = [] of Int8
    property abslineinfo : Array(AbsLineInfo) = [] of AbsLineInfo
    property locvars : Array(LocVar) = [] of LocVar
    property source : Str? = nil
    @chunk_id : String? = nil
    property linedefined : Int32 = 0
    property lastlinedefined : Int32 = 0
    # :nodoc:
    # How many more calls, returns and backward jumps the interpreter
    # runs without asking the execution engine (`Engine`); negative: never
    # asks, not even when a numeric `for` loop starts.
    property engine_skip : Int32 = 0

    # Returns the source formatted for messages ('luaO_chunkid'), or "?".
    def chunk_id : String
      @chunk_id ||= (source = @source) ? ChunkId.format(source) : "?"
    end

    def vararg? : Bool
      @flag & (ProtoFlag::VAHID | ProtoFlag::VATAB) != 0
    end

    # Returns the line of the instruction at *pc* ('luaG_getfuncline'), or
    # -1 when there is no line information.
    def line_at(pc : Int32) : Int32
      return -1 if @lineinfo.empty?
      basepc, baseline = base_line(pc)
      while basepc < pc
        basepc += 1
        baseline += @lineinfo[basepc]
      end
      baseline
    end

    # 'getbaseline': the closest absolute line before *pc*.
    private def base_line(pc : Int32) : {Int32, Int32}
      if @abslineinfo.empty? || pc < @abslineinfo[0].pc
        {-1, @linedefined}
      else
        i = (pc // MAXIWTHABS) - 1
        i = 0 if i < 0
        while i + 1 < @abslineinfo.size && pc >= @abslineinfo[i + 1].pc
          i += 1
        end
        {@abslineinfo[i].pc, @abslineinfo[i].line}
      end
    end

    # Returns the name of the *n*-th (1-based) local variable active at *pc*
    # ('luaF_getlocalname').
    def local_name(n : Int32, pc : Int32) : Str?
      @locvars.each do |var|
        break if var.startpc > pc
        if pc < var.endpc
          n -= 1
          return var.varname if n == 0
        end
      end
      nil
    end
  end
end
