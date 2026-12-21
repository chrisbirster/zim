const std = @import("std");
const hondo = @import("hondo");
const api_module = @import("api.zig");
const api_observer = @import("api/observer.zig");
const default_leader = @import("default_leader.zig");
const editor_module = @import("editor.zig");
const editor_view = @import("editor_view.zig");
const lua_runtime = @import("lua_runtime.zig");
const terminal_controller = @import("terminal_controller.zig");
const terminal_io = @import("terminal_io.zig");

const ui_bundle = @embedFile("generated/zim_ui.js");
const fallback_width = 80;
const fallback_height = 24;
const resize_poll_ms = 50;
const sequence_wait_ms = 10;
const keyboard_protocol_reset = "\x1b[<u";

const UiAction = enum {
    toggle_tree,
    toggle_zen,
};

const TuiApp = struct {
    allocator: std.mem.Allocator,
    editor: *editor_module.Editor,
    api: *api_module.Api,
    terminal: ?*terminal_controller.Controller = null,
    scene: *hondo.scene.Scene,
    runtime: hondo.runtime.Runtime,
    renderer: hondo.terminal.renderer.Renderer,
    focus: hondo.focus.Manager,
    registry: hondo.native_view.Registry,
    leader: default_leader.State = .{},
    pending_ui_action: ?UiAction = null,
    tree_open: bool = false,
    tree_focused: bool = false,
    window_pending: bool = false,

    fn init(
        allocator: std.mem.Allocator,
        editor: *editor_module.Editor,
        api: *api_module.Api,
        width: usize,
        height: usize,
    ) !TuiApp {
        const scene = try allocator.create(hondo.scene.Scene);
        errdefer allocator.destroy(scene);
        scene.* = try hondo.scene.Scene.init(allocator);
        errdefer scene.deinit();

        var runtime = try hondo.runtime.Runtime.init();
        errdefer runtime.deinit();
        try runtime.installSceneBridge(scene);

        var registry = hondo.native_view.Registry.init(allocator);
        errdefer registry.deinit();
        try registry.register(editor_view.native_type, editor_view.bind(editor));
        errdefer editor_view.unbind(editor);

        try runtime.eval(ui_bundle, "zim-hondo-ui.js");
        errdefer runtime.eval("globalThis.__zimUiDispose?.();", "zim-hondo-ui-dispose.js") catch {};
        try registry.sync(scene);
        try notifyWorkspaceSize(&runtime, &registry, scene, width, height);

        var renderer = try hondo.terminal.renderer.Renderer.init(allocator, width, height);
        errdefer renderer.deinit();

        var app = TuiApp{
            .allocator = allocator,
            .editor = editor,
            .api = api,
            .scene = scene,
            .runtime = runtime,
            .renderer = renderer,
            .focus = .{},
            .registry = registry,
        };
        try app.syncFocus();
        if (editor.project_root != null and editor.currentPath() == null) {
            app.pending_ui_action = .toggle_tree;
            try app.applyPendingUiAction();
        } else {
            try app.focusEditor();
        }
        try app.publishEditorState();
        return app;
    }

    fn attachTerminal(self: *TuiApp, terminal: *terminal_controller.Controller) !void {
        self.terminal = terminal;
        const grid = self.renderer.grid();
        _ = try terminal.resize(grid.width, terminalContentHeight(grid.height));
    }

    fn deinit(self: *TuiApp) void {
        if (self.focus.clear()) |change| {
            hondo.input_events.dispatchFocusChange(&self.runtime, change) catch {};
        }
        self.runtime.eval("globalThis.__zimUiDispose?.();", "zim-hondo-ui-dispose.js") catch {};
        self.registry.deinit();
        editor_view.unbind(self.editor);
        self.renderer.deinit();
        self.runtime.deinit();
        self.scene.deinit();
        self.allocator.destroy(self.scene);
        self.* = undefined;
    }

    fn syncFocus(self: *TuiApp) !void {
        if (try self.focus.syncRequested(self.scene)) |change| {
            try hondo.input_events.dispatchFocusChange(&self.runtime, change);
        }
    }

    fn dispatch(self: *TuiApp, incoming: hondo.terminal.input.Event) !hondo.native_view_runtime.DispatchResult {
        try self.syncFocus();
        const before = api_observer.capture(self.editor);
        // A name prompt owns all keys, including Space, Escape and ':'.
        if (self.tree_focused and editor_view.projectTreePromptActive()) {
            return self.dispatchTree(incoming, before);
        }
        const ex_entry = isExEntryEvent(incoming) and self.editor.mode == .normal;

        // Ex entry is a global TUI action. Do not rely on Hondo focus to route
        // ':' from a native tree/dashboard/overlay back into the editor. Close
        // transient editor-owned pickers, enter command-line mode directly in
        // Zig, then publish that state to the Hondo scene.
        if (ex_entry) {
            self.window_pending = false;
            self.leader.reset();
            if (self.editor.popup.open) self.editor.popupClose();
            if (self.editor.pin_switcher_open) self.editor.closePinSwitcher();
            _ = try self.editor.handleKey(.{ .codepoint = ':' });
            try self.focusEditor();
            try self.publishEditorState();
            try api_observer.emitChanges(self.api, self.editor, before);
            return .{
                .result = .{ .default_prevented = true },
                .path = .native,
            };
        }

        const maybe_event = try self.prepareEvent(incoming);
        if (maybe_event == null) {
            try self.applyPendingUiAction();
            if (self.tree_focused and before.mode == .command_line and !self.editor.commandOpen()) {
                if (self.editor.popup.open or self.editor.pin_switcher_open or before.buffer_id != self.editor.currentBufferConst().id) {
                    self.tree_focused = false;
                } else {
                    try self.focusTree();
                }
            }
            try self.syncFocus();
            try api_observer.emitChanges(self.api, self.editor, before);
            return .{
                .result = .{ .default_prevented = true },
                .path = .native,
            };
        }

        if (self.tree_focused and !self.editor.commandOpen()) {
            return self.dispatchTree(maybe_event.?, before);
        }

        const grid = self.renderer.grid();
        const result = try hondo.native_view_runtime.dispatchInteractive(
            self.allocator,
            &self.runtime,
            self.scene,
            &self.focus,
            &self.registry,
            maybe_event.?,
            grid.width,
            grid.height,
        );
        try self.applyPendingUiAction();
        if (isEscapeEvent(incoming)) {
            try self.registry.sync(self.scene);
            if (self.tree_focused and !self.editor.commandOpen()) try self.focusTree();
        }
        try self.syncFocus();
        try api_observer.emitChanges(self.api, self.editor, before);
        return result;
    }

    fn dispatchTree(self: *TuiApp, event: hondo.terminal.input.Event, before: api_observer.Snapshot) !hondo.native_view_runtime.DispatchResult {
        if (event == .key) {
            switch (try editor_view.dispatchProjectTreeKey(event.key)) {
                .opened => {
                    self.tree_focused = false;
                    try self.focusEditor();
                    try self.publishEditorState();
                },
                .close => {
                    self.pending_ui_action = .toggle_tree;
                    try self.applyPendingUiAction();
                },
                .handled => if (event.key == .codepoint and event.key.codepoint == 'r') try self.publishEditorState(),
                .ignored => {},
            }
        }
        // Unknown tree keys must never edit the buffer behind the explorer.
        try api_observer.emitChanges(self.api, self.editor, before);
        return .{ .result = .{ .default_prevented = true }, .path = .native };
    }

    fn windowKey(self: *TuiApp, key: hondo.terminal.input.Key) !void {
        self.window_pending = false;
        self.leader.reset();
        const cp: u21 = switch (key) {
            .left => 'h',
            .right => 'l',
            .codepoint => |value| value,
            else => return,
        };
        const cycle = cp == 'w' or cp == 0x17;
        if (self.tree_open and (cp == 'h' or (cycle and !self.tree_focused))) {
            self.tree_focused = true;
            try editor_view.revealProjectTreeFile();
            try self.focusTree();
        } else if (self.tree_focused and (cp == 'l' or cycle)) {
            self.tree_focused = false;
            try self.focusEditor();
        } else if (!self.tree_focused) {
            if (cp == 'h') self.editor.previousWindow() else if (cp == 'l' or cycle) self.editor.nextWindow();
        }
        try self.publishEditorState();
    }

    fn focusEditor(self: *TuiApp) !void {
        try self.runtime.eval(
            "globalThis.__zimFocusEditor?.();",
            "zim-focus-editor.js",
        );
        try self.registry.sync(self.scene);
        try self.syncFocus();
    }

    fn focusTree(self: *TuiApp) !void {
        try self.runtime.eval(
            "globalThis.__zimFocusTree?.();",
            "zim-focus-tree.js",
        );
        try self.registry.sync(self.scene);
        try self.syncFocus();
    }

    fn applyPendingUiAction(self: *TuiApp) !void {
        const action = self.pending_ui_action orelse return;
        self.pending_ui_action = null;
        switch (action) {
            .toggle_tree => {
                self.tree_open = !self.tree_open;
                self.tree_focused = self.tree_open;
                try self.runtime.eval(
                    "globalThis.__zimToggleTree?.();",
                    "zim-toggle-tree.js",
                );
            },
            .toggle_zen => {
                self.tree_focused = false;
                try self.runtime.eval("globalThis.__zimToggleZen?.();", "zim-toggle-zen.js");
            },
        }
        try self.registry.sync(self.scene);
        try self.syncFocus();
        if (action == .toggle_tree) try self.publishEditorState();
    }

    fn dispatchTerminal(self: *TuiApp, event: hondo.terminal.input.Event) !bool {
        const terminal = self.terminal orelse return false;
        if (!terminal.isVisible()) return false;

        switch (event) {
            .key => |key| switch (key) {
                .escape => terminal.hide(),
                .ctrl_c => terminal.input("\x03") catch {},
                .enter => terminal.input("\r") catch {},
                .backspace => terminal.input("\x7f") catch {},
                .tab => terminal.input("\t") catch {},
                .shift_tab => terminal.input("\x1b[Z") catch {},
                .up => terminal.input("\x1b[A") catch {},
                .down => terminal.input("\x1b[B") catch {},
                .right => terminal.input("\x1b[C") catch {},
                .left => terminal.input("\x1b[D") catch {},
                .codepoint => |cp| {
                    var encoded: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(cp, &encoded) catch 0;
                    if (len != 0) terminal.input(encoded[0..len]) catch {};
                },
            },
            .mouse, .focus => {},
        }
        return true;
    }

    fn prepareEvent(self: *TuiApp, incoming: hondo.terminal.input.Event) !?hondo.terminal.input.Event {
        return switch (incoming) {
            .key => |key| if (try self.prepareKey(key)) |prepared| .{ .key = prepared } else null,
            else => incoming,
        };
    }

    fn prepareKey(self: *TuiApp, key: hondo.terminal.input.Key) !?hondo.terminal.input.Key {
        if (self.window_pending) {
            try self.windowKey(key);
            return null;
        }
        if (key == .codepoint and key.codepoint == 0x17 and self.editor.mode == .normal and
            !self.editor.popup.open and !self.editor.pin_switcher_open)
        {
            self.window_pending = true;
            return null;
        }

        if (key == .enter and self.editor.commandOpen()) {
            if (try self.executePublicCommandLine()) return null;

            // Command-line submission is global editor grammar, just like Ex entry.
            // Once Zim owns a command/search prompt, do not depend on the currently
            // focused Hondo native view to route Enter back into the editor.
            _ = try self.editor.handleKey(.enter);
            try self.publishEditorState();
            return null;
        }

        if (key == .escape) self.leader.reset();

        switch (key) {
            .codepoint => |cp| {
                const was_pending = self.leader.pending;
                const action = self.leader.consume(self.editor, cp);
                if (action) |selected| {
                    switch (selected) {
                        .explorer => self.pending_ui_action = .toggle_tree,
                        .zen => self.pending_ui_action = .toggle_zen,
                        .alternate, .format, .pin_add, .pin_list => {
                            self.tree_focused = false;
                            try self.focusEditor();
                            try self.queueEx(switch (selected) {
                                .alternate => "b#",
                                .format => "format",
                                .pin_add => "PinAdd",
                                .pin_list => "PinList",
                                else => unreachable,
                            });
                            return .enter;
                        },
                    }
                    return null;
                }
                if (was_pending or (cp == default_leader.leader and self.leader.pending)) return null;
            },
            else => if (self.editor.mode != .normal or self.editor.commandOpen()) self.leader.reset(),
        }

        if (self.tree_focused and !self.editor.commandOpen()) return key;
        return switch (key) {
            .codepoint => |cp| blk: {
                const buffer_id = self.editor.currentBufferConst().id;
                if (self.api.keymaps.find(.{ .buffer = buffer_id }, self.editor.mode, cp)) |mapping| {
                    break :blk .{ .codepoint = mapping.to };
                }
                break :blk key;
            },
            else => key,
        };
    }

    fn queueEx(self: *TuiApp, command: []const u8) !void {
        _ = try self.editor.handleKey(.{ .codepoint = ':' });
        for (command) |byte| _ = try self.editor.handleKey(.{ .codepoint = byte });
    }

    fn executePublicCommandLine(self: *TuiApp) !bool {
        var display_buffer: [1024]u8 = undefined;
        const display = self.editor.commandDisplay(&display_buffer);
        if (display.len < 2 or display[0] != ':') return false;
        const command = std.mem.trim(u8, display[1..], " \t");
        if (command.len == 0) return false;

        const split = std.mem.indexOfAny(u8, command, " \t") orelse command.len;
        const name = command[0..split];
        const args = if (split < command.len)
            std.mem.trimStart(u8, command[split..], " \t")
        else
            "";

        if (std.mem.eql(u8, name, "w") or std.mem.eql(u8, name, "write")) {
            _ = try self.editor.handleKey(.escape);
            if (try self.api.writeCurrent(self.editor) and self.tree_open and !self.tree_focused)
                try editor_view.revealProjectTreeFile();
            try self.publishEditorState();
            return true;
        }

        if (self.api.commands.find(name) != null) {
            // Leave command-line mode before invoking the command. Dispatching a
            // synthetic Escape afterwards would also close any popup the command
            // intentionally created (for example :help or :checkhealth).
            _ = try self.editor.handleKey(.escape);
            try self.api.commandExecute(self.editor, name, args);
            try self.publishEditorState();
            return true;
        }
        return false;
    }

    fn publishEditorState(self: *TuiApp) !void {
        try editor_view.publishBoundEditorState(&self.registry, self.scene);
        try hondo.native_view_runtime.flushNotifications(&self.runtime, &self.registry);
        try self.registry.sync(self.scene);
        try self.syncFocus();
    }

    fn render(self: *TuiApp) !void {
        const grid = self.renderer.grid();
        try hondo.native_view_renderer.render(self.scene, &self.registry, grid);
        // Keep live coordinates native. Ordinary motion and insert keystrokes
        // do not need to serialize the editor state or enter JavaScript.
        if (grid.height != 0 and grid.width >= 32) {
            const pos = self.editor.cursorPosition();
            const ext = std.fs.path.extension(self.editor.currentPath() orelse "");
            const filetype = if (std.mem.eql(u8, ext, ".md")) "markdown" else if (std.mem.eql(u8, ext, ".js")) "javascript" else if (ext.len > 1) ext[1..] else "";
            var buf: [96]u8 = undefined;
            const label = std.fmt.bufPrint(&buf, " {s}{s} {d}:{d} ", .{
                if (self.editor.currentBufferConst().modified) "[+] " else "", if (filetype.len <= 16) filetype else "", pos.line, pos.column,
            }) catch "";
            const width = @min(hondo.cell_grid.displayWidth(label), grid.width / 2);
            const y = grid.height - 1;
            const style = (grid.get(grid.width - 1, y) orelse hondo.cell_grid.Cell{}).style;
            try grid.paintUtf8Styled(grid.width - width, y, label, width, style);
        }
        try self.paintTerminal();
    }

    fn paintTerminal(self: *TuiApp) !void {
        const terminal = self.terminal orelse return;
        const screen = terminal.screen() orelse return;
        const grid = self.renderer.grid();
        if (grid.width == 0 or grid.height == 0) return;

        for (0..grid.height) |y| {
            for (0..grid.width) |x| try grid.setStyled(x, y, ' ', .{});
        }

        const content_height = @min(screen.rows, terminalContentHeight(grid.height));
        const content_width = @min(screen.columns, grid.width);
        for (0..content_height) |y| {
            for (0..content_width) |x| {
                try grid.setStyled(x, y, screen.cell(y, x) orelse ' ', .{});
            }
        }

        const status_y = grid.height - 1;
        var status_buffer: [160]u8 = undefined;
        const status = if (terminal.snapshot()) |snapshot|
            std.fmt.bufPrint(
                &status_buffer,
                " TERMINAL #{d} {s} · Esc editor · Ctrl-C interrupt ",
                .{ snapshot.id, @tagName(snapshot.status) },
            ) catch " TERMINAL · Esc editor · Ctrl-C interrupt "
        else
            " TERMINAL · Esc editor · Ctrl-C interrupt ";
        try grid.paintUtf8Styled(0, status_y, status, grid.width, .{ .attributes = .{ .dim = true } });

        if (screen.cursor_y < content_height and screen.cursor_x < content_width) {
            if (grid.get(screen.cursor_x, screen.cursor_y)) |cell| {
                if (cell.kind == .lead) {
                    var style = cell.style;
                    style.attributes.reverse = true;
                    try grid.setGraphemeStyled(screen.cursor_x, screen.cursor_y, cell.grapheme, cell.width, style);
                } else {
                    try grid.setStyled(screen.cursor_x, screen.cursor_y, ' ', .{ .attributes = .{ .reverse = true } });
                }
            }
        }
    }

    fn resize(self: *TuiApp, width: usize, height: usize) !bool {
        var changed = try self.renderer.resize(width, height);
        if (changed) try notifyWorkspaceSize(&self.runtime, &self.registry, self.scene, width, height);
        if (self.terminal) |terminal| {
            if (try terminal.resize(width, terminalContentHeight(height))) changed = true;
        }
        return changed;
    }

    fn writeFrame(self: *TuiApp) !void {
        try self.render();
        const bytes = try self.renderer.encode();
        defer self.allocator.free(bytes);
        if (bytes.len != 0) try terminal_io.writeAll(terminal_io.stdout_fd, bytes);
    }
};

fn terminalContentHeight(height: usize) usize {
    return @max(@as(usize, 1), height -| 1);
}

fn v1InputFeaturesBeginSequence(allocator: std.mem.Allocator) ![]u8 {
    return std.mem.concat(allocator, u8, &.{
        keyboard_protocol_reset,
        hondo.terminal.control.enable_mouse_buttons,
        hondo.terminal.control.enable_sgr_mouse,
        hondo.terminal.control.enable_focus_events,
    });
}

fn v1InputFeaturesRestoreSequence(allocator: std.mem.Allocator) ![]u8 {
    return std.mem.concat(allocator, u8, &.{
        keyboard_protocol_reset,
        hondo.terminal.control.disable_focus_events,
        hondo.terminal.control.disable_sgr_mouse,
        hondo.terminal.control.disable_mouse_buttons,
    });
}

fn notifyWorkspaceSize(
    runtime: *hondo.runtime.Runtime,
    registry: *hondo.native_view.Registry,
    scene: *hondo.scene.Scene,
    width: usize,
    height: usize,
) !void {
    var payload_buffer: [128]u8 = undefined;
    const payload = try std.fmt.bufPrint(
        &payload_buffer,
        "{{\"terminalWidth\":{d},\"terminalHeight\":{d}}}",
        .{ width, height },
    );

    for (scene.nodes.items) |maybe_node| {
        const node = maybe_node orelse continue;
        if (node.id == 0 or !registry.isNative(node.id)) continue;
        const native_type = (try hondo.native_view.nativeType(scene, node.id)) orelse continue;
        if (!std.mem.eql(u8, native_type, editor_view.native_type)) continue;
        const context = hondo.native_view.Context{ .registry = registry, .node_id = node.id };
        try context.notify(payload);
    }
    try hondo.native_view_runtime.flushNotifications(runtime, registry);
}

pub fn run(
    init: std.process.Init,
    editor: *editor_module.Editor,
    api: *api_module.Api,
    terminal: *terminal_controller.Controller,
) !u8 {
    var session = try hondo.terminal.session.Session.begin(
        terminal_io.stdin_fd,
        terminal_io.stdout_fd,
    );
    defer session.restore() catch {};

    const restore = try hondo.terminal.control.restoreSequence(init.gpa);
    defer init.gpa.free(restore);
    defer terminal_io.writeAll(terminal_io.stdout_fd, restore) catch {};

    const input_restore = try v1InputFeaturesRestoreSequence(init.gpa);
    defer init.gpa.free(input_restore);
    defer terminal_io.writeAll(terminal_io.stdout_fd, input_restore) catch {};

    const begin = try hondo.terminal.control.beginSequence(init.gpa);
    defer init.gpa.free(begin);
    try terminal_io.writeAll(terminal_io.stdout_fd, begin);

    const input_begin = try v1InputFeaturesBeginSequence(init.gpa);
    defer init.gpa.free(input_begin);
    try terminal_io.writeAll(terminal_io.stdout_fd, input_begin);

    const initial_size = hondo.terminal.size.query(terminal_io.stdout_fd) catch hondo.terminal.size.Size{
        .width = fallback_width,
        .height = fallback_height,
    };
    var size_tracker = hondo.terminal.size.Tracker.initKnown(initial_size);

    var app = try TuiApp.init(init.gpa, editor, api, initial_size.width, initial_size.height);
    defer app.deinit();
    try app.attachTerminal(terminal);
    try app.writeFrame();

    var pending_byte: ?u8 = null;
    while (true) {
        const has_input = pending_byte != null or try hondo.terminal.wait.readable(terminal_io.stdin_fd, resize_poll_ms);
        var should_render = terminal.poll() catch false;
        const resize = size_tracker.poll(terminal_io.stdout_fd) catch null;
        if (resize) |new_size| {
            if (try app.resize(new_size.width, new_size.height)) should_render = true;
        }
        if (!has_input) {
            if (should_render) try app.writeFrame();
            continue;
        }

        const jkescape = api.options.jkescape and editor.mode == .insert and !terminal.isVisible() and !editor.popup.open;
        const event = (try readTerminalEvent(terminal_io.stdin_fd, &pending_byte, jkescape)) orelse break;
        if (!terminal.isVisible() and !editor_view.projectTreePromptActive() and event == .key and event.key == .ctrl_c) {
            editor.requestQuit();
            if (editor.quit_requested) break;
            try app.publishEditorState();
            try app.writeFrame();
            continue;
        }
        if (terminal.isVisible()) {
            _ = try app.dispatchTerminal(event);
        } else {
            _ = try app.dispatch(event);
            if (editor.quit_requested) break;
        }
        try app.writeFrame();
    }
    return 0;
}

fn readTerminalEvent(fd: c_int, pending_byte: *?u8, jkescape: bool) !?hondo.terminal.input.Event {
    const first = pending_byte.* orelse (try terminal_io.readByte(fd)) orelse return null;
    pending_byte.* = null;
    // A failed chord must replay its lookahead, including the first byte of
    // a multibyte character. Never swallow the ':' of a fast Esc :w sequence.
    if (jkescape and first == 'j' and try hondo.terminal.wait.readable(fd, 300)) {
        pending_byte.* = try terminal_io.readByte(fd);
        if (pending_byte.* == 'k') {
            pending_byte.* = null;
            return .{ .key = .escape };
        }
    }
    var bytes: [64]u8 = undefined;
    bytes[0] = first;
    var len: usize = 1;

    if (first == 0x1b) {
        if (!try hondo.terminal.wait.readable(fd, sequence_wait_ms)) {
            return .{ .key = .escape };
        }
        bytes[len] = (try terminal_io.readByte(fd)) orelse return .{ .key = .escape };
        len += 1;
        if (bytes[1] != '[') {
            pending_byte.* = bytes[1];
            return .{ .key = .escape };
        }
        while (len < bytes.len) {
            if (len >= 3) {
                if (decodeCsiUEvent(bytes[0..len])) |event| return event;
                if (hondo.terminal.input.decode(bytes[0..len])) |decoded| {
                    if (decoded.consumed == len) return decoded.event;
                }
            }
            if (!try hondo.terminal.wait.readable(fd, sequence_wait_ms)) return .{ .key = .escape };
            bytes[len] = (try terminal_io.readByte(fd)) orelse return .{ .key = .escape };
            len += 1;
        }
        return .{ .key = .escape };
    }

    const sequence_len = std.unicode.utf8ByteSequenceLength(first) catch 1;
    while (len < sequence_len and len < bytes.len) : (len += 1) {
        bytes[len] = (try terminal_io.readByte(fd)) orelse break;
    }
    return if (hondo.terminal.input.decode(bytes[0..len])) |decoded|
        decoded.event
    else
        .{ .key = .{ .codepoint = 0xfffd } };
}

fn decodeCsiUEvent(bytes: []const u8) ?hondo.terminal.input.Event {
    if (bytes.len < 4 or bytes[0] != 0x1b or bytes[1] != '[' or bytes[bytes.len - 1] != 'u') return null;
    const body = bytes[2 .. bytes.len - 1];
    var fields = std.mem.splitScalar(u8, body, ';');
    const key_field = fields.next() orelse return null;
    const modifier_field = fields.next();
    if (fields.next() != null) return null;

    var key_parts = std.mem.splitScalar(u8, key_field, ':');
    const base_text = key_parts.next() orelse return null;
    const base_u32 = std.fmt.parseInt(u32, base_text, 10) catch return null;
    const shifted_u32 = if (key_parts.next()) |text|
        std.fmt.parseInt(u32, text, 10) catch null
    else
        null;

    var encoded_modifiers: u16 = 1;
    if (modifier_field) |raw| {
        var modifier_parts = std.mem.splitScalar(u8, raw, ':');
        encoded_modifiers = std.fmt.parseInt(u16, modifier_parts.next() orelse return null, 10) catch return null;
        if (encoded_modifiers == 0) return null;
    }
    const modifiers = encoded_modifiers - 1;
    const shift = modifiers & 1 != 0;
    const ctrl = modifiers & 4 != 0;
    const selected_u32 = if (shift) shifted_u32 orelse base_u32 else base_u32;
    const selected = std.math.cast(u21, selected_u32) orelse return null;

    if (ctrl and selected <= 0x7f) {
        const lower: u21 = if (selected >= 'A' and selected <= 'Z') selected + ('a' - 'A') else selected;
        if (lower >= 'a' and lower <= 'z') {
            const control: u21 = lower - 'a' + 1;
            if (control == 0x03) return .{ .key = .ctrl_c };
            return .{ .key = .{ .codepoint = control } };
        }
    }
    return .{ .key = .{ .codepoint = selected } };
}

fn isExEntryEvent(event: hondo.terminal.input.Event) bool {
    return switch (event) {
        .key => |key| switch (key) {
            .codepoint => |cp| cp == ':',
            else => false,
        },
        else => false,
    };
}

fn isEscapeEvent(event: hondo.terminal.input.Event) bool {
    return switch (event) {
        .key => |key| key == .escape,
        else => false,
    };
}

fn sceneContainsText(scene: *hondo.scene.Scene, expected: []const u8) bool {
    for (scene.nodes.items) |maybe_node| {
        const node = maybe_node orelse continue;
        if (!hondo.native_view.isAttached(scene, node.id)) continue;
        if (node.text) |text| {
            if (std.mem.indexOf(u8, text, expected) != null) return true;
        }
    }
    return false;
}

fn sendLeader(app: *TuiApp, key: u21) !void {
    _ = try app.dispatch(.{ .key = .{ .codepoint = default_leader.leader } });
    _ = try app.dispatch(.{ .key = .{ .codepoint = key } });
}

test "v1 input protocol reset and CSI-u fallback preserve Ex punctuation" {
    const begin = try v1InputFeaturesBeginSequence(std.testing.allocator);
    defer std.testing.allocator.free(begin);
    const restore = try v1InputFeaturesRestoreSequence(std.testing.allocator);
    defer std.testing.allocator.free(restore);

    try std.testing.expect(std.mem.indexOf(u8, begin, keyboard_protocol_reset) != null);
    try std.testing.expect(std.mem.indexOf(u8, begin, "\x1b[>1u") == null);
    try std.testing.expect(std.mem.indexOf(u8, restore, keyboard_protocol_reset) != null);

    const shifted_colon = decodeCsiUEvent("\x1b[58;2u") orelse return error.TestUnexpectedResult;
    switch (shifted_colon) {
        .key => |key| switch (key) {
            .codepoint => |cp| try std.testing.expectEqual(@as(u21, ':'), cp),
            else => return error.TestUnexpectedResult,
        },
        else => return error.TestUnexpectedResult,
    }

    const alternate_colon = decodeCsiUEvent("\x1b[59:58;2u") orelse return error.TestUnexpectedResult;
    switch (alternate_colon) {
        .key => |key| switch (key) {
            .codepoint => |cp| try std.testing.expectEqual(@as(u21, ':'), cp),
            else => return error.TestUnexpectedResult,
        },
        else => return error.TestUnexpectedResult,
    }
}

test "Hondo chrome reacts while editor grammar stays native" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 80, 24);
    defer app.deinit();

    try std.testing.expect(sceneContainsText(app.scene, "NORMAL"));
    try std.testing.expect(sceneContainsText(app.scene, "your new code overlord."));
    try std.testing.expect(sceneContainsText(app.scene, "ZIM v1.0.0"));
    try std.testing.expect(sceneContainsText(app.scene, ":checkhealth"));

    const insert_mode = try app.dispatch(.{ .key = .{ .codepoint = 'i' } });
    try std.testing.expectEqual(hondo.native_view_runtime.DispatchPath.native, insert_mode.path);
    try std.testing.expectEqual(editor_module.Mode.insert, editor.mode);
    try std.testing.expect(sceneContainsText(app.scene, "INSERT"));

    const edit = try app.dispatch(.{ .key = .{ .codepoint = 'x' } });
    try std.testing.expectEqual(hondo.native_view_runtime.DispatchPath.native, edit.path);
    try std.testing.expectEqualStrings("x", editor.text());

    _ = try app.dispatch(.{ .key = .escape });
    try std.testing.expectEqual(editor_module.Mode.normal, editor.mode);
}

test "Ex entry is global while project tree owns the keyboard" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 120, 30);
    defer app.deinit();

    try sendLeader(&app, 'e');
    try std.testing.expect(app.tree_open);

    const entered = try app.dispatch(.{ .key = .{ .codepoint = ':' } });
    try std.testing.expectEqual(hondo.native_view_runtime.DispatchPath.native, entered.path);
    try std.testing.expect(editor.commandOpen());
    var command_buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings(":", editor.commandDisplay(&command_buffer));
    try std.testing.expect(sceneContainsText(app.scene, ":"));

    _ = try app.dispatch(.{ .key = .escape });
    try std.testing.expect(!editor.commandOpen());
    try std.testing.expect(app.tree_open);
}

test "command-line Enter stays native after project tree handoff" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 100, 30);
    defer app.deinit();

    try editor.setText("modified");
    try sendLeader(&app, 'e');
    try std.testing.expect(app.tree_open);

    _ = try app.dispatch(.{ .key = .{ .codepoint = ':' } });
    _ = try app.dispatch(.{ .key = .{ .codepoint = 'q' } });
    _ = try app.dispatch(.{ .key = .{ .codepoint = '!' } });
    _ = try app.dispatch(.{ .key = .enter });

    try std.testing.expect(editor.quit_requested);
    try std.testing.expect(app.tree_open);
}

test "q and q! quit reliably from the Hondo command line" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 100, 30);
    defer app.deinit();

    _ = try app.dispatch(.{ .key = .{ .codepoint = ':' } });
    _ = try app.dispatch(.{ .key = .{ .codepoint = 'q' } });
    _ = try app.dispatch(.{ .key = .enter });
    try std.testing.expect(editor.quit_requested);

    editor.quit_requested = false;
    editor.mode = .normal;
    try editor.setText("modified");
    _ = try app.dispatch(.{ .key = .{ .codepoint = ':' } });
    _ = try app.dispatch(.{ .key = .{ .codepoint = 'q' } });
    _ = try app.dispatch(.{ .key = .{ .codepoint = '!' } });
    _ = try app.dispatch(.{ .key = .enter });
    try std.testing.expect(editor.quit_requested);
}

test "gg and G stay on the native TUI grammar path" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("one\ntwo\nthree\nfour\n");
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 100, 30);
    defer app.deinit();

    _ = try app.dispatch(.{ .key = .{ .codepoint = 'G' } });
    try std.testing.expect(editor.cursorPosition().line >= 4);
    _ = try app.dispatch(.{ .key = .{ .codepoint = 'g' } });
    _ = try app.dispatch(.{ .key = .{ .codepoint = 'g' } });
    try std.testing.expectEqual(@as(usize, 1), editor.cursorPosition().line);
}

test "default leader toggles native project explorer and Zen chrome" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 120, 30);
    defer app.deinit();

    try std.testing.expect(sceneContainsText(app.scene, "ZEN · EDITOR"));
    try sendLeader(&app, 'e');
    try std.testing.expect(sceneContainsText(app.scene, "ZEN · TREE"));
    try sendLeader(&app, 'e');
    try std.testing.expect(sceneContainsText(app.scene, "ZEN · EDITOR"));

    try sendLeader(&app, 'z');
    try std.testing.expect(sceneContainsText(app.scene, "WORKSPACE"));
    try sendLeader(&app, 'z');
    try std.testing.expect(sceneContainsText(app.scene, "ZEN"));
}

test "default leader adds and opens Harpoon pins" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, "demo.zig");
    defer editor.deinit();
    try editor.setText("one\ntwo\nthree\n");
    editor.setCursorFromLineColumn(1, 1);

    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 120, 30);
    defer app.deinit();

    try sendLeader(&app, 'a');
    try std.testing.expectEqual(@as(usize, 1), editor.pins.count());
    try sendLeader(&app, 'h');
    try std.testing.expect(editor.pin_switcher_open);
    try std.testing.expect(sceneContainsText(app.scene, "HARPOON"));
}

test "Hondo status reflects native split commands" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 80, 24);
    defer app.deinit();

    _ = try app.dispatch(.{ .key = .{ .codepoint = ':' } });
    for ("vsplit") |byte| _ = try app.dispatch(.{ .key = .{ .codepoint = byte } });
    _ = try app.dispatch(.{ .key = .enter });
    try std.testing.expectEqual(@as(usize, 2), editor.activeTab().window_ids.items.len);
    try std.testing.expect(sceneContainsText(app.scene, "W2"));
}

test "buffer-local public keymaps stay on the native Hondo input path" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    _ = try api.keymapSet(&editor, .{ .buffer = editor.currentBuffer().id }, .normal, 'z', 'i');
    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 80, 24);
    defer app.deinit();

    const result = try app.dispatch(.{ .key = .{ .codepoint = 'z' } });
    try std.testing.expectEqual(hondo.native_view_runtime.DispatchPath.native, result.path);
    try std.testing.expectEqual(editor_module.Mode.insert, editor.mode);
}

test "Lua configuration drives native Hondo keymaps commands and autocmds" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    var lua = try lua_runtime.Runtime.init(std.testing.allocator, &api, &editor);
    defer lua.deinit();

    try lua.eval(
        \\mode_events = 0
        \\zim.autocmd.create('ModeChanged', function(ev) mode_events = mode_events + 1 end)
        \\zim.keymap.set('normal', 'z', 'i', { buffer = zim.buf.current() })
        \\zim.command.create('LuaHello', function(args) zim.buf.set_text(args) end)
    );

    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 80, 24);
    defer app.deinit();

    const mapped = try app.dispatch(.{ .key = .{ .codepoint = 'z' } });
    try std.testing.expectEqual(hondo.native_view_runtime.DispatchPath.native, mapped.path);
    try std.testing.expectEqual(editor_module.Mode.insert, editor.mode);
    try lua.eval("assert(mode_events == 1)");

    _ = try app.dispatch(.{ .key = .escape });
    _ = try app.dispatch(.{ .key = .{ .codepoint = ':' } });
    for ("LuaHello configured") |byte| _ = try app.dispatch(.{ .key = .{ .codepoint = byte } });
    _ = try app.dispatch(.{ .key = .enter });
    try std.testing.expectEqualStrings("configured", editor.text());
    try std.testing.expectEqual(editor_module.Mode.normal, editor.mode);
}

test "public Ex command popup survives Enter dispatch" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();

    const Callback = struct {
        fn run(context: *api_module.commands.Context) !void {
            const labels = [_][]const u8{"public command stayed open"};
            try context.editor.popupShow(.plugin, "PUBLIC EX POPUP", &labels);
        }
    };
    _ = try api.commandCreate("PopupTest", "popup lifecycle regression", Callback.run, null);

    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 100, 30);
    defer app.deinit();
    _ = try app.dispatch(.{ .key = .{ .codepoint = ':' } });
    for ("PopupTest") |byte| _ = try app.dispatch(.{ .key = .{ .codepoint = byte } });
    _ = try app.dispatch(.{ .key = .enter });

    try std.testing.expectEqual(editor_module.Mode.normal, editor.mode);
    try std.testing.expect(editor.popup.open);
    try std.testing.expect(sceneContainsText(app.scene, "PUBLIC EX POPUP"));
    _ = try app.dispatch(.{ .key = .escape });
    try std.testing.expect(!editor.popup.open);
}

test "plugin popup and completion popup render in Hondo while keys stay native" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, "/tmp/popup-demo.zig");
    defer editor.deinit();
    try editor.setText("x");
    var api = api_module.Api.init(std.testing.allocator);
    defer api.deinit();
    var lua = try lua_runtime.Runtime.init(std.testing.allocator, &api, &editor);
    defer lua.deinit();
    try lua.eval("zim.ui.popup('PLUGIN POPUP', {'one', 'two'})");

    var app = try TuiApp.init(std.testing.allocator, &editor, &api, 120, 30);
    defer app.deinit();
    const moved = try app.dispatch(.{ .key = .{ .codepoint = 'j' } });
    try std.testing.expectEqual(hondo.native_view_runtime.DispatchPath.native, moved.path);
    try std.testing.expectEqual(@as(usize, 1), editor.popup.selected);
    try std.testing.expect(sceneContainsText(app.scene, "PLUGIN POPUP"));
    _ = try app.dispatch(.{ .key = .escape });
    try std.testing.expect(!editor.popup.open);

    const initialize_id = try editor.lspBeginDetachedForCurrent();
    const initialize_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"capabilities\":{{}}}}}}", .{initialize_id});
    defer std.testing.allocator.free(initialize_response);
    try editor.lspHandleIncoming(initialize_response);
    const completion_id = try editor.lspRequestCompletion();
    const completion_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":[{{\"label\":\"value\",\"detail\":\"const\",\"insertText\":\"value()\"}}]}}", .{completion_id});
    defer std.testing.allocator.free(completion_response);
    try editor.lspHandleIncoming(completion_response);

    const completion_move = try app.dispatch(.{ .key = .down });
    try std.testing.expectEqual(hondo.native_view_runtime.DispatchPath.native, completion_move.path);
    try std.testing.expect(sceneContainsText(app.scene, "COMPLETION"));
    const accepted = try app.dispatch(.{ .key = .enter });
    try std.testing.expectEqual(hondo.native_view_runtime.DispatchPath.native, accepted.path);
    try std.testing.expectEqualStrings("value()x", editor.text());
    try std.testing.expect(!editor.popup.open);
}

test "directory startup, literal tree add, editor handoff and native status survive resize" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var editor = try editor_module.Editor.init(alloc, io, root);
    defer editor.deinit();
    try editor.loadInitial();
    var api = api_module.Api.init(alloc);
    defer api.deinit();
    var app = try TuiApp.init(alloc, &editor, &api, 153, 37);
    defer app.deinit();
    try std.testing.expect(app.tree_open and app.tree_focused);
    for ("aabort") |key| _ = try app.dispatch(.{ .key = .{ .codepoint = key } });
    _ = try app.dispatch(.{ .key = .escape });
    try std.testing.expect(!editor_view.projectTreePromptActive() and app.tree_focused);
    for ("a21 e.md") |key| _ = try app.dispatch(.{ .key = .{ .codepoint = key } });
    _ = try app.dispatch(.{ .key = .enter });
    try std.testing.expect(app.tree_open and !app.tree_focused);
    try std.testing.expectEqualStrings("21 e.md", std.fs.path.basename(editor.currentPath().?));
    for ("ihello reference compareReference") |key| _ = try app.dispatch(.{ .key = .{ .codepoint = key } });
    try app.render();
    const status = try app.renderer.grid().rowUtf8(alloc, 36);
    defer alloc.free(status);
    try std.testing.expect(std.mem.indexOf(u8, status, "INSERT") != null);
    try std.testing.expect(std.mem.indexOf(u8, status, "[+] markdown 1:33") != null);
    _ = try app.dispatch(.{ .key = .escape });
    try std.testing.expect(app.tree_open and !app.tree_focused);
    try sendLeader(&app, 'e');
    try std.testing.expect(!app.tree_open);
    _ = try app.resize(90, 18);
    for ("gg/reference") |key| _ = try app.dispatch(.{ .key = .{ .codepoint = key } });
    try app.render();
    const prompt = try app.renderer.grid().rowUtf8(alloc, 16);
    defer alloc.free(prompt);
    const count = try app.renderer.grid().rowUtf8(alloc, 17);
    defer alloc.free(count);
    try std.testing.expect(std.mem.indexOf(u8, prompt, "/reference") != null);
    try std.testing.expect(std.mem.indexOf(u8, count, "[1/2]") != null);
    _ = try app.dispatch(.{ .key = .enter });
    try sendLeader(&app, 'e');
    _ = try app.dispatch(.{ .key = .enter });
    try std.testing.expect(!app.tree_focused);
    for ("\x17h") |key| _ = try app.dispatch(.{ .key = .{ .codepoint = key } });
    try std.testing.expect(app.tree_focused);
    for ("\x17l") |key| _ = try app.dispatch(.{ .key = .{ .codepoint = key } });
    try std.testing.expect(!app.tree_focused);
    try std.testing.expectEqualStrings("hello reference compareReference", editor.text());
}
