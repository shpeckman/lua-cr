{% unless flag?(:gc_none) %}
  lib LibGC
    fun get_total_bytes = GC_get_total_bytes : SizeT
  end
{% end %}

module Lua
  # Mark that the traversals of `Collector` leave on the objects they reach.
  private module Collectable
    @gc_epoch = 0_u32

    # Marks the object as reached by the traversal *epoch*; returns whether
    # it was not marked yet.
    protected def gc_mark(epoch : UInt32) : Bool
      return false if @gc_epoch == epoch
      @gc_epoch = epoch
      true
    end

    protected def gc_marked?(epoch : UInt32) : Bool
      @gc_epoch == epoch
    end
  end

  # Traverses the objects reachable from a state, estimating the bytes they
  # take. A collection also gives weak tables their meaning and finds the
  # objects to finalize ('atomic' of lgc.c); Crystal's collector frees the
  # memory once nothing references it.
  #
  # The estimate covers the Lua objects themselves: the Crystal objects
  # behind userdata and the native code of functions are not counted.
  private class Collector
    private alias Item = Table | Closure | NativeFunction | Userdata | Coroutine | Proto | UpVal

    @@epoch = 0_u32

    # Whether weak tables hold their references weakly; a measurement counts
    # every reference.
    getter? weak : Bool
    getter bytes = 0_i64
    @epoch : UInt32
    @pending = [] of Item
    # Weak tables found by a collection: with weak values only ('weak'),
    # weak keys only ('ephemeron') and both ('allweak').
    @weak_values = [] of Table
    @ephemerons = [] of Table
    @all_weak = [] of Table

    private def initialize(@weak : Bool)
      @@epoch &+= 1
      @@epoch = 1_u32 if @@epoch == 0
      @epoch = @@epoch
    end

    # Returns the bytes reachable from *roots*, counting weak references.
    def self.measure(roots : Enumerable(Value)) : Int64
      walk = new(weak: false)
      roots.each { |v| walk.mark(v) }
      walk.propagate
      walk.bytes
    end

    # Collects the objects unreachable from *roots*: clears them from weak
    # tables and moves those of *finobj* to the end of *tobefnz*, newest
    # first, keeping them and what they reach alive for their finalizers.
    # Returns the bytes reachable afterwards.
    def self.collect(roots : Enumerable(Value), finobj : Array(Table | Userdata), tobefnz : Deque(Table | Userdata)) : Int64
      walk = new(weak: true)
      roots.each { |v| walk.mark(v) }
      walk.converge
      walk.clear_values(0, 0)
      weak_values, all_weak = walk.weak_counts
      finobj.reverse_each { |o| tobefnz << o unless o.gc_marked?(walk.epoch) }
      finobj.select! &.gc_marked?(walk.epoch)
      tobefnz.each { |o| walk.mark(o) }
      walk.converge
      walk.clear_keys
      walk.clear_values(weak_values, all_weak)
      walk.bytes
    end

    protected getter epoch : UInt32

    protected def add(bytes : Int) : Nil
      @bytes += bytes
    end

    # Marks *v* for traversal; returns whether it is an object that was not
    # marked yet. Strings are counted at once: they reference nothing.
    protected def mark(v : Value | Proto | UpVal) : Bool
      case v
      when Str
        add instance_sizeof(Str) + v.bytesize if v.gc_mark(@epoch)
        false
      when Item
        return false unless v.gc_mark(@epoch)
        @pending << v
        true
      else
        false
      end
    end

    # Returns whether *v* is an object no strong reference reached, which
    # weak tables drop. Strings are values, never dropped, and so are
    # functions that capture nothing ('iscleared').
    protected def cleared?(v : Value) : Bool
      case v
      when Str
        mark(v)
        false
      when NativeFunction
        !v.light? && !v.gc_marked?(@epoch)
      when Table, Closure, Userdata, Coroutine
        !v.gc_marked?(@epoch)
      else
        false
      end
    end

    protected def weak_value_table(t : Table) : Nil
      @weak_values << t
    end

    protected def ephemeron_table(t : Table) : Nil
      @ephemerons << t
    end

    protected def all_weak_table(t : Table) : Nil
      @all_weak << t
    end

    protected def weak_counts : {Int32, Int32}
      {@weak_values.size, @all_weak.size}
    end

    # Traverses the marked objects until none is pending.
    protected def propagate : Nil
      while item = @pending.pop?
        item.trace(self)
      end
    end

    # Propagates marks, then marks the values of weak-key entries whose keys
    # are marked, until nothing more gets marked ('convergeephemerons').
    protected def converge : Nil
      loop do
        propagate
        changed = false
        @ephemerons.each { |t| changed = true if t.mark_ephemeron(self) }
        break unless changed
      end
    end

    # Clears unreached values from the weak-value tables found after the
    # first *weak_values* and *all_weak* ('clearbyvalues').
    protected def clear_values(weak_values : Int32, all_weak : Int32) : Nil
      (weak_values...@weak_values.size).each { |i| @weak_values[i].clear_by_values(self) }
      (all_weak...@all_weak.size).each { |i| @all_weak[i].clear_by_values(self) }
    end

    # Clears the entries with unreached keys from the weak-key tables
    # ('clearbykeys').
    protected def clear_keys : Nil
      @ephemerons.each &.clear_by_keys(self)
      @all_weak.each &.clear_by_keys(self)
    end
  end

  class Str
    include Collectable
  end

  abstract class Function
    include Collectable
  end

  class Table
    include Collectable

    # Whether the table waits in the list of objects to finalize.
    protected property? to_finalize : Bool = false

    protected def trace(walk : Collector) : Nil
      walk.add instance_sizeof(Table) + @asize.to_i64 * SLOT_SIZE
      walk.add node_count.to_i64 * sizeof(Node) unless @dummy
      walk.mark @metatable
      weak_keys, weak_values = walk.weak? ? weak_mode : {false, false}
      if weak_keys && weak_values
        walk.all_weak_table(self)
      elsif weak_values
        each_node { |n| walk.mark n.key }
        walk.weak_value_table(self)
      elsif weak_keys
        @asize.times { |i| walk.mark arr_get(i) unless arr_empty?(i) }
        mark_ephemeron(walk)
        walk.ephemeron_table(self)
      else
        each do |k, v|
          walk.mark k
          walk.mark v
        end
      end
    end

    # Marks the values of the hash entries whose keys are reached; returns
    # whether it marked any ('traverseephemeron').
    protected def mark_ephemeron(walk : Collector) : Bool
      marked = false
      each_node do |n|
        marked = true if !walk.cleared?(n.key) && walk.mark(n.val)
      end
      marked
    end

    # Empties the entries whose values are unreached.
    protected def clear_by_values(walk : Collector) : Nil
      @asize.times { |i| arr_set(i, nil) if !arr_empty?(i) && walk.cleared?(arr_get(i)) }
      node_count.times do |j|
        n = @nodes + j
        n.value.val = nil if !n.value.val.nil? && walk.cleared?(n.value.val)
      end
    end

    # Empties the entries whose keys are unreached.
    protected def clear_by_keys(walk : Collector) : Nil
      node_count.times do |j|
        n = @nodes + j
        n.value.val = nil if !n.value.val.nil? && walk.cleared?(n.value.key)
      end
    end

    # Returns whether the keys and the values of the table are weak, from
    # the `__mode` field of its metatable.
    private def weak_mode : {Bool, Bool}
      mode = @metatable.try &.tm(TM::MODE)
      return {false, false} unless mode.is_a?(Str)
      bytes = mode.to_slice
      {bytes.includes?('k'.ord.to_u8), bytes.includes?('v'.ord.to_u8)}
    end

    # Yields each node of the hash part that holds an entry.
    private def each_node(& : Node ->) : Nil
      node_count.times do |j|
        n = @nodes[j]
        yield n unless n.val.nil?
      end
    end
  end

  private class Closure
    protected def trace(walk : Collector) : Nil
      n = @proto.upvalues.size
      walk.add instance_sizeof(Closure) + n * sizeof(UpVal)
      walk.mark @proto
      n.times { |i| walk.mark @upvals[i] }
    end
  end

  private class NativeFunction
    # Whether the function captures no Lua values: like a light C function,
    # weak tables never drop it.
    protected def light? : Bool
      @refs.nil?
    end

    protected def trace(walk : Collector) : Nil
      walk.add instance_sizeof(NativeFunction)
      @refs.try &.each { |v| walk.mark v }
    end
  end

  private class UpVal
    include Collectable

    protected def trace(walk : Collector) : Nil
      walk.add instance_sizeof(UpVal)
      walk.mark get
    end
  end

  private class Proto
    include Collectable

    protected def trace(walk : Collector) : Nil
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
    include Collectable

    # Whether the userdata waits in the list of objects to finalize.
    protected property? to_finalize : Bool = false

    protected def trace(walk : Collector) : Nil
      walk.add instance_sizeof(Userdata)
      walk.mark @metatable
    end
  end

  class Coroutine
    include Collectable

    protected def trace(walk : Collector) : Nil
      @top.times { |i| walk.mark @stack[i] }
      walk.mark hook_function
      if walk.weak?
        # A collection frees the unused part of the stack and the cached
        # call records, as 'traversethread' does.
        shrink_stack
        (@top...@stack_size + EXTRA_STACK).each { |i| @stack[i] = nil }
      end
      walk.add instance_sizeof(Coroutine) + (@stack_size + EXTRA_STACK).to_i64 * sizeof(Value)
      ci = @base_ci
      while ci
        walk.add instance_sizeof(CallInfo)
        ci = ci.next
      end
    end
  end

  class State
    # Defaults of the collector parameters `collectgarbage("param")` reads
    # and sets: minormul, majorminor, minormajor, pause, stepmul, stepsize.
    private GC_DEFAULTS = {20, 50, 70, 250, 200, 200 * 48}
    private GC_PAUSE    = 3
    private GC_STEPSIZE = 5
    # Least number of bytes allocated between two automatic collections.
    private GC_MIN_DEBT = 1_i64 << 20
    # Allocation sites passed between two reads of the allocation total.
    private GC_CHECK_INTERVAL = 64

    protected property? gc_stopped : Bool = false
    protected property? gc_generational : Bool = false
    # Whether a `__gc` metamethod is running, during which no collection
    # starts and `collectgarbage` fails ('GCSTPGC').
    protected getter? gc_finalizing : Bool = false
    @gc_params = StaticArray(UInt8, 6).new { |i| State.code_param(GC_DEFAULTS[i].to_u32) }
    # Objects whose metatable had a `__gc` field when set, oldest first
    # ('finobj'), and those found unreachable, in finalization order
    # ('tobefnz').
    @gc_finobj = [] of Table | Userdata
    @gc_tobefnz = Deque(Table | Userdata).new
    # Bytes reachable at the last collection.
    @gc_live = 0_i64
    # Allocation total of the process after the last collection, and at
    # which the next automatic collection starts.
    @gc_base : UInt64 = State.allocated
    @gc_threshold : UInt64 = State.allocated &+ GC_MIN_DEBT
    # Work `collectgarbage("step")` accumulated toward a collection.
    @gc_credit = 0_i64
    @gc_countdown = GC_CHECK_INTERVAL

    # Returns collector parameter *index* and sets it to *value* unless
    # negative (`LUA_GCPARAM`).
    protected def gc_param(index : Int32, value : Int64) : Int64
      old = State.apply_param(@gc_params[index], 100_i64)
      @gc_params[index] = State.code_param(value.to_u32!) if value >= 0
      old
    end

    # Bytes allocated since the last collection that `#gc_count` leaves
    # out. The process-wide counter takes small objects in batches, a
    # free-list refill of up to some kilobytes at a time, so a single small
    # allocation could otherwise add kilobytes to the count.
    private GC_COUNT_SLACK = 4096_i64

    # Returns the kilobytes in use: the bytes reachable at the last
    # collection plus those allocated since (`LUA_GCCOUNT`).
    protected def gc_count : Float64
      since = (State.allocated &- @gc_base).to_i64! - GC_COUNT_SLACK
      (@gc_live + Math.max(since, 0_i64)) / 1024
    end

    # Runs the block, leaving what it allocates out of `#gc_count` and of
    # the debt toward the next collection: memory the host takes for
    # itself, such as an engine's compiler.
    protected def gc_uncounted(&)
      before = State.allocated
      begin
        yield
      ensure
        taken = State.allocated &- before
        @gc_base &+= taken
        @gc_threshold &+= taken
      end
    end

    # Counts an allocation site; returns whether `#gc_check` is due.
    @[AlwaysInline]
    protected def gc_tick? : Bool
      (@gc_countdown -= 1) <= 0
    end

    # Collects garbage in *co*, whose stack top bounds its live values,
    # once the process allocated enough since the last collection
    # ('luaC_condGC').
    protected def gc_check(co : Coroutine) : Nil
      @gc_countdown = GC_CHECK_INTERVAL
      return if @gc_stopped || @gc_finalizing || State.allocated < @gc_threshold
      collect_garbage(co)
    end

    # Adds *n* bytes of collector work, a basic step when *n* is not
    # positive, and collects once the work covers the bytes in use; in
    # generational mode every step collects, as a minor collection would.
    # Returns whether it collected (`LUA_GCSTEP`). Works even when stopped.
    protected def gc_step(co : Coroutine, n : Int64) : Bool
      unless @gc_generational
        work = n > 0 ? n : State.apply_param(@gc_params[GC_STEPSIZE], 100_i64)
        @gc_credit = work > Int64::MAX - @gc_credit ? Int64::MAX : @gc_credit + work
        return false if @gc_credit < @gc_live && State.allocated < @gc_threshold
      end
      collect_garbage(co)
      true
    end

    # Runs a full collection, then calls the pending finalizers in *co*
    # ('luaC_fullgc').
    protected def collect_garbage(co : Coroutine) : Nil
      @gc_live = Collector.collect(gc_roots << co, @gc_finobj, @gc_tobefnz)
      @gc_credit = 0_i64
      @gc_base = State.allocated
      debt = Math.max(State.apply_param(@gc_params[GC_PAUSE], @gc_live) - @gc_live, GC_MIN_DEBT)
      @gc_threshold = @gc_base &+ debt.to_u64
      run_finalizers(co)
    end

    # Marks *o* for finalization when its new metatable *mt* has a `__gc`
    # field ('luaC_checkfinalizer').
    protected def check_finalizer(o : Table | Userdata, mt : Table?) : Nil
      return if mt.nil? || o.to_finalize? || mt.tm(TM::GC).nil?
      o.to_finalize = true
      @gc_finobj << o
    end

    # Returns the estimated bytes of the values reachable from the state.
    protected def memory_in_use : Int64
      roots = gc_roots
      @gc_tobefnz.each { |o| roots << o }
      Collector.measure(roots)
    end

    private def gc_roots : Array(Value)
      roots = [@globals, @loaded, @registry, main] of Value
      @type_metatables.each { |t| roots << t }
      @exposed_metatables.each_value { |t| roots << t }
      roots
    end

    # Calls the finalizers of the objects found unreachable, unless a limit
    # stopped the call ('callallpendingfinalizers').
    private def run_finalizers(co : Coroutine) : Nil
      while @limit_hit.nil? && (o = @gc_tobefnz.shift?)
        o.to_finalize = false
        call_finalizer(co, o)
      end
    end

    # Calls the `__gc` metamethod of *o* in protected mode, without hooks;
    # an error becomes a warning ('GCTM').
    private def call_finalizer(co : Coroutine, o : Table | Userdata) : Nil
      tm = co.tm_by_obj(o, TM::GC)
      return if tm.nil?
      top = co.top
      ci = co.ci
      allowhook = co.allowhook
      co.allowhook = false
      @gc_finalizing = true
      co.push tm
      co.push o
      ci.callstatus |= CIST::FIN
      status = co.pcall(top, 0) { co.call_noyield(top, 0) }
      ci.callstatus &= ~CIST::FIN
      co.allowhook = allowhook
      @gc_finalizing = false
      return if status.ok?
      error = co[top]
      warn(Str.new("error in __gc ("), true)
      warn(error.is_a?(Str) ? error : Str.new("error object is not a string"), true)
      warn(Str.new(")"), false)
      co.top = top
    end

    # Returns the bytes the process has allocated since it started; `0`
    # without a garbage collector.
    protected def self.allocated : UInt64
      {% if flag?(:gc_none) %}
        0_u64
      {% else %}
        LibGC.get_total_bytes.to_u64
      {% end %}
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
      limits_changed(MEMORY_LIMIT_MESSAGE)
      limit
    end

    # :ditto:
    def memory_limit=(limit : Nil) : Nil
      @memory_limit = nil
      limits_changed(MEMORY_LIMIT_MESSAGE)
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
