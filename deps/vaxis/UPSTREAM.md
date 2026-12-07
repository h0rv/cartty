# Source

This is the Zig package from [rockorager/libvaxis](https://github.com/rockorager/libvaxis/tree/32ba2b82eda9bc221decf0c209e2e0ce8215bd5e) at commit `32ba2b82eda9bc221decf0c209e2e0ce8215bd5e`. Its `build.zig.zon` declares version `0.6.0` and pins `uucode`. `LICENSE` contains the upstream license.

# Local changes

`src/Parser.zig` exposes complete reply bytes before it reuses its input buffer. Cartty reads the DA1 attributes and private mode reports there. `src/Key.zig` preserves the Kitty repeat flag. The parser also rejects malformed mouse and mode reports before converting or slicing them.

`src/tty.zig` exposes `restoreMode` so a panic can restore the console without joining the input thread. On normal exit it restores the previous resize signal handler. It closes the descriptor it opened on macOS and leaves borrowed Windows standard handles open.
