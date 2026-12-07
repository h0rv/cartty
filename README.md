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

## Display modes

Cartty tries Kitty graphics first, then Sixel. If your terminal supports neither, you get solid quadrant characters.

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
