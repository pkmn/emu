const bus_mod = @import("bus.zig");
const cpu_mod = @import("cpu.zig");
const gb = @import("gb.zig");
const std = @import("std");

const IO = bus_mod.IO;
const Machine = gb.Machine;

/// M-cycles per 8-bit link-cable serial byte at 8192 Hz (1.048576 MHz / 8192 Hz * 8 bits).
pub const SERIAL_TRANSFER_CYCLES: u64 = 1024;
/// M-cycles per Game Boy video frame (70224 T-cycles / 4).
pub const FRAME_CYCLES: u64 = 17556;
/// Max M-cycle slice for free-running console interleaving (<= SERIAL_TRANSFER_CYCLES so serial
/// timing stays cycle-exact with single-instruction stepping).
const SLICE_CYCLES: u64 = SERIAL_TRANSFER_CYCLES;

pub const ConsoleId = enum(u1) {
    gb1 = 0,
    gb2 = 1,
};

pub const StepEvent = struct {
    console: ConsoleId,
    trap: u16,
};

pub const RunResult = union(enum) {
    trap: struct {
        console: ConsoleId,
        trap: u16,
        steps: u64,
    },
    budget_exceeded: u64,
};

/// Dual-Game Boy hardware link-cable runner.
/// `gb1` is Player 1 (master / internal clock, `SC = 0x81`).
/// `gb2` is Player 2 (slave / external clock, `SC = 0x80`).
pub const Link = struct {
    gb1: Machine,
    gb2: Machine,
    serial_pending: bool,
    serial_complete_cycle: u64,

    /// Initializes both consoles in-place without copying ~110 KiB onto the stack.
    pub fn init(self: *Link, rom: []const u8) void {
        self.gb1.init(rom);
        self.gb2.init(rom);
        self.serial_pending = false;
        self.serial_complete_cycle = 0;
    }

    /// Initializes both consoles in-place with a shared `0xD3`-patched `TrapTable`.
    pub fn initWithTraps(self: *Link, table: *const bus_mod.TrapTable) void {
        self.gb1.initWithTraps(table);
        self.gb2.initWithTraps(table);
        self.serial_pending = false;
        self.serial_complete_cycle = 0;
    }

    /// Resets both consoles and serial state in-place while preserving ROM and installed traps.
    pub fn reset(self: *Link) void {
        self.gb1.reset();
        self.gb2.reset();
        self.serial_pending = false;
        self.serial_complete_cycle = 0;
    }

    /// Checks whether `gb1` initiated an internal-clock serial transfer and completes any
    /// in-flight transfer once both active consoles have reached `serial_complete_cycle`.
    pub fn tickSerial(self: *Link, gb1_paused: bool, gb2_paused: bool) void {
        if (!self.serial_pending and
            self.gb1.bus.serial_transfer and
            self.gb1.bus.serial_internal_clock)
        {
            self.serial_pending = true;
            self.serial_complete_cycle = self.gb1.cycles + SERIAL_TRANSFER_CYCLES;
        }
        if (self.serial_pending) {
            const g1_ready = gb1_paused or self.gb1.cycles >= self.serial_complete_cycle;
            const g2_ready = gb2_paused or self.gb2.cycles >= self.serial_complete_cycle;
            if (g1_ready and g2_ready) {
                self.completeSerialTransfer();
            }
        }
    }

    fn completeSerialTransfer(self: *Link) void {
        self.serial_pending = false;

        const b1 = self.gb1.bus.io[IO.SB];
        const gb2_armed = self.gb2.bus.serial_transfer and !self.gb2.bus.serial_internal_clock;
        const b2: u8 = if (gb2_armed) self.gb2.bus.io[IO.SB] else 0xFF;

        self.gb1.bus.io[IO.SB] = b2;
        self.gb1.bus.io[IO.SC] &= 0x7F;
        self.gb1.bus.serial_transfer = false;
        self.gb1.bus.requestInterrupt(cpu_mod.INT_SERIAL);

        if (gb2_armed) {
            self.gb2.bus.io[IO.SB] = b1;
            self.gb2.bus.io[IO.SC] &= 0x7F;
            self.gb2.bus.serial_transfer = false;
            self.gb2.bus.requestInterrupt(cpu_mod.INT_SERIAL);
        }
    }

    /// Steps whichever non-paused console is behind in cycle count by one instruction.
    /// Returns a `StepEvent` if that console hit a registered PC trap before executing.
    pub fn stepOne(self: *Link, gb1_paused: bool, gb2_paused: bool) ?StepEvent {
        self.tickSerial(gb1_paused, gb2_paused);
        const pick_gb1 = if (gb1_paused)
            false
        else if (gb2_paused)
            true
        else
            self.gb1.cycles <= self.gb2.cycles;

        if (pick_gb1) {
            if (self.gb1.step()) |trap| {
                return .{ .console = .gb1, .trap = trap };
            }
        } else {
            if (self.gb2.step()) |trap| {
                return .{ .console = .gb2, .trap = trap };
            }
        }
        self.tickSerial(gb1_paused, gb2_paused);
        return null;
    }

    /// Runs both consoles in cycle-bounded slices until either hits a PC trap or `budget` total
    /// SM83 instructions have been executed. Preserves exact serial link-cable transfer timing.
    pub fn runUntilTrap(
        self: *Link,
        gb1_paused: bool,
        gb2_paused: bool,
        budget: u64,
    ) RunResult {
        comptime std.debug.assert(SLICE_CYCLES <= SERIAL_TRANSFER_CYCLES);
        std.debug.assert(!gb1_paused or !gb2_paused);
        var steps: u64 = 0;
        while (steps < budget) {
            self.tickSerial(gb1_paused, gb2_paused);
            const rem = budget - steps;

            if (gb1_paused) {
                const target = if (self.serial_pending and
                    self.gb2.cycles < self.serial_complete_cycle)
                    self.serial_complete_cycle
                else
                    std.math.maxInt(u64);
                const r = self.gb2.runSlice(target, rem, false);
                steps += r.steps;
                if (r.trap) |t| return .{ .trap = .{ .console = .gb2, .trap = t, .steps = steps } };
            } else if (gb2_paused) {
                const target = if (self.serial_pending and
                    self.gb1.cycles < self.serial_complete_cycle)
                    self.serial_complete_cycle
                else
                    std.math.maxInt(u64);
                const r = self.gb1.runSlice(target, rem, !self.serial_pending);
                steps += r.steps;
                if (r.trap) |t| return .{ .trap = .{ .console = .gb1, .trap = t, .steps = steps } };
            } else if (self.serial_pending) {
                if (self.gb1.cycles < self.serial_complete_cycle) {
                    const r = self.gb1.runSlice(self.serial_complete_cycle, rem, false);
                    steps += r.steps;
                    if (r.trap) |t| {
                        return .{ .trap = .{ .console = .gb1, .trap = t, .steps = steps } };
                    }
                } else if (self.gb2.cycles < self.serial_complete_cycle) {
                    const r = self.gb2.runSlice(self.serial_complete_cycle, rem, false);
                    steps += r.steps;
                    if (r.trap) |t| {
                        return .{ .trap = .{ .console = .gb2, .trap = t, .steps = steps } };
                    }
                } else {
                    self.completeSerialTransfer();
                }
            } else if (self.gb1.cycles <= self.gb2.cycles) {
                const target = self.gb2.cycles + SLICE_CYCLES;
                const r = self.gb1.runSlice(target, rem, true);
                steps += r.steps;
                if (r.trap) |t| return .{ .trap = .{ .console = .gb1, .trap = t, .steps = steps } };
            } else {
                const target = self.gb1.cycles;
                const r = self.gb2.runSlice(target, rem, false);
                steps += r.steps;
                if (r.trap) |t| return .{ .trap = .{ .console = .gb2, .trap = t, .steps = steps } };
            }
        }
        return .{ .budget_exceeded = steps };
    }

    pub fn machine(self: *Link, id: ConsoleId) *Machine {
        return switch (id) {
            .gb1 => &self.gb1,
            .gb2 => &self.gb2,
        };
    }
};
