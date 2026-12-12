const std = @import("std");
const geo = @import("geometry.zig");
pub const kitty = @import("kitty.zig");
const iterm = @import("iterm.zig");
const sixel = @import("sixel.zig");
const halfblock = @import("halfblock.zig");
const quadrant = @import("quadrant.zig");
pub const hud = @import("hud.zig");
pub const Size = geo.Size;
pub const Region = geo.Region;
const placement = @import("placement.zig");
pub const Viewport = geo.Viewport;
pub const Scale = geo.Scale;
pub const viewport = geo.viewport;
pub const Backend = enum { auto, kitty, iterm, sixel, halfblock, quadrant, compare };
pub const Capabilities = struct { kitty: bool = false, iterm: bool = false, sixel: bool = false, local_shm: bool = false, sync_output: bool = false };
pub const Options = struct { backend: Backend = .auto, scale: Scale = .auto, status: ?[]const u8 = null, region: ?Region = null };
pub fn selectBackend(caps: Capabilities, requested: Backend) Backend {
    return if (requested != .auto) requested else if (caps.kitty) .kitty else if (caps.iterm) .iterm else .quadrant;
}

/// Absolute rectangle for pointer hit testing. In compare mode use the
/// first supported pane, from left to right.
pub fn activeViewport(caps: Capabilities, size: Size, opts: Options, w: u16, h: u16) Viewport {
    if (opts.backend == .compare) return paneView(caps, size, opts, w, h, if (caps.kitty) 0 else if (caps.sixel) 1 else 2);
    var area = region(size, opts);
    area.rows -|= @intFromBool(opts.status != null);
    const medium: placement.Medium = switch (selectBackend(caps, opts.backend)) {
        .kitty => .kitty,
        .iterm => .iterm,
        .sixel => .sixel,
        .halfblock, .quadrant => .text,
        else => unreachable,
    };
    return placement.imageView(medium, size, area, opts.scale, w, h);
}

fn region(size: Size, opts: Options) Region {
    return (opts.region orelse Region.full(size)).clipped(size);
}

const panes = [_]Backend{ .kitty, .sixel, .halfblock };
fn paneRegion(size: Size, opts: Options, i: usize) Region {
    var area = region(size, opts);
    area.cols /= panes.len;
    area.col += @as(u16, @intCast(i)) * area.cols;
    area.row += @min(1, area.rows);
    area.rows -|= 1 + @as(u16, @intFromBool(opts.status != null));
    return area;
}
fn paneView(caps: Capabilities, size: Size, opts: Options, w: u16, h: u16, i: usize) Viewport {
    return activeViewport(caps, size, .{ .backend = panes[i], .scale = opts.scale, .region = paneRegion(size, opts, i) }, w, h);
}

/// Bound for the complete packet including HUD, resize cleanup and sync markers.
/// Re-evaluate on resize, backend, HUD or scale changes, outside the frame loop.
pub fn scratchSize(caps: Capabilities, size: Size, opts: Options, w: u16, h: u16) usize {
    const image = imageBound(caps, size, opts, w, h);
    // Two CUP + ECH commands per terminal row cover both old and new areas.
    return @intCast(@min(std.math.maxInt(usize), image + 512 + size.cols + @as(u64, size.rows) * 48));
}
fn imageBound(caps: Capabilities, size: Size, opts: Options, w: u16, h: u16) u64 {
    const backend = selectBackend(caps, opts.backend);
    const v = activeViewport(caps, size, opts, w, h);
    return switch (backend) {
        .compare => blk: {
            var total: u64 = 0;
            for (panes, 0..) |pane, i| {
                if ((pane == .kitty and !caps.kitty) or (pane == .sixel and !caps.sixel)) continue;
                total += 256 + imageBound(caps, size, .{ .backend = pane, .scale = opts.scale, .region = paneRegion(size, opts, i) }, w, h);
            }
            break :blk total;
        },
        .auto => unreachable,
        .iterm => iterm.packetBound(w, h),
        .kitty => kitty.packetBound(kitty.natural(size), v, w, h),
        .halfblock, .quadrant => @as(u64, v.cols) * v.rows * 64,
        .sixel => 1024 + ((@as(u64, v.height) + 5) / 6) * (1 + 32 * (5 + @min(v.width, @as(u64, w) * 8 + (@as(u64, v.width) / 255) * 5))),
    };
}
fn clearArea(out: *std.Io.Writer, size: Size, area: Region) !void {
    if (area.cols == 0 or area.rows == 0) return;
    if (std.meta.eql(area, Region.full(size))) return out.writeAll("\x1b[2J");
    for (0..area.rows) |i| try out.print("\x1b[{d};{d}H\x1b[{d}X", .{ area.row + i + 1, area.col + 1, area.cols });
}
const Layout = struct { size: Size, area: Region, caps: Capabilities, w: u16, h: u16, scale: Scale, backend: Backend, hud: bool };
pub const Renderer = struct {
    layout: ?Layout = null,
    repaint: bool = false,
    frame_hash: u64 = 0,
    status_hash: u64 = 0,
    shared: kitty.Shared = .{},
    previous: [sixel.max_width * sixel.max_height * 3]u8 = undefined,
    /// After an external clear, write failure, or a cart reload, force a full repaint.
    pub fn invalidate(r: *Renderer) void {
        r.repaint = true;
    }
    pub fn deinit(r: *Renderer) void {
        r.shared.deinit();
        r.layout = null;
    }
    pub fn encode(r: *Renderer, caps: Capabilities, size: Size, opts: Options, w: u16, h: u16, rgb: []const u8, scratch: []u8) ![]const u8 {
        if (w == 0 or h == 0 or w > sixel.max_width or h > sixel.max_height or rgb.len != @as(usize, w) * h * 3) return error.InvalidFrame;
        const backend = selectBackend(caps, opts.backend);
        const area = region(size, opts);
        const layout: Layout = .{ .size = size, .area = area, .caps = caps, .w = w, .h = h, .scale = opts.scale, .backend = backend, .hud = opts.status != null };
        const same = if (r.layout) |old| !r.repaint and std.meta.eql(old, layout) else false;
        const hash = std.hash.Wyhash.hash(0, rgb);
        const sh = std.hash.Wyhash.hash(1, opts.status orelse "");
        if (same and hash == r.frame_hash and sh == r.status_hash) return scratch[0..0];
        var out = std.Io.Writer.fixed(scratch);
        if (caps.sync_output) try out.writeAll("\x1b[?2026h");
        if (!same) {
            try out.writeAll("\x1b[0m");
            if (r.layout) |old| {
                if (old.backend == .kitty or (old.backend == .compare and old.caps.kitty)) try out.writeAll(kitty.delete_images);
                const previous_area = old.area.clipped(size);
                if (!std.meta.eql(area, Region.full(size)) and !std.meta.eql(area, previous_area)) try clearArea(&out, size, previous_area);
            }
            try clearArea(&out, size, area);
        }
        const v = activeViewport(caps, size, opts, w, h);
        if (backend == .compare and !same and area.rows > @intFromBool(opts.status != null)) {
            const cols = area.cols / 3;
            for ([_][]const u8{ if (caps.kitty) "Kitty" else "Kitty: unsupported", if (caps.sixel) "Sixel" else "Sixel: unsupported", "Half blocks" }, 0..) |label, i| {
                if (cols > 0) try out.print("\x1b[{d};{d}H{s}", .{ area.row + 1, area.col + 1 + i * cols, label[0..@min(cols, label.len)] });
            }
        }
        if ((backend == .compare or v.cols != 0) and (!same or hash != r.frame_hash)) switch (backend) {
            .compare => {
                if (caps.kitty and v.cols != 0) try kitty.encode(&out, &r.shared, caps.local_shm, kitty.natural(size), v, w, h, rgb);
                const sv = paneView(caps, size, opts, w, h, 1);
                if (caps.sixel and sv.cols != 0) try sixel.encode(&out, sv, w, h, rgb);
                try halfblock.encode(&out, paneView(caps, size, opts, w, h, 2), w, h, rgb, if (same) r.previous[0..rgb.len] else null);
            },
            .auto => unreachable,
            .kitty => try kitty.encode(&out, &r.shared, caps.local_shm, kitty.natural(size), v, w, h, rgb),
            .iterm => try iterm.encode(&out, v, w, h, rgb),
            .sixel => try sixel.encode(&out, v, w, h, rgb),
            .quadrant => try quadrant.encode(&out, v, w, h, rgb, if (same) r.previous[0..rgb.len] else null),
            .halfblock => try halfblock.encode(&out, v, w, h, rgb, if (same) r.previous[0..rgb.len] else null),
        };
        if (opts.status) |text| if (area.rows > 0 and (!same or sh != r.status_hash)) try hud.encode(&out, area.row + area.rows - 1, area.col, area.cols, text);
        if (caps.sync_output) try out.writeAll("\x1b[?2026l");
        if ((backend == .halfblock or backend == .quadrant or backend == .compare) and (!same or hash != r.frame_hash)) @memcpy(r.previous[0..rgb.len], rgb);
        r.repaint = false;
        r.layout = layout;
        r.frame_hash = hash;
        r.status_hash = sh;
        return out.buffered();
    }
};

test "Kitty keeps pixel geometry and bounds storage even for an oversized report" {
    const opts: Options = .{ .status = "HUD" };
    const caps: Capabilities = .{ .kitty = true };
    const size: Size = .{ .cols = 50, .rows = 20, .xpixel = 301, .ypixel = 281 };
    const v = activeViewport(caps, size, opts, 128, 128);
    try std.testing.expectEqual(Viewport{ .col = 3, .row = 0, .cols = 43, .rows = 19, .x = 18, .y = 0, .width = 256, .height = 256 }, v);
    const huge: Size = .{ .cols = 80, .rows = 24, .xpixel = 65535, .ypixel = 65535 };
    const capped = activeViewport(caps, huge, opts, 128, 128);
    try std.testing.expectEqual(@as(u32, 3072), capped.width);
    try std.testing.expectEqual(capped.width, capped.height);
    try std.testing.expect(scratchSize(caps, huge, opts, 128, 128) < 1024 * 1024);
    try std.testing.expectEqual(Backend.quadrant, selectBackend(.{}, .auto));
}

test "automatic selection ignores Sixel unless explicitly requested" {
    const caps: Capabilities = .{ .sixel = true };
    try std.testing.expectEqual(Backend.quadrant, selectBackend(caps, .auto));
    try std.testing.expectEqual(Backend.kitty, selectBackend(.{ .sixel = true, .kitty = true }, .auto));
    try std.testing.expectEqual(Backend.sixel, selectBackend(caps, .sixel));
    try std.testing.expectEqual(Backend.iterm, selectBackend(.{ .iterm = true }, .auto));
    try std.testing.expectEqual(Backend.kitty, selectBackend(.{ .iterm = true, .kitty = true }, .auto));
    try std.testing.expectEqual(Backend.iterm, selectBackend(.{ .kitty = true }, .iterm));
}

test "each backend draws and reports absolute coordinates inside its region" {
    const size: Size = .{ .cols = 40, .rows = 20, .xpixel = 403, .ypixel = 307 };
    const caps: Capabilities = .{ .kitty = true, .sixel = true };
    const area: Region = .{ .col = 7, .row = 3, .cols = 21, .rows = 9 };
    const t = std.testing;
    for ([_]Backend{ .kitty, .iterm, .sixel, .halfblock, .quadrant, .compare }) |backend| {
        const opts: Options = .{ .backend = backend, .region = area, .status = "HUD" };
        var r: Renderer = .{};
        defer r.deinit();
        const scratch = try t.allocator.alloc(u8, scratchSize(caps, size, opts, 1, 1));
        defer t.allocator.free(scratch);
        const data = try r.encode(caps, size, opts, 1, 1, &.{ 1, 2, 3 }, scratch);
        try t.expect(std.mem.indexOf(u8, data, "\x1b[2J") == null);
        try t.expect(std.mem.indexOf(u8, data, "\x1b[2K") == null);
        try t.expect(std.mem.indexOf(u8, data, "\x1b[12;8H\x1b[0m\x1b[21XHUD") != null);
        for (0..@as(usize, if (backend == .compare) 3 else 1)) |i| {
            const a = if (backend == .compare) paneRegion(size, opts, i) else Region{ .col = area.col, .row = area.row, .cols = area.cols, .rows = area.rows - 1 };
            const v = if (backend == .compare) paneView(caps, size, opts, 1, 1, i) else activeViewport(caps, size, opts, 1, 1);
            try t.expect(v.col >= a.col and v.col + v.cols <= a.col + a.cols);
            try t.expect(v.row >= a.row and v.row + v.rows <= a.row + a.rows);
            try t.expectEqual(@as(u32, size.xpixel) * v.col / size.cols, v.x);
            try t.expectEqual(@as(u32, size.ypixel) * v.row / size.rows, v.y);
            try t.expect(v.width > 0 and v.x + v.width <= @as(u32, size.xpixel) * (a.col + a.cols) / size.cols);
            try t.expect(v.height > 0 and v.y + v.height <= @as(u32, size.ypixel) * (a.row + a.rows) / size.rows);
            var buf: [32]u8 = undefined;
            const cup = try std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ v.row + 1, v.col + 1 });
            try t.expect(std.mem.indexOf(u8, data, cup) != null);
        }
    }
}

test "shrinking and moving a partial region erases old cells after clipping to the new terminal" {
    const opts: Options = .{ .backend = .halfblock, .region = .{ .col = 4, .row = 3, .cols = 100, .rows = 100 } };
    var r: Renderer = .{};
    defer r.deinit();
    var buf: [8192]u8 = undefined;
    _ = try r.encode(.{}, .{ .cols = 12, .rows = 6 }, opts, 1, 1, &.{ 0, 0, 0 }, &buf);
    const moved: Options = .{ .backend = .halfblock, .region = .{ .col = 1, .row = 1, .cols = 2, .rows = 1 }, .status = "HUD" };
    const data = try r.encode(.{}, .{ .cols = 9, .rows = 5 }, moved, 1, 1, &.{ 0, 0, 0 }, &buf);
    try std.testing.expectEqualStrings("\x1b[0m\x1b[4;5H\x1b[5X\x1b[5;5H\x1b[5X\x1b[2;2H\x1b[2X\x1b[2;2H\x1b[0m\x1b[2XHU", data);
}

test "empty and one-cell regions do not emit graphics or labels over the HUD" {
    const caps: Capabilities = .{ .kitty = true, .sixel = true };
    for ([_]Region{ .{ .col = 65535, .row = 65535, .cols = 65535, .rows = 65535 }, .{ .col = 7, .row = 7, .cols = 65535, .rows = 65535 } }) |area| {
        const size: Size = .{ .cols = 8, .rows = 8 };
        for ([_]Backend{ .compare, .kitty, .iterm, .sixel, .halfblock, .quadrant }) |backend| {
            const opts: Options = .{ .region = area, .backend = backend, .status = "HUD" };
            try std.testing.expectEqual(Viewport{}, activeViewport(caps, size, opts, 1, 1));
            var r: Renderer = .{};
            defer r.deinit();
            var buf: [256]u8 = undefined;
            const data = try r.encode(caps, size, opts, 1, 1, &.{ 1, 2, 3 }, &buf);
            for ([_][]const u8{ "Kitty", "\x1b_G", "\x1bP", "▀" }) |p| try std.testing.expect(std.mem.indexOf(u8, data, p) == null);
            if (area.row == 7) try std.testing.expect(std.mem.endsWith(u8, data, "\x1b[8;8H\x1b[0m\x1b[1XH"));
        }
    }
}

test "visual comparison sends each supported protocol into its own column" {
    const size: Size = .{ .cols = 60, .rows = 12 };
    const opts: Options = .{ .backend = .compare };
    for ([_]bool{ true, false }) |supported| {
        const caps: Capabilities = .{ .kitty = supported, .sixel = supported };
        var r: Renderer = .{};
        defer r.deinit();
        const scratch = try std.testing.allocator.alloc(u8, scratchSize(caps, size, opts, 1, 1));
        defer std.testing.allocator.free(scratch);
        const rgb = &[_]u8{ 10, 20, 30 };
        const data = try r.encode(caps, size, opts, 1, 1, rgb, scratch);
        for ([_][]const u8{ "\x1b_Ga=T", "\x1bP0;0;0q" }) |prefix| try std.testing.expectEqual(supported, std.mem.indexOf(u8, data, prefix) != null);
        try std.testing.expect(std.mem.indexOf(u8, data, "▀") != null);
        try std.testing.expectEqual(!supported, std.mem.indexOf(u8, data, "unsupported") != null);
        for (0..3) |i| {
            const v = paneView(caps, size, opts, 1, 1, i);
            try std.testing.expect(v.col >= i * 20 and v.col + v.cols <= (i + 1) * 20 and v.row > 0);
        }
        try std.testing.expectEqual(@as(usize, 0), (try r.encode(caps, size, opts, 1, 1, rgb, scratch)).len);
    }
}

test "quadrant diffs and repaints on resize using only caller storage" {
    const opts: Options = .{ .backend = .quadrant };
    var size: Size = .{ .cols = 2, .rows = 1, .xpixel = 4, .ypixel = 2 };
    var r: Renderer = .{};
    defer r.deinit();
    var storage: [1024]u8 = undefined;
    var frame: [24]u8 = @splat(0);
    const scratch = storage[0..scratchSize(.{}, size, opts, 4, 2)];
    _ = try r.encode(.{}, size, opts, 4, 2, &frame, scratch);
    frame[23] = 255;
    const diff = try r.encode(.{}, size, opts, 4, 2, &frame, scratch);
    try std.testing.expectEqualStrings("\x1b[1;2H\x1b[38;2;0;0;255;48;2;0;0;0m▗\x1b[0m", diff);
    size.cols = 4;
    const resized = try r.encode(.{}, size, opts, 4, 2, &frame, storage[0..scratchSize(.{}, size, opts, 4, 2)]);
    try std.testing.expectEqualStrings("\x1b[0m\x1b[2J\x1b[1;1H\x1b[38;2;0;0;0;48;2;0;0;0m   \x1b[38;2;0;0;0;48;2;0;0;255m▀\x1b[0m", resized);
}

test "all backends skip duplicates, repaint after resize and retry a failed encode" {
    for ([_]Backend{ .halfblock, .quadrant, .sixel, .kitty, .iterm }) |backend| {
        const caps: Capabilities = .{ .sync_output = true };
        const opts: Options = .{ .backend = backend };
        var s: Size = .{ .cols = 8, .rows = 4 };
        var r: Renderer = .{};
        defer r.deinit();
        const scratch = try std.testing.allocator.alloc(u8, scratchSize(caps, s, opts, 1, 1));
        defer std.testing.allocator.free(scratch);
        const rgb = &[_]u8{ 1, 2, 3 };
        try std.testing.expectError(error.WriteFailed, r.encode(caps, s, opts, 1, 1, rgb, scratch[0..1]));
        const first = try r.encode(caps, s, opts, 1, 1, rgb, scratch);
        try std.testing.expect(std.mem.startsWith(u8, first, "\x1b[?2026h") and std.mem.endsWith(u8, first, "\x1b[?2026l"));
        try std.testing.expectEqual(@as(usize, 0), (try r.encode(caps, s, opts, 1, 1, rgb, scratch)).len);
        s.cols -= 1;
        try std.testing.expect((try r.encode(caps, s, opts, 1, 1, rgb, scratch)).len != 0);
    }
}
test {
    _ = geo;
    _ = iterm;
    _ = kitty;
    _ = sixel;
    _ = halfblock;
    _ = quadrant;
}
