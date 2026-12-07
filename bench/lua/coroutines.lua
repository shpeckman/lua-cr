-- Switches between coroutines: a generator through `coroutine.wrap` and
-- explicit `resume`/`yield` with values passed both ways. The inner
-- iterations are the number of passes of 10000 switches each.

local function generator (n)
    return coroutine.wrap(function ()
        for i = 1, n do
            coroutine.yield(i)
        end
    end)
end

local function echo ()
    local value = coroutine.yield()
    while true do
        value = coroutine.yield(value * 2)
    end
end

local coroutines = {}

function coroutines:inner_benchmark_loop (inner_iterations)
    for _ = 1, inner_iterations do
        local sum = 0
        for i in generator(5000) do
            sum = sum + i
        end
        local co = coroutine.create(echo)
        coroutine.resume(co)
        for i = 1, 5000 do
            local _, doubled = coroutine.resume(co, i)
            sum = sum + doubled
        end
        if sum ~= 3 * 5000 * 5001 / 2 then
            return false
        end
    end
    return true
end

return coroutines
