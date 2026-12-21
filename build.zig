const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const is_linux = target.result.os.tag == .linux;

    const pty_test_filter = b.option(
        []const u8,
        "pty-test-filter",
        "Only run PTY tests whose names contain this substring",
    );
    const pty_test_module = b.createModule(.{
        .root_source_file = b.path("src/pty.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = target.result.os.tag != .windows,
    });
    if (is_linux) pty_test_module.addCMacro("_FORTIFY_SOURCE", "0");
    const pty_tests = b.addTest(.{
        .root_module = pty_test_module,
        .filters = if (pty_test_filter) |filter| &.{filter} else &.{},
    });
    const run_pty_tests = b.addRunArtifact(pty_tests);
    const pty_test_step = b.step("test-pty", "Run native PTY backend tests");
    pty_test_step.dependOn(&run_pty_tests.step);

    const pty_only = b.option(
        bool,
        "pty-only",
        "Configure only the native PTY test graph",
    ) orelse false;
    if (pty_only) {
        b.default_step = pty_test_step;
        return;
    }

    // Keep terminal/PTY production code in a dependency module. Zig test
    // declarations in dependency modules are not auto-discovered by aggregate
    // root test modules, so Hondo/editor tests can use the real terminal code
    // without re-running native child-process integration tests in their runner.
    const terminal_module = b.createModule(.{
        .root_source_file = b.path("src/terminal.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    if (is_linux) terminal_module.addCMacro("_FORTIFY_SOURCE", "0");

    // Zig 0.16 ReleaseSafe rejects translated Windows CRT helpers emitted by
    // ZLua's C-import layer as unused locals. Keep Zim itself ReleaseSafe while
    // compiling only this third-party C-heavy dependency as ReleaseFast on
    // Windows. Native Zim editor/application modules retain ReleaseSafe checks.
    const zlua_optimize: std.builtin.OptimizeMode = if (target.result.os.tag == .windows and optimize == .ReleaseSafe)
        .ReleaseFast
    else
        optimize;
    const zlua_dep = b.dependency("zlua", .{
        .target = target,
        .optimize = zlua_optimize,
        .lang = .lua54,
    });
    const zlua = zlua_dep.module("zlua");
    zlua.optimize = zlua_optimize;

    const tree_sitter_dep = b.dependency("tree_sitter", .{
        .target = target,
        .optimize = optimize,
    });
    const tree_sitter = tree_sitter_dep.module("tree_sitter");
    const tree_sitter_zig_dep = b.dependency("tree_sitter_zig", .{
        .target = target,
        .optimize = optimize,
        .@"build-shared" = false,
    });
    const tree_sitter_zig = tree_sitter_zig_dep.artifact("tree-sitter-zig");

    const language_module = b.createModule(.{
        .root_source_file = b.path("src/language/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    language_module.addImport("tree-sitter", tree_sitter);
    language_module.linkLibrary(tree_sitter_zig);

    const core_test_filter = b.option(
        []const u8,
        "core-test-filter",
        "Only run core tests whose names contain this substring",
    );
    const core_test_module = b.createModule(.{
        .root_source_file = b.path("src/core_tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    if (is_linux) core_test_module.addCMacro("_FORTIFY_SOURCE", "0");
    core_test_module.addImport("language", language_module);
    core_test_module.addImport("zlua", zlua);
    const core_tests = b.addTest(.{
        .root_module = core_test_module,
        .filters = if (core_test_filter) |filter| &.{filter} else &.{},
    });
    const run_core_tests = b.addRunArtifact(core_tests);

    const language_test_module = b.createModule(.{
        .root_source_file = b.path("src/language/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    language_test_module.addImport("tree-sitter", tree_sitter);
    language_test_module.linkLibrary(tree_sitter_zig);
    const language_tests = b.addTest(.{
        .root_module = language_test_module,
    });
    const run_language_tests = b.addRunArtifact(language_tests);
    const language_test_step = b.step("test-language", "Run headless Tree-sitter language-core tests");
    language_test_step.dependOn(&run_language_tests.step);

    const zls_smoke_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/lsp/zls_smoke.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_zls_smoke_tests = b.addRunArtifact(zls_smoke_tests);
    const zls_smoke_step = b.step("test-zls-smoke", "Run real ZLS stdio lifecycle smoke test");
    zls_smoke_step.dependOn(&run_zls_smoke_tests.step);

    const core_test_step = b.step("test-core", "Run editor/headless tests without Hondo");
    core_test_step.dependOn(&run_core_tests.step);
    core_test_step.dependOn(&run_language_tests.step);

    const headless_only = b.option(
        bool,
        "headless-only",
        "Configure only the pure-Zig editor/headless test graph",
    ) orelse false;
    if (headless_only) {
        b.default_step = core_test_step;
        return;
    }

    // Hondo currently crosses C translation/runtime paths that Zig 0.16 does
    // not handle reliably under ReleaseSafe: Bellard QuickJS trips UB
    // instrumentation on macOS/arm64, and glibc's fortified poll wrapper does
    // not translate cleanly on Linux. Keep Zim's editor/application code
    // ReleaseSafe while building the embedded Hondo runtime as ReleaseFast.
    // The exact resulting executable is exercised by interactive, integration,
    // RPC, packaging, performance, and full-suite CI gates.
    const hondo_optimize: std.builtin.OptimizeMode = if (optimize == .ReleaseSafe)
        .ReleaseFast
    else
        optimize;
    const hondo_dep = b.lazyDependency("hondo", .{
        .target = target,
        .optimize = hondo_optimize,
    }) orelse return;
    const hondo = hondo_dep.module("hondo");
    // Wrap at the same grapheme boundaries used by Hondo's cell grid.
    const uucode = hondo.import_table.get("uucode").?;

    const build_ui = b.addSystemCommand(&.{ "node", "scripts/build-ui.mjs" });
    const ui_step = b.step("ui", "Bundle the Solid/Hondo Zim application chrome");
    ui_step.dependOn(&build_ui.step);

    const app_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "hondo", .module = hondo },
            .{ .name = "uucode", .module = uucode },
            .{ .name = "language", .module = language_module },
            .{ .name = "zlua", .module = zlua },
            .{ .name = "terminal", .module = terminal_module },
        },
    });
    if (is_linux) app_module.addCMacro("_FORTIFY_SOURCE", "0");
    const exe = b.addExecutable(.{
        .name = "zim",
        .root_module = app_module,
    });
    exe.step.dependOn(&build_ui.step);
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    const run_step = b.step("run", "Run Zim");
    run_step.dependOn(&run_cmd.step);

    const integration_module = b.createModule(.{
        .root_source_file = b.path("src/integration_tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "hondo", .module = hondo },
            .{ .name = "uucode", .module = uucode },
            .{ .name = "language", .module = language_module },
            .{ .name = "zlua", .module = zlua },
            .{ .name = "terminal", .module = terminal_module },
        },
    });
    if (is_linux) integration_module.addCMacro("_FORTIFY_SOURCE", "0");
    const integration_tests = b.addTest(.{
        .root_module = integration_module,
    });
    integration_tests.step.dependOn(&build_ui.step);
    const run_integration_tests = b.addRunArtifact(integration_tests);
    const integration_test_step = b.step("test-integration", "Run Hondo/Zim integration tests");
    integration_test_step.dependOn(&run_integration_tests.step);

    const test_step = b.step("test", "Run all Zim tests");
    test_step.dependOn(&run_core_tests.step);
    test_step.dependOn(&run_language_tests.step);
    test_step.dependOn(&run_integration_tests.step);
}
