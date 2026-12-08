module Lua
  # Standard libraries a `State` opens, and whether Lua code may load
  # binary chunks.
  #
  # `Sandbox`, the default, holds the libraries that cannot reach the host
  # system or break the encapsulation of Lua code; `Debug`, `BinaryChunks`
  # and `Process` are opt-in.
  @[Flags]
  enum Library
    # The basic functions: `print`, `pairs`, `pcall`, `load`, ...
    Base
    Coroutine
    Table
    String
    Math
    Debug
    Utf8
    # Lets `load` in Lua accept binary chunks. Binary chunks are not
    # verified: a crafted one can crash the process.
    BinaryChunks
    # `require` and the `package` table; modules come from
    # `package.preload` and `State#module_loader=`, never from files.
    Package
    # The `os` library. `os.remove`, `os.rename` and `os.tmpname` use
    # `State#file_system`, `os.getenv` reads `State#env`, and `os.exit`
    # raises `ExitError` from the running call; `os.execute` needs
    # `Process`.
    Os
    # The `io` library over `State#stdin`, `State#stdout` and
    # `State#stderr`; other files come from `State#file_system`. A read
    # blocks until its stream has data, beyond `State#time_limit`.
    Io
    # Runs shell commands: `io.popen` and `os.execute`, with the streams of
    # the state as their standard streams.
    Process
    Sandbox = Base | Coroutine | Table | String | Math | Utf8 | Package | Os | Io
  end

  # An independent Lua interpreter with its own global variables.
  #
  # ```
  # lua = Lua::State.new
  # lua.eval("return 1 + 2") # => 3
  # ```
  #
  # A `State` is not thread-safe: use it from one fiber at a time.
  class State
    private LOADED_G_KEY = Str.new("_G")
    private LOADED_KEY   = Str.new("_LOADED")
    # Steps of a library function counted together as instructions.
    private WORK_STEPS    = 256
    private GLOBAL_PREFIX = "_G."
    # Standard libraries, in 'linit.c' order.
    private LIBRARIES = {
      {Library::Base, Lib::Base},
      {Library::Package, Lib::Package},
      {Library::Coroutine, Lib::CoLib},
      {Library::Table, Lib::TabLib},
      {Library::Io, Lib::IoLib},
      {Library::Os, Lib::OsLib},
      {Library::String, Lib::StrLib},
      {Library::Math, Lib::MathLib},
      {Library::Debug, Lib::DbLib},
      {Library::Utf8, Lib::Utf8Lib},
    }
    # Instructions between two checks of `#time_limit`.
    private CLOCK_INTERVAL            = 1024
    private INSTRUCTION_LIMIT_MESSAGE = "instruction limit exceeded"
    private TIME_LIMIT_MESSAGE        = "time limit exceeded"
    private EXIT_MESSAGE              = "os.exit called"

    # Message handler of `#call`: records the traceback of the error.
    private TRACEBACK_HANDLER = NativeFunction.new(->(co : Coroutine) {
      co.state.last_traceback = co.traceback(nil, 1)
      1
    })

    # Returns the table of global variables.
    getter globals : Table
    # Table of loaded modules ('package.loaded').
    protected getter loaded : Table
    @main : Coroutine? = nil
    # Metatables of the basic types without own metatables: nil, boolean,
    # number, string, function and thread.
    @type_metatables = StaticArray(Table?, 6).new(nil)
    @warn_mode = WarnMode::Off

    # Returns the output `print` writes to; `STDOUT` by default.
    property stdout : IO = STDOUT
    # Returns the output warnings and `debug.debug` write to; `STDERR` by
    # default.
    property stderr : IO = STDERR
    # Returns the input `debug.debug` reads commands from; `STDIN` by
    # default.
    property stdin : IO = STDIN

    # Returns the maximum number of VM instructions a `#call` or `#eval` may
    # run, or `nil` for no limit.
    getter instruction_limit : Int64? = nil
    # Returns the maximum time a `#call` or `#eval` may run, or `nil` for no
    # limit.
    getter time_limit : Time::Span? = nil
    @instructions_left = 0_i64
    @deadline = Time.instant
    @clock = CLOCK_INTERVAL
    # Library steps left before they count as instructions.
    @work_left = WORK_STEPS
    # Message of the limit the running call exceeded.
    @limit_hit : String? = nil
    # Status `os.exit` gave in the running call.
    @exit_code : Int32? = nil
    # Whether `load` in Lua accepts binary chunks.
    @binary_chunks : Bool
    protected getter libraries : Library
    # Coroutine running Lua code; `nil` when no call from Crystal runs.
    @running : Coroutine? = nil
    # Traceback the message handler of the outermost `#call` recorded.
    protected setter last_traceback : String? = nil
    # Short strings by content: constants of loaded chunks and the names of
    # globals and library fields share one `Str`, so table lookups with
    # constant keys match by identity. Cleared when full; it only speeds up.
    # Starts with the metamethod names, so metatables built from source use
    # the strings metamethod lookups use.
    @strings : Hash(Str, Str) = State.metamethod_names

    # :nodoc:
    # Second execution tier that runs Lua calls, or `nil` to only interpret
    # them (see `Engine`).
    property engine : Engine? = nil

    private enum WarnMode
      Off
      On
      Continued
    end

    # Creates a state with the standard *libraries* loaded.
    #
    # ```
    # Lua::State.new                                              # sandboxed
    # Lua::State.new(Lua::Library::Sandbox | Lua::Library::Debug) # with `debug`
    # ```
    def initialize(libraries : Library = Library::Sandbox)
      @libraries = libraries
      @binary_chunks = libraries.binary_chunks?
      @globals = Table.new
      @loaded = Table.new
      @loaded.set(LOADED_G_KEY, @globals)
      LIBRARIES.each { |flag, library| library.open(self) if libraries.includes?(flag) }
      intern_names(@globals)
    end

    # Limits each `#call` and `#eval` to *limit* VM instructions; `nil`
    # removes the limit.
    #
    # Exceeding the limit raises `LimitError`. The count covers the Lua code
    # the call runs, including coroutines and nested calls from Crystal.
    # Pattern matching and sorting count their steps; other library
    # functions written in Crystal, such as `string.rep`, count as one
    # instruction.
    #
    # Set from a proc while a call runs, the limit applies to the rest of
    # that call, counted from then.
    def instruction_limit=(limit : Int) : Int
      @instruction_limit = limit.to_i64
      @instructions_left = limit.to_i64
      limits_changed(INSTRUCTION_LIMIT_MESSAGE)
      limit
    end

    # :ditto:
    def instruction_limit=(limit : Nil) : Nil
      @instruction_limit = nil
      limits_changed(INSTRUCTION_LIMIT_MESSAGE)
    end

    # Limits each `#call` and `#eval` to *limit* of running time; `nil`
    # removes the limit.
    #
    # Exceeding the limit raises `LimitError`. The time is checked between
    # VM instructions and during pattern matching and sorting; other library
    # functions written in Crystal finish before the limit applies.
    #
    # Set from a proc while a call runs, the limit applies to the rest of
    # that call, counted from then.
    def time_limit=(limit : Time::Span?) : Time::Span?
      @time_limit = limit
      @deadline = Time.instant + limit if limit
      @clock = CLOCK_INTERVAL
      limits_changed(TIME_LIMIT_MESSAGE)
      limit
    end

    # Returns the global variable *name*, without metamethods.
    def [](name : String) : Value
      @globals[Str.new(name)]
    end

    # Sets the global variable *name* to *value*, without metamethods.
    def []=(name : String, value : Value) : Value
      @globals[intern(Str.new(name))] = value
    end

    # Compiles *source*, Lua text or a binary chunk made by `string.dump`,
    # into a function without running it.
    #
    # *chunkname* names the chunk in error messages: `"=name"` is used
    # verbatim, `"@file.lua"` as a file name, and anything else as source
    # text. It defaults to *source*. Raises `SyntaxError` when *source* is not
    # valid Lua or is a malformed binary chunk. Binary chunks are not
    # verified: a corrupted one can crash the process, so only load binary
    # chunks from trusted sources.
    def load(source : String | Bytes, chunkname : String? = nil) : Function
      bytes = source.to_slice
      name = chunkname || (source.is_a?(String) ? source : String.new(bytes))
      load_chunk(bytes, Str.new(name), nil, @globals)
    end

    # Calls *function* with *args* and returns all its results.
    #
    # Raises `RuntimeError` when the call fails, `LimitError` when it exceeds
    # `#instruction_limit`, `#time_limit` or `#memory_limit`.
    #
    # Called from a proc that Lua code called, the call runs in the
    # coroutine that called the proc and shares the limits of the running
    # call, as `lua_call` does in C: Lua's message handler and the `__close`
    # methods of the call have run when the error reaches the proc.
    def call(function : Value, *args) : Array(Value)
      values = args.map(&.to_lua(self))
      outer = @running
      co = outer || main
      base = co.top
      co.check_stack(args.size + 2)
      # The outermost call records the traceback where an error is raised;
      # a nested one keeps the message handler of the running code.
      co.push TRACEBACK_HANDLER unless outer
      func = co.top
      co.push function
      values.each { |arg| co.push arg }
      ci = co.ci
      ci.top = co.top if ci.top < co.top
      handler = outer ? co.errfunc : base
      unless outer
        start_limits
        run_on(co)
      end
      # A nested call restores the traceback it found: the one it records
      # travels with its error and is recorded again when the error reaches
      # the running code (see `Coroutine#catch_error`).
      traceback = @last_traceback
      begin
        status = co.pcall(func, handler) { co.call_noyield(func, MULTRET) }
      ensure
        run_on(nil) unless outer
      end
      recorded, @last_traceback = @last_traceback, (traceback if outer)
      recorded = nil if recorded.same?(traceback)
      host = @host_failure
      @host_failure = nil unless outer
      error = co.stack[func]
      # A limit hit inside a `pcall` that ended the chunk fails the call too.
      if status.ok? && @limit_hit.nil?
        results = Array(Value).new(co.top - func) { |i| co.stack[func + i] }
        co.top = base
        return results
      end
      co.top = base
      raise failure(error, status, recorded, host, handled: !outer.nil?)
    end

    # Runs *source* as a chunk and returns its first result, or `nil`.
    #
    # Raises `SyntaxError` when *source* is not valid Lua, and `RuntimeError`
    # when running it fails.
    def eval(source : String, chunkname : String? = nil) : Value
      call(load(source, chunkname)).first?
    end

    def inspect(io : IO) : Nil
      io << "#<Lua::State>"
    end

    # Returns the registry table ('LUA_REGISTRYINDEX'): `false`, the globals
    # and the main coroutine at indices 1 to 3, and the loaded modules.
    protected getter(registry : Table) do
      Table.new(3, 1).tap do |t|
        t.set(1_i64, false)
        t.set(2_i64, @globals)
        t.set(3_i64, main)
        t.set(LOADED_KEY, @loaded)
      end
    end

    # Whether an execution limit is set.
    protected def limited? : Bool
      !(@instruction_limit.nil? && @time_limit.nil? && @memory_limit.nil? && @exit_code.nil?)
    end

    # Resets the execution limits for a new call from Crystal.
    private def start_limits : Nil
      @limit_hit = nil
      @exit_code = nil
      @instructions_left = @instruction_limit || 0_i64
      @deadline = Time.instant + (@time_limit || Time::Span.zero)
      @clock = CLOCK_INTERVAL
      @work_left = WORK_STEPS
    end

    # Applies a limit set while a call runs: the running coroutine checks
    # the limits only when one is set, and the error of the limit set
    # again, *message*, no longer repeats.
    private def limits_changed(message : String) : Nil
      @limit_hit = nil if @limit_hit.same?(message)
      @running.try &.limit_checks = limited?
    end

    # Makes *co* the coroutine running Lua code, checking the limits when
    # one is set; returns the coroutine that ran before.
    protected def run_on(co : Coroutine?) : Coroutine?
      outer = @running
      @running = co
      co.limit_checks = limited? if co
      outer
    end

    # Raises an error in *co* when the running call exceeded a limit; once
    # exceeded, the error repeats on every instruction, so `pcall` cannot
    # absorb it.
    protected def check_limits(co : Coroutine) : Nil
      if message = @limit_hit
        co.run_error(message)
      end
      if @instruction_limit && (@instructions_left -= 1) < 0
        @limit_hit = INSTRUCTION_LIMIT_MESSAGE
      elsif @time_limit && (@clock -= 1) <= 0
        @clock = CLOCK_INTERVAL
        @limit_hit = TIME_LIMIT_MESSAGE if Time.instant > @deadline
      end
      if message = @limit_hit
        co.run_error(message)
      end
      check_memory(co)
    end

    # Ends the running call from Crystal with `ExitError` and *code*: the
    # error repeats like a limit error, so `pcall` cannot absorb it.
    protected def exit(co : Coroutine, code : Int32) : NoReturn
      @exit_code = code
      @limit_hit = EXIT_MESSAGE
      co.limit_checks = true
      co.run_error(EXIT_MESSAGE)
    end

    # Counts one step of a library function that loops without running
    # Lua code, such as pattern matching or sorting, toward the limits;
    # every `WORK_STEPS` steps count as that many instructions and the
    # limits are checked.
    @[AlwaysInline]
    protected def count_step(co : Coroutine) : Nil
      return unless co.limit_checks?
      return if (@work_left -= 1) > 0
      @work_left = WORK_STEPS
      @instructions_left -= WORK_STEPS - 1 if @instruction_limit
      @clock = 1 if @time_limit
      check_limits(co)
    end

    # The main coroutine; it cannot yield.
    protected def main : Coroutine
      @main ||= Coroutine.new(self).tap &.n_ccalls = 0x10000_u32
    end

    # Compiles or loads *source*, continued by the pieces *reader* returns, into a
    # closure whose first upvalue is *env*. *mode* lists the accepted chunk
    # kinds ('b' binary, 't' text), `nil` for both; binary chunks that are not
    # *trusted* also need `Library::BinaryChunks`. Raises `SyntaxError`
    # ('luaD_protectedparser').
    protected def load_chunk(source : Bytes, chunkname : Str, mode : String?, env : Value, reader : Proc(Bytes?)? = nil, *, trusted : Bool = true) : Closure
      binary = source.size > 0 && source[0] == 0x1b_u8
      kind = binary ? "binary" : "text"
      if mode && !mode.includes?(kind[0])
        raise SyntaxError.new("attempt to load a #{kind} chunk (mode is '#{mode}')")
      end
      if binary && !(trusted || @binary_chunks)
        raise SyntaxError.new("attempt to load a binary chunk (binary chunks are disabled)")
      end
      closure = if binary
                  Undump.new(source, chunkname, reader).load
                else
                  Closure.new(compile(source, chunkname, reader))
                end
      intern_constants(closure.proto)
      upvals = closure.upvals
      closure.proto.upvalues.size.times { |i| upvals[i] = UpVal.new }
      upvals[0].set(env) if closure.proto.upvalues.size > 0
      closure
    end

    # Compiles Lua text; the nesting of the parser counts toward the C
    # calls of the running coroutine, so that nested loads share one limit.
    private def compile(source : Bytes, chunkname : Str, reader : Proc(Bytes?)?) : Proto
      co = @running || main
      ccalls = co.n_ccalls
      begin
        Compiler.compile(source, chunkname, co, reader)
      ensure
        co.n_ccalls = ccalls
      end
    end

    private STRINGS_LIMIT = 4096

    # Returns the interned string equal to *s*, interning *s* if there is
    # none; long strings are returned as they are.
    protected def intern(s : Str) : Str
      return s unless s.short?
      if found = @strings[s]?
        return found
      end
      @strings = State.metamethod_names if @strings.size >= STRINGS_LIMIT
      @strings[s] = s
    end

    # Returns a string table holding the metamethod names.
    protected def self.metamethod_names : Hash(Str, Str)
      strings = Hash(Str, Str).new
      TM.each { |event| strings[event.name] = event.name }
      strings
    end

    # Replaces the string constants of *proto* and its nested functions by
    # their interned strings.
    private def intern_constants(proto : Proto) : Nil
      k = proto.k
      k.each_with_index { |v, i| k[i] = intern(v) if v.is_a?(Str) }
      proto.p.each { |child| intern_constants(child) }
    end

    # Interns the string keys of *globals* and of the library tables in it.
    private def intern_names(globals : Table) : Nil
      globals.each do |key, value|
        intern(key) if key.is_a?(Str)
        value.each { |k, _| intern(k) if k.is_a?(Str) } if value.is_a?(Table) && !value.same?(globals)
      end
    end

    # Sets *library* as global *name* and in the loaded-modules table
    # ('luaL_requiref').
    protected def register(name : Str, library : Table) : Nil
      @globals.set(name, library)
      @loaded.set(name, library)
    end

    # Returns the metatable shared by values of the type of *v*.
    protected def type_metatable(v : Value) : Table?
      case v
      when Table    then v.metatable
      when Userdata then v.metatable
      else               @type_metatables[State.type_slot(v)]
      end
    end

    # Sets the metatable shared by values of the type of *v*, which is not a
    # table or a userdata.
    protected def set_type_metatable(v : Value, mt : Table?) : Nil
      @type_metatables[State.type_slot(v)] = mt
    end

    protected def self.type_slot(v : Value) : Int32
      case v
      when Nil            then 0
      when Bool           then 1
      when Int64, Float64 then 2
      when Str            then 3
      when Function       then 4
      else                     5
      end
    end

    # Returns the name under which *f* is a global or a module field, such
    # as `"print"` or `"string.format"` ('pushglobalfuncname').
    protected def global_func_name(f : Value) : String?
      name = nil
      @loaded.each do |mod, entries|
        next unless mod.is_a?(Str)
        if Values.raw_equal?(entries, f)
          name = mod.to_s
        elsif entries.is_a?(Table)
          entries.each do |key, value|
            if key.is_a?(Str) && Values.raw_equal?(value, f)
              name = "#{mod}.#{key}"
              break
            end
          end
        end
        break if name
      end
      name && name.starts_with?(GLOBAL_PREFIX) ? name[GLOBAL_PREFIX.size..] : name
    end

    # Emits the warning *message*; *tocont* marks a piece continued by the
    # next call. Warnings start off; "@on" and "@off" switch them
    # ('warnfoff', 'warnfon', 'warnfcont').
    protected def warn(message : Str, tocont : Bool) : Nil
      bytes = message.to_slice
      if !@warn_mode.continued? && !tocont && bytes.size > 0 && bytes[0] == '@'.ord
        case message.to_s
        when "@on"  then @warn_mode = WarnMode::On
        when "@off" then @warn_mode = WarnMode::Off
        end
        return
      end
      return if @warn_mode.off?
      @stderr << "Lua warning: " if @warn_mode.on?
      @stderr.write bytes
      if tocont
        @warn_mode = WarnMode::Continued
      else
        @stderr << '\n'
        @stderr.flush
        @warn_mode = WarnMode::On
      end
    end

    # Encodes a percentage as a floating-point byte ('luaO_codeparam').
    protected def self.code_param(p : UInt32) : UInt8
      return 0xFF_u8 if p.to_u64 >= (0x1F_u64 << (0xF - 7 - 1)) * 100
      p = ((p.to_u64 * 128 + 99) // 100).to_u32
      return p.to_u8 if p < 0x10
      log = Numbers.ceil_log2(p + 1) - 5
      (((p >> log) - 0x10) | ((log + 1) << 4)).to_u8
    end

    # Applies an encoded percentage to *x* ('luaO_applyparam').
    protected def self.apply_param(p : UInt8, x : Int64) : Int64
      m = (p & 0xF).to_i64
      e = (p >> 4).to_i32
      if e > 0
        e -= 1
        m += 0x10
      end
      e -= 7
      max = Int64::MAX
      if e >= 0
        x < (max // 0x1F) >> e ? (x * m) << e : max
      else
        e = -e
        if x < max // 0x1F
          (x * m) >> e
        elsif (x >> e) < max // 0x1F
          (x >> e) * m
        else
          max
        end
      end
    end
  end
end
