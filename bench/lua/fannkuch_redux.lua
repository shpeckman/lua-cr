-- Benchmarks Game fannkuch-redux: flips prefixes of all permutations of
-- 1..n. The inner iterations are n.

local EXPECTED = {
    [7] = { 228, 16 },
    [8] = { 1616, 22 },
    [9] = { 8629, 30 },
    [10] = { 73196, 38 },
}

local function fannkuch (n)
    local p, q, s, sign, max_flips, sum = {}, {}, {}, 1, 0, 0
    for i = 1, n do
        p[i], q[i], s[i] = i, i, i
    end
    while true do
        local q1 = p[1]
        if q1 ~= 1 then
            for i = 2, n do
                q[i] = p[i]
            end
            local flips = 1
            while true do
                local qq = q[q1]
                if qq == 1 then
                    sum = sum + sign * flips
                    if flips > max_flips then
                        max_flips = flips
                    end
                    break
                end
                q[q1] = q1
                if q1 >= 4 then
                    local i, j = 2, q1 - 1
                    repeat
                        q[i], q[j] = q[j], q[i]
                        i, j = i + 1, j - 1
                    until i >= j
                end
                q1 = qq
                flips = flips + 1
            end
        end
        if sign == 1 then
            p[2], p[1] = p[1], p[2]
            sign = -1
        else
            p[2], p[3] = p[3], p[2]
            sign = 1
            for i = 3, n do
                local sx = s[i]
                if sx ~= 1 then
                    s[i] = sx - 1
                    break
                end
                if i == n then
                    return sum, max_flips
                end
                s[i] = i
                local t = p[1]
                for j = 1, i do
                    p[j] = p[j + 1]
                end
                p[i + 1] = t
            end
        end
    end
end

local fannkuch_redux = {}

function fannkuch_redux:inner_benchmark_loop (n)
    local sum, flips = fannkuch(n)
    local expected = assert(EXPECTED[n], 'no expected result for this size')
    return sum == expected[1] and flips == expected[2]
end

return fannkuch_redux
