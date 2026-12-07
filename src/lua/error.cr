module Lua
  # Base class of every error the shard raises.
  class Error < Exception
    # Errors raised by Lua code share one Crystal call stack: capturing the
    # stack on every Lua error would make `pcall` loops slow.
    private SHARED_CALLSTACK = Exception::CallStack.new

    protected def preset_callstack : Nil
      self.callstack ||= SHARED_CALLSTACK
    end
  end

  # Raised when Lua source code does not compile.
  class SyntaxError < Error
    def initialize(message : String)
      super(message)
      preset_callstack
    end
  end

  # Raised when running Lua code fails.
  #
  # `#value` is the error object Lua code raised (usually a string);
  # `#message` is its string form. `#traceback` holds the Lua stack traceback
  # when one was recorded.
  class RuntimeError < Error
    getter value : Value
    getter traceback : String?

    # Kind of failure: a run-time error or an error inside a message handler.
    protected getter status : Status = Status::ERRRUN
    # Whether the message handler already ran where the error was raised,
    # before a call from Crystal passed the error on.
    protected getter? handled = false

    def initialize(@value : Value, @traceback : String? = nil, cause : Exception? = nil)
      super(RuntimeError.describe(@value), cause)
      preset_callstack
    end

    protected def initialize(@value : Value, @status : Status, @traceback : String? = nil, cause : Exception? = nil, @handled : Bool = false)
      super(RuntimeError.describe(@value), cause)
      preset_callstack
    end

    protected def traceback=(@traceback : String?) : Nil
    end

    # Returns the message shown for the error object *value*.
    protected def self.describe(value : Value) : String
      case value
      when Str            then value.to_s
      when Int64, Float64 then Numbers.to_s(value)
      else                     "(error object is a #{Values.type_name(value)} value)"
      end
    end
  end

  # Raised when Lua code exceeds `State#instruction_limit`,
  # `State#time_limit` or `State#memory_limit`.
  class LimitError < RuntimeError
  end

  # Raised when Lua code calls `os.exit`, which `pcall` in Lua cannot
  # catch; `#code` is the exit status it asked for.
  class ExitError < RuntimeError
    getter code : Int32

    protected def initialize(@code : Int32, message : Str, traceback : String?, handled : Bool)
      super(message, Status::ERRRUN, traceback, handled: handled)
    end
  end

  # Unwinds native frames when a coroutine yields across them.
  private class YieldUnwind < Exception
    INSTANCE = new.tap(&.callstack=(Exception::CallStack.new))
  end

  # Unwinds a coroutine that closed itself up to its `Coroutine#resume`,
  # skipping every protected call in between ('luaD_throwbaselevel').
  private class ThreadClosed < Exception
    getter status : Status

    def initialize(@status : Status)
      super()
      self.callstack = Exception::CallStack.new
    end
  end
end
