const std = @import("std");

pub const Library = struct {
    archive: std.Build.LazyPath,
    build_step: ?*std.Build.Step = null,

    pub fn link(lib: Library, artifact: *std.Build.Step.Compile) void {
        const mod = artifact.root_module;
        mod.addObjectFile(lib.archive);
        if (lib.build_step) |step| artifact.step.dependOn(step);
        mod.link_libcpp = true;
        if (mod.resolved_target.?.result.os.tag == .linux) {
            for ([_][]const u8{ "dl", "pthread", "m" }) |name| mod.linkSystemLibrary(name, .{});
        }
    }
};

/// CMake owns upstream's generated headers and language-specific options. Keep
/// its build tree between runs so Ninja can track transitive C header changes.
pub fn library(b: *std.Build, all_langs: bool, optimize: std.builtin.OptimizeMode) Library {
    if (b.option(std.Build.LazyPath, "tic80-archive", "Use a prebuilt cartty_tic_full archive for the selected target")) |archive|
        return .{ .archive = archive };
    const config = if (optimize == .debug) "Debug" else "Release";
    const dir = b.fmt(".zig-cache/tic-{s}-{s}", .{ config, if (all_langs) "full" else "lua" });
    const configure = b.addSystemCommand(&.{
        "cmake",                                    "-S",                                                                    "src/vm/tic",                                           "-B",                                                      dir, "-G", "Ninja", "-DCARTTY_ZIG_ARCHIVE=ON",
        b.fmt("-DCMAKE_BUILD_TYPE={s}", .{config}), b.fmt("-DCARTTY_TIC_CORE_LANGS={s}", .{if (all_langs) "ON" else "OFF"}), b.fmt("-DCMAKE_C_COMPILER={s};cc", .{b.graph.zig_exe}), b.fmt("-DCMAKE_CXX_COMPILER={s};c++", .{b.graph.zig_exe}),
    });
    const compile = b.addSystemCommand(&.{ "cmake", "--build", dir, "--target", "cartty_tic_full", "--parallel", "6" });
    compile.step.dependOn(&configure.step);
    return .{ .archive = b.path(b.fmt("{s}/libcartty_tic_full.a", .{dir})), .build_step = &compile.step };
}
