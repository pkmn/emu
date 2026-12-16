const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_filter = b.option([]const u8, "test-filter", "Skip tests that do not match filter");

    const emu = b.addModule("emu", .{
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

    const sm83_step = b.step("sm83", "Run SingleStepTests/sm83 hardware vector tests");
    if (b.dependencyStep(sm83_step, "sm83", .{})) |sm83| {
        const sm83_options = b.addOptions();
        sm83_options.addOptionPathUntracked("dir", sm83.path("v1"));

        const sm83_tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/gb/sm83.zig"),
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

    const pokered_step = b.step("pokered", "Assemble pokered.gbc and pokered.sym");
    const pokered_test_step = b.step("test-pokered", "Run pokered emulation and hook tests");
    const rgbds_name = rgbdsDepName(b.graph.host.result);

    b.declareDependencyStep(pokered_step, "pokered");
    b.declareDependencyStep(pokered_test_step, "pokered");
    if (rgbds_name) |rn| {
        b.declareDependencyStep(pokered_step, rn);
        b.declareDependencyStep(pokered_test_step, rn);
    }

    const pokered_dep = b.dependencyStep(pokered_step, "pokered", .{});
    const rgbds_dep = if (rgbds_name) |rn| b.dependencyStep(pokered_step, rn, .{}) else null;
    const rgbds_ready = rgbds_name == null or rgbds_dep != null;

    if (pokered_dep != null and rgbds_ready) {
        const pokered_builder = b.addExecutable(.{
            .name = "build-pokered",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/tools/pokered.zig"),
                .target = b.graph.host,
                .optimize = .debug,
                .single_threaded = true,
            }),
        });
        const run_pokered = b.addRunArtifact(pokered_builder);
        run_pokered.addDirectoryArg2(pokered_dep.?.path(""), .{});
        const pokered_rom = run_pokered.addOutputFileArg("pokered.gbc");
        const pokered_sym = run_pokered.addOutputFileArg("pokered.sym");
        run_pokered.addFileArg2(.zig_exe, .{ .make_absolute = true });
        if (rgbds_dep) |dep| run_pokered.addDirectoryArg2(dep.path(""), .{});

        b.addNamedLazyPath("pokered.gbc", pokered_rom);
        b.addNamedLazyPath("pokered.sym", pokered_sym);
        pokered_step.dependOn(&run_pokered.step);

        const pokered_test_options = b.addOptions();
        pokered_test_options.addOptionPath("rom", pokered_rom);
        pokered_test_options.addOptionPath("sym", pokered_sym);

        const pokered_tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/pokered/test.zig"),
                .target = target,
                .optimize = optimize,
                .single_threaded = true,
                .imports = &.{
                    .{ .name = "build_options", .module = pokered_test_options.createModule() },
                    .{ .name = "emu", .module = emu },
                },
            }),
            .filters = if (test_filter) |f| &.{f} else &.{},
        });
        pokered_test_step.dependOn(&b.addRunArtifact(pokered_tests).step);
    }
}

fn rgbdsDepName(host: std.Target) ?[]const u8 {
    return switch (host.os.tag) {
        .macos => "rgbds_macos",
        .linux => if (host.cpu.arch == .x86_64) "rgbds_linux_x86_64" else null,
        .windows => if (host.cpu.arch == .x86_64) "rgbds_win64" else null,
        else => null,
    };
}
