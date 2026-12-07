module Lua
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

    # Raises an error in *co* when the state, with *extra* bytes about to be
    # allocated or held outside Lua values, exceeds `#memory_limit`.
    #
    # The state is measured again only once the process has allocated what
    # the limit left free at the last measurement, but at least an eighth
    # of the limit, so that measurements near the limit stay amortized; a
    # state can therefore exceed the limit by up to an eighth of it.
    protected def check_memory(co : Coroutine, extra : Int = 0) : Nil
      limit = @memory_limit || return
      return if State.allocated &+ extra.to_u64 < @memory_check_at
      used = memory_in_use + extra
      if used > limit
        @memory_check_at = 0_u64
        @limit_hit = MEMORY_LIMIT_MESSAGE
        co.run_error(MEMORY_LIMIT_MESSAGE)
      end
      {% unless flag?(:gc_none) %}
        @memory_check_at = State.allocated &+ Math.max(limit - used, limit // 8).to_u64
      {% end %}
    end
  end
end
