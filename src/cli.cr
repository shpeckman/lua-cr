require "./lua-cr"

# :nodoc:
# Standalone interpreter, like the reference `lua` without its REPL:
#
#   lua-cr [options] [script [args]]
#
# It opens every library, reads and writes the host's files, reads the
# process environment and finds modules through LUA_PATH.
module Lua::CLI
  VERSION      = {{ read_file("#{__DIR__}/../shard.yml").split("\n").find(&.starts_with?("version:"))[8..].strip }}
  DEFAULT_PATH = "./?.lua;./?/init.lua"

  USAGE = <<-TEXT
    usage: lua-cr [options] [script [args]]
    Available options are:
      -e stat   execute string 'stat'
      -l mod    require library 'mod' into global 'mod'
      -v        show version information
      -W        turn warnings on
      --        stop handling options
      -         stop handling options and execute stdin
    TEXT

  # Calls the loaded script with the script arguments.
  START = "local chunk = ... return chunk(table.unpack(arg, 1, #arg))"

  private enum Action
    Execute
    Require
  end

  def self.run(argv : Array(String)) : Int32
    actions = [] of {Action, String}
    script = nil
    index = 0
    version = warnings = false
    while index < argv.size
      option = argv[index]
      case option
      when "--"
        index += 1
        script = argv[index]? || "-"
        break
      when "-"
        script = "-"
        break
      when "-v"
        version = true
      when "-W"
        warnings = true
      when "-e", "-l"
        value = argv[index + 1]? || return usage("'#{option}' needs argument")
        actions << {option == "-e" ? Action::Execute : Action::Require, value}
        index += 1
      else
        return usage("unrecognized option '#{option}'") if option.starts_with?('-')
        script = option
        break
      end
      index += 1
    end

    puts "Lua 5.5.1 (lua-cr #{VERSION})" if version
    position = script ? index + 1 : 0
    if script.nil? && actions.empty?
      return 0 if version
      return usage(nil) if STDIN.tty?
      script = "-"
    end

    lua = state(argv, position)
    lua.eval("warn('@on')") if warnings
    actions.each do |action, text|
      if action.execute?
        lua.eval(text, "=(command line)")
      else
        lua[text] = lua.call(lua["require"], text).first?
      end
    end
    return 0 unless script
    # `loadfile` skips a BOM and a first `#` line; `nil` reads stdin.
    loaded = lua.call(lua["loadfile"], script == "-" ? nil : script)
    return error(loaded[1]?.to_s) unless chunk = loaded.first?
    lua.call(lua.load(START, "=lua-cr"), chunk)
    0
  rescue error : Lua::ExitError
    error.code
  rescue error : Lua::Error
    error(error.message, error.as?(Lua::RuntimeError).try(&.traceback))
  end

  # Returns a state with every library, host files and environment, and
  # the global `arg` over the command line: *script* (position in it, 0
  # for none) at 0, its arguments from 1, the interpreter and options below.
  private def self.state(argv : Array(String), script : Int32) : Lua::State
    lua = Lua::State.new(Lua::Library::All)
    lua.file_system = Lua::FileSystem::Host.new
    lua.env = ENV.to_h
    templates = (ENV["LUA_PATH_5_5"]? || ENV["LUA_PATH"]? || DEFAULT_PATH).gsub(";;", ";#{DEFAULT_PATH};").split(';', remove_empty: true)
    lua.module_loader do |name|
      file = name.gsub('.', '/')
      templates.each.map(&.gsub('?', file)).find { |path| File.file?(path) }.try { |path| File.read(path) }
    end
    arg = Lua::Table.new
    arg[-script.to_i64] = Lua::Str.new(PROGRAM_NAME)
    argv.each_with_index(1) { |value, i| arg[(i - script).to_i64] = Lua::Str.new(value) }
    lua["arg"] = arg
    lua
  end

  private def self.error(message : String?, traceback : String? = nil) : Int32
    STDOUT.flush
    STDERR.puts "lua-cr: #{message}"
    STDERR.puts traceback if traceback
    1
  end

  private def self.usage(message : String?) : Int32
    STDERR.puts "lua-cr: #{message}" if message
    STDERR.puts USAGE
    1
  end
end

exit Lua::CLI.run(ARGV)
