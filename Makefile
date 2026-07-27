ZIG ?= zig
NODE ?= node

UNAME_S := $(shell uname -s)
UNAME_M := $(shell uname -m)

ifeq ($(UNAME_S),Darwin)
ifeq ($(UNAME_M),arm64)
TARGET_ARG ?= -target aarch64-macos.15.0
else
TARGET_ARG ?= -target x86_64-macos.15.0
endif
endif

.PHONY: all build test format check run clean docker-check

all: check

build: build/allocator-fragmentation-lab

build/allocator-fragmentation-lab: src/main.zig src/model.zig
	mkdir -p build
	$(ZIG) build-exe src/main.zig -O ReleaseSafe $(TARGET_ARG) \
		-femit-bin=build/allocator-fragmentation-lab

test:
	$(ZIG) test src/model.zig $(TARGET_ARG)
	sh tests/server_test.sh

format:
	$(ZIG) fmt --check build.zig src

check: clean build test format
	$(NODE) --check public/app.js

run: build
	./build/allocator-fragmentation-lab

clean:
	rm -rf build zig-out .zig-cache

docker-check:
	docker build -t allocator-fragmentation-lab:test .
	container_id="$$(docker run -d -p 127.0.0.1::8080 allocator-fragmentation-lab:test)"; \
	trap 'docker rm -f "$$container_id" >/dev/null 2>&1 || true' EXIT INT TERM; \
	host_port="$$(docker port "$$container_id" 8080/tcp | sed 's/.*://')"; \
	attempt=0; \
	until curl -fsS "http://127.0.0.1:$$host_port/healthz" >/dev/null; do \
	  attempt=$$((attempt + 1)); \
	  test "$$attempt" -lt 40; \
	  sleep 0.25; \
	done; \
	curl -fsS "http://127.0.0.1:$$host_port/api/simulate" | \
	  jq -e '.strategies | length == 4' >/dev/null
