#!/usr/bin/env bash
# Linux: install kitty, xvfb, xauth, xdotool, ffmpeg, fonts-dejavu-core and Mesa llvmpipe.
# From the repo root, with cartty on PATH: bash tools/capture-moon-mail.sh
set -euo pipefail
if [[ ${1:-} != --record ]]; then
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    cartty --data-dir "$work/data" --headless-frames 160 examples/moon-mail.p8
    cp examples/moon-mail.p8 "$work/"
    env -i HOME="$work" XDG_RUNTIME_DIR="$work" PATH="$PATH" LANG=C.UTF-8 \
        LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe KITTY_DISABLE_WAYLAND=1 \
        xvfb-run -a -s '-screen 0 1088x560x24 -nolisten tcp -dpi 96' \
        bash "$0" --record
    cp "$work/hero.gif" assets/moon-mail-cli.gif
    exit
fi
cd "$HOME"
cat >kitty.conf <<'CONF'
font_family DejaVu Sans Mono
font_size 13
background #282828
foreground #d4be98
cursor #d8a657
color2 #a9b665
color3 #d8a657
active_border_color #665c54
inactive_border_color #665c54
window_border_width 1px
window_padding_width 3
remember_window_size no
initial_window_width 1088
initial_window_height 560
enabled_layouts tall:bias=51
allow_remote_control socket-only
cursor_blink_interval 0
CONF
export HERO_PROMPT='\[\e[32m\]$\[\e[0m\] '
# Keep the actual launch command beside the editing commands after cartty
# enters the alternate screen. The two panes use separate shell histories.
cat >game.bashrc <<'BASH'
PS1=$HERO_PROMPT
HISTFILE=$HOME/game.history
trap 'history -a' DEBUG
BASH
cat >editor.bashrc <<'BASH'
PS1=$HERO_PROMPT
while [[ ! -s "$HOME/game.history" ]]; do sleep .05; done
IFS= read -r started < "$HOME/game.history"
printf '\033[33mRunning\033[0m\n%s\n\n' "$started"
BASH
kitty --config "$HOME/kitty.conf" --listen-on "unix:$HOME/rc" bash --noprofile --rcfile "$HOME/game.bashrc" -i >kitty.log 2>&1 &
terminal=$!
trap 'kill "$terminal" 2>/dev/null || true' EXIT
rc() { kitty @ --to "unix:$HOME/rc" "$@"; }
for ((i=0; i<100; i++)); do rc ls >/dev/null 2>&1 && break; sleep .1; done
rc ls >/dev/null
rc launch --keep-focus --cwd "$HOME" bash --noprofile --rcfile "$HOME/editor.bashrc" -i >/dev/null
xdotool mousemove 1087 559
xdotool windowfocus --sync "$(xdotool search --onlyvisible --class kitty | head -n 1)"
type_command() {
    xdotool type --clearmodifiers --delay 55 -- "$1"
    sleep .35
    xdotool key Return
}
# Start before the launch command. Stop after the edit, independent of typing speed.
mkfifo recorder-input
exec 3<>recorder-input
ffmpeg -stdin -loglevel error -f x11grab -draw_mouse 0 -framerate 20 \
    -video_size 1088x560 -i "$DISPLAY" -c:v ffv1 raw.mkv <&3 &
recorder=$!
sleep .6
type_command 'cartty --watch moon-mail.p8'
sleep 1
rc focus-window --match id:2
type_command "grep 'local moon_radius' moon-mail.p8"
sleep .7
type_command "sed -i 's/radius=16/radius=26/' moon-mail.p8"
sleep .6
type_command "grep 'local moon_radius' moon-mail.p8"
sleep 2.5
printf 'q\n' >&3
wait "$recorder"
exec 3>&-
grep -Fqx 'cartty --watch moon-mail.p8' game.history
rc get-text --match id:2 | grep -Fx 'local moon_radius=26' >/dev/null
# Two passes keep the original game colors without buffering the whole recording.
ffmpeg -nostdin -loglevel error -i raw.mkv -vf palettegen -frames:v 1 palette.png
ffmpeg -nostdin -loglevel error -i raw.mkv -i palette.png -lavfi 'paletteuse=dither=none' -loop 0 hero.gif
