-- Runs one benchmark module and prints the time of each measured iteration
-- in microseconds, one per line.
--
--   driver.lua name iterations inner_iterations warmup
--
-- A module returns an object whose `inner_benchmark_loop(n)` runs the
-- workload *n* times and returns whether the results were right, like the
-- Are We Fast Yet suite. lua-cr's bench worker defines `bench_clock`
-- (processor time, as os.clock but finer) and `bench_start` (start of the
-- measured iterations); other interpreters use os.clock.

local name, iterations, inner, warmup = arg[1], tonumber(arg[2]), tonumber(arg[3]), tonumber(arg[4])
local clock = bench_clock or os.clock
local benchmark = require(name)

local function run ()
    if not benchmark:inner_benchmark_loop(inner) then
        error(name .. ': wrong result', 0)
    end
end

for _ = 1, warmup do
    run()
end
if bench_start then
    bench_start()
end
for _ = 1, iterations do
    local start = clock()
    run()
    io.write(string.format('%.1f\n', (clock() - start) * 1e6))
end
