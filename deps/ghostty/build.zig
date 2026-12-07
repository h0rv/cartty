const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const vt = b.dependency("ghostty", .{ .target = target, .optimize = .ReleaseFast, .simd = false, .@"emit-lib-vt" = true });
    const vaxis = b.dependency("vaxis", .{ .target = target, .optimize = optimize }).module("vaxis");
    // The module root must include src/, since production modules use sibling imports.
    const files = b.addWriteFiles();
    _ = files.addCopyDirectory(b.path("../../src"), "src", .{ .include_extensions = &.{".zig"} });
    const root = files.add("src/vt_test_root.zig", "test { _ = @import(\"tests/vt_harness_test.zig\"); }\n");
    const mod = b.createModule(.{ .root_source_file = root, .target = target, .optimize = optimize, .link_libc = true });
    const capture = b.createModule(.{ .root_source_file = b.path("../../src/tests/capture_vaxis.zig"), .target = target, .optimize = optimize });
    capture.addImport("upstream_vaxis", vaxis);
    mod.addImport("vaxis", capture);
    mod.addCSourceFile(.{ .file = b.path("../../src/tests/vt_bridge.c"), .flags = &.{"-std=c11"} });
    mod.linkLibrary(vt.artifact("ghostty-vt-static"));
    const run = b.addRunArtifact(b.addTest(.{ .root_module = mod }));
    b.step("test", "Run the headless terminal integration tests").dependOn(&run.step);
}
