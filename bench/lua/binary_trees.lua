-- Benchmarks Game binary-trees: allocates and walks complete binary trees.
-- The inner iterations are the maximum depth.

local function bottom_up (depth)
    if depth == 0 then
        return {}
    end
    depth = depth - 1
    return { bottom_up(depth), bottom_up(depth) }
end

local function check (tree)
    if tree[1] then
        return 1 + check(tree[1]) + check(tree[2])
    end
    return 1
end

local function nodes (depth)
    return 2 ^ (depth + 1) - 1
end

local binary_trees = {}

function binary_trees:inner_benchmark_loop (max_depth)
    local min_depth = 4
    if max_depth < min_depth + 2 then
        max_depth = min_depth + 2
    end
    local total = check(bottom_up(max_depth + 1))
    local expected = nodes(max_depth + 1)
    local long_lived = bottom_up(max_depth)
    for depth = min_depth, max_depth, 2 do
        local trees = 2 ^ (max_depth - depth + min_depth)
        for _ = 1, trees do
            total = total + check(bottom_up(depth))
        end
        expected = expected + trees * nodes(depth)
    end
    total = total + check(long_lived)
    expected = expected + nodes(max_depth)
    return total == expected
end

return binary_trees
