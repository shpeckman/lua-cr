require "../../spec_helper"

describe "math library" do
  it "defines the constants" do
    run("return math.pi, math.huge, -math.huge, math.maxinteger, math.mininteger").should eq [Math::PI, Float64::INFINITY, -Float64::INFINITY, Int64::MAX, Int64::MIN]
    run("return math.type(math.pi), math.type(math.maxinteger), math.maxinteger + 1 == math.mininteger").should eq ["float", "integer", true]
  end

  it "has no compatibility functions" do
    run("return math.pow, math.cosh, math.sinh, math.tanh, math.atan2, math.log10").should eq [nil, nil, nil, nil, nil, nil]
  end

  it "computes absolute values" do
    run("return math.abs(-3), math.abs(3), math.abs(-3.5), math.abs(math.mininteger), math.abs(-math.maxinteger)").should eq [3, 3, 3.5, Int64::MIN, Int64::MAX]
    run("return 1 / math.abs(-0.0), math.abs('-2')").should eq [Float64::INFINITY, 2.0]
  end

  it "rounds with floor and ceil" do
    run("return math.floor(3.7), math.floor(-3.7), math.ceil(3.2), math.ceil(-3.2)").should eq [3, -4, 4, -3]
    run("return math.type(math.floor(3.7)), math.type(math.floor(5)), math.floor(math.mininteger), math.ceil(math.maxinteger)").should eq ["integer", "integer", Int64::MIN, Int64::MAX]
    run("return math.floor(1e100), math.ceil(-1e100), math.floor(2^63), math.floor(-2^63)").should eq [1e100, -1e100, 2.0**63, Int64::MIN]
    run("return math.floor(1/0), math.ceil(-1/0), math.floor(0/0) ~= math.floor(0/0)").should eq [Float64::INFINITY, -Float64::INFINITY, true]
    run("return math.floor('3.7'), math.ceil(-0.5), math.type(math.ceil(-0.5))").should eq [3, 0, "integer"]
  end

  it "computes fmod" do
    run("return math.fmod(7, 3), math.fmod(-7, 3), math.fmod(7, -3), math.fmod(-7, -3)").should eq [1, -1, 1, -1]
    run("return math.fmod(math.mininteger, -1), math.fmod(math.mininteger, math.mininteger), math.fmod(5, -1)").should eq [0, 0, 0]
    run("return math.fmod(7.5, 2), math.fmod(-7.5, 2), math.fmod(7, 2.0), math.fmod(1, math.huge)").should eq [1.5, -1.5, 1.0, 1.0]
    run("local x = math.fmod(1, 0.0) return x ~= x, math.type(math.fmod(4, 2.0))").should eq [true, "float"]
    run("return pcall(math.fmod, 1, 0)").should eq [false, "bad argument #2 to 'math.fmod' (zero)"]
    run("return pcall(math.fmod, {}, {})").should eq [false, "bad argument #2 to 'math.fmod' (number expected, got table)"]
  end

  it "splits numbers with modf" do
    run("return math.modf(3.5)").should eq [3, 0.5]
    run("return math.modf(-2.5)").should eq [-2, -0.5]
    run("return math.modf(5)").should eq [5, 0.0]
    run("return math.modf(1/0)").should eq [Float64::INFINITY, 0.0]
    run("return math.modf(-1/0)").should eq [-Float64::INFINITY, 0.0]
    run("return math.modf(3e35)").should eq [3e35, 0.0]
    run("local a, b = math.modf(0/0) return a ~= a, b ~= b").should eq [true, true]
    run("return math.type((math.modf(3.5))), math.type((math.modf(2^70)))").should eq ["integer", "float"]
  end

  it "converts with tointeger" do
    run("return math.tointeger(3.0), math.tointeger(3.5), math.tointeger(7), math.tointeger(2^63), math.tointeger(-2^63)").should eq [3, nil, 7, nil, Int64::MIN]
    run("return math.tointeger('8'), math.tointeger('x'), math.tointeger({}), math.tointeger(0/0)").should eq [8, nil, nil, nil]
    run("return pcall(math.tointeger)").should eq [false, "bad argument #1 to 'math.tointeger' (value expected)"]
  end

  it "reports number types" do
    run("return math.type(1), math.type(1.0), math.type('1'), math.type(nil), math.type({})").should eq ["integer", "float", nil, nil, nil]
    run("return pcall(math.type)").should eq [false, "bad argument #1 to 'math.type' (value expected)"]
  end

  it "compares unsigned with ult" do
    run("return math.ult(1, 2), math.ult(-1, 2), math.ult(2, -1), math.ult(math.maxinteger, math.mininteger), math.ult(3, 3)").should eq [true, false, true, true, false]
    run("return pcall(math.ult, 1.5, 2)").should eq [false, "bad argument #1 to 'math.ult' (number has no integer representation)"]
  end

  it "finds minimum and maximum" do
    run("return math.max(1, 5, 3), math.min(4, -2, 8), math.max(7), math.min(1.5, 2)").should eq [5, -2, 7, 1.5]
    run("return math.type(math.max(1.0, 1)), math.type(math.max(1, 1.0)), math.type(math.min(1, 1.0))").should eq ["float", "integer", "integer"]
    run("return math.max('a', 'c', 'b'), math.min('b', 'a')").should eq ["c", "a"]
    run("return math.max(math.maxinteger, 2^63), math.min(math.mininteger, -2^63)").should eq [2.0**63, Int64::MIN]
    run("return pcall(math.max)").should eq [false, "bad argument #1 to 'math.max' (value expected)"]
    run("return pcall(math.min, 1, 'x')").should eq [false, "attempt to compare string with number"]
    run("return pcall(math.max, 1, 'x')").should eq [false, "attempt to compare number with string"]
  end

  it "uses __lt in min and max" do
    run(<<-LUA).should eq [1, 3]
      local mt = {__lt = function(a, b) return a.v < b.v end}
      local function n(v) return setmetatable({v = v}, mt) end
      return math.min(n(2), n(1), n(3)).v, math.max(n(2), n(3), n(1)).v
      LUA
  end

  it "computes logarithms, exponentials and roots" do
    run("return math.log(1), math.log(8, 2), math.log(100, 10), math.log(27, 3), math.log(8, nil)").should eq [0.0, 3.0, 2.0, Math.log(27.0) / Math.log(3.0), Math.log(8.0)]
    run("return math.log(0), math.exp(0), math.exp(1), math.sqrt(16), math.sqrt(2)").should eq [-Float64::INFINITY, 1.0, Math::E, 4.0, Math.sqrt(2.0)]
    run("local x = math.sqrt(-1) return x ~= x, math.type(math.sqrt(4))").should eq [true, "float"]
  end

  it "computes trigonometric functions" do
    run("return math.sin(0), math.cos(0), math.tan(0), math.sin(1), math.cos(1), math.tan(1)").should eq [0.0, 1.0, 0.0, Math.sin(1.0), Math.cos(1.0), Math.tan(1.0)]
    run("return math.asin(1), math.acos(1), math.atan(1), math.atan(1, 2), math.atan(1, nil)").should eq [Math::PI / 2, 0.0, Math::PI / 4, Math.atan2(1.0, 2.0), Math::PI / 4]
    run("return math.atan(0.0, -1), math.atan(-0.0, -1)").should eq [Math::PI, -Math::PI]
  end

  it "converts angles" do
    run("return math.deg(math.pi), math.rad(180), math.deg(1), math.rad(1)").should eq [180.0, Math::PI, 180.0 / Math::PI, Math::PI / 180.0]
  end

  it "splits and builds floats with frexp and ldexp" do
    run("return math.frexp(8)").should eq [0.5, 4]
    run("return math.frexp(-3.5)").should eq [-0.875, 2]
    run("return math.frexp(0)").should eq [0.0, 0]
    run("return math.ldexp(1, 10), math.ldexp(0.5, -1), math.ldexp(3, 0), math.ldexp(1, 1024)").should eq [1024.0, 0.25, 3.0, Float64::INFINITY]
    run("return pcall(math.ldexp, 1, 1.5)").should eq [false, "bad argument #2 to 'math.ldexp' (number has no integer representation)"]
  end

  it "checks argument types" do
    run("return pcall(math.sin, 'a')").should eq [false, "bad argument #1 to 'math.sin' (number expected, got string)"]
    run("return pcall(math.sqrt)").should eq [false, "bad argument #1 to 'math.sqrt' (number expected, got no value)"]
    run("return pcall(math.log, 1, {})").should eq [false, "bad argument #2 to 'math.log' (number expected, got table)"]
    run("return math.sin('0'), math.abs(' -3 ')").should eq [0.0, 3.0]
  end

  it "generates the reference random sequence" do
    # Values printed by the reference interpreter with the same seeds.
    run("math.randomseed(1007) return math.random(0)").should eq [8822622750169614806]
    run("math.randomseed(1007, 0) return math.random()").should eq [0.47827533763769658]
    run("math.randomseed(42) return math.random(0), math.random(10), math.random(-10, 10)").should eq [-1276290044721465627, 2, 1]
    run("math.randomseed(1, 2) return math.random(0), math.random(1 << 40)").should eq [8291693048688576641, 1044426370953]
    run("math.randomseed(123) local r = math.random return r(100), r(100), r(100), r(100), r(100)").should eq [37, 41, 89, 48, 58]
    run("math.randomseed(-7, 99) return math.random(math.mininteger, math.maxinteger), math.random(0), math.random(3, 3)").should eq [-5252523332564840006, -202893522911372391, 3]
    run("math.randomseed(0) return math.random(), math.random(), math.random(1000000)").should eq [0.2469118419609948, 0.23482927841848023, 391084]
  end

  it "returns and repeats seeds with randomseed" do
    run("return math.randomseed(7), math.randomseed(-1, 5)").should eq [7, -1, 5]
    run(<<-LUA).should eq [true, true]
      local x, y = math.randomseed()
      local a = math.random(0)
      math.randomseed(x, y)
      local ok = math.type(x) == "integer" and x >= 0 and x < (1 << 32)
      return ok, math.random(0) == a
      LUA
  end

  it "generates numbers in the requested ranges" do
    run(<<-LUA).should eq [true]
      for _ = 1, 1000 do
        local f = math.random()
        assert(math.type(f) == "float" and 0 <= f and f < 1)
        local i = math.random(6)
        assert(math.type(i) == "integer" and 1 <= i and i <= 6)
        local j = math.random(-3, 3)
        assert(-3 <= j and j <= 3)
        local k = math.random(math.maxinteger - 1, math.maxinteger)
        assert(k >= math.maxinteger - 1)
        local m = math.random(math.mininteger, math.mininteger + 1)
        assert(m <= math.mininteger + 1)
      end
      return math.random(5, 5) == 5 and math.random(1.0, 1.0) == 1
      LUA
  end

  it "checks random arguments" do
    run("return pcall(math.random, 1, 2, 3)").should eq [false, "wrong number of arguments"]
    run("return pcall(math.random, 2, 1)").should eq [false, "bad argument #1 to 'math.random' (interval is empty)"]
    run("return pcall(math.random, -5)").should eq [false, "bad argument #1 to 'math.random' (interval is empty)"]
    run("return pcall(math.random, 1.5)").should eq [false, "bad argument #1 to 'math.random' (number has no integer representation)"]
    run("return pcall(math.randomseed, nil)").should eq [false, "bad argument #1 to 'math.randomseed' (number expected, got nil)"]
  end

  it "keeps a separate generator per state" do
    a = Lua::State.new
    b = Lua::State.new
    a.call(a.load("math.randomseed(99)", "=a"))
    b.call(b.load("math.randomseed(99)", "=b"))
    first = a.call(a.load("return math.random(0)", "=a"))
    a.call(a.load("return math.random(0)", "=a"))
    b.call(b.load("return math.random(0)", "=b")).should eq first
  end
end
