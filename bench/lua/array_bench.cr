require "../bench_helper"

N = 1_000_000

FILL = <<-LUA
  local t = {}
  for i = 1, #{N} do t[i] = i end
  LUA

SETUP = <<-LUA
  local t = {}
  for i = 1, #{N} do t[i] = i * 0.5 end


  LUA

Benchmark.ips(1.second, 3.seconds) do |x|
  x.report("fill #{N} integers") { lua_job(FILL).call }
  x.report("table.create + fill") do
    lua_job("local t = table.create(#{N}) for i = 1, #{N} do t[i] = i end").call
  end
  sum = lua_job(SETUP + "local s = 0 for _ = 1, 5 do for i = 1, #t do s = s + t[i] end end")
  x.report("index read x5") { sum.call }
  update = lua_job(SETUP + "for _ = 1, 5 do for i = 1, #t do t[i] = t[i] + 1 end end")
  x.report("read-modify-write x5") { update.call }
  ipairs = lua_job(SETUP + "local s = 0 for _ = 1, 5 do for _, v in ipairs(t) do s = s + v end end")
  x.report("ipairs x5") { ipairs.call }
  pairs = lua_job(SETUP + "local s = 0 for _ = 1, 5 do for _, v in pairs(t) do s = s + v end end")
  x.report("pairs x5") { pairs.call }
  len = lua_job(SETUP + "local n = 0 for i = 1, 1000000 do n = n + #t end")
  x.report("# x1e6") { len.call }
  holes = lua_job(SETUP + "for i = 1, #{N}, 2 do t[i] = nil end local c = 0 for _ in pairs(t) do c = c + 1 end")
  x.report("holes + pairs") { holes.call }
  mixed = lua_job("local t = {} for i = 1, #{N} do t[i] = (i % 3 == 0) and 'x' or ((i % 3 == 1) and {} or i) end")
  x.report("fill mixed types") { mixed.call }
end

puts
{
  "integers" => "local t = {} for i = 1, #{N} do t[i] = i end return t",
  "floats"   => "local t = {} for i = 1, #{N} do t[i] = i + 0.5 end return t",
  "booleans" => "local t = table.create(#{N}) for i = 1, #{N} do t[i] = true end return t",
}.each do |name, source|
  printf "heap for %d %s: %.1f MB\n", N, name, lua_heap_growth(source) / 1_048_576.0
end
