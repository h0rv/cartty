const std = @import("std");
const builtin = @import("builtin");
const vx = @import("vaxis");
const ctl = vx.ctlseqs;
const geometry = @import("render/geometry.zig");
const mapping = @import("input/mapper.zig");
const windows = builtin.os.tag == .windows;
const Atomic = std.atomic.Value;
const win = std.os.windows;

pub const Size = geometry.Size;
pub const Capabilities = packed struct(u16) {
    kitty_graphics: bool = false,
    kitty_keyboard: bool = false,
    sync: bool = false,
    in_band_resize: bool = false,
    truecolor: bool = false,
    sixel: bool = false,
    pixel_mouse: bool = false,
    local_shm: bool = false,
    iterm: bool = false,
    padding: u7 = 0,
};
// OSC 1337 has no universal capability query. Only infer it for a direct
// session. Editor terminals can disable image support independently.
fn inferIterm(env: *const std.process.Environ.Map) bool {
    const program = env.get("TERM_PROGRAM") orelse return false;
    if (!std.mem.eql(u8, program, "iTerm.app") and !std.mem.eql(u8, program, "WezTerm")) return false;
    const term = env.get("TERM") orelse "";
    if (std.mem.startsWith(u8, term, "screen") or std.mem.startsWith(u8, term, "tmux")) return false;
    for ([_][]const u8{ "TMUX", "STY", "ZELLIJ", "SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY" }) |key| {
        if (env.contains(key)) return false;
    }
    return true;
}

test "only infer inline images for known direct terminals" {
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("TERM_PROGRAM", "vscode");
    try std.testing.expect(!inferIterm(&env));
    try env.put("TERM_PROGRAM", "WezTerm");
    try std.testing.expect(inferIterm(&env));
    try env.put("TERM_PROGRAM", "iTerm.app");
    try std.testing.expect(inferIterm(&env));
    try env.put("TMUX", "session");
    try std.testing.expect(!inferIterm(&env));
}

pub const Actions = mapping.Actions;
const Event = union(enum) { press: vx.Key, release: vx.Key, mouse: vx.Mouse, leave, blur, resize: vx.Winsize };
const Queue = vx.Queue(Event, 512);
const queries = ctl.csi_u_query ++ "\x1b_Ga=q,i=31,t=d,f=24,s=1,v=1;AAAA\x1b\\" ++
    ctl.decrqm_sync ++ "\x1b[?2048$p" ++ ctl.decrqm_sgr_pixels ++ "\x1bP+q524742\x1b\\" ++ ctl.primary_device_attrs;
// Keep DECSETs separate: use button-motion as a fallback, then request all
// motion (1003) so cartridges see hover without a pressed button.
const track_mouse = "\x1b[?1002h\x1b[?1003h\x1b[?1004h\x1b[?1006h";
const cleanup = "\x1b_Ga=d,d=A,q=2\x1b\\" ++ ctl.csi_u_pop ++ "\x1b[?1016l\x1b[?1006l\x1b[?1004l\x1b[?1003l\x1b[?1002l" ++ ctl.in_band_resize_reset ++ ctl.sync_reset ++ ctl.sgr_reset ++ ctl.show_cursor ++ ctl.rmcup;

var active: Atomic(?*Terminal) = .init(null);
var interrupted: Atomic(bool) = .init(false);

/// One interactive terminal per process. The caller owns its storage and must not move it.
pub const Terminal = struct {
    io: std.Io,
    tty: vx.Tty = undefined,
    output: [4096]u8 = undefined,
    queue: Queue,
    reader: ?std.Io.Future(void) = null,
    mapper: mapping.Mapper = .{},
    size: Size = .{ .cols = 0, .rows = 0 },
    caps: Capabilities = .{},
    found: Atomic(u16) = .init(0),
    probed: std.Io.Event = .unset,
    refresh_size: Atomic(bool) = .init(false),
    subscribed: bool = false,
    keyboard_pushed: Atomic(bool) = .init(false),
    signals: Signals = .{},

    pub fn init(self: *Terminal, io: std.Io, env: *const std.process.Environ.Map) !void {
        if (active.load(.acquire) != null) return error.TerminalAlreadyActive;
        self.* = .{ .io = io, .queue = .init(io) };
        interrupted.store(false, .release);
        try self.signals.install();
        errdefer self.signals.restore();
        self.tty = try vx.Tty.init(io, &self.output);
        active.store(self, .release);
        errdefer self.closeTty();
        if (!windows and !builtin.is_test) {
            try vx.Tty.notifyWinsize(self.resizeHandler());
            self.subscribed = true;
        }
        errdefer self.unsubscribe();
        self.updateSize(try self.tty.getWinsize());
        if (!builtin.is_test) self.reader = try io.concurrent(readTask, .{self});
        errdefer self.stop();
        // Query the active flags *after* pushing. A reply alone does not mean
        // the terminal enabled releases. Flag 8 is needed for letters and Enter.
        self.keyboard_pushed.store(true, .release);
        var probe_object: @import("render/kitty.zig").Shared = .{};
        defer probe_object.deinit();
        const local = !windows and !env.contains("SSH_CONNECTION") and !env.contains("SSH_CLIENT") and !env.contains("SSH_TTY") and !env.contains("TMUX");
        var packet: [512]u8 = undefined;
        var setup = std.Io.Writer.fixed(&packet);
        try setup.writeAll(ctl.smcup ++ ctl.hide_cursor ++ "\x1b[>11u");
        if (local) try probe_object.probe(&setup);
        try setup.writeAll(queries);
        try self.write(setup.buffered());
        if (!builtin.is_test) self.probed.waitTimeout(io, .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(150) } }) catch |err| switch (err) {
            error.Timeout => {},
            else => return err,
        };
        self.probed.set(io); // Ignore replies arriving after the startup deadline.
        self.caps = @bitCast(self.found.load(.acquire));
        self.caps.iterm = inferIterm(env);
        self.caps.local_shm = self.caps.local_shm and self.caps.kitty_graphics and local;
        // Windows reports mouse coordinates from native INPUT_RECORDs in cells.
        // With no measured pixel size the renderer only estimates cell metrics.
        if (windows or self.size.xpixel == 0 or self.size.ypixel == 0) self.caps.pixel_mouse = false;
        if (self.caps.in_band_resize) try self.write(ctl.in_band_resize_set);
        try self.write(if (self.caps.pixel_mouse) track_mouse ++ "\x1b[?1016h" else track_mouse);
    }

    pub fn deinit(self: *Terminal) void {
        self.stop();
        self.unsubscribe();
        self.closeTty();
        self.signals.restore();
    }
    fn closeTty(self: *Terminal) void {
        if (self.keyboard_pushed.load(.acquire)) self.write(cleanup) catch {};
        self.tty.deinit();
        vx.tty.global_tty = null;
        active.store(null, .release);
    }
    fn stop(self: *Terminal) void {
        self.queue.close(error.Closed);
        if (self.reader) |*task| {
            if (windows and !builtin.is_test) self.tty.interruptInput();
            task.cancel(self.io);
            self.reader = null;
        }
    }
    fn resizeCallback(ctx: *anyopaque) void {
        const self: *Terminal = @ptrCast(@alignCast(ctx));
        self.refresh_size.store(true, .release);
    }
    fn resizeHandler(self: *Terminal) vx.Tty.SignalHandler {
        return .{ .context = self, .callback = resizeCallback };
    }
    fn unsubscribe(self: *Terminal) void {
        if (!windows and !builtin.is_test and self.subscribed) vx.Tty.removeWinsize(self.resizeHandler());
    }
    fn updateSize(self: *Terminal, ws: vx.Winsize) void {
        self.size = .{ .rows = ws.rows, .cols = ws.cols, .xpixel = ws.x_pixel, .ypixel = ws.y_pixel };
    }
    pub fn renderCaps(self: *const Terminal) @import("render/renderer.zig").Capabilities {
        return .{
            .kitty = self.caps.kitty_graphics,
            .iterm = self.caps.iterm,
            .sixel = self.caps.sixel,
            .local_shm = self.caps.local_shm,
            .sync_output = self.caps.sync,
        };
    }
    pub fn legacyInput(self: *const Terminal) bool {
        return !windows and !self.caps.kitty_keyboard;
    }

    /// Nonblocking. Read size after polling; recompute the viewport before calling input().
    pub fn poll(self: *Terminal) !Actions {
        const now = std.Io.Timestamp.now(self.io, .awake).toMilliseconds();
        const legacy = self.legacyInput();
        if (legacy) self.mapper.expire(now);
        if (self.refresh_size.swap(false, .acq_rel) and !self.caps.in_band_resize) self.updateSize(try self.tty.getWinsize());
        // Bound the work even if the input thread continuously fills the queue.
        for (0..512) |_| switch (try self.queue.tryPop() orelse break) {
            .press => |k| self.mapper.key(k, true, legacy, now),
            .release => |k| self.mapper.key(k, false, legacy, now),
            .mouse => |m| self.mapper.mouse(m),
            .blur => self.mapper.clear(),
            .leave => {
                self.mapper.pos = null;
                self.mapper.mouse_buttons = 0;
            },
            .resize => |ws| self.updateSize(ws),
        };
        var actions = self.mapper.actions;
        self.mapper.actions = .{};
        actions.quit = actions.quit or interrupted.load(.acquire);
        return actions;
    }
    pub fn input(self: *const Terminal, view: geometry.Viewport, width: u16, height: u16) mapping.Input {
        return self.mapper.snapshot(view, width, height, self.caps.pixel_mouse);
    }
    pub fn write(self: *Terminal, bytes: []const u8) !void {
        if (bytes.len == 0) return;
        const w = self.tty.writer();
        try w.writeAll(bytes);
        try w.flush();
    }
    fn observe(ctx: *anyopaque, bytes: []const u8) void {
        const self: *Terminal = @ptrCast(@alignCast(ctx));
        if (self.probed.isSet()) return;
        const reply = probeReply(bytes);
        if (@as(u16, @bitCast(reply.caps)) != 0) _ = self.found.fetchOr(@bitCast(reply.caps), .release);
        if (reply.done) self.probed.set(self.io);
    }
    fn readTask(self: *Terminal) void {
        self.readEvents() catch |err| self.queue.close(err);
    }
    fn readEvents(self: *Terminal) !void {
        var parser: vx.Parser = .{ .observe = .{ .context = self, .call = observe } };
        if (windows) {
            while (true) try self.enqueue(try self.tty.nextEvent(&parser, null));
        } else {
            var buf: [4096]u8 = undefined;
            var used: usize = 0;
            while (true) {
                try self.io.checkCancel();
                if (used == buf.len) used = 0; // bounded recovery from unterminated strings
                const n = try self.tty.read(buf[used..]);
                if (n == 0) return error.EndOfStream;
                used += n;
                var i: usize = 0;
                while (i < used) {
                    // Escape alone is unbound. Retain it across fragmented reads.
                    if (used - i == 1 and buf[i] == 27) break;
                    const r = parser.parse(buf[i..used], null) catch {
                        i = used;
                        break;
                    };
                    if (r.n == 0) break;
                    i += r.n;
                    if (r.event) |ev| try self.enqueue(ev);
                }
                std.mem.copyForwards(u8, &buf, buf[i..used]);
                used -= i;
            }
        }
    }
    fn enqueue(self: *Terminal, ev: vx.Event) !void {
        // Text and terminal_version borrow parser storage. Never enqueue borrowed data.
        const e: Event = switch (ev) {
            .key_press, .key_release => |k| blk: {
                var key = k;
                key.text = null;
                break :blk if (ev == .key_press) .{ .press = key } else .{ .release = key };
            },
            .mouse => |m| .{ .mouse = m },
            .mouse_leave => .leave,
            .focus_out => .blur,
            .winsize => |s| .{ .resize = s },
            else => return,
        };
        try self.queue.push(e);
    }
};

const Reply = struct { caps: Capabilities = .{}, done: bool = false };
fn probeReply(b: []const u8) Reply {
    const eq = std.mem.eql;
    const prefix = std.mem.startsWith;
    const suffix = std.mem.endsWith;
    var r: Reply = .{};
    if (prefix(u8, b, "\x1b[?") and suffix(u8, b, "c")) {
        r.done = true;
        var it = std.mem.splitScalar(u8, b[3 .. b.len - 1], ';');
        _ = it.next(); // terminal class, not an attribute
        while (it.next()) |attr| if (eq(u8, attr, "4")) {
            r.caps.sixel = true;
        };
    } else if (prefix(u8, b, "\x1b[?") and suffix(u8, b, "u")) {
        const flags = std.fmt.parseUnsigned(u16, b[3 .. b.len - 1], 10) catch return r;
        r.caps.kitty_keyboard = flags & 11 == 11;
    } else if (eq(u8, b, "\x1b_Gi=32;OK\x1b\\")) {
        r.caps.local_shm = true;
    } else if (eq(u8, b, "\x1b_Gi=31;OK\x1b\\")) {
        r.caps.kitty_graphics = true;
    } else if (eq(u8, b, "\x1bP1+r524742\x1b\\") or (prefix(u8, b, "\x1bP1+r524742=") and suffix(u8, b, "\x1b\\"))) {
        r.caps.truecolor = true;
    } else if (prefix(u8, b, "\x1b[?") and suffix(u8, b, "$y")) {
        var it = std.mem.splitScalar(u8, b[3 .. b.len - 2], ';');
        const mode = it.next().?;
        const status = it.next() orelse return r;
        if (it.next() != null or !(eq(u8, status, "1") or eq(u8, status, "2") or eq(u8, status, "3"))) return r;
        if (eq(u8, mode, "2026")) r.caps.sync = true;
        if (eq(u8, mode, "2048")) r.caps.in_band_resize = true;
        if (eq(u8, mode, "1016")) r.caps.pixel_mouse = true;
    }
    return r;
}

fn caught(_: std.posix.SIG) callconv(.c) void {
    interrupted.store(true, .release);
}
fn ctrl(kind: u32) callconv(.winapi) win.BOOL {
    if (kind > 1) return .FALSE;
    interrupted.store(true, .release);
    return .TRUE;
}
extern "kernel32" fn SetConsoleCtrlHandler(*const fn (u32) callconv(.winapi) win.BOOL, win.BOOL) callconv(.winapi) win.BOOL;
extern "kernel32" fn WriteFile(win.HANDLE, [*]const u8, u32, *u32, ?*anyopaque) callconv(.winapi) win.BOOL;
const Signals = if (windows) struct {
    fn install(_: *@This()) !void {
        if (SetConsoleCtrlHandler(ctrl, .TRUE) == .FALSE) return error.SignalInitFailed;
    }
    fn restore(_: *@This()) void {
        _ = SetConsoleCtrlHandler(ctrl, .FALSE);
    }
} else struct {
    hup: std.posix.Sigaction = undefined,
    int: std.posix.Sigaction = undefined,
    term: std.posix.Sigaction = undefined,
    fn install(self: *@This()) !void {
        const action: std.posix.Sigaction = .{ .handler = .{ .handler = caught }, .mask = if (builtin.os.tag == .macos) 0 else std.posix.sigemptyset(), .flags = 0 };
        // Shells may launch us with hangups ignored. Close the audio device
        // and leave the game loop when the controlling terminal goes away.
        std.posix.sigaction(.HUP, &action, &self.hup);
        std.posix.sigaction(.INT, &action, &self.int);
        std.posix.sigaction(.TERM, &action, &self.term);
    }
    fn restore(self: *@This()) void {
        std.posix.sigaction(.HUP, &self.hup, null);
        std.posix.sigaction(.INT, &self.int, null);
        std.posix.sigaction(.TERM, &self.term, null);
    }
};

/// Install with `pub const panic = @import("terminal.zig").Panic` in the executable root.
pub const Panic = std.debug.FullPanic(panicHandler);
fn panicHandler(msg: []const u8, addr: ?usize) noreturn {
    if (!builtin.is_test) if (active.swap(null, .acq_rel)) |t| {
        const bytes: []const u8 = if (t.keyboard_pushed.load(.acquire)) cleanup else "";
        if (windows) {
            var n: u32 = 0;
            _ = WriteFile(t.tty.stdout, bytes.ptr, @intCast(bytes.len), &n, null);
            _ = WriteFile(t.tty.stdout, "\x1b[?9001l", 8, &n, null);
        } else {
            var pos: usize = 0;
            while (pos < bytes.len) {
                const n = std.posix.system.write(t.tty.fd.handle, bytes[pos..].ptr, bytes.len - pos);
                switch (std.posix.errno(n)) {
                    .SUCCESS => if (n == 0) break else {
                        pos += @intCast(n);
                    },
                    .INTR => continue,
                    else => break,
                }
            }
        }
        t.tty.restoreMode();
    };
    std.debug.defaultPanic(msg, addr);
}

test "poll delivers hover without keys and clears a drag on terminal leave" {
    const t = std.testing;
    var term: Terminal = .{ .io = t.io, .queue = .init(t.io), .caps = .{ .pixel_mouse = true } };
    var parser: vx.Parser = .{};
    const v: geometry.Viewport = .{ .x = 8, .y = 16, .width = 240, .height = 136 };
    for ([_][]const u8{
        "\x1b[<35;10;19M", // hover, one-based terminal pixels
        "\x1b[<32;248;152M", // left drag
        "\x1b[<256;248;152M", // mouse leave
        "\x1b[<35;248;152M", // re-enter
    }, [_]mapping.Input{
        .{ .x = 1, .y = 2 },
        .{ .x = 239, .y = 135, .mouse = 1 },
        .{},
        .{ .x = 239, .y = 135 },
    }) |sequence, expected| {
        try term.enqueue((try parser.parse(sequence, null)).event.?);
        _ = try term.poll();
        try t.expectEqual(expected, term.input(v, 240, 136));
    }
}

test "only explicit successful replies enable protocols" {
    try std.testing.expect(probeReply("\x1b[?11u").caps.kitty_keyboard);
    try std.testing.expect(!probeReply("\x1b[?1u").caps.kitty_keyboard);
    try std.testing.expect(probeReply("\x1b[?62;4;22c").caps.sixel);
    try std.testing.expect(!probeReply("\x1b[?4;24c").caps.sixel);
    try std.testing.expect(!probeReply("\x1b[?2026;0$y").caps.sync);
    try std.testing.expect(probeReply("\x1b[?2048;2$y").caps.in_band_resize);
    try std.testing.expect(!probeReply("\x1b_Gi=31;ERROR\x1b\\").caps.kitty_graphics);
    try std.testing.expect(probeReply("\x1b_Gi=32;OK\x1b\\").caps.local_shm);
    try std.testing.expect(!probeReply("\x1b_Gi=32;EPERM\x1b\\").caps.local_shm);
}
test {
    _ = mapping;
    _ = @import("input/legacy_hold.zig");
}
