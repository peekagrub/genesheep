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
    exe_mod.addImport("raddbg", b.dependency("raddbg", .{
        .target = target,
        .optimize = optimize,
        .enabled = false,
    }).module("raddbg"));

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

    const raddbg_dependency = b.dependency("raddbg", .{
        .target = target,
        .optimize = optimize,
        .enabled = true,
    });

    const debug_exe = b.addExecutable(.{
        .name = "genesheep_debug",
        .root_module = exe_mod,
        .use_llvm = true,
    });
    debug_exe.root_module.addImport("raddbg", raddbg_dependency.module("raddbg"));

    const debug_step = b.step("debug", "Run program in raddebugger");

    const debug_run = @import("raddbg").addDebugProgram(raddbg_dependency, debug_exe, .{});
    debug_step.dependOn(&debug_run.step);
}
