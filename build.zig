const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});

    const optimize = b.standardOptimizeOption(.{});

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const zigimg_dependency = b.dependency("zigimg", .{
        .target = target,
        .optimize = optimize,
    });

    const zigcli_dependency = b.dependency("cli", .{
        .target = target,
        .optimize = optimize,
    });

    const zeit_dependency = b.dependency("zeit", .{
        .target = target,
        .optimize = optimize,
    });

    exe_mod.addImport("zigimg", zigimg_dependency.module("zigimg"));
    exe_mod.addImport("cli", zigcli_dependency.module("cli"));
    exe_mod.addImport("zeit", zeit_dependency.module("zeit"));

    const exe = b.addExecutable(.{
        .name = "genesheep",
        .root_module = exe_mod,
    });

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);

    run_cmd.addPassthruArgs();

    run_cmd.step.dependOn(b.getInstallStep());

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    const exe_unit_tests = b.addTest(.{
        .root_module = exe_mod,
    });

    const run_exe_unit_tests = b.addRunArtifact(exe_unit_tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_exe_unit_tests.step);
}
