const std = @import("std");

pub const Location = struct {
    bank: u8,
    addr: u16,
};

pub const Entry = struct {
    name: []const u8,
    loc: Location,
};

pub const Table = struct {
    backing: []u8 = &.{},
    map: std.StringHashMapUnmanaged(Location) = .empty,
    entries: std.ArrayList(Entry) = .empty,

    pub fn deinit(self: *Table, allocator: std.mem.Allocator) void {
        self.map.deinit(allocator);
        self.entries.deinit(allocator);
        if (self.backing.len > 0) allocator.free(self.backing);
    }

    /// Parses an RGBDS `.sym` file (`<hex_bank>:<hex_addr> <symbol>`).
    /// Owns an internal copy of `content` freed by `deinit`.
    pub fn parse(allocator: std.mem.Allocator, content: []const u8) !Table {
        var table: Table = .{
            .backing = try allocator.dupe(u8, content),
        };
        errdefer table.deinit(allocator);

        var lines = std.mem.splitScalar(u8, table.backing, '\n');
        while (lines.next()) |raw| {
            const no_cr = std.mem.trimEnd(u8, raw, "\r");
            const no_comment = if (std.mem.indexOfScalar(u8, no_cr, ';')) |i|
                no_cr[0..i]
            else
                no_cr;
            const line = std.mem.trim(u8, no_comment, " \t");
            if (line.len == 0) continue;

            const sep = std.mem.indexOfAny(u8, line, " \t") orelse continue;
            const loc_str = line[0..sep];
            const name = std.mem.trim(u8, line[sep + 1 ..], " \t");
            if (name.len == 0) continue;

            const colon = std.mem.indexOfScalar(u8, loc_str, ':') orelse continue;
            const bank = std.fmt.parseUnsigned(u8, loc_str[0..colon], 16) catch continue;
            const addr = std.fmt.parseUnsigned(u16, loc_str[colon + 1 ..], 16) catch continue;

            const loc: Location = .{ .bank = bank, .addr = addr };
            try table.map.put(allocator, name, loc);
            try table.entries.append(allocator, .{ .name = name, .loc = loc });
        }

        return table;
    }

    pub fn get(self: *const Table, name: []const u8) ?Location {
        return self.map.get(name);
    }

    pub fn require(self: *const Table, name: []const u8) !Location {
        return self.map.get(name) orelse error.MissingSymbol;
    }

    pub fn requireAddr(self: *const Table, name: []const u8) !u16 {
        return (try self.require(name)).addr;
    }

    /// Finds the closest symbol at or before `(bank, addr)` for diagnostics.
    pub fn nearest(self: *const Table, bank: u8, addr: u16) ?Entry {
        var best: ?Entry = null;
        for (self.entries.items) |e| {
            const bank_match = if (addr >= 0x4000 and addr < 0x8000)
                e.loc.bank == bank
            else if (addr < 0x4000)
                e.loc.bank == 0
            else
                true;
            if (!bank_match or e.loc.addr > addr) continue;
            if (best == null or e.loc.addr >= best.?.loc.addr) {
                best = e;
            }
        }
        return best;
    }
};
