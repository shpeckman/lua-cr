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

    it "finds string keys across many loaded chunks" do
      lua = Lua::State.new
      lua.eval("t = {}")
      5000.times { |i| lua.eval("t.k#{i} = #{i}") }
      lua.eval("return t.k0 + t.k4999 + #{"t.k2500"}").should eq 7499
      lua.eval("local s = 0 for i = 0, 4999 do s = s + t['k' .. i] end return s").should eq 12497500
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

  describe "#call from a proc" do
    it "runs in the coroutine that called the proc" do
      lua = nesting_state
      lua.eval(<<-LUA, as: Tuple(Bool, Bool, String, String)).should eq({true, false, "running", "attempt to yield across a C-call boundary"})
        local co
        co = coroutine.create(function()
          return each(function()
            local _, err = pcall(coroutine.yield)
            return {coroutine.running() == co, coroutine.isyieldable(), coroutine.status(co), err}
          end)
        end)
        return table.unpack(select(2, coroutine.resume(co)))
        LUA
    end

    it "lets a coroutine close itself from the callback" do
      lua = nesting_state
      lua.eval(<<-LUA, as: Tuple(String, String)).should eq({"closed", "dead"})
        local log
        local co
        co = coroutine.create(function()
          local x <close> = setmetatable({}, {__close = function() log = "closed" end})
          each(function() coroutine.close(co) end)
        end)
        coroutine.resume(co)
        return log, coroutine.status(co)
        LUA
    end

    it "runs the hooks of the coroutine that called the proc" do
      lua = nesting_state(Lua::Library::All)
      lua.eval(<<-LUA, "=test", as: Tuple(Bool, Bool)).should eq({true, true})
        local seen = false
        local co = coroutine.create(function()
          debug.sethook(function(_, line) if line == 5 then seen = true end end, "l")
          each(function()
            local a = 1
          end)
          debug.sethook()
        end)
        coroutine.resume(co)
        return seen, debug.gethook() == nil
        LUA
    end

    it "passes errors on to Lua without unwinding first" do
      lua = nesting_state(Lua::Library::All)
      lua.eval(<<-LUA, "=test", as: Tuple(String, Bool)).should eq({"handler:E close:H", true})
        local log = {}
        local function f()
          local x <close> = setmetatable({}, {__close = function(_, e) log[#log + 1] = "close:" .. tostring(e) end})
          error("E", 0)
        end
        xpcall(each, function(e) log[#log + 1] = "handler:" .. e return "H" end, f)
        local _, tb = xpcall(each, debug.traceback, function() error("boom") end)
        return table.concat(log, " "), tb:find("[C]: in global 'error'", 1, true) ~= nil
        LUA
    end

    it "keeps the cause and traceback through nested calls" do
      lua = nesting_state
      lua["fail"] = -> : Nil { raise ArgumentError.new("deep") }
      error = expect_raises(Lua::RuntimeError, "deep") { lua.eval("each(function() return each(fail) end)", "=chunk") }
      error.cause.should be_a ArgumentError
      error.traceback.to_s.should start_with "stack traceback:\n\t[C]: in function 'fail'\n\t[C]: in global 'each'"
    end

    it "keeps the traceback when a __close method calls back" do
      lua = nesting_state
      error = expect_raises(Lua::RuntimeError, "chunk:2: boom") { lua.eval(<<-LUA, "=chunk") }
        local x <close> = setmetatable({}, {__close = function() each(function() end) end})
        error("boom")
        LUA
      error.traceback.should_not be_nil
    end

    it "applies limits set from the proc to the rest of the call" do
      lua = nesting_state
      lua["limit"] = ->(n : Int64) { lua.instruction_limit = n; nil }
      expect_raises(Lua::LimitError, "instruction limit exceeded") { lua.eval("limit(1000) while true do end") }
      lua.instruction_limit = nil
      lua["guarded"] = ->(f : Lua::Value) do
        lua.instruction_limit = 100
        begin
          lua.call(f)
        rescue Lua::LimitError
        end
        lua.instruction_limit = nil
        "stopped"
      end
      lua.eval("return guarded(function() while true do end end)").should eq "stopped"
    end

    it "counts nested calls and coroutines toward one C stack" do
      lua = nesting_state
      lua.eval(<<-LUA, as: Tuple(Bool, Bool)).should eq({false, true})
        local function level()
          return coroutine.wrap(function() return each(level) end)()
        end
        local ok, err = pcall(level)
        return ok, tostring(err):find("stack overflow") ~= nil
        LUA
    end

    it "counts the nesting of code it loads toward the C stack" do
      lua = nesting_state
      lua.eval(<<-LUA, as: Tuple(Bool, String)).should eq({true, "C stack overflow"})
        local code = "return " .. string.rep("(", 150) .. "1" .. string.rep(")", 150)
        local function nest(n, f)
          if n == 0 then return f() end
          return each(function() return nest(n - 1, f) end)
        end
        local top = load(code) ~= nil
        local err = nest(60, function() return select(2, load(code)) end)
        return top, err:match("C stack overflow")
        LUA
    end
  end
end

# Returns a state whose global `each` calls a function from Crystal and
# returns its first result.
private def nesting_state(libraries = Lua::Library::Sandbox) : Lua::State
  lua = Lua::State.new(libraries)
  lua["each"] = ->(f : Lua::Value) { lua.call(f).first? }
  lua
end
