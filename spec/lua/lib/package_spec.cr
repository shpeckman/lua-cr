require "../../spec_helper"

describe "package library" do
  it "loads modules from package.preload" do
    run(<<-LUA).should eq ["m:preload:", ":preload:", true]
      package.preload.m = function(name, data) return name .. data end
      local m, data = require("m")
      return m, data, package.loaded.m == m
      LUA
  end

  it "loads a module once" do
    run(<<-LUA).should eq [1, true]
      local n = 0
      package.preload.m = function() n = n + 1 return {} end
      return n + (require("m") == require("m") and 0 or 1), package.loaded.m ~= nil
      LUA
  end

  it "stores true for a module that returns nothing" do
    run(<<-LUA).should eq [true, "kept"]
      package.preload.a = function() end
      package.preload.b = function(name) package.loaded[name] = "kept" end
      return require("a"), (require("b"))
      LUA
  end

  it "loads Lua source from the module loader" do
    lua = Lua::State.new
    lua.module_loader = ->(name : String) { name == "greet" ? "local name = ... return {hi = name}" : nil }
    plain(lua.call(lua.load("local g, data = require('greet') return g.hi, data"))).should eq ["greet", "greet"]
  end

  it "takes the module loader as a block" do
    lua = Lua::State.new
    lua.module_loader { |name| "return '#{name}!'" }
    lua.eval("return require('x')", as: String).should eq "x!"
  end

  it "reports modules it cannot find" do
    lua = Lua::State.new
    lua.module_loader { nil }
    expect_raises(Lua::RuntimeError, "module 'm' not found:\n\tno field package.preload['m']\n\tno module 'm' in the module loader") do
      lua.eval("require('m')")
    end
    lua.module_loader = nil
    expect_raises(Lua::RuntimeError, "module 'm' not found:\n\tno field package.preload['m']") { lua.eval("require('m')") }
  end

  it "reports syntax errors in a module" do
    lua = Lua::State.new
    lua.module_loader { "x =" }
    expect_raises(Lua::RuntimeError, "error loading module 'm' from the module loader:\n\tm:1: unexpected symbol near <eof>") do
      lua.eval("require('m')")
    end
  end

  it "turns exceptions of the module loader into Lua errors" do
    lua = Lua::State.new
    lua.module_loader { raise "no disk" }
    message = lua.eval("return select(2, pcall(require, 'm'))", as: String)
    message.should contain "no disk"
  end

  it "keeps searchers replaceable" do
    run(<<-LUA).should eq ["found m"]
      package.searchers = {function(name) return function() return "found " .. name end end}
      return (require("m"))
      LUA
  end
end
