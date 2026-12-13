SM83_REPO := https://github.com/SingleStepTests/sm83
SM83_REF := f9c30210245dd691661db39f5ace022c465ecc2f

.PHONY: default
default: check

.PHONY: test
test:
	zig build --summary all test
	zig build --summary all -Doptimize=ReleaseFast test

.PHONY: sm83
sm83:
	@if [ ! -d .cache/sm83/v1 ]; then \
		mkdir -p .cache; \
		git clone --filter=blob:none --no-checkout $(SM83_REPO) .cache/sm83; \
		git -C .cache/sm83 fetch origin $(SM83_REF); \
		git -C .cache/sm83 checkout --quiet $(SM83_REF); \
	fi

.PHONY: test-sm83
test-sm83: sm83
	zig build --summary all -Doptimize=ReleaseFast -Dsm83 test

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
	rm -rf .zig-cache zig-out
