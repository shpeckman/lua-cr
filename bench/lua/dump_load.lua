-- Dumps the compile benchmark's chunk with `string.dump` and loads it back.
-- The inner iterations are the number of round trips.

local source = require('compile').source
local chunk = assert(load(source, '=compile'))

local dump_load = {}

function dump_load:inner_benchmark_loop (inner_iterations)
    for _ = 1, inner_iterations do
        local loaded = assert(load(string.dump(chunk), '=dump', 'b'))
        if loaded() ~= 12 then
            return false
        end
    end
    return true
end

return dump_load
