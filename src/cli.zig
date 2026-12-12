const std = @import("std");
const Console = @import("vm/backend.zig").Console;
const render = @import("render/renderer.zig");

pub const usage =
    \\Usage: cartty [options] <cart.p8 | cart.p8.png | cart.tic | cart.tic.png>
    \\       cartty doctor           Check graphics, input and audio
    \\  --console auto|pico8|tic80
    \\  --backend auto|kitty|iterm|sixel|halfblock|quadrant|compare
    \\  --scale auto|integer|fit    Optional; normally chosen for your display
    \\  --wasd                      Use WASD movement and K/L actions (TIC X/Y: U/I)
    \\  --watch                     Reload when the cartridge changes
    \\  --logs -                    Show stdin and cartridge logs beside the game
    \\  --no-audio                  Play silently
    \\  --hud / --no-hud            Show or hide the status row
    \\  --data-dir PATH             Override the cartridge save directory
    \\  --headless-frames N         Run without a terminal or audio device
    \\  --version
    \\  --help
    \\
;
pub const Options = struct {
    path: [:0]const u8,
    console: Console,
    backend: render.Backend = .auto,
    scale: render.Scale = .auto,
    wasd: bool = false,
    watch: bool = false,
    logs: bool = false,
    hud: bool = false,
    audio: bool = true,
    data_dir: ?[:0]const u8 = null,
    frames: ?u64 = null,
};
pub const Command = union(enum) { help, version, doctor, play: Options };
fn value(args: []const [:0]const u8, i: *usize) ![:0]const u8 {
    i.* += 1;
    if (i.* >= args.len or args[i.*].len == 0) return error.MissingValue;
    return args[i.*];
}
pub fn parse(args: []const [:0]const u8) !Command {
    if (args.len == 1 and eq(args[0], "doctor")) return .doctor;
    var opt: Options = .{ .console = .pico8, .path = "" };
    var console: ?Console = null;
    var positional = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (positional or !std.mem.startsWith(u8, a, "-")) {
            if (opt.path.len != 0) return error.TooManyPaths;
            opt.path = a;
        } else if (eq(a, "--")) {
            positional = true;
        } else if (eq(a, "--help") or eq(a, "-h")) return .help else if (eq(a, "--version")) return .version else if (eq(a, "--console")) {
            const v = try value(args, &i);
            console = if (eq(v, "auto")) null else std.meta.stringToEnum(Console, v) orelse return error.InvalidConsole;
        } else if (eq(a, "--logs")) {
            if (!eq(try value(args, &i), "-")) return error.InvalidLogSource;
            opt.logs = true;
        } else if (eq(a, "--backend")) opt.backend = std.meta.stringToEnum(@TypeOf(opt.backend), try value(args, &i)) orelse return error.InvalidBackend else if (eq(a, "--scale")) opt.scale = std.meta.stringToEnum(@TypeOf(opt.scale), try value(args, &i)) orelse return error.InvalidScale else if (eq(a, "--wasd")) opt.wasd = true else if (eq(a, "--watch")) opt.watch = true else if (eq(a, "--no-audio")) opt.audio = false else if (eq(a, "--hud")) opt.hud = true else if (eq(a, "--no-hud")) opt.hud = false else if (eq(a, "--data-dir")) opt.data_dir = try value(args, &i) else if (eq(a, "--headless-frames")) opt.frames = try std.fmt.parseUnsigned(u64, try value(args, &i), 10) else return error.UnknownOption;
    }
    if (opt.path.len == 0) return error.MissingPath;
    if (opt.logs and opt.frames != null) return error.LogsRequireTerminal;
    opt.console = console orelse detect(opt.path) orelse return error.UnknownConsole;
    return .{ .play = opt };
}
fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
fn detect(path: []const u8) ?Console {
    for ([_][]const u8{ ".p8", ".p8.png" }) |s| if (std.ascii.endsWithIgnoreCase(path, s)) return .pico8;
    for ([_][]const u8{ ".tic", ".tic.png" }) |s| if (std.ascii.endsWithIgnoreCase(path, s)) return .tic80;
    return null;
}
test "doctor needs no cartridge and iterm can be selected explicitly" {
    try std.testing.expect((try parse(&.{"doctor"})) == .doctor);
    try std.testing.expectEqual(render.Backend.iterm, (try parse(&.{ "--backend", "iterm", "game.tic" })).play.backend);
}

test "extension detection and override" {
    try std.testing.expectEqual(render.Scale.auto, (try parse(&.{"game.p8"})).play.scale);
    try std.testing.expectEqual(Console.tic80, (try parse(&.{"game.TIC.png"})).play.console);
    try std.testing.expectEqual(Console.pico8, (try parse(&.{ "--console", "pico8", "--", "-game" })).play.console);
    try std.testing.expect((try parse(&.{ "--watch", "--logs", "-", "game.p8" })).play.logs);
    try std.testing.expectError(error.InvalidLogSource, parse(&.{ "--logs", "file", "game.p8" }));
    try std.testing.expectError(error.LogsRequireTerminal, parse(&.{ "--headless-frames", "1", "--logs", "-", "game.tic" }));
    try std.testing.expectError(error.InvalidBackend, parse(&.{ "--backend", "bad", "game.tic" }));
    try std.testing.expectError(error.MissingValue, parse(&.{"--headless-frames"}));
}
