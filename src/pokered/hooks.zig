const events = @import("events.zig");
const gb = @import("../gb/gb.zig");
const std = @import("std");
const symbols = @import("symbols.zig");

const Symbols = symbols.Symbols;
const TextEvent = events.TextEvent;
const TextLog = events.TextLog;
const Trap = gb.Trap;

pub const TX_FAR: u8 = 0x17;

pub const TrapId = enum(u16) {
    delay_frame = 1,
    delay_frames = 2,
    print_letter_delay = 3,
    play_sound = 4,
    play_cry = 5,
    wait_for_sound_to_finish = 6,
    handle_menu_input = 7,
    handle_menu_input_ = 8,
    print_text = 9,
    main_in_battle_loop = 10,
    choose_next_mon = 11,
    replace_fainted_enemy_mon = 12,
    end_of_battle = 13,
    // Optional skip-gfx leaf traps
    skip_battle_transition = 14,
    skip_uncompress_sprite = 15,
    skip_load_front_sprite = 16,
    skip_play_move_anim = 17,
    skip_update_hp_bar = 18,
    skip_slide_silhouettes = 19,
    // Read-only turn-order observer traps
    player_moves_first = 20,
    enemy_moves_first = 21,
    // Bit-exact leaf replacements & pure UI hooks
    copy_data = 22,
    fill_memory = 23,
    add_n_times = 24,
    is_in_rest_of_array = 25,
    multiply = 26,
    divide = 27,
    get_name = 28,
    skip_move_animation = 29,
    skip_load_mon_back_pic = 30,
    skip_animate_sending_out_mon = 31,
    skip_animate_retreating_mon = 32,
    skip_slide_trainer_pic = 33,
    skip_copy_video_data = 34,
    skip_copy_video_data_double = 35,
    skip_disable_lcd = 36,
    skip_clear_sprites = 37,
    skip_clear_screen_area = 38,
    skip_clear_screen = 39,
    skip_text_box_border = 40,
    skip_draw_player_hud = 41,
    skip_draw_enemy_hud = 42,
    skip_format_moves_string = 43,
    skip_print_menu_item = 44,
    skip_display_used_move_text = 45,
    skip_place_string = 46,
    skip_draw_party_menu = 47,
    skip_redraw_party_menu = 48,
    skip_slide_down_fainted_mon_pic = 49,
    skip_load_trainer_pic = 50,
    skip_display_versus_text_box = 51,
    skip_save_screen_tiles_1 = 52,
    skip_load_screen_tiles_1 = 53,
    skip_save_screen_tiles_2 = 54,
    skip_load_screen_tiles_2 = 55,
    skip_load_screen_tiles_2_no_bg = 56,
};

/// Native player action fed to `pokered`'s battle/move/party menus.
pub const Action = union(enum) {
    pass,
    /// Move slot 1..4 (0 = skip move menu / Struggle / locked move).
    move: u8,
    /// 0-based party index (0..5) into `wPartyMon1..6`.
    switch_to: u8,
};

pub const ChoiceState = struct {
    action: Action = .pass,
    /// When true, probes whether `MoveSelectionMenu` rejects every move slot (softlock).
    softlock_probe: bool = false,
    probe_slot: u8 = 1,
    move_menu_hits: u8 = 0,
    /// True if the console hit `DisplayBattleMenu` this turn.
    saw_battle_menu: bool = false,
    /// True if the console hit `SelectMenuItem.select` (`MoveSelectionMenu`) this turn.
    saw_move_menu: bool = false,
    /// Set if the choice was rejected (e.g. 0-PP/Disabled loop in MoveSelectionMenu).
    softlock_detected: bool = false,
    /// Set if an unrecognized menu call site called `HandleMenuInput`.
    unknown_menu_ret: ?u16 = null,

    pub fn resetForTurn(self: *ChoiceState, action: Action, softlock_probe: bool) void {
        self.action = action;
        self.softlock_probe = softlock_probe;
        self.probe_slot = 1;
        self.move_menu_hits = 0;
        self.saw_battle_menu = false;
        self.saw_move_menu = false;
        self.softlock_detected = false;
        self.unknown_menu_ret = null;
    }
};

fn trapBank(loc: gb.sym.Location) u8 {
    return if (loc.addr < 0x4000) Trap.ANY_BANK else loc.bank;
}

pub fn buildTrapTable(
    table: *gb.TrapTable,
    raw_rom: []const u8,
    patched_buf: []u8,
    syms: *const Symbols,
    skip_gfx: bool,
) void {
    table.init(raw_rom, patched_buf);
    installTraps(table, syms, skip_gfx);
}

pub fn installTraps(bus: anytype, syms: *const Symbols, skip_gfx: bool) void {
    // Mandatory hooks (always enabled)
    bus.addTrap(trapBank(syms.delay_frame), syms.delay_frame.addr, @backingInt(TrapId.delay_frame));
    bus.addTrap(
        trapBank(syms.delay_frames),
        syms.delay_frames.addr,
        @backingInt(TrapId.delay_frames),
    );
    bus.addTrap(
        trapBank(syms.print_letter_delay),
        syms.print_letter_delay.addr,
        @backingInt(TrapId.print_letter_delay),
    );
    bus.addTrap(trapBank(syms.play_sound), syms.play_sound.addr, @backingInt(TrapId.play_sound));
    bus.addTrap(trapBank(syms.play_cry), syms.play_cry.addr, @backingInt(TrapId.play_cry));
    bus.addTrap(
        trapBank(syms.wait_for_sound_to_finish),
        syms.wait_for_sound_to_finish.addr,
        @backingInt(TrapId.wait_for_sound_to_finish),
    );
    bus.addTrap(
        trapBank(syms.handle_menu_input),
        syms.handle_menu_input.addr,
        @backingInt(TrapId.handle_menu_input),
    );
    bus.addTrap(
        trapBank(syms.handle_menu_input_),
        syms.handle_menu_input_.addr,
        @backingInt(TrapId.handle_menu_input_),
    );
    // Read-only PrintText & turn-order observers
    bus.addTrap(trapBank(syms.print_text), syms.print_text.addr, @backingInt(TrapId.print_text));
    bus.addTrap(
        trapBank(syms.player_moves_first),
        syms.player_moves_first.addr,
        @backingInt(TrapId.player_moves_first),
    );
    bus.addTrap(
        trapBank(syms.enemy_moves_first),
        syms.enemy_moves_first.addr,
        @backingInt(TrapId.enemy_moves_first),
    );
    // Coroutine yield points
    bus.addTrap(
        trapBank(syms.main_in_battle_loop),
        syms.main_in_battle_loop.addr,
        @backingInt(TrapId.main_in_battle_loop),
    );
    bus.addTrap(
        trapBank(syms.choose_next_mon),
        syms.choose_next_mon.addr,
        @backingInt(TrapId.choose_next_mon),
    );
    bus.addTrap(
        trapBank(syms.replace_fainted_enemy_mon),
        syms.replace_fainted_enemy_mon.addr,
        @backingInt(TrapId.replace_fainted_enemy_mon),
    );
    bus.addTrap(
        trapBank(syms.end_of_battle),
        syms.end_of_battle.addr,
        @backingInt(TrapId.end_of_battle),
    );

    if (skip_gfx) {
        bus.addTrap(
            trapBank(syms.battle_transition),
            syms.battle_transition.addr,
            @backingInt(TrapId.skip_battle_transition),
        );
        bus.addTrap(
            trapBank(syms.uncompress_sprite_data),
            syms.uncompress_sprite_data.addr,
            @backingInt(TrapId.skip_uncompress_sprite),
        );
        bus.addTrap(
            trapBank(syms.load_mon_front_sprite),
            syms.load_mon_front_sprite.addr,
            @backingInt(TrapId.skip_load_front_sprite),
        );
        bus.addTrap(
            trapBank(syms.play_move_animation),
            syms.play_move_animation.addr,
            @backingInt(TrapId.skip_play_move_anim),
        );
        bus.addTrap(
            trapBank(syms.update_hp_bar_2),
            syms.update_hp_bar_2.addr,
            @backingInt(TrapId.skip_update_hp_bar),
        );
        bus.addTrap(
            trapBank(syms.slide_silhouettes),
            syms.slide_silhouettes.addr,
            @backingInt(TrapId.skip_slide_silhouettes),
        );
        // Bit-exact leaf replacements
        bus.addTrap(trapBank(syms.copy_data), syms.copy_data.addr, @backingInt(TrapId.copy_data));
        bus.addTrap(
            trapBank(syms.fill_memory),
            syms.fill_memory.addr,
            @backingInt(TrapId.fill_memory),
        );
        bus.addTrap(
            trapBank(syms.add_n_times),
            syms.add_n_times.addr,
            @backingInt(TrapId.add_n_times),
        );
        bus.addTrap(
            trapBank(syms.is_in_rest_of_array),
            syms.is_in_rest_of_array.addr,
            @backingInt(TrapId.is_in_rest_of_array),
        );
        bus.addTrap(trapBank(syms.multiply), syms.multiply.addr, @backingInt(TrapId.multiply));
        bus.addTrap(trapBank(syms.divide), syms.divide.addr, @backingInt(TrapId.divide));
        bus.addTrap(trapBank(syms.get_name), syms.get_name.addr, @backingInt(TrapId.get_name));
        // Pure visual/UI skips
        bus.addTrap(
            trapBank(syms.move_animation),
            syms.move_animation.addr,
            @backingInt(TrapId.skip_move_animation),
        );
        bus.addTrap(
            trapBank(syms.load_mon_back_pic),
            syms.load_mon_back_pic.addr,
            @backingInt(TrapId.skip_load_mon_back_pic),
        );
        bus.addTrap(
            trapBank(syms.animate_sending_out_mon),
            syms.animate_sending_out_mon.addr,
            @backingInt(TrapId.skip_animate_sending_out_mon),
        );
        bus.addTrap(
            trapBank(syms.animate_retreating_mon),
            syms.animate_retreating_mon.addr,
            @backingInt(TrapId.skip_animate_retreating_mon),
        );
        bus.addTrap(
            trapBank(syms.slide_trainer_pic),
            syms.slide_trainer_pic.addr,
            @backingInt(TrapId.skip_slide_trainer_pic),
        );
        bus.addTrap(
            trapBank(syms.copy_video_data),
            syms.copy_video_data.addr,
            @backingInt(TrapId.skip_copy_video_data),
        );
        bus.addTrap(
            trapBank(syms.copy_video_data_double),
            syms.copy_video_data_double.addr,
            @backingInt(TrapId.skip_copy_video_data_double),
        );
        bus.addTrap(
            trapBank(syms.disable_lcd),
            syms.disable_lcd.addr,
            @backingInt(TrapId.skip_disable_lcd),
        );
        bus.addTrap(
            trapBank(syms.clear_sprites),
            syms.clear_sprites.addr,
            @backingInt(TrapId.skip_clear_sprites),
        );
        bus.addTrap(
            trapBank(syms.clear_screen_area),
            syms.clear_screen_area.addr,
            @backingInt(TrapId.skip_clear_screen_area),
        );
        bus.addTrap(
            trapBank(syms.clear_screen),
            syms.clear_screen.addr,
            @backingInt(TrapId.skip_clear_screen),
        );
        bus.addTrap(
            trapBank(syms.text_box_border),
            syms.text_box_border.addr,
            @backingInt(TrapId.skip_text_box_border),
        );
        bus.addTrap(
            trapBank(syms.draw_player_hud),
            syms.draw_player_hud.addr,
            @backingInt(TrapId.skip_draw_player_hud),
        );
        bus.addTrap(
            trapBank(syms.draw_enemy_hud),
            syms.draw_enemy_hud.addr,
            @backingInt(TrapId.skip_draw_enemy_hud),
        );
        bus.addTrap(
            trapBank(syms.format_moves_string),
            syms.format_moves_string.addr,
            @backingInt(TrapId.skip_format_moves_string),
        );
        bus.addTrap(
            trapBank(syms.print_menu_item),
            syms.print_menu_item.addr,
            @backingInt(TrapId.skip_print_menu_item),
        );
        bus.addTrap(
            trapBank(syms.display_used_move_text),
            syms.display_used_move_text.addr,
            @backingInt(TrapId.skip_display_used_move_text),
        );
        bus.addTrap(
            trapBank(syms.place_string),
            syms.place_string.addr,
            @backingInt(TrapId.skip_place_string),
        );
        bus.addTrap(
            trapBank(syms.draw_party_menu),
            syms.draw_party_menu.addr,
            @backingInt(TrapId.skip_draw_party_menu),
        );
        bus.addTrap(
            trapBank(syms.redraw_party_menu),
            syms.redraw_party_menu.addr,
            @backingInt(TrapId.skip_redraw_party_menu),
        );
        bus.addTrap(
            trapBank(syms.slide_down_fainted_mon_pic),
            syms.slide_down_fainted_mon_pic.addr,
            @backingInt(TrapId.skip_slide_down_fainted_mon_pic),
        );
        bus.addTrap(
            trapBank(syms.load_trainer_pic),
            syms.load_trainer_pic.addr,
            @backingInt(TrapId.skip_load_trainer_pic),
        );
        bus.addTrap(
            trapBank(syms.display_versus_text_box),
            syms.display_versus_text_box.addr,
            @backingInt(TrapId.skip_display_versus_text_box),
        );
        bus.addTrap(
            trapBank(syms.save_screen_tiles_1),
            syms.save_screen_tiles_1.addr,
            @backingInt(TrapId.skip_save_screen_tiles_1),
        );
        bus.addTrap(
            trapBank(syms.load_screen_tiles_1),
            syms.load_screen_tiles_1.addr,
            @backingInt(TrapId.skip_load_screen_tiles_1),
        );
        bus.addTrap(
            trapBank(syms.save_screen_tiles_2),
            syms.save_screen_tiles_2.addr,
            @backingInt(TrapId.skip_save_screen_tiles_2),
        );
        bus.addTrap(
            trapBank(syms.load_screen_tiles_2),
            syms.load_screen_tiles_2.addr,
            @backingInt(TrapId.skip_load_screen_tiles_2),
        );
        bus.addTrap(
            trapBank(syms.load_screen_tiles_2_no_bg),
            syms.load_screen_tiles_2_no_bg.addr,
            @backingInt(TrapId.skip_load_screen_tiles_2_no_bg),
        );
    }
}

pub fn handleDelayFrame(m: *gb.Machine, syms: *const Symbols) void {
    m.bus.writeByteDirect(syms.hVBlankOccurred, 0);
    const fc = m.bus.readByteDirect(syms.hFrameCounter);
    if (fc > 0) m.bus.writeByteDirect(syms.hFrameCounter, fc - 1);
    m.cpu.a = 0;
    m.cpu.f = gb.cpu.FLAG_Z;
    m.addCycles(gb.link.FRAME_CYCLES);
    m.ret();
}

pub fn handleDelayFrames(m: *gb.Machine, syms: *const Symbols) void {
    const orig_c: u64 = if (m.cpu.c == 0) 256 else m.cpu.c;
    m.bus.writeByteDirect(syms.hVBlankOccurred, 0);
    const fc = m.bus.readByteDirect(syms.hFrameCounter);
    const next_fc: u8 = if (orig_c >= fc) 0 else @intCast(fc - orig_c);
    m.bus.writeByteDirect(syms.hFrameCounter, next_fc);
    m.cpu.c = 0;
    m.cpu.a = 0;
    m.cpu.f = gb.cpu.FLAG_Z;
    m.addCycles(orig_c * gb.link.FRAME_CYCLES);
    m.ret();
}

pub fn handlePrintLetterDelay(m: *gb.Machine, syms: *const Symbols) void {
    m.bus.writeByteDirect(syms.hFrameCounter, 0);
    m.addCycles(gb.link.FRAME_CYCLES);
    m.ret();
}

pub fn handlePlaySound(m: *gb.Machine, syms: *const Symbols) void {
    // Clear SFX channels (CHAN5..CHAN8) so .sfxwait / WaitForSoundToFinish never spin.
    for (4..8) |ch| {
        m.bus.writeByteDirect(syms.wChannelSoundIDs + @as(u16, @intCast(ch)), 0);
    }
    m.bus.writeByteDirect(syms.wNewSoundID, 0);
    m.ret();
}

pub fn handlePlayCry(m: *gb.Machine) void {
    m.ret();
}

pub fn handleWaitForSoundToFinish(m: *gb.Machine) void {
    m.cpu.a = 0;
    m.cpu.f = gb.cpu.FLAG_Z;
    m.ret();
}

pub fn recordPrintText(m: *const gb.Machine, syms: *const Symbols, log: *TextLog) void {
    const hl = m.cpu.hl();
    const bank: u8 = if (hl < 0x4000) 0 else m.bus.rom_bank;
    const whose_turn = m.bus.readByteDirect(syms.hWhoseTurn);
    var ev: TextEvent = .{
        .bank = bank,
        .addr = hl,
        .whose_turn = whose_turn,
        .move_num = m.bus.readByteDirect(
            if (whose_turn == 0) syms.wPlayerMoveNum else syms.wEnemyMoveNum,
        ),
        .player_hp = m.bus.readU16BE(syms.wBattleMon + 1),
        .enemy_hp = m.bus.readU16BE(syms.wEnemyMon + 1),
        .rng_index = m.bus.readByteDirect(syms.wLinkBattleRandomNumberListIndex),
        .target_disabled = m.bus.readByteDirect(
            if (whose_turn == 0) syms.wEnemyDisabledMove else syms.wPlayerDisabledMove,
        ),
    };
    if (m.bus.peek(hl) == TX_FAR) {
        const lo: u16 = m.bus.peek(hl +% 1);
        const hi: u16 = m.bus.peek(hl +% 2);
        ev.far_addr = lo | (hi << 8);
        ev.far_bank = m.bus.peek(hl +% 3);
    }
    log.append(ev);
}

pub fn handleMenuInput(
    m: *gb.Machine,
    syms: *const Symbols,
    cs: *ChoiceState,
    is_underscore: bool,
) void {
    if (!is_underscore) {
        m.bus.writeByteDirect(syms.wPartyMenuAnimMonEnabled, 0);
    }
    m.bus.writeByteDirect(syms.wMenuWrappingEnabled, 0);

    const sp = m.cpu.sp;
    const ret_addr: u16 = @as(u16, m.bus.peek(sp)) | (@as(u16, m.bus.peek(sp +% 1)) << 8);
    const bank = m.bus.rom_bank;
    const core_bank = syms.display_battle_menu.bank;

    if (ret_addr < 0x4000 and
        ret_addr > syms.handle_party_menu_input.addr and
        ret_addr < syms.handle_party_menu_no_choice.addr)
    {
        // HandlePartyMenuInput (party selection during Switch or ChooseNextMon)
        const party_idx: u8 = switch (cs.action) {
            .switch_to => |idx| idx,
            else => 0,
        };
        m.bus.writeByteDirect(syms.wCurrentMenuItem, party_idx);
        m.cpu.a = symbols.PAD_A;
        m.ret();
        return;
    }

    if (bank == core_bank) {
        if (ret_addr > syms.display_battle_menu_left_wait.addr and
            ret_addr < syms.display_battle_menu_right.addr)
        {
            cs.saw_battle_menu = true;
            if (cs.action == .switch_to) {
                // Move cursor right to PKMN column
                m.cpu.a = symbols.PAD_RIGHT;
            } else {
                // Select FIGHT (item 0 in left column)
                m.bus.writeByteDirect(syms.wCurrentMenuItem, 0);
                m.cpu.a = symbols.PAD_A;
            }
            m.ret();
            return;
        }

        if (ret_addr > syms.display_battle_menu_right_wait.addr and
            ret_addr < syms.display_battle_menu_a.addr)
        {
            cs.saw_battle_menu = true;
            if (cs.action == .switch_to) {
                // Select PKMN (item 0 in right column -> +2 -> swaps to 1 = party menu)
                m.bus.writeByteDirect(syms.wCurrentMenuItem, 0);
                m.cpu.a = symbols.PAD_A;
            } else {
                // Move cursor left to FIGHT column
                m.cpu.a = symbols.PAD_LEFT;
            }
            m.ret();
            return;
        }

        if (ret_addr > syms.party_mon_selected.addr and
            ret_addr < syms.party_do_enemy_anim.addr)
        {
            // SWITCH / STATS / CANCEL submenu -> item 0 = SWITCH
            m.bus.writeByteDirect(syms.wCurrentMenuItem, 0);
            m.cpu.a = symbols.PAD_A;
            m.ret();
            return;
        }

        if (ret_addr > syms.select_menu_item_select.addr and
            ret_addr < syms.select_menu_item_not_b.addr)
        {
            cs.saw_move_menu = true;
            if (cs.softlock_probe) {
                const max_moves = m.bus.readByteDirect(syms.wNumMovesMinusOne) + 1;
                if (cs.probe_slot > max_moves) {
                    cs.softlock_detected = true;
                    return;
                }
                const cur = m.bus.readByteDirect(syms.wCurrentMenuItem);
                if (cur != cs.probe_slot) {
                    m.bus.writeByteDirect(syms.wCurrentMenuItem, cs.probe_slot);
                    m.cpu.a = symbols.PAD_DOWN;
                    m.ret();
                    return;
                }
                cs.probe_slot += 1;
                m.cpu.a = symbols.PAD_A;
                m.ret();
                return;
            }
            const slot: u8 = switch (cs.action) {
                .move => |s| s,
                else => 0,
            };
            if (slot == 0) {
                cs.softlock_detected = true;
                return;
            }
            // Navigate cursor to slot so SelectMenuItem loops through PrintMenuItem ->
            // GetCurrentMove for the chosen move, matching real hardware (required for Counter
            // desyncs when the selected move is stopped before execution).
            const cur = m.bus.readByteDirect(syms.wCurrentMenuItem);
            if (cur != slot) {
                m.bus.writeByteDirect(syms.wCurrentMenuItem, slot);
                m.cpu.a = symbols.PAD_DOWN;
                m.ret();
                return;
            }
            cs.move_menu_hits += 1;
            // If we got bounced back to MoveSelectionMenu a second time (0 PP / Disabled),
            // flag softlock/rejection.
            if (cs.move_menu_hits > 1) {
                cs.softlock_detected = true;
                return;
            }
            m.cpu.a = symbols.PAD_A;
            m.ret();
            return;
        }
    }

    cs.unknown_menu_ret = ret_addr;
}

fn readBanked(bus: *const gb.Bus, bank: u8, addr: u16) u8 {
    return if (addr < 0x8000) bus.readRomBank(bank, addr) else bus.readByteDirect(addr);
}

fn contiguousReadSlice(bus: *const gb.Bus, addr: u16, len: usize) ?[]const u8 {
    const end = @as(usize, addr) + len;
    if (end <= 0x4000) return bus.rom_ptr[addr..end];
    if (addr >= 0x4000 and end <= 0x8000) return bus.rom_bank_ptr[addr - 0x4000 .. end - 0x4000];
    if (addr >= 0xC000 and end <= 0xE000 and !bus.track_uninit) {
        return bus.wram[addr - 0xC000 .. end - 0xC000];
    }
    if (addr >= 0x8000 and end <= 0xA000) return bus.vram[addr - 0x8000 .. end - 0x8000];
    return null;
}

fn contiguousWriteSlice(bus: *gb.Bus, addr: u16, len: usize) ?[]u8 {
    const end = @as(usize, addr) + len;
    if (addr >= 0xC000 and end <= 0xE000 and !bus.track_uninit) {
        return bus.wram[addr - 0xC000 .. end - 0xC000];
    }
    if (addr >= 0x8000 and end <= 0xA000) return bus.vram[addr - 0x8000 .. end - 0x8000];
    return null;
}

/// Bit-exact native replacement for `CopyData` (`home/copy.asm`).
pub fn handleCopyData(m: *gb.Machine) void {
    var hl = m.cpu.hl();
    var de = m.cpu.de();
    const bc = m.cpu.bc();
    const count: usize = if (bc == 0) 65536 else bc;
    const src_opt = contiguousReadSlice(&m.bus, hl, count);
    const dst_opt = contiguousWriteSlice(&m.bus, de, count);
    if (src_opt != null and dst_opt != null and
        (@as(usize, de) + count <= hl or de >= @as(usize, hl) + count))
    {
        @memcpy(dst_opt.?, src_opt.?);
        hl +%= bc;
        de +%= bc;
    } else {
        for (0..count) |_| {
            m.bus.write(de, m.bus.read(hl));
            hl +%= 1;
            de +%= 1;
        }
    }
    m.cpu.setHL(hl);
    m.cpu.setDE(de);
    m.cpu.setBC(0);
    m.cpu.a = 0;
    m.cpu.f = gb.cpu.FLAG_Z;
    m.addCycles(13 * @as(u64, count) + 3);
    m.ret();
}

/// Bit-exact native replacement for `FillMemory` (`home/tilemap.asm`).
pub fn handleFillMemory(m: *gb.Machine) void {
    var hl = m.cpu.hl();
    const bc = m.cpu.bc();
    const val = m.cpu.a;
    const count: usize = if (bc == 0) 65536 else bc;
    for (0..count) |_| {
        m.bus.write(hl, val);
        hl +%= 1;
    }
    m.cpu.setHL(hl);
    m.cpu.setBC(0);
    m.cpu.a = 0;
    m.cpu.f = gb.cpu.FLAG_Z;
    m.addCycles(10 * @as(u64, count) + 11);
    m.ret();
}

/// Bit-exact native replacement for `AddNTimes` (`home/array.asm`).
pub fn handleAddNTimes(m: *gb.Machine) void {
    const n = m.cpu.a;
    if (n == 0) {
        m.cpu.f = gb.cpu.FLAG_Z | gb.cpu.FLAG_H;
        m.addCycles(6);
        m.ret();
        return;
    }
    const hl = m.cpu.hl();
    const bc = m.cpu.bc();
    const prev_hl = hl +% bc *% @as(u16, n - 1);
    const sum: u32 = @as(u32, prev_hl) + bc;
    m.cpu.setHL(@truncate(sum));
    m.cpu.a = 0;
    m.cpu.f = gb.cpu.FLAG_Z | gb.cpu.FLAG_N | (if (sum > 0xFFFF) gb.cpu.FLAG_C else 0);
    m.addCycles(6 * @as(u64, n) + 6);
    m.ret();
}

/// Bit-exact native replacement for `IsInRestOfArray` (`home/array2.asm`).
pub fn handleIsInRestOfArray(m: *gb.Machine) void {
    const target = m.cpu.a;
    var hl = m.cpu.hl();
    const de = m.cpu.de();
    var b = m.cpu.b;
    for (0..4096) |iters| {
        const val = m.bus.read(hl);
        if (val == 0xFF) {
            m.cpu.c = target;
            m.cpu.a = 0xFF;
            m.cpu.b = b;
            m.cpu.setHL(hl);
            m.cpu.f = gb.cpu.FLAG_H;
            m.addCycles(1 + 14 * @as(u64, iters) + 12);
            m.ret();
            return;
        }
        if (val == target) {
            m.cpu.c = target;
            m.cpu.a = val;
            m.cpu.b = b;
            m.cpu.setHL(hl);
            m.cpu.f = gb.cpu.FLAG_Z | gb.cpu.FLAG_C;
            m.addCycles(1 + 14 * @as(u64, iters) + 14);
            m.ret();
            return;
        }
        b +%= 1;
        hl +%= de;
    }
    m.stepNoTrap();
}

/// Bit-exact native replacement for `Multiply` (`home/math.asm` -> `_Multiply`).
pub fn handleMultiply(m: *gb.Machine, syms: *const Symbols) void {
    const m0: u32 = m.bus.readByteDirect(syms.hMultiplicand);
    const m1: u32 = m.bus.readByteDirect(syms.hMultiplicand + 1);
    const m2: u32 = m.bus.readByteDirect(syms.hMultiplicand + 2);
    const mult: u32 = m.bus.readByteDirect(syms.hMultiplier);
    const prod: u32 = ((m0 << 16) | (m1 << 8) | m2) * mult;

    const b0: u8 = @truncate(prod >> 24);
    const b1: u8 = @truncate(prod >> 16);
    const b2: u8 = @truncate(prod >> 8);
    const b3: u8 = @truncate(prod);
    m.bus.writeByteDirect(syms.hProduct, b0);
    m.bus.writeByteDirect(syms.hProduct + 1, b1);
    m.bus.writeByteDirect(syms.hProduct + 2, b2);
    m.bus.writeByteDirect(syms.hProduct + 3, b3);
    m.bus.writeByteDirect(syms.hMultiplier, 0);
    m.bus.writeByteDirect(syms.hMultiplyBuffer, b0);
    m.bus.writeByteDirect(syms.hMultiplyBuffer + 1, b1);
    m.bus.writeByteDirect(syms.hMultiplyBuffer + 2, b2);
    m.bus.writeByteDirect(syms.hMultiplyBuffer + 3, b3);
    m.cpu.a = m.bus.readByteDirect(syms.hLoadedROMBank);
    m.cpu.f = gb.cpu.FLAG_Z | gb.cpu.FLAG_N;
    m.addCycles(150);
    m.ret();
}

/// Bit-exact native replacement for `Divide` (`home/math.asm` -> `_Divide`).
/// Falls through natively when `divisor == 0` (preserving Gen 1 divide-by-0 freezes) or `b` is
/// outside `2..4`.
pub fn handleDivide(m: *gb.Machine, syms: *const Symbols) void {
    const divisor = m.bus.readByteDirect(syms.hDivisor);
    const b = m.cpu.b;
    if (divisor == 0 or b < 2 or b > 4) {
        m.stepNoTrap();
        return;
    }
    var dividend: u32 = 0;
    for (0..b) |i| {
        dividend = (dividend << 8) | m.bus.readByteDirect(syms.hDividend + @as(u16, @intCast(i)));
    }
    const quot: u32 = dividend / divisor;
    const rem: u8 = @intCast(dividend % divisor);
    const q0: u8 = @truncate(quot >> 24);
    const q1: u8 = @truncate(quot >> 16);
    const q2: u8 = @truncate(quot >> 8);
    const q3: u8 = @truncate(quot);

    m.bus.writeByteDirect(syms.hQuotient, q0);
    m.bus.writeByteDirect(syms.hQuotient + 1, q1);
    m.bus.writeByteDirect(syms.hQuotient + 2, q2);
    m.bus.writeByteDirect(syms.hQuotient + 3, q3);
    m.bus.writeByteDirect(syms.hRemainder, rem);
    m.bus.writeByteDirect(syms.hDivideBuffer, divisor);
    m.bus.writeByteDirect(syms.hDivideBuffer + 1, q0);
    m.bus.writeByteDirect(syms.hDivideBuffer + 2, q1);
    m.bus.writeByteDirect(syms.hDivideBuffer + 3, q2);
    m.bus.writeByteDirect(syms.hDivideBuffer + 4, q3);
    m.cpu.a = m.bus.readByteDirect(syms.hLoadedROMBank);
    m.addCycles(200);
    m.ret();
}

/// Bit-exact native replacement for `GetName` (`home/names2.asm`) for list types 2..7 and
/// `index < HM01` (`0xC4`). Falls through natively for `MONSTER_NAME` and TM/HM names.
pub fn handleGetName(m: *gb.Machine, syms: *const Symbols) void {
    const HM01: u8 = 0xC4;
    const NAME_BUFFER_LENGTH: usize = 20;
    const idx = m.bus.readByteDirect(syms.wNameListIndex);
    const list_type = m.bus.readByteDirect(syms.wNameListType);
    if (idx == 0 or idx >= HM01 or list_type < 2 or list_type > 7) {
        m.stepNoTrap();
        return;
    }

    const bank = m.bus.readByteDirect(syms.wPredefBank);
    if (list_type == 2 and bank == syms.move_names_bank and syms.move_name_offsets[idx] != 0) {
        const start = syms.move_name_offsets[idx];
        m.bus.writeByteDirect(syms.wNamedObjectIndex, idx);
        const rom_off = @as(usize, bank & m.bus.rom_bank_mask) * 0x4000 + (start - 0x4000);
        if (!m.bus.track_uninit and syms.wNameBuffer >= 0xC000 and
            @as(usize, syms.wNameBuffer) + NAME_BUFFER_LENGTH <= 0xE000 and
            rom_off + NAME_BUFFER_LENGTH <= m.bus.rom_len)
        {
            const dst = syms.wNameBuffer - 0xC000;
            @memcpy(
                m.bus.wram[dst .. dst + NAME_BUFFER_LENGTH],
                m.bus.rom_ptr[rom_off .. rom_off + NAME_BUFFER_LENGTH],
            );
        } else {
            for (0..NAME_BUFFER_LENGTH) |i| {
                const byte = readBanked(&m.bus, bank, start +% @as(u16, @intCast(i)));
                m.bus.writeByteDirect(syms.wNameBuffer + @as(u16, @intCast(i)), byte);
            }
        }
        const end_ptr = syms.wNameBuffer + NAME_BUFFER_LENGTH;
        m.bus.writeByteDirect(syms.wUnusedNamePointer, @truncate(end_ptr));
        m.bus.writeByteDirect(syms.wUnusedNamePointer + 1, @truncate(end_ptr >> 8));
        m.cpu.a = m.bus.readByteDirect(syms.hLoadedROMBank);
        m.cpu.f = gb.cpu.FLAG_N | gb.cpu.FLAG_C |
            (if ((idx & 0xF) < (HM01 & 0xF)) gb.cpu.FLAG_H else 0);
        m.addCycles(120);
        m.ret();
        return;
    }

    const entry_ptr = syms.name_pointers.addr + @as(u16, list_type - 1) * 2;
    const lo: u16 = m.bus.readRomBank(0, entry_ptr);
    const hi: u16 = m.bus.readRomBank(0, entry_ptr + 1);
    var cur: u16 = lo | (hi << 8);
    var entry_start: u16 = cur;
    var count: u8 = 0;

    for (0..8192) |_| {
        const ch = readBanked(&m.bus, bank, cur);
        cur +%= 1;
        if (ch == symbols.STRING_TERMINATOR) {
            count += 1;
            if (count == idx) {
                m.bus.writeByteDirect(syms.wNamedObjectIndex, idx);
                for (0..NAME_BUFFER_LENGTH) |i| {
                    const byte = readBanked(&m.bus, bank, entry_start +% @as(u16, @intCast(i)));
                    m.bus.writeByteDirect(syms.wNameBuffer + @as(u16, @intCast(i)), byte);
                }
                const end_ptr = syms.wNameBuffer + NAME_BUFFER_LENGTH;
                m.bus.writeByteDirect(syms.wUnusedNamePointer, @truncate(end_ptr));
                m.bus.writeByteDirect(syms.wUnusedNamePointer + 1, @truncate(end_ptr >> 8));
                m.cpu.a = m.bus.readByteDirect(syms.hLoadedROMBank);
                m.cpu.f = gb.cpu.FLAG_N | gb.cpu.FLAG_C |
                    (if ((idx & 0xF) < (HM01 & 0xF)) gb.cpu.FLAG_H else 0);
                m.addCycles(120);
                m.ret();
                return;
            }
            entry_start = cur;
        }
    }
    m.stepNoTrap();
}

pub fn handleDisableLCD(m: *gb.Machine) void {
    m.bus.writeByteDirect(0xFF00 + gb.IO.IF, 0);
    const lcdc = m.bus.readByteDirect(0xFF00 + gb.IO.LCDC) & 0x7F;
    m.bus.writeByteDirect(0xFF00 + gb.IO.LCDC, lcdc);
    m.cpu.b = m.bus.ie;
    m.cpu.a = m.bus.ie;
    m.cpu.f = (if (lcdc == 0) gb.cpu.FLAG_Z else 0) | gb.cpu.FLAG_H;
    m.ret();
}

pub fn handleClearSprites(m: *gb.Machine, syms: *const Symbols) void {
    const OAM_BYTES: u16 = 160;
    for (0..OAM_BYTES) |i| {
        m.bus.writeByteDirect(syms.wShadowOAM + @as(u16, @intCast(i)), 0);
    }
    m.cpu.a = 0;
    m.cpu.b = 0;
    m.cpu.setHL(syms.wShadowOAM + OAM_BYTES);
    m.cpu.f = gb.cpu.FLAG_Z | gb.cpu.FLAG_N;
    m.ret();
}

pub fn handleLoadMonBackPic(m: *gb.Machine, syms: *const Symbols) void {
    m.bus.writeByteDirect(syms.wCurPartySpecies, m.bus.readByteDirect(syms.wBattleMonSpecies2));
    m.ret();
}

pub fn handleDrawPlayerHud(m: *gb.Machine, syms: *const Symbols) void {
    m.bus.writeByteDirect(syms.wCurPartySpecies, m.bus.readByteDirect(syms.wBattleMon));
    m.bus.writeByteDirect(syms.hAutoBGTransferEnabled, 1);
    m.ret();
}

pub fn handleFormatMovesString(m: *gb.Machine, syms: *const Symbols) void {
    var count: u8 = 0;
    for (0..4) |i| {
        if (m.bus.readByteDirect(syms.wMoves + @as(u16, @intCast(i))) == 0) break;
        count += 1;
    }
    if (count > 0) m.bus.writeByteDirect(syms.wNumMovesMinusOne, count - 1);
    m.bus.writeByteDirect(syms.wMovesString, symbols.STRING_TERMINATOR);
    m.ret();
}

/// Skips `PrintMenuItem`'s UI rendering (`TextBoxBorder`, `GetMaxPP`/`AddBonusPP`, `PrintNumber`,
/// `PrintMoveType`, `Delay3`) while preserving the disabled-move branch and tail-jumping directly
/// into real `GetCurrentMove` (so Counter desyncs and `wPlayerMove*` match hardware).
pub fn handlePrintMenuItem(m: *gb.Machine, syms: *const Symbols) void {
    const disabled = m.bus.readByteDirect(syms.wPlayerDisabledMove);
    const cur_item = m.bus.readByteDirect(syms.wCurrentMenuItem);
    if (disabled != 0 and (disabled >> 4) == cur_item) {
        m.bus.writeByteDirect(syms.hAutoBGTransferEnabled, 1);
        m.ret();
        return;
    }
    const slot: u16 = cur_item -% 1;
    const move_id = m.bus.readByteDirect(syms.wBattleMonMoves + slot);
    m.bus.writeByteDirect(syms.hWhoseTurn, 0);
    m.bus.writeByteDirect(syms.wPlayerSelectedMove, move_id);
    m.bus.writeByteDirect(syms.wWhichPokemon, m.bus.readByteDirect(syms.wPlayerMonNumber));
    m.bus.writeByteDirect(syms.wMonDataLocation, 4); // BATTLE_MON_DATA
    m.bus.writeByteDirect(syms.hAutoBGTransferEnabled, 1);
    std.debug.assert(syms.print_menu_item.bank == syms.get_current_move.bank);
    m.cpu.pc = syms.get_current_move.addr;
}

/// Fast-path for `DisplayUsedMoveText` (`engine/battle/used_move_text.asm`): records the exact
/// `_ActorNameText` event and sets `wPlayerUsedMove` / `wEnemyUsedMove` (its only gameplay side
/// effect) while skipping `GetMoveGrammar` and tilemap/delay printing.
pub fn handleDisplayUsedMoveText(m: *gb.Machine, syms: *const Symbols, log: *TextLog) void {
    const whose_turn = m.bus.readByteDirect(syms.hWhoseTurn);
    const move_num = m.bus.readByteDirect(
        if (whose_turn == 0) syms.wPlayerMoveNum else syms.wEnemyMoveNum,
    );
    log.append(.{
        .bank = syms.used_move_text.bank,
        .addr = syms.used_move_text.addr,
        .far_bank = syms.text.used_move.bank,
        .far_addr = syms.text.used_move.addr,
        .whose_turn = whose_turn,
        .move_num = move_num,
        .player_hp = m.bus.readU16BE(syms.wBattleMon + 1),
        .enemy_hp = m.bus.readU16BE(syms.wEnemyMon + 1),
        .rng_index = m.bus.readByteDirect(syms.wLinkBattleRandomNumberListIndex),
    });
    m.bus.writeByteDirect(
        if (whose_turn == 0) syms.wPlayerUsedMove else syms.wEnemyUsedMove,
        move_num,
    );
    m.ret();
}

/// Fast-path for `PlaceString` (`home/text.asm`): skips tilemap rendering and `PrintLetterDelay`
/// while returning the exact terminator pointer in `de` so `TextCommand_START` (including inside
/// `TX_START_ASM` text scripts) advances cleanly to the next command.
pub fn handlePlaceString(m: *gb.Machine, syms: *const Symbols) void {
    var de = m.cpu.de();
    for (0..256) |_| {
        const ch = m.bus.read(de);
        switch (ch) {
            0x50 => { // '@'
                m.cpu.setDE(de);
                m.cpu.setBC(m.cpu.hl());
                m.cpu.a = 0x50;
                m.cpu.f = gb.cpu.FLAG_Z | gb.cpu.FLAG_N;
                m.ret();
                return;
            },
            0x57, 0x58 => { // <DONE>, <PROMPT>
                m.cpu.setDE(syms.done_text_stop.addr - 1);
                m.cpu.setBC(m.cpu.hl());
                m.ret();
                return;
            },
            0x00, 0x5F => { // <NULL>, <DEXEND> -> conservative fallback
                m.stepNoTrap();
                return;
            },
            else => de +%= 1,
        }
    }
    m.stepNoTrap();
}

pub fn handleSetAutoBgTransfer(m: *gb.Machine, syms: *const Symbols, val: u8) void {
    m.bus.writeByteDirect(syms.hAutoBGTransferEnabled, val);
    m.ret();
}

/// Returns true iff the `TextCommandProcessor` stream at `bank:start_addr` contains only pure
/// text/formatting/delay/sound commands (zero `TX_START_ASM` blocks or unknown opcodes).
pub fn isPureText(bus: *const gb.Bus, bank: u8, start_addr: u16, depth: u8) bool {
    if (depth >= 4) return false;
    var addr = start_addr;
    for (0..64) |_| {
        const cmd = readBanked(bus, bank, addr);
        addr +%= 1;
        switch (cmd) {
            0x50 => return true, // TX_END
            0x00 => { // TX_START: scan string until '@' / <DONE> / <PROMPT> / <NULL>
                var done_str = false;
                for (0..256) |_| {
                    const ch = readBanked(bus, bank, addr);
                    addr +%= 1;
                    switch (ch) {
                        0x50 => { // '@' -> return to NextTextCommand
                            done_str = true;
                            break;
                        },
                        0x57, 0x58, 0x00 => return true, // <DONE>, <PROMPT>, <NULL> end stream
                        0x5F => return false, // <DEXEND> -> conservative fallback
                        else => {},
                    }
                }
                if (!done_str) return false;
            },
            0x01, 0x03 => addr +%= 2, // TX_RAM, TX_MOVE
            0x02, 0x09 => addr +%= 3, // TX_BCD, TX_NUM
            0x04 => addr +%= 4, // TX_BOX
            0x05, 0x06, 0x07, 0x0A, 0x0B, 0x0D, 0x0E...0x16 => {}, // pure UI/sound/wait
            0x0C => addr +%= 1, // TX_DOTS
            TX_FAR => {
                const lo: u16 = readBanked(bus, bank, addr);
                const hi: u16 = readBanked(bus, bank, addr +% 1);
                const far_bank = readBanked(bus, bank, addr +% 2);
                addr +%= 3;
                if (!isPureText(bus, far_bank, lo | (hi << 8), depth + 1)) return false;
            },
            else => return false, // TX_START_ASM (0x08) or unknown command
        }
    }
    return false;
}
