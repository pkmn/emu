pub const bus = @import("bus.zig");
pub const cpu = @import("cpu.zig");
pub const link = @import("link.zig");
pub const sym = @import("sym.zig");

pub const Bus = bus.Bus;
pub const Cpu = cpu.Cpu;
pub const IO = bus.IO;
pub const Link = link.Link;
pub const Sym = sym.Table;
pub const Trap = bus.Trap;

pub const Machine = struct {
    cpu: Cpu,
    instructions: u64,
    cycles: u64,
    bus: Bus,

    /// Initializes the machine in-place without copying ~55 KiB onto the stack.
    pub fn init(self: *Machine, rom: []const u8) void {
        self.cpu = .{};
        self.instructions = 0;
        self.cycles = 0;
        self.bus.init(rom);
    }

    /// Resets CPU and RAM in-place while preserving the loaded ROM and installed traps.
    pub fn reset(self: *Machine) void {
        self.cpu = .{};
        self.instructions = 0;
        self.cycles = 0;
        self.bus.reset();
    }

    /// Advances cycle counters (including lazy DIV/LY timers on the bus).
    pub inline fn addCycles(self: *Machine, delta: u64) void {
        self.cycles += delta;
        self.bus.advanceCycles(delta);
    }

    /// Steps one instruction (or interrupt dispatch), advancing hardware timers.
    /// Returns the trap ID if PC hit a registered trap BEFORE executing the instruction.
    pub inline fn step(self: *Machine) ?u16 {
        if ((self.bus.ie & self.bus.io[bus.IO.IF] & 0x1F) != 0) {
            @branchHint(.unlikely);
            if (self.cpu.serviceInterrupts(&self.bus) != 0) {
                self.addCycles(5);
                return null;
            }
        }
        if (self.cpu.halted) {
            @branchHint(.unlikely);
            self.addCycles(1);
            self.instructions += 1;
            return null;
        }
        if (self.bus.lookupTrap(self.cpu.pc)) |trap_id| {
            return trap_id;
        }
        if (self.bus.track_uninit) {
            @branchHint(.unlikely);
            self.bus.trace_pc = self.cpu.pc;
        }
        const m = self.cpu.stepInstruction(&self.bus);
        self.addCycles(m);
        self.instructions += 1;
        return null;
    }

    /// Executes the instruction at the current PC without checking traps
    /// (used to resume past read-only observer or coroutine-yield traps).
    pub fn stepNoTrap(self: *Machine) void {
        if (self.bus.track_uninit) {
            @branchHint(.unlikely);
            self.bus.trace_pc = self.cpu.pc;
        }
        const m = self.cpu.stepInstruction(&self.bus);
        self.addCycles(m);
        self.instructions += 1;
    }

    /// Executes a synthetic SM83 `RET` (used by PC-trap hooks to return to caller).
    pub fn ret(self: *Machine) void {
        self.cpu.pc = self.cpu.pop16(&self.bus);
    }
};
