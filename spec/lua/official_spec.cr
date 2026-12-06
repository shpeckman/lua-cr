require "../spec_helper"

# Runs the official Lua 5.5.1 test suite (https://www.lua.org/tests/) when
# LUA_TESTS names its extracted directory; `make official` downloads it.
# Each file runs from source and as a `string.dump` round trip (stripped
# where all.lua strips it), in "portable" and "soft" mode without the
# C-API test library 'T'.
module OfficialSuite
  DIR = ENV["LUA_TESTS"]?

  # Turns a runaway loop into a failure instead of a hang.
  INSTRUCTION_LIMIT = 3_000_000_000_i64

  # Stands in for the host libraries the suite needs: `require` loads the
  # suite's own modules, and `io`/`os` provide only the few functions the
  # selected files call.
  PRELUDE = <<-'LUA'
    _port, _soft, _nomsg = true, true, true
    package = {preload = {}, path = "./?.lua", cpath = "", loaded = {
      _G = _G, string = string, table = table, math = math,
      coroutine = coroutine, debug = debug}}
    function require(name)
      local m = package.loaded[name]
      if m == nil then
        local loader = package.preload[name]
        if loader == nil and __exists(name .. ".lua") then
          loader = function() return dofile(name .. ".lua") end
        end
        if loader == nil then error("module '" .. name .. "' not found") end
        m = loader(name)
        package.loaded[name] = m == nil and true or m
        m = package.loaded[name]
      end
      return m
    end
    function dofile(name) return assert(load(__read(name), "@" .. name))() end
    io = {stdin = __stdin,
          write = function(...)
            for i = 1, select('#', ...) do __write(tostring((select(i, ...)))) end
          end}
    io.stderr = io
    io.input = function() return io.stdin end
    io.output = io.input
    rawset(getmetatable(io.stdin), "__name", "FILE*")
    os = {clock = __clock,
          time = function() return math.floor(__clock()) end,
          getenv = function() return nil end,
          setlocale = function(l)
            if l == nil or l == "" or l == "C" then return "C" end
          end}
    package.loaded.io, package.loaded.os, package.loaded.package = io, os, package
    utf8 = utf8 or {charpattern = "[\0-\x7F\xC2-\xFD][\x80-\xBF]*"}
    LUA

  # A file of the suite, whether all.lua strips it when it dumps it, and
  # the checks commented out because they test a documented difference
  # (`guides/standard_library.rst`) or a library lua-cr lacks.
  record Case, name : String, strip : Bool = false, skip : Array(String) = [] of String

  CASES = [
    Case.new("api"),
    Case.new("big"),
    Case.new("bitwise"),
    Case.new("calls"),
    Case.new("closure", skip: [
      "while x[1] do   -- repeat until GC\n  local a = A..A..A..A  -- create garbage\n  A = A+1\nend",
      %(assert(debug.upvalueid(string.gmatch("x", "x"), 1) ~= nil)),
    ]),
    Case.new("code", strip: true),
    Case.new("constructs"),
    Case.new("coroutine", skip: ["assert(C[1] == undef)"]),
    Case.new("cstack"),
    Case.new("db", skip: [
      "assert(getmetatable(debug.getregistry()._HOOKKEY).__mode == 'k')",
      %(assert(debug.getupvalue(string.gmatch("x", "x"), 1) == "")),
      "assert(t.isvararg == true and t.nparams == 0 and t.nups > 0)",
      "repeat local a = {} until name",
      %(assert(name == "__gc")),
    ]),
    Case.new("errors", skip: [
      "checkmessage([[\n  -- create light udata\n  local x = D.upvalueid(function () return debug end, 1)\n  D.setuservalue(x, {})\n]], \"light userdata\")",
      %(checkmessage("io.input(XX)", "(FILE* expected, got My Type)")),
      "checkmessage(\"(io.write or print){}\", \"io.write\")",
      "checkmessage(\"getmetatable(io.stdin).__gc()\", \"no value\")",
    ]),
    Case.new("events"),
    Case.new("goto", strip: true),
    Case.new("literals"),
    Case.new("locals"),
    Case.new("math"),
    Case.new("memerr"),
    Case.new("nextvar"),
    Case.new("pm"),
    Case.new("sort", strip: true),
    Case.new("strings"),
    Case.new("tpack"),
    Case.new("vararg"),
    Case.new("verybig", strip: true),
  ]

  # Files left out, with the reason.
  EXCLUDED = {
    "attrib" => "tests the package library",
    "files"  => "tests the io and os libraries",
    "gc"     => "tests weak tables and finalizers",
    "gengc"  => "tests weak tables and generational collection",
    "heavy"  => "allocates gigabytes; not part of all.lua",
    "main"   => "tests the standalone interpreter",
    "utf8"   => "tests the utf8 library",
  }

  @[Lua::Expose]
  class FakeFile
  end

  # Returns *source* with the lines holding each of *skip* commented out.
  def self.patch(source : String, skip : Array(String)) : String
    skip.reduce(source) do |text, check|
      found = text.index(check) || raise "check not found: #{check}"
      start = (text.rindex('\n', found) || -1) + 1
      stop = text.index('\n', found + check.size) || text.size
      text[0, start] + text[start...stop].gsub(/^/m, "-- LUACR: ") + text[stop..]
    end
  end

  # Runs *kase* from source, or as a dumped chunk when *dump* is set, and
  # raises the `Lua::Error` of a failing check.
  def self.run(dir : String, kase : Case, dump : Bool) : Nil
    lua = Lua::State.new(Lua::Library::All)
    t0 = Time.instant
    lua["__clock"] = -> { Time.instant.duration_since(t0).total_seconds }
    lua["__write"] = ->(s : String) { STDOUT << s; nil }
    lua["__read"] = ->(f : String) { File.read(File.join(dir, f)) }
    lua["__exists"] = ->(f : String) { File.exists?(File.join(dir, f)) }
    lua["__stdin"] = FakeFile.new
    lua.eval(PRELUDE, "=prelude")
    lua.instruction_limit = INSTRUCTION_LIMIT
    file = "#{kase.name}.lua"
    fn = lua.load(patch(File.read(File.join(dir, file)), kase.skip), "@#{file}")
    if dump
      dump = lua.call(lua["string", as: Lua::Table][Lua::Str.new("dump")], fn, kase.strip)
      fn = lua.load(dump.first.as(Lua::Str).to_slice, "=#{file}")
    end
    lua.call(fn)
  end
end

describe "official Lua 5.5.1 test suite" do
  if dir = OfficialSuite::DIR
    OfficialSuite::CASES.each do |kase|
      it "passes #{kase.name}.lua" do
        OfficialSuite.run(dir, kase, dump: false)
      end

      it "passes #{kase.name}.lua as a dumped chunk" do
        OfficialSuite.run(dir, kase, dump: true)
      end
    end
    OfficialSuite::EXCLUDED.each do |name, reason|
      pending "#{name}.lua: #{reason}"
    end
  else
    pending "set LUA_TESTS to the extracted lua-5.5.1-tests directory (make official)"
  end
end
