const std = @import("std");
const builtin = @import("builtin");
const geo = @import("geometry.zig");
const Viewport = geo.Viewport;
const nearest = @import("nearest_neighbor.zig");
const Color = [3]u8;
// Kitty itself rejects dimensions above 10000. Bound mapped RGB storage too,
// including when a peer reports an implausible 65535 x 65535 window.
const max_dimension = 10000;
const max_pixels = 9 * 1024 * 1024;
pub fn natural(size: geo.Size) bool {
    return size.xpixel != 0 and size.ypixel != 0;
}

/// Keep even oversized windows sharp. Cap the image, not the cell grid used
/// for centering and mouse coordinates. Ordinary 4K windows fit unchanged.
pub fn constrain(v: *Viewport, size: geo.Size, hud: bool, w: u16, h: u16) void {
    if (v.width > max_dimension or v.height > max_dimension or @as(u64, v.width) * v.height > max_pixels) {
        const factor = @min(v.width / w, v.height / h, max_dimension / @as(u32, @max(w, h)), std.math.sqrt(max_pixels / (@as(u32, w) * h)));
        v.width = factor * w;
        v.height = factor * h;
        const available = @as(u64, size.ypixel) * (size.rows - @intFromBool(hud)) / size.rows;
        v.col = @intCast(@as(u64, size.xpixel - v.width) * size.cols / (2 * @as(u32, size.xpixel)));
        v.row = @intCast((available - v.height) * size.rows / (2 * @as(u32, size.ypixel)));
        v.x = @as(u32, size.xpixel) * v.col / size.cols;
        v.y = @as(u32, size.ypixel) * v.row / size.rows;
    }
    // Partial cells are covered too (Kitty's effective_num_cols/rows).
    v.cols = @intCast(std.math.divCeil(u64, @as(u64, v.width) * size.cols, size.xpixel) catch unreachable);
    v.rows = @intCast(std.math.divCeil(u64, @as(u64, v.height) * size.rows, size.ypixel) catch unreachable);
}

const Raster = struct {
    rgb: []const u8,
    w: u16,
    h: u16,
    width: u32,
    height: u32,

    fn stride(r: Raster) usize {
        return r.width * 3;
    }
    fn len(r: Raster) usize {
        return r.stride() * r.height;
    }
    fn scaled(r: Raster) bool {
        return r.w != r.width or r.h != r.height;
    }
    fn row(r: Raster, sy: usize, dest: []u8) void {
        const src = r.rgb[sy * r.w * 3 ..][0 .. @as(usize, r.w) * 3];
        if (r.w == r.width) {
            @memcpy(dest, src);
            return;
        }
        const pixels: []Color = std.mem.bytesAsSlice(Color, dest);
        var x: usize = 0;
        for (std.mem.bytesAsSlice(Color, src), 1..) |color, i| {
            const end = nearest.destinationEdge(i, r.w, r.width);
            @memset(pixels[x..end], color);
            x = end;
        }
    }
    fn fill(r: Raster, dest: []u8) void {
        if (!r.scaled()) {
            @memcpy(dest, r.rgb);
            return;
        }
        var offset: usize = 0;
        for (0..r.h) |sy| {
            const end = nearest.destinationEdge(sy + 1, r.h, r.height) * r.stride();
            if (offset == end) continue;
            const row_bytes = dest[offset..][0..r.stride()];
            r.row(sy, row_bytes);
            offset += row_bytes.len;
            while (offset < end) : (offset += row_bytes.len) @memcpy(dest[offset..][0..row_bytes.len], row_bytes);
        }
    }
};
const os = builtin.target.os.tag;
const has_shm = builtin.link_libc and (os == .macos or os == .linux);
pub const delete_images = "\x1b_Ga=d,d=I,i=1,q=2\x1b\\";
var serial = std.atomic.Value(u32).init(0);
/// Kitty unlinks consumed objects. Limit outstanding objects if a terminal stops reading.
pub const Shared = struct {
    id: ?u32 = null,
    next: u2 = 0,
    owned: [4]bool = @splat(false),
    fn name(s: *const Shared, slot: u2, buf: *[32]u8) [:0]const u8 {
        return std.fmt.bufPrintSentinel(buf, "/cartty-{x}-{x}-{d}", .{ @as(u32, @bitCast(std.c.getpid())), s.id.?, slot }, 0) catch unreachable;
    }
    pub fn deinit(s: *Shared) void {
        if (has_shm) {
            var buf: [32]u8 = undefined;
            for (s.owned, 0..) |owned, i| if (owned) {
                _ = std.c.shm_unlink(s.name(@intCast(i), &buf).ptr);
            };
        }
        s.* = .{};
    }
    /// Query the actual terminal, since being local doesn't imply the emulator
    /// can read our shared memory namespace. Keep the object until the reply.
    pub fn probe(s: *Shared, out: *std.Io.Writer) !void {
        var buf: [32]u8 = undefined;
        const path = s.create(.{ .rgb = &.{ 0, 0, 0 }, .w = 1, .h = 1, .width = 1, .height = 1 }, &buf) orelse return;
        try out.print("\x1b_Ga=q,i=32,t=s,f=24,s=1,v=1,S=3;{b64}\x1b\\", .{path});
    }
    fn create(s: *Shared, raster: Raster, buf: *[32]u8) ?[:0]const u8 {
        if (!has_shm) return null;
        if (s.id == null) s.id = serial.fetchAdd(1, .monotonic);
        const slot = s.next;
        s.next +%= 1;
        const path = s.name(slot, buf);
        const flags: std.c.O = .{ .ACCMODE = .RDWR, .CREAT = true, .EXCL = true };
        const fd = std.c.shm_open(path.ptr, @as(c_int, @bitCast(flags)), if (os == .macos) @as(c_uint, 0o600) else @as(std.c.mode_t, 0o600));
        if (fd < 0) return null;
        defer _ = std.c.close(fd);
        // Linux tmpfs truncation can succeed even when writing the mapping
        // would SIGBUS (e.g. a full container /dev/shm). Reserve it first.
        const failed = if (os == .linux) std.os.linux.fallocate(fd, 0, 0, @intCast(raster.len())) != 0 else std.c.ftruncate(fd, @intCast(raster.len())) != 0;
        if (failed) {
            _ = std.c.shm_unlink(path.ptr);
            return null;
        }
        const addr = std.c.mmap(null, raster.len(), .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (@intFromPtr(addr) == std.math.maxInt(usize)) {
            _ = std.c.shm_unlink(path.ptr);
            return null;
        }
        const bytes: [*]u8 = @ptrCast(addr);
        raster.fill(bytes[0..raster.len()]);
        _ = std.c.munmap(@ptrCast(@alignCast(addr)), raster.len());
        s.owned[slot] = true;
        return path;
    }
};
pub fn encode(out: *std.Io.Writer, shared: *Shared, local: bool, exact: bool, v: Viewport, w: u16, h: u16, rgb: []const u8) !void {
    const raster: Raster = .{ .rgb = rgb, .w = w, .h = h, .width = if (exact) v.width else w, .height = if (exact) v.height else h };
    // kitty/graphics.c:grman_update_layers uses src_width/src_height for the
    // destination rectangle when both placement dimensions are omitted.
    try out.print("\x1b[{d};{d}H\x1b_Ga=T,f=24,i=1,p=1,q=2,C=1,s={d},v={d}", .{ v.row + 1, v.col + 1, raster.width, raster.height });
    if (!exact) try out.print(",c={d},r={d}", .{ v.cols, v.rows });
    try out.writeAll(",t=");
    var buf: [32]u8 = undefined;
    if (local) if (shared.create(raster, &buf)) |path| {
        try out.print("s,S={d};{b64}\x1b\\", .{ raster.len(), path });
        return;
    };
    if (raster.scaled()) {
        try out.writeAll("d,o=z,");
        return compressed(out, raster);
    }
    try out.writeAll("d,");
    var rest = rgb;
    while (rest.len != 0) {
        const n = @min(3072, rest.len);
        try out.writeAll(if (n == rest.len) "m=0;" else "m=1;");
        const enc = std.base64.standard.Encoder;
        _ = enc.encode(try out.writableSlice(enc.calcSize(n)), rest[0..n]);
        try out.writeAll("\x1b\\");
        rest = rest[n..];
        if (rest.len != 0) try out.writeAll("\x1b_Gq=2,");
    }
}
// For scaled direct frames the match positions are known without a hash table:
// pixels repeat at distance 3 and scanlines at distance stride. Emit a single
// RFC 1951 fixed-Huffman block. Only one scanline and one APC are buffered.
const Deflate = struct {
    out: *std.Io.Writer,
    chunk: [3072]u8 = undefined,
    used: usize = 0,
    pending: u32 = 0,
    count: u5 = 0,

    fn flush(d: *Deflate, final: bool) !void {
        try d.out.writeAll(if (final) "m=0;" else "m=1;");
        const enc = std.base64.standard.Encoder;
        _ = enc.encode(try d.out.writableSlice(enc.calcSize(d.used)), d.chunk[0..d.used]);
        try d.out.writeAll(if (final) "\x1b\\" else "\x1b\\\x1b_Gq=2,");
        d.used = 0;
    }
    fn byte(d: *Deflate, b: u8) !void {
        if (d.used == d.chunk.len) try d.flush(false);
        d.chunk[d.used] = b;
        d.used += 1;
    }
    fn bits(d: *Deflate, value: u32, n: u5) !void {
        d.pending |= value << d.count;
        d.count += n;
        while (d.count >= 8) {
            try d.byte(@truncate(d.pending));
            d.pending >>= 8;
            d.count -= 8;
        }
    }
    fn symbol(d: *Deflate, s: u16) !void {
        if (s < 144) return d.bits(@bitReverse(@as(u8, @intCast(48 + s))), 8);
        if (s < 256) return d.bits(@bitReverse(@as(u9, @intCast(256 + s))), 9);
        if (s < 280) return d.bits(@bitReverse(@as(u7, @intCast(s - 256))), 7);
        return d.bits(@bitReverse(@as(u8, @intCast(192 + s - 280))), 8);
    }
    // Length and distance codes start with contiguous values, then groups of
    // 4 lengths or 2 distances with one more extra bit per group (RFC 1951 §3.2.5).
    fn code(value: u16, comptime group_bits: u4) struct { index: u16, n: u4, extra: u16 } {
        const n: u4 = @intCast(std.math.log2_int(u16, @max(1, value)) -| group_bits);
        return .{ .index = (value >> n) + (@as(u16, n) << group_bits), .n = n, .extra = value & ((@as(u16, 1) << n) - 1) };
    }
    fn copies(d: *Deflate, length: usize, distance: u16) !void {
        const dist = code(distance - 1, 1);
        var left = length;
        while (left != 0) {
            const n: u16 = @intCast(@min(258, left)); // RGB runs are multiples of 3.
            if (n == 258) try d.symbol(285) else {
                const len = code(n - 3, 2);
                try d.symbol(257 + len.index);
                try d.bits(len.extra, len.n);
            }
            try d.bits(@bitReverse(@as(u5, @intCast(dist.index))), 5);
            try d.bits(dist.extra, dist.n);
            left -= n;
        }
    }
};

fn compressed(out: *std.Io.Writer, r: Raster) !void {
    var d: Deflate = .{ .out = out };
    for (std.compress.flate.Container.zlib.header()) |b| try d.byte(b);
    try d.bits(3, 3); // BFINAL=1, BTYPE=fixed.
    var buf: [max_dimension * 3]u8 = undefined;
    const row = buf[0..r.stride()];
    var a: u64 = 1;
    var b: u64 = 0;
    const prime = 65521;
    var y: u32 = 0;
    for (0..r.h) |sy| {
        const end_y = nearest.destinationEdge(sy + 1, r.h, r.height);
        if (end_y == y) continue;
        r.row(sy, row);
        var x: usize = 0;
        for (1..@as(usize, r.w) + 1) |sx| {
            const end_x = nearest.destinationEdge(sx, r.w, r.width);
            if (end_x == x) continue;
            for (row[x * 3 ..][0..3]) |literal| try d.symbol(literal);
            try d.copies(3 * (end_x - x - 1), 3);
            x = end_x;
        }
        try d.copies((end_y - y - 1) * row.len, @intCast(row.len));
        // Combine the checksum of this row for each repeat without scanning it again.
        const sum = std.hash.Adler32.permute(0, row);
        while (y < end_y) : (y += 1) {
            b = (b + (sum >> 16) + row.len * a) % prime;
            a = (a + (sum & 0xffff)) % prime;
        }
    }
    try d.symbol(256);
    if (d.count != 0) try d.byte(@truncate(d.pending));
    var checksum: [4]u8 = undefined;
    std.mem.writeInt(u32, &checksum, @intCast(b << 16 | a), .big);
    for (checksum) |v| try d.byte(v);
    try d.flush(true);
}

pub fn packetBound(exact: bool, v: Viewport, w: u16, h: u16) u64 {
    const n = @as(u64, w) * h;
    // Each distinct pixel emits <=27 literal bits. Each horizontal run and
    // row group costs one partial match plus one match per full 258 bytes.
    // A fixed match needs <=31 bits (8+5 length, 5+13 distance).
    const bytes = if (!exact or (v.width == w and v.height == h)) 3 * n else blk: {
        const rows: u64 = @min(h, v.height);
        const runs = rows * @min(w, v.width);
        const full_matches = @as(u64, v.width) * v.height * 3 / 258;
        break :blk 8 + 8 * runs + 4 * (rows + full_matches);
    };
    return 4 * ((bytes + 2) / 3) + 32 * ((bytes + 3071) / 3072);
}

test "local Kitty transport publishes a readable RGB object and cleans up" {
    if (!has_shm) return error.SkipZigTest;
    var shared: Shared = .{};
    defer shared.deinit();
    var buf: [256]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    const colors = [4]Color{ .{ 13, 7, 48 }, .{ 255, 0, 0 }, .{ 1, 2, 3 }, .{ 9, 8, 7 } };
    const expected = [_]Color{ colors[0], colors[1], colors[1], colors[2], colors[3], colors[3], colors[2], colors[3], colors[3] };
    const rgb = std.mem.sliceAsBytes(&expected);
    try encode(&out, &shared, true, true, .{ .cols = 2, .rows = 1, .width = 3, .height = 3 }, 2, 2, std.mem.sliceAsBytes(&colors));
    if (!shared.owned[0]) return error.SkipZigTest; // Host policy can disable POSIX shm.
    var path_buf: [32]u8 = undefined;
    const path = shared.name(0, &path_buf);
    var suffix_buf: [96]u8 = undefined;
    const suffix = try std.fmt.bufPrint(&suffix_buf, "s=3,v=3,t=s,S=27;{b64}\x1b\\", .{path});
    try std.testing.expect(std.mem.endsWith(u8, out.buffered(), suffix));
    const flags: std.c.O = .{ .ACCMODE = .RDONLY };
    const fd = std.c.shm_open(path.ptr, @as(c_int, @bitCast(flags)), if (os == .macos) @as(c_uint, 0) else @as(std.c.mode_t, 0));
    try std.testing.expect(fd >= 0);
    defer _ = std.c.close(fd);
    const addr = std.c.mmap(null, rgb.len, .{ .READ = true }, .{ .TYPE = .SHARED }, fd, 0);
    try std.testing.expect(@intFromPtr(addr) != std.math.maxInt(usize));
    defer _ = std.c.munmap(@ptrCast(@alignCast(addr)), rgb.len);
    const bytes: [*]const u8 = @ptrCast(addr);
    try std.testing.expectEqualSlices(u8, rgb, bytes[0..rgb.len]);
}

test "direct chunks have at most 4096 base64 bytes and quiet continuations" {
    var buf: [4500]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    var shared: Shared = .{};
    const rgb: [3075]u8 = @splat(0);
    try encode(&out, &shared, false, false, .{ .cols = 2, .rows = 1 }, 1025, 1, &rgb);
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "s=1025,v=1,c=2,r=1,t=d,") != null);
    const start = std.mem.indexOf(u8, out.buffered(), "m=1;").? + 4;
    try std.testing.expectEqualStrings("\x1b\\\x1b_Gq=2,m=0;AAAA\x1b\\", out.buffered()[start + 4096 ..]);
}
