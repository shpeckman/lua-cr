require "../spec_helper"

describe "Lua language" do
  describe "arithmetic" do
    it "keeps integers and floats apart" do
      run("return 7 // 2, 7 / 2, 7 % 3, -7 // 2, -7 % 3, 2^10, 7.0 // 2").should eq [3, 3.5, 1, -4, 2, 1024.0, 3.0]
    end

    it "wraps integer overflow" do
      run("return 9223372036854775807 + 1").should eq [Int64::MIN]
    end

    it "does bitwise operations" do
      run("return 3 | 5, 6 & 3, 5 ~ 3, ~0, 1 << 62, 1 << 64, -1 >> 63").should eq [7, 2, 6, -1, 1_i64 << 62, 0, 1]
    end

    it "raises on integer division by zero" do
      run_error("return 1 // 0").should eq "spec:1: attempt to divide by zero"
      run_error("return 1 % 0").should eq "spec:1: attempt to perform 'n%0'"
      run("return 1 / 0, -1 // 0.0").should eq [Float64::INFINITY, -Float64::INFINITY]
    end

    it "names the operands of failed operations" do
      run_error("local t = {} return t + 1").should eq "spec:1: attempt to perform arithmetic on a table value (local 't')"
      run_error("return 1.5 | 1").should eq "spec:1: number has no integer representation"
      run_error("local q, r = 1.5, 2 return q | r").should eq "spec:1: number (local 'q') has no integer representation"
      run_error("local q = 1.5 return q >> 1").should eq "spec:1: number (local 'q') has no integer representation"
    end
  end

  describe "strings" do
    it "concatenates strings and numbers" do
      run("return 'a' .. 1 .. 2.0").should eq ["a12.0"]
    end

    it "measures length in bytes" do
      run("return #'héllo'").should eq [6]
    end

    it "compares strings bytewise" do
      run("return 'a' < 'b', 'Z' < 'a', 'abc' == 'abc', 'a' <= 'a'").should eq [true, true, true, true]
    end

    it "parses escapes" do
      run(<<-'LUA').should eq ["AAHB"]
        return "\x41\65\u{48}\z
                B"
        LUA
    end
  end

  describe "control flow" do
    it "runs numeric for loops" do
      run("local s = 0 for i = 10, 1, -3 do s = s * 10 + i end return s").should eq [10741]
      run("local n = 0 for i = 1, 2, 0.5 do n = n + 1 end return n").should eq [3]
    end

    it "stops numeric loops at the integer limits" do
      run("local n = 0 for i = 9223372036854775806, 9223372036854775807 do n = n + 1 end return n").should eq [2]
    end

    it "rejects a zero step" do
      run_error("for i = 1, 2, 0 do end").should eq "spec:1: 'for' step is zero"
    end

    it "runs while, repeat and goto" do
      run(<<-LUA).should eq [5, 10, "skipped"]
        local i = 0 while i < 5 do i = i + 1 end
        local j = 0 repeat local k = j j = j + 1 until k >= 9
        goto done
        do return "not skipped" end
        ::done::
        return i, j, "skipped"
        LUA
    end

    it "short-circuits logical operators" do
      run("return nil or false, false and nil, 1 and 2, nil or 'd', not nil").should eq [false, false, 2, "d", true]
    end
  end

  describe "functions" do
    it "supports recursion and closures" do
      run(<<-LUA).should eq [6765, 3]
        local function fib(n) if n < 2 then return n end return fib(n - 1) + fib(n - 2) end
        local function counter() local c = 0 return function() c = c + 1 return c end end
        local next_value = counter()
        next_value() next_value()
        return fib(20), next_value()
        LUA
    end

    it "gives each loop iteration its own upvalue" do
      run(<<-LUA).should eq [1, 2, 3]
        local fs = {}
        for i = 1, 3 do fs[i] = function() return i end end
        return fs[1](), fs[2](), fs[3]()
        LUA
    end

    it "handles varargs" do
      run("local function f(...) return select('#', ...), ... end return f(1, nil, 3)").should eq [3, 1, nil, 3]
      run("local function f(...) local t = {...} return #t end return f(1, 2, 3, 4)").should eq [4]
    end

    it "supports named varargs" do
      run("local function f(...t) return t.n, t[2] end return f('a', 'b')").should eq [2, "b"]
    end

    it "makes deep tail calls without growing the stack" do
      run("local function f(n) if n == 0 then return 'done' end return f(n - 1) end return f(1000000)").should eq ["done"]
    end

    it "reports stack overflow" do
      run_error("local function f() return 1 + f() end return f()").should contain "stack overflow"
    end

    it "calls methods" do
      run("local obj = {v = 4} function obj:get(x) return self.v + x end return obj:get(1)").should eq [5]
    end
  end

  describe "variables" do
    it "enforces const locals" do
      expect_raises(Lua::SyntaxError, "attempt to assign to const variable 'x'") do
        run("local x <const> = 1; x = 2")
      end
    end

    it "closes to-be-closed variables in reverse order" do
      run(<<-LUA).should eq ["ba"]
        local log = ""
        local function closer(name) return setmetatable({}, {__close = function() log = log .. name end}) end
        do
          local a <close> = closer("a")
          local b <close> = closer("b")
        end
        return log
        LUA
    end

    it "closes to-be-closed variables on error" do
      run(<<-LUA).should eq [false, true]
        local closed = false
        local ok = pcall(function()
          local x <close> = setmetatable({}, {__close = function() closed = true end})
          error("fail")
        end)
        return ok, closed
        LUA
    end

    it "declares globals explicitly" do
      expect_raises(Lua::SyntaxError, "variable 'y' not declared") do
        run("global x; x = 1; y = 2")
      end
    end
  end

  describe "metatables" do
    it "dispatches arithmetic, comparison and concatenation" do
      run(<<-LUA).should eq [42, true, true, "cat", -1]
        local mt = {
          __add = function(a, b) return 42 end,
          __lt = function(a, b) return true end,
          __le = function(a, b) return true end,
          __concat = function(a, b) return "cat" end,
          __unm = function(a) return -1 end,
        }
        local t = setmetatable({}, mt)
        return t + 1, t < t, t <= t, t .. "x", -t
        LUA
    end

    it "follows __index and __newindex" do
      run(<<-LUA).should eq ["hi!", 1, "stored"]
        local proxy = setmetatable({}, {__index = function(_, k) return k .. "!" end})
        local base = setmetatable({}, {__index = {inherited = 1}})
        local sink = {}
        local t = setmetatable({}, {__newindex = sink})
        t.x = "stored"
        return proxy.hi, base.inherited, sink.x
        LUA
    end

    it "calls __call, __len and __eq" do
      run(<<-LUA).should eq [3, 10, true]
        local mt = {__call = function(self, a, b) return a + b end, __len = function() return 10 end, __eq = function() return true end}
        local a, b = setmetatable({}, mt), setmetatable({}, mt)
        return a(1, 2), #a, a == b
        LUA
    end

    it "detects __index loops" do
      run_error(<<-LUA).should eq "spec:3: '__index' chain too long; possible loop"
        local t = {}
        setmetatable(t, {__index = t})
        return t.x
        LUA
    end
  end

  describe "error messages" do
    it "names globals, fields, upvalues and methods" do
      run_error("return undefined.x").should eq "spec:1: attempt to index a nil value (global 'undefined')"
      run_error("local t = {} return t.a.b").should eq "spec:1: attempt to index a nil value (field 'a')"
      run_error("local u; return (function() return u.x end)()").should eq "spec:1: attempt to index a nil value (upvalue 'u')"
      run_error("local t = {} t:nomethod()").should eq "spec:1: attempt to call a nil value (method 'nomethod')"
      run_error("return {} < {}").should eq "spec:1: attempt to compare two table values"
      run_error("return 1 < 'x'").should eq "spec:1: attempt to compare number with string"
    end
  end
end
