const std = @import("std");
const Viewport = @import("geometry.zig").Viewport;
const nearest_neighbor = @import("nearest_neighbor.zig");
pub const max_width = 240;
pub const max_height = 136;
const Color = [3]u8;
const Palette = struct {
    colors: [32]Color = undefined,
    len: usize = 0,
    fn index(p: *Palette, c: Color) u8 {
        var best: u8 = 0;
        var nearest: u32 = std.math.maxInt(u32);
        for (p.colors[0..p.len], 0..) |item, i| {
            if (std.mem.eql(u8, &item, &c)) return @intCast(i);
            if (p.len < 32) continue;
            var dist: u32 = 0;
            for (item, c) |a, b| {
                const d = @as(i32, a) - b;
                dist += @intCast(d * d);
            }
            if (dist < nearest) {
                nearest = dist;
                best = @intCast(i);
            }
        }
        if (p.len == 32) return best;
        p.colors[p.len] = c;
        p.len += 1;
        return @intCast(p.len - 1);
    }
};
fn run(out: *std.Io.Writer, mask: u8, length: u32) !void {
    var n = length;
    while (n != 0) {
        const k = @min(n, 255);
        const c = 63 + mask;
        if (k > 3) try out.print("!{d}{c}", .{ k, c }) else try out.splatByteAll(c, k);
        n -= k;
    }
}
pub fn encode(out: *std.Io.Writer, v: Viewport, w: u16, h: u16, rgb: []const u8) !void {
    var p: Palette = .{};
    var pixels: [max_width * max_height]u8 = undefined;
    const count = @as(usize, w) * h;
    for (pixels[0..count], 0..) |*idx, i| idx.* = p.index(rgb[3 * i ..][0..3].*);
    try out.print("\x1b[{d};{d}H\x1bP0;0;0q\"1;1;{d};{d}", .{ v.row + 1, v.col + 1, v.width, v.height });
    for (p.colors[0..p.len], 0..) |c, i| try out.print("#{d};2;{d};{d};{d}", .{ i, pct(c[0]), pct(c[1]), pct(c[2]) });
    // Compute run widths once, independent of the number of bands or colors.
    var widths: [max_width]u32 = undefined;
    var edge: u32 = 0;
    for (widths[0..w], 1..) |*width, count_x| {
        const next = nearest_neighbor.destinationEdge(count_x, w, v.width);
        width.* = next - edge;
        edge = next;
    }
    var y: u32 = 0;
    while (y < v.height) : (y += 6) {
        if (y != 0) try out.writeByte('-');
        var masks: [32][max_width]u8 = @splat(@splat(0));
        var active: u32 = 0;
        for (0..@min(6, v.height - y)) |bit| {
            const sy = nearest_neighbor.sourcePixel(y + bit, h, v.height);
            for (pixels[sy * w ..][0..w], 0..) |color, x| {
                masks[color][x] |= @as(u8, 1) << @intCast(bit);
                active |= @as(u32, 1) << @intCast(color);
            }
        }
        var first = true;
        while (active != 0) {
            const color = @ctz(active);
            active &= active - 1;
            if (!first) try out.writeByte('$');
            first = false;
            try out.print("#{d}", .{color});
            var last: u8 = 0;
            var length: u32 = 0;
            for (masks[color][0..w], widths[0..w]) |mask, n| {
                if (n == 0) continue;
                if (last != mask) {
                    try run(out, last, length);
                    length = 0;
                    last = mask;
                }
                length += n;
            }
            if (last != 0) try run(out, last, length);
        }
    }
    try out.writeAll("\x1b\\");
}
fn pct(c: u8) u16 {
    return (@as(u16, c) * 100 + 127) / 255;
}
test "sixel downscaling samples pixel centers on both axes" {
    const black: Color = @splat(0);
    const red: Color = .{ 255, 0, 0 };
    const pixels = [_]Color{ black, black, black, black, black, black, black, red };
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try encode(&out, .{ .width = 2, .height = 1 }, 4, 2, std.mem.asBytes(&pixels));
    try std.testing.expectEqualStrings("\x1b[1;1H\x1bP0;0;0q\"1;1;2;1#0;2;0;0;0#1;2;100;0;0#0@$#1?@\x1b\\", out.buffered());
}

test "two sixel planes use palette colors, repeat and carriage return" {
    var buf: [200]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try encode(&out, .{ .width = 8, .height = 2 }, 2, 1, &.{ 255, 0, 0, 0, 0, 255 });
    try std.testing.expectEqualStrings("\x1b[1;1H\x1bP0;0;0q\"1;1;8;2#0;2;100;0;0#1;2;0;0;100#0!4B$#1!4?!4B\x1b\\", out.buffered());
}
