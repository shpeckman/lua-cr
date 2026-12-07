-- Benchmarks Game fasta: generates DNA sequences with a linear congruential
-- generator into a string. The inner iterations are the sequence length n.

local IM, IA, IC = 139968, 3877, 29573
local WIDTH = 60

local ALU = 'GGCCGGGCGCGGTGGCTCACGCCTGTAATCCCAGCACTTTGG' ..
    'GAGGCCGAGGCGGGCGGATCACCTGAGGTCAGGAGTTCGAGA' ..
    'CCAGCCTGGCCAACATGGTGAAACCCCGTCTCTACTAAAAAT' ..
    'ACAAAAATTAGCCGGGCGTGGTGGCGCGCGCCTGTAATCCCA' ..
    'GCTACTCGGGAGGCTGAGGCAGGAGAATCGCTTGAACCCGGG' ..
    'AGGCGGAGGTTGCAGTGAGCCGAGATCGCGCCACTGCACTCC' ..
    'AGCCTGGGCGACAGAGCGAGACTCCGTCTCAAAAA'

local IUB = {
    { 'a', 0.27 }, { 'c', 0.12 }, { 'g', 0.12 }, { 't', 0.27 },
    { 'B', 0.02 }, { 'D', 0.02 }, { 'H', 0.02 }, { 'K', 0.02 },
    { 'M', 0.02 }, { 'N', 0.02 }, { 'R', 0.02 }, { 'S', 0.02 },
    { 'V', 0.02 }, { 'W', 0.02 }, { 'Y', 0.02 },
}

local HOMO_SAPIENS = {
    { 'a', 0.3029549426680 }, { 'c', 0.1979883004921 },
    { 'g', 0.1975473066391 }, { 't', 0.3015094502008 },
}

local EXPECTED = {
    [1000] = 17582,
    [10000] = 175146,
    [25000] = 437853,
}

local last

local function random (max)
    last = (last * IA + IC) % IM
    return max * last / IM
end

local function cumulative (frequencies)
    local chars, probabilities, sum = {}, {}, 0
    for i, entry in ipairs(frequencies) do
        sum = sum + entry[2]
        chars[i], probabilities[i] = entry[1], sum
    end
    return chars, probabilities
end

local function repeat_fasta (out, header, source, n)
    out[#out + 1] = header
    local doubled = source .. source
    local length, position = #source, 1
    while n > 0 do
        local line = n < WIDTH and n or WIDTH
        out[#out + 1] = doubled:sub(position, position + line - 1)
        position = position + line
        if position > length then
            position = position - length
        end
        n = n - line
    end
end

local function random_fasta (out, header, frequencies, n)
    out[#out + 1] = header
    local chars, probabilities = cumulative(frequencies)
    local count, line = #chars, {}
    while n > 0 do
        local width = n < WIDTH and n or WIDTH
        for i = 1, width do
            local r, c = random(1), 1
            while probabilities[c] < r and c < count do
                c = c + 1
            end
            line[i] = chars[c]
        end
        out[#out + 1] = table.concat(line, '', 1, width)
        n = n - width
    end
end

local fasta = {}

-- Returns the fasta output for length *n*, lines joined by newlines.
function fasta.generate (n)
    last = 42
    local out = {}
    repeat_fasta(out, '>ONE Homo sapiens alu', ALU, n * 2)
    random_fasta(out, '>TWO IUB ambiguity codes', IUB, n * 3)
    random_fasta(out, '>THREE Homo sapiens frequency', HOMO_SAPIENS, n * 5)
    return table.concat(out, '\n')
end

function fasta:inner_benchmark_loop (n)
    local output = fasta.generate(n)
    local _, count = output:gsub('[acgt]', '')
    local expected = assert(EXPECTED[n], 'no expected result for this size')
    return #output + count == expected
end

return fasta
