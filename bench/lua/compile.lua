-- Compiles a generated 200-function chunk with `load`. The inner iterations
-- are the number of compilations.

local parts = {}
for i = 1, 200 do
    parts[#parts + 1] = string.format([[
local function f%d (t, n)
    local sum, s = 0, "name%d"
    for i = 1, n do
        if t[i] and t[i] > %d then
            sum = sum + t[i] * 2 - (i %% 3)
        elseif s == "x" then
            sum = sum - 1
        else
            local x = { i, n, s, key = %d }
            sum = sum + #x + x.key
        end
    end
    return sum, s .. "!"
end
]], i, i, i, i)
end
parts[#parts + 1] = 'return f1({}, 3)'

local source = table.concat(parts)

local compile = {}

compile.source = source

function compile:inner_benchmark_loop (inner_iterations)
    for _ = 1, inner_iterations do
        local chunk = assert(load(source, '=compile'))
        if chunk() ~= 12 then
            return false
        end
    end
    return true
end

return compile
