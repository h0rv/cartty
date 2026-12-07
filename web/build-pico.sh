#!/usr/bin/env bash
# Run with Emscripten on PATH, e.g. mise exec emsdk@6.0.13 -- web/build-pico.sh
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
build=$(mktemp -d "${TMPDIR:-/tmp}/cartty-web-pico.XXXXXXXX")
trap 'rm -rf "$build"' EXIT
out=${1:-"$root/site/play"}
# Use the same pinned sources, host and C++ dialect as the native library.
# z8lua uses C++ exceptions for protected Lua calls, including syntax errors.
flags=(-Oz -flto -fwasm-exceptions)
emcmake cmake -S "$root/src/vm/pico" -B "$build" -DCMAKE_BUILD_TYPE=MinSizeRel \
    "-DCMAKE_CXX_FLAGS_MINSIZEREL=${flags[*]} -DNDEBUG"
cmake --build "$build" --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-6}"
em++ "${flags[@]}" "$build/libcartty_pico.a" --no-entry \
    -sMODULARIZE=1 -sEXPORT_ES6=1 -sENVIRONMENT=web,worker -sALLOW_MEMORY_GROWTH=1 \
    -sMALLOC=emmalloc -sFORCE_FILESYSTEM=1 \
    '-sEXPORTED_RUNTIME_METHODS=cwrap,FS,HEAPU8,HEAP16' \
    '-sEXPORTED_FUNCTIONS=_cartty_pico_create,_cartty_pico_load,_cartty_pico_step,_cartty_pico_rgb,_cartty_pico_audio,_cartty_pico_error,_cartty_pico_destroy,_malloc,_free' \
    -o "$build/pico.mjs"
mkdir -p "$out"
cp "$build/pico.wasm" "$build/pico.mjs" "$out/"
for file in "$out/pico.mjs" "$out/pico.wasm"; do
    printf '%s gzip bytes: ' "${file##*/}"
    gzip -9nc "$file" | wc -c
done
