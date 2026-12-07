# TIC-80 backend

From the repository root, run:

```sh
git submodule update --init --depth 1 -- deps/tic80
git -C deps/tic80 submodule update --init --depth 1 --jobs 8 -- \
  vendor/blip-buf vendor/giflib vendor/libpng vendor/zlib vendor/lua vendor/lpeg \
  vendor/moonscript vendor/yuescript vendor/quickjs vendor/wren vendor/wasm3 \
  vendor/dirent vendor/dlfcn
cmake -S src/vm/tic -B /tmp/cartty-tic -DCMAKE_BUILD_TYPE=Release -DCARTTY_TIC_TESTS=ON
cmake --build /tmp/cartty-tic --config Release --parallel
ctest --test-dir /tmp/cartty-tic -C Release --output-on-failure
```

The fetch step checks out `nesbox/TIC-80` v1.4.1 and initializes only the vendor directories needed for this build. CMake does not fetch code during compilation.

For Zig or another native linker, build the `cartty_tic_full` target and link `libcartty_tic_full.a` from the build directory. With MSVC the name is `cartty_tic_full.lib`. Multi-configuration generators put the archive under the configuration name. Use a C++ runtime compatible with the compiler that built YueScript. On Linux also link `m`, `dl`, and pthreads. You do not need SDL, a window system, or an audio device. To embed the target in a CMake project instead, use `add_subdirectory(src/vm/tic)` and `target_link_libraries(player PRIVATE cartty_tic)`.

For a cross build, configure CMake with a toolchain for the target and `-DCARTTY_ZIG_ARCHIVE=ON`. Build `cartty_tic_full`, then pass the resulting archive to Zig. For example:

```sh
zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseFast \
  -Dtic80-archive=/absolute/path/to/libcartty_tic_full.a
```

The default build includes Lua, Fennel, MoonScript, YueScript, QuickJS, Wren, and WASM. Use a fresh build directory with `-DCARTTY_TIC_CORE_LANGS=OFF` for Lua only. You can override each language with `-DBUILD_WITH_LUA`, `-DBUILD_WITH_FENNEL`, `-DBUILD_WITH_MOON`, `-DBUILD_WITH_YUE`, `-DBUILD_WITH_JS`, `-DBUILD_WITH_WREN`, or `-DBUILD_WITH_WASM`, followed by `=ON` or `=OFF`.

## Call sequence

Include `bridge.h`. Keep all calls on the main thread. Use one active game at a time because some upstream runtimes share state.

1. Call `cartty_tic_create(data_dir)` and check for NULL. Pass a save directory to keep `pmem` between sessions. A null or empty path keeps it in memory only. Set the cartridge's `saveid` to keep the same save across edits. Without a `saveid`, cartty identifies the game by its cartridge contents, not its filename.
2. Call `cartty_tic_load(vm, bytes, length, path)`. It returns 1 if the cartridge was accepted. You may release the bytes immediately. The bridge detects `.tic` and `.tic.png` by content and replaces the previous VM on every load. TIC-80 compiles the script on its first tick, not during load.
3. Call `cartty_tic_step(vm, buttons, x, y, mouse)` at 60 Hz. The button bits from 0 through 8 are left, right, up, down, A, B, X, Y, and Return. Mouse bits from 0 through 2 are left, right, and middle. Coordinates refer to the visible 240 by 136 screen.
4. After each tick, check `cartty_tic_error(vm)` for a nonempty string and `cartty_tic_exited(vm)` for a clean exit. Both remain set until reload. Copy error text if you need it after reload or destroy.
5. Call `cartty_tic_rgb(vm, rgb)` with space for 97,920 bytes. Call `cartty_tic_audio(vm, out, capacity)` with space for up to 1,470 interleaved stereo i16 samples at 44,100 Hz. Each audio read consumes the returned number of samples. The next tick replaces any samples you did not read.
6. Call `cartty_tic_destroy(vm)` to release the VM.
