require "../spec_helper"
require "file_utils"

private def memory_state(files = {} of String => String) : {Lua::State, Lua::FileSystem::Memory}
  lua = Lua::State.new
  fs = Lua::FileSystem::Memory.new(files)
  lua.file_system = fs
  {lua, fs}
end

describe "io" do
  it "writes to the stdout of the state" do
    lua = Lua::State.new
    out = IO::Memory.new
    lua.stdout = out
    lua.eval("io.write('a', 1, ' ', 2.5) io.stdout:write('!')")
    out.to_s.should eq "a1 2.5!"
  end

  it "reads the stdin of the state" do
    lua = Lua::State.new
    lua.stdin = IO::Memory.new("12 0x10 rest\nsecond line\nthird")
    plain(lua.call(lua.load("return io.read('n', 'n', 'l', 'L', 'a', 'a')"))).should eq [12, 16, " rest", "second line\n", "third", ""]
  end

  it "reads lines and counted bytes" do
    lua, _ = memory_state({"f.txt" => "ab\ncd\n\nlast"})
    plain(lua.call(lua.load(<<-LUA))).should eq ["ab", "cd", "", "last", "ab\nc", "d"]
      local r = {}
      for l in io.lines("f.txt") do r[#r + 1] = l end
      local f <close> = io.open("f.txt")
      r[#r + 1] = f:read(4)
      r[#r + 1] = f:read(1)
      return table.unpack(r)
      LUA
  end

  it "writes, seeks and reads a file" do
    lua, fs = memory_state
    plain(lua.call(lua.load(<<-LUA))).should eq [3, "lo", 5, true]
      local f = assert(io.open("out.txt", "w+"))
      f:write("hello")
      local pos = f:seek("set", 3)
      return pos, f:read("a"), f:seek("end"), f:close()
      LUA
    fs["out.txt"]?.should eq "hello".to_slice
  end

  it "reports a missing file as io.open does" do
    lua, _ = memory_state
    run_in(lua, "return io.open('nope.txt')").should eq [nil, "nope.txt: No such file or directory", 2]
  end

  it "reports a closed file" do
    lua, _ = memory_state({"a" => ""})
    run_in(lua, "local f = io.open('a') f:close() return io.type(f), tostring(f), pcall(f.read, f)").should eq ["closed file", "file (closed)", false, "attempt to use a closed file"]
  end

  it "cannot close a standard file" do
    run("return io.stdout:close()").should eq [nil, "cannot close standard file"]
  end

  it "has no files without a file system" do
    run("return io.open('x')").should eq [nil, "x: Permission denied", 13]
    run("return os.remove('x')").should eq [nil, "x: Permission denied", 13]
    run_error("dofile('x')").should eq "cannot open x: Permission denied"
  end

  it "runs dofile and loadfile from the file system" do
    lua, _ = memory_state({"m.lua" => "#!/usr/bin/lua\nreturn ..., 2", "bad.lua" => "return +"})
    run_in(lua, "return dofile('m.lua')").should eq [nil, 2]
    run_in(lua, "return loadfile('m.lua')(1)").should eq [1, 2]
    run_in(lua, "return loadfile('bad.lua')").should eq [nil, "bad.lua:1: unexpected symbol near '+'"]
  end

  it "refuses binary chunks in loadfile in the sandbox" do
    lua, fs = memory_state
    fs["c"] = lua.eval("return string.dump(function() return 1 end)").as(Lua::Str).to_slice
    run_in(lua, "return loadfile('c')").should eq [nil, "attempt to load a binary chunk (binary chunks are disabled)"]
  end

  it "counts reads toward the memory limit" do
    lua, _ = memory_state({"big" => "x" * 2_000_000})
    lua.memory_limit = 1_000_000
    expect_raises(Lua::LimitError, "memory limit exceeded") { lua.eval("return io.open('big'):read('a')") }
  end

  it "runs commands with Process" do
    lua = Lua::State.new(Lua::Library::Sandbox | Lua::Library::Process)
    out = IO::Memory.new
    lua.stdout = out
    run_in(lua, "return io.popen('echo hi'):read('a'), os.execute('exit 3')").should eq ["hi\n", nil, "exit", 3]
    lua.eval("os.execute('echo there')")
    out.to_s.should eq "there\n"
  end
end

describe "os" do
  it "renames and removes files" do
    lua, fs = memory_state({"a" => "1"})
    run_in(lua, "return os.rename('a', 'b'), io.open('b'):read('a'), os.remove('b'), os.remove('b')").should eq [true, "1", true, nil, "b: No such file or directory", 2]
    fs["a"]?.should be_nil
  end

  it "creates temporary files" do
    lua, _ = memory_state
    run_in(lua, "local n = os.tmpname() return io.open(n) ~= nil, n ~= os.tmpname()").should eq [true, true]
    run_in(lua, "local f = io.tmpfile() f:write('x') f:seek('set') return f:read('a')").should eq ["x"]
  end

  it "reads the env of the state" do
    lua = Lua::State.new
    run_in(lua, "return os.getenv('HOME')").should eq [nil]
    lua.env["HOME"] = "/home/lua"
    run_in(lua, "return os.getenv('HOME')").should eq ["/home/lua"]
  end

  it "has only the C locale" do
    run("return os.setlocale(), os.setlocale('C'), os.setlocale('pt_BR'), os.setlocale(nil, 'numeric')").should eq ["C", "C", nil, "C"]
  end

  it "ends the call with ExitError" do
    lua = Lua::State.new
    ex = expect_raises(Lua::ExitError) { lua.eval("pcall(os.exit, 3) return 1") }
    ex.code.should eq 3
    expect_raises(Lua::ExitError) { lua.eval("os.exit(false)") }.code.should eq 1
    expect_raises(Lua::ExitError) { lua.eval("os.exit()") }.code.should eq 0
    lua.eval("return 5").should eq 5
  end

  it "ends coroutines with ExitError" do
    lua = Lua::State.new
    expect_raises(Lua::ExitError) do
      lua.eval("coroutine.wrap(function() pcall(os.exit, 2) end)() return 1")
    end
  end
end

describe Lua::FileSystem::Host do
  it "confines paths to its root" do
    root = File.tempname("lua-fs")
    Dir.mkdir_p(root)
    begin
      File.write(File.join(root, "in.txt"), "in")
      lua = Lua::State.new
      lua.file_system = Lua::FileSystem::Host.new(root)
      run_in(lua, "return io.open('/in.txt'):read('a'), io.open('../../in.txt'):read('a')").should eq ["in", "in"]
      run_in(lua, "return io.open('../etc/passwd')").should eq [nil, "../etc/passwd: No such file or directory", 2]
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "refuses writes when read only" do
    root = File.tempname("lua-fs")
    Dir.mkdir_p(root)
    begin
      File.write(File.join(root, "in.txt"), "in")
      lua = Lua::State.new
      lua.file_system = Lua::FileSystem::Host.new(root, read_only: true)
      run_in(lua, "return io.open('in.txt'):read('a'), io.open('in.txt', 'w')").should eq ["in", nil, "in.txt: Read-only file system", 30]
      run_in(lua, "return os.remove('in.txt')").should eq [nil, "in.txt: Read-only file system", 30]
    ensure
      FileUtils.rm_rf(root)
    end
  end
end

private def run_in(lua : Lua::State, source : String) : Array(Plain)
  plain(lua.call(lua.load(source)))
end
