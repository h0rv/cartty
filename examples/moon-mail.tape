# From the repository root: mise run release && vhs examples/moon-mail.tape
# Use a private tmux server and a temporary cart. The recorded commands all
# run in the same shell so the launch and edit remain visible together.
Require tmux
Output "/tmp/cartty-quadrant-workflow.gif"
Set Shell "bash"
Set Width 960
Set Height 1080
Set FontSize 15
Set Padding 8
Set Framerate 20
Set TypingSpeed 28ms
Set Theme { "name": "Gruvbox Material Dark", "background": "#282828", "foreground": "#d4be98", "cursor": "#e2c792", "selectionBackground": "#504945", "black": "#282828", "red": "#ea6962", "green": "#a9b665", "yellow": "#d8a657", "blue": "#7daea3", "magenta": "#d3869b", "cyan": "#89b482", "white": "#d4be98", "brightBlack": "#928374", "brightRed": "#ea6962", "brightGreen": "#a9b665", "brightYellow": "#d8a657", "brightBlue": "#7daea3", "brightMagenta": "#d3869b", "brightCyan": "#89b482", "brightWhite": "#ddc7a1" }
Hide
Type `export PATH="$PWD/zig-out/bin:$PATH"; demo=$(mktemp -d); cp examples/moon-mail.p8 "$demo/"; cd "$demo"`
Enter
Type `export PS1='\[\e[33m\]$\[\e[0m\] '; tmux -S "$demo/socket" -f /dev/null new-session -d -s demo 'bash --noprofile --norc -i'`
Enter
Type `tmux -S "$demo/socket" set -as terminal-features ',*:RGB'; tmux -S "$demo/socket" set -g status off; tmux -S "$demo/socket" set -g pane-active-border-style fg='#a89984'; tmux -S "$demo/socket" attach -t demo`
Enter
Sleep 350ms
Type `tmux split-window -bd -l 80% 'cartty --watch --backend quadrant moon-mail.p8'`
Enter
Sleep 1s
Show
Sleep 900ms
Type `grep moon_radius moon-mail.p8`
Enter
Sleep 750ms
Type `sed -i.bak 's/moon_radius=16/moon_radius=26/' moon-mail.p8`
Sleep 450ms
Enter
Sleep 2500ms
Hide
Ctrl+B
Type "d"
Sleep 300ms
Type `tmux -S "$demo/socket" kill-server; cd /; rm -rf "$demo"`
Enter
