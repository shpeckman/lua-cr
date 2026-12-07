-- Runs `find`, `match`, `gmatch` and `gsub` over a generated text. The
-- inner iterations are the number of passes.

local words = {}
for i = 1, 2000 do
    words[i] = string.format('word%d key_%d=%d; ', i, i % 17, i * 7)
end
local text = table.concat(words)

local patterns = {}

function patterns:inner_benchmark_loop (inner_iterations)
    for _ = 1, inner_iterations do
        local count = 0
        for _ in text:gmatch('%a+%d+') do
            count = count + 1
        end
        local sum = 0
        for key, value in text:gmatch('key_(%d+)=(%d+)') do
            sum = sum + key + value
        end
        local replaced, replacements = text:gsub('(%d+);', function (digits)
            return #digits .. ';'
        end)
        local position, found = 1, 0
        while true do
            local _, stop = text:find('key_1[0-6]=', position)
            if not stop then
                break
            end
            found, position = found + 1, stop + 1
        end
        local first = text:match('^word(%d+)')
        if count ~= 2000 or sum ~= 14022978 or replacements ~= 2000 or #replaced >= #text
            or found ~= 821 or first ~= '1' then
            return false
        end
    end
    return true
end

return patterns
