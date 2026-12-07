module Lua
  # Number of results meaning "all of them" ('LUA_MULTRET').
  private MULTRET = -1
  # What a native function returns after calling `Coroutine#yield`.
  private YIELDED = -1
  # What a native function returns to raise the error object on top of the
  # stack (see `Coroutine#precall_native`).
  private ERRORED = -3

  # A Lua thread: a coroutine with its own stack of values and calls
  # ('lua_State').
  class Coroutine
    # Slots kept free above the stack limit for metamethod calls.
    private EXTRA_STACK = 5
    # Free slots guaranteed to a native function ('LUA_MINSTACK').
    private MINSTACK         = 20
    private BASIC_STACK_SIZE = 2 * MINSTACK
    private MAXSTACK         = 1_000_000
    # Stack size while handling a stack overflow.
    private ERRORSTACKSIZE = MAXSTACK + 200
    # Limit of nested native calls ('LUAI_MAXCCALLS').
    private MAXCCALLS = 200
    # Increment of `@n_ccalls` for a non-yieldable call ('nyci').
    private NYCI = 0x10001_u32

    # Index of the first free slot.
    protected property top : Int32
    protected getter stack : Pointer(Value)
    protected getter state : State
    protected property status : Status = Status::OK
    protected property ci : CallInfo
    protected getter base_ci : CallInfo
    # Nested native calls in the low 16 bits; nested non-yieldable calls in
    # the high 16 bits.
    protected property n_ccalls : UInt32 = 0_u32
    # Stack index of the current message handler, or 0.
    protected property errfunc : Int32 = 0

    @stack_size : Int32
    @open_upval : UpVal? = nil
    # Stack indices of the active to-be-closed variables, made by the first.
    @tbc : Array(Int32)? = nil
    # Protected calls running on this coroutine ('errorJmp' chain).
    @protected_depth = 0
    # Level of native calls (`#c_calls`) at which a native function's error
    # returns to the innermost `#pcall_k` instead of raising, or 0. Only
    # `#ccall` and `#execute` stand between that call and the error there.
    @fast_level = 0_u32
    # Whether an error object on top of the stack is returning to the
    # innermost `#pcall_k`.
    @pending_error = false

    protected def initialize(@state : State)
      @stack = Pointer(Value).malloc(BASIC_STACK_SIZE + EXTRA_STACK)
      @stack_size = BASIC_STACK_SIZE
      @base_ci = CallInfo.new
      @base_ci.callstatus = CIST::C
      @base_ci.func = 0
      @top = 1
      @base_ci.top = 1 + MINSTACK
      @ci = @base_ci
    end

    def inspect(io : IO) : Nil
      io << "thread: 0x"
      object_id.to_s(io, 16)
    end

    def to_s(io : IO) : Nil
      inspect(io)
    end

    # --- Stack ------------------------------------------------------------

    @[AlwaysInline]
    protected def [](index : Int32) : Value
      @stack[index]
    end

    @[AlwaysInline]
    protected def []=(index : Int32, value : Value) : Value
      @stack[index] = value
    end

    # Pushes *value* on the stack; the caller ensures there is room.
    @[AlwaysInline]
    protected def push(value : Value) : Nil
      @stack[@top] = value
      @top += 1
    end

    # Ensures room for *n* more values above the top ('luaD_checkstack').
    @[AlwaysInline]
    protected def check_stack(n : Int32) : Nil
      grow_stack(n, true) if @stack_size - @top <= n
    end

    # 'luaD_growstack'
    protected def grow_stack(n : Int32, raise_error : Bool) : Bool
      size = @stack_size
      if size > MAXSTACK
        error_in_error if raise_error
        return false
      elsif n < MAXSTACK
        newsize = size + (size >> 1)
        needed = @top + n
        newsize = MAXSTACK if newsize > MAXSTACK
        newsize = needed if newsize < needed
        if newsize <= MAXSTACK
          realloc_stack(newsize)
          return true
        end
      end
      realloc_stack(ERRORSTACKSIZE)
      run_error("stack overflow") if raise_error
      false
    end

    # 'luaD_reallocstack'
    private def realloc_stack(newsize : Int32) : Nil
      oldsize = @stack_size
      @stack = @stack.realloc(newsize + EXTRA_STACK)
      i = oldsize + EXTRA_STACK
      while i < newsize + EXTRA_STACK
        @stack[i] = nil
        i += 1
      end
      @stack_size = newsize
      uv = @open_upval
      while uv
        uv.relocate(@stack)
        uv = uv.next
      end
    end

    # Shrinks an oversized stack after an error ('luaD_shrinkstack').
    protected def shrink_stack : Nil
      lim = @top
      ci = @ci
      while ci
        lim = ci.top if lim < ci.top
        ci = ci.previous
      end
      inuse = lim + 1
      inuse = MINSTACK if inuse < MINSTACK
      max = inuse > MAXSTACK // 3 ? MAXSTACK : inuse * 3
      if inuse <= MAXSTACK && @stack_size > max
        realloc_stack(inuse > MAXSTACK // 2 ? MAXSTACK : inuse * 2)
      end
      @ci.next = nil
    end

    # Raises the error of a failing message handler ('luaD_errerr').
    protected def error_in_error : NoReturn
      raise RuntimeError.new(Str.new("error in error handling"), Status::ERRERR)
    end

    # --- Calls ------------------------------------------------------------

    @[AlwaysInline]
    protected def c_calls : UInt32
      @n_ccalls & 0xffff_u32
    end

    # Whether the running function may yield ('yieldable').
    @[AlwaysInline]
    protected def yieldable? : Bool
      @n_ccalls & 0xffff0000_u32 == 0
    end

    # Pushes a call frame for the function at *func* ('prepCallInfo').
    @[AlwaysInline]
    private def prep_call_info(func : Int32, status : UInt32, top : Int32) : CallInfo
      prev = @ci
      ci = prev.next || (prev.next = CallInfo.new(prev))
      ci.func = func
      ci.callstatus = status
      ci.top = top
      @ci = ci
    end

    # Replaces a non-function at *func* by its `__call` metamethod
    # ('tryfuncTM').
    private def try_func_tm(func : Int32, status : UInt32) : UInt32
      check_stack(1)
      tm = tm_by_obj(@stack[func], TM::CALL)
      call_error(func) if tm.nil?
      p = @top
      while p > func
        @stack[p] = @stack[p - 1]
        p -= 1
      end
      @top += 1
      @stack[func] = tm
      run_error("'__call' chain too long") if status & CIST::MAX_CCMT == CIST::MAX_CCMT
      status + (1_u32 << CIST::CCMT)
    end

    # 'genmoveresults'
    @[AlwaysInline]
    private def gen_move_results(res : Int32, nres : Int32, wanted : Int32) : Nil
      first = @top - nres
      nres = wanted if nres > wanted
      i = 0
      while i < nres
        @stack[res + i] = @stack[first + i]
        i += 1
      end
      while i < wanted
        @stack[res + i] = nil
        i += 1
      end
      @top = res + wanted
    end

    # 'moveresults'
    @[AlwaysInline]
    private def move_results(res : Int32, nres : Int32, fwanted : UInt32) : Nil
      case fwanted
      when 1_u32
        @top = res
      when 2_u32
        @stack[res] = nres == 0 ? nil : @stack[@top - nres]
        @top = res + 1
      when 0_u32
        gen_move_results(res, nres, nres)
      else
        wanted = (fwanted & CIST::NRESULTS).to_i32 - 1
        if fwanted & CIST::TBC != 0
          ci = @ci
          ci.u2 = nres
          ci.callstatus |= CIST::CLSRET
          res = close(res, Status::CLOSEKTOP, true)
          ci.callstatus &= ~CIST::CLSRET
          hook_return(ci, nres) if @hookmask != 0
          wanted = nres if wanted == MULTRET
        end
        gen_move_results(res, nres, wanted)
      end
    end

    # Finishes the call *ci*, moving its *nres* results ('luaD_poscall').
    protected def pos_call(ci : CallInfo, nres : Int32) : Nil
      fwanted = ci.callstatus & (CIST::TBC | CIST::NRESULTS)
      hook_return(ci, nres) if @hookmask != 0 && fwanted & CIST::TBC == 0
      move_results(ci.func, nres, fwanted)
      @ci = ci.prev
    end

    # Calls a native function; returns its result count, or `YIELDED`
    # ('precallC').
    private def precall_native(func : Int32, status : UInt32, f : NativeFunction) : Int32
      check_stack(MINSTACK)
      ci = prep_call_info(func, status | CIST::C, @top + MINSTACK)
      hook_native_call(@top - func - 1) if @hookmask & MASK_CALL != 0
      n = f.body.call(self)
      if n < 0
        return YIELDED unless n == ERRORED
        # Raising costs a microsecond or more; a protected call right above
        # takes the error object without unwinding.
        raise RuntimeError.new(@stack[@top - 1]) unless c_calls == @fast_level
        @pending_error = true
        return ERRORED
      end
      pos_call(ci, n)
      n
    end

    # Prepares the call of the value at *func* with its arguments above it.
    # Returns the new frame of a Lua function; a native function runs to
    # completion (or yields, see `#status`) and returns `nil`
    # ('luaD_precall').
    @[AlwaysInline]
    protected def precall(func : Int32, nresults : Int32) : CallInfo?
      status = (nresults + 1).to_u32!
      loop do
        case f = @stack[func]
        when Closure
          p = f.proto
          narg = @top - func - 1
          nfixparams = p.numparams.to_i32
          fsize = p.maxstacksize.to_i32
          check_stack(fsize)
          ci = prep_call_info(func, status, func + 1 + fsize)
          ci.savedpc = 0
          while narg < nfixparams
            @stack[@top] = nil
            @top += 1
            narg += 1
          end
          return ci
        when NativeFunction
          precall_native(func, status, f)
          return
        else
          status = try_func_tm(func, status)
        end
      end
    end

    # Prepares a tail call from *ci* of the function at *func* with
    # *narg1* - 1 arguments ('luaD_pretailcall'). Returns -1 for a Lua
    # function (now in *ci*), `YIELDED` - 1 when a native function yielded,
    # or the number of results of a native function.
    protected def pretailcall(ci : CallInfo, func : Int32, narg1 : Int32, delta : Int32) : Int32
      status = (MULTRET + 1).to_u32
      loop do
        case f = @stack[func]
        when NativeFunction
          n = precall_native(func, status, f)
          # A pending error (see `#precall_native`) also ends the caller.
          return n < 0 ? YIELDED - 1 : n
        when Closure
          p = f.proto
          fsize = p.maxstacksize.to_i32
          nfixparams = p.numparams.to_i32
          check_stack(fsize - delta)
          ci.func -= delta
          i = 0
          while i < narg1
            @stack[ci.func + i] = @stack[func + i]
            i += 1
          end
          func = ci.func
          while narg1 <= nfixparams
            @stack[func + narg1] = nil
            narg1 += 1
          end
          ci.top = func + 1 + fsize
          ci.savedpc = 0
          ci.callstatus |= CIST::TAIL
          @top = func + narg1
          return -1
        else
          status = try_func_tm(func, status)
          narg1 += 1
        end
      end
    end

    # Calls the function at *func*; returns whether it yielded ('ccall').
    private def ccall(func : Int32, nresults : Int32, inc : UInt32) : Bool
      @n_ccalls &+= inc
      check_c_stack if c_calls >= MAXCCALLS
      if ci = precall(func, nresults)
        ci.callstatus |= CIST::FRESH
        yielded = execute(ci)
      else
        yielded = @status.yield?
      end
      @n_ccalls &-= inc
      yielded
    end

    # Calls the function at *func* with the arguments above it up to the top,
    # leaving *nresults* results (all for `MULTRET`) from *func* on
    # ('luaD_call'). The call may yield.
    protected def call(func : Int32, nresults : Int32) : Nil
      raise YieldUnwind::INSTANCE if ccall(func, nresults, 1_u32)
    end

    # Like `#call`, but the called function cannot yield ('luaD_callnoyield').
    protected def call_noyield(func : Int32, nresults : Int32) : Nil
      ccall(func, nresults, NYCI)
    end

    # 'luaE_checkcstack'
    private def check_c_stack : Nil
      if c_calls == MAXCCALLS
        run_error("C stack overflow")
      elsif c_calls >= MAXCCALLS // 10 * 11
        error_in_error
      end
    end

    # --- Upvalues and to-be-closed variables ------------------------------

    # Returns the open upvalue of stack slot *level*, creating it if needed
    # ('luaF_findupval').
    protected def find_upval(level : Int32) : UpVal
      prev = nil
      p = @open_upval
      while p && p.level >= level
        return p if p.level == level
        prev = p
        p = p.next
      end
      uv = UpVal.new(@stack, level)
      uv.next = p
      if prev
        prev.next = uv
      else
        @open_upval = uv
      end
      uv
    end

    # Closes the upvalues of slots at or above *level* ('luaF_closeupval').
    protected def close_upvals(level : Int32) : Nil
      while (uv = @open_upval) && uv.level >= level
        @open_upval = uv.next
        uv.next = nil
        uv.close
      end
    end

    # Marks slot *level* as a to-be-closed variable ('luaF_newtbcupval').
    protected def new_tbc(level : Int32) : Nil
      return if Values.falsy?(@stack[level])
      if tm_by_obj(@stack[level], TM::CLOSE).nil?
        name = find_local(@ci, level - @ci.func).try(&.[0]) || "?"
        run_error("variable '#{name}' got a non-closable value")
      end
      (@tbc ||= [] of Int32) << level
    end

    # Closes upvalues and to-be-closed variables at or above *level*, calling
    # `__close` methods with the error of *status* ('luaF_close').
    protected def close(level : Int32, status : Status, yy : Bool) : Int32
      close_upvals(level)
      if list = @tbc
        while (tbc = list.last?) && tbc >= level
          list.pop
          call_close_method(tbc, status, yy)
        end
      end
      level
    end

    # 'prepcallclosemth' and 'callclosemethod'
    private def call_close_method(level : Int32, status : Status, yy : Bool) : Nil
      obj = @stack[level]
      has_err = false
      case status
      when .ok?
        @top = level + 1
      when .closektop?
      else
        has_err = true
        set_error_obj(status, level + 1)
      end
      err = has_err ? @stack[level + 1] : nil
      func = @top
      push tm_by_obj(obj, TM::CLOSE)
      push obj
      push err if has_err
      if yy
        call(func, 0)
      else
        call_noyield(func, 0)
      end
    end

    # --- Errors -----------------------------------------------------------

    # Stores the error object of *status* (the value on top) at *oldtop*
    # ('luaD_seterrorobj').
    protected def set_error_obj(status : Status, oldtop : Int32) : Nil
      @stack[oldtop] = status.errmem? ? Str.new("not enough memory") : @stack[@top - 1]
      @top = oldtop + 1
    end

    private NO_ERROR_OBJECT = Str.new("<no error object>")

    # Converts the exception that ended a protected call into a status and
    # pushes the error object, after passing it through the current message
    # handler as 'luaG_errormsg' does. An error a call from Crystal passed on
    # went through the handler already, where it was raised.
    private def catch_error(ex : Exception) : Status
      status, value = Coroutine.classify(ex)
      handle_error(status, value, passed_on?(ex))
    end

    # Takes the error object a native function left for the innermost
    # `#pcall_k` (see `#precall_native`) as `#catch_error` takes a raised
    # one.
    private def take_pending_error : Status
      @pending_error = false
      @top -= 1
      handle_error(Status::ERRRUN, @stack[@top], false)
    end

    # Passes the error object *value* through the message handler unless
    # *handled* and pushes it; returns the status of the error.
    private def handle_error(status : Status, value : Value, handled : Bool) : Status
      # The message handler and `__close` methods run below the level of
      # the protected call, where errors must raise.
      @fast_level = 0_u32
      while !handled && status.errrun? && @errfunc != 0
        begin
          check_stack(2)
          func = @top
          push @stack[@errfunc]
          push value
          call_noyield(func, 1)
          value = @stack[@top - 1]
          @top -= 1
          break
        rescue YieldUnwind
          raise YieldUnwind::INSTANCE
        rescue err : ThreadClosed
          raise err
        rescue err
          status, value = Coroutine.classify(err)
          handled = passed_on?(err)
        end
      end
      value = NO_ERROR_OBJECT if value.nil? && status.errrun?
      @stack[@top] = value
      @top += 1
      status
    end

    # Whether *ex* is an error a call from Crystal passed on after the
    # message handler ran on it; records the traceback it carries.
    private def passed_on?(ex : Exception) : Bool
      return false unless ex.is_a?(RuntimeError) && ex.handled?
      ex.traceback.try { |traceback| @state.last_traceback = traceback }
      true
    end

    # Returns the status and error object an exception stands for.
    protected def self.classify(ex : Exception) : {Status, Value}
      case ex
      when RuntimeError then {ex.status, ex.value}
      when SyntaxError  then {Status::ERRSYNTAX, Str.new(ex.message || "syntax error")}
      else                   {Status::ERRRUN, Str.new(ex.message || ex.class.name)}
      end
    end

    # Runs the block; returns its status, or the status of the error it
    # raised with the error object pushed ('luaD_rawrunprotected'). Only the
    # outermost level stops a `ThreadClosed` ('luaD_throwbaselevel').
    private def run_protected(& : -> Status) : Status
      old_ccalls = @n_ccalls
      base = @protected_depth == 0
      @protected_depth += 1
      begin
        status = yield
      rescue YieldUnwind
        status = Status::YIELD
      rescue ex : ThreadClosed
        raise ex unless base
        status = ex.status
      rescue ex
        status = catch_error(ex)
      ensure
        @protected_depth -= 1
      end
      @n_ccalls = old_ccalls
      status
    end

    # Closes to-be-closed variables from *level* in protected mode, repeating
    # after errors in `__close` methods ('luaD_closeprotected').
    protected def close_protected(level : Int32, status : Status) : Status
      old_ci = @ci
      old_allowhook = @allowhook
      loop do
        new_status = run_protected do
          close(level, status, false)
          Status::OK
        end
        return status if new_status.ok?
        @ci = old_ci
        @allowhook = old_allowhook
        status = new_status
      end
    end

    # Runs the block in protected mode, restoring the stack to *old_top* with
    # the error object on it after an error ('luaD_pcall').
    # With *direct*, the block only calls a function with `#call_noyield`,
    # and errors of native functions it calls directly return to here
    # without raising.
    protected def pcall(old_top : Int32, ef : Int32, direct : Bool = false, & : ->) : Status
      old_ci = @ci
      old_allowhook = @allowhook
      old_errfunc = @errfunc
      old_fast_level = @fast_level
      @errfunc = ef
      begin
        @fast_level = direct ? c_calls + 1 : 0_u32
        status = run_protected do
          yield
          @pending_error ? take_pending_error : Status::OK
        end
        unless status.ok?
          @ci = old_ci
          @allowhook = old_allowhook
          status = close_protected(old_top, status)
          set_error_obj(status, old_top)
          shrink_stack
        end
      ensure
        @fast_level = old_fast_level
      end
      @errfunc = old_errfunc
      status
    end

    # --- Coroutines -------------------------------------------------------

    # Starts or continues the coroutine with *nargs* values on its stack;
    # returns the resulting status and the number of values it yielded or
    # returned (or 1 for the error object) on top of its stack
    # ('lua_resume').
    protected def resume(from : Coroutine?, nargs : Int32) : {Status, Int32}
      if @status.ok?
        if @ci != @base_ci
          return resume_error("cannot resume non-suspended coroutine", nargs)
        elsif @top - (@ci.func + 1) == nargs
          return resume_error("cannot resume dead coroutine", nargs)
        end
      elsif !@status.yield?
        return resume_error("cannot resume dead coroutine", nargs)
      end
      @n_ccalls = from ? from.c_calls : 0_u32
      return resume_error("C stack overflow", nargs) if c_calls >= MAXCCALLS
      @n_ccalls += 1
      outer = @state.run_on(self)
      begin
        status = run_protected { resume_body(nargs) }
        status = recover(status)
      ensure
        @state.run_on(outer)
      end
      if status.error?
        @status = status
        set_error_obj(status, @top)
        @ci.top = @top
      end
      {status, status.yield? ? @ci.u2 : @top - (@ci.func + 1)}
    end

    private def resume_error(message : String, nargs : Int32) : {Status, Int32}
      @top -= nargs
      push Str.new(message)
      {Status::ERRRUN, 1}
    end

    # 'resume'
    private def resume_body(nargs : Int32) : Status
      first_arg = @top - nargs
      if @status.ok?
        return Status::YIELD if ccall(first_arg - 1, MULTRET, 0_u32)
      else
        @status = Status::OK
        ci = @ci
        n = nargs
        if k = ci.k
          n = k.call(self, Status::YIELD, ci.ctx)
          return Status::YIELD if n < 0
        end
        pos_call(ci, n)
        return Status::YIELD if unroll
      end
      Status::OK
    end

    # Finishes the interrupted calls of the coroutine; returns whether it
    # yielded again ('unroll').
    private def unroll : Bool
      while (ci = @ci) != @base_ci
        if ci.lua?
          finish_op
          return true if execute(ci)
        else
          return true if finish_native_call(ci)
        end
      end
      false
    end

    # 'finishCcall'
    private def finish_native_call(ci : CallInfo) : Bool
      if ci.flag?(CIST::CLSRET)
        n = ci.u2
      else
        status = Status::YIELD
        kf = ci.k.not_nil! # ameba:disable Lint/NotNil
        status = finish_pcall(ci) if ci.flag?(CIST::YPCALL)
        @ci.top = @top if @ci.top < @top
        n = kf.call(self, status, ci.ctx)
        return true if n < 0
      end
      pos_call(ci, n)
      false
    end

    # 'finishpcallk'
    private def finish_pcall(ci : CallInfo) : Status
      status = ci.recover_status
      if status.ok?
        status = Status::YIELD
      else
        @allowhook = ci.flag?(CIST::OAH)
        func = close(ci.u2, status, true)
        set_error_obj(status, func)
        shrink_stack
        ci.recover_status = Status::OK
      end
      ci.callstatus &= ~CIST::YPCALL
      @errfunc = ci.old_errfunc
      status
    end

    # Continues after an error inside a yieldable protected call ('precover').
    private def recover(status : Status) : Status
      while status.error? && (ci = find_pcall)
        @ci = ci
        ci.recover_status = status
        status = run_protected { unroll ? Status::YIELD : Status::OK }
      end
      status
    end

    # 'findpcall'
    private def find_pcall : CallInfo?
      ci = @ci
      while ci
        return ci if ci.flag?(CIST::YPCALL)
        ci = ci.previous
      end
      nil
    end

    # Returns a new coroutine of the same state ('lua_newthread').
    protected def new_thread : Coroutine
      co = Coroutine.new(@state)
      co.inherit_hook(self)
      co
    end

    # Moves the *n* values on top of the stack to the top of *to*, which has
    # room for them ('lua_xmove').
    protected def xmove(to : Coroutine, n : Int32) : Nil
      return if same?(to)
      @top -= n
      n.times { |i| to.push @stack[@top + i] }
    end

    # Resets the coroutine to a dead state, closing its pending to-be-closed
    # variables; returns the status of the closing with the error object on
    # top when it failed. A coroutine closing itself (*from* is itself)
    # unwinds to its `#resume` ('lua_closethread').
    protected def close_thread(from : Coroutine?) : Status
      @n_ccalls = from ? from.c_calls : 0_u32
      outer = @state.run_on(self)
      begin
        status = reset_thread(@status)
      ensure
        @state.run_on(outer)
      end
      raise ThreadClosed.new(status) if same?(from)
      status
    end

    # 'luaE_resetthread'
    private def reset_thread(status : Status) : Status
      ci = @ci = @base_ci
      ci.func = 0
      @stack[0] = nil
      ci.top = 1 + MINSTACK
      ci.k = nil
      ci.callstatus = CIST::C
      @status = Status::OK
      @errfunc = 0
      status = Status::OK if status.yield?
      status = close_protected(1, status)
      if status.ok?
        @top = 1
      else
        set_error_obj(status, 1)
      end
      realloc_stack(ci.top)
      status
    end

    # Suspends the coroutine, yielding the *nresults* values on top; a native
    # function must return the result: `return co.yield(n)` ('lua_yieldk').
    protected def yield(nresults : Int32, ctx : Int64 = 0_i64, k : Continuation? = nil) : Int32
      unless yieldable?
        if same?(@state.main)
          run_error("attempt to yield from outside a coroutine")
        else
          run_error("attempt to yield across a C-call boundary")
        end
      end
      @status = Status::YIELD
      ci = @ci
      ci.u2 = nresults
      ci.k = k
      ci.ctx = ctx
      YIELDED
    end
  end
end
