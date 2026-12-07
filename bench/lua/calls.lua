-- Calls Lua functions: fixed arguments, varargs with `select` and
-- `table.unpack`, closures with upvalues and recursion. The inner
-- iterations are the number of passes.

local unpack = table.unpack or unpack

local function add (a, b)
    return a + b
end

local function sum_varargs (...)
    local sum = 0
    for i = 1, select('#', ...) do
        sum = sum + select(i, ...)
    end
    return sum
end

local function counter ()
    local count = 0
    return function (step)
        count = count + step
        return count
    end
end

local function fib (n)
    if n < 2 then
        return n
    end
    return fib(n - 1) + fib(n - 2)
end

local calls = {}

function calls:inner_benchmark_loop (inner_iterations)
    local args = { 1, 2, 3, 4, 5, 6, 7, 8 }
    for _ = 1, inner_iterations do
        local sum = 0
        for i = 1, 10000 do
            sum = add(sum, i)
        end
        for _ = 1, 1000 do
            sum = sum + sum_varargs(unpack(args))
        end
        local next_count = counter()
        for _ = 1, 5000 do
            next_count(2)
        end
        sum = sum + next_count(0) + fib(18)
        if sum ~= 50005000 + 36000 + 10000 + 2584 then
            return false
        end
    end
    return true
end

return calls
