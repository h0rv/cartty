const std = @import("std");
const Session = @import("session.zig").Session;
const Watch = @import("watch.zig").Watch;
const render = @import("render/renderer.zig");
const Terminal = @import("terminal.zig").Terminal;
const Sink = @import("audio/sink.zig").Sink;

const pane = @import("log_pane.zig");
const log_input = @import("log_input.zig");
const geometry = @import("render/geometry.zig");
const vm_mod = @import("vm/backend.zig");

fn appendMessage(ctx: *anyopaque, msg: []const u8) void {
    const log: *pane.LogBuffer = @ptrCast(@alignCast(ctx));
    log.appendVm(msg);
}

pub fn play(s: *Session, init: std.process.Init) !void {
    const log = if (s.opts.logs) try s.gpa.create(pane.LogBuffer) else null;
    defer if (log) |p| s.gpa.destroy(p);
    var log_sink: vm_mod.LogSink = undefined;
    if (log) |p| {
        p.* = .{};
        log_sink = .{ .context = p, .write = appendMessage };
        s.log_sink = &log_sink;
    }
    defer {
        if (s.vm) |vm| vm.setLogSink(null);
        s.log_sink = null;
    }
    // Without a pipe, the keyboard must still belong exclusively to the game.
    var reading_logs = log != null and !(std.Io.File.stdin().isTty(s.io) catch true);
    var drawn_size: ?geometry.Size = null;
    var drawn_revision: u64 = 0;
    var watch = Watch.init(s.io, s.opts.path);
    s.reload() catch |err| if (!s.opts.watch and log == null) return err;
    var term: Terminal = undefined;
    term.init(init.io, init.environ_map) catch return error.TerminalInitFailed;
    defer term.deinit();
    term.mapper.console = s.opts.console;
    term.mapper.wasd = s.opts.wasd;
    const spec = @import("vm/backend.zig").specFor(s.opts.console);
    var sink = try Sink.init(s.gpa, spec, !s.opts.audio);
    defer sink.deinit();
    var renderer: render.Renderer = .{};
    defer renderer.deinit();
    var scratch: []u8 = &.{};
    defer s.gpa.free(scratch);
    var hud = s.opts.hud;
    var mute = false;
    const scale = s.opts.scale;
    const backend = s.opts.backend;
    var next = std.Io.Clock.awake.now(s.io).nanoseconds;
    var window_start = next;
    var count: u32 = 0;
    var fps: u32 = 60;
    while (true) {
        const now = std.Io.Clock.awake.now(s.io).nanoseconds;
        const actions = try term.poll();
        if (actions.quit) return;
        const layout = pane.layout(term.size);
        const region = if (log != null) layout.game else geometry.Region.full(term.size);
        if (log) |p| {
            const rows = layout.logs.rows -| 1;
            p.scroll(@as(i32, actions.log_pages) * rows, rows);
            if (reading_logs) {
                var buf: [8192]u8 = undefined;
                const n = log_input.read(s.io, &buf) catch |err| blk: {
                    p.appendVm("Could not read logs from stdin");
                    if (err == error.Canceled) return err;
                    break :blk @as(?usize, 0);
                };
                if (n) |count_read| if (count_read == 0) {
                    p.eof();
                    reading_logs = false;
                } else p.feed(buf[0..count_read]);
            }
        }
        if (actions.hud) hud = !hud;
        if (actions.mute) {
            mute = !mute;
            sink.setMuted(mute);
        }
        if (actions.reload or (s.opts.watch and watch.poll(s.io, s.opts.path, now))) {
            sink.flush();
            renderer.invalidate();
            s.reload() catch |err| if (!s.opts.watch and log == null) return err;
        }
        const caps: render.Capabilities = .{ .kitty = term.caps.kitty_graphics, .sixel = term.caps.sixel, .local_shm = term.caps.local_shm, .sync_output = term.caps.sync };
        const v = render.activeViewport(caps, term.size, .{ .region = region, .backend = backend, .scale = scale, .status = if (hud or (log == null and s.message.len > 0)) "" else null }, spec.width, spec.height);
        const pcm = s.frame(term.input(v, spec.width, spec.height)) catch |err| blk: {
            if (!s.opts.watch and log == null) return err;
            sink.flush();
            break :blk &.{};
        };
        _ = sink.write(pcm);
        if (s.vm) |vm| if (vm.exited()) return;
        count += 1;
        if (now - window_start >= std.time.ns_per_s) {
            fps = @intCast(@divTrunc(@as(i96, count) * std.time.ns_per_s, now - window_start));
            window_start = now;
            count = 0;
        }
        var status_buf: [640]u8 = undefined;
        const status: ?[]const u8 = if (log == null and s.message.len > 0) s.message else if (hud) try std.fmt.bufPrint(&status_buf, "{s} | {s} | {d} FPS{s}{s}", .{ @tagName(s.opts.console), @tagName(render.selectBackend(caps, backend)), fps, if (term.legacyInput()) " | legacy input" else "", if (mute or sink.isNull()) " | muted" else "" }) else null;
        const opts: render.Options = .{ .region = region, .scale = scale, .backend = backend, .status = status };
        const needed = render.scratchSize(caps, term.size, opts, spec.width, spec.height);
        if (scratch.len < needed) scratch = try s.gpa.realloc(scratch, needed);
        const output = try renderer.encode(caps, term.size, opts, spec.width, spec.height, s.pixels(), scratch);
        if (output.len != 0) try term.write(output);
        if (log) |p| {
            if (drawn_size == null or !std.meta.eql(drawn_size.?, term.size) or drawn_revision != p.revision) {
                const out = term.tty.writer();
                try pane.draw(out, term.size, layout.logs, p);
                try out.flush();
                drawn_size = term.size;
                drawn_revision = p.revision;
            }
        }
        next += std.time.ns_per_s / 60;
        const finish = std.Io.Clock.awake.now(s.io).nanoseconds;
        if (next > finish) {
            try std.Io.sleep(s.io, .fromNanoseconds(next - finish), .awake);
        } else if (finish - next > std.time.ns_per_s / 4) next = finish;
    }
}
