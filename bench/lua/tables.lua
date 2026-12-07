-- Works on tables: array fill, reads, read-modify-write, `ipairs`, `pairs`,
-- the length operator, string keys and arrays with holes. The inner
-- iterations are the number of passes over 10000 elements.

local N = 10000

local tables = {}

function tables:inner_benchmark_loop (inner_iterations)
    for _ = 1, inner_iterations do
        local t = {}
        for i = 1, N do
            t[i] = i
        end
        local sum = 0
        for i = 1, N do
            sum = sum + t[i]
        end
        for i = 1, N do
            t[i] = t[i] * 2
        end
        for _, v in ipairs(t) do
            sum = sum + v
        end
        local keyed = {}
        for i = 1, N, 10 do
            keyed['key' .. i] = i
        end
        for _, v in pairs(keyed) do
            sum = sum + v
        end
        local holes = {}
        for i = 1, N, 2 do
            holes[i] = true
        end
        local length = 0
        for _ = 1, 100 do
            length = length + #t
        end
        local present = 0
        for i = 1, N do
            if holes[i] then
                present = present + 1
            end
        end
        if sum ~= 3 * N * (N + 1) / 2 + 4996000 or length ~= 100 * N or present ~= N / 2 then
            return false
        end
    end
    return true
end

return tables
