const events = @import("events.zig");
const gb = @import("../gb/gb.zig");
const hooks = @import("hooks.zig");
const state = @import("state.zig");
const symbols = @import("symbols.zig");

const Action = hooks.Action;
const ConsoleSnapshot = state.ConsoleSnapshot;
const Diff = events.Diff;
const Link = gb.Link;
const Setup = state.Setup;
const Symbols = symbols.Symbols;
const TextLog = events.TextLog;
const TrapId = hooks.TrapId;

pub const TURN_BUDGET: u64 = 20_000_000;

pub const Options = struct {
    /// Opt-in leaf graphics skip and bit-exact utility hooks (strict mode = false by default).
    skip_gfx: bool = false,
    /// Enable WRAM/HRAM read-before-write detection for harness verification.
    track_uninit: bool = false,
    /// Max SM83 instructions per turn (summed across both consoles) before declaring freeze/desync.
    turn_budget: u64 = TURN_BUDGET,
};

pub const Side = enum(u1) {
    p1 = 0,
    p2 = 1,
};

pub const Winner = enum {
    p1,
    p2,
    tie,
};

pub const FaintSwitch = struct {
    p1: bool,
    p2: bool,
};

pub const DesyncKind = enum {
    mirror_mismatch,
    turn_order,
    text_mismatch,
    yield_mismatch,
    result_mismatch,
    serial_deadlock,
    unknown_menu,
};

pub const Outcome = union(enum) {
    /// Both consoles synced at `MainInBattleLoop` with both active Pokémon alive.
    turn_start,
    /// One or both consoles need a faint replacement switch.
    faint_switch: FaintSwitch,
    /// Both consoles reached `EndOfBattle` with consistent `wBattleResult`.
    battle_end: Winner,
    /// Cartridge desync detected (WRAM mirror mismatch, text/checkpoint divergence, yield
    /// divergence, or serial deadlock).
    desync: struct {
        kind: DesyncKind,
        detail: Diff,
    },
    /// Cartridge softlock detected (e.g. `AnyMoveToSelect` move-menu rejection loop).
    softlock: Side,
    /// Both consoles froze (exhausted turn instruction budget, e.g. Divide-by-0 or Psywave loop).
    frozen: struct {
        gb1_pc: u16,
        gb1_bank: u8,
        gb2_pc: u16,
        gb2_bank: u8,
    },
};

const ConsoleYield = enum {
    running,
    turn_start,
    needs_switch,
    waiting_enemy_switch,
    battle_end,
    softlock,
    unknown_menu,
};

/// Dual-Game Boy `pret/pokered` link-battle runner.
pub const LinkBattle = struct {
    syms: *const Symbols,
    opts: Options,
    link: Link,
    yield1: ConsoleYield = .running,
    yield2: ConsoleYield = .running,
    cs1: hooks.ChoiceState = .{},
    cs2: hooks.ChoiceState = .{},
    text1: TextLog = .{},
    text2: TextLog = .{},
    first1: ?Side = null,
    first2: ?Side = null,
    first1_rng: u8 = 0,
    first2_rng: u8 = 0,
    p1_faint_switch_supplied: bool = false,
    p2_faint_switch_supplied: bool = false,
    total_instructions: u64 = 0,
    turns_run: u32 = 0,
    snap1: ConsoleSnapshot = undefined,
    snap2: ConsoleSnapshot = undefined,

    /// Initializes the link battle in-place without copying ~115 KiB onto the stack.
    pub fn init(
        self: *LinkBattle,
        rom: []const u8,
        syms: *const Symbols,
        opts: Options,
    ) void {
        self.syms = syms;
        self.opts = opts;
        self.link.init(rom);
        hooks.installTraps(&self.link.gb1.bus, syms, opts.skip_gfx);
        hooks.installTraps(&self.link.gb2.bus, syms, opts.skip_gfx);
    }

    /// Initializes the link battle in-place with a shared `0xD3`-patched `TrapTable` for zero-cost
    /// trap dispatch (safe to share read-only across worker threads).
    pub fn initWithTraps(
        self: *LinkBattle,
        table: *const gb.TrapTable,
        syms: *const Symbols,
        opts: Options,
    ) void {
        self.syms = syms;
        self.opts = opts;
        self.link.initWithTraps(table);
    }

    /// Resets both Game Boys in-place for a new battle while preserving ROM and installed traps.
    pub fn reset(self: *LinkBattle, setup: *const Setup) void {
        self.link.reset();
        if (self.opts.track_uninit) {
            self.link.gb1.bus.track_uninit = true;
            self.link.gb2.bus.track_uninit = true;
        }
        self.yield1 = .running;
        self.yield2 = .running;
        self.cs1 = .{};
        self.cs2 = .{};
        self.text1.clear();
        self.text2.clear();
        self.first1 = null;
        self.first2 = null;
        self.first1_rng = 0;
        self.first2_rng = 0;
        self.p1_faint_switch_supplied = false;
        self.p2_faint_switch_supplied = false;
        self.total_instructions = 0;
        self.turns_run = 0;
        state.injectConsole(&self.link.gb1, self.syms, setup, true);
        state.injectConsole(&self.link.gb2, self.syms, setup, false);
    }

    /// Runs both consoles from `InitOpponent` through `StartBattle` until turn 1 begins.
    pub fn start(self: *LinkBattle) Outcome {
        self.text1.clear();
        self.text2.clear();
        self.first1 = null;
        self.first2 = null;
        self.yield1 = .running;
        self.yield2 = .running;
        return self.runUntilYield(@max(self.opts.turn_budget, TURN_BUDGET));
    }

    /// Feeds one turn's actions (or faint-switch actions) to both consoles and runs until the next
    /// yield point (`turn_start`, `faint_switch`, `battle_end`, `desync`, `softlock`, or `frozen`).
    pub fn step(self: *LinkBattle, a1: Action, a2: Action) Outcome {
        return self.stepWithProbe(a1, a2, false, false);
    }

    pub fn stepWithProbe(
        self: *LinkBattle,
        a1: Action,
        a2: Action,
        probe1: bool,
        probe2: bool,
    ) Outcome {
        self.text1.clear();
        self.text2.clear();
        self.first1 = null;
        self.first2 = null;
        self.cs1.resetForTurn(a1, probe1);
        self.cs2.resetForTurn(a2, probe2);

        self.p1_faint_switch_supplied = (self.yield1 == .needs_switch);
        self.p2_faint_switch_supplied = (self.yield2 == .needs_switch);

        // Step both consoles past their current yield-point trap before resuming.
        self.link.gb1.stepNoTrap();
        self.link.gb2.stepNoTrap();
        self.yield1 = .running;
        self.yield2 = .running;
        self.turns_run += 1;
        return self.runUntilYield(self.opts.turn_budget);
    }

    /// Captures both consoles' WRAM snapshots in-place into `snap1`/`snap2` (zero copies).
    pub fn captureSnapshot(self: *LinkBattle) void {
        state.extractConsoleInto(&self.link.gb1.bus, self.syms, &self.snap1);
        state.extractConsoleInto(&self.link.gb2.bus, self.syms, &self.snap2);
    }

    pub fn snapshot(self: *const LinkBattle) struct { gb1: ConsoleSnapshot, gb2: ConsoleSnapshot } {
        return .{
            .gb1 = state.extractConsole(&self.link.gb1.bus, self.syms),
            .gb2 = state.extractConsole(&self.link.gb2.bus, self.syms),
        };
    }

    fn runUntilYield(self: *LinkBattle, budget: u64) Outcome {
        var steps: u64 = 0;
        while (self.yield1 == .running or self.yield2 == .running) {
            if (steps >= budget) {
                return self.classifyTimeout();
            }

            const run = self.link.runUntilTrap(
                self.yield1 != .running,
                self.yield2 != .running,
                budget - steps,
            );
            const ev = switch (run) {
                .trap => |t| blk: {
                    const spent = t.steps + 1;
                    steps += spent;
                    self.total_instructions += spent;
                    break :blk t;
                },
                .budget_exceeded => |s| {
                    steps += s;
                    self.total_instructions += s;
                    return self.classifyTimeout();
                },
            };

            const is_p1 = ev.console == .gb1;
            const m = self.link.machine(ev.console);
            const cs = if (is_p1) &self.cs1 else &self.cs2;
            const log = if (is_p1) &self.text1 else &self.text2;
            const yield = if (is_p1) &self.yield1 else &self.yield2;

            const trap: TrapId = @fromBackingInt(@intCast(ev.trap));
            switch (trap) {
                .delay_frame => hooks.handleDelayFrame(m, self.syms),
                .delay_frames => hooks.handleDelayFrames(m, self.syms),
                .print_letter_delay => hooks.handlePrintLetterDelay(m, self.syms),
                .play_sound => hooks.handlePlaySound(m, self.syms),
                .play_cry => hooks.handlePlayCry(m),
                .wait_for_sound_to_finish => hooks.handleWaitForSoundToFinish(m),
                .print_text => {
                    hooks.recordPrintText(m, self.syms, log);
                    const hl = m.cpu.hl();
                    const bank: u8 = if (hl < 0x4000) 0 else m.bus.rom_bank;
                    if (self.opts.skip_gfx and hooks.isPureText(&m.bus, bank, hl, 0)) {
                        m.ret();
                    } else {
                        m.stepNoTrap();
                    }
                },
                .player_moves_first => {
                    const rng_idx = m.bus.readByteDirect(
                        self.syms.wLinkBattleRandomNumberListIndex,
                    );
                    if (is_p1) {
                        self.first1 = .p1;
                        self.first1_rng = rng_idx;
                    } else {
                        self.first2 = .p2;
                        self.first2_rng = rng_idx;
                    }
                    m.stepNoTrap();
                },
                .enemy_moves_first => {
                    const rng_idx = m.bus.readByteDirect(
                        self.syms.wLinkBattleRandomNumberListIndex,
                    );
                    if (is_p1) {
                        self.first1 = .p2;
                        self.first1_rng = rng_idx;
                    } else {
                        self.first2 = .p1;
                        self.first2_rng = rng_idx;
                    }
                    m.stepNoTrap();
                },
                .handle_menu_input, .handle_menu_input_ => {
                    hooks.handleMenuInput(m, self.syms, cs, trap == .handle_menu_input_);
                    if (cs.softlock_detected) {
                        yield.* = .softlock;
                    } else if (cs.unknown_menu_ret != null) {
                        yield.* = .unknown_menu;
                    }
                },
                .main_in_battle_loop => {
                    const p_hp = m.bus.readU16BE(self.syms.wBattleMon + 1);
                    const e_hp = m.bus.readU16BE(self.syms.wEnemyMon + 1);
                    if (p_hp > 0 and e_hp > 0) {
                        yield.* = .turn_start;
                    } else {
                        m.stepNoTrap();
                    }
                },
                .choose_next_mon => {
                    yield.* = .needs_switch;
                },
                .replace_fainted_enemy_mon => {
                    const peer_supplied = if (is_p1)
                        self.p2_faint_switch_supplied
                    else
                        self.p1_faint_switch_supplied;
                    if (peer_supplied) {
                        m.stepNoTrap();
                    } else {
                        yield.* = .waiting_enemy_switch;
                    }
                },
                .end_of_battle => {
                    yield.* = .battle_end;
                },
                .skip_battle_transition,
                .skip_uncompress_sprite,
                .skip_load_front_sprite,
                .skip_play_move_anim,
                .skip_update_hp_bar,
                .skip_slide_silhouettes,
                .skip_move_animation,
                .skip_animate_sending_out_mon,
                .skip_animate_retreating_mon,
                .skip_slide_trainer_pic,
                .skip_copy_video_data,
                .skip_copy_video_data_double,
                .skip_clear_screen_area,
                .skip_clear_screen,
                .skip_text_box_border,
                .skip_slide_down_fainted_mon_pic,
                .skip_load_trainer_pic,
                .skip_display_versus_text_box,
                .skip_save_screen_tiles_1,
                .skip_save_screen_tiles_2,
                => m.ret(),
                .copy_data => hooks.handleCopyData(m),
                .fill_memory => hooks.handleFillMemory(m),
                .add_n_times => hooks.handleAddNTimes(m),
                .is_in_rest_of_array => hooks.handleIsInRestOfArray(m),
                .multiply => hooks.handleMultiply(m, self.syms),
                .divide => hooks.handleDivide(m, self.syms),
                .get_name => hooks.handleGetName(m, self.syms),
                .skip_disable_lcd => hooks.handleDisableLCD(m),
                .skip_clear_sprites => hooks.handleClearSprites(m, self.syms),
                .skip_load_mon_back_pic => hooks.handleLoadMonBackPic(m, self.syms),
                .skip_draw_player_hud => hooks.handleDrawPlayerHud(m, self.syms),
                .skip_draw_enemy_hud,
                .skip_draw_party_menu,
                .skip_redraw_party_menu,
                .skip_load_screen_tiles_1,
                .skip_load_screen_tiles_2,
                => hooks.handleSetAutoBgTransfer(m, self.syms, 1),
                .skip_load_screen_tiles_2_no_bg => hooks.handleSetAutoBgTransfer(m, self.syms, 0),
                .skip_format_moves_string => hooks.handleFormatMovesString(m, self.syms),
                .skip_print_menu_item => hooks.handlePrintMenuItem(m, self.syms),
                .skip_display_used_move_text => hooks.handleDisplayUsedMoveText(m, self.syms, log),
                .skip_place_string => hooks.handlePlaceString(m, self.syms),
            }
        }

        return self.classifyYieldPair();
    }

    fn classifyTimeout(self: *const LinkBattle) Outcome {
        if (self.yield1 == .softlock) return .{ .softlock = .p1 };
        if (self.yield2 == .softlock) return .{ .softlock = .p2 };

        if (self.first1 != null and self.first2 != null) {
            if (self.first1.? != self.first2.?) {
                return .{ .desync = .{
                    .kind = .turn_order,
                    .detail = Diff.format(
                        "DESYNC turn_order: gb1={s} gb2={s}",
                        .{ @tagName(self.first1.?), @tagName(self.first2.?) },
                    ),
                } };
            }
            if (self.first1_rng != self.first2_rng) {
                return .{ .desync = .{
                    .kind = .turn_order,
                    .detail = Diff.format(
                        "DESYNC turn_order rng_index: gb1={d} gb2={d}",
                        .{ self.first1_rng, self.first2_rng },
                    ),
                } };
            }
        }
        const check_faints = self.yield1 == .turn_start and self.yield2 == .turn_start;
        if (events.compare(
            &self.syms.text,
            &self.text1,
            &self.text2,
            check_faints,
        )) |diff| {
            return .{ .desync = .{ .kind = .text_mismatch, .detail = diff } };
        }
        if (self.yield1 != .running or self.yield2 != .running) {
            return .{ .desync = .{
                .kind = .serial_deadlock,
                .detail = Diff.format(
                    "DESYNC serial deadlock: gb1={s} ({x:0>2}:{x:0>4}) gb2={s} ({x:0>2}:{x:0>4})",
                    .{
                        @tagName(self.yield1), self.link.gb1.bus.rom_bank, self.link.gb1.cpu.pc,
                        @tagName(self.yield2), self.link.gb2.bus.rom_bank, self.link.gb2.cpu.pc,
                    },
                ),
            } };
        }
        return .{ .frozen = .{
            .gb1_pc = self.link.gb1.cpu.pc,
            .gb1_bank = self.link.gb1.bus.rom_bank,
            .gb2_pc = self.link.gb2.cpu.pc,
            .gb2_bank = self.link.gb2.bus.rom_bank,
        } };
    }

    fn classifyYieldPair(self: *LinkBattle) Outcome {
        if (self.yield1 == .unknown_menu) {
            return .{ .desync = .{
                .kind = .unknown_menu,
                .detail = Diff.format(
                    "UNKNOWN MENU gb1: bank={x:0>2} ret={x:0>4}",
                    .{ self.link.gb1.bus.rom_bank, self.cs1.unknown_menu_ret.? },
                ),
            } };
        }
        if (self.yield2 == .unknown_menu) {
            return .{ .desync = .{
                .kind = .unknown_menu,
                .detail = Diff.format(
                    "UNKNOWN MENU gb2: bank={x:0>2} ret={x:0>4}",
                    .{ self.link.gb2.bus.rom_bank, self.cs2.unknown_menu_ret.? },
                ),
            } };
        }
        if (self.yield1 == .softlock) return .{ .softlock = .p1 };
        if (self.yield2 == .softlock) return .{ .softlock = .p2 };

        if (self.first1 != null and self.first2 != null) {
            if (self.first1.? != self.first2.?) {
                return .{ .desync = .{
                    .kind = .turn_order,
                    .detail = Diff.format(
                        "DESYNC turn_order: gb1={s} gb2={s}",
                        .{ @tagName(self.first1.?), @tagName(self.first2.?) },
                    ),
                } };
            }
            if (self.first1_rng != self.first2_rng) {
                return .{ .desync = .{
                    .kind = .turn_order,
                    .detail = Diff.format(
                        "DESYNC turn_order rng_index: gb1={d} gb2={d}",
                        .{ self.first1_rng, self.first2_rng },
                    ),
                } };
            }
        }
        const check_faints = self.yield1 == .turn_start and self.yield2 == .turn_start;
        if (events.compare(
            &self.syms.text,
            &self.text1,
            &self.text2,
            check_faints,
        )) |diff| {
            return .{ .desync = .{ .kind = .text_mismatch, .detail = diff } };
        }

        if (self.yield1 == .turn_start and self.yield2 == .turn_start) {
            self.captureSnapshot();
            if (state.checkMirror(&self.snap1, &self.snap2)) |diff| {
                return .{ .desync = .{ .kind = .mirror_mismatch, .detail = diff } };
            }
            return .turn_start;
        }

        if (self.yield1 == .needs_switch and self.yield2 == .waiting_enemy_switch) {
            self.captureSnapshot();
            if (state.checkMirror(&self.snap1, &self.snap2)) |diff| {
                return .{ .desync = .{ .kind = .mirror_mismatch, .detail = diff } };
            }
            return .{ .faint_switch = .{ .p1 = true, .p2 = false } };
        }
        if (self.yield1 == .waiting_enemy_switch and self.yield2 == .needs_switch) {
            self.captureSnapshot();
            if (state.checkMirror(&self.snap1, &self.snap2)) |diff| {
                return .{ .desync = .{ .kind = .mirror_mismatch, .detail = diff } };
            }
            return .{ .faint_switch = .{ .p1 = false, .p2 = true } };
        }
        if (self.yield1 == .needs_switch and self.yield2 == .needs_switch) {
            self.captureSnapshot();
            if (state.checkMirror(&self.snap1, &self.snap2)) |diff| {
                return .{ .desync = .{ .kind = .mirror_mismatch, .detail = diff } };
            }
            return .{ .faint_switch = .{ .p1 = true, .p2 = true } };
        }

        if (self.yield1 == .battle_end and self.yield2 == .battle_end) {
            self.captureSnapshot();
            if (state.checkMirrorEnd(&self.snap1, &self.snap2)) |diff| {
                return .{ .desync = .{ .kind = .mirror_mismatch, .detail = diff } };
            }
            const r1 = self.link.gb1.bus.readByteDirect(self.syms.wBattleResult);
            const r2 = self.link.gb2.bus.readByteDirect(self.syms.wBattleResult);
            if (r1 == 0 and r2 == 1) return .{ .battle_end = .p1 };
            if (r1 == 1 and r2 == 0) return .{ .battle_end = .p2 };
            if ((r1 == 1 and r2 == 1) or (r1 == 2 and r2 == 2)) {
                return .{ .battle_end = .tie };
            }
            return .{ .desync = .{
                .kind = .result_mismatch,
                .detail = Diff.format(
                    "DESYNC wBattleResult: gb1={d} gb2={d}",
                    .{ r1, r2 },
                ),
            } };
        }

        return .{ .desync = .{
            .kind = .yield_mismatch,
            .detail = Diff.format(
                "DESYNC yield state: gb1={s} gb2={s}",
                .{ @tagName(self.yield1), @tagName(self.yield2) },
            ),
        } };
    }
};
