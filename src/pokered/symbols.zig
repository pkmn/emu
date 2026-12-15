const events = @import("events.zig");
const gb = @import("../gb/gb.zig");

const Location = gb.sym.Location;

pub const LINK_STATE_BATTLING: u8 = 0x04;
pub const USING_EXTERNAL_CLOCK: u8 = 0x01;
pub const USING_INTERNAL_CLOCK: u8 = 0x02;
pub const SERIAL_NO_DATA_BYTE: u8 = 0xFE;
pub const OPP_RIVAL1: u8 = 200 + 0x19; // OPP_ID_OFFSET + RIVAL1
pub const NAME_LENGTH: usize = 11;
pub const PARTY_STRUCT_LEN: u16 = 44;
pub const STRING_TERMINATOR: u8 = 0x50; // '@'

pub const PAD_A: u8 = 0x01;
pub const PAD_B: u8 = 0x02;
pub const PAD_RIGHT: u8 = 0x10;
pub const PAD_LEFT: u8 = 0x20;
pub const PAD_UP: u8 = 0x40;
pub const PAD_DOWN: u8 = 0x80;

/// Raw `pokered` type constants (`constants/type_constants.asm`).
pub const Type = struct {
    pub const NORMAL: u8 = 0x00;
    pub const FIGHTING: u8 = 0x01;
    pub const FLYING: u8 = 0x02;
    pub const POISON: u8 = 0x03;
    pub const GROUND: u8 = 0x04;
    pub const ROCK: u8 = 0x05;
    pub const BIRD: u8 = 0x06;
    pub const BUG: u8 = 0x07;
    pub const GHOST: u8 = 0x08;
    pub const FIRE: u8 = 0x14;
    pub const WATER: u8 = 0x15;
    pub const GRASS: u8 = 0x16;
    pub const ELECTRIC: u8 = 0x17;
    pub const PSYCHIC: u8 = 0x18;
    pub const ICE: u8 = 0x19;
    pub const DRAGON: u8 = 0x1A;
};

pub const Symbols = struct {
    // ROM locations
    init_opponent: Location,
    main_in_battle_loop: Location,
    player_moves_first: Location,
    enemy_moves_first: Location,
    end_of_battle: Location,
    handle_player_mon_fainted: Location,
    handle_enemy_mon_fainted: Location,
    choose_next_mon: Location,
    replace_fainted_enemy_mon: Location,
    display_battle_menu: Location,
    display_battle_menu_left_wait: Location,
    display_battle_menu_right: Location,
    display_battle_menu_right_wait: Location,
    display_battle_menu_a: Location,
    party_mon_selected: Location,
    party_do_enemy_anim: Location,
    select_menu_item_select: Location,
    select_menu_item_not_b: Location,
    handle_party_menu_input: Location,
    handle_party_menu_no_choice: Location,
    move_selection_menu: Location,
    link_battle_exchange_data: Location,
    handle_menu_input: Location,
    handle_menu_input_: Location,
    delay_frame: Location,
    delay_frames: Location,
    print_letter_delay: Location,
    play_sound: Location,
    play_cry: Location,
    wait_for_sound_to_finish: Location,
    print_text: Location,
    // Optional skip-gfx leaf hooks
    battle_transition: Location,
    uncompress_sprite_data: Location,
    load_mon_front_sprite: Location,
    play_move_animation: Location,
    update_hp_bar_2: Location,
    slide_silhouettes: Location,
    // Bit-exact leaf replacements & pure UI hooks
    copy_data: Location,
    fill_memory: Location,
    add_n_times: Location,
    is_in_rest_of_array: Location,
    multiply: Location,
    divide: Location,
    get_name: Location,
    name_pointers: Location,
    move_animation: Location,
    load_mon_back_pic: Location,
    animate_sending_out_mon: Location,
    animate_retreating_mon: Location,
    slide_trainer_pic: Location,
    copy_video_data: Location,
    copy_video_data_double: Location,
    disable_lcd: Location,
    clear_sprites: Location,
    clear_screen_area: Location,
    clear_screen: Location,
    text_box_border: Location,
    draw_player_hud: Location,
    draw_enemy_hud: Location,
    format_moves_string: Location,
    print_menu_item: Location,
    get_current_move: Location,
    display_used_move_text: Location,
    used_move_text: Location,
    place_string: Location,
    done_text_stop: Location,
    draw_party_menu: Location,
    redraw_party_menu: Location,
    slide_down_fainted_mon_pic: Location,
    load_trainer_pic: Location,
    display_versus_text_box: Location,
    save_screen_tiles_1: Location,
    load_screen_tiles_1: Location,
    save_screen_tiles_2: Location,
    load_screen_tiles_2: Location,
    load_screen_tiles_2_no_bg: Location,

    // WRAM addresses
    wChannelSoundIDs: u16,
    wNewSoundID: u16,
    wLowHealthAlarm: u16,
    wTileMap: u16,
    wMenuCursorLocation: u16,
    wMenuWrappingEnabled: u16,
    wCurrentMenuItem: u16,
    wNumMovesMinusOne: u16,
    wPartyMenuAnimMonEnabled: u16,
    wPlayerMoveListIndex: u16,
    wPlayerMonNumber: u16,
    wLinkTimeoutFrames: u16,
    wPlayerSubstituteHP: u16,
    wEnemySubstituteHP: u16,
    wPlayerSelectedMove: u16,
    wEnemySelectedMove: u16,
    wLinkBattleRandomNumberListIndex: u16,
    wEnemyMoveListIndex: u16,
    wPlayerDisabledMoveNumber: u16,
    wEnemyDisabledMoveNumber: u16,
    wPlayerUsedMove: u16,
    wEnemyUsedMove: u16,
    wEnemyBideAccumulatedDamage: u16,
    wPlayerMonStatMods: u16,
    wEnemyMonStatMods: u16,
    wActionResultOrTookBattleTurn: u16,
    wBattleResult: u16,
    wWhichPokemon: u16,
    wEnemyMoveAccuracy: u16,
    wPlayerMoveAccuracy: u16,
    wPlayerMoveNum: u16,
    wEnemyMoveNum: u16,
    wEnemyMon: u16,
    wEnemyMonPartyPos: u16,
    wBattleMon: u16,
    wCurOpponent: u16,
    wPlayerBattleStatus1: u16,
    wPlayerBattleStatus2: u16,
    wPlayerBattleStatus3: u16,
    wEnemyBattleStatus1: u16,
    wEnemyBattleStatus2: u16,
    wEnemyBattleStatus3: u16,
    wPlayerNumAttacksLeft: u16,
    wPlayerConfusedCounter: u16,
    wPlayerToxicCounter: u16,
    wPlayerDisabledMove: u16,
    wEnemyNumAttacksLeft: u16,
    wEnemyConfusedCounter: u16,
    wEnemyToxicCounter: u16,
    wEnemyDisabledMove: u16,
    wPlayerBideAccumulatedDamage: u16,
    wDamage: u16,
    wLinkState: u16,
    wLinkBattleRandomNumberList: u16,
    wPlayerName: u16,
    wNumBagItems: u16,
    wBagItems: u16,
    wPartyCount: u16,
    wPartySpecies: u16,
    wPartyMon1: u16,
    wPartyMonOT: u16,
    wPartyMonNicks: u16,
    wOptions: u16,
    wLinkEnemyTrainerName: u16,
    wEnemyPartyCount: u16,
    wEnemyPartySpecies: u16,
    wEnemyMon1: u16,
    wEnemyMonOT: u16,
    wEnemyMonNicks: u16,
    wShadowOAM: u16,
    wMonDataLocation: u16,
    wNameBuffer: u16,
    wUnusedNamePointer: u16,
    wCurPartySpecies: u16,
    wBattleMonSpecies2: u16,
    wBattleMonMoves: u16,
    wNameListIndex: u16,
    wNameListType: u16,
    wPredefBank: u16,
    wMoves: u16,
    wMovesString: u16,
    wNamedObjectIndex: u16,

    // HRAM addresses
    hSerialReceivedNewData: u16,
    hSerialConnectionStatus: u16,
    hSerialSendData: u16,
    hSerialReceiveData: u16,
    hLoadedROMBank: u16,
    hFrameCounter: u16,
    hVBlankOccurred: u16,
    hWhoseTurn: u16,
    hProduct: u16,
    hMultiplicand: u16,
    hMultiplier: u16,
    hMultiplyBuffer: u16,
    hDividend: u16,
    hDivisor: u16,
    hQuotient: u16,
    hRemainder: u16,
    hDivideBuffer: u16,
    hAutoBGTransferEnabled: u16,

    // National Pokédex (1..151) <-> pokered internal species ID (1..190) built from PokedexOrder
    dex_to_internal: [152]u8,
    internal_to_dex: [256]u8,

    // Pre-indexed ROM addresses for MoveNames (1..165) for O(1) GetName
    move_names_bank: u8,
    move_name_offsets: [256]u16,

    // Battle PrintText far-text symbols
    text: events.TextSymbols,

    pub fn resolve(rom: []const u8, table: *const gb.Sym) !Symbols {
        var syms: Symbols = .{
            .init_opponent = try table.require("InitOpponent"),
            .main_in_battle_loop = try table.require("MainInBattleLoop"),
            .player_moves_first = try table.require("MainInBattleLoop.playerMovesFirst"),
            .enemy_moves_first = try table.require("MainInBattleLoop.enemyMovesFirst"),
            .end_of_battle = try table.require("EndOfBattle"),
            .handle_player_mon_fainted = try table.require("HandlePlayerMonFainted"),
            .handle_enemy_mon_fainted = try table.require("HandleEnemyMonFainted"),
            .choose_next_mon = try table.require("ChooseNextMon"),
            .replace_fainted_enemy_mon = try table.require("ReplaceFaintedEnemyMon"),
            .display_battle_menu = try table.require("DisplayBattleMenu"),
            .display_battle_menu_left_wait = try table.require(
                "DisplayBattleMenu.leftColumn_WaitForInput",
            ),
            .display_battle_menu_right = try table.require("DisplayBattleMenu.rightColumn"),
            .display_battle_menu_right_wait = try table.require(
                "DisplayBattleMenu.rightColumn_WaitForInput",
            ),
            .display_battle_menu_a = try table.require("DisplayBattleMenu.AButtonPressed"),
            .party_mon_selected = try table.require("PartyMenuOrRockOrRun.partyMonWasSelected"),
            .party_do_enemy_anim = try table.require("PartyMenuOrRockOrRun.doEnemyMonAnimation"),
            .select_menu_item_select = try table.require("SelectMenuItem.select"),
            .select_menu_item_not_b = try table.require("SelectMenuItem.notB"),
            .handle_party_menu_input = try table.require("HandlePartyMenuInput"),
            .handle_party_menu_no_choice = try table.require(
                "HandlePartyMenuInput.noPokemonChosen",
            ),
            .move_selection_menu = try table.require("MoveSelectionMenu"),
            .link_battle_exchange_data = try table.require("LinkBattleExchangeData"),
            .handle_menu_input = try table.require("HandleMenuInput"),
            .handle_menu_input_ = try table.require("HandleMenuInput_"),
            .delay_frame = try table.require("DelayFrame"),
            .delay_frames = try table.require("DelayFrames"),
            .print_letter_delay = try table.require("PrintLetterDelay"),
            .play_sound = try table.require("PlaySound"),
            .play_cry = try table.require("PlayCry"),
            .wait_for_sound_to_finish = try table.require("WaitForSoundToFinish"),
            .print_text = try table.require("PrintText"),
            .battle_transition = try table.require("BattleTransition"),
            .uncompress_sprite_data = try table.require("UncompressSpriteData"),
            .load_mon_front_sprite = try table.require("LoadMonFrontSprite"),
            .play_move_animation = try table.require("PlayMoveAnimation"),
            .update_hp_bar_2 = try table.require("UpdateHPBar2"),
            .slide_silhouettes = try table.require("SlidePlayerAndEnemySilhouettesOnScreen"),
            .copy_data = try table.require("CopyData"),
            .fill_memory = try table.require("FillMemory"),
            .add_n_times = try table.require("AddNTimes"),
            .is_in_rest_of_array = try table.require("IsInRestOfArray"),
            .multiply = try table.require("Multiply"),
            .divide = try table.require("Divide"),
            .get_name = try table.require("GetName"),
            .name_pointers = try table.require("NamePointers"),
            .move_animation = try table.require("MoveAnimation"),
            .load_mon_back_pic = try table.require("LoadMonBackPic"),
            .animate_sending_out_mon = try table.require("AnimateSendingOutMon"),
            .animate_retreating_mon = try table.require("AnimateRetreatingPlayerMon"),
            .slide_trainer_pic = try table.require("SlideTrainerPicOffScreen"),
            .copy_video_data = try table.require("CopyVideoData"),
            .copy_video_data_double = try table.require("CopyVideoDataDouble"),
            .disable_lcd = try table.require("DisableLCD"),
            .clear_sprites = try table.require("ClearSprites"),
            .clear_screen_area = try table.require("ClearScreenArea"),
            .clear_screen = try table.require("ClearScreen"),
            .text_box_border = try table.require("TextBoxBorder"),
            .draw_player_hud = try table.require("DrawPlayerHUDAndHPBar"),
            .draw_enemy_hud = try table.require("DrawEnemyHUDAndHPBar"),
            .format_moves_string = try table.require("FormatMovesString"),
            .print_menu_item = try table.require("PrintMenuItem"),
            .get_current_move = try table.require("GetCurrentMove"),
            .display_used_move_text = try table.require("DisplayUsedMoveText"),
            .used_move_text = try table.require("UsedMoveText"),
            .place_string = try table.require("PlaceString"),
            .done_text_stop = try table.require("DoneText.stop"),
            .draw_party_menu = try table.require("DrawPartyMenu"),
            .redraw_party_menu = try table.require("RedrawPartyMenu"),
            .slide_down_fainted_mon_pic = try table.require("SlideDownFaintedMonPic"),
            .load_trainer_pic = try table.require("_LoadTrainerPic"),
            .display_versus_text_box = try table.require("DisplayLinkBattleVersusTextBox"),
            .save_screen_tiles_1 = try table.require("SaveScreenTilesToBuffer1"),
            .load_screen_tiles_1 = try table.require("LoadScreenTilesFromBuffer1"),
            .save_screen_tiles_2 = try table.require("SaveScreenTilesToBuffer2"),
            .load_screen_tiles_2 = try table.require("LoadScreenTilesFromBuffer2"),
            .load_screen_tiles_2_no_bg = try table.require(
                "LoadScreenTilesFromBuffer2DisableBGTransfer",
            ),

            .wChannelSoundIDs = try table.requireAddr("wChannelSoundIDs"),
            .wNewSoundID = try table.requireAddr("wNewSoundID"),
            .wLowHealthAlarm = try table.requireAddr("wLowHealthAlarm"),
            .wTileMap = try table.requireAddr("wTileMap"),
            .wMenuCursorLocation = try table.requireAddr("wMenuCursorLocation"),
            .wMenuWrappingEnabled = try table.requireAddr("wMenuWrappingEnabled"),
            .wCurrentMenuItem = try table.requireAddr("wCurrentMenuItem"),
            .wNumMovesMinusOne = try table.requireAddr("wNumMovesMinusOne"),
            .wPartyMenuAnimMonEnabled = try table.requireAddr("wPartyMenuAnimMonEnabled"),
            .wPlayerMoveListIndex = try table.requireAddr("wPlayerMoveListIndex"),
            .wPlayerMonNumber = try table.requireAddr("wPlayerMonNumber"),
            .wLinkTimeoutFrames = try table.requireAddr("wLinkTimeoutFrames"),
            .wPlayerSubstituteHP = try table.requireAddr("wPlayerSubstituteHP"),
            .wEnemySubstituteHP = try table.requireAddr("wEnemySubstituteHP"),
            .wPlayerSelectedMove = try table.requireAddr("wPlayerSelectedMove"),
            .wEnemySelectedMove = try table.requireAddr("wEnemySelectedMove"),
            .wLinkBattleRandomNumberListIndex = try table.requireAddr(
                "wLinkBattleRandomNumberListIndex",
            ),
            .wEnemyMoveListIndex = try table.requireAddr("wEnemyMoveListIndex"),
            .wPlayerDisabledMoveNumber = try table.requireAddr("wPlayerDisabledMoveNumber"),
            .wEnemyDisabledMoveNumber = try table.requireAddr("wEnemyDisabledMoveNumber"),
            .wPlayerUsedMove = try table.requireAddr("wPlayerUsedMove"),
            .wEnemyUsedMove = try table.requireAddr("wEnemyUsedMove"),
            .wEnemyBideAccumulatedDamage = try table.requireAddr("wEnemyBideAccumulatedDamage"),
            .wPlayerMonStatMods = try table.requireAddr("wPlayerMonStatMods"),
            .wEnemyMonStatMods = try table.requireAddr("wEnemyMonStatMods"),
            .wActionResultOrTookBattleTurn = try table.requireAddr("wActionResultOrTookBattleTurn"),
            .wBattleResult = try table.requireAddr("wBattleResult"),
            .wWhichPokemon = try table.requireAddr("wWhichPokemon"),
            .wEnemyMoveAccuracy = try table.requireAddr("wEnemyMoveAccuracy"),
            .wPlayerMoveAccuracy = try table.requireAddr("wPlayerMoveAccuracy"),
            .wPlayerMoveNum = try table.requireAddr("wPlayerMoveNum"),
            .wEnemyMoveNum = try table.requireAddr("wEnemyMoveNum"),
            .wEnemyMon = try table.requireAddr("wEnemyMon"),
            .wEnemyMonPartyPos = try table.requireAddr("wEnemyMonPartyPos"),
            .wBattleMon = try table.requireAddr("wBattleMon"),
            .wCurOpponent = try table.requireAddr("wCurOpponent"),
            .wPlayerBattleStatus1 = try table.requireAddr("wPlayerBattleStatus1"),
            .wPlayerBattleStatus2 = try table.requireAddr("wPlayerBattleStatus2"),
            .wPlayerBattleStatus3 = try table.requireAddr("wPlayerBattleStatus3"),
            .wEnemyBattleStatus1 = try table.requireAddr("wEnemyBattleStatus1"),
            .wEnemyBattleStatus2 = try table.requireAddr("wEnemyBattleStatus2"),
            .wEnemyBattleStatus3 = try table.requireAddr("wEnemyBattleStatus3"),
            .wPlayerNumAttacksLeft = try table.requireAddr("wPlayerNumAttacksLeft"),
            .wPlayerConfusedCounter = try table.requireAddr("wPlayerConfusedCounter"),
            .wPlayerToxicCounter = try table.requireAddr("wPlayerToxicCounter"),
            .wPlayerDisabledMove = try table.requireAddr("wPlayerDisabledMove"),
            .wEnemyNumAttacksLeft = try table.requireAddr("wEnemyNumAttacksLeft"),
            .wEnemyConfusedCounter = try table.requireAddr("wEnemyConfusedCounter"),
            .wEnemyToxicCounter = try table.requireAddr("wEnemyToxicCounter"),
            .wEnemyDisabledMove = try table.requireAddr("wEnemyDisabledMove"),
            .wPlayerBideAccumulatedDamage = try table.requireAddr("wPlayerBideAccumulatedDamage"),
            .wDamage = try table.requireAddr("wDamage"),
            .wLinkState = try table.requireAddr("wLinkState"),
            .wLinkBattleRandomNumberList = try table.requireAddr("wLinkBattleRandomNumberList"),
            .wPlayerName = try table.requireAddr("wPlayerName"),
            .wNumBagItems = try table.requireAddr("wNumBagItems"),
            .wBagItems = try table.requireAddr("wBagItems"),
            .wPartyCount = try table.requireAddr("wPartyCount"),
            .wPartySpecies = try table.requireAddr("wPartySpecies"),
            .wPartyMon1 = try table.requireAddr("wPartyMon1"),
            .wPartyMonOT = try table.requireAddr("wPartyMonOT"),
            .wPartyMonNicks = try table.requireAddr("wPartyMonNicks"),
            .wOptions = try table.requireAddr("wOptions"),
            .wLinkEnemyTrainerName = try table.requireAddr("wLinkEnemyTrainerName"),
            .wEnemyPartyCount = try table.requireAddr("wEnemyPartyCount"),
            .wEnemyPartySpecies = try table.requireAddr("wEnemyPartySpecies"),
            .wEnemyMon1 = try table.requireAddr("wEnemyMon1"),
            .wEnemyMonOT = try table.requireAddr("wEnemyMonOT"),
            .wEnemyMonNicks = try table.requireAddr("wEnemyMonNicks"),
            .wShadowOAM = try table.requireAddr("wShadowOAM"),
            .wMonDataLocation = try table.requireAddr("wMonDataLocation"),
            .wNameBuffer = try table.requireAddr("wNameBuffer"),
            .wUnusedNamePointer = try table.requireAddr("wUnusedNamePointer"),
            .wCurPartySpecies = try table.requireAddr("wCurPartySpecies"),
            .wBattleMonSpecies2 = try table.requireAddr("wBattleMonSpecies2"),
            .wBattleMonMoves = try table.requireAddr("wBattleMonMoves"),
            .wNameListIndex = try table.requireAddr("wNameListIndex"),
            .wNameListType = try table.requireAddr("wNameListType"),
            .wPredefBank = try table.requireAddr("wPredefBank"),
            .wMoves = try table.requireAddr("wMoves"),
            .wMovesString = try table.requireAddr("wMovesString"),
            .wNamedObjectIndex = try table.requireAddr("wNamedObjectIndex"),

            .hSerialReceivedNewData = try table.requireAddr("hSerialReceivedNewData"),
            .hSerialConnectionStatus = try table.requireAddr("hSerialConnectionStatus"),
            .hSerialSendData = try table.requireAddr("hSerialSendData"),
            .hSerialReceiveData = try table.requireAddr("hSerialReceiveData"),
            .hLoadedROMBank = try table.requireAddr("hLoadedROMBank"),
            .hFrameCounter = try table.requireAddr("hFrameCounter"),
            .hVBlankOccurred = try table.requireAddr("hVBlankOccurred"),
            .hWhoseTurn = try table.requireAddr("hWhoseTurn"),
            .hProduct = try table.requireAddr("hProduct"),
            .hMultiplicand = try table.requireAddr("hMultiplicand"),
            .hMultiplier = try table.requireAddr("hMultiplier"),
            .hMultiplyBuffer = try table.requireAddr("hMultiplyBuffer"),
            .hDividend = try table.requireAddr("hDividend"),
            .hDivisor = try table.requireAddr("hDivisor"),
            .hQuotient = try table.requireAddr("hQuotient"),
            .hRemainder = try table.requireAddr("hRemainder"),
            .hDivideBuffer = try table.requireAddr("hDivideBuffer"),
            .hAutoBGTransferEnabled = try table.requireAddr("hAutoBGTransferEnabled"),

            .dex_to_internal = @splat(0),
            .internal_to_dex = @splat(0),
            .move_names_bank = 0,
            .move_name_offsets = @splat(0),
            .text = try events.TextSymbols.resolve(table),
        };

        const dex_order = try table.require("PokedexOrder");
        const base = @as(usize, dex_order.bank) * 0x4000 + (dex_order.addr - 0x4000);
        for (0..190) |i| {
            const dex = rom[base + i];
            const internal: u8 = @intCast(i + 1);
            if (dex >= 1 and dex <= 151) {
                syms.dex_to_internal[dex] = internal;
                syms.internal_to_dex[internal] = dex;
            }
        }

        const move_names = try table.require("MoveNames");
        syms.move_names_bank = move_names.bank;
        const mn_bank_base = @as(usize, move_names.bank) * 0x4000;
        var mn_addr: usize = move_names.addr;
        for (1..166) |move_id| {
            if (mn_addr < 0x4000 or mn_addr >= 0x8000) break;
            syms.move_name_offsets[move_id] = @intCast(mn_addr);
            while (mn_addr < 0x8000) : (mn_addr += 1) {
                if (rom[mn_bank_base + (mn_addr - 0x4000)] == STRING_TERMINATOR) {
                    mn_addr += 1;
                    break;
                }
            }
        }
        return syms;
    }

    pub fn dexToInternal(self: *const Symbols, dex: u8) u8 {
        if (dex == 0 or dex > 151) return 0;
        return self.dex_to_internal[dex];
    }

    pub fn internalToDex(self: *const Symbols, internal: u8) u8 {
        return self.internal_to_dex[internal];
    }
};
