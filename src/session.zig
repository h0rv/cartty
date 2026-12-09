const std = @import("std");
const cli = @import("cli.zig");
const vm_mod = @import("vm/backend.zig");
const Vm = vm_mod.VmBackend;
pub const max_rgb = 240 * 136 * 3;
pub const max_samples = 44100 / 60 * 2;

pub const Session = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    opts: cli.Options,
    data_dir: [:0]const u8,
    vm: ?Vm = null,
    log_sink: ?*const vm_mod.LogSink = null,
    error_buf: [512]u8 = undefined,
    message: []const u8 = "",
    rgb: [max_rgb]u8 = @splat(0),
    pcm: [max_samples]i16 = undefined,
    pub fn deinit(s: *Session) void {
        if (s.vm) |vm| vm.deinit();
    }
    pub fn report(s: *Session, reason: []const u8) void {
        if (s.log_sink) |sink| sink.write(sink.context, reason);
        const n = @min(reason.len, s.error_buf.len);
        // A cart controls its error string; never emit its control sequences on the TTY.
        for (reason[0..n], s.error_buf[0..n]) |c, *out| out.* = if (c >= 32 and c < 127) c else ' ';
        s.message = s.error_buf[0..n];
        // Interactive watch keeps running, so main won't print this failure.
        if (@import("builtin").os.tag != .windows and (s.opts.watch or s.opts.logs) and s.opts.frames == null and
            !(std.Io.File.stderr().isTty(s.io) catch true))
        {
            std.debug.print("cartty: {s}\n", .{s.message});
        }
    }
    pub fn reload(s: *Session) !void {
        if (s.vm) |vm| vm.deinit();
        s.vm = null;
        s.message = "";
        @memset(&s.rgb, 0);
        const bytes = std.Io.Dir.cwd().readFileAlloc(s.io, s.opts.path, s.gpa, .limited(16 * 1024 * 1024)) catch |err| {
            s.report(@errorName(err));
            return error.CartIoError;
        };
        defer s.gpa.free(bytes);
        const vm = Vm.init(s.opts.console, s.data_dir) catch |err| {
            s.report(@errorName(err));
            return err;
        };
        errdefer vm.deinit();
        vm.setLogSink(s.log_sink);
        vm.loadCart(bytes, s.opts.path) catch |err| {
            const reason = vm.lastError();
            s.report(if (reason.len == 0) @errorName(err) else reason);
            return err;
        };
        s.vm = vm;
    }
    pub fn frame(s: *Session, input: vm_mod.Input) ![]const i16 {
        const vm = s.vm orelse return &.{};
        vm.step(input) catch |err| {
            s.report(vm.lastError());
            vm.deinit();
            s.vm = null;
            return err;
        };
        vm.readRgb24(&s.rgb);
        return vm.readAudio(&s.pcm);
    }
    pub fn pixels(s: *const Session) []const u8 {
        return s.rgb[0..if (s.opts.console == .pico8) 128 * 128 * 3 else max_rgb];
    }
    pub fn headless(s: *Session, limit: u64) !void {
        try s.reload();
        var frames: u64 = 0;
        var changed: u64 = 0;
        var nonzero: u64 = 0;
        var previous: ?u64 = null;
        while (frames < limit) {
            const pcm = try s.frame(.{});
            for (pcm) |sample| nonzero += @intFromBool(sample != 0);
            const hash = std.hash.Wyhash.hash(0, s.pixels());
            if (previous == null or previous.? != hash) changed += 1;
            previous = hash;
            frames += 1;
            if (s.vm.?.exited()) break;
        }
        var buf: [256]u8 = undefined;
        var out = std.Io.File.stdout().writer(s.io, &buf);
        try out.interface.print("frames={d} changed_frames={d} nonzero_samples={d}\n", .{ frames, changed, nonzero });
        try out.interface.flush();
    }
};
