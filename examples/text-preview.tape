# Set CARTTY_PREVIEW_BACKEND to quadrant or halfblock and pass vhs -o FILE.gif.
Set Shell "bash"
Set Width 320
Set Height 320
Set FontSize 10
Set Padding 0
Set Framerate 20
Set Theme "Builtin Dark"
Hide
Type `./zig-out/bin/cartty --backend "${CARTTY_PREVIEW_BACKEND:?choose quadrant or halfblock}" --no-audio examples/moon-mail.p8`
Enter
Sleep 1s
Show
Sleep 2140ms
Hide
Ctrl+Q
