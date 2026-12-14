const build_options = @import("build_options");
const gb = @import("gb.zig");
const std = @import("std");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const FlatBus = struct {
    ram: [65536]u8 = @splat(0),

    pub inline fn read(self: *const FlatBus, addr: u16) u8 {
        return self.ram[addr];
    }

    pub inline fn write(self: *FlatBus, addr: u16, val: u8) void {
        self.ram[addr] = val;
    }
};

const SingleStepState = struct {
    pc: u16,
    sp: u16,
    a: u8,
    b: u8,
    c: u8,
    d: u8,
    e: u8,
    f: u8,
    h: u8,
    l: u8,
    ime: u8,
    ie: ?u8 = null,
    ei: ?u8 = null,
    ram: []const [2]u16,
};

const SingleStepCase = struct {
    name: []const u8,
    initial: SingleStepState,
    final: SingleStepState,
    cycles: std.json.Value,
};

test "SingleStepTests/sm83" {
    const io = std.testing.io;
    const alloc = std.testing.allocator;

    var dir = try std.Io.Dir.cwd().openDir(io, build_options.dir, .{ .iterate = true });
    defer dir.close(io);

    var bus = try alloc.create(FlatBus);
    defer alloc.destroy(bus);

    var files: usize = 0;
    var cases: usize = 0;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".json")) continue;

        const file = try dir.openFile(io, entry.name, .{});
        defer file.close(io);
        var buf: [4096]u8 = undefined;
        var reader = file.reader(io, &buf);
        const bytes = try reader.interface.allocRemaining(alloc, .unlimited);
        defer alloc.free(bytes);

        const parsed = try std.json.parseFromSlice(
            []SingleStepCase,
            alloc,
            bytes,
            .{ .ignore_unknown_fields = true },
        );
        defer parsed.deinit();

        const is_halt_or_stop =
            std.mem.eql(u8, entry.name, "10.json") or std.mem.eql(u8, entry.name, "76.json");

        for (parsed.value) |tc| {
            for (tc.initial.ram) |pair| bus.ram[pair[0]] = @truncate(pair[1]);

            var cpu: gb.Cpu = .{
                .pc = tc.initial.pc,
                .sp = tc.initial.sp,
                .a = tc.initial.a,
                .b = tc.initial.b,
                .c = tc.initial.c,
                .d = tc.initial.d,
                .e = tc.initial.e,
                .f = tc.initial.f,
                .h = tc.initial.h,
                .l = tc.initial.l,
                .ime = tc.initial.ime != 0,
            };

            const m_cycles = cpu.stepInstruction(bus);

            if (cpu.pc != tc.final.pc or cpu.sp != tc.final.sp or
                cpu.a != tc.final.a or cpu.b != tc.final.b or
                cpu.c != tc.final.c or cpu.d != tc.final.d or
                cpu.e != tc.final.e or cpu.f != tc.final.f or
                cpu.h != tc.final.h or cpu.l != tc.final.l or
                @intFromBool(cpu.ime) != tc.final.ime)
            {
                std.debug.print(
                    "FAIL {s} ({s}): PC={x:0>4} SP={x:0>4} AF={x:0>4} BC={x:0>4} DE={x:0>4} " ++
                        "HL={x:0>4} IME={}\n",
                    .{
                        entry.name, tc.name,
                        cpu.pc,     cpu.sp,
                        cpu.af(),   cpu.bc(),
                        cpu.de(),   cpu.hl(),
                        cpu.ime,
                    },
                );
                return error.TestExpectedEqual;
            }
            if (!is_halt_or_stop) {
                try expectEqual(@as(usize, m_cycles), tc.cycles.array.items.len);
            }
            for (tc.final.ram) |pair| {
                const got = bus.ram[pair[0]];
                const exp: u8 = @truncate(pair[1]);
                if (got != exp) {
                    std.debug.print(
                        "FAIL RAM {s} ({s}) at {x:0>4}: got {x:0>2} exp {x:0>2}\n",
                        .{ entry.name, tc.name, pair[0], got, exp },
                    );
                    return error.TestExpectedEqual;
                }
            }
            cases += 1;
        }
        files += 1;
    }

    try expect(files >= 500);
    try expect(cases >= 500_000);
}
