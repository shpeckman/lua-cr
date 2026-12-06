# makefile

.PHONY: all help spec format lint docs

all: help

help:               ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36mmake %-18s\033[0m \033[2;37m%s\033[0m\n", $$1, $$2}'

spec:               ## Run spec suite
	crystal spec

format:             ## Format sources and specs
	crystal tool format src spec

lint:               ## Check formatting and run ameba
	crystal tool format --check src spec
	ameba src spec

docs:               ## Generate API docs into docs/
	crystal docs
