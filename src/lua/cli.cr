require "../lua-cr"

# :nodoc:
# Standalone interpreter, like the reference `lua` without its REPL:
#
#   lua-cr [options] [script [args]]
#
# It opens every library, reads and writes the host's files, reads the
# process environment and finds modules through LUA_PATH. Like `lua.c`, it
# runs every chunk under a message handler that adds a traceback, and stops
# at the first error.
module Lua::CLI
  VERSION      = {{ read_file("#{__DIR__}/../../shard.yml").split("\n").find(&.starts_with?("version:"))[8..].strip }}
  DEFAULT_PATH = "./?.lua;./?/init.lua"

  # :nodoc:
  # Name and version `-v` shows after the Lua version.
  class_property banner = "lua-cr #{VERSION}"

  # :nodoc:
  # Called with the state before it runs anything.
  class_property prepare : Proc(State, Nil) = ->(_lua : State) { }

  USAGE = <<-TEXT
    usage: lua-cr [options] [script [args]]
    Available options are:
      -e stat   execute string 'stat'
      -l mod    require library 'mod' into global 'mod'
      -l g=mod  require library 'mod' into global 'g'
      -v        show version information
      -E        ignore environment variables
      -W        turn warnings on
      --        stop handling options
      -         stop handling options and execute stdin
    TEXT

  # Mark in a module name after which `-l mod` leaves the rest out of the
  # global name ('LUA_IGMARK').
  IGNORE_MARK = '-'

  private ARG_KEY      = Str.new("arg")
  private TOSTRING_KEY = Str.new("__tostring")

  # The options before the script ('collectargs'): `-e`, `-l` and `-W` in
  # order, the index of the script in the arguments, if any, and whether it
  # follows `--`.
  private record Options, actions : Array({Char, String}), script : Int32?, after_dashes : Bool, version : Bool, no_env : Bool do
    # Whether a `-e` option runs code.
    def execute? : Bool
      actions.any? { |option, _| option == 'e' }
    end
  end

  def self.run(argv : Array(String)) : Int32
    options = parse(argv)
    return usage(options) if options.is_a?(String)
    puts "Lua 5.5.1 (#{banner})" if options.version
    # -E leaves out LUA_INIT and LUA_PATH, not `os.getenv`.
    settings = options.no_env ? {} of String => String : ENV.to_h
    interpreter = Interpreter.new(state(argv, options.script, settings))
    return 1 unless interpreter.init(settings)
    options.actions.each do |option, value|
      ok = case option
           when 'e' then interpreter.dostring(value, "=(command line)")
           when 'l' then interpreter.dolibrary(value)
           else          interpreter.warnings_on
           end
      return 1 unless ok
    end
    if index = options.script
      stdin = argv[index] == "-" && !options.after_dashes
      return interpreter.script(stdin ? nil : argv[index]) ? 0 : 1
    end
    return 0 if options.execute? || options.version
    return usage(nil) if STDIN.tty?
    interpreter.dofile(nil) ? 0 : 1
  rescue error : ExitError
    error.code
  rescue error : Error
    print_error(error.message.to_s)
    1
  end

  # Returns the options, or the bad option.
  private def self.parse(argv : Array(String)) : Options | String
    actions = [] of {Char, String}
    version = no_env = false
    index = 0
    while index < argv.size
      option = argv[index]
      return Options.new(actions, index, false, version, no_env) unless option.starts_with?('-')
      case flag = option[1]?
      when nil
        return Options.new(actions, index, false, version, no_env)
      when '-'
        return option if option.size > 2
        script = index + 1 < argv.size ? index + 1 : nil
        return Options.new(actions, script, true, version, no_env)
      when 'E', 'W', 'v'
        return option if option.size > 2
        no_env ||= flag == 'E'
        version ||= flag == 'v'
        actions << {flag, ""} if flag == 'W'
      when 'e', 'l'
        value = option[2..]
        if value.empty?
          index += 1
          value = argv[index]?
          return option if value.nil? || value.starts_with?('-')
        end
        actions << {flag, value}
      else
        return option
      end
      index += 1
    end
    Options.new(actions, nil, false, version, no_env)
  end

  # Returns a state with every library, host files, the environment and
  # the global `arg` over the command line: the script (*script*, an index
  # in *argv*) at 0, its arguments from 1, the interpreter and options
  # below. `require` searches the path of LUA_PATH_5_5 or LUA_PATH in
  # *settings*.
  private def self.state(argv : Array(String), script : Int32?, settings : Hash(String, String)) : State
    lua = State.new(Library::All)
    prepare.call(lua)
    lua.file_system = FileSystem::Host.new
    lua.env = ENV.to_h
    position = script.try(&.+(1)) || 0
    arg = Table.new
    arg[-position.to_i64] = Str.new(PROGRAM_NAME)
    argv.each_with_index(1) { |value, i| arg[(i - position).to_i64] = Str.new(value) }
    lua["arg"] = arg
    path = settings["LUA_PATH_5_5"]? || settings["LUA_PATH"]? || DEFAULT_PATH
    templates = path.gsub(";;", ";#{DEFAULT_PATH};").split(';', remove_empty: true)
    lua.call(lua.load("package.searchers[2] = ...", "=lua-cr"), searcher(templates, lua["loadfile"]))
    lua
  end

  # Returns the searcher of Lua files along *templates* ('searcher_Lua'):
  # the loader is the file compiled by *loadfile*, its data the file name.
  private def self.searcher(templates : Array(String), loadfile : Value) : NativeFunction
    NativeFunction.new(->(co : Coroutine) { CLI.search(co, templates, loadfile) })
  end

  protected def self.search(co : Coroutine, templates : Array(String), loadfile : Value) : Int32
    name = co.check_str(1)
    file = name.to_s.gsub('.', '/')
    paths = templates.map(&.gsub('?', file))
    path = paths.find { |candidate| File.file?(candidate) && File::Info.readable?(candidate) }
    unless path
      co.push Str.new(paths.join("\n\t") { |candidate| "no file '#{candidate}'" })
      return 1
    end
    co.push loadfile
    co.push Str.new(path)
    co.call_k(1, 2)
    unless co[co.top - 2].is_a?(Function)
      co.error("error loading module '#{name}' from file '#{path}':\n\t#{co.to_str?(co.top - 1)}")
    end
    co.top -= 1
    co.push Str.new(path)
    2
  end

  private def self.usage(option : String?) : Int32
    if option
      needs_argument = option[1]? == 'e' || option[1]? == 'l'
      STDERR.puts "lua-cr: #{needs_argument ? "'#{option}' needs argument" : "unrecognized option '#{option}'"}"
    end
    STDERR.puts USAGE
    1
  end

  protected def self.print_error(message : String) : Nil
    STDOUT.flush
    STDERR.puts "lua-cr: #{message}"
  end

  # Message handler of every chunk ('msghandler'): returns the string the
  # `__tostring` of an error object gives, or else the message with a
  # traceback.
  protected def self.message_handler(co : Coroutine) : Int32
    message = co.to_str?(co.ci.func + 1)
    unless message
      value = co.arg(1)
      tm = co.meta_field(value, TOSTRING_KEY)
      unless tm.nil?
        co.push tm
        co.push value
        co.call_k(1, 1)
        return 1 if co[co.top - 1].is_a?(Str)
      end
      message = "(error object is a #{Lua.type_name(value)} value)"
    end
    co.push Str.new(co.traceback(message.to_s, 1))
    1
  end

  # Calls argument 2 under the message handler with the arguments after it,
  # or with the elements of the global `arg` when argument 1 is true
  # ('docall'); returns whether the call succeeded, then its first result
  # or the error message.
  protected def self.docall(co : Coroutine) : Int32
    base = co.ci.func + 1
    script = co[base] == true
    co[base] = MESSAGE_HANDLER
    if script
      arg = co.state.globals.get_str(ARG_KEY)
      co.error("'arg' is not a table") unless arg.is_a?(Table)
      n = arg.length.to_i
      co.error("too many arguments to script") unless co.check_stack?(n + 3)
      1.upto(n) { |i| co.push arg.get(i.to_i64) }
    end
    status = co.pcall_k(co.top - base - 2, 1, base)
    result = co[co.top - 1]
    co.push status.ok?
    co.push result
    2
  end

  private MESSAGE_HANDLER = NativeFunction.new(->CLI.message_handler(Coroutine))
  private DOCALL          = NativeFunction.new(->CLI.docall(Coroutine))

  # Runs chunks the way `lua.c` does, with the functions of the state as
  # they were before any Lua code ran.
  private class Interpreter
    @load : Value
    @loadfile : Value
    @require : Value
    @warn : Value

    def initialize(@lua : State)
      @load = @lua["load"]
      @loadfile = @lua["loadfile"]
      @require = @lua["require"]
      @warn = @lua["warn"]
    end

    # Runs LUA_INIT_5_5 or LUA_INIT from *settings*: a chunk, or the file
    # named after `@` ('handle_luainit').
    def init(settings : Hash(String, String)) : Bool
      name = "LUA_INIT_5_5"
      code = settings[name]? || settings[name = "LUA_INIT"]?
      return true unless code
      code.starts_with?('@') ? dofile(code[1..]) : dostring(code, "=#{name}")
    end

    def warnings_on : Bool
      @lua.call(@warn, "@on")
      true
    end

    # Runs the file *path*, or stdin when nil.
    def dofile(path : String?) : Bool
      run(@lua.call(@loadfile, path, "bt"))
    end

    def dostring(code : String, name : String) : Bool
      run(@lua.call(@load, code, name, "t"))
    end

    # Requires the module of *spec*, `mod` or `g=mod`, into a global
    # ('dolibrary').
    def dolibrary(spec : String) : Bool
      global, equals, name = spec.partition('=')
      if equals.empty?
        name = spec
        global = spec.partition(IGNORE_MARK).first
      end
      ok, result = docall(@require, name)
      @lua[global] = result if ok
      report(ok, result)
    end

    # Runs the script *path*, or stdin when nil, with the elements of `arg`
    # as arguments ('handle_script').
    def script(path : String?) : Bool
      loaded = @lua.call(@loadfile, path, "bt")
      return report(false, loaded[1]?) unless chunk = loaded.first?
      report(*docall(chunk, script: true))
    end

    # Calls the chunk *loaded* holds, or prints its load error ('dochunk').
    private def run(loaded : Array(Value)) : Bool
      return report(false, loaded[1]?) unless chunk = loaded.first?
      report(*docall(chunk))
    end

    private def docall(function : Value, *args, script = false) : {Bool, Value}
      results = @lua.call(DOCALL, script, function, *args)
      {results[0] == true, results[1]?}
    end

    # Prints the error message *result* unless *ok* ('report').
    private def report(ok : Bool, result : Value) : Bool
      CLI.print_error(result.is_a?(Str) ? result.to_s : "(error object is not a string)") unless ok
      ok
    end
  end
end
