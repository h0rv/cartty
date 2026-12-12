const geo = @import("geometry.zig");
const kitty = @import("kitty.zig");
const Size = geo.Size;
const Region = geo.Region;

fn xEdge(size: Size, col: u16) u32 {
    return geo.pixelEdge(col, size.cols, if (kitty.natural(size)) size.xpixel else 0, 8);
}
fn yEdge(size: Size, row: u16) u32 {
    return geo.pixelEdge(row, size.rows, if (kitty.natural(size)) size.ypixel else 0, 16);
}

pub const Medium = enum { kitty, iterm, sixel, text };

/// Fit within the region, then translate the CUP and mouse rectangles back
/// to terminal coordinates. Use absolute cell edges for fractional cell sizes.
pub fn imageView(medium: Medium, size: Size, area: Region, scale: geo.Scale, w: u16, h: u16) geo.Viewport {
    var sub: Size = .{ .cols = area.cols, .rows = area.rows };
    const right = xEdge(size, area.col + area.cols);
    const bottom = yEdge(size, area.row + area.rows);
    if (kitty.natural(size)) {
        sub.xpixel = @intCast(right - xEdge(size, area.col));
        sub.ypixel = @intCast(bottom - yEdge(size, area.row));
        if (!kitty.natural(sub)) return .{};
    }
    var v = geo.viewport(sub, w, h, geo.preferredScale(scale, medium == .text), false);
    if (v.cols == 0) return .{};
    const raster = medium == .sixel or (medium == .kitty and kitty.natural(size));
    if (medium == .kitty and kitty.natural(size)) kitty.constrain(&v, sub, false, w, h);
    if (!raster) {
        v.col = (area.cols - v.cols) / 2;
        v.row = (area.rows - v.rows) / 2;
    }
    v.col += area.col;
    v.row += area.row;
    v.x = xEdge(size, v.col);
    v.y = yEdge(size, v.row);
    if (raster) {
        v.width = @min(v.width, right - v.x);
        v.height = @min(v.height, bottom - v.y);
        if (v.width == 0 or v.height == 0) return .{};
        // Include the final partial cell in cell-mode mouse hit testing.
        const pw = xEdge(size, size.cols);
        const ph = yEdge(size, size.rows);
        v.cols = cellsThrough(v.x + v.width, size.cols, pw) - v.col;
        v.rows = cellsThrough(v.y + v.height, size.rows, ph) - v.row;
    } else {
        v.width = xEdge(size, v.col + v.cols) - v.x;
        v.height = yEdge(size, v.row + v.rows) - v.y;
        if (v.width == 0 or v.height == 0) return .{};
    }
    return v;
}

fn cellsThrough(pixel: u32, cells: u16, pixels: u32) u16 {
    return @intCast((@as(u64, pixel) * cells + pixels - 1) / pixels);
}
