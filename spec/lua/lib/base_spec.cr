require "../../spec_helper"

describe "basic functions" do
  it "reports types" do
    run("return type(nil), type(true), type(1), type('s'), type({}), type(print)").should eq ["nil", "boolean", "number", "string", "table", "function"]
  end

  it "converts with tonumber and tostring" do
    run("return tonumber('0x10'), tonumber('10', 2), tonumber(' 12 '), tonumber('z', 36), tonumber('1e2'), tonumber('x')").should eq [16, 2, 12, 35, 100.0, nil]
    run("return tostring(1), tostring(1.0), tostring(-0.0), tostring(1/0), tostring(nil), tostring(true)").should eq ["1", "1.0", "-0.0", "inf", "nil", "true"]
  end

  it "uses __tostring and __name" do
    run("return tostring(setmetatable({}, {__tostring = function() return 'T!' end}))").should eq ["T!"]
    run("return tostring(setmetatable({}, {__name = 'Point'}))").first.as(String).should start_with "Point: 0x"
  end

  it "iterates with pairs, ipairs and next" do
    run("local s = 0 for k, v in pairs({a = 1, b = 2, 3}) do s = s + v end return s").should eq [6]
    run("local s = 0 for i, v in ipairs({10, 20, nil, 40}) do s = s + i * v end return s").should eq [50]
    run("return next({}), next({5})").should eq [nil, 1, 5]
  end

  it "honors __pairs" do
    run(<<-LUA).should eq ["k", "v"]
      local t = setmetatable({}, {__pairs = function() return function(_, k) if not k then return "k", "v" end end, nil, nil end})
      for k, v in pairs(t) do return k, v end
      LUA
  end

  it "selects arguments" do
    run("return select('#', 1, nil, 3), select(2, 'a', 'b', 'c'), select(-1, 'x', 'y')").should eq [3, "b", "y"]
    run("return pcall(select, -9223372036854775807 - 1, 1)").should eq [false, "bad argument #1 to 'select' (index out of range)"]
  end

  it "catches errors with pcall and xpcall" do
    run("return pcall(error, 'boom')").should eq [false, "boom"]
    run("return pcall(error)").should eq [false, "<no error object>"]
    run("return xpcall(function() error({code = 1}) end, function(e) return e.code end)").should eq [false, 1]
    run("return xpcall(function(a, b) return a + b end, print, 1, 2)").should eq [true, 3]
  end

  it "adds positions by error level" do
    run("local function f() error('deep', 2) end return pcall(function() f() end)").should eq [false, "spec:1: deep"]
    run("return pcall(error, 'msg', 0)").should eq [false, "msg"]
  end

  it "asserts" do
    run("return assert(1, 2, 3)").should eq [1, 2, 3]
    run_error("assert(false)").should eq "spec:1: assertion failed!"
    run_error("assert(nil, 'custom')").should eq "spec:1: custom"
  end

  it "accesses tables raw" do
    run(<<-LUA).should eq [nil, 1, 3, 2, true]
      local t = setmetatable({}, {__index = function() return 1 end, __len = function() return 99 end})
      rawset(t, "x", 2)
      return rawget(t, "y"), t.y, rawlen({1, 2, 3}), rawget(t, "x"), rawequal(t, t)
      LUA
  end

  it "protects metatables" do
    run("local t = setmetatable({}, {__metatable = 'locked'}) return getmetatable(t), pcall(setmetatable, t, {})").should eq ["locked", false, "cannot change a protected metatable"]
  end

  it "loads chunks from strings and functions" do
    run("return load('return 1 + ...')(41)").should eq [42]
    run("local parts = {'return ', '2', ' * 21'} local i = 0 return load(function() i = i + 1 return parts[i] end)()").should eq [42]
    run("local n = 0 local f, e = load(function() n = n + 1 return '@' end) return f, e, n").should eq [nil, "(load):1: unexpected symbol near '@'", 2]
    run("local n = 0 local f, e = load(function() n = n + 1 return '\\27' end, 'c', 't') return f, e, n").should eq [nil, "attempt to load a binary chunk (mode is 't')", 1]
    run("return load('x = ')").should eq [nil, %([string "x = "]:1: unexpected symbol near <eof>)]
    run("return load('return 1', 'chunk', 'b')").should eq [nil, "attempt to load a text chunk (mode is 'b')"]
  end

  it "loads chunks with a custom environment" do
    run("local env = {y = 5} return load('return y', 'c', 't', env)()").should eq [5]
    run("local env = {y = 5} return load(string.dump(function() return y end), 'c', 'b', env)()", BINARY).should eq [5]
  end

  it "loads binary chunks in pieces" do
    run("local d, i = string.dump(function(...) return select('#', ...) end), 1 return load(function() local s = d:sub(i, i + 2) i = i + 3 return s end, 'c', 'b')(1, 2)", BINARY).should eq [2]
    run("local d = string.dump(function() end) return load(d:sub(1, 6) .. '\\1' .. d:sub(8))", BINARY).should eq [nil, "binary string: bad binary format (corrupted chunk)"]
  end

  it "reports argument errors" do
    run("return pcall(setmetatable, 1)").should eq [false, "bad argument #1 to 'setmetatable' (table expected, got number)"]
    run("return pcall(tonumber, '10', 99)").should eq [false, "bad argument #2 to 'tonumber' (base out of range)"]
    run("return pcall(ipairs)").should eq [false, "bad argument #1 to 'ipairs' (value expected)"]
  end

  it "emulates collectgarbage" do
    run("return collectgarbage('isrunning'), collectgarbage('step'), collectgarbage('count') > 0").should eq [true, true, true]
    run("return collectgarbage('generational'), collectgarbage('incremental')").should eq ["incremental", "generational"]
    run("return collectgarbage('param', 'pause', 300), collectgarbage('param', 'pause')").should eq [250, 300]
  end

  it "clears weak tables" do
    run(<<-LUA).should eq [1, 2, 1, 1]
      local k = setmetatable({}, {__mode = "k"})
      local v = setmetatable({}, {__mode = "v"})
      local kv = setmetatable({}, {__mode = "kv"})
      local keep = {}
      k[{}] = 1; k[keep] = 2
      v[1] = {}; v[2] = keep; v.s = "strings are values"
      kv[{}] = keep; kv[keep] = keep
      collectgarbage()
      local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end
      return count(k), count(v), count(kv), k[keep] // 2
      LUA
  end

  it "keeps ephemeron values alive only through their keys" do
    run(<<-LUA).should eq [true, 0]
      local e = setmetatable({}, {__mode = "k"})
      local key = {}
      e[key] = {key}        -- the value refers to its own key
      local lost = {}
      e[lost] = {lost}
      lost = nil
      collectgarbage()
      local n = 0 for k in pairs(e) do if k ~= key then n = n + 1 end end
      return e[key][1] == key, n
      LUA
  end

  it "calls __gc on unreachable objects, newest first" do
    run(<<-LUA).should eq ["b a", "b a"]
      local order = {}
      setmetatable({}, {__gc = function() order[#order + 1] = "a" end})
      setmetatable({}, {__gc = function() order[#order + 1] = "b" end})
      collectgarbage()
      local once = table.concat(order, " ")
      collectgarbage()
      return once, table.concat(order, " ")
      LUA
  end

  it "ignores a __gc field added after setmetatable" do
    run(<<-LUA).should eq [false]
      local called = false
      local mt = {}
      setmetatable({}, mt)
      mt.__gc = function() called = true end
      collectgarbage()
      return called
      LUA
  end

  it "resurrects objects for their finalizers" do
    run(<<-LUA).should eq [true, 42]
      local saved
      setmetatable({x = 42}, {__gc = function(o) saved = o end})
      collectgarbage()
      collectgarbage()
      return saved ~= nil, saved.x
      LUA
  end

  it "collects garbage automatically unless stopped" do
    run(<<-LUA).should eq [false, true]
      local done = false
      collectgarbage("stop")
      setmetatable({}, {__gc = function() done = true end})
      for i = 1, 200000 do local t = {i} end
      local stopped = done
      collectgarbage("restart")
      repeat local t = {} until done
      return stopped, done
      LUA
  end

  it "frees the stack a coroutine no longer uses" do
    run(<<-LUA).should eq [true]
      local co = coroutine.wrap(function()
        local function f(n) if n > 0 then return 1 + f(n - 1) end coroutine.yield() return 0 end
        f(100000)
      end)
      co()
      collectgarbage()
      local deep = collectgarbage("count")
      co()
      collectgarbage()
      return collectgarbage("count") < deep / 10
      LUA
  end

  it "fails collectgarbage inside a finalizer" do
    run(<<-LUA).should eq [nil, -1]
      local r1, r2
      setmetatable({}, {__gc = function() r1 = collectgarbage("count"); r2 = collectgarbage("param", "pause") end})
      collectgarbage()
      return r1, r2
      LUA
  end
end
