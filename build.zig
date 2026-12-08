const std = @import("std");
const pico = @import("src/vm/pico/build.zig");
const tic = @import("src/vm/tic/build.zig");
const audio = @import("src/audio/build.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const all_langs = b.option(bool, "tic80-all-langs", "Include additional TIC-80 scripting languages") orelse true;
    const vaxis = b.dependency("vaxis", .{ .target = target, .optimize = optimize }).module("vaxis");
    const versions = b.addOptions();
    versions.addOption([]const u8, "summary", "cartty 0.1.1 | fake-08 814991a | TIC-80 1.4.1 | libvaxis 0.6.0 | miniaudio 0.11.26\n");
    const exe = b.addExecutable(.{ .name = "cartty", .root_module = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize }) });
    const unit = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("src/unit_tests.zig"), .target = target, .optimize = optimize }) });
    const native_tic = tic.library(b, all_langs, optimize);
    for ([_]*std.Build.Step.Compile{ exe, unit }) |artifact| {
        const mod = artifact.root_module;
        mod.addImport("vaxis", vaxis);
        mod.addOptions("versions", versions);
        audio.link(b, mod);
        pico.link(b, mod);
        native_tic.link(artifact);
    }
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run a cartridge").dependOn(&run.step);
    const tests = b.step("test", "Run unit, cartridge and terminal protocol tests");
    tests.dependOn(&b.addRunArtifact(unit).step);
    const tic_save = b.addExecutable(.{ .name = "tic_save_test", .root_module = b.createModule(.{ .target = target, .optimize = optimize }) });
    tic_save.root_module.addCSourceFile(.{ .file = b.path("src/vm/tic/save_test.cpp"), .flags = &.{ "-std=c++17", "-fexceptions" } });
    native_tic.link(tic_save);
    tests.dependOn(&b.addRunArtifact(tic_save).step);
    if (target.result.os.tag == .windows) {
        for ([_][]const u8{ "tests/fixtures/pulse.p8", "tests/fixtures/pulse.tic" }) |path| {
            const smoke = b.addRunArtifact(exe);
            smoke.addArgs(&.{ "--no-audio", "--headless-frames", "60", path });
            smoke.expectStdOutMatch("frames=60");
            tests.dependOn(&smoke.step);
        }
    } else {
        const smoke = b.addSystemCommand(&.{"sh"});
        smoke.addFileArg(b.path("tests/smoke.sh"));
        smoke.addArtifactArg(exe);
        tests.dependOn(&smoke.step);
    }
    const vt = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test" });
    vt.setCwd(b.path("deps/ghostty"));
    tests.dependOn(&vt.step);
}
