const std = @import("std");

/// Exactly one writer and one reader. Positions count interleaved samples
/// modulo twice the capacity, so full and empty have distinct positions.
pub const Ring = struct {
    samples: []i16,
    channels: u8,
    head: usize = 0,
    tail: usize = 0,

    pub fn init(gpa: std.mem.Allocator, sample_rate: u32, channels: u8, ms: u32) !Ring {
        if (sample_rate == 0 or ms == 0 or (channels != 1 and channels != 2)) return error.InvalidFormat;
        const frames = (@as(u64, sample_rate) * ms + 999) / 1000;
        const count = frames * channels;
        if (count > std.math.maxInt(usize) / 4) return error.CapacityOverflow;
        return .{ .samples = try gpa.alloc(i16, @intCast(count)), .channels = channels };
    }

    pub fn deinit(self: *Ring, gpa: std.mem.Allocator) void {
        gpa.free(self.samples);
    }

    /// Producer only. Drop the newest excess frames; return samples accepted.
    pub fn write(self: *Ring, pcm: []const i16) usize {
        std.debug.assert(pcm.len % self.channels == 0);
        const head = @atomicLoad(usize, &self.head, .monotonic);
        const tail = @atomicLoad(usize, &self.tail, .acquire);
        const used = self.distance(head, tail);
        const n = @min(pcm.len, self.samples.len - used);
        const offset = head % self.samples.len;
        const first = @min(n, self.samples.len - offset);
        @memcpy(self.samples[offset..][0..first], pcm[0..first]);
        @memcpy(self.samples[0 .. n - first], pcm[first..n]);
        @atomicStore(usize, &self.head, (head + n) % (2 * self.samples.len), .release);
        return n;
    }

    fn distance(self: *const Ring, head: usize, tail: usize) usize {
        return if (head >= tail) head - tail else 2 * self.samples.len - tail + head;
    }

    /// Consumer only. Always initialize all output, even on underrun or mute.
    pub fn read(self: *Ring, out: []i16, muted: bool) usize {
        std.debug.assert(out.len % self.channels == 0);
        const tail = @atomicLoad(usize, &self.tail, .monotonic);
        const head = @atomicLoad(usize, &self.head, .acquire);
        const n = @min(out.len, self.distance(head, tail));
        if (muted) {
            @memset(out, 0);
        } else {
            const offset = tail % self.samples.len;
            const first = @min(n, self.samples.len - offset);
            @memcpy(out[0..first], self.samples[offset..][0..first]);
            @memcpy(out[first..n], self.samples[0 .. n - first]);
            @memset(out[n..], 0);
        }
        @atomicStore(usize, &self.tail, (tail + n) % (2 * self.samples.len), .release);
        return n;
    }

    /// Both endpoints must be stopped before clearing.
    pub fn clear(self: *Ring) void {
        self.head = 0;
        self.tail = 0;
    }
};

test "stereo FIFO wraps both cursors, drops whole overflowing frames and pads underruns" {
    var ring = try Ring.init(std.testing.allocator, 30, 2, 100);
    defer ring.deinit(std.testing.allocator);
    var out: [8]i16 = undefined;
    for (0..5) |_| {
        try std.testing.expectEqual(4, ring.write(&.{ 1, 2, 3, 4 }));
        try std.testing.expectEqual(2, ring.read(out[0..2], false));
        try std.testing.expectEqualSlices(i16, &.{ 1, 2 }, out[0..2]);
        try std.testing.expectEqual(4, ring.write(&.{ 5, 6, 7, 8, 9, 10 }));
        try std.testing.expectEqual(0, ring.write(&.{ 11, 12 }));
        try std.testing.expectEqual(6, ring.read(&out, false));
        try std.testing.expectEqualSlices(i16, &.{ 3, 4, 5, 6, 7, 8, 0, 0 }, &out);
    }
}

test "muted frames drain, and clear removes pending cart audio" {
    var ring = try Ring.init(std.testing.allocator, 22050, 1, 100);
    defer ring.deinit(std.testing.allocator);
    try std.testing.expectEqual(2205, ring.samples.len);
    _ = ring.write(&.{ 1, 2, 3 });
    var out: [2]i16 = undefined;
    try std.testing.expectEqual(2, ring.read(&out, true));
    try std.testing.expectEqualSlices(i16, &.{ 0, 0 }, &out);
    _ = ring.read(&out, false);
    try std.testing.expectEqualSlices(i16, &.{ 3, 0 }, &out);
    _ = ring.write(&.{4});
    ring.clear();
    try std.testing.expectEqual(0, ring.read(&out, false));
    try std.testing.expectEqualSlices(i16, &.{ 0, 0 }, &out);
}
