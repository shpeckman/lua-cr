require "../spec_helper"

describe Lua::State do
  describe ".new" do
    it "opens the sandbox libraries by default" do
      run("return type(string), type(table), type(math), type(coroutine), type(utf8), type(os), type(io), type(require), type(print), debug").should eq ["table", "table", "table", "table", "table", "table", "table", "function", "function", nil]
    end

    it "runs no commands without Process" do
      run("return io.popen, os.execute, type(os.exit), type(os.remove)").should eq [nil, nil, "function", "function"]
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

    it "counts the comparisons of table.sort" do
      lua = Lua::State.new
      lua.instruction_limit = 300_000
      lua.eval("t = {} for i = 1, 30000 do t[i] = -i end")
      expect_raises(Lua::LimitError, "instruction limit exceeded") { lua.eval("return pcall(table.sort, t)") }
    end

    it "counts the steps of a pattern match" do
      lua = Lua::State.new
      lua.instruction_limit = 100_000
      expect_raises(Lua::LimitError, "instruction limit exceeded") do
        lua.eval("return pcall(string.find, string.rep('a', 22), string.rep('.-', 12) .. 'b')")
      end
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

    it "stops a slow pattern match" do
      lua = Lua::State.new
      lua.time_limit = 20.milliseconds
      expect_raises(Lua::LimitError, "time limit exceeded") do
        lua.eval("return pcall(string.find, string.rep('a', 22), string.rep('.-', 12) .. 'b')")
      end
    end

    it "is removed with nil" do
      lua = Lua::State.new
      lua.time_limit = 1.millisecond
      lua.time_limit = nil
      lua.time_limit.should be_nil
      lua.eval("return 42").should eq 42
    end
  end

  describe "#memory_limit=" do
    it "stops a table that grows past the limit" do
      lua = Lua::State.new
      lua.memory_limit = 1_000_000
      expect_raises(Lua::LimitError, "memory limit exceeded") do
        lua.eval("local t = {} for i = 1, 1e7 do t[i] = {} end")
      end
    end

    it "stops large strings before they are allocated" do
      lua = Lua::State.new
      lua.memory_limit = 1_000_000
      expect_raises(Lua::LimitError, "memory limit exceeded") { lua.eval("return string.rep('x', 1e9)") }
      expect_raises(Lua::LimitError, "memory limit exceeded") { lua.eval("local s = 'x' while true do s = s .. s end") }
      expect_raises(Lua::LimitError, "memory limit exceeded") { lua.eval("return table.create(1e8)") }
    end

    it "cannot be caught by pcall" do
      lua = Lua::State.new
      lua.memory_limit = 1_000_000
      expect_raises(Lua::LimitError, "memory limit exceeded") do
        lua.eval("pcall(string.rep, 'x', 1e9) return 'caught'")
      end
    end

    it "counts what coroutine.wrap and string.gmatch hold" do
      {"coroutine.wrap(function() return big end)", "string.gmatch(big, 'x')"}.each do |make|
        lua = Lua::State.new
        lua.memory_limit = 1_000_000
        expect_raises(Lua::LimitError, "memory limit exceeded") do
          lua.eval("held = {} for i = 1, 100 do local big = string.rep('x', 1e5) .. i held[i] = #{make} end")
        end
      end
    end

    it "lets code that frees what it allocates run" do
      lua = Lua::State.new
      lua.memory_limit = 1_000_000
      lua.eval("local n = 0 for i = 1, 1e6 do local t = {i, tostring(i)} n = n + #t end return n").should eq 2_000_000
    end

    it "keeps the state usable once it holds less" do
      lua = Lua::State.new
      lua.memory_limit = 1_000_000
      expect_raises(Lua::LimitError) { lua.eval("t = {} for i = 1, 1e7 do t[i] = i end") }
      lua["t"] = nil
      lua.eval("local s = 0 for i = 1, 1e5 do s = s + i end return s").should eq 5_000_050_000
    end

    it "is removed with nil" do
      lua = Lua::State.new
      lua.memory_limit = 1_000
      lua.memory_limit.should eq 1_000
      lua.memory_limit = nil
      lua.memory_limit.should be_nil
      lua.eval("return #string.rep('x', 1e6)").should eq 1_000_000
    end
  end

  describe "binary chunks" do
    it "are refused by load in the sandbox" do
      run("return load(string.dump(function() return 1 end))").should eq [nil, "attempt to load a binary chunk (binary chunks are disabled)"]
      run("return load(string.dump(function() return 1 end), 'c', 'bt')").should eq [nil, "attempt to load a binary chunk (binary chunks are disabled)"]
      run("return load('return 1', 'c', 'bt')()").should eq [1]
    end

    it "are accepted by load with BinaryChunks" do
      run("return load(string.dump(function() return 1 end))()", BINARY).should eq [1]
    end

    it "are accepted by State#load" do
      lua = Lua::State.new
      chunk = lua.eval("return string.dump(function() return 2 end)").as(Lua::Str)
      lua.call(lua.load(chunk.to_slice)).should eq [2]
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
