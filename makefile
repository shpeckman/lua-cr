# makefile

.PHONY: all help spec official format lint docs

LUA_TESTS ?= .lua-tests/lua-5.5.1-tests

all: help

help:               ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36mmake %-18s\033[0m \033[2;37m%s\033[0m\n", $$1, $$2}'

spec:               ## Run spec suite
	crystal spec

official: $(LUA_TESTS) ## Run spec suite with the official Lua 5.5.1 tests
	LUA_TESTS=$(abspath $(LUA_TESTS)) crystal spec --release spec/lua/official_spec.cr

$(LUA_TESTS):
	mkdir -p $(dir $(LUA_TESTS))
	curl -sSfL https://www.lua.org/tests/lua-5.5.1-tests.tar.gz | tar xz -C $(dir $(LUA_TESTS))

format:             ## Format sources and specs
	crystal tool format src spec

lint:               ## Check formatting and run ameba
	crystal tool format --check src spec
	ameba src spec

docs:               ## Generate API docs into docs/
	crystal docs
