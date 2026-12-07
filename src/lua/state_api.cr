module Lua
  class State
    # The error value and exception of the last Crystal exception raised
    # into Lua by a converted proc or exposed method.
    protected setter host_failure : {Str, Exception}? = nil

    @exposed_metatables = {} of Bridge::Members => Table

    # The files `io.open`, `io.lines`, `io.input`, `io.output`,
    # `io.tmpfile`, `os.remove`, `os.rename`, `os.tmpname`, `dofile` and
    # `loadfile` use; `nil`, the default, makes them fail as for a file that
    # cannot be opened.
    #
    # ```
    # lua.file_system = Lua::FileSystem::Host.new("scripts", read_only: true)
    # lua.eval("return dofile('init.lua')")
    # ```
    property file_system : FileSystem? = nil

    # Returns the variables `os.getenv` reads; empty by default.
    #
    # ```
    # lua.env["HOME"] = "/home/lua"
    # lua.env = ENV.to_h # the variables of the process
    # ```
    property env : Hash(String, String) = {} of String => String

    # Returns the file system of the state, or one refusing every access.
    protected def files : FileSystem
      @file_system || FileSystem.none
    end

    # The module loader as a Lua function, for `require`.
    protected getter module_loader_function : Function? = nil

    # Sets the function `require` in Lua calls with the name of a module
    # that is neither loaded nor in `package.preload`; it returns the Lua
    # source of the module, or `nil` when there is no such module. `nil`
    # removes the loader.
    #
    # ```
    # lua.module_loader = ->(name : String) { MODULES[name]? }
    # lua.eval("return require('greet').hello()")
    # ```
    #
    # Needs `Library::Package`. The source compiles as a chunk named
    # `"@name"` and runs with the module name and the name again as
    # arguments. An exception the loader raises becomes a Lua error, as for
    # any proc.
    def module_loader=(loader : Proc(String, String?)?) : Proc(String, String?)?
      @module_loader_function = loader.try &.to_lua(self).as(Function)
      loader
    end

    # :ditto:
    #
    # ```
    # lua.module_loader do |name|
    #   path = "scripts/#{name}.lua"
    #   File.read(path) if File.exists?(path)
    # end
    # ```
    def module_loader(&loader : String -> String?) : Nil
      self.module_loader = loader
    end

    # Returns the value of the global variable *name* converted to *type*,
    # without metamethods.
    #
    # ```
    # lua.eval("x = 42")
    # lua["x", as: Int32] # => 42
    # ```
    #
    # Raises `ConversionError` if the value does not convert.
    def [](name : String, *, as type : T.class) : T forall T
      T.from_lua(self[name], self)
    end

    # Sets the global variable *name* to *value* converted with `to_lua`,
    # without metamethods.
    #
    # ```
    # lua["limit"] = 10
    # lua["add"] = ->(a : Int64, b : Int64) { a + b }
    # lua.eval("return add(limit, 1)") # => 11
    # ```
    #
    # Raises `ConversionError` if *value* does not convert.
    def []=(name : String, value)
      @globals[intern(Str.new(name))] = value.to_lua(self)
      value
    end

    # Runs the chunk *source* and returns its results converted to *type*.
    #
    # A `Tuple` type takes one result per element; any other type takes the
    # first result. Raises `ConversionError` if a result does not convert,
    # and what `#eval(source, chunkname)` raises otherwise.
    #
    # ```
    # lua.eval("return 1 + 2", as: Int32)                 # => 3
    # lua.eval("return 'a', 2", as: Tuple(String, Int64)) # => {"a", 2}
    # lua.eval("return {1, 2}", as: Array(Float64))       # => [1.0, 2.0]
    # ```
    def eval(source : String, chunkname : String? = nil, *, as type : T.class) : T forall T
      Bridge.results(call(load(source, chunkname)), self, T)
    end

    # Calls *function* with *args* and returns the results converted to
    # *type*, as `#eval` does.
    #
    # Raises `ConversionError` if a result does not convert, and what
    # `#call(function, *args)` raises otherwise.
    def call(function : Value, *args, as type : T.class) : T forall T
      Bridge.results(call(function, *args), self, T)
    end

    # Returns the metatable of the userdata wrapping objects of the exposed
    # class with *members*.
    protected def exposed_metatable(members : Bridge::Members) : Table
      @exposed_metatables[members] ||= Bridge.metatable(members)
    end

    # Returns the exception to raise for a call that failed with the error
    # object *value* and *status*.
    private def failure(value : Value, status : Status, traceback : String?, host : {Str, Exception}?, *, handled : Bool) : RuntimeError
      if code = @exit_code
        return ExitError.new(code, Str.new(EXIT_MESSAGE), traceback, handled)
      end
      if message = @limit_hit
        return LimitError.new(Str.new(message), Status::ERRRUN, traceback, handled: handled)
      end
      cause = host[1] if host && value.is_a?(Str) && host[0].same?(value)
      RuntimeError.new(value, status, traceback, cause, handled)
    end
  end
end
