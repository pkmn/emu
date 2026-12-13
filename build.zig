const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_filter = b.option([]const u8, "test-filter", "Skip tests that do not match filter");

    _ = b.addModule("emu", .{
        .root_source_file = b.path("src/emu.zig"),
    });

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/test.zig"),
            .target = target,
            .optimize = optimize,
            .single_threaded = true,
        }),
        .filters = if (test_filter) |f| &.{f} else &.{},
    });
    b.step("test", "Run emulator unit tests").dependOn(&b.addRunArtifact(tests).step);

    const sm83_step = b.step("test-sm83", "Run SingleStepTests/sm83 hardware vector tests");
    if (b.dependencyStep(sm83_step, "sm83", .{})) |sm83| {
        const sm83_options = b.addOptions();
        sm83_options.addOptionPathUntracked("dir", sm83.path("v1"));

        const sm83_tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/gb/sm83_test.zig"),
                .target = target,
                .optimize = optimize,
                .single_threaded = true,
                .imports = &.{
                    .{ .name = "build_options", .module = sm83_options.createModule() },
                },
            }),
            .filters = if (test_filter) |f| &.{f} else &.{},
        });
        sm83_step.dependOn(&b.addRunArtifact(sm83_tests).step);
    }
}
