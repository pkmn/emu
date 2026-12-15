const builtin = @import("builtin");
const std = @import("std");

const POKERED_SHA1 = "ea9bcae617fdf159b045185467ae58b2e4a48b9a";
const RGBDS_BINS = [_][]const u8{ "rgbasm", "rgbfix", "rgbgfx", "rgblink" };

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var err_writer = std.Io.File.stderr().writer(io, &.{});
    const err = &err_writer.interface;

    if (args.len < 5 or args.len > 6) {
        try err.print(
            "Usage: {s} <pokered-dir> <out-rom> <out-sym> <zig-exe> [rgbds-dir]\n",
            .{args[0]},
        );
        std.process.exit(2);
    }

    const src_dir_path = args[1];
    const out_rom_path = args[2];
    const out_sym_path = args[3];
    const zig_exe = args[4];
    const rgbds_src_path: ?[]const u8 = if (args.len == 6) args[5] else null;

    const cwd = std.Io.Dir.cwd();
    const out_dir = std.fs.path.dirname(out_rom_path) orelse ".";
    const work_dir = try std.fs.path.join(arena, &.{ out_dir, "_work" });
    cwd.deleteTree(io, work_dir) catch {};
    defer cwd.deleteTree(io, work_dir) catch {};

    const pokered_work = try std.fs.path.join(arena, &.{ work_dir, "pokered" });
    var pokered_dst = try cwd.createDirPathOpen(io, pokered_work, .{});
    defer pokered_dst.close(io);

    try copyTree(io, arena, src_dir_path, pokered_dst);

    if (rgbds_src_path) |rgbds_path| {
        const rgbds_work = try std.fs.path.join(arena, &.{ work_dir, "rgbds" });
        var rgbds_dst = try cwd.createDirPathOpen(io, rgbds_work, .{});
        defer rgbds_dst.close(io);

        var rgbds_src = try cwd.openDir(io, rgbds_path, .{});
        defer rgbds_src.close(io);

        for (RGBDS_BINS) |bin| {
            const name = if (builtin.os.tag == .windows)
                try std.fmt.allocPrint(arena, "{s}.exe", .{bin})
            else
                bin;
            try rgbds_src.copyFile(name, rgbds_dst, name, io, .{
                .permissions = .executable_file,
                .replace = true,
            });
        }
    }

    const jobs = @max(@as(usize, 1), std.Thread.getCpuCount() catch 1);
    const j_arg = try std.fmt.allocPrint(arena, "-j{d}", .{jobs});
    const cc_arg = if (builtin.os.tag == .windows)
        try std.fmt.allocPrint(arena, "CC=\"{s}\" cc", .{zig_exe})
    else
        try std.fmt.allocPrint(arena, "CC='{s}' cc", .{zig_exe});

    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ "make", j_arg, cc_arg });
    if (rgbds_src_path != null) try argv.append(arena, "RGBDS=../rgbds/");
    try argv.append(arena, "red");

    const res = try std.process.run(arena, io, .{
        .argv = argv.items,
        .cwd = .{ .path = pokered_work },
    });
    const ok = switch (res.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!ok) {
        if (res.stdout.len > 0) try err.writeAll(res.stdout);
        if (res.stderr.len > 0) try err.writeAll(res.stderr);
        try err.print("pokered build failed ({any})\n", .{res.term});
        std.process.exit(1);
    }

    const rom_bytes = try pokered_dst.readFileAlloc(
        io,
        "pokered.gbc",
        arena,
        .limited(2 * 1024 * 1024),
    );
    var digest: [std.crypto.hash.Sha1.digest_length]u8 = undefined;
    std.crypto.hash.Sha1.hash(rom_bytes, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    if (!std.mem.eql(u8, &hex, POKERED_SHA1)) {
        try err.print(
            "Unexpected pokered.gbc SHA-1: {s} (expected {s})\n",
            .{ hex, POKERED_SHA1 },
        );
        std.process.exit(1);
    }

    try pokered_dst.copyFile("pokered.gbc", cwd, out_rom_path, io, .{
        .make_path = true,
        .replace = true,
    });
    try pokered_dst.copyFile("pokered.sym", cwd, out_sym_path, io, .{
        .make_path = true,
        .replace = true,
    });
}

fn copyTree(
    io: std.Io,
    alloc: std.mem.Allocator,
    src_path: []const u8,
    dst: std.Io.Dir,
) !void {
    var src = try std.Io.Dir.cwd().openDir(io, src_path, .{ .iterate = true });
    defer src.close(io);

    var walker = try src.walk(alloc);
    defer walker.deinit(io);

    while (try walker.next(io)) |entry| {
        switch (entry.kind) {
            .directory => try dst.createDirPath(io, entry.path),
            .file => try src.copyFile(entry.path, dst, entry.path, io, .{
                .make_path = true,
                .replace = true,
            }),
            else => {},
        }
    }
}
