module Lua
  module Bridge
    # Returns a Lua function that calls *proc* with its arguments converted
    # to the parameter types of *proc*.
    def self.function(proc : Proc) : Function
      NativeFunction.new(->(co : Coroutine) { invoke(co, proc) })
    end

    # Returns a Lua function that calls the first of *candidates*, procs for
    # the overloads of a method, whose arity is the argument count and whose
    # parameters accept the arguments; failing that, the first one with that
    # arity, or else the first with more parameters, reports the error.
    #
    # Unless *overloaded*, the candidates are the arities of a single
    # method with default arguments, ordered by arity, and are selected by
    # argument count only.
    def self.method(candidates : Tuple, overloaded : Bool) : Function
      NativeFunction.new(->(co : Coroutine) { dispatch(co, candidates, overloaded) })
    end

    # Returns a native procedure reading or writing a property through
    # *proc*: a reader takes the receiver, a writer the receiver and the
    # new value, named *name* in error messages.
    def self.accessor(proc : Proc(A, R), name : String) : Proc(Coroutine, Int32) forall A, R
      ->(co : Coroutine) { invoke(co, proc) }
    end

    # :ditto:
    def self.accessor(proc : Proc(A, V, R), name : String) : Proc(Coroutine, Int32) forall A, V, R
      ->(co : Coroutine) { assign(co, proc, name) }
    end

    # Calls the candidate selected for the arguments on the stack of *co*.
    private def self.dispatch(co : Coroutine, candidates : C, overloaded : Bool) : Int32 forall C
      count = co.arg_count
      if overloaded
        {% for i in 0...C.size %}
          candidate = candidates[{{ i }}]
          return invoke(co, candidate) if candidate.arity == count && accepts?(co, candidate)
        {% end %}
      end
      {% for i in 0...C.size %}
        candidate = candidates[{{ i }}]
        return invoke(co, candidate) if candidate.arity == count
      {% end %}
      {% for i in 0...C.size %}
        candidate = candidates[{{ i }}]
        return invoke(co, candidate) if candidate.arity > count
      {% end %}
      invoke(co, candidates.last)
    end

    # Returns whether the arguments on the stack of *co* convert to the
    # parameter types of *proc*.
    private def self.accepts?(co : Coroutine, proc : Proc(*T, R)) : Bool forall T, R
      {% for i in 0...T.size %}
        begin
          {{ T[i] }}.from_lua(co.arg({{ i + 1 }}), co.state)
        rescue ConversionError
          return false
        end
      {% end %}
      true
    end

    # Calls *proc* with the arguments on the stack of *co* and pushes its
    # results: none for `Nil`, one per element for a `Tuple`, otherwise one.
    private def self.invoke(co : Coroutine, proc : Proc(*T, R)) : Int32 forall T, R
      {% begin %}
        {% for i in 0...T.size %}
          arg{{ i }} = argument(co, {{ i + 1 }}, {{ T[i] }})
        {% end %}
        result = guard(co) { proc.call({% for i in 0...T.size %} arg{{ i }}, {% end %}) }
        {% if R == Nil || R == NoReturn %}
          0
        {% elsif R < Tuple %}
          co.check_stack({{ R.size }})
          result.each { |item| co.push item.to_lua(co.state) }
          {{ R.size }}
        {% else %}
          co.push result.to_lua(co.state)
          1
        {% end %}
      {% end %}
    end

    # Calls *proc* with the receiver and the value assigned on the stack of
    # *co*, as `__newindex` gets them.
    private def self.assign(co : Coroutine, proc : Proc(A, V, R), name : String) : Int32 forall A, V, R
      receiver = argument(co, 1, A)
      value = begin
        V.from_lua(co.arg(3), co.state)
      rescue ex : ConversionError
        co.error("bad value for field '#{name}' (#{ex.message})")
      end
      guard(co) { proc.call(receiver, value) }
      0
    end

    # Returns argument *n* of the call on *co* converted to *type*, raising
    # the standard Lua argument error when it does not convert.
    private def self.argument(co : Coroutine, n : Int32, type : T.class) : T forall T
      T.from_lua(co.arg(n), co.state)
    rescue ex : ConversionError
      if expected = ex.expected
        co.arg_type_error(n, expected)
      else
        co.arg_error(n, ex.message || "")
      end
    end

    # Runs the block, turning a Crystal exception into a Lua error with the
    # exception message.
    private def self.guard(co : Coroutine, &)
      yield
    rescue ex : RuntimeError | YieldUnwind | ThreadClosed
      raise ex
    rescue ex : Exception
      message = Str.new(ex.message || ex.class.name)
      co.state.host_failure = {message, ex}
      raise RuntimeError.new(message, cause: ex)
    end

    # Returns a proc calling the callable *value* through *state* with its
    # arguments converted with `to_lua` and the results converted to *R*.
    def self.proc(value : Value, state : State, type : Proc(*T, R).class) forall T, R
      function = callable(value)
      {% begin %}
        ->({% for i in 0...T.size %} arg{{ i }} : {{ T[i] }}, {% end %}) {
          results = state.call(function, {% for i in 0...T.size %} arg{{ i }}, {% end %})
          {% if R == Nil %}
            nil
          {% else %}
            results(results, state, R)
          {% end %}
        }
      {% end %}
    end
  end
end

struct Proc
  # Returns a new Lua function calling this proc.
  #
  # Arguments convert to the parameter types with `from_lua`; one that does
  # not convert raises a Lua error such as
  # `bad argument #1 to 'add' (number expected, got string)`. Missing
  # arguments are `nil` and extra arguments are ignored. A `Nil` result
  # returns nothing, a `Tuple` returns its elements as multiple results,
  # anything else one result converted with `to_lua`. An exception raised by
  # the proc becomes a Lua error whose message is the exception message.
  def to_lua(state : Lua::State) : Lua::Value
    Lua::Bridge.function(self)
  end

  # Returns a proc calling the Lua function (or value with a `__call`
  # metamethod) *value* in *state*.
  #
  # The proc converts its arguments with `to_lua` and the results of the
  # call to its return type, as `Lua::State#call` does with *as*. Raises
  # `Lua::ConversionError` if *value* is not callable.
  def self.from_lua(value : Lua::Value, state : Lua::State) : self
    Lua::Bridge.proc(value, state, self)
  end
end
