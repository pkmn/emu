const events = @import("events.zig");
const gb = @import("../gb/gb.zig");
const std = @import("std");
const symbols = @import("symbols.zig");

const assert = std.debug.assert;
const Diff = events.Diff;
const Symbols = symbols.Symbols;

pub const PARTY_MON_COUNT_MAX = 6;

pub const Stats = struct {
    hp: u16 = 0,
    atk: u16 = 0,
    def: u16 = 0,
    spe: u16 = 0,
    spc: u16 = 0,
};

pub const MoveSlot = struct {
    /// Raw `pokered` move ID (0 = empty, 1..165 = Pound..Struggle, 0xFF = CANNOT_MOVE).
    id: u8 = 0,
    /// Raw 8-bit `pokered` PP byte (bits 0..5 = current PP, bits 6..7 = PP Ups).
    pp: u8 = 0,
};

pub const Boosts = struct {
    atk: i8 = 0,
    def: i8 = 0,
    spe: i8 = 0,
    spc: i8 = 0,
    accuracy: i8 = 0,
    evasion: i8 = 0,
};

/// Active volatile flags and counters extracted from `wPlayerBattleStatus1..3` /
/// `wEnemyBattleStatus1..3` and companion WRAM counters.
pub const Volatiles = struct {
    bide: bool = false,
    thrashing: bool = false,
    multi_hit: bool = false,
    flinch: bool = false,
    charging: bool = false,
    binding: bool = false,
    invulnerable: bool = false,
    confusion: bool = false,
    mist: bool = false,
    focus_energy: bool = false,
    substitute: bool = false,
    recharging: bool = false,
    rage: bool = false,
    leech_seed: bool = false,
    toxic: bool = false,
    light_screen: bool = false,
    reflect: bool = false,
    transform: bool = false,
    confusion_turns: u8 = 0,
    attacks: u8 = 0,
    bide_damage: u16 = 0,
    /// Raw `wPlayerSubstituteHP` / `wEnemySubstituteHP` byte (`max_hp / 4`).
    substitute_hp: u8 = 0,
    disable_move: u8 = 0,
    disable_duration: u8 = 0,
    toxic_counter: u8 = 0,
};

/// Single stored party Pokémon (`wPartyMon1..6` / `wEnemyMon1..6`).
pub const PartyMon = struct {
    /// National Pokédex number (1..151; 0 = empty slot).
    species: u8 = 0,
    hp: u16 = 0,
    /// Raw `pokered` status byte (`wPartyMon1Status`, bits 0..6).
    status: u8 = 0,
    /// Raw `pokered` type constants (`symbols.Type`).
    type1: u8 = 0,
    type2: u8 = 0,
    moves: [4]MoveSlot = @splat(.{}),
    level: u8 = 0,
    stats: Stats = .{},
};

pub const Party = struct {
    pokemon: [PARTY_MON_COUNT_MAX]PartyMon = @splat(.{}),
    count: u8 = 0,
};

/// Initial battle state injected into both Game Boys before `InitOpponent`.
pub const Setup = struct {
    p1: Party = .{},
    p2: Party = .{},
    /// Raw 9-byte `wLinkBattleRandomNumberList` contents.
    rng_list: [9]u8 = @splat(0),
    /// Initial `wLinkBattleRandomNumberListIndex` (0..8).
    rng_index: u8 = 0,
};

/// Active battle struct (`wBattleMon` / `wEnemyMon`) + stat mods & volatiles.
pub const ActiveMon = struct {
    /// National Pokédex number (1..151; 0 = none).
    species: u8 = 0,
    hp: u16 = 0,
    status: u8 = 0,
    level: u8 = 0,
    type1: u8 = 0,
    type2: u8 = 0,
    moves: [4]MoveSlot = @splat(.{}),
    stats: Stats = .{},
    boosts: Boosts = .{},
    disabled: u8 = 0,
    volatiles: Volatiles = .{},
};

/// Extracted perspective-local view of one side (player or enemy) from a Game Boy's WRAM.
pub const SideSnapshot = struct {
    count: u8 = 0,
    active_index: u8 = 0,
    pokemon: [PARTY_MON_COUNT_MAX]PartyMon = @splat(.{}),
    active: ActiveMon = .{},
    last_selected_move: u8 = 0,
    last_used_move: u8 = 0,
    move_accuracy: u8 = 0,
};

pub const ConsoleSnapshot = struct {
    player: SideSnapshot,
    enemy: SideSnapshot,
    rng_list: [9]u8,
    rng_index: u8,
    damage: u16,
    battle_result: u8,
};

/// Injects initial battle state into a single Game Boy machine before entering `InitOpponent`.
/// `is_host` = true for P1 (`USING_INTERNAL_CLOCK`), false for P2 (`USING_EXTERNAL_CLOCK`).
pub fn injectConsole(
    m: *gb.Machine,
    syms: *const Symbols,
    setup: *const Setup,
    is_host: bool,
) void {
    const my_party = if (is_host) &setup.p1 else &setup.p2;
    const foe_party = if (is_host) &setup.p2 else &setup.p1;

    // Caller resets Bus before injectConsole (zeroing WRAM/HRAM/VRAM/OAM and dirty SRAM).
    m.bus.writeByteDirect(syms.wLinkState, symbols.LINK_STATE_BATTLING);
    m.bus.writeByteDirect(syms.wCurOpponent, symbols.OPP_RIVAL1);
    // Animations ON (BIT_BATTLE_ANIMATION = 0), fast text speed (bits 0..2 = 1)
    m.bus.writeByteDirect(syms.wOptions, 0x01);
    // Empty bag terminated with 0xFF so IsItemInBag (EXP_ALL check on faint) stops cleanly
    m.bus.writeByteDirect(syms.wNumBagItems, 0);
    m.bus.writeByteDirect(syms.wBagItems, 0xFF);
    // Point wMenuCursorLocation into wTileMap so PlaceUnfilledArrowMenuCursor writes safely
    m.bus.writeByteDirect(syms.wMenuCursorLocation, @truncate(syms.wTileMap));
    m.bus.writeByteDirect(syms.wMenuCursorLocation + 1, @truncate(syms.wTileMap >> 8));

    writeName(&m.bus, syms.wPlayerName, if (is_host) "P1" else "P2");
    writeName(&m.bus, syms.wLinkEnemyTrainerName, if (is_host) "P2" else "P1");

    writeParty(
        &m.bus,
        syms,
        my_party,
        syms.wPartyCount,
        syms.wPartySpecies,
        syms.wPartyMon1,
        syms.wPartyMonOT,
        syms.wPartyMonNicks,
    );
    writeParty(
        &m.bus,
        syms,
        foe_party,
        syms.wEnemyPartyCount,
        syms.wEnemyPartySpecies,
        syms.wEnemyMon1,
        syms.wEnemyMonOT,
        syms.wEnemyMonNicks,
    );

    for (0..9) |i| {
        m.bus.writeByteDirect(
            syms.wLinkBattleRandomNumberList + @as(u16, @intCast(i)),
            setup.rng_list[i],
        );
    }
    m.bus.writeByteDirect(syms.wLinkBattleRandomNumberList + 9, 0);
    m.bus.writeByteDirect(syms.wLinkBattleRandomNumberListIndex, setup.rng_index);

    // Serial connection status & initial hardware serial state (post cable-club handshake)
    m.bus.writeByteDirect(
        syms.hSerialConnectionStatus,
        if (is_host) symbols.USING_INTERNAL_CLOCK else symbols.USING_EXTERNAL_CLOCK,
    );
    m.bus.writeByteDirect(syms.hSerialSendData, symbols.SERIAL_NO_DATA_BYTE);
    m.bus.writeByteDirect(syms.hSerialReceiveData, 0);
    m.bus.writeByteDirect(syms.hSerialReceivedNewData, 0);
    m.bus.writeU16BE(syms.wLinkTimeoutFrames, 0);

    // Enable VBlank + Serial interrupts so Serial_ExchangeByte does not enter its IE_SERIAL-only
    // timeout branch; DelayFrame hook handles VBlank cleanly without running VBlank ISR.
    m.bus.ie = gb.cpu.INT_VBLANK | gb.cpu.INT_SERIAL;
    m.bus.io[gb.IO.IF] = 0;
    m.bus.io[gb.IO.SB] = 0;
    if (!is_host) {
        // External-clock Game Boy keeps SC armed for incoming host clock pulses.
        m.bus.io[gb.IO.SC] = 0x80;
        m.bus.serial_transfer = true;
        m.bus.serial_internal_clock = false;
    } else {
        m.bus.io[gb.IO.SC] = 0x00;
        m.bus.serial_transfer = false;
        m.bus.serial_internal_clock = false;
    }

    // Position CPU at InitOpponent with sentinel return address 0x0000
    m.bus.setRomBank(syms.init_opponent.bank);
    m.bus.writeByteDirect(syms.hLoadedROMBank, syms.init_opponent.bank);
    m.cpu = .{
        .pc = syms.init_opponent.addr,
        .sp = 0xDF00,
        .ime = true,
    };
    m.cpu.push16(&m.bus, 0x0000);
}

fn writeName(bus: *gb.Bus, addr: u16, ascii: []const u8) void {
    for (0..symbols.NAME_LENGTH) |i| {
        const ch: u8 = if (i < ascii.len)
            encodeChar(ascii[i])
        else
            symbols.STRING_TERMINATOR;
        bus.writeByteDirect(addr + @as(u16, @intCast(i)), ch);
    }
}

fn encodeChar(c: u8) u8 {
    if (c >= 'A' and c <= 'Z') return 0x80 + (c - 'A');
    if (c >= '0' and c <= '9') return 0xF6 + (c - '0');
    return 0x7F; // space
}

fn writeParty(
    bus: *gb.Bus,
    syms: *const Symbols,
    party: *const Party,
    count_addr: u16,
    species_addr: u16,
    mon1_addr: u16,
    ot_addr: u16,
    nicks_addr: u16,
) void {
    const n: usize = @min(@as(usize, party.count), PARTY_MON_COUNT_MAX);
    var count: u8 = 0;
    for (0..n) |i| {
        const mon = party.pokemon[i];
        if (mon.species == 0) break;
        count += 1;

        const internal = syms.dexToInternal(mon.species);
        assert(internal != 0);
        bus.writeByteDirect(species_addr + @as(u16, @intCast(i)), internal);

        const base = mon1_addr + @as(u16, @intCast(i)) * symbols.PARTY_STRUCT_LEN;
        bus.writeByteDirect(base + 0, internal); // Species
        bus.writeU16BE(base + 1, mon.hp); // HP
        bus.writeByteDirect(base + 3, mon.level); // BoxLevel
        bus.writeByteDirect(base + 4, mon.status & 0x7F); // Status
        bus.writeByteDirect(base + 5, mon.type1);
        bus.writeByteDirect(base + 6, mon.type2);
        bus.writeByteDirect(base + 7, 0); // CatchRate
        for (mon.moves, 0..) |mv, m_idx| {
            bus.writeByteDirect(base + 8 + @as(u16, @intCast(m_idx)), mv.id);
            bus.writeByteDirect(base + 29 + @as(u16, @intCast(m_idx)), mv.pp);
        }
        bus.writeU16BE(base + 12, 12345); // OTID
        bus.writeU16BE(base + 27, 0xFFFF); // DVs (15/15/15/15)
        bus.writeByteDirect(base + 33, mon.level); // Level
        bus.writeU16BE(base + 34, mon.stats.hp); // MaxHP
        bus.writeU16BE(base + 36, mon.stats.atk); // Attack
        bus.writeU16BE(base + 38, mon.stats.def); // Defense
        bus.writeU16BE(base + 40, mon.stats.spe); // Speed
        bus.writeU16BE(base + 42, mon.stats.spc); // Special

        writeName(bus, ot_addr + @as(u16, @intCast(i * symbols.NAME_LENGTH)), "PKMN");
        writeName(bus, nicks_addr + @as(u16, @intCast(i * symbols.NAME_LENGTH)), "MON");
    }
    bus.writeByteDirect(count_addr, count);
    bus.writeByteDirect(species_addr + count, 0xFF);
}

pub fn extractConsoleInto(bus: *const gb.Bus, syms: *const Symbols, out: *ConsoleSnapshot) void {
    extractSideInto(bus, syms, true, &out.player);
    extractSideInto(bus, syms, false, &out.enemy);
    out.rng_index = bus.readByteDirect(syms.wLinkBattleRandomNumberListIndex);
    out.damage = bus.readU16BE(syms.wDamage);
    out.battle_result = bus.readByteDirect(syms.wBattleResult);
    for (0..9) |i| {
        const addr = syms.wLinkBattleRandomNumberList + @as(u16, @intCast(i));
        out.rng_list[i] = bus.readByteDirect(addr);
    }
}

pub fn extractConsole(bus: *const gb.Bus, syms: *const Symbols) ConsoleSnapshot {
    var snap: ConsoleSnapshot = undefined;
    extractConsoleInto(bus, syms, &snap);
    return snap;
}

fn extractSideInto(
    bus: *const gb.Bus,
    syms: *const Symbols,
    is_player: bool,
    s: *SideSnapshot,
) void {
    s.* = .{};
    const count_addr = if (is_player) syms.wPartyCount else syms.wEnemyPartyCount;
    const mon1_addr = if (is_player) syms.wPartyMon1 else syms.wEnemyMon1;
    const bmon_addr = if (is_player) syms.wBattleMon else syms.wEnemyMon;

    s.count = bus.readByteDirect(count_addr);
    s.active_index = bus.readByteDirect(
        if (is_player) syms.wPlayerMonNumber else syms.wEnemyMonPartyPos,
    );

    const n = @min(@as(usize, s.count), PARTY_MON_COUNT_MAX);
    for (0..n) |i| {
        const base = mon1_addr + @as(u16, @intCast(i)) * symbols.PARTY_STRUCT_LEN;
        var mon: PartyMon = .{};
        mon.species = syms.internalToDex(bus.readByteDirect(base + 0));
        mon.hp = bus.readU16BE(base + 1);
        mon.status = bus.readByteDirect(base + 4);
        mon.type1 = bus.readByteDirect(base + 5);
        mon.type2 = bus.readByteDirect(base + 6);
        for (0..4) |m_idx| {
            mon.moves[m_idx] = .{
                .id = bus.readByteDirect(base + 8 + @as(u16, @intCast(m_idx))),
                .pp = bus.readByteDirect(base + 29 + @as(u16, @intCast(m_idx))),
            };
        }
        mon.level = bus.readByteDirect(base + 33);
        mon.stats = .{
            .hp = bus.readU16BE(base + 34),
            .atk = bus.readU16BE(base + 36),
            .def = bus.readU16BE(base + 38),
            .spe = bus.readU16BE(base + 40),
            .spc = bus.readU16BE(base + 42),
        };
        s.pokemon[i] = mon;
    }

    // Active battle_struct
    s.active.species = syms.internalToDex(bus.readByteDirect(bmon_addr + 0));
    s.active.hp = bus.readU16BE(bmon_addr + 1);
    s.active.status = bus.readByteDirect(bmon_addr + 4);
    s.active.type1 = bus.readByteDirect(bmon_addr + 5);
    s.active.type2 = bus.readByteDirect(bmon_addr + 6);
    for (0..4) |m_idx| {
        s.active.moves[m_idx] = .{
            .id = bus.readByteDirect(bmon_addr + 8 + @as(u16, @intCast(m_idx))),
            .pp = bus.readByteDirect(bmon_addr + 25 + @as(u16, @intCast(m_idx))),
        };
    }
    s.active.level = bus.readByteDirect(bmon_addr + 14);
    s.active.stats = .{
        .hp = bus.readU16BE(bmon_addr + 15),
        .atk = bus.readU16BE(bmon_addr + 17),
        .def = bus.readU16BE(bmon_addr + 19),
        .spe = bus.readU16BE(bmon_addr + 21),
        .spc = bus.readU16BE(bmon_addr + 23),
    };

    // Stat mods (pokered 1..13 -> -6..+6)
    const mods_addr = if (is_player) syms.wPlayerMonStatMods else syms.wEnemyMonStatMods;
    s.active.boosts = .{
        .atk = decodeBoost(bus.readByteDirect(mods_addr + 0)),
        .def = decodeBoost(bus.readByteDirect(mods_addr + 1)),
        .spe = decodeBoost(bus.readByteDirect(mods_addr + 2)),
        .spc = decodeBoost(bus.readByteDirect(mods_addr + 3)),
        .accuracy = decodeBoost(bus.readByteDirect(mods_addr + 4)),
        .evasion = decodeBoost(bus.readByteDirect(mods_addr + 5)),
    };

    // Volatiles (BattleStatus1..3 + counters)
    const bs1 = bus.readByteDirect(
        if (is_player) syms.wPlayerBattleStatus1 else syms.wEnemyBattleStatus1,
    );
    const bs2 = bus.readByteDirect(
        if (is_player) syms.wPlayerBattleStatus2 else syms.wEnemyBattleStatus2,
    );
    const bs3 = bus.readByteDirect(
        if (is_player) syms.wPlayerBattleStatus3 else syms.wEnemyBattleStatus3,
    );
    const dis_byte = bus.readByteDirect(
        if (is_player) syms.wPlayerDisabledMove else syms.wEnemyDisabledMove,
    );
    const dis_move_raw = bus.readByteDirect(
        if (is_player) syms.wPlayerDisabledMoveNumber else syms.wEnemyDisabledMoveNumber,
    );
    const bide_dmg = bus.readU16BE(
        if (is_player) syms.wPlayerBideAccumulatedDamage else syms.wEnemyBideAccumulatedDamage,
    );
    const toxic_raw = bus.readByteDirect(
        if (is_player) syms.wPlayerToxicCounter else syms.wEnemyToxicCounter,
    );
    const attacks_raw = bus.readByteDirect(
        if (is_player) syms.wPlayerNumAttacksLeft else syms.wEnemyNumAttacksLeft,
    );
    const cfz_raw = bus.readByteDirect(
        if (is_player) syms.wPlayerConfusedCounter else syms.wEnemyConfusedCounter,
    );
    const sub_flag = (bs2 & (1 << 4)) != 0;
    const raw_sub = bus.readByteDirect(
        if (is_player) syms.wPlayerSubstituteHP else syms.wEnemySubstituteHP,
    );

    s.active.disabled = dis_move_raw;
    s.active.volatiles = .{
        .bide = (bs1 & (1 << 0)) != 0,
        .thrashing = (bs1 & (1 << 1)) != 0,
        .multi_hit = (bs1 & (1 << 2)) != 0,
        .flinch = (bs1 & (1 << 3)) != 0,
        .charging = (bs1 & (1 << 4)) != 0,
        .binding = (bs1 & (1 << 5)) != 0,
        .invulnerable = (bs1 & (1 << 6)) != 0,
        .confusion = (bs1 & (1 << 7)) != 0,
        .mist = (bs2 & (1 << 1)) != 0,
        .focus_energy = (bs2 & (1 << 2)) != 0,
        .substitute = sub_flag,
        .recharging = (bs2 & (1 << 5)) != 0,
        .rage = (bs2 & (1 << 6)) != 0,
        .leech_seed = (bs2 & (1 << 7)) != 0,
        .toxic = (bs3 & (1 << 0)) != 0,
        .light_screen = (bs3 & (1 << 1)) != 0,
        .reflect = (bs3 & (1 << 2)) != 0,
        .transform = (bs3 & (1 << 3)) != 0,
        .confusion_turns = cfz_raw & 0x07,
        .attacks = attacks_raw & 0x07,
        .bide_damage = bide_dmg,
        .substitute_hp = if (sub_flag) raw_sub else 0,
        .disable_move = (dis_byte >> 4) & 0x07,
        .disable_duration = dis_byte & 0x0F,
        .toxic_counter = @min(toxic_raw, 31),
    };

    s.move_accuracy = bus.readByteDirect(
        if (is_player) syms.wPlayerMoveAccuracy else syms.wEnemyMoveAccuracy,
    );
    s.last_selected_move = bus.readByteDirect(
        if (is_player) syms.wPlayerSelectedMove else syms.wEnemySelectedMove,
    );
    s.last_used_move = bus.readByteDirect(
        if (is_player) syms.wPlayerUsedMove else syms.wEnemyUsedMove,
    );
}

fn decodeBoost(raw: u8) i8 {
    if (raw < 1 or raw > 13) return 0;
    return @as(i8, @intCast(raw)) - 7;
}

/// Verifies that `gb1` (P1) and `gb2` (P2) agree on all observable battle state (mirror check).
/// Returns null if synced, or a `Diff` describing the first desync.
pub fn checkMirror(gb1: *const ConsoleSnapshot, gb2: *const ConsoleSnapshot) ?Diff {
    return checkMirrorInner(gb1, gb2, false);
}

/// Same as `checkMirror`, but ignores transient `flinch`/`recharging` volatiles after `EndOfBattle`
/// when they are never read again (e.g. Rage+Flinch or Freeze+Recharging on the winning Pokémon).
pub fn checkMirrorEnd(gb1: *const ConsoleSnapshot, gb2: *const ConsoleSnapshot) ?Diff {
    return checkMirrorInner(gb1, gb2, true);
}

fn checkMirrorInner(gb1: *const ConsoleSnapshot, gb2: *const ConsoleSnapshot, at_end: bool) ?Diff {
    if (gb1.rng_index != gb2.rng_index) {
        return Diff.format(
            "DESYNC rng_index: gb1={d} gb2={d}",
            .{ gb1.rng_index, gb2.rng_index },
        );
    }
    if (!std.mem.eql(u8, &gb1.rng_list, &gb2.rng_list)) {
        return Diff.format(
            "DESYNC rng_list: gb1={any} gb2={any}",
            .{ gb1.rng_list, gb2.rng_list },
        );
    }
    if (gb1.damage != gb2.damage) {
        return Diff.format(
            "DESYNC damage: gb1={d} gb2={d}",
            .{ gb1.damage, gb2.damage },
        );
    }
    const both_alive = gb1.player.active.hp > 0 and gb1.enemy.active.hp > 0;
    if (diffSideMirror("P1", &gb1.player, &gb2.enemy, both_alive, at_end)) |d| return d;
    if (diffSideMirror("P2", &gb1.enemy, &gb2.player, both_alive, at_end)) |d| return d;
    return null;
}

fn diffSideMirror(
    label: []const u8,
    a: *const SideSnapshot,
    b: *const SideSnapshot,
    check_used_move: bool,
    at_end: bool,
) ?Diff {
    if (a.active_index != b.active_index) {
        return Diff.format(
            "DESYNC {s} active_index: gb1={d} gb2={d}",
            .{ label, a.active_index, b.active_index },
        );
    }
    if (a.active.hp != b.active.hp) {
        return Diff.format(
            "DESYNC {s} active.hp: gb1={d} gb2={d}",
            .{ label, a.active.hp, b.active.hp },
        );
    }
    if (a.active.hp > 0) {
        if (a.active.status != b.active.status) {
            return Diff.format(
                "DESYNC {s} active.status: gb1=0x{x:0>2} gb2=0x{x:0>2}",
                .{ label, a.active.status, b.active.status },
            );
        }
        if (a.active.species != b.active.species) {
            return Diff.format(
                "DESYNC {s} active.species: gb1={d} gb2={d}",
                .{ label, a.active.species, b.active.species },
            );
        }
        if (a.active.type1 != b.active.type1 or a.active.type2 != b.active.type2) {
            return Diff.format(
                "DESYNC {s} active.types: gb1=(0x{x:0>2},0x{x:0>2}) gb2=(0x{x:0>2},0x{x:0>2})",
                .{ label, a.active.type1, a.active.type2, b.active.type1, b.active.type2 },
            );
        }
        if (!std.meta.eql(a.active.stats, b.active.stats)) {
            return Diff.format(
                "DESYNC {s} active.stats: gb1={any} gb2={any}",
                .{ label, a.active.stats, b.active.stats },
            );
        }
        if (!std.meta.eql(a.active.boosts, b.active.boosts)) {
            return Diff.format(
                "DESYNC {s} active.boosts: gb1={any} gb2={any}",
                .{ label, a.active.boosts, b.active.boosts },
            );
        }
        if (diffVolatiles(label, a.active.volatiles, b.active.volatiles, at_end)) |d| return d;
        if (check_used_move and a.last_used_move != b.last_used_move) {
            return Diff.format(
                "DESYNC {s} last_used_move: gb1={d} gb2={d}",
                .{ label, a.last_used_move, b.last_used_move },
            );
        }
        // Move IDs must mirror across consoles; PP is only decremented on the owning console
        // (pokered's ExecuteEnemyMove never decrements wEnemyMonPP / wEnemyMon1..6PP).
        for (0..4) |m_idx| {
            if (a.active.moves[m_idx].id != b.active.moves[m_idx].id) {
                return Diff.format(
                    "DESYNC {s} active.moves[{d}].id: gb1={d} gb2={d}",
                    .{ label, m_idx, a.active.moves[m_idx].id, b.active.moves[m_idx].id },
                );
            }
        }
    }
    const n = @min(@as(usize, a.count), PARTY_MON_COUNT_MAX);
    for (0..n) |i| {
        // Active mon HP/status on enemy side may sync to party struct at switch/faint;
        // compare stored party HP/status/move IDs for non-active slots.
        if (i == a.active_index) continue;
        if (a.pokemon[i].hp != b.pokemon[i].hp) {
            return Diff.format(
                "DESYNC {s} party[{d}].hp: gb1={d} gb2={d}",
                .{ label, i, a.pokemon[i].hp, b.pokemon[i].hp },
            );
        }
        // FaintEnemyPokemon zeroes wEnemyMonXHP without clearing wEnemyMonXStatus, while
        // RemoveFaintedPlayerMon clears wPartyMonXStatus to 0; skip status for fainted bench mons.
        if (a.pokemon[i].hp > 0 and a.pokemon[i].status != b.pokemon[i].status) {
            return Diff.format(
                "DESYNC {s} party[{d}].status: gb1=0x{x:0>2} gb2=0x{x:0>2}",
                .{ label, i, a.pokemon[i].status, b.pokemon[i].status },
            );
        }
        for (0..4) |m_idx| {
            if (a.pokemon[i].moves[m_idx].id != b.pokemon[i].moves[m_idx].id) {
                return Diff.format("DESYNC {s} party[{d}].moves[{d}].id", .{ label, i, m_idx });
            }
        }
    }
    return null;
}

fn diffVolatiles(label: []const u8, a: Volatiles, b: Volatiles, at_end: bool) ?Diff {
    const bool_fields = .{
        "bide",         "thrashing",    "multi_hit", "flinch",     "charging",
        "binding",      "invulnerable", "confusion", "mist",       "focus_energy",
        "substitute",   "recharging",   "rage",      "leech_seed", "toxic",
        "light_screen", "reflect",      "transform",
    };
    inline for (bool_fields) |field| {
        const dead = comptime std.mem.eql(u8, field, "flinch") or
            std.mem.eql(u8, field, "recharging");
        if ((!dead or !at_end) and @field(a, field) != @field(b, field)) {
            return Diff.format(
                "DESYNC {s} volatiles.{s}: gb1={} gb2={}",
                .{ label, field, @field(a, field), @field(b, field) },
            );
        }
    }
    if (a.confusion and a.confusion_turns != b.confusion_turns) {
        return Diff.format(
            "DESYNC {s} volatiles.confusion_turns: gb1={d} gb2={d}",
            .{ label, a.confusion_turns, b.confusion_turns },
        );
    }
    if ((a.bide or a.thrashing or a.binding) and a.attacks != b.attacks) {
        return Diff.format(
            "DESYNC {s} volatiles.attacks: gb1={d} gb2={d}",
            .{ label, a.attacks, b.attacks },
        );
    }
    if (a.bide and a.bide_damage != b.bide_damage) {
        return Diff.format(
            "DESYNC {s} volatiles.bide_damage: gb1={d} gb2={d}",
            .{ label, a.bide_damage, b.bide_damage },
        );
    }
    if (a.substitute and a.substitute_hp != b.substitute_hp) {
        return Diff.format(
            "DESYNC {s} volatiles.substitute_hp: gb1={d} gb2={d}",
            .{ label, a.substitute_hp, b.substitute_hp },
        );
    }
    if (a.disable_move != b.disable_move or a.disable_duration != b.disable_duration) {
        return Diff.format(
            "DESYNC {s} volatiles.disable: gb1=({d},{d}) gb2=({d},{d})",
            .{ label, a.disable_move, a.disable_duration, b.disable_move, b.disable_duration },
        );
    }
    if (a.toxic and a.toxic_counter != b.toxic_counter) {
        return Diff.format(
            "DESYNC {s} volatiles.toxic_counter: gb1={d} gb2={d}",
            .{ label, a.toxic_counter, b.toxic_counter },
        );
    }
    return null;
}
