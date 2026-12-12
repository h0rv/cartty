# `cartty` — Declarative Engineering Specification

Build **`cartty`**, a single-binary, cross-platform **terminal player for fantasy-console cartridges** in **Zig 0.17.1**. It runs **PICO-8** (`.p8`, `.p8.png`) and **TIC-80** (`.tic`, `.tic.png`) cartridges natively inside modern terminals at 60 FPS with audio, multi-key input, hot reload, and headless VT verification.

---

## 1. Stack & Dependencies (Dec 2026)

Inspect upstream headers and build files before writing bindings—never guess APIs.

| Component | Version / Source | License | Role |
| :--- | :--- | :--- | :--- |
| **Zig** | `0.17.1` | MIT | Core language, C/C++ compiler, `build.zig` / `build.zig.zon`. |
| **`fake-08`** | Latest `master` (`jtothebell/fake-08`) | MIT | Static PICO-8 VM (`source/` minus `main.cpp` and homebrew platforms) behind a minimal `extern "C"` bridge. |
| **`TIC-80`** | `v1.4.1` (`nesbox/TIC-80`) | MIT | Direct static dependency via its C embedding API (`include/tic80.h`: `tic80_create`, `tic80_load`, `tic80_tick`, `tic80_delete`). Default to core languages (Lua/Fennel/MoonScript/YueScript/JS/Wren/WASM) or expose `-Dtic80-all-langs=true|false` based on upstream `CMakeLists.txt`. |
| **`libvaxis`** | `0.6.0` (`rockorager/libvaxis`) | MIT | Raw TTY, capability probing, Kitty Keyboard & SGR mouse parsing, `DEC 2026` sync output, `DEC 2048` resize, cell grid & Kitty image primitives. |
| **`miniaudio`** | `0.11.26` (`mackron/miniaudio`) | MIT-0 | Cross-platform audio output (CoreAudio, PipeWire/ALSA, WASAPI) + silent null-sink fallback. |
| **`libghostty-vt`** | `1.0.2` (`vt-1.0.2`) | MIT | **Test-only dependency** (`zig build test` only). Headless VT state machine and Kitty key encoder for CI verification. |

---

## 2. Architecture & Module Layout

```text
src/
├── main.zig                 # CLI parsing, cart dispatch, signal & panic teardown
├── session.zig              # 60 Hz fixed-timestep loop, hot reload, error overlay
├── vm/
│   ├── backend.zig          # Unified VmBackend interface + FrameSpec
│   ├── fake08.zig           # PICO-8 backend + fake08_bridge.{h,cpp}
│   └── tic80.zig            # TIC-80 backend binding include/tic80.h directly
├── render/
│   ├── renderer.zig         # Capability negotiation, viewport aspect math, frame hashing
│   ├── kitty.zig            # Kitty Graphics (t=s local shm + t=d chunked fallback)
│   ├── iterm.zig            # OSC 1337 inline PNG images
│   ├── sixel.zig            # Sixel encoder (indexed/quantized)
│   ├── halfblock.zig        # Truecolor Unicode half-block (▀) fallback via libvaxis
│   └── hud.zig              # Optional 1-row status bar (FPS, console, backend, errors)
├── input/
│   ├── mapper.zig           # Kitty Keyboard + SGR mouse -> unified 8-button + mouse state
│   └── legacy_hold.zig      # Decay-timer release synthesis when key-up events are absent
├── audio/
│   ├── ring_buffer.zig      # Lock-free SPSC i16 PCM ring buffer (sized in ms)
│   └── sink.zig             # miniaudio device initialized from vm.frameSpec()
├── watch.zig                # Debounced (~50 ms) file watcher for --watch hot reload
└── tests/
    └── vt_harness_test.zig  # libghostty-vt 1.0.2 protocol & input integration tests
```

### Threading Invariants
1. **Main thread:** Owns `Session`, `VmBackend`, `Renderer`, `watch`, and all TTY writes. Zero heap allocations inside the 60 Hz hot loop.
2. **TTY thread (`libvaxis`):** Reads stdin and queues parsed key/mouse/resize events.
3. **Audio thread (`miniaudio`):** Real-time callback reads **only** from the lock-free SPSC `ring_buffer`. Zero allocations, mutexes, syscalls, or VM calls.

---

## 3. Unified `VmBackend` Contract

Dispatch automatically by extension (`.p8`/`.p8.png` -> `fake08`, `.tic`/`.tic.png` -> `tic80`), overridable via `--console pico8|tic80`.

```zig
pub const FrameSpec = struct {
    width: u16,        // PICO-8: 128, TIC-80: 240
    height: u16,       // PICO-8: 128, TIC-80: 136
    sample_rate: u32,  // PICO-8: 22050, TIC-80: 44100
    channels: u8,      // 1 or 2
};
```

Each backend implements: `init`, `deinit`, `loadCart(bytes, path)`, `step(input)`, `readRgb24(out_buf)`, `readAudio(out_i16)`, `frameSpec()`, `lastError()`.

### Backend-Specific Rules
- **PICO-8 (`fake-08`):**
  - Always construct a fresh `Vm` on reload (FAKE-08 leaks Lua state across cart loads).
  - Run headless without FAKE-08's built-in BIOS cart browser.
  - Input callbacks fire *inside* `Vm::Step()`—only read pre-latched input; defer quit/reload flags until between frames.
  - Honor live palette mapping (`0x5f10–0x5f1f`, including extended colors 128–143) and `poke(0x5f2c)` stretch/mirror modes.
  - Map `cartdata()` to `$XDG_DATA_HOME/cartty/pico8` (or `--data-dir`).
- **TIC-80 (`v1.4.1`):**
  - Initialize via `tic80_create(44100, TIC80_PIXEL_COLOR_RGBA8888)` (or endian-appropriate format), load cart bytes via `tic80_load`, advance via `tic80_tick` with monotonic host clock callbacks, convert `tic->screen` (crop border if present to 240×136) into `out_buf`, and drain `tic->samples`.
  - Capture `callback.error` and `callback.exit` into deferred flags rather than exiting mid-tick.

---

## 4. Terminal Rendering

### Capability Probing (150 ms timeout)
Probe via `libvaxis` at startup—never branch on `$TERM`:
1. Kitty Graphics (`a=q`), plus local POSIX shm eligibility (non-SSH, non-tmux, Unix).
2. Kitty Keyboard (`CSI ? u`), Synchronized Output (`DEC 2026`), In-Band Resize (`DEC 2048`), Truecolor, and Sixel (`DA1` attr `4`).
3. Automatic mode prefers Kitty Graphics, then OSC 1337 in direct iTerm2 or WezTerm sessions, then quadrants. Sixel requires an explicit backend choice.

### Viewport Geometry
- Read cell `(cols, rows)` and pixel `(xpixel, ypixel)` dimensions from `libvaxis` / `TIOCGWINSZ`.
- Preserve each console's native aspect ratio (`128×128` = 1:1, `240×136` ≈ 16:9) centered in the terminal (reserving 1 bottom row if HUD is enabled).
- `--scale auto|integer|fit`. By default use whole pixels for raster backends when at least 1× fits, otherwise fit. For text use the available cell grid. Recalculate cleanly on resize.

### Backends
- **Kitty (`kitty.zig`):**
  - Reuse fixed image IDs (`i=1`, or ping-pong `i=1`/`i=2`) to avoid GPU texture eviction.
  - Always set `q=2` (quiet mode) so `OK` replies don't flood stdin.
  - Use POSIX `shm_open` (`t=s`) locally on Linux/macOS; fall back to 4096-byte base64 chunks (`t=d`, optional zlib `o=z` over SSH) on remote/Windows.
  - Position with `CUP` on the alt screen. At known, supported pixel sizes, resample to the exact output raster without blending and omit `c=`/`r=` so the terminal does not stretch the result to cell boundaries. Otherwise use the native frame with cell placement.
- **OSC 1337 (`iterm.zig`):** Send a PNG at the cartridge resolution and set its display size in terminal cells. Use `--backend iterm` in editors with inline images enabled.
- **Sixel (`sixel.zig`):** RLE-encoded integer-scaled output using the console's 16/32-color palette directly.
- **Half-Block (`halfblock.zig`):** `▀` (U+2580) cells (FG = top pixel, BG = bottom pixel) rendered via `libvaxis` cell diffing, with nearest-neighbor scaling when the terminal is smaller than native half-block size.
- **Quadrant (`quadrant.zig`):** Sample a 2×2 tile for each cell and choose a solid block glyph with up to two cartridge colors.
- **All backends:** Hash the RGB24 frame (`std.hash.Wyhash`) and emit **0 bytes** on unchanged frames. Assemble each frame + `DEC 2026` begin/end markers into one pre-allocated scratch buffer and flush in minimal `write` calls.

### Teardown Invariant
On every exit path (quit, `SIGINT`, `SIGTERM`, cart error, Zig panic): delete Kitty images (`a=d,d=A,q=2`), pop Kitty Keyboard (`CSI < u`), disable mouse & `DEC 2026`, show cursor, leave alt screen, restore TTY mode, flush stdout.

---

## 5. Input & Audio

### Input
- **Primary:** Kitty Keyboard Protocol (`disambiguate` + `report_events`) for true press/release and simultaneous multi-key chords. Ignore OS `repeat` events (both VMs handle `btnp` repeat internally).
- **Fallback:** When `report_events` is unsupported, use `legacy_hold.zig` (~140 ms decay timer refreshed on repeat) and show a subtle HUD note (`legacy input`).
- **Unified Player 1 Bitmask (`u16`):** Arrows (D-pad); PICO-8 `Z/C/N` (O), `X/V/M` (X), `Enter/P` (pause); TIC-80 `Z/X/A/S` (A/B/X/Y), `Enter` (Return). Optional `--wasd` maps WASD to movement, K/L to the first two actions and TIC-80 U/I to the remaining two. One key must not move and trigger an action at the same time. Player shortcuts: `Ctrl+Q`/`Ctrl+C` quit, `Ctrl+R` reload, `Ctrl+M` mute, `F1` toggle HUD.
- **Mouse:** Map SGR pixel mouse coordinates inside the active viewport to `0..width-1`, `0..height-1` + button state for both PICO-8 devkit (`stat(32–34)`) and TIC-80 `mouse()`.

### Audio
- Initialize `miniaudio` from `vm.frameSpec().sample_rate` (22,050 Hz for PICO-8, 44,100 Hz for TIC-80).
- Lock-free SPSC ring buffer sized for ~100 ms of audio; zero-fill on underrun; drain silently when muted; fall back gracefully to a null sink if `--no-audio` or no audio device exists (e.g., SSH).

---

## 6. CLI, Hot Reload & `phase8` Compatibility

```text
cartty doctor                             Check graphics, input and audio
cartty [options] <cart.p8 | cart.p8.png | cart.tic | cart.tic.png>

  --console <auto|pico8|tic80>             Override console detection
  --backend <auto|kitty|iterm|sixel|quadrant|halfblock|compare>
  --scale <auto|integer|fit>               Optional display override
  --logs -                                 Read log lines from stdin beside the playable cartridge
  --watch                                  Hot-reload on file save (keeps running on script errors)
  --no-audio                               Disable audio output
  --hud / --no-hud                         Toggle bottom status bar
  --data-dir <path>                        Override cartdata persistence directory
  --headless-frames <N>                    Run N frames without TTY (smoke tests / CI)
  --version                                Print cartty, fake-08, TIC-80, libvaxis, miniaudio versions
```

- **Hot reload (`--watch`):** Debounce file changes (~50 ms), recreate VM cleanly, flush audio ring buffer. If the reloaded cart fails to compile/run, display the error in the terminal and keep watching rather than exiting.
- **Exit codes:** `0` clean exit, `1` CLI/IO error, `2` cart error (non-watch), `3` TTY init failure.

---

## 7. Automated Verification (`zig build test`)

1. **Unit tests (with `std.testing.allocator` leak checks):** Ring buffer wrap/underrun, viewport aspect math for `128×128` and `240×136` across `80×24` / `128×64` / `240×80` / `xpixel=0`, Sixel/half-block golden outputs, legacy hold decay.
2. **Headless VM smoke tests:** Run bundled minimal `.p8` and `.tic` test carts for 60 frames via `--headless-frames`; assert framebuffer mutation, non-zero audio output, and zero leaks across reload cycles.
3. **`libghostty-vt` 1.0.2 integration harness (`tests/vt_harness_test.zig`):**
   - Feed renderer output into `GhosttyTerminal` (`ghostty_terminal_vt_write`); assert alt-screen, `DEC 2026`, Kitty Keyboard flags, centered half-block cells, fixed-ID `q=2` Kitty frames, 0-byte duplicate-frame skips, and clean teardown.
   - Encode simultaneous Kitty press/release sequences (`Right` + `Z`) via `GhosttyKeyEncoder`, feed them into `libvaxis` + `input/mapper.zig`, and assert exact bitmask `0 -> 1 -> 0` transitions.

### Definition of Done
- `zig build` (Debug & ReleaseFast) produces one static native binary with both PICO-8 and TIC-80 enabled.
- `zig build test` (including `libghostty-vt` harness) passes with zero memory leaks.
- Real `.p8` and `.tic` carts run at 60 FPS with audio and simultaneous multi-key input in Ghostty 1.4+ / Kitty, and fall back cleanly to `--backend halfblock --no-audio` in an 80×24 pane.
