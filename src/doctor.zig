const std = @import("std");
const Terminal = @import("terminal.zig").Terminal;
const render = @import("render/renderer.zig");
const Sink = @import("audio/sink.zig").Sink;
const specFor = @import("vm/backend.zig").specFor;

pub fn run(init: std.process.Init) !void {
    // Buffer the report in memory until the alternate screen and raw mode are gone.
    var buf: [2048]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try out.writeAll(@import("versions").summary);
    try terminalReport(init, &out);
    try out.writeAll(if (Sink.available(specFor(.tic80)))
        "Audio: default output available (playback not started)\n"
    else
        "Audio: default output unavailable. Check your output device or use --no-audio.\n");
    try std.Io.File.stdout().writeStreamingAll(init.io, out.buffered());
}

fn terminalReport(init: std.process.Init, out: *std.Io.Writer) !void {
    if (!(std.Io.File.stdin().isTty(init.io) catch false) or !(std.Io.File.stdout().isTty(init.io) catch false)) {
        return out.writeAll("Terminal: no TTY. Run cartty doctor without redirection to check display, graphics, keyboard and mouse.\n");
    }
    var term: Terminal = undefined;
    term.init(init.io, init.environ_map) catch |err| {
        return out.print("Terminal: probe failed ({s}). Try running directly in a terminal.\n", .{@errorName(err)});
    };
    defer term.deinit();

    const size = term.size;
    try out.print("Display: {d}x{d} cells", .{ size.cols, size.rows });
    if (size.xpixel != 0 and size.ypixel != 0)
        try out.print(", {d}x{d} pixels\n", .{ size.xpixel, size.ypixel })
    else
        try out.writeAll(", pixel size unknown\n");

    const backend = render.selectBackend(term.renderCaps(), .auto);
    try out.print("Graphics (auto): {s}\nKitty: {s}, shared memory: {s}, Sixel: {s}, iTerm (inferred): {s}\n", .{
        @tagName(backend), yesNo(term.caps.kitty_graphics), yesNo(term.caps.local_shm), yesNo(term.caps.sixel), yesNo(term.caps.iterm),
    });
    if (backend == .quadrant and std.mem.eql(u8, init.environ_map.get("TERM_PROGRAM") orelse "", "vscode"))
        try out.writeAll("For inline images, enable terminal.integrated.enableImages and use --backend iterm.\n");
    if (backend == .quadrant and term.caps.sixel)
        try out.writeAll("Try --backend sixel for pixel graphics.\n")
    else if (backend != .quadrant)
        try out.writeAll("If images do not appear, try --backend quadrant.\n");

    const windows = @import("builtin").target.os.tag == .windows;
    try out.writeAll(if (windows) "Keyboard: native Windows events\n" else if (term.legacyInput())
        "Keyboard: legacy (estimated releases). Try a terminal with Kitty keyboard support for held keys.\n"
    else
        "Keyboard: Kitty protocol with key releases\n");
    try out.writeAll(if (windows) "Mouse: native Windows cells\n" else if (term.caps.pixel_mouse) "Mouse: SGR pixels\n" else "Mouse: SGR cells\n");
}

fn yesNo(value: bool) []const u8 {
    return if (value) "yes" else "no";
}
