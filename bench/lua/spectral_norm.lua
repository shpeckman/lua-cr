-- Benchmarks Game spectral-norm: power method on an infinite matrix,
-- floating point heavy. The inner iterations are the matrix size.

local EXPECTED = {
    [100] = '1.274219991',
    [200] = '1.274223601',
    [500] = '1.274224116',
}

local function a (i, j)
    local ij = i + j - 1
    return 1.0 / (ij * (ij - 1) * 0.5 + i)
end

local function av (x, y, n)
    for i = 1, n do
        local sum = 0
        for j = 1, n do
            sum = sum + x[j] * a(i, j)
        end
        y[i] = sum
    end
end

local function atv (x, y, n)
    for i = 1, n do
        local sum = 0
        for j = 1, n do
            sum = sum + x[j] * a(j, i)
        end
        y[i] = sum
    end
end

local function atav (x, y, t, n)
    av(x, t, n)
    atv(t, y, n)
end

local spectral_norm = {}

function spectral_norm:inner_benchmark_loop (n)
    local u, v, t = {}, {}, {}
    for i = 1, n do
        u[i] = 1
    end
    for _ = 1, 10 do
        atav(u, v, t, n)
        atav(v, u, t, n)
    end
    local vbv, vv = 0, 0
    for i = 1, n do
        local ui, vi = u[i], v[i]
        vbv = vbv + ui * vi
        vv = vv + vi * vi
    end
    local expected = assert(EXPECTED[n], 'no expected result for this size')
    return string.format('%0.9f', math.sqrt(vbv / vv)) == expected
end

return spectral_norm
