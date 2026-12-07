# Record Moon Mail

[Moon Mail](moon-mail.p8) is an original PICO-8 demo released under CC0. Build cartty with `mise run release`. Run the commands below from the repository root.

## Record the Kitty session

On Linux, install Kitty, FFmpeg and the DejaVu Sans Mono font. For the virtual display, install Xvfb, xauth, xdotool and Mesa. Then run:

```sh
PATH="$PWD/zig-out/bin:$PATH" bash tools/capture-moon-mail.sh
```

The script opens Kitty on a private virtual display. It types `cartty --watch moon-mail.p8` and edits a temporary copy of the cartridge. The recording is saved as `assets/moon-mail-cli.gif`.

## Record the text version

With [VHS](https://github.com/charmbracelet/vhs) and tmux installed, run this to record a quadrant session to `/tmp/cartty-quadrant-workflow.gif`. The tape edits a temporary copy of the cartridge.

```sh
vhs examples/moon-mail.tape
```

## Record a display mode

- **Quadrants and half blocks:** Use VHS to record either text mode. These commands use the same terminal size and font.

  ```sh
  CARTTY_PREVIEW_BACKEND=quadrant vhs -o assets/moon-mail-quadrant.gif examples/text-preview.tape
  CARTTY_PREVIEW_BACKEND=halfblock vhs -o assets/moon-mail-halfblock.gif examples/text-preview.tape
  ```

- **Kitty graphics:** On macOS or Linux, use [uv](https://docs.astral.sh/uv/) to run the capture tool. It records the RGB frames sent by cartty through the Kitty graphics protocol. It does not capture your screen.

  ```sh
  uv run tools/capture-kitty.py
  ```
