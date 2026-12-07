const std = @import("std");
const render = @import("../render/renderer.zig");
const Mapper = @import("../input/mapper.zig").Mapper;
const vx = @import("vaxis");
const t = std.testing;

const Term = opaque {};
extern fn vt_new(u16, u16) ?*Term;
extern fn ghostty_terminal_free(*Term) void;
extern fn ghostty_terminal_vt_write(*Term, [*]const u8, usize) void;
extern fn vt_count_replies(*Term, *usize) bool;
extern fn vt_alt(*Term) c_int;
extern fn vt_flags(*Term) c_int;
extern fn vt_mode(*Term, u16) c_int;
extern fn vt_cell(*Term, u16, u16, *c_int, *c_int) c_int;
extern fn vt_image(*Term, u32, [*]const u8, usize) c_int;
extern fn vt_placement(*Term, u32, u32, u32, c_int, c_int) bool;
extern fn vt_key(*Term, bool, bool, [*]u8, usize) usize;

fn feed(term: *Term, bytes: []const u8) void {
    ghostty_terminal_vt_write(term, bytes.ptr, bytes.len);
}

fn frame(term: *Term, bytes: []const u8) !void {
    const begin = "\x1b[?2026h";
    const end = "\x1b[?2026l";
    try t.expect(std.mem.startsWith(u8, bytes, begin));
    try t.expect(std.mem.endsWith(u8, bytes, end));
    feed(term, bytes[0..begin.len]);
    try t.expectEqual(@as(c_int, 1), vt_mode(term, 2026));
    feed(term, bytes[begin.len .. bytes.len - end.len]);
    try t.expectEqual(@as(c_int, 1), vt_mode(term, 2026));
    feed(term, bytes[bytes.len - end.len ..]);
    try t.expectEqual(@as(c_int, 0), vt_mode(term, 2026));
}

const size: render.Size = .{ .cols = 8, .rows = 4, .xpixel = 8, .ypixel = 8 };
const caps: render.Capabilities = .{ .sync_output = true };

test "VT displays the centered half-block framebuffer with top and bottom RGB colors" {
    const term = vt_new(size.cols, size.rows) orelse return error.TerminalInit;
    defer ghostty_terminal_free(term);
    var r: render.Renderer = .{};
    defer r.deinit();
    const opts: render.Options = .{ .backend = .halfblock };
    const scratch = try t.allocator.alloc(u8, render.scratchSize(caps, size, opts, 4, 8));
    defer t.allocator.free(scratch);
    var rgb: [4 * 8 * 3]u8 = undefined;
    for (0..8) |y| for (0..4) |x| {
        const i = (y * 4 + x) * 3;
        rgb[i..][0..3].* = .{ @intCast(x), @intCast(y), 0x55 };
    };
    try frame(term, try r.encode(caps, size, opts, 4, 8, &rgb, scratch));
    for (0..4) |row| for (0..8) |col| {
        var fg: c_int = undefined;
        var bg: c_int = undefined;
        const cp = vt_cell(term, @intCast(col), @intCast(row), &fg, &bg);
        if (col >= 2 and col < 6) {
            try t.expectEqual(@as(c_int, 0x2580), cp);
            const top: c_int = @intCast(((col - 2) << 16) | ((row * 2) << 8) | 0x55);
            try t.expectEqual(top, fg);
            try t.expectEqual(top + 0x100, bg);
        } else try t.expect(cp == 0 or cp == ' ');
    };
    try t.expectEqual(@as(usize, 0), (try r.encode(caps, size, opts, 4, 8, &rgb, scratch)).len);
}

test "a moving half-block sprite restores both halves at every old position" {
    const term = vt_new(size.cols, size.rows) orelse return error.TerminalInit;
    defer ghostty_terminal_free(term);
    var r: render.Renderer = .{};
    defer r.deinit();
    const opts: render.Options = .{ .backend = .halfblock };
    const scratch = try t.allocator.alloc(u8, render.scratchSize(caps, size, opts, 8, 8));
    defer t.allocator.free(scratch);
    for (0..8) |step| {
        var rgb: [8 * 8 * 3]u8 = @splat(0);
        const y = step % 4;
        rgb[(y * 8 + step) * 3] = 255;
        try frame(term, try r.encode(caps, size, opts, 8, 8, &rgb, scratch));
        for (0..4) |row| for (0..8) |col| {
            var fg: c_int = undefined;
            var bg: c_int = undefined;
            try t.expectEqual(@as(c_int, 0x2580), vt_cell(term, @intCast(col), @intCast(row), &fg, &bg));
            const here = row == y / 2 and col == step;
            try t.expectEqual(@as(c_int, if (here and y % 2 == 0) 0xff0000 else 0), fg);
            try t.expectEqual(@as(c_int, if (here and y % 2 == 1) 0xff0000 else 0), bg);
        };
    }
}

fn expectQuietCommands(bytes: []const u8) !void {
    var commands = std.mem.splitSequence(u8, bytes, "\x1b_G");
    _ = commands.next();
    var count: usize = 0;
    while (commands.next()) |cmd| {
        const stop = std.mem.indexOfScalar(u8, cmd, ';') orelse return error.MissingPayload;
        var fields = std.mem.splitScalar(u8, cmd[0..stop], ',');
        var quiet = false;
        while (fields.next()) |field| if (std.mem.eql(u8, field, "q=2")) {
            quiet = true;
        };
        try t.expect(quiet);
        count += 1;
    }
    try t.expect(count >= 2); // This fixture spans multiple Kitty APCs.
}

test "VT draws successive quiet chunked nearest-neighbor Kitty frames at natural size" {
    // The target is 43.5 cells high. Explicit row placement cannot draw this.
    const window: render.Size = .{ .cols = 109, .rows = 52, .xpixel = 109, .ypixel = 104 };
    const term = vt_new(window.cols, window.rows) orelse return error.TerminalInit;
    defer ghostty_terminal_free(term);
    var r: render.Renderer = .{};
    defer r.deinit();
    var reply_bytes: usize = 0;
    try t.expect(vt_count_replies(term, &reply_bytes));
    const opts: render.Options = .{ .backend = .kitty, .scale = .fit };
    const scratch = try t.allocator.alloc(u8, render.scratchSize(caps, window, opts, 40, 32));
    defer t.allocator.free(scratch);
    var rgb: [40 * 32 * 3]u8 = undefined;
    for (&rgb, 0..) |*byte, i| byte.* = @truncate(i);
    for (0..2) |i| {
        rgb[0] = @intCast(i);
        const bytes = try r.encode(caps, window, opts, 40, 32, &rgb, scratch);
        try expectQuietCommands(bytes);
        try frame(term, bytes);
        var scaled: [109 * 87 * 3]u8 = undefined;
        for (0..87) |y| for (0..109) |x| {
            const source = (((2 * y + 1) * 32 / 174) * 40 + (2 * x + 1) * 40 / 218) * 3;
            scaled[(y * 109 + x) * 3 ..][0..3].* = rgb[source..][0..3].*;
        };
        try t.expectEqual(@as(c_int, 1), vt_image(term, 1, &scaled, scaled.len));
        try t.expect(vt_placement(term, 1, 109, 87, 0, 4));
        try t.expectEqual(@as(usize, 0), (try r.encode(caps, window, opts, 40, 32, &rgb, scratch)).len);
    }
    try t.expectEqual(@as(usize, 0), reply_bytes);
}

const Terminal = @import("../terminal.zig").Terminal;
fn supplyCapabilities(ptr: *anyopaque) void {
    const app: *Terminal = @ptrCast(@alignCast(ptr));
    const negotiated: @import("../terminal.zig").Capabilities = .{ .kitty_keyboard = true, .pixel_mouse = true, .in_band_resize = true };
    app.found.store(@bitCast(negotiated), .release);
}

test "terminal setup, Kitty input chord and teardown restore the original screen" {
    const term = vt_new(size.cols, size.rows) orelse return error.TerminalInit;
    defer ghostty_terminal_free(term);
    feed(term, "P"); // A marker on the primary screen must survive the session.
    var app: Terminal = undefined;
    var buf: [4096]u8 = undefined;
    var sink: vx.Capture = .{ .writer = .fixed(&buf), .context = &app, .supplyCapabilities = supplyCapabilities };
    vx.capture = &sink;
    defer vx.capture = null;
    var env = std.process.Environ.Map.init(t.allocator);
    defer env.deinit();
    const pixel = [_]u8{ 9, 8, 7 };
    try app.init(t.io, &env);
    {
        defer app.deinit();
        feed(term, sink.writer.buffered());
        sink.writer.end = 0;
        try t.expectEqual(@as(c_int, 1), vt_alt(term));
        try t.expectEqual(@as(c_int, 0), vt_mode(term, 25));
        // Disambiguate keys (1), report event types (2), and report all keys (8).
        try t.expectEqual(@as(c_int, 1 | 2 | 8), vt_flags(term));
        try t.expectEqual(@as(c_int, 1), vt_mode(term, 1002));
        try checkChord(term);
        var r: render.Renderer = .{};
        defer r.deinit();
        var scratch: [1024]u8 = undefined;
        try frame(term, try r.encode(caps, size, .{ .backend = .kitty }, 1, 1, &pixel, &scratch));
        const scaled: [64][3]u8 = @splat(pixel);
        try t.expectEqual(@as(c_int, 1), vt_image(term, 1, std.mem.asBytes(&scaled), @sizeOf(@TypeOf(scaled))));
        // Simulate interruption during a synchronized frame.
        feed(term, "\x1b[?2026h");
    }
    const cleanup = sink.writer.buffered();
    const leave = std.mem.indexOf(u8, cleanup, vx.ctlseqs.rmcup) orelse return error.MissingScreenRestore;
    // Check the pop on the alternate screen; checking after rmcup could hide a missing pop.
    feed(term, cleanup[0..leave]);
    try t.expectEqual(@as(c_int, 0), vt_image(term, 1, &pixel, pixel.len));
    try t.expectEqual(@as(c_int, 0), vt_flags(term));
    try t.expectEqual(@as(c_int, 0), vt_mode(term, 2026));
    try t.expectEqual(@as(c_int, 1), vt_mode(term, 25));
    for ([_]u16{ 1002, 1003, 1006, 1016, 2048 }) |mode| try t.expectEqual(@as(c_int, 0), vt_mode(term, mode));
    feed(term, cleanup[leave..]);
    try t.expectEqual(@as(c_int, 0), vt_alt(term));
    var fg: c_int = undefined;
    var bg: c_int = undefined;
    try t.expectEqual(@as(c_int, 'P'), vt_cell(term, 0, 0, &fg, &bg));
}

fn checkChord(term: *Term) !void {
    var mapper: Mapper = .{};
    var parser: vx.Parser = .{};
    try t.expectEqual(@as(u16, 0), mapper.snapshot(.{}, 128, 128, false).buttons);
    for ([_]bool{ false, true, false, true }, [_]bool{ false, false, true, true }, [_]u16{ 2, 18, 16, 0 }) |z, release, mask| {
        var buf: [128]u8 = undefined;
        const n = vt_key(term, z, release, &buf, buf.len);
        try t.expect(n != 0);
        const parsed = try parser.parse(buf[0..n], null);
        try t.expectEqual(n, parsed.n);
        switch (parsed.event orelse return error.MissingKey) {
            .key_press => |key| mapper.key(key, true, false, 0),
            .key_release => |key| mapper.key(key, false, false, 0),
            else => return error.UnexpectedEvent,
        }
        try t.expectEqual(mask, mapper.snapshot(.{}, 128, 128, false).buttons);
    }
}
