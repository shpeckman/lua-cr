require "../../spec_helper"

describe "coroutine library" do
  it "resumes and yields values in both directions" do
    run(<<-LUA).should eq [true, 1, 2, true, "a", true, "done", "dead"]
      local co = coroutine.create(function(a, b)
        local x = coroutine.yield(a, b)
        local y = coroutine.yield(x)
        return y
      end)
      local _, p, q = coroutine.resume(co, 1, 2)
      local ok1, r1 = coroutine.resume(co, "a")
      local ok2, r2 = coroutine.resume(co, "done")
      return ok1, p, q, ok1, r1, ok2, r2, coroutine.status(co)
      LUA
  end

  it "reports the status of coroutines" do
    run(<<-LUA).should eq ["suspended", "running", "normal", "suspended", "dead"]
      local outer
      local statuses = {}
      local inner = coroutine.create(function()
        statuses[#statuses + 1] = coroutine.status(outer)
      end)
      outer = coroutine.create(function()
        statuses[#statuses + 1] = coroutine.status(outer)
        coroutine.resume(inner)
        coroutine.yield()
      end)
      local s0 = coroutine.status(outer)
      coroutine.resume(outer)
      local s1 = coroutine.status(outer)
      coroutine.resume(outer)
      return s0, statuses[1], statuses[2], s1, coroutine.status(outer)
      LUA
  end

  it "returns errors from resume" do
    run(<<-LUA).should eq [false, "spec:1: boom", "dead", false, "cannot resume dead coroutine"]
      local co = coroutine.create(function() error("boom") end)
      local ok, e = coroutine.resume(co)
      return ok, e, coroutine.status(co), coroutine.resume(co)
      LUA
  end

  it "wraps coroutines as functions" do
    run(<<-LUA).should eq [1, 2, 3]
      local gen = coroutine.wrap(function()
        for i = 1, 3 do coroutine.yield(i) end
      end)
      return gen(), gen(), gen(), gen()
      LUA
  end

  it "propagates errors of wrapped coroutines" do
    run_error(<<-LUA).should eq "spec:2: spec:1: inner"
      local f = coroutine.wrap(function() error("inner") end)
      f()
      LUA
    run_error(<<-LUA).should eq "spec:3: cannot resume dead coroutine"
      local f = coroutine.wrap(function() end)
      f()
      f()
      LUA
  end

  it "tells whether the running code can yield" do
    run(<<-LUA).should eq [false, true, true, false]
      local main, ismain = coroutine.running()
      local co = coroutine.wrap(function()
        local _, inner_main = coroutine.running()
        return coroutine.isyieldable(), not inner_main
      end)
      local y, notmain = co()
      return coroutine.isyieldable(), y, notmain, not ismain
      LUA
  end

  it "yields across pcall and metamethods" do
    run(<<-LUA).should eq ["in pcall", "in index", true, "x"]
      local t = setmetatable({}, {__index = function(_, k)
        coroutine.yield("in index")
        return k
      end})
      local co = coroutine.wrap(function()
        local ok = pcall(coroutine.yield, "in pcall")
        return ok, t.x
      end)
      return co(), co(), co()
      LUA
  end

  it "rejects yields outside coroutines" do
    run_error("coroutine.yield(1)").should eq "attempt to yield from outside a coroutine"
  end

  it "closes suspended coroutines and their to-be-closed variables" do
    run(<<-LUA).should eq [true, "closed", "dead"]
      local log
      local co = coroutine.create(function()
        local x <close> = setmetatable({}, {__close = function() log = "closed" end})
        coroutine.yield()
      end)
      coroutine.resume(co)
      return coroutine.close(co), log, coroutine.status(co)
      LUA
  end

  it "returns the error of a failed coroutine from close" do
    run(<<-LUA).should eq [false, "spec:1: oops"]
      local co = coroutine.create(function() error("oops") end)
      coroutine.resume(co)
      return coroutine.close(co)
      LUA
  end

  it "lets a coroutine close itself" do
    run(<<-LUA).should eq [true, "dead"]
      local co
      co = coroutine.create(function()
        local x <close> = setmetatable({}, {__close = function() coroutine.close(co) end})
        coroutine.yield()
      end)
      coroutine.resume(co)
      return coroutine.close(co), coroutine.status(co)
      LUA
  end

  it "refuses to close the main thread or a normal coroutine" do
    run_error("coroutine.close(coroutine.running())").should eq "spec:1: cannot close main thread"
    run(<<-LUA).should eq [false, "cannot close a normal coroutine"]
      local co
      co = coroutine.create(function()
        return coroutine.wrap(function() return pcall(coroutine.close, co) end)()
      end)
      return select(2, coroutine.resume(co))
      LUA
  end
end
