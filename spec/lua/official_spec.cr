require "../spec_helper"

# Runs the official Lua 5.5.1 test suite (https://www.lua.org/tests/) when
# LUA_TESTS names its extracted directory; `make official` downloads it.
# Each file runs from source and as a `string.dump` round trip (stripped
# where all.lua strips it), in "soft" mode without the C-API test library
# 'T', and checks what the file returns where all.lua checks it.
module OfficialSuite
  DIR = ENV["LUA_TESTS"]?

  # Turns a runaway loop into a failure instead of a hang.
  INSTRUCTION_LIMIT = 3_000_000_000_i64

  # Stands in for the host libraries the suite needs: `require` loads the
  # suite's own modules, and `io`/`os` provide only the few functions the
  # selected files call. `os.exit` records the call, so a test that reaches
  # an "unreachable" exit fails even when a `pcall` catches its error.
  PRELUDE = <<-'LUA'
    _port = false
    function Message() end
    package = {preload = {}, path = "./?.lua", cpath = "", loaded = {
      _G = _G, string = string, table = table, math = math,
      coroutine = coroutine, debug = debug}}
    function require(name)
      local loaded = package.loaded
      if loaded[name] ~= nil then return loaded[name] end
      local loader, data = package.preload[name], ":preload:"
      if loader == nil and __exists(name .. ".lua") then
        loader, data = function() return dofile(name .. ".lua") end, "./" .. name .. ".lua"
      end
      if loader == nil then error("module '" .. name .. "' not found") end
      local m = loader(name, data)
      if m ~= nil then loaded[name] = m end
      if loaded[name] == nil then loaded[name] = true end
      return loaded[name], data
    end
    function dofile(name) return assert(load(__read(name), "@" .. name))() end
    local function file(err)
      local f = {}
      function f:write(...)
        for i = 1, select('#', ...) do __write(tostring((select(i, ...))), err) end
        return self
      end
      return f
    end
    io = {stdin = __stdin, stdout = file(false), stderr = file(true)}
    local output = io.stdout
    function io.input() return io.stdin end
    function io.output(f)
      if f ~= nil then
        if f ~= io.stdout and f ~= io.stderr then
          error("io.output: only io.stdout and io.stderr are available", 2)
        end
        output = f
      end
      return output
    end
    function io.write(...) return output:write(...) end
    rawset(getmetatable(io.stdin), "__name", "FILE*")
    os = {clock = __clock,
          time = function() return math.floor(__clock()) end,
          getenv = function() return nil end,
          exit = function() __exit(); error("os.exit called", 2) end,
          setlocale = function(l)
            if l == nil or l == "" or l == "C" then return "C" end
          end}
    package.loaded.io, package.loaded.os, package.loaded.package = io, os, package
    utf8 = utf8 or {charpattern = "[\0-\x7F\xC2-\xFD][\x80-\xBF]*"}
    LUA

  # A file of the suite: whether all.lua strips it when it dumps it, the
  # checks commented out because they test a documented difference
  # (`guides/standard_library.rst`) or a library lua-cr lacks, whether it
  # runs in soft mode, and the Lua statements that run its chunk `f` and
  # check its results as all.lua does.
  record Case, name : String, strip : Bool = false, skip : Array(String) = [] of String,
    soft : Bool = true, driver : String = "f()"

  # api.lua, code.lua and memerr.lua return at once without 'T': they only
  # test that the files compile and survive a dump.
  CASES = [
    Case.new("api"),
    Case.new("big", soft: false,
      driver: "f = coroutine.wrap(f); assert(f() == 'b'); assert(f() == 'a')"),
    Case.new("bitwise"),
    Case.new("calls", driver: "assert(f() == deep and deep)"),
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
    Case.new("events", driver: "assert(f() == 12)"),
    Case.new("goto", strip: true),
    Case.new("literals"),
    Case.new("locals", driver: "assert(f() == 5)"),
    Case.new("math"),
    Case.new("memerr"),
    Case.new("nextvar"),
    Case.new("pm"),
    Case.new("sort", strip: true),
    Case.new("strings"),
    Case.new("tpack"),
    Case.new("vararg"),
    Case.new("verybig", strip: true, driver: "assert(f() == 10)"),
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

  # Returns the path of *name* inside *root*; raises if it leads outside.
  private def self.resolve(root : String, name : String) : String
    path = File.expand_path(name, root)
    raise ArgumentError.new("#{name} is outside #{root}") unless path.starts_with?(File.join(root, ""))
    path
  end

  # Runs *kase* from source, or as a dumped chunk when *dump* is set, and
  # raises the `Lua::Error` of a failing check.
  def self.run(dir : String, kase : Case, dump : Bool) : Nil
    root = File.expand_path(dir)
    exited = false
    lua = Lua::State.new(Lua::Library::All)
    t0 = Time.instant
    lua["__clock"] = -> { Time.instant.duration_since(t0).total_seconds }
    lua["__write"] = ->(s : String, err : Bool) { (err ? STDERR : STDOUT) << s; nil }
    lua["__read"] = ->(f : String) { File.read(resolve(root, f)) }
    lua["__exists"] = ->(f : String) { File.exists?(resolve(root, f)) }
    lua["__exit"] = -> { exited = true; nil }
    lua["__stdin"] = FakeFile.new
    lua["_soft"] = kase.soft
    lua.eval(PRELUDE, "=prelude")
    lua.instruction_limit = INSTRUCTION_LIMIT
    file = "#{kase.name}.lua"
    fn = lua.load(patch(File.read(resolve(root, file)), kase.skip), "@#{file}")
    if dump
      dump = lua.call(lua["string", as: Lua::Table][Lua::Str.new("dump")], fn, kase.strip)
      fn = lua.load(dump.first.as(Lua::Str).to_slice, "=#{file}")
    end
    lua.call(lua.load("local f = ...; #{kase.driver}", "=#{file} results"), fn)
    raise "#{file} called os.exit" if exited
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
