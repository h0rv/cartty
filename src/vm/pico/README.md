# PICO-8 native backend

In the root Zig build, call `@import("src/vm/pico/build.zig").link(b, mod)` with the module that calls the C API. Set the target and optimization mode on that module. The helper builds and links `cartty_pico` as a static archive using Zig's C++ compiler. CMake is not needed for the Zig build.

For a CMake project, use `add_subdirectory(src/vm/pico)` and `target_link_libraries(player PRIVATE cartty_pico)`.

Use `fake08_bridge.h` for the C ABI. Create the handle once and call `cartty_pico_load` for each new cartridge. The loader copies the bytes and uses the path for relative includes. A successful load returns `1`. Call `cartty_pico_step` at 60 Hz and check `cartty_pico_error` after each step. All VM calls belong on the main thread.

Read the frame into a 49,152 byte RGB24 buffer. Each step also produces one frame of signed 16 bit mono PCM at 22,050 Hz. `cartty_pico_audio` drains up to the requested sample count. Any unread samples are replaced on the next step. Copy samples into the player's ring buffer rather than calling the VM from the audio thread.

To run the standalone smoke test from the repository root:

```sh
cmake -S src/vm/pico -B /tmp/cartty-pico -DCARTTY_PICO_TEST=ON
cmake --build /tmp/cartty-pico --parallel
ctest --test-dir /tmp/cartty-pico --output-on-failure
```
