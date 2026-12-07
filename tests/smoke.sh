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

run 1 --headless-frames 60
run 1 --headless-frames invalid "$here/fixtures/pulse.tic"
run 1 --headless-frames 1 --console unknown "$here/fixtures/pulse.tic"
run 1 --headless-frames 1 "$tmp/missing.p8"
printf 'pico-8 cartridge // http://www.pico-8.com\nversion 42\n__lua__\nfunction ???\n' >"$tmp/invalid.p8"
run 2 --headless-frames 1 "$tmp/invalid.p8"
printf 'cartty smoke tests passed\n'
