module Lua
  # Events reported to a hook ('LUA_HOOK*').
  private enum HookEvent
    Call
    Return
    Line
    Count
    TailCall
  end

  # Hook masks ('LUA_MASK*'), plus an internal bit for execution limits.
  private MASK_CALL  =  1_u8
  private MASK_RET   =  2_u8
  private MASK_LINE  =  4_u8
  private MASK_COUNT =  8_u8
  private MASK_LIMIT = 16_u8
  # Bits that ask the VM to stop before each instruction.
  private MASK_TRACE = MASK_LINE | MASK_COUNT | MASK_LIMIT
  # Bits of the hook set with `Coroutine#set_hook`.
  private MASK_HOOKS = MASK_CALL | MASK_RET | MASK_LINE | MASK_COUNT

  # Function called on hook events with the event and the current line
  # (or -1); a hook runs with hooks disabled ('lua_Hook').
  private alias Hook = Proc(Coroutine, HookEvent, Int32, Nil)

  class Coroutine
    protected getter hook : Hook? = nil
    # Lua function called by the hook of the `debug` library.
    protected property hook_function : Value = nil
    protected getter hookmask : UInt8 = 0_u8
    protected getter basehookcount : Int32 = 0
    @hookcount : Int32 = 0
    # Whether hooks may run; false while a hook runs ('allowhook').
    protected property allowhook : Bool = true
    # Last instruction traced by the line hook ('oldpc').
    @oldpc : Int32 = 0
    # Values transferred by the call or return being hooked ('transferinfo').
    protected getter transfer_first : Int32 = 0
    protected getter transfer_count : Int32 = 0

    # Sets the hook called on the events of *mask*, the count hook every
    # *count* instructions ('lua_sethook').
    protected def set_hook(hook : Hook?, mask : UInt8, count : Int32) : Nil
      if hook.nil? || mask == 0
        mask = 0_u8
        hook = nil
      end
      @hook = hook
      @basehookcount = count
      @hookcount = count
      @hookmask = (@hookmask & MASK_LIMIT) | (mask & MASK_HOOKS)
    end

    # Copies the hook of *other*, as new threads do.
    protected def inherit_hook(other : Coroutine) : Nil
      @hook = other.hook
      @hookmask = other.hookmask
      @basehookcount = other.basehookcount
      @hookcount = other.basehookcount
    end

    # Turns execution-limit checks on or off.
    protected def limit_checks=(on : Bool) : Bool
      @hookmask = on ? @hookmask | MASK_LIMIT : @hookmask & ~MASK_LIMIT
      on
    end

    protected def limit_checks? : Bool
      @hookmask & MASK_LIMIT != 0
    end

    # Calls the hook for *event* ('luaD_hook').
    protected def run_hook(event : HookEvent, line : Int32, ftransfer : Int32, ntransfer : Int32) : Nil
      hook = @hook
      return unless hook && @allowhook
      ci = @ci
      top = @top
      ci_top = ci.top
      @transfer_first = ftransfer
      @transfer_count = ntransfer
      @top = ci.top if ci.lua? && @top < ci.top
      check_stack(MINSTACK)
      ci.top = @top + MINSTACK if ci.top < @top + MINSTACK
      @allowhook = false
      ci.callstatus |= CIST::HOOKED
      hook.call(self, event, line)
      @allowhook = true
      ci.top = ci_top
      @top = top
      ci.callstatus &= ~CIST::HOOKED
    end

    # Calls the call hook for the Lua function of *ci* ('luaD_hookcall').
    protected def hook_call(ci : CallInfo) : Nil
      @oldpc = 0
      if @hookmask & MASK_CALL != 0
        event = ci.flag?(CIST::TAIL) ? HookEvent::TailCall : HookEvent::Call
        numparams = @stack[ci.func].as(Closure).proto.numparams.to_i32
        ci.savedpc += 1
        run_hook(event, -1, 1, numparams)
        ci.savedpc -= 1
      end
    end

    # Calls the call hook for a native function with *narg* arguments.
    protected def hook_native_call(narg : Int32) : Nil
      run_hook(HookEvent::Call, -1, 1, narg) if @hookmask & MASK_CALL != 0
    end

    # Calls the return hook for *ci* returning *nres* values ('rethook').
    protected def hook_return(ci : CallInfo, nres : Int32) : Nil
      if @hookmask & MASK_RET != 0
        firstres = @top - nres
        delta = 0
        if ci.lua?
          p = @stack[ci.func].as(Closure).proto
          delta = ci.nextraargs + p.numparams + 1 if p.flag & ProtoFlag::VAHID != 0
        end
        ci.func += delta
        run_hook(HookEvent::Return, -1, firstres - ci.func, nres)
        ci.func -= delta
      end
      prev = ci.prev
      @oldpc = prev.savedpc - 1 if prev.lua?
    end

    # Calls the call hook when a Lua function starts ('luaG_tracecall').
    protected def trace_call(ci : CallInfo, proto : Proto) : Nil
      if ci.savedpc == 0 && !proto.vararg? && !ci.flag?(CIST::HOOKYIELD)
        hook_call(ci)
      end
    end

    # Runs the line and count hooks and the limit checks before the
    # instruction at *pc* ('luaG_traceexec').
    protected def trace_exec(ci : CallInfo, proto : Proto, pc : Int32) : Nil
      # Hooks of vararg functions start after OP_VARARGPREP.
      return if pc == 0 && proto.vararg?
      mask = @hookmask
      ci.savedpc = pc + 1
      @state.check_limits(self) if mask & MASK_LIMIT != 0
      counthook = mask & MASK_COUNT != 0 && (@hookcount -= 1) == 0
      if counthook
        @hookcount = @basehookcount
      elsif mask & MASK_LINE == 0
        return
      end
      @top = ci.top unless Instr.uses_top?(proto.code[pc])
      run_hook(HookEvent::Count, -1, 0, 0) if counthook
      if mask & MASK_LINE != 0
        oldpc = @oldpc < proto.code.size ? @oldpc : 0
        if pc <= oldpc || changed_line?(proto, oldpc, pc)
          run_hook(HookEvent::Line, proto.line_at(pc), 0, 0)
        end
        @oldpc = pc
      end
    end

    # Marks that the next instruction starts a new line for the line hook,
    # as OP_VARARGPREP does after the call hook.
    protected def line_hook_restart : Nil
      @oldpc = 1
    end

    # Whether instructions *oldpc* and *newpc* are on different lines
    # ('changedline').
    private def changed_line?(p : Proto, oldpc : Int32, newpc : Int32) : Bool
      lineinfo = p.lineinfo
      return false if lineinfo.empty?
      if newpc - oldpc < Proto::MAXIWTHABS // 2
        delta = 0
        pc = oldpc
        loop do
          pc += 1
          info = lineinfo[pc]
          break if info == Proto::ABSLINEINFO
          delta += info
          return delta != 0 if pc == newpc
        end
      end
      p.line_at(oldpc) != p.line_at(newpc)
    end
  end
end
