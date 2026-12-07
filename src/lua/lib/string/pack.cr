module Lua
  private module Lib
    module StrLib
      # --- Pack and unpack ---------------------------------------------------

      # Maximum size of the binary representation of an integer
      # ('MAXINTSIZE').
      MAXINTSIZE = 16

      # Size of a Lua integer ('SZINT').
      SZINT = 8

      # Default maximum alignment: the alignment of the most demanding
      # native type ('offsetof(struct cD, u)').
      MAXALIGN = 16

      NATIVE_LITTLE = IO::ByteFormat::SystemEndian == IO::ByteFormat::LittleEndian

      # Kinds of pack options ('KOption').
      enum KOption
        Int
        Uint
        Float
        Number
        Double
        Char
        String
        Zstr
        Padding
        Paddalign
        Nop
      end

      # Reader of a pack format with its current endianness and maximum
      # alignment ('Header').
      class PackFormat
        getter? little : Bool = NATIVE_LITTLE
        @maxalign : Int64 = 1
        @i : Int32 = 0

        def initialize(@co : Coroutine, @fmt : Bytes)
        end

        # Returns whether the format is exhausted; it ends at its first zero
        # byte, like a C string.
        def done? : Bool
          peek == 0
        end

        @[AlwaysInline]
        private def peek : UInt8
          @i < @fmt.size ? @fmt[@i] : 0_u8
        end

        # Reads an optional number, defaulting to *default* ('getnum').
        private def number(default : Int64) : Int64
          return default unless StrLib.digit?(peek.to_i32)
          a = 0_i64
          loop do
            a = a * 10 + (@fmt[@i] - '0'.ord)
            @i += 1
            break unless StrLib.digit?(peek.to_i32) && a <= (MAX_SIZE - 9) // 10
          end
          a
        end

        # Reads an optional integral size in [1, MAXINTSIZE] ('getnumlimit').
        private def number_limit(default : Int64) : Int64
          sz = number(default)
          unless 1 <= sz <= MAXINTSIZE
            @co.error("integral size (#{sz.to_i32!}) out of limits [1,#{MAXINTSIZE}]")
          end
          sz
        end

        # Reads the next option and its size ('getoption').
        private def option : {KOption, Int64}
          opt = @fmt[@i]
          @i += 1
          case opt.unsafe_chr
          when 'b'           then {KOption::Int, 1_i64}
          when 'B'           then {KOption::Uint, 1_i64}
          when 'h'           then {KOption::Int, 2_i64}
          when 'H'           then {KOption::Uint, 2_i64}
          when 'l', 'j'      then {KOption::Int, 8_i64}
          when 'L', 'J', 'T' then {KOption::Uint, 8_i64}
          when 'f'           then {KOption::Float, 4_i64}
          when 'n'           then {KOption::Number, 8_i64}
          when 'd'           then {KOption::Double, 8_i64}
          when 'i'           then {KOption::Int, number_limit(4)}
          when 'I'           then {KOption::Uint, number_limit(4)}
          when 's'           then {KOption::String, number_limit(8)}
          when 'c'
            size = number(-1)
            @co.error("missing size for format option 'c'") if size == -1
            {KOption::Char, size}
          when 'z' then {KOption::Zstr, 0_i64}
          when 'x' then {KOption::Padding, 1_i64}
          when 'X' then {KOption::Paddalign, 0_i64}
          when ' ' then {KOption::Nop, 0_i64}
          when '<'
            @little = true
            {KOption::Nop, 0_i64}
          when '>'
            @little = false
            {KOption::Nop, 0_i64}
          when '='
            @little = NATIVE_LITTLE
            {KOption::Nop, 0_i64}
          when '!'
            @maxalign = number_limit(MAXALIGN)
            {KOption::Nop, 0_i64}
          else
            @co.error(String.build do |io|
              io << "invalid format option '"
              io.write_byte(opt)
              io << '\''
            end)
          end
        end

        # Reads the next option; returns it with its size and the padding
        # that aligns it after *totalsize* bytes ('getdetails').
        def details(totalsize : Int64) : {KOption, Int64, Int64}
          opt, size = option
          align = size
          if opt.paddalign?
            if done?
              @co.arg_error(1, "invalid next option for option 'X'")
            end
            next_opt, align = option
            if next_opt.char? || align == 0
              @co.arg_error(1, "invalid next option for option 'X'")
            end
          end
          ntoalign = 0_i64
          if align > 1 && !opt.char?
            align = @maxalign if align > @maxalign
            if align & (align - 1) != 0
              @co.arg_error(1, "format asks for alignment not power of 2")
            end
            ntoalign = (align - (totalsize & (align - 1))) & (align - 1)
          end
          {opt, size, ntoalign}
        end
      end

      # Raises a memory error unless *b* can grow by *n* bytes.
      def self.reserve(b : IO::Memory, n : Int64) : Nil
        too_large_for_memory if b.pos.to_i64 + n > Int32::MAX
      end

      # Appends the *size* low bytes of *n*, sign-extended when *neg*
      # ('packint').
      def self.pack_int(b : IO::Memory, n : UInt64, little : Bool, size : Int32, neg : Bool) : Nil
        buff = uninitialized UInt8[MAXINTSIZE]
        buff[little ? 0 : size - 1] = (n & 0xff).to_u8
        (1...size).each do |i|
          n >>= 8
          buff[little ? i : size - 1 - i] = (n & 0xff).to_u8
        end
        if neg && size > SZINT
          (SZINT...size).each { |i| buff[little ? i : size - 1 - i] = 0xff_u8 }
        end
        b.write(buff.to_slice[0, size])
      end

      # Reads an integer of *size* bytes at *pos* of *data*
      # ('unpackint').
      def self.unpack_int(co : Coroutine, data : Bytes, pos : Int64, little : Bool, size : Int32, signed : Bool) : Int64
        res = 0_u64
        limit = Math.min(size, SZINT)
        (limit - 1).downto(0) do |i|
          res = (res << 8) | data[pos + (little ? i : size - 1 - i)]
        end
        if size < SZINT
          if signed
            mask = 1_u64 << (size * 8 - 1)
            res = (res ^ mask) &- mask
          end
        elsif size > SZINT
          mask = !signed || res.to_i64! >= 0 ? 0_u8 : 0xff_u8
          (limit...size).each do |i|
            if data[pos + (little ? i : size - 1 - i)] != mask
              co.error("#{size}-byte integer does not fit into Lua Integer")
            end
          end
        end
        res.to_i64!
      end

      def self.str_pack(co : Coroutine) : Int32
        h = PackFormat.new(co, co.check_str(1).to_slice)
        # Like C, a nil separates the arguments from the buffer, so a
        # missing argument reads as nil.
        co.push(nil)
        arg = 1
        total = 0_i64
        b = IO::Memory.new
        until h.done?
          opt, size, ntoalign = h.details(total)
          co.arg_error(arg, "result too long") if size > MAX_SIZE - total - ntoalign
          total += ntoalign + size
          ntoalign.times { b.write_byte(0_u8) }
          arg += 1
          case opt
          in .int?
            n = co.check_integer(arg)
            if size < SZINT
              lim = 1_i64 << (size * 8 - 1)
              co.arg_error(arg, "integer overflow") unless -lim <= n < lim
            end
            pack_int(b, n.to_u64!, h.little?, size.to_i32, n < 0)
          in .uint?
            n = co.check_integer(arg)
            if size < SZINT && n.to_u64! >= 1_u64 << (size * 8)
              co.arg_error(arg, "unsigned overflow")
            end
            pack_int(b, n.to_u64!, h.little?, size.to_i32, false)
          in .float?
            b.write_bytes(co.check_number(arg).to_f64.to_f32!, byte_format(h))
          in .number?, .double?
            b.write_bytes(co.check_number(arg).to_f64, byte_format(h))
          in .char?
            s = co.check_str(arg)
            len = s.bytesize
            co.arg_error(arg, "string longer than given size") unless len <= size
            reserve(b, size)
            b.write(s.to_slice)
            (size - len).times { b.write_byte(0_u8) }
          in .string?
            s = co.check_str(arg)
            len = s.bytesize
            unless size >= SZINT || len.to_u64 < 1_u64 << (size * 8)
              co.arg_error(arg, "string length does not fit in given size")
            end
            reserve(b, size + len)
            pack_int(b, len.to_u64, h.little?, size.to_i32, false)
            b.write(s.to_slice)
            total += len
          in .zstr?
            s = co.check_str(arg)
            co.arg_error(arg, "string contains zeros") if s.to_slice.includes?(0_u8)
            reserve(b, s.bytesize.to_i64 + 1)
            b.write(s.to_slice)
            b.write_byte(0_u8)
            total += s.bytesize + 1
          in .padding?
            b.write_byte(0_u8)
            arg -= 1
          in .paddalign?, .nop?
            arg -= 1
          end
        end
        co.push(result(b))
        1
      end

      private def self.byte_format(h : PackFormat) : IO::ByteFormat
        h.little? ? IO::ByteFormat::LittleEndian : IO::ByteFormat::BigEndian
      end

      def self.str_packsize(co : Coroutine) : Int32
        h = PackFormat.new(co, co.check_str(1).to_slice)
        total = 0_i64
        until h.done?
          opt, size, ntoalign = h.details(total)
          co.arg_error(1, "variable-length format") if opt.string? || opt.zstr?
          size += ntoalign
          co.arg_error(1, "format result too large") unless total <= MAX_SIZE - size
          total += size
        end
        co.push(total)
        1
      end

      def self.str_unpack(co : Coroutine) : Int32
        h = PackFormat.new(co, co.check_str(1).to_slice)
        data = co.check_str(2).to_slice
        ld = data.size.to_i64
        pos = posrelat_i(co.opt_integer(3, 1_i64), ld) - 1
        co.arg_error(3, "initial position out of string") unless pos <= ld
        n = 0
        until h.done?
          opt, size, ntoalign = h.details(pos)
          co.arg_error(2, "data string too short") if ntoalign + size > ld - pos
          pos += ntoalign
          check_stack(co, 2, "too many results")
          n += 1
          case opt
          in .int?, .uint?
            co.push(unpack_int(co, data, pos, h.little?, size.to_i32, opt.int?))
          in .float?
            co.push(byte_format(h).decode(Float32, data[pos, 4]).to_f64)
          in .number?, .double?
            co.push(byte_format(h).decode(Float64, data[pos, 8]))
          in .char?
            co.push(Str.new(data[pos, size]))
          in .string?
            len = unpack_int(co, data, pos, h.little?, size.to_i32, false).to_u64!
            co.arg_error(2, "data string too short") unless len <= ld - pos - size
            co.push(Str.new(data[pos + size, len]))
            pos += len
          in .zstr?
            len = (data.index(0_u8, pos) || ld) - pos
            co.arg_error(2, "unfinished string for format 'z'") unless pos + len < ld
            co.push(Str.new(data[pos, len]))
            pos += len + 1
          in .padding?, .paddalign?, .nop?
            n -= 1
          end
          pos += size
        end
        co.push(pos + 1)
        n + 1
      end
    end
  end
end
