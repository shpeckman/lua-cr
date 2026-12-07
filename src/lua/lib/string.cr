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
          r = Bytes.new(total.to_i32)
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

      # --- Pattern matching -------------------------------------------------

      # Maximum number of captures of a pattern ('LUA_MAXCAPTURES').
      MAXCAPTURES = 32

      # Maximum recursion depth of a match ('MAXCCALLS').
      MAXCCALLS = 200

      CAP_UNFINISHED = -1
      CAP_POSITION   = -2

      L_ESC    = '%'.ord.to_u8
      SPECIALS = "^$*+?.([%-".to_slice

      # Returns whether byte *c* belongs to the class letter *cl* of the "C"
      # locale ('match_class').
      def self.match_class(c : Int32, cl : Int32) : Bool
        lower = 'A'.ord <= cl <= 'Z'.ord ? cl + 32 : cl
        res = case lower
              when 'a'.ord then alpha?(c)
              when 'c'.ord then c < 32 || c == 127
              when 'd'.ord then digit?(c)
              when 'g'.ord then 33 <= c <= 126
              when 'l'.ord then 'a'.ord <= c <= 'z'.ord
              when 'p'.ord then 33 <= c <= 126 && !alpha?(c) && !digit?(c)
              when 's'.ord then c == 32 || 9 <= c <= 13
              when 'u'.ord then 'A'.ord <= c <= 'Z'.ord
              when 'w'.ord then alpha?(c) || digit?(c)
              when 'x'.ord then digit?(c) || 'a'.ord <= (c | 32) <= 'f'.ord
              when 'z'.ord then c == 0
              else              return cl == c
              end
        lower == cl ? res : !res
      end

      @[AlwaysInline]
      def self.alpha?(c : Int32) : Bool
        'a'.ord <= (c | 32) <= 'z'.ord
      end

      @[AlwaysInline]
      def self.digit?(c : Int32) : Bool
        '0'.ord <= c <= '9'.ord
      end

      # State of a match of a pattern against a subject ('MatchState').
      class MatchState
        # Positions are byte offsets in the subject (`s`) and the pattern
        # (`p`); -1 stands for a failed match. The strings are kept so that
        # the raw pointers stay valid.
        property co : Coroutine
        @src : Pointer(UInt8)
        @src_end : Int32
        @pat : Pointer(UInt8)
        @p_end : Int32
        @level : Int32 = 0
        @matchdepth : Int32 = MAXCCALLS
        @cap_init = StaticArray(Int32, MAXCAPTURES).new(0)
        @cap_len = StaticArray(Int32, MAXCAPTURES).new(0)

        def initialize(@co : Coroutine, @src_str : Str, @pat_str : Str)
          @src = src_str.to_slice.to_unsafe
          @src_end = src_str.bytesize
          @pat = pat_str.to_slice.to_unsafe
          @p_end = pat_str.bytesize
        end

        # Resets the fields that change during a match ('reprepstate').
        def reprep : Nil
          @matchdepth = MAXCCALLS
          @level = 0
        end

        # Pattern byte at *p*; 0 at the end, like C's terminator.
        @[AlwaysInline]
        private def pat_at(p : Int32) : UInt8
          p < @p_end ? @pat[p] : 0_u8
        end

        # Subject byte at *s*; 0 at the end, like C's terminator.
        @[AlwaysInline]
        private def src_at(s : Int32) : UInt8
          s < @src_end ? @src[s] : 0_u8
        end

        private def check_capture(l : Int32) : Int32
          l -= '1'.ord
          if l < 0 || l >= @level || @cap_len[l] == CAP_UNFINISHED
            @co.error("invalid capture index %#{l + 1}")
          end
          l
        end

        private def capture_to_close : Int32
          level = @level - 1
          while level >= 0
            return level if @cap_len[level] == CAP_UNFINISHED
            level -= 1
          end
          @co.error("invalid pattern capture")
        end

        # Returns the end of the single-char class at *p* ('classend').
        private def class_end(p : Int32) : Int32
          c = @pat[p]
          p += 1
          if c == L_ESC
            @co.error("malformed pattern (ends with '%')") if p == @p_end
            p + 1
          elsif c == '['.ord
            p += 1 if pat_at(p) == '^'.ord
            loop do
              @co.error("malformed pattern (missing ']')") if p == @p_end
              c = @pat[p]
              p += 1
              p += 1 if c == L_ESC && p < @p_end
              break if pat_at(p) == ']'.ord
            end
            p + 1
          else
            p
          end
        end

        # Returns whether *c* matches the set `[...]` from *p* to *ec*
        # ('matchbracketclass').
        private def match_bracket_class(c : Int32, p : Int32, ec : Int32) : Bool
          sig = true
          if pat_at(p + 1) == '^'.ord
            sig = false
            p += 1
          end
          while (p += 1) < ec
            pc = @pat[p]
            if pc == L_ESC
              p += 1
              return sig if StrLib.match_class(c, @pat[p].to_i32)
            elsif pat_at(p + 1) == '-'.ord && p + 2 < ec
              p += 2
              return sig if @pat[p - 2] <= c <= @pat[p]
            elsif pc == c
              return sig
            end
          end
          !sig
        end

        private def single_match(s : Int32, p : Int32, ep : Int32) : Bool
          return false if s >= @src_end
          c = @src[s].to_i32
          case @pat[p].unsafe_chr
          when '.' then true
          when '%' then StrLib.match_class(c, @pat[p + 1].to_i32)
          when '[' then match_bracket_class(c, p, ep - 1)
          else          @pat[p] == c
          end
        end

        private def match_balance(s : Int32, p : Int32) : Int32
          @co.error("malformed pattern (missing arguments to '%b')") if p >= @p_end - 1
          return -1 if src_at(s) != @pat[p]
          b = @pat[p]
          e = @pat[p + 1]
          cont = 1
          while (s += 1) < @src_end
            c = @src[s]
            if c == e
              cont -= 1
              return s + 1 if cont == 0
            elsif c == b
              cont += 1
            end
          end
          -1
        end

        private def max_expand(s : Int32, p : Int32, ep : Int32) : Int32
          i = 0
          while single_match(s + i, p, ep)
            i += 1
          end
          while i >= 0
            res = match(s + i, ep + 1)
            return res if res != -1
            i -= 1
          end
          -1
        end

        private def min_expand(s : Int32, p : Int32, ep : Int32) : Int32
          loop do
            res = match(s, ep + 1)
            return res if res != -1
            return -1 unless single_match(s, p, ep)
            s += 1
          end
        end

        private def start_capture(s : Int32, p : Int32, what : Int32) : Int32
          level = @level
          @co.error("too many captures") if level >= MAXCAPTURES
          @cap_init[level] = s
          @cap_len[level] = what
          @level = level + 1
          res = match(s, p)
          @level -= 1 if res == -1
          res
        end

        private def end_capture(s : Int32, p : Int32) : Int32
          l = capture_to_close
          @cap_len[l] = s - @cap_init[l]
          res = match(s, p)
          @cap_len[l] = CAP_UNFINISHED if res == -1
          res
        end

        private def match_capture(s : Int32, l : Int32) : Int32
          l = check_capture(l)
          len = @cap_len[l]
          if len >= 0 && @src_end - s >= len && (@src + @cap_init[l]).memcmp(@src + s, len) == 0
            s + len
          else
            -1
          end
        end

        # Matches the pattern from *p* against the subject from *s*; returns
        # the end of the match or -1 ('match').
        def match(s : Int32, p : Int32) : Int32
          @co.error("pattern too complex") if @matchdepth == 0
          @matchdepth -= 1
          while p != @p_end
            default = false
            case @pat[p].unsafe_chr
            when '('
              s = pat_at(p + 1) == ')'.ord ? start_capture(s, p + 2, CAP_POSITION) : start_capture(s, p + 1, CAP_UNFINISHED)
              break
            when ')'
              s = end_capture(s, p + 1)
              break
            when '$'
              if p + 1 == @p_end
                s = -1 unless s == @src_end
                break
              end
              default = true
            when '%'
              case pc1 = pat_at(p + 1)
              when 'b'.ord
                s = match_balance(s, p + 2)
                break if s == -1
                p += 4
              when 'f'.ord
                p += 2
                @co.error("missing '[' after '%f' in pattern") unless pat_at(p) == '['.ord
                ep = class_end(p)
                previous = s == 0 ? 0 : @src[s - 1].to_i32
                if match_bracket_class(previous, p, ep - 1) || !match_bracket_class(src_at(s).to_i32, p, ep - 1)
                  s = -1
                  break
                end
                p = ep
              when '0'.ord..'9'.ord
                s = match_capture(s, pc1.to_i32)
                break if s == -1
                p += 2
              else
                default = true
              end
            else
              default = true
            end
            next unless default
            ep = class_end(p)
            epc = pat_at(ep)
            if !single_match(s, p, ep)
              if epc == '*'.ord || epc == '?'.ord || epc == '-'.ord
                p = ep + 1
                next
              end
              s = -1
              break
            end
            case epc.unsafe_chr
            when '?'
              res = match(s + 1, ep + 1)
              if res != -1
                s = res
                break
              end
              p = ep + 1
            when '+'
              s = max_expand(s + 1, p, ep)
              break
            when '*'
              s = max_expand(s, p, ep)
              break
            when '-'
              s = min_expand(s, p, ep)
              break
            else
              s += 1
              p = ep
            end
          end
          @matchdepth += 1
          s
        end

        # Returns the start and length (or `CAP_POSITION`) of capture *i*;
        # without captures, capture 0 is the whole match from *s* to *e*
        # ('get_onecapture').
        def capture(i : Int32, s : Int32, e : Int32) : {Int32, Int32}
          if i >= @level
            @co.error("invalid capture index %#{i + 1}") unless i == 0
            {s, e - s}
          else
            l = @cap_len[i]
            @co.error("unfinished capture") if l == CAP_UNFINISHED
            {@cap_init[i], l}
          end
        end

        # Returns the value of capture *i* ('push_onecapture').
        def capture_value(i : Int32, s : Int32, e : Int32) : Str | Int64
          init, l = capture(i, s, e)
          l == CAP_POSITION ? init.to_i64 + 1 : Str.new(Slice.new(@src + init, l))
        end

        # Appends capture *i* to *b*.
        def add_capture(b : IO::Memory, i : Int32, s : Int32, e : Int32) : Nil
          init, l = capture(i, s, e)
          if l == CAP_POSITION
            b << init + 1
          else
            b.write(Slice.new(@src + init, l))
          end
        end

        # Pushes all captures, or the whole match from *s* to *e* when there
        # are none and *s* is not -1; returns their number ('push_captures').
        def push_captures(s : Int32, e : Int32) : Int32
          nlevels = @level == 0 && s != -1 ? 1 : @level
          StrLib.check_stack(@co, nlevels, "too many captures")
          nlevels.times { |i| @co.push(capture_value(i, s, e)) }
          nlevels
        end
      end

      # Returns whether pattern *p* has no special characters ('nospecials').
      def self.no_specials?(p : Bytes) : Bool
        p.none? { |c| SPECIALS.includes?(c) }
      end

      # Returns the offset of *p* in *s* at or after *init*, or -1
      # ('lmemfind').
      def self.mem_find(s : Bytes, init : Int32, p : Bytes) : Int32
        l2 = p.size
        return init if l2 == 0
        return -1 if l2 > s.size - init
        sp = s.to_unsafe
        pp = p.to_unsafe
        first = pp[0]
        last = s.size - l2
        i = init
        while i <= last
          return i if sp[i] == first && (sp + i + 1).memcmp(pp + 1, l2 - 1) == 0
          i += 1
        end
        -1
      end

      def self.find_aux(co : Coroutine, find : Bool) : Int32
        s = co.check_str(1)
        p = co.check_str(2)
        ls = s.bytesize.to_i64
        init = posrelat_i(co.opt_integer(3, 1_i64), ls) - 1
        if init > ls
          co.push(nil)
          return 1
        end
        pb = p.to_slice
        if find && (Values.truthy?(co.arg(4)) || no_specials?(pb))
          idx = mem_find(s.to_slice, init.to_i32, pb)
          if idx != -1
            co.push(idx.to_i64 + 1)
            co.push(idx.to_i64 + pb.size)
            return 2
          end
        else
          ms = MatchState.new(co, s, p)
          s1 = init.to_i32
          anchor = pb.size > 0 && pb[0] == '^'.ord
          pstart = anchor ? 1 : 0
          loop do
            ms.reprep
            if (res = ms.match(s1, pstart)) != -1
              if find
                co.push(s1.to_i64 + 1)
                co.push(res.to_i64)
                return ms.push_captures(-1, 0) + 2
              else
                return ms.push_captures(s1, res)
              end
            end
            more = s1 < ls
            s1 += 1
            break if !more || anchor
          end
        end
        co.push(nil)
        1
      end

      def self.str_find(co : Coroutine) : Int32
        find_aux(co, true)
      end

      def self.str_match(co : Coroutine) : Int32
        find_aux(co, false)
      end

      def self.gmatch(co : Coroutine) : Int32
        s = co.check_str(1)
        p = co.check_str(2)
        ls = s.bytesize
        init = posrelat_i(co.opt_integer(3, 1_i64), ls.to_i64) - 1
        init = ls.to_i64 + 1 if init > ls
        ms = MatchState.new(co, s, p)
        pos = init.to_i32
        lastmatch = -1
        iter = NativeFunction.new(->(co2 : Coroutine) {
          ms.co = co2
          src = pos
          while src <= ls
            ms.reprep
            e = ms.match(src, 0)
            if e != -1 && e != lastmatch
              pos = lastmatch = e
              return ms.push_captures(src, e)
            end
            src += 1
          end
          0
        }, [s, p] of Value)
        co.push(iter)
        1
      end

      # Appends the replacement string *news* for the match from *s* to *e*
      # ('add_s').
      def self.add_s(co : Coroutine, ms : MatchState, b : IO::Memory, src : Bytes, s : Int32, e : Int32, news : Bytes) : Nil
        l = news.size
        i = 0
        while j = news.index(L_ESC, i)
          b.write(news[i, j - i])
          j += 1
          c = j < l ? news[j] : 0_u8
          if c == L_ESC
            b.write_byte(c)
          elsif c == '0'.ord
            b.write(src[s, e - s])
          elsif '1'.ord <= c <= '9'.ord
            ms.add_capture(b, c.to_i32 - '1'.ord, s, e)
          else
            co.error("invalid use of '%' in replacement string")
          end
          i = j + 1
        end
        b.write(news[i, l - i])
      end

      # Appends the replacement for the match from *s* to *e*; returns
      # whether the subject changed ('add_value').
      def self.add_value(co : Coroutine, ms : MatchState, b : IO::Memory, src : Bytes, s : Int32, e : Int32, tr : Value, news : Bytes) : Bool
        case tr
        when Function
          func = co.top
          co.push(tr)
          ms.push_captures(s, e)
          co.call_noyield(func, 1)
          v = co.pop
        when Table
          key = ms.capture_value(0, s, e)
          co.push(key)
          v = tr.get(key)
          v = co.finish_get(tr, key, -1) if v.nil?
          co.pop
        else
          add_s(co, ms, b, src, s, e, news)
          return true
        end
        if !Values.truthy?(v)
          b.write(src[s, e - s])
          false
        elsif v.is_a?(Str | Int64 | Float64)
          add_value(b, v)
          true
        else
          co.error("invalid replacement value (a #{Values.type_name(v)})")
        end
      end

      def self.str_gsub(co : Coroutine) : Int32
        src = co.check_str(1)
        p = co.check_str(2)
        srcl = src.bytesize
        tr = co.arg(3)
        max_s = co.opt_integer(4, srcl.to_i64 + 1)
        if co.none?(3) || !tr.is_a?(Int64 | Float64 | Str | Function | Table)
          co.arg_type_error(3, "string/function/table")
        end
        news = tr.is_a?(Int64 | Float64 | Str) ? co.check_str(3).to_slice : Bytes.empty
        pb = p.to_slice
        anchor = pb.size > 0 && pb[0] == '^'.ord
        pstart = anchor ? 1 : 0
        sb = src.to_slice
        ms = MatchState.new(co, src, p)
        b = IO::Memory.new
        lastmatch = -1
        s = 0
        n = 0_i64
        changed = false
        while n < max_s
          ms.reprep
          e = ms.match(s, pstart)
          if e != -1 && e != lastmatch
            n += 1
            changed = add_value(co, ms, b, sb, s, e, tr, news) || changed
            co.state.check_memory(co, b.bytesize)
            s = lastmatch = e
          elsif s < srcl
            b.write_byte(sb[s])
            s += 1
          else
            break
          end
          break if anchor
        end
        if changed
          b.write(sb[s, srcl - s])
          co.push(result(b))
        else
          co.push(src)
        end
        co.push(n)
        2
      end

      # --- Format -----------------------------------------------------------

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

      # --- Pack and unpack --------------------------------------------------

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
