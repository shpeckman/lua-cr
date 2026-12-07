module Lua
  class Coroutine
    # Levels a long traceback shows before and after the levels it skips
    # ('LEVELS1', 'LEVELS2').
    private LEVELS1 = 10
    private LEVELS2 = 11

    private C_SOURCE       = Str.new("=[C]")
    private UNKNOWN_SOURCE = Str.new("=?")

    # Returns the source, the first and last lines and the kind (`"Lua"`,
    # `"main"` or `"C"`) of function *f* ('funcinfo').
    protected def self.func_info(f : Value) : {Str, Int32, Int32, String}
      if f.is_a?(Closure)
        p = f.proto
        {p.source || UNKNOWN_SOURCE, p.linedefined, p.lastlinedefined, p.linedefined == 0 ? "main" : "Lua"}
      else
        {C_SOURCE, -1, -1, "C"}
      end
    end

    # Returns the current line of call *ci*, or -1 for a native call.
    protected def call_line(ci : CallInfo) : Int32
      ci.lua? ? current_line(ci) : -1
    end

    # Returns the kind and name of the function of *ci*, as its caller names
    # it ('getfuncname').
    protected def call_name(ci : CallInfo) : {String, String}?
      func_name_from_call(ci.prev) unless ci.flag?(CIST::TAIL)
    end

    # Returns the stack traceback of this coroutine from *level*, after
    # *message* when given ('luaL_traceback').
    protected def traceback(message : String?, level : Int32) : String
      last = last_level
      limit2show = last - level > LEVELS1 + LEVELS2 ? LEVELS1 : -1
      String.build do |io|
        io << message << '\n' if message
        io << "stack traceback:"
        while ci = call_at(level)
          level += 1
          if limit2show == 0
            n = last - level - LEVELS2 + 1
            io << "\n\t...\t(skipping " << n << " levels)"
            level += n
          else
            f = @stack[ci.func]
            io << "\n\t" << ChunkId.format(Coroutine.func_info(f)[0])
            line = call_line(ci)
            io << ':' << line if line > 0
            io << ": in "
            describe_call(io, ci, f)
            io << "\n\t(...tail calls...)" if ci.flag?(CIST::TAIL)
          end
          limit2show -= 1
        end
      end
    end

    # Returns the highest valid call level ('lastlevel').
    private def last_level : Int32
      n = -1
      ci = @ci
      until ci.same?(@base_ci)
        n += 1
        ci = ci.prev
      end
      n
    end

    # Writes how a traceback names the function *f* of call *ci*
    # ('pushfuncname').
    private def describe_call(io : IO, ci : CallInfo, f : Value) : Nil
      if name = call_name(ci)
        io << name[0] << " '" << name[1] << '\''
      elsif f.is_a?(Closure) && f.proto.linedefined == 0
        io << "main chunk"
      elsif global = @state.global_func_name(f)
        io << "function '" << global << '\''
      elsif f.is_a?(Closure)
        p = f.proto
        io << "function <" << ChunkId.format(p.source || UNKNOWN_SOURCE) << ':' << p.linedefined << '>'
      else
        io << '?'
      end
    end
  end
end
