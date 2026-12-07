# makefile

.PHONY: all help spec official format lint docs

LUA_TESTS ?= .lua-tests/lua-5.5.1-tests
LUA_TESTS_URL := https://www.lua.org/tests/lua-5.5.1-tests.tar.gz
LUA_TESTS_SHA256 := da07b543872dc0bb2ff12aabd0c248578d78df3eb6b67efdc537a46d455c7f31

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

format:             ## Format sources and specs
	crystal tool format src spec

lint: bin/ameba     ## Check formatting and run ameba
	crystal tool format --check src spec
	bin/ameba src spec

bin/ameba: lib/ameba
	mkdir -p bin
	crystal build -o $@ lib/ameba/bin/ameba.cr

lib/ameba:
	shards install

docs:               ## Generate API docs into docs/
	crystal docs
