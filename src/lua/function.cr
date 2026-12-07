module Lua
  # A Lua function value: a function written in Lua or a native function.
  abstract class Function
    def inspect(io : IO) : Nil
      io << "function: 0x"
      object_id.to_s(io, 16)
    end

    def to_s(io : IO) : Nil
      inspect(io)
    end
  end

  # Body of a native function: receives the running coroutine with the
  # arguments on its stack, pushes its results and returns how many it pushed.
  private alias NativeProc = Proc(Coroutine, Int32)

  # Continuation of a native function that called Lua code which yielded or
  # failed ('lua_KFunction'): receives the coroutine, the status of the call
  # and the context value given at the call.
  private alias Continuation = Proc(Coroutine, Status, Int64, Int32)

  # A function written in Lua ('LClosure').
  private class Closure < Function
    getter proto : Proto
    getter upvals : Pointer(UpVal)

    def initialize(@proto : Proto)
      n = @proto.upvalues.size
      @upvals = n > 0 ? Pointer(UpVal).malloc(n) { UpVal::DETACHED } : Pointer(UpVal).null
    end
  end

  # A function implemented in Crystal ('CClosure').
  private class NativeFunction < Function
    getter body : NativeProc
    # Lua values the body captured, which keep them reachable for
    # `State#memory_limit` as the upvalues of a 'CClosure' would.
    @refs : Array(Value)?

    def initialize(@body : NativeProc, @refs : Array(Value)? = nil)
    end
  end

  # A variable captured by a closure. While open it aliases a slot of a
  # coroutine stack; once closed it holds its own value.
  private class UpVal
    # Placeholder for upvalue slots of a closure under construction.
    DETACHED = new

    @value : Value = nil
    # Current location of the value: a stack slot or `@value`.
    @v : Pointer(Value)
    # Stack index of the slot while open.
    getter level : Int32 = -1
    # Next open upvalue of the same coroutine, at a lower level.
    property next : UpVal? = nil
    # Identity of the upvalue returned by `debug.upvalueid`.
    getter(id : Userdata) { Userdata.new }

    def initialize
      @v = pointerof(@value)
    end

    def initialize(stack : Pointer(Value), @level : Int32)
      @v = stack + @level
    end

    @[AlwaysInline]
    def get : Value
      @v.value
    end

    @[AlwaysInline]
    def set(value : Value) : Nil
      @v.value = value
    end

    def open? : Bool
      @v != pointerof(@value)
    end

    # Points the open upvalue into the reallocated *stack*.
    def relocate(stack : Pointer(Value)) : Nil
      @v = stack + @level
    end

    # Copies the stack value into the upvalue ('luaF_closeupval').
    def close : Nil
      @value = @v.value
      @v = pointerof(@value)
    end
  end

  # A host object exposed to Lua: a full userdata with an optional metatable.
  class Userdata
    # The wrapped object; the collector scans this ivar, so it stays alive.
    @object : Void*

    # Returns the metatable of the userdata, or `nil`.
    property metatable : Table?

    # Creates a userdata wrapping *object*.
    def initialize(object : Reference? = nil, @metatable : Table? = nil)
      @object = object ? object.as(Void*) : Pointer(Void).null
    end

    # Returns the wrapped object if it is a *type*, or `nil` otherwise.
    def object?(type : T.class) : T? forall T
      {% if T < Reference %}
        # Through the union, `as?` checks the type of the object at run time.
        @object.as(T | Unrelated).as?(T) unless @object.null?
      {% end %}
    end

    # A class no object passed to `object?` can be an instance of.
    private class Unrelated
    end

    def inspect(io : IO) : Nil
      io << "userdata: 0x"
      object_id.to_s(io, 16)
    end

    def to_s(io : IO) : Nil
      inspect(io)
    end
  end
end
