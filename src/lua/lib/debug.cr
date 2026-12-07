module Lua
  private module Lib
    # The debug library ('ldblib.c').
    module DbLib
      LIB_NAME        = Str.new("debug")
      DEFAULT_OPTIONS = Str.new("flnSrtu")
      VALID_OPTIONS   = "SlutnrLf"
      HOOK_NAMES      = {"call", "return", "line", "count", "tail call"}.map { |name| Str.new(name) }
      EXTERNAL_HOOK   = Str.new("external hook")
      NO_NAME         = Str.new("(no name)")
      DEBUG_CHUNKNAME = Str.new("=(debug command)")
      PROMPT          = "lua_debug> "
      WHAT_NAMES      = {"Lua" => Str.new("Lua"), "main" => Str.new("main"), "C" => Str.new("C")}
      EMPTY           = Str.new("")

      K_SOURCE          = Str.new("source")
      K_SHORT_SRC       = Str.new("short_src")
      K_LINEDEFINED     = Str.new("linedefined")
      K_LASTLINEDEFINED = Str.new("lastlinedefined")
      K_WHAT            = Str.new("what")
      K_CURRENTLINE     = Str.new("currentline")
      K_NUPS            = Str.new("nups")
      K_NPARAMS         = Str.new("nparams")
      K_ISVARARG        = Str.new("isvararg")
      K_NAME            = Str.new("name")
      K_NAMEWHAT        = Str.new("namewhat")
      K_FTRANSFER       = Str.new("ftransfer")
      K_NTRANSFER       = Str.new("ntransfer")
      K_ISTAILCALL      = Str.new("istailcall")
      K_EXTRAARGS       = Str.new("extraargs")
      K_ACTIVELINES     = Str.new("activelines")
      K_FUNC            = Str.new("func")

      # Hook that calls the Lua function set with `debug.sethook` ('hookf').
      HOOKF = Hook.new { |co, event, line| DbLib.hookf(co, event, line) }

      FUNCTIONS = {
        {"debug", NativeFunction.new(->DbLib.db_debug(Coroutine))},
        {"getuservalue", NativeFunction.new(->DbLib.db_getuservalue(Coroutine))},
        {"gethook", NativeFunction.new(->DbLib.db_gethook(Coroutine))},
        {"getinfo", NativeFunction.new(->DbLib.db_getinfo(Coroutine))},
        {"getlocal", NativeFunction.new(->DbLib.db_getlocal(Coroutine))},
        {"getregistry", NativeFunction.new(->DbLib.db_getregistry(Coroutine))},
        {"getmetatable", NativeFunction.new(->DbLib.db_getmetatable(Coroutine))},
        {"getupvalue", NativeFunction.new(->DbLib.db_getupvalue(Coroutine))},
        {"upvaluejoin", NativeFunction.new(->DbLib.db_upvaluejoin(Coroutine))},
        {"upvalueid", NativeFunction.new(->DbLib.db_upvalueid(Coroutine))},
        {"setuservalue", NativeFunction.new(->DbLib.db_setuservalue(Coroutine))},
        {"sethook", NativeFunction.new(->DbLib.db_sethook(Coroutine))},
        {"setlocal", NativeFunction.new(->DbLib.db_setlocal(Coroutine))},
        {"setmetatable", NativeFunction.new(->DbLib.db_setmetatable(Coroutine))},
        {"setupvalue", NativeFunction.new(->DbLib.db_setupvalue(Coroutine))},
        {"traceback", NativeFunction.new(->DbLib.db_traceback(Coroutine))},
      }.map { |name, f| {Str.new(name), f} }

      # Registers the `debug` library in *state* ('luaopen_debug').
      def self.open(state : State) : Nil
        funcs = Table.new(0, FUNCTIONS.size)
        FUNCTIONS.each { |name, f| funcs.set(name, f) }
        state.register(LIB_NAME, funcs)
      end

      # Returns the coroutine an optional first thread argument names, and
      # the offset of the remaining arguments ('getthread').
      def self.get_thread(co : Coroutine) : {Coroutine, Int32}
        t = co.arg(1)
        t.is_a?(Coroutine) ? {t, 1} : {co, 0}
      end

      def self.db_getregistry(co : Coroutine) : Int32
        co.push co.state.registry
        1
      end

      def self.db_getmetatable(co : Coroutine) : Int32
        co.push co.state.type_metatable(co.check_any(1))
        1
      end

      def self.db_setmetatable(co : Coroutine) : Int32
        mt = co.arg(2)
        co.arg_type_error(2, "nil or table") if co.none?(2) || !(mt.nil? || mt.is_a?(Table))
        mt = mt.as(Table?)
        case v = co.arg(1)
        when Table, Userdata
          v.metatable = mt
          co.state.check_finalizer(v, mt)
        else
          co.state.set_type_metatable(v, mt)
        end
        co.set_top(1)
        1
      end

      # Userdata made by this shard carry no user values.
      def self.db_getuservalue(co : Coroutine) : Int32
        co.opt_integer(2, 1)
        co.push nil
        1
      end

      def self.db_setuservalue(co : Coroutine) : Int32
        co.opt_integer(3, 1)
        co.arg_type_error(1, "userdata") unless co.arg(1).is_a?(Userdata)
        co.check_any(2)
        co.push nil
        1
      end

      def self.db_getinfo(co : Coroutine) : Int32
        l1, arg = get_thread(co)
        options = co.opt_str(arg + 2, DEFAULT_OPTIONS).to_s
        co.arg_error(arg + 2, "invalid option '>'") if options.starts_with?('>')
        f = co.arg(arg + 1)
        ci = nil
        unless f.is_a?(Function)
          ci = l1.call_at(co.check_integer(arg + 1).to_i32!)
          unless ci
            co.push nil
            return 1
          end
          f = l1.stack[ci.func]
        end
        options.each_char do |c|
          co.arg_error(arg + 2, "invalid option") unless VALID_OPTIONS.includes?(c)
        end
        t = Table.new
        if options.includes?('S')
          source, linedefined, lastlinedefined, what = Coroutine.func_info(f)
          t.set(K_SOURCE, source)
          t.set(K_SHORT_SRC, Str.new(ChunkId.format(source)))
          t.set(K_LINEDEFINED, linedefined.to_i64)
          t.set(K_LASTLINEDEFINED, lastlinedefined.to_i64)
          t.set(K_WHAT, WHAT_NAMES[what])
        end
        t.set(K_CURRENTLINE, (ci ? l1.call_line(ci) : -1).to_i64) if options.includes?('l')
        if options.includes?('u')
          if f.is_a?(Closure)
            p = f.proto
            t.set(K_NUPS, p.upvalues.size.to_i64)
            t.set(K_NPARAMS, p.numparams.to_i64)
            t.set(K_ISVARARG, p.vararg?)
          else
            t.set(K_NUPS, 0_i64)
            t.set(K_NPARAMS, 0_i64)
            t.set(K_ISVARARG, true)
          end
        end
        if options.includes?('n')
          name = ci && l1.call_name(ci)
          t.set(K_NAME, name ? Str.new(name[1]) : nil)
          t.set(K_NAMEWHAT, name ? Str.new(name[0]) : EMPTY)
        end
        if options.includes?('r')
          hooked = !ci.nil? && ci.flag?(CIST::HOOKED)
          t.set(K_FTRANSFER, hooked ? l1.transfer_first.to_i64 : 0_i64)
          t.set(K_NTRANSFER, hooked ? l1.transfer_count.to_i64 : 0_i64)
        end
        if options.includes?('t')
          t.set(K_ISTAILCALL, !ci.nil? && ci.flag?(CIST::TAIL))
          t.set(K_EXTRAARGS, ci ? ((ci.callstatus & CIST::MAX_CCMT) >> CIST::CCMT).to_i64 : 0_i64)
        end
        t.set(K_ACTIVELINES, active_lines(f)) if options.includes?('L')
        t.set(K_FUNC, f) if options.includes?('f')
        co.push t
        1
      end

      # Returns a set of the lines with code in function *f*, or `nil` for a
      # native function ('collectvalidlines').
      def self.active_lines(f : Value) : Table?
        return unless f.is_a?(Closure)
        p = f.proto
        lines = Table.new
        lineinfo = p.lineinfo
        return lines if lineinfo.empty?
        line = p.linedefined
        pc = 0
        if p.vararg?
          # Skips OP_VARARGPREP.
          line = next_line(p, line, 0)
          pc = 1
        end
        while pc < lineinfo.size
          line = next_line(p, line, pc)
          lines.set(line.to_i64, true)
          pc += 1
        end
        lines
      end

      # 'nextline'
      def self.next_line(p : Proto, line : Int32, pc : Int32) : Int32
        info = p.lineinfo[pc]
        info == Proto::ABSLINEINFO ? p.line_at(pc) : line + info
      end

      def self.db_getlocal(co : Coroutine) : Int32
        l1, arg = get_thread(co)
        nvar = co.check_integer(arg + 2).to_i32!
        f = co.arg(arg + 1)
        if f.is_a?(Function)
          co.push(f.is_a?(Closure) ? f.proto.local_name(nvar, 0) : nil)
          return 1
        end
        level = co.check_integer(arg + 1).to_i32!
        ci = l1.call_at(level) || co.arg_error(arg + 1, "level out of range")
        if found = l1.find_local(ci, nvar)
          co.push Str.new(found[0])
          co.push l1.stack[found[1]]
          2
        else
          co.push nil
          1
        end
      end

      def self.db_setlocal(co : Coroutine) : Int32
        l1, arg = get_thread(co)
        level = co.check_integer(arg + 1).to_i32!
        nvar = co.check_integer(arg + 2).to_i32!
        ci = l1.call_at(level) || co.arg_error(arg + 1, "level out of range")
        value = co.check_any(arg + 3)
        if found = l1.find_local(ci, nvar)
          l1.stack[found[1]] = value
          co.push Str.new(found[0])
        else
          co.push nil
        end
        1
      end

      # Returns upvalue *n* of *f*, or `nil` when *f* has no such upvalue.
      def self.upvalue(f : Function, n : Int64) : UpVal?
        f.upvals[n - 1] if f.is_a?(Closure) && 1 <= n <= f.proto.upvalues.size
      end

      def self.upvalue_name(f : Closure, n : Int64) : Str
        f.proto.upvalues[n - 1].name || NO_NAME
      end

      def self.db_getupvalue(co : Coroutine) : Int32
        n = co.check_integer(2)
        f = co.check_function(1)
        uv = upvalue(f, n)
        return 0 unless uv
        co.push upvalue_name(f.as(Closure), n)
        co.push uv.get
        2
      end

      def self.db_setupvalue(co : Coroutine) : Int32
        value = co.check_any(3)
        n = co.check_integer(2)
        f = co.check_function(1)
        uv = upvalue(f, n)
        return 0 unless uv
        uv.set(value)
        co.push upvalue_name(f.as(Closure), n)
        1
      end

      def self.db_upvalueid(co : Coroutine) : Int32
        n = co.check_integer(2)
        f = co.check_function(1)
        co.push upvalue(f, n).try(&.id)
        1
      end

      # Checks that argument *argf* is a function with the upvalue in
      # argument *argnup*; returns the upvalue index ('checkupval').
      def self.check_upvalue(co : Coroutine, argf : Int32, argnup : Int32) : Int64
        n = co.check_integer(argnup)
        f = co.check_function(argf)
        co.arg_error(argnup, "invalid upvalue index") unless upvalue(f, n)
        n
      end

      def self.db_upvaluejoin(co : Coroutine) : Int32
        n1 = check_upvalue(co, 1, 2)
        n2 = check_upvalue(co, 3, 4)
        f1 = co.arg(1)
        f2 = co.arg(3)
        co.arg_error(1, "Lua function expected") unless f1.is_a?(Closure)
        co.arg_error(3, "Lua function expected") unless f2.is_a?(Closure)
        f1.upvals[n1 - 1] = f2.upvals[n2 - 1]
        0
      end

      # Calls the hook function of *co* with the event name and the line
      # ('hookf'). A coroutine inherits the hook but not its function.
      def self.hookf(co : Coroutine, event : HookEvent, line : Int32) : Nil
        f = co.hook_function
        return unless f.is_a?(Function)
        func = co.top
        co.push f
        co.push HOOK_NAMES[event.value]
        co.push(line >= 0 ? line.to_i64 : nil)
        co.call_noyield(func, 0)
      end

      # 'makemask'
      def self.make_mask(smask : String, count : Int32) : UInt8
        mask = 0_u8
        mask |= MASK_CALL if smask.includes?('c')
        mask |= MASK_RET if smask.includes?('r')
        mask |= MASK_LINE if smask.includes?('l')
        mask |= MASK_COUNT if count > 0
        mask
      end

      # 'unmakemask'
      def self.unmake_mask(mask : UInt8) : Str
        Str.new(String.build do |io|
          io << 'c' if mask & MASK_CALL != 0
          io << 'r' if mask & MASK_RET != 0
          io << 'l' if mask & MASK_LINE != 0
        end)
      end

      def self.db_sethook(co : Coroutine) : Int32
        l1, arg = get_thread(co)
        if co.none_or_nil?(arg + 1)
          co.set_top(arg + 1)
          l1.hook_function = nil
          l1.set_hook(nil, 0_u8, 0)
        else
          smask = co.check_str(arg + 2).to_s
          co.check_function(arg + 1)
          count = co.opt_integer(arg + 3, 0).to_i32!
          l1.hook_function = co.arg(arg + 1)
          l1.set_hook(HOOKF, make_mask(smask, count), count)
        end
        0
      end

      def self.db_gethook(co : Coroutine) : Int32
        l1, _ = get_thread(co)
        hook = l1.hook
        unless hook
          co.push nil
          return 1
        end
        co.push(hook == HOOKF ? l1.hook_function : EXTERNAL_HOOK)
        co.push unmake_mask(l1.hookmask)
        co.push l1.basehookcount.to_i64
        3
      end

      def self.db_traceback(co : Coroutine) : Int32
        l1, arg = get_thread(co)
        msg = co.to_str?(co.ci.func + arg + 1)
        if msg.nil? && !co.none_or_nil?(arg + 1)
          co.push co.arg(arg + 1)
        else
          level = co.opt_integer(arg + 2, l1.same?(co) ? 1_i64 : 0_i64).to_i32!
          co.push Str.new(l1.traceback(msg.try(&.to_s), level))
        end
        1
      end

      # Runs the lines read from the input of the state until "cont" or the end
      # of the input ('db_debug').
      def self.db_debug(co : Coroutine) : Int32
        state = co.state
        loop do
          state.stderr << PROMPT
          state.stderr.flush
          line = state.stdin.gets(chomp: false)
          return 0 if line.nil? || line == "cont\n"
          base = co.top
          status = co.pcall(base, 0) do
            f = co.state.load_chunk(line.to_slice, DEBUG_CHUNKNAME, "t", co.state.globals)
            co.push f
            co.call_noyield(base, 0)
          end
          unless status.ok?
            state.stderr.write(co.to_display(co.stack[co.top - 1]).to_slice)
            state.stderr << '\n'
            state.stderr.flush
          end
          co.set_top(0)
        end
      end
    end
  end
end
