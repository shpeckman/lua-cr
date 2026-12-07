-- Calls functions through `pcall` and `error`, with string and table error
-- values. The inner iterations are the number of passes of 10000 calls.

local function succeed (x)
    return x + 1
end

local function fail_string (x)
    error('failed ' .. x)
end

local function fail_table (x)
    error({ code = x })
end

local protected_calls = {}

function protected_calls:inner_benchmark_loop (inner_iterations)
    for _ = 1, inner_iterations do
        local sum, failures = 0, 0
        for i = 1, 5000 do
            local ok, value = pcall(succeed, i)
            if ok then
                sum = sum + value
            end
        end
        for i = 1, 2500 do
            local ok, message = pcall(fail_string, i)
            if not ok and message:find('failed', 1, true) then
                failures = failures + 1
            end
            local ok2, err = pcall(fail_table, i)
            if not ok2 then
                sum = sum + err.code
            end
        end
        if sum ~= 5000 * 5001 / 2 + 5000 + 2500 * 2501 / 2 or failures ~= 2500 then
            return false
        end
    end
    return true
end

return protected_calls
