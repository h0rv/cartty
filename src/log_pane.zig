//! Fixed-storage log history and terminal pane. No allocation or terminal I/O
//! is needed to ingest data. Only completed records are visible to readers.
const std = @import("std");
const geo = @import("render/geometry.zig");
const vaxis = @import("vaxis");
pub const Region = geo.Region;
pub const Size = geo.Size;
pub const max_lines = 256;
pub const max_line_bytes = 256;

const Line = struct {
    data: [max_line_bytes]u8 = undefined,
    len: usize = 0,
};

const Partial = struct {
    line: Line = .{},
    cr: bool = false,
    truncated: bool = false,

    fn append(p: *Partial, byte: u8) void {
        if (p.line.len == max_line_bytes) {
            p.truncated = true;
            return;
        }
        p.line.data[p.line.len] = byte;
        p.line.len += 1;
    }
};

// Width alone does not identify bidi controls, format controls, invisible
// fillers, or grapheme extenders that some terminals assign their own cell.
fn printable(cp: u21, bytes: []const u8) bool {
    if (cp < 128) return cp >= 32 and cp != 127;
    switch (cp) {
        0x80...0x9f, 0xad, 0x600...0x605, 0x61c, 0x6dd, 0x70f, 0x890...0x891, 0x8e2, 0x115f...0x11ff, 0x17b4...0x17b5, 0x180b...0x180f, 0x200b...0x200f, 0x2028...0x202e, 0x2060...0x206f, 0x3164, 0xd7b0...0xd7ff, 0xfeff, 0xffa0, 0xfff9...0xfffb, 0x110bd, 0x110cd, 0x13430...0x13455, 0x1bca0...0x1bca3, 0x1d173...0x1d17a, 0xe0000...0xe0fff => return false,
        else => {},
    }
    if (vaxis.gwidth.gwidth(bytes, .wcwidth) == 0) return false;
    // Reject anything that attaches to a preceding base, even at the left
    // edge of the log pane (spacing marks and emoji modifiers included).
    var probe: [5]u8 = undefined;
    probe[0] = 'a';
    @memcpy(probe[1..][0..bytes.len], bytes);
    var iter = vaxis.unicode.graphemeIterator(probe[0 .. 1 + bytes.len]);
    return iter.next().?.len == 1;
}

fn sanitize(dest: *Line, p: *const Partial) void {
    const raw = p.line.data[0..if (p.truncated) max_line_bytes - 3 else p.line.len];
    dest.len = 0;
    var i: usize = 0;
    while (i < raw.len) {
        const n = std.unicode.utf8ByteSequenceLength(raw[i]) catch 0;
        if (p.truncated and n > raw.len - i) break;
        if (n != 0 and n <= raw.len - i) {
            const bytes = raw[i..][0..n];
            if (std.unicode.utf8Decode(bytes)) |cp| {
                i += n;
                if (printable(cp, bytes)) {
                    @memcpy(dest.data[dest.len..][0..n], bytes);
                    dest.len += n;
                    continue;
                }
            } else |_| i += 1;
        } else i += 1;
        dest.data[dest.len] = '?';
        dest.len += 1;
    }
    if (p.truncated) {
        @memcpy(dest.data[dest.len..][0..3], "...");
        dest.len += 3;
    }
}

pub const LogBuffer = struct {
    revision: u64 = 0,
    history: [max_lines]Line = undefined,
    first: usize = 0,
    count: usize = 0,
    partial: Partial = .{},
    // Relative index of the first visible record; null follows the tail.
    anchor: ?usize = null,

    /// Oldest is zero. Returned slices are borrowed until the next mutation.
    pub fn lineAt(log: *const LogBuffer, index: usize) ?[]const u8 {
        if (index >= log.count) return null;
        const line = &log.history[(log.first + index) % max_lines];
        return line.data[0..line.len];
    }

    fn commit(log: *LogBuffer, p: *Partial) void {
        sanitize(&log.history[(log.first + log.count) % max_lines], p);
        p.* = .{};
        if (log.count == max_lines) {
            log.first = (log.first + 1) % max_lines;
            if (log.anchor) |a| log.anchor = a -| 1;
        } else log.count += 1;
        log.revision +%= 1;
    }

    fn ingestPartial(log: *LogBuffer, p: *Partial, bytes: []const u8) void {
        for (bytes) |b| {
            if (b == '\n') {
                log.commit(p);
            } else {
                if (p.cr) p.append('\r');
                p.cr = b == '\r';
                if (!p.cr) p.append(b);
            }
        }
    }

    fn finish(log: *LogBuffer, p: *Partial) void {
        if (p.cr) p.append('\r');
        if (p.line.len != 0) log.commit(p);
    }

    pub fn feed(log: *LogBuffer, bytes: []const u8) void {
        log.ingestPartial(&log.partial, bytes);
    }

    pub fn eof(log: *LogBuffer) void {
        log.finish(&log.partial);
    }

    /// Treat each call as a complete message without disturbing partial stdin.
    pub fn appendVm(log: *LogBuffer, message: []const u8) void {
        var p: Partial = .{};
        if (message.len == 0) return log.commit(&p);
        log.ingestPartial(&p, message);
        log.finish(&p);
    }

    pub fn followTail(log: *LogBuffer) void {
        if (log.anchor != null) log.revision +%= 1;
        log.anchor = null;
    }

    pub fn isFollowing(log: *const LogBuffer) bool {
        return log.anchor == null;
    }

    pub fn firstVisible(log: *const LogBuffer, body_rows: u16) usize {
        const last = log.count -| @max(1, body_rows);
        return @min(log.anchor orelse last, last);
    }

    /// A larger pane can bring the tail into view without a scroll event.
    pub fn reflow(log: *LogBuffer, body_rows: u16) void {
        if (body_rows == 0) return;
        if (log.anchor) |a| if (a >= log.count -| body_rows) log.followTail();
    }

    /// Negative moves toward older records. Scrolling down to the end resumes follow.
    pub fn scroll(log: *LogBuffer, delta: i32, body_rows: u16) void {
        log.reflow(body_rows);
        const old = log.anchor;
        if (delta == 0 or body_rows == 0) return;
        const top = log.firstVisible(body_rows);
        if (delta < 0) {
            if (top > 0) log.anchor = top -| @abs(delta);
        } else {
            const next = top +| @as(usize, @intCast(delta));
            log.anchor = if (next >= log.count -| body_rows) null else next;
        }
        if (old != log.anchor) log.revision +%= 1;
    }
};

/// Paint only within the intersection of region and screen. The first row is
/// the title, so scroll's body_rows argument is the clipped height minus one.
pub fn draw(out: *std.Io.Writer, size: Size, region: Region, log: *LogBuffer) !void {
    const pane = region.clipped(size);
    log.reflow(pane.rows -| 1);
    if (pane.cols == 0 or pane.rows == 0) return;
    const top = log.firstVisible(pane.rows - 1);
    try out.writeAll("\x1b[0m");
    for (0..pane.rows) |r| {
        const text: []const u8 = if (r == 0) (if (log.isFollowing()) "Log [tail]" else "Log [paused]") else log.lineAt(top + r - 1) orelse "";
        try out.print("\x1b[{d};{d}H", .{ pane.row + r + 1, pane.col + 1 });
        var n: usize = 0;
        var cells: usize = 0;
        var non_ascii = false;
        while (n < text.len) {
            const len = std.unicode.utf8ByteSequenceLength(text[n]) catch unreachable;
            // Some terminals display ambiguous-width scalars as wide. Reserve
            // two cells per non-ASCII scalar rather than trusting the locale.
            const width: usize = if (len == 1) 1 else 2;
            if (cells + width > pane.cols) break;
            non_ascii = non_ascii or len != 1;
            cells += width;
            n += len;
        }
        if (non_ascii) {
            // Actual width may be smaller. Erase *before* writing to avoid a
            // stale suffix without relying on the terminal's ending column.
            try out.print("\x1b[{d}X", .{pane.cols});
            try out.writeAll(text[0..n]);
        } else {
            try out.writeAll(text[0..n]);
            try out.splatByteAll(' ', pane.cols - cells);
        }
    }
}

pub const Layout = struct { game: Region, logs: Region };
pub const wide_cols = 80;

/// Give the log one third on the left or below. Caller excludes any HUD
/// first. Preserve the only cell for the game if there is no room for both.
pub fn layout(size: Size) Layout {
    var game = Region.full(size);
    var log = game;
    if (size.cols >= wide_cols) {
        log.cols /= 3;
        game.cols -= log.cols;
        game.col += log.cols;
    } else {
        log.rows = if (size.rows < 2) 0 else @max(1, size.rows / 3);
        game.rows -= log.rows;
        log.row += game.rows;
    }
    return .{ .game = game, .logs = log };
}

test "split CRLF, VM boundaries and idempotent EOF" {
    var log: LogBuffer = .{};
    log.feed("one\r");
    try std.testing.expectEqual(0, log.revision);
    log.appendVm("vm\n\n");
    log.feed("\nthree\r!\r");
    log.eof();
    log.eof();
    for ([_][]const u8{ "vm", "", "one", "three?!?" }, 0..) |expected, i| try std.testing.expectEqualStrings(expected, log.lineAt(i).?);
    try std.testing.expect(log.lineAt(4) == null);
    try std.testing.expectEqual(4, log.revision);
}

test "long unterminated input remains one bounded line and cannot inject terminal bytes" {
    var log: LogBuffer = .{};
    for (0..2000) |_| log.feed("123456");
    try std.testing.expectEqual(0, log.count);
    log.feed("\n\x1b]52;bad\x07\x9b\xc2");
    log.feed("\x9b\xe2\x80\xae\xff\x7f\x00\n");
    try std.testing.expectEqual(max_line_bytes, log.lineAt(0).?.len);
    try std.testing.expect(std.mem.endsWith(u8, log.lineAt(0).?, "..."));
    try std.testing.expectEqualStrings("?]52;bad???????", log.lineAt(1).?);
}

test "split UTF-8 survives commit; nonprinting scalars do not" {
    var log: LogBuffer = .{};
    for ("café 世界") |b| log.feed(&.{b});
    log.feed("\u{2067}\u{fe0f}\u{301}\u{200d}\u{9b}\n");
    try std.testing.expectEqualStrings("café 世界?????", log.lineAt(0).?);
    const prefix: [max_line_bytes - 4]u8 = @splat('x');
    log.feed(&prefix);
    log.feed("界12345");
    log.eof();
    try std.testing.expectEqualStrings(&prefix ++ "...", log.lineAt(1).?);
}

test "wide scalar cannot straddle the game boundary" {
    var log: LogBuffer = .{};
    log.appendVm("界界X");
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    for ([_]u16{ 1, 2, 3, 4 }, [_][]const u8{ " ", "\x1b[2X界", "\x1b[3X界", "\x1b[4X界界" }) |cols, body| {
        out.end = 0;
        try draw(&out, .{ .cols = 10, .rows = 2 }, .{ .cols = cols, .rows = 2 }, &log);
        const pos = std.mem.indexOf(u8, out.buffered(), "\x1b[2;1H").?;
        try std.testing.expectEqualStrings(body, out.buffered()[pos + "\x1b[2;1H".len ..]);
    }
}

test "no-op page up stays following; growing to reach tail resumes follow" {
    var log: LogBuffer = .{};
    log.appendVm("a\nb\nc\nd");
    log.scroll(-10, 4);
    try std.testing.expectEqual(4, log.revision);
    try std.testing.expect(log.isFollowing());
    log.scroll(-1, 2);
    try std.testing.expect(!log.isFollowing());
    log.reflow(2);
    try std.testing.expectEqual(5, log.revision);
    log.reflow(3);
    try std.testing.expect(log.isFollowing());
    try std.testing.expectEqual(6, log.revision);
}

test "paused view keeps its record across eviction until that record expires" {
    var log: LogBuffer = .{};
    var buf: [8]u8 = undefined;
    for (0..max_lines) |i| log.appendVm(try std.fmt.bufPrint(&buf, "{d}", .{i}));
    log.scroll(-3, 2);
    try std.testing.expectEqual(max_lines + 1, log.revision);
    const expected = max_lines - 5;
    for (0..expected) |_| log.appendVm("next");
    try std.testing.expectEqualStrings(try std.fmt.bufPrint(&buf, "{d}", .{expected}), log.lineAt(log.firstVisible(2)).?);
    log.appendVm("next");
    try std.testing.expectEqual(0, log.firstVisible(2));
    log.scroll(std.math.maxInt(i32), 2);
    try std.testing.expect(log.isFollowing());
    try std.testing.expectEqual(max_lines - 2, log.firstVisible(2));
}

test "wide and stacked splits tile the terminal including tiny sizes" {
    for ([_]u16{ 0, 1, 2, 79, 80, 111 }) |cols| for ([_]u16{ 0, 1, 2, 25 }) |rows| {
        const l = layout(.{ .cols = cols, .rows = rows });
        if (cols >= wide_cols) {
            try std.testing.expectEqual(0, l.logs.col);
            try std.testing.expectEqual(l.logs.cols, l.game.col);
            try std.testing.expectEqual(cols, l.game.cols + l.logs.cols);
            try std.testing.expectEqual(rows, l.logs.rows);
        } else {
            try std.testing.expectEqual(l.game.rows, l.logs.row);
            try std.testing.expectEqual(rows, l.game.rows + l.logs.rows);
            try std.testing.expectEqual(cols, l.logs.cols);
        }
    };
}

test "draw clips origin, title, records and padding to available cells" {
    var buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    var log: LogBuffer = .{};
    log.appendVm("older\n\x1b[2J\na");
    const screen: Size = .{ .cols = 4, .rows = 4 };
    try draw(&out, screen, .{ .col = 4, .cols = 1, .rows = 3 }, &log);
    try std.testing.expectEqual(0, out.end);
    try draw(&out, screen, .{ .col = 2, .row = 1, .cols = 99, .rows = 99 }, &log);
    try std.testing.expectEqualStrings("\x1b[0m\x1b[2;3HLo\x1b[3;3H?[\x1b[4;3Ha ", out.buffered());
}
