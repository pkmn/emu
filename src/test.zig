const emu = @import("emu.zig");
const std = @import("std");

test {
    std.testing.refAllDecls(emu);
    _ = @import("gb/test.zig");
}
