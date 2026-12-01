module Lua
  private module Lib
    # The mathematical functions ('lmathlib.c').
    module MathLib
      MATH_KEY       = Str.new("math")
      RANDOM_KEY     = Str.new("random")
      RANDOMSEED_KEY = Str.new("randomseed")
      INTEGER_STR    = Str.new("integer")
      FLOAT_STR      = Str.new("float")

      # Bounds of the floats that convert to integers ('lua_numbertointeger').
      MIN_INT_FLOAT = Int64::MIN.to_f64
      MAX_INT_BOUND = -MIN_INT_FLOAT

      DEGREES_PER_RADIAN = 180.0 / Math::PI
      RADIANS_PER_DEGREE = Math::PI / 180.0

      FUNCTIONS = {
        {"abs", NativeFunction.new(->MathLib.math_abs(Coroutine))},
        {"acos", NativeFunction.new(->MathLib.math_acos(Coroutine))},
        {"asin", NativeFunction.new(->MathLib.math_asin(Coroutine))},
        {"atan", NativeFunction.new(->MathLib.math_atan(Coroutine))},
        {"ceil", NativeFunction.new(->MathLib.math_ceil(Coroutine))},
        {"cos", NativeFunction.new(->MathLib.math_cos(Coroutine))},
        {"deg", NativeFunction.new(->MathLib.math_deg(Coroutine))},
        {"exp", NativeFunction.new(->MathLib.math_exp(Coroutine))},
        {"tointeger", NativeFunction.new(->MathLib.math_toint(Coroutine))},
        {"floor", NativeFunction.new(->MathLib.math_floor(Coroutine))},
        {"fmod", NativeFunction.new(->MathLib.math_fmod(Coroutine))},
        {"frexp", NativeFunction.new(->MathLib.math_frexp(Coroutine))},
        {"ult", NativeFunction.new(->MathLib.math_ult(Coroutine))},
        {"ldexp", NativeFunction.new(->MathLib.math_ldexp(Coroutine))},
        {"log", NativeFunction.new(->MathLib.math_log(Coroutine))},
        {"max", NativeFunction.new(->MathLib.math_max(Coroutine))},
        {"min", NativeFunction.new(->MathLib.math_min(Coroutine))},
        {"modf", NativeFunction.new(->MathLib.math_modf(Coroutine))},
        {"rad", NativeFunction.new(->MathLib.math_rad(Coroutine))},
        {"sin", NativeFunction.new(->MathLib.math_sin(Coroutine))},
        {"sqrt", NativeFunction.new(->MathLib.math_sqrt(Coroutine))},
        {"tan", NativeFunction.new(->MathLib.math_tan(Coroutine))},
        {"type", NativeFunction.new(->MathLib.math_type(Coroutine))},
      }.map { |name, f| {Str.new(name), f} }

      CONSTANTS = {
        {"pi", Math::PI.as(Value)},
        {"huge", Float64::INFINITY.as(Value)},
        {"maxinteger", Int64::MAX.as(Value)},
        {"mininteger", Int64::MIN.as(Value)},
      }.map { |name, v| {Str.new(name), v} }

      # Sets the table `math` in the globals and the loaded modules of *state*
      # ('luaopen_math').
      def self.open(state : State) : Nil
        t = Table.new(0, FUNCTIONS.size + CONSTANTS.size + 2)
        FUNCTIONS.each { |name, f| t.set(name, f) }
        CONSTANTS.each { |name, v| t.set(name, v) }
        # The generator state belongs to the state, as the C upvalue does
        # ('setrandfunc').
        ran = RanState.new
        ran.seed(make_seed, 0_u64)
        t.set(RANDOM_KEY, NativeFunction.new(->(co : Coroutine) { math_random(co, ran) }))
        t.set(RANDOMSEED_KEY, NativeFunction.new(->(co : Coroutine) { math_randomseed(co, ran) }))
        state.register(MATH_KEY, t)
      end

      # Returns argument *arg* as a float ('luaL_checknumber').
      @[AlwaysInline]
      private def self.check_float(co : Coroutine, arg : Int32) : Float64
        Numbers.to_float?(co.arg(arg)) || co.arg_type_error(arg, "number")
      end

      # Returns argument *arg* as a float, or *default* when it is absent or
      # `nil` ('luaL_optnumber').
      @[AlwaysInline]
      private def self.opt_float(co : Coroutine, arg : Int32, default : Float64) : Float64
        co.none_or_nil?(arg) ? default : check_float(co, arg)
      end

      # Pushes *d* as an integer when it fits one, or as a float otherwise
      # ('pushnumint').
      @[AlwaysInline]
      private def self.push_num_int(co : Coroutine, d : Float64) : Nil
        if d >= MIN_INT_FLOAT && d < MAX_INT_BOUND
          co.push d.to_i64!
        else
          co.push d
        end
      end

      def self.math_abs(co : Coroutine) : Int32
        n = co.arg(1)
        if n.is_a?(Int64)
          co.push n < 0 ? 0_i64 &- n : n
        else
          co.push check_float(co, 1).abs
        end
        1
      end

      def self.math_sin(co : Coroutine) : Int32
        co.push Math.sin(check_float(co, 1))
        1
      end

      def self.math_cos(co : Coroutine) : Int32
        co.push Math.cos(check_float(co, 1))
        1
      end

      def self.math_tan(co : Coroutine) : Int32
        co.push Math.tan(check_float(co, 1))
        1
      end

      def self.math_asin(co : Coroutine) : Int32
        co.push Math.asin(check_float(co, 1))
        1
      end

      def self.math_acos(co : Coroutine) : Int32
        co.push Math.acos(check_float(co, 1))
        1
      end

      def self.math_atan(co : Coroutine) : Int32
        y = check_float(co, 1)
        x = opt_float(co, 2, 1.0)
        co.push Math.atan2(y, x)
        1
      end

      def self.math_toint(co : Coroutine) : Int32
        if n = Numbers.to_integer?(co.arg(1))
          co.push n
        else
          co.check_any(1)
          co.push nil
        end
        1
      end

      def self.math_floor(co : Coroutine) : Int32
        n = co.arg(1)
        if n.is_a?(Int64)
          co.push n
        else
          push_num_int(co, check_float(co, 1).floor)
        end
        1
      end

      def self.math_ceil(co : Coroutine) : Int32
        n = co.arg(1)
        if n.is_a?(Int64)
          co.push n
        else
          push_num_int(co, check_float(co, 1).ceil)
        end
        1
      end

      def self.math_fmod(co : Coroutine) : Int32
        a = co.arg(1)
        d = co.arg(2)
        if a.is_a?(Int64) && d.is_a?(Int64)
          if d.to_u64! &+ 1_u64 <= 1_u64 # special cases: -1 or 0
            co.arg_error(2, "zero") if d == 0
            co.push 0_i64 # avoids overflow with MIN % -1
          else
            co.push a.unsafe_mod(d) # truncated, as C's '%'
          end
        else
          # The reference build checks the second argument first.
          y = check_float(co, 2)
          x = check_float(co, 1)
          co.push LibCMath.fmod(x, y)
        end
        1
      end

      def self.math_modf(co : Coroutine) : Int32
        n = co.arg(1)
        if n.is_a?(Int64)
          co.push n
          co.push 0.0
        else
          f = check_float(co, 1)
          # integer part, rounded toward zero
          ip = f < 0 ? f.ceil : f.floor
          push_num_int(co, ip)
          # the test is needed for inf and -inf
          co.push f == ip ? 0.0 : f - ip
        end
        2
      end

      def self.math_sqrt(co : Coroutine) : Int32
        co.push Math.sqrt(check_float(co, 1))
        1
      end

      def self.math_ult(co : Coroutine) : Int32
        a = co.check_integer(1)
        b = co.check_integer(2)
        co.push a.to_u64! < b.to_u64!
        1
      end

      def self.math_log(co : Coroutine) : Int32
        x = check_float(co, 1)
        if co.none_or_nil?(2)
          res = Math.log(x)
        else
          base = check_float(co, 2)
          res = if base == 2.0
                  Math.log2(x)
                elsif base == 10.0
                  Math.log10(x)
                else
                  Math.log(x) / Math.log(base)
                end
        end
        co.push res
        1
      end

      def self.math_exp(co : Coroutine) : Int32
        co.push Math.exp(check_float(co, 1))
        1
      end

      def self.math_deg(co : Coroutine) : Int32
        co.push check_float(co, 1) * DEGREES_PER_RADIAN
        1
      end

      def self.math_rad(co : Coroutine) : Int32
        co.push check_float(co, 1) * RADIANS_PER_DEGREE
        1
      end

      def self.math_frexp(co : Coroutine) : Int32
        m, e = Math.frexp(check_float(co, 1))
        co.push m
        co.push e.to_i64
        2
      end

      def self.math_ldexp(co : Coroutine) : Int32
        x = check_float(co, 1)
        ep = co.check_integer(2).to_i32!
        co.push Math.ldexp(x, ep)
        1
      end

      def self.math_min(co : Coroutine) : Int32
        n = co.arg_count
        co.arg_error(1, "value expected") unless n >= 1
        imin = 1
        2.upto(n) { |i| imin = i if co.less_than?(co.arg(i), co.arg(imin)) }
        co.push co.arg(imin)
        1
      end

      def self.math_max(co : Coroutine) : Int32
        n = co.arg_count
        co.arg_error(1, "value expected") unless n >= 1
        imax = 1
        2.upto(n) { |i| imax = i if co.less_than?(co.arg(imax), co.arg(i)) }
        co.push co.arg(imax)
        1
      end

      def self.math_type(co : Coroutine) : Int32
        case co.arg(1)
        when Int64   then co.push INTEGER_STR
        when Float64 then co.push FLOAT_STR
        else
          co.check_any(1)
          co.push nil
        end
        1
      end

      # Pseudo-random number generator based on 'xoshiro256**'.

      # The state of the pseudo-random number generator ('RanState').
      class RanState
        @s0 = 0_u64
        @s1 = 0_u64
        @s2 = 0_u64
        @s3 = 0_u64

        # Advances the generator and returns its next value ('nextrand').
        def next_rand : UInt64
          s0 = @s0
          s1 = @s1
          s2 = @s2 ^ s0
          s3 = @s3 ^ s1
          res = (s1 &* 5).rotate_left(7) &* 9
          @s0 = s0 ^ s3
          @s1 = s1 ^ s2
          @s2 = s2 ^ s1.unsafe_shl(17)
          @s3 = s3.rotate_left(45)
          res
        end

        # Resets the generator from the seed parts *n1* and *n2* ('setseed').
        def seed(n1 : UInt64, n2 : UInt64) : Nil
          @s0 = n1
          @s1 = 0xff_u64 # avoids a zero state
          @s2 = n2
          @s3 = 0_u64
          16.times { next_rand } # discards initial values to spread the seed
        end
      end

      # Value of the lowest bit of a random float, 2^-53 ('scaleFIG').
      SCALE_FIG = 0.5 / (1_u64 << 52)

      # Returns a float in [0, 1) made from the higher bits of *x* ('I2d').
      @[AlwaysInline]
      def self.i2d(x : UInt64) : Float64
        (x >> 11).to_i64!.to_f64 * SCALE_FIG
      end

      # Returns a hard-to-predict 32-bit seed ('luaL_makeseed').
      def self.make_seed : UInt64
        Random::Secure.rand(UInt32).to_u64
      end

      # Returns a uniformly distributed integer in [0, *n*] made from the
      # random integer *ran*, drawing more values from *state* when needed
      # ('project').
      def self.project(ran : UInt64, n : UInt64, state : RanState) : UInt64
        lim = n
        # spreads '1' bits in 'lim' until it becomes a Mersenne number
        sh = 1
        while lim & (lim &+ 1) != 0
          lim |= lim >> sh
          sh *= 2
        end
        while (ran &= lim) > n
          ran = state.next_rand
        end
        ran
      end

      def self.math_random(co : Coroutine, state : RanState) : Int32
        rv = state.next_rand
        case co.arg_count
        when 0
          co.push i2d(rv)
          return 1
        when 1
          low = 1_i64
          up = co.check_integer(1)
          if up == 0 # a single 0 asks for a full random integer
            co.push rv.to_i64!
            return 1
          end
        when 2
          low = co.check_integer(1)
          up = co.check_integer(2)
        else
          co.error("wrong number of arguments")
        end
        co.arg_error(1, "interval is empty") unless low <= up
        p = project(rv, up.to_u64! &- low.to_u64!, state)
        co.push (p &+ low.to_u64!).to_i64!
        1
      end

      def self.math_randomseed(co : Coroutine, state : RanState) : Int32
        if co.none?(1)
          n1 = make_seed
          n2 = state.next_rand # in case the seed is not that random
        else
          n1 = co.check_integer(1).to_u64!
          n2 = co.opt_integer(2, 0_i64).to_u64!
        end
        state.seed(n1, n2)
        co.push n1.to_i64!
        co.push n2.to_i64!
        2
      end
    end
  end
end
