module Lua
  private module Lib
    module StrLib
      # --- Format ------------------------------------------------------------

      # Valid flags of the conversions ('L_FMTFLAGSF', 'L_FMTFLAGSX',
      # 'L_FMTFLAGSI', 'L_FMTFLAGSU', 'L_FMTFLAGSC').
      FMT_FLAGS_F = "-+#0 ".to_slice
      FMT_FLAGS_X = "-#0".to_slice
      FMT_FLAGS_I = "-+0 ".to_slice
      FMT_FLAGS_U = "-0".to_slice
      FMT_FLAGS_C = "-".to_slice

      # Characters spanned by a conversion before its specifier.
      FMT_SPAN = "-+#0 123456789.".to_slice

      # Maximum size of a conversion specification ('MAX_FORMAT').
      MAX_FORMAT = 32

      # Size of the buffer of a formatted item; more than the largest item,
      # '%99.99f' of the largest float ('MAX_ITEMF').
      ITEM_BUFFER = 512

      # Longest string that Lua internalizes ('LUAI_MAXSHORTLEN').
      MAXSHORTLEN = 40

      def self.str_format(co : Coroutine) : Int32
        top = co.arg_count
        arg = 1
        fmt = co.check_str(1).to_slice
        size = fmt.size
        b = IO::Memory.new(size + 16)
        buff = uninitialized UInt8[ITEM_BUFFER]
        i = 0
        while i < size
          c = fmt[i]
          i += 1
          if c != L_ESC
            b.write_byte(c)
          elsif i < size && fmt[i] == L_ESC
            b.write_byte(L_ESC)
            i += 1
          else
            arg += 1
            co.arg_error(arg, "no value") if arg > top
            start = i
            while i < size && FMT_SPAN.includes?(fmt[i])
              i += 1
            end
            len = i - start
            co.error("invalid format (too long)") if len + 1 >= MAX_FORMAT - 10
            spec = i < size ? fmt[i] : 0_u8
            # The conversion is kept NUL-terminated for the C library, with
            # room for a length modifier.
            form = uninitialized UInt8[MAX_FORMAT]
            form[0] = L_ESC
            (form.to_unsafe + 1).copy_from(fmt.to_unsafe + start, len)
            form[len + 1] = spec
            form[len + 2] = 0_u8
            i += 1
            formlen = spec == 0 ? len + 1 : len + 2
            nb = format_item(co, b, buff.to_slice, form.to_slice[0, formlen], spec, arg)
            b.write(buff.to_slice[0, nb])
          end
        end
        co.push(result(b))
        1
      end

      # Formats argument *arg* with conversion *form* into *buff*, returning
      # the size of the result, or appends it to *b* and returns 0.
      def self.format_item(co : Coroutine, b : IO::Memory, buff : Bytes, form : Bytes, spec : UInt8, arg : Int32) : Int32
        case spec.unsafe_chr
        when 'c'
          check_format(co, form, FMT_FLAGS_C, false)
          snprintf(buff, form, co.check_integer(arg).to_i32!)
        when 'd', 'i'
          format_int(co, buff, form, arg, FMT_FLAGS_I)
        when 'u'
          format_int(co, buff, form, arg, FMT_FLAGS_U)
        when 'o', 'x', 'X'
          format_int(co, buff, form, arg, FMT_FLAGS_X)
        when 'a', 'A'
          check_format(co, form, FMT_FLAGS_F, true)
          snprintf(buff, form, co.check_number(arg).to_f64)
        when 'e', 'E', 'f', 'g', 'G'
          n = co.check_number(arg).to_f64
          check_format(co, form, FMT_FLAGS_F, true)
          snprintf(buff, form, n)
        when 'p'
          ptr = to_pointer(co.arg(arg))
          check_format(co, form, FMT_FLAGS_C, false)
          if ptr.null?
            form[-1] = 's'.ord.to_u8
            snprintf(buff, form, "(null)".to_unsafe)
          else
            snprintf(buff, form, ptr)
          end
        when 'q'
          co.error("specifier '%q' cannot have modifiers") if form.size > 2
          add_literal(co, b, buff, arg)
          0
        when 's'
          s = co.to_display(co.arg(arg))
          if form.size == 2
            b.write(s.to_slice)
            return 0
          end
          co.arg_error(arg, "string contains zeros") if s.to_slice.includes?(0_u8)
          check_format(co, form, FMT_FLAGS_C, true)
          if !form.includes?('.'.ord.to_u8) && s.bytesize >= 100
            b.write(s.to_slice)
            0
          else
            # Strings have no terminating zero, so C sees a copy.
            snprintf(buff, form, String.new(s.to_slice).to_unsafe)
          end
        else
          co.error("invalid conversion '#{String.new(form)}' to 'format'")
        end
      end

      # Formats an integer conversion with the length modifier of
      # `Int64` ('addlenmod').
      def self.format_int(co : Coroutine, buff : Bytes, form : Bytes, arg : Int32, flags : Bytes) : Int32
        n = co.check_integer(arg)
        check_format(co, form, flags, true)
        # *form* lies in a buffer of MAX_FORMAT bytes with room for "ll".
        p = form.to_unsafe + form.size - 1
        spec = p.value
        p[0] = 'l'.ord.to_u8
        p[1] = 'l'.ord.to_u8
        p[2] = spec
        p[3] = 0_u8
        snprintf(buff, Slice.new(form.to_unsafe, form.size + 2), n)
      end

      # Formats one value with the C library; *form* must be followed by a
      # zero byte.
      def self.snprintf(buff : Bytes, form : Bytes | String, value) : Int32
        nb = LibC.snprintf(buff.to_unsafe.as(LibC::Char*), buff.size, form.to_unsafe.as(LibC::Char*), value)
        Math.min(nb, buff.size - 1)
      end

      # Raises an error unless *form* has only *flags*, a width of at most
      # two digits and, if *precision*, a precision of at most two digits
      # ('checkformat').
      def self.check_format(co : Coroutine, form : Bytes, flags : Bytes, precision : Bool) : Nil
        f = form
        i = 1
        while flags.includes?(f[i])
          i += 1
        end
        if f[i] != '0'.ord
          i = skip_2_digits(f, i)
          i = skip_2_digits(f, i + 1) if f[i] == '.'.ord && precision
        end
        co.error("invalid conversion specification: '#{String.new(form)}'") unless alpha?(f[i].to_i32)
      end

      # Skips at most two digits ('get2digits').
      def self.skip_2_digits(f : Bytes, i : Int32) : Int32
        if digit?(f[i].to_i32)
          i += 1
          i += 1 if digit?(f[i].to_i32)
        end
        i
      end

      # Returns the address `%p` shows for *v*, or null for values that are
      # not objects ('lua_topointer').
      def self.to_pointer(v : Value) : Pointer(Void)
        case v
        when Str
          # Lua internalizes short strings, so equal ones share an address.
          if v.bytesize <= MAXSHORTLEN
            Pointer(Void).new(v.to_slice.hash | 1_u64)
          else
            Pointer(Void).new(v.object_id)
          end
        when Table, Function, Coroutine, Userdata
          Pointer(Void).new(v.object_id)
        else
          Pointer(Void).null
        end
      end

      # Appends argument *arg* as a Lua literal ('addliteral').
      def self.add_literal(co : Coroutine, b : IO::Memory, buff : Bytes, arg : Int32) : Nil
        case v = co.arg(arg)
        when Str
          add_quoted(b, v.to_slice)
        when Int64
          # The minimum integer has no decimal literal.
          if v == Int64::MIN
            b.write(buff[0, snprintf(buff, "0x%llx", v)])
          else
            b << v
          end
        when Float64
          if v == Float64::INFINITY
            b << "1e9999"
          elsif v == -Float64::INFINITY
            b << "-1e9999"
          elsif v.nan?
            b << "(0/0)"
          else
            b.write(buff[0, snprintf(buff, "%a", v)])
          end
        when Nil, Bool
          b.write(co.to_display(v).to_slice)
        else
          co.arg_error(arg, "value has no literal form")
        end
      end

      # Appends *s* as a quoted string literal ('addquoted').
      def self.add_quoted(b : IO::Memory, s : Bytes) : Nil
        b.write_byte('"'.ord.to_u8)
        s.each_with_index do |c, i|
          if c == '"'.ord || c == '\\'.ord || c == '\n'.ord
            b.write_byte('\\'.ord.to_u8)
            b.write_byte(c)
          elsif c < 32 || c == 127
            b.write_byte('\\'.ord.to_u8)
            if i + 1 < s.size && digit?(s[i + 1].to_i32)
              b.write_byte('0'.ord.to_u8 + c // 100)
              b.write_byte('0'.ord.to_u8 + c // 10 % 10)
              b.write_byte('0'.ord.to_u8 + c % 10)
            else
              b << c
            end
          else
            b.write_byte(c)
          end
        end
        b.write_byte('"'.ord.to_u8)
      end
    end
  end
end
