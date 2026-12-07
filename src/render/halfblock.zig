const std = @import("std");
const Viewport = @import("geometry.zig").Viewport;
const sourcePixel = @import("nearest_neighbor.zig").sourcePixel;
const Cell = @import("vaxis").Cell;

fn sample(rgb: []const u8, top: usize, bottom: usize) Cell {
    return .{
        .char = .{ .grapheme = "▀", .width = 1 },
        .style = .{ .fg = .{ .rgb = rgb[top..][0..3].* }, .bg = .{ .rgb = rgb[bottom..][0..3].* } },
    };
}

/// Previous native pixels are enough to diff the sampled cells; no terminal-sized grid.
pub fn encode(out: *std.Io.Writer, v: Viewport, w: u16, h: u16, rgb: []const u8, previous: ?[]const u8) !void {
    var ink: ?Cell.Style = null;
    for (0..v.rows) |row| {
        const subrows = 2 * @as(u32, v.rows);
        const top = sourcePixel(2 * row, h, subrows);
        const bottom = sourcePixel(2 * row + 1, h, subrows);
        // Most rows in a moving-sprite frame are unchanged. Compare the two
        // source scanlines in bulk before building any cells or scaling x.
        if (previous) |old| {
            const stride = @as(usize, w) * 3;
            const a = top * stride;
            const b = bottom * stride;
            if (std.mem.eql(u8, rgb[a..][0..stride], old[a..][0..stride]) and
                (a == b or std.mem.eql(u8, rgb[b..][0..stride], old[b..][0..stride]))) continue;
        }
        var contiguous = false;
        for (0..v.cols) |col| {
            const x = sourcePixel(col, w, v.cols);
            const a = (top * w + x) * 3;
            const b = (bottom * w + x) * 3;
            const cell = sample(rgb, a, b);
            if (previous) |old| {
                // All cells have the same glyph, width and link. Style is the
                // only varying part of vaxis's InternalCell.eql comparison.
                if (cell.style.eql(sample(old, a, b).style)) {
                    contiguous = false;
                    continue;
                }
            }
            if (!contiguous) try out.print("\x1b[{d};{d}H", .{ v.row + row + 1, v.col + col + 1 });
            if (ink == null or !cell.style.eql(ink.?)) {
                const fg = cell.style.fg.rgb;
                const bg = cell.style.bg.rgb;
                if (ink != null and std.mem.eql(u8, &ink.?.fg.rgb, &fg)) {
                    try out.print("\x1b[48;2;{d};{d};{d}m", .{ bg[0], bg[1], bg[2] });
                } else if (ink != null and std.mem.eql(u8, &ink.?.bg.rgb, &bg)) {
                    try out.print("\x1b[38;2;{d};{d};{d}m", .{ fg[0], fg[1], fg[2] });
                } else {
                    try out.print("\x1b[38;2;{d};{d};{d};48;2;{d};{d};{d}m", .{ fg[0], fg[1], fg[2], bg[0], bg[1], bg[2] });
                }
                ink = cell.style;
            }
            try out.writeAll(cell.char.grapheme);
            contiguous = true;
        }
    }
    if (ink != null) try out.writeAll("\x1b[0m");
}
test "half-block encodes top and bottom truecolors and skips clean cells" {
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    const v: Viewport = .{ .col = 2, .row = 1, .cols = 1, .rows = 1 };
    const rgb = &[_]u8{ 255, 0, 0, 0, 0, 255 };
    try encode(&out, v, 1, 2, rgb, null);
    try std.testing.expectEqualStrings("\x1b[2;3H\x1b[38;2;255;0;0;48;2;0;0;255m▀\x1b[0m", out.buffered());
    out.end = 0;
    try encode(&out, v, 1, 2, rgb, rgb);
    try std.testing.expectEqual(@as(usize, 0), out.end);
}

test "downscaled half-block diffs use the centers of both halves" {
    const old: [4][3][3]u8 = @splat(@splat(@splat(0)));
    var rgb = old;
    rgb[1][1] = .{ 1, 2, 3 };
    rgb[3][1] = .{ 4, 5, 6 };
    var buf: [80]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try encode(&out, .{ .cols = 1, .rows = 1 }, 3, 4, std.mem.asBytes(&rgb), std.mem.asBytes(&old));
    try std.testing.expectEqualStrings("\x1b[1;1H\x1b[38;2;1;2;3;48;2;4;5;6m▀\x1b[0m", out.buffered());
}

test "neighboring blocks only set the color that changes" {
    const rgb = [_]u8{ 1, 2, 3, 5, 6, 7, 5, 6, 7, 8, 9, 0, 8, 9, 0, 1, 2, 3 };
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try encode(&out, .{ .cols = 3, .rows = 1 }, 3, 2, &rgb, null);
    try std.testing.expectEqualStrings("\x1b[1;1H\x1b[38;2;1;2;3;48;2;8;9;0m▀\x1b[38;2;5;6;7m▀\x1b[48;2;1;2;3m▀\x1b[0m", out.buffered());
}

test "a change to either half repaints only that cell" {
    const old: [18]u8 = @splat(0);
    var rgb = old;
    rgb[0] = 7; // First column, top red channel.
    rgb[17] = 9; // Third column, bottom blue channel.
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try encode(&out, .{ .cols = 3, .rows = 1 }, 3, 2, &rgb, &old);
    try std.testing.expectEqualStrings(
        "\x1b[1;1H\x1b[38;2;7;0;0;48;2;0;0;0m▀" ++
            "\x1b[1;3H\x1b[38;2;0;0;0;48;2;0;0;9m▀\x1b[0m",
        out.buffered(),
    );
}
