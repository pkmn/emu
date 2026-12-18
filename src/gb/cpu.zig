const std = @import("std");

pub const FLAG_Z: u8 = 0x80;
pub const FLAG_N: u8 = 0x40;
pub const FLAG_H: u8 = 0x20;
pub const FLAG_C: u8 = 0x10;

pub const INT_VBLANK: u8 = 0x01;
pub const INT_STAT: u8 = 0x02;
pub const INT_TIMER: u8 = 0x04;
pub const INT_SERIAL: u8 = 0x08;
pub const INT_JOYPAD: u8 = 0x10;

pub const Cpu = struct {
    a: u8 = 0,
    f: u8 = 0,
    b: u8 = 0,
    c: u8 = 0,
    d: u8 = 0,
    e: u8 = 0,
    h: u8 = 0,
    l: u8 = 0,
    sp: u16 = 0xFFFE,
    pc: u16 = 0x0100,
    ime: bool = false,
    ime_delay: bool = false,
    halted: bool = false,
    halt_bug: bool = false,

    pub inline fn af(self: Cpu) u16 {
        return (@as(u16, self.a) << 8) | (self.f & 0xF0);
    }

    pub inline fn setAF(self: *Cpu, val: u16) void {
        self.a = @truncate(val >> 8);
        self.f = @truncate(val & 0xF0);
    }

    pub inline fn bc(self: Cpu) u16 {
        return (@as(u16, self.b) << 8) | self.c;
    }

    pub inline fn setBC(self: *Cpu, val: u16) void {
        self.b = @truncate(val >> 8);
        self.c = @truncate(val);
    }

    pub inline fn de(self: Cpu) u16 {
        return (@as(u16, self.d) << 8) | self.e;
    }

    pub inline fn setDE(self: *Cpu, val: u16) void {
        self.d = @truncate(val >> 8);
        self.e = @truncate(val);
    }

    pub inline fn hl(self: Cpu) u16 {
        return (@as(u16, self.h) << 8) | self.l;
    }

    pub inline fn setHL(self: *Cpu, val: u16) void {
        self.h = @truncate(val >> 8);
        self.l = @truncate(val);
    }

    pub inline fn flagZ(self: Cpu) bool {
        return (self.f & FLAG_Z) != 0;
    }

    pub inline fn flagN(self: Cpu) bool {
        return (self.f & FLAG_N) != 0;
    }

    pub inline fn flagH(self: Cpu) bool {
        return (self.f & FLAG_H) != 0;
    }

    pub inline fn flagC(self: Cpu) bool {
        return (self.f & FLAG_C) != 0;
    }

    /// Checks and dispatches the highest-priority pending interrupt.
    /// Returns M-cycles consumed (5 if dispatched, 0 otherwise).
    pub fn serviceInterrupts(self: *Cpu, bus: anytype) u8 {
        const ie = bus.read(0xFFFF);
        const if_reg = bus.read(0xFF0F);
        const pending = ie & if_reg & 0x1F;
        if (pending == 0) return 0;

        self.halted = false;
        if (!self.ime) return 0;

        self.ime = false;
        self.ime_delay = false;
        const bit: u3 = @intCast(@ctz(pending));
        bus.write(0xFF0F, if_reg & ~(@as(u8, 1) << bit));
        self.push16(bus, self.pc);
        self.pc = 0x0040 + @as(u16, bit) * 8;
        return 5;
    }

    /// Executes a single SM83 instruction (not servicing external interrupts first).
    /// Returns M-cycles consumed.
    pub fn stepInstruction(self: *Cpu, bus: anytype) u8 {
        @setEvalBranchQuota(10_000);
        if (self.halted) {
            @branchHint(.unlikely);
            return 1;
        }

        const enable_ime = self.ime_delay;
        self.ime_delay = false;

        const op = self.fetch8(bus);
        if (self.halt_bug) {
            @branchHint(.unlikely);
            self.pc -%= 1;
            self.halt_bug = false;
        }

        const cycles = self.exec(bus, op);

        if (enable_ime) {
            @branchHint(.unlikely);
            self.ime = true;
        }
        return cycles;
    }

    /// Services any pending interrupts and otherwise executes one instruction.
    /// Returns M-cycles consumed.
    pub fn step(self: *Cpu, bus: anytype) u8 {
        const int_cycles = self.serviceInterrupts(bus);
        if (int_cycles != 0) return int_cycles;
        return self.stepInstruction(bus);
    }

    pub inline fn push16(self: *Cpu, bus: anytype, val: u16) void {
        const BusT = @TypeOf(bus.*);
        if (@hasDecl(BusT, "push16")) {
            self.sp = bus.push16(self.sp, val);
            return;
        }
        self.sp -%= 1;
        bus.write(self.sp, @truncate(val >> 8));
        self.sp -%= 1;
        bus.write(self.sp, @truncate(val));
    }

    pub inline fn pop16(self: *Cpu, bus: anytype) u16 {
        const BusT = @TypeOf(bus.*);
        if (@hasDecl(BusT, "pop16")) {
            const res = bus.pop16(self.sp);
            self.sp = res.sp;
            return res.val;
        }
        const lo: u16 = bus.read(self.sp);
        self.sp +%= 1;
        const hi: u16 = bus.read(self.sp);
        self.sp +%= 1;
        return (hi << 8) | lo;
    }

    inline fn fetch8(self: *Cpu, bus: anytype) u8 {
        const BusT = @TypeOf(bus.*);
        const val = if (@hasDecl(BusT, "fetch")) bus.fetch(self.pc) else bus.read(self.pc);
        self.pc +%= 1;
        return val;
    }

    inline fn fetch16(self: *Cpu, bus: anytype) u16 {
        const lo: u16 = self.fetch8(bus);
        const hi: u16 = self.fetch8(bus);
        return (hi << 8) | lo;
    }

    inline fn readR8(self: Cpu, bus: anytype, idx: anytype) u8 {
        return switch (@as(u3, idx)) {
            0 => self.b,
            1 => self.c,
            2 => self.d,
            3 => self.e,
            4 => self.h,
            5 => self.l,
            6 => bus.read(self.hl()),
            7 => self.a,
        };
    }

    inline fn writeR8(self: *Cpu, bus: anytype, idx: anytype, val: u8) void {
        switch (@as(u3, idx)) {
            0 => self.b = val,
            1 => self.c = val,
            2 => self.d = val,
            3 => self.e = val,
            4 => self.h = val,
            5 => self.l = val,
            6 => bus.write(self.hl(), val),
            7 => self.a = val,
        }
    }

    inline fn cond(self: Cpu, cc: anytype) bool {
        return switch (@as(u2, cc)) {
            0 => !self.flagZ(),
            1 => self.flagZ(),
            2 => !self.flagC(),
            3 => self.flagC(),
        };
    }

    /// Returns true if `op` can write to memory (and thus potentially trigger I/O or bank switch).
    pub fn mayWriteMemory(comptime op: u8) bool {
        return switch (op) {
            0x02, 0x08, 0x12, 0x22, 0x32, 0x34, 0x35, 0x36 => true,
            0x70...0x75, 0x77 => true,
            0xC4, 0xC5, 0xC7, 0xCB, 0xCC, 0xCD, 0xCF => true,
            0xD4, 0xD5, 0xD7, 0xDC, 0xDF => true,
            0xE0, 0xE2, 0xE5, 0xE7, 0xEA, 0xEF => true,
            0xF5, 0xF7, 0xFF => true,
            else => false,
        };
    }

    /// Executes a runtime SM83 opcode with compact grouped decoding.
    pub fn exec(self: *Cpu, bus: anytype, op: u8) u8 {
        return self.execImpl(bus, op);
    }

    /// Executes a comptime-known SM83 opcode without runtime operand-register switches.
    pub inline fn execComptime(self: *Cpu, bus: anytype, comptime op: u8) u8 {
        return self.execImpl(bus, @as(comptime_int, op));
    }

    inline fn execImpl(self: *Cpu, bus: anytype, op: anytype) u8 {
        const comptime_op = @TypeOf(op) == comptime_int;
        return switch (@as(u8, op)) {
            // HALT
            0x76 => blk: {
                if (!self.ime and (bus.read(0xFFFF) & bus.read(0xFF0F) & 0x1F) != 0) {
                    self.halt_bug = true;
                } else {
                    self.halted = true;
                }
                break :blk 1;
            },

            // LD r8, r8
            0x40...0x75, 0x77...0x7F => blk: {
                const dst = if (comptime_op) (op >> 3) & 7 else @as(u3, @truncate(op >> 3));
                const src = if (comptime_op) op & 7 else @as(u3, @truncate(op));
                self.writeR8(bus, dst, self.readR8(bus, src));
                break :blk if (dst == 6 or src == 6) 2 else 1;
            },

            // ALU A, r8
            0x80...0xBF => blk: {
                const src = if (comptime_op) op & 7 else @as(u3, @truncate(op));
                const alu_op = if (comptime_op) (op >> 3) & 7 else @as(u3, @truncate(op >> 3));
                const val = self.readR8(bus, src);
                self.alu(alu_op, val);
                break :blk if (src == 6) 2 else 1;
            },

            // NOP
            0x00 => 1,

            // LD rr, d16
            0x01 => blk: {
                self.setBC(self.fetch16(bus));
                break :blk 3;
            },
            0x11 => blk: {
                self.setDE(self.fetch16(bus));
                break :blk 3;
            },
            0x21 => blk: {
                self.setHL(self.fetch16(bus));
                break :blk 3;
            },
            0x31 => blk: {
                self.sp = self.fetch16(bus);
                break :blk 3;
            },

            // LD (rr), A
            0x02 => blk: {
                bus.write(self.bc(), self.a);
                break :blk 2;
            },
            0x12 => blk: {
                bus.write(self.de(), self.a);
                break :blk 2;
            },
            0x22 => blk: {
                const addr = self.hl();
                bus.write(addr, self.a);
                self.setHL(addr +% 1);
                break :blk 2;
            },
            0x32 => blk: {
                const addr = self.hl();
                bus.write(addr, self.a);
                self.setHL(addr -% 1);
                break :blk 2;
            },

            // LD A, (rr)
            0x0A => blk: {
                self.a = bus.read(self.bc());
                break :blk 2;
            },
            0x1A => blk: {
                self.a = bus.read(self.de());
                break :blk 2;
            },
            0x2A => blk: {
                const addr = self.hl();
                self.a = bus.read(addr);
                self.setHL(addr +% 1);
                break :blk 2;
            },
            0x3A => blk: {
                const addr = self.hl();
                self.a = bus.read(addr);
                self.setHL(addr -% 1);
                break :blk 2;
            },

            // INC rr
            0x03 => blk: {
                self.setBC(self.bc() +% 1);
                break :blk 2;
            },
            0x13 => blk: {
                self.setDE(self.de() +% 1);
                break :blk 2;
            },
            0x23 => blk: {
                self.setHL(self.hl() +% 1);
                break :blk 2;
            },
            0x33 => blk: {
                self.sp +%= 1;
                break :blk 2;
            },

            // DEC rr
            0x0B => blk: {
                self.setBC(self.bc() -% 1);
                break :blk 2;
            },
            0x1B => blk: {
                self.setDE(self.de() -% 1);
                break :blk 2;
            },
            0x2B => blk: {
                self.setHL(self.hl() -% 1);
                break :blk 2;
            },
            0x3B => blk: {
                self.sp -%= 1;
                break :blk 2;
            },

            // INC r8
            0x04, 0x0C, 0x14, 0x1C, 0x24, 0x2C, 0x34, 0x3C => blk: {
                const r = if (comptime_op) (op >> 3) & 7 else @as(u3, @truncate(op >> 3));
                const val = self.readR8(bus, r);
                self.writeR8(bus, r, self.inc8(val));
                break :blk if (r == 6) 3 else 1;
            },

            // DEC r8
            0x05, 0x0D, 0x15, 0x1D, 0x25, 0x2D, 0x35, 0x3D => blk: {
                const r = if (comptime_op) (op >> 3) & 7 else @as(u3, @truncate(op >> 3));
                const val = self.readR8(bus, r);
                self.writeR8(bus, r, self.dec8(val));
                break :blk if (r == 6) 3 else 1;
            },

            // LD r8, d8
            0x06, 0x0E, 0x16, 0x1E, 0x26, 0x2E, 0x36, 0x3E => blk: {
                const r = if (comptime_op) (op >> 3) & 7 else @as(u3, @truncate(op >> 3));
                const val = self.fetch8(bus);
                self.writeR8(bus, r, val);
                break :blk if (r == 6) 3 else 2;
            },

            // RLCA / RRCA / RLA / RRA (always clear Z, N, H)
            0x07 => blk: {
                const bit = self.a >> 7;
                self.a = (self.a << 1) | bit;
                self.f = if (bit != 0) FLAG_C else 0;
                break :blk 1;
            },
            0x0F => blk: {
                const bit = self.a & 1;
                self.a = (self.a >> 1) | (bit << 7);
                self.f = if (bit != 0) FLAG_C else 0;
                break :blk 1;
            },
            0x17 => blk: {
                const bit = self.a >> 7;
                const carry: u8 = @intFromBool(self.flagC());
                self.a = (self.a << 1) | carry;
                self.f = if (bit != 0) FLAG_C else 0;
                break :blk 1;
            },
            0x1F => blk: {
                const bit = self.a & 1;
                const carry: u8 = @intFromBool(self.flagC());
                self.a = (self.a >> 1) | (carry << 7);
                self.f = if (bit != 0) FLAG_C else 0;
                break :blk 1;
            },

            // LD (a16), SP
            0x08 => blk: {
                const addr = self.fetch16(bus);
                bus.write(addr, @truncate(self.sp));
                bus.write(addr +% 1, @truncate(self.sp >> 8));
                break :blk 5;
            },

            // ADD HL, rr
            0x09 => blk: {
                self.addHL(self.bc());
                break :blk 2;
            },
            0x19 => blk: {
                self.addHL(self.de());
                break :blk 2;
            },
            0x29 => blk: {
                self.addHL(self.hl());
                break :blk 2;
            },
            0x39 => blk: {
                self.addHL(self.sp);
                break :blk 2;
            },

            // STOP
            0x10 => 1,

            // JR e8
            0x18 => blk: {
                const off: i8 = @bitCast(self.fetch8(bus));
                self.pc +%= @bitCast(@as(i16, off));
                break :blk 3;
            },

            // JR cc, e8
            0x20, 0x28, 0x30, 0x38 => blk: {
                const off: i8 = @bitCast(self.fetch8(bus));
                const cc = if (comptime_op)
                    ((op - 0x20) >> 3) & 3
                else
                    @as(u2, @truncate((op - 0x20) >> 3));
                if (self.cond(cc)) {
                    self.pc +%= @bitCast(@as(i16, off));
                    break :blk 3;
                }
                break :blk 2;
            },

            // DAA
            0x27 => blk: {
                self.daa();
                break :blk 1;
            },

            // CPL
            0x2F => blk: {
                self.a = ~self.a;
                self.f |= FLAG_N | FLAG_H;
                break :blk 1;
            },

            // SCF
            0x37 => blk: {
                self.f = (self.f & FLAG_Z) | FLAG_C;
                break :blk 1;
            },

            // CCF
            0x3F => blk: {
                self.f = (self.f & FLAG_Z) | (if (self.flagC()) @as(u8, 0) else FLAG_C);
                break :blk 1;
            },

            // RET cc
            0xC0, 0xC8, 0xD0, 0xD8 => blk: {
                const cc = if (comptime_op)
                    ((op - 0xC0) >> 3) & 3
                else
                    @as(u2, @truncate((op - 0xC0) >> 3));
                if (self.cond(cc)) {
                    self.pc = self.pop16(bus);
                    break :blk 5;
                }
                break :blk 2;
            },

            // POP rr
            0xC1 => blk: {
                self.setBC(self.pop16(bus));
                break :blk 3;
            },
            0xD1 => blk: {
                self.setDE(self.pop16(bus));
                break :blk 3;
            },
            0xE1 => blk: {
                self.setHL(self.pop16(bus));
                break :blk 3;
            },
            0xF1 => blk: {
                self.setAF(self.pop16(bus));
                break :blk 3;
            },

            // PUSH rr
            0xC5 => blk: {
                self.push16(bus, self.bc());
                break :blk 4;
            },
            0xD5 => blk: {
                self.push16(bus, self.de());
                break :blk 4;
            },
            0xE5 => blk: {
                self.push16(bus, self.hl());
                break :blk 4;
            },
            0xF5 => blk: {
                self.push16(bus, self.af());
                break :blk 4;
            },

            // JP cc, a16
            0xC2, 0xCA, 0xD2, 0xDA => blk: {
                const addr = self.fetch16(bus);
                const cc = if (comptime_op)
                    ((op - 0xC2) >> 3) & 3
                else
                    @as(u2, @truncate((op - 0xC2) >> 3));
                if (self.cond(cc)) {
                    self.pc = addr;
                    break :blk 4;
                }
                break :blk 3;
            },

            // JP a16
            0xC3 => blk: {
                self.pc = self.fetch16(bus);
                break :blk 4;
            },

            // CALL cc, a16
            0xC4, 0xCC, 0xD4, 0xDC => blk: {
                const addr = self.fetch16(bus);
                const cc = if (comptime_op)
                    ((op - 0xC4) >> 3) & 3
                else
                    @as(u2, @truncate((op - 0xC4) >> 3));
                if (self.cond(cc)) {
                    self.push16(bus, self.pc);
                    self.pc = addr;
                    break :blk 6;
                }
                break :blk 3;
            },

            // CALL a16
            0xCD => blk: {
                const addr = self.fetch16(bus);
                self.push16(bus, self.pc);
                self.pc = addr;
                break :blk 6;
            },

            // ALU A, d8
            0xC6, 0xCE, 0xD6, 0xDE, 0xE6, 0xEE, 0xF6, 0xFE => blk: {
                const val = self.fetch8(bus);
                const alu_op = if (comptime_op)
                    ((op - 0xC6) >> 3) & 7
                else
                    @as(u3, @truncate((op - 0xC6) >> 3));
                self.alu(alu_op, val);
                break :blk 2;
            },

            // RST vec
            0xC7, 0xCF, 0xD7, 0xDF, 0xE7, 0xEF, 0xF7, 0xFF => blk: {
                self.push16(bus, self.pc);
                self.pc = op & 0x38;
                break :blk 4;
            },

            // RET
            0xC9 => blk: {
                self.pc = self.pop16(bus);
                break :blk 4;
            },

            // RETI
            0xD9 => blk: {
                self.pc = self.pop16(bus);
                self.ime = true;
                self.ime_delay = false;
                break :blk 4;
            },

            // Prefix CB
            0xCB => self.execCB(bus, self.fetch8(bus)),

            // LDH (a8), A / LDH A, (a8)
            0xE0 => blk: {
                const addr = 0xFF00 | @as(u16, self.fetch8(bus));
                bus.write(addr, self.a);
                break :blk 3;
            },
            0xF0 => blk: {
                const addr = 0xFF00 | @as(u16, self.fetch8(bus));
                self.a = bus.read(addr);
                break :blk 3;
            },

            // LD (C), A / LD A, (C)
            0xE2 => blk: {
                bus.write(0xFF00 | @as(u16, self.c), self.a);
                break :blk 2;
            },
            0xF2 => blk: {
                self.a = bus.read(0xFF00 | @as(u16, self.c));
                break :blk 2;
            },

            // ADD SP, e8
            0xE8 => blk: {
                self.sp = self.addSP(self.fetch8(bus));
                break :blk 4;
            },

            // JP HL
            0xE9 => blk: {
                self.pc = self.hl();
                break :blk 1;
            },

            // LD (a16), A / LD A, (a16)
            0xEA => blk: {
                bus.write(self.fetch16(bus), self.a);
                break :blk 4;
            },
            0xFA => blk: {
                self.a = bus.read(self.fetch16(bus));
                break :blk 4;
            },

            // DI / EI
            0xF3 => blk: {
                self.ime = false;
                self.ime_delay = false;
                break :blk 1;
            },
            0xFB => blk: {
                self.ime_delay = true;
                break :blk 1;
            },

            // LD HL, SP+e8
            0xF8 => blk: {
                self.setHL(self.addSP(self.fetch8(bus)));
                break :blk 3;
            },

            // LD SP, HL
            0xF9 => blk: {
                self.sp = self.hl();
                break :blk 2;
            },

            // Illegal / undefined SM83 opcodes permanently lock up the CPU until reset.
            0xD3, 0xDB, 0xDD, 0xE3, 0xE4, 0xEB, 0xEC, 0xED, 0xF4, 0xFC, 0xFD => blk: {
                self.pc -%= 1;
                self.ime = false;
                break :blk 1;
            },
        };
    }

    inline fn execCB(self: *Cpu, bus: anytype, op: u8) u8 {
        const reg: u3 = @truncate(op);
        const val = self.readR8(bus, reg);
        const group: u2 = @truncate(op >> 6);
        const sub: u3 = @truncate(op >> 3);

        switch (group) {
            0 => {
                const res = switch (sub) {
                    // RLC
                    0 => blk: {
                        const bit = val >> 7;
                        const r = (val << 1) | bit;
                        self.f = (if (r == 0) FLAG_Z else 0) | (if (bit != 0) FLAG_C else 0);
                        break :blk r;
                    },
                    // RRC
                    1 => blk: {
                        const bit = val & 1;
                        const r = (val >> 1) | (bit << 7);
                        self.f = (if (r == 0) FLAG_Z else 0) | (if (bit != 0) FLAG_C else 0);
                        break :blk r;
                    },
                    // RL
                    2 => blk: {
                        const bit = val >> 7;
                        const carry: u8 = @intFromBool(self.flagC());
                        const r = (val << 1) | carry;
                        self.f = (if (r == 0) FLAG_Z else 0) | (if (bit != 0) FLAG_C else 0);
                        break :blk r;
                    },
                    // RR
                    3 => blk: {
                        const bit = val & 1;
                        const carry: u8 = @intFromBool(self.flagC());
                        const r = (val >> 1) | (carry << 7);
                        self.f = (if (r == 0) FLAG_Z else 0) | (if (bit != 0) FLAG_C else 0);
                        break :blk r;
                    },
                    // SLA
                    4 => blk: {
                        const bit = val >> 7;
                        const r = val << 1;
                        self.f = (if (r == 0) FLAG_Z else 0) | (if (bit != 0) FLAG_C else 0);
                        break :blk r;
                    },
                    // SRA
                    5 => blk: {
                        const bit = val & 1;
                        const r = (val >> 1) | (val & 0x80);
                        self.f = (if (r == 0) FLAG_Z else 0) | (if (bit != 0) FLAG_C else 0);
                        break :blk r;
                    },
                    // SWAP
                    6 => blk: {
                        const r = (val << 4) | (val >> 4);
                        self.f = if (r == 0) FLAG_Z else 0;
                        break :blk r;
                    },
                    // SRL
                    7 => blk: {
                        const bit = val & 1;
                        const r = val >> 1;
                        self.f = (if (r == 0) FLAG_Z else 0) | (if (bit != 0) FLAG_C else 0);
                        break :blk r;
                    },
                };
                self.writeR8(bus, reg, res);
                return if (reg == 6) 4 else 2;
            },
            // BIT b, r
            1 => {
                const zero = (val & (@as(u8, 1) << sub)) == 0;
                self.f = (self.f & FLAG_C) | FLAG_H | (if (zero) FLAG_Z else 0);
                return if (reg == 6) 3 else 2;
            },
            // RES b, r
            2 => {
                self.writeR8(bus, reg, val & ~(@as(u8, 1) << sub));
                return if (reg == 6) 4 else 2;
            },
            // SET b, r
            3 => {
                self.writeR8(bus, reg, val | (@as(u8, 1) << sub));
                return if (reg == 6) 4 else 2;
            },
        }
    }

    inline fn alu(self: *Cpu, op: anytype, val: u8) void {
        switch (@as(u3, op)) {
            // ADD
            0 => {
                const a = self.a;
                const sum: u16 = @as(u16, a) + val;
                const res: u8 = @truncate(sum);
                self.a = res;
                self.f = (if (res == 0) FLAG_Z else 0) |
                    (if (((a & 0xF) + (val & 0xF)) > 0xF) FLAG_H else 0) |
                    (if (sum > 0xFF) FLAG_C else 0);
            },
            // ADC
            1 => {
                const a = self.a;
                const carry: u16 = @intFromBool(self.flagC());
                const sum: u16 = @as(u16, a) + val + carry;
                const res: u8 = @truncate(sum);
                self.a = res;
                self.f = (if (res == 0) FLAG_Z else 0) |
                    (if (((a & 0xF) + (val & 0xF) + carry) > 0xF) FLAG_H else 0) |
                    (if (sum > 0xFF) FLAG_C else 0);
            },
            // SUB
            2 => {
                const a = self.a;
                const res = a -% val;
                self.a = res;
                self.f = FLAG_N |
                    (if (res == 0) FLAG_Z else 0) |
                    (if ((a & 0xF) < (val & 0xF)) FLAG_H else 0) |
                    (if (a < val) FLAG_C else 0);
            },
            // SBC
            3 => {
                const a = self.a;
                const carry: u16 = @intFromBool(self.flagC());
                const sub: u16 = @as(u16, val) + carry;
                const res: u8 = @truncate(@as(u16, a) -% sub);
                self.a = res;
                self.f = FLAG_N |
                    (if (res == 0) FLAG_Z else 0) |
                    (if (@as(u16, a & 0xF) < @as(u16, val & 0xF) + carry) FLAG_H else 0) |
                    (if (@as(u16, a) < sub) FLAG_C else 0);
            },
            // AND
            4 => {
                self.a &= val;
                self.f = FLAG_H | (if (self.a == 0) FLAG_Z else 0);
            },
            // XOR
            5 => {
                self.a ^= val;
                self.f = if (self.a == 0) FLAG_Z else 0;
            },
            // OR
            6 => {
                self.a |= val;
                self.f = if (self.a == 0) FLAG_Z else 0;
            },
            // CP
            7 => {
                const a = self.a;
                self.f = FLAG_N |
                    (if (a == val) FLAG_Z else 0) |
                    (if ((a & 0xF) < (val & 0xF)) FLAG_H else 0) |
                    (if (a < val) FLAG_C else 0);
            },
        }
    }

    inline fn inc8(self: *Cpu, val: u8) u8 {
        const res = val +% 1;
        self.f = (self.f & FLAG_C) |
            (if (res == 0) FLAG_Z else 0) |
            (if ((val & 0xF) == 0xF) FLAG_H else 0);
        return res;
    }

    inline fn dec8(self: *Cpu, val: u8) u8 {
        const res = val -% 1;
        self.f = (self.f & FLAG_C) | FLAG_N |
            (if (res == 0) FLAG_Z else 0) |
            (if ((val & 0xF) == 0) FLAG_H else 0);
        return res;
    }

    inline fn addHL(self: *Cpu, val: u16) void {
        const hl_val = self.hl();
        const sum: u32 = @as(u32, hl_val) + val;
        self.setHL(@truncate(sum));
        self.f = (self.f & FLAG_Z) |
            (if (((hl_val & 0x0FFF) + (val & 0x0FFF)) > 0x0FFF) FLAG_H else 0) |
            (if (sum > 0xFFFF) FLAG_C else 0);
    }

    inline fn addSP(self: *Cpu, imm: u8) u16 {
        const sp = self.sp;
        const off: i8 = @bitCast(imm);
        const res = sp +% @as(u16, @bitCast(@as(i16, off)));
        self.f = (if (((sp & 0xF) + (imm & 0xF)) > 0xF) FLAG_H else 0) |
            (if (((sp & 0xFF) + imm) > 0xFF) FLAG_C else 0);
        return res;
    }

    inline fn daa(self: *Cpu) void {
        var a = self.a;
        var carry = self.flagC();
        if (!self.flagN()) {
            if (carry or a > 0x99) {
                a +%= 0x60;
                carry = true;
            }
            if (self.flagH() or (a & 0x0F) > 0x09) {
                a +%= 0x06;
            }
        } else {
            if (carry) a -%= 0x60;
            if (self.flagH()) a -%= 0x06;
        }
        self.a = a;
        self.f = (self.f & FLAG_N) |
            (if (a == 0) FLAG_Z else 0) |
            (if (carry) FLAG_C else 0);
    }
};
