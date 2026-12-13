.PHONY: default
default: check

.PHONY: test
test:
	zig build --summary all test
	zig build --summary all -Doptimize=ReleaseFast test

.PHONY: test-sm83
test-sm83:
	zig build --summary all -Doptimize=ReleaseFast test-sm83

.PHONY: lint
lint:
	zig fmt --check src/ build.zig build.zig.zon
	ziglint

.PHONY: fix
fix:
	zig fmt src/ build.zig build.zig.zon

.PHONY: check
check: test lint

.PHONY: clean
clean:
	rm -rf .zig-* zig-*
