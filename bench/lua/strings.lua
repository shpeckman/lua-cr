-- Builds strings with `..`, `table.concat`, `string.format`, `string.rep`
-- and `string.byte`/`string.char`. The inner iterations are the number of
-- passes.

local strings = {}

function strings:inner_benchmark_loop (inner_iterations)
    for _ = 1, inner_iterations do
        local s = ''
        for i = 1, 500 do
            s = s .. i .. ','
        end
        local parts = {}
        for i = 1, 2000 do
            parts[i] = string.format('%d:%s:%5.2f', i, 'x', i / 3)
        end
        local joined = table.concat(parts, ';')
        local bytes = 0
        for i = 1, #s, 7 do
            bytes = bytes + s:byte(i)
        end
        local chars = {}
        for i = 1, 1000 do
            chars[i] = string.char(65 + i % 26)
        end
        local line = string.rep('ab', 1000, '-')
        if #s ~= 1892 or #joined ~= 26593 or bytes ~= 13512 or #table.concat(chars) ~= 1000
            or #line ~= 2999 or s:upper() ~= s then
            return false
        end
    end
    return true
end

return strings
