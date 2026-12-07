const std = @import("std");

pub const Console = enum { pico8, tic80 };
pub const FrameSpec = struct { width: u16, height: u16, sample_rate: u32, channels: u8 };
pub const Input = struct { buttons: u16 = 0, x: i32 = 0, y: i32 = 0, mouse: u8 = 0 };
const Handle = *anyopaque;
const Create = *const fn ([*:0]const u8) callconv(.c) ?Handle;
const Destroy = *const fn (Handle) callconv(.c) void;
const Load = *const fn (Handle, [*]const u8, usize, [*:0]const u8) callconv(.c) c_int;
const Step = *const fn (Handle, c_uint, c_int, c_int, c_uint) callconv(.c) void;
const Rgb = *const fn (Handle, [*]u8) callconv(.c) void;
const Audio = *const fn (Handle, [*]i16, usize) callconv(.c) usize;
const Error = *const fn (Handle) callconv(.c) ?[*:0]const u8;
const Ops = struct { create: Create, destroy: Destroy, load: Load, step: Step, rgb: Rgb, audio: Audio, err: Error };
fn ops(comptime prefix: []const u8) Ops {
    return .{
        .create = @extern(Create, .{ .name = prefix ++ "create" }),
        .destroy = @extern(Destroy, .{ .name = prefix ++ "destroy" }),
        .load = @extern(Load, .{ .name = prefix ++ "load" }),
        .step = @extern(Step, .{ .name = prefix ++ "step" }),
        .rgb = @extern(Rgb, .{ .name = prefix ++ "rgb" }),
        .audio = @extern(Audio, .{ .name = prefix ++ "audio" }),
        .err = @extern(Error, .{ .name = prefix ++ "error" }),
    };
}
extern fn cartty_tic_exited(Handle) c_int;
const pico = ops("cartty_pico_");
const tic = ops("cartty_tic_");
pub fn specFor(console: Console) FrameSpec {
    return switch (console) {
        .pico8 => .{ .width = 128, .height = 128, .sample_rate = 22050, .channels = 1 },
        .tic80 => .{ .width = 240, .height = 136, .sample_rate = 44100, .channels = 2 },
    };
}
pub const VmBackend = struct {
    console: Console,
    ptr: Handle,
    api: *const Ops,

    pub fn init(console: Console, data_dir: [:0]const u8) !VmBackend {
        const api = if (console == .pico8) &pico else &tic;
        return .{ .console = console, .ptr = api.create(data_dir.ptr) orelse return error.VmInitFailed, .api = api };
    }
    pub fn deinit(vm: VmBackend) void {
        vm.api.destroy(vm.ptr);
    }
    pub fn loadCart(vm: VmBackend, bytes: []const u8, path: [:0]const u8) !void {
        if (vm.api.load(vm.ptr, bytes.ptr, bytes.len, path.ptr) == 0) return error.CartLoadFailed;
    }
    pub fn step(vm: VmBackend, input: Input) !void {
        vm.api.step(vm.ptr, input.buttons, input.x, input.y, input.mouse);
        if (vm.lastError().len != 0) return error.CartRuntimeError;
    }
    pub fn exited(vm: VmBackend) bool {
        return vm.console == .tic80 and cartty_tic_exited(vm.ptr) != 0;
    }
    pub fn frameSpec(vm: VmBackend) FrameSpec {
        return specFor(vm.console);
    }
    pub fn readRgb24(vm: VmBackend, out: []u8) void {
        const s = vm.frameSpec();
        std.debug.assert(out.len >= @as(usize, s.width) * s.height * 3);
        vm.api.rgb(vm.ptr, out.ptr);
    }
    pub fn readAudio(vm: VmBackend, out: []i16) []i16 {
        return out[0..vm.api.audio(vm.ptr, out.ptr, out.len)];
    }
    pub fn lastError(vm: VmBackend) []const u8 {
        return std.mem.span(vm.api.err(vm.ptr) orelse return "");
    }
};
