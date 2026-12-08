# Benchmarks

`bin/bench` (built from `bench/bench.cr`) runs every benchmark in fresh
processes pinned to the last CPU with `taskset`, and reports per benchmark
the median time of an iteration, its spread (median absolute deviation, in
percent of the median), ratios to the reference interpreters and, for
lua-cr, the collector figures.

## Corpus

| Group   | Benchmarks                                                       | Source                                   |
| ------- | ---------------------------------------------------------------- | ---------------------------------------- |
| `awfy`  | DeltaBlue, Richards, Json, CD, Havlak, Bounce, List, Mandelbrot, NBody, Permute, Queens, Sieve, Storage, Towers | [Are We Fast Yet](https://github.com/smarr/are-we-fast-yet), fetched into `.bench/awfy` |
| `game`  | binary_trees, fannkuch_redux, spectral_norm, fasta, k_nucleotide | `bench/lua/`, after the Benchmarks Game   |
| `micro` | compile, dump_load, patterns, strings, coroutines, protected_calls, metamethods, calls, tables | `bench/lua/`                |
| `embed` | call, call_as, eval, proc, method, field, convert, table_api     | `EMBED` in `bench/bench.cr`               |

Every Lua benchmark is a module whose `inner_benchmark_loop(n)` runs *n*
inner iterations and checks the result, as in Are We Fast Yet;
`bench/driver.lua` runs it under lua-cr, `lua` and `luajit` alike. The
embedding benchmarks measure the Crystal API and run on lua-cr only.

## Commands

| Command                      | Does                                                                   |
| ---------------------------- | ---------------------------------------------------------------------- |
| `make bench-ref`             | measures `lua` and `luajit` into `.bench/ref.json`, keeping the results of benchmarks it does not run |
| `make bench`                 | measures lua-cr; ratios come from `.bench/ref.json`                    |
| `make bench-compare`         | measures lua-cr and compares it with `BASE` (default: newest result)   |
| `make bench-release`         | records references and lua-cr in `bench/results/VERSION.json`          |
| `make bench-sizes`           | bytes per value kind on `lua` and lua-cr                               |

`ARGS` passes benchmark names, groups and options to `bin/bench`, for
example `make bench ARGS="game -p 5"`; `bin/bench --help` lists them.

`make bench`, `bench-compare` and `bench-release` run every benchmark on
`BUILDS` builds of lua-cr (default 3) and keep the fastest. The extra
builds compile copies of the sources in `.bench/builds/N/`: the paths
compiled into the program move its code, and placement alone changes tight
loops such as Mandelbrot or fannkuch_redux by up to 15 % between builds of
the same commit. `BUILDS=1` measures `bin/bench` only. Result files record
the number as `builds`; those of 0.1.20 and earlier come from one build.
`bench-compare` marks a benchmark slower or faster when the change exceeds
three times the summed spread of both runs, at least 3 %, and exits with
status 1 when one got slower.

Columns of `make bench`:

| Column     | Meaning                                                              |
| ---------- | -------------------------------------------------------------------- |
| `ms`, `±%` | median milliseconds per iteration and spread                         |
| `×lua`     | time relative to the reference interpreter                           |
| `MB alloc` | bytes allocated on the Crystal heap per iteration                    |
| `GCs`      | Crystal collections per iteration                                    |
| `GC ms`    | milliseconds of full collections per iteration                       |
| `heap MB`  | largest Crystal heap at the end of a process                         |
| `live MB`  | `collectgarbage("count")` after a full collection at the end         |

For steady numbers keep the machine idle and the CPU governor at
`performance`. Every interpreter is timed by processor time. Workers run
with `GC_MARKERS=1`, as parallel marker threads would compete for the
pinned CPU and add their time to the process. `GC_INITIAL_HEAP_SIZE`
changes the results; the result file records both with the commit, Crystal
version and CPU.

## Profiling

`BENCH` names the benchmark (default `DeltaBlue`), `ITERATIONS` the
measured iterations (default 10). Results go to `.bench/`.

| Command              | Tool      | Shows                                                         |
| -------------------- | --------- | ------------------------------------------------------------- |
| `make profile-cpu`   | perf      | where the time goes, with call stacks                         |
| `make profile-alloc` | heaptrack | every allocation with its stack: a build without collector sends all of them to `malloc` |
| `make profile-gc`    | -         | collections, their mark and sweep times and heap growth, from a `-Dtracing` build |
| `make profile-pages` | massif    | resident pages over time                                      |

`heaptrack_gui .bench/heaptrack.*.zst` browses the allocations. The
profiling tools come from the system: `perf`, `heaptrack` and `valgrind`.
