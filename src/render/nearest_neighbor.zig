/// Source pixel containing the center of destination sample `i`.
/// Integer division selects the higher pixel on an exact boundary.
pub inline fn sourcePixel(i: usize, source: u16, destination: u32) usize {
    return @intCast((@as(u64, i) * source + source / 2) / destination);
}

test "native and integer enlargements repeat each source pixel exactly" {
    const testing = @import("std").testing;
    for (1..5) |scale| {
        const destination: u32 = @intCast(3 * scale);
        for (0..destination) |i| try testing.expectEqual(i / scale, sourcePixel(i, 3, destination));
        for (0..4) |i| try testing.expectEqual(i * scale, destinationEdge(i, 3, destination));
    }
}

test "Sixel run boundaries select the same texels as point sampling" {
    const t = @import("std").testing;
    for (1..33) |src| for (1..49) |dst| {
        const source: u16 = @intCast(src);
        const destination: u32 = @intCast(dst);
        for (0..dst) |i| {
            const pixel = sourcePixel(i, source, destination);
            try t.expect(pixel < src);
            try t.expect(destinationEdge(pixel, source, destination) <= i);
            try t.expect(i < destinationEdge(pixel + 1, source, destination));
        }
    };
}

/// Number of destination centers mapped to the first `count` source pixels.
/// This is the inverse boundary of sourcePixel, for encoders that emit runs.
pub inline fn destinationEdge(count: usize, source: u16, destination: u32) u32 {
    return @intCast((@as(u64, count) * destination + (source - 1) / 2) / source);
}
