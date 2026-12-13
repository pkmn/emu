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
    cpu: Cpu = .{},
    bus: Bus,
    instructions: u64 = 0,
    cycles: u64 = 0,

    pub fn init(rom: []const u8) Machine {
        return .{ .bus = Bus.init(rom) };
    }

    /// Steps one instruction (or interrupt dispatch), advancing hardware timers.
    /// Returns the trap ID if PC hit a registered trap BEFORE executing the instruction.
    pub fn step(self: *Machine) ?u16 {
        if (self.cpu.serviceInterrupts(&self.bus) != 0) {
            self.bus.tick(5);
            self.cycles += 5;
            return null;
        }
        if (self.cpu.halted) {
            self.bus.tick(1);
            self.cycles += 1;
            self.instructions += 1;
            return null;
        }
        if (self.bus.lookupTrap(self.cpu.pc)) |trap_id| {
            return trap_id;
        }
        self.bus.trace_pc = self.cpu.pc;
        const m = self.cpu.stepInstruction(&self.bus);
        self.bus.tick(m);
        self.cycles += m;
        self.instructions += 1;
        return null;
    }

    /// Executes the instruction at the current PC without checking traps
    /// (used to resume past read-only observer or coroutine-yield traps).
    pub fn stepNoTrap(self: *Machine) void {
        self.bus.trace_pc = self.cpu.pc;
        const m = self.cpu.stepInstruction(&self.bus);
        self.bus.tick(m);
        self.cycles += m;
        self.instructions += 1;
    }

    /// Executes a synthetic SM83 `RET` (used by PC-trap hooks to return to caller).
    pub fn ret(self: *Machine) void {
        self.cpu.pc = self.cpu.pop16(&self.bus);
    }
};
