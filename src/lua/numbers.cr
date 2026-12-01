module Lua
  # :nodoc:
  @[Link("m")]
  lib LibCMath
    fun fmod(x : Float64, y : Float64) : Float64
  end

  # Arithmetic and bitwise operators, in 'LUA_OPADD' order.
  private enum ArithOp : UInt8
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
  end

  # Numeric conversions and arithmetic with Lua semantics (lobject.c, lvm.c).
  private module Numbers
    # Applies *op* to two numbers without metamethods or string coercion
    # ('luaO_rawarith'); unary operators ignore *b*. Returns `nil` when the
    # operands do not fit the operator, including integer division by zero.
    def self.arith?(op : ArithOp, a : Value, b : Value) : Int64 | Float64 | Nil
      case op
      when .band?, .bor?, .bxor?, .shl?, .shr?, .bnot?
        i1 = to_integer_ns?(a)
        i2 = to_integer_ns?(b)
        int_arith(op, i1, i2) if i1 && i2
      when .div?, .pow?
        n1 = to_float_ns?(a)
        n2 = to_float_ns?(b)
        float_arith(op, n1, n2) if n1 && n2
      else
        if a.is_a?(Int64) && b.is_a?(Int64)
          return nil if (op.mod? || op.idiv?) && b == 0
          int_arith(op, a, b)
        else
          n1 = to_float_ns?(a)
          n2 = to_float_ns?(b)
          float_arith(op, n1, n2) if n1 && n2
        end
      end
    end

    # Integer arithmetic ('intarith'); MOD and IDIV need a non-zero *b*.
    def self.int_arith(op : ArithOp, a : Int64, b : Int64) : Int64
      case op
      in .add?  then a &+ b
      in .sub?  then a &- b
      in .mul?  then a &* b
      in .mod?  then mod(a, b)
      in .idiv? then idiv(a, b)
      in .band? then a & b
      in .bor?  then a | b
      in .bxor? then a ^ b
      in .shl?  then shift_left(a, b)
      in .shr?  then shift_right(a, b)
      in .unm?  then 0_i64 &- a
      in .bnot? then ~a
      in .pow?, .div?
        raise ArgumentError.new("not an integer operator")
      end
    end

    # Float arithmetic ('numarith').
    def self.float_arith(op : ArithOp, a : Float64, b : Float64) : Float64
      case op
      in .add?  then a + b
      in .sub?  then a - b
      in .mul?  then a * b
      in .div?  then a / b
      in .pow?  then pow(a, b)
      in .idiv? then fidiv(a, b)
      in .unm?  then -a
      in .mod?  then fmod(a, b)
      in .band?, .bor?, .bxor?, .shl?, .shr?, .bnot?
        raise ArgumentError.new("not a float operator")
      end
    end

    # Rounding modes for float-to-integer conversion ('F2Imod').
    enum F2I
      Eq
      Floor
      Ceil
    end

    # 2^63: the exclusive upper bound for float-to-integer conversion.
    private MAX_FLOAT_BOUND = -(Int64::MIN.to_f64)

    private MAXBY10S = (Int64::MAX // 10).to_u64
    private MAXLASTD = (Int64::MAX % 10).to_i32

    # Converts *f* to an integer when it has an exact integral value in range.
    @[AlwaysInline]
    def self.float_to_int?(f : Float64) : Int64?
      float_to_int?(f, F2I::Eq)
    end

    # Converts *f* to an integer according to *mode* ('luaV_flttointeger').
    def self.float_to_int?(n : Float64, mode : F2I) : Int64?
      f = n.floor
      if n != f
        return nil if mode.eq?
        f += 1.0 if mode.ceil?
      end
      if f >= Int64::MIN.to_f64 && f < MAX_FLOAT_BOUND
        f.to_i64!
      end
    end

    # Converts *v* to an integer without string coercion ('tointegerns').
    def self.to_integer_ns?(v : Value, mode : F2I = F2I::Eq) : Int64?
      case v
      when Int64   then v
      when Float64 then float_to_int?(v, mode)
      end
    end

    # Converts *v* to an integer, coercing strings ('luaV_tointeger').
    def self.to_integer?(v : Value, mode : F2I = F2I::Eq) : Int64?
      case v
      when Int64   then v
      when Float64 then float_to_int?(v, mode)
      when Str
        case n = str_to_number(v)
        when Int64   then n
        when Float64 then float_to_int?(n, mode)
        end
      end
    end

    # Converts *v* to a float without string coercion ('tonumberns').
    @[AlwaysInline]
    def self.to_float_ns?(v : Value) : Float64?
      case v
      when Float64 then v
      when Int64   then v.to_f64
      end
    end

    # Converts *v* to a float, coercing strings ('luaV_tonumber_').
    def self.to_float?(v : Value) : Float64?
      case v
      when Float64 then v
      when Int64   then v.to_f64
      when Str
        case n = str_to_number(v)
        when Int64   then n.to_f64
        when Float64 then n
        end
      end
    end

    # Converts *v* to a number (integer or float), coercing strings.
    def self.to_number?(v : Value) : Int64 | Float64 | Nil
      case v
      when Int64, Float64 then v
      when Str            then str_to_number(v)
      end
    end

    # Converts the whole string *s* to a number, as 'lua_stringtonumber'
    # does; returns `nil` when *s* is not a numeral.
    def self.str_to_number(s : Str) : Int64 | Float64 | Nil
      str_to_number(s.to_slice)
    end

    # :ditto:
    def self.str_to_number(s : Bytes) : Int64 | Float64 | Nil
      return nil if s.empty? || s.includes?(0_u8)
      str_to_int(s) || str_to_float(s)
    end

    @[AlwaysInline]
    def self.space?(c : UInt8) : Bool
      c == 32_u8 || (9_u8 <= c <= 13_u8)
    end

    @[AlwaysInline]
    def self.digit?(c : UInt8) : Bool
      48_u8 <= c <= 57_u8
    end

    @[AlwaysInline]
    def self.xdigit?(c : UInt8) : Bool
      digit?(c) || (97_u8 <= (c | 0x20_u8) <= 102_u8)
    end

    def self.hex_value(c : UInt8) : Int32
      digit?(c) ? (c - 48_u8).to_i32 : ((c | 0x20_u8) - 97_u8).to_i32 + 10
    end

    # 'l_str2int'
    private def self.str_to_int(s : Bytes) : Int64?
      i = 0
      n = s.size
      while i < n && space?(s[i])
        i += 1
      end
      neg = false
      if i < n && s[i] == '-'.ord
        neg = true
        i += 1
      elsif i < n && s[i] == '+'.ord
        i += 1
      end
      a = 0_u64
      empty = true
      if i + 1 < n && s[i] == '0'.ord && (s[i + 1] | 0x20_u8) == 'x'.ord
        i += 2
        while i < n && xdigit?(s[i])
          a = a &* 16 &+ hex_value(s[i])
          empty = false
          i += 1
        end
      else
        lastd = MAXLASTD + (neg ? 1 : 0)
        while i < n && digit?(s[i])
          d = (s[i] - 48_u8).to_i32
          return nil if a >= MAXBY10S && (a > MAXBY10S || d > lastd)
          a = a &* 10 &+ d
          empty = false
          i += 1
        end
      end
      while i < n && space?(s[i])
        i += 1
      end
      return nil if empty || i != n
      (neg ? 0_u64 &- a : a).to_i64!
    end

    lib LibLocale
      # Leading member of C 'struct lconv'; only read through the pointer
      # 'localeconv' returns.
      struct Lconv
        decimal_point : LibC::Char*
      end

      fun localeconv : Lconv*
    end

    # Longest numeral retried with the locale's decimal point ('L_MAXLENNUM').
    private MAXLENNUM = 200

    # 'l_str2d'. C99 strtod reads both decimal and hexadecimal floats, which
    # is what Lua itself relies on; 'inf' and 'nan' are rejected up front.
    # strtod follows the C locale of the host program, so a numeral it
    # rejects is retried with the locale's decimal point in place of '.'.
    private def self.str_to_float(s : Bytes) : Float64?
      s.each { |c| return nil if (c | 0x20_u8) == 'n'.ord }
      buf = Bytes.new(s.size + 1)
      s.copy_to(buf)
      if r = str_to_float_loc(buf, s.size)
        return r
      end
      dot = s.index('.'.ord.to_u8)
      return nil if dot.nil? || s.size > MAXLENNUM
      point = LibLocale.localeconv.value.decimal_point.value.to_u8!
      return nil if point == '.'.ord
      buf[dot] = point
      str_to_float_loc(buf, s.size)
    end

    # Converts the NUL-terminated *buf* when its first *size* bytes are a
    # numeral followed by spaces ('l_str2dloc').
    private def self.str_to_float_loc(buf : Bytes, size : Int32) : Float64?
      endp = Pointer(LibC::Char).null
      r = LibC.strtod(buf.to_unsafe.as(LibC::Char*), pointerof(endp))
      endpos = (endp.as(UInt8*) - buf.to_unsafe).to_i32
      return nil if endpos == 0
      while endpos < size && space?(buf[endpos])
        endpos += 1
      end
      endpos == size ? r : nil
    end

    # Formats *n* as Lua's `tostring` does.
    def self.to_s(n : Int64) : String
      n.to_s
    end

    # :ditto:
    def self.to_s(n : Float64) : String
      buf = uninitialized UInt8[64]
      len = format_float(buf.to_unsafe, n, "%.15g")
      check = LibC.strtod(buf.to_unsafe.as(LibC::Char*), nil)
      len = format_float(buf.to_unsafe, n, "%.17g") if check != n && !n.nan?
      s = String.new(buf.to_unsafe, len)
      if s.each_byte.all? { |c| c == '-'.ord || digit?(c) }
        s + ".0"
      else
        s
      end
    end

    private def self.format_float(buf : UInt8*, n : Float64, fmt : String) : Int32
      LibC.snprintf(buf.as(LibC::Char*), 64, fmt, n)
    end

    # Integer floor division; *b* must not be zero ('luaV_idiv').
    @[AlwaysInline]
    def self.idiv(a : Int64, b : Int64) : Int64
      if b.to_u64! &+ 1_u64 <= 1_u64 # b is 0 or -1
        0_i64 &- a                   # b == -1 (zero is checked by the caller)
      else
        q = a.tdiv(b)
        (a ^ b) < 0 && a.remainder(b) != 0 ? q - 1 : q
      end
    end

    # Integer floor modulo; *b* must not be zero ('luaV_mod').
    @[AlwaysInline]
    def self.mod(a : Int64, b : Int64) : Int64
      if b.to_u64! &+ 1_u64 <= 1_u64
        0_i64
      else
        r = a.remainder(b)
        r != 0 && (r ^ b) < 0 ? r + b : r
      end
    end

    # Float modulo with Lua's sign rules ('luai_nummod').
    @[AlwaysInline]
    def self.fmod(a : Float64, b : Float64) : Float64
      m = LibCMath.fmod(a, b)
      if (m > 0) ? b < 0 : (m < 0 && b > 0)
        m += b
      end
      m
    end

    # Float floor division ('luai_numidiv').
    @[AlwaysInline]
    def self.fidiv(a : Float64, b : Float64) : Float64
      (a / b).floor
    end

    # Float exponentiation ('luai_numpow').
    @[AlwaysInline]
    def self.pow(a : Float64, b : Float64) : Float64
      b == 2.0 ? a * a : a ** b
    end

    # Logical shift left; negative *y* shifts right ('luaV_shiftl').
    def self.shift_left(x : Int64, y : Int64) : Int64
      if y < 0
        y <= -64 ? 0_i64 : (x.to_u64! >> (-y)).to_i64!
      else
        y >= 64 ? 0_i64 : (x.to_u64! << y).to_i64!
      end
    end

    # Logical shift right ('luaV_shiftr').
    @[AlwaysInline]
    def self.shift_right(x : Int64, y : Int64) : Int64
      shift_left(x, 0_i64 &- y)
    end

    # Returns ceil(log2(*x*)) for *x* > 0 ('luaO_ceillog2').
    def self.ceil_log2(x : UInt32) : Int32
      x == 1 ? 0 : 32 - (x - 1).leading_zeros_count.to_i32
    end

    # Encodes *x* (at most 0x7FFFFFFF) in Lua's extended UTF-8 ('luaO_utf8esc').
    def self.utf8_escape(x : UInt32) : Bytes
      buf = Bytes.new(8)
      n = 1
      if x < 0x80
        buf[7] = x.to_u8
      else
        mfb = 0x3f_u32
        loop do
          buf[8 - n] = (0x80_u32 | (x & 0x3f)).to_u8
          n += 1
          x >>= 6
          mfb >>= 1
          break unless x > mfb
        end
        buf[8 - n] = (((~mfb) << 1) | x).to_u8!
      end
      buf[8 - n, n]
    end
  end
end
