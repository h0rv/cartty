const std = @import("std");
pub const Status = struct {
    fps: u16,
    console: []const u8,
    backend: []const u8,
    legacy_input: bool = false,
    message: []const u8 = "",
};
/// Build Options.status in caller storage. Truncate long error messages.
pub fn format(buf: []u8, status: Status) []const u8 {
    var out = std.Io.Writer.fixed(buf);
    out.print("{s} | {s} | {d} FPS{s}", .{ status.console, status.backend, status.fps, if (status.legacy_input) " | legacy input" else "" }) catch return out.buffered();
    if (status.message.len != 0) {
        out.writeAll(" | ") catch return out.buffered();
        out.writeAll(status.message[0..@min(status.message.len, buf.len - out.end)]) catch unreachable;
    }
    return out.buffered();
}

/// Status and cart errors are untrusted. Use printable ASCII only; never emit controls.
pub fn encode(out: *std.Io.Writer, row: u16, col: u16, cols: u16, text: []const u8) !void {
    if (cols == 0) return;
    try out.print("\x1b[{d};{d}H\x1b[0m\x1b[{d}X", .{ row + 1, col + 1, cols });
    for (text[0..@min(cols, text.len)]) |c| try out.writeByte(if (c >= 32 and c < 127) c else '?');
}

test "HUD clips and neutralizes controls in cart errors" {
    var text: [80]u8 = undefined;
    const status = format(&text, .{ .fps = 60, .console = "TIC", .backend = "kitty", .legacy_input = true, .message = "\x1b[2J" });
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try encode(&out, 23, 0, 38, status);
    try std.testing.expectEqualStrings("\x1b[24;1H\x1b[0m\x1b[38XTIC | kitty | 60 FPS | legacy input | ", out.buffered());
    out.end = 0;
    try encode(&out, 0, 0, 3, "\x1b[2J");
    try std.testing.expect(std.mem.endsWith(u8, out.buffered(), "?[2"));
}
