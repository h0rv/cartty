const std = @import("std");
const vx = @import("vaxis");
const Holds = @import("legacy_hold.zig").Holds;
const Viewport = @import("../render/geometry.zig").Viewport;
pub const Input = @import("../vm/backend.zig").Input;

pub const Actions = struct { quit: bool = false, reload: bool = false, mute: bool = false, hud: bool = false, log_pages: i16 = 0 };
const Button = enum(u4) { left, right, up, down, a, b, x, y, pause };
fn bit(b: Button) u16 {
    return @as(u16, 1) << @backingInt(b);
}
const Console = @import("../vm/backend.zig").Console;
const Binding = struct { key: u21, mask: u16, console: ?Console = null, wasd: ?bool = null };
const bindings = [_]Binding{
    .{ .key = vx.Key.left, .mask = bit(.left) },                        .{ .key = vx.Key.right, .mask = bit(.right) },
    .{ .key = vx.Key.up, .mask = bit(.up) },                            .{ .key = vx.Key.down, .mask = bit(.down) },
    .{ .key = 'w', .mask = bit(.up), .wasd = true },                    .{ .key = 'd', .mask = bit(.right), .wasd = true },
    .{ .key = 'a', .mask = bit(.left), .wasd = true },                  .{ .key = 's', .mask = bit(.down), .wasd = true },
    .{ .key = 'k', .mask = bit(.a), .wasd = true },                     .{ .key = 'l', .mask = bit(.b), .wasd = true },
    .{ .key = 'a', .mask = bit(.x), .console = .tic80, .wasd = false }, .{ .key = 's', .mask = bit(.y), .console = .tic80, .wasd = false },
    .{ .key = 'u', .mask = bit(.x), .console = .tic80, .wasd = true },  .{ .key = 'i', .mask = bit(.y), .console = .tic80, .wasd = true },
    .{ .key = 'c', .mask = bit(.a), .console = .pico8 },                .{ .key = 'n', .mask = bit(.a), .console = .pico8 },
    .{ .key = 'v', .mask = bit(.b), .console = .pico8 },                .{ .key = 'm', .mask = bit(.b), .console = .pico8 },
    .{ .key = 'p', .mask = bit(.pause), .console = .pico8 },            .{ .key = 'z', .mask = bit(.a) },
    .{ .key = 'x', .mask = bit(.b) },                                   .{ .key = vx.Key.enter, .mask = bit(.pause) },
};
const shortcuts = [_]u21{ 'q', 'c', 'r', 'm', vx.Key.f1 };

pub const Mapper = struct {
    console: Console = .pico8,
    wasd: bool = false,
    keys: Holds(bindings.len) = .{},
    commands: Holds(shortcuts.len) = .{},
    actions: Actions = .{},
    mouse_buttons: u8 = 0,
    pos: ?[2]i16 = null,

    pub fn clear(self: *Mapper) void {
        self.keys = .{};
        self.commands = .{};
        self.mouse_buttons = 0;
        self.pos = null;
    }
    pub fn expire(self: *Mapper, now_ms: i64) void {
        self.keys.expire(now_ms);
        self.commands.expire(now_ms);
    }
    pub fn key(self: *Mapper, k: vx.Key, pressed: bool, legacy: bool, now_ms: i64) void {
        if (pressed and k.mods.eql(.{})) {
            if (k.codepoint == vx.Key.page_up) self.actions.log_pages -|= 1;
            if (k.codepoint == vx.Key.page_down) self.actions.log_pages +|= 1;
        }
        if (k.is_repeat and !legacy) return;
        const cp = if (k.codepoint >= 'A' and k.codepoint <= 'Z') k.codepoint + 32 else k.codepoint;
        for (shortcuts, 0..) |shortcut, i| {
            if (cp != shortcut) continue;
            if (pressed and (k.mods.ctrl != (shortcut != vx.Key.f1) or k.mods.alt or k.mods.super)) continue;
            if (pressed and !self.commands.down[i]) switch (i) {
                0, 1 => self.actions.quit = true,
                2 => self.actions.reload = true,
                3 => self.actions.mute = !self.actions.mute,
                4 => self.actions.hud = !self.actions.hud,
                else => unreachable,
            };
            self.commands.set(i, pressed, now_ms);
            // A release can arrive without modifiers. Also release any plain
            // C/M binding so alternating between shortcuts and play never sticks.
            if (pressed) return;
            break;
        }
        if (pressed and (k.mods.ctrl or k.mods.alt or k.mods.super)) return;
        for (bindings, 0..) |b, i| {
            if (b.console) |c| if (c != self.console) continue;
            if (b.wasd) |w| if (w != self.wasd) continue;
            if (cp == b.key) self.keys.set(i, pressed, now_ms);
        }
    }
    pub fn mouse(self: *Mapper, m: vx.Mouse) void {
        self.pos = .{ m.col, m.row };
        const mask: u8 = switch (m.button) {
            .left => 1,
            .right => 2,
            .middle => 4,
            else => 0,
        };
        switch (m.type) {
            .press, .drag => self.mouse_buttons |= mask,
            // X10-style releases do not identify which button was released.
            .release => self.mouse_buttons = if (m.button == .none) 0 else self.mouse_buttons & ~mask,
            // Vaxis distinguishes unbuttoned motion from a drag. Reconcile
            // state here in case a release outside the terminal was lost.
            .motion => self.mouse_buttons = 0,
        }
    }
    pub fn snapshot(self: *const Mapper, v: Viewport, width: u16, height: u16, pixels: bool) Input {
        var input: Input = .{};
        for (bindings, self.keys.down) |b, down| {
            if (down) input.buttons |= b.mask;
        }
        const pos = self.pos orelse return input;
        const x = axis(pos[0], if (pixels) v.x else v.col, if (pixels) v.width else v.cols, width) orelse return input;
        const y = axis(pos[1], if (pixels) v.y else v.row, if (pixels) v.height else v.rows, height) orelse return input;
        input.x = x;
        input.y = y;
        input.mouse = self.mouse_buttons;
        return input;
    }
    fn axis(p: i16, origin: u32, span: u32, target: u16) ?i32 {
        if (p < 0 or target == 0) return null;
        const coordinate: u32 = @intCast(p);
        if (coordinate < origin or coordinate - origin >= span) return null;
        return @intCast(@as(u64, coordinate - origin) * target / span);
    }
};

test "Kitty chord and aliased buttons survive independent releases" {
    var m: Mapper = .{ .wasd = true };
    var parser: vx.Parser = .{};
    const seqs = [_][]const u8{ "\x1b[1;1:1C", "\x1b[122;1:1u", "\x1b[1;1:3C", "\x1b[122;1:3u", "\x1b[122;1:2u" };
    for (seqs, [_]u16{ 2, 18, 16, 0, 0 }) |seq, want| {
        const ev = (try parser.parse(seq, null)).event.?;
        switch (ev) {
            .key_press => |k| m.key(k, true, false, 0),
            .key_release => |k| m.key(k, false, false, 0),
            else => return error.UnexpectedEvent,
        }
        try std.testing.expectEqual(want, m.snapshot(.{}, 128, 128, false).buttons);
    }
    m.key(.{ .codepoint = 'a' }, true, false, 0);
    m.key(.{ .codepoint = vx.Key.left }, true, false, 0);
    m.key(.{ .codepoint = 'a' }, false, false, 0);
    try std.testing.expectEqual(@as(u16, 1), m.snapshot(.{}, 128, 128, false).buttons);
}

test "cell hover and drag follow the viewport and recover from a lost release" {
    const v: Viewport = .{ .col = 3, .row = 2, .cols = 60, .rows = 34 };
    var m: Mapper = .{};
    var p: vx.Parser = .{};
    for ([_][]const u8{
        "\x1b[<35;34;20M", // hover
        "\x1b[<1;34;20M", // middle down
        "\x1b[<33;63;36M", // drag to final cell
        "\x1b[<33;64;36M", // outside right edge
        "\x1b[<35;4;3M", // re-enter without holding a button
    }, [_]Input{
        .{ .x = 120, .y = 68 },
        .{ .x = 120, .y = 68, .mouse = 4 },
        .{ .x = 236, .y = 132, .mouse = 4 },
        .{},
        .{},
    }) |seq, want| {
        m.mouse((try p.parse(seq, null)).event.?.mouse);
        try std.testing.expectEqual(want, m.snapshot(v, 240, 136, false));
    }
}

test "SGR pixel mouse hits the final viewport pixel and releases outside" {
    const v: Viewport = .{ .x = 12, .y = 10, .width = 256, .height = 256 };
    var m: Mapper = .{};
    var p: vx.Parser = .{};
    m.mouse((try p.parse("\x1b[<0;268;266M", null)).event.?.mouse);
    try std.testing.expectEqual(Input{ .x = 127, .y = 127, .mouse = 1 }, m.snapshot(v, 128, 128, true));
    m.mouse((try p.parse("\x1b[<2;268;266M", null)).event.?.mouse);
    try std.testing.expectEqual(@as(u8, 3), m.snapshot(v, 128, 128, true).mouse);
    m.mouse((try p.parse("\x1b[<0;1;1m", null)).event.?.mouse);
    try std.testing.expectEqual(@as(u8, 0), m.snapshot(v, 128, 128, true).mouse);
    m.mouse((try p.parse("\x1b[<34;268;266M", null)).event.?.mouse);
    try std.testing.expectEqual(@as(u8, 2), m.snapshot(v, 128, 128, true).mouse);
}

test "player one defaults and optional WASD have no action/direction overlap" {
    for ([_]Console{ .pico8, .tic80 }) |console| {
        for ([_]bool{ false, true }) |wasd| {
            var m: Mapper = .{ .console = console, .wasd = wasd };
            const pico = console == .pico8;
            const masks = [_]u16{ 16, 32, if (pico) 16 else 0, if (pico) 16 else 0, if (pico) 32 else 0, if (pico) 32 else 0, if (wasd) 1 else if (pico) 0 else 64, if (wasd) 8 else if (pico) 0 else 128, if (wasd) 16 else 0, if (wasd) 32 else 0 };
            for ("zxcnvmaskl", masks) |keycode, mask| {
                const key: vx.Key = .{ .codepoint = keycode };
                m.key(key, true, false, 0);
                try std.testing.expectEqual(mask, m.snapshot(.{}, 128, 128, false).buttons);
                m.key(key, false, false, 0);
                try std.testing.expectEqual(@as(u16, 0), m.snapshot(.{}, 128, 128, false).buttons);
            }
        }
    }
}

test "Ctrl+C and Ctrl+M are shortcuts, not PICO-8 action buttons" {
    var m: Mapper = .{};
    for ("cm") |cp| {
        m.key(.{ .codepoint = cp, .mods = .{ .ctrl = true } }, true, false, 0);
        try std.testing.expectEqual(@as(u16, 0), m.snapshot(.{}, 128, 128, false).buttons);
        m.key(.{ .codepoint = cp }, false, false, 0);
    }
    try std.testing.expect(m.actions.quit and m.actions.mute);
}

test "shortcuts are edges and focus loss clears held keys" {
    var m: Mapper = .{};
    const mute: vx.Key = .{ .codepoint = 'm', .mods = .{ .ctrl = true } };
    m.key(mute, true, false, 0);
    try std.testing.expect(m.actions.mute);
    m.actions = .{};
    m.key(mute, true, false, 0);
    try std.testing.expect(!m.actions.mute);
    m.key(.{ .codepoint = 'm' }, false, false, 0);
    m.key(mute, true, false, 0);
    try std.testing.expect(m.actions.mute);
    m.key(.{ .codepoint = vx.Key.enter }, true, false, 0);
    try std.testing.expectEqual(@as(u16, 256), m.snapshot(.{}, 128, 128, false).buttons);
    m.clear();
    try std.testing.expectEqual(@as(u16, 0), m.snapshot(.{}, 128, 128, false).buttons);
}
