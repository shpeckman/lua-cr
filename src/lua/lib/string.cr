module Lua
  private module Lib
    # The string library ('lstrlib.c').
    module StrLib
      NAME      = Str.new("string")
      EMPTY     = Str.new("")
      INDEX_KEY = Str.new("__index")

      # Maximum size of a string or of a `string.rep` result ('MAX_SIZE').
      MAX_SIZE = Int64::MAX

      FUNCTIONS = {
        {"byte", NativeFunction.new(->StrLib.str_byte(Coroutine))},
        {"char", NativeFunction.new(->StrLib.str_char(Coroutine))},
        {"dump", NativeFunction.new(->StrLib.str_dump(Coroutine))},
        {"find", NativeFunction.new(->StrLib.str_find(Coroutine))},
        {"format", NativeFunction.new(->StrLib.str_format(Coroutine))},
        {"gmatch", NativeFunction.new(->StrLib.gmatch(Coroutine))},
        {"gsub", NativeFunction.new(->StrLib.str_gsub(Coroutine))},
        {"len", NativeFunction.new(->StrLib.str_len(Coroutine))},
        {"lower", NativeFunction.new(->StrLib.str_lower(Coroutine))},
        {"match", NativeFunction.new(->StrLib.str_match(Coroutine))},
        {"rep", NativeFunction.new(->StrLib.str_rep(Coroutine))},
        {"reverse", NativeFunction.new(->StrLib.str_reverse(Coroutine))},
        {"sub", NativeFunction.new(->StrLib.str_sub(Coroutine))},
        {"upper", NativeFunction.new(->StrLib.str_upper(Coroutine))},
        {"pack", NativeFunction.new(->StrLib.str_pack(Coroutine))},
        {"packsize", NativeFunction.new(->StrLib.str_packsize(Coroutine))},
        {"unpack", NativeFunction.new(->StrLib.str_unpack(Coroutine))},
      }.map { |name, f| {Str.new(name), f} }

      # Arithmetic metamethods of strings ('stringmetamethods').
      METAMETHODS = {
        {"__add", NativeFunction.new(->(co : Coroutine) { StrLib.arith(co, ArithOp::ADD, "add") })},
        {"__sub", NativeFunction.new(->(co : Coroutine) { StrLib.arith(co, ArithOp::SUB, "sub") })},
        {"__mul", NativeFunction.new(->(co : Coroutine) { StrLib.arith(co, ArithOp::MUL, "mul") })},
        {"__mod", NativeFunction.new(->(co : Coroutine) { StrLib.arith(co, ArithOp::MOD, "mod") })},
        {"__pow", NativeFunction.new(->(co : Coroutine) { StrLib.arith(co, ArithOp::POW, "pow") })},
        {"__div", NativeFunction.new(->(co : Coroutine) { StrLib.arith(co, ArithOp::DIV, "div") })},
        {"__idiv", NativeFunction.new(->(co : Coroutine) { StrLib.arith(co, ArithOp::IDIV, "idiv") })},
        {"__unm", NativeFunction.new(->(co : Coroutine) { StrLib.arith(co, ArithOp::UNM, "unm") })},
      }.map { |name, f| {Str.new(name), f} }

      # Sets the string library in *state* and makes it the `__index` of the
      # metatable of strings ('luaopen_string').
      def self.open(state : State) : Nil
        library = Table.new(0, FUNCTIONS.size)
        FUNCTIONS.each { |name, f| library.set(name, f) }
        mt = Table.new(0, METAMETHODS.size + 1)
        METAMETHODS.each { |name, f| mt.set(name, f) }
        mt.set(INDEX_KEY, library)
        state.set_type_metatable(EMPTY, mt)
        state.register(NAME, library)
      end

      # --- Helpers ----------------------------------------------------------

      # Raises "stack overflow (*msg*)" unless the stack can grow by *n*
      # slots ('luaL_checkstack').
      def self.check_stack(co : Coroutine, n : Int32, msg : String) : Nil
        co.error("stack overflow (#{msg})") unless co.check_stack?(n)
      end

      # Translates a relative initial position (negative means back from the
      # end), clipping it to [1, inf) ('posrelatI').
      def self.posrelat_i(pos : Int64, len : Int64) : Int64
        if pos > 0
          pos
        elsif pos == 0 || pos < -len
          1_i64
        else
          len + pos + 1
        end
      end

      # Returns the optional end position of argument *arg*, with default
      # *default*, clipped to [0, len] ('getendpos').
      def self.end_pos(co : Coroutine, arg : Int32, default : Int64, len : Int64) : Int64
        pos = co.opt_integer(arg, default)
        if pos > len
          len
        elsif pos >= 0
          pos
        elsif pos < -len
          0_i64
        else
          len + pos + 1
        end
      end

      # Raises the error of a result too large for memory.
      def self.too_large_for_memory : NoReturn
        raise RuntimeError.new(Str.new("not enough memory"), Status::ERRMEM)
      end

      # Appends the string form of the string or number *v* to *b*
      # ('luaL_addvalue').
      def self.add_value(b : IO::Memory, v : Str | Int64 | Float64) : Nil
        case v
        in Str     then b.write(v.to_slice)
        in Int64   then b << v
        in Float64 then b << Numbers.to_s(v)
        end
      end

      # Returns the contents of *b* as a string.
      def self.result(b : IO::Memory) : Str
        Str.new(b.to_slice, copy: false)
      end

      # --- Basic functions --------------------------------------------------

      def self.str_len(co : Coroutine) : Int32
        co.push(co.check_str(1).bytesize.to_i64)
        1
      end

      def self.str_sub(co : Coroutine) : Int32
        s = co.check_str(1)
        l = s.bytesize.to_i64
        start = posrelat_i(co.check_integer(2), l)
        stop = end_pos(co, 3, -1_i64, l)
        if start <= stop
          co.push(Str.new(s.to_slice[start - 1, stop - start + 1]))
        else
          co.push(EMPTY)
        end
        1
      end

      def self.str_reverse(co : Coroutine) : Int32
        s = co.check_str(1).to_slice
        l = s.size
        co.push(Str.new(Bytes.new(l) { |i| s[l - i - 1] }, copy: false))
        1
      end

      def self.str_lower(co : Coroutine) : Int32
        s = co.check_str(1).to_slice
        co.push(Str.new(Bytes.new(s.size) { |i| 'A'.ord <= s[i] <= 'Z'.ord ? s[i] + 32 : s[i] }, copy: false))
        1
      end

      def self.str_upper(co : Coroutine) : Int32
        s = co.check_str(1).to_slice
        co.push(Str.new(Bytes.new(s.size) { |i| 'a'.ord <= s[i] <= 'z'.ord ? s[i] - 32 : s[i] }, copy: false))
        1
      end

      def self.str_rep(co : Coroutine) : Int32
        s = co.check_str(1)
        n = co.check_integer(2)
        sep = co.opt_str(3, EMPTY)
        len = s.bytesize.to_i64
        lsep = sep.bytesize.to_i64
        if n <= 0 || (len | lsep) == 0
          co.push(EMPTY)
        elsif len > MAX_SIZE - lsep || len + lsep > MAX_SIZE // n
          co.error("resulting string too large")
        else
          total = n * (len + lsep) - lsep
          # The buffer also needs room for a terminating zero.
          co.error("resulting string too large") if total == MAX_SIZE
          too_large_for_memory if total > Int32::MAX
          co.state.check_memory(co, total)
          r = Str.buffer(total.to_i32)
          src = s.to_slice.to_unsafe
          sp = sep.to_slice.to_unsafe
          p = r.to_unsafe
          (n - 1).times do
            p.copy_from(src, len)
            p += len
            if lsep > 0
              p.copy_from(sp, lsep)
              p += lsep
            end
          end
          p.copy_from(src, len)
          co.push(Str.new(r, copy: false))
        end
        1
      end

      def self.str_byte(co : Coroutine) : Int32
        s = co.check_str(1).to_slice
        l = s.size.to_i64
        pi = co.opt_integer(2, 1_i64)
        posi = posrelat_i(pi, l)
        pose = end_pos(co, 3, pi, l)
        return 0 if posi > pose
        co.error("string slice too long") if pose - posi >= Int32::MAX
        n = (pose - posi).to_i32 + 1
        check_stack(co, n, "string slice too long")
        base = posi.to_i32 - 1
        n.times { |i| co.push(s[base + i].to_i64) }
        n
      end

      def self.str_char(co : Coroutine) : Int32
        n = co.arg_count
        r = Bytes.new(n)
        n.times do |i|
          c = co.check_integer(i + 1)
          co.arg_error(i + 1, "value out of range") unless 0 <= c <= 255
          r[i] = c.to_u8
        end
        co.push(Str.new(r, copy: false))
        1
      end

      def self.str_dump(co : Coroutine) : Int32
        strip = Lua.truthy?(co.arg(2))
        f = co.arg(1)
        co.arg_error(1, "Lua function expected") unless f.is_a?(Closure)
        co.push(Str.new(Dump.new(strip).dump(f.proto), copy: false))
        1
      end

      # --- Metamethods ------------------------------------------------------

      # Returns argument *arg* as a number, converting numeric strings, or
      # `nil` ('tonum').
      def self.tonum(co : Coroutine, arg : Int32) : Int64 | Float64?
        case v = co.arg(arg)
        when Int64, Float64 then v
        when Str            then Numbers.str_to_number(v)
        end
      end

      # Performs arithmetic *op* on the two arguments, coerced to numbers,
      # or tries the metamethod of the second one ('arith').
      def self.arith(co : Coroutine, op : ArithOp, opname : String) : Int32
        if (a = tonum(co, 1)) && (b = tonum(co, 2))
          if b.is_a?(Int64) && b == 0 && a.is_a?(Int64)
            co.run_error("attempt to perform 'n%0'") if op.mod?
            co.run_error("attempt to divide by zero") if op.idiv?
          end
          co.push(Numbers.arith?(op, op.unm? ? b : a, b))
        else
          trymt(co, opname)
        end
        1
      end

      # Calls the metamethod of the second argument, if it has one
      # ('trymt').
      def self.trymt(co : Coroutine, opname : String) : Nil
        co.set_top(2)
        a1 = co.arg(1)
        a2 = co.arg(2)
        mm = a2.is_a?(Str) ? nil : co.meta_field(a2, Str.new("__#{opname}"))
        if mm.nil?
          co.error("attempt to #{opname} a '#{Values.type_name(a1)}' with a '#{Values.type_name(a2)}'")
        end
        func = co.top
        co.push(mm)
        co.push(a1)
        co.push(a2)
        co.call_noyield(func, 1)
      end
    end
  end
end
