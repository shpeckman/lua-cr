module Lua
  # Virtual machine instructions, in Lua 5.5 order (lopcodes.h).
  private enum OpCode : UInt8
    MOVE
    LOADI
    LOADF
    LOADK
    LOADKX
    LOADFALSE
    LFALSESKIP
    LOADTRUE
    LOADNIL
    GETUPVAL
    SETUPVAL
    GETTABUP
    GETTABLE
    GETI
    GETFIELD
    SETTABUP
    SETTABLE
    SETI
    SETFIELD
    NEWTABLE
    SELF
    ADDI
    ADDK
    SUBK
    MULK
    MODK
    POWK
    DIVK
    IDIVK
    BANDK
    BORK
    BXORK
    SHLI
    SHRI
    ADD
    SUB
    MUL
    MOD
    POW
    DIV
    IDIV
    BAND
    BOR
    BXOR
    SHL
    SHR
    MMBIN
    MMBINI
    MMBINK
    UNM
    BNOT
    NOT
    LEN
    CONCAT
    CLOSE
    TBC
    JMP
    EQ
    LT
    LE
    EQK
    EQI
    LTI
    LEI
    GTI
    GEI
    TEST
    TESTSET
    CALL
    TAILCALL
    RETURN
    RETURN0
    RETURN1
    FORLOOP
    FORPREP
    TFORPREP
    TFORCALL
    TFORLOOP
    SETLIST
    CLOSURE
    VARARG
    GETVARG
    ERRNNIL
    VARARGPREP
    EXTRAARG
  end

  # Instruction formats.
  private enum OpMode : UInt8
    IABC
    IvABC
    IABx
    IAsBx
    IAx
    IsJ
  end

  # Encoding and decoding of 32-bit instructions.
  #
  # Layout: op 7 bits at 0; A 8 at 7; k 1 at 15; B 8 at 16; C 8 at 24;
  # vB 6 at 16 and vC 10 at 22 (ivABC); Bx 17 at 15; Ax and sJ 25 at 7.
  private module Instr
    SIZE_OP =  7
    SIZE_A  =  8
    SIZE_B  =  8
    SIZE_C  =  8
    SIZE_VB =  6
    SIZE_VC = 10
    SIZE_BX = SIZE_C + SIZE_B + 1
    SIZE_AX = SIZE_BX + SIZE_A
    SIZE_SJ = SIZE_BX + SIZE_A

    POS_OP = 0
    POS_A  = POS_OP + SIZE_OP
    POS_K  = POS_A + SIZE_A
    POS_B  = POS_K + 1
    POS_VB = POS_K + 1
    POS_C  = POS_B + SIZE_B
    POS_VC = POS_VB + SIZE_VB
    POS_BX = POS_K
    POS_AX = POS_A
    POS_SJ = POS_A

    MAXARG_A  = (1 << SIZE_A) - 1
    MAXARG_B  = (1 << SIZE_B) - 1
    MAXARG_C  = (1 << SIZE_C) - 1
    MAXARG_VB = (1 << SIZE_VB) - 1
    MAXARG_VC = (1 << SIZE_VC) - 1
    MAXARG_BX = (1 << SIZE_BX) - 1
    MAXARG_AX = (1 << SIZE_AX) - 1
    MAXARG_SJ = (1 << SIZE_SJ) - 1

    OFFSET_SBX = MAXARG_BX >> 1
    OFFSET_SJ  = MAXARG_SJ >> 1
    OFFSET_SC  = MAXARG_C >> 1

    # Invalid register that fits in 8 bits.
    NO_REG = MAXARG_A

    # Number of list items to accumulate before a SETLIST instruction.
    LFIELDS_PER_FLUSH = 50

    # Mode bits per opcode: bits 0-2 format, 3 sets A, 4 is a test,
    # 5 uses top from previous instruction, 6 sets top, 7 is a metamethod call.
    OPMODES = StaticArray[
      0x08_u8, 0x0b_u8, 0x0b_u8, 0x0a_u8, 0x0a_u8, 0x08_u8, 0x08_u8, 0x08_u8,
      0x08_u8, 0x08_u8, 0x00_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x00_u8,
      0x00_u8, 0x00_u8, 0x00_u8, 0x09_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8,
      0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8,
      0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8,
      0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x80_u8, 0x80_u8,
      0x80_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x08_u8, 0x00_u8, 0x00_u8,
      0x05_u8, 0x10_u8, 0x10_u8, 0x10_u8, 0x10_u8, 0x10_u8, 0x10_u8, 0x10_u8,
      0x10_u8, 0x10_u8, 0x10_u8, 0x18_u8, 0x68_u8, 0x68_u8, 0x20_u8, 0x00_u8,
      0x00_u8, 0x0a_u8, 0x0a_u8, 0x02_u8, 0x00_u8, 0x0a_u8, 0x21_u8, 0x0a_u8,
      0x48_u8, 0x08_u8, 0x02_u8, 0x00_u8, 0x04_u8,
    ]

    @[AlwaysInline]
    def self.op(i : UInt32) : OpCode
      OpCode.new((i & 0x7f_u32).to_u8!)
    end

    @[AlwaysInline]
    def self.a(i : UInt32) : Int32
      ((i >> POS_A) & MAXARG_A).to_i32!
    end

    @[AlwaysInline]
    def self.b(i : UInt32) : Int32
      ((i >> POS_B) & MAXARG_B).to_i32!
    end

    @[AlwaysInline]
    def self.sb(i : UInt32) : Int32
      b(i) - OFFSET_SC
    end

    @[AlwaysInline]
    def self.c(i : UInt32) : Int32
      ((i >> POS_C) & MAXARG_C).to_i32!
    end

    @[AlwaysInline]
    def self.sc(i : UInt32) : Int32
      c(i) - OFFSET_SC
    end

    @[AlwaysInline]
    def self.vb(i : UInt32) : Int32
      ((i >> POS_VB) & MAXARG_VB).to_i32!
    end

    @[AlwaysInline]
    def self.vc(i : UInt32) : Int32
      ((i >> POS_VC) & MAXARG_VC).to_i32!
    end

    @[AlwaysInline]
    def self.k?(i : UInt32) : Bool
      (i >> POS_K) & 1_u32 != 0
    end

    @[AlwaysInline]
    def self.k(i : UInt32) : Int32
      ((i >> POS_K) & 1_u32).to_i32!
    end

    @[AlwaysInline]
    def self.bx(i : UInt32) : Int32
      ((i >> POS_BX) & MAXARG_BX).to_i32!
    end

    @[AlwaysInline]
    def self.sbx(i : UInt32) : Int32
      bx(i) - OFFSET_SBX
    end

    @[AlwaysInline]
    def self.ax(i : UInt32) : Int32
      ((i >> POS_AX) & MAXARG_AX).to_i32!
    end

    @[AlwaysInline]
    def self.sj(i : UInt32) : Int32
      ((i >> POS_SJ) & MAXARG_SJ).to_i32! - OFFSET_SJ
    end

    def self.abck(o : OpCode, a : Int32, b : Int32, c : Int32, k : Int32) : UInt32
      o.value.to_u32 | (a.to_u32! << POS_A) | (b.to_u32! << POS_B) | (c.to_u32! << POS_C) | (k.to_u32! << POS_K)
    end

    def self.vabck(o : OpCode, a : Int32, b : Int32, c : Int32, k : Int32) : UInt32
      o.value.to_u32 | (a.to_u32! << POS_A) | (b.to_u32! << POS_VB) | (c.to_u32! << POS_VC) | (k.to_u32! << POS_K)
    end

    def self.abx(o : OpCode, a : Int32, bx : Int32) : UInt32
      o.value.to_u32 | (a.to_u32! << POS_A) | (bx.to_u32! << POS_BX)
    end

    def self.asbx(o : OpCode, a : Int32, sbx : Int32) : UInt32
      abx(o, a, sbx + OFFSET_SBX)
    end

    def self.iax(o : OpCode, ax : Int32) : UInt32
      o.value.to_u32 | (ax.to_u32! << POS_AX)
    end

    def self.sj(o : OpCode, j : Int32, k : Int32) : UInt32
      o.value.to_u32 | ((j + OFFSET_SJ).to_u32! << POS_SJ) | (k.to_u32! << POS_K)
    end

    @[AlwaysInline]
    def self.set_op(i : UInt32, o : OpCode) : UInt32
      (i & ~0x7f_u32) | o.value.to_u32
    end

    @[AlwaysInline]
    def self.set_a(i : UInt32, v : Int32) : UInt32
      (i & ~(MAXARG_A.to_u32 << POS_A)) | (v.to_u32! << POS_A)
    end

    @[AlwaysInline]
    def self.set_b(i : UInt32, v : Int32) : UInt32
      (i & ~(MAXARG_B.to_u32 << POS_B)) | (v.to_u32! << POS_B)
    end

    @[AlwaysInline]
    def self.set_c(i : UInt32, v : Int32) : UInt32
      (i & ~(MAXARG_C.to_u32 << POS_C)) | (v.to_u32! << POS_C)
    end

    @[AlwaysInline]
    def self.set_k(i : UInt32, v : Int32) : UInt32
      (i & ~(1_u32 << POS_K)) | (v.to_u32! << POS_K)
    end

    @[AlwaysInline]
    def self.set_bx(i : UInt32, v : Int32) : UInt32
      (i & ~(MAXARG_BX.to_u32 << POS_BX)) | (v.to_u32! << POS_BX)
    end

    @[AlwaysInline]
    def self.set_sbx(i : UInt32, v : Int32) : UInt32
      set_bx(i, v + OFFSET_SBX)
    end

    @[AlwaysInline]
    def self.set_sj(i : UInt32, v : Int32) : UInt32
      (i & ~(MAXARG_SJ.to_u32 << POS_SJ)) | ((v + OFFSET_SJ).to_u32! << POS_SJ)
    end

    @[AlwaysInline]
    def self.mode(o : OpCode) : OpMode
      OpMode.new(OPMODES[o.value] & 7_u8)
    end

    @[AlwaysInline]
    def self.sets_a?(o : OpCode) : Bool
      OPMODES[o.value] & 0x08_u8 != 0
    end

    @[AlwaysInline]
    def self.test?(o : OpCode) : Bool
      OPMODES[o.value] & 0x10_u8 != 0
    end

    @[AlwaysInline]
    def self.mm?(o : OpCode) : Bool
      OPMODES[o.value] & 0x80_u8 != 0
    end

    # Whether *i* uses the top set by the previous instruction ('luaP_isIT').
    def self.uses_top?(i : UInt32) : Bool
      case o = op(i)
      when .setlist?    then vb(i) == 0
      when .varargprep? then true
      else                   OPMODES[o.value] & 0x20_u8 != 0 && b(i) == 0
      end
    end

    # Whether *i* sets top for the next instruction ('luaP_isOT').
    def self.sets_top?(i : UInt32) : Bool
      o = op(i)
      o.tailcall? || (OPMODES[o.value] & 0x40_u8 != 0 && c(i) == 0)
    end
  end
end
