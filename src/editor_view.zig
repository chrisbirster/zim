const std = @import("std");
const hondo = @import("hondo");
const editor_module = @import("editor.zig");
const theme_module = @import("theme.zig");

pub const native_type = "zim.editor";

const BindError = error{NoBoundEditor};
const gutter_width: usize = 6;
const scrolloff: usize = 8;
const Tree = @import("project_tree.zig");

var bound_editor: ?*editor_module.Editor = null;
var bound_editor_state: ?*State = null;

const ViewRole = enum {
    editor,
    project_tree,
};

const ViewProps = struct {
    role: ?[]const u8 = null,
    refreshNonce: u64 = 0,
};

const TreePrompt = struct {
    bytes: [std.Io.Dir.max_name_bytes + 1]u8 = undefined,
    len: usize = 0,
};

const State = struct {
    editor: *editor_module.Editor,
    role: ViewRole = .editor,
    last_bounds: hondo.native_view.Bounds = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    has_bounds: bool = false,
    props_initialized: bool = false,
    refresh_nonce: u64 = 0,
    tree: ?Tree = null,
    prompt: ?TreePrompt = null,
    tree_message: []const u8 = "",
    tree_pending_g: bool = false,
};

var bound_project_tree: ?*State = null;

const CoarseState = struct {
    mode: editor_module.Mode,
    command_open: bool,
    buffer_id: editor_module.BufferId,
    window_id: editor_module.WindowId,
    modified: bool,
    buffer_count: usize,
    window_count: usize,
    tab_count: usize,
    quit_requested: bool,
    status_hash: u64,
    pins_revision: u64,
    pin_switcher_open: bool,
    pin_switcher_index: usize,
    extmarks_revision: u64,
    popup_revision: u64,
};

const WindowHit = struct {
    window_id: editor_module.WindowId,
    bounds: hondo.native_view.Bounds,
};

pub fn bind(editor: *editor_module.Editor) hondo.native_view.Component {
    bound_editor = editor;
    return component;
}

pub fn unbind(editor: *editor_module.Editor) void {
    if (bound_editor == editor) bound_editor = null;
}

fn create(
    allocator: std.mem.Allocator,
    context: hondo.native_view.Context,
    props_json: []const u8,
) !?*anyopaque {
    _ = context;
    const editor = bound_editor orelse return BindError.NoBoundEditor;
    const state = try allocator.create(State);
    state.* = .{ .editor = editor };
    errdefer allocator.destroy(state);

    if (props_json.len != 0) {
        const parsed = std.json.parseFromSlice(ViewProps, allocator, props_json, .{ .ignore_unknown_fields = true }) catch null;
        if (parsed) |value| {
            defer value.deinit();
            if (value.value.role) |role| {
                if (std.mem.eql(u8, role, "project-tree")) state.role = .project_tree;
            }
            state.refresh_nonce = value.value.refreshNonce;
        }
    }
    if (state.role == .project_tree) {
        state.tree = try Tree.init(editor.allocator, editor.io, editor.pinProjectRoot());
        errdefer state.tree.?.deinit();
        if (state.refresh_nonce > 0) try refreshTree(state);
        bound_project_tree = state;
    } else {
        bound_editor_state = state;
    }
    return state;
}

fn destroy(allocator: std.mem.Allocator, state_ptr: ?*anyopaque) void {
    const state: *State = @ptrCast(@alignCast(state_ptr orelse return));
    if (bound_project_tree == state) bound_project_tree = null;
    if (bound_editor_state == state) bound_editor_state = null;
    if (state.tree) |*tree| tree.deinit();
    allocator.destroy(state);
}

fn measure(
    state_ptr: ?*anyopaque,
    context: hondo.native_view.Context,
    constraints: hondo.native_view.Constraints,
) !hondo.native_view.Size {
    _ = state_ptr;
    _ = context;
    return .{ .width = constraints.max_width, .height = constraints.max_height };
}

fn paint(
    state_ptr: ?*anyopaque,
    context: hondo.native_view.Context,
    grid: *hondo.cell_grid.CellGrid,
    bounds: hondo.native_view.Bounds,
) !void {
    _ = context;
    const state: *State = @ptrCast(@alignCast(state_ptr orelse return));
    state.last_bounds = bounds;
    state.has_bounds = true;
    switch (state.role) {
        .editor => {
            const tab = state.editor.activeTabConst();
            try paintLayout(state.editor, grid, tab, tab.root, bounds);
        },
        .project_tree => try paintProjectTree(state, grid, bounds),
    }
}

fn updateProps(
    state_ptr: ?*anyopaque,
    context: hondo.native_view.Context,
    props_json: []const u8,
) !void {
    const state: *State = @ptrCast(@alignCast(state_ptr orelse return));
    const parsed = try std.json.parseFromSlice(ViewProps, state.editor.allocator, props_json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();

    if (state.role == .project_tree and parsed.value.refreshNonce != state.refresh_nonce) {
        state.refresh_nonce = parsed.value.refreshNonce;
        try refreshTree(state);
        context.invalidate();
    }

    if (!state.props_initialized) {
        state.props_initialized = true;
        try publishState(state, context);
    }
}

fn input(
    state_ptr: ?*anyopaque,
    context: hondo.native_view.Context,
    event: hondo.terminal.input.Event,
) !hondo.native_view.InputResult {
    const state: *State = @ptrCast(@alignCast(state_ptr orelse return .ignored));
    return switch (state.role) {
        .editor => switch (event) {
            .key => |key| try handleKey(state, context, key),
            .mouse => |mouse| try handleMouse(state, context, mouse),
            .focus => .ignored,
        },
        .project_tree => switch (event) {
            .key => |key| try handleProjectTreeKey(state, context, key),
            .mouse, .focus => .ignored,
        },
    };
}

fn handleKey(
    state: *State,
    context: hondo.native_view.Context,
    key: hondo.terminal.input.Key,
) !hondo.native_view.InputResult {
    const translated = translateKey(key) orelse return .ignored;
    const before = captureCoarseState(state.editor);
    const result = try state.editor.handleKey(translated);
    if (!result.handled) return .ignored;
    context.invalidate();
    const after = captureCoarseState(state.editor);
    if (shouldPublishKeyState(before, after)) try publishState(state, context);
    return .handled;
}

pub fn publishBoundEditorState(
    registry: *hondo.native_view.Registry,
    scene: *hondo.scene.Scene,
) !void {
    const state = bound_editor_state orelse return;
    for (scene.nodes.items) |maybe_node| {
        const node = maybe_node orelse continue;
        if (node.id == 0 or !registry.isNative(node.id)) continue;
        const native_name = (try hondo.native_view.nativeType(scene, node.id)) orelse continue;
        if (!std.mem.eql(u8, native_name, native_type)) continue;
        const context = hondo.native_view.Context{ .registry = registry, .node_id = node.id };
        try publishState(state, context);
    }
}

pub const TreeAction = enum { ignored, handled, opened, close };

pub fn projectTreePromptActive() bool {
    const state = bound_project_tree orelse return false;
    return state.prompt != null;
}

pub fn projectTreeBranch() []const u8 {
    const state = bound_project_tree orelse return "";
    const branch = state.tree.?.git.branch;
    return if (std.unicode.utf8ValidateSlice(branch)) branch else "";
}

pub fn revealProjectTreeFile() !void {
    const state = bound_project_tree orelse return;
    try refreshTree(state);
}

fn refreshTree(state: *State) !void {
    const root = state.editor.pinProjectRoot();
    if (!std.mem.eql(u8, state.tree.?.root, root)) {
        const next = try Tree.init(state.editor.allocator, state.editor.io, root);
        state.tree.?.deinit();
        state.tree = next;
    }
    state.tree_message = "";
    state.tree.?.refresh(state.editor.currentPath()) catch |err| {
        state.tree_message = @errorName(err);
    };
}

pub fn dispatchProjectTreeKey(key: hondo.terminal.input.Key) !TreeAction {
    const state = bound_project_tree orelse return .ignored;
    return treeKey(state, key);
}

fn handleProjectTreeKey(
    state: *State,
    context: hondo.native_view.Context,
    key: hondo.terminal.input.Key,
) !hondo.native_view.InputResult {
    switch (try treeKey(state, key)) {
        .ignored => return .ignored,
        .handled => {},
        .close => try context.notify("{\"treeClose\":true}"),
        .opened => {
            try publishState(state, context);
            try context.notify("{\"treeOpenedFile\":true}");
        },
    }
    context.invalidate();
    return .handled;
}

fn treeKey(state: *State, key: hondo.terminal.input.Key) !TreeAction {
    state.tree_message = "";
    return applyTreeKey(state, key) catch |err| {
        // A failed create keeps the user's name editable. Missing or unreadable
        // paths should not terminate an editing session.
        state.tree_message = switch (err) {
            error.PathAlreadyExists => "Already exists",
            error.InvalidName => "Use one name or dir/",
            else => @errorName(err),
        };
        return .handled;
    };
}

fn applyTreeKey(state: *State, key: hondo.terminal.input.Key) !TreeAction {
    const tree = &state.tree.?;
    if (state.prompt) |*prompt| {
        switch (key) {
            .escape, .ctrl_c => state.prompt = null,
            .backspace => if (prompt.len > 0) {
                prompt.len -= 1;
                while (prompt.len > 0 and (prompt.bytes[prompt.len] & 0xc0) == 0x80) prompt.len -= 1;
            },
            .codepoint => |cp| if (cp >= 0x20 and cp != 0x7f) {
                var bytes: [4]u8 = undefined;
                const n = try std.unicode.utf8Encode(cp, &bytes);
                if (prompt.len + n > prompt.bytes.len) return error.NameTooLong;
                @memcpy(prompt.bytes[prompt.len..][0..n], bytes[0..n]);
                prompt.len += n;
            },
            .enter => {
                const created = try tree.add(prompt.bytes[0..prompt.len]);
                state.prompt = null;
                if (created) |target| {
                    defer tree.allocator.free(target);
                    if (try state.editor.openTreePath(target)) return .opened;
                }
            },
            else => {},
        }
        return .handled;
    }
    const cp: u21 = switch (key) {
        .codepoint => |cp| cp,
        .down => 'j',
        .up => 'k',
        .left => 'h',
        .right => 'l',
        .escape => return .close,
        .enter => '\r',
        else => return .ignored,
    };

    const was_g = state.tree_pending_g;
    state.tree_pending_g = false;
    switch (cp) {
        'j' => tree.row = @min(tree.row + 1, tree.entries.items.len),
        'k' => tree.row -|= 1,
        'g' => if (was_g) {
            tree.row = 0;
        } else {
            state.tree_pending_g = true;
        },
        'G' => tree.row = tree.entries.items.len,
        'h' => try tree.left(),
        'l' => try tree.right(),
        'r' => try tree.refresh(null),
        'H' => {
            tree.show_hidden = !tree.show_hidden;
            try tree.reload(null);
        },
        'a' => state.prompt = .{},
        '\r' => {
            const entry = tree.selected() orelse return .handled;
            if (entry.is_dir) {
                if (tree.expanded.contains(entry.relative)) try tree.left() else try tree.right();
            } else {
                const target = try tree.filePath(entry.relative);
                defer tree.allocator.free(target);
                if (try state.editor.openTreePath(target)) return .opened;
            }
        },
        else => return .ignored,
    }
    return .handled;
}

fn paintProjectTree(
    state: *State,
    grid: *hondo.cell_grid.CellGrid,
    bounds: hondo.native_view.Bounds,
) !void {
    if (bounds.width == 0 or bounds.height == 0) return;
    const tree = &state.tree.?;
    var title_buf: [96]u8 = undefined;
    const title: []const u8 = if (state.tree_message.len != 0)
        state.tree_message
    else if (state.prompt != null)
        "New file or folder (/)"
    else if (tree.show_hidden)
        "FILES   H hide hidden"
    else if (tree.hidden_count > 0)
        try std.fmt.bufPrint(&title_buf, "FILES   H show {d} hidden", .{tree.hidden_count})
    else
        "FILES   a add   H hidden";
    var title_style = themedStyle("Title", .{ .foreground = .{ .ansi = 14 }, .attributes = .{ .bold = true } });
    title_style.attributes.reverse = tree.row == 0;
    if (state.tree_message.len != 0) title_style.foreground = .{ .ansi = 9 };
    try grid.paintUtf8Styled(bounds.x, bounds.y, title, bounds.width, title_style);
    if (bounds.height == 1) return;

    var top = bounds.y + 1;
    if (state.prompt) |*prompt| {
        var label_buf: [std.Io.Dir.max_name_bytes + 3]u8 = undefined;
        var label: []const u8 = try std.fmt.bufPrint(&label_buf, "{s}_", .{prompt.bytes[0..prompt.len]});
        while (hondo.cell_grid.displayWidth(label) > bounds.width) {
            label = label[try std.unicode.utf8ByteSequenceLength(label[0])..];
        }
        try grid.paintUtf8Styled(bounds.x, top, label, bounds.width, .{ .attributes = .{ .reverse = true } });
        top += 1;
    }

    const height = bounds.height - (top - bounds.y);
    if (height == 0) return;
    const selected_index = tree.row -| 1;
    tree.scroll = @min(tree.scroll, tree.entries.items.len -| height, selected_index);
    if (selected_index >= tree.scroll + height) tree.scroll = selected_index - height + 1;

    const visible = tree.entries.items[tree.scroll..];
    for (visible[0..@min(visible.len, height)], 0..) |entry, row| {
        const marker = if (!entry.is_dir) "  " else if (tree.expanded.contains(entry.relative)) "▾ " else "▸ ";
        const selected = tree.scroll + row + 1 == tree.row;
        const status = tree.git.lookup(entry.relative);
        const git_label: []const u8 = switch (status) {
            .clean => "",
            .ignored => " i",
            .modified => " M",
            .untracked => " ?",
        };
        const dirty = for (state.editor.buffers.items) |buffer| {
            if (!buffer.modified) continue;
            const relative = tree.relativePath(buffer.path orelse continue) orelse continue;
            if (std.mem.eql(u8, relative, entry.relative)) break true;
        } else false;

        const indent = @min(entry.depth * 2, bounds.width / 2);
        var label_buf: [std.Io.Dir.max_name_bytes + 16]u8 = undefined;
        const label = try std.fmt.bufPrint(&label_buf, "{s}{s}{s}{s}", .{ marker, std.fs.path.basename(entry.relative), @as([]const u8, if (dirty) " [+]" else ""), git_label });
        try grid.paintUtf8Styled(bounds.x + indent, top + row, label, bounds.width - indent, if (selected)
            .{ .foreground = .{ .ansi = 14 }, .attributes = .{ .reverse = true, .bold = true } }
        else if (status == .ignored)
            .{ .foreground = .{ .ansi = 8 }, .attributes = .{ .dim = true } }
        else if (entry.is_dir)
            .{ .foreground = .{ .ansi = 12 }, .attributes = .{ .bold = true } }
        else
            .{});
    }
}

test "project tree prompt routes names literally and returns to existing dirty buffers" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &root);
    var editor = try editor_module.Editor.init(allocator, io, null);
    defer editor.deinit();
    editor.project_root = try allocator.dupe(u8, root[0..len]);
    var state = State{ .editor = &editor, .role = .project_tree, .tree = try Tree.init(allocator, io, root[0..len]) };
    defer state.tree.?.deinit();
    try state.tree.?.reload(null);

    _ = try treeKey(&state, .{ .codepoint = 'a' });
    _ = try treeKey(&state, .{ .codepoint = 'é' });
    _ = try treeKey(&state, .backspace);
    try std.testing.expectEqual(0, state.prompt.?.len);
    _ = try treeKey(&state, .escape);
    try std.testing.expect(state.prompt == null);
    for ("aNote H gg.md") |cp| _ = try treeKey(&state, .{ .codepoint = cp });
    try std.testing.expectEqual(.opened, try treeKey(&state, .enter));
    try std.testing.expectEqualStrings("Note H gg.md", std.fs.path.basename(editor.currentPath().?));
    try std.testing.expectEqual(.normal, editor.mode);
    _ = try editor.handleKey(.{ .codepoint = 'i' });
    _ = try editor.handleKey(.{ .codepoint = 'X' });
    _ = try editor.handleKey(.escape);

    const bounds = hondo.native_view.Bounds{ .x = 0, .y = 0, .width = 32, .height = 5 };
    var grid = try hondo.cell_grid.CellGrid.init(allocator, bounds.width, bounds.height);
    defer grid.deinit();
    try paintProjectTree(&state, &grid, bounds);
    const line = try grid.rowUtf8(allocator, 1);
    defer allocator.free(line);
    try std.testing.expect(std.mem.indexOf(u8, line, "Note H gg.md [+]") != null);
    try std.testing.expectEqual(.opened, try treeKey(&state, .enter));
    try std.testing.expectEqualStrings("X", editor.text());

    for ("aNote H gg.md") |cp| _ = try treeKey(&state, .{ .codepoint = cp });
    try std.testing.expectEqual(.handled, try treeKey(&state, .enter));
    try std.testing.expect(state.prompt != null);
    try std.testing.expect(state.tree_message.len != 0);
    _ = try treeKey(&state, .escape);
    try std.testing.expectEqual(.close, try treeKey(&state, .escape));
}

fn captureCoarseState(editor: *const editor_module.Editor) CoarseState {
    const window = editor.currentWindowConst();
    return .{
        .mode = editor.mode,
        .command_open = editor.commandOpen(),
        .buffer_id = window.buffer_id,
        .window_id = window.id,
        .modified = editor.currentBufferConst().modified,
        .buffer_count = editor.buffers.items.len,
        .window_count = editor.activeTabConst().window_ids.items.len,
        .tab_count = editor.tabs.items.len,
        .quit_requested = editor.quit_requested,
        .status_hash = hashBytes(editor.status()),
        .pins_revision = editor.pins.revision,
        .pin_switcher_open = editor.pin_switcher_open,
        .pin_switcher_index = editor.pin_switcher_index,
        .extmarks_revision = editor.currentBufferConst().extmarks.revision,
        .popup_revision = editor.popup.revision,
    };
}

fn shouldPublishKeyState(before: CoarseState, after: CoarseState) bool {
    if (before.mode == .command_line or after.mode == .command_line) return true;
    if (before.mode == .insert and after.mode == .insert) return false;
    return before.mode != after.mode or
        before.command_open != after.command_open or
        before.buffer_id != after.buffer_id or
        before.window_id != after.window_id or
        before.modified != after.modified or
        before.buffer_count != after.buffer_count or
        before.window_count != after.window_count or
        before.tab_count != after.tab_count or
        before.quit_requested != after.quit_requested or
        before.status_hash != after.status_hash or
        before.pins_revision != after.pins_revision or
        before.pin_switcher_open != after.pin_switcher_open or
        before.pin_switcher_index != after.pin_switcher_index or
        before.extmarks_revision != after.extmarks_revision or
        before.popup_revision != after.popup_revision;
}

fn hashBytes(bytes: []const u8) u64 {
    var hash: u64 = 0xcbf29ce484222325;
    for (bytes) |byte| {
        hash ^= byte;
        hash *%= 0x100000001b3;
    }
    return hash;
}

fn translateKey(key: hondo.terminal.input.Key) ?editor_module.Key {
    return switch (key) {
        // The currently pinned Hondo decoder exposes Ctrl-C explicitly and
        // preserves the other legacy C0 control bytes as codepoints. Translate
        // those bytes here so interactive Vim controls reach the same grammar as
        // headless Editor.handleKey tests.
        .codepoint => |cp| switch (cp) {
            0x02 => .ctrl_b,
            0x04 => .ctrl_d,
            0x05 => .ctrl_e,
            0x06 => .ctrl_f,
            0x0b => .ctrl_k,
            0x0c => .ctrl_l,
            0x0f => .ctrl_o,
            0x12 => .ctrl_r,
            0x15 => .ctrl_u,
            0x16 => .ctrl_v,
            0x19 => .ctrl_y,
            else => .{ .codepoint = cp },
        },
        .enter => .enter,
        .backspace => .backspace,
        .tab => .tab,
        .shift_tab => .shift_tab,
        .escape => .escape,
        .ctrl_c => .ctrl_c,
        .up => .up,
        .down => .down,
        .left => .left,
        .right => .right,
    };
}

fn handleMouse(
    state: *State,
    context: hondo.native_view.Context,
    mouse: hondo.terminal.input.MouseEvent,
) !hondo.native_view.InputResult {
    if (!state.has_bounds) return .ignored;
    const tab = state.editor.activeTabConst();
    const hit = hitLayout(tab, tab.root, state.last_bounds, mouse.x, mouse.y) orelse return .ignored;

    const wheel = mouse.action == .scroll and (mouse.button == .wheel_up or mouse.button == .wheel_down);
    if (!wheel and (mouse.button != .left or mouse.action != .press)) return .ignored;
    _ = state.editor.setActiveWindow(hit.window_id);
    try state.editor.syncCurrentLanguage(false);
    const window = state.editor.windowById(hit.window_id) orelse return .ignored;
    const text = state.editor.text();
    const gutter = gutterWidth(hit.bounds.width);
    const cursor_line = state.editor.cursorPosition().line - 1;
    const width = hit.bounds.width - gutter;
    if (wheel) {
        scrollRows(window, text, width, hit.bounds.height, mouse.button == .wheel_down);
    } else {
        var rows = visibleRows(text, window, cursor_line, width, hit.bounds.height);
        for (0..mouse.y - hit.bounds.y) |_| _ = rows.next();
        const column = mouse.x -| (hit.bounds.x + gutter);
        state.editor.setCursor(if (rows.next()) |row| row.offsetAt(text, column) else text.len);
    }
    context.invalidate();
    try publishState(state, context);
    return .handled;
}

fn paintLayout(
    editor: *editor_module.Editor,
    grid: *hondo.cell_grid.CellGrid,
    tab: *const editor_module.TabPage,
    node_index: usize,
    bounds: hondo.native_view.Bounds,
) !void {
    if (bounds.width == 0 or bounds.height == 0 or node_index >= tab.layout_nodes.items.len) return;
    switch (tab.layout_nodes.items[node_index]) {
        .window => |window_id| try paintWindow(editor, grid, window_id, bounds),
        .split => |split| switch (split.axis) {
            .vertical => {
                if (bounds.width < 3) return paintLayout(editor, grid, tab, split.first, bounds);
                const first_width = (bounds.width - 1) / 2;
                const second_width = bounds.width - first_width - 1;
                const divider_x = bounds.x + first_width;
                for (0..bounds.height) |offset| {
                    try grid.setStyled(divider_x, bounds.y + offset, '│', .{ .attributes = .{ .dim = true } });
                }
                try paintLayout(editor, grid, tab, split.first, .{
                    .x = bounds.x,
                    .y = bounds.y,
                    .width = first_width,
                    .height = bounds.height,
                });
                try paintLayout(editor, grid, tab, split.second, .{
                    .x = divider_x + 1,
                    .y = bounds.y,
                    .width = second_width,
                    .height = bounds.height,
                });
            },
            .horizontal => {
                if (bounds.height < 3) return paintLayout(editor, grid, tab, split.first, bounds);
                const first_height = (bounds.height - 1) / 2;
                const second_height = bounds.height - first_height - 1;
                const divider_y = bounds.y + first_height;
                for (0..bounds.width) |offset| {
                    try grid.setStyled(bounds.x + offset, divider_y, '─', .{ .attributes = .{ .dim = true } });
                }
                try paintLayout(editor, grid, tab, split.first, .{
                    .x = bounds.x,
                    .y = bounds.y,
                    .width = bounds.width,
                    .height = first_height,
                });
                try paintLayout(editor, grid, tab, split.second, .{
                    .x = bounds.x,
                    .y = divider_y + 1,
                    .width = bounds.width,
                    .height = second_height,
                });
            },
        },
    }
}

const wrapped = @import("wrapped_rows.zig");
const Pattern = @import("search.zig").Pattern;

fn gutterWidth(width: usize) usize {
    return @min(gutter_width, width -| 2);
}

// Wheel movement is in screen rows too. Only move the cursor when it would
// otherwise cross the scroll margin and cause the next frame to snap back.
fn scrollRows(window: *editor_module.Window, text: []const u8, width: usize, height: usize, down: bool) void {
    const step = 3;
    const first = window.scroll_line -| step;
    const origin = wrapped.Rows.init(text, width, window.cursor, first, byteOffsetForLine(text, first));
    var scan = origin;
    var index: usize = 0;
    var old: usize = 0;
    while (scan.next()) |row| : (index += 1) {
        if (row.line < window.scroll_line or (row.line == window.scroll_line and row.start - row.line_start <= window.scroll_wrap)) {
            old = index;
        } else if (index >= old + step + height) break;
    }
    const margin = @min(scrolloff, (height - 1) / 2);
    const top = if (down) @min(old + step, index -| (margin + 1)) else old -| step;
    if (top == old) return;
    var rows = origin;
    for (0..top) |_| _ = rows.next();
    window.scroll_line = rows.line;
    window.scroll_wrap = rows.start - rows.line_start;
    const boundary = if (down) margin else height - 1 - margin;
    for (0..boundary) |_| _ = rows.next();
    const guard = rows.next() orelse return;
    if ((down and window.cursor < guard.start) or (!down and window.cursor >= guard.end and !guard.contains(window.cursor)))
        window.cursor = guard.start;
}

// Locate the cursor in screen rows without building a layout for the whole
// file. No more than height - 1 logical lines can precede the cursor on screen.
fn visibleRows(text: []const u8, window: *editor_module.Window, cursor_line: usize, width: usize, height: usize) wrapped.Rows {
    const first = cursor_line -| (height - 1);
    const cursor = @min(window.cursor, text.len);
    const origin = wrapped.Rows.init(text, width, cursor, first, byteOffsetForLine(text, first));
    var scan = origin;
    var cursor_row: usize = 0;
    var old_top: usize = 0;
    while (scan.next()) |row| : (cursor_row += 1) {
        if (row.line < window.scroll_line or (row.line == window.scroll_line and row.start - row.line_start <= window.scroll_wrap))
            old_top = cursor_row;
        if (row.contains(cursor)) break;
    }

    const margin = @min(scrolloff, (height - 1) / 2);
    const top = std.math.clamp(old_top, cursor_row -| (height - 1 - margin), cursor_row -| margin);
    var rows = origin;
    for (0..top) |_| _ = rows.next();
    window.scroll_line = rows.line;
    window.scroll_wrap = rows.start - rows.line_start;
    return rows;
}

fn paintWindow(
    editor: *editor_module.Editor,
    grid: *hondo.cell_grid.CellGrid,
    window_id: editor_module.WindowId,
    bounds: hondo.native_view.Bounds,
) !void {
    if (bounds.width == 0 or bounds.height == 0) return;
    const window = editor.windowById(window_id) orelse return;
    const buffer = editor.bufferById(window.buffer_id) orelse return;
    const text = buffer.text.items;
    const active = editor.activeTabConst().activeWindowId() == window_id;
    const cursor_line = editor.positionForWindow(window_id).line - 1;
    const gutter = gutterWidth(bounds.width);
    const width = bounds.width - gutter;
    const content_x = bounds.x + gutter;
    var rows = visibleRows(text, window, cursor_line, width, bounds.height);
    const selection = if (active and (editor.mode == .visual or editor.mode == .visual_line)) editor.visualRange() else null;
    const pattern = Pattern.init(editor.activeSearchPattern());
    var search_from = rows.line_start;
    var first_capture: usize = 0;

    for (0..bounds.height) |index| {
        const row = rows.next() orelse break;
        const y = bounds.y + index;
        const current_line = row.line == cursor_line;
        // The core's H/M/L and page motions use logical lines.
        window.viewport_height = row.line - window.scroll_line + 1;
        if (row.start == row.line_start and gutter > 0) {
            var number_buffer: [16]u8 = undefined;
            const display_number = if (current_line)
                row.line + 1
            else
                @max(cursor_line, row.line) - @min(cursor_line, row.line);
            const number = std.fmt.bufPrint(&number_buffer, "{d} ", .{display_number}) catch "";
            const line_style = if (current_line)
                themedStyle("CursorLineNr", .{ .foreground = .{ .ansi = 13 } })
            else
                themedStyle("LineNr", .{ .foreground = .{ .ansi = 8 }, .attributes = .{ .dim = true } });
            try grid.paintUtf8Styled(bounds.x + (gutter -| number.len), y, number, gutter, line_style);
        }

        const line = text[row.start..row.end];
        try grid.paintUtf8(content_x, y, line, width);
        try paintSyntaxHighlights(editor, grid, buffer.id, row.start, row.end, content_x, y, width, &first_capture);
        try paintExtmarks(editor, grid, buffer.id, row, bounds.x, gutter, content_x, y, width, line);

        if (active and current_line)
            try shade(grid, bounds.x, y, bounds.width, .{ .background = .{ .rgb = .{ .r = 27, .g = 29, .b = 45 } } });
        if (width >= 80)
            try shade(grid, content_x + 79, y, 1, .{ .background = .{ .rgb = .{ .r = 35, .g = 36, .b = 50 } } });

        if (pattern.bytes.len > 0) {
            // Include a lookahead for matches spanning a wrap. Resume at that
            // match on the continuation so both halves receive the same style.
            const limit = @min(text.len, row.end +| (pattern.bytes.len - 1));
            while (pattern.find(text[0..limit], search_from)) |found| {
                const finish = found + pattern.bytes.len;
                if (finish <= row.start) {
                    search_from = finish;
                    continue;
                }
                const style = if (active and found == window.cursor)
                    themedStyle("CurSearch", .{ .foreground = .{ .ansi = 0 }, .background = .{ .ansi = 11 }, .attributes = .{ .bold = true } })
                else
                    themedStyle("Search", .{ .background = .{ .rgb = .{ .r = 64, .g = 65, .b = 102 } } });
                try shadeBytes(grid, content_x, y, row, text, found, finish, style);
                search_from = found;
                if (finish > row.end) break;
                search_from = finish;
            } else search_from = @max(search_from, row.end);
        }

        if (selection) |selected| {
            const style = themedStyle("Visual", .{ .background = .{ .rgb = .{ .r = 55, .g = 66, .b = 96 } } });
            if (editor.mode == .visual_line) {
                if (row.line_start >= selected.start and (row.line_start < selected.end or current_line))
                    try shade(grid, content_x, y, width, style);
            } else try shadeBytes(grid, content_x, y, row, text, selected.start, selected.end, style);
        }

        if (active and row.contains(window.cursor)) {
            const column = row.columnAt(text, window.cursor);
            if (column < width) try shade(grid, content_x + column, y, 1, .{ .attributes = .{ .reverse = true } });
        }
    }
}

fn shadeBytes(grid: *hondo.cell_grid.CellGrid, x: usize, y: usize, row: wrapped.Row, text: []const u8, start: usize, end: usize, style: hondo.style.Style) !void {
    const left = @max(start, row.start);
    const right = @min(end, row.end);
    if (left >= right) return;
    const prefix = hondo.cell_grid.displayWidth(text[row.start..left]);
    try shade(grid, x + prefix, y, hondo.cell_grid.displayWidth(text[left..right]), style);
}

// Apply backgrounds after syntax painting to retain token colors and avoid
// replacing text or splitting a multi-cell grapheme under the guide or cursor.
fn shade(grid: *hondo.cell_grid.CellGrid, x: usize, y: usize, width: usize, style: hondo.style.Style) !void {
    if (y >= grid.height or x >= grid.width) return;
    var column = x;
    if (column > 0 and grid.get(column, y).?.kind == .continuation) column -= 1;
    while (column < @min(grid.width, x + width)) {
        const cell = grid.get(column, y).?;
        var combined = cell.style;
        if (style.background != .terminal_default) combined.background = style.background;
        if (style.foreground != .terminal_default) combined.foreground = style.foreground;
        combined.attributes.bold = combined.attributes.bold or style.attributes.bold;
        combined.attributes.italic = combined.attributes.italic or style.attributes.italic;
        combined.attributes.underline = combined.attributes.underline or style.attributes.underline;
        combined.attributes.dim = combined.attributes.dim or style.attributes.dim;
        combined.attributes.reverse = combined.attributes.reverse or style.attributes.reverse;
        if (cell.kind == .lead) {
            try grid.setGraphemeStyled(column, y, cell.grapheme, cell.width, combined);
        } else {
            try grid.setStyled(column, y, ' ', combined);
        }
        column += @max(1, cell.width);
    }
}

fn paintSyntaxHighlights(
    editor: *const editor_module.Editor,
    grid: *hondo.cell_grid.CellGrid,
    buffer_id: editor_module.BufferId,
    line_start: usize,
    line_end: usize,
    content_x: usize,
    y: usize,
    content_width: usize,
    first_capture: *usize,
) !void {
    const buffer = editor.bufferByIdConst(buffer_id) orelse return;
    const highlights = editor.syntaxHighlightsForBuffer(buffer_id);
    while (first_capture.* < highlights.len and highlights[first_capture.*].range.end_byte <= line_start) first_capture.* += 1;
    for (highlights[first_capture.*..]) |highlight| {
        if (highlight.range.start_byte >= line_end) break;
        const start = @max(line_start, @as(usize, @intCast(highlight.range.start_byte)));
        const end = @min(line_end, @as(usize, @intCast(highlight.range.end_byte)));
        if (start >= end or start > buffer.text.items.len or end > buffer.text.items.len) continue;
        const prefix_width = hondo.cell_grid.displayWidth(buffer.text.items[line_start..start]);
        if (prefix_width >= content_width) continue;
        try grid.paintUtf8Styled(
            content_x + prefix_width,
            y,
            buffer.text.items[start..end],
            content_width - prefix_width,
            syntaxStyle(highlight.capture),
        );
    }
}

fn paintExtmarks(
    editor: *const editor_module.Editor,
    grid: *hondo.cell_grid.CellGrid,
    buffer_id: editor_module.BufferId,
    row: wrapped.Row,
    gutter_x: usize,
    gutter: usize,
    content_x: usize,
    y: usize,
    content_width: usize,
    line: []const u8,
) !void {
    const buffer = editor.bufferByIdConst(buffer_id) orelse return;
    const line_start = row.start;
    const line_end = row.end;
    for (buffer.extmarks.items()) |mark| {
        const anchored_here = row.contains(mark.start);
        if (anchored_here and gutter > 0) {
            if (mark.sign) |sign| try grid.paintUtf8Styled(gutter_x, y, sign, 1, extmarkStyle(mark.highlight));
        }
        if (mark.highlight != null and mark.end > mark.start) {
            const start = @max(line_start, mark.start);
            const finish = @min(line_end, mark.end);
            if (start < finish and start <= buffer.text.items.len and finish <= buffer.text.items.len) {
                const prefix = hondo.cell_grid.displayWidth(buffer.text.items[line_start..start]);
                if (prefix < content_width) {
                    try grid.paintUtf8Styled(content_x + prefix, y, buffer.text.items[start..finish], content_width - prefix, extmarkStyle(mark.highlight));
                }
            }
        }
        if (row.last and mark.start >= row.line_start and mark.start <= row.end) {
            if (mark.virtual_text) |annotation| {
                const used = hondo.cell_grid.displayWidth(line);
                if (used + 1 < content_width) {
                    try grid.paintUtf8Styled(
                        content_x + used + 1,
                        y,
                        annotation,
                        content_width - used - 1,
                        themedStyle("VirtualText", .{ .foreground = .{ .ansi = 8 }, .attributes = .{ .italic = true, .dim = true } }),
                    );
                }
            }
        }
    }
}

fn extmarkStyle(name: ?[]const u8) @TypeOf((hondo.cell_grid.Cell{}).style) {
    const value = name orelse return themedStyle("PluginAccent", .{ .foreground = .{ .ansi = 13 } });
    if (theme_module.activeStyle(value) != null) return themedStyle(value, .{});
    if (std.mem.eql(u8, value, "DiagnosticError")) return .{ .foreground = .{ .ansi = 9 }, .attributes = .{ .bold = true } };
    if (std.mem.eql(u8, value, "DiagnosticWarn")) return .{ .foreground = .{ .ansi = 11 }, .attributes = .{ .bold = true } };
    if (std.mem.eql(u8, value, "DiagnosticInfo")) return .{ .foreground = .{ .ansi = 14 } };
    if (std.mem.eql(u8, value, "DiagnosticHint")) return .{ .foreground = .{ .ansi = 8 }, .attributes = .{ .italic = true } };
    return themedStyle("PluginAccent", .{ .foreground = .{ .ansi = 13 } });
}

fn syntaxStyle(capture: []const u8) @TypeOf((hondo.cell_grid.Cell{}).style) {
    const fallback: @TypeOf((hondo.cell_grid.Cell{}).style) = if (std.mem.indexOf(u8, capture, "comment") != null)
        .{ .foreground = .{ .ansi = 8 }, .attributes = .{ .italic = true } }
    else if (std.mem.indexOf(u8, capture, "string") != null)
        .{ .foreground = .{ .ansi = 10 } }
    else if (std.mem.indexOf(u8, capture, "keyword") != null)
        .{ .foreground = .{ .ansi = 13 }, .attributes = .{ .bold = true } }
    else if (std.mem.indexOf(u8, capture, "function") != null)
        .{ .foreground = .{ .ansi = 14 } }
    else if (std.mem.indexOf(u8, capture, "type") != null)
        .{ .foreground = .{ .ansi = 12 } }
    else if (std.mem.indexOf(u8, capture, "number") != null or std.mem.indexOf(u8, capture, "constant") != null)
        .{ .foreground = .{ .ansi = 11 } }
    else if (std.mem.indexOf(u8, capture, "operator") != null)
        .{ .foreground = .{ .ansi = 6 } }
    else
        .{};
    const group = theme_module.groupForCapture(capture) orelse return fallback;
    return themedStyle(group, fallback);
}

fn themedStyle(
    group: []const u8,
    fallback: @TypeOf((hondo.cell_grid.Cell{}).style),
) @TypeOf((hondo.cell_grid.Cell{}).style) {
    const source = theme_module.activeStyle(group) orelse return fallback;
    var result: @TypeOf((hondo.cell_grid.Cell{}).style) = .{};
    if (source.foreground) |foreground| result.foreground = .{ .ansi = @intCast(foreground) };
    if (source.background) |background| result.background = .{ .ansi = @intCast(background) };
    result.attributes.bold = source.bold;
    result.attributes.italic = source.italic;
    result.attributes.dim = source.dim;
    result.attributes.underline = source.underline;
    return result;
}

fn hitLayout(
    tab: *const editor_module.TabPage,
    node_index: usize,
    bounds: hondo.native_view.Bounds,
    x: usize,
    y: usize,
) ?WindowHit {
    if (x < bounds.x or y < bounds.y or x >= bounds.x + bounds.width or y >= bounds.y + bounds.height) return null;
    if (node_index >= tab.layout_nodes.items.len) return null;
    return switch (tab.layout_nodes.items[node_index]) {
        .window => |window_id| .{ .window_id = window_id, .bounds = bounds },
        .split => |split| switch (split.axis) {
            .vertical => blk: {
                if (bounds.width < 3) break :blk hitLayout(tab, split.first, bounds, x, y);
                const first_width = (bounds.width - 1) / 2;
                const divider_x = bounds.x + first_width;
                if (x < divider_x) break :blk hitLayout(tab, split.first, .{
                    .x = bounds.x,
                    .y = bounds.y,
                    .width = first_width,
                    .height = bounds.height,
                }, x, y);
                if (x == divider_x) break :blk null;
                break :blk hitLayout(tab, split.second, .{
                    .x = divider_x + 1,
                    .y = bounds.y,
                    .width = bounds.width - first_width - 1,
                    .height = bounds.height,
                }, x, y);
            },
            .horizontal => blk: {
                if (bounds.height < 3) break :blk hitLayout(tab, split.first, bounds, x, y);
                const first_height = (bounds.height - 1) / 2;
                const divider_y = bounds.y + first_height;
                if (y < divider_y) break :blk hitLayout(tab, split.first, .{
                    .x = bounds.x,
                    .y = bounds.y,
                    .width = bounds.width,
                    .height = first_height,
                }, x, y);
                if (y == divider_y) break :blk null;
                break :blk hitLayout(tab, split.second, .{
                    .x = bounds.x,
                    .y = divider_y + 1,
                    .width = bounds.width,
                    .height = bounds.height - first_height - 1,
                }, x, y);
            },
        },
    };
}

fn publishState(state: *State, context: hondo.native_view.Context) !void {
    const position = state.editor.cursorPosition();
    var command_buffer: [160]u8 = undefined;
    const command = state.editor.commandDisplay(&command_buffer);
    const diagnostics = diagnosticCount(state.editor);
    const symbols = if (state.editor.lsp_state.last_symbols) |value| value.items.len else 0;
    const references = if (state.editor.lsp_state.last_locations_are_references)
        if (state.editor.lsp_state.last_locations) |value| value.items.len else 0
    else
        0;

    const payload = try std.json.Stringify.valueAlloc(state.editor.allocator, .{
        .mode = state.editor.modeName(),
        .line = position.line,
        .column = position.column,
        .modified = state.editor.currentBuffer().modified,
        .revision = state.editor.currentBuffer().revision,
        .commandOpen = state.editor.commandOpen(),
        .commandText = command,
        .status = state.editor.status(),
        .path = state.editor.currentPath() orelse "[No Name]",
        .project = state.editor.pinProjectRoot(),
        .branch = projectTreeBranch(),
        .buffers = state.editor.buffers.items.len,
        .windows = state.editor.activeTab().window_ids.items.len,
        .tabs = state.editor.tabs.items.len,
        .diagnostics = diagnostics,
        .symbols = symbols,
        .references = references,
        .pins = state.editor.pins.entries.items,
        .pinSwitcherOpen = state.editor.pin_switcher_open,
        .pinSwitcherIndex = state.editor.pin_switcher_index,
        .popupOpen = state.editor.popup.open,
        .popupKind = @tagName(state.editor.popup.kind),
        .popupTitle = state.editor.popup.title.items,
        .popupItems = state.editor.popup.items.items,
        .popupSelected = state.editor.popup.selected,
    }, .{});
    defer state.editor.allocator.free(payload);
    try context.notify(payload);
}

fn diagnosticCount(editor: *const editor_module.Editor) usize {
    var total: usize = 0;
    for (editor.buffers.items) |buffer| total += buffer.extmarks.diagnosticCount();
    return total;
}
fn escapeJson(source: []const u8, output: []u8) []const u8 {
    var index: usize = 0;
    for (source) |byte| {
        const escaped: []const u8 = switch (byte) {
            '"' => "\\\"",
            '\\' => "\\\\",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
            else => "",
        };
        if (escaped.len != 0) {
            if (index + escaped.len > output.len) break;
            @memcpy(output[index .. index + escaped.len], escaped);
            index += escaped.len;
        } else if (byte >= 0x20) {
            if (index >= output.len) break;
            output[index] = byte;
            index += 1;
        }
    }
    return output[0..index];
}

fn byteOffsetForLine(text: []const u8, line_index: usize) usize {
    var line: usize = 0;
    var index: usize = 0;
    while (line < line_index and index < text.len) : (index += 1) {
        if (text[index] == '\n') line += 1;
    }
    return if (line == line_index) index else text.len;
}

const component = hondo.native_view.Component{
    .create = create,
    .destroy = destroy,
    .measure = measure,
    .paint = paint,
    .update_props = updateProps,
    .input = input,
};

test "Zim EditorView handles 10000 insert keys without JavaScript dispatch" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    _ = try editor.handleKey(.{ .codepoint = 'i' });
    _ = bind(&editor);
    defer unbind(&editor);

    var scene = try hondo.scene.Scene.init(std.testing.allocator);
    defer scene.deinit();
    try scene.createElement(1, "box");
    try scene.setPropertyJson(1, "nativeType", "\"zim.editor\"");
    try scene.setPropertyJson(1, "focusable", "true");
    try scene.insertNode(0, 1, null);

    var registry = hondo.native_view.Registry.init(std.testing.allocator);
    defer registry.deinit();
    try registry.register(native_type, component);
    try registry.sync(&scene);

    var focus = hondo.focus.Manager{};
    _ = try focus.set(&scene, 1);
    var runtime = try hondo.runtime.Runtime.init();
    defer runtime.deinit();

    const iterations: usize = 10_000;
    const start = std.Io.Clock.Timestamp.now(std.testing.io, .awake);
    for (0..iterations) |_| {
        const result = try hondo.native_view_runtime.dispatchInteractive(
            std.testing.allocator,
            &runtime,
            &scene,
            &focus,
            &registry,
            .{ .key = .{ .codepoint = 'x' } },
            80,
            24,
        );
        try std.testing.expectEqual(hondo.native_view_runtime.DispatchPath.native, result.path);
    }
    const end = std.Io.Clock.Timestamp.now(std.testing.io, .awake);
    try std.testing.expectEqual(iterations, editor.text().len);
    try std.testing.expect(start.durationTo(end).raw.toNanoseconds() > 0);
}

test "native renderer styles follow the active v1 theme registry" {
    var store = theme_module.Store.init(std.testing.allocator);
    defer store.deinit();
    try store.load("zim");
    theme_module.activate(&store);
    defer theme_module.deactivate(&store);

    try store.set("Keyword", .{ .foreground = 2, .italic = true });
    const style = syntaxStyle("keyword.function");
    try std.testing.expect(style.foreground.eql(.{ .ansi = 2 }));
    try std.testing.expect(style.attributes.italic);
}

test "split layout paints two native editor windows with a divider" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("left\nwindow");
    _ = try editor.splitActive(.vertical);

    var grid = try hondo.cell_grid.CellGrid.init(std.testing.allocator, 40, 8);
    defer grid.deinit();
    try paintLayout(&editor, &grid, editor.activeTabConst(), editor.activeTabConst().root, .{
        .x = 0,
        .y = 0,
        .width = 40,
        .height = 8,
    });
    const divider = grid.get(19, 0).?;
    try std.testing.expectEqualStrings("│", divider.grapheme);
}

test "wrapped prose keeps logical numbers and an exact-width cursor without editing bytes" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    const text = "hi\nabcdefgh\nok";
    try editor.setText(text);
    editor.setCursor("hi\nabcdefgh".len);
    const window = editor.currentWindow();
    var grid = try hondo.cell_grid.CellGrid.init(std.testing.allocator, 10, 7);
    defer grid.deinit();
    try paintWindow(&editor, &grid, window.id, .{ .x = 0, .y = 0, .width = 10, .height = 7 });
    for ([_][]const u8{ "    1 hi  ", "    2 abcd", "      efgh", "          ", "    1 ok  " }, 0..) |expected, index| {
        const row = try grid.rowUtf8(std.testing.allocator, index);
        defer std.testing.allocator.free(row);
        try std.testing.expectEqualStrings(expected, row);
    }
    try std.testing.expect(grid.get(6, 3).?.style.attributes.reverse);
    try std.testing.expect(!grid.get(6, 2).?.style.attributes.reverse);
    try std.testing.expect(grid.get(6, 1).?.style.background.eql(grid.get(9, 2).?.style.background));
    try std.testing.expectEqualStrings(text, editor.text());
    try std.testing.expect(!editor.currentBufferConst().modified);
}

test "single-line HTML scrolls in screen rows and reflows on resize" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, "page.html");
    defer editor.deinit();
    const text = "<html><body>0123456789</body></html>";
    try editor.setText(text);
    editor.setCursor(text.len - 1);
    const window = editor.currentWindow();
    var grid = try hondo.cell_grid.CellGrid.init(std.testing.allocator, 48, 3);
    defer grid.deinit();
    try paintWindow(&editor, &grid, window.id, .{ .x = 0, .y = 0, .width = 10, .height = 3 });
    try std.testing.expectEqual(0, window.scroll_line);
    try std.testing.expect(window.scroll_wrap > 0);
    const tail = grid.get(6 + (text.len - 1) % 4, 1).?;
    try std.testing.expectEqualStrings(">", tail.grapheme);
    try std.testing.expect(tail.style.attributes.reverse);
    grid.clear();
    try paintWindow(&editor, &grid, window.id, .{ .x = 0, .y = 0, .width = 48, .height = 3 });
    try std.testing.expectEqual(0, window.scroll_wrap);
    try std.testing.expect(grid.get(6 + text.len - 1, 0).?.style.attributes.reverse);
    try std.testing.expectEqualStrings(text, editor.text());
}

test "wrapped search and visual selection style both sides of a row boundary" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("xxReference reference\nnext");
    for ("/reference") |cp| _ = try editor.handleKey(.{ .codepoint = cp });
    const window = editor.currentWindow();
    const bounds = hondo.native_view.Bounds{ .x = 0, .y = 0, .width = 12, .height = 9 };
    var grid = try hondo.cell_grid.CellGrid.init(std.testing.allocator, 12, 9);
    defer grid.deinit();
    try paintWindow(&editor, &grid, window.id, bounds);
    try std.testing.expect(grid.get(8, 0).?.style.attributes.reverse);
    try std.testing.expect(grid.get(11, 0).?.style.background.eql(.{ .ansi = 11 }));
    try std.testing.expect(grid.get(6, 1).?.style.background.eql(.{ .ansi = 11 }));
    try std.testing.expect(!grid.get(6, 2).?.style.background.eql(.{ .ansi = 11 }));
    try std.testing.expect(!grid.get(6, 2).?.style.background.eql(grid.get(6, 0).?.style.background));
    _ = try editor.handleKey(.escape);
    _ = try editor.handleKey(.{ .codepoint = 'V' });
    grid.clear();
    try paintWindow(&editor, &grid, window.id, bounds);
    try std.testing.expect(grid.get(6, 0).?.style.background.eql(grid.get(11, 3).?.style.background));
    try std.testing.expect(!grid.get(6, 0).?.style.background.eql(grid.get(6, 4).?.style.background));
}

test "wrapped extmarks draw one sign and keep virtual text at logical EOL" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("0123456");
    const ns = try editor.extmarkNamespaceCreate("wrap-test");
    _ = try editor.extmarkSet(editor.currentBufferConst().id, ns, 5, .{ .end = 7, .sign = "!", .highlight = "DiagnosticError" });
    _ = try editor.extmarkSet(editor.currentBufferConst().id, ns, 0, .{ .virtual_text = "x" });
    var grid = try hondo.cell_grid.CellGrid.init(std.testing.allocator, 11, 4);
    defer grid.deinit();
    try paintWindow(&editor, &grid, editor.currentWindowConst().id, .{ .x = 0, .y = 0, .width = 11, .height = 4 });
    try std.testing.expectEqualStrings(" ", grid.get(0, 0).?.grapheme);
    try std.testing.expectEqualStrings("!", grid.get(0, 1).?.grapheme);
    try std.testing.expect(grid.get(6, 1).?.style.foreground.eql(.{ .ansi = 9 }));
    try std.testing.expectEqualStrings("x", grid.get(9, 1).?.grapheme);
}

test "wrapped click and wheel events track one long line with a nonzero origin" {
    var editor = try editor_module.Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("0123界ab456789abcdefghijklmnopqrstuvwxyz");
    var registry = hondo.native_view.Registry.init(std.testing.allocator);
    defer registry.deinit();
    const context = hondo.native_view.Context{ .registry = &registry, .node_id = 1 };
    var state = State{
        .editor = &editor,
        .has_bounds = true,
        .last_bounds = .{ .x = 10, .y = 1, .width = 10, .height = 5 },
    };
    _ = try handleMouse(&state, context, .{ .x = 18, .y = 2, .button = .left, .action = .press });
    try std.testing.expectEqual("0123界".len, editor.cursor());
    _ = try handleMouse(&state, context, .{ .x = 17, .y = 1, .button = .wheel_down, .action = .scroll });
    const window = editor.currentWindow();
    var rows = visibleRows(editor.text(), window, 0, 4, 5);
    try std.testing.expectEqual("0123界ab4567".len, rows.next().?.start);
    try std.testing.expectEqual(0, window.scroll_line);
    _ = try handleMouse(&state, context, .{ .x = 17, .y = 1, .button = .wheel_up, .action = .scroll });
    rows = visibleRows(editor.text(), window, 0, 4, 5);
    try std.testing.expectEqual(0, rows.next().?.start);
}
