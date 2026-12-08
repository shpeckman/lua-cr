# makefile

.PHONY: all help spec official format lint docs lua-cr bench bench-ref bench-release bench-compare bench-sizes profile-cpu profile-alloc profile-gc profile-pages

LUA_TESTS ?= .lua-tests/lua-5.5.1-tests
LUA_TESTS_URL := https://www.lua.org/tests/lua-5.5.1-tests.tar.gz
LUA_TESTS_SHA256 := da07b543872dc0bb2ff12aabd0c248578d78df3eb6b67efdc537a46d455c7f31

AWFY_DIR := .bench/awfy
AWFY_COMMIT := 715573ac44d59a449eea593ceb3709fcb6b0cbf1
AWFY_URL := https://github.com/smarr/are-we-fast-yet/archive/$(AWFY_COMMIT).tar.gz
AWFY_SHA256 := 7dbf614e30f5146ea8bdaa4ae7dc83bb7bf7c54daf81bbc0db9ac3f0142ffe69

VERSION := $(shell sed -n 's/^version: *//p' shard.yml)
BENCH_SOURCES := bench/bench.cr $(shell find src -name '*.cr')
BASE_FILE = $(or $(BASE),$(lastword $(shell ls bench/results/*.json 2> /dev/null | sort -V)))
BENCH ?= DeltaBlue
ITERATIONS ?= 10
# Builds of lua-cr that bench, bench-compare and bench-release run each
# benchmark on, keeping the fastest: code placement depends on the source
# directory and changes tight loops by up to 15 %.
BUILDS ?= 3
BUILD_BINS := $(foreach n,$(wordlist 2,$(BUILDS),1 2 3 4 5 6 7 8 9),.bench/builds/$(n)/bin/bench)
BUILD_ARGS := $(foreach b,$(BUILD_BINS),-b $(b))

all: help

help:               ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36mmake %-18s\033[0m \033[2;37m%s\033[0m\n", $$1, $$2}'

spec:               ## Run spec suite
	crystal spec

official: $(LUA_TESTS) ## Run spec suite with the official Lua 5.5.1 tests
	LUA_TESTS=$(abspath $(LUA_TESTS)) crystal spec --release spec/lua/official_spec.cr

# Downloads and verifies into a scratch directory, then moves the result in
# place, so an interrupted download never leaves a partial $(LUA_TESTS).
$(LUA_TESTS):
	rm -rf $@.tmp
	mkdir -p $@.tmp
	curl -sSfL -o $@.tmp/tests.tar.gz $(LUA_TESTS_URL)
	echo "$(LUA_TESTS_SHA256)  $@.tmp/tests.tar.gz" | sha256sum -c --quiet -
	tar xzf $@.tmp/tests.tar.gz -C $@.tmp
	mv $@.tmp/lua-5.5.1-tests $@
	rm -rf $@.tmp

lua-cr:             ## Build the standalone interpreter into bin/lua-cr
	@mkdir -p bin
	crystal build --release src/cli.cr -o bin/lua-cr

bench: bin/bench $(BUILD_BINS) $(AWFY_DIR) ## Measure lua-cr (ARGS: benchmarks, groups, options)
	bin/bench run $(BUILD_ARGS) $(ARGS)

bench-ref: bin/bench $(AWFY_DIR) ## Measure lua and luajit into .bench/ref.json
	bin/bench ref $(ARGS)

bench-release: bin/bench $(BUILD_BINS) $(AWFY_DIR) ## Record lua-cr and references in bench/results/VERSION.json
	bin/bench ref
	bin/bench run $(BUILD_ARGS) -p 5 -o bench/results/$(VERSION).json

bench-compare: bin/bench $(BUILD_BINS) $(AWFY_DIR) ## Compare lua-cr with BASE (default: last recorded version)
	@test -n "$(BASE_FILE)" || { echo "no result file in bench/results: pass BASE=file"; exit 1; }
	bin/bench run $(BUILD_ARGS) $(ARGS) -o .bench/current.json
	bin/bench compare $(BASE_FILE) .bench/current.json

bench-sizes: bin/bench      ## Show bytes per value kind against lua
	bin/bench sizes

profile-cpu: bin/bench $(AWFY_DIR) ## Profile BENCH with perf into .bench/perf.data
	perf record -g -o .bench/perf.data bin/bench worker $(BENCH) $(ITERATIONS) 1
	perf report -i .bench/perf.data --no-children

profile-alloc: bin/bench-nogc $(AWFY_DIR) ## Record the allocations of BENCH with heaptrack
	heaptrack -o .bench/heaptrack bin/bench-nogc worker $(BENCH) $(ITERATIONS) 1

profile-gc: bin/bench-trace $(AWFY_DIR) ## Summarize the collections of BENCH
	CRYSTAL_TRACE=gc CRYSTAL_TRACE_FILE=.bench/gc.log bin/bench-trace worker $(BENCH) $(ITERATIONS) 1 > /dev/null
	bin/bench-trace gc-trace .bench/gc.log

profile-pages: bin/bench $(AWFY_DIR) ## Record the resident pages of BENCH with massif
	valgrind --tool=massif --pages-as-heap=yes --massif-out-file=.bench/massif.out bin/bench worker $(BENCH) $(ITERATIONS) 1 > /dev/null
	ms_print .bench/massif.out | head -60

bin/bench: $(BENCH_SOURCES)
	@mkdir -p bin
	crystal build --release bench/bench.cr -o $@

# The same sources built from another directory: the paths compiled into
# the program move its code.
.bench/builds/%/bin/bench: $(BENCH_SOURCES)
	rm -rf .bench/builds/$*
	mkdir -p .bench/builds/$*/bin
	cp -r src bench shard.yml .bench/builds/$*/
	cd .bench/builds/$* && crystal build --release bench/bench.cr -o bin/bench

# Without a collector every allocation goes through malloc, which heaptrack
# records with its stack. The default line tables are enough for perf and
# heaptrack; --debug makes the code many times slower.
bin/bench-nogc: $(BENCH_SOURCES)
	@mkdir -p bin
	crystal build --release -Dgc_none bench/bench.cr -o $@

bin/bench-trace: $(BENCH_SOURCES)
	@mkdir -p bin
	crystal build --release -Dtracing bench/bench.cr -o $@

$(AWFY_DIR):
	rm -rf $@.tmp
	mkdir -p $@.tmp
	curl -sSfL -o $@.tmp/awfy.tar.gz $(AWFY_URL)
	echo "$(AWFY_SHA256)  $@.tmp/awfy.tar.gz" | sha256sum -c --quiet -
	tar xzf $@.tmp/awfy.tar.gz -C $@.tmp --strip-components=3 are-we-fast-yet-$(AWFY_COMMIT)/benchmarks/Lua
	mv $@.tmp $@
	rm -f $@/awfy.tar.gz

format:             ## Format sources and specs
	crystal tool format src spec bench

lint: bin/ameba     ## Check formatting and run ameba
	crystal tool format --check src spec bench
	bin/ameba src spec bench

bin/ameba: lib/ameba
	mkdir -p bin
	crystal build -o $@ lib/ameba/bin/ameba.cr

lib/ameba:
	shards install

docs:               ## Generate API docs into docs/
	crystal docs
