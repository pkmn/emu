# pkmn/emu

Minimal, headless hardware emulators and fast `pret` decompilation link-battle runners in Zig for
validating Pokémon battle simulation engines (such as [`pkmn/engine`](https://github.com/pkmn/engine))
directly against compiled retail cartridge code.

## Scope

This project provides both the low-level hardware emulation cores and the fast game-specific
drivers needed to execute Pokémon link battles accurately as a testing oracle (starting with Game
Boy / [`pret/pokered`](https://github.com/pret/pokered), with Game Boy Color /
[`pret/pokecrystal`](https://github.com/pret/pokecrystal) and later platforms planned):

- **`emu.gb`:** exact Sharp SM83 CPU instruction semantics, interrupts, MBC3 cartridge banking,
  OAM DMA, hardware serial link-cable transfers (`rSB`/`rSC` + `INT_SERIAL`), fast `0xD3` PC
  traps/hooks, uninitialized RAM tracking, and RGBDS `.sym` symbol-table parsing.
- **`emu.pokered`:** `pret/pokered` ROM assembly (via lazy `pokered` + `rgbds` Zig dependencies,
  verified against retail Pokémon Red US Rev 0 SHA-1), symbol resolution, WRAM battle state
  injection/extraction, dual-console mirror & mid-turn event/checkpoint desync detection,
  `LinkBattle` turn stepping, and opt-in `--skip-gfx` bit-exact native utility hooks.
- **Out of scope:** cycle-accurate PPU scanline/pixel rendering, APU audio synthesis, boot ROMs,
  general-purpose compatibility with unrelated titles, or simulator-specific fuzzers/comparison
  bridges (those live in downstream consumers like [`pkmn/engine`](https://github.com/pkmn/engine)).

## Usage

Add `emu` to your `build.zig.zon` (typically as `.lazy = true` if only used for tests):

```zig
.dependencies = .{
    .emu = .{
        .url = "git+https://github.com/pkmn/emu#<commit>",
        .hash = "...",
        .lazy = true,
    },
},
```

Import the `emu` module in `build.zig` (`emu_dep.module("emu")`). To also assemble and use
`pokered.gbc` and `pokered.sym` lazily without adding `pokered` or `rgbds` to your own
`build.zig.zon`, depend on `emu`'s `pokered` step and read its named lazy paths:

```zig
const emu = emu_dep.module("emu");
const emu_pokered = &emu_dep.package.top_level_steps.get("pokered").?.step;
my_step.dependOn(emu_pokered);
if (emu_dep.package.named_lazy_paths.get("pokered.gbc")) |rom| {
    const sym = emu_dep.namedLazyPath("pokered.sym");
    // pass rom / sym to your test or tool
}
```

Then drive a link battle via `emu.pokered`:

```zig
const emu = @import("emu");
const gb = emu.gb;
const pokered = emu.pokered;

var sym = try gb.Sym.parse(allocator, sym_text);
defer sym.deinit(allocator);
const syms = try pokered.Symbols.resolve(rom_bytes, &sym);

var lb: pokered.LinkBattle = undefined;
lb.init(rom_bytes, &syms, .{ .skip_gfx = false });
lb.reset(&setup);
const start_out = lb.start();
const turn_out = lb.step(.{ .move = 1 }, .{ .move = 1 });
```

## Testing

```sh
# Run standalone emulator unit tests (Debug + ReleaseFast; does not fetch pokered/rgbds)
make test

# Assemble pokered.gbc + pokered.sym and run pokered emulation & bit-exact hook tests
make test-pokered

# Run all 500,000+ SingleStepTests/sm83 hardware vectors (fetched lazily by Zig)
make sm83

# Check formatting and ziglint
make lint
```

## License

This project is distributed under the terms of the [MIT License](LICENSE).
