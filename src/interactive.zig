const std = @import("std");
const Session = @import("session.zig").Session;
const Watch = @import("watch.zig").Watch;
const render = @import("render/renderer.zig");
const Terminal = @import("terminal.zig").Terminal;
const Sink = @import("audio/sink.zig").Sink;

pub fn play(s: *Session, init: std.process.Init) !void {
    var watch = Watch.init(s.io, s.opts.path);
    s.reload() catch |err| if (!s.opts.watch) return err;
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
        if (actions.hud) hud = !hud;
        if (actions.mute) {
            mute = !mute;
            sink.setMuted(mute);
        }
        if (actions.reload or (s.opts.watch and watch.poll(s.io, s.opts.path, now))) {
            sink.flush();
            renderer.invalidate();
            s.reload() catch |err| if (!s.opts.watch) return err;
        }
        const caps: render.Capabilities = .{ .kitty = term.caps.kitty_graphics, .sixel = term.caps.sixel, .local_shm = term.caps.local_shm, .sync_output = term.caps.sync };
        const v = render.activeViewport(caps, term.size, .{ .backend = backend, .scale = scale, .status = if (hud or s.message.len > 0) "" else null }, spec.width, spec.height);
        const pcm = s.frame(term.input(v, spec.width, spec.height)) catch |err| blk: {
            if (!s.opts.watch) return err;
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
        const status: ?[]const u8 = if (s.message.len > 0) s.message else if (hud) try std.fmt.bufPrint(&status_buf, "{s} | {s} | {d} FPS{s}{s}", .{ @tagName(s.opts.console), @tagName(render.selectBackend(caps, backend)), fps, if (term.legacyInput()) " | legacy input" else "", if (mute or sink.isNull()) " | muted" else "" }) else null;
        const opts: render.Options = .{ .scale = scale, .backend = backend, .status = status };
        const needed = render.scratchSize(caps, term.size, opts, spec.width, spec.height);
        if (scratch.len < needed) scratch = try s.gpa.realloc(scratch, needed);
        const output = try renderer.encode(caps, term.size, opts, spec.width, spec.height, s.pixels(), scratch);
        if (output.len != 0) try term.write(output);
        next += std.time.ns_per_s / 60;
        const finish = std.Io.Clock.awake.now(s.io).nanoseconds;
        if (next > finish) {
            try std.Io.sleep(s.io, .fromNanoseconds(next - finish), .awake);
        } else if (finish - next > std.time.ns_per_s / 4) next = finish;
    }
}
