const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const core = b.addModule("cardlab-core", .{
        .root_source_file = b.path("cardlab-core/src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const cli = b.addExecutable(.{
        .name = "cardlab",
        .root_module = b.createModule(.{
            .root_source_file = b.path("cardlab-cli/src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "cardlab-core", .module = core }},
        }),
    });
    b.installArtifact(cli);

    const run_cmd = b.addRunArtifact(cli);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    const run_step = b.step("run", "Run the CardLab CLI");
    run_step.dependOn(&run_cmd.step);

    const core_tests = b.addTest(.{ .root_module = core });
    const run_core_tests = b.addRunArtifact(core_tests);
    const test_step = b.step("test", "Run CardLab core tests");
    test_step.dependOn(&run_core_tests.step);

    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm_core = b.addModule("cardlab-core-wasm", .{
        .root_source_file = b.path("cardlab-core/src/root.zig"),
        .target = wasm_target,
        .optimize = optimize,
        .single_threaded = true,
    });
    const wasm = b.addExecutable(.{
        .name = "cardlab",
        .root_module = b.createModule(.{
            .root_source_file = b.path("cardlab-wasm/src/main.zig"),
            .target = wasm_target,
            .optimize = optimize,
            .single_threaded = true,
            .imports = &.{.{ .name = "cardlab-core", .module = wasm_core }},
        }),
    });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.export_memory = true;
    const install_wasm = b.addInstallArtifact(wasm, .{ .dest_sub_path = "web/cardlab.wasm" });
    const wasm_step = b.step("wasm", "Build the CardLab WebAssembly adapter");
    wasm_step.dependOn(&install_wasm.step);

    const install_web = b.addInstallDirectory(.{
        .source_dir = b.path("cardlab-web"),
        .install_dir = .prefix,
        .install_subdir = "web",
        .exclude_extensions = &.{ ".wasm", ".md", ".mjs" },
    });
    const install_web_wasm = b.addInstallFile(wasm.getEmittedBin(), "web/cardlab.wasm");
    install_web.step.dependOn(&install_web_wasm.step);
    const web_step = b.step("web", "Build WASM and install browser assets to zig-out/web");
    web_step.dependOn(&install_web.step);

    const wasm_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("cardlab-wasm/src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "cardlab-core", .module = core }},
        }),
    });
    test_step.dependOn(&b.addRunArtifact(wasm_tests).step);

    const release_check = b.step("release-check", "Verify native build, tests, and WebAssembly release artifacts");
    release_check.dependOn(b.getInstallStep());
    release_check.dependOn(test_step);
    release_check.dependOn(wasm_step);
}
