#!/usr/bin/env bash
# Build the optional Lua-only TIC backend. Run inside an Emscripten environment:
#   mise exec emsdk@6.0.13 -- bash web/build-tic.sh [output-directory]
set -euo pipefail
web=$(cd "$(dirname "$0")" && pwd)
out=${1:-$web/../site/play}
mkdir -p "$out"
build=$(mktemp -d "${TMPDIR:-/tmp}/cartty-tic.XXXXXXXX")
trap 'rm -rf "$build"' EXIT
emcmake cmake -S "$web/../src/vm/tic" -B "$build" -G Ninja \
  -DCMAKE_BUILD_TYPE=MinSizeRel -DCARTTY_TIC_CORE_LANGS=OFF \
  -DCMAKE_C_FLAGS_MINSIZEREL='-Oz -DNDEBUG -flto -sSUPPORT_LONGJMP=wasm' \
  -DCMAKE_CXX_FLAGS_MINSIZEREL='-Oz -DNDEBUG -flto -fwasm-exceptions'
cmake --build "$build" --target cartty_tic_full
em++ "$build/libcartty_tic_full.a" -o "$out/tic.mjs" --no-entry \
  -Oz -flto -fwasm-exceptions -sSUPPORT_LONGJMP=wasm -sMODULARIZE=1 \
  -sENVIRONMENT=web,worker -sALLOW_MEMORY_GROWTH=1 \
  -sMALLOC=emmalloc -sEXPORTED_RUNTIME_METHODS=cwrap,FS,HEAPU8,HEAP16 \
  -sEXPORTED_FUNCTIONS=_malloc,_free,_cartty_tic_create,_cartty_tic_load,_cartty_tic_step,_cartty_tic_rgb,_cartty_tic_audio,_cartty_tic_exited,_cartty_tic_error,_cartty_tic_destroy
