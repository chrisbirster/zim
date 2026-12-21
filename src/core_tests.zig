const builtin = @import("builtin");

test {
    _ = @import("build_info.zig");
    _ = @import("buffer.zig");
    _ = @import("workspace.zig");
    _ = @import("cli.zig");
    _ = @import("editor.zig");
    _ = @import("js_navigation.zig");
    _ = @import("search.zig");
    _ = @import("pins.zig");
    _ = @import("extmarks.zig");
    _ = @import("plugin_ui.zig");
    _ = @import("jobs.zig");
    _ = @import("session_recovery.zig");
    _ = @import("theme.zig");
    _ = @import("terminal_compat.zig");
    _ = @import("daily_driver.zig");

    // ConPTY integration is exercised by dedicated direct `zig test` CI steps
    // on Windows. Running native PTY children from Zig's aggregate build test
    // runner can keep that runner's IPC process alive after the child exits.
    // Keep the aggregate suite focused on editor/headless coverage there while
    // still running the full native PTY/terminal tests independently.
    if (comptime builtin.os.tag != .windows) {
        _ = @import("pty.zig");
        _ = @import("terminal.zig");
    }

    _ = @import("terminal_screen.zig");
    _ = @import("api.zig");
    _ = @import("lua_runtime.zig");
    _ = @import("plugin_manager.zig");
    _ = @import("plugin_package_tests.zig");
    _ = @import("language_bridge.zig");
    _ = @import("lsp/root.zig");
    _ = @import("lsp_bridge.zig");
    _ = @import("headless.zig");
    _ = @import("rpc/root.zig");
}
