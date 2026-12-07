module Lua
  private module Lib
    module StrLib
      # --- Pattern matching --------------------------------------------------

      # Matching steps counted as instructions between two checks of the
      # execution limits.
      private MATCH_STEPS = 256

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
        # Matching steps left before the next check of the execution limits.
        @steps = MATCH_STEPS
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
          if (@steps -= 1) == 0
            @steps = MATCH_STEPS
            @co.state.check_work(@co, MATCH_STEPS) if @co.limit_checks?
          end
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
    end
  end
end
