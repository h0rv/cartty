#!/bin/sh
# Usage: tests/smoke.sh [path/to/cartty]
set -eu
here=$(CDPATH='' cd "$(dirname "$0")" && pwd)
bin=${1:-"$here/../zig-out/bin/cartty"}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/cartty-smoke.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

run() {
    expected=$1
    shift
    status=0
    "$bin" "$@" </dev/null >"$tmp/log" 2>&1 || status=$?
    if [ "$status" -ne "$expected" ]; then
        printf 'expected exit %s, got %s: %s\n' "$expected" "$status" "$*" >&2
        cat "$tmp/log" >&2
        exit 1
    fi
}

check_frames() {
    run 0 --headless-frames 60 --no-audio "$@"
    # A silent VM or a fixed black frame must not pass just by exiting cleanly.
    awk '{sub(/\r$/, ""); for(i=1;i<=NF;i++) {
        if ($i == "frames=60") frames=1
        if ($i ~ /^changed_frames=[0-9]+$/ && substr($i,16)+0 > 1) video=1
        if ($i ~ /^nonzero_samples=[1-9][0-9]*$/) audio=1
    }} END {exit !(frames && video && audio)}' "$tmp/log" || {
        printf 'missing frame changes or PCM in 60-frame summary: %s\n' "$*" >&2
        cat "$tmp/log" >&2
        exit 1
    }
}

run 0 --version
grep -iq cartty "$tmp/log" || { printf 'missing cartty version\n' >&2; exit 1; }
check_frames "$here/fixtures/pulse.p8"
check_frames "$here/fixtures/pulse.tic"
cp "$here/fixtures/pulse.p8" "$tmp/untyped"
check_frames --console pico8 "$tmp/untyped"

# Animate only if consecutive word writes preserve both coordinates and the
# rounded quarter-turn lookup returns the exact PICO-8 sine value.
cat >"$tmp/coordinates.p8" <<'CART'
pico-8 cartridge // http://www.pico-8.com
version 42
__lua__
t=0
function _init()
 poke(0x4301,9)
 print("\^!4300A")
 palette_ok=peek(0x4300)==65 and peek(0x4301)==9
end
function _draw()
 poke4(0,12.5,76.25,-3)
 poke2(16,1234,5678)
 if palette_ok and $0==12.5 and $4==76.25 and $8==-3 and peek2(16)==1234 and peek2(18)==5678 and sin(0.25)==-1 then t=1-t end
 cls(t)
end
CART
for cart in "$tmp/coordinates.p8" "$here/fixtures/numeric-api.p8"; do
    run 0 --headless-frames 10 "$cart"
    grep -Eq 'changed_frames=([2-9]|10) ' "$tmp/log" || {
        printf 'numeric regression: %s\n' "$cart" >&2
        exit 1
    }
done

# Write both ends of the 64-slot PICO-8 save area, then read them back
# from a fresh process and a differently named cartridge with the same ID.
cat >"$tmp/writer.p8" <<'CART'
pico-8 cartridge // http://www.pico-8.com
version 42
__lua__
function _init()
 cartdata('cartty_roundtrip')
 dset(0,12.5)
 dset(63,-7)
end
CART
cat >"$tmp/reader.p8" <<'CART'
pico-8 cartridge // http://www.pico-8.com
version 42
__lua__
function _init()
 cartdata('cartty_roundtrip')
 saved=dget(0)==12.5 and dget(63)==-7
 t=0
end
function _draw()
 if saved then t=(t+1)%2 end
 cls(t)
end
CART
run 0 --data-dir "$tmp/saves" --headless-frames 1 "$tmp/writer.p8"
run 0 --data-dir "$tmp/saves" --headless-frames 10 "$tmp/reader.p8"
grep -Eq 'changed_frames=([2-9]|10) ' "$tmp/log"
run 0 --data-dir "$tmp/empty" --headless-frames 10 "$tmp/reader.p8"
grep -q 'changed_frames=1 ' "$tmp/log"

# One TIC code chunk. A fresh save exits on frame one; a restored save runs on.
code='-- saveid: cartty_roundtrip
function TIC() if pmem(255)==0 then pmem(255,1234) exit() else assert(pmem(255)==1234) end end'
size=$(printf '%03o' "${#code}")
printf '%b%s' "\005\\$size\000\000" "$code" >"$tmp/save.tic"
run 0 --data-dir "$tmp/saves" --headless-frames 3 "$tmp/save.tic"
grep -q '^frames=1 ' "$tmp/log"
run 0 --data-dir "$tmp/saves" --headless-frames 3 "$tmp/save.tic"
grep -q '^frames=3 ' "$tmp/log"
run 0 --data-dir "$tmp/empty" --headless-frames 3 "$tmp/save.tic"
grep -q '^frames=1 ' "$tmp/log"

run 1 --headless-frames 60
run 1 --headless-frames invalid "$here/fixtures/pulse.tic"
run 1 --headless-frames 1 --console unknown "$here/fixtures/pulse.tic"
run 1 --headless-frames 1 "$tmp/missing.p8"
printf 'pico-8 cartridge // http://www.pico-8.com\nversion 42\n__lua__\nfunction ???\n' >"$tmp/invalid.p8"
run 2 --headless-frames 1 "$tmp/invalid.p8"
printf 'cartty smoke tests passed\n'
