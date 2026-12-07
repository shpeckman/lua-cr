-- Prints the memory one value of each kind takes, in bytes, as
-- `kind<TAB>bytes` lines, or `kind<TAB>bytes<TAB>real bytes` when lua-cr's
-- bench worker defines `bench_heap` (bytes in use on the Crystal heap).
--
-- Each kind fills a table of N slots that already hold `false`, so the
-- numbers exclude the slot itself; "array slot" and "hash slot" give that.

local N = 100000
local heap = bench_heap

local function make_closure (v)
    return function ()
        return v
    end
end

local function idle () end

local KINDS = {
    { 'integer', function (i) return i end },
    { 'float', function (i) return i + 0.5 end },
    { 'string (12 bytes)', function (i) return string.format('str-%08d', i) end },
    { 'empty table', function () return {} end },
    { 'table {1, 2, 3, 4}', function (i) return { i, i, i, i } end },
    { 'table {x =, y =}', function (i) return { x = i, y = i } end },
    { 'closure, 1 upvalue', make_closure },
    { 'coroutine', function () return coroutine.create(idle) end },
}

local function measure ()
    collectgarbage()
    collectgarbage()
    return collectgarbage('count') * 1024, heap and heap()
end

local function report (name, lua_before, lua_after, real_before, real_after)
    local line = string.format('%s\t%.1f', name, (lua_after - lua_before) / N)
    if heap then
        line = line .. string.format('\t%.1f', (real_after - real_before) / N)
    end
    print(line)
end

local function slots (name, fill)
    local lua_before, real_before = measure()
    local holder = fill()
    local lua_after, real_after = measure()
    report(name, lua_before, lua_after, real_before, real_after)
    return holder
end

slots('array slot', function ()
    local t = {}
    for i = 1, N do
        t[i] = false
    end
    return t
end)
slots('hash slot', function ()
    local t = {}
    for i = 1, N do
        t[i + 0.5] = false
    end
    return t
end)

for _, kind in ipairs(KINDS) do
    local name, make = kind[1], kind[2]
    local holder = {}
    for i = 1, N do
        holder[i] = false
    end
    local lua_before, real_before = measure()
    for i = 1, N do
        holder[i] = make(i)
    end
    local lua_after, real_after = measure()
    report(name, lua_before, lua_after, real_before, real_after)
end
