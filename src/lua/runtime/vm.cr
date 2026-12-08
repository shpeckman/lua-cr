module Lua
  class Coroutine
    # Limit of chained `__index`/`__newindex` lookups ('MAXTAGLOOP').
    private MAXTAGLOOP = 2000

    # --- Interpreter --------------------------------------------------------

    # Integer arithmetic on two integers, float arithmetic on two numbers;
    # otherwise falls through to the following `MMBIN` ('op_arith').
    private macro vm_arith(v2, iop, fop)
      %v1 = @stack[base + Instr.b(i)]
      %v2 = {{ v2 }}
      if %v1.is_a?(Int64) && %v2.is_a?(Int64)
        x = %v1
        y = %v2
        pc += 1
        @stack[base + Instr.a(i)] = {{ iop }}
      elsif (fx = Numbers.to_float_ns?(%v1)) && (fy = Numbers.to_float_ns?(%v2))
        pc += 1
        @stack[base + Instr.a(i)] = {{ fop }}
      end
    end

    # Float arithmetic on two numbers ('op_arithf').
    private macro vm_arithf(v2, fop)
      if (fx = Numbers.to_float_ns?(@stack[base + Instr.b(i)])) && (fy = Numbers.to_float_ns?({{ v2 }}))
        pc += 1
        @stack[base + Instr.a(i)] = {{ fop }}
      end
    end

    # Bitwise operation on two values with integer representations
    # ('op_bitwise').
    private macro vm_bitwise(v2, op)
      if (x = Numbers.to_integer_ns?(@stack[base + Instr.b(i)])) && (y = Numbers.to_integer_ns?({{ v2 }}))
        pc += 1
        @stack[base + Instr.a(i)] = {{ op }}
      end
    end

    # Arithmetic with an immediate operand ('op_arithI').
    private macro vm_arithi(iop, fop)
      %v1 = @stack[base + Instr.b(i)]
      y = Instr.sc(i).to_i64
      if %v1.is_a?(Int64)
        x = %v1
        pc += 1
        @stack[base + Instr.a(i)] = {{ iop }}
      elsif %v1.is_a?(Float64)
        fx = %v1
        fy = y.to_f64
        pc += 1
        @stack[base + Instr.a(i)] = {{ fop }}
      end
    end

    # Skips the next jump when *cond* differs from k, else performs it
    # ('docondjump').
    private macro vm_cond_jump(cond)
      if ({{ cond }}) != Instr.k?(i)
        pc += 1
      else
        pc += Instr.sj(code[pc]) + 1
      end
    end

    # Saves the pc and the frame top before an operation that may raise or
    # call ('savestate').
    private macro vm_save
      ci.savedpc = pc
      @top = ci.top
    end

    # Collects garbage when due, after an instruction that allocated; the
    # stack below *top*, the current top by default, holds the live values
    # of the call ('checkGC').
    private macro vm_check_gc(top = nil)
      if @state.gc_tick?
        ci.savedpc = pc
        {% if top %}
          @top = {{ top }}
        {% end %}
        @state.gc_check(self)
        @top = ci.top
      end
    end

    # Order comparison of registers A and B ('op_order').
    private macro vm_order(iop, slow)
      va = @stack[base + Instr.a(i)]
      vb = @stack[base + Instr.b(i)]
      cond = if va.is_a?(Int64) && vb.is_a?(Int64)
               va {{ iop.id }} vb
             else
               vm_save
               {{ slow.id }}(va, vb)
             end
      vm_cond_jump(cond)
    end

    # Order comparison with an immediate operand ('op_orderI').
    private macro vm_order_i(op, flip, event)
      va = @stack[base + Instr.a(i)]
      im = Instr.sb(i)
      cond = case va
             when Int64   then va {{ op.id }} im
             when Float64 then va {{ op.id }} im.to_f64
             else
               vm_save
               call_order_i_tm(va, im, {{ flip }}, Instr.c(i) != 0, TM::{{ event.id }})
             end
      vm_cond_jump(cond)
    end

    # Leaves the running Lua function for the call in `@ci`: the frame
    # loop of `#execute` reloads it, `#execute_step` reports it.
    private macro vm_switch(step)
      {% if step %}
        return Engine::SWITCH
      {% else %}
        break
      {% end %}
    end

    # A loop goes around to *pc*: gives an execution engine the chance to
    # take over every `Proto#engine_skip` + 1 times.
    private macro vm_loop_back(step)
      {% unless step %}
        if @hookmask == 0 && @state.engine && (back_skip = proto.engine_skip) >= 0
          if back_skip > 0
            proto.engine_skip = back_skip - 1
          else
            ci.savedpc = pc
            break
          end
        end
      {% end %}
    end

    # Ends the execution; *yielded* tells whether the coroutine yielded.
    private macro vm_exit(yielded, step)
      {% if step %}
        return ({{ yielded }}) ? Engine::YIELD : Engine::RETURN
      {% else %}
        return {{ yielded }}
      {% end %}
    end

    # Executes instruction *i* of the function of *ci*, with *pc* already
    # past it. *step* selects the control flow of `#execute_step`.
    private macro vm_dispatch(step)

      case Instr.op(i)
      when .move?
        @stack[ra] = @stack[base + Instr.b(i)]
      when .loadi?
        @stack[ra] = Instr.sbx(i).to_i64
      when .loadf?
        @stack[ra] = Instr.sbx(i).to_f64
      when .loadk?
        @stack[ra] = k[Instr.bx(i)]
      when .loadkx?
        @stack[ra] = k[Instr.ax(code[pc])]
        pc += 1
      when .loadfalse?
        @stack[ra] = false
      when .lfalseskip?
        @stack[ra] = false
        pc += 1
      when .loadtrue?
        @stack[ra] = true
      when .loadnil?
        b = Instr.b(i)
        while b >= 0
          @stack[ra + b] = nil
          b -= 1
        end
      when .getupval?
        @stack[ra] = upvals[Instr.b(i)].get
      when .setupval?
        upvals[Instr.b(i)].set(@stack[ra])
      when .gettabup?
        b = Instr.b(i)
        t = upvals[b].get
        key = k[Instr.c(i)].as(Str)
        v = t.is_a?(Table) ? t.get_str(key) : nil
        if v.nil?
          vm_save
          v = finish_get(t, key, -2 - b)
        end
        @stack[ra] = v
      when .gettable?
        rb = base + Instr.b(i)
        t = @stack[rb]
        key = @stack[base + Instr.c(i)]
        v = if t.is_a?(Table)
              key.is_a?(Int64) ? t.get_int(key) : t.get(key)
            end
        if v.nil?
          vm_save
          v = finish_get(t, key, rb)
        end
        @stack[ra] = v
      when .geti?
        rb = base + Instr.b(i)
        t = @stack[rb]
        key = Instr.c(i).to_i64
        v = t.is_a?(Table) ? t.get_int(key) : nil
        if v.nil?
          vm_save
          v = finish_get(t, key, rb)
        end
        @stack[ra] = v
      when .getfield?
        rb = base + Instr.b(i)
        t = @stack[rb]
        key = k[Instr.c(i)].as(Str)
        v = t.is_a?(Table) ? t.get_str(key) : nil
        if v.nil?
          vm_save
          v = finish_get(t, key, rb)
        end
        @stack[ra] = v
      when .settabup?
        a = Instr.a(i)
        t = upvals[a].get
        key = k[Instr.b(i)]
        c = Instr.c(i)
        val = Instr.k?(i) ? k[c] : @stack[base + c]
        unless t.is_a?(Table) && t.replace?(key, val)
          vm_save
          finish_set(t, key, val, -2 - a)
        end
      when .settable?
        t = @stack[ra]
        key = @stack[base + Instr.b(i)]
        c = Instr.c(i)
        val = Instr.k?(i) ? k[c] : @stack[base + c]
        unless t.is_a?(Table) && (key.is_a?(Int64) ? t.replace_int?(key, val) : t.replace?(key, val))
          vm_save
          finish_set(t, key, val, ra)
        end
      when .seti?
        t = @stack[ra]
        key = Instr.b(i).to_i64
        c = Instr.c(i)
        val = Instr.k?(i) ? k[c] : @stack[base + c]
        unless t.is_a?(Table) && t.replace_int?(key, val)
          vm_save
          finish_set(t, key, val, ra)
        end
      when .setfield?
        t = @stack[ra]
        key = k[Instr.b(i)]
        c = Instr.c(i)
        val = Instr.k?(i) ? k[c] : @stack[base + c]
        unless t.is_a?(Table) && t.replace?(key, val)
          vm_save
          finish_set(t, key, val, ra)
        end
      when .newtable?
        b = Instr.vb(i)
        b = 1 << (b - 1) if b > 0
        c = Instr.vc(i)
        c += Instr.ax(code[pc]) * (Instr::MAXARG_VC + 1) if Instr.k?(i)
        pc += 1
        vm_save
        @stack[ra] = Table.new(c, b)
        vm_check_gc(ra + 1)
      when .self?
        rb = base + Instr.b(i)
        t = @stack[rb]
        key = k[Instr.c(i)].as(Str)
        @stack[ra + 1] = t
        v = t.is_a?(Table) ? t.get_str(key) : nil
        if v.nil?
          vm_save
          v = finish_get(t, key, rb)
        end
        @stack[ra] = v
      when .addi?
        vm_arithi(x &+ y, fx + fy)
      when .addk?
        vm_arith(k[Instr.c(i)], x &+ y, fx + fy)
      when .subk?
        vm_arith(k[Instr.c(i)], x &- y, fx - fy)
      when .mulk?
        vm_arith(k[Instr.c(i)], x &* y, fx * fy)
      when .modk?
        vm_save
        vm_arith(k[Instr.c(i)], y == 0 ? mod_by_zero : Numbers.mod(x, y), Numbers.fmod(fx, fy))
      when .powk?
        vm_arithf(k[Instr.c(i)], Numbers.pow(fx, fy))
      when .divk?
        vm_arithf(k[Instr.c(i)], fx / fy)
      when .idivk?
        vm_save
        vm_arith(k[Instr.c(i)], y == 0 ? div_by_zero : Numbers.idiv(x, y), Numbers.fidiv(fx, fy))
      when .bandk?
        vm_bitwise(k[Instr.c(i)], x & y)
      when .bork?
        vm_bitwise(k[Instr.c(i)], x | y)
      when .bxork?
        vm_bitwise(k[Instr.c(i)], x ^ y)
      when .shli?
        if x = Numbers.to_integer_ns?(@stack[base + Instr.b(i)])
          pc += 1
          @stack[ra] = Numbers.shift_left(Instr.sc(i).to_i64, x)
        end
      when .shri?
        if x = Numbers.to_integer_ns?(@stack[base + Instr.b(i)])
          pc += 1
          @stack[ra] = Numbers.shift_left(x, -Instr.sc(i).to_i64)
        end
      when .add?
        vm_arith(@stack[base + Instr.c(i)], x &+ y, fx + fy)
      when .sub?
        vm_arith(@stack[base + Instr.c(i)], x &- y, fx - fy)
      when .mul?
        vm_arith(@stack[base + Instr.c(i)], x &* y, fx * fy)
      when .mod?
        vm_save
        vm_arith(@stack[base + Instr.c(i)], y == 0 ? mod_by_zero : Numbers.mod(x, y), Numbers.fmod(fx, fy))
      when .pow?
        vm_arithf(@stack[base + Instr.c(i)], Numbers.pow(fx, fy))
      when .div?
        vm_arithf(@stack[base + Instr.c(i)], fx / fy)
      when .idiv?
        vm_save
        vm_arith(@stack[base + Instr.c(i)], y == 0 ? div_by_zero : Numbers.idiv(x, y), Numbers.fidiv(fx, fy))
      when .band?
        vm_bitwise(@stack[base + Instr.c(i)], x & y)
      when .bor?
        vm_bitwise(@stack[base + Instr.c(i)], x | y)
      when .bxor?
        vm_bitwise(@stack[base + Instr.c(i)], x ^ y)
      when .shl?
        vm_bitwise(@stack[base + Instr.c(i)], Numbers.shift_left(x, y))
      when .shr?
        vm_bitwise(@stack[base + Instr.c(i)], Numbers.shift_right(x, y))
      when .mmbin?
        rb = base + Instr.b(i)
        result = base + Instr.a(code[pc - 2])
        vm_save
        v = try_bin_tm(@stack[ra], @stack[rb], ra, rb, TM.new(Instr.c(i).to_u8))
        @stack[result] = v
      when .mmbini?
        result = base + Instr.a(code[pc - 2])
        vm_save
        v = try_bin_assoc_tm(@stack[ra], Instr.sb(i).to_i64, ra, Instr.k?(i), TM.new(Instr.c(i).to_u8))
        @stack[result] = v
      when .mmbink?
        result = base + Instr.a(code[pc - 2])
        vm_save
        v = try_bin_assoc_tm(@stack[ra], k[Instr.b(i)], ra, Instr.k?(i), TM.new(Instr.c(i).to_u8))
        @stack[result] = v
      when .unm?
        rb = base + Instr.b(i)
        vb = @stack[rb]
        case vb
        when Int64   then @stack[ra] = 0_i64 &- vb
        when Float64 then @stack[ra] = -vb
        else
          vm_save
          v = try_bin_tm(vb, vb, rb, rb, TM::UNM)
          @stack[ra] = v
        end
      when .bnot?
        rb = base + Instr.b(i)
        vb = @stack[rb]
        if x = Numbers.to_integer_ns?(vb)
          @stack[ra] = ~x
        else
          vm_save
          v = try_bin_tm(vb, vb, rb, rb, TM::BNOT)
          @stack[ra] = v
        end
      when .not?
        @stack[ra] = Values.falsy?(@stack[base + Instr.b(i)])
      when .len?
        vm_save
        obj_len(ra, base + Instr.b(i))
      when .concat?
        n = Instr.b(i)
        @top = ra + n
        ci.savedpc = pc
        concat(n)
        vm_check_gc
      when .close?
        vm_save
        close(ra, Status::OK, true)
      when .tbc?
        vm_save
        new_tbc(ra)
      when .jmp?
        pc += sj = Instr.sj(i)
        vm_loop_back({{ step }}) if sj < 0
      when .eq?
        vm_save
        vm_cond_jump(equal_obj?(@stack[ra], @stack[base + Instr.b(i)]))
      when .lt?
        vm_order("<", "less_than?")
      when .le?
        vm_order("<=", "less_equal?")
      when .eqk?
        vm_cond_jump(Values.raw_equal?(@stack[ra], k[Instr.b(i)]))
      when .eqi?
        va = @stack[ra]
        im = Instr.sb(i)
        cond = case va
               when Int64   then va == im
               when Float64 then va == im.to_f64
               else              false
               end
        vm_cond_jump(cond)
      when .lti?
        vm_order_i("<", false, "LT")
      when .lei?
        vm_order_i("<=", false, "LE")
      when .gti?
        vm_order_i(">", true, "LT")
      when .gei?
        vm_order_i(">=", true, "LE")
      when .test?
        vm_cond_jump(Values.truthy?(@stack[ra]))
      when .testset?
        vb = @stack[base + Instr.b(i)]
        if Values.falsy?(vb) == Instr.k?(i)
          pc += 1
        else
          @stack[ra] = vb
          pc += Instr.sj(code[pc]) + 1
        end
      when .call?
        b = Instr.b(i)
        @top = ra + b if b != 0
        ci.savedpc = pc
        if newci = precall(ra, Instr.c(i) - 1)
          ci = newci
          vm_switch({{ step }})
        end
        vm_exit(false, {{ step }}) if @pending_error
        vm_exit(true, {{ step }}) if @status.yield?
      when .tailcall?
        b = Instr.b(i)
        nparams1 = Instr.c(i)
        delta = nparams1 != 0 ? ci.nextraargs + nparams1 : 0
        if b != 0
          @top = ra + b
        else
          b = @top - ra
        end
        ci.savedpc = pc
        close_upvals(base) if Instr.k?(i)
        n = pretailcall(ci, ra, b, delta)
        vm_switch({{ step }}) if n == -1
        vm_exit(!@pending_error, {{ step }}) if n < -1
        ci.func -= delta
        pos_call(ci, n)
        vm_exit(false, {{ step }}) if ci.flag?(CIST::FRESH)
        ci = ci.prev
        vm_switch({{ step }})
      when .return?
        n = Instr.b(i) - 1
        nparams1 = Instr.c(i)
        n = @top - ra if n < 0
        ci.savedpc = pc
        if Instr.k?(i)
          ci.u2 = n
          @top = ci.top if @top < ci.top
          close(base, Status::CLOSEKTOP, true)
        end
        ci.func -= ci.nextraargs + nparams1 if nparams1 != 0
        @top = ra + n
        pos_call(ci, n)
        vm_exit(false, {{ step }}) if ci.flag?(CIST::FRESH)
        ci = ci.prev
        vm_switch({{ step }})
      when .return0?
        if @hookmask != 0
          @top = ra
          ci.savedpc = pc
          pos_call(ci, 0)
          vm_exit(false, {{ step }}) if ci.flag?(CIST::FRESH)
          ci = ci.prev
          vm_switch({{ step }})
        end
        nres = ci.nresults
        @ci = ci.prev
        @top = base - 1
        while nres > 0
          @stack[@top] = nil
          @top += 1
          nres -= 1
        end
        vm_exit(false, {{ step }}) if ci.flag?(CIST::FRESH)
        ci = ci.prev
        vm_switch({{ step }})
      when .return1?
        if @hookmask != 0
          @top = ra + 1
          ci.savedpc = pc
          pos_call(ci, 1)
          vm_exit(false, {{ step }}) if ci.flag?(CIST::FRESH)
          ci = ci.prev
          vm_switch({{ step }})
        end
        nres = ci.nresults
        @ci = ci.prev
        if nres == 0
          @top = base - 1
        else
          @stack[base - 1] = @stack[ra]
          @top = base
          while nres > 1
            @stack[@top] = nil
            @top += 1
            nres -= 1
          end
        end
        vm_exit(false, {{ step }}) if ci.flag?(CIST::FRESH)
        ci = ci.prev
        vm_switch({{ step }})
      when .forloop?
        step = @stack[ra + 1]
        if step.is_a?(Int64)
          count = @stack[ra].as(Int64).to_u64!
          if count > 0
            @stack[ra] = (count - 1).to_i64!
            @stack[ra + 2] = @stack[ra + 2].as(Int64) &+ step
            pc -= Instr.bx(i)
            vm_loop_back({{ step }})
          end
        elsif float_for_loop(ra)
          pc -= Instr.bx(i)
          vm_loop_back({{ step }})
        end
      when .forprep?
        vm_save
        pc += Instr.bx(i) + 1 if for_prep(ra)
        {% unless step %}
          # A loop starts: gives an execution engine the chance to take over.
          if @hookmask == 0 && @state.engine && proto.engine_skip >= 0
            ci.savedpc = pc
            break
          end
        {% end %}
      when .tforprep?
        temp = @stack[ra + 3]
        @stack[ra + 3] = @stack[ra + 2]
        @stack[ra + 2] = temp
        vm_save
        new_tbc(ra + 2)
        pc += Instr.bx(i)
      when .tforcall?
        @stack[ra + 5] = @stack[ra + 3]
        @stack[ra + 4] = @stack[ra + 1]
        @stack[ra + 3] = @stack[ra]
        @top = ra + 6
        ci.savedpc = pc
        call(ra + 3, Instr.c(i))
      when .tforloop?
        unless @stack[ra + 3].nil?
          pc -= Instr.bx(i)
          vm_loop_back({{ step }})
        end
      when .setlist?
        n = Instr.vb(i)
        last = Instr.vc(i)
        t = @stack[ra].as(Table)
        if n == 0
          n = @top - ra - 1
        else
          @top = ci.top
        end
        last += n
        if Instr.k?(i)
          last += Instr.ax(code[pc]) * (Instr::MAXARG_VC + 1)
          pc += 1
        end
        t.resize_array(last.to_u32) if last > t.array_size
        while n > 0
          t.set_int(last.to_i64, @stack[ra + n])
          last -= 1
          n -= 1
        end
      when .closure?
        vm_save
        push_closure(proto.p[Instr.bx(i)], upvals, base, ra)
        vm_check_gc(ra + 1)
      when .vararg?
        vm_save
        get_varargs(ci, ra, Instr.c(i) - 1, Instr.k?(i) ? Instr.b(i) : -1)
      when .getvarg?
        @stack[ra] = get_vararg(ci, @stack[base + Instr.c(i)])
      when .errnnil?
        unless @stack[ra].nil?
          vm_save
          errnnil(proto, Instr.bx(i))
        end
      when .varargprep?
        ci.savedpc = pc
        adjust_varargs(ci, proto)
        if @hookmask != 0
          hook_call(ci)
          line_hook_restart
        end
        base = ci.func + 1
      when .extraarg?
        # Only read as the argument of the previous instruction.
      end
    end

    # Runs Lua function calls from *ci* until the call that started this
    # execution returns; returns whether the coroutine yielded instead
    # ('luaV_execute').
    protected def execute(ci : CallInfo) : Bool
      loop do
        cl = @stack[ci.func].as(Closure)
        proto = cl.proto
        if @hookmask == 0 && (engine = @state.engine) && (skip = proto.engine_skip) >= 0
          if skip > 0 && !loop_start?(ci, proto)
            proto.engine_skip = skip - 1
          else
            case engine.run(self, ci)
            when Engine::SWITCH
              ci = @ci
              next
            when Engine::RETURN then return false
            when Engine::YIELD  then return true
            end
          end
        end
        k = proto.k.to_unsafe
        code = proto.code.to_unsafe
        upvals = cl.upvals
        pc = ci.savedpc
        base = ci.func + 1
        trace_call(ci, proto) if @hookmask != 0
        loop do
          if @hookmask & MASK_TRACE != 0
            trace_exec(ci, proto, pc)
          end
          i = code[pc]
          pc += 1
          ra = base + Instr.a(i)
          vm_dispatch(false)
        end
      end
    end

    # Whether *ci* goes on right after a numeric `for` loop preparation.
    private def loop_start?(ci : CallInfo, proto : Proto) : Bool
      pc = ci.savedpc - 1
      pc >= 0 && Instr.op(proto.code.unsafe_fetch(pc)).forprep?
    end

    # Executes the instruction at the saved pc of *ci*, the running Lua call,
    # as `#execute` would; returns `Engine::NEXT` when the call goes on at
    # its saved pc, `Engine::SWITCH` when `@ci` changed, or how the
    # execution ended (`Engine::RETURN`, `Engine::YIELD`). The caller runs
    # the hooks: this method ignores them.
    protected def execute_step(ci : CallInfo) : Int32
      cl = @stack[ci.func].as(Closure)
      proto = cl.proto
      k = proto.k.to_unsafe
      code = proto.code.to_unsafe
      upvals = cl.upvals
      pc = ci.savedpc
      base = ci.func + 1
      i = code[pc]
      pc += 1
      ra = base + Instr.a(i)
      vm_dispatch(true)
      ci.savedpc = pc
      Engine::NEXT
    end

    # Completes the instruction interrupted by a yield inside a metamethod
    # ('luaV_finishOp').
    protected def finish_op : Nil
      ci = @ci
      base = ci.func + 1
      code = @stack[ci.func].as(Closure).proto.code
      inst = code[ci.savedpc - 1]
      case Instr.op(inst)
      when .mmbin?, .mmbini?, .mmbink?
        @top -= 1
        @stack[base + Instr.a(code[ci.savedpc - 2])] = @stack[@top]
      when .unm?, .bnot?, .len?, .gettabup?, .gettable?, .geti?, .getfield?, .self?
        @top -= 1
        @stack[base + Instr.a(inst)] = @stack[@top]
      when .lt?, .le?, .lti?, .lei?, .gti?, .gei?, .eq?
        res = Values.truthy?(@stack[@top - 1])
        @top -= 1
        ci.savedpc += 1 if res != Instr.k?(inst)
      when .concat?
        top = @top - 1
        total = top - 1 - (base + Instr.a(inst))
        @stack[top - 2] = @stack[top]
        @top = top - 1
        concat(total)
      when .close?
        ci.savedpc -= 1
      when .return?
        @top = base + Instr.a(inst) + ci.u2
        ci.savedpc -= 1
      else
        # TFORCALL, CALL, TAILCALL and the SET opcodes need nothing.
      end
    end

    # --- Operations ---------------------------------------------------------

    private def mod_by_zero : NoReturn
      run_error("attempt to perform 'n%0'")
    end

    private def div_by_zero : NoReturn
      run_error("attempt to divide by zero")
    end

    # Returns `t[key]` after a failed raw lookup, following `__index`
    # ('luaV_finishget'). *where* locates *t* for error messages.
    protected def finish_get(t : Value, key : Value, where : Int32) : Value
      count = 0
      while count < MAXTAGLOOP
        if t.is_a?(Table)
          tm = fast_tm(t.metatable, TM::INDEX)
          return if tm.nil?
        else
          tm = tm_by_obj(t, TM::INDEX)
          type_error(t, "index", where) if tm.nil?
        end
        return call_tm_res(tm, t, key) if tm.is_a?(Function)
        t = tm
        where = -1
        if t.is_a?(Table)
          v = t.get(key)
          return v unless v.nil?
        end
        count += 1
      end
      run_error("'__index' chain too long; possible loop")
    end

    # Performs `t[key] = val` after a failed raw replacement, following
    # `__newindex` ('luaV_finishset').
    protected def finish_set(t : Value, key : Value, val : Value, where : Int32) : Nil
      count = 0
      while count < MAXTAGLOOP
        if t.is_a?(Table)
          tm = fast_tm(t.metatable, TM::NEWINDEX)
          if tm.nil?
            raw_set(t, key, val)
            return
          end
        else
          tm = tm_by_obj(t, TM::NEWINDEX)
          type_error(t, "index", where) if tm.nil?
        end
        if tm.is_a?(Function)
          call_tm(tm, t, key, val)
          return
        end
        t = tm
        where = -1
        return if t.is_a?(Table) && t.replace?(key, val)
        count += 1
      end
      run_error("'__newindex' chain too long; possible loop")
    end

    # Raw assignment that validates the key ('luaH_finishset').
    protected def raw_set(t : Table, key : Value, val : Value) : Nil
      case key
      when Nil
        run_error("table index is nil")
      when Float64
        run_error("table index is NaN") if key.nan?
      end
      t.set(key, val)
    end

    # Equality with `__eq` ('luaV_equalobj').
    protected def equal_obj?(a : Value, b : Value) : Bool
      if a.is_a?(Table) && b.is_a?(Table)
        return true if a.same?(b)
        tm = fast_tm(a.metatable, TM::EQ)
        tm = fast_tm(b.metatable, TM::EQ) if tm.nil?
      elsif a.is_a?(Userdata) && b.is_a?(Userdata)
        return true if a.same?(b)
        tm = fast_tm(a.metatable, TM::EQ)
        tm = fast_tm(b.metatable, TM::EQ) if tm.nil?
      else
        return Values.raw_equal?(a, b)
      end
      return false if tm.nil?
      Values.truthy?(call_tm_res(tm, a, b))
    end

    # `a < b` ('luaV_lessthan').
    protected def less_than?(a : Value, b : Value) : Bool
      if a.is_a?(Int64 | Float64) && b.is_a?(Int64 | Float64)
        Coroutine.lt_num?(a, b)
      elsif a.is_a?(Str) && b.is_a?(Str)
        (a <=> b) < 0
      else
        call_order_tm(a, b, TM::LT)
      end
    end

    # `a <= b` ('luaV_lessequal').
    protected def less_equal?(a : Value, b : Value) : Bool
      if a.is_a?(Int64 | Float64) && b.is_a?(Int64 | Float64)
        Coroutine.le_num?(a, b)
      elsif a.is_a?(Str) && b.is_a?(Str)
        (a <=> b) <= 0
      else
        call_order_tm(a, b, TM::LE)
      end
    end

    # Whether *i* converts to a float exactly ('l_intfitsf').
    @[AlwaysInline]
    private def self.int_fits_float?(i : Int64) : Bool
      (i.to_u64! &+ (1_u64 << 53)) <= (2_u64 << 53)
    end

    # 'LTnum'
    protected def self.lt_num?(a : Int64 | Float64, b : Int64 | Float64) : Bool
      if a.is_a?(Int64)
        return a < b if b.is_a?(Int64)
        if int_fits_float?(a)
          a.to_f64 < b
        elsif fi = Numbers.float_to_int?(b, Numbers::F2I::Ceil)
          a < fi
        else
          b > 0
        end
      else
        return a < b if b.is_a?(Float64)
        if int_fits_float?(b)
          a < b.to_f64
        elsif fi = Numbers.float_to_int?(a, Numbers::F2I::Floor)
          fi < b
        else
          a < 0
        end
      end
    end

    # 'LEnum'
    protected def self.le_num?(a : Int64 | Float64, b : Int64 | Float64) : Bool
      if a.is_a?(Int64)
        return a <= b if b.is_a?(Int64)
        if int_fits_float?(a)
          a.to_f64 <= b
        elsif fi = Numbers.float_to_int?(b, Numbers::F2I::Floor)
          a <= fi
        else
          b > 0
        end
      else
        return a <= b if b.is_a?(Float64)
        if int_fits_float?(b)
          a <= b.to_f64
        elsif fi = Numbers.float_to_int?(a, Numbers::F2I::Ceil)
          fi <= b
        else
          a < 0
        end
      end
    end

    # Converts the number at stack index *idx* to a string in place; returns
    # whether the value is a string now ('luaO_tostring' via 'tostring').
    private def to_str_in_place(idx : Int32) : Bool
      case v = @stack[idx]
      when Str     then true
      when Int64   then @stack[idx] = Str.new(Numbers.to_s(v)); true
      when Float64 then @stack[idx] = Str.new(Numbers.to_s(v)); true
      else              false
      end
    end

    # Concatenates the *total* values on top of the stack, leaving the result
    # in place of the first ('luaV_concat').
    protected def concat(total : Int32) : Nil
      return if total == 1
      loop do
        top = @top
        n = 2
        v1 = @stack[top - 2]
        if !v1.is_a?(Str | Int64 | Float64) || !to_str_in_place(top - 1)
          try_concat_tm
        elsif (s2 = @stack[top - 1].as(Str)).bytesize == 0
          to_str_in_place(top - 2)
        elsif v1.is_a?(Str) && v1.bytesize == 0
          @stack[top - 2] = s2
        else
          tl = s2.bytesize
          n = 1
          while n < total && to_str_in_place(top - n - 1)
            l = @stack[top - n - 1].as(Str).bytesize
            if l >= Int32::MAX - tl
              @top = top - total
              run_error("string length overflow")
            end
            tl += l
            n += 1
          end
          @state.check_memory(self, tl)
          buf = Str.buffer(tl)
          pos = 0
          j = n
          while j > 0
            s = @stack[top - j].as(Str)
            buf[pos, s.bytesize].copy_from(s.to_slice)
            pos += s.bytesize
            j -= 1
          end
          @stack[top - n] = Str.new(buf, copy: false)
        end
        total -= n - 1
        @top -= n - 1
        break if total <= 1
      end
    end

    # Stores the length of the value at stack index *rb* into *ra*
    # ('luaV_objlen').
    protected def obj_len(ra : Int32, rb : Int32) : Nil
      v = @stack[rb]
      case v
      when Table
        tm = fast_tm(v.metatable, TM::LEN)
        if tm.nil?
          @stack[ra] = v.length.to_i64!
          return
        end
      when Str
        @stack[ra] = v.bytesize.to_i64
        return
      else
        tm = tm_by_obj(v, TM::LEN)
        type_error(v, "get length of", rb) if tm.nil?
      end
      result = call_tm_res(tm, v, v)
      @stack[ra] = result
    end

    # Prepares a numeric `for` loop; returns whether to skip it ('forprep').
    private def for_prep(ra : Int32) : Bool
      pinit = @stack[ra]
      plimit = @stack[ra + 1]
      pstep = @stack[ra + 2]
      if pinit.is_a?(Int64) && pstep.is_a?(Int64)
        init = pinit
        step = pstep
        run_error("'for' step is zero") if step == 0
        limit = for_limit(init, plimit, step)
        return true unless limit
        count = if step > 0
                  c = limit.to_u64! &- init.to_u64!
                  step != 1 ? c // step.to_u64! : c
                else
                  c = init.to_u64! &- limit.to_u64!
                  c // ((0_i64 &- (step &+ 1)).to_u64! &+ 1_u64)
                end
        @stack[ra] = count.to_i64!
        @stack[ra + 1] = step
        @stack[ra + 2] = init
      else
        flimit = Numbers.to_float?(plimit) || for_error(plimit, "limit")
        fstep = Numbers.to_float?(pstep) || for_error(pstep, "step")
        finit = Numbers.to_float?(pinit) || for_error(pinit, "initial value")
        run_error("'for' step is zero") if fstep == 0
        return true if 0 < fstep ? flimit < finit : finit < flimit
        @stack[ra] = flimit
        @stack[ra + 1] = fstep
        @stack[ra + 2] = finit
      end
      false
    end

    # Returns the integer limit of a loop, or `nil` to skip it ('forlimit').
    private def for_limit(init : Int64, lim : Value, step : Int64) : Int64?
      limit = Numbers.to_integer?(lim, step < 0 ? Numbers::F2I::Ceil : Numbers::F2I::Floor)
      unless limit
        flim = Numbers.to_float?(lim) || for_error(lim, "limit")
        if 0 < flim
          return if step < 0
          limit = Int64::MAX
        else
          return if step > 0
          limit = Int64::MIN
        end
      end
      (step > 0 ? init > limit : init < limit) ? nil : limit
    end

    # Advances a float loop; returns whether to continue ('floatforloop').
    private def float_for_loop(ra : Int32) : Bool
      step = @stack[ra + 1].as(Float64)
      limit = @stack[ra].as(Float64)
      idx = @stack[ra + 2].as(Float64) + step
      if 0 < step ? idx <= limit : limit <= idx
        @stack[ra + 2] = idx
        true
      else
        false
      end
    end

    # Creates a closure of *p* at *ra* ('pushclosure').
    private def push_closure(p : Proto, encup : Pointer(UpVal), base : Int32, ra : Int32) : Nil
      ncl = Closure.new(p)
      @stack[ra] = ncl
      uvs = ncl.upvals
      p.upvalues.each_with_index do |uv, i|
        uvs[i] = uv.instack? ? find_upval(base + uv.idx.to_i32) : encup[uv.idx]
      end
    end
  end
end
