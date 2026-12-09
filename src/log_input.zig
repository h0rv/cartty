//! The terminal has its own input handle. Only the log pane reads stdin.
const std = @import("std");
const win = std.os.windows;

extern "kernel32" fn GetFileType(win.HANDLE) callconv(.winapi) u32;
extern "kernel32" fn PeekNamedPipe(win.HANDLE, ?*anyopaque, u32, ?*u32, *u32, ?*u32) callconv(.winapi) win.BOOL;

/// null = nothing available this frame; zero = EOF. Never wait for another
/// line. The caller budgets a single buffer per frame even on a busy pipe.
pub fn read(io: std.Io, buf: []u8) !?usize {
    const file: std.Io.File = .stdin();
    var limit = buf.len;
    if (@import("builtin").os.tag == .windows) {
        switch (GetFileType(file.handle)) {
            1 => {}, // disk file
            3 => { // pipe
                var available: u32 = 0;
                if (PeekNamedPipe(file.handle, null, 0, null, &available, null) == .FALSE) {
                    return if (win.GetLastError() == .BROKEN_PIPE) 0 else error.LogPipeFailed;
                }
                if (available == 0) return null;
                limit = @min(limit, available);
            },
            else => return 0,
        }
    } else {
        var fds = [_]std.c.pollfd{.{ .fd = file.handle, .events = std.c.POLL.IN, .revents = 0 }};
        const n = std.c.poll(&fds, 1, 0);
        if (n < 0) return if (std.posix.errno(n) == .INTR) null else error.LogPollFailed;
        if (n == 0) return null;
    }
    return file.readStreaming(io, &.{buf[0..limit]}) catch |err| switch (err) {
        error.EndOfStream => 0,
        else => return err,
    };
}
