require "json"
require "option_parser"
require "../src/lua-cr"

{% if flag?(:gc_none) %}
  module GC
    # Crystal 1.23's execution contexts pass a thread handle here, which
    # gc/none.cr does not accept. Like its overload, does nothing.
    def self.set_stackbottom(thread_handle : Void*, stack_bottom : Void*) : Nil
    end
  end
{% else %}
  lib LibGC
    fun start_performance_measurement = GC_start_performance_measurement : Void
    fun get_full_gc_total_time = GC_get_full_gc_total_time : LibC::ULong
  end
{% end %}

# Benchmark runner: measures lua-cr, the reference interpreters and memory
# per value kind; compares result files. `bench --help` lists the commands.
module Bench
  # Workers built from a copy of the sources get the root of the checkout
  # from the runner, so they read the benchmarks of the checkout.
  ROOT       = ENV["BENCH_ROOT"]? || File.expand_path("..", __DIR__)
  LUA_DIR    = File.join(ROOT, "bench", "lua")
  AWFY_DIR   = File.join(ROOT, ".bench", "awfy")
  DRIVER     = File.join(ROOT, "bench", "driver.lua")
  SIZES      = File.join(ROOT, "bench", "sizes.lua")
  REF_FILE   = File.join(ROOT, ".bench", "ref.json")
  REFERENCES = {"lua", "luajit"}
  LUA_CR     = "lua-cr"

  # Smallest relative change `compare` reports as a difference.
  MIN_NOISE = 0.03

  enum Kind
    Lua
    Embed
  end

  # A benchmark: a Lua module run by bench/driver.lua (*kind* Lua) or a
  # Crystal job from `EMBED`, run with *inner* inner iterations.
  record Entry, name : String, group : String, inner : Int32, kind : Kind = Kind::Lua,
    iterations : Int32 = 10, warmup : Int32 = 2 do
    def module_name : String
      group == "awfy" ? name.downcase : name
    end
  end

  # Inner iterations aim at about 50 ms per iteration on Lua 5.5.1 (on
  # lua-cr for the embedding benchmarks). Sizes of CD, Havlak, Mandelbrot,
  # NBody and the game benchmarks are those with known results; Havlak
  # (2.5 s) and NBody (0.5 s) have no smaller ones.
  SUITE = [
    Entry.new("DeltaBlue", "awfy", 2000),
    Entry.new("Richards", "awfy", 3),
    Entry.new("Json", "awfy", 10),
    Entry.new("CD", "awfy", 10),
    Entry.new("Havlak", "awfy", 1, iterations: 3, warmup: 1),
    Entry.new("Bounce", "awfy", 150),
    Entry.new("List", "awfy", 200),
    Entry.new("Mandelbrot", "awfy", 220),
    Entry.new("NBody", "awfy", 250_000, iterations: 5, warmup: 1),
    Entry.new("Permute", "awfy", 100),
    Entry.new("Queens", "awfy", 150),
    Entry.new("Sieve", "awfy", 400),
    Entry.new("Storage", "awfy", 60),
    Entry.new("Towers", "awfy", 50),
    Entry.new("binary_trees", "game", 12),
    Entry.new("fannkuch_redux", "game", 9),
    Entry.new("spectral_norm", "game", 200),
    Entry.new("fasta", "game", 25_000),
    Entry.new("k_nucleotide", "game", 1),
    Entry.new("compile", "micro", 60),
    Entry.new("dump_load", "micro", 200),
    Entry.new("patterns", "micro", 25),
    Entry.new("strings", "micro", 60),
    Entry.new("coroutines", "micro", 80),
    Entry.new("protected_calls", "micro", 10),
    Entry.new("metamethods", "micro", 70),
    Entry.new("calls", "micro", 100),
    Entry.new("tables", "micro", 70),
    Entry.new("call", "embed", 700_000, Kind::Embed),
    Entry.new("call_as", "embed", 700_000, Kind::Embed),
    Entry.new("eval", "embed", 50_000, Kind::Embed),
    Entry.new("proc", "embed", 2_000_000, Kind::Embed),
    Entry.new("method", "embed", 1_000_000, Kind::Embed),
    Entry.new("field", "embed", 1_000_000, Kind::Embed),
    Entry.new("convert", "embed", 125_000, Kind::Embed),
    Entry.new("table_api", "embed", 3_000_000, Kind::Embed),
  ]

  @[Lua::Expose]
  class Point
    property x : Float64
    property y : Float64

    def initialize(@x : Float64, @y : Float64)
    end

    def length : Float64
      Math.sqrt(x * x + y * y)
    end
  end

  alias Job = Proc(Int32, Bool)

  # Embedding benchmarks: each sets up a state and returns a job that runs
  # *n* inner iterations and tells whether the results were right.
  EMBED = {
    "call" => ->(lua : Lua::State) {
      fn = lua.load("local a, b = ... return a + b")
      Job.new { |n| (1..n).all? { lua.call(fn, 1, 2).first? == 3_i64 } }
    },
    "call_as" => ->(lua : Lua::State) {
      fn = lua.load("local a, b = ... return a + b")
      Job.new { |n| (1..n).all? { lua.call(fn, 1, 2, as: Int64) == 3 } }
    },
    "eval" => ->(lua : Lua::State) {
      Job.new { |n| (1..n).all? { lua.eval("return 1 + 1") == 2_i64 } }
    },
    "proc" => ->(lua : Lua::State) {
      lua["add"] = ->(a : Int64, b : Int64) { a + b }
      fn = lua.load("local s = 0 for _ = 1, ... do s = add(s, 1) end return s")
      Job.new { |n| lua.call(fn, n, as: Int64) == n }
    },
    "method" => ->(lua : Lua::State) {
      lua["p"] = Point.new(3.0, 4.0)
      fn = lua.load("local s = 0 for _ = 1, ... do s = s + p:length() end return s")
      Job.new { |n| lua.call(fn, n, as: Float64) == 5.0 * n }
    },
    "field" => ->(lua : Lua::State) {
      point = Point.new(0.0, 0.0)
      lua["p"] = point
      fn = lua.load("for _ = 1, ... do p.x = p.x + 1 end return p.x")
      Job.new { |n| point.x = 0.0; lua.call(fn, n, as: Float64) == n }
    },
    "convert" => ->(lua : Lua::State) {
      lua.eval("data = {} for i = 1, 100 do data[i] = i end")
      Job.new { |n| (1..n).all? { lua["data", as: Array(Int64)].size == 100 } }
    },
    "table_api" => ->(_lua : Lua::State) {
      Job.new do |n|
        table = Lua::Table.new
        n.times { |i| table[i.to_i64 + 1] = i.to_i64 }
        sum = 0_i64
        n.times { |i| sum += table[i.to_i64 + 1].as(Int64) }
        sum == n.to_i64 * (n - 1) // 2
      end
    },
  } of String => Proc(Lua::State, Job)

  # GC figures of one worker process: bytes allocated, collections and
  # milliseconds of full collections per measured iteration, the Crystal
  # heap size at the end and the bytes Lua still reaches after a full
  # collection (`collectgarbage("count")`).
  struct Extra
    include JSON::Serializable

    getter alloc_bytes : Float64
    getter gcs : Float64
    getter gc_ms : Float64
    getter heap_bytes : Float64
    getter live_bytes : Float64

    def initialize(@alloc_bytes, @gcs, @gc_ms, @heap_bytes, @live_bytes)
    end
  end

  # Results of one benchmark on one interpreter, over all its processes.
  # The GC figures are medians over the processes, `heap_bytes` the largest
  # heap; references have none.
  struct Stats
    include JSON::Serializable

    getter median_us : Float64
    getter min_us : Float64
    getter mad_us : Float64
    getter samples : Int32
    getter alloc_bytes : Float64?
    getter gcs : Float64?
    getter gc_ms : Float64?
    getter heap_bytes : Float64?
    getter live_bytes : Float64?

    def initialize(times : Array(Float64), extras : Array(Extra))
      @median_us = Bench.median(times)
      @min_us = times.min
      @mad_us = Bench.median(times.map { |t| (t - @median_us).abs })
      @samples = times.size
      unless extras.empty?
        @alloc_bytes = Bench.median(extras.map(&.alloc_bytes))
        @gcs = Bench.median(extras.map(&.gcs))
        @gc_ms = Bench.median(extras.map(&.gc_ms))
        @heap_bytes = extras.max_of(&.heap_bytes)
        @live_bytes = Bench.median(extras.map(&.live_bytes))
      end
    end

    # Spread of the samples relative to the median.
    def noise : Float64
      mad_us / median_us
    end
  end

  struct Env
    include JSON::Serializable

    getter version : String
    getter commit : String
    getter? dirty : Bool
    getter date : String
    getter crystal : String
    getter cpu : String
    getter pinned_cpu : Int32?
    getter gc_initial_heap_size : String?
    getter gc_markers : String?
    # Builds of lua-cr each benchmark ran on, keeping the fastest.
    getter builds : Int32 = 1
    getter interpreters : Hash(String, String)

    def initialize(@pinned_cpu, @interpreters, @builds = 1)
      @version = Bench.shard_version
      @commit = Bench.capture("git", ["-C", ROOT, "rev-parse", "--short", "HEAD"]).strip
      @dirty = !Bench.capture("git", ["-C", ROOT, "status", "--porcelain"]).blank?
      @date = Time.utc.to_rfc3339
      @crystal = Crystal::VERSION
      @cpu = File.read("/proc/cpuinfo")[/^model name\s*:\s*([^\n]+)/m, 1]? || "unknown"
      @gc_initial_heap_size = ENV["GC_INITIAL_HEAP_SIZE"]?
      @gc_markers = "1"
    end
  end

  # A result file: the environment and, per interpreter, the stats of each
  # benchmark.
  class Report
    include JSON::Serializable

    getter env : Env
    getter runs : Hash(String, Hash(String, Stats))

    def initialize(@env, @runs = {} of String => Hash(String, Stats))
    end

    def self.read(path : String) : Report
      from_json(File.read(path))
    end

    def write(path : String) : Nil
      Dir.mkdir_p(File.dirname(path))
      File.write(path, to_pretty_json + "\n")
    end
  end

  # Records the GC counters around the measured iterations of a worker.
  class Probe
    @bytes = 0_u64
    @gcs = 0_u64
    @gc_ms = 0_u64

    def initialize
      {% unless flag?(:gc_none) %}
        LibGC.start_performance_measurement
      {% end %}
    end

    def start : Nil
      @bytes, @gcs, @gc_ms = counters
    end

    # Reads the counters, then yields for the live bytes, so collections
    # made by the block are not counted.
    def finish(iterations : Int32, & : -> Float64) : Extra
      bytes, gcs, gc_ms = counters
      heap = {% if flag?(:gc_none) %} 0.0 {% else %} GC.stats.heap_size.to_f {% end %}
      Extra.new((bytes - @bytes).to_f / iterations, (gcs - @gcs).to_f / iterations,
        (gc_ms - @gc_ms).to_f / iterations, heap, yield)
    end

    private def counters : {UInt64, UInt64, UInt64}
      {% if flag?(:gc_none) %}
        {0_u64, 0_u64, 0_u64}
      {% else %}
        {GC.stats.total_bytes.to_u64, GC.prof_stats.gc_no.to_u64, LibGC.get_full_gc_total_time.to_u64}
      {% end %}
    end
  end

  class Options
    property output : String? = nil
    property processes = 3
    property iterations : Int32? = nil
    property? pin = true
    property names = [] of String
    # Further lua-cr builds to run the benchmarks on.
    property builds = [] of String

    def cpu : Int32?
      System.cpu_count.to_i - 1 if pin? && Process.find_executable("taskset")
    end

    def selected : Array(Entry)
      wanted = names.map(&.downcase)
      SUITE.select { |e| wanted.empty? || e.name.downcase.in?(wanted) || e.group.in?(wanted) }
    end
  end

  def self.shard_version : String
    File.read(File.join(ROOT, "shard.yml"))[/^version:\s*(\S+)/m, 1]
  end

  def self.median(values : Array(Float64)) : Float64
    sorted = values.sort
    middle = sorted.size // 2
    sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
  end

  def self.capture(command : String, args : Array(String)) : String
    output = IO::Memory.new
    Process.run(command, args, output: output, error: Process::Redirect::Close)
    output.to_s
  rescue IO::Error
    ""
  end

  def self.main(argv : Array(String)) : Int32
    options = Options.new
    command = nil
    parser = OptionParser.new do |p|
      p.banner = <<-TEXT
        usage: bench COMMAND [options] [benchmarks or groups]

        Commands:
          run                    measure lua-cr, ratios from #{REF_FILE.lchop(ROOT + "/")}
          ref                    measure the reference interpreters (#{REFERENCES.join(", ")})
          compare BASE NEW       compare the lua-cr runs of two result files
          sizes                  bytes per value kind, lua-cr against lua
          gc-trace FILE          summarize a CRYSTAL_TRACE=gc log
          worker NAME ITER WARM  run one benchmark in this process

        Groups: #{SUITE.map(&.group).uniq!.join(", ")}

        Options:
        TEXT
      p.on("-o FILE", "--output FILE", "Write the results to FILE") { |v| options.output = v }
      p.on("-p N", "--processes N", "Processes per benchmark (default 3)") { |v| options.processes = v.to_i }
      p.on("-i N", "--iterations N", "Measured iterations per process") { |v| options.iterations = v.to_i }
      p.on("-b FILE", "--build FILE", "Also run lua-cr benchmarks on the bench build FILE, keeping the fastest") { |v| options.builds << v }
      p.on("--no-pin", "Do not pin processes to one CPU") { options.pin = false }
      p.on("-h", "--help", "Show this help") { puts p; exit }
      p.unknown_args { |args, _| command = args.shift?; options.names = args }
    end
    parser.parse(argv)

    case command
    when "run" then run(options)
    when "ref" then ref(options)
    when "compare"
      base, new = options.names[0]?, options.names[1]?
      return usage(parser) unless base && new
      compare(base, new)
    when "sizes" then sizes
    when "gc-trace"
      gc_trace(options.names[0]? || return usage(parser))
    when "worker"
      name, iterations, warmup = options.names[0]?, options.names[1]?, options.names[2]?
      return usage(parser) unless name && iterations && warmup
      worker(name, iterations.to_i, warmup.to_i)
    else usage(parser)
    end
  end

  private def self.usage(parser) : Int32
    STDERR.puts parser
    1
  end

  # Returns the processor time of the process in seconds, as `os.clock`
  # measures the reference interpreters.
  def self.cpu_seconds : Float64
    LibC.clock_gettime(LibC::CLOCK_PROCESS_CPUTIME_ID, out time)
    time.tv_sec + time.tv_nsec / 1e9
  end

  # Runs one benchmark and prints the time of each measured iteration in
  # microseconds, then the GC figures as a JSON line.
  def self.worker(name : String, iterations : Int32, warmup : Int32) : Int32
    entry = SUITE.find { |e| e.name == name } || abort "unknown benchmark #{name}"
    lua = Lua::State.new(Lua::Library::All)
    probe = Probe.new
    if entry.kind.lua?
      dirs = {AWFY_DIR, LUA_DIR}
      lua.module_loader do |mod|
        dirs.map { |dir| File.join(dir, "#{mod}.lua") }.find { |path| File.file?(path) }.try { |path| File.read(path) }
      end
      lua["arg"] = {entry.module_name, iterations, entry.inner, warmup}.each_with_index.to_h { |v, i| {i + 1, v.to_s} }
      lua["bench_clock"] = -> { Bench.cpu_seconds }
      lua["bench_start"] = -> { probe.start }
      lua.call(lua.load(File.read(DRIVER), "@driver.lua"))
    else
      job = EMBED[entry.name].call(lua)
      check = ->(ok : Bool) { abort "#{name}: wrong result" unless ok }
      warmup.times { check.call(job.call(entry.inner)) }
      probe.start
      iterations.times do
        start = cpu_seconds
        ok = job.call(entry.inner)
        elapsed = cpu_seconds - start
        check.call(ok)
        printf("%.1f\n", elapsed * 1e6)
      end
    end
    extra = probe.finish(iterations) { lua.eval("collectgarbage() return collectgarbage('count')", as: Float64) * 1024 }
    puts extra.to_json
    0
  end

  # Runs *entry* on *interpreter* in fresh processes; returns nil when a
  # process fails. For lua-cr, *build* is the bench executable to run.
  private def self.measure(entry : Entry, interpreter : String, options : Options, build : String? = nil) : Stats?
    iterations = (options.iterations || entry.iterations).to_s
    warmup = entry.warmup.to_s
    if interpreter == LUA_CR
      command = [build || own_executable, "worker", entry.name, iterations, warmup]
    else
      command = [interpreter, DRIVER, entry.module_name, iterations, entry.inner.to_s, warmup]
    end
    cpu = options.cpu
    if cpu
      command = ["taskset", "-c", cpu.to_s] + command
    end
    # Parallel marker threads would compete for a pinned CPU and add their
    # CPU time to the process.
    env = {"LUA_PATH" => "#{AWFY_DIR}/?.lua;#{LUA_DIR}/?.lua", "GC_MARKERS" => "1", "BENCH_ROOT" => ROOT}
    times = [] of Float64
    extras = [] of Extra
    options.processes.times do
      output, error = IO::Memory.new, IO::Memory.new
      status = Process.run(command[0], command[1..], env: env, output: output, error: error)
      unless status.success?
        STDERR.puts "#{entry.name} on #{interpreter} failed:", error.to_s
        return
      end
      output.to_s.each_line do |line|
        line.starts_with?('{') ? extras << Extra.from_json(line) : times << line.to_f
      end
    end
    Stats.new(times, extras)
  end

  # Runs *entry* on every lua-cr build and returns the stats of the one with
  # the lowest median. Code placement changes between builds of the same
  # sources, by up to 15 % on tight loops, so one build alone may be unlucky.
  private def self.measure_builds(entry : Entry, options : Options) : Stats?
    best = nil
    ([own_executable] + options.builds).each do |build|
      stats = measure(entry, LUA_CR, options, build) || return
      best = stats if best.nil? || stats.median_us < best.median_us
    end
    best
  end

  private def self.own_executable : String
    Process.executable_path || abort("cannot find the bench executable")
  end

  private def self.runnable(options : Options, lua_only : Bool) : Array(Entry)
    entries = options.selected
    entries.reject!(&.kind.embed?) if lua_only
    if entries.any? { |e| e.group == "awfy" } && !Dir.exists?(AWFY_DIR)
      STDERR.puts "skipping Are We Fast Yet: #{AWFY_DIR} missing (make bench-awfy)"
      entries.reject! { |e| e.group == "awfy" }
    end
    entries
  end

  private def self.run(options : Options) : Int32
    ref = File.exists?(REF_FILE) ? Report.read(REF_FILE) : nil
    interpreters = {LUA_CR => "lua-cr #{shard_version}"}.merge(ref.try(&.env.interpreters) || {} of String => String)
    report = Report.new(Env.new(options.cpu, interpreters, 1 + options.builds.size))
    ref.try &.runs.each { |name, stats| report.runs[name] = stats }
    results = report.runs[LUA_CR] = {} of String => Stats
    references = REFERENCES.select { |r| report.runs.has_key?(r) }
    table = Table.new(["benchmark", "group", "ms", "±%"] + references.map { |r| "×#{r}" } +
                      ["MB alloc", "GCs", "GC ms", "heap MB", "live MB"])
    runnable(options, lua_only: false).each do |entry|
      next unless stats = measure_builds(entry, options)
      results[entry.name] = stats
      table.row([entry.name, entry.group, ms(stats.median_us), percent(stats.noise)] +
                references.map { |r| report.runs[r][entry.name]?.try { |base| ratio(stats.median_us / base.median_us) } || "" } +
                [mb(stats.alloc_bytes), fixed(stats.gcs, 2), fixed(stats.gc_ms, 2), mb(stats.heap_bytes), mb(stats.live_bytes)])
    end
    options.output.try { |path| report.write(path) }
    0
  end

  # Measures the reference interpreters; the results replace those of the
  # same benchmarks in the output file and keep the others.
  private def self.ref(options : Options) : Int32
    path = options.output || REF_FILE
    interpreters = REFERENCES.select { |r| Process.find_executable(r) }
    versions = interpreters.to_h { |r| {r, capture(r, ["-v"]).lines.first? || r} }
    report = Report.new(Env.new(options.cpu, versions))
    Report.read(path).runs.each { |r, runs| report.runs[r] = runs if r.in?(interpreters) } if File.exists?(path)
    table = Table.new(["benchmark", "group"] + interpreters.flat_map { |r| ["#{r} ms", "±%"] })
    runnable(options, lua_only: true).each do |entry|
      cells = [entry.name, entry.group]
      interpreters.each do |r|
        stats = measure(entry, r, options)
        (report.runs[r] ||= {} of String => Stats)[entry.name] = stats if stats
        cells.concat(stats ? [ms(stats.median_us), percent(stats.noise)] : ["failed", ""])
      end
      table.row(cells)
    end
    report.write(path)
    0
  end

  # Prints the lua-cr runs of *base* and *new* side by side; returns 1 when
  # a benchmark got slower by more than the noise of both.
  private def self.compare(base_path : String, new_path : String) : Int32
    base = Report.read(base_path).runs[LUA_CR]? || abort "#{base_path} has no lua-cr run"
    new = Report.read(new_path).runs[LUA_CR]? || abort "#{new_path} has no lua-cr run"
    slower = 0
    table = Table.new(["benchmark", "base ms", "new ms", "change", "noise", "alloc", ""])
    SUITE.each do |entry|
      next unless (b = base[entry.name]?) && (n = new[entry.name]?)
      change = n.median_us / b.median_us - 1
      noise = Math.max(MIN_NOISE, 3 * (b.noise + n.noise))
      verdict = change > noise ? "slower" : change < -noise ? "faster" : ""
      slower += 1 if verdict == "slower"
      alloc = (ab = b.alloc_bytes) && (an = n.alloc_bytes) && ab > 0 ? signed(an / ab - 1) : ""
      table.row([entry.name, ms(b.median_us), ms(n.median_us), signed(change), "±#{percent(noise)}", alloc, verdict])
    end
    slower > 0 ? 1 : 0
  end

  # Prints bytes per value kind on lua (collectgarbage) and lua-cr
  # (collectgarbage estimate and Crystal heap).
  private def self.sizes : Int32
    lua = Lua::State.new(Lua::Library::All)
    output = IO::Memory.new
    lua.stdout = output
    lua["bench_heap"] = -> {
      GC.collect
      {% if flag?(:gc_none) %} 0.0 {% else %} (GC.stats.heap_size - GC.stats.free_bytes).to_f {% end %}
    }
    lua.call(lua.load(File.read(SIZES), "@sizes.lua"))
    reference = Process.find_executable("lua") ? capture("lua", [SIZES]) : ""
    expected = reference.lines.to_h { |line| cells = line.split('\t'); {cells[0], cells[1]} }
    table = Table.new(["kind", "lua", "lua-cr estimate", "lua-cr heap"])
    output.to_s.each_line do |line|
      kind, estimate, heap = line.split('\t')
      table.row([kind, expected[kind]? || "", estimate, heap])
    end
    0
  end

  private DURATION = / duration=(\d+)/
  private SIZE     = / size=(\d+)/

  # Summarizes a log written with CRYSTAL_TRACE=gc by a -Dtracing build.
  private def self.gc_trace(path : String) : Int32
    durations = Hash(String, Array(Float64)).new { |h, k| h[k] = [] of Float64 }
    mallocs = atomic = 0_i64
    allocated = 0_i64
    resizes = 0
    heap = 0_i64
    File.each_line(path) do |line|
      operation = line[0, line.index(' ') || line.size]
      duration = line[DURATION, 1]?
      durations[operation] << duration.to_f / 1e6 if duration
      case operation
      when "gc.malloc"
        mallocs += 1
        atomic += 1 if line.includes?(" atomic=1")
        allocated += line[SIZE, 1]?.try(&.to_i64) || 0
      when "gc.heap_resize"
        resizes += 1
        heap = line[SIZE, 1]?.try(&.to_i64) || heap
      end
    end
    table = Table.new(["event", "count", "total ms", "median ms", "max ms"])
    durations.each do |operation, times|
      next if times.empty? || operation == "gc.malloc"
      table.row([operation, times.size.to_s, fixed(times.sum, 1), fixed(median(times), 3), fixed(times.max, 3)])
    end
    puts
    puts "mallocs: #{mallocs} (#{atomic} atomic), #{mb(allocated.to_f)} MB"
    puts "heap resizes: #{resizes}, last heap size #{mb(heap.to_f)} MB"
    0
  end

  # Prints rows as they come, columns sized by the header and the widest
  # cells seen so far.
  private class Table
    @widths : Array(Int32)

    def initialize(@header : Array(String))
      @widths = @header.map { |h| Math.max(h.size, 8) }
      @widths[0] = 20
      row(@header)
    end

    def row(cells : Array(String)) : Nil
      line = cells.map_with_index do |cell, i|
        i == 0 ? cell.ljust(@widths[0]) : cell.rjust(@widths[i]? || cell.size)
      end
      puts line.join("  ").rstrip
      STDOUT.flush
    end
  end

  private def self.ms(us : Float64) : String
    fixed(us / 1000, us < 10_000 ? 2 : 1)
  end

  private def self.mb(bytes : Float64?) : String
    bytes ? fixed(bytes / (1 << 20), 2) : ""
  end

  private def self.fixed(value : Float64?, digits : Int32) : String
    value ? "%.#{digits}f" % value : ""
  end

  private def self.percent(fraction : Float64) : String
    "%.1f" % (fraction * 100)
  end

  private def self.signed(fraction : Float64) : String
    "%+.1f%%" % (fraction * 100)
  end

  private def self.ratio(value : Float64) : String
    "%.2f" % value
  end
end

exit Bench.main(ARGV)
