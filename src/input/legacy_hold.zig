const std = @import("std");

/// Track physical keys rather than button bits: two bindings can hold one button.
pub fn Holds(comptime count: usize) type {
    return struct {
        const Self = @This();
        pub const decay_ms = 140;
        down: [count]bool = @splat(false),
        touched: [count]i64 = @splat(0),

        pub fn set(self: *Self, index: usize, pressed: bool, now_ms: i64) void {
            self.down[index] = pressed;
            self.touched[index] = now_ms;
        }
        pub fn expire(self: *Self, now_ms: i64) void {
            for (&self.down, self.touched) |*down, last| {
                if (now_ms -| last >= decay_ms) down.* = false;
            }
        }
    };
}

test "legacy repeats refresh only their physical key" {
    var keys: Holds(2) = .{};
    keys.set(0, true, 0);
    keys.set(1, true, 0);
    keys.set(0, true, 100);
    keys.expire(140);
    try std.testing.expectEqual([2]bool{ true, false }, keys.down);
    keys.expire(239);
    try std.testing.expect(keys.down[0]);
    keys.expire(240);
    try std.testing.expect(!keys.down[0]);
}
