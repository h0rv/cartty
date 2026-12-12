const std = @import("std");
const Ring = @import("ring_buffer.zig").Ring;
const Device = opaque {};
extern fn cartty_audio_open(rate: u32, channels: u8, state: *State) ?*Device;
extern fn cartty_audio_probe(rate: u32, channels: u8) c_int;
extern fn cartty_audio_start(device: *Device) c_int;
extern fn cartty_audio_stop(device: *Device) c_int;
extern fn cartty_audio_close(device: *Device) void;

const State = struct {
    ring: Ring,
    muted: bool = false,
};

export fn cartty_audio_render(state: *State, samples: [*]i16, frames: u32) void {
    const n = @as(usize, frames) * state.ring.channels;
    _ = state.ring.read(samples[0..n], @atomicLoad(bool, &state.muted, .monotonic));
}

/// Owned by the session. All public methods run on the producer thread.
pub const Sink = struct {
    allocator: std.mem.Allocator,
    playback: ?struct { device: *Device, state: *State } = null,

    pub fn available(spec: anytype) bool {
        return cartty_audio_probe(spec.sample_rate, spec.channels) != 0;
    }

    /// Pass vm.frameSpec() directly. A missing device is not a cart error.
    pub fn init(gpa: std.mem.Allocator, spec: anytype, no_audio: bool) !Sink {
        var sink: Sink = .{ .allocator = gpa };
        if (no_audio) return sink;
        const state = try gpa.create(State);
        errdefer gpa.destroy(state);
        state.* = .{ .ring = try Ring.init(gpa, spec.sample_rate, spec.channels, 100) };
        const device = cartty_audio_open(spec.sample_rate, spec.channels, state) orelse {
            state.ring.deinit(gpa);
            gpa.destroy(state);
            return sink;
        };
        sink.playback = .{ .device = device, .state = state };
        return sink;
    }

    pub fn isNull(self: *const Sink) bool {
        return self.playback == null;
    }

    /// Submit complete interleaved frames. Returns the accepted sample count.
    pub fn write(self: *Sink, samples: []const i16) usize {
        const p = self.playback orelse return samples.len;
        return p.state.ring.write(samples);
    }

    pub fn setMuted(self: *Sink, muted: bool) void {
        if (self.playback) |p| @atomicStore(bool, &p.state.muted, muted, .monotonic);
    }

    /// Reload, same format. Stop first: the producer cannot reset the reader's
    /// cursor while a callback is in flight. Reinitialize for a format change.
    pub fn flush(self: *Sink) void {
        const p = self.playback orelse return;
        if (cartty_audio_stop(p.device) != 0) {
            p.state.ring.clear();
            if (cartty_audio_start(p.device) != 0) return;
        }
        self.deinit(); // Device lost; leave a usable null sink.
    }

    pub fn deinit(self: *Sink) void {
        const p = self.playback orelse return;
        cartty_audio_close(p.device); // Joins the callback before freeing state.
        p.state.ring.deinit(self.allocator);
        self.allocator.destroy(p.state);
        self.playback = null;
    }
};

test "disabled output consumes samples without a device or allocation" {
    var sink = try Sink.init(std.testing.failing_allocator, .{ .sample_rate = 44100, .channels = 2 }, true);
    defer sink.deinit();
    try std.testing.expect(sink.isNull());
    sink.setMuted(true);
    try std.testing.expectEqual(4, sink.write(&.{ 1, 2, 3, 4 }));
    sink.flush();
}

test "opening and reloading output works with or without hardware" {
    var sink = try Sink.init(std.testing.allocator, .{ .sample_rate = 22050, .channels = 1 }, false);
    defer sink.deinit();
    sink.setMuted(true);
    try std.testing.expectEqual(2, sink.write(&.{ 0, 0 }));
    sink.flush();
    try std.testing.expectEqual(2, sink.write(&.{ 0, 0 }));
}

test "callback interprets frame count as stereo pairs" {
    var state: State = .{ .ring = try Ring.init(std.testing.allocator, 44100, 2, 100) };
    defer state.ring.deinit(std.testing.allocator);
    _ = state.ring.write(&.{ 42, -42 });
    var out: [4]i16 = undefined;
    cartty_audio_render(&state, &out, 2);
    try std.testing.expectEqualSlices(i16, &.{ 42, -42, 0, 0 }, &out);
}
