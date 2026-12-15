const gb = @import("../gb/gb.zig");
const std = @import("std");

const Location = gb.sym.Location;

pub const MAX_TEXT_EVENTS = 128;
pub const MAX_EVENTS = 64;

/// Fixed-buffer human-readable mismatch description (zero heap allocations).
pub const Diff = struct {
    buf: [512]u8 = undefined,
    len: usize = 0,

    pub fn format(comptime fmt: []const u8, args: anytype) Diff {
        var d: Diff = .{};
        const slice = std.fmt.bufPrint(&d.buf, fmt, args) catch d.buf[0..];
        d.len = slice.len;
        return d;
    }

    pub fn str(self: *const Diff) []const u8 {
        return self.buf[0..self.len];
    }
};

pub const TextEvent = struct {
    bank: u8,
    addr: u16,
    far_bank: u8 = 0,
    far_addr: u16 = 0,
    whose_turn: u8 = 0,
    move_num: u8 = 0,
    player_hp: u16 = 0,
    enemy_hp: u16 = 0,
    rng_index: u8 = 0,
    target_disabled: u8 = 0,
};

pub const TextLog = struct {
    events: [MAX_TEXT_EVENTS]TextEvent = undefined,
    len: usize = 0,
    overflow: bool = false,

    pub fn clear(self: *TextLog) void {
        self.len = 0;
        self.overflow = false;
    }

    pub fn append(self: *TextLog, ev: TextEvent) void {
        if (self.len < MAX_TEXT_EVENTS) {
            self.events[self.len] = ev;
            self.len += 1;
        } else {
            self.overflow = true;
        }
    }

    pub fn slice(self: *const TextLog) []const TextEvent {
        return self.events[0..self.len];
    }
};

pub const Event = enum(u8) {
    crit,
    ohko,
    transform,
    clear_all_boost,
    disable_start,
    cant_recharge,
    cant_paralysis,
    cant_sleep,
    cant_freeze,
    cant_flinch,
    woke_up,
    defrost,
    hurt_poison,
    hurt_burn,
    hurt_leech_seed,
    is_confused,
    confused_no_more,
};

pub const EffEvent = enum(u8) {
    super_effective,
    resisted,
};

pub const EventCheckpoint = struct {
    self_hp: u16 = 0,
    foe_hp: u16 = 0,
    rng_index: u8 = 0,
    extra: u8 = 0,
};

pub const MoveCheckpoint = struct {
    move_num: u8,
    self_hp: u16,
    foe_hp: u16,
    rng_index: u8,
};

pub const EventList = struct {
    items: [MAX_EVENTS]Event = undefined,
    checkpoints: [MAX_EVENTS]EventCheckpoint = undefined,
    len: usize = 0,
    effs: [MAX_EVENTS]EffEvent = undefined,
    eff_len: usize = 0,
    moves: [MAX_EVENTS]MoveCheckpoint = undefined,
    move_len: usize = 0,
    faints: u8 = 0,
    counter_uses: u8 = 0,
    used_moves: u8 = 0,
    missed: u8 = 0,
    immune: u8 = 0,
    failed: u8 = 0,
    hurt_itself: u8 = 0,
    cant_bound: u8 = 0,
    cant_disabled: u8 = 0,
    disable_end: u8 = 0,
    unleashed_energy: u8 = 0,
    charge_move: u8 = 0,
    thrashing: u8 = 0,

    pub fn push(self: *EventList, ev: Event) void {
        self.pushAt(ev, .{});
    }

    pub fn pushAt(self: *EventList, ev: Event, cp: EventCheckpoint) void {
        if (self.len < MAX_EVENTS) {
            self.items[self.len] = ev;
            self.checkpoints[self.len] = cp;
            self.len += 1;
        }
    }

    pub fn pushEff(self: *EventList, ev: EffEvent) void {
        if (self.eff_len < MAX_EVENTS) {
            self.effs[self.eff_len] = ev;
            self.eff_len += 1;
        }
    }

    pub fn pushMove(self: *EventList, cp: MoveCheckpoint) void {
        if (self.move_len < MAX_EVENTS) {
            self.moves[self.move_len] = cp;
            self.move_len += 1;
        }
    }

    pub fn slice(self: *const EventList) []const Event {
        return self.items[0..self.len];
    }

    pub fn effSlice(self: *const EventList) []const EffEvent {
        return self.effs[0..self.eff_len];
    }

    pub fn moveSlice(self: *const EventList) []const MoveCheckpoint {
        return self.moves[0..self.move_len];
    }
};

pub const TextSymbols = struct {
    crit: Location,
    super_effective: Location,
    not_very_effective: Location,
    ohko: Location,
    transformed: Location,
    status_changes_eliminated: Location,
    move_was_disabled: Location,
    must_recharge: Location,
    fully_paralyzed: Location,
    fast_asleep: Location,
    is_frozen: Location,
    flinched: Location,
    woke_up: Location,
    fire_defrosted: Location,
    hurt_by_poison: Location,
    hurt_by_burn: Location,
    hurt_by_leech_seed: Location,
    player_fainted: Location,
    enemy_fainted: Location,
    used_move: Location,
    attack_missed: Location,
    doesnt_affect: Location,
    but_it_failed: Location,
    is_confused: Location,
    hurt_itself: Location,
    confused_no_more: Location,
    cant_move: Location,
    move_is_disabled: Location,
    disabled_no_more: Location,
    unleashed_energy: Location,
    charge_move: Location,
    thrashing: Location,

    pub fn resolve(table: *const gb.Sym) !TextSymbols {
        return .{
            .crit = try table.require("_CriticalHitText"),
            .super_effective = try table.require("_SuperEffectiveText"),
            .not_very_effective = try table.require("_NotVeryEffectiveText"),
            .ohko = try table.require("_OHKOText"),
            .transformed = try table.require("_TransformedText"),
            .status_changes_eliminated = try table.require("_StatusChangesEliminatedText"),
            .move_was_disabled = try table.require("_MoveWasDisabledText"),
            .must_recharge = try table.require("_MustRechargeText"),
            .fully_paralyzed = try table.require("_FullyParalyzedText"),
            .fast_asleep = try table.require("_FastAsleepText"),
            .is_frozen = try table.require("_IsFrozenText"),
            .flinched = try table.require("_FlinchedText"),
            .woke_up = try table.require("_WokeUpText"),
            .fire_defrosted = try table.require("_FireDefrostedText"),
            .hurt_by_poison = try table.require("_HurtByPoisonText"),
            .hurt_by_burn = try table.require("_HurtByBurnText"),
            .hurt_by_leech_seed = try table.require("_HurtByLeechSeedText"),
            .player_fainted = try table.require("_PlayerMonFaintedText"),
            .enemy_fainted = try table.require("_EnemyMonFaintedText"),
            .used_move = try table.require("_ActorNameText"),
            .attack_missed = try table.require("_AttackMissedText"),
            .doesnt_affect = try table.require("_DoesntAffectMonText"),
            .but_it_failed = try table.require("_ButItFailedText"),
            .is_confused = try table.require("_IsConfusedText"),
            .hurt_itself = try table.require("_HurtItselfText"),
            .confused_no_more = try table.require("_ConfusedNoMoreText"),
            .cant_move = try table.require("_CantMoveText"),
            .move_is_disabled = try table.require("_MoveIsDisabledText"),
            .disabled_no_more = try table.require("_DisabledNoMoreText"),
            .unleashed_energy = try table.require("_UnleashedEnergyText"),
            .charge_move = try table.require("_ChargeMoveEffectText"),
            .thrashing = try table.require("_ThrashingAboutText"),
        };
    }

    fn matches(loc: Location, bank: u8, addr: u16) bool {
        return loc.bank == bank and loc.addr == addr;
    }

    pub fn extract(self: *const TextSymbols, log: *const TextLog) EventList {
        var out: EventList = .{};
        for (log.slice()) |ev| {
            const bank = if (ev.far_addr != 0) ev.far_bank else ev.bank;
            const addr = if (ev.far_addr != 0) ev.far_addr else ev.addr;
            const cp: EventCheckpoint = .{
                .self_hp = ev.player_hp,
                .foe_hp = ev.enemy_hp,
                .rng_index = ev.rng_index,
            };
            if (matches(self.crit, bank, addr)) {
                out.pushAt(.crit, cp);
            } else if (matches(self.super_effective, bank, addr)) {
                out.pushEff(.super_effective);
            } else if (matches(self.not_very_effective, bank, addr)) {
                out.pushEff(.resisted);
            } else if (matches(self.ohko, bank, addr)) {
                out.pushAt(.ohko, cp);
            } else if (matches(self.transformed, bank, addr)) {
                out.pushAt(.transform, cp);
            } else if (matches(self.status_changes_eliminated, bank, addr)) {
                out.pushAt(.clear_all_boost, cp);
            } else if (matches(self.move_was_disabled, bank, addr)) {
                out.pushAt(.disable_start, .{
                    .self_hp = ev.player_hp,
                    .foe_hp = ev.enemy_hp,
                    .rng_index = ev.rng_index,
                    .extra = ev.target_disabled,
                });
            } else if (matches(self.must_recharge, bank, addr)) {
                out.pushAt(.cant_recharge, cp);
            } else if (matches(self.fully_paralyzed, bank, addr)) {
                out.pushAt(.cant_paralysis, cp);
            } else if (matches(self.fast_asleep, bank, addr)) {
                out.pushAt(.cant_sleep, cp);
            } else if (matches(self.is_frozen, bank, addr)) {
                out.pushAt(.cant_freeze, cp);
            } else if (matches(self.flinched, bank, addr)) {
                out.pushAt(.cant_flinch, cp);
            } else if (matches(self.woke_up, bank, addr)) {
                out.pushAt(.woke_up, cp);
            } else if (matches(self.fire_defrosted, bank, addr)) {
                out.pushAt(.defrost, cp);
            } else if (matches(self.hurt_by_poison, bank, addr)) {
                out.pushAt(.hurt_poison, cp);
            } else if (matches(self.hurt_by_burn, bank, addr)) {
                out.pushAt(.hurt_burn, cp);
            } else if (matches(self.hurt_by_leech_seed, bank, addr)) {
                out.pushAt(.hurt_leech_seed, cp);
            } else if (matches(self.player_fainted, bank, addr) or
                matches(self.enemy_fainted, bank, addr))
            {
                out.faints += 1;
            } else if (matches(self.used_move, bank, addr)) {
                out.used_moves += 1;
                out.pushMove(.{
                    .move_num = ev.move_num,
                    .self_hp = ev.player_hp,
                    .foe_hp = ev.enemy_hp,
                    .rng_index = ev.rng_index,
                });
            } else if (matches(self.attack_missed, bank, addr)) {
                out.missed += 1;
            } else if (matches(self.doesnt_affect, bank, addr)) {
                out.immune += 1;
            } else if (matches(self.but_it_failed, bank, addr)) {
                out.failed += 1;
            } else if (matches(self.is_confused, bank, addr)) {
                out.pushAt(.is_confused, cp);
            } else if (matches(self.confused_no_more, bank, addr)) {
                out.pushAt(.confused_no_more, cp);
            } else if (matches(self.hurt_itself, bank, addr)) {
                out.hurt_itself += 1;
            } else if (matches(self.cant_move, bank, addr)) {
                out.cant_bound += 1;
            } else if (matches(self.move_is_disabled, bank, addr)) {
                out.cant_disabled += 1;
            } else if (matches(self.disabled_no_more, bank, addr)) {
                out.disable_end += 1;
            } else if (matches(self.unleashed_energy, bank, addr)) {
                out.unleashed_energy += 1;
            } else if (matches(self.charge_move, bank, addr)) {
                out.charge_move += 1;
            } else if (matches(self.thrashing, bank, addr)) {
                out.thrashing += 1;
            }
        }
        return out;
    }
};

/// Compares GB1's and GB2's battle `PrintText` events and mid-turn checkpoints to detect
/// divergences even when end-of-turn WRAM happens to reconverge.
pub fn compare(
    text_syms: *const TextSymbols,
    gb1_log: *const TextLog,
    gb2_log: *const TextLog,
    check_faints: bool,
) ?Diff {
    const e1 = text_syms.extract(gb1_log);
    const e2 = text_syms.extract(gb2_log);
    if (!std.mem.eql(Event, e1.slice(), e2.slice())) {
        return Diff.format(
            "DESYNC text events: gb1={any} gb2={any}",
            .{ e1.slice(), e2.slice() },
        );
    }
    for (0..e1.len) |i| {
        const c1 = e1.checkpoints[i];
        const c2 = e2.checkpoints[i];
        if (c1.self_hp != c2.foe_hp or c1.foe_hp != c2.self_hp or
            c1.rng_index != c2.rng_index or c1.extra != c2.extra)
        {
            return Diff.format(
                "DESYNC mid-turn event[{d}] ({s}): gb1=(p1_hp={d},p2_hp={d},rng={d},x=0x{x}) " ++
                    "gb2=(p1_hp={d},p2_hp={d},rng={d},x=0x{x})",
                .{
                    i,            @tagName(e1.items[i]),
                    c1.self_hp,   c1.foe_hp,
                    c1.rng_index, c1.extra,
                    c2.foe_hp,    c2.self_hp,
                    c2.rng_index, c2.extra,
                },
            );
        }
    }
    if (!std.mem.eql(EffEvent, e1.effSlice(), e2.effSlice())) {
        return Diff.format(
            "DESYNC text effs: gb1={any} gb2={any}",
            .{ e1.effSlice(), e2.effSlice() },
        );
    }
    if (e1.move_len != e2.move_len) {
        return Diff.format(
            "DESYNC used moves len: gb1={d} gb2={d}",
            .{ e1.move_len, e2.move_len },
        );
    }
    for (e1.moveSlice(), e2.moveSlice(), 0..) |m1, m2, i| {
        if (m1.move_num != m2.move_num) {
            return Diff.format(
                "DESYNC used move[{d}]: gb1={d} gb2={d}",
                .{ i, m1.move_num, m2.move_num },
            );
        }
        if (m1.self_hp != m2.foe_hp or m1.foe_hp != m2.self_hp or m1.rng_index != m2.rng_index) {
            return Diff.format(
                "DESYNC mid-turn move[{d}]: gb1=(p1_hp={d},p2_hp={d},rng={d}) " ++
                    "gb2=(p1_hp={d},p2_hp={d},rng={d})",
                .{ i, m1.self_hp, m1.foe_hp, m1.rng_index, m2.foe_hp, m2.self_hp, m2.rng_index },
            );
        }
    }
    // On double-KO faint_switch / battle_end (e.g. Explosion), one console yields at
    // ChooseNextMon / HandlePlayerBlackOut after 1 faint message while the peer prints both.
    const faint_diff = check_faints and e1.faints != e2.faints;
    if (faint_diff or e1.used_moves != e2.used_moves or
        e1.missed != e2.missed or e1.immune != e2.immune or e1.failed != e2.failed or
        e1.hurt_itself != e2.hurt_itself or e1.cant_bound != e2.cant_bound or
        e1.cant_disabled != e2.cant_disabled or e1.disable_end != e2.disable_end or
        e1.unleashed_energy != e2.unleashed_energy or e1.charge_move != e2.charge_move or
        e1.thrashing != e2.thrashing)
    {
        return Diff.format(
            "DESYNC text counts: " ++
                "gb1=(f={d},u={d},m={d},i={d},x={d},hi={d},cb={d},cd={d},de={d},ue={d},cm={d}," ++
                "th={d}) " ++
                "gb2=(f={d},u={d},m={d},i={d},x={d},hi={d},cb={d},cd={d},de={d},ue={d},cm={d}," ++
                "th={d})",
            .{
                e1.faints,      e1.used_moves,       e1.missed,      e1.immune,
                e1.failed,      e1.hurt_itself,      e1.cant_bound,  e1.cant_disabled,
                e1.disable_end, e1.unleashed_energy, e1.charge_move, e1.thrashing,
                e2.faints,      e2.used_moves,       e2.missed,      e2.immune,
                e2.failed,      e2.hurt_itself,      e2.cant_bound,  e2.cant_disabled,
                e2.disable_end, e2.unleashed_energy, e2.charge_move, e2.thrashing,
            },
        );
    }
    return null;
}

pub fn printTrace(
    w: *std.Io.Writer,
    label: []const u8,
    sym: *const gb.Sym,
    log: *const TextLog,
) !void {
    try w.print("  {s} PrintText ({d} events):\n", .{ label, log.len });
    for (log.slice()) |ev| {
        const local_name = if (sym.nearest(ev.bank, ev.addr)) |e| e.name else "?";
        if (ev.far_addr != 0) {
            const far_name = if (sym.nearest(ev.far_bank, ev.far_addr)) |e| e.name else "?";
            try w.print(
                "    [turn={d}] {x:0>2}:{x:0>4} ({s}) -> {x:0>2}:{x:0>4} ({s})\n",
                .{
                    ev.whose_turn, ev.bank,     ev.addr,  local_name,
                    ev.far_bank,   ev.far_addr, far_name,
                },
            );
        } else {
            try w.print(
                "    [turn={d}] {x:0>2}:{x:0>4} ({s})\n",
                .{ ev.whose_turn, ev.bank, ev.addr, local_name },
            );
        }
    }
}
