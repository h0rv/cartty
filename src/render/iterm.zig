const std = @import("std");
const geo = @import("geometry.zig");
const Writer = std.Io.Writer;
const Crc32 = std.hash.Crc32;
const base64 = std.base64.standard;

const signature = "\x89PNG\r\n\x1a\n";
const iend = "\x00\x00\x00\x00IEND\xae\x42\x60\x82";
const header = "\x1b[{d};{d}H\x1b]1337;File=inline=1;width={d};height={d};preserveAspectRatio=0;doNotMoveCursor=1:";

// Keep nonfinal writes on base64 triplet boundaries. The first write has
// 43 bytes of PNG and zlib headers, and each stored block adds 5 bytes.
const first_block: usize = 4095;
const block: usize = 4096;

fn idatSize(raw: usize) usize {
    const blocks = 1 + ((raw -| first_block) + block - 1) / block;
    return 2 + 5 * blocks + raw + 4; // zlib header, blocks, Adler-32
}

pub fn packetBound(w: u16, h: u16) usize {
    const raw = (3 * @as(usize, w) + 1) * h;
    const png = 33 + 12 + idatSize(raw) + iend.len;
    return std.fmt.count(header, .{ 65536, 65536, 65535, 65535 }) + base64.Encoder.calcSize(png) + 1;
}

pub fn encode(out: *Writer, v: geo.Viewport, w: u16, h: u16, rgb: []const u8) !void {
    if (v.cols == 0 or v.rows == 0 or w == 0 or h == 0) return;
    const stride = 3 * @as(usize, w);
    var remaining = (stride + 1) * h;
    if (rgb.len != stride * h or idatSize(remaining) > std.math.maxInt(u31)) return error.InvalidImage;

    // WezTerm honors doNotMoveCursor. iTerm2 advances only between image
    // rows, so a bottom-aligned image needs no extra row or trailing LF.
    try out.print(header, .{ @as(u32, v.row) + 1, @as(u32, v.col) + 1, v.cols, v.rows });

    var buf: [43 + 5 + first_block + 8 + iend.len]u8 = undefined;
    var encoded: [base64.Encoder.calcSize(buf.len)]u8 = undefined;
    var png: Writer = .fixed(&buf);
    try png.writeAll(signature);
    try png.writeInt(u32, 13, .big);
    const ihdr_start = png.end;
    try png.writeAll("IHDR");
    try png.writeInt(u32, w, .big);
    try png.writeInt(u32, h, .big);
    try png.writeAll("\x08\x02\x00\x00\x00"); // 8-bit RGB, noninterlaced
    try png.writeInt(u32, Crc32.hash(png.buffered()[ihdr_start..]), .big);
    try png.writeInt(u32, @intCast(idatSize(remaining)), .big);
    var crc_start = png.end;
    try png.writeAll("IDAT\x78\x01");

    var crc = Crc32.init();
    var adler: std.hash.Adler32 = .{};
    var src = rgb;
    var row_left: usize = 0;
    while (remaining != 0) {
        const len: u16 = @intCast(@min(remaining, if (png.end != 0) first_block else block));
        remaining -= len;
        try png.writeByte(@intFromBool(remaining == 0));
        try png.writeInt(u16, len, .little);
        try png.writeInt(u16, ~len, .little);
        const data = try png.writableSlice(len);
        var dest = data;
        while (dest.len != 0) {
            if (row_left == 0) {
                dest[0] = 0; // PNG filter None
                dest = dest[1..];
                row_left = stride;
            }
            const n = @min(dest.len, row_left);
            @memcpy(dest[0..n], src[0..n]);
            src = src[n..];
            dest = dest[n..];
            row_left -= n;
        }
        adler.update(data);
        if (remaining == 0) try png.writeInt(u32, adler.adler, .big);
        crc.update(png.buffered()[crc_start..]);
        crc_start = 0;
        if (remaining == 0) {
            try png.writeInt(u32, crc.final(), .big);
            try png.writeAll(iend);
        }
        try out.writeAll(base64.Encoder.encode(&encoded, png.buffered()));
        png.end = 0;
    }
    try out.writeByte(0x07);
}

test "bottom row placement uses cells and ends at BEL" {
    var buf: [packetBound(1, 1)]u8 = undefined;
    var out: Writer = .fixed(&buf);
    try encode(&out, .{ .row = 23, .col = 4, .cols = 76, .rows = 1 }, 1, 1, &.{ 1, 2, 3 });
    try std.testing.expect(std.mem.startsWith(u8, out.buffered(), "\x1b[24;5H\x1b]1337;File=inline=1;width=76;height=1;preserveAspectRatio=0;doNotMoveCursor=1:"));
    try std.testing.expectEqual(0x07, buf[out.end - 1]);
    try std.testing.expect(std.mem.indexOfScalar(u8, out.buffered(), '\n') == null);
}

test "bounded packet contains a valid native RGB PNG across block boundaries" {
    const t = std.testing;
    const w = 240;
    const h = 136;
    var pixels: [w * h * 3]u8 = undefined;
    for (&pixels, 0..) |*p, i| p.* = @truncate(i);
    var packet: [packetBound(w, h)]u8 = undefined;
    var out: Writer = .fixed(&packet);
    try encode(&out, .{ .row = 10000, .col = 10000, .cols = 20000, .rows = 20000 }, w, h, &pixels);
    try t.expectEqual(packet.len, out.end);
    const payload = packet[std.mem.indexOfScalar(u8, &packet, ':').? + 1 .. packet.len - 1];
    const png = try t.allocator.alloc(u8, try base64.Decoder.calcSizeForSlice(payload));
    defer t.allocator.free(png);
    try base64.Decoder.decode(png, payload);
    try t.expectEqualStrings(signature ++ "\x00\x00\x00\x0dIHDR\x00\x00\x00\xf0\x00\x00\x00\x88\x08\x02\x00\x00\x00", png[0..29]);
    try t.expectEqual(Crc32.hash(png[12..29]), std.mem.readInt(u32, png[29..33], .big));
    try t.expectEqualStrings("IDAT", png[37..41]);
    const end = png.len - iend.len - 4;
    try t.expectEqual(end - 41, std.mem.readInt(u32, png[33..37], .big));
    try t.expectEqual(Crc32.hash(png[37..end]), std.mem.readInt(u32, png[end..][0..4], .big));
    try t.expectEqualStrings(iend, png[end + 4 ..]);
    var input: std.Io.Reader = .fixed(png[41..end]);
    var inflate: std.compress.flate.Decompress = .init(&input, .zlib, &.{});
    var raw: [(w * 3 + 1) * h]u8 = undefined;
    var decoded: Writer = .fixed(&raw);
    try t.expectEqual(raw.len, try inflate.reader.streamRemaining(&decoded));
    for (0..h) |y| {
        const row = raw[y * (w * 3 + 1) ..][0 .. w * 3 + 1];
        try t.expectEqual(0, row[0]);
        try t.expectEqualSlices(u8, pixels[y * w * 3 ..][0 .. w * 3], row[1..]);
    }
}
