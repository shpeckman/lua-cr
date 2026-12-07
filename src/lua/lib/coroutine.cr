module Lua
  private module Lib
    # The coroutine library ('lcorolib.c').
    module CoLib
      LIB_NAME = Str.new("coroutine")

      # Results of `.aux_status`, indexing `STATUS_NAMES`.
      COS_RUN   = 0
      COS_DEAD  = 1
      COS_YIELD = 2
      COS_NORM  = 3

      STATUS_NAMES     = {"running", "dead", "suspended", "normal"}.map { |name| Str.new(name) }
      TOO_MANY_ARGS    = Str.new("too many arguments to resume")
      TOO_MANY_RESULTS = Str.new("too many results to resume")

      FUNCTIONS = {
        {"create", NativeFunction.new(->CoLib.co_create(Coroutine))},
        {"resume", NativeFunction.new(->CoLib.co_resume(Coroutine))},
        {"running", NativeFunction.new(->CoLib.co_running(Coroutine))},
        {"status", NativeFunction.new(->CoLib.co_status(Coroutine))},
        {"wrap", NativeFunction.new(->CoLib.co_wrap(Coroutine))},
        {"yield", NativeFunction.new(->CoLib.co_yield(Coroutine))},
        {"isyieldable", NativeFunction.new(->CoLib.co_isyieldable(Coroutine))},
        {"close", NativeFunction.new(->CoLib.co_close(Coroutine))},
      }.map { |name, f| {Str.new(name), f} }

      # Registers the `coroutine` library in *state* ('luaopen_coroutine').
      def self.open(state : State) : Nil
        funcs = Table.new(0, FUNCTIONS.size)
        FUNCTIONS.each { |name, f| funcs.set(name, f) }
        state.register(LIB_NAME, funcs)
      end

      # 'getco'
      def self.get_co(l : Coroutine) : Coroutine
        co = l.arg(1)
        co.is_a?(Coroutine) ? co : l.arg_type_error(1, "thread")
      end

      # 'getoptco'
      def self.get_opt_co(l : Coroutine) : Coroutine
        l.none?(1) ? l : get_co(l)
      end

      # Resumes *co* with the *narg* values on top of *l*; returns the number
      # of results moved to *l*, or -1 with the error object on *l*
      # ('auxresume').
      def self.aux_resume(l : Coroutine, co : Coroutine, narg : Int32) : Int32
        unless co.check_stack?(narg)
          l.push TOO_MANY_ARGS
          return -1
        end
        l.xmove(co, narg)
        status, nres = co.resume(l, narg)
        if status.ok? || status.yield?
          unless l.check_stack?(nres + 1)
            co.top -= nres
            l.push TOO_MANY_RESULTS
            return -1
          end
          co.xmove(l, nres)
          nres
        else
          co.xmove(l, 1)
          -1
        end
      end

      def self.co_resume(l : Coroutine) : Int32
        co = get_co(l)
        r = aux_resume(l, co, l.arg_count - 1)
        if r < 0
          err = l.pop
          l.push false
          l.push err
          2
        else
          l.push nil
          i = l.top - 1
          stop = i - r
          while i > stop
            l[i] = l[i - 1]
            i -= 1
          end
          l[i] = true
          r + 1
        end
      end

      # Body of the functions made by `coroutine.wrap` ('auxwrap').
      def self.aux_wrap(l : Coroutine, co : Coroutine) : Int32
        r = aux_resume(l, co, l.arg_count)
        return r if r >= 0
        stat = co.status
        unless stat.ok? || stat.yield?
          stat = co.close_thread(l)
          co.xmove(l, 1)
        end
        err = l.pop
        if !stat.errmem? && err.is_a?(Str)
          position = l.where(1).to_slice
          unless position.empty?
            bytes = Bytes.new(position.size + err.bytesize)
            position.copy_to(bytes)
            err.to_slice.copy_to(bytes + position.size)
            err = Str.new(bytes, false)
          end
        end
        raise RuntimeError.new(err)
      end

      def self.co_create(l : Coroutine) : Int32
        f = l.check_function(1)
        nl = l.new_thread
        nl.push f
        l.push nl
        1
      end

      def self.co_wrap(l : Coroutine) : Int32
        f = l.check_function(1)
        co = l.new_thread
        co.push f
        l.push NativeFunction.new(->(caller : Coroutine) { aux_wrap(caller, co) }, [co] of Value)
        1
      end

      def self.co_yield(l : Coroutine) : Int32
        l.yield(l.arg_count)
      end

      # Returns the status of *co* seen from *l* ('auxstatus').
      def self.aux_status(l : Coroutine, co : Coroutine) : Int32
        return COS_RUN if l.same?(co)
        case co.status
        when .yield? then COS_YIELD
        when .ok?
          if co.call_at(0)
            COS_NORM
          elsif co.arg_count == 0
            COS_DEAD
          else
            COS_YIELD
          end
        else
          COS_DEAD
        end
      end

      def self.co_status(l : Coroutine) : Int32
        l.push STATUS_NAMES[aux_status(l, get_co(l))]
        1
      end

      def self.co_isyieldable(l : Coroutine) : Int32
        l.push get_opt_co(l).yieldable?
        1
      end

      def self.co_running(l : Coroutine) : Int32
        l.push l
        l.push l.same?(l.state.main)
        2
      end

      def self.co_close(l : Coroutine) : Int32
        co = get_opt_co(l)
        case status = aux_status(l, co)
        when COS_DEAD, COS_YIELD
          if co.close_thread(l).ok?
            l.push true
            1
          else
            l.push false
            co.xmove(l, 1)
            2
          end
        when COS_NORM
          l.error("cannot close a #{STATUS_NAMES[status]} coroutine")
        else
          l.error("cannot close main thread") if co.same?(l.state.main)
          co.close_thread(l)
          0
        end
      end
    end
  end
end
