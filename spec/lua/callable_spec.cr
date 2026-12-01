require "../spec_helper"

private class Boom < Exception
end

private def pcall_message(lua : Lua::State, source : String) : String
  lua.eval("local ok, err = pcall(function() #{source} end); assert(not ok); return err", "=test", as: String)
end

describe "Procs as Lua functions" do
  it "converts arguments and results" do
    lua = Lua::State.new
    lua["add"] = ->(a : Int64, b : Int64) { a + b }
    lua.eval("return add(1, 2)", as: Int64).should eq 3
    lua.eval("return add(1.0, '2')", as: Int64).should eq 3
    lua["join"] = ->(list : Array(String), sep : String) { list.join(sep) }
    lua.eval("return join({'a', 'b'}, '-')", as: String).should eq "a-b"
  end

  it "returns no results for Nil and multiple results for tuples" do
    lua = Lua::State.new
    calls = [] of String
    lua["log"] = ->(message : String) { calls << message; nil }
    lua["divmod"] = ->(a : Int64, b : Int64) { {a // b, a % b} }
    lua.eval("return select('#', log('x'))", as: Int32).should eq 0
    calls.should eq ["x"]
    lua.eval("return divmod(7, 2)", as: Tuple(Int64, Int64)).should eq({3, 1})
    lua["pairs_of"] = ->(n : Int32) { [{n, n}] }
    lua.eval("return pairs_of(4)[1][2]", as: Int32).should eq 4
  end

  it "raises standard argument errors" do
    lua = Lua::State.new
    lua["add"] = ->(a : Int64, b : Int64) { a + b }
    lua["half"] = ->(n : Int32) { n // 2 }
    pcall_message(lua, "add(1, 'x')").should eq "test:1: bad argument #2 to 'add' (number expected, got string)"
    pcall_message(lua, "add(1)").should eq "test:1: bad argument #2 to 'add' (number expected, got no value)"
    pcall_message(lua, "half(1.5)").should eq "test:1: bad argument #1 to 'half' (number has no integer representation)"
    pcall_message(lua, "half(2^40)").should eq "test:1: bad argument #1 to 'half' (value out of range)"
    pcall_message(lua, "half({})").should eq "test:1: bad argument #1 to 'half' (number expected, got table)"
    pcall_message(lua, "local t = {} t.f = half t.f('x')")
      .should eq "test:1: bad argument #1 to 'f' (number expected, got string)"
  end

  it "reports nested argument failures with their path" do
    lua = Lua::State.new
    lua["sum"] = ->(list : Array(Int32)) { list.sum }
    pcall_message(lua, "sum({1, 'x'})").should eq "test:1: bad argument #1 to 'sum' (number expected, got string at [2])"
  end

  it "ignores extra arguments and passes nil for missing optional ones" do
    lua = Lua::State.new
    lua["show"] = ->(a : Int32?, b : String | Int64 | Nil) { "#{a.inspect} #{b.inspect}" }
    lua.eval("return show()", as: String).should eq "nil nil"
    lua.eval("return show(1, 'x', 'extra')", as: String).should eq %(1 "x")
    lua.eval("return show(2, 3)", as: String).should eq "2 3"
    pcall_message(lua, "show(1, {})").should eq "test:1: bad argument #2 to 'show' (string or number expected, got table)"
  end

  it "takes procs without parameters and raw Lua values" do
    lua = Lua::State.new
    lua["answer"] = -> { 42 }
    lua["kind"] = ->(value : Lua::Value) { Lua.type_name(value) }
    lua.eval("return answer() + #kind({})", as: Int32).should eq 47
  end

  it "takes Lua functions as callbacks" do
    lua = Lua::State.new
    lua["twice"] = ->(f : Proc(Int64, Int64), x : Int64) { f.call(f.call(x)) }
    lua.eval("return twice(function(n) return n * 3 end, 2)", as: Int64).should eq 18
    pcall_message(lua, "twice(function(n) error('inner') end, 1)").should eq "test:1: inner"
  end

  it "turns exceptions into Lua errors" do
    lua = Lua::State.new
    lua["fail"] = ->(message : String) { raise Boom.new(message); nil }
    lua.eval("return pcall(fail, 'kaboom')", as: Tuple(Bool, String)).should eq({false, "kaboom"})
    error = expect_raises(Lua::RuntimeError, "kaboom") { lua.eval("fail('kaboom')") }
    error.value.should eq "kaboom"
    error.cause.should be_a Boom
  end

  it "keeps the cause only for the error the exception raised" do
    lua = Lua::State.new
    lua["fail"] = -> { raise Boom.new("first"); nil }
    lua.eval("pcall(fail)")
    error = expect_raises(Lua::RuntimeError, "other") { lua.eval("error('other', 0)") }
    error.cause.should be_nil
  end

  it "converts procs back from Lua functions" do
    lua = Lua::State.new
    lua["inc"] = ->(n : Int64) { n + 1 }
    lua["inc", as: Proc(Int64, Int64)].call(1_i64).should eq 2
  end
end
