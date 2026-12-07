const std = @import("std");
const Session = @import("session.zig").Session;
const vm = @import("vm/backend.zig");

test {
    _ = @import("cli.zig");
    _ = @import("watch.zig");
    _ = @import("render/renderer.zig");
    _ = @import("input/mapper.zig");
    _ = @import("audio/sink.zig");
}

test "TIC cartridge sees A and S as either actions or directions, never both" {
    const Mapper = @import("input/mapper.zig").Mapper;
    for ([_]bool{ false, true }) |wasd| {
        var mapper: Mapper = .{ .console = .tic80, .wasd = wasd };
        const core = try vm.VmBackend.init(.tic80, ".");
        defer core.deinit();
        const script = if (wasd) "function TIC() assert(btn(2) and btn(1) and not btn(6) and not btn(7)) end" else "function TIC() assert(btn(6) and btn(7) and not btn(2) and not btn(1)) end";
        var cart: [256]u8 = undefined;
        cart[0..4].* = .{ 5, @intCast(script.len), 0, 0 }; // TIC code chunk
        @memcpy(cart[4..][0..script.len], script);
        try core.loadCart(cart[0 .. 4 + script.len], "controls.tic");
        for ("as") |cp| mapper.key(.{ .codepoint = cp }, true, false, 0);
        try core.step(mapper.snapshot(.{}, 240, 136, false));
    }
}

test "both real VMs animate and play notes after repeated replacement" {
    inline for (.{ vm.Console.pico8, vm.Console.tic80 }, .{ "tests/fixtures/pulse.p8", "tests/fixtures/pulse.tic" }) |console, path| {
        var s: Session = .{ .io = std.testing.io, .gpa = std.testing.allocator, .opts = .{ .console = console, .path = path }, .data_dir = "." };
        defer s.deinit();
        for (0..3) |_| {
            try s.reload();
            var first: ?u64 = null;
            var moved = false;
            var audible = false;
            for (0..60) |_| {
                const pcm = try s.frame(.{});
                for (pcm) |sample| if (sample != 0) {
                    audible = true;
                    break;
                };
                const hash = std.hash.Wyhash.hash(0, s.pixels());
                if (first == null) first = hash else if (hash != first.?) {
                    moved = true;
                }
            }
            try std.testing.expect(moved);
            try std.testing.expect(audible);
        }
    }
}
