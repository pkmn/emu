const std = @import("std");
const assert = std.debug.assert;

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
pub const TrapTable = bus.TrapTable;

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

    /// Initializes the machine in-place with a shared `0xD3`-patched `TrapTable`.
    pub fn initWithTraps(self: *Machine, table: *const TrapTable) void {
        self.cpu = .{};
        self.instructions = 0;
        self.cycles = 0;
        self.bus.initWithTraps(table);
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

    pub const SliceResult = struct {
        trap: ?u16 = null,
        steps: u64 = 0,
    };

    /// Runs the fast direct-threaded SM83 loop with `Cpu` kept fully in hardware registers
    /// (zero stack spills, zero slow-path code bloat). When `patched_traps` is true, trapped
    /// ROM PCs are patched with `0xD3` (`TRAP_OPCODE`) so non-trap instructions pay zero trap
    /// lookup overhead. Returns M-cycles elapsed (which upper-bounds instructions executed).
    fn runFastSlice(
        self: *Machine,
        comptime patched_traps: bool,
        cycle_limit: u64,
    ) u64 {
        @setEvalBranchQuota(20_000);
        assert(self.cpu.pc < 0x8000);
        assert(!self.bus.track_uninit and !self.bus.vblank_irq);
        assert(!self.cpu.halted and !self.cpu.halt_bug and !self.cpu.ime_delay);
        assert(!self.cpu.ime or (self.bus.ie & self.bus.io[bus.IO.IF] & 0x1F) == 0);
        assert(patched_traps == (self.bus.trap_table != null));

        var cpu_reg = self.cpu;
        const start_cycles = self.cycles;
        var cycles = start_cycles;
        const b = &self.bus;
        const code_rom0 = b.code_rom_ptr;
        const code_romx = b.code_bank_ptr - 0x4000;
        b.io_event = false;
        defer {
            const elapsed = cycles - start_cycles;
            self.cpu = cpu_reg;
            self.cycles = cycles;
            b.m_cycles = cycles;
            self.instructions += elapsed;
        }

        const start_pc = cpu_reg.pc;
        const first_op = (if (start_pc < 0x4000) code_rom0 else code_romx)[start_pc];
        cpu_reg.pc = start_pc +% 1;

        dispatch: switch (first_op) {
            inline 0x00...0xFF => |opc| {
                if (comptime (patched_traps and opc == bus.TRAP_OPCODE)) {
                    @branchHint(.unlikely);
                    cpu_reg.pc -%= 1;
                    break :dispatch;
                }
                const fb: Bus.FastView = .{ .b = b, .cycles = cycles };
                const m = cpu_reg.execComptime(&fb, opc);
                cycles += m;
                if (comptime (opc == 0x76 or opc == 0xFB or opc == 0xD9)) break :dispatch;
                if (comptime Cpu.mayWriteMemory(opc)) {
                    if (b.io_event) {
                        @branchHint(.unlikely);
                        b.io_event = false;
                        break :dispatch;
                    }
                }
                if (cycles >= cycle_limit) break :dispatch;
                const pc = cpu_reg.pc;
                if (pc >= 0x8000) {
                    @branchHint(.unlikely);
                    break :dispatch;
                }
                if (comptime !patched_traps) {
                    if (b.hasTrapBit(pc)) {
                        @branchHint(.unlikely);
                        break :dispatch;
                    }
                }
                const next_op = (if (pc < 0x4000) code_rom0 else code_romx)[pc];
                cpu_reg.pc = pc +% 1;
                continue :dispatch next_op;
            },
        }
        return cycles - start_cycles;
    }

    /// Runs instructions in a tight register-resident loop until hitting a registered PC trap,
    /// reaching `target_cycles`, exhausting `max_steps`, or (when `stop_on_serial_master` is set)
    /// arming an internal-clock serial transfer (`SC = 0x81`).
    pub fn runSlice(
        self: *Machine,
        target_cycles: u64,
        max_steps: u64,
        stop_on_serial_master: bool,
    ) SliceResult {
        var steps: u64 = 0;
        const b = &self.bus;

        while (steps < max_steps and self.cycles < target_cycles) {
            if ((b.ie & b.io[bus.IO.IF] & 0x1F) != 0) {
                @branchHint(.unlikely);
                if (self.cpu.serviceInterrupts(b) != 0) {
                    self.addCycles(5);
                    self.instructions += 1;
                    steps += 1;
                    continue;
                }
            }
            if (self.cpu.halted) {
                @branchHint(.unlikely);
                if (!b.vblank_irq and target_cycles < std.math.maxInt(u64)) {
                    const delta = @min(target_cycles - self.cycles, max_steps - steps);
                    self.addCycles(delta);
                    self.instructions += delta;
                    steps += delta;
                    break;
                }
                self.addCycles(1);
                self.instructions += 1;
                steps += 1;
                continue;
            }
            if (b.lookupTrap(self.cpu.pc)) |trap_id| {
                return .{ .trap = trap_id, .steps = steps };
            }

            if (self.cpu.pc < 0x8000 and !b.track_uninit and !b.vblank_irq and
                !self.cpu.halt_bug and !self.cpu.ime_delay)
            {
                // Every SM83 instruction takes >= 1 M-cycle, so bounding cycles also bounds steps.
                const cycle_limit = @min(target_cycles, self.cycles +| (max_steps - steps));
                const ran = if (b.trap_table != null)
                    @call(.never_inline, runFastSlice, .{ self, true, cycle_limit })
                else
                    @call(.never_inline, runFastSlice, .{ self, false, cycle_limit });
                if (ran == 0) {
                    // Unpatched 0xD3 byte in ROM data (not a registered trap): illegal SM83 lockup.
                    @branchHint(.unlikely);
                    self.cpu.ime = false;
                    self.addCycles(1);
                    self.instructions += 1;
                    steps += 1;
                    continue;
                }
                steps += ran;
                if (stop_on_serial_master and b.serial_transfer and b.serial_internal_clock) {
                    return .{ .trap = null, .steps = steps };
                }
                continue;
            }

            if (b.track_uninit) {
                @branchHint(.unlikely);
                b.trace_pc = self.cpu.pc;
            }
            const m = @call(.never_inline, Cpu.stepInstruction, .{ &self.cpu, b });
            self.addCycles(m);
            self.instructions += 1;
            steps += 1;
            if (stop_on_serial_master and b.serial_transfer and b.serial_internal_clock) {
                @branchHint(.unlikely);
                break;
            }
        }
        return .{ .trap = null, .steps = steps };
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
