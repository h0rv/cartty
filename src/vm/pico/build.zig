const std = @import("std");

/// Link the vendored fake-08 core. Paths are relative to cartty's build root.
pub fn link(b: *std.Build, mod: *std.Build.Module) void {
    const native = b.createModule(.{
        .target = mod.resolved_target,
        .optimize = mod.optimize,
        .link_libcpp = true,
    });
    const core = "deps/fake08/source";
    const lua = "deps/fake08/libs/z8lua";
    const png = "deps/fake08/libs/lodepng";
    inline for (.{ core, lua, png }) |dir| native.addIncludePath(b.path(dir));
    // z8lua uses wrapping 16.16 arithmetic and shifts negative fixed point values.
    const flags = &.{ "-std=gnu++17", "-fwrapv", "-fno-sanitize=shift-base" };
    native.addCSourceFiles(.{ .root = b.path(core), .flags = flags, .files = &.{
        "Audio.cpp", "Input.cpp", "cart.cpp", "emojiconversion.cpp", "filehelpers.cpp", "filter.cpp", "fontdata.cpp", "graphics.cpp", "logger.cpp", "mathhelpers.cpp", "nibblehelpers.cpp", "picoluaapi.cpp", "printHelper.cpp", "stringToDataHelpers.cpp", "synth.cpp", "vm.cpp",
    } });
    native.addCSourceFiles(.{ .root = b.path(lua), .language = .cpp, .flags = flags, .files = &.{
        "eris.c", "lapi.c", "lauxlib.c", "lbaselib.c", "lbitlib.c", "lcode.c", "lcorolib.c", "lctype.c", "ldblib.c", "ldebug.c", "ldo.c", "ldump.c", "lfunc.c", "lgc.c", "linit.c", "liolib.c", "llex.c", "lmem.c", "loadlib.c", "lobject.c", "lopcodes.c", "loslib.c", "lparser.c", "lpico8lib.c", "lstate.c", "lstring.c", "lstrlib.c", "ltable.c", "ltablib.c", "ltests.c", "ltm.c", "lundump.c", "lvm.c", "lzio.c",
    } });
    native.addCSourceFiles(.{ .root = b.path(png), .flags = flags, .files = &.{"lodepng.cpp"} });
    native.addCSourceFiles(.{ .root = b.path("src/vm/pico"), .flags = flags, .files = &.{ "bridge.cpp", "host.cpp" } });
    const lib = b.addLibrary(.{ .name = "cartty_pico", .linkage = .static, .root_module = native });
    mod.linkLibrary(lib);
    mod.addIncludePath(b.path("src/vm/pico"));
}
