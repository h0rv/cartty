const std = @import("std");
const Viewport = @import("geometry.zig").Viewport;
const sourcePixel = @import("nearest_neighbor.zig").sourcePixel;
const Color = [3]u8;
const Samples = [4]Color;
// Bits in reading order: upper left, upper right, lower left, lower right.
const glyphs = [_][]const u8{ " ", "▘", "▝", "▀", "▖", "▌", "▞", "▛", "▗", "▚", "▐", "▜", "▄", "▙", "▟", "█" };
const Cell = struct { mask: u4, fg: Color, bg: Color };

fn distance(a: Color, b: Color) u32 {
    var d: u32 = 0;
    for (a, b) |x, y| {
        const delta = @as(i32, x) - y;
        d += @intCast(delta * delta);
    }
    return d;
}

fn shape(mask: u4, fg: Color, bg: Color) Cell {
    // Prefer a foreground singleton; for 2+2 use the upper-left color as ink.
    const n = @popCount(mask);
    if (n > 2 or (n == 2 and mask & 1 == 0)) return .{ .mask = ~mask, .fg = bg, .bg = fg };
    return .{ .mask = mask, .fg = fg, .bg = bg };
}

fn choose(p: Samples) Cell {
    const bg = p[0];
    var fg = bg;
    var mask: u4 = 0;
    for (p[1..], 1..) |c, i| {
        if (std.mem.eql(u8, &c, &bg)) continue;
        if (mask != 0 and !std.mem.eql(u8, &c, &fg)) break;
        fg = c;
        mask |= @as(u4, 1) << @intCast(i);
    } else return shape(mask, fg, bg);

    // Keep palette colors. Of the six candidate pairs, choose the first with
    // minimum total squared RGB error when each sample takes its nearer color.
    var d: [4][4]u32 = undefined;
    for (0..4) |i| {
        d[i][i] = 0;
        for (0..i) |j| {
            d[i][j] = distance(p[i], p[j]);
            d[j][i] = d[i][j];
        }
    }
    var best: Cell = undefined;
    var lowest: u32 = std.math.maxInt(u32);
    for (0..3) |i| for (i + 1..4) |j| {
        var cost: u32 = 0;
        mask = 0;
        for (0..4) |k| {
            cost += @min(d[k][i], d[k][j]);
            if (d[k][j] < d[k][i]) mask |= @as(u4, 1) << @intCast(k);
        }
        if (cost < lowest) {
            lowest = cost;
            best = shape(mask, p[j], p[i]);
        }
    };
    return best;
}

fn sample(rgb: []const u8, offsets: [4]usize) Samples {
    var p: Samples = undefined;
    for (&p, offsets) |*c, i| c.* = rgb[i..][0..3].*;
    return p;
}

pub fn encode(out: *std.Io.Writer, v: Viewport, w: u16, h: u16, rgb: []const u8, previous: ?[]const u8) !void {
    var ink: ?Cell = null;
    for (0..v.rows) |row| {
        const subrows = 2 * @as(u32, v.rows);
        const top = sourcePixel(2 * row, h, subrows) * w;
        const bottom = sourcePixel(2 * row + 1, h, subrows) * w;
        if (previous) |old| {
            const stride = @as(usize, w) * 3;
            if (std.mem.eql(u8, rgb[top * 3 ..][0..stride], old[top * 3 ..][0..stride]) and
                (top == bottom or std.mem.eql(u8, rgb[bottom * 3 ..][0..stride], old[bottom * 3 ..][0..stride]))) continue;
        }
        var contiguous = false;
        for (0..v.cols) |col| {
            const subcols = 2 * @as(u32, v.cols);
            const left = sourcePixel(2 * col, w, subcols);
            const right = sourcePixel(2 * col + 1, w, subcols);
            const offsets = [4]usize{ (top + left) * 3, (top + right) * 3, (bottom + left) * 3, (bottom + right) * 3 };
            const p = sample(rgb, offsets);
            const cell = if (previous) |old| blk: {
                const before = sample(old, offsets);
                if (!std.meta.eql(p, before)) {
                    const after = choose(p);
                    if (!std.meta.eql(after, choose(before))) break :blk after;
                }
                contiguous = false;
                continue;
            } else choose(p);
            if (!contiguous) try out.print("\x1b[{d};{d}H", .{ v.row + row + 1, v.col + col + 1 });
            if (ink == null or !std.meta.eql(ink.?.fg, cell.fg) or !std.meta.eql(ink.?.bg, cell.bg)) {
                try out.print("\x1b[38;2;{d};{d};{d};48;2;{d};{d};{d}m", .{ cell.fg[0], cell.fg[1], cell.fg[2], cell.bg[0], cell.bg[1], cell.bg[2] });
                ink = cell;
            }
            try out.writeAll(glyphs[cell.mask]);
            contiguous = true;
        }
    }
    if (ink != null) try out.writeAll("\x1b[0m");
}

test "binary shapes preserve every pixel and use singleton, half and diagonal glyphs" {
    const red: Color = .{ 255, 0, 0 };
    const blue: Color = .{ 0, 0, 255 };
    const cases = [_]struct { p: Samples, glyph: []const u8, fg: Color }{
        .{ .p = .{ blue, blue, blue, blue }, .glyph = " ", .fg = blue },
        .{ .p = .{ blue, red, blue, blue }, .glyph = "▝", .fg = red },
        .{ .p = .{ red, blue, blue, blue }, .glyph = "▘", .fg = red },
        .{ .p = .{ red, blue, red, blue }, .glyph = "▌", .fg = red },
        .{ .p = .{ red, red, blue, blue }, .glyph = "▀", .fg = red },
        .{ .p = .{ red, blue, blue, red }, .glyph = "▚", .fg = red },
    };
    for (cases) |case| {
        const cell = choose(case.p);
        try std.testing.expectEqualStrings(case.glyph, glyphs[cell.mask]);
        try std.testing.expectEqual(case.fg, cell.fg);
        try std.testing.expectEqual(blue, cell.bg);
    }
}

test "downscaled quadrant diffs preserve a diagonal at the sample centers" {
    const old: [5][5]Color = @splat(@splat(@splat(0)));
    var rgb = old;
    rgb[1][1] = .{ 1, 2, 3 };
    rgb[3][3] = .{ 1, 2, 3 };
    var buf: [80]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try encode(&out, .{ .cols = 1, .rows = 1 }, 5, 5, std.mem.asBytes(&rgb), std.mem.asBytes(&old));
    try std.testing.expectEqualStrings("\x1b[1;1H\x1b[38;2;1;2;3;48;2;0;0;0m▚\x1b[0m", out.buffered());
}

test "four-color tile uses nearest palette pair and ignores invisible changes" {
    const p: Samples = .{ .{ 0, 0, 0 }, .{ 3, 0, 0 }, .{ 0, 0, 255 }, .{ 0, 1, 255 } };
    const cell = choose(p);
    try std.testing.expectEqualStrings("▀", glyphs[cell.mask]);
    try std.testing.expectEqual(p[0], cell.fg);
    try std.testing.expectEqual(p[2], cell.bg);
    var changed = p;
    changed[1][0] = 4;
    var buf: [0]u8 = .{};
    var out = std.Io.Writer.fixed(&buf);
    try encode(&out, .{ .rows = 1, .cols = 1 }, 2, 2, std.mem.asBytes(&changed), std.mem.asBytes(&p));
}

test "glyph-only changes skip clean cells and restart the cursor after gaps" {
    const a: Color = .{ 1, 2, 3 };
    const b: Color = .{ 4, 5, 6 };
    const old = [_]Color{ a, a, a, a, a, a, b, b, b, b, b, b };
    const new = [_]Color{ a, b, a, a, a, b, b, a, b, b, a, b };
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try encode(&out, .{ .row = 2, .col = 3, .rows = 1, .cols = 3 }, 6, 2, std.mem.asBytes(&new), std.mem.asBytes(&old));
    try std.testing.expectEqualStrings("\x1b[3;4H\x1b[38;2;1;2;3;48;2;4;5;6m▚\x1b[3;6H▌\x1b[0m", out.buffered());
}
