module Lua
  # Thread and call statuses ('LUA_OK' ... 'LUA_ERRERR').
  private enum Status : UInt8
    OK
    YIELD
    ERRRUN
    ERRSYNTAX
    ERRMEM
    ERRERR
    # Close to-be-closed variables keeping the stack top ('CLOSEKTOP').
    CLOSEKTOP

    def error? : Bool
      self > YIELD && self != CLOSEKTOP
    end
  end

  # Bits of `CallInfo#callstatus` ('CIST_*').
  private module CIST
    NRESULTS  = 0xff_u32
    CCMT      =        8
    MAX_CCMT  = 0xf_u32 << CCMT
    RECST     = 12
    C         = 1_u32 << (RECST + 3)
    FRESH     = C << 1
    CLSRET    = FRESH << 1
    TBC       = CLSRET << 1
    OAH       = TBC << 1
    HOOKED    = OAH << 1
    YPCALL    = HOOKED << 1
    TAIL      = YPCALL << 1
    HOOKYIELD = TAIL << 1
    FIN       = HOOKYIELD << 1
  end

  # Information about one active function call ('CallInfo').
  private class CallInfo
    # Stack index of the called function.
    property func : Int32 = 0
    # Stack limit of the call.
    property top : Int32 = 0
    getter previous : CallInfo?
    property next : CallInfo? = nil
    property callstatus : UInt32 = 0_u32

    # Lua calls: index of the next instruction and number of extra
    # (vararg) arguments.
    property savedpc : Int32 = 0
    property nextraargs : Int32 = 0

    # Native calls: continuation, its context and the saved error handler.
    property k : Continuation? = nil
    property ctx : Int64 = 0_i64
    property old_errfunc : Int32 = 0

    # Index of the function a yieldable protected call runs, the number of
    # values yielded or the number of values returned ('u2').
    property u2 : Int32 = 0

    def initialize(@previous : CallInfo? = nil)
    end

    # Returns the previous call; only the base call has none.
    @[AlwaysInline]
    def prev : CallInfo
      @previous.not_nil! # ameba:disable Lint/NotNil
    end

    @[AlwaysInline]
    def lua? : Bool
      @callstatus & CIST::C == 0
    end

    # Number of results the caller wants, or -1 for all ('get_nresults').
    @[AlwaysInline]
    def nresults : Int32
      (@callstatus & CIST::NRESULTS).to_i32 - 1
    end

    # Status of an error being recovered in this call ('getcistrecst').
    def recover_status : Status
      Status.new(((@callstatus >> CIST::RECST) & 7).to_u8)
    end

    def recover_status=(status : Status) : Status
      @callstatus = (@callstatus & ~(7_u32 << CIST::RECST)) | (status.value.to_u32 << CIST::RECST)
      status
    end

    def flag?(flag : UInt32) : Bool
      @callstatus & flag != 0
    end
  end
end
