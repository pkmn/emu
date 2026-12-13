# pkmn/emu

Minimal, headless hardware emulators in Zig for validating Pokémon battle simulation engines (such
as [`pkmn/engine`](https://github.com/pkmn/engine)) directly against compiled retail cartridge code.

## Scope

This project is deliberately minimal and scoped to executing Pokémon link battles accurately as a
testing oracle (starting with Game Boy / [`pret/pokered`](https://github.com/pret/pokered), with
Game Boy Color / [`pret/pokecrystal`](https://github.com/pret/pokecrystal) and later platforms
planned).

- **In scope:** exact CPU instruction semantics, interrupts, cartridge banking (MBC3), OAM DMA,
  hardware serial link-cable transfers (`rSB`/`rSC` + `INT_SERIAL`), fast PC traps/hooks,
  uninitialized RAM tracking, and symbol-table parsing (RGBDS `.sym`).
- **Out of scope:** cycle-accurate PPU scanline/pixel rendering, APU audio synthesis, boot ROMs,
  general-purpose compatibility with unrelated Game Boy titles, or Pokémon-specific game logic
  (harnesses, WRAM state bridges, and fuzzers live in [`pkmn/engine`](https://github.com/pkmn/engine)).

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

Import the `emu` module in `build.zig` (`emu_dep.module("emu")`):

```zig
const emu = @import("emu");
const gb = emu.gb;

var sym = try gb.Sym.parse(allocator, sym_text);
defer sym.deinit(allocator);

var link = gb.Link.init(rom_bytes);
link.gb1.bus.addTrap(loc.bank, loc.addr, trap_id);
while (link.stepOne(false, false)) |ev| {
    const m = link.machine(ev.console);
    // inspect WRAM / inject input / m.ret() or m.stepNoTrap()
}
```

## Testing

```sh
# Run standalone unit tests (Debug + ReleaseFast)
make test

# Run all 500,000+ SingleStepTests/sm83 hardware vectors (fetched lazily by Zig)
zig build -Doptimize=ReleaseFast test-sm83

# Check formatting and ziglint
make lint
```

## License

This project is distributed under the terms of the [MIT License](LICENSE).
