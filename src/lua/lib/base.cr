module Lua
  # Standard libraries, ported from the C sources ('l*lib.c').
  private module Lib
    # The basic functions ('lbaselib.c').
    module Base
      VERSION_STR    = Str.new("Lua 5.5")
      G_KEY          = Str.new("_G")
      VERSION_KEY    = Str.new("_VERSION")
      METATABLE_KEY  = Str.new("__metatable")
      PAIRS_KEY      = Str.new("__pairs")
      ASSERT_MESSAGE = Str.new("assertion failed!")
      LOAD_NAME      = Str.new("=(load)")
      INCREMENTAL    = Str.new("incremental")
      GENERATIONAL   = Str.new("generational")
      SPACE_CHARS    = " \f\n\r\t\v".to_slice
      TYPE_STRS      = Values::TYPE_NAMES.to_h { |name| {name, Str.new(name)} }

      GC_OPTIONS = {"stop", "restart", "collect", "count", "step", "isrunning", "generational", "incremental", "param"}
      GC_PARAMS  = {"minormul", "majorminor", "minormajor", "pause", "stepmul", "stepsize"}

      NEXT        = NativeFunction.new(->Base.b_next(Coroutine))
      IPAIRS_AUX  = NativeFunction.new(->Base.ipairs_aux(Coroutine))
      PAIRS_CONT  = Continuation.new { |_, _, _| 4 }
      FINISH_CALL = Continuation.new { |co, status, extra| Base.finish_pcall(co, status, extra) }
      DOFILE_CONT = Continuation.new { |co, _, _| co.arg_count - 1 }
      STDIN_NAME  = Str.new("=stdin")
      BOM         = Bytes[0xEF, 0xBB, 0xBF]
      # Bytes read at a time from a file to load.
      READ_SIZE = 64 * 1024

      FUNCTIONS = {
        {"assert", NativeFunction.new(->Base.b_assert(Coroutine))},
        {"collectgarbage", NativeFunction.new(->Base.b_collectgarbage(Coroutine))},
        {"dofile", NativeFunction.new(->Base.b_dofile(Coroutine))},
        {"error", NativeFunction.new(->Base.b_error(Coroutine))},
        {"getmetatable", NativeFunction.new(->Base.b_getmetatable(Coroutine))},
        {"ipairs", NativeFunction.new(->Base.b_ipairs(Coroutine))},
        {"loadfile", NativeFunction.new(->Base.b_loadfile(Coroutine))},
        {"load", NativeFunction.new(->Base.b_load(Coroutine))},
        {"next", NEXT},
        {"pairs", NativeFunction.new(->Base.b_pairs(Coroutine))},
        {"pcall", NativeFunction.new(->Base.b_pcall(Coroutine))},
        {"print", NativeFunction.new(->Base.b_print(Coroutine))},
        {"warn", NativeFunction.new(->Base.b_warn(Coroutine))},
        {"rawequal", NativeFunction.new(->Base.b_rawequal(Coroutine))},
        {"rawlen", NativeFunction.new(->Base.b_rawlen(Coroutine))},
        {"rawget", NativeFunction.new(->Base.b_rawget(Coroutine))},
        {"rawset", NativeFunction.new(->Base.b_rawset(Coroutine))},
        {"select", NativeFunction.new(->Base.b_select(Coroutine))},
        {"setmetatable", NativeFunction.new(->Base.b_setmetatable(Coroutine))},
        {"tonumber", NativeFunction.new(->Base.b_tonumber(Coroutine))},
        {"tostring", NativeFunction.new(->Base.b_tostring(Coroutine))},
        {"type", NativeFunction.new(->Base.b_type(Coroutine))},
        {"xpcall", NativeFunction.new(->Base.b_xpcall(Coroutine))},
      }.map { |name, f| {Str.new(name), f} }

      # Sets the basic functions in the globals of *state* ('luaopen_base').
      def self.open(state : State) : Nil
        g = state.globals
        FUNCTIONS.each { |name, f| g.set(name, f) }
        g.set(G_KEY, g)
        g.set(VERSION_KEY, VERSION_STR)
      end

      def self.b_print(co : Coroutine) : Int32
        n = co.arg_count
        out = co.state.stdout
        1.upto(n) do |i|
          out.write_byte('\t'.ord.to_u8) if i > 1
          out.write co.to_display(co.arg(i)).to_slice
        end
        out.write_byte('\n'.ord.to_u8)
        out.flush
        0
      end

      def self.b_warn(co : Coroutine) : Int32
        n = co.arg_count
        co.check_str(1)
        2.upto(n) { |i| co.check_str(i) }
        1.upto(n - 1) { |i| co.state.warn(co.arg(i).as(Str), true) }
        co.state.warn(co.arg(n).as(Str), false)
        0
      end

      # Converts *s* in *base* to an integer, or returns `nil` ('b_str2int').
      def self.str_to_int(s : Bytes, base : Int32) : Int64?
        i = 0
        while i < s.size && SPACE_CHARS.includes?(s[i])
          i += 1
        end
        neg = false
        if i < s.size && s[i] == '-'.ord
          neg = true
          i += 1
        elsif i < s.size && s[i] == '+'.ord
          i += 1
        end
        return unless i < s.size && s[i].unsafe_chr.ascii_alphanumeric?
        n = 0_u64
        while i < s.size && (c = s[i].unsafe_chr).ascii_alphanumeric?
          digit = c.ascii_number? ? c.ord - '0'.ord : c.upcase.ord - 'A'.ord + 10
          return if digit >= base
          n = n &* base &+ digit
          i += 1
        end
        while i < s.size && SPACE_CHARS.includes?(s[i])
          i += 1
        end
        return unless i == s.size
        (neg ? 0_u64 &- n : n).to_i64!
      end

      def self.b_tonumber(co : Coroutine) : Int32
        if co.none_or_nil?(2)
          v = co.arg(1)
          if v.is_a?(Int64 | Float64)
            co.set_top(1)
            return 1
          end
          if v.is_a?(Str) && (n = Numbers.str_to_number(v))
            co.push n
            return 1
          end
          co.check_any(1)
        else
          base = co.check_integer(2)
          s = co.arg(1)
          co.arg_type_error(1, "string") unless s.is_a?(Str)
          co.arg_error(2, "base out of range") unless 2 <= base <= 36
          if n = str_to_int(s.to_slice, base.to_i32)
            co.push n
            return 1
          end
        end
        co.push nil
        1
      end

      def self.b_error(co : Coroutine) : Int32
        level = co.opt_integer(2, 1).to_i32!
        co.set_top(1)
        value = co.arg(1)
        if value.is_a?(Str) && level > 0
          position = co.where(level).to_slice
          bytes = Str.buffer(position.size + value.bytesize)
          position.copy_to(bytes)
          value.to_slice.copy_to(bytes + position.size)
          value = Str.new(bytes, false)
        end
        co.push value
        ERRORED
      end

      def self.b_getmetatable(co : Coroutine) : Int32
        mt = co.metatable_of(co.check_any(1))
        if mt
          protected_mt = mt.get_str(METATABLE_KEY)
          co.push protected_mt.nil? ? mt : protected_mt
        else
          co.push nil
        end
        1
      end

      def self.b_setmetatable(co : Coroutine) : Int32
        mt = co.arg(2)
        t = co.check_table(1)
        if co.none?(2) || !(mt.nil? || mt.is_a?(Table))
          co.arg_type_error(2, "nil or table")
        end
        unless co.meta_field(t, METATABLE_KEY).nil?
          co.error("cannot change a protected metatable")
        end
        t.metatable = mt = mt.as(Table?)
        co.state.check_finalizer(t, mt)
        co.set_top(1)
        1
      end

      def self.b_rawequal(co : Coroutine) : Int32
        a = co.check_any(1)
        b = co.check_any(2)
        co.push Values.raw_equal?(a, b)
        1
      end

      def self.b_rawlen(co : Coroutine) : Int32
        case v = co.arg(1)
        when Table then co.push v.length.to_i64!
        when Str   then co.push v.bytesize.to_i64
        else            co.arg_type_error(1, "table or string")
        end
        1
      end

      def self.b_rawget(co : Coroutine) : Int32
        t = co.check_table(1)
        key = co.check_any(2)
        co.push t.get(key)
        1
      end

      def self.b_rawset(co : Coroutine) : Int32
        t = co.check_table(1)
        key = co.check_any(2)
        value = co.check_any(3)
        co.raw_set(t, key, value)
        co.set_top(1)
        1
      end

      def self.b_collectgarbage(co : Coroutine) : Int32
        state = co.state
        option = co.check_option(1, "collect", GC_OPTIONS)
        if state.gc_finalizing?
          # Inside a finalizer every option fails ('GCSTPGC').
          co.push option == 8 ? -1_i64 : nil
          return 1
        end
        case option
        when 0
          state.gc_stopped = true
          co.push 0_i64
        when 1
          state.gc_stopped = false
          co.push 0_i64
        when 2
          state.collect_garbage(co)
          GC.collect # semcheck:disable ManualGCCollect -- collectgarbage("collect") asks for it
          co.push 0_i64
        when 3
          co.push state.gc_count
        when 4
          co.push state.gc_step(co, co.opt_integer(2, 0))
        when 5
          co.push !state.gc_stopped?
        when 6, 7
          co.push state.gc_generational? ? GENERATIONAL : INCREMENTAL
          state.gc_generational = option == 6
        else
          param = co.check_option(2, nil, GC_PARAMS)
          value = co.opt_integer(3, -1).to_i32!
          co.push state.gc_param(param, value.to_i64)
        end
        1
      end

      def self.b_type(co : Coroutine) : Int32
        v = co.check_any(1)
        co.push TYPE_STRS[Values.type_name(v)]
        1
      end

      def self.b_next(co : Coroutine) : Int32
        t = co.check_table(1)
        co.set_top(2)
        if entry = t.next(co.arg(2))
          co.push entry[0]
          co.push entry[1]
          2
        else
          co.push nil
          1
        end
      end

      def self.b_pairs(co : Coroutine) : Int32
        t = co.check_any(1)
        tm = co.meta_field(t, PAIRS_KEY)
        if tm.nil?
          co.push NEXT
          co.push t
          co.push nil
          co.push nil
        else
          co.push tm
          co.push t
          co.call_k(1, 4, 0_i64, PAIRS_CONT)
        end
        4
      end

      def self.ipairs_aux(co : Coroutine) : Int32
        i = co.check_integer(2) &+ 1
        co.push i
        t = co.arg(1)
        v = t.is_a?(Table) ? t.get_int(i) : nil
        v = co.finish_get(t, i, -1) if v.nil?
        co.push v
        v.nil? ? 1 : 2
      end

      def self.b_ipairs(co : Coroutine) : Int32
        t = co.check_any(1)
        co.push IPAIRS_AUX
        co.push t
        co.push 0_i64
        3
      end

      # Returns the mode argument at *arg* ('getMode').
      def self.load_mode(co : Coroutine, arg : Int32) : String?
        return if co.none_or_nil?(arg)
        mode = co.check_str(arg).to_s
        co.arg_error(arg, "invalid mode") if mode.includes?('B')
        mode
      end

      # Returns a source reader calling the reader function at argument 1 for
      # each piece; `nil` ends the source ('generic_reader').
      def self.reader(co : Coroutine) : Proc(Bytes?)
        reader = co.arg(1)
        -> do
          co.check_stack(2)
          func = co.top
          co.push reader
          co.call_noyield(func, 1)
          case piece = co.pop
          when Nil
            nil
          when Str
            piece.to_slice
          when Int64, Float64
            Numbers.to_s(piece).to_slice
          else
            co.error("reader function must return a string")
          end
        end
      end

      def self.b_load(co : Coroutine) : Int32
        s = co.to_str?(co.ci.func + 1)
        mode = load_mode(co, 3)
        env = co.none?(4) ? co.state.globals : co.arg(4)
        if s
          chunkname = co.opt_str(2, s)
        else
          chunkname = co.opt_str(2, LOAD_NAME)
          co.check_function(1)
        end
        base = co.top
        status = co.pcall(base, 0) do
          if s
            co.push co.state.load_chunk(s.to_slice, chunkname, mode, env, trusted: false)
          else
            reader = reader(co)
            first = reader.call
            if first.nil? || first.empty?
              co.push co.state.load_chunk(Bytes.empty, chunkname, mode, env, trusted: false)
            else
              co.push co.state.load_chunk(first, chunkname, mode, env, reader, trusted: false)
            end
          end
        end
        return 1 if status.ok?
        co.push co[base]
        co[base] = nil
        2
      end

      # Reads the file *fname*, or the standard input when `nil`, through
      # the file system of the state; raises the load error when it cannot.
      private def self.read_file(co : Coroutine, fname : Str?) : Bytes
        state = co.state
        begin
          io = fname ? state.files.open(fname.to_s, "r") : state.stdin
        rescue ex : IO::Error
          raise RuntimeError.new(Str.new("cannot open #{fname}: #{IoLib.error_message(ex)}"))
        end
        b = IO::Memory.new
        buffer = Bytes.new(READ_SIZE)
        begin
          while (n = io.read(buffer)) > 0
            b.write(buffer[0, n])
            IoLib.count(co, b)
          end
        rescue ex : IO::Error
          raise RuntimeError.new(Str.new("cannot read #{fname || "stdin"}: #{IoLib.error_message(ex)}"))
        ensure
          io.close if fname
        end
        b.to_slice
      end

      # Loads the file *fname*, or the standard input when `nil`, skipping
      # a byte order mark and a first line starting with '#'
      # ('luaL_loadfilex').
      private def self.load_file(co : Coroutine, fname : Str?, mode : String?, env : Value) : Closure
        source = read_file(co, fname)
        source += BOM.size if source.size >= BOM.size && source[0, BOM.size] == BOM
        if source.size > 0 && source[0] == '#'.ord
          eol = source.index('\n'.ord.to_u8)
          source = eol ? source + eol : Bytes.empty
          source = "\n".to_slice if source.empty?
          source = source[1..] if source.size > 1 && source[1] == 0x1b_u8
        end
        chunkname = fname ? Str.new("@#{fname}") : STDIN_NAME
        co.state.load_chunk(source, chunkname, mode, env, trusted: false)
      end

      def self.b_loadfile(co : Coroutine) : Int32
        fname = co.none_or_nil?(1) ? nil : co.check_str(1)
        mode = load_mode(co, 2)
        env = co.none?(3) ? co.state.globals : co.arg(3)
        base = co.top
        status = co.pcall(base, 0) { co.push load_file(co, fname, mode, env) }
        return 1 if status.ok?
        co.push co[base]
        co[base] = nil
        2
      end

      def self.b_dofile(co : Coroutine) : Int32
        fname = co.none_or_nil?(1) ? nil : co.check_str(1)
        co.set_top(1)
        co.push load_file(co, fname, nil, co.state.globals)
        co.call_k(0, MULTRET, 0_i64, DOFILE_CONT)
        co.arg_count - 1
      end

      def self.b_assert(co : Coroutine) : Int32
        return co.arg_count if Values.truthy?(co.arg(1))
        co.check_any(1)
        message = co.none?(2) ? ASSERT_MESSAGE : co.arg(2)
        co.set_top(0)
        co.push message
        b_error(co)
      end

      def self.b_select(co : Coroutine) : Int32
        n = co.arg_count
        first = co.arg(1)
        if first.is_a?(Str) && first.bytesize > 0 && first.to_slice[0] == '#'.ord
          co.push (n - 1).to_i64
          return 1
        end
        i = co.check_integer(1)
        if i < 0
          i = n.to_i64 + i
        elsif i > n
          i = n.to_i64
        end
        co.arg_error(1, "index out of range") unless 1 <= i
        n - i.to_i32
      end

      # Returns the results of `pcall` and `xpcall` ('finishpcall').
      def self.finish_pcall(co : Coroutine, status : Status, extra : Int64) : Int32
        if status.error?
          co.push false
          co.push co[co.top - 2]
          2
        else
          co.arg_count - extra.to_i32
        end
      end

      def self.b_pcall(co : Coroutine) : Int32
        co.check_any(1)
        base = co.ci.func + 1
        co.push nil
        (co.top - 1).downto(base + 1) { |i| co[i] = co[i - 1] }
        co[base] = true
        status = co.pcall_k(co.arg_count - 2, MULTRET, 0, 0_i64, FINISH_CALL)
        finish_pcall(co, status, 0_i64)
      end

      def self.b_xpcall(co : Coroutine) : Int32
        n = co.arg_count
        co.check_function(2)
        base = co.ci.func
        f = co.arg(1)
        co.push nil
        co.push nil
        (co.top - 1).downto(base + 5) { |i| co[i] = co[i - 2] }
        co[base + 3] = true
        co[base + 4] = f
        status = co.pcall_k(n - 2, MULTRET, base + 2, 2_i64, FINISH_CALL)
        finish_pcall(co, status, 2_i64)
      end

      def self.b_tostring(co : Coroutine) : Int32
        co.push co.to_display(co.check_any(1))
        1
      end
    end
  end
end
