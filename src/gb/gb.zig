const builtin = @import("builtin");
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

    const use_tail_dispatch = builtin.zig_backend == .stage2_llvm and builtin.mode != .debug;

    const fast_cc: std.lang.CallingConvention = if (use_tail_dispatch) switch (builtin.cpu.arch) {
        .aarch64, .aarch64_be => .{ .aarch64_preserve_none = .{} },
        .x86_64 => .{ .x86_64_preserve_none = .{} },
        else => .auto,
    } else .auto;

    // 10 scalar arguments fit completely in GPRs on both x86_64_preserve_none (10 arg regs)
    // and aarch64_preserve_none (13 arg regs), keeping all hot SM83 registers (pc, a, f,
    // bc, de, hl) unpacked with zero stack spills. Less-frequent `sp` and IME/HALT flags
    // sync directly with `Machine.cpu` only in the opcodes that touch them.
    const FastHandler = *const fn (
        b: *Bus,
        code_rom0: [*]const u8,
        code_romx: [*]const u8,
        rem: i64,
        pc: u16,
        a: u8,
        f: u8,
        bc: u16,
        de: u16,
        hl: u16,
    ) callconv(fast_cc) i64;

    fn isImeOrHaltOp(comptime opc: u8) bool {
        return switch (opc) {
            0x76, 0xD9, 0xF3, 0xFB => true,
            0xD3, 0xDB, 0xDD, 0xE3, 0xE4, 0xEB, 0xEC, 0xED, 0xF4, 0xFC, 0xFD => true,
            else => false,
        };
    }

    fn touchesSp(comptime opc: u8) bool {
        return switch (opc) {
            0x08, 0x31, 0x33, 0x39, 0x3B, 0xE8, 0xF8, 0xF9 => true,
            0xC0, 0xC8, 0xD0, 0xD8, 0xC9, 0xD9 => true,
            0xC1, 0xD1, 0xE1, 0xF1 => true,
            0xC4, 0xCC, 0xD4, 0xDC, 0xCD => true,
            0xC5, 0xD5, 0xE5, 0xF5 => true,
            0xC7, 0xCF, 0xD7, 0xDF, 0xE7, 0xEF, 0xF7, 0xFF => true,
            else => false,
        };
    }

    const FastDispatch = struct {
        const table: [256]FastHandler = blk: {
            @setEvalBranchQuota(10_000);
            var t: [256]FastHandler = undefined;
            for (0..256) |i| {
                t[i] = &makeHandler(@intCast(i)).call;
            }
            break :blk t;
        };

        fn exit(
            b: *Bus,
            _: [*]const u8,
            _: [*]const u8,
            rem: i64,
            pc: u16,
            a: u8,
            f: u8,
            bc: u16,
            de: u16,
            hl: u16,
        ) callconv(fast_cc) i64 {
            @branchHint(.cold);
            const self: *Machine = @fieldParentPtr("bus", b);
            self.cpu.a = a;
            self.cpu.f = f;
            self.cpu.setBC(bc);
            self.cpu.setDE(de);
            self.cpu.setHL(hl);
            self.cpu.pc = pc;
            return rem;
        }

        fn makeHandler(comptime opc: u8) type {
            return struct {
                fn call(
                    b: *Bus,
                    code_rom0: [*]const u8,
                    code_romx: [*]const u8,
                    rem_in: i64,
                    pc_in: u16,
                    a_in: u8,
                    f_in: u8,
                    bc_in: u16,
                    de_in: u16,
                    hl_in: u16,
                ) callconv(fast_cc) i64 {
                    if (comptime opc == bus.TRAP_OPCODE) {
                        @branchHint(.unlikely);
                        return @call(.always_tail, exit, .{
                            b,          code_rom0, code_romx, rem_in,
                            pc_in -% 1, a_in,      f_in,      bc_in,
                            de_in,      hl_in,
                        });
                    }

                    const self: *Machine = @fieldParentPtr("bus", b);
                    var cpu_reg: Cpu = .{
                        .a = a_in,
                        .f = f_in,
                        .b = @truncate(bc_in >> 8),
                        .c = @truncate(bc_in),
                        .d = @truncate(de_in >> 8),
                        .e = @truncate(de_in),
                        .h = @truncate(hl_in >> 8),
                        .l = @truncate(hl_in),
                        .sp = if (comptime touchesSp(opc)) self.cpu.sp else 0,
                        .pc = pc_in,
                        .ime = if (comptime isImeOrHaltOp(opc)) self.cpu.ime else false,
                        .ime_delay = false,
                        .halted = false,
                        .halt_bug = false,
                    };

                    const fb: Bus.FastView = .{
                        .b = b,
                        .slice_end = &self.cycles,
                        .rem = rem_in,
                    };
                    const m = cpu_reg.execComptime(&fb, opc);
                    const rem = rem_in -% @as(i64, m);

                    if (comptime touchesSp(opc)) {
                        self.cpu.sp = cpu_reg.sp;
                    }
                    if (comptime isImeOrHaltOp(opc)) {
                        self.cpu.ime = cpu_reg.ime;
                        self.cpu.ime_delay = cpu_reg.ime_delay;
                        self.cpu.halted = cpu_reg.halted;
                        self.cpu.halt_bug = cpu_reg.halt_bug;
                    }

                    if (comptime (opc == 0x76 or opc == 0xFB or opc == 0xD9)) {
                        return @call(.always_tail, exit, .{
                            b,            code_rom0,    code_romx, rem,
                            cpu_reg.pc,   cpu_reg.a,    cpu_reg.f, cpu_reg.bc(),
                            cpu_reg.de(), cpu_reg.hl(),
                        });
                    }

                    if (comptime Cpu.mayWriteMemory(opc)) {
                        if (b.io_event) {
                            @branchHint(.unlikely);
                            b.io_event = false;
                            return @call(.always_tail, exit, .{
                                b,            code_rom0,    code_romx, rem,
                                cpu_reg.pc,   cpu_reg.a,    cpu_reg.f, cpu_reg.bc(),
                                cpu_reg.de(), cpu_reg.hl(),
                            });
                        }
                    }

                    if (rem < 0) {
                        @branchHint(.unlikely);
                        return @call(.always_tail, exit, .{
                            b,            code_rom0,    code_romx, rem,
                            cpu_reg.pc,   cpu_reg.a,    cpu_reg.f, cpu_reg.bc(),
                            cpu_reg.de(), cpu_reg.hl(),
                        });
                    }

                    const pc = cpu_reg.pc;
                    if (pc >= 0x8000) {
                        @branchHint(.unlikely);
                        return @call(.always_tail, exit, .{
                            b,            code_rom0,    code_romx, rem,
                            pc,           cpu_reg.a,    cpu_reg.f, cpu_reg.bc(),
                            cpu_reg.de(), cpu_reg.hl(),
                        });
                    }

                    const next_op = (if (pc < 0x4000) code_rom0 else code_romx)[pc];
                    return @call(.always_tail, table[next_op], .{
                        b,            code_rom0,    code_romx, rem,
                        pc +% 1,      cpu_reg.a,    cpu_reg.f, cpu_reg.bc(),
                        cpu_reg.de(), cpu_reg.hl(),
                    });
                }
            };
        }
    };

    /// Runs the fast direct-threaded SM83 loop via musttail handlers with `Cpu` kept fully in
    /// hardware registers (zero stack spills, O(N) compile time). Used when ROM traps are either
    /// patched via `TrapTable` (`0xD3`) or absent (`trap_len == 0`). Returns M-cycles elapsed.
    fn runFastSlice(self: *Machine, cycle_limit: u64) u64 {
        assert(self.cpu.pc < 0x8000);
        assert(!self.bus.track_uninit and !self.bus.vblank_irq);
        assert(!self.cpu.halted and !self.cpu.halt_bug and !self.cpu.ime_delay);
        assert(!self.cpu.ime or (self.bus.ie & self.bus.io[bus.IO.IF] & 0x1F) == 0);
        assert(self.bus.trap_table != null or self.bus.trap_len == 0);

        const start_cycles = self.cycles;
        const max_slice = @min(cycle_limit - start_cycles, @as(u64, std.math.maxInt(i64)));
        assert(max_slice >= 1);
        self.cycles = start_cycles + max_slice;
        const b = &self.bus;
        const code_rom0 = b.code_rom_ptr;
        const code_romx = b.code_bank_ptr - 0x4000;
        b.io_event = false;

        const start_pc = self.cpu.pc;
        const first_op = (if (start_pc < 0x4000) code_rom0 else code_romx)[start_pc];

        const end_rem = FastDispatch.table[first_op](
            b,
            code_rom0,
            code_romx,
            @intCast(max_slice - 1),
            start_pc +% 1,
            self.cpu.a,
            self.cpu.f,
            self.cpu.bc(),
            self.cpu.de(),
            self.cpu.hl(),
        );
        const elapsed = (max_slice - 1) -% @as(u64, @bitCast(end_rem));
        const end_cycles = start_cycles + elapsed;
        self.cycles = end_cycles;
        b.m_cycles = end_cycles;
        self.instructions += elapsed;
        return elapsed;
    }

    /// Fallback register-resident slice loop for unpatched per-instance `Bus.addTrap` traps
    /// and non-LLVM backends.
    fn runLoopSlice(self: *Machine, comptime check_traps: bool, cycle_limit: u64) u64 {
        assert(self.cpu.pc < 0x8000);
        assert(!self.bus.track_uninit and !self.bus.vblank_irq);
        assert(!self.cpu.halted and !self.cpu.halt_bug and !self.cpu.ime_delay);
        assert(!self.cpu.ime or (self.bus.ie & self.bus.io[bus.IO.IF] & 0x1F) == 0);

        var cpu_reg = self.cpu;
        const start_cycles = self.cycles;
        var cycles = start_cycles;
        const b = &self.bus;
        const code_rom0 = b.code_rom_ptr;
        const code_romx = b.code_bank_ptr - 0x4000;
        b.io_event = false;

        while (true) {
            const pc = cpu_reg.pc;
            const op = (if (pc < 0x4000) code_rom0 else code_romx)[pc];
            if (comptime !check_traps) {
                if (op == bus.TRAP_OPCODE) break;
            }
            cpu_reg.pc = pc +% 1;
            b.m_cycles = cycles;
            const m = cpu_reg.exec(b, op);
            cycles += m;
            if (op == 0x76 or op == 0xFB or op == 0xD9) break;
            if (b.io_event) {
                @branchHint(.unlikely);
                b.io_event = false;
                break;
            }
            if (cycles >= cycle_limit) break;
            const next_pc = cpu_reg.pc;
            if (next_pc >= 0x8000) break;
            if (comptime check_traps) {
                if (b.hasTrapBit(next_pc)) break;
            }
        }

        const elapsed = cycles - start_cycles;
        self.cpu = cpu_reg;
        self.cycles = cycles;
        b.m_cycles = cycles;
        self.instructions += elapsed;
        return elapsed;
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
                const ran = if (b.trap_table != null or b.trap_len == 0)
                    if (comptime use_tail_dispatch)
                        @call(.never_inline, runFastSlice, .{ self, cycle_limit })
                    else
                        @call(.never_inline, runLoopSlice, .{ self, false, cycle_limit })
                else
                    @call(.never_inline, runLoopSlice, .{ self, true, cycle_limit });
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
