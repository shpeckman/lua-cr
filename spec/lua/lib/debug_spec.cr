require "../../spec_helper"

private ALL = Lua::Library::All

describe "debug library" do
  it "is left out of the sandbox" do
    run("return debug").should eq [nil]
    run("return type(debug)", ALL).should eq ["table"]
  end

  it "describes functions with getinfo" do
    run(<<-LUA, ALL).should eq ["Lua", "spec", 2, 4, 2, false, 1, "C", "[C]", -1, true]
      local up = 1
      local function f(a, b)
        return up
      end
      local i = debug.getinfo(f)
      local p = debug.getinfo(print)
      return i.what, i.short_src, i.linedefined, i.lastlinedefined, i.nparams, i.isvararg, i.nups,
             p.what, p.short_src, p.linedefined, p.isvararg
      LUA
  end

  it "describes active calls by level" do
    run(<<-LUA, ALL).should eq ["f", "local", 2, "main", true, false]
      local function f()
        local i = debug.getinfo(1, "nl")
        return i.name, i.namewhat, i.currentline
      end
      local name, namewhat, line = f()
      return name, namewhat, line, debug.getinfo(1, "S").what,
             debug.getinfo(1, "f").func ~= nil, debug.getinfo(50) ~= nil
      LUA
  end

  it "flags tail calls" do
    run(<<-LUA, ALL).should eq [true, false]
      local function g() return debug.getinfo(1, "t").istailcall end
      local function f() return g() end
      return f(), (g())
      LUA
  end

  it "rejects invalid getinfo options" do
    run_error("debug.getinfo(1, 'X')", ALL).should contain "invalid option"
    run_error("debug.getinfo(1, '>S')", ALL).should contain "invalid option '>'"
  end

  it "reads and writes local variables" do
    run(<<-LUA, ALL).should eq ["a", 1, "b", 2, "b", 20, "a", nil]
      local function f(a, b)
        local n1, v1 = debug.getlocal(1, 1)
        local n2, v2 = debug.getlocal(1, 2)
        local set = debug.setlocal(1, 2, 20)
        return n1, v1, n2, v2, set, b
      end
      local n1, v1, n2, v2, set, b = f(1, 2)
      return n1, v1, n2, v2, set, b, debug.getlocal(f, 1), debug.getlocal(1, 50)
      LUA
  end

  it "reads variable arguments as negative locals" do
    run(<<-LUA, ALL).should eq ["(vararg)", "x", "(vararg)", "y"]
      local function f(...)
        local n1, v1 = debug.getlocal(1, -1)
        local n2, v2 = debug.getlocal(1, -2)
        return n1, v1, n2, v2
      end
      return f("x", "y")
      LUA
  end

  it "reports levels out of range" do
    run_error("debug.getlocal(50, 1)", ALL).should contain "level out of range"
  end

  it "reads, writes, identifies and joins upvalues" do
    run(<<-LUA, ALL).should eq ["a", 1, "b", 30, true, false, 1]
      local a, b = 1, 2
      local function f() return a + b end
      local function g() return a end
      local n1, v1 = debug.getupvalue(f, 1)
      local n2 = debug.setupvalue(f, 2, 29)
      local same = debug.upvalueid(f, 1) == debug.upvalueid(g, 1)
      local other = debug.upvalueid(f, 1) == debug.upvalueid(f, 2)
      local sum = f()
      debug.upvaluejoin(f, 2, g, 1)
      return n1, v1, n2, sum, same, other, f() - 1
      LUA
  end

  it "calls hooks on calls, returns and lines" do
    run(<<-LUA, ALL).should eq ["return line:4 call line:2 return line:5 call", "l", 0]
      local events = {}
      local function k() end
      debug.sethook(function(e, l) events[#events + 1] = l and e .. ":" .. l or e end, "crl")
      k()
      debug.sethook()
      local f, mask, count = debug.gethook()
      debug.sethook(function() end, "l")
      local _, mask2, count2 = debug.gethook()
      debug.sethook()
      return table.concat(events, " "), mask2, count2
      LUA
  end

  it "calls count hooks" do
    run(<<-LUA, ALL).should eq [true, nil]
      local n = 0
      debug.sethook(function() n = n + 1 end, "", 1)
      for i = 1, 100 do end
      debug.sethook()
      return n > 100, debug.gethook()
      LUA
  end

  it "builds tracebacks" do
    run(<<-LUA, ALL).should eq ["msg\nstack traceback:\n\tspec:1: in local 'f'\n\tspec:3: in main chunk", "12\nstack traceback:\n\tspec:3: in main chunk", true]
      local function f() return debug.traceback("msg") end
      local t = {}
      return f(), debug.traceback(12), debug.traceback(t) == t
      LUA
  end

  it "traces suspended coroutines" do
    run(<<-LUA, ALL).should eq ["stack traceback:\n\t[C]: in field 'yield'\n\tspec:1: in function <spec:1>"]
      local co = coroutine.create(function() coroutine.yield() end)
      coroutine.resume(co)
      return debug.traceback(co)
      LUA
  end

  it "sets metatables on any type" do
    run(<<-LUA, ALL).should eq [14, true]
      debug.setmetatable(0, {__index = {double = function(n) return n * 2 end}})
      return (7):double(), debug.getmetatable(1) ~= nil
      LUA
  end

  it "exposes the registry" do
    run("local r = debug.getregistry() return r[2] == _G, r._LOADED.string == string", ALL).should eq [true, true]
  end
end
