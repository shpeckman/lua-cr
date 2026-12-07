-- Uses a vector class built on metatables: `__index` chains, `__add`,
-- `__eq`, `__call` and `__newindex`. The inner iterations are the
-- number of passes.

local Base = {}
Base.__index = Base

function Base:dot (other)
    return self.x * other.x + self.y * other.y
end

local Vector = setmetatable({}, { __index = Base })
Vector.__index = Vector

function Vector.new (x, y)
    return setmetatable({ x = x, y = y }, Vector)
end

function Vector.__add (a, b)
    return Vector.new(a.x + b.x, a.y + b.y)
end

function Vector.__eq (a, b)
    return a.x == b.x and a.y == b.y
end

function Vector.__call (self, factor)
    return Vector.new(self.x * factor, self.y * factor)
end

local log = setmetatable({}, {
    __newindex = function (t, key, value)
        rawset(t, key, value * 2)
    end,
})

local metamethods = {}

function metamethods:inner_benchmark_loop (inner_iterations)
    for _ = 1, inner_iterations do
        local sum = Vector.new(0, 0)
        local dots = 0
        for i = 1, 2000 do
            local v = Vector.new(i, 1)
            sum = sum + v(2)
            dots = dots + v:dot(v)
        end
        for i = 1, 1000 do
            log[i] = i
            rawset(log, i, nil)
        end
        if not (sum == Vector.new(2000 * 2001, 4000)) or dots ~= 2668669000 then
            return false
        end
    end
    return true
end

return metamethods
