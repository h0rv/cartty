pub const Size = struct { cols: u16, rows: u16, xpixel: u16 = 0, ypixel: u16 = 0 };
/// Renderer-owned area, measured in zero-based terminal cells.
pub const Region = struct {
    col: u16 = 0,
    row: u16 = 0,
    cols: u16,
    rows: u16,

    pub fn full(size: Size) Region {
        return .{ .cols = size.cols, .rows = size.rows };
    }

    pub fn clipped(rect: Region, size: Size) Region {
        return .{ .col = @min(rect.col, size.cols), .row = @min(rect.row, size.rows), .cols = @min(rect.cols, size.cols -| rect.col), .rows = @min(rect.rows, size.rows -| rect.row) };
    }
};

/// Absolute pixel edge of a cell, using the same fallback as viewport().
pub fn pixelEdge(cell: u16, cells: u16, pixels: u16, fallback: u16) u32 {
    if (pixels == 0) return @as(u32, cell) * fallback;
    return @as(u32, pixels) * cell / @max(1, cells);
}

pub const Scale = enum { auto, integer, fit };

/// Raster protocols can preserve whole cartridge pixels. Text backends need
/// all available cells to avoid losing detail when sampling the framebuffer.
pub fn preferredScale(requested: Scale, text: bool) Scale {
    return if (requested != .auto) requested else if (text) .fit else .integer;
}
/// Cell and pixel rectangles. Both origins are zero-based, at the CUP cell.
pub const Viewport = struct {
    col: u16 = 0,
    row: u16 = 0,
    cols: u16 = 0,
    rows: u16 = 0,
    x: u32 = 0,
    y: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
};

pub fn viewport(size: Size, w: u16, h: u16, scale: Scale, hud: bool) Viewport {
    const rows = size.rows -| @intFromBool(hud);
    if (size.cols == 0 or rows == 0 or w == 0 or h == 0) return .{};
    const known = size.xpixel != 0 and size.ypixel != 0;
    const pw: u64 = if (known) size.xpixel else @as(u64, size.cols) * 8;
    const ph: u64 = if (known) size.ypixel else @as(u64, size.rows) * 16;
    const avail = @max(1, ph * rows / size.rows);
    const factor = @min(pw / w, avail / h);
    const width = if (scale == .integer and factor > 0) factor * w else @max(1, @min(pw, avail * w / h));
    const height = if (scale == .integer and factor > 0) factor * h else @max(1, @min(avail, pw * h / w));
    const cols: u16 = @intCast(@max(1, width * size.cols / pw));
    const used: u16 = @intCast(@min(rows, @max(1, height * size.rows / ph)));
    // Center the pixel rectangle, then snap its origin down to a CUP cell.
    const col: u16 = @intCast((pw - width) * size.cols / (2 * pw));
    const row: u16 = @intCast((avail - height) * size.rows / (2 * ph));
    return .{ .col = col, .row = row, .cols = cols, .rows = used, .x = @intCast(pw * col / size.cols), .y = @intCast(ph * row / size.rows), .width = @intCast(width), .height = @intCast(height) };
}

test "automatic scaling selects by display medium and respects overrides" {
    const t = @import("std").testing;
    try t.expectEqual(Scale.integer, preferredScale(.auto, false));
    try t.expectEqual(Scale.fit, preferredScale(.auto, true));
    try t.expectEqual(Scale.integer, preferredScale(.integer, true));
    try t.expectEqual(Scale.fit, preferredScale(.fit, false));
}

test "integer and fit preserve native ratios across terminal sizes" {
    const t = @import("std").testing;
    for ([_]Size{ .{ .cols = 80, .rows = 24 }, .{ .cols = 128, .rows = 64, .xpixel = 1024, .ypixel = 1024 }, .{ .cols = 240, .rows = 80, .xpixel = 1920, .ypixel = 1280 }, .{ .cols = 80, .rows = 24, .xpixel = 120, .ypixel = 70 } }) |s| {
        for ([_][2]u16{ .{ 128, 128 }, .{ 240, 136 } }) |wh| for ([_]Scale{ .integer, .fit }) |scale| {
            const v = viewport(s, wh[0], wh[1], scale, true);
            try t.expect(v.cols > 0 and v.rows > 0 and v.col + v.cols <= s.cols and v.row + v.rows < s.rows);
            try t.expect(@abs(@as(i64, v.width) * wh[1] - @as(i64, v.height) * wh[0]) <= @max(wh[0], wh[1]));
        };
    }
    const v = viewport(.{ .cols = 80, .rows = 24 }, 128, 128, .fit, false);
    try t.expectEqual(@as(u16, 16), v.col);
    try t.expectEqual(@as(u16, 48), v.cols);
}
