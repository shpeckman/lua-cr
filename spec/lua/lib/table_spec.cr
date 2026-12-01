require "../../spec_helper"

# Runs *source* with the userdata values *u*, *u2* and *u3* as globals; *u*
# has the metatable *mt*, *u3* the metatable *mt3* and *u2* none.
private def run_with_userdata(source : String) : Array(Plain)
  lua = Lua::State.new
  mt = Lua::Table.new
  mt3 = Lua::Table.new
  lua["mt"] = mt
  lua["mt3"] = mt3
  lua["u"] = Lua::Userdata.new(nil, mt)
  lua["u2"] = Lua::Userdata.new
  lua["u3"] = Lua::Userdata.new(nil, mt3)
  plain(lua.call(lua.load(source, "=spec")))
end

describe "table library" do
  it "registers its functions" do
    run(<<-LUA).should eq ["concat create insert move pack remove sort unpack", true]
      local names = {}
      for k, v in pairs(table) do
        assert(type(v) == "function")
        names[#names + 1] = k
      end
      table.sort(names)
      return table.concat(names, " "), rawequal(_G.table, table)
      LUA
  end

  describe "concat" do
    it "joins strings and numbers" do
      run("return table.concat({}), table.concat({1, 2, 3}), table.concat({'a', 'b', 'c'}, ', ')").should eq ["", "123", "a, b, c"]
      run("return table.concat({1.5, 2, -0.0, 1e100, 2^63}, ' ')").should eq ["1.5 2 -0.0 1e+100 9.2233720368547758e+18"]
      run("return table.concat({'x', 'y'}, 12), table.concat({'a', 'b'}, 3.0)").should eq ["x12y", "a3.0b"]
      run("return table.concat({'a\\0b', 'c'}, '\\0')").should eq ["a\0b\0c"]
    end

    it "joins a range" do
      run("local t = {'a', 'b', 'c'} return table.concat(t, '-', 2), table.concat(t, '-', 2, 3), table.concat(t, '-', 3, 2), table.concat(t, '', 2.0, 2.0)").should eq ["b-c", "b-c", "", "b"]
      run("return table.concat({[math.maxinteger] = 'z'}, '', math.maxinteger, math.maxinteger)".gsub("math.maxinteger", "0x7fffffffffffffff")).should eq ["z"]
      run("return table.concat({[0x8000000000000000] = 'y'}, '', 0x8000000000000000, 0x8000000000000000)").should eq ["y"]
    end

    it "rejects invalid values" do
      run("return pcall(table.concat, {1, {}, 3})").should eq [false, "invalid value (table) at index 2 in table for 'concat'"]
      run("return pcall(table.concat, {1, 2}, ',', 1, 4)").should eq [false, "invalid value (nil) at index 3 in table for 'concat'"]
      run("return pcall(table.concat, {1, true})").should eq [false, "invalid value (boolean) at index 2 in table for 'concat'"]
      run("return pcall(table.concat, {}, {})").should eq [false, "bad argument #2 to 'table.concat' (string expected, got table)"]
      run("return pcall(table.concat, {}, '', 1.5)").should eq [false, "bad argument #3 to 'table.concat' (number has no integer representation)"]
      run("return pcall(table.concat, 1)").should eq [false, "bad argument #1 to 'table.concat' (table expected, got number)"]
      run("return pcall(table.concat)").should eq [false, "bad argument #1 to 'table.concat' (table expected, got no value)"]
      run_error("table.concat({{}})").should eq "spec:1: invalid value (table) at index 1 in table for 'concat'"
    end
  end

  describe "insert and remove" do
    it "insert at the end and at positions" do
      run(<<-LUA).should eq ["0,0.5,1,2,3,end"]
        local t = {}
        table.insert(t, 1)
        table.insert(t, 2)
        table.insert(t, 1, 0)
        table.insert(t, 4, 3)
        table.insert(t, 2.0, 0.5)
        table.insert(t, #t + 1, "end")
        table.insert(t, nil)
        return table.concat(t, ",")
        LUA
    end

    it "rejects bad insert positions and argument counts" do
      run("return pcall(table.insert, {1}, 0, 1)").should eq [false, "bad argument #2 to 'table.insert' (position out of bounds)"]
      run("return pcall(table.insert, {1}, 3, 1)").should eq [false, "bad argument #2 to 'table.insert' (position out of bounds)"]
      run("return pcall(table.insert, {1}, 0x8000000000000000, 1)").should eq [false, "bad argument #2 to 'table.insert' (position out of bounds)"]
      run("return pcall(table.insert, {1}, 1.5, 1)").should eq [false, "bad argument #2 to 'table.insert' (number has no integer representation)"]
      run("return pcall(table.insert, {}, 1, 2, 3)").should eq [false, "wrong number of arguments to 'insert'"]
      run("return pcall(table.insert, {})").should eq [false, "wrong number of arguments to 'insert'"]
      run("return pcall(table.insert, nil, 1)").should eq [false, "bad argument #1 to 'table.insert' (table expected, got nil)"]
      run_error("table.insert({}, 1, 2, 3)").should eq "spec:1: wrong number of arguments to 'insert'"
    end

    it "removes elements" do
      run(<<-LUA).should eq [5, 1, 3, nil, "2,4"]
        local t = {1, 2, 3, 4, 5}
        local a = table.remove(t)
        local b = table.remove(t, 1)
        local c = table.remove(t, 2)
        local d = table.remove(t, #t + 1)
        return a, b, c, d, table.concat(t, ",")
        LUA
      run("local t = {[0] = 'zero'} return table.remove(t, 0), t[0]").should eq ["zero", nil]
      run("local t = {} return table.remove(t), table.remove(t, 0), table.remove(t, 1), #t").should eq [nil, nil, nil, 0]
      run("return pcall(table.remove, {1, 2}, 4)").should eq [false, "bad argument #2 to 'table.remove' (position out of bounds)"]
      run("return pcall(table.remove, {1, 2}, 0)").should eq [false, "bad argument #2 to 'table.remove' (position out of bounds)"]
      run("return pcall(table.remove, {}, -1)").should eq [false, "bad argument #2 to 'table.remove' (position out of bounds)"]
    end

    it "behaves like the reference on the nextvar tests" do
      run(<<-LUA).should eq [true]
        local function test (a)
          assert(not pcall(table.insert, a, 2, 20));
          table.insert(a, 10); table.insert(a, 2, 20);
          table.insert(a, 1, -1); table.insert(a, 40);
          table.insert(a, #a+1, 50)
          table.insert(a, 2, -2)
          assert(a[2] ~= nil)
          assert(not pcall(table.insert, a, 0, 20));
          assert(not pcall(table.insert, a, #a + 2, 20));
          assert(table.remove(a,1) == -1)
          assert(table.remove(a,1) == -2)
          assert(table.remove(a,1) == 10)
          assert(table.remove(a,1) == 20)
          assert(table.remove(a,1) == 40)
          assert(table.remove(a,1) == 50)
          assert(table.remove(a,1) == nil)
          assert(table.remove(a) == nil)
          assert(table.remove(a, #a) == nil)
        end
        local a = {n=0, [-7] = "ban"}
        test(a)
        assert(a.n == 0 and a[-7] == "ban")
        a = {[-1] = "ban"}
        test(a)
        assert(#a == 0 and table.remove(a) == nil and a[-1] == "ban")
        a = {[0] = "ban"}
        assert(#a == 0 and table.remove(a) == "ban" and a[0] == nil)
        table.insert(a, 1, 10); table.insert(a, 1, 20); table.insert(a, 1, -1)
        assert(table.remove(a) == 10)
        assert(table.remove(a) == 20)
        assert(table.remove(a) == -1)
        assert(table.remove(a) == nil)
        a = {10,20,30,40}
        assert(table.remove(a, #a + 1) == nil)
        assert(not pcall(table.remove, a, 0))
        assert(table.remove(a, #a) == 40)
        assert(table.remove(a, 2) == 20)
        return a[#a] == 30 and #a == 2
        LUA
    end

    it "wraps the end position around" do
      run(<<-LUA).should eq [0x8000000000000000_u64.to_i64!, 20]
        local t = setmetatable({}, {__len = function () return 0x7fffffffffffffff end})
        table.insert(t, 20)
        return next(t)
        LUA
      run(<<-LUA).should eq ["set 0 v", "g-1", "get -1 set -1 nil", "g0", "get 0 set 0 nil", "g1"]
        local log = {}
        local t = setmetatable({}, {__len = function() return -1 end,
          __index = function(_, k) log[#log + 1] = "get " .. k return "g" .. k end,
          __newindex = function(_, k, v) log[#log + 1] = "set " .. k .. " " .. tostring(v) end})
        table.insert(t, "v")
        local a = table.concat(log, " ")
        log = {}
        local r1 = table.remove(t)
        local b = table.concat(log, " ")
        log = {}
        local r2 = table.remove(t, 0)
        local c = table.concat(log, " ")
        return a, r1, b, r2, c, table.remove(t, 1)
        LUA
      run(<<-LUA).should eq [false, "bad argument #2 to 'table.insert' (position out of bounds)", false]
        local t = setmetatable({}, {__len = function() return -1 end})
        local ok, msg = pcall(table.insert, t, 0, "x")
        return ok, msg, (pcall(table.insert, t, 1, "x"))
        LUA
    end
  end

  describe "pack and unpack" do
    it "packs values with a count" do
      run("local p = table.pack() return p.n, #p").should eq [0, 0]
      run("local p = table.pack(1, nil, 3, nil) return p.n, p[1], p[2], p[3], p[4]").should eq [4, 1, nil, 3, nil]
      run("local p = table.pack(table) return p[1] == table, p.n").should eq [true, 1]
    end

    it "unpacks ranges" do
      run("return table.unpack({1, 2, 3})").should eq [1, 2, 3]
      run("return table.unpack({1, 2, 3}, 2)").should eq [2, 3]
      run("return table.unpack({1, 2, 3}, 2, 5)").should eq [2, 3, nil, nil]
      run("return table.unpack({1, 2, 3}, -1, 1)").should eq [nil, nil, 1]
      run("return select('#', table.unpack({1, 2, 3}, 3, 2))").should eq [0]
      run("return select('#', table.unpack({}, 1, 5000))").should eq [5000]
      run("local t = {[0x7ffffffffffffffe] = 12, [0x7fffffffffffffff] = 23} return table.unpack(t, 0x7ffffffffffffffe, 0x7fffffffffffffff)").should eq [12, 23]
      run("local t = {[0x8000000000000000] = 1.5, [0x8000000000000001] = 2.5} return table.unpack(t, 0x8000000000000000, 0x8000000000000001)").should eq [1.5, 2.5]
      run("return select('#', table.unpack({}, 0x7fffffffffffffff, 0x8000000000000000))").should eq [0]
    end

    it "limits the number of results" do
      {"1, 0x7fffffff", "0, 0x7fffffff", "1, 0x7fffffffffffffff", "0x8000000000000000, 0x7fffffffffffffff", "1, 1e7"}.each do |range|
        run("return pcall(table.unpack, {}, #{range})").should eq [false, "too many results to unpack"]
      end
      run("return pcall(table.unpack, {}, 1.5)").should eq [false, "bad argument #2 to 'table.unpack' (number has no integer representation)"]
    end
  end

  describe "move" do
    it "moves elements within and between tables" do
      run("return table.concat(table.move({1, 2, 3, 4, 5}, 1, 3, 3), ',')").should eq ["1,2,1,2,3"]
      run("return table.concat(table.move({1, 2, 3, 4, 5}, 2, 5, 1), ',')").should eq ["2,3,4,5,5"]
      run("local a = {10, 20, 30, 40} table.move(a, 1, 4, 2, a) return table.concat(a, ',')").should eq ["10,10,20,30,40"]
      run("local a, b = {1, 2, 3}, {} return table.move(a, 1, 3, 2, b) == b, b[1], b[2], b[4]").should eq [true, nil, 1, 3]
      run("local a = {1} return table.move(a, 1, 0, 3) == a, table.move(a, 1, 1, 1, nil) == a").should eq [true, true]
      run("local x = table.move({[0x7fffffffffffffff] = 100}, 0x7fffffffffffffff, 0x7fffffffffffffff, 0x8000000000000000) return x[0x8000000000000000]").should eq [100]
    end

    it "checks its ranges" do
      run("return pcall(table.move, {}, 1, 0x7fffffffffffffff, 2)").should eq [false, "bad argument #4 to 'table.move' (destination wrap around)"]
      run("return pcall(table.move, {}, -1, 0x7fffffffffffffff, 2)").should eq [false, "bad argument #3 to 'table.move' (too many elements to move)"]
      run("return pcall(table.move, {}, 0x8000000000000000, -1, 1)").should eq [false, "bad argument #3 to 'table.move' (too many elements to move)"]
      run("return pcall(table.move, {}, 1, 2, 0x7fffffffffffffff)").should eq [false, "bad argument #4 to 'table.move' (destination wrap around)"]
      run("return pcall(table.move, {}, 1, 2)").should eq [false, "bad argument #4 to 'table.move' (number expected, got no value)"]
      run("return pcall(table.move, 1, 2, 3, 4)").should eq [false, "bad argument #1 to 'table.move' (table expected, got number)"]
      run("return pcall(table.move, {}, 1, 2, 3, true)").should eq [false, "bad argument #5 to 'table.move' (table expected, got boolean)"]
    end

    it "checks initial accesses of very long moves" do
      run(<<-LUA).should eq [true]
        local maxI, minI = 0x7fffffffffffffff, 0x8000000000000000
        local function checkmove (f, e, t, x, y)
          local pos1, pos2
          local a = setmetatable({}, {
                      __index = function (_,k) pos1 = k end,
                      __newindex = function (_,k) pos2 = k; error() end, })
          local st, msg = pcall(table.move, a, f, e, t)
          assert(not st and pos1 == x and pos2 == y)
        end
        checkmove(1, maxI, 0, 1, 0)
        checkmove(0, maxI - 1, 1, maxI - 1, maxI)
        checkmove(minI, -2, -5, -2, maxI - 6)
        checkmove(minI + 1, -1, -2, -1, maxI - 3)
        checkmove(minI, -2, 0, minI, 0)
        checkmove(minI + 1, -1, 1, minI + 1, 1)
        return true
        LUA
    end

    it "compares the tables with __eq" do
      run(<<-LUA).should eq [1, nil, 1, 2, 3]
        local n = 0
        local mt = {__eq = function() n = n + 1 return true end}
        local a = setmetatable({1, 2, 3}, mt)
        local b = setmetatable({}, mt)
        table.move(a, 1, 3, 2, b)
        return n, b[1], b[2], b[3], b[4]
        LUA
    end
  end

  describe "create" do
    it "creates preallocated tables" do
      run("local t = table.create(10) return #t, next(t)").should eq [0, nil]
      run("local t = table.create(3, 3) t[1], t[2], t[3], t.x = 1, 2, 3, 4 return #t, t.x").should eq [3, 4]
      run("local t = table.create(2.0) return type(t)").should eq ["table"]
    end

    it "checks sizes" do
      run("return pcall(table.create, -1)").should eq [false, "bad argument #1 to 'table.create' (out of range)"]
      run("return pcall(table.create, 1, -1)").should eq [false, "bad argument #2 to 'table.create' (out of range)"]
      run("return pcall(table.create, 0x80000000)").should eq [false, "bad argument #1 to 'table.create' (out of range)"]
      run("return pcall(table.create, 0, 0x80000000)").should eq [false, "bad argument #2 to 'table.create' (out of range)"]
      run("return pcall(table.create, 0, 0x7fffffff)").should eq [false, "table overflow"]
      run("return pcall(table.create)").should eq [false, "bad argument #1 to 'table.create' (number expected, got no value)"]
    end
  end

  describe "sort" do
    it "sorts with the default order" do
      run("local t = {5, 2, 8, 1, 9, 3} table.sort(t) return table.concat(t, ',')").should eq ["1,2,3,5,8,9"]
      run(<<-LUA).should eq ["-inf -1e+300 -2 -0.0 0 1.5 2.0 2 3 9007199254740992.0 1e+300 inf"]
        local m = {3, 1.5, -2, 2^53, -0.0, 0, 1e300, -1e300, 2, 2.0, 1/0, -1/0}
        table.sort(m)
        return table.concat(m, " ")
        LUA
      run("local w = {'pear', 'apple', 'fig', '', 'Apple', 'z'} table.sort(w) return table.concat(w, ' ')").should eq [" Apple apple fig pear z"]
    end

    it "sorts with an order function and __lt" do
      run("local t = {5, 2, 8, 1} table.sort(t, function(a, b) return a > b end) return table.concat(t, ',')").should eq ["8,5,2,1"]
      run("local t = {5, 3, 9, 1} table.sort(t, function(a, b) if a < b then return 0 end end) return table.concat(t, ',')").should eq ["1,3,5,9"]
      run(<<-LUA).should eq ["1,3,4,7,9"]
        local mt = {__lt = function(a, b) return a.v < b.v end}
        local t = {}
        for i, v in ipairs({7, 3, 9, 1, 4}) do t[i] = setmetatable({v = v}, mt) end
        table.sort(t)
        local r = {}
        for i = 1, #t do r[i] = t[i].v end
        return table.concat(r, ",")
        LUA
    end

    it "sorts large arrays and all permutations" do
      run(<<-LUA).should eq [true]
        local function check (a, f)
          f = f or function (x,y) return x<y end;
          for n = #a, 2, -1 do assert(not f(a[n], a[n-1])) end
        end
        local function perm (s, n)
          n = n or #s
          if n == 1 then
            local t = {table.unpack(s)}
            table.sort(t)
            check(t)
          else
            for i = 1, n do
              s[i], s[n] = s[n], s[i]
              perm(s, n - 1)
              s[i], s[n] = s[n], s[i]
            end
          end
        end
        perm{}
        perm{1,2,3,4,5,6}
        perm{2,2,3,3,5,6}
        local seed = 3
        local a, b, c = {}, {}, {}
        for i = 1, 20000 do
          seed = (seed * 16807) % 2147483647
          a[i], b[i], c[i] = seed, seed % 10, -i
        end
        table.sort(a); check(a)
        table.sort(b); check(b)
        table.sort(c); check(c)
        table.sort(a, function (x, y) return x > y end); check(a, function (x, y) return x > y end)
        local e = {}
        for i = 1, 2000 do e[i] = false end
        table.sort(e, function () return nil end)
        for i = 1, 2000 do assert(e[i] == false) end
        return true
        LUA
    end

    it "detects invalid order functions" do
      {"{1, 2, 3, 4}", "{1, 2, 3, 4, 5}", "{1, 2, 3, 4, 5, 6}"}.each do |t|
        run("return pcall(table.sort, #{t}, function(a, b) assert(a and b) return true end)").should eq [false, "invalid order function for sorting"]
      end
    end

    it "reports errors" do
      run("return pcall(table.sort, {1, 'x', 3})").should eq [false, "attempt to compare string with number"]
      run("return pcall(table.sort, {{}, {}})").should eq [false, "attempt to compare two table values"]
      run("return pcall(table.sort, {1, 2, 3}, 5)").should eq [false, "bad argument #2 to 'table.sort' (function expected, got number)"]
      run("return pcall(table.sort, {1}, 5)").should eq [true]
      run("return pcall(table.sort, 5)").should eq [false, "bad argument #1 to 'table.sort' (table expected, got number)"]
      run("return pcall(table.sort, {3, 2, 1}, function() error('cmp fail') end)").should eq [false, "spec:1: cmp fail"]
      run("return pcall(table.sort, setmetatable({}, {__len = function() return 0x7fffffffffffffff end}))").should eq [false, "bad argument #1 to 'table.sort' (array too big)"]
      run("local t = setmetatable({}, {__len = function() return -1 end}) table.sort(t, error) return true").should eq [true]
    end
  end

  describe "metamethods" do
    it "uses __index, __newindex and __len" do
      run(<<-LUA).should eq ["get 3 set 4 30 get 2 set 3 20 get 1 set 2 10 set 1 5", "get 4 set 4 nil", "5,10,20", "len get 1 get 2 get 3"]
        local d = {10, 20, 30}
        local log = {}
        local p = setmetatable({}, {
          __index = function(_, k) log[#log + 1] = "get " .. k return d[k] end,
          __newindex = function(_, k, v) log[#log + 1] = "set " .. k .. " " .. tostring(v) d[k] = v end,
          __len = function() return #d end,
        })
        table.insert(p, 1, 5)
        local a = table.concat(log, " ")
        log = {}
        table.remove(p)
        local b = table.concat(log, " ")
        log = {}
        local s = table.concat(p, ",")
        log = {"len"}
        table.unpack(p)
        return a, b, s, table.concat(log, " ")
        LUA
    end

    it "sorts through a proxy" do
      run(<<-LUA).should eq ["1,2,3,4,5,6,7,8,9,10"]
        local t = {}
        local proxy = setmetatable({}, {
          __len = function () return #t end,
          __index = t,
          __newindex = t,
        })
        for i = 10, 1, -1 do table.insert(proxy, 1, i) end
        table.sort(proxy, function(a, b) return a > b end)
        table.sort(proxy)
        return table.concat(proxy, ",")
        LUA
    end

    it "requires integral lengths" do
      run("return pcall(table.insert, setmetatable({}, {__len = function() return 'abc' end}), 1)").should eq [false, "object length is not an integer"]
      run("return pcall(table.concat, setmetatable({}, {__len = function() return 2.5 end}))").should eq [false, "object length is not an integer"]
      run("local t = setmetatable({'a', 'b'}, {__len = function() return 2.0 end}) return table.concat(t)").should eq ["ab"]
      run("local t = setmetatable({'a', 'b', 'c'}, {__len = function() return '2' end}) return table.concat(t)").should eq ["ab"]
    end

    it "propagates errors from metamethods" do
      run("return pcall(table.unpack, setmetatable({}, {__len = function() error('len err') end}))").should eq [false, "spec:1: len err"]
      run("local e = {} return select(2, pcall(table.insert, setmetatable({}, {__newindex = function() error(e) end}), 1)) == e").should eq [true]
    end
  end

  describe "non-table values" do
    it "requires the metamethods for each operation" do
      run_with_userdata(<<-LUA).should eq [
        local tab = {10, 20, 30}
        local function err (f, ...) return select(2, pcall(f, ...)) end
        local r = {}
        r[#r + 1] = err(table.insert, u2, 40)
        r[#r + 1] = err(table.remove, u)
        mt.__index = tab
        r[#r + 1] = err(table.insert, u, 40)
        r[#r + 1] = err(table.concat, u)
        mt.__newindex = tab
        r[#r + 1] = err(table.remove, u)
        mt.__len = function () return #tab end
        table.insert(u, 40)
        assert(#u == 4 and #tab == 4 and u[4] == 40 and tab[4] == 40)
        assert(table.remove(u) == 40)
        table.insert(u, 1, 50)
        assert(#u == 4 and #tab == 4 and u[4] == 30 and tab[1] == 50)
        r[#r + 1] = table.concat(u, ",")
        table.sort(u)
        r[#r + 1] = table.concat({table.unpack(u)}, ",")
        mt.__newindex = nil
        mt.__len = nil
        local tab2 = {}
        mt3.__newindex = function (_, k, v) tab2[k] = v end
        table.move(u, 1, 4, 1, u3)
        assert(#tab2 == 4 and tab2[1] == tab[1] and tab2[4] == tab[4])
        r[#r + 1] = err(table.move, u3, 1, 4, 1, u)
        mt3.__name = "MyType"
        r[#r + 1] = err(table.unpack, u3)
        return table.unpack(r)
        LUA
        "bad argument #1 to 'table.insert' (table expected, got userdata)",
        "bad argument #1 to 'table.remove' (table expected, got userdata)",
        "bad argument #1 to 'table.insert' (table expected, got userdata)",
        "bad argument #1 to 'table.concat' (table expected, got userdata)",
        "bad argument #1 to 'table.remove' (table expected, got userdata)",
        "50,10,20,30",
        "10,20,30,50",
        "bad argument #1 to 'table.move' (table expected, got userdata)",
        "bad argument #1 to 'table.unpack' (table expected, got MyType)",
      ]
    end
  end
end
