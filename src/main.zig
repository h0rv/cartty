const std = @import("std");
const cli = @import("cli.zig");
const Session = @import("session.zig").Session;
const interactive = @import("interactive.zig");
pub const panic = @import("terminal.zig").Panic;

pub fn main(init: std.process.Init) u8 {
    return run(init) catch |err| {
        std.debug.print("cartty: {s}\n", .{@errorName(err)});
        return 1;
    };
}
fn run(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    const command = cli.parse(argv[1..]) catch |err| {
        std.debug.print("cartty: {s}\n{s}", .{ @errorName(err), cli.usage });
        return 1;
    };
    switch (command) {
        .help => try std.Io.File.stdout().writeStreamingAll(init.io, cli.usage),
        .version => try std.Io.File.stdout().writeStreamingAll(init.io, @import("versions").summary),
        .doctor => try @import("doctor.zig").run(init),
        .play => |opts| {
            const data: [:0]const u8 = opts.data_dir orelse blk: {
                const env = init.environ_map;
                const base = env.get("XDG_DATA_HOME") orelse env.get("LOCALAPPDATA") orelse try std.fs.path.join(arena, &.{ env.get("HOME") orelse return error.NoDataDirectory, ".local", "share" });
                break :blk try std.fs.path.joinZ(arena, &.{ base, "cartty", @tagName(opts.console) });
            };
            if (data.len != 0) try std.Io.Dir.cwd().createDirPath(init.io, data);
            var s: Session = .{ .io = init.io, .gpa = init.gpa, .opts = opts, .data_dir = data };
            defer s.deinit();
            const result = if (opts.frames) |n| s.headless(n) else interactive.play(&s, init);
            result catch |err| {
                std.debug.print("cartty: {s}: {s}\n", .{ @errorName(err), if (s.message.len != 0) s.message else opts.path });
                return switch (err) {
                    error.CartLoadFailed, error.CartRuntimeError => 2,
                    error.TerminalInitFailed => 3,
                    else => 1,
                };
            };
        },
    }
    return 0;
}
