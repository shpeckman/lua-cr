module Lua
  # Helpers for native functions, ported from the C API and the auxiliary
  # library ('lapi.c', 'lauxlib.c'). Argument numbers are 1-based, relative to
  # the running native function.
  class Coroutine
    private TOSTRING_KEY = Str.new("__tostring")
    private TRUE_STR     = Str.new("true")
    private FALSE_STR    = Str.new("false")
    private NIL_STR      = Str.new("nil")

    # Returns the number of arguments of the running native function
    # ('lua_gettop').
    @[AlwaysInline]
    protected def arg_count : Int32
      @top - (@ci.func + 1)
    end

    # Returns argument *n*, or `nil` when absent.
    @[AlwaysInline]
    protected def arg(n : Int32) : Value
      idx = @ci.func + n
      idx < @top ? @stack[idx] : nil
    end

    # Returns whether argument *n* is absent ('lua_isnone').
    @[AlwaysInline]
    protected def none?(n : Int32) : Bool
      @ci.func + n >= @top
    end

    # 'lua_isnoneornil'
    @[AlwaysInline]
    protected def none_or_nil?(n : Int32) : Bool
      none?(n) || @stack[@ci.func + n].nil?
    end

    # Sets the number of values of the running function to *n*, filling with
    # `nil` ('lua_settop' with a non-negative index).
    protected def set_top(n : Int32) : Nil
      new_top = @ci.func + 1 + n
      while @top < new_top
        @stack[@top] = nil
        @top += 1
      end
      @top = new_top
    end

    # Removes and returns the value on top ('lua_pop').
    @[AlwaysInline]
    protected def pop : Value
      @top -= 1
      @stack[@top]
    end

    # Makes callers of a native function see at least *nresults* slots
    # ('adjustresults').
    @[AlwaysInline]
    protected def adjust_results(nresults : Int32) : Nil
      @ci.top = @top if nresults <= MULTRET && @ci.top < @top
    end

    # Returns the call *level* levels up, or `nil` ('lua_getstack').
    protected def call_at(level : Int32) : CallInfo?
      ci = @ci
      while level > 0 && ci != @base_ci
        level -= 1
        ci = ci.prev
      end
      level == 0 && ci != @base_ci ? ci : nil
    end

    # Ensures room for *n* more values on the stack; returns `false` when the
    # stack cannot grow that much ('lua_checkstack').
    protected def check_stack?(n : Int32) : Bool
      ok = @stack_size - @top > n || grow_stack(n, false)
      @ci.top = @top + n if ok && @ci.top < @top + n
      ok
    end

    # Returns "chunk:line: " for the function *level* levels up, or ""
    # ('luaL_where').
    protected def where(level : Int32) : String
      if (ci = call_at(level)) && ci.lua?
        line = current_line(ci)
        if line > 0
          src = @stack[ci.func].as(Closure).proto.source
          return "#{src ? ChunkId.format(src) : "?"}:#{line}: "
        end
      end
      ""
    end

    # Raises *message* prefixed with the position of the calling Lua code
    # ('luaL_error').
    protected def error(message : String) : NoReturn
      raise RuntimeError.new(Str.new(where(1) + message))
    end

    # Raises a "bad argument" error for argument *arg* ('luaL_argerror').
    protected def arg_error(arg : Int32, extramsg : String) : NoReturn
      ci = @ci
      error("bad argument ##{arg} (#{extramsg})") if ci == @base_ci
      info = nil
      if !ci.flag?(CIST::TAIL) && (prev = ci.previous)
        info = func_name_from_call(prev)
      end
      kind, name = info || {"", nil}
      extra = ((ci.callstatus & CIST::MAX_CCMT) >> CIST::CCMT).to_i32
      if arg <= extra
        argword = "extra argument"
      else
        arg -= extra
        if kind == "method"
          arg -= 1
          error("calling '#{name}' on bad self (#{extramsg})") if arg == 0
        end
        argword = "argument"
      end
      name ||= @state.global_func_name(@stack[ci.func]) || "?"
      error("bad #{argword} ##{arg} to '#{name}' (#{extramsg})")
    end

    # Raises "*expected* expected, got ..." for argument *arg*
    # ('luaL_typeerror').
    protected def arg_type_error(arg : Int32, expected : String) : NoReturn
      actual = if none?(arg)
                 "no value"
               elsif (name = meta_field(arg(arg), NAME_KEY)).is_a?(Str)
                 name.to_s
               else
                 Values.type_name(arg(arg))
               end
      arg_error(arg, "#{expected} expected, got #{actual}")
    end

    # 'luaL_checkany'
    protected def check_any(arg : Int32) : Value
      arg_error(arg, "value expected") if none?(arg)
      @stack[@ci.func + arg]
    end

    # 'luaL_checktype' for tables.
    protected def check_table(arg : Int32) : Table
      v = arg(arg)
      v.is_a?(Table) ? v : arg_type_error(arg, "table")
    end

    # 'luaL_checktype' for functions.
    protected def check_function(arg : Int32) : Function
      v = arg(arg)
      v.is_a?(Function) ? v : arg_type_error(arg, "function")
    end

    # 'luaL_checkinteger'
    protected def check_integer(arg : Int32) : Int64
      v = arg(arg)
      return v if v.is_a?(Int64)
      if i = Numbers.to_integer?(v, Numbers::F2I::Eq)
        i
      elsif Numbers.to_number?(v)
        arg_error(arg, "number has no integer representation")
      else
        arg_type_error(arg, "number")
      end
    end

    # 'luaL_optinteger'
    protected def opt_integer(arg : Int32, default : Int64) : Int64
      none_or_nil?(arg) ? default : check_integer(arg)
    end

    # 'luaL_checknumber'
    protected def check_number(arg : Int32) : Int64 | Float64
      Numbers.to_number?(arg(arg)) || arg_type_error(arg, "number")
    end

    # 'luaL_checklstring': converts a number argument to a string in place.
    protected def check_str(arg : Int32) : Str
      to_str?(@ci.func + arg) || arg_type_error(arg, "string")
    end

    # 'luaL_optlstring'
    protected def opt_str(arg : Int32, default : Str) : Str
      none_or_nil?(arg) ? default : check_str(arg)
    end

    # Returns the index of the string argument *arg* in *options*
    # ('luaL_checkoption').
    protected def check_option(arg : Int32, default : String?, options : Indexable(String)) : Int32
      name = default && none_or_nil?(arg) ? default : check_str(arg).to_s
      options.index(name) || arg_error(arg, "invalid option '#{name}'")
    end

    # Returns the string at stack index *idx*, converting a number in place
    # ('lua_tolstring').
    protected def to_str?(idx : Int32) : Str?
      return nil if idx >= @top
      case v = @stack[idx]
      when Str     then v
      when Int64   then @stack[idx] = Str.new(Numbers.to_s(v))
      when Float64 then @stack[idx] = Str.new(Numbers.to_s(v))
      end
    end

    # Returns the raw field *name* of the metatable of *v* ('luaL_getmetafield').
    protected def meta_field(v : Value, name : Str) : Value
      metatable_of(v).try &.get_str(name)
    end

    # Returns the string representation of *v*, honoring `__tostring` and
    # `__name` ('luaL_tolstring').
    protected def to_display(v : Value) : Str
      tm = meta_field(v, TOSTRING_KEY)
      unless tm.nil?
        check_stack(3)
        func = @top
        push tm
        push v
        call_noyield(func, 1)
        res = pop
        case res
        when Str            then return res
        when Int64, Float64 then return Str.new(Numbers.to_s(res))
        else                     error("'__tostring' must return a string")
        end
      end
      case v
      when Str     then v
      when Int64   then Str.new(Numbers.to_s(v))
      when Float64 then Str.new(Numbers.to_s(v))
      when Bool    then v ? TRUE_STR : FALSE_STR
      when Nil     then NIL_STR
      else
        name = meta_field(v, NAME_KEY)
        kind = name.is_a?(Str) ? name.to_s : Values.type_name(v)
        Str.new("#{kind}: 0x#{v.object_id.to_s(16)}")
      end
    end

    # Calls the function below the *nargs* values on top; a yield inside
    # resumes in *k* when given ('lua_callk').
    protected def call_k(nargs : Int32, nresults : Int32, ctx : Int64 = 0_i64, k : Continuation? = nil) : Nil
      func = @top - (nargs + 1)
      if k && yieldable?
        ci = @ci
        ci.k = k
        ci.ctx = ctx
        call(func, nresults)
      else
        call_noyield(func, nresults)
      end
      adjust_results(nresults)
    end

    # Calls the function below the *nargs* values on top in protected mode,
    # with the message handler at stack index *errfunc* (0 for none). On error
    # the error object replaces the function and its arguments
    # ('lua_pcallk').
    protected def pcall_k(nargs : Int32, nresults : Int32, errfunc : Int32, ctx : Int64 = 0_i64, k : Continuation? = nil) : Status
      func = @top - (nargs + 1)
      if k.nil? || !yieldable?
        status = pcall(func, errfunc) { call_noyield(func, nresults) }
      else
        ci = @ci
        ci.k = k
        ci.ctx = ctx
        ci.u2 = func
        ci.old_errfunc = @errfunc
        @errfunc = errfunc
        ci.callstatus = @allowhook ? ci.callstatus | CIST::OAH : ci.callstatus & ~CIST::OAH
        ci.callstatus |= CIST::YPCALL
        call(func, nresults)
        ci.callstatus &= ~CIST::YPCALL
        @errfunc = ci.old_errfunc
        status = Status::OK
      end
      adjust_results(nresults)
      status
    end
  end
end
