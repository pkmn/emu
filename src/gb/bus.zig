const cpu = @import("cpu.zig");
const std = @import("std");

const assert = std.debug.assert;

/// Hardware I/O register offsets from 0xFF00.
pub const IO = struct {
    pub const JOYP = 0x00;
    pub const SB = 0x01;
    pub const SC = 0x02;
    pub const DIV = 0x04;
    pub const TIMA = 0x05;
    pub const TMA = 0x06;
    pub const TAC = 0x07;
    pub const IF = 0x0F;
    pub const LCDC = 0x40;
    pub const STAT = 0x41;
    pub const SCY = 0x42;
    pub const SCX = 0x43;
    pub const LY = 0x44;
    pub const LYC = 0x45;
    pub const DMA = 0x46;
    pub const BGP = 0x47;
    pub const OBP0 = 0x48;
    pub const OBP1 = 0x49;
    pub const WY = 0x4A;
    pub const WX = 0x4B;
};

pub const Trap = struct {
    /// ROM bank (0..N), or ANY_BANK (0xFF) for bank-independent addresses (ROM0 / RAM / HRAM).
    bank: u8,
    addr: u16,
    id: u16,

    pub const ANY_BANK: u8 = 0xFF;
};

pub const MAX_TRAPS = 64;

pub const UninitRead = struct {
    addr: u16,
    pc: u16,
    bank: u8,
};

const TRAP_WORDS = 0x8000 / 64;
const WRAM_INIT_WORDS = 0x2000 / 64;
const HRAM_INIT_WORDS = 2;

inline fn bitTest(words: anytype, idx: usize) bool {
    const bit: u6 = @truncate(idx);
    return (words[idx >> 6] & (@as(u64, 1) << bit)) != 0;
}

inline fn bitSet(words: anytype, idx: usize) void {
    const bit: u6 = @truncate(idx);
    words[idx >> 6] |= (@as(u64, 1) << bit);
}

pub const Bus = struct {
    // Hot fields grouped in the first cache lines.
    rom_ptr: [*]const u8,
    rom_bank_ptr: [*]const u8,
    rom_len: usize,
    rom_bank_mask: u8,
    rom_bank: u8,
    ram_bank: u8,
    ram_enabled: bool,
    sram_dirty: bool,
    ie: u8,
    /// Whether passing LY == 144 raises INT_VBLANK. Disabled when DelayFrame is hooked so
    /// VBlank ISR does not run against uninitialized audio/DMA state.
    vblank_irq: bool,
    /// Active-low joypad button masks: low nibble = d-pad (Down,Up,Left,Right),
    /// high nibble = buttons (Start,Select,B,A). 0 = pressed, 1 = released.
    joypad: u8,
    // Serial transfer trigger state (observed by link.zig).
    serial_transfer: bool,
    serial_internal_clock: bool,
    // Optional uninitialized WRAM/HRAM read tracker for harness bringup.
    track_uninit: bool,
    div_counter: u16,
    ly_cycle: u16,
    trace_pc: u16,
    trap_len: usize,

    io: [0x80]u8,
    hram: [0x7F]u8,
    wram: [0x2000]u8,

    // Fast PC-trap lookup (4 KiB bitset covers ROM 0x0000..0x7FFF in L1 cache).
    trap_bits: [TRAP_WORDS]u64,
    traps: [MAX_TRAPS]Trap,

    // Colder memory regions placed after hot state.
    vram: [0x2000]u8,
    oam: [0xA0]u8,
    sram: [4 * 0x2000]u8,

    // Debug-only uninitialized RAM tracker storage.
    wram_init: [WRAM_INIT_WORDS]u64,
    hram_init: [HRAM_INIT_WORDS]u64,
    uninit_count: usize,
    uninit_reads: [64]UninitRead,

    /// Initializes the bus in-place without copying the ~55 KiB struct onto the stack.
    pub fn init(self: *Bus, rom: []const u8) void {
        assert(rom.len >= 0x8000 and (rom.len % 0x4000) == 0);
        const banks = rom.len / 0x4000;
        assert(banks >= 2 and banks <= 256 and std.math.isPowerOfTwo(banks));

        self.rom_ptr = rom.ptr;
        self.rom_len = rom.len;
        self.rom_bank_mask = @intCast(banks - 1);
        self.trap_len = 0;
        @memset(&self.trap_bits, 0);
        self.sram_dirty = true;
        self.reset();
    }

    /// Resets RAM, I/O, banking, and timers in-place while preserving registered ROM and traps.
    pub fn reset(self: *Bus) void {
        self.rom_bank = 1;
        self.rom_bank_ptr = self.rom_ptr + 0x4000;
        self.ram_bank = 0;
        self.ram_enabled = false;
        self.ie = 0;
        self.vblank_irq = false;
        self.joypad = 0xFF;
        self.serial_transfer = false;
        self.serial_internal_clock = false;
        self.track_uninit = false;
        self.div_counter = 0;
        self.ly_cycle = 0;
        self.trace_pc = 0;
        self.uninit_count = 0;

        @memset(&self.io, 0);
        @memset(&self.hram, 0);
        @memset(&self.wram, 0);
        @memset(&self.vram, 0);
        @memset(&self.oam, 0);
        if (self.sram_dirty) {
            @memset(&self.sram, 0);
            self.sram_dirty = false;
        }
        @memset(&self.wram_init, 0);
        @memset(&self.hram_init, 0);

        // Default post-boot I/O state: LCD on, VBlank mode accessible.
        self.io[IO.LCDC] = 0x91;
        self.io[IO.LY] = 0x90; // 144 (VBlank)
    }

    pub inline fn setRomBank(self: *Bus, bank: u8) void {
        const masked = (bank & 0x7F) & self.rom_bank_mask;
        const actual = if (masked == 0) @as(u8, 1) else masked;
        self.rom_bank = actual;
        self.rom_bank_ptr = self.rom_ptr + @as(usize, actual) * 0x4000;
    }

    pub fn addTrap(self: *Bus, bank: u8, addr: u16, id: u16) void {
        assert(addr < 0x8000);
        assert(self.trap_len < MAX_TRAPS);
        self.traps[self.trap_len] = .{ .bank = bank, .addr = addr, .id = id };
        self.trap_len += 1;
        bitSet(&self.trap_bits, addr);
    }

    pub inline fn lookupTrap(self: *const Bus, pc: u16) ?u16 {
        if (pc >= 0x8000 or !bitTest(&self.trap_bits, pc)) return null;
        return @call(.never_inline, lookupTrapSlow, .{ self, pc });
    }

    pub fn lookupTrapSlow(self: *const Bus, pc: u16) ?u16 {
        @branchHint(.cold);
        for (self.traps[0..self.trap_len]) |t| {
            if (t.addr == pc and (t.bank == Trap.ANY_BANK or t.bank == self.rom_bank)) {
                return t.id;
            }
        }
        return null;
    }

    pub fn markInitialized(self: *Bus, start: u16, len: usize) void {
        for (0..len) |i| {
            const addr: u16 = start + @as(u16, @intCast(i));
            if (addr >= 0xC000 and addr < 0xE000) {
                bitSet(&self.wram_init, addr - 0xC000);
            } else if (addr >= 0xFF80 and addr < 0xFFFF) {
                bitSet(&self.hram_init, addr - 0xFF80);
            }
        }
    }

    pub fn writeByteDirect(self: *Bus, addr: u16, val: u8) void {
        if (addr >= 0xC000 and addr < 0xE000) {
            self.wram[addr - 0xC000] = val;
            if (self.track_uninit) bitSet(&self.wram_init, addr - 0xC000);
        } else if (addr >= 0xFF80 and addr < 0xFFFF) {
            self.hram[addr - 0xFF80] = val;
            if (self.track_uninit) bitSet(&self.hram_init, addr - 0xFF80);
        } else if (addr >= 0x8000 and addr < 0xA000) {
            self.vram[addr - 0x8000] = val;
        } else if (addr >= 0xA000 and addr < 0xC000) {
            const idx = (@as(usize, self.ram_bank & 3) * 0x2000) + (addr - 0xA000);
            self.sram[idx] = val;
            self.sram_dirty = true;
        } else if (addr >= 0xFF00 and addr < 0xFF80) {
            self.io[addr - 0xFF00] = val;
        } else if (addr == 0xFFFF) {
            self.ie = val;
        } else unreachable;
    }

    pub fn writeSliceDirect(self: *Bus, addr: u16, bytes: []const u8) void {
        for (bytes, 0..) |b, i| {
            self.writeByteDirect(addr + @as(u16, @intCast(i)), b);
        }
    }

    pub fn readByteDirect(self: *const Bus, addr: u16) u8 {
        return switch (addr) {
            0x0000...0x3FFF => self.rom_ptr[addr],
            0x4000...0x7FFF => self.rom_bank_ptr[addr - 0x4000],
            0x8000...0x9FFF => self.vram[addr - 0x8000],
            0xA000...0xBFFF => self.sram[@as(usize, self.ram_bank & 3) * 0x2000 + (addr - 0xA000)],
            0xC000...0xDFFF => self.wram[addr - 0xC000],
            0xE000...0xFDFF => self.wram[addr - 0xE000],
            0xFE00...0xFE9F => self.oam[addr - 0xFE00],
            0xFEA0...0xFEFF => 0xFF,
            0xFF00...0xFF7F => self.io[addr - 0xFF00],
            0xFF80...0xFFFE => self.hram[addr - 0xFF80],
            0xFFFF => self.ie,
        };
    }

    pub fn readRomBank(self: *const Bus, bank: u8, addr: u16) u8 {
        if (addr < 0x4000) return self.rom_ptr[addr];
        assert(addr < 0x8000);
        return self.rom_ptr[@as(usize, bank & self.rom_bank_mask) * 0x4000 + (addr - 0x4000)];
    }

    pub fn readU16BE(self: *const Bus, addr: u16) u16 {
        const hi: u16 = self.readByteDirect(addr);
        const lo: u16 = self.readByteDirect(addr + 1);
        return (hi << 8) | lo;
    }

    pub fn writeU16BE(self: *Bus, addr: u16, val: u16) void {
        self.writeByteDirect(addr, @truncate(val >> 8));
        self.writeByteDirect(addr + 1, @truncate(val));
    }

    pub fn tick(self: *Bus, m_cycles: u8) void {
        const t_cycles: u16 = @as(u16, m_cycles) * 4;
        self.div_counter +%= t_cycles;
        self.io[IO.DIV] = @truncate(self.div_counter >> 8);
        // Advance LY slowly so any spinloop waiting on LY == 144 or LY != 144 progresses.
        self.ly_cycle +%= t_cycles;
        if (self.ly_cycle >= 456) {
            self.ly_cycle -= 456;
            const next_ly = self.io[IO.LY] + 1;
            const wrapped = if (next_ly >= 154) @as(u8, 0) else next_ly;
            self.io[IO.LY] = wrapped;
            if (wrapped == 144 and self.vblank_irq) self.io[IO.IF] |= cpu.INT_VBLANK;
        }
    }

    pub fn requestInterrupt(self: *Bus, mask: u8) void {
        self.io[IO.IF] |= mask;
    }

    /// Side-effect-free read (does not record uninitialized reads).
    pub fn peek(self: *const Bus, addr: u16) u8 {
        return switch (addr) {
            0x0000...0x3FFF => self.rom_ptr[addr],
            0x4000...0x7FFF => self.rom_bank_ptr[addr - 0x4000],
            0x8000...0x9FFF => self.vram[addr - 0x8000],
            0xA000...0xBFFF => if (self.ram_enabled)
                if (self.ram_bank <= 3)
                    self.sram[@as(usize, self.ram_bank) * 0x2000 + (addr - 0xA000)]
                else
                    0
            else
                0xFF,
            0xC000...0xDFFF => self.wram[addr - 0xC000],
            0xE000...0xFDFF => self.wram[addr - 0xE000],
            0xFE00...0xFE9F => self.oam[addr - 0xFE00],
            0xFEA0...0xFEFF => 0xFF,
            0xFF00...0xFF7F => self.readIO(@truncate(addr - 0xFF00)),
            0xFF80...0xFFFE => self.hram[addr - 0xFF80],
            0xFFFF => self.ie,
        };
    }

    pub fn read(self: *Bus, addr: u16) u8 {
        return switch (addr) {
            0x0000...0x3FFF => self.rom_ptr[addr],
            0x4000...0x7FFF => self.rom_bank_ptr[addr - 0x4000],
            0x8000...0x9FFF => self.vram[addr - 0x8000],
            0xA000...0xBFFF => if (self.ram_enabled)
                if (self.ram_bank <= 3)
                    self.sram[@as(usize, self.ram_bank) * 0x2000 + (addr - 0xA000)]
                else
                    0
            else
                0xFF,
            0xC000...0xDFFF => blk: {
                const idx = addr - 0xC000;
                if (self.track_uninit) {
                    @branchHint(.unlikely);
                    if (!bitTest(&self.wram_init, idx)) self.recordUninit(addr);
                }
                break :blk self.wram[idx];
            },
            0xE000...0xFDFF => blk: {
                const idx = addr - 0xE000;
                if (self.track_uninit) {
                    @branchHint(.unlikely);
                    if (!bitTest(&self.wram_init, idx)) self.recordUninit(addr);
                }
                break :blk self.wram[idx];
            },
            0xFE00...0xFE9F => self.oam[addr - 0xFE00],
            0xFEA0...0xFEFF => 0xFF,
            0xFF00...0xFF7F => self.readIO(@truncate(addr - 0xFF00)),
            0xFF80...0xFFFE => blk: {
                const idx = addr - 0xFF80;
                if (self.track_uninit) {
                    @branchHint(.unlikely);
                    if (!bitTest(&self.hram_init, idx)) self.recordUninit(addr);
                }
                break :blk self.hram[idx];
            },
            0xFFFF => self.ie,
        };
    }

    pub fn write(self: *Bus, addr: u16, val: u8) void {
        switch (addr) {
            // MBC3 RAM enable
            0x0000...0x1FFF => self.ram_enabled = (val & 0x0F) == 0x0A,
            // MBC3 ROM bank select (7-bit, bank 0 maps to 1)
            0x2000...0x3FFF => self.setRomBank(val),
            // MBC3 RAM bank / RTC register select
            0x4000...0x5FFF => self.ram_bank = val,
            // MBC3 RTC latch (no-op)
            0x6000...0x7FFF => {},
            0x8000...0x9FFF => self.vram[addr - 0x8000] = val,
            0xA000...0xBFFF => {
                if (self.ram_enabled and self.ram_bank <= 3) {
                    self.sram[@as(usize, self.ram_bank) * 0x2000 + (addr - 0xA000)] = val;
                    self.sram_dirty = true;
                }
            },
            0xC000...0xDFFF => {
                const idx = addr - 0xC000;
                self.wram[idx] = val;
                if (self.track_uninit) {
                    @branchHint(.unlikely);
                    bitSet(&self.wram_init, idx);
                }
            },
            0xE000...0xFDFF => {
                const idx = addr - 0xE000;
                self.wram[idx] = val;
                if (self.track_uninit) {
                    @branchHint(.unlikely);
                    bitSet(&self.wram_init, idx);
                }
            },
            0xFE00...0xFE9F => self.oam[addr - 0xFE00] = val,
            0xFEA0...0xFEFF => {},
            0xFF00...0xFF7F => self.writeIO(@truncate(addr - 0xFF00), val),
            0xFF80...0xFFFE => {
                const idx = addr - 0xFF80;
                self.hram[idx] = val;
                if (self.track_uninit) {
                    @branchHint(.unlikely);
                    bitSet(&self.hram_init, idx);
                }
            },
            0xFFFF => self.ie = val,
        }
    }

    fn readIO(self: *const Bus, reg: u8) u8 {
        return switch (reg) {
            IO.JOYP => blk: {
                const sel = self.io[IO.JOYP] & 0x30;
                var lo: u8 = 0x0F;
                if ((sel & 0x10) == 0) lo &= (self.joypad & 0x0F);
                if ((sel & 0x20) == 0) lo &= (self.joypad >> 4);
                break :blk 0xC0 | sel | lo;
            },
            // Report HBlank/VBlank mode so VRAM-wait spinloops (bit 1, [hl]) never stall
            IO.STAT => (self.io[IO.STAT] & 0xFC) | (if (self.io[IO.LY] >= 144) @as(u8, 1) else 0),
            IO.IF => self.io[IO.IF] | 0xE0,
            else => self.io[reg],
        };
    }

    fn writeIO(self: *Bus, reg: u8, val: u8) void {
        switch (reg) {
            IO.JOYP => self.io[IO.JOYP] = val & 0x30,
            IO.SC => {
                self.io[IO.SC] = val;
                if ((val & 0x80) != 0) {
                    self.serial_transfer = true;
                    self.serial_internal_clock = (val & 0x01) != 0;
                }
            },
            IO.DIV => {
                self.div_counter = 0;
                self.io[IO.DIV] = 0;
            },
            IO.DMA => {
                self.io[IO.DMA] = val;
                const base = @as(u16, val) << 8;
                for (0..0xA0) |i| {
                    self.oam[i] = self.readByteDirect(base + @as(u16, @intCast(i)));
                }
            },
            IO.IF => self.io[IO.IF] = val & 0x1F,
            else => self.io[reg] = val,
        }
    }

    fn recordUninit(self: *Bus, addr: u16) void {
        if (self.uninit_count < self.uninit_reads.len) {
            for (self.uninit_reads[0..self.uninit_count]) |r| {
                if (r.addr == addr) return;
            }
            self.uninit_reads[self.uninit_count] = .{
                .addr = addr,
                .pc = self.trace_pc,
                .bank = self.rom_bank,
            };
            self.uninit_count += 1;
        }
    }
};
