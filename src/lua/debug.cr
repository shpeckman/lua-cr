module Lua
  # Recovers names of variables and functions from bytecode by symbolic
  # execution, for error messages and tracebacks (ldebug.c).
  private module Symbolic
    # Returns the name of upvalue *uv* of *p* ('upvalname').
    def self.upval_name(p : Proto, uv : Int32) : String
      p.upvalues[uv]?.try(&.name).try(&.to_s) || "?"
    end

    # Returns the last instruction before *lastpc* that changed register *reg*,
    # or -1 when that depends on a jump ('findsetreg').
    def self.find_set_reg(p : Proto, lastpc : Int32, reg : Int32) : Int32
      code = p.code
      lastpc -= 1 if Instr.mm?(Instr.op(code[lastpc]))
      setreg = -1
      jmptarget = 0
      pc = 0
      while pc < lastpc
        i = code[pc]
        op = Instr.op(i)
        a = Instr.a(i)
        change = case op
                 when OpCode::LOADNIL
                   a <= reg && reg <= a + Instr.b(i)
                 when OpCode::TFORCALL
                   reg >= a + 2
                 when OpCode::CALL, OpCode::TAILCALL
                   reg >= a
                 when OpCode::JMP
                   dest = pc + 1 + Instr.sj(i)
                   jmptarget = dest if dest <= lastpc && dest > jmptarget
                   false
                 else
                   Instr.sets_a?(op) && reg == a
                 end
        setreg = pc < jmptarget ? -1 : pc if change
        pc += 1
      end
      setreg
    end

    # Returns `{"constant", name}` when constant *index* is a string
    # ('kname').
    def self.k_name(p : Proto, index : Int32) : {String?, String}
      k = p.k[index]?
      k.is_a?(Str) ? {"constant", k.to_s} : {nil, "?"}
    end

    # Returns the kind, name and defining pc of the value in register *reg*
    # at *pc* ('basicgetobjname').
    def self.basic_obj_name(p : Proto, pc : Int32, reg : Int32) : {String?, String, Int32}
      if name = p.local_name(reg + 1, pc)
        return {"local", name.to_s, pc}
      end
      pc = find_set_reg(p, pc, reg)
      if pc != -1
        i = p.code[pc]
        case Instr.op(i)
        when OpCode::MOVE
          b = Instr.b(i)
          return basic_obj_name(p, pc, b) if b < Instr.a(i)
        when OpCode::GETUPVAL
          return {"upvalue", upval_name(p, Instr.b(i)), pc}
        when OpCode::LOADK
          kind, name = k_name(p, Instr.bx(i))
          return {kind, name, pc}
        when OpCode::LOADKX
          kind, name = k_name(p, Instr.ax(p.code[pc + 1]))
          return {kind, name, pc}
        end
      end
      {nil, "?", pc}
    end

    # Returns the name of the constant string in register *c* ('rname').
    private def self.r_name(p : Proto, pc : Int32, c : Int32) : String
      kind, name, _ = basic_obj_name(p, pc, c)
      kind == "constant" ? name : "?"
    end

    # Returns "global" when the table indexed by *i* is `_ENV`, else "field"
    # ('isEnv').
    private def self.env_kind(p : Proto, pc : Int32, i : UInt32, isup : Bool) : String
      t = Instr.b(i)
      name = if isup
               upval_name(p, t)
             else
               kind, n, _ = basic_obj_name(p, pc, t)
               n if kind == "local" || kind == "upvalue"
             end
      name == "_ENV" ? "global" : "field"
    end

    # Returns the kind and name of the value in register *reg* at *lastpc*
    # ('getobjname').
    def self.obj_name(p : Proto, lastpc : Int32, reg : Int32) : {String?, String}
      kind, name, pc = basic_obj_name(p, lastpc, reg)
      return {kind, name} if kind
      if pc != -1
        i = p.code[pc]
        case Instr.op(i)
        when OpCode::GETTABUP
          _, name = k_name(p, Instr.c(i))
          return {env_kind(p, pc, i, true), name}
        when OpCode::GETTABLE, OpCode::GETVARG
          name = r_name(p, pc, Instr.c(i))
          return {env_kind(p, pc, i, false), name}
        when OpCode::GETI
          return {"field", "integer index"}
        when OpCode::GETFIELD
          _, name = k_name(p, Instr.c(i))
          return {env_kind(p, pc, i, false), name}
        when OpCode::SELF
          _, name = k_name(p, Instr.c(i))
          return {"method", name}
        end
      end
      {nil, "?"}
    end

    # Returns the kind and name of the function called by the instruction at
    # *pc* ('funcnamefromcode').
    def self.func_name_from_code(p : Proto, pc : Int32) : {String, String}?
      i = p.code[pc]
      tm = case Instr.op(i)
           when OpCode::CALL, OpCode::TAILCALL
             kind, name = obj_name(p, pc, Instr.a(i))
             return kind ? {kind, name} : nil
           when OpCode::TFORCALL
             return {"for iterator", "for iterator"}
           when OpCode::SELF, OpCode::GETTABUP, OpCode::GETTABLE, OpCode::GETI, OpCode::GETFIELD
             TM::INDEX
           when OpCode::SETTABUP, OpCode::SETTABLE, OpCode::SETI, OpCode::SETFIELD
             TM::NEWINDEX
           when OpCode::MMBIN, OpCode::MMBINI, OpCode::MMBINK
             TM.new(Instr.c(i).to_u8)
           when OpCode::UNM                          then TM::UNM
           when OpCode::BNOT                         then TM::BNOT
           when OpCode::LEN                          then TM::LEN
           when OpCode::CONCAT                       then TM::CONCAT
           when OpCode::EQ                           then TM::EQ
           when OpCode::LT, OpCode::LTI, OpCode::GTI then TM::LT
           when OpCode::LE, OpCode::LEI, OpCode::GEI then TM::LE
           when OpCode::CLOSE, OpCode::RETURN        then TM::CLOSE
           else                                           return
           end
      {"metamethod", tm.name.to_s[2..]}
    end
  end

  class Coroutine
    private NAME_KEY = Str.new("__name")

    # Returns the pc of the instruction running in Lua call *ci*
    # ('currentpc').
    @[AlwaysInline]
    protected def current_pc(ci : CallInfo) : Int32
      ci.savedpc - 1
    end

    # Returns the current line of Lua call *ci*, or -1.
    protected def current_line(ci : CallInfo) : Int32
      @stack[ci.func].as(Closure).proto.line_at(current_pc(ci))
    end

    # Returns the type name of *v*, honoring a `__name` metafield
    # ('luaT_objtypename').
    protected def obj_type_name(v : Value) : String
      mt = case v
           when Table    then v.metatable
           when Userdata then v.metatable
           end
      if mt && (name = mt.get_str(NAME_KEY)).is_a?(Str)
        return name.to_s
      end
      Values.type_name(v)
    end

    # Prefixes *message* with the chunk and line of the running Lua function,
    # if any ('luaG_addinfo').
    protected def where_message(message : String, level_ci : CallInfo = @ci) : String
      return message unless level_ci.lua?
      p = @stack[level_ci.func].as(Closure).proto
      if src = p.source
        "#{ChunkId.format(src)}:#{p.line_at(current_pc(level_ci))}: #{message}"
      else
        "?:?: #{message}"
      end
    end

    # Raises a run-time error with position information ('luaG_runerror').
    protected def run_error(message : String) : NoReturn
      raise RuntimeError.new(Str.new(where_message(message)))
    end

    # Returns " (kind 'name')" for the operand at *where*: a stack index
    # (>= 0), an upvalue (-2 - index) or nowhere (-1) ('varinfo').
    private def var_info(where : Int32) : String
      ci = @ci
      return "" if where == -1 || !ci.lua?
      p = @stack[ci.func].as(Closure).proto
      if where <= -2
        kind, name = "upvalue", Symbolic.upval_name(p, -2 - where)
      else
        base = ci.func + 1
        return "" unless base <= where && where < ci.top
        kind, name = Symbolic.obj_name(p, current_pc(ci), where - base)
      end
      kind ? " (#{kind} '#{name}')" : ""
    end

    # 'luaG_typeerror'
    protected def type_error(v : Value, op : String, where : Int32 = -1) : NoReturn
      run_error("attempt to #{op} a #{obj_type_name(v)} value#{var_info(where)}")
    end

    # Raises the error of calling the non-callable value at stack index
    # *func* ('luaG_callerror').
    protected def call_error(func : Int32) : NoReturn
      v = @stack[func]
      extra = if fn = func_name_from_call(@ci)
                " (#{fn[0]} '#{fn[1]}')"
              else
                var_info(func)
              end
      run_error("attempt to call a #{obj_type_name(v)} value#{extra}")
    end

    # 'luaG_forerror'
    protected def for_error(v : Value, what : String) : NoReturn
      run_error("bad 'for' #{what} (number expected, got #{obj_type_name(v)})")
    end

    # Raises the error of concatenating the stack values at *w1* and *w2*
    # ('luaG_concaterror').
    protected def concat_error(w1 : Int32, w2 : Int32) : NoReturn
      w = @stack[w1].is_a?(Str | Int64 | Float64) ? w2 : w1
      type_error(@stack[w], "concatenate", w)
    end

    # 'luaG_opinterror'
    protected def op_int_error(p1 : Value, p2 : Value, w1 : Int32, w2 : Int32, message : String) : NoReturn
      if p1.is_a?(Int64 | Float64)
        type_error(p2, message, w2)
      else
        type_error(p1, message, w1)
      end
    end

    # 'luaG_tointerror'
    protected def to_int_error(p1 : Value, p2 : Value, w1 : Int32, w2 : Int32) : NoReturn
      w = Numbers.to_integer_ns?(p1) ? w2 : w1
      run_error("number#{var_info(w)} has no integer representation")
    end

    # 'luaG_ordererror'
    protected def order_error(p1 : Value, p2 : Value) : NoReturn
      t1 = obj_type_name(p1)
      t2 = obj_type_name(p2)
      if t1 == t2
        run_error("attempt to compare two #{t1} values")
      else
        run_error("attempt to compare #{t1} with #{t2}")
      end
    end

    # Raises the error of redefining a global ('luaG_errnnil').
    protected def errnnil(p : Proto, k : Int32) : NoReturn
      name = k > 0 ? Symbolic.k_name(p, k - 1)[1] : "?"
      run_error("global '#{name}' already defined")
    end

    # Returns the kind and name of the function running in *ci*, as seen
    # from its caller ('funcnamefromcall').
    protected def func_name_from_call(ci : CallInfo) : {String, String}?
      if ci.flag?(CIST::HOOKED)
        {"hook", "?"}
      elsif ci.flag?(CIST::FIN)
        {"metamethod", "__gc"}
      elsif ci.lua?
        Symbolic.func_name_from_code(@stack[ci.func].as(Closure).proto, current_pc(ci))
      end
    end

    # Returns the name and stack index of local *n* of call *ci*
    # ('luaG_findlocal'): the name is a variable name, "(temporary)",
    # "(C temporary)" or "(vararg)".
    protected def find_local(ci : CallInfo, n : Int32) : {String, Int32}?
      base = ci.func + 1
      name = nil
      if ci.lua?
        p = @stack[ci.func].as(Closure).proto
        if n < 0
          return unless p.flag & ProtoFlag::VAHID != 0 && n >= -ci.nextraargs
          return {"(vararg)", ci.func - ci.nextraargs - (n + 1)}
        end
        name = p.local_name(n, current_pc(ci)).try(&.to_s)
      end
      unless name
        limit = ci.same?(@ci) ? @top : ci.next.not_nil!.func # ameba:disable Lint/NotNil
        return unless limit - base >= n && n > 0
        name = ci.lua? ? "(temporary)" : "(C temporary)"
      end
      {name, base + n - 1}
    end
  end
end
