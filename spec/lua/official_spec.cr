require "../spec_helper"

# Runs the official Lua 5.5.1 test suite (https://www.lua.org/tests/) when
# LUA_TESTS names its extracted directory; `make official` downloads it.
# Each file runs from source and as a `string.dump` round trip (stripped
# where all.lua strips it), in "soft" mode without the C-API test library
# 'T', and checks what the file returns where all.lua checks it.
module OfficialSuite
  DIR = ENV["LUA_TESTS"]?

  # Turns a runaway loop into a failure instead of a hang. LUA_TESTS_LIMIT
  # overrides it; 0 runs without a limit, which an execution engine needs
  # (`Lua::Engine`).
  INSTRUCTION_LIMIT = ENV["LUA_TESTS_LIMIT"]?.try(&.to_i64) || 3_000_000_000_i64

  # Globals the suite expects from its driver.
  PRELUDE = <<-LUA
    _port = false
    function Message() end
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
      %(assert(debug.upvalueid(string.gmatch("x", "x"), 1) ~= nil)),
    ]),
    Case.new("code", strip: true),
    Case.new("constructs"),
    Case.new("coroutine"),
    Case.new("cstack"),
    Case.new("db", skip: [
      "assert(getmetatable(debug.getregistry()._HOOKKEY).__mode == 'k')",
      %(assert(debug.getupvalue(string.gmatch("x", "x"), 1) == "")),
      "assert(t.isvararg == true and t.nparams == 0 and t.nups > 0)",
    ]),
    Case.new("errors", skip: [
      "checkmessage([[\n  -- create light udata\n  local x = D.upvalueid(function () return debug end, 1)\n  D.setuservalue(x, {})\n]], \"light userdata\")",
    ]),
    Case.new("events", driver: "assert(f() == 12)"),
    # The standalone interpreter is not part of the shard.
    Case.new("files", skip: [
      "while arg[i] do i = i - 1 end",
      "progname = '\"' .. arg[i + 1] .. '\"'",
      %({progname .. ' -e " "', "ok"},),
      %({progname .. ' -e "os.exit(0, true)"', "ok"},),
      %({progname .. ' -e "os.exit(20, true)"', "exit", 20},),
      # Depends on the shell: bash runs the inner command in its place.
      %({"sh -c 'kill -s HUP $$'", "exit"},),
    ]),
    Case.new("gc"),
    Case.new("gengc"),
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
    Case.new("utf8"),
    Case.new("vararg"),
    Case.new("verybig", strip: true, driver: "assert(f() == 10)"),
  ]

  # Files left out, with the reason.
  EXCLUDED = {
    "attrib" => "tests package.path and C modules",
    "heavy"  => "allocates gigabytes; not part of all.lua",
    "main"   => "tests the standalone interpreter",
  }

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
    lua = Lua::State.new(Lua::Library::All)
    lua.file_system = Lua::FileSystem::Host.new
    lua.env = ENV.to_h
    # An empty pipe, which cannot seek, as standard input usually is.
    stdin, input = IO.pipe
    input.close
    lua.stdin = stdin
    lua.module_loader do |name|
      path = resolve(root, "#{name}.lua")
      File.read(path) if File.exists?(path)
    end
    lua["_soft"] = kase.soft
    lua.eval(PRELUDE, "=prelude")
    lua.instruction_limit = INSTRUCTION_LIMIT if INSTRUCTION_LIMIT > 0
    file = "#{kase.name}.lua"
    fn = lua.load(patch(File.read(resolve(root, file)), kase.skip), "@#{file}")
    if dump
      dump = lua.call(lua["string", as: Lua::Table][Lua::Str.new("dump")], fn, kase.strip)
      fn = lua.load(dump.first.as(Lua::Str).to_slice, "=#{file}")
    end
    lua.call(lua.load("local f = ...; #{kase.driver}", "=#{file} results"), fn)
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
