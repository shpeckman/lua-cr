-- Benchmarks Game k-nucleotide: counts the k-mers of a fasta sequence in
-- hash tables. The sequence comes from fasta with n = 25000, generated once;
-- the inner iterations are the number of counting passes.

local fasta = require('fasta')

local sequence = fasta.generate(25000):match('>THREE[^\n]*\n(.*)'):gsub('\n', ''):upper()

local EXPECTED = {
    GGT = 1474,
    GGTA = 459,
    GGTATT = 49,
    GGTATTTTAATT = 1,
    GGTATTTTAATTTATAGT = 1,
}

local function frequencies (k)
    local counts = {}
    for i = 1, #sequence - k + 1 do
        local key = sequence:sub(i, i + k - 1)
        counts[key] = (counts[key] or 0) + 1
    end
    return counts
end

local k_nucleotide = {}

function k_nucleotide:inner_benchmark_loop (inner_iterations)
    for _ = 1, inner_iterations do
        local total = 0
        for _, count in pairs(frequencies(1)) do
            total = total + count
        end
        if total ~= #sequence then
            return false
        end
        local pairs_counted = 0
        for _, count in pairs(frequencies(2)) do
            pairs_counted = pairs_counted + count
        end
        if pairs_counted ~= #sequence - 1 then
            return false
        end
        for key, expected in pairs(EXPECTED) do
            if (frequencies(#key)[key] or 0) ~= expected then
                return false
            end
        end
    end
    return true
end

return k_nucleotide
