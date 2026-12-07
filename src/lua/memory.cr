{% unless flag?(:gc_none) %}
  lib LibGC
    fun get_total_bytes = GC_get_total_bytes : SizeT
  end
{% end %}

module Lua
  # Estimates the bytes taken by the objects reachable from a state, each
  # counted once. The estimate covers the Lua objects themselves: the
  # Crystal objects behind userdata and the native code of functions are
  # not counted.
  private class MemoryWalk
    private alias Item = Table | Str | Closure | NativeFunction | Userdata | Coroutine | Proto | UpVal

    @seen = Set(UInt64).new
    @pending = [] of Item
    @bytes = 0_i64

    # Returns the bytes reachable from *roots*.
    def self.measure(roots : Enumerable(Value)) : Int64
      walk = new
      roots.each { |v| walk.mark(v) }
      walk.run
    end

    def mark(v : Value | Proto | UpVal) : Nil
      case v
      when Item
        @pending << v if @seen.add?(v.object_id)
      end
    end

    def add(bytes : Int) : Nil
      @bytes += bytes
    end

    def run : Int64
      while item = @pending.pop?
        if item.is_a?(Str)
          add instance_sizeof(Str) + item.bytesize
        else
          item.measure(self)
        end
      end
      @bytes
    end
  end

  class Table
    protected def measure(walk : MemoryWalk) : Nil
      walk.add instance_sizeof(Table) + @asize.to_i64 * SLOT_SIZE
      walk.add node_count.to_i64 * sizeof(Node) unless @dummy
      walk.mark @metatable
      each do |k, v|
        walk.mark k
        walk.mark v
      end
    end
  end

  private class Closure
    protected def measure(walk : MemoryWalk) : Nil
      n = @proto.upvalues.size
      walk.add instance_sizeof(Closure) + n * sizeof(UpVal)
      walk.mark @proto
      n.times { |i| walk.mark @upvals[i] }
    end
  end

  private class NativeFunction
    protected def measure(walk : MemoryWalk) : Nil
      walk.add instance_sizeof(NativeFunction)
      @refs.try &.each { |v| walk.mark v }
    end
  end

  private class UpVal
    protected def measure(walk : MemoryWalk) : Nil
      walk.add instance_sizeof(UpVal)
      walk.mark get
    end
  end

  private class Proto
    protected def measure(walk : MemoryWalk) : Nil
      walk.add instance_sizeof(Proto) + code.size * sizeof(UInt32) + lineinfo.size +
               abslineinfo.size * sizeof(AbsLineInfo) + k.size * sizeof(Value) +
               @p.size * sizeof(Proto) + upvalues.size * (sizeof(UpvalDesc) + instance_sizeof(UpvalDesc)) +
               locvars.size * (sizeof(LocVar) + instance_sizeof(LocVar))
      walk.mark source
      k.each { |v| walk.mark v }
      @p.each { |f| walk.mark f }
      upvalues.each { |u| walk.mark u.name }
      locvars.each { |l| walk.mark l.varname }
    end
  end

  class Userdata
    protected def measure(walk : MemoryWalk) : Nil
      walk.add instance_sizeof(Userdata)
      walk.mark @metatable
    end
  end

  class Coroutine
    protected def measure(walk : MemoryWalk) : Nil
      walk.add instance_sizeof(Coroutine) + (@stack_size + EXTRA_STACK).to_i64 * sizeof(Value)
      ci = @base_ci
      while ci
        walk.add instance_sizeof(CallInfo)
        ci = ci.next
      end
      @top.times { |i| walk.mark @stack[i] }
      walk.mark hook_function
    end
  end

  class State
    private MEMORY_LIMIT_MESSAGE = "memory limit exceeded"

    # Returns the maximum memory, in bytes, the values of the state may
    # take, or `nil` for no limit.
    getter memory_limit : Int64? = nil
    # Allocation total of the process at which the next check measures the
    # state again.
    @memory_check_at = 0_u64

    # Limits the memory the values of the state may take to *limit* bytes;
    # `nil` removes the limit.
    #
    # Unlike `#instruction_limit` and `#time_limit`, the limit covers
    # everything the state holds, including values set from Crystal, not
    # what one call does. The size is an estimate of the Lua values; the
    # Crystal objects behind userdata are not counted. A `#call` or `#eval`
    # during which the state grows past the limit raises `LimitError`. The
    # state is measured from time to time, not on every allocation, so it
    # can exceed the limit by up to an eighth before the error.
    def memory_limit=(limit : Int) : Int
      @memory_limit = limit.to_i64
      @memory_check_at = 0_u64
      limit
    end

    # :ditto:
    def memory_limit=(limit : Nil) : Nil
      @memory_limit = nil
    end

    # Returns the estimated bytes of the values reachable from the state.
    protected def memory_in_use : Int64
      MemoryWalk.measure(memory_roots)
    end

    private def memory_roots : Array(Value)
      roots = [@globals, @loaded, @registry, main] of Value
      @type_metatables.each { |t| roots << t }
      @exposed_metatables.each_value { |t| roots << t }
      roots
    end

    # Raises an error in *co* when the state, with *extra* bytes about to be
    # allocated or held outside Lua values, exceeds `#memory_limit`.
    #
    # The state is measured again only once the process has allocated what
    # the limit left free at the last measurement, but at least an eighth
    # of the limit, so that measurements near the limit stay amortized; a
    # state can therefore exceed the limit by up to an eighth of it.
    protected def check_memory(co : Coroutine, extra : Int = 0) : Nil
      limit = @memory_limit || return
      return if allocated &+ extra.to_u64 < @memory_check_at
      used = memory_in_use + extra
      if used > limit
        @memory_check_at = 0_u64
        @limit_hit = MEMORY_LIMIT_MESSAGE
        co.run_error(MEMORY_LIMIT_MESSAGE)
      end
      {% unless flag?(:gc_none) %}
        @memory_check_at = allocated &+ Math.max(limit - used, limit // 8).to_u64
      {% end %}
    end

    # Returns the bytes the process has allocated since it started; `0`
    # without a garbage collector, where every check measures.
    private def allocated : UInt64
      {% if flag?(:gc_none) %}
        0_u64
      {% else %}
        LibGC.get_total_bytes.to_u64
      {% end %}
    end
  end
end
