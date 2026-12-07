# Ghostty terminal tests

Run `zig build test` from the project root. To run just this suite with Zig 0.17.1:

```sh
cd deps/ghostty
zig build test --summary all
```

This package pins the commit for `ghostty-org/ghostty` tag `vt-1.0.2`. Its build links the upstream `ghostty-vt-static` library into the test binary. A normal player build does not fetch or link Ghostty. The first test build needs network access to fetch the pinned sources.

The tests in `src/tests/vt_harness_test.zig` pass production renderer output to Ghostty and inspect the resulting screen cells, colors, modes and image data. For input, Ghostty encodes a Right and Z chord with the keyboard flags set by `Terminal.init`. The test passes each event through the vaxis parser and the production mapper.

The test TTY captures output from `Terminal.init` and `Terminal.deinit` without opening the user's terminal. It supplies the capability result that the reader thread normally sets. The tests cover the resulting protocol bytes, not live device probing, OS signal delivery or termios restoration.
