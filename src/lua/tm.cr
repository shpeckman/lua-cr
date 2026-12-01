module Lua
  # Metamethod events, in 'TMS' order (ltm.h). Events up to `EQ` have their
  # absence cached in `Table#tm_flags`.
  private enum TM : UInt8
    INDEX
    NEWINDEX
    GC
    MODE
    LEN
    EQ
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
    UNM
    BNOT
    LT
    LE
    CONCAT
    CALL
    CLOSE

    # Returns the metamethod name, such as `__index`.
    def name : Str
      TM_NAMES[value]
    end

    # Returns the event of arithmetic operator *op*.
    def self.from(op : ArithOp) : TM
      TM.new(ADD.value + op.value)
    end

    # Whether the event belongs to a bitwise operator.
    def bitwise? : Bool
      band? || bor? || bxor? || shl? || shr? || bnot?
    end
  end

  # Bits of `Table#tm_flags` for the events whose absence is cached.
  private TM_CACHE_MASK = ((1 << (TM::EQ.value + 1)) - 1).to_u8

  private TM_NAMES = StaticArray[
    Str.new("__index"), Str.new("__newindex"), Str.new("__gc"), Str.new("__mode"),
    Str.new("__len"), Str.new("__eq"), Str.new("__add"), Str.new("__sub"),
    Str.new("__mul"), Str.new("__mod"), Str.new("__pow"), Str.new("__div"),
    Str.new("__idiv"), Str.new("__band"), Str.new("__bor"), Str.new("__bxor"),
    Str.new("__shl"), Str.new("__shr"), Str.new("__unm"), Str.new("__bnot"),
    Str.new("__lt"), Str.new("__le"), Str.new("__concat"), Str.new("__call"),
    Str.new("__close"),
  ]

  class Table
    # Returns the metamethod *event* of this metatable, caching its absence
    # for the cacheable events ('luaT_gettm').
    protected def tm(event : TM) : Value
      if event <= TM::EQ
        bit = 1_u8 << event.value
        return nil if @tm_flags & bit != 0
        v = get_str(event.name)
        @tm_flags |= bit if v.nil?
        v
      else
        get_str(event.name)
      end
    end
  end

  class Coroutine
    # Returns metamethod *event* of metatable *mt* ('fasttm').
    @[AlwaysInline]
    protected def fast_tm(mt : Table?, event : TM) : Value
      mt ? mt.tm(event) : nil
    end

    # Returns the metatable of *v* ('lua_getmetatable').
    protected def metatable_of(v : Value) : Table?
      case v
      when Table    then v.metatable
      when Userdata then v.metatable
      else               @state.type_metatable(v)
      end
    end

    # Returns metamethod *event* of *v* ('luaT_gettmbyobj').
    protected def tm_by_obj(v : Value, event : TM) : Value
      if mt = metatable_of(v)
        mt.get_str(event.name)
      end
    end

    # Calls *f* from the running call: yieldable from Lua code.
    @[AlwaysInline]
    private def call_from_here(func : Int32, nresults : Int32) : Nil
      if @ci.lua?
        call(func, nresults)
      else
        call_noyield(func, nresults)
      end
    end

    # Calls metamethod *f* with three arguments and no results ('luaT_callTM').
    protected def call_tm(f : Value, p1 : Value, p2 : Value, p3 : Value) : Nil
      func = @top
      @stack[func] = f
      @stack[func + 1] = p1
      @stack[func + 2] = p2
      @stack[func + 3] = p3
      @top = func + 4
      call_from_here(func, 0)
    end

    # Calls metamethod *f* with two arguments, returning its first result
    # ('luaT_callTMres'). A yield leaves the pending result on top for
    # `#finish_op`.
    protected def call_tm_res(f : Value, p1 : Value, p2 : Value) : Value
      func = @top
      @stack[func] = f
      @stack[func + 1] = p1
      @stack[func + 2] = p2
      @top = func + 3
      call_from_here(func, 1)
      @top -= 1
      @stack[@top]
    end

    # Returns the binary metamethod *event* of *p1* or *p2* ('callbinTM').
    @[AlwaysInline]
    private def bin_tm(p1 : Value, p2 : Value, event : TM) : Value
      tm = tm_by_obj(p1, event)
      tm = tm_by_obj(p2, event) if tm.nil?
      tm
    end

    # Applies the metamethod of a failed arithmetic or bitwise operation;
    # *w1* and *w2* locate the operands for error messages ('luaT_trybinTM').
    protected def try_bin_tm(p1 : Value, p2 : Value, w1 : Int32, w2 : Int32, event : TM) : Value
      tm = bin_tm(p1, p2, event)
      return call_tm_res(tm, p1, p2) unless tm.nil?
      if event.bitwise?
        if p1.is_a?(Int64 | Float64) && p2.is_a?(Int64 | Float64)
          to_int_error(p1, p2, w1, w2)
        else
          op_int_error(p1, p2, w1, w2, "perform bitwise operation on")
        end
      else
        op_int_error(p1, p2, w1, w2, "perform arithmetic on")
      end
    end

    # 'luaT_trybinassocTM': *flip* tells that the constant came first.
    protected def try_bin_assoc_tm(p1 : Value, p2 : Value, w1 : Int32, flip : Bool, event : TM) : Value
      if flip
        try_bin_tm(p2, p1, -1, w1, event)
      else
        try_bin_tm(p1, p2, w1, -1, event)
      end
    end

    # Calls the order metamethod *event* (`__lt` or `__le`) ('luaT_callorderTM').
    protected def call_order_tm(p1 : Value, p2 : Value, event : TM) : Bool
      tm = bin_tm(p1, p2, event)
      order_error(p1, p2) if tm.nil?
      Values.truthy?(call_tm_res(tm, p1, p2))
    end

    # Order metamethod with an immediate operand ('luaT_callorderiTM').
    protected def call_order_i_tm(p1 : Value, v2 : Int32, flip : Bool, isfloat : Bool, event : TM) : Bool
      aux = isfloat ? v2.to_f64 : v2.to_i64
      if flip
        call_order_tm(aux, p1, event)
      else
        call_order_tm(p1, aux, event)
      end
    end

    # Applies `__concat` to the two values on top ('luaT_tryconcatTM').
    protected def try_concat_tm : Nil
      top = @top
      p1 = @stack[top - 2]
      p2 = @stack[top - 1]
      tm = bin_tm(p1, p2, TM::CONCAT)
      concat_error(top - 2, top - 1) if tm.nil?
      v = call_tm_res(tm, p1, p2)
      @stack[top - 2] = v
    end

    # --- Variable arguments -----------------------------------------------

    private N_KEY = Str.new("n")

    # Moves the extra arguments of a vararg function out of its frame, into
    # a vararg table or below the function ('luaT_adjustvarargs').
    protected def adjust_varargs(ci : CallInfo, p : Proto) : Nil
      func = ci.func
      nfixparams = p.numparams.to_i32
      totalargs = @top - func - 1
      nextra = totalargs - nfixparams
      nextra = 0 if nextra < 0
      if p.flag & ProtoFlag::VATAB != 0
        t = Table.new(nextra, 1)
        t.set(N_KEY, nextra.to_i64)
        i = 0
        while i < nextra
          t.set_int((i + 1).to_i64, @stack[func + nfixparams + 1 + i])
          i += 1
        end
        @stack[func + nfixparams + 1] = t
      else
        ci.nextraargs = nextra
        check_stack(p.maxstacksize.to_i32 + 1)
        # Copy the function and its fixed parameters above the arguments.
        @stack[@top] = @stack[func]
        @top += 1
        i = 1
        while i <= nfixparams
          @stack[@top] = @stack[func + i]
          @stack[func + i] = nil
          @top += 1
          i += 1
        end
        ci.func += totalargs + 1
        ci.top += totalargs + 1
        @stack[ci.func + nfixparams + 1] = nil
      end
    end

    # Reads `...[rc]` or `...n` of a function with hidden varargs
    # ('luaT_getvararg').
    protected def get_vararg(ci : CallInfo, rc : Value) : Value
      nextra = ci.nextraargs
      case rc
      when Int64
        if 1 <= rc && rc <= nextra
          return @stack[ci.func - nextra + rc.to_i32 - 1]
        end
      when Float64
        if (n = Numbers.float_to_int?(rc)) && 1 <= n && n <= nextra
          return @stack[ci.func - nextra + n.to_i32 - 1]
        end
      when Str
        return nextra.to_i64 if rc == "n"
      end
      nil
    end

    # Returns the number of extra arguments, from the vararg table *h* if
    # the function has one ('getnumargs').
    private def num_varargs(ci : CallInfo, h : Table?) : Int32
      return ci.nextraargs unless h
      n = h.get_str(N_KEY)
      unless n.is_a?(Int64) && 0 <= n && n <= Int32::MAX // 2
        run_error("vararg table has no proper 'n'")
      end
      n.to_i32
    end

    # Copies *wanted* extra arguments (all for -1) to stack index *where*
    # ('luaT_getvarargs'). *vatab* is the register of the vararg table, or
    # -1 for hidden arguments.
    protected def get_varargs(ci : CallInfo, where : Int32, wanted : Int32, vatab : Int32) : Nil
      h = vatab < 0 ? nil : @stack[ci.func + vatab + 1].as?(Table)
      nargs = num_varargs(ci, h)
      if wanted < 0
        wanted = nargs
        check_stack(nargs)
        @top = where + nargs
      end
      i = 0
      while i < wanted && i < nargs
        v = h ? h.get_int((i + 1).to_i64) : @stack[ci.func - nargs + i]
        @stack[where + i] = v
        i += 1
      end
      while i < wanted
        @stack[where + i] = nil
        i += 1
      end
    end
  end
end
