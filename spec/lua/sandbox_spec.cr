require "../spec_helper"

describe Lua::State do
  describe ".new" do
    it "opens the sandbox libraries by default" do
      run("return type(string), type(table), type(math), type(coroutine), type(utf8), type(print), debug").should eq ["table", "table", "table", "table", "table", "function", nil]
    end

    it "opens only the selected libraries" do
      lua = Lua::State.new(Lua::Library::Base | Lua::Library::Math)
      plain(lua.call(lua.load("return type(math), string, table, coroutine, utf8, type(print)"))).should eq ["table", nil, nil, nil, nil, "function"]
    end

    it "opens no libraries" do
      lua = Lua::State.new(Lua::Library::None)
      plain(lua.call(lua.load("return print, math"))).should eq [nil, nil]
    end

    it "opens every library" do
      lua = Lua::State.new(Lua::Library::All)
      plain(lua.call(lua.load("return type(debug.traceback)"))).should eq ["function"]
    end
  end

  describe "#instruction_limit=" do
    it "stops runaway code" do
      lua = Lua::State.new
      lua.instruction_limit = 10_000
      expect_raises(Lua::LimitError, "instruction limit exceeded") { lua.eval("while true do end") }
    end

    it "cannot be caught by pcall" do
      lua = Lua::State.new
      lua.instruction_limit = 10_000
      expect_raises(Lua::LimitError) { lua.eval("pcall(function() while true do end end) return 1") }
    end

    it "covers coroutines" do
      lua = Lua::State.new
      lua.instruction_limit = 10_000
      expect_raises(Lua::LimitError) { lua.eval("coroutine.wrap(function() while true do end end)()") }
    end

    it "applies to each call separately" do
      lua = Lua::State.new
      lua.instruction_limit = 1_000
      3.times { lua.eval("local s = 0 for i = 1, 100 do s = s + i end return s").should eq 5050 }
    end

    it "keeps the state usable after the limit" do
      lua = Lua::State.new
      lua.instruction_limit = 1_000
      expect_raises(Lua::LimitError) { lua.eval("while true do end") }
      lua.eval("return 1 + 1").should eq 2
    end

    it "is removed with nil" do
      lua = Lua::State.new
      lua.instruction_limit = 10
      lua.instruction_limit = nil
      lua.instruction_limit.should be_nil
      lua.eval("local s = 0 for i = 1, 1000 do s = s + i end return s").should eq 500500
    end
  end

  describe "#time_limit=" do
    it "stops code that runs too long" do
      lua = Lua::State.new
      lua.time_limit = 20.milliseconds
      expect_raises(Lua::LimitError, "time limit exceeded") { lua.eval("while true do end") }
    end

    it "is removed with nil" do
      lua = Lua::State.new
      lua.time_limit = 1.millisecond
      lua.time_limit = nil
      lua.time_limit.should be_nil
      lua.eval("return 42").should eq 42
    end
  end

  describe Lua::RuntimeError do
    it "carries a traceback" do
      lua = Lua::State.new
      ex = expect_raises(Lua::RuntimeError) do
        lua.call(lua.load("local function f() error('boom') end\nf()", "=chunk"))
      end
      ex.message.should eq "chunk:1: boom"
      ex.traceback.should eq "stack traceback:\n\t[C]: in global 'error'\n\tchunk:1: in local 'f'\n\tchunk:2: in main chunk"
    end
  end
end
