const gb = @import("gb.zig");
const std = @import("std");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;

const FlatBus = struct {
    ram: [65536]u8 = @splat(0),

    pub inline fn read(self: *const FlatBus, addr: u16) u8 {
        return self.ram[addr];
    }

    pub inline fn write(self: *FlatBus, addr: u16, val: u8) void {
        self.ram[addr] = val;
    }
};

fn testRom(comptime banks: usize) [banks * 0x4000]u8 {
    return @splat(0);
}

test "CPU arithmetic flags DAA" {
    var bus: FlatBus = .{};
    // LD A, 0x15; ADD A, 0x27; DAA; SUB 0x18; DAA; HALT
    const prog = [_]u8{ 0x3E, 0x15, 0xC6, 0x27, 0x27, 0xD6, 0x18, 0x27, 0x76 };
    @memcpy(bus.ram[0x0100 .. 0x0100 + prog.len], &prog);

    var cpu: gb.Cpu = .{ .pc = 0x0100, .sp = 0xFFFE };
    _ = cpu.step(&bus); // LD A, 0x15
    try expectEqual(@as(u8, 0x15), cpu.a);
    _ = cpu.step(&bus); // ADD A, 0x27 -> 0x3C
    try expectEqual(@as(u8, 0x3C), cpu.a);
    _ = cpu.step(&bus); // DAA -> 0x42 (BCD 15 + 27 = 42)
    try expectEqual(@as(u8, 0x42), cpu.a);
    try expect(!cpu.flagZ());
    try expect(!cpu.flagC());
    _ = cpu.step(&bus); // SUB 0x18
    _ = cpu.step(&bus); // DAA -> 0x24 (BCD 42 - 18 = 24)
    try expectEqual(@as(u8, 0x24), cpu.a);
    try expect(cpu.flagN());
    _ = cpu.step(&bus); // HALT
    try expect(cpu.halted);
}

test "CPU EI delay" {
    var bus: FlatBus = .{};
    // EI; NOP; NOP
    bus.ram[0x0100] = 0xFB;
    bus.ram[0x0101] = 0x00;
    bus.ram[0x0102] = 0x00;
    // Serial interrupt handler at 0x0058: LD A, 0x42; RETI
    bus.ram[0x0058] = 0x3E;
    bus.ram[0x0059] = 0x42;
    bus.ram[0x005A] = 0xD9;
    bus.ram[0xFFFF] = gb.cpu.INT_SERIAL;
    bus.ram[0xFF0F] = gb.cpu.INT_SERIAL;

    var cpu: gb.Cpu = .{ .pc = 0x0100, .sp = 0xD000 };
    // EI takes effect AFTER the following instruction
    _ = cpu.step(&bus);
    try expect(!cpu.ime);
    try expectEqual(@as(u16, 0x0101), cpu.pc);
    // NOP executes, then IME becomes true
    _ = cpu.step(&bus);
    try expect(cpu.ime);
    try expectEqual(@as(u16, 0x0102), cpu.pc);
    // Now serial interrupt fires
    try expectEqual(@as(u8, 5), cpu.step(&bus));
    try expect(!cpu.ime);
    try expectEqual(@as(u16, 0x0058), cpu.pc);
    try expectEqual(@as(u8, 0), bus.ram[0xFF0F]);
    // Handler runs and RETI restores PC and IME
    _ = cpu.step(&bus);
    _ = cpu.step(&bus);
    try expectEqual(@as(u8, 0x42), cpu.a);
    try expectEqual(@as(u16, 0x0102), cpu.pc);
    try expect(cpu.ime);
}

test "CPU interrupt priority" {
    var bus: FlatBus = .{};
    // VBlank ISR at 0x0040: RETI; Serial ISR at 0x0058: RETI
    bus.ram[0x0040] = 0xD9;
    bus.ram[0x0058] = 0xD9;
    bus.ram[0xFFFF] = gb.cpu.INT_VBLANK | gb.cpu.INT_SERIAL;
    bus.ram[0xFF0F] = gb.cpu.INT_VBLANK | gb.cpu.INT_SERIAL;

    var cpu: gb.Cpu = .{ .pc = 0x0100, .sp = 0xD000, .ime = true };
    // VBlank (bit 0) wins over Serial (bit 3)
    try expectEqual(@as(u8, 5), cpu.step(&bus));
    try expectEqual(@as(u16, 0x0040), cpu.pc);
    try expectEqual(gb.cpu.INT_SERIAL, bus.ram[0xFF0F]);
    // RETI re-enables IME, then Serial fires next
    _ = cpu.step(&bus);
    try expectEqual(@as(u16, 0x0100), cpu.pc);
    try expectEqual(@as(u8, 5), cpu.step(&bus));
    try expectEqual(@as(u16, 0x0058), cpu.pc);
    try expectEqual(@as(u8, 0), bus.ram[0xFF0F]);
}

test "CPU HALT wake IME disabled" {
    var bus: FlatBus = .{};
    // HALT; LD A, 0x99
    bus.ram[0x0100] = 0x76;
    bus.ram[0x0101] = 0x3E;
    bus.ram[0x0102] = 0x99;
    bus.ram[0xFFFF] = gb.cpu.INT_SERIAL;

    var cpu: gb.Cpu = .{ .pc = 0x0100, .sp = 0xD000, .ime = false };
    _ = cpu.step(&bus); // HALT
    try expect(cpu.halted);
    _ = cpu.step(&bus); // Still halted with no pending interrupt
    try expect(cpu.halted);
    try expectEqual(@as(u16, 0x0101), cpu.pc);

    // Pending interrupt wakes CPU without jumping to ISR or clearing IF
    bus.ram[0xFF0F] = gb.cpu.INT_SERIAL;
    _ = cpu.step(&bus);
    try expect(!cpu.halted);
    try expectEqual(@as(u8, 0x99), cpu.a);
    try expectEqual(gb.cpu.INT_SERIAL, bus.ram[0xFF0F]);
}

test "CPU HALT bug" {
    var bus: FlatBus = .{};
    // HALT; INC A (0x3C) -> with IME=0 and IE&IF!=0, INC A is fetched twice
    bus.ram[0x0100] = 0x76;
    bus.ram[0x0101] = 0x3C;
    bus.ram[0xFFFF] = gb.cpu.INT_VBLANK;
    bus.ram[0xFF0F] = gb.cpu.INT_VBLANK;

    var cpu: gb.Cpu = .{ .pc = 0x0100, .sp = 0xD000, .ime = false, .a = 0 };
    _ = cpu.stepInstruction(&bus); // HALT triggers halt_bug
    try expect(!cpu.halted);
    try expect(cpu.halt_bug);
    _ = cpu.stepInstruction(&bus); // Executes INC A without advancing PC
    try expectEqual(@as(u8, 1), cpu.a);
    try expectEqual(@as(u16, 0x0101), cpu.pc);
    _ = cpu.stepInstruction(&bus); // Executes INC A again, now advancing PC
    try expectEqual(@as(u8, 2), cpu.a);
    try expectEqual(@as(u16, 0x0102), cpu.pc);
}

test "CPU stack SP signed offset" {
    var bus: FlatBus = .{};
    // ADD SP, -1 (0xE8 0xFF); LD HL, SP+2 (0xF8 0x02)
    bus.ram[0x0100] = 0xE8;
    bus.ram[0x0101] = 0xFF;
    bus.ram[0x0102] = 0xF8;
    bus.ram[0x0103] = 0x02;

    var cpu: gb.Cpu = .{ .pc = 0x0100, .sp = 0xD001 };
    cpu.setAF(0x12FF);
    try expectEqual(@as(u16, 0x12F0), cpu.af());

    _ = cpu.step(&bus);
    try expectEqual(@as(u16, 0xD000), cpu.sp);
    try expect(cpu.flagC());
    try expect(cpu.flagH());
    _ = cpu.step(&bus);
    try expectEqual(@as(u16, 0xD002), cpu.hl());
    try expect(!cpu.flagC());
    try expect(!cpu.flagH());
}

test "Machine PC trap hook" {
    var rom = testRom(2);
    // 0x0100: CALL 0x0200; LD B, 0x77
    rom[0x0100] = 0xCD;
    rom[0x0101] = 0x00;
    rom[0x0102] = 0x02;
    rom[0x0103] = 0x06;
    rom[0x0104] = 0x77;
    // 0x0200: LD A, 0x11; RET
    rom[0x0200] = 0x3E;
    rom[0x0201] = 0x11;
    rom[0x0202] = 0xC9;

    var m: gb.Machine = undefined;
    m.init(&rom);
    m.cpu.pc = 0x0100;
    m.cpu.sp = 0xD000;
    m.bus.addTrap(gb.Trap.ANY_BANK, 0x0200, 42);

    try expectEqual(@as(?u16, null), m.step()); // CALL 0x0200
    try expectEqual(@as(?u16, 42), m.step()); // Hits trap at 0x0200 before executing LD A, 0x11
    try expectEqual(@as(u8, 0), m.cpu.a);
    // Synthetic return skips 0x0200 body
    m.cpu.a = 0x55;
    m.ret();
    try expectEqual(@as(u16, 0x0103), m.cpu.pc);
    try expectEqual(@as(?u16, null), m.step()); // LD B, 0x77
    try expectEqual(@as(u8, 0x55), m.cpu.a);
    try expectEqual(@as(u8, 0x77), m.cpu.b);

    // stepNoTrap executes past a trap at current PC
    m.cpu.pc = 0x0200;
    m.stepNoTrap();
    try expectEqual(@as(u8, 0x11), m.cpu.a);
}

test "Bus MBC3 ROM banking" {
    var rom = testRom(4);
    rom[0x0000] = 0xAA;
    rom[0x4000] = 0x11; // bank 1
    rom[0x8000] = 0x22; // bank 2
    rom[0xC000] = 0x33; // bank 3

    var bus: gb.Bus = undefined;
    bus.init(&rom);
    try expectEqual(@as(u8, 0xAA), bus.read(0x0000));
    try expectEqual(@as(u8, 0x11), bus.read(0x4000));

    // Bank 0 remaps to bank 1
    bus.write(0x2000, 0);
    try expectEqual(@as(u8, 0x11), bus.read(0x4000));
    bus.write(0x2000, 2);
    try expectEqual(@as(u8, 0x22), bus.read(0x4000));
    // Wraps against 4-bank mask (7 & 3 == 3)
    bus.write(0x2000, 7);
    try expectEqual(@as(u8, 0x33), bus.read(0x4000));
    try expectEqual(@as(u8, 0x22), bus.readRomBank(2, 0x4000));
    try expectEqual(@as(u8, 0xAA), bus.readRomBank(2, 0x0000));
}

test "Bus MBC3 SRAM banking" {
    const rom = testRom(2);
    var bus: gb.Bus = undefined;
    bus.init(&rom);

    // Disabled SRAM reads 0xFF and ignores writes
    bus.write(0xA000, 0x12);
    try expectEqual(@as(u8, 0xFF), bus.read(0xA000));

    // Enable SRAM (lower nibble 0x0A)
    bus.write(0x0000, 0x0A);
    bus.write(0x4000, 0);
    bus.write(0xA000, 0x12);
    bus.write(0x4000, 2);
    bus.write(0xA000, 0x34);
    try expectEqual(@as(u8, 0x34), bus.read(0xA000));
    bus.write(0x4000, 0);
    try expectEqual(@as(u8, 0x12), bus.read(0xA000));

    // RTC register select (>= 0x08) reads 0 and does not corrupt SRAM
    bus.write(0x4000, 0x08);
    bus.write(0xA000, 0x99);
    try expectEqual(@as(u8, 0x00), bus.read(0xA000));
    bus.write(0x4000, 0);
    try expectEqual(@as(u8, 0x12), bus.read(0xA000));
}

test "Bus echo RAM mirror" {
    const rom = testRom(2);
    var bus: gb.Bus = undefined;
    bus.init(&rom);

    bus.write(0xC123, 0xAB);
    try expectEqual(@as(u8, 0xAB), bus.read(0xE123));
    bus.write(0xE456, 0xCD);
    try expectEqual(@as(u8, 0xCD), bus.read(0xC456));
}

test "Bus OAM DMA transfer" {
    const rom = testRom(2);
    var bus: gb.Bus = undefined;
    bus.init(&rom);

    bus.writeByteDirect(0xC100, 0x5A);
    bus.writeByteDirect(0xC19F, 0xA5);
    bus.write(0xFF46, 0xC1);
    try expectEqual(@as(u8, 0x5A), bus.oam[0]);
    try expectEqual(@as(u8, 0xA5), bus.oam[0x9F]);
}

test "Bus DIV LY STAT hardware tick" {
    const rom = testRom(2);
    var bus: gb.Bus = undefined;
    bus.init(&rom);

    // 64 M-cycles = 256 T-cycles -> DIV increments by 1
    bus.tick(64);
    try expectEqual(@as(u8, 1), bus.read(0xFF00 + gb.IO.DIV));
    // Any write resets DIV
    bus.write(0xFF00 + gb.IO.DIV, 0xFF);
    try expectEqual(@as(u8, 0), bus.read(0xFF00 + gb.IO.DIV));

    // LY starts at 144 (VBlank -> STAT mode 1); 114 M-cycles = 456 T-cycles advances 1 scanline
    try expectEqual(@as(u8, 1), bus.read(0xFF00 + gb.IO.STAT) & 0x03);
    bus.vblank_irq = true;
    for (0..10) |_| bus.tick(114); // 144 -> 154 == 0
    try expectEqual(@as(u8, 0), bus.read(0xFF00 + gb.IO.LY));
    try expectEqual(@as(u8, 0), bus.read(0xFF00 + gb.IO.STAT) & 0x03);
    for (0..144) |_| bus.tick(114); // 0 -> 144 raises INT_VBLANK
    try expectEqual(@as(u8, 144), bus.read(0xFF00 + gb.IO.LY));
    try expect((bus.read(0xFF00 + gb.IO.IF) & gb.cpu.INT_VBLANK) != 0);
}

test "Bus JOYP matrix select" {
    const rom = testRom(2);
    var bus: gb.Bus = undefined;
    bus.init(&rom);

    // Press Right (bit 0 = 0) and A (bit 4 = 0)
    bus.joypad = 0xFF & ~@as(u8, 0x11);
    // Select d-pad (bit 4 low, bit 5 high)
    bus.write(0xFF00 + gb.IO.JOYP, 0x20);
    try expectEqual(@as(u8, 0x0E), bus.read(0xFF00 + gb.IO.JOYP) & 0x0F);
    // Select buttons (bit 5 low, bit 4 high)
    bus.write(0xFF00 + gb.IO.JOYP, 0x10);
    try expectEqual(@as(u8, 0x0E), bus.read(0xFF00 + gb.IO.JOYP) & 0x0F);
    // Neither selected
    bus.write(0xFF00 + gb.IO.JOYP, 0x30);
    try expectEqual(@as(u8, 0x0F), bus.read(0xFF00 + gb.IO.JOYP) & 0x0F);
}

test "Bus banked PC traps" {
    const rom = testRom(4);
    var bus: gb.Bus = undefined;
    bus.init(&rom);

    bus.addTrap(2, 0x4567, 7);
    bus.addTrap(gb.Trap.ANY_BANK, 0x0123, 9);
    bus.write(0x2000, 3);
    try expectEqual(@as(?u16, null), bus.lookupTrap(0x4567));
    bus.write(0x2000, 2);
    try expectEqual(@as(?u16, 7), bus.lookupTrap(0x4567));
    try expectEqual(@as(?u16, 9), bus.lookupTrap(0x0123));
    try expectEqual(@as(?u16, null), bus.lookupTrap(0xC000));
}

test "Bus uninitialized RAM tracking" {
    const rom = testRom(2);
    var bus: gb.Bus = undefined;
    bus.init(&rom);

    bus.track_uninit = true;
    bus.trace_pc = 0x4123;
    // peek does not record
    _ = bus.peek(0xC500);
    try expectEqual(@as(usize, 0), bus.uninit_count);

    // Duplicate uninit reads to the same address are deduplicated
    _ = bus.read(0xC500);
    _ = bus.read(0xC500);
    try expectEqual(@as(usize, 1), bus.uninit_count);
    try expectEqual(@as(u16, 0xC500), bus.uninit_reads[0].addr);
    try expectEqual(@as(u16, 0x4123), bus.uninit_reads[0].pc);

    // Written or markInitialized addresses are not flagged
    bus.write(0xC501, 0x77);
    _ = bus.read(0xC501);
    bus.markInitialized(0xFF90, 4);
    _ = bus.read(0xFF92);
    try expectEqual(@as(usize, 1), bus.uninit_count);

    // Uninitialized HRAM read is recorded
    _ = bus.read(0xFF95);
    try expectEqual(@as(usize, 2), bus.uninit_count);
    try expectEqual(@as(u16, 0xFF95), bus.uninit_reads[1].addr);
}

test "Bus big-endian 16-bit helpers" {
    const rom = testRom(2);
    var bus: gb.Bus = undefined;
    bus.init(&rom);

    bus.writeU16BE(0xC200, 0x1234);
    try expectEqual(@as(u8, 0x12), bus.readByteDirect(0xC200));
    try expectEqual(@as(u8, 0x34), bus.readByteDirect(0xC201));
    try expectEqual(@as(u16, 0x1234), bus.readU16BE(0xC200));

    bus.writeSliceDirect(0xC300, &.{ 0xDE, 0xAD, 0xBE, 0xEF });
    try expectEqual(@as(u16, 0xDEAD), bus.readU16BE(0xC300));
    try expectEqual(@as(u16, 0xBEEF), bus.readU16BE(0xC302));
}

test "Link master-slave serial transfer" {
    var rom = testRom(2);
    // Shared serial ISR at 0x0058: LDH A, (0x01) [rSB]; LD (0xC000), A; RETI
    const isr = [_]u8{ 0xF0, 0x01, 0xEA, 0x00, 0xC0, 0xD9 };
    @memcpy(rom[0x0058 .. 0x0058 + isr.len], &isr);
    // Program at 0x0100: EI; HALT; NOP (trap at 0x0102 after serial ISR returns)
    rom[0x0100] = 0xFB; // EI
    rom[0x0101] = 0x76; // HALT
    rom[0x0102] = 0x00; // NOP

    var link: gb.Link = undefined;
    link.init(&rom);
    // Master (gb1) sends 0xA5 with SC=0x81; slave (gb2) sends 0x5A with SC=0x80
    link.gb1.cpu.pc = 0x0100;
    link.gb1.cpu.sp = 0xD000;
    link.gb1.bus.write(0xFFFF, gb.cpu.INT_SERIAL);
    link.gb1.bus.write(0xFF00 + gb.IO.SB, 0xA5);
    link.gb1.bus.write(0xFF00 + gb.IO.SC, 0x81);
    link.gb1.bus.addTrap(gb.Trap.ANY_BANK, 0x0102, 1);

    link.gb2.cpu.pc = 0x0100;
    link.gb2.cpu.sp = 0xD000;
    link.gb2.bus.write(0xFFFF, gb.cpu.INT_SERIAL);
    link.gb2.bus.write(0xFF00 + gb.IO.SB, 0x5A);
    link.gb2.bus.write(0xFF00 + gb.IO.SC, 0x80);
    link.gb2.bus.addTrap(gb.Trap.ANY_BANK, 0x0102, 2);

    var done1 = false;
    var done2 = false;
    var steps: usize = 0;
    while (!done1 or !done2) : (steps += 1) {
        try expect(steps < 10_000);
        if (link.stepOne(done1, done2)) |ev| {
            if (ev.console == .gb1 and ev.trap == 1) done1 = true;
            if (ev.console == .gb2 and ev.trap == 2) done2 = true;
        }
    }

    try expectEqual(@as(u8, 0x5A), link.gb1.bus.readByteDirect(0xC000));
    try expectEqual(@as(u8, 0xA5), link.gb2.bus.readByteDirect(0xC000));
    try expectEqual(@as(u8, 0x01), link.gb1.bus.readByteDirect(0xFF00 + gb.IO.SC));
    try expectEqual(@as(u8, 0x00), link.gb2.bus.readByteDirect(0xFF00 + gb.IO.SC));
    try expect(link.gb1.cycles >= gb.link.SERIAL_TRANSFER_CYCLES);
}

test "Link master disconnected slave" {
    const rom = testRom(2);
    var link: gb.Link = undefined;
    link.init(&rom);

    link.gb1.bus.write(0xFF00 + gb.IO.SB, 0x33);
    link.gb1.bus.write(0xFF00 + gb.IO.SC, 0x81);
    link.tickSerial(false, false);
    try expect(link.serial_pending);

    link.gb1.cycles = gb.link.SERIAL_TRANSFER_CYCLES;
    link.gb2.cycles = gb.link.SERIAL_TRANSFER_CYCLES;
    link.tickSerial(false, false);

    try expect(!link.serial_pending);
    try expectEqual(@as(u8, 0xFF), link.gb1.bus.io[gb.IO.SB]);
    try expect((link.gb1.bus.io[gb.IO.IF] & gb.cpu.INT_SERIAL) != 0);
    try expect((link.gb2.bus.io[gb.IO.IF] & gb.cpu.INT_SERIAL) == 0);
}

test "Link paused console scheduling" {
    var rom = testRom(2);
    rom[0x0100] = 0x00; // NOP
    rom[0x0101] = 0x00; // NOP

    var link: gb.Link = undefined;
    link.init(&rom);
    link.gb1.cpu.pc = 0x0100;
    link.gb2.cpu.pc = 0x0100;
    link.gb1.bus.write(0xFF00 + gb.IO.SB, 0x11);
    link.gb1.bus.write(0xFF00 + gb.IO.SC, 0x81);
    link.gb2.bus.write(0xFF00 + gb.IO.SB, 0x22);
    link.gb2.bus.write(0xFF00 + gb.IO.SC, 0x80);

    // Start transfer at cycle 0, then pause gb1; stepping gb2 lets it reach cycle 1024 and finish
    link.tickSerial(false, false);
    try expect(link.serial_pending);
    link.gb2.cycles = gb.link.SERIAL_TRANSFER_CYCLES - 1;
    _ = link.stepOne(true, false);

    try expectEqual(@as(u16, 0x0100), link.gb1.cpu.pc);
    try expectEqual(@as(u16, 0x0101), link.gb2.cpu.pc);
    try expectEqual(@as(u8, 0x22), link.gb1.bus.io[gb.IO.SB]);
    try expectEqual(@as(u8, 0x11), link.gb2.bus.io[gb.IO.SB]);
}

test "Link runUntilTrap matches stepOne on serial transfer" {
    var rom = testRom(2);
    // Shared serial ISR at 0x0058: LDH A, (0x01) [rSB]; LD (0xC000), A; RETI
    const isr = [_]u8{ 0xF0, 0x01, 0xEA, 0x00, 0xC0, 0xD9 };
    @memcpy(rom[0x0058 .. 0x0058 + isr.len], &isr);
    // Program at 0x0100: EI; HALT; NOP (trap at 0x0102 after serial ISR returns)
    rom[0x0100] = 0xFB; // EI
    rom[0x0101] = 0x76; // HALT
    rom[0x0102] = 0x00; // NOP

    var link: gb.Link = undefined;
    link.init(&rom);
    link.gb1.cpu.pc = 0x0100;
    link.gb1.cpu.sp = 0xD000;
    link.gb1.bus.write(0xFFFF, gb.cpu.INT_SERIAL);
    link.gb1.bus.write(0xFF00 + gb.IO.SB, 0xA5);
    link.gb1.bus.write(0xFF00 + gb.IO.SC, 0x81);
    link.gb1.bus.addTrap(gb.Trap.ANY_BANK, 0x0102, 1);

    link.gb2.cpu.pc = 0x0100;
    link.gb2.cpu.sp = 0xD000;
    link.gb2.bus.write(0xFFFF, gb.cpu.INT_SERIAL);
    link.gb2.bus.write(0xFF00 + gb.IO.SB, 0x5A);
    link.gb2.bus.write(0xFF00 + gb.IO.SC, 0x80);
    link.gb2.bus.addTrap(gb.Trap.ANY_BANK, 0x0102, 2);

    var done1 = false;
    var done2 = false;
    while (!done1 or !done2) {
        switch (link.runUntilTrap(done1, done2, 10_000)) {
            .trap => |ev| {
                if (ev.console == .gb1 and ev.trap == 1) done1 = true;
                if (ev.console == .gb2 and ev.trap == 2) done2 = true;
            },
            .budget_exceeded => return error.TestUnexpectedResult,
        }
    }

    try expectEqual(@as(u8, 0x5A), link.gb1.bus.readByteDirect(0xC000));
    try expectEqual(@as(u8, 0xA5), link.gb2.bus.readByteDirect(0xC000));
    try expectEqual(@as(u8, 0x01), link.gb1.bus.readByteDirect(0xFF00 + gb.IO.SC));
    try expectEqual(@as(u8, 0x00), link.gb2.bus.readByteDirect(0xFF00 + gb.IO.SC));
    try expect(link.gb1.cycles >= gb.link.SERIAL_TRANSFER_CYCLES);
}

test "Sym RGBDS parser" {
    const sample =
        "; File generated by rgblink\r\n" ++
        "00:0100 Start\r\n" ++
        "0f:4000 InitOpponent\r\n" ++
        "0f:4123 MainInBattleLoop ; trailing comment\r\n" ++
        "00:d057 wBattleMon\r\n" ++
        "00:ffaa hSerialConnectionStatus\r\n";
    var syms = try gb.Sym.parse(std.testing.allocator, sample);
    defer syms.deinit(std.testing.allocator);

    const init_opp = try syms.require("InitOpponent");
    try expectEqual(@as(u8, 0x0F), init_opp.bank);
    try expectEqual(@as(u16, 0x4000), init_opp.addr);
    try expectEqual(@as(u16, 0xD057), try syms.requireAddr("wBattleMon"));
    try expectEqual(@as(u16, 0xFFAA), try syms.requireAddr("hSerialConnectionStatus"));
    try expectEqual(@as(?gb.sym.Location, null), syms.get("DoesNotExist"));
    try expectError(error.MissingSymbol, syms.require("DoesNotExist"));

    try expectEqualStrings("MainInBattleLoop", syms.nearest(0x0F, 0x4150).?.name);
    try expectEqualStrings("Start", syms.nearest(0x0F, 0x0150).?.name);
    try expectEqual(@as(?gb.sym.Entry, null), syms.nearest(0x02, 0x4150));
}

test "TrapTable patched 0xD3 traps preserve ROM reads and bank switching" {
    var rom = testRom(4);
    var patched = testRom(4);
    // Bank 0 at 0x0100: LD A, (0x0104) [reads trapped byte!]; NOP; LD (0x2000), A [switch bank 2];
    // JP 0x4000
    rom[0x0100] = 0xFA; // LD A, (a16)
    rom[0x0101] = 0x04;
    rom[0x0102] = 0x01;
    rom[0x0103] = 0x00; // NOP
    rom[0x0104] = 0x3E; // LD A, 2 (trapped at ROM0!)
    rom[0x0105] = 0x02;
    rom[0x0106] = 0xEA; // LD (0x2000), A -> switch to bank 2
    rom[0x0107] = 0x00;
    rom[0x0108] = 0x20;
    rom[0x0109] = 0xC3; // JP 0x4000
    rom[0x010A] = 0x00;
    rom[0x010B] = 0x40;
    // Bank 1 at 0x4000: NOP (not trapped)
    rom[0x4000] = 0x00;
    // Bank 2 at 0x4000: INC A (trapped in bank 2!)
    rom[0x8000] = 0x3C; // INC A
    rom[0x8001] = 0x00;

    var table: gb.TrapTable = undefined;
    table.init(&rom, &patched);
    table.addTrap(0, 0x0104, 10);
    table.addTrap(2, 0x4000, 20);
    try expectEqual(gb.bus.TRAP_OPCODE, patched[0x0104]);
    try expectEqual(gb.bus.TRAP_OPCODE, patched[0x8000]);

    var m: gb.Machine = undefined;
    m.initWithTraps(&table);
    m.cpu.pc = 0x0100;

    // Run until trap 10 at 0x0104; LD A, (0x0104) must read original 0x3E, NOT 0xD3!
    const r1 = m.runSlice(10_000, 10_000, false);
    try expectEqual(@as(?u16, 10), r1.trap);
    try expectEqual(@as(u16, 0x0104), m.cpu.pc);
    try expectEqual(@as(u8, 0x3E), m.cpu.a);
    try expectEqual(@as(u8, 0x3E), m.bus.peek(0x0104));

    // stepNoTrap executes original LD A, 2 at 0x0104
    m.stepNoTrap();
    try expectEqual(@as(u8, 2), m.cpu.a);
    try expectEqual(@as(u16, 0x0106), m.cpu.pc);

    // Continue through bank switch to bank 2 and hit trap 20 at 0x4000
    const r2 = m.runSlice(10_000, 10_000, false);
    try expectEqual(@as(?u16, 20), r2.trap);
    try expectEqual(@as(u8, 2), m.bus.rom_bank);
    try expectEqual(@as(u16, 0x4000), m.cpu.pc);

    // stepNoTrap executes original INC A (2 -> 3)
    m.stepNoTrap();
    try expectEqual(@as(u8, 3), m.cpu.a);
}

test "Machine runSlice allows pending IRQ while IME is disabled" {
    var rom = testRom(2);
    // 0x0100: LD A, 1; EI; NOP; INC A
    rom[0x0100] = 0x3E;
    rom[0x0101] = 0x01;
    rom[0x0102] = 0xFB; // EI (enables IME after following instruction)
    rom[0x0103] = 0x00; // NOP
    rom[0x0104] = 0x3C; // INC A (not reached before serial ISR at 0x0058)
    // Serial ISR at 0x0058: LD A, 0x42; RETI
    rom[0x0058] = 0x3E;
    rom[0x0059] = 0x42;
    rom[0x005A] = 0xD9;

    var m: gb.Machine = undefined;
    m.init(&rom);
    m.cpu.pc = 0x0100;
    m.cpu.sp = 0xDFFF;
    m.cpu.ime = false;
    m.bus.ie = gb.cpu.INT_SERIAL;
    m.bus.io[gb.IO.IF] = gb.cpu.INT_SERIAL;
    m.bus.addTrap(gb.Trap.ANY_BANK, 0x0105, 1);

    const r = m.runSlice(10_000, 10_000, false);
    try expectEqual(@as(?u16, 1), r.trap);
    try expectEqual(@as(u8, 0x43), m.cpu.a);
    try expect(m.cpu.ime);
    try expectEqual(@as(u8, 0), m.bus.io[gb.IO.IF] & gb.cpu.INT_SERIAL);
}

test "CPU illegal SM83 opcodes lock up instead of crashing" {
    // 1. Illegal opcode in WRAM (stepInstruction path)
    var rom = testRom(2);
    var m: gb.Machine = undefined;
    m.init(&rom);
    m.cpu.pc = 0xC000;
    m.cpu.ime = true;
    m.bus.writeByteDirect(0xC000, 0xDD);
    const r1 = m.runSlice(100, 100, false);
    try expectEqual(@as(?u16, null), r1.trap);
    try expectEqual(@as(u16, 0xC000), m.cpu.pc);
    try expect(!m.cpu.ime);
    try expectEqual(@as(u64, 100), m.cycles);

    // 2. Unpatched 0xD3 in ROM data with TrapTable enabled (runFastSlice ran==0 lockup path)
    var patched = testRom(2);
    rom[0x0100] = gb.bus.TRAP_OPCODE;
    var table: gb.TrapTable = undefined;
    table.init(&rom, &patched);
    var m2: gb.Machine = undefined;
    m2.initWithTraps(&table);
    m2.cpu.pc = 0x0100;
    m2.cpu.ime = true;
    const r2 = m2.runSlice(50, 50, false);
    try expectEqual(@as(?u16, null), r2.trap);
    try expectEqual(@as(u16, 0x0100), m2.cpu.pc);
    try expect(!m2.cpu.ime);
    try expectEqual(@as(u64, 50), m2.cycles);
}

test "Machine runSlice handles cross-bank unpatched trap address collision" {
    var rom = testRom(4);
    // Bank 1 @ 0x4000: LD A, 0x55; HALT
    rom[0x4000] = 0x3E;
    rom[0x4001] = 0x55;
    rom[0x4002] = 0x76;
    // Bank 2 @ 0x4000: LD A, 0x99; HALT
    rom[0x8000] = 0x3E;
    rom[0x8001] = 0x99;
    rom[0x8002] = 0x76;

    var m: gb.Machine = undefined;
    m.init(&rom);
    // Trap registered on bank 2 @ 0x4000 collides with bank 1 @ 0x4000 in trap_bits
    m.bus.addTrap(2, 0x4000, 77);
    m.cpu.pc = 0x4000;
    m.bus.setRomBank(1);

    const r = m.runSlice(100, 100, false);
    try expectEqual(@as(?u16, null), r.trap);
    try expectEqual(@as(u8, 0x55), m.cpu.a);
    try expect(m.cpu.halted);
}

test "Machine runFastSlice push16 and pop16 WRAM boundary edge cases" {
    const start_sps = [_]u16{ 0xE000, 0xDFFF, 0xC002, 0xC001, 0xFFFE };
    for (start_sps) |init_sp| {
        var rom = testRom(2);
        // 0x0100: LD BC, 0x1234; PUSH BC; POP DE; HALT
        rom[0x0100] = 0x01;
        rom[0x0101] = 0x34;
        rom[0x0102] = 0x12;
        rom[0x0103] = 0xC5; // PUSH BC
        rom[0x0104] = 0xD1; // POP DE
        rom[0x0105] = 0x76; // HALT

        var patched = testRom(2);
        var table: gb.TrapTable = undefined;
        table.init(&rom, &patched);

        var m: gb.Machine = undefined;
        m.initWithTraps(&table);
        m.cpu.pc = 0x0100;
        m.cpu.sp = init_sp;
        // Enable SRAM so 0xBFFF (for init_sp = 0xC001) is writable
        m.bus.ram_enabled = true;

        _ = m.runSlice(100, 100, false);
        try expectEqual(@as(u16, 0x1234), m.cpu.de());
        try expectEqual(init_sp, m.cpu.sp);
        try expect(m.cpu.halted);
    }
}
