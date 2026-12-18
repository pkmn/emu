const builtin = @import("builtin");
const cpu = @import("cpu.zig");
const std = @import("std");

const assert = std.debug.assert;

const cold_cc: std.lang.CallingConvention = if (builtin.zig_backend == .stage2_llvm)
    switch (builtin.cpu.arch) {
        .aarch64, .aarch64_be => .{ .aarch64_preserve_most = .{} },
        .x86_64 => .{ .x86_64_preserve_most = .{} },
        else => .auto,
    }
else
    .auto;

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

pub const Trap = extern struct {
    /// ROM bank (0..N), or ANY_BANK (0xFF) for bank-independent addresses (ROM0 / RAM / HRAM).
    addr: u16,
    id: u16,
    bank: u8,

    pub const ANY_BANK: u8 = 0xFF;
};

pub const MAX_TRAPS = 96;
const TRAP_HASH_SIZE = 256;
const TRAP_HASH_MASK = TRAP_HASH_SIZE - 1;
/// Illegal SM83 opcode patched into `TrapTable.patched_rom` at registered trap addresses so
/// `Machine.runFastSlice` triggers traps with zero per-instruction bitset overhead.
pub const TRAP_OPCODE: u8 = 0xD3;

/// Shared, read-only patched ROM + O(1) hash trap lookup table built once at startup (zero
/// per-console trap storage and zero per-instruction trap-bitset lookups in
/// `Machine.runFastSlice`). Data reads (`Bus.read`, `peek`, DMA, operand fetches) continue
/// reading `raw_rom` unmodified.
pub const TrapTable = extern struct {
    raw_rom_ptr: [*]const u8,
    raw_rom_len: usize,
    patched_rom_ptr: [*]u8,
    len: usize = 0,
    traps: [MAX_TRAPS]Trap = undefined,
    slots: [TRAP_HASH_SIZE]Trap = undefined,

    inline fn hash(pc: u16) usize {
        return (@as(usize, pc) ^ (@as(usize, pc) >> 5)) & TRAP_HASH_MASK;
    }

    pub fn init(self: *TrapTable, raw_rom: []const u8, patched_buf: []u8) void {
        assert(raw_rom.len >= 0x8000 and (raw_rom.len % 0x4000) == 0);
        const banks = raw_rom.len / 0x4000;
        assert(banks >= 2 and banks <= 256 and std.math.isPowerOfTwo(banks));
        assert(patched_buf.len == raw_rom.len);
        assert(raw_rom.ptr != patched_buf.ptr);

        @memcpy(patched_buf, raw_rom);
        self.raw_rom_ptr = raw_rom.ptr;
        self.raw_rom_len = raw_rom.len;
        self.patched_rom_ptr = patched_buf.ptr;
        self.len = 0;
        for (&self.slots) |*s| s.* = .{ .bank = 0, .addr = 0, .id = 0 };
    }

    pub fn addTrap(self: *TrapTable, bank: u8, addr: u16, id: u16) void {
        assert(addr < 0x8000);
        assert(id != 0);
        assert(self.len < MAX_TRAPS);
        const stored_bank: u8 = if (addr < 0x4000) blk: {
            assert(bank == Trap.ANY_BANK or bank == 0);
            break :blk Trap.ANY_BANK;
        } else blk: {
            assert(bank != Trap.ANY_BANK and bank != 0);
            break :blk bank;
        };
        const off: usize = if (addr < 0x4000)
            addr
        else
            @as(usize, stored_bank) * 0x4000 + (addr - 0x4000);
        assert(off < self.raw_rom_len);
        assert(self.patched_rom_ptr[off] != TRAP_OPCODE);
        const entry: Trap = .{ .bank = stored_bank, .addr = addr, .id = id };
        self.traps[self.len] = entry;
        self.len += 1;
        var slot = hash(addr);
        while (self.slots[slot].id != 0) : (slot = (slot + 1) & TRAP_HASH_MASK) {}
        self.slots[slot] = entry;
        self.patched_rom_ptr[off] = TRAP_OPCODE;
    }

    pub fn lookup(self: *const TrapTable, bank: u8, pc: u16) ?u16 {
        @branchHint(.cold);
        var slot = hash(pc);
        for (0..TRAP_HASH_SIZE) |_| {
            const t = self.slots[slot];
            if (t.id == 0) return null;
            if (t.addr == pc and (t.bank == Trap.ANY_BANK or t.bank == bank)) {
                return t.id;
            }
            slot = (slot + 1) & TRAP_HASH_MASK;
        }
        return null;
    }
};

pub const UninitRead = extern struct {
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

pub const Bus = extern struct {
    // Hot fields grouped in the first cache lines (extern layout guarantees exact offsets).
    rom_ptr: [*]const u8,
    rom_bank_ptr: [*]const u8,
    rom_bank_base: [*]const u8,
    code_rom_ptr: [*]const u8,
    code_bank_ptr: [*]const u8,
    trap_table: ?*const TrapTable,
    rom_len: usize,
    trap_len: usize,
    m_cycles: u64,
    div_reset_cycle: u64,
    // Set by slow I/O writes (SC master start, pending IE/IF) to break out of fast runSlice loop.
    io_event: bool,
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
    trace_pc: u16,

    io: [0x80]u8,
    hram: [0x7F]u8,
    wram: [0x2000]u8,

    // Colder memory regions placed after hot state.
    vram: [0x2000]u8,
    oam: [0xA0]u8,
    sram: [4 * 0x2000]u8,

    // Fallback unpatched PC-trap lookup (only used when `trap_table == null`).
    trap_bits: [TRAP_WORDS]u64,
    traps: [MAX_TRAPS]Trap,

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
        self.code_rom_ptr = rom.ptr;
        self.trap_table = null;
        self.rom_len = rom.len;
        self.rom_bank_mask = @intCast(banks - 1);
        self.trap_len = 0;
        @memset(&self.trap_bits, 0);
        self.sram_dirty = true;
        self.reset();
    }

    /// Initializes the bus in-place with a shared `0xD3`-patched `TrapTable` for zero-cost
    /// trap dispatch in `Machine.runFastSlice` (no per-instruction bitset lookup).
    pub fn initWithTraps(self: *Bus, table: *const TrapTable) void {
        const rom_len = table.raw_rom_len;
        const banks = rom_len / 0x4000;
        assert(banks >= 2 and banks <= 256 and std.math.isPowerOfTwo(banks));

        self.rom_ptr = table.raw_rom_ptr;
        self.code_rom_ptr = table.patched_rom_ptr;
        self.trap_table = table;
        self.rom_len = rom_len;
        self.rom_bank_mask = @intCast(banks - 1);
        self.trap_len = 0;
        self.sram_dirty = true;
        self.reset();
    }

    /// Resets RAM, I/O, banking, and timers in-place while preserving registered ROM and traps.
    pub fn reset(self: *Bus) void {
        self.rom_bank = 1;
        self.rom_bank_ptr = self.rom_ptr + 0x4000;
        self.rom_bank_base = self.rom_ptr;
        self.code_bank_ptr = self.code_rom_ptr + 0x4000;
        self.ram_bank = 0;
        self.ram_enabled = false;
        self.ie = 0;
        self.vblank_irq = false;
        self.joypad = 0xFF;
        self.serial_transfer = false;
        self.serial_internal_clock = false;
        self.io_event = false;
        self.track_uninit = false;
        self.trace_pc = 0;
        self.m_cycles = 0;
        self.div_reset_cycle = 0;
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
        const off = @as(usize, actual) * 0x4000;
        self.rom_bank_ptr = self.rom_ptr + off;
        self.rom_bank_base = self.rom_bank_ptr - 0x4000;
        self.code_bank_ptr = self.code_rom_ptr + off;
    }

    pub fn addTrap(self: *Bus, bank: u8, addr: u16, id: u16) void {
        assert(self.trap_table == null);
        assert(addr < 0x8000);
        assert(self.trap_len < MAX_TRAPS);
        self.traps[self.trap_len] = .{ .bank = bank, .addr = addr, .id = id };
        self.trap_len += 1;
        bitSet(&self.trap_bits, addr);
    }

    pub inline fn hasTrapBit(self: *const Bus, pc: u16) bool {
        return bitTest(&self.trap_bits, pc);
    }

    pub inline fn lookupTrap(self: *const Bus, pc: u16) ?u16 {
        if (pc >= 0x8000) return null;
        if (self.trap_table) |table| {
            const op = if (pc < 0x4000) self.code_rom_ptr[pc] else self.code_bank_ptr[pc - 0x4000];
            if (op != TRAP_OPCODE) return null;
            return @call(.never_inline, TrapTable.lookup, .{ table, self.rom_bank, pc });
        }
        if (!bitTest(&self.trap_bits, pc)) return null;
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

    pub inline fn readByteDirect(self: *const Bus, addr: u16) u8 {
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

    pub inline fn readRomBank(self: *const Bus, bank: u8, addr: u16) u8 {
        if (addr < 0x4000) return self.rom_ptr[addr];
        assert(addr < 0x8000);
        return self.rom_ptr[@as(usize, bank & self.rom_bank_mask) * 0x4000 + (addr - 0x4000)];
    }

    pub inline fn readU16BE(self: *const Bus, addr: u16) u16 {
        const hi: u16 = self.readByteDirect(addr);
        const lo: u16 = self.readByteDirect(addr + 1);
        return (hi << 8) | lo;
    }

    pub fn writeU16BE(self: *Bus, addr: u16, val: u16) void {
        self.writeByteDirect(addr, @truncate(val >> 8));
        self.writeByteDirect(addr + 1, @truncate(val));
    }

    pub inline fn advanceCycles(self: *Bus, m_cycles: u64) void {
        const prev = self.m_cycles;
        const next = prev + m_cycles;
        self.m_cycles = next;
        if (self.vblank_irq) {
            @branchHint(.unlikely);
            @call(.never_inline, checkVBlankIrq, .{ self, prev, next });
        }
    }

    fn checkVBlankIrq(self: *Bus, prev: u64, next: u64) void {
        @branchHint(.cold);
        const prev_lines = prev / 114;
        const next_lines = next / 114;
        if (next_lines > prev_lines) {
            // Check whether any crossed scanline landed on LY == 144 (initial LY is 144).
            var line = prev_lines + 1;
            while (line <= next_lines) : (line += 1) {
                if ((144 + line) % 154 == 144) {
                    self.io[IO.IF] |= cpu.INT_VBLANK;
                    break;
                }
            }
        }
    }

    pub inline fn currentLy(self: *const Bus) u8 {
        return @intCast((144 + (self.m_cycles / 114)) % 154);
    }

    pub fn tick(self: *Bus, m_cycles: u8) void {
        self.advanceCycles(m_cycles);
    }

    pub inline fn requestInterrupt(self: *Bus, mask: u8) void {
        self.io[IO.IF] |= mask;
    }

    /// Fast instruction/operand fetch from ROM (falls back to `readSlow` for RAM/HRAM execution).
    pub inline fn fetch(self: *Bus, pc: u16) u8 {
        if (pc < 0x8000) {
            return if (pc < 0x4000) self.rom_ptr[pc] else self.rom_bank_ptr[pc - 0x4000];
        } else {
            @branchHint(.cold);
            return @call(.never_inline, readSlow, .{ self, pc });
        }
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

    /// Zero-cost bus view used inside `Machine.runFastSlice` where `track_uninit` is known false
    /// at comptime, eliminating per-access uninit checks from all 256 specialized opcode handlers
    /// and syncing `b.m_cycles` lazily only on cold I/O slow paths.
    pub const FastView = struct {
        b: *Bus,
        slice_end: *const u64,
        rem: i64,

        inline fn currentCycles(self: FastView) u64 {
            return self.slice_end.* - @as(u64, @intCast(self.rem)) - 1;
        }

        pub inline fn fetch(self: FastView, pc: u16) u8 {
            if (pc < 0x4000) {
                return self.b.rom_ptr[pc];
            } else if (pc < 0x8000) {
                return self.b.rom_bank_base[pc];
            } else {
                @branchHint(.cold);
                return @call(.never_inline, readSlowCycles, .{ self.b, pc, self.currentCycles() });
            }
        }

        pub inline fn read(self: FastView, addr: u16) u8 {
            return switch (@as(u3, @truncate(addr >> 13))) {
                0, 1 => self.b.rom_ptr[addr],
                2, 3 => self.b.rom_bank_ptr[addr & 0x3FFF],
                4 => self.b.vram[addr & 0x1FFF],
                6 => self.b.wram[addr & 0x1FFF],
                7 => if (addr >= 0xFF80 and addr < 0xFFFF)
                    self.b.hram[addr - 0xFF80]
                else
                    @call(.never_inline, readSlowCycles, .{ self.b, addr, self.currentCycles() }),
                5 => @call(.never_inline, readSlowCycles, .{ self.b, addr, self.currentCycles() }),
            };
        }

        pub inline fn write(self: FastView, addr: u16, val: u8) void {
            switch (@as(u3, @truncate(addr >> 13))) {
                6 => self.b.wram[addr & 0x1FFF] = val,
                4 => self.b.vram[addr & 0x1FFF] = val,
                7 => if (addr >= 0xFF80 and addr < 0xFFFF) {
                    self.b.hram[addr - 0xFF80] = val;
                } else {
                    @call(
                        .never_inline,
                        writeSlowCycles,
                        .{ self.b, addr, val, self.currentCycles() },
                    );
                },
                0, 1, 2, 3, 5 => @call(
                    .never_inline,
                    writeSlowCycles,
                    .{ self.b, addr, val, self.currentCycles() },
                ),
            }
        }

        pub inline fn push16(self: FastView, sp: u16, val: u16) u16 {
            const new_sp = sp -% 2;
            if (sp >= 0xC002 and sp <= 0xE000) {
                const idx = new_sp - 0xC000;
                self.b.wram[idx] = @truncate(val);
                self.b.wram[idx + 1] = @truncate(val >> 8);
            } else {
                @branchHint(.cold);
                @call(.never_inline, push16Slow, .{ self.b, sp, val, self.currentCycles() });
            }
            return new_sp;
        }

        pub inline fn pop16(self: FastView, sp: u16) struct { val: u16, sp: u16 } {
            if (sp >= 0xC000 and sp <= 0xDFFE) {
                const idx = sp - 0xC000;
                const lo: u16 = self.b.wram[idx];
                const hi: u16 = self.b.wram[idx + 1];
                return .{ .val = (hi << 8) | lo, .sp = sp +% 2 };
            } else {
                @branchHint(.cold);
                return .{
                    .val = @call(.never_inline, pop16Slow, .{ self.b, sp, self.currentCycles() }),
                    .sp = sp +% 2,
                };
            }
        }
    };

    fn readSlowCycles(self: *Bus, addr: u16, cycles: u64) callconv(cold_cc) u8 {
        @branchHint(.cold);
        self.m_cycles = cycles;
        return self.readSlow(addr);
    }

    fn writeSlowCycles(self: *Bus, addr: u16, val: u8, cycles: u64) callconv(cold_cc) void {
        @branchHint(.cold);
        self.m_cycles = cycles;
        self.writeSlow(addr, val);
    }

    fn push16Slow(self: *Bus, sp: u16, val: u16, cycles: u64) callconv(cold_cc) void {
        @branchHint(.cold);
        self.m_cycles = cycles;
        self.write(sp -% 1, @truncate(val >> 8));
        self.write(sp -% 2, @truncate(val));
    }

    fn pop16Slow(self: *Bus, sp: u16, cycles: u64) callconv(cold_cc) u16 {
        @branchHint(.cold);
        self.m_cycles = cycles;
        const lo: u16 = self.read(sp);
        const hi: u16 = self.read(sp +% 1);
        return (hi << 8) | lo;
    }

    pub inline fn read(self: *Bus, addr: u16) u8 {
        return switch (@as(u3, @truncate(addr >> 13))) {
            0, 1 => self.rom_ptr[addr],
            2, 3 => self.rom_bank_ptr[addr & 0x3FFF],
            4 => self.vram[addr & 0x1FFF],
            6 => if (!self.track_uninit)
                self.wram[addr & 0x1FFF]
            else
                @call(.never_inline, readSlow, .{ self, addr }),
            7 => if (addr >= 0xFF80 and addr < 0xFFFF and !self.track_uninit)
                self.hram[addr - 0xFF80]
            else
                @call(.never_inline, readSlow, .{ self, addr }),
            5 => @call(.never_inline, readSlow, .{ self, addr }),
        };
    }

    pub fn readSlow(self: *Bus, addr: u16) u8 {
        @branchHint(.cold);
        return switch (addr) {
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
                if (self.track_uninit and !bitTest(&self.wram_init, idx)) self.recordUninit(addr);
                break :blk self.wram[idx];
            },
            0xE000...0xFDFF => blk: {
                const idx = addr - 0xE000;
                if (self.track_uninit and !bitTest(&self.wram_init, idx)) self.recordUninit(addr);
                break :blk self.wram[idx];
            },
            0xFE00...0xFE9F => self.oam[addr - 0xFE00],
            0xFEA0...0xFEFF => 0xFF,
            0xFF00...0xFF7F => self.readIO(@truncate(addr - 0xFF00)),
            0xFF80...0xFFFE => blk: {
                const idx = addr - 0xFF80;
                if (self.track_uninit and !bitTest(&self.hram_init, idx)) self.recordUninit(addr);
                break :blk self.hram[idx];
            },
            0xFFFF => self.ie,
            else => unreachable,
        };
    }

    pub inline fn write(self: *Bus, addr: u16, val: u8) void {
        switch (@as(u3, @truncate(addr >> 13))) {
            6 => if (!self.track_uninit) {
                self.wram[addr & 0x1FFF] = val;
            } else {
                @call(.never_inline, writeSlow, .{ self, addr, val });
            },
            4 => self.vram[addr & 0x1FFF] = val,
            7 => if (addr >= 0xFF80 and addr < 0xFFFF and !self.track_uninit) {
                self.hram[addr - 0xFF80] = val;
            } else {
                @call(.never_inline, writeSlow, .{ self, addr, val });
            },
            0, 1, 2, 3, 5 => @call(.never_inline, writeSlow, .{ self, addr, val }),
        }
    }

    fn writeSlow(self: *Bus, addr: u16, val: u8) void {
        @branchHint(.cold);
        switch (addr) {
            // MBC3 RAM enable
            0x0000...0x1FFF => self.ram_enabled = (val & 0x0F) == 0x0A,
            // MBC3 ROM bank select (7-bit, bank 0 maps to 1)
            0x2000...0x3FFF => {
                self.setRomBank(val);
                self.io_event = true;
            },
            // MBC3 RAM bank / RTC register select
            0x4000...0x5FFF => self.ram_bank = val,
            // MBC3 RTC latch (no-op)
            0x6000...0x7FFF => {},
            0xA000...0xBFFF => {
                if (self.ram_enabled and self.ram_bank <= 3) {
                    self.sram[@as(usize, self.ram_bank) * 0x2000 + (addr - 0xA000)] = val;
                    self.sram_dirty = true;
                }
            },
            0xC000...0xDFFF => {
                const idx = addr - 0xC000;
                self.wram[idx] = val;
                if (self.track_uninit) bitSet(&self.wram_init, idx);
            },
            0xE000...0xFDFF => {
                const idx = addr - 0xE000;
                self.wram[idx] = val;
                if (self.track_uninit) bitSet(&self.wram_init, idx);
            },
            0xFE00...0xFE9F => self.oam[addr - 0xFE00] = val,
            0xFEA0...0xFEFF => {},
            0xFF00...0xFF7F => self.writeIO(@truncate(addr - 0xFF00), val),
            0xFF80...0xFFFE => {
                const idx = addr - 0xFF80;
                self.hram[idx] = val;
                if (self.track_uninit) bitSet(&self.hram_init, idx);
            },
            0xFFFF => {
                self.ie = val;
                if ((self.ie & self.io[IO.IF] & 0x1F) != 0) self.io_event = true;
            },
            else => unreachable,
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
            IO.DIV => @truncate((self.m_cycles -% self.div_reset_cycle) >> 6),
            IO.LY => self.currentLy(),
            // Report HBlank/VBlank mode so VRAM-wait spinloops (bit 1, [hl]) never stall
            IO.STAT => (self.io[IO.STAT] & 0xFC) | (if (self.currentLy() >= 144) @as(u8, 1) else 0),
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
                    if (self.serial_internal_clock) self.io_event = true;
                }
            },
            IO.DIV => {
                self.div_reset_cycle = self.m_cycles;
                self.io[IO.DIV] = 0;
            },
            IO.DMA => {
                self.io[IO.DMA] = val;
                const base = @as(u16, val) << 8;
                for (0..0xA0) |i| {
                    self.oam[i] = self.readByteDirect(base + @as(u16, @intCast(i)));
                }
            },
            IO.IF => {
                self.io[IO.IF] = val & 0x1F;
                if ((self.ie & self.io[IO.IF] & 0x1F) != 0) self.io_event = true;
            },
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
