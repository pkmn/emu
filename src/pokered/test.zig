const build_options = @import("build_options");
const emu = @import("emu");
const std = @import("std");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const gb = emu.gb;
const pokered = emu.pokered;
const Action = pokered.Action;
const LinkBattle = pokered.LinkBattle;
const Outcome = pokered.Outcome;
const PartyMon = pokered.PartyMon;
const Setup = pokered.Setup;
const Symbols = pokered.Symbols;
const Type = pokered.Type;

const LoadedRom = struct {
    rom: []u8,
    sym: gb.Sym,
    syms: Symbols,

    fn load(alloc: std.mem.Allocator, io: std.Io) !LoadedRom {
        const cwd = std.Io.Dir.cwd();
        const rom = try cwd.readFileAlloc(
            io,
            build_options.rom,
            alloc,
            .limited(2 * 1024 * 1024),
        );
        errdefer alloc.free(rom);

        const sym_text = try cwd.readFileAlloc(
            io,
            build_options.sym,
            alloc,
            .limited(4 * 1024 * 1024),
        );
        defer alloc.free(sym_text);

        var sym = try gb.Sym.parse(alloc, sym_text);
        errdefer sym.deinit(alloc);

        const syms = try Symbols.resolve(rom, &sym);
        return .{ .rom = rom, .sym = sym, .syms = syms };
    }

    fn deinit(self: *LoadedRom, alloc: std.mem.Allocator) void {
        self.sym.deinit(alloc);
        alloc.free(self.rom);
    }
};

fn makeMon(
    species: u8,
    hp: u16,
    max_hp: u16,
    spe: u16,
    type1: u8,
    type2: u8,
    moves: []const u8,
) PartyMon {
    var mon: PartyMon = .{
        .species = species,
        .hp = hp,
        .type1 = type1,
        .type2 = type2,
        .level = 100,
        .stats = .{ .hp = max_hp, .atk = 250, .def = 200, .spe = spe, .spc = 250 },
    };
    for (moves, 0..) |m, i| {
        mon.moves[i] = .{ .id = m, .pp = 0xC0 | 10 };
    }
    return mon;
}

test "Symbols.resolve and PokedexOrder bijection" {
    const alloc = std.testing.allocator;
    var loaded = try LoadedRom.load(alloc, std.testing.io);
    defer loaded.deinit(alloc);

    const syms = &loaded.syms;

    // Known pokered internal IDs
    try expectEqual(@as(u8, 0x01), syms.dexToInternal(112)); // Rhydon
    try expectEqual(@as(u8, 0x15), syms.dexToInternal(151)); // Mew
    try expectEqual(@as(u8, 0x54), syms.dexToInternal(25)); // Pikachu
    try expectEqual(@as(u8, 0x83), syms.dexToInternal(150)); // Mewtwo
    try expectEqual(@as(u8, 0x99), syms.dexToInternal(1)); // Bulbasaur

    // All 151 Gen 1 National Dex IDs roundtrip bijectively
    var seen: [256]bool = @splat(false);
    for (1..152) |dex| {
        const d: u8 = @intCast(dex);
        const internal = syms.dexToInternal(d);
        try expect(internal != 0);
        try expect(!seen[internal]);
        seen[internal] = true;
        try expectEqual(d, syms.internalToDex(internal));
    }
    try expectEqual(@as(u8, 0), syms.dexToInternal(0));
    try expectEqual(@as(u8, 0), syms.internalToDex(0));
}

test "state injection, extraction, and mirror check" {
    const alloc = std.testing.allocator;
    var loaded = try LoadedRom.load(alloc, std.testing.io);
    defer loaded.deinit(alloc);

    const syms = &loaded.syms;

    var setup: Setup = .{
        .rng_list = .{ 11, 22, 33, 44, 55, 66, 77, 88, 99 },
        .rng_index = 5,
    };
    setup.p1.count = 2;
    setup.p1.pokemon[0] = makeMon(1, 250, 300, 180, Type.GRASS, Type.POISON, &.{ 33, 45 });
    setup.p1.pokemon[0].status = 0x02; // SLP 2
    setup.p1.pokemon[1] = makeMon(4, 280, 280, 210, Type.FIRE, Type.FIRE, &.{ 10, 52 });
    setup.p2.count = 1;
    setup.p2.pokemon[0] = makeMon(7, 290, 290, 175, Type.WATER, Type.WATER, &.{ 33, 39 });

    var gb1: gb.Machine = undefined;
    gb1.init(loaded.rom);
    var gb2: gb.Machine = undefined;
    gb2.init(loaded.rom);
    pokered.state.injectConsole(&gb1, syms, &setup, true);
    pokered.state.injectConsole(&gb2, syms, &setup, false);

    try expectEqual(
        pokered.symbols.USING_INTERNAL_CLOCK,
        gb1.bus.readByteDirect(syms.hSerialConnectionStatus),
    );
    try expectEqual(
        pokered.symbols.USING_EXTERNAL_CLOCK,
        gb2.bus.readByteDirect(syms.hSerialConnectionStatus),
    );
    try expect(!gb1.bus.serial_transfer);
    try expect(gb2.bus.serial_transfer and !gb2.bus.serial_internal_clock);

    const s1 = pokered.state.extractConsole(&gb1.bus, syms);
    const s2 = pokered.state.extractConsole(&gb2.bus, syms);
    try expect(pokered.state.checkMirror(&s1, &s2) == null);
    try expectEqual(setup.rng_index, s1.rng_index);
    try expectEqual(setup.rng_list, s1.rng_list);
    try expectEqual(setup.p1.pokemon[0], s1.player.pokemon[0]);
    try expectEqual(setup.p1.pokemon[1], s1.player.pokemon[1]);
    try expectEqual(setup.p2.pokemon[0], s1.enemy.pokemon[0]);

    // Mirror check catches a single-byte desync
    gb2.bus.writeByteDirect(syms.wLinkBattleRandomNumberListIndex, s2.rng_index ^ 1);
    const s2_bad = pokered.state.extractConsole(&gb2.bus, syms);
    try expect(pokered.state.checkMirror(&s1, &s2_bad) != null);
}

fn runScript(
    loaded: *const LoadedRom,
    setup: *const Setup,
    script: []const [2]Action,
    opts: pokered.Options,
) !struct {
    outcome: Outcome,
    snap: pokered.ConsoleSnapshot,
    instructions: u64,
} {
    var lb: LinkBattle = undefined;
    lb.init(loaded.rom, &loaded.syms, opts);
    lb.reset(setup);

    const start_out = lb.start();
    try expectEqual(Outcome.turn_start, start_out);

    var last_out = start_out;
    for (script) |pair| {
        last_out = lb.step(pair[0], pair[1]);
        switch (last_out) {
            .turn_start, .faint_switch => {},
            .battle_end => break,
            else => return error.TestExpectedEqual,
        }
    }
    return .{
        .outcome = last_out,
        .snap = lb.snapshot().gb1,
        .instructions = lb.total_instructions,
    };
}

test "LinkBattle 1v1 speed ties, switches, double-KO, and skip_gfx equivalence" {
    const alloc = std.testing.allocator;
    var loaded = try LoadedRom.load(alloc, std.testing.io);
    defer loaded.deinit(alloc);

    const m1: Action = .{ .move = 1 };
    const sw1: Action = .{ .switch_to = 1 };
    const pass: Action = .pass;

    // 1. Speed tie 1v1: rng[0] = 128 (P1 host wins) vs 127 (P2 wins)
    {
        var setup: Setup = .{
            .rng_list = .{ 128, 250, 220, 10, 250, 220, 10, 10, 10 },
        };
        setup.p1.count = 1;
        // Hyper Beam (move 63)
        setup.p1.pokemon[0] = makeMon(150, 1, 415, 358, Type.PSYCHIC, Type.PSYCHIC, &.{63});
        setup.p2.count = 1;
        setup.p2.pokemon[0] = makeMon(150, 1, 415, 358, Type.PSYCHIC, Type.PSYCHIC, &.{63});

        const r1 = try runScript(&loaded, &setup, &.{.{ m1, m1 }}, .{});
        try expectEqual(Outcome{ .battle_end = .p1 }, r1.outcome);

        setup.rng_list[0] = 127;
        const r2 = try runScript(&loaded, &setup, &.{.{ m1, m1 }}, .{});
        try expectEqual(Outcome{ .battle_end = .p2 }, r2.outcome);
    }

    // 2. Voluntary switch + single-KO faint replacement switch + strict vs skip_gfx equivalence
    {
        var setup: Setup = .{
            .rng_list = .{ 100, 50, 200, 10, 20, 30, 40, 60, 70 },
        };
        setup.p1.count = 2;
        setup.p1.pokemon[0] = makeMon(1, 293, 293, 188, Type.GRASS, Type.POISON, &.{ 33, 45 });
        setup.p1.pokemon[1] = makeMon(4, 281, 281, 228, Type.FIRE, Type.FIRE, &.{ 10, 52 });
        setup.p2.count = 2;
        setup.p2.pokemon[0] = makeMon(7, 10, 291, 184, Type.WATER, Type.WATER, &.{ 33, 39 });
        setup.p2.pokemon[1] = makeMon(
            25,
            273,
            273,
            278,
            Type.ELECTRIC,
            Type.ELECTRIC,
            &.{ 84, 45 },
        );

        const script = [_][2]Action{
            .{ sw1, m1 }, // P1 voluntary switch to Charmander, P2 uses Tackle
            .{ m1, m1 }, // Charmander KOs Squirtle -> faint_switch for P2
            .{ pass, sw1 }, // P2 sends out Pikachu
            .{ m1, m1 }, // Normal turn
        };
        const strict = try runScript(&loaded, &setup, &script, .{ .skip_gfx = false });
        const fast = try runScript(&loaded, &setup, &script, .{ .skip_gfx = true });
        try expectEqual(strict.outcome, fast.outcome);
        try expectEqual(strict.snap, fast.snap);
        try expect(fast.instructions < strict.instructions);
    }

    // 3. Double-KO Explosion: 1v1 Tie and 2v2 dual faint switch
    {
        var setup: Setup = .{
            .rng_list = .{ 10, 20, 30, 40, 50, 60, 70, 80, 90 },
        };
        setup.p1.count = 1;
        // Explosion (move 153) vs Splash (move 150)
        setup.p1.pokemon[0] = makeMon(101, 100, 323, 378, Type.ELECTRIC, Type.ELECTRIC, &.{153});
        setup.p2.count = 1;
        setup.p2.pokemon[0] = makeMon(113, 1, 703, 198, Type.NORMAL, Type.NORMAL, &.{150});

        const r1 = try runScript(&loaded, &setup, &.{.{ m1, m1 }}, .{});
        try expectEqual(Outcome{ .battle_end = .tie }, r1.outcome);

        setup.p1.count = 2;
        setup.p1.pokemon[1] = makeMon(25, 273, 273, 278, Type.ELECTRIC, Type.ELECTRIC, &.{33});
        setup.p2.count = 2;
        setup.p2.pokemon[1] = makeMon(19, 263, 263, 242, Type.NORMAL, Type.NORMAL, &.{33});

        const r2 = try runScript(&loaded, &setup, &.{
            .{ m1, m1 },
            .{ sw1, sw1 },
            .{ m1, m1 },
        }, .{});
        try expectEqual(Outcome.turn_start, r2.outcome);
    }
}

fn runRomRoutine(m: *gb.Machine, loc: gb.sym.Location) void {
    const sentinel: u16 = 0xDFFF;
    if (loc.addr >= 0x4000) m.bus.setRomBank(loc.bank);
    m.cpu.sp = 0xDF00;
    m.cpu.push16(&m.bus, sentinel);
    m.cpu.pc = loc.addr;
    while (m.cpu.pc != sentinel) {
        _ = m.step();
    }
}

test "bit-exact leaf hooks match real SM83 pokered execution" {
    const alloc = std.testing.allocator;
    var loaded = try LoadedRom.load(alloc, std.testing.io);
    defer loaded.deinit(alloc);
    const syms = &loaded.syms;

    var real: gb.Machine = undefined;
    var fast: gb.Machine = undefined;
    real.init(loaded.rom);
    fast.init(loaded.rom);

    // 1. CopyData (disjoint and overlapping forward)
    {
        real.reset();
        fast.reset();
        for (0..32) |i| {
            const v: u8 = @intCast((i * 7 + 3) & 0xFF);
            real.bus.writeByteDirect(0xC100 + @as(u16, @intCast(i)), v);
            fast.bus.writeByteDirect(0xC100 + @as(u16, @intCast(i)), v);
        }
        inline for (.{ &real, &fast }) |m| {
            m.cpu.setHL(0xC100);
            m.cpu.setDE(0xC200);
            m.cpu.setBC(32);
        }
        runRomRoutine(&real, syms.copy_data);
        fast.cpu.sp = 0xDF00;
        fast.cpu.push16(&fast.bus, 0xDFFF);
        pokered.hooks.handleCopyData(&fast);
        try expectEqual(real.cpu, fast.cpu);
        for (0..32) |i| {
            try expectEqual(
                real.bus.readByteDirect(0xC200 + @as(u16, @intCast(i))),
                fast.bus.readByteDirect(0xC200 + @as(u16, @intCast(i))),
            );
        }

        real.reset();
        fast.reset();
        inline for (.{ &real, &fast }) |m| {
            m.bus.writeByteDirect(0xC100, 0xAB);
            m.cpu.setHL(0xC100);
            m.cpu.setDE(0xC101);
            m.cpu.setBC(16);
        }
        runRomRoutine(&real, syms.copy_data);
        fast.cpu.sp = 0xDF00;
        fast.cpu.push16(&fast.bus, 0xDFFF);
        pokered.hooks.handleCopyData(&fast);
        try expectEqual(real.cpu, fast.cpu);
        for (0..17) |i| {
            try expectEqual(
                real.bus.readByteDirect(0xC100 + @as(u16, @intCast(i))),
                fast.bus.readByteDirect(0xC100 + @as(u16, @intCast(i))),
            );
        }
    }

    // 2. FillMemory
    {
        real.reset();
        fast.reset();
        inline for (.{ &real, &fast }) |m| {
            m.cpu.setHL(0xC300);
            m.cpu.setBC(25);
            m.cpu.a = 0x5A;
            m.cpu.setDE(0x1234);
        }
        runRomRoutine(&real, syms.fill_memory);
        fast.cpu.sp = 0xDF00;
        fast.cpu.push16(&fast.bus, 0xDFFF);
        pokered.hooks.handleFillMemory(&fast);
        try expectEqual(real.cpu, fast.cpu);
        for (0..25) |i| {
            try expectEqual(@as(u8, 0x5A), fast.bus.readByteDirect(0xC300 + @as(u16, @intCast(i))));
        }
    }

    // 3. AddNTimes (n=0, no-carry, and carry)
    for ([_]struct { hl: u16, bc: u16, a: u8 }{
        .{ .hl = 0x1000, .bc = 0x002C, .a = 0 },
        .{ .hl = 0x1000, .bc = 0x002C, .a = 5 },
        .{ .hl = 0xFF00, .bc = 0x0100, .a = 1 },
        .{ .hl = 0x8000, .bc = 0x4000, .a = 2 },
    }) |tc| {
        real.reset();
        fast.reset();
        inline for (.{ &real, &fast }) |m| {
            m.cpu.setHL(tc.hl);
            m.cpu.setBC(tc.bc);
            m.cpu.a = tc.a;
        }
        runRomRoutine(&real, syms.add_n_times);
        fast.cpu.sp = 0xDF00;
        fast.cpu.push16(&fast.bus, 0xDFFF);
        pokered.hooks.handleAddNTimes(&fast);
        try expectEqual(real.cpu, fast.cpu);
    }

    // 4. IsInRestOfArray (found and not found)
    for ([_]u8{ 0x22, 0x99 }) |needle| {
        real.reset();
        fast.reset();
        const arr = [_]u8{ 0x11, 0xAA, 0x22, 0xBB, 0x33, 0xCC, 0xFF };
        real.bus.writeSliceDirect(0xC400, &arr);
        fast.bus.writeSliceDirect(0xC400, &arr);
        inline for (.{ &real, &fast }) |m| {
            m.cpu.setHL(0xC400);
            m.cpu.setDE(2);
            m.cpu.b = 0;
            m.cpu.a = needle;
        }
        runRomRoutine(&real, syms.is_in_rest_of_array);
        fast.cpu.sp = 0xDF00;
        fast.cpu.push16(&fast.bus, 0xDFFF);
        pokered.hooks.handleIsInRestOfArray(&fast);
        try expectEqual(real.cpu, fast.cpu);
    }

    // 5. Multiply
    for ([_]struct { m: u24, k: u8 }{
        .{ .m = 0, .k = 0 },
        .{ .m = 12345, .k = 0 },
        .{ .m = 0x012345, .k = 0xFE },
        .{ .m = 0xFFFFFF, .k = 0xFF },
    }) |tc| {
        real.reset();
        fast.reset();
        inline for (.{ &real, &fast }) |m| {
            m.bus.writeByteDirect(syms.hLoadedROMBank, 1);
            m.bus.writeByteDirect(syms.hMultiplicand, @truncate(tc.m >> 16));
            m.bus.writeByteDirect(syms.hMultiplicand + 1, @truncate(tc.m >> 8));
            m.bus.writeByteDirect(syms.hMultiplicand + 2, @truncate(tc.m));
            m.bus.writeByteDirect(syms.hMultiplier, tc.k);
            m.cpu.setHL(0xCAFE);
            m.cpu.setBC(0xBEEF);
        }
        runRomRoutine(&real, syms.multiply);
        fast.cpu.sp = 0xDF00;
        fast.cpu.push16(&fast.bus, 0xDFFF);
        pokered.hooks.handleMultiply(&fast, syms);
        try expectEqual(real.cpu, fast.cpu);
        for (0..4) |i| {
            try expectEqual(
                real.bus.readByteDirect(syms.hProduct + @as(u16, @intCast(i))),
                fast.bus.readByteDirect(syms.hProduct + @as(u16, @intCast(i))),
            );
        }
    }

    // 6. Divide (b = 2, 3, 4)
    for ([_]struct { d: u32, div: u8, b: u8 }{
        .{ .d = 0, .div = 5, .b = 4 },
        .{ .d = 0xFFFF0000, .div = 1, .b = 2 },
        .{ .d = 0x12340000, .div = 37, .b = 2 },
        .{ .d = 0x12345600, .div = 97, .b = 3 },
        .{ .d = 0x01234567, .div = 255, .b = 4 },
        .{ .d = 0xFFFFFFFF, .div = 255, .b = 4 },
    }) |tc| {
        real.reset();
        fast.reset();
        inline for (.{ &real, &fast }) |m| {
            m.bus.writeByteDirect(syms.hLoadedROMBank, 1);
            m.bus.writeByteDirect(syms.hDividend, @truncate(tc.d >> 24));
            m.bus.writeByteDirect(syms.hDividend + 1, @truncate(tc.d >> 16));
            m.bus.writeByteDirect(syms.hDividend + 2, @truncate(tc.d >> 8));
            m.bus.writeByteDirect(syms.hDividend + 3, @truncate(tc.d));
            m.bus.writeByteDirect(syms.hDivisor, tc.div);
            m.cpu.b = tc.b;
            m.cpu.setHL(0x1111);
            m.cpu.setDE(0x2222);
        }
        runRomRoutine(&real, syms.divide);
        fast.cpu.sp = 0xDF00;
        fast.cpu.push16(&fast.bus, 0xDFFF);
        pokered.hooks.handleDivide(&fast, syms);
        try expectEqual(real.cpu, fast.cpu);
        for (0..5) |i| {
            try expectEqual(
                real.bus.readByteDirect(syms.hQuotient + @as(u16, @intCast(i))),
                fast.bus.readByteDirect(syms.hQuotient + @as(u16, @intCast(i))),
            );
        }
    }

    // 7. GetName (MOVE_NAME)
    {
        const move_names = try loaded.sym.require("MoveNames");
        for ([_]u8{ 1, 33, 85, 165 }) |move_id| {
            real.reset();
            fast.reset();
            inline for (.{ &real, &fast }) |m| {
                m.bus.writeByteDirect(syms.hLoadedROMBank, 0x0F);
                m.bus.setRomBank(0x0F);
                m.bus.writeByteDirect(syms.wNameListIndex, move_id);
                m.bus.writeByteDirect(syms.wNameListType, 2); // MOVE_NAME
                m.bus.writeByteDirect(syms.wPredefBank, move_names.bank);
                m.cpu.setDE(0x1234);
                m.cpu.setBC(0x5678);
                m.cpu.setHL(0x9ABC);
            }
            runRomRoutine(&real, syms.get_name);
            fast.cpu.sp = 0xDF00;
            fast.cpu.push16(&fast.bus, 0xDFFF);
            pokered.hooks.handleGetName(&fast, syms);
            try expectEqual(real.cpu, fast.cpu);
            for (0..20) |i| {
                try expectEqual(
                    real.bus.readByteDirect(syms.wNameBuffer + @as(u16, @intCast(i))),
                    fast.bus.readByteDirect(syms.wNameBuffer + @as(u16, @intCast(i))),
                );
            }
            try expectEqual(
                real.bus.readU16BE(syms.wUnusedNamePointer),
                fast.bus.readU16BE(syms.wUnusedNamePointer),
            );
        }
    }
}
