const std = @import("std");
const Stamp = struct { inode: std.Io.File.INode, size: u64, modified: i96 };
fn stamp(io: std.Io, path: []const u8) ?Stamp {
    const s = std.Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    return .{ .inode = s.inode, .size = s.size, .modified = s.mtime.nanoseconds };
}
/// Poll the path, not an open handle: editors commonly replace the inode on save.
pub const Watch = struct {
    seen: ?Stamp,
    changed_at: ?i96 = null,
    pub fn init(io: std.Io, path: []const u8) Watch {
        return .{ .seen = stamp(io, path) };
    }
    pub fn poll(self: *Watch, io: std.Io, path: []const u8, now: i96) bool {
        return self.observe(stamp(io, path), now);
    }
    fn observe(self: *Watch, current: ?Stamp, now: i96) bool {
        if (!std.meta.eql(self.seen, current)) {
            self.seen = current;
            self.changed_at = now;
        }
        if (self.changed_at) |t| if (now - t >= 50 * std.time.ns_per_ms) {
            self.changed_at = null;
            return true;
        };
        return false;
    }
};
test "debounce replacement after unlink" {
    const file: Stamp = .{ .inode = 1, .size = 4, .modified = 1 };
    var w = Watch{ .seen = file };
    const ms = std.time.ns_per_ms;
    try std.testing.expect(!w.observe(null, 0));
    try std.testing.expect(!w.observe(file, 49 * ms));
    try std.testing.expect(!w.observe(file, 60 * ms));
    try std.testing.expect(w.observe(file, 99 * ms));
    try std.testing.expect(!w.observe(file, 110 * ms));
}
