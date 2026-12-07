module Lua
  private module Lib
    # The UTF-8 library ('lutf8lib.c').
    module Utf8Lib
      NAME            = Str.new("utf8")
      CHARPATTERN_KEY = Str.new("charpattern")

      # Pattern matching one UTF-8 character: "[\0-\x7F\xC2-\xFD][\x80-\xBF]*"
      # ('UTF8PATT').
      CHARPATTERN = Str.new(Bytes[0x5B, 0x00, 0x2D, 0x7F, 0xC2, 0x2D, 0xFD, 0x5D,
        0x5B, 0x80, 0x2D, 0xBF, 0x5D, 0x2A])

      MAX_UNICODE =   0x10FFFF_u32
      MAX_UTF     = 0x7FFFFFFF_u32
      MSG_INVALID = "invalid UTF-8 code"

      # Minimum code point of each sequence length, rejecting overlong
      # encodings; the first entry rejects a lead byte without continuation
      # bytes.
      LIMITS = StaticArray[~0_u32, 0x80_u32, 0x800_u32, 0x10000_u32, 0x200000_u32, 0x4000000_u32]

      ITER_STRICT = NativeFunction.new(->(co : Coroutine) { Utf8Lib.iter_aux(co, true) })
      ITER_LAX    = NativeFunction.new(->(co : Coroutine) { Utf8Lib.iter_aux(co, false) })

      FUNCTIONS = {
        {"offset", NativeFunction.new(->Utf8Lib.byte_offset(Coroutine))},
        {"codepoint", NativeFunction.new(->Utf8Lib.codepoint(Coroutine))},
        {"char", NativeFunction.new(->Utf8Lib.utf_char(Coroutine))},
        {"len", NativeFunction.new(->Utf8Lib.utf_len(Coroutine))},
        {"codes", NativeFunction.new(->Utf8Lib.iter_codes(Coroutine))},
      }.map { |name, f| {Str.new(name), f} }

      # Registers the `utf8` library in *state* ('luaopen_utf8').
      def self.open(state : State) : Nil
        t = Table.new(0, FUNCTIONS.size + 1)
        FUNCTIONS.each { |name, f| t.set(name, f) }
        t.set(CHARPATTERN_KEY, CHARPATTERN)
        state.register(NAME, t)
      end

      # --- Helpers ----------------------------------------------------------

      # Returns byte *i* of *s*, or 0 past its end, as the C string's
      # terminating '\0' reads.
      @[AlwaysInline]
      def self.byte(s : Bytes, i : Int) : UInt32
        i < s.size ? s.to_unsafe[i].to_u32 : 0_u32
      end

      # 'iscont'
      @[AlwaysInline]
      def self.cont?(c : UInt32) : Bool
        c & 0xC0 == 0x80
      end

      # Translates a relative string position: negative means back from the
      # end ('u_posrelat').
      def self.posrelat(pos : Int64, len : Int64) : Int64
        if pos >= 0
          pos
        elsif 0_u64 &- pos.to_u64! > len.to_u64
          0_i64
        else
          len + pos + 1
        end
      end

      # Decodes the UTF-8 sequence at byte *i* of *s*; returns the index
      # after it and its code point, or `nil` when the sequence is invalid
      # ('utf8_decode').
      def self.decode(s : Bytes, i : Int64, strict : Bool) : {Int64, UInt32}?
        c = byte(s, i)
        if c < 0x80
          res = c
        elsif c >= 0xFE
          return
        else
          res = 0_u32
          count = 0
          while c & 0x40 != 0
            count += 1
            cc = byte(s, i + count)
            return unless cont?(cc)
            res = (res << 6) | (cc & 0x3F)
            c <<= 1
          end
          res |= (c & 0x7F) << (count * 5)
          return if res > MAX_UTF || res < LIMITS[count]
          i += count
        end
        return if strict && (res > MAX_UNICODE || 0xD800_u32 <= res <= 0xDFFF_u32)
        {i + 1, res}
      end

      # --- Library functions ------------------------------------------------

      # utf8.len(s [, i [, j [, lax]]]): the number of characters starting in
      # [i, j], or fail and the position of the first invalid byte.
      def self.utf_len(co : Coroutine) : Int32
        s = co.check_str(1).to_slice
        len = s.size.to_i64
        posi = posrelat(co.opt_integer(2, 1_i64), len)
        posj = posrelat(co.opt_integer(3, -1_i64), len)
        lax = Values.truthy?(co.arg(4))
        co.arg_error(2, "initial position out of bounds") unless 1 <= posi && (posi -= 1) <= len
        co.arg_error(3, "final position out of bounds") unless (posj -= 1) < len
        n = 0_i64
        while posi <= posj
          unless r = decode(s, posi, !lax)
            co.push nil
            co.push posi + 1
            return 2
          end
          posi = r[0]
          n += 1
        end
        co.push n
        1
      end

      # utf8.codepoint(s [, i [, j [, lax]]]): the code points of the
      # characters starting in [i, j].
      def self.codepoint(co : Coroutine) : Int32
        s = co.check_str(1).to_slice
        len = s.size.to_i64
        posi = posrelat(co.opt_integer(2, 1_i64), len)
        pose = posrelat(co.opt_integer(3, posi), len)
        lax = Values.truthy?(co.arg(4))
        co.arg_error(2, "out of bounds") unless posi >= 1
        co.arg_error(3, "out of bounds") unless pose <= len
        return 0 if posi > pose
        co.error("string slice too long") if pose - posi >= Int32::MAX
        StrLib.check_stack(co, (pose - posi).to_i32 + 1, "string slice too long")
        n = 0
        i = posi - 1
        while i < pose
          r = decode(s, i, !lax) || co.error(MSG_INVALID)
          i = r[0]
          co.push r[1].to_i64
          n += 1
        end
        n
      end

      # Returns the UTF-8 encoding of the integer argument *arg*
      # ('pushutfchar').
      def self.utf_char_bytes(co : Coroutine, arg : Int32) : Bytes
        code = co.check_integer(arg).to_u64!
        co.arg_error(arg, "value out of range") unless code <= MAX_UTF
        Numbers.utf8_escape(code.to_u32)
      end

      # utf8.char(...): the concatenated encodings of the code points.
      def self.utf_char(co : Coroutine) : Int32
        n = co.arg_count
        if n == 1
          co.push Str.new(utf_char_bytes(co, 1))
        else
          b = IO::Memory.new
          (1..n).each { |i| b.write(utf_char_bytes(co, i)) }
          co.push StrLib.result(b)
        end
        1
      end

      # utf8.offset(s, n [, i]): the start and end positions of the n-th
      # character counting from position i; 0 means the character at i.
      def self.byte_offset(co : Coroutine) : Int32
        s = co.check_str(1).to_slice
        len = s.size.to_i64
        n = co.check_integer(2)
        posi = posrelat(co.opt_integer(3, n >= 0 ? 1_i64 : len + 1), len)
        co.arg_error(3, "position out of bounds") unless 1 <= posi && (posi -= 1) <= len
        if n == 0
          while posi > 0 && cont?(byte(s, posi))
            posi -= 1
          end
        else
          co.error("initial position is a continuation byte") if cont?(byte(s, posi))
          if n < 0
            while n < 0 && posi > 0
              posi -= 1
              while posi > 0 && cont?(byte(s, posi))
                posi -= 1
              end
              n += 1
            end
          else
            n -= 1
            while n > 0 && posi < len
              posi += 1
              while cont?(byte(s, posi))
                posi += 1
              end
              n -= 1
            end
          end
        end
        if n != 0
          co.push nil
          return 1
        end
        co.push posi + 1
        if byte(s, posi) & 0x80 != 0
          co.error("initial position is a continuation byte") if cont?(byte(s, posi))
          while cont?(byte(s, posi + 1))
            posi += 1
          end
        end
        co.push posi + 1
        2
      end

      # Iterator of `utf8.codes`: the position and code point of the
      # character after byte position *control* ('iter_aux').
      def self.iter_aux(co : Coroutine, strict : Bool) : Int32
        s = co.check_str(1).to_slice
        len = s.size.to_u64
        n = (Numbers.to_integer?(co.arg(2)) || 0_i64).to_u64!
        while n < len && cont?(byte(s, n))
          n += 1
        end
        return 0 if n >= len
        r = decode(s, n.to_i64, strict)
        co.error(MSG_INVALID) if r.nil? || cont?(byte(s, r[0]))
        co.push (n + 1).to_i64
        co.push r[1].to_i64
        2
      end

      # utf8.codes(s [, lax]): the iterator, *s* and the initial control.
      def self.iter_codes(co : Coroutine) : Int32
        lax = Values.truthy?(co.arg(2))
        s = co.check_str(1)
        co.arg_error(1, MSG_INVALID) if cont?(byte(s.to_slice, 0))
        co.push(lax ? ITER_LAX : ITER_STRICT)
        co.push s
        co.push 0_i64
        3
      end
    end
  end
end
