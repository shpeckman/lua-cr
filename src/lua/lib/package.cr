module Lua
  private module Lib
    # The package library without access to files ('loadlib.c'): `require`
    # finds modules in `package.preload` and through the module loader of
    # the state.
    module Package
      NAME            = Str.new("package")
      REQUIRE_KEY     = Str.new("require")
      LOADED_KEY      = Str.new("loaded")
      PRELOAD_KEY     = Str.new("preload")
      SEARCHERS_KEY   = Str.new("searchers")
      PRELOAD_TABLE   = Str.new("_PRELOAD")
      PRELOAD_DATA    = Str.new(":preload:")
      SEARCHERS_ERROR = "'package.searchers' must be a table"

      # Searchers of `package.searchers`, in the order `require` tries them.
      SEARCHERS = {
        NativeFunction.new(->Package.search_preload(Coroutine)),
        NativeFunction.new(->Package.search_host(Coroutine)),
      }

      # Registers the `package` library and `require` in *state*
      # ('luaopen_package').
      def self.open(state : State) : Nil
        package = Table.new(0, 3)
        searchers = Table.new(SEARCHERS.size, 0)
        SEARCHERS.each_with_index { |f, i| searchers.set((i + 1).to_i64, f) }
        package.set(SEARCHERS_KEY, searchers)
        package.set(LOADED_KEY, state.loaded)
        preload = Table.new
        state.registry.set(PRELOAD_TABLE, preload)
        package.set(PRELOAD_KEY, preload)
        state.globals.set(REQUIRE_KEY, NativeFunction.new(->(co : Coroutine) { Package.ll_require(co, package) }, [package.as(Value)]))
        state.register(NAME, package)
      end

      # Returns the loaded module *name*, loading it first through the
      # searchers of *package* when it is not loaded ('ll_require').
      def self.ll_require(co : Coroutine, package : Table) : Int32
        name = co.check_str(1)
        co.set_top(1)
        loaded = co.state.loaded
        result = loaded.get(name)
        if Values.truthy?(result)
          co.push result
          return 1
        end
        loader, data = find_loader(co, package, name)
        co.push loader
        co.push name
        co.push data
        co.call_k(2, 1)
        result = co.pop
        loaded.set(name, result) unless result.nil?
        result = loaded.get(name)
        if result.nil?
          result = true
          loaded.set(name, result)
        end
        co.push result
        co.push data
        2
      end

      # Returns the loader and loader data of the first searcher that finds
      # *name*; raises an error listing the messages of the searchers
      # otherwise ('findloader').
      private def self.find_loader(co : Coroutine, package : Table, name : Str) : {Function, Value}
        searchers = package.get(SEARCHERS_KEY)
        co.error(SEARCHERS_ERROR) unless searchers.is_a?(Table)
        msg = IO::Memory.new
        i = 1_i64
        loop do
          searcher = searchers.get(i)
          co.error("module '#{name}' not found:#{msg}") if searcher.nil?
          co.push searcher
          co.push name
          co.call_k(1, 2)
          loader = co[co.top - 2]
          data = co[co.top - 1]
          if loader.is_a?(Function)
            co.top -= 2
            return {loader, data}
          end
          if s = co.to_str?(co.top - 2)
            msg << "\n\t" << s
          end
          co.top -= 2
          i += 1
        end
      end

      # Searcher of `package.preload` ('searcher_preload').
      def self.search_preload(co : Coroutine) : Int32
        name = co.check_str(1)
        preload = co.state.registry.get(PRELOAD_TABLE)
        loader = preload.is_a?(Table) ? preload.get(name) : nil
        if loader.nil?
          co.push Str.new("no field package.preload['#{name}']")
          1
        else
          co.push loader
          co.push PRELOAD_DATA
          2
        end
      end

      # Searcher of the module loader of the state: compiles the source it
      # returns as a chunk named after the module.
      def self.search_host(co : Coroutine) : Int32
        name = co.check_str(1)
        host = co.state.module_loader_function
        return 0 unless host
        co.push host
        co.push name
        co.call_k(1, 1)
        source = co.pop
        unless source.is_a?(Str)
          co.push Str.new("no module '#{name}' in the module loader")
          return 1
        end
        base = co.top
        status = co.pcall(base, 0) do
          co.push co.state.load_chunk(source.to_slice, Str.new("@#{name}"), nil, co.state.globals)
        end
        unless status.ok?
          message = co.to_str?(base) || co[base]
          co.error("error loading module '#{name}' from the module loader:\n\t#{message}")
        end
        co.push name
        2
      end
    end
  end
end
