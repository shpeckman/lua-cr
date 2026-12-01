require "../spec_helper"

private record Money, cents : Int64 do
  def to_lua(state : Lua::State) : Lua::Value
    Lua::Str.new("$#{cents // 100}.#{(cents % 100).to_s.rjust(2, '0')}")
  end

  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    text = String.from_lua(value, state)
    raise Lua::ConversionError.new("bad amount '#{text}'") unless text =~ /\A\$(\d+)\.(\d\d)\z/
    new($1.to_i64 * 100 + $2.to_i64)
  end
end

private def lua_type(value) : String
  lua = Lua::State.new
  lua["v"] = value
  lua.eval("return type(v)", as: String)
end

private def conversion_error(& : -> _) : String
  expect_raises(Lua::ConversionError) { yield }.message.not_nil!
end

describe "Crystal to Lua conversion" do
  it "converts scalars" do
    lua = Lua::State.new
    lua["n"] = nil
    lua["b"] = true
    lua["i"] = 7_u8
    lua["f"] = 1.5_f32
    lua["s"] = "text"
    lua["y"] = :sym
    lua["c"] = 'é'
    lua.call(lua.load("return n, b, math.type(i), i, f, s, y, c")).map(&.to_s).should eq(
      ["", "true", "integer", "7", "1.5", "text", "sym", "é"])
  end

  it "raises for integers that do not fit in a Lua integer" do
    lua = Lua::State.new
    conversion_error { lua["x"] = UInt64::MAX }.should eq "18446744073709551615 does not fit in a Lua integer"
    lua["x"] = Int64::MIN
    lua.eval("return x == math.mininteger", as: Bool).should be_true
  end

  it "converts arrays, tuples and deques to sequences" do
    lua = Lua::State.new
    lua["a"] = [10, 20, 30]
    lua["t"] = {1, "two"}
    lua["d"] = Deque{1.5}
    lua["nested"] = [[1], [] of Int32]
    lua.eval("return #a .. a[3] .. #t .. t[2] .. d[1] .. #nested[1] .. #nested[2]", as: String).should eq "3302two1.510"
  end

  it "leaves holes for nil elements" do
    lua = Lua::State.new
    lua["a"] = [1, nil, 3]
    lua.eval("return a[2] == nil and a[3] == 3", as: Bool).should be_true
  end

  it "converts hashes and named tuples to tables" do
    lua = Lua::State.new
    lua["h"] = {"a" => 1, 2 => "b"}
    lua["nt"] = {x: 1, y: {z: true}}
    lua.eval("return h.a, h[2], nt.x, nt.y.z", as: Tuple(Int64, String, Int64, Bool)).should eq({1, "b", 1, true})
  end

  it "raises for nil and NaN table keys" do
    lua = Lua::State.new
    conversion_error { lua["h"] = {nil => 1} }.should eq "table index is nil"
    conversion_error { lua["h"] = {Float64::NAN => 1} }.should eq "table index is NaN"
  end

  it "converts bytes to strings" do
    lua = Lua::State.new
    lua["s"] = Bytes[0, 255]
    lua.eval("return #s, s:byte(2)", as: Tuple(Int32, Int32)).should eq({2, 255})
  end

  it "passes Lua values through" do
    lua = Lua::State.new
    table = Lua::Table.new
    lua["t"] = table
    lua["t"].as(Lua::Table).should be table
    lua["s"] = Lua::Str.new("x")
    lua.eval("return s", as: String).should eq "x"
  end

  it "uses the conversions of user types" do
    lua = Lua::State.new
    lua["price"] = Money.new(1250)
    lua.eval("return price", as: String).should eq "$12.50"
    lua.eval("return '$3.05'", as: Money).should eq Money.new(305)
    lua.eval("return {'$1.00'}", as: Array(Money)).should eq [Money.new(100)]
    conversion_error { lua.eval("return 'free'", as: Money) }.should eq "bad amount 'free'"
  end

  it "names Lua types of converted values" do
    lua_type(1).should eq "number"
    lua_type([1]).should eq "table"
    lua_type(->(x : Int64) { x }).should eq "function"
  end
end

describe "Lua to Crystal conversion" do
  it "converts integers" do
    lua = Lua::State.new
    lua.eval("return 3", as: Int32).should eq 3
    lua.eval("return 3.0", as: UInt8).should eq 3_u8
    lua.eval("return '10'", as: Int64).should eq 10
    lua.eval("return '0x10'", as: Int64).should eq 16
    conversion_error { lua.eval("return 3.5", as: Int32) }.should eq "number has no integer representation"
    conversion_error { lua.eval("return 2^63", as: Int64) }.should eq "number has no integer representation"
    conversion_error { lua.eval("return 300", as: Int8) }.should eq "value out of range"
    conversion_error { lua.eval("return -1", as: UInt32) }.should eq "value out of range"
    conversion_error { lua.eval("return 'abc'", as: Int64) }.should eq "number expected, got string"
    conversion_error { lua.eval("return nil", as: Int64) }.should eq "number expected, got nil"
  end

  it "converts floats" do
    lua = Lua::State.new
    lua.eval("return 2", as: Float64).should eq 2.0
    lua.eval("return '1.5'", as: Float32).should eq 1.5_f32
    conversion_error { lua.eval("return 1e300", as: Float32) }.should eq "value out of range"
    conversion_error { lua.eval("return {}", as: Float64) }.should eq "number expected, got table"
  end

  it "converts strings" do
    lua = Lua::State.new
    lua.eval("return 'héllo'", as: String).should eq "héllo"
    lua.eval("return 12", as: String).should eq "12"
    lua.eval("return 1.5", as: String).should eq "1.5"
    lua.eval("return 'a'", as: Char).should eq 'a'
    lua.eval("return 'x\\0'", as: Bytes).should eq Bytes[120, 0]
    conversion_error { lua.eval("return 'ab'", as: Char) }.should eq "string of one character expected"
    conversion_error { lua.eval("return true", as: String) }.should eq "string expected, got boolean"
  end

  it "converts booleans and nil strictly" do
    lua = Lua::State.new
    lua.eval("return false", as: Bool).should be_false
    lua.eval("return nil", as: Nil).should be_nil
    conversion_error { lua.eval("return nil", as: Bool) }.should eq "boolean expected, got nil"
    conversion_error { lua.eval("return 0", as: Nil) }.should eq "nil expected, got number"
  end

  it "converts sequences to arrays and deques" do
    lua = Lua::State.new
    lua.eval("return {1, 2.0, '3'}", as: Array(Int32)).should eq [1, 2, 3]
    lua.eval("return {}", as: Array(String)).should eq [] of String
    lua.eval("return {{1}, {}}", as: Array(Array(Int64))).should eq [[1], [] of Int64]
    lua.eval("return {'a'}", as: Deque(String)).should eq Deque{"a"}
    conversion_error { lua.eval("return {1, nil, 3}", as: Array(Int32)) }.should eq "table is not a sequence"
    conversion_error { lua.eval("return {1, x = 2}", as: Array(Int32)) }.should eq "table is not a sequence"
    conversion_error { lua.eval("return 'x'", as: Array(Int32)) }.should eq "table expected, got string"
  end

  it "converts tables to hashes" do
    lua = Lua::State.new
    lua.eval("return {a = 1, b = 2}", as: Hash(String, Int32)).should eq({"a" => 1, "b" => 2})
    lua.eval("return {10, 20}", as: Hash(Int32, Int32)).should eq({1 => 10, 2 => 20})
    conversion_error { lua.eval("return {[1.5] = 1}", as: Hash(Int32, Int32)) }
      .should eq "number has no integer representation at [1.5]"
  end

  it "converts tables to named tuples and tuples" do
    lua = Lua::State.new
    lua.eval("return {name = 'n', n = 2, extra = 1}", as: NamedTuple(name: String, n: Int64))
      .should eq({name: "n", n: 2})
    lua.eval("return {a = 1}", as: NamedTuple(a: Int32, b: String?)).should eq({a: 1, b: nil})
    lua["t"] = {1, "x"}
    lua["t", as: Tuple(Int32, String)].should eq({1, "x"})
    conversion_error { lua.eval("return {a = 1}", as: NamedTuple(a: Int32, b: String)) }
      .should eq "string expected, got nil at b"
  end

  it "reports the path of nested failures" do
    lua = Lua::State.new
    conversion_error { lua.eval("return {1, 'x'}", as: Array(Int32)) }.should eq "number expected, got string at [2]"
    conversion_error do
      lua.eval("return {items = {{v = 1}, {}}}", as: NamedTuple(items: Array(NamedTuple(v: Int32))))
    end.should eq "number expected, got nil at items[2].v"
    conversion_error { lua.eval("return {['a b'] = 'x'}", as: Hash(String, Int32)) }
      .should eq %(number expected, got string at ["a b"])
  end

  it "converts to unions" do
    lua = Lua::State.new
    lua.eval("return nil", as: Int32?).should be_nil
    lua.eval("return '5'", as: Int32 | String).should eq "5"
    lua.eval("return '5'", as: Int32 | Lua::Table).should eq 5
    lua.eval("return 2", as: Float64 | String).should eq 2.0
    lua.eval("return 2.0", as: Int32 | Float32).should eq 2.0_f32
    lua.eval("return 2.0", as: Int32 | String).should eq 2
    lua.eval("return 1", as: Lua::Value).should eq 1
    conversion_error { lua.eval("return 'x'", as: Int32?) }.should eq "number expected, got string"
    conversion_error { lua.eval("return 'x'", as: Int32 | Bool) }.should eq "boolean or number expected, got string"
  end

  it "converts to Lua value types" do
    lua = Lua::State.new
    lua.eval("return {}", as: Lua::Table).should be_a Lua::Table
    lua.eval("return 'x'", as: Lua::Str).should eq "x"
    lua.eval("return print", as: Lua::Function).should be_a Lua::Function
    conversion_error { lua.eval("return 1", as: Lua::Table) }.should eq "table expected, got number"
  end

  it "converts functions to procs" do
    lua = Lua::State.new
    double = lua.eval("return function(a, b) return a * 2, b end", as: Proc(Int64, String, {Int64, String}))
    double.call(21_i64, "z").should eq({42, "z"})
    callable = lua.eval("return setmetatable({}, {__call = function(self, a) return a + 1 end})", as: Proc(Int64, Int64))
    callable.call(1_i64).should eq 2
    failing = lua.eval("return function() error('bad') end", as: Proc(Nil))
    expect_raises(Lua::RuntimeError, "bad") { failing.call }
    conversion_error { lua.eval("return 5", as: Proc(Int64)) }.should eq "function expected, got number"
  end

  it "uses __name in error messages" do
    lua = Lua::State.new
    conversion_error { lua.eval("return setmetatable({}, {__name = 'Point'})", as: Int32) }
      .should eq "number expected, got Point"
  end
end

describe Lua::State do
  it "gets globals converted" do
    lua = Lua::State.new
    lua.eval("x = 42")
    lua["x", as: Int32].should eq 42
    lua["missing", as: String?].should be_nil
    expect_raises(Lua::ConversionError, "boolean expected, got number") { lua["x", as: Bool] }
  end

  it "sets globals from Crystal values" do
    lua = Lua::State.new
    (lua["list"] = [1, 2]).should eq [1, 2]
    lua.eval("return #list", as: Int32).should eq 2
  end

  it "evaluates with typed results" do
    lua = Lua::State.new
    lua.eval("return 1 + 2", as: Int64).should eq 3
    lua.eval("return 'a', 2", as: Tuple(String, Int64)).should eq({"a", 2})
    lua.eval("return 1", as: Tuple(Int64, String?)).should eq({1, nil})
    lua.eval("return 1, 2", as: Int32).should eq 1
    expect_raises(Lua::ConversionError, "bad result #2 (boolean expected, got number)") do
      lua.eval("return 1, 2", as: Tuple(Int64, Bool))
    end
  end

  it "calls with Crystal arguments and typed results" do
    lua = Lua::State.new
    concat = lua.eval("return function(sep, list) return table.concat(list, sep) end")
    lua.call(concat, ", ", ["a", "b"], as: String).should eq "a, b"
    lua.call(concat, "-", {1, 2}).should eq ["1-2"]
  end

  it "keeps the stack balanced when an argument does not convert" do
    lua = Lua::State.new
    f = lua.eval("return function(...) return select('#', ...) end")
    expect_raises(Lua::ConversionError) { lua.call(f, 1, UInt64::MAX) }
    lua.call(f, 1, 2, as: Int32).should eq 2
  end

  it "raises conversion errors as Lua errors" do
    Lua::ConversionError.new("x").should be_a Lua::Error
  end
end
