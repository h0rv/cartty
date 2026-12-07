//! Substitute only the physical TTY. Use upstream vaxis events, parser and control sequences.
const std = @import("std");
const upstream = @import("upstream_vaxis");
pub const Cell = upstream.Cell;
pub const Parser = upstream.Parser;
pub const Key = upstream.Key;
pub const Mouse = upstream.Mouse;
pub const Event = upstream.Event;
pub const Queue = upstream.Queue;
pub const Winsize = upstream.Winsize;
pub const ctlseqs = upstream.ctlseqs;
pub const tty = upstream.tty;

pub const Capture = struct {
    writer: std.Io.Writer,
    context: *anyopaque,
    supplyCapabilities: *const fn (*anyopaque) void,
};
pub var capture: ?*Capture = null;
pub const Tty = struct {
    sink: *Capture,
    pub const SignalHandler = upstream.Tty.SignalHandler;
    pub fn init(_: std.Io, _: []u8) !Tty {
        const sink = capture orelse return error.MissingCapture;
        // Production disables its input reader in test builds. Supply the
        // negotiated result, but let Terminal.init write the actual setup.
        sink.supplyCapabilities(sink.context);
        return .{ .sink = sink };
    }
    pub fn getWinsize(_: *Tty) !Winsize {
        return .{ .cols = 8, .rows = 4, .x_pixel = 8, .y_pixel = 8 };
    }
    pub fn writer(self: *Tty) *std.Io.Writer {
        return &self.sink.writer;
    }
    pub fn deinit(_: *Tty) void {}
};
