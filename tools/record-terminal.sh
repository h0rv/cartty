#!/bin/sh
# Record the terminal emulator's displayed pixels, not the cartridge framebuffer.
set -eu
usage() {
    printf '%s\n' 'Usage: record-terminal.sh OUTPUT.mov [SECONDS [X,Y,WIDTH,HEIGHT]]' 'Without a rectangle, drag to select the visible game area. Default: 10 seconds.'
}
case ${1-} in -h|--help) usage; exit 0;; esac
if [ "$#" -lt 1 ] || [ "$#" -gt 3 ]; then usage >&2; exit 2; fi
case $1 in *.mov) ;; *) echo 'Choose a .mov output file.' >&2; exit 2;; esac
case $1 in /*) output=$1;; *) output=$PWD/$1;; esac
seconds=${2-10}
case $seconds in ''|*[!0-9]*) echo 'Duration must be a positive integer.' >&2; exit 2;; esac
if ! [ "$seconds" -gt 0 ]; then echo 'Duration must be positive.' >&2; exit 2; fi
if [ -e "$output" ] || [ -L "$output" ]; then echo "File already exists: $output" >&2; exit 1; fi
if [ "$(uname -s)" != Darwin ]; then echo 'This recorder needs macOS. On other systems use a window capture tool such as OBS.' >&2; exit 1; fi
set -- "${3-}"
if [ -n "$1" ]; then
    if ! printf '%s\n' "$1" | grep -Eq '^-?[0-9]+,-?[0-9]+,[1-9][0-9]*,[1-9][0-9]*$'; then echo 'Expected X,Y,WIDTH,HEIGHT.' >&2; exit 2; fi
    set -- "-R$1"
else
    echo 'Drag over the game in the other window. Keep it visible while recording.' >&2
    set -- -i
fi
screencapture -x -v "-V$seconds" "$@" "$output"
if [ ! -s "$output" ]; then echo 'No video saved. Check Screen Recording permission or try the selection again.' >&2; exit 1; fi
printf 'Saved %s\n' "$output"
