const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const sm83 = b.option(
        bool,
        "sm83",
        "Run SingleStepTests/sm83 hardware vector tests (requires .cache/sm83)",
    ) orelse false;
    const test_filter = b.option([]const u8, "test-filter", "Skip tests that do not match filter");

    const test_options = b.addOptions();
    test_options.addOption(bool, "sm83", sm83);

    _ = b.addModule("emu", .{
        .root_source_file = b.path("src/emu.zig"),
    });

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/test.zig"),
            .target = target,
            .optimize = optimize,
            .single_threaded = true,
            .imports = &.{
                .{ .name = "build_options", .module = test_options.createModule() },
            },
        }),
        .filters = if (test_filter) |f| &.{f} else &.{},
    });

    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run emulator tests").dependOn(&run_tests.step);
}
