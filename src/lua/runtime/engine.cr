module Lua
  # :nodoc:
  # Extension point for a second execution tier, such as a JIT compiler.
  # A state with an engine (`State#engine`) hands every Lua call to
  # `#run` when it starts, when a call it made returns to it, when a
  # numeric `for` loop starts and at a backward jump, unless hooks or
  # execution limits are active. `Proto#engine_skip` makes the interpreter
  # skip the engine for some calls, returns and backward jumps, or for a
  # prototype altogether.
  #
  # The engine may run any number of instructions of *ci*, the running
  # call, with the same effects as the interpreter, and must leave
  # `CallInfo#savedpc` at the next instruction. `Coroutine#execute_step`
  # runs one instruction exactly as the interpreter does.
  abstract class Engine
    # `#run`: let the interpreter go on at the saved pc;
    # `Coroutine#execute_step`: the call goes on at its saved pc.
    NEXT = 0
    # The running call changed to `Coroutine#ci` (a call or a return).
    SWITCH = 1
    # The execution `Coroutine#execute` runs ended with a return.
    RETURN = 2
    # The execution ended with a yield.
    YIELD = 3

    # Runs the Lua call *ci* of *co*; returns one of the constants above.
    abstract def run(co : Coroutine, ci : CallInfo) : Int32
  end
end
