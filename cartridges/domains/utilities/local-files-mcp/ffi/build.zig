// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    // ReleaseSafe by default: searches are fast and every bounds check stays in.
    const optimize = b.option(std.builtin.OptimizeMode, "optimize", "Build mode (default: ReleaseSafe)") orelse .ReleaseSafe;

    const ffi_mod = b.addModule("local_files_mcp", .{
        .root_source_file = b.path("local_files_ffi.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const lib = b.addLibrary(.{ .name = "local_files_mcp", .root_module = ffi_mod, .linkage = .dynamic });
    b.installArtifact(lib);

    const tests = b.addTest(.{ .root_module = ffi_mod });
    const run_tests = b.addRunArtifact(tests);
    // The tests depend on the file system and the kernel, not only on the source.
    run_tests.has_side_effects = true;
    const test_step = b.step("test", "Run the unit and escape tests");
    test_step.dependOn(&run_tests.step);
}
