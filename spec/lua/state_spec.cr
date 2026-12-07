require "../spec_helper"

describe Lua::State do
  describe "#eval" do
    it "returns the first result" do
      Lua::State.new.eval("return 6 * 7, 1").should eq 42
    end

    it "returns nil without results" do
      Lua::State.new.eval("local x = 1").should be_nil
    end

    it "keeps globals between chunks" do
      lua = Lua::State.new
      lua.eval("counter = 10")
      lua.eval("counter = counter + 1")
      lua["counter"].should eq 11
    end

    it "raises SyntaxError for invalid source" do
      ex = expect_raises(Lua::SyntaxError) { Lua::State.new.eval("x = ", "=input") }
      ex.message.should eq "input:1: unexpected symbol near <eof>"
    end

    it "raises RuntimeError with the error object" do
      ex = expect_raises(Lua::RuntimeError) { Lua::State.new.eval("error({code = 7})") }
      value = ex.value.as(Lua::Table)
      value[Lua::Str.new("code")].should eq 7
      ex.message.should eq "(error object is a table value)"
    end

    it "prefixes string errors with the position" do
      ex = expect_raises(Lua::RuntimeError) { Lua::State.new.eval("\nerror('boom')", "@main.lua") }
      ex.message.should eq "main.lua:2: boom"
      ex.value.should eq Lua::Str.new("main.lua:2: boom")
    end

    it "stays usable after an error" do
      lua = Lua::State.new
      expect_raises(Lua::RuntimeError) { lua.eval("local t = nil; return t.x") }
      lua.eval("return 1 + 1").should eq 2
    end
  end

  describe "#[]" do
    it "reads and writes globals" do
      lua = Lua::State.new
      lua["answer"] = 42_i64
      lua.eval("return answer + 0.5").should eq 42.5
      lua.eval("greeting = 'hi'")
      lua["greeting"].should eq Lua::Str.new("hi")
    end

    it "exposes the basic functions" do
      lua = Lua::State.new
      lua["print"].should be_a Lua::Function
      lua["_G"].as(Lua::Table).should be lua.globals
      lua["_VERSION"].should eq Lua::Str.new("Lua 5.5")
    end
  end

  describe "#stdout=" do
    it "receives what print writes" do
      lua = Lua::State.new
      lua.stdout = out = IO::Memory.new
      lua.eval("print('a', 1, nil)")
      out.to_s.should eq "a\t1\tnil\n"
    end
  end

  describe "#stderr=" do
    it "receives warnings" do
      lua = Lua::State.new
      lua.stderr = err = IO::Memory.new
      lua.eval("warn('@on') warn('a', 'b') warn('c')")
      err.to_s.should eq "Lua warning: ab\nLua warning: c\n"
    end
  end

  describe "#stdin=" do
    it "feeds debug.debug" do
      lua = Lua::State.new(Lua::Library::Sandbox | Lua::Library::Debug)
      lua.stdin = IO::Memory.new("x = 1 + 1\nerror('boom')\ncont\n")
      lua.stderr = err = IO::Memory.new
      lua.eval("debug.debug() return x").should eq 2
      err.to_s.should eq "lua_debug> lua_debug> (debug command):1: boom\nlua_debug> "
    end
  end

  describe "#load" do
    it "compiles without running" do
      lua = Lua::State.new
      f = lua.load("ran = true")
      lua["ran"].should be_nil
      lua.call(f)
      lua["ran"].should be_true
    end

    it "names chunks after their source by default" do
      ex = expect_raises(Lua::RuntimeError) { Lua::State.new.eval("error('x')") }
      ex.message.should eq %([string "error('x')"]:1: x)
    end

    it "loads binary chunks" do
      lua = Lua::State.new
      chunk = lua.eval("return string.dump(function(a) return a * 2, 'done' end)").as(Lua::Str)
      other = Lua::State.new
      other.call(other.load(chunk.to_slice), 21_i64).should eq [42, Lua::Str.new("done")]
    end

    it "raises SyntaxError for malformed binary chunks" do
      lua = Lua::State.new
      chunk = lua.eval("return string.dump(function() end)").as(Lua::Str).to_slice
      ex = expect_raises(Lua::SyntaxError) { lua.load(chunk[0, 20], "=chunk") }
      ex.message.should eq "chunk: bad binary format (truncated chunk)"
      ex = expect_raises(Lua::SyntaxError) { lua.load(chunk[0, 20]) }
      ex.message.should eq "binary string: bad binary format (truncated chunk)"
      bad = chunk.dup
      bad[4] = 0x54_u8
      ex = expect_raises(Lua::SyntaxError) { lua.load(bad, "@file.lua") }
      ex.message.should eq "file.lua: bad binary format (version mismatch)"
    end
  end

  describe "#call" do
    it "passes arguments and returns all results" do
      lua = Lua::State.new
      f = lua.load("local a, b = ... return b, a, a + b")
      lua.call(f, 1_i64, 2.5).should eq [2.5, 1, 3.5]
    end

    it "calls Lua functions stored in globals" do
      lua = Lua::State.new
      lua.eval("function add(a, b) return a + b end")
      lua.call(lua["add"], 2_i64, 3_i64).should eq [5]
    end

    it "raises RuntimeError when the value is not callable" do
      ex = expect_raises(Lua::RuntimeError) { Lua::State.new.call(nil) }
      ex.message.should eq "attempt to call a nil value"
    end
  end
end
