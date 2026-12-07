module Lua
  private module Lib
    # The table library ('ltablib.c').
    module TabLib
      LIB_NAME  = Str.new("table")
      N_KEY     = Str.new("n")
      EMPTY_STR = Str.new("")

      # Operations that a non-table value must support to mimic a table.
      @[Flags]
      enum Ops
        Read
        Write
        Len
      end

      # Arrays larger than this may use randomized pivots ('RANLIMIT').
      RANLIMIT = 100_u32

      FUNCTIONS = {
        {"concat", NativeFunction.new(->TabLib.t_concat(Coroutine))},
        {"create", NativeFunction.new(->TabLib.t_create(Coroutine))},
        {"insert", NativeFunction.new(->TabLib.t_insert(Coroutine))},
        {"pack", NativeFunction.new(->TabLib.t_pack(Coroutine))},
        {"unpack", NativeFunction.new(->TabLib.t_unpack(Coroutine))},
        {"remove", NativeFunction.new(->TabLib.t_remove(Coroutine))},
        {"move", NativeFunction.new(->TabLib.t_move(Coroutine))},
        {"sort", NativeFunction.new(->TabLib.t_sort(Coroutine))},
      }.map { |name, f| {Str.new(name), f} }

      # Registers the `table` library in *state* ('luaopen_table').
      def self.open(state : State) : Nil
        funcs = Table.new(0, FUNCTIONS.size)
        FUNCTIONS.each { |name, f| funcs.set(name, f) }
        state.register(LIB_NAME, funcs)
      end

      # Returns `t[i]`, honoring `__index` ('lua_geti').
      @[AlwaysInline]
      def self.geti(co : Coroutine, t : Value, i : Int64) : Value
        v = t.is_a?(Table) ? t.get_int(i) : nil
        v.nil? ? co.finish_get(t, i, -1) : v
      end

      # Performs `t[i] = v`, honoring `__newindex` ('lua_seti').
      @[AlwaysInline]
      def self.seti(co : Coroutine, t : Value, i : Int64, v : Value) : Nil
        co.finish_set(t, i, v, -1) unless t.is_a?(Table) && t.replace_int?(i, v)
      end

      # Raises an argument error unless argument *arg* is a table or has a
      # metatable with the metamethods required by *what* ('checktab').
      def self.check_tab(co : Coroutine, arg : Int32, what : Ops) : Nil
        v = co.arg(arg)
        return if v.is_a?(Table)
        mt = co.metatable_of(v)
        if mt.nil? ||
           (what.read? && mt.get_str(TM::INDEX.name).nil?) ||
           (what.write? && mt.get_str(TM::NEWINDEX.name).nil?) ||
           (what.len? && !v.is_a?(Str) && mt.get_str(TM::LEN.name).nil?)
          co.arg_type_error(arg, "table")
        end
      end

      # Returns the length of argument *arg*, which must behave like a table
      # supporting *what* ('aux_getn').
      def self.aux_getn(co : Coroutine, arg : Int32, what : Ops) : Int64
        check_tab(co, arg, what | Ops::Len)
        # 'luaL_len'
        ra = co.top
        co.push co.arg(arg)
        co.obj_len(ra, ra)
        Numbers.to_integer?(co.pop) || co.error("object length is not an integer")
      end

      def self.t_create(co : Coroutine) : Int32
        sizeseq = co.check_integer(1).to_u64!
        sizerest = co.opt_integer(2, 0_i64).to_u64!
        co.arg_error(1, "out of range") unless sizeseq <= Int32::MAX
        co.arg_error(2, "out of range") unless sizerest <= Int32::MAX
        co.state.check_memory(co, Table.byte_size(sizeseq, sizerest))
        co.push Table.new(sizeseq, sizerest)
        1
      end

      def self.t_insert(co : Coroutine) : Int32
        e = aux_getn(co, 1, Ops::Read | Ops::Write) &+ 1 # first empty element
        t = co.arg(1)
        nargs = co.arg_count
        case nargs
        when 2
          pos = e
        when 3
          pos = co.check_integer(2)
          # checks whether 'pos' is in [1, e]
          co.arg_error(2, "position out of bounds") unless pos.to_u64! &- 1 < e.to_u64!
          i = e
          while i > pos
            seti(co, t, i, geti(co, t, i &- 1))
            i &-= 1
          end
        else
          co.error("wrong number of arguments to 'insert'")
        end
        seti(co, t, pos, co.arg(nargs))
        0
      end

      def self.t_remove(co : Coroutine) : Int32
        size = aux_getn(co, 1, Ops::Read | Ops::Write)
        pos = co.opt_integer(2, size)
        if pos != size
          # checks whether 'pos' is in [1, size + 1]
          co.arg_error(2, "position out of bounds") unless pos.to_u64! &- 1 <= size.to_u64!
        end
        t = co.arg(1)
        result = geti(co, t, pos)
        while pos < size
          seti(co, t, pos, geti(co, t, pos &+ 1))
          pos &+= 1
        end
        seti(co, t, pos, nil)
        co.push result
        1
      end

      def self.t_move(co : Coroutine) : Int32
        f = co.check_integer(2)
        e = co.check_integer(3)
        t = co.check_integer(4)
        tt = co.none_or_nil?(5) ? 1 : 5 # destination table
        check_tab(co, 1, Ops::Read)
        check_tab(co, tt, Ops::Write)
        if e >= f
          co.arg_error(3, "too many elements to move") unless f > 0 || e < Int64::MAX &+ f
          n = e &- f &+ 1 # number of elements to move
          co.arg_error(4, "destination wrap around") unless t <= Int64::MAX &- n &+ 1
          src = co.arg(1)
          dst = co.arg(tt)
          # copies in increasing order whenever the ranges cannot overlap
          if t > e || t <= f || (tt != 1 && !co.equal_obj?(src, dst))
            i = 0_i64
            while i < n
              seti(co, dst, t &+ i, geti(co, src, f &+ i))
              i &+= 1
            end
          else
            i = n &- 1
            while i >= 0
              seti(co, dst, t &+ i, geti(co, src, f &+ i))
              i &-= 1
            end
          end
        end
        co.push co.arg(tt)
        1
      end

      # Appends `t[i]`, which must be a string or a number, to *buf*
      # ('addfield').
      private def self.add_field(co : Coroutine, buf : IO::Memory, t : Value, i : Int64) : Nil
        case v = geti(co, t, i)
        when Str     then buf.write v.to_slice
        when Int64   then buf << Numbers.to_s(v)
        when Float64 then buf << Numbers.to_s(v)
        else
          co.error("invalid value (#{Values.type_name(v)}) at index #{i} in table for 'concat'")
        end
      end

      def self.t_concat(co : Coroutine) : Int32
        last = aux_getn(co, 1, Ops::Read)
        sep = co.opt_str(2, EMPTY_STR).to_slice
        i = co.opt_integer(3, 1_i64)
        last = co.opt_integer(4, last)
        t = co.arg(1)
        buf = IO::Memory.new
        while i < last
          add_field(co, buf, t, i)
          buf.write sep
          co.state.check_memory(co, buf.bytesize)
          i &+= 1
        end
        add_field(co, buf, t, i) if i == last # last value, unless the interval is empty
        co.push Str.new(buf.to_slice, copy: false)
        1
      end

      def self.t_pack(co : Coroutine) : Int32
        n = co.arg_count
        t = Table.new(n, 1)
        n.downto(1) { |i| t.set_int(i.to_i64, co.arg(i)) }
        t.set(N_KEY, n.to_i64)
        co.push t
        1
      end

      def self.t_unpack(co : Coroutine) : Int32
        len = aux_getn(co, 1, Ops::Read)
        i = co.opt_integer(2, 1_i64)
        e = co.none_or_nil?(3) ? len : co.check_integer(3)
        return 0 if i > e          # empty range
        n = e.to_u64! &- i.to_u64! # number of elements minus 1
        if n >= Int32::MAX || !co.check_stack?((n &+ 1).to_i32!)
          co.error("too many results to unpack")
        end
        t = co.arg(1)
        while i < e # stops before 'e' to avoid overflows
          co.push geti(co, t, i)
          i &+= 1
        end
        co.push geti(co, t, e)
        (n &+ 1).to_i32!
      end

      def self.t_sort(co : Coroutine) : Int32
        n = aux_getn(co, 1, Ops::Read | Ops::Write)
        if n > 1
          co.arg_error(1, "array too big") unless n < Int32::MAX
          co.check_function(2) unless co.none_or_nil?(2)
          co.set_top(2)
          Sorter.new(co, co.arg(1), co.arg(2)).sort(1_u32, n.to_u32!, 0_u32)
        end
        0
      end

      # Returns a "random" seed for pivot choices ('luaL_makeseed').
      def self.make_seed : UInt32
        t = Time.utc.to_unix.to_u64!
        addr = pointerof(t).address
        res = addr.to_u32!
        {(addr >> 32).to_u32!, t.to_u32!, (t >> 32).to_u32!}.each do |word|
          res ^= (res >> 3) &+ (res << 7) &+ word
        end
        res
      end

      # Quicksort based on 'Algorithms in MODULA-3', Robert Sedgewick,
      # Addison-Wesley, 1993.

      # Sorts the elements of a table-like value ('sort').
      private struct Sorter
        def initialize(@co : Coroutine, @t : Value, @cmp : Value)
        end

        @[AlwaysInline]
        private def geti(i : UInt32) : Value
          TabLib.geti(@co, @t, i.to_i64)
        end

        @[AlwaysInline]
        private def seti(i : UInt32, v : Value) : Nil
          TabLib.seti(@co, @t, i.to_i64, v)
        end

        # Performs `t[i] = a`, then `t[j] = b` ('set2').
        @[AlwaysInline]
        private def set2(i : UInt32, a : Value, j : UInt32, b : Value) : Nil
          seti(i, a)
          seti(j, b)
        end

        # Returns whether *a* sorts before *b* ('sort_comp').
        private def less?(a : Value, b : Value) : Bool
          cmp = @cmp
          co = @co
          if cmp.nil?
            co.state.count_step(co)
            return co.less_than?(a, b)
          end
          func = co.top
          co.push cmp
          co.push a
          co.push b
          co.call_noyield(func, 1)
          Values.truthy?(co.pop)
        end

        # Partitions `t[lo..up]` around *pivot*, stored at `t[up - 1]`, and
        # returns the final index of the pivot ('partition').
        private def partition(lo : UInt32, up : UInt32, pivot : Value) : UInt32
          i = lo
          j = up &- 1
          # invariant: t[lo .. i] <= pivot <= t[j .. up]
          loop do
            # repeats ++i while t[i] < pivot
            i &+= 1
            ai = geti(i)
            while less?(ai, pivot)
              @co.error("invalid order function for sorting") if i == up &- 1
              i &+= 1
              ai = geti(i)
            end
            # repeats --j while pivot < t[j]
            j &-= 1
            aj = geti(j)
            while less?(pivot, aj)
              @co.error("invalid order function for sorting") if j < i
              j &-= 1
              aj = geti(j)
            end
            if j < i # no elements out of place?
              set2(up &- 1, ai, i, pivot)
              return i
            end
            set2(i, aj, j, ai)
          end
        end

        # Returns an index in the middle half of [lo, up], "randomized" by
        # *rnd* ('choosePivot').
        @[AlwaysInline]
        private def choose_pivot(lo : UInt32, up : UInt32, rnd : UInt32) : UInt32
          r4 = (up &- lo) // 4
          (rnd ^ lo ^ up) % (r4 &* 2) &+ (lo &+ r4)
        end

        # Sorts `t[lo..up]` ('auxsort').
        def sort(lo : UInt32, up : UInt32, rnd : UInt32) : Nil
          while lo < up # loops for tail recursion
            # sorts the elements at lo, p and up
            a = geti(lo)
            b = geti(up)
            set2(lo, b, up, a) if less?(b, a)
            return if up &- lo == 1 # only 2 elements
            p = up &- lo < RANLIMIT || rnd == 0 ? (lo &+ up) // 2 : choose_pivot(lo, up, rnd)
            a = geti(p)
            b = geti(lo)
            if less?(a, b)
              set2(p, b, lo, a)
            else
              b = geti(up)
              set2(p, b, up, a) if less?(b, a)
            end
            return if up &- lo == 2 # only 3 elements
            pivot = geti(p)
            b = geti(up &- 1)
            set2(p, b, up &- 1, pivot) # swaps the pivot with t[up - 1]
            p = partition(lo, up, pivot)
            # t[lo .. p - 1] <= t[p] == pivot <= t[p + 1 .. up]
            if p &- lo < up &- p # recurses into the smaller interval
              sort(lo, p &- 1, rnd)
              n = p &- lo
              lo = p &+ 1
            else
              sort(p &+ 1, up, rnd)
              n = up &- p
              up = p &- 1
            end
            rnd = TabLib.make_seed if (up &- lo) // 128 > n # too imbalanced
          end
        end
      end
    end
  end
end
