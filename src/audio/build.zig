const std = @import("std");

/// Call once on each executable/test module which imports audio/sink.zig.
/// Paths are relative to the cartty repository build root.
pub fn link(b: *std.Build, mod: *std.Build.Module) void {
    mod.link_libc = true;
    mod.addIncludePath(b.path("deps/miniaudio"));
    mod.addCSourceFile(.{ .file = b.path("src/audio/device.c"), .flags = &.{"-std=gnu11"} });
    if (mod.resolved_target.?.result.os.tag == .linux) {
        for ([_][]const u8{ "dl", "pthread", "m" }) |lib| mod.linkSystemLibrary(lib, .{});
    }
}
