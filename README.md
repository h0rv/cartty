# <img src="assets/logo.svg" width="64" height="64" alt=""> cartty

A fantasy console cartridge player for the terminal. [Visit the project site](https://horv.co/cartty/).

<a href="assets/moon-mail-cli.gif"><img src="assets/moon-mail-cli.gif" width="816" alt="Moon Mail on the left. On the right, the commands to run cartty and edit the cartridge."></a>

## Currently supported consoles

- **PICO-8**
  - `.p8` for text cartridges.
  - `.p8.png` for cartridges saved as PNG images.
- **TIC-80**
  - `.tic` for binary cartridges.
  - `.tic.png` for cartridges saved as PNG images.

Only open cartridges you trust.

## Install

On macOS or Linux:

```sh
curl -fsSL https://horv.co/cartty/install.sh | sh
```

In Windows PowerShell:

```powershell
irm https://horv.co/cartty/install.ps1 | iex
```

You can also [download the binary](https://github.com/h0rv/cartty/releases/latest). Each archive contains only the player.

## Play

```sh
cartty game.p8
```

Use the path to your cartridge. Press Ctrl+Q to quit.

On macOS and Linux, Cartty reads input and draws frames on its controlling terminal (`/dev/tty`). To capture PICO-8 output while playing, redirect the standard streams:

```sh
cartty game.p8 >cart.out 2>cart.err
```

When stdout is a pipe or file, `printh` writes its message there and `print` writes a copy of the text it draws. Each call flushes stdout, so a watcher can read the line before the game exits. When stdout is a terminal, `print` only draws in the game and `printh` stays silent. Cart failures go to stderr. With `--watch`, Cartty keeps showing the error in the game and also reports it once to redirected stderr.

## Play with logs

Pipe lines from any program into `--logs -`. For example, run this with your own `game.p8`:

```sh
printf 'Starting game\n' | cartty --watch --logs - game.p8
```

The log appears on the left, or below the game in a narrow terminal. Closing the pipe does not stop the game. Use Page Up and Page Down to read older lines. Scroll to the bottom to follow new ones. The log keeps recent lines when the cartridge reloads. It also shows PICO-8 `printh()` messages and cartridge errors. Graphical `print()` still draws in the game, and you can still redirect stdout and stderr.

## Display modes

Run `cartty doctor` to check which display mode Cartty will use, how it reads keyboard and mouse input, and whether it can open an audio device. You do not need a cartridge.

Cartty tries Kitty graphics first. In a direct iTerm2 or WezTerm session, it can also send inline PNG images using OSC 1337. Otherwise it draws the game with quadrant characters.

In VS Code or Cursor, enable `terminal.integrated.enableImages` and run `cartty --backend iterm game.p8`. Cartty cannot tell whether the editor has images enabled. If the game area stays blank, try `--backend quadrant`.

<details>
<summary>Kitty graphics (pixels)</summary>

![Moon Mail as pixels sent through the Kitty graphics protocol.](assets/moon-mail-kitty.gif)

This preview shows the pixels cartty sends to a terminal that supports Kitty graphics.

</details>

<details>
<summary>Quadrants (2×2 per character)</summary>

![Moon Mail drawn with solid quadrant characters.](assets/moon-mail-quadrant.gif)

`--backend quadrant` draws four parts of each character with up to two colors.

</details>

<details>
<summary>Half blocks (1×2 per character)</summary>

![Moon Mail drawn with colored upper and lower half blocks.](assets/moon-mail-halfblock.gif)

`--backend halfblock` uses one color for the top half and another for the bottom half.

</details>

- Use `--backend sixel` for pixel graphics in a terminal that supports Sixel.
- Use `--backend compare` to see Kitty graphics, Sixel and half blocks side by side. Unsupported modes are labeled.

## Saved games

If a game has a save feature, use it as you would on the original console. Quit with Ctrl+Q and open the cartridge again to continue. Each game decides what to keep. Cartty cannot pause any game and resume it later at the exact same frame.

PICO-8 games can save 64 numbers with `cartdata`, `dset`, and `dget`. TIC-80 games can save 256 numbers with `pmem`. Cartty keeps these saves separate from the cartridge file. On macOS and Linux, the default folders are `~/.local/share/cartty/pico8` and `~/.local/share/cartty/tic80`. If you set `XDG_DATA_HOME`, cartty uses that folder instead of `~/.local/share`. On Windows, the default is under `%LOCALAPPDATA%\cartty`. Use `--data-dir PATH` to choose another save folder.

## Controls

- Use the arrow keys to move on either console.
  - **PICO-8:** Z presses O. X presses X. C or N also presses O. V or M also presses X.
  - **TIC-80:** Z/X press A/B. A/S press X/Y.
- Add `--wasd` for WASD movement. K/L press the first two actions. U/I press the other two on TIC-80.
- Games with mouse support accept clicks inside the game area.

## Build from source

Install [mise](https://mise.jdx.dev/) and a C/C++ compiler. From the checkout, run:

```sh
mise trust && mise install
mise run setup && mise run release
```

The binary is in `zig-out/bin`.

## Development

- Run `cartty --watch game.p8` to reload your game on save.
- Run `mise run test` to test the player. On macOS or Linux, run `python3 tests/pty_smoke.py` after building for terminal input and resize tests.
- [Record the GIFs](examples/README.md).
- Read the [specification](docs/SPEC.md) for details on rendering and emulation.
