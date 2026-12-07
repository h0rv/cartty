const std = @import("std");
const geo = @import("geometry.zig");
pub const kitty = @import("kitty.zig");
const sixel = @import("sixel.zig");
const halfblock = @import("halfblock.zig");
const quadrant = @import("quadrant.zig");
pub const hud = @import("hud.zig");
pub const Size = geo.Size;
pub const Viewport = geo.Viewport;
pub const Scale = geo.Scale;
pub const viewport = geo.viewport;
pub const Backend = enum { auto, kitty, sixel, halfblock, quadrant, compare };
pub const Capabilities = struct { kitty: bool = false, sixel: bool = false, local_shm: bool = false, sync_output: bool = false };
pub const Options = struct { backend: Backend = .auto, scale: Scale = .auto, status: ?[]const u8 = null };
pub fn selectBackend(caps: Capabilities, requested: Backend) Backend {
    return if (requested != .auto) requested else if (caps.kitty) .kitty else if (caps.sixel) .sixel else .quadrant;
}

/// Rectangle actually drawn, suitable for pointer hit testing.
pub fn activeViewport(caps: Capabilities, size: Size, opts: Options, w: u16, h: u16) Viewport {
    if (opts.backend == .compare) return paneView(caps, size, opts, w, h, 0);
    const backend = selectBackend(caps, opts.backend);
    var v = viewport(size, w, h, geo.preferredScale(opts.scale, backend == .halfblock or backend == .quadrant), opts.status != null);
    if (v.cols == 0 or backend == .sixel) return v;
    if (backend == .kitty and kitty.natural(size)) {
        kitty.constrain(&v, size, opts.status != null, w, h);
        return v;
    }
    const known = size.xpixel != 0 and size.ypixel != 0;
    const pw: u64 = if (known) size.xpixel else @as(u64, size.cols) * 8;
    const ph: u64 = if (known) size.ypixel else @as(u64, size.rows) * 16;
    v.col = (size.cols - v.cols) / 2;
    v.row = (size.rows - @as(u16, @intFromBool(opts.status != null)) - v.rows) / 2;
    v.x = @intCast(pw * v.col / size.cols);
    v.y = @intCast(ph * v.row / size.rows);
    v.width = @intCast(pw * (v.col + v.cols) / size.cols - v.x);
    v.height = @intCast(ph * (v.row + v.rows) / size.rows - v.y);
    return v;
}

const panes = [_]Backend{ .kitty, .sixel, .halfblock };
fn paneSize(size: Size, opts: Options) Size {
    const rows = size.rows -| (1 + @as(u16, @intFromBool(opts.status != null)));
    const cols = size.cols / 3;
    return .{ .cols = cols, .rows = rows, .xpixel = if (size.cols == 0) 0 else @intCast(@as(u32, size.xpixel) * cols / size.cols), .ypixel = if (size.rows == 0) 0 else @intCast(@as(u32, size.ypixel) * rows / size.rows) };
}
fn paneView(caps: Capabilities, size: Size, opts: Options, w: u16, h: u16, i: usize) Viewport {
    const sub = paneSize(size, opts);
    var v = activeViewport(caps, sub, .{ .backend = panes[i], .scale = opts.scale }, w, h);
    v.col += @as(u16, @intCast(i)) * sub.cols;
    v.row += 1;
    const known = size.xpixel != 0 and size.ypixel != 0;
    v.x = if (known) @as(u32, size.xpixel) * v.col / @max(1, size.cols) else @as(u32, v.col) * 8;
    v.y = if (known) @as(u32, size.ypixel) * v.row / @max(1, size.rows) else @as(u32, v.row) * 16;
    return v;
}

/// Bound for the complete packet including HUD, resize cleanup and sync markers.
/// Re-evaluate on resize, backend, HUD or scale changes, outside the frame loop.
pub fn scratchSize(caps: Capabilities, size: Size, opts: Options, w: u16, h: u16) usize {
    const backend = selectBackend(caps, opts.backend);
    const v = activeViewport(caps, size, opts, w, h);
    const image: u64 = switch (backend) {
        .compare => blk: {
            var total: u64 = 0;
            for (panes) |pane| {
                if ((pane == .kitty and !caps.kitty) or (pane == .sixel and !caps.sixel)) continue;
                total += scratchSize(caps, paneSize(size, opts), .{ .backend = pane, .scale = opts.scale }, w, h);
            }
            break :blk total;
        },
        .auto => unreachable,
        .kitty => kitty.packetBound(kitty.natural(size), v, w, h),
        .halfblock, .quadrant => @as(u64, v.cols) * v.rows * 64,
        .sixel => 1024 + ((@as(u64, v.height) + 5) / 6) * (1 + 32 * (5 + @min(v.width, @as(u64, w) * 8 + (@as(u64, v.width) / 255) * 5))),
    };
    return @intCast(@min(std.math.maxInt(usize), image + 512 + size.cols));
}
const Layout = struct { size: Size, w: u16, h: u16, scale: Scale, backend: Backend, hud: bool };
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
        const layout: Layout = .{ .size = size, .w = w, .h = h, .scale = opts.scale, .backend = backend, .hud = opts.status != null };
        const same = if (r.layout) |old| !r.repaint and std.meta.eql(old, layout) else false;
        const hash = std.hash.Wyhash.hash(0, rgb);
        const sh = std.hash.Wyhash.hash(1, opts.status orelse "");
        if (same and hash == r.frame_hash and sh == r.status_hash) return scratch[0..0];
        var out = std.Io.Writer.fixed(scratch);
        if (caps.sync_output) try out.writeAll("\x1b[?2026h");
        if (!same) {
            if (r.layout) |old| {
                if (old.backend == .kitty or old.backend == .compare) try out.writeAll(kitty.delete_images);
            }
            try out.writeAll("\x1b[0m\x1b[2J");
        }
        const v = activeViewport(caps, size, opts, w, h);
        if (backend == .compare and !same and size.rows > 0) {
            const cols = size.cols / 3;
            for ([_][]const u8{ if (caps.kitty) "Kitty" else "Kitty: unsupported", if (caps.sixel) "Sixel" else "Sixel: unsupported", "Half blocks" }, 0..) |label, i| {
                if (cols > 0) try out.print("\x1b[1;{d}H{s}", .{ 1 + i * cols, label[0..@min(cols, label.len)] });
            }
        }
        if (v.cols != 0 and (!same or hash != r.frame_hash)) switch (backend) {
            .compare => {
                if (caps.kitty) try kitty.encode(&out, &r.shared, caps.local_shm, kitty.natural(paneSize(size, opts)), v, w, h, rgb);
                if (caps.sixel) try sixel.encode(&out, paneView(caps, size, opts, w, h, 1), w, h, rgb);
                try halfblock.encode(&out, paneView(caps, size, opts, w, h, 2), w, h, rgb, if (same) r.previous[0..rgb.len] else null);
            },
            .auto => unreachable,
            .kitty => try kitty.encode(&out, &r.shared, caps.local_shm, kitty.natural(size), v, w, h, rgb),
            .sixel => try sixel.encode(&out, v, w, h, rgb),
            .quadrant => try quadrant.encode(&out, v, w, h, rgb, if (same) r.previous[0..rgb.len] else null),
            .halfblock => try halfblock.encode(&out, v, w, h, rgb, if (same) r.previous[0..rgb.len] else null),
        };
        if (opts.status) |text| if (!same or sh != r.status_hash) try hud.encode(&out, size.rows, size.cols, text);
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
    for ([_]Backend{ .halfblock, .quadrant, .sixel, .kitty }) |backend| {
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
    _ = kitty;
    _ = sixel;
    _ = halfblock;
    _ = quadrant;
}
