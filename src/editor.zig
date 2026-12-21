const std = @import("std");
const buffer_module = @import("buffer.zig");
const workspace = @import("workspace.zig");
const language_bridge = @import("language_bridge.zig");
const lsp_bridge = @import("lsp_bridge.zig");
const pins_module = @import("pins.zig");
const extmarks_module = @import("extmarks.zig");
const Pattern = @import("search.zig").Pattern;
const plugin_ui = @import("plugin_ui.zig");

pub const Buffer = buffer_module.Buffer;
pub const BufferId = buffer_module.BufferId;
pub const Window = workspace.Window;
pub const WindowId = workspace.WindowId;
pub const TabPage = workspace.TabPage;
pub const TabId = workspace.TabId;
pub const SplitAxis = workspace.SplitAxis;
pub const LayoutNode = workspace.LayoutNode;

pub const Mode = enum {
    normal,
    insert,
    visual,
    visual_line,
    visual_block,
    operator_pending,
    command_line,
};

pub const Position = struct {
    line: usize,
    column: usize,
};

pub const Key = union(enum) {
    codepoint: u21,
    enter,
    backspace,
    tab,
    shift_tab,
    escape,
    ctrl_b,
    ctrl_c,
    ctrl_d,
    ctrl_e,
    ctrl_f,
    ctrl_h,
    ctrl_i,
    ctrl_j,
    ctrl_k,
    ctrl_l,
    ctrl_o,
    ctrl_r,
    ctrl_u,
    ctrl_v,
    ctrl_y,
    up,
    down,
    left,
    right,
};

pub const HandleResult = struct {
    handled: bool = true,
    command_open: bool = false,
    quit_requested: bool = false,
};

pub const Operator = enum {
    delete,
    change,
    yank,
};

pub const RegisterKind = buffer_module.RegisterKind;

pub const Register = struct {
    bytes: std.ArrayList(u8) = .empty,
    kind: RegisterKind = .characterwise,

    fn deinit(self: *Register, allocator: std.mem.Allocator) void {
        self.bytes.deinit(allocator);
        self.* = undefined;
    }

    fn set(self: *Register, allocator: std.mem.Allocator, bytes: []const u8, kind: RegisterKind) !void {
        self.bytes.items.len = 0;
        try self.bytes.appendSlice(allocator, bytes);
        self.kind = kind;
    }
};

pub const Keymap = struct {
    mode: Mode,
    from: u21,
    to: u21,
};

const CommandPrompt = enum {
    ex,
    search_forward,
    search_backward,
};

const TextObjectScope = enum {
    inner,
    around,
};

const FindPending = struct {
    till: bool,
    backwards: bool,
    count: usize = 1,
};

const Range = struct {
    start: usize,
    end: usize,
    kind: RegisterKind = .characterwise,
};

const Location = struct {
    buffer_id: BufferId,
    offset: usize,
};

const FindRepeat = struct {
    pending: FindPending,
    target: u21,
};

const StructuralMotionPending = struct {
    direction: language_bridge.MotionDirection,
    count: usize,
};

const RegisterWrite = enum { yank, delete };

const BlockInsert = struct {
    first_line: usize,
    last_line: usize,
    column: usize,
};

pub const FoldRange = struct {
    start_line: usize,
    end_line: usize,
};

const FoldSource = enum { manual, provider };

pub const Fold = struct {
    window_id: WindowId,
    start_line: usize,
    end_line: usize,
    closed: bool = false,
    source: FoldSource = .manual,
};

pub const Editor = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    mode: Mode = .normal,
    buffers: std.ArrayList(Buffer) = .empty,
    windows: std.ArrayList(Window) = .empty,
    tabs: std.ArrayList(TabPage) = .empty,
    active_tab_index: usize = 0,
    next_buffer_id: BufferId = 1,
    next_window_id: WindowId = 1,
    next_tab_id: TabId = 1,
    project_root: ?[]u8 = null,
    language_state: language_bridge.State,
    lsp_state: lsp_bridge.State,
    pins: pins_module.Store,
    extmark_namespaces: extmarks_module.Registry,
    lsp_diagnostic_namespace: extmarks_module.NamespaceId = 0,
    popup: plugin_ui.Model,
    completion_generation_seen: u64 = 0,
    pin_switcher_open: bool = false,
    pin_switcher_index: usize = 0,

    unnamed_register: Register = .{},
    named_registers: [26]Register = [_]Register{.{}} ** 26,
    numbered_registers: [10]Register = [_]Register{.{}} ** 10,
    small_delete_register: Register = .{},
    selected_register: ?u8 = null,
    pending_register_select: bool = false,

    macro_registers: [26]std.ArrayList(Key) = [_]std.ArrayList(Key){.empty} ** 26,
    recording_macro: ?usize = null,
    replaying_macro: bool = false,
    last_macro: ?usize = null,
    pending_macro_record: bool = false,
    pending_macro_play: bool = false,

    marks: [26]?Location = [_]?Location{null} ** 26,
    pending_mark_set: bool = false,
    pending_mark_line: bool = false,
    pending_mark_exact: bool = false,
    jump_list: std.ArrayList(Location) = .empty,
    jump_index: usize = 0,
    change_list: std.ArrayList(Location) = .empty,
    change_index: usize = 0,

    alternate_buffer: ?BufferId = null,
    search_pattern: std.ArrayList(u8) = .empty,
    search_origin: usize = 0,
    search_forward: bool = true,
    highlight_search: bool = false,
    command_line: std.ArrayList(u8) = .empty,
    command_prompt: CommandPrompt = .ex,
    visual_anchor: ?usize = null,
    count_prefix: usize = 0,
    pending_operator: ?Operator = null,
    pending_text_object: ?TextObjectScope = null,
    pending_find: ?FindPending = null,
    last_find: ?FindRepeat = null,
    pending_g: bool = false,
    pending_z: bool = false,
    pending_structural_motion: ?StructuralMotionPending = null,
    operator_count: usize = 1,

    folds: std.ArrayList(Fold) = .empty,
    block_insert: ?BlockInsert = null,
    block_insert_text: std.ArrayList(u8) = .empty,

    undo_group_active: bool = false,
    recording_change: bool = false,
    replaying_change: bool = false,
    current_change: std.ArrayList(Key) = .empty,
    last_change: std.ArrayList(Key) = .empty,
    keymaps: std.ArrayList(Keymap) = .empty,

    quit_requested: bool = false,
    status_buffer: [256]u8 = [_]u8{0} ** 256,
    status_len: usize = 0,

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        target: ?[]const u8,
    ) !Editor {
        var self = Editor{
            .allocator = allocator,
            .io = io,
            .language_state = try language_bridge.State.init(allocator),
            .lsp_state = lsp_bridge.State.init(allocator, io),
            .pins = pins_module.Store.init(allocator, io),
            .extmark_namespaces = extmarks_module.Registry.init(allocator),
            .popup = plugin_ui.Model.init(allocator),
        };
        errdefer self.deinit();
        self.lsp_diagnostic_namespace = try self.extmark_namespaces.create("zim.lsp.diagnostics");

        const buffer_id = self.allocateBufferId();
        try self.buffers.append(allocator, try Buffer.init(allocator, buffer_id, target));
        const window_id = self.allocateWindowId();
        try self.windows.append(allocator, .{ .id = window_id, .buffer_id = buffer_id });
        const tab_id = self.allocateTabId();
        try self.tabs.append(allocator, try TabPage.init(allocator, tab_id, window_id));
        return self;
    }

    pub fn deinit(self: *Editor) void {
        for (self.buffers.items) |*buffer| buffer.deinit(self.allocator);
        self.buffers.deinit(self.allocator);
        self.windows.deinit(self.allocator);
        for (self.tabs.items) |*tab| tab.deinit(self.allocator);
        self.tabs.deinit(self.allocator);
        if (self.project_root) |root| self.allocator.free(root);
        self.language_state.deinit();
        self.lsp_state.deinit();
        self.pins.deinit();
        self.extmark_namespaces.deinit();
        self.popup.deinit();
        self.unnamed_register.deinit(self.allocator);
        for (&self.named_registers) |*register| register.deinit(self.allocator);
        for (&self.numbered_registers) |*register| register.deinit(self.allocator);
        self.small_delete_register.deinit(self.allocator);
        for (&self.macro_registers) |*macro| macro.deinit(self.allocator);
        self.jump_list.deinit(self.allocator);
        self.change_list.deinit(self.allocator);
        self.folds.deinit(self.allocator);
        self.block_insert_text.deinit(self.allocator);
        self.search_pattern.deinit(self.allocator);
        self.command_line.deinit(self.allocator);
        self.current_change.deinit(self.allocator);
        self.last_change.deinit(self.allocator);
        self.keymaps.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn loadInitial(self: *Editor) !void {
        const buffer = self.currentBuffer();
        switch (try buffer.loadFromDisk(self.io, self.allocator)) {
            .loaded => self.setStatus("opened {s}", .{buffer.path.?}),
            .new_file => if (buffer.path) |path| self.setStatus("new file {s}", .{path}),
            .directory => {
                if (buffer.path) |path| {
                    if (self.project_root) |old| self.allocator.free(old);
                    self.project_root = try self.allocator.dupe(u8, path);
                    try buffer.setPath(self.allocator, null);
                    self.setStatus("project {s}", .{self.project_root.?});
                }
            },
        }
        try self.syncCurrentLanguage(true);
        try self.syncCurrentLsp(true);
    }

    pub fn text(self: *const Editor) []const u8 {
        return self.currentBufferConst().text.items;
    }

    pub fn currentPath(self: *const Editor) ?[]const u8 {
        return self.currentBufferConst().path;
    }

    pub fn pinProjectRoot(self: *const Editor) []const u8 {
        if (self.project_root) |root| return root;
        if (self.currentPath()) |path| return std.fs.path.dirname(path) orelse ".";
        return ".";
    }

    pub fn configurePins(self: *Editor, config_root: []const u8) !void {
        try self.pins.configure(config_root, self.pinProjectRoot());
    }

    pub fn pinAddCurrent(self: *Editor, label: ?[]const u8) !?pins_module.PinId {
        const path = self.currentPath() orelse {
            self.setStatus("PinAdd requires a file-backed buffer", .{});
            return null;
        };
        const position = self.cursorPosition();
        const id = try self.pins.add(path, position.line, position.column, label);
        self.setStatus("pin {d}: {s}:{d}:{d}", .{ self.pins.count(), path, position.line, position.column });
        return id;
    }

    pub fn pinRemoveSlot(self: *Editor, slot: usize) !bool {
        if (!(try self.pins.removeSlot(slot))) {
            self.setStatus("pin {d} does not exist", .{slot});
            return false;
        }
        if (self.pin_switcher_index >= self.pins.count() and self.pin_switcher_index != 0) self.pin_switcher_index -= 1;
        if (self.pins.count() == 0) self.pin_switcher_open = false;
        self.setStatus("removed pin {d}", .{slot});
        return true;
    }

    pub fn pinMoveSlot(self: *Editor, from_slot: usize, to_slot: usize) !bool {
        if (!(try self.pins.moveSlot(from_slot, to_slot))) {
            self.setStatus("invalid pin move {d} -> {d}", .{ from_slot, to_slot });
            return false;
        }
        self.setStatus("moved pin {d} -> {d}", .{ from_slot, to_slot });
        return true;
    }

    pub fn pinJumpSlot(self: *Editor, slot: usize, exact: bool) !bool {
        const entry = self.pins.entryAtSlot(slot) orelse {
            self.setStatus("pin {d} does not exist", .{slot});
            return false;
        };
        const resolved = try self.pins.resolvePathAlloc(entry);
        defer self.allocator.free(resolved);

        const current_matches = if (self.currentPath()) |path| std.mem.eql(u8, path, resolved) else false;
        if (!current_matches) {
            _ = std.Io.Dir.cwd().statFile(self.io, resolved, .{}) catch |err| switch (err) {
                error.FileNotFound => {
                    self.setStatus("pin {d} target missing: {s}", .{ slot, resolved });
                    return false;
                },
                else => return err,
            };
            if (!(try self.editPath(resolved))) return false;
        }
        self.setCursorFromLineColumn(entry.line - 1, if (exact) entry.column - 1 else 0);
        self.setStatus("pin {d}: {s}:{d}:{d}", .{ slot, resolved, entry.line, entry.column });
        return true;
    }

    pub fn openPinSwitcher(self: *Editor) bool {
        if (self.pins.count() == 0) {
            self.setStatus("no pins; use :PinAdd first", .{});
            return false;
        }
        self.pin_switcher_open = true;
        if (self.pin_switcher_index >= self.pins.count()) self.pin_switcher_index = 0;
        self.setStatus("pins: 1-9 jump · j/k select · Enter jump · Esc close", .{});
        return true;
    }

    pub fn closePinSwitcher(self: *Editor) void {
        self.pin_switcher_open = false;
    }

    pub fn extmarkNamespaceCreate(self: *Editor, name: []const u8) !extmarks_module.NamespaceId {
        return self.extmark_namespaces.create(name);
    }

    pub fn extmarkNamespaceDelete(self: *Editor, namespace_id: extmarks_module.NamespaceId) bool {
        if (namespace_id == self.lsp_diagnostic_namespace) return false;
        if (!self.extmark_namespaces.delete(namespace_id)) return false;
        for (self.buffers.items) |*buffer| _ = buffer.extmarks.clearNamespace(namespace_id);
        return true;
    }

    pub fn extmarkSet(
        self: *Editor,
        buffer_id: BufferId,
        namespace_id: extmarks_module.NamespaceId,
        start: usize,
        options: extmarks_module.Options,
    ) !extmarks_module.ExtmarkId {
        if (!self.extmark_namespaces.contains(namespace_id)) return error.InvalidExtmarkNamespace;
        const buffer = self.bufferById(buffer_id) orelse return error.InvalidBuffer;
        const bounded_start = @min(start, buffer.text.items.len);
        var bounded = options;
        if (bounded.end) |finish| bounded.end = @min(finish, buffer.text.items.len);
        return buffer.extmarks.set(namespace_id, bounded_start, bounded);
    }

    pub fn extmarkDelete(self: *Editor, buffer_id: BufferId, namespace_id: extmarks_module.NamespaceId, id: extmarks_module.ExtmarkId) bool {
        const buffer = self.bufferById(buffer_id) orelse return false;
        return buffer.extmarks.remove(namespace_id, id);
    }

    pub fn extmarkClear(self: *Editor, buffer_id: BufferId, namespace_id: extmarks_module.NamespaceId) bool {
        const buffer = self.bufferById(buffer_id) orelse return false;
        return buffer.extmarks.clearNamespace(namespace_id);
    }

    pub fn publishDiagnostics(
        self: *Editor,
        buffer_id: BufferId,
        namespace_id: extmarks_module.NamespaceId,
        diagnostics: []const extmarks_module.Diagnostic,
    ) !void {
        if (!self.extmark_namespaces.contains(namespace_id)) return error.InvalidExtmarkNamespace;
        const buffer = self.bufferById(buffer_id) orelse return error.InvalidBuffer;
        try buffer.extmarks.publishDiagnostics(namespace_id, diagnostics);
    }

    pub fn popupShow(self: *Editor, kind: plugin_ui.Kind, title: []const u8, labels: []const []const u8) !void {
        try self.popup.show(kind, title, labels);
    }

    pub fn popupClose(self: *Editor) void {
        self.popup.close();
    }

    pub fn currentBuffer(self: *Editor) *Buffer {
        const id = self.currentWindow().buffer_id;
        return &self.buffers.items[self.bufferIndexById(id).?];
    }

    pub fn currentBufferConst(self: *const Editor) *const Buffer {
        const id = self.currentWindowConst().buffer_id;
        return &self.buffers.items[self.bufferIndexById(id).?];
    }

    pub fn bufferById(self: *Editor, id: BufferId) ?*Buffer {
        const index = self.bufferIndexById(id) orelse return null;
        return &self.buffers.items[index];
    }

    pub fn bufferByIdConst(self: *const Editor, id: BufferId) ?*const Buffer {
        const index = self.bufferIndexById(id) orelse return null;
        return &self.buffers.items[index];
    }

    pub fn currentWindow(self: *Editor) *Window {
        const id = self.activeTab().activeWindowId();
        return &self.windows.items[self.windowIndexById(id).?];
    }

    pub fn currentWindowConst(self: *const Editor) *const Window {
        const id = self.activeTabConst().activeWindowId();
        return &self.windows.items[self.windowIndexById(id).?];
    }

    pub fn windowById(self: *Editor, id: WindowId) ?*Window {
        const index = self.windowIndexById(id) orelse return null;
        return &self.windows.items[index];
    }

    pub fn windowByIdConst(self: *const Editor, id: WindowId) ?*const Window {
        const index = self.windowIndexById(id) orelse return null;
        return &self.windows.items[index];
    }

    pub fn activeTab(self: *Editor) *TabPage {
        return &self.tabs.items[self.active_tab_index];
    }

    pub fn activeTabConst(self: *const Editor) *const TabPage {
        return &self.tabs.items[self.active_tab_index];
    }

    pub fn setActiveWindow(self: *Editor, window_id: WindowId) bool {
        return self.activeTab().setActiveWindow(window_id);
    }

    pub fn cursor(self: *const Editor) usize {
        return self.currentWindowConst().cursor;
    }

    pub fn setCursor(self: *Editor, new_cursor: usize) void {
        const max = self.currentBuffer().text.items.len;
        self.currentWindow().cursor = @min(new_cursor, max);
    }

    pub fn cursorPosition(self: *const Editor) Position {
        return positionForOffset(self.currentBufferConst().text.items, self.cursor());
    }

    pub fn positionForWindow(self: *const Editor, window_id: WindowId) Position {
        const window = self.windowByIdConst(window_id) orelse return .{ .line = 1, .column = 1 };
        const buffer = self.bufferByIdConst(window.buffer_id) orelse return .{ .line = 1, .column = 1 };
        return positionForOffset(buffer.text.items, window.cursor);
    }

    pub fn setCursorFromLineColumn(self: *Editor, line_index: usize, byte_column: usize) void {
        const buffer = self.currentBuffer();
        self.currentWindow().cursor = offsetForLineColumn(buffer.text.items, line_index, byte_column);
    }

    pub fn setCursorForWindowFromLineColumn(
        self: *Editor,
        window_id: WindowId,
        line_index: usize,
        byte_column: usize,
    ) void {
        const window = self.windowById(window_id) orelse return;
        const buffer = self.bufferById(window.buffer_id) orelse return;
        window.cursor = offsetForLineColumn(buffer.text.items, line_index, byte_column);
    }

    pub fn setText(self: *Editor, value: []const u8) !void {
        try self.currentBuffer().setLoadedText(self.allocator, value);
        self.currentWindow().cursor = 0;
        try self.syncCurrentLanguage(true);
        try self.syncCurrentLsp(true);
    }

    pub fn syntaxHighlightsForBuffer(self: *const Editor, buffer_id: BufferId) []const language_bridge.HighlightSpan {
        return self.language_state.highlights(buffer_id);
    }

    pub fn symbolsForBuffer(self: *const Editor, buffer_id: BufferId) []const language_bridge.Symbol {
        return self.language_state.symbols(buffer_id);
    }

    pub fn languageRevision(self: *const Editor, buffer_id: BufferId) ?u64 {
        return self.language_state.revision(buffer_id);
    }

    pub fn syncCurrentLanguage(self: *Editor, force: bool) !void {
        const buffer = self.currentBufferConst();
        try self.language_state.syncBuffer(buffer, force);
        const provider = self.language_state.folds(buffer.id);
        const converted = try self.allocator.alloc(FoldRange, provider.len);
        defer self.allocator.free(converted);
        for (provider, converted) |source, *target| {
            target.* = .{
                .start_line = @intCast(source.range.start_point.row),
                .end_line = @intCast(source.range.end_point.row),
            };
        }
        try self.replaceProviderFolds(converted);
    }

    pub fn syncCurrentLsp(self: *Editor, force: bool) !void {
        try self.lsp_state.syncBuffer(self.currentBufferConst(), force);
    }

    pub fn lspStart(self: *Editor) !void {
        const path = self.currentPath() orelse return error.NoFileName;
        try self.lsp_state.startForPath(path, self.project_root orelse ".");
    }

    pub fn lspBeginDetachedForCurrent(self: *Editor) !u64 {
        const path = self.currentPath() orelse return error.NoFileName;
        return self.lsp_state.beginDetachedForPath(path, self.project_root orelse ".");
    }

    pub fn lspHandleIncoming(self: *Editor, body: []const u8) !void {
        const was_ready = self.lsp_state.client.state == .ready;
        try self.lsp_state.handleIncoming(body);
        try self.syncLspDiagnosticExtmarks();
        try self.syncCompletionPopup();
        if (!was_ready and self.lsp_state.client.state == .ready) {
            for (self.buffers.items) |*buffer| try self.lsp_state.syncBuffer(buffer, false);
        }
    }

    pub fn lspPollOnce(self: *Editor) !bool {
        var scratch: [64 * 1024]u8 = undefined;
        const body = try self.lsp_state.client.receiveOnce(&scratch) orelse return false;
        defer self.allocator.free(body);
        try self.lspHandleIncoming(body);
        return true;
    }

    pub fn lspRequestHover(self: *Editor) !u64 {
        try self.ensureLspReady();
        return self.lsp_state.requestHover(self.currentBufferConst(), self.cursor());
    }

    pub fn lspRequestSignatureHelp(self: *Editor) !u64 {
        try self.ensureLspReady();
        return self.lsp_state.requestSignatureHelp(self.currentBufferConst(), self.cursor());
    }

    pub fn lspRequestDefinition(self: *Editor) !u64 {
        try self.ensureLspReady();
        return self.lsp_state.requestDefinition(self.currentBufferConst(), self.cursor());
    }

    pub fn lspRequestReferences(self: *Editor) !u64 {
        try self.ensureLspReady();
        return self.lsp_state.requestReferences(self.currentBufferConst(), self.cursor());
    }

    pub fn lspRequestDocumentSymbols(self: *Editor) !u64 {
        try self.ensureLspReady();
        return self.lsp_state.requestDocumentSymbols(self.currentBufferConst());
    }

    pub fn lspRequestWorkspaceSymbols(self: *Editor, query: []const u8) !u64 {
        try self.ensureLspReady();
        const path = self.currentPath() orelse return error.NoFileName;
        const current_uri = try lsp_bridge.fileUriAlloc(self.allocator, path);
        defer self.allocator.free(current_uri);
        return self.lsp_state.requestWorkspaceSymbols(query, current_uri);
    }

    pub fn lspRequestRename(self: *Editor, new_name: []const u8) !u64 {
        try self.ensureLspReady();
        return self.lsp_state.requestRename(self.currentBufferConst(), self.cursor(), new_name);
    }

    pub fn lspRequestCodeAction(self: *Editor) !u64 {
        try self.ensureLspReady();
        const position = lsp_bridge.ProtocolPosition{
            .line = @intCast(self.cursorPosition().line - 1),
            .character = @intCast(self.cursorPosition().column - 1),
        };
        return self.lsp_state.requestCodeAction(self.currentBufferConst(), .{ .start = position, .end = position });
    }

    pub fn lspRequestFormatting(self: *Editor) !u64 {
        try self.ensureLspReady();
        return self.lsp_state.requestFormatting(self.currentBufferConst(), 4, true);
    }

    pub fn lspRequestCompletion(self: *Editor) !u64 {
        try self.ensureLspReady();
        return self.lsp_state.requestCompletion(self.currentBufferConst(), self.cursor());
    }

    pub fn lspCompletionCount(self: *const Editor) usize {
        return self.lsp_state.completionCount();
    }

    pub fn lspCompletionLabel(self: *const Editor, index: usize) ?[]const u8 {
        return self.lsp_state.completionLabel(index);
    }

    fn syncCompletionPopup(self: *Editor) !void {
        if (self.completion_generation_seen == self.lsp_state.completion_generation) return;
        self.completion_generation_seen = self.lsp_state.completion_generation;
        const completions = self.lsp_state.last_completions orelse {
            self.popup.close();
            return;
        };
        if (completions.items.len == 0) {
            self.popup.close();
            self.setStatus("no completions", .{});
            return;
        }
        const labels = try self.allocator.alloc([]const u8, completions.items.len);
        defer self.allocator.free(labels);
        for (completions.items, labels) |item, *label| label.* = item.label;
        try self.popup.show(.completion, "COMPLETION", labels);
        self.setStatus("completion: j/k select · Enter accept · Esc close", .{});
    }

    fn syncLspDiagnosticExtmarks(self: *Editor) !void {
        for (self.buffers.items) |*buffer| {
            const path = buffer.path orelse continue;
            const uri = try lsp_bridge.fileUriAlloc(self.allocator, path);
            defer self.allocator.free(uri);
            const source = self.lsp_state.diagnostics.itemsFor(uri);
            const diagnostics = try self.allocator.alloc(extmarks_module.Diagnostic, source.len);
            defer self.allocator.free(diagnostics);
            for (source, diagnostics) |item, *target| {
                const severity: extmarks_module.DiagnosticSeverity = if (item.severity) |value| switch (value) {
                    .error_level => .error_level,
                    .warning => .warning,
                    .information => .information,
                    .hint => .hint,
                } else .information;
                target.* = .{
                    .start = lsp_bridge.byteOffsetFromProtocolPosition(buffer.text.items, item.range.start),
                    .end = lsp_bridge.byteOffsetFromProtocolPosition(buffer.text.items, item.range.end),
                    .severity = severity,
                    .message = item.message,
                };
            }
            try buffer.extmarks.publishDiagnostics(self.lsp_diagnostic_namespace, diagnostics);
        }
    }

    pub fn lspNextDiagnostic(self: *Editor, forward: bool) !bool {
        const destination = try self.lsp_state.nextDiagnosticOffset(self.currentBufferConst(), self.cursor(), forward) orelse {
            self.setStatus("no diagnostics", .{});
            return false;
        };
        self.setCursor(destination);
        if (forward) self.setStatus("next diagnostic", .{}) else self.setStatus("previous diagnostic", .{});
        return true;
    }

    pub fn lspJumpToFirstLocation(self: *Editor) !bool {
        const locations = self.lsp_state.last_locations orelse return false;
        if (locations.items.len == 0) return false;
        const target = locations.items[0];
        const path = try lsp_bridge.filePathAlloc(self.allocator, target.uri);
        defer self.allocator.free(path);
        const origin = self.currentLocation();
        if (!(try self.editPath(path))) return false;
        self.setCursor(lsp_bridge.byteOffsetFromProtocolPosition(self.text(), target.range.start));
        self.recordJump(origin, self.currentLocation()) catch {};
        try self.syncCurrentLanguage(false);
        try self.syncCurrentLsp(false);
        return true;
    }

    pub fn lspApplyPendingWorkspaceEdit(self: *Editor) !usize {
        const changed = try self.lsp_state.applyPendingWorkspaceEdit(self.buffers.items);
        if (changed > 0) {
            try self.syncCurrentLanguage(false);
            try self.syncCurrentLsp(false);
        }
        self.setStatus("applied {d} LSP file edits", .{changed});
        return changed;
    }

    pub fn lspHoverText(self: *const Editor) ?[]const u8 {
        return self.lsp_state.last_hover;
    }

    pub fn lspSignatureText(self: *const Editor) ?[]const u8 {
        return self.lsp_state.last_signature;
    }

    pub fn lspLocationCount(self: *const Editor) usize {
        return if (self.lsp_state.last_locations) |locations| locations.items.len else 0;
    }

    pub fn lspSymbolCount(self: *const Editor) usize {
        return if (self.lsp_state.last_symbols) |symbols| symbols.items.len else 0;
    }

    fn ensureLspReady(self: *const Editor) !void {
        if (self.lsp_state.client.state != .ready) return error.LanguageServerNotReady;
    }

    pub fn map(self: *Editor, mode: Mode, from: u21, to: u21) !void {
        for (self.keymaps.items) |*mapping| {
            if (mapping.mode == mode and mapping.from == from) {
                mapping.to = to;
                return;
            }
        }
        try self.keymaps.append(self.allocator, .{ .mode = mode, .from = from, .to = to });
    }

    pub fn modeName(self: *const Editor) []const u8 {
        return switch (self.mode) {
            .normal => "NORMAL",
            .insert => "INSERT",
            .visual => "VISUAL",
            .visual_line => "V-LINE",
            .visual_block => "V-BLOCK",
            .operator_pending => "OP-PENDING",
            .command_line => "COMMAND",
        };
    }

    pub fn status(self: *const Editor) []const u8 {
        return self.status_buffer[0..self.status_len];
    }

    pub fn commandOpen(self: *const Editor) bool {
        return self.mode == .command_line;
    }

    pub fn commandDisplay(self: *const Editor, output: []u8) []const u8 {
        if (output.len == 0) return "";
        const prefix: u8 = switch (self.command_prompt) {
            .ex => ':',
            .search_forward => '/',
            .search_backward => '?',
        };
        output[0] = prefix;
        const len = @min(self.command_line.items.len, output.len - 1);
        @memcpy(output[1 .. 1 + len], self.command_line.items[0..len]);
        return output[0 .. 1 + len];
    }

    pub fn handleKey(self: *Editor, incoming: Key) anyerror!HandleResult {
        const before_window_id = self.currentWindowConst().id;
        const before_buffer_id = self.currentBufferConst().id;
        const before_revision = self.currentBufferConst().revision;
        const key = self.resolveKey(incoming);
        if (self.popup.open and self.popup.kind == .hover and key != .escape) self.popupClose();
        if (self.popup.open) {
            const handled = try self.handlePopup(key);
            if (handled) {
                const after_window = self.currentWindowConst();
                const after_buffer = self.currentBufferConst();
                if (after_window.id != before_window_id or after_buffer.id != before_buffer_id or after_buffer.revision != before_revision) {
                    try self.syncCurrentLanguage(false);
                    try self.syncCurrentLsp(false);
                }
            }
            return .{ .handled = handled, .command_open = self.commandOpen(), .quit_requested = self.quit_requested };
        }
        if (self.recording_macro) |macro_index| {
            const stop_key = self.mode == .normal and switch (key) {
                .codepoint => |cp| cp == 'q',
                else => false,
            };
            if (!self.replaying_macro and !stop_key) {
                try self.macro_registers[macro_index].append(self.allocator, key);
            }
        }
        if (self.recording_change and !self.replaying_change) {
            try self.current_change.append(self.allocator, key);
        }

        const handled = if (self.pin_switcher_open) try self.handlePinSwitcher(key) else switch (self.mode) {
            .insert => try self.handleInsert(key),
            .operator_pending => try self.handleOperatorPending(key),
            .visual, .visual_line, .visual_block => try self.handleVisual(key),
            .command_line => try self.handleCommandLine(key),
            .normal => try self.handleNormal(key),
        };
        if (handled) {
            const after_window = self.currentWindowConst();
            const after_buffer = self.currentBufferConst();
            if (after_window.id != before_window_id or after_buffer.id != before_buffer_id or after_buffer.revision != before_revision) {
                try self.syncCurrentLanguage(false);
                try self.syncCurrentLsp(false);
            }
        }
        return .{
            .handled = handled,
            .command_open = self.commandOpen(),
            .quit_requested = self.quit_requested,
        };
    }

    pub fn undo(self: *Editor) !bool {
        self.finishUndoGroup();
        const window = self.currentWindow();
        if (try self.currentBuffer().undoOne(self.allocator, window.cursor)) |restored_cursor| {
            window.cursor = restored_cursor;
            self.setStatus("undo", .{});
            return true;
        }
        self.setStatus("already at oldest change", .{});
        return false;
    }

    pub fn redo(self: *Editor) !bool {
        self.finishUndoGroup();
        const window = self.currentWindow();
        if (try self.currentBuffer().redoOne(self.allocator, window.cursor)) |restored_cursor| {
            window.cursor = restored_cursor;
            self.setStatus("redo", .{});
            return true;
        }
        self.setStatus("already at newest change", .{});
        return false;
    }

    pub fn splitActive(self: *Editor, axis: SplitAxis) !WindowId {
        const current = self.currentWindow().*;
        const id = self.allocateWindowId();
        try self.windows.append(self.allocator, .{
            .id = id,
            .buffer_id = current.buffer_id,
            .cursor = current.cursor,
            .preferred_column = current.preferred_column,
            .scroll_line = current.scroll_line,
        });
        try self.activeTab().splitActive(self.allocator, axis, id);
        if (axis == .vertical) self.setStatus("vertical split", .{}) else self.setStatus("horizontal split", .{});
        return id;
    }

    pub fn newTab(self: *Editor) !TabId {
        const buffer_id = self.allocateBufferId();
        try self.buffers.append(self.allocator, try Buffer.init(self.allocator, buffer_id, null));
        const window_id = self.allocateWindowId();
        try self.windows.append(self.allocator, .{ .id = window_id, .buffer_id = buffer_id });
        const tab_id = self.allocateTabId();
        try self.tabs.append(self.allocator, try TabPage.init(self.allocator, tab_id, window_id));
        self.active_tab_index = self.tabs.items.len - 1;
        self.setStatus("new tab", .{});
        return tab_id;
    }

    pub fn nextWindow(self: *Editor) void {
        self.activeTab().cycleWindow(1);
    }

    pub fn previousWindow(self: *Editor) void {
        self.activeTab().cycleWindow(-1);
    }

    pub fn nextTab(self: *Editor) void {
        if (self.tabs.items.len > 1) self.active_tab_index = (self.active_tab_index + 1) % self.tabs.items.len;
    }

    pub fn previousTab(self: *Editor) void {
        if (self.tabs.items.len <= 1) return;
        self.active_tab_index = if (self.active_tab_index == 0) self.tabs.items.len - 1 else self.active_tab_index - 1;
    }

    pub fn nextBuffer(self: *Editor) void {
        if (self.buffers.items.len <= 1) return;
        const current_id = self.currentWindow().buffer_id;
        const index = self.bufferIndexById(current_id).?;
        const next = (index + 1) % self.buffers.items.len;
        self.switchBuffer(self.buffers.items[next].id);
    }

    pub fn previousBuffer(self: *Editor) void {
        if (self.buffers.items.len <= 1) return;
        const current_id = self.currentWindow().buffer_id;
        const index = self.bufferIndexById(current_id).?;
        const previous = if (index == 0) self.buffers.items.len - 1 else index - 1;
        self.switchBuffer(self.buffers.items[previous].id);
    }

    pub fn editPath(self: *Editor, path: []const u8) !bool {
        if (self.currentBuffer().modified) {
            self.setStatus("No write since last change", .{});
            return false;
        }
        return self.openBuffer(path);
    }

    fn switchBuffer(self: *Editor, id: BufferId) void {
        const window = self.currentWindow();
        if (window.buffer_id == id) return;
        const target = self.bufferById(id) orelse return;
        self.currentBuffer().last_cursor = window.cursor;
        self.alternate_buffer = window.buffer_id;
        window.buffer_id = id;
        window.cursor = @min(target.last_cursor, target.text.items.len);
        window.preferred_column = null;
        window.scroll_line = 0;
        window.scroll_wrap = 0;
        self.finishUndoGroup();
    }

    fn switchAlternate(self: *Editor) bool {
        const id = self.alternate_buffer orelse {
            self.setStatus("No alternate buffer", .{});
            return false;
        };
        self.switchBuffer(id);
        self.setStatus("buffer {s}", .{self.currentPath() orelse "[No Name]"});
        return true;
    }

    pub fn withoutDot(path: []const u8) []const u8 {
        return if (path.len >= 2 and path[0] == '.' and std.fs.path.isSep(path[1])) path[2..] else path;
    }

    /// The tree switches buffers without discarding the old buffer or its edits.
    /// Pin the root before opening a nested file from the dashboard.
    pub fn openTreePath(self: *Editor, path: []const u8) !bool {
        if (self.project_root == null) self.project_root = try self.allocator.dupe(u8, self.pinProjectRoot());
        if (!try self.openBuffer(withoutDot(path))) return false;
        try self.syncCurrentLanguage(false);
        try self.syncCurrentLsp(false);
        return true;
    }

    fn openBuffer(self: *Editor, path: []const u8) !bool {
        for (self.buffers.items) |*buffer| {
            const existing = buffer.path orelse continue;
            if (std.mem.eql(u8, withoutDot(existing), withoutDot(path))) {
                self.switchBuffer(buffer.id);
                self.setStatus("buffer {s}", .{path});
                return true;
            }
        }
        const id = self.allocateBufferId();
        var buffer = try Buffer.init(self.allocator, id, path);
        errdefer buffer.deinit(self.allocator);
        const load_result = try buffer.loadFromDisk(self.io, self.allocator);
        if (load_result == .directory) {
            buffer.deinit(self.allocator);
            self.setStatus("directory editing is not implemented yet", .{});
            return false;
        }
        try self.buffers.append(self.allocator, buffer);
        self.switchBuffer(id);
        if (load_result == .new_file) self.setStatus("new file {s}", .{path}) else self.setStatus("opened {s}", .{path});
        return true;
    }

    pub fn requestQuit(self: *Editor) void {
        for (self.buffers.items) |buffer| {
            if (buffer.modified) {
                self.setStatus("No write since last change in {s} (use :q! to discard)", .{buffer.path orelse "[No Name]"});
                return;
            }
        }
        self.quit_requested = true;
    }

    pub fn writeCurrent(self: *Editor) !bool {
        self.currentBuffer().writeToDisk(self.io, self.allocator) catch |err| switch (err) {
            error.NoFileName => {
                self.setStatus("No file name", .{});
                return false;
            },
            else => return err,
        };
        try self.lsp_state.didSave(self.currentBufferConst());
        const path = self.currentBuffer().path.?;
        self.setStatus("wrote {s}", .{path});
        return true;
    }

    fn handlePopup(self: *Editor, key: Key) !bool {
        switch (key) {
            .escape => self.popup.close(),
            .up => self.popup.move(-1),
            .down => self.popup.move(1),
            .enter => {
                if (self.popup.kind == .completion) {
                    if (self.lsp_state.last_completions) |completions| {
                        if (self.popup.selected < completions.items.len) {
                            const insert_text = completions.items[self.popup.selected].insert_text;
                            const buffer = self.currentBuffer();
                            const cursor_offset = self.cursor();
                            try buffer.recordUndo(self.allocator, cursor_offset);
                            try buffer.insertBytesAt(self.allocator, cursor_offset, insert_text);
                            buffer.markChanged();
                            self.currentWindow().cursor = cursor_offset + insert_text.len;
                            self.setStatus("completion: {s}", .{completions.items[self.popup.selected].label});
                        }
                    }
                } else if (self.popup.selectedLabel()) |label| {
                    self.setStatus("popup: {s}", .{label});
                }
                self.popup.close();
            },
            .codepoint => |cp| switch (cp) {
                'j' => self.popup.move(1),
                'k' => self.popup.move(-1),
                'q' => self.popup.close(),
                else => {},
            },
            else => {},
        }
        return true;
    }

    fn handlePinSwitcher(self: *Editor, key: Key) !bool {
        if (self.pins.count() == 0) {
            self.pin_switcher_open = false;
            return true;
        }
        return switch (key) {
            .escape => blk: {
                self.closePinSwitcher();
                break :blk true;
            },
            .enter => blk: {
                const slot = self.pin_switcher_index + 1;
                const jumped = try self.pinJumpSlot(slot, true);
                if (jumped) self.closePinSwitcher();
                break :blk true;
            },
            .up => blk: {
                self.pin_switcher_index = if (self.pin_switcher_index == 0) self.pins.count() - 1 else self.pin_switcher_index - 1;
                break :blk true;
            },
            .down => blk: {
                self.pin_switcher_index = (self.pin_switcher_index + 1) % self.pins.count();
                break :blk true;
            },
            .codepoint => |cp| blk: {
                if (cp >= '1' and cp <= '9') {
                    const slot: usize = @intCast(cp - '0');
                    if (slot <= self.pins.count() and try self.pinJumpSlot(slot, true)) self.closePinSwitcher();
                    break :blk true;
                }
                if (cp == 'j') self.pin_switcher_index = (self.pin_switcher_index + 1) % self.pins.count() else if (cp == 'k') self.pin_switcher_index = if (self.pin_switcher_index == 0) self.pins.count() - 1 else self.pin_switcher_index - 1 else if (cp == 'q') self.closePinSwitcher();
                break :blk true;
            },
            else => true,
        };
    }

    fn handleNormal(self: *Editor, key: Key) !bool {
        if (self.pending_find) |pending| {
            self.pending_find = null;
            return switch (key) {
                .codepoint => |cp| self.finishFind(pending, cp),
                .escape => true,
                else => false,
            };
        }

        return switch (key) {
            .escape => blk: {
                self.resetPending();
                break :blk true;
            },
            .enter => blk: {
                self.moveRelativeFirstNonBlank(1, self.takeCount());
                break :blk true;
            },
            .backspace => self.repeatMotion(.left, self.takeCount()),
            .tab => blk: {
                _ = self.jumpListMove(1);
                break :blk true;
            },
            .left => self.repeatMotion(.left, self.takeCount()),
            .right => self.repeatMotion(.right, self.takeCount()),
            .up => self.repeatMotion(.up, self.takeCount()),
            .down => self.repeatMotion(.down, self.takeCount()),
            .ctrl_r => try self.redo(),
            .ctrl_o => blk: {
                _ = self.jumpListMove(-1);
                break :blk true;
            },
            .ctrl_i => blk: {
                _ = self.jumpListMove(1);
                break :blk true;
            },
            .ctrl_v => blk: {
                self.enterVisual(.visual_block);
                break :blk true;
            },
            .ctrl_u => blk: {
                self.pageMove(-1, false, self.takeCount());
                break :blk true;
            },
            .ctrl_d => blk: {
                self.pageMove(1, false, self.takeCount());
                break :blk true;
            },
            .ctrl_b => blk: {
                self.pageMove(-1, true, self.takeCount());
                break :blk true;
            },
            .ctrl_f => blk: {
                self.pageMove(1, true, self.takeCount());
                break :blk true;
            },
            .ctrl_e => blk: {
                self.scrollViewport(1, self.takeCount());
                break :blk true;
            },
            .ctrl_y => blk: {
                self.scrollViewport(-1, self.takeCount());
                break :blk true;
            },
            .ctrl_h => blk: {
                self.previousWindow();
                break :blk true;
            },
            .ctrl_l => blk: {
                self.nextWindow();
                break :blk true;
            },
            .codepoint => |cp| try self.handleNormalCodepoint(cp, key),
            else => false,
        };
    }

    fn navigateSource(self: *Editor, hover: bool) !bool {
        const origin = self.currentLocation();
        if (try @import("js_navigation.zig").navigate(self, hover)) {
            if (!hover) try self.recordJump(origin, self.currentLocation());
        } else if (self.lsp_state.client.state == .ready) {
            if (hover) {
                _ = self.lspRequestHover() catch |err| self.setStatus("hover unavailable: {s}", .{@errorName(err)});
            } else {
                _ = self.lspRequestDefinition() catch |err| self.setStatus("definition unavailable: {s}", .{@errorName(err)});
            }
        } else {
            self.setStatus("No {s} found", .{if (hover) "signature" else "definition"});
        }
        return true;
    }

    fn handleNormalCodepoint(self: *Editor, cp: u21, key: Key) !bool {
        if (self.pending_register_select) {
            self.pending_register_select = false;
            if (isRegisterName(cp)) {
                self.selected_register = @intCast(cp);
                return true;
            }
            return false;
        }
        if (self.pending_macro_record) {
            self.pending_macro_record = false;
            const index = letterIndex(cp) orelse return false;
            self.macro_registers[index].items.len = 0;
            self.recording_macro = index;
            self.last_macro = index;
            self.setStatus("recording @{c}", .{@as(u8, @intCast('a' + index))});
            return true;
        }
        if (self.pending_macro_play) {
            self.pending_macro_play = false;
            if (cp == '@') {
                if (self.last_macro) |index| try self.playMacro(index, self.takeCount());
                return true;
            }
            const index = letterIndex(cp) orelse return false;
            self.last_macro = index;
            try self.playMacro(index, self.takeCount());
            return true;
        }
        if (self.pending_mark_set) {
            self.pending_mark_set = false;
            const index = letterIndex(cp) orelse return false;
            self.marks[index] = self.currentLocation();
            return true;
        }
        if (self.pending_mark_line or self.pending_mark_exact) {
            const linewise = self.pending_mark_line;
            self.pending_mark_line = false;
            self.pending_mark_exact = false;
            if (cp >= '1' and cp <= '9') return self.pinJumpSlot(@intCast(cp - '0'), !linewise);
            const index = letterIndex(cp) orelse return false;
            return self.jumpToMark(index, linewise);
        }
        if (self.pending_z) {
            self.pending_z = false;
            return self.handleFoldCommand(cp);
        }
        if (self.pending_structural_motion) |pending| {
            self.pending_structural_motion = null;
            const kind: language_bridge.StructuralKind = switch (cp) {
                'f' => .function,
                'c' => .class,
                else => return false,
            };
            const origin = self.currentLocation();
            if (try self.language_state.structuralMotion(self.currentBufferConst().id, kind, pending.direction, self.cursor(), pending.count)) |destination| {
                self.setCursor(destination);
                self.recordJump(origin, self.currentLocation()) catch {};
            }
            return true;
        }
        if (self.recording_macro != null and cp == 'q') {
            self.recording_macro = null;
            self.setStatus("recording stopped", .{});
            return true;
        }

        if (cp >= '1' and cp <= '9') {
            self.count_prefix = self.count_prefix * 10 + @as(usize, @intCast(cp - '0'));
            return true;
        }
        if (cp == '0' and self.count_prefix != 0) {
            self.count_prefix *= 10;
            return true;
        }

        if (self.pending_g) {
            self.pending_g = false;
            if (cp == 'g') {
                const destination = if (self.count_prefix == 0) 0 else self.takeCount() - 1;
                const from = self.currentLocation();
                self.moveToLine(destination);
                self.recordJump(from, self.currentLocation()) catch {};
                self.count_prefix = 0;
                return true;
            }
            if (cp == 'e' or cp == 'E') {
                const ge_count = self.takeCount();
                for (0..ge_count) |_| {
                    self.currentWindow().cursor = if (cp == 'E')
                        previousWORDend(self.text(), self.cursor())
                    else
                        previousWordEnd(self.text(), self.cursor());
                }
                return true;
            }
            if (cp == 'J') return self.joinLines(self.takeCount(), false);
            if (cp == 'd') return self.navigateSource(false);
            if (cp == 'p') return self.openPinSwitcher();
            if (cp == ';') return self.changeListMove(-1);
            if (cp == ',') return self.changeListMove(1);
        }

        const had_count = self.count_prefix != 0;
        const count = self.takeCount();
        return switch (cp) {
            'h' => self.repeatMotion(.left, count),
            'j' => self.repeatMotion(.down, count),
            'k' => self.repeatMotion(.up, count),
            'l' => self.repeatMotion(.right, count),
            'w' => blk: {
                for (0..count) |_| self.moveWordForward();
                break :blk true;
            },
            'W' => blk: {
                for (0..count) |_| self.moveWORDForward();
                break :blk true;
            },
            'b' => blk: {
                for (0..count) |_| self.moveWordBackward();
                break :blk true;
            },
            'B' => blk: {
                for (0..count) |_| self.moveWORDBackward();
                break :blk true;
            },
            'e' => blk: {
                for (0..count) |_| self.moveWordEnd();
                break :blk true;
            },
            'E' => blk: {
                for (0..count) |_| self.moveWORDEnd();
                break :blk true;
            },
            '0' => blk: {
                self.currentWindow().cursor = lineStartAt(self.text(), self.cursor());
                break :blk true;
            },
            '^' => blk: {
                self.currentWindow().cursor = firstNonBlank(self.text(), lineStartAt(self.text(), self.cursor()));
                break :blk true;
            },
            '$' => blk: {
                self.currentWindow().cursor = lineEnd(self.text(), self.cursor());
                break :blk true;
            },
            'g' => blk: {
                self.pending_g = true;
                self.count_prefix = if (count == 1) 0 else count;
                break :blk true;
            },
            'G' => blk: {
                if (had_count) self.moveToLine(count - 1) else self.moveToLastLine();
                break :blk true;
            },
            'H' => blk: {
                self.moveViewport(.top, count);
                break :blk true;
            },
            'M' => blk: {
                self.moveViewport(.middle, count);
                break :blk true;
            },
            'L' => blk: {
                self.moveViewport(.bottom, count);
                break :blk true;
            },
            '+' => blk: {
                self.moveRelativeFirstNonBlank(1, count);
                break :blk true;
            },
            '-' => blk: {
                self.moveRelativeFirstNonBlank(-1, count);
                break :blk true;
            },
            '_' => blk: {
                self.moveRelativeFirstNonBlank(1, count - 1);
                break :blk true;
            },
            '|' => blk: {
                self.moveToColumn(count - 1);
                break :blk true;
            },
            '*' => blk: {
                _ = try self.searchWordUnderCursor(true);
                break :blk true;
            },
            '#' => blk: {
                _ = try self.searchWordUnderCursor(false);
                break :blk true;
            },
            'i', 'I', 'A' => blk: {
                try self.beginChange(key);
                if (cp == 'I') self.currentWindow().cursor = firstNonBlank(self.text(), lineStartAt(self.text(), self.cursor()));
                if (cp == 'A') self.currentWindow().cursor = lineEnd(self.text(), self.cursor());
                self.mode = .insert;
                break :blk true;
            },
            'a' => blk: {
                try self.beginChange(key);
                _ = self.moveRight();
                self.mode = .insert;
                break :blk true;
            },
            'o' => blk: {
                try self.beginChange(key);
                try self.openLineBelow();
                self.mode = .insert;
                break :blk true;
            },
            'O' => blk: {
                try self.beginChange(key);
                try self.openLineAbove();
                self.mode = .insert;
                break :blk true;
            },
            'K' => try self.navigateSource(true),
            'J' => try self.joinLines(count, true),
            'x' => blk: {
                try self.beginChange(key);
                for (0..count) |_| if (!(try self.deleteCharacter())) break;
                self.finishUndoGroup();
                try self.finishChange();
                break :blk true;
            },
            'X' => blk: {
                try self.beginChange(key);
                for (0..count) |_| if (!(try self.deleteCharacterBackward())) break;
                self.finishUndoGroup();
                try self.finishChange();
                break :blk true;
            },
            's' => blk: {
                try self.beginChange(key);
                for (0..count) |_| if (!(try self.deleteCharacter())) break;
                self.mode = .insert;
                break :blk true;
            },
            'S' => blk: {
                try self.beginChange(key);
                try self.applyOperator(.change, self.lineRange(self.cursor(), count));
                break :blk true;
            },
            'C' => blk: {
                try self.beginChange(key);
                const range = self.motionRange('$', 1) orelse self.lineRange(self.cursor(), 1);
                try self.applyOperator(.change, range);
                break :blk true;
            },
            'D' => blk: {
                try self.beginChange(key);
                const range = self.motionRange('$', 1) orelse self.lineRange(self.cursor(), 1);
                try self.applyOperator(.delete, range);
                break :blk true;
            },
            'Y' => blk: {
                try self.applyOperator(.yank, self.lineRange(self.cursor(), count));
                break :blk true;
            },
            'd', 'c', 'y' => blk: {
                const op: Operator = if (cp == 'd') .delete else if (cp == 'c') .change else .yank;
                if (op != .yank) try self.beginChange(key);
                self.pending_operator = op;
                self.operator_count = count;
                self.mode = .operator_pending;
                break :blk true;
            },
            'p', 'P' => blk: {
                try self.beginChange(key);
                try self.putRegister(cp == 'p', count);
                self.selected_register = null;
                self.finishUndoGroup();
                try self.finishChange();
                break :blk true;
            },
            'u' => try self.undo(),
            '.' => blk: {
                try self.repeatLastChange(count);
                break :blk true;
            },
            'v' => blk: {
                self.enterVisual(.visual);
                break :blk true;
            },
            'V' => blk: {
                self.enterVisual(.visual_line);
                break :blk true;
            },
            ':' => blk: {
                self.enterCommand(.ex);
                break :blk true;
            },
            '/' => blk: {
                self.enterCommand(.search_forward);
                break :blk true;
            },
            '?' => blk: {
                self.enterCommand(.search_backward);
                break :blk true;
            },
            'n' => blk: {
                _ = self.search(self.search_forward);
                break :blk true;
            },
            'N' => blk: {
                _ = self.search(!self.search_forward);
                break :blk true;
            },
            'f' => blk: {
                self.pending_find = .{ .till = false, .backwards = false, .count = count };
                break :blk true;
            },
            'F' => blk: {
                self.pending_find = .{ .till = false, .backwards = true, .count = count };
                break :blk true;
            },
            't' => blk: {
                self.pending_find = .{ .till = true, .backwards = false, .count = count };
                break :blk true;
            },
            'T' => blk: {
                self.pending_find = .{ .till = true, .backwards = true, .count = count };
                break :blk true;
            },
            ';' => blk: {
                _ = self.repeatFind(false, count);
                break :blk true;
            },
            ',' => blk: {
                _ = self.repeatFind(true, count);
                break :blk true;
            },
            '%' => blk: {
                _ = self.matchDelimiter();
                break :blk true;
            },
            '(' => blk: {
                for (0..count) |_| self.moveSentence(false);
                break :blk true;
            },
            ')' => blk: {
                for (0..count) |_| self.moveSentence(true);
                break :blk true;
            },
            '{' => blk: {
                for (0..count) |_| self.moveParagraph(false);
                break :blk true;
            },
            '}' => blk: {
                for (0..count) |_| self.moveParagraph(true);
                break :blk true;
            },
            '"' => blk: {
                self.pending_register_select = true;
                break :blk true;
            },
            'q' => blk: {
                self.pending_macro_record = true;
                break :blk true;
            },
            '@' => blk: {
                self.pending_macro_play = true;
                break :blk true;
            },
            'm' => blk: {
                self.pending_mark_set = true;
                break :blk true;
            },
            '\'' => blk: {
                self.pending_mark_line = true;
                break :blk true;
            },
            '`' => blk: {
                self.pending_mark_exact = true;
                break :blk true;
            },
            '[', ']' => blk: {
                self.pending_structural_motion = .{
                    .direction = if (cp == ']') .next else .previous,
                    .count = count,
                };
                break :blk true;
            },
            'z' => blk: {
                self.pending_z = true;
                break :blk true;
            },
            else => false,
        };
    }

    fn handleInsert(self: *Editor, key: Key) !bool {
        return switch (key) {
            .escape => blk: {
                if (self.block_insert != null) try self.finishBlockInsert();
                self.mode = .normal;
                self.finishUndoGroup();
                if (self.recording_change) try self.finishChange();
                break :blk true;
            },
            .backspace => try self.backspace(),
            .enter => blk: {
                try self.insertLineBreak(.split);
                break :blk true;
            },
            .tab => blk: {
                if (self.block_insert != null) try self.insertBlockBytes("  ") else try self.insertBytes("  ");
                break :blk true;
            },
            .left => self.moveLeft(),
            .right => self.moveRight(),
            .up => self.moveUp(),
            .down => self.moveDown(),
            .codepoint => |cp| blk: {
                if (cp < 0x20) break :blk false;
                if (self.block_insert != null) {
                    var encoded: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(cp, &encoded) catch 0;
                    if (len == 0) break :blk false;
                    try self.insertBlockBytes(encoded[0..len]);
                } else {
                    try self.insertCodepoint(cp);
                }
                break :blk true;
            },
            else => false,
        };
    }

    fn handleOperatorPending(self: *Editor, key: Key) !bool {
        switch (key) {
            .escape => {
                self.resetPending();
                self.mode = .normal;
                if (self.recording_change) self.cancelChange();
                return true;
            },
            else => {},
        }
        const op = self.pending_operator orelse {
            self.mode = .normal;
            return false;
        };

        if (self.pending_text_object) |scope| {
            return switch (key) {
                .codepoint => |cp| blk: {
                    self.pending_text_object = null;
                    const object_count = self.operator_count * self.takeCount();
                    const range = self.textObjectRange(scope, cp, object_count) orelse {
                        self.resetOperator();
                        break :blk true;
                    };
                    try self.applyOperator(op, range);
                    break :blk true;
                },
                else => false,
            };
        }

        return switch (key) {
            .codepoint => |cp| blk: {
                if (self.pending_g) {
                    self.pending_g = false;
                    if (cp == 'g') {
                        const had_motion_count = self.count_prefix != 0 or self.operator_count != 1;
                        const target_count = self.operator_count * self.takeCount();
                        const target_line = if (had_motion_count) target_count - 1 else 0;
                        try self.applyOperator(op, self.linewiseRangeToLine(target_line));
                        break :blk true;
                    }
                    if (cp == 'e' or cp == 'E') {
                        const motion_count = self.operator_count * self.takeCount();
                        const range = self.previousEndMotionRange(cp == 'E', motion_count);
                        try self.applyOperator(op, range);
                        break :blk true;
                    }
                    self.resetOperator();
                    break :blk false;
                }
                if (cp >= '1' and cp <= '9') {
                    self.count_prefix = self.count_prefix * 10 + @as(usize, @intCast(cp - '0'));
                    break :blk true;
                }
                if (cp == '0' and self.count_prefix != 0) {
                    self.count_prefix *= 10;
                    break :blk true;
                }
                if (cp == 'i' or cp == 'a') {
                    self.pending_text_object = if (cp == 'i') .inner else .around;
                    break :blk true;
                }
                if (cp == 'g') {
                    self.pending_g = true;
                    break :blk true;
                }
                if (cp == 'G') {
                    const had_motion_count = self.count_prefix != 0 or self.operator_count != 1;
                    const target_count = self.operator_count * self.takeCount();
                    const target_line = if (had_motion_count) target_count - 1 else self.lastLineIndex();
                    try self.applyOperator(op, self.linewiseRangeToLine(target_line));
                    break :blk true;
                }
                const op_char: u21 = switch (op) {
                    .delete => 'd',
                    .change => 'c',
                    .yank => 'y',
                };
                if (cp == op_char) {
                    const line_count = self.operator_count * self.takeCount();
                    const range = self.lineRange(self.cursor(), line_count);
                    try self.applyOperator(op, range);
                    break :blk true;
                }
                const motion_count = self.operator_count * self.takeCount();
                const range = self.motionRange(cp, motion_count) orelse {
                    self.resetOperator();
                    break :blk false;
                };
                try self.applyOperator(op, range);
                break :blk true;
            },
            else => false,
        };
    }

    fn handleVisual(self: *Editor, key: Key) !bool {
        if (self.pending_g) {
            self.pending_g = false;
            switch (key) {
                .codepoint => |cp| if (cp == 'g') {
                    self.moveToLine(self.takeCount() - 1);
                    return true;
                },
                else => {},
            }
        }
        return switch (key) {
            .escape, .ctrl_c => blk: {
                self.resetPending();
                self.mode = .normal;
                self.visual_anchor = null;
                break :blk true;
            },
            .left, .right, .up, .down, .ctrl_u, .ctrl_d, .ctrl_f, .ctrl_b => self.handleNormal(key),
            .codepoint => |cp| blk: {
                switch (cp) {
                    // Share normal motion counts without dispatching normal edits.
                    '0'...'9', 'h', 'j', 'k', 'l', 'w', 'W', 'b', 'B', 'e', 'E', '^', '$', 'G', '%', '{', '}' => return self.handleNormalCodepoint(cp, key),
                    'g' => self.pending_g = true,
                    'v', 'V' => {
                        const target: Mode = if (cp == 'v') .visual else .visual_line;
                        self.resetPending();
                        if (self.mode == target) {
                            self.mode = .normal;
                            self.visual_anchor = null;
                        } else {
                            self.mode = target;
                        }
                    },
                    'y', 'd', 'c' => {
                        const op: Operator = if (cp == 'y') .yank else if (cp == 'd') .delete else .change;
                        if (op != .yank) try self.beginChange(key);
                        if (self.mode == .visual_block) {
                            try self.applyVisualBlockOperator(op);
                        } else {
                            const range = self.visualRange();
                            try self.applyOperator(op, range);
                        }
                    },
                    'I', 'A' => {
                        if (self.mode != .visual_block) break :blk false;
                        try self.beginChange(key);
                        try self.beginBlockInsert(cp == 'A');
                    },
                    else => break :blk false,
                }
                break :blk true;
            },
            else => false,
        };
    }

    fn handleCommandLine(self: *Editor, key: Key) !bool {
        return switch (key) {
            .escape => blk: {
                if (self.command_prompt != .ex) {
                    self.setCursor(self.search_origin);
                    self.status_len = 0;
                }
                self.command_line.items.len = 0;
                self.mode = .normal;
                break :blk true;
            },
            .backspace => blk: {
                if (self.command_line.items.len > 0) {
                    const previous = previousCodepointStart(self.command_line.items, self.command_line.items.len);
                    self.command_line.items.len = previous;
                    self.previewSearch();
                }
                break :blk true;
            },
            .enter => blk: {
                try self.submitCommandLine();
                break :blk true;
            },
            .codepoint => |cp| blk: {
                if (cp < 0x20) break :blk false;
                var encoded: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(cp, &encoded) catch 0;
                if (len == 0) break :blk false;
                try self.command_line.appendSlice(self.allocator, encoded[0..len]);
                self.previewSearch();
                break :blk true;
            },
            else => false,
        };
    }

    fn submitCommandLine(self: *Editor) !void {
        const command = self.command_line.items;
        switch (self.command_prompt) {
            .ex => try self.executeEx(command),
            .search_forward, .search_backward => {
                self.setCursor(self.search_origin);
                if (command.len != 0) {
                    try self.search_pattern.ensureTotalCapacity(self.allocator, command.len);
                    self.search_pattern.clearRetainingCapacity();
                    self.search_pattern.appendSliceAssumeCapacity(command);
                }
                self.search_forward = self.command_prompt == .search_forward;
                _ = self.search(self.search_forward);
            },
        }
        self.command_line.items.len = 0;
        if (!self.quit_requested) self.mode = .normal;
    }

    fn executeEx(self: *Editor, raw: []const u8) !void {
        const command = std.mem.trim(u8, raw, " \t\r\n");
        if (command.len == 0) return;
        const split_index = std.mem.indexOfScalar(u8, command, ' ');
        const name = if (split_index) |index| command[0..index] else command;
        const args = if (split_index) |index| std.mem.trim(u8, command[index + 1 ..], " \t") else "";

        if (std.mem.eql(u8, name, "w") or std.mem.eql(u8, name, "write")) {
            _ = try self.writeCurrent();
        } else if (std.mem.eql(u8, name, "q") or std.mem.eql(u8, name, "quit")) {
            self.requestQuit();
        } else if (std.mem.eql(u8, name, "q!")) {
            self.quit_requested = true;
        } else if (std.mem.eql(u8, name, "wq") or std.mem.eql(u8, name, "x")) {
            if ((std.mem.eql(u8, name, "x") and !self.currentBuffer().modified) or try self.writeCurrent()) self.requestQuit();
        } else if (std.mem.eql(u8, name, "e") or std.mem.eql(u8, name, "edit")) {
            if (args.len == 0) {
                self.setStatus("edit requires a path", .{});
            } else if (std.mem.eql(u8, args, "#")) {
                _ = self.switchAlternate();
            } else {
                _ = try self.editPath(args);
            }
        } else if (std.mem.eql(u8, name, "b#") or (std.mem.eql(u8, name, "b") and std.mem.eql(u8, args, "#"))) {
            _ = self.switchAlternate();
        } else if (std.mem.eql(u8, name, "noh") or std.mem.eql(u8, name, "nohlsearch")) {
            self.highlight_search = false;
            self.status_len = 0;
        } else if (std.mem.eql(u8, name, "bn") or std.mem.eql(u8, name, "bnext")) {
            self.nextBuffer();
        } else if (std.mem.eql(u8, name, "bp") or std.mem.eql(u8, name, "bprev")) {
            self.previousBuffer();
        } else if (std.mem.eql(u8, name, "buffer") or std.mem.eql(u8, name, "b")) {
            if (args.len == 0) {
                self.setStatus("buffer requires a number", .{});
            } else if (std.fmt.parseInt(usize, args, 10)) |number| {
                if (number == 0 or number > self.buffers.items.len) {
                    self.setStatus("buffer {d} does not exist", .{number});
                } else {
                    self.switchBuffer(self.buffers.items[number - 1].id);
                }
            } else |_| {
                self.setStatus("invalid buffer number", .{});
            }
        } else if (std.mem.eql(u8, name, "split") or std.mem.eql(u8, name, "sp")) {
            _ = try self.splitActive(.horizontal);
            if (args.len != 0) _ = try self.editPath(args);
        } else if (std.mem.eql(u8, name, "vsplit") or std.mem.eql(u8, name, "vs")) {
            _ = try self.splitActive(.vertical);
            if (args.len != 0) _ = try self.editPath(args);
        } else if (std.mem.eql(u8, name, "tabnew")) {
            _ = try self.newTab();
            if (args.len != 0) _ = try self.editPath(args);
        } else if (std.mem.eql(u8, name, "tabnext") or std.mem.eql(u8, name, "tabn")) {
            self.nextTab();
        } else if (std.mem.eql(u8, name, "tabprevious") or std.mem.eql(u8, name, "tabp")) {
            self.previousTab();
        } else if (std.mem.eql(u8, name, "PinAdd") or std.mem.eql(u8, name, "pinadd")) {
            _ = try self.pinAddCurrent(if (args.len == 0) null else args);
        } else if (std.mem.eql(u8, name, "PinRemove") or std.mem.eql(u8, name, "pinremove")) {
            const slot = std.fmt.parseInt(usize, args, 10) catch {
                self.setStatus("usage: :PinRemove <slot>", .{});
                return;
            };
            _ = try self.pinRemoveSlot(slot);
        } else if (std.mem.eql(u8, name, "PinMove") or std.mem.eql(u8, name, "pinmove")) {
            var tokens = std.mem.tokenizeAny(u8, args, " \t");
            const from_text = tokens.next() orelse {
                self.setStatus("usage: :PinMove <from> <to>", .{});
                return;
            };
            const to_text = tokens.next() orelse {
                self.setStatus("usage: :PinMove <from> <to>", .{});
                return;
            };
            if (tokens.next() != null) {
                self.setStatus("usage: :PinMove <from> <to>", .{});
                return;
            }
            const from_slot = std.fmt.parseInt(usize, from_text, 10) catch {
                self.setStatus("invalid PinMove source", .{});
                return;
            };
            const to_slot = std.fmt.parseInt(usize, to_text, 10) catch {
                self.setStatus("invalid PinMove destination", .{});
                return;
            };
            _ = try self.pinMoveSlot(from_slot, to_slot);
        } else if (std.mem.eql(u8, name, "PinJump") or std.mem.eql(u8, name, "pinjump")) {
            const slot = std.fmt.parseInt(usize, args, 10) catch {
                self.setStatus("usage: :PinJump <slot>", .{});
                return;
            };
            _ = try self.pinJumpSlot(slot, true);
        } else if (std.mem.eql(u8, name, "PinList") or std.mem.eql(u8, name, "pins") or std.mem.eql(u8, name, "pinlist")) {
            if (args.len != 0) self.setStatus("usage: :PinList", .{}) else _ = self.openPinSwitcher();
        } else if (std.mem.eql(u8, name, "symbols")) {
            self.setStatus("{d} tree-sitter, {d} LSP symbols", .{ self.symbolsForBuffer(self.currentBufferConst().id).len, self.lspSymbolCount() });
        } else if (std.mem.eql(u8, name, "lspstart")) {
            self.lspStart() catch |err| self.setStatus("LSP start failed: {s}", .{@errorName(err)});
        } else if (std.mem.eql(u8, name, "lsppoll")) {
            _ = self.lspPollOnce() catch |err| {
                self.setStatus("LSP poll failed: {s}", .{@errorName(err)});
                return;
            };
        } else if (std.mem.eql(u8, name, "diagnosticnext")) {
            _ = try self.lspNextDiagnostic(true);
        } else if (std.mem.eql(u8, name, "diagnosticprev")) {
            _ = try self.lspNextDiagnostic(false);
        } else if (std.mem.eql(u8, name, "hover")) {
            _ = self.lspRequestHover() catch |err| self.setStatus("hover unavailable: {s}", .{@errorName(err)});
        } else if (std.mem.eql(u8, name, "signature")) {
            _ = self.lspRequestSignatureHelp() catch |err| self.setStatus("signature unavailable: {s}", .{@errorName(err)});
        } else if (std.mem.eql(u8, name, "definition")) {
            _ = self.lspRequestDefinition() catch |err| self.setStatus("definition unavailable: {s}", .{@errorName(err)});
        } else if (std.mem.eql(u8, name, "references")) {
            _ = self.lspRequestReferences() catch |err| self.setStatus("references unavailable: {s}", .{@errorName(err)});
        } else if (std.mem.eql(u8, name, "lspjump")) {
            _ = try self.lspJumpToFirstLocation();
        } else if (std.mem.eql(u8, name, "lspsymbols")) {
            if (args.len == 0) {
                _ = self.lspRequestDocumentSymbols() catch |err| self.setStatus("symbols unavailable: {s}", .{@errorName(err)});
            } else {
                _ = self.lspRequestWorkspaceSymbols(args) catch |err| self.setStatus("workspace symbols unavailable: {s}", .{@errorName(err)});
            }
        } else if (std.mem.eql(u8, name, "rename")) {
            if (args.len == 0) self.setStatus("rename requires a new name", .{}) else _ = self.lspRequestRename(args) catch |err| self.setStatus("rename unavailable: {s}", .{@errorName(err)});
        } else if (std.mem.eql(u8, name, "codeaction")) {
            _ = self.lspRequestCodeAction() catch |err| self.setStatus("code action unavailable: {s}", .{@errorName(err)});
        } else if (std.mem.eql(u8, name, "format")) {
            const ext = std.fs.path.extension(self.currentPath() orelse "");
            if (ext.len > 1 and @import("lsp/registry.zig").findByPath(self.currentPath().?) == null) {
                self.setStatus("No formatter available for {s}", .{ext[1..]});
            } else {
                _ = self.lspRequestFormatting() catch |err| self.setStatus("format unavailable: {s}", .{@errorName(err)});
            }
        } else if (std.mem.eql(u8, name, "complete")) {
            _ = self.lspRequestCompletion() catch |err| self.setStatus("completion unavailable: {s}", .{@errorName(err)});
        } else if (std.mem.eql(u8, name, "lspapply")) {
            _ = try self.lspApplyPendingWorkspaceEdit();
        } else if (std.mem.eql(u8, name, "wincmd")) {
            if (args.len == 0 or std.mem.eql(u8, args, "w")) self.nextWindow() else if (std.mem.eql(u8, args, "W")) self.previousWindow();
        } else {
            self.setStatus("Not an editor command: {s}", .{name});
        }
    }

    fn enterCommand(self: *Editor, prompt: CommandPrompt) void {
        self.command_line.items.len = 0;
        self.command_prompt = prompt;
        self.search_origin = self.cursor();
        self.mode = .command_line;
    }

    fn enterVisual(self: *Editor, mode: Mode) void {
        self.visual_anchor = self.cursor();
        self.mode = mode;
    }

    pub fn visualRange(self: *const Editor) Range {
        const anchor = self.visual_anchor orelse self.cursor();
        const current = self.cursor();
        if (self.mode == .visual_line) {
            const start = lineStartAt(self.text(), @min(anchor, current));
            const end_line = lineEnd(self.text(), @max(anchor, current));
            const end = if (end_line < self.text().len) end_line + 1 else end_line;
            return .{ .start = start, .end = end, .kind = .linewise };
        }
        const start = @min(anchor, current);
        const end = nextCodepointStart(self.text(), @max(anchor, current));
        return .{
            .start = start,
            .end = @max(end, start),
            .kind = if (self.mode == .visual_block) .blockwise else .characterwise,
        };
    }

    fn lineRange(self: *const Editor, at: usize, count: usize) Range {
        const bytes = self.text();
        const start = lineStartAt(bytes, at);
        var end = start;
        for (0..count) |_| {
            const line_end = lineEnd(bytes, end);
            end = if (line_end < bytes.len) line_end + 1 else line_end;
            if (end >= bytes.len) break;
        }
        return .{ .start = start, .end = end, .kind = .linewise };
    }

    fn lastLineIndex(self: *const Editor) usize {
        const bytes = self.text();
        if (bytes.len == 0) return 0;
        var probe = bytes.len;
        if (bytes[probe - 1] == '\n') probe -= 1;
        return positionForOffset(bytes, lineStartAt(bytes, probe)).line - 1;
    }

    fn linewiseRangeToLine(self: *const Editor, target_line: usize) Range {
        const bytes = self.text();
        const current_line = positionForOffset(bytes, self.cursor()).line - 1;
        const first_line = @min(current_line, target_line);
        const last_line = @max(current_line, target_line);
        const start = offsetForLineColumn(bytes, first_line, 0);
        const last_start = offsetForLineColumn(bytes, last_line, 0);
        const last_end = lineEnd(bytes, last_start);
        return .{
            .start = start,
            .end = if (last_end < bytes.len) last_end + 1 else last_end,
            .kind = .linewise,
        };
    }

    fn motionRange(self: *Editor, cp: u21, count: usize) ?Range {
        const start = self.cursor();
        var target = start;
        var inclusive = false;
        switch (cp) {
            'h' => {
                for (0..count) |_| target = previousCodepointStartSafe(self.text(), target);
            },
            'l' => {
                for (0..count) |_| target = nextCodepointStart(self.text(), target);
            },
            'w' => {
                for (0..count) |_| target = nextWordStart(self.text(), target);
            },
            'W' => {
                for (0..count) |_| target = nextWORDStart(self.text(), target);
            },
            'b' => {
                for (0..count) |_| target = previousWordStart(self.text(), target);
            },
            'B' => {
                for (0..count) |_| target = previousWORDStart(self.text(), target);
            },
            'e' => {
                for (0..count) |_| target = wordEndOffset(self.text(), target);
                inclusive = true;
            },
            'E' => {
                for (0..count) |_| target = WORDEndOffset(self.text(), target);
                inclusive = true;
            },
            '0' => target = lineStartAt(self.text(), start),
            '^' => target = firstNonBlank(self.text(), lineStartAt(self.text(), start)),
            '$' => {
                target = lineEnd(self.text(), start);
                inclusive = false;
            },
            '+', '-', '_' => {
                const current_line = self.cursorPosition().line - 1;
                const target_line = if (cp == '-')
                    current_line -| count
                else if (cp == '_')
                    current_line +| (count - 1)
                else
                    current_line +| count;
                const line_start = offsetForLineColumn(self.text(), target_line, 0);
                target = firstNonBlank(self.text(), line_start);
            },
            '|' => {
                target = offsetForLineCodepointColumn(self.text(), self.cursorPosition().line - 1, count - 1);
            },
            'H', 'M', 'L' => target = self.viewportTargetOffset(cp, count),
            '%' => target = matchingDelimiterOffset(self.text(), start) orelse return null,
            '(', ')' => {
                for (0..count) |_| target = sentenceBoundary(self.text(), target, cp == ')');
            },
            '{', '}' => {
                for (0..count) |_| target = paragraphBoundary(self.text(), target, cp == '}');
            },
            'j', 'k' => {
                const original = self.cursor();
                for (0..count) |_| {
                    if (cp == 'j') _ = self.moveDown() else _ = self.moveUp();
                }
                const destination = self.cursor();
                self.currentWindow().cursor = original;
                const first = @min(original, destination);
                const last = @max(original, destination);
                const line_start = lineStartAt(self.text(), first);
                const last_end = lineEnd(self.text(), last);
                return .{
                    .start = line_start,
                    .end = if (last_end < self.text().len) last_end + 1 else last_end,
                    .kind = .linewise,
                };
            },
            else => return null,
        }
        const a = @min(start, target);
        var b = @max(start, target);
        if (inclusive and b < self.text().len) b = nextCodepointStart(self.text(), b);
        if (a == b and cp == 'l') b = nextCodepointStart(self.text(), b);
        return .{ .start = a, .end = b };
    }

    fn textObjectRange(self: *const Editor, scope: TextObjectScope, cp: u21, count: usize) ?Range {
        const bytes = self.text();
        const at = self.cursor();
        if (cp == 'p') return paragraphTextObject(bytes, at, scope, count);
        if (cp == 's') return sentenceTextObject(bytes, at, scope, count);
        if (cp == 'w') {
            var start = at;
            if (start >= bytes.len and start > 0) start = previousCodepointStartSafe(bytes, start);
            while (start > 0 and isWordByte(bytes[previousCodepointStartSafe(bytes, start)])) {
                const previous = previousCodepointStartSafe(bytes, start);
                if (!isWordByte(bytes[previous])) break;
                start = previous;
            }
            var end = at;
            while (end < bytes.len and isWordByte(bytes[end])) end = nextCodepointStart(bytes, end);
            if (start == end) return null;
            if (scope == .around) {
                while (end < bytes.len and isSpaceByte(bytes[end])) end += 1;
                if (end == at) {
                    while (start > 0 and isSpaceByte(bytes[start - 1])) start -= 1;
                }
            }
            return .{ .start = start, .end = end };
        }

        const pair = delimiterPair(cp) orelse {
            const kind: language_bridge.StructuralKind = switch (cp) {
                'f' => .function,
                'c' => .class,
                'a' => .parameter,
                else => return null,
            };
            const structural_scope: language_bridge.ObjectScope = if (scope == .inner) .inner else .around;
            const structural = self.language_state.textObject(self.currentBufferConst().id, kind, structural_scope, at, count) catch return null;
            return if (structural) |value| .{ .start = value.start, .end = value.end } else null;
        };
        const line_start = lineStartAt(bytes, at);
        const line_end = lineEnd(bytes, at);
        var left: ?usize = null;
        var index = at;
        while (index > line_start) {
            index -= 1;
            if (bytes[index] == pair.open) {
                left = index;
                break;
            }
        }
        if (left == null and at < line_end and bytes[at] == pair.open) left = at;
        const start_delimiter = left orelse return null;
        var right = @max(at +| 1, start_delimiter + 1);
        while (right < line_end and bytes[right] != pair.close) : (right += 1) {}
        if (right >= line_end or bytes[right] != pair.close) return null;
        return if (scope == .inner)
            .{ .start = start_delimiter + 1, .end = right }
        else
            .{ .start = start_delimiter, .end = right + 1 };
    }

    fn applyOperator(self: *Editor, op: Operator, range: Range) !void {
        const line_count = if (range.kind == .linewise)
            registerLineCount(self.text()[range.start..range.end])
        else
            0;
        switch (op) {
            .yank => {
                try self.setRegister(range, .yank);
                self.selected_register = null;
                if (self.visual_anchor != null) self.setCursor(range.start);
                if (line_count > 1) self.setStatus("{d} lines yanked", .{line_count}) else self.setStatus("yanked", .{});
                self.mode = .normal;
                self.visual_anchor = null;
                self.resetOperator();
            },
            .delete => {
                try self.deleteRange(range);
                if (range.kind == .linewise and self.text().len > 0) {
                    const probe = @min(range.start, self.text().len - 1);
                    self.setCursor(firstNonBlank(self.text(), lineStartAt(self.text(), probe)));
                }
                if (line_count > 1) self.setStatus("{d} fewer lines", .{line_count});
                self.mode = .normal;
                self.visual_anchor = null;
                self.resetOperator();
                self.finishUndoGroup();
                if (self.recording_change) try self.finishChange();
            },
            .change => {
                try self.deleteRange(range);
                self.mode = .insert;
                self.visual_anchor = null;
                self.resetOperator();
            },
        }
    }

    fn deleteCharacter(self: *Editor) !bool {
        if (self.cursor() >= self.text().len) return false;
        const end = nextCodepointStart(self.text(), self.cursor());
        try self.deleteRange(.{ .start = self.cursor(), .end = end });
        return true;
    }

    fn deleteCharacterBackward(self: *Editor) !bool {
        const cursor_offset = self.cursor();
        if (cursor_offset == 0 or cursor_offset == lineStartAt(self.text(), cursor_offset)) return false;
        const start = previousCodepointStartSafe(self.text(), cursor_offset);
        try self.deleteRange(.{ .start = start, .end = cursor_offset });
        return true;
    }

    fn deleteRange(self: *Editor, range: Range) !void {
        const buffer = self.currentBuffer();
        const start = @min(range.start, buffer.text.items.len);
        const end = @min(@max(range.end, start), buffer.text.items.len);
        if (start == end) return;
        try self.setRegister(.{ .start = start, .end = end, .kind = range.kind }, .delete);
        self.selected_register = null;
        try self.ensureUndoSnapshot();
        buffer.deleteBytes(start, end);
        buffer.markChanged();
        self.currentWindow().cursor = @min(start, buffer.text.items.len);
    }

    fn setRegister(self: *Editor, range: Range, write: RegisterWrite) !void {
        const bytes = self.text();
        const start = @min(range.start, bytes.len);
        const end = @min(@max(range.end, start), bytes.len);
        try self.writeRegisterBytes(bytes[start..end], range.kind, write);
    }

    fn writeRegisterBytes(self: *Editor, bytes: []const u8, kind: RegisterKind, write: RegisterWrite) !void {
        if (self.selected_register == '_') return;

        if (self.selected_register) |name| {
            if (letterIndex(name)) |index| {
                if (name >= 'A' and name <= 'Z') {
                    try self.named_registers[index].bytes.appendSlice(self.allocator, bytes);
                    self.named_registers[index].kind = kind;
                } else {
                    try self.named_registers[index].set(self.allocator, bytes, kind);
                }
            }
        }

        try self.unnamed_register.set(self.allocator, bytes, kind);
        switch (write) {
            .yank => try self.numbered_registers[0].set(self.allocator, bytes, kind),
            .delete => {
                const large = kind == .linewise or std.mem.indexOfScalar(u8, bytes, '\n') != null;
                if (large) {
                    var index: usize = 9;
                    while (index > 1) : (index -= 1) {
                        try self.numbered_registers[index].set(
                            self.allocator,
                            self.numbered_registers[index - 1].bytes.items,
                            self.numbered_registers[index - 1].kind,
                        );
                    }
                    try self.numbered_registers[1].set(self.allocator, bytes, kind);
                } else {
                    try self.small_delete_register.set(self.allocator, bytes, kind);
                }
            },
        }
    }

    fn readRegister(self: *Editor) *Register {
        const selected = self.selected_register orelse return &self.unnamed_register;
        if (letterIndex(selected)) |index| return &self.named_registers[index];
        if (selected >= '0' and selected <= '9') return &self.numbered_registers[selected - '0'];
        if (selected == '-') return &self.small_delete_register;
        return &self.unnamed_register;
    }

    fn registerLineCount(bytes: []const u8) usize {
        return std.mem.countScalar(u8, bytes, '\n') + @as(usize, @intFromBool(bytes.len > 0 and bytes[bytes.len - 1] != '\n'));
    }

    fn putRegister(self: *Editor, after: bool, count: usize) !void {
        const register = self.readRegister();
        const payload = register.bytes.items;
        if (payload.len == 0) return;
        const buffer = self.currentBuffer();
        const bytes = self.text();
        const linewise = register.kind == .linewise;
        var insertion = self.cursor();
        var prefix_newline = false;
        if (linewise) {
            const end = lineEnd(bytes, insertion);
            prefix_newline = after and end == bytes.len;
            insertion = if (after) @min(end + 1, bytes.len) else lineStartAt(bytes, insertion);
        } else if (after and insertion < bytes.len and bytes[insertion] != '\n') {
            insertion = nextCodepointStart(bytes, insertion);
        }

        // The register may come from an unterminated final line. Separate
        // complete rows, preserving the destination's final newline state.
        const body = if (linewise and payload[payload.len - 1] == '\n') payload[0 .. payload.len - 1] else payload;
        const prefix: usize = @intFromBool(prefix_newline);
        const suffix = linewise and (!prefix_newline or bytes.len == 0);
        var paste: std.ArrayList(u8) = .empty;
        defer paste.deinit(self.allocator);
        if (prefix_newline) try paste.append(self.allocator, '\n');
        for (0..count) |i| {
            try paste.appendSlice(self.allocator, body);
            if (linewise and (i + 1 < count or suffix)) try paste.append(self.allocator, '\n');
        }
        try self.ensureUndoSnapshot();
        try insertSliceAt(buffer, self.allocator, insertion, paste.items);
        buffer.markChanged();
        if (linewise) {
            self.setCursor(firstNonBlank(self.text(), insertion + prefix));
            const lines = count * registerLineCount(payload);
            if (lines > 1) self.setStatus("{d} more lines", .{lines});
        } else {
            self.setCursor(previousCodepointStart(self.text(), insertion + paste.items.len));
        }
    }

    fn insertCodepoint(self: *Editor, codepoint: u21) !void {
        var bytes: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(codepoint, &bytes) catch
            std.unicode.utf8Encode(0xfffd, &bytes) catch unreachable;
        try self.insertBytes(bytes[0..len]);
    }

    fn insertBytes(self: *Editor, bytes: []const u8) !void {
        if (bytes.len == 0) return;
        try self.ensureUndoSnapshot();
        const buffer = self.currentBuffer();
        const insertion_cursor = self.cursor();
        try insertSliceAt(buffer, self.allocator, insertion_cursor, bytes);
        self.currentWindow().cursor = insertion_cursor + bytes.len;
        buffer.markChanged();
    }

    fn backspace(self: *Editor) !bool {
        if (self.cursor() == 0) return false;
        const previous = previousCodepointStartSafe(self.text(), self.cursor());
        try self.deleteRange(.{ .start = previous, .end = self.cursor() });
        return true;
    }

    fn openLineBelow(self: *Editor) !void {
        try self.insertLineBreak(.below);
    }

    fn openLineAbove(self: *Editor) !void {
        try self.insertLineBreak(.above);
    }

    fn opensHtmlElement(left: []const u8) bool {
        if (!std.mem.endsWith(u8, left, ">") or std.mem.endsWith(u8, left, "/>")) return false;
        const tag_start = std.mem.lastIndexOfScalar(u8, left, '<') orelse return false;
        const tag = left[tag_start + 1 .. left.len - 1];
        if (tag.len == 0 or !std.ascii.isAlphabetic(tag[0])) return false;
        const name = tag[0 .. std.mem.indexOfAny(u8, tag, " \t") orelse tag.len];
        const void_elements = [_][]const u8{ "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr" };
        for (void_elements) |item| if (std.ascii.eqlIgnoreCase(item, name)) return false;
        return true;
    }

    fn insertLineBreak(self: *Editor, where: enum { split, above, below }) !void {
        const bytes = self.text();
        const start = lineStartAt(bytes, self.cursor());
        const end = lineEnd(bytes, self.cursor());
        const at = switch (where) {
            .split => self.cursor(),
            .above => start,
            .below => end,
        };
        const path = self.currentPath() orelse "";
        const html = std.ascii.endsWithIgnoreCase(path, ".html") or std.ascii.endsWithIgnoreCase(path, ".htm");
        const js = std.ascii.endsWithIgnoreCase(path, ".js") or std.ascii.endsWithIgnoreCase(path, ".mjs") or std.ascii.endsWithIgnoreCase(path, ".cjs");
        var indent: []const u8 = "";
        var extra: []const u8 = "";
        if (html or js) {
            const limit = if (where == .split) at else end;
            indent = bytes[start..@min(limit, firstNonBlank(bytes, start))];
            if (where != .above) {
                const left = std.mem.trimEnd(u8, bytes[start..at], " \t");
                const right = bytes[at..end];
                const opens = if (html) opensHtmlElement(left) else std.mem.endsWith(u8, left, "{");
                const closes = std.mem.startsWith(u8, right, if (html) "</" else "}");
                if (opens and !closes) extra = "  ";
                if (closes and !opens) indent = indent[0..indent.len -| 2];
            }
        }
        // Copy the indent before growing the buffer it points into.
        const newline = try std.mem.concat(self.allocator, u8, if (where == .above) &.{ indent, "\n" } else &.{ "\n", indent, extra });
        defer self.allocator.free(newline);
        try self.ensureUndoSnapshot();
        self.setCursor(at);
        try self.insertBytes(newline);
        if (where == .above) self.setCursor(start + indent.len);
    }

    fn joinLines(self: *Editor, count: usize, with_space: bool) !bool {
        const buffer = self.currentBuffer();
        var boundary = lineEnd(self.text(), self.cursor());
        if (boundary + 1 >= self.text().len) return true;
        try self.beginChange(.{ .codepoint = if (with_space) 'J' else 'g' });
        if (!with_space and !self.replaying_change) try self.current_change.append(self.allocator, .{ .codepoint = 'J' });
        try self.ensureUndoSnapshot();
        for (0..@max(count, 2) - 1) |_| {
            const bytes = self.text();
            if (boundary + 1 >= bytes.len) break;
            const next = if (with_space) firstNonBlank(bytes, boundary + 1) else boundary + 1;
            const space = with_space and boundary > 0 and !isSpaceByte(bytes[boundary - 1]) and
                next < bytes.len and bytes[next] != ')' and bytes[next] != '\n';
            buffer.deleteBytes(boundary, next);
            if (space) try insertSliceAt(buffer, self.allocator, boundary, " ");
            self.setCursor(boundary);
            boundary = lineEnd(self.text(), boundary);
        }
        buffer.markChanged();
        self.finishUndoGroup();
        try self.finishChange();
        return true;
    }

    fn moveLeft(self: *Editor) bool {
        if (self.cursor() == 0) return false;
        self.currentWindow().cursor = previousCodepointStartSafe(self.text(), self.cursor());
        return true;
    }

    fn moveRight(self: *Editor) bool {
        if (self.cursor() >= self.text().len) return false;
        self.currentWindow().cursor = nextCodepointStart(self.text(), self.cursor());
        return true;
    }

    fn moveUp(self: *Editor) bool {
        return self.moveVertical(-1);
    }

    fn moveDown(self: *Editor) bool {
        return self.moveVertical(1);
    }

    fn moveVertical(self: *Editor, direction: i8) bool {
        const bytes = self.text();
        const current_cursor = self.cursor();
        const current_start = lineStartAt(bytes, current_cursor);
        const column = std.unicode.utf8CountCodepoints(bytes[current_start..current_cursor]) catch (current_cursor - current_start);
        if (direction < 0) {
            if (current_start == 0) return false;
            const previous_end = current_start - 1;
            const previous_start = lineStartAt(bytes, previous_end);
            self.currentWindow().cursor = codepointOffset(bytes, previous_start, previous_end, column);
            return true;
        }
        const current_end = lineEnd(bytes, current_cursor);
        if (current_end >= bytes.len) return false;
        const next_start = current_end + 1;
        const next_end = lineEnd(bytes, next_start);
        self.currentWindow().cursor = codepointOffset(bytes, next_start, next_end, column);
        return true;
    }

    const SimpleMotion = enum { left, right, up, down };

    fn repeatMotion(self: *Editor, motion: SimpleMotion, count: usize) bool {
        var moved = false;
        for (0..count) |_| {
            const result = switch (motion) {
                .left => self.moveLeft(),
                .right => self.moveRight(),
                .up => self.moveUp(),
                .down => self.moveDown(),
            };
            moved = moved or result;
            if (!result) break;
        }
        return moved or count > 0;
    }

    fn moveWordForward(self: *Editor) void {
        self.currentWindow().cursor = nextWordStart(self.text(), self.cursor());
    }

    fn moveWordBackward(self: *Editor) void {
        self.currentWindow().cursor = previousWordStart(self.text(), self.cursor());
    }

    fn moveWordEnd(self: *Editor) void {
        self.currentWindow().cursor = wordEndOffset(self.text(), self.cursor());
    }

    fn moveWORDForward(self: *Editor) void {
        self.currentWindow().cursor = nextWORDStart(self.text(), self.cursor());
    }

    fn moveWORDBackward(self: *Editor) void {
        self.currentWindow().cursor = previousWORDStart(self.text(), self.cursor());
    }

    fn moveWORDEnd(self: *Editor) void {
        self.currentWindow().cursor = WORDEndOffset(self.text(), self.cursor());
    }

    fn moveToLine(self: *Editor, line_index: usize) void {
        self.currentWindow().cursor = offsetForLineColumn(self.text(), line_index, 0);
    }

    fn moveToLastLine(self: *Editor) void {
        const bytes = self.text();
        if (bytes.len == 0) {
            self.currentWindow().cursor = 0;
            return;
        }
        var probe = bytes.len;
        if (probe > 0 and bytes[probe - 1] == '\n') probe -= 1;
        const start = lineStartAt(bytes, probe);
        self.currentWindow().cursor = firstNonBlank(bytes, start);
    }

    const ViewportTarget = enum { top, middle, bottom };

    fn viewportTargetOffset(self: *const Editor, cp: u21, count: usize) usize {
        const window = self.currentWindowConst();
        const height = @max(@as(usize, 1), window.viewport_height);
        const line = switch (cp) {
            'H' => window.scroll_line +| (count - 1),
            'M' => window.scroll_line +| (height / 2),
            'L' => window.scroll_line +| (height -| count),
            else => window.scroll_line,
        };
        const start = offsetForLineColumn(self.text(), line, 0);
        return firstNonBlank(self.text(), start);
    }

    fn moveViewport(self: *Editor, target: ViewportTarget, count: usize) void {
        const cp: u21 = switch (target) {
            .top => 'H',
            .middle => 'M',
            .bottom => 'L',
        };
        self.currentWindow().cursor = self.viewportTargetOffset(cp, count);
    }

    fn moveRelativeFirstNonBlank(self: *Editor, direction: i8, count: usize) void {
        const current_line = self.cursorPosition().line - 1;
        const line = if (direction < 0) current_line -| count else current_line +| count;
        const start = offsetForLineColumn(self.text(), line, 0);
        self.currentWindow().cursor = firstNonBlank(self.text(), start);
    }

    fn moveToColumn(self: *Editor, zero_based_column: usize) void {
        self.currentWindow().cursor = offsetForLineCodepointColumn(
            self.text(),
            self.cursorPosition().line - 1,
            zero_based_column,
        );
    }

    fn pageMove(self: *Editor, direction: i8, full_page: bool, count: usize) void {
        const height = @max(@as(usize, 1), self.currentWindowConst().viewport_height);
        const amount = (if (full_page) height else @max(@as(usize, 1), height / 2)) * count;
        for (0..amount) |_| {
            if (direction < 0) {
                if (!self.moveUp()) break;
            } else if (!self.moveDown()) break;
        }
    }

    fn scrollViewport(self: *Editor, direction: i8, count: usize) void {
        const cursor_line = self.cursorPosition().line - 1;
        const height = @max(@as(usize, 1), self.currentWindowConst().viewport_height);
        if (direction < 0) {
            self.currentWindow().scroll_line -|= count;
            const bottom = self.currentWindowConst().scroll_line + height - 1;
            if (cursor_line > bottom) self.moveToLine(bottom);
        } else {
            self.currentWindow().scroll_line += count;
            if (cursor_line < self.currentWindowConst().scroll_line) self.moveToLine(self.currentWindowConst().scroll_line);
        }
    }

    fn previousEndMotionRange(self: *Editor, big_word: bool, count: usize) Range {
        const start = self.cursor();
        var target = start;
        for (0..count) |_| {
            target = if (big_word) previousWORDend(self.text(), target) else previousWordEnd(self.text(), target);
        }
        const a = @min(start, target);
        var b = @max(start, target);
        if (b < self.text().len) b = nextCodepointStart(self.text(), b);
        return .{ .start = a, .end = b };
    }

    fn searchWordUnderCursor(self: *Editor, forward: bool) !bool {
        const range = wordUnderCursor(self.text(), self.cursor()) orelse return false;
        self.search_pattern.items.len = 0;
        try self.search_pattern.appendSlice(self.allocator, self.text()[range.start..range.end]);
        self.search_forward = forward;
        return self.search(forward);
    }

    fn finishFind(self: *Editor, pending: FindPending, cp: u21) bool {
        const moved = self.performFind(pending, cp);
        if (moved) self.last_find = .{ .pending = pending, .target = cp };
        return true;
    }

    fn performFind(self: *Editor, pending: FindPending, cp: u21) bool {
        if (cp > 0x7f) return false;
        const target: u8 = @intCast(cp);
        var remaining = pending.count;
        var scan_cursor = self.cursor();
        while (remaining > 0) : (remaining -= 1) {
            const bytes = self.text();
            const start_line = lineStartAt(bytes, scan_cursor);
            const end_line = lineEnd(bytes, scan_cursor);
            var found: ?usize = null;
            if (pending.backwards) {
                if (scan_cursor <= start_line) return false;
                var index = scan_cursor;
                while (index > start_line) {
                    index -= 1;
                    if (bytes[index] == target) {
                        found = index;
                        break;
                    }
                }
            } else {
                var index = @min(scan_cursor + 1, end_line);
                while (index < end_line) : (index += 1) {
                    if (bytes[index] == target) {
                        found = index;
                        break;
                    }
                }
            }
            const match = found orelse return false;
            scan_cursor = match;
        }
        if (pending.till) {
            self.currentWindow().cursor = if (pending.backwards) nextCodepointStart(self.text(), scan_cursor) else previousCodepointStartSafe(self.text(), scan_cursor);
        } else {
            self.currentWindow().cursor = scan_cursor;
        }
        return true;
    }

    fn repeatFind(self: *Editor, reverse: bool, count: usize) bool {
        const repeat = self.last_find orelse return false;
        var pending = repeat.pending;
        pending.backwards = if (reverse) !pending.backwards else pending.backwards;
        pending.count = count;
        return self.performFind(pending, repeat.target);
    }

    pub fn activeSearchPattern(self: *const Editor) []const u8 {
        if (self.commandOpen() and self.command_prompt != .ex) return self.command_line.items;
        return if (self.highlight_search) self.search_pattern.items else "";
    }

    fn previewSearch(self: *Editor) void {
        if (self.command_prompt == .ex) return;
        self.setCursor(self.search_origin);
        self.status_len = 0;
        _ = self.selectMatch(self.command_line.items, self.command_prompt == .search_forward);
    }

    fn selectMatch(self: *Editor, pattern: []const u8, forward: bool) bool {
        if (pattern.len == 0) return false;
        const hit = Pattern.init(pattern).select(self.text(), self.cursor(), forward) orelse {
            self.setStatus("pattern not found: {s}", .{pattern});
            return false;
        };
        self.setCursor(hit.offset);
        self.setStatus("[{d}/{d}]", .{ hit.ordinal, hit.total });
        return true;
    }

    fn search(self: *Editor, forward: bool) bool {
        const origin = self.currentLocation();
        self.highlight_search = true;
        if (!self.selectMatch(self.search_pattern.items, forward)) return false;
        self.recordJump(origin, self.currentLocation()) catch {};
        return true;
    }

    fn ensureUndoSnapshot(self: *Editor) !void {
        if (self.undo_group_active) return;
        try self.recordChangeLocation(self.currentLocation());
        try self.currentBuffer().recordUndo(self.allocator, self.cursor());
        self.undo_group_active = true;
    }

    fn finishUndoGroup(self: *Editor) void {
        self.undo_group_active = false;
    }

    fn beginChange(self: *Editor, key: Key) !void {
        if (self.replaying_change) return;
        self.current_change.items.len = 0;
        try self.current_change.append(self.allocator, key);
        self.recording_change = true;
    }

    fn finishChange(self: *Editor) !void {
        if (self.replaying_change) return;
        self.last_change.items.len = 0;
        try self.last_change.appendSlice(self.allocator, self.current_change.items);
        self.current_change.items.len = 0;
        self.recording_change = false;
    }

    fn cancelChange(self: *Editor) void {
        self.current_change.items.len = 0;
        self.recording_change = false;
        self.finishUndoGroup();
    }

    fn repeatLastChange(self: *Editor, count: usize) !void {
        if (self.last_change.items.len == 0) return;
        self.replaying_change = true;
        defer self.replaying_change = false;
        for (0..count) |_| {
            for (self.last_change.items) |key| {
                _ = try self.handleKey(key);
            }
        }
    }

    fn resolveKey(self: *const Editor, key: Key) Key {
        return switch (key) {
            .codepoint => |cp| blk: {
                for (self.keymaps.items) |mapping| {
                    if (mapping.mode == self.mode and mapping.from == cp) {
                        break :blk .{ .codepoint = mapping.to };
                    }
                }
                break :blk key;
            },
            else => key,
        };
    }

    fn takeCount(self: *Editor) usize {
        const count = if (self.count_prefix == 0) 1 else self.count_prefix;
        self.count_prefix = 0;
        return count;
    }

    fn resetOperator(self: *Editor) void {
        self.pending_operator = null;
        self.pending_text_object = null;
        self.pending_g = false;
        self.operator_count = 1;
        self.count_prefix = 0;
    }

    fn resetPending(self: *Editor) void {
        self.resetOperator();
        self.pending_find = null;
        self.pending_g = false;
        self.pending_z = false;
        self.pending_structural_motion = null;
        self.pending_register_select = false;
        self.pending_macro_record = false;
        self.pending_macro_play = false;
        self.pending_mark_set = false;
        self.pending_mark_line = false;
        self.pending_mark_exact = false;
        self.selected_register = null;
        self.count_prefix = 0;
    }

    fn setStatus(self: *Editor, comptime fmt: []const u8, args: anytype) void {
        const rendered = std.fmt.bufPrint(&self.status_buffer, fmt, args) catch {
            const fallback = "status message too long";
            @memcpy(self.status_buffer[0..fallback.len], fallback);
            self.status_len = fallback.len;
            return;
        };
        self.status_len = rendered.len;
    }

    fn currentLocation(self: *const Editor) Location {
        return .{ .buffer_id = self.currentWindowConst().buffer_id, .offset = self.cursor() };
    }

    fn locationsEqual(a: Location, b: Location) bool {
        return a.buffer_id == b.buffer_id and a.offset == b.offset;
    }

    fn goToLocation(self: *Editor, location: Location, linewise: bool) bool {
        const buffer = self.bufferById(location.buffer_id) orelse return false;
        self.switchBuffer(location.buffer_id);
        const offset = @min(location.offset, buffer.text.items.len);
        self.currentWindow().cursor = if (linewise)
            firstNonBlank(buffer.text.items, lineStartAt(buffer.text.items, offset))
        else
            offset;
        return true;
    }

    fn recordJump(self: *Editor, origin: Location, destination: Location) !void {
        if (locationsEqual(origin, destination)) return;
        if (self.jump_index < self.jump_list.items.len) self.jump_list.items.len = self.jump_index;
        if (self.jump_list.items.len == 0 or !locationsEqual(self.jump_list.items[self.jump_list.items.len - 1], origin)) {
            try self.jump_list.append(self.allocator, origin);
        }
        try self.jump_list.append(self.allocator, destination);
        self.jump_index = self.jump_list.items.len - 1;
    }

    fn jumpListMove(self: *Editor, direction: i8) bool {
        if (self.jump_list.items.len == 0) return false;
        if (direction < 0) {
            if (self.jump_index == 0) return false;
            self.jump_index -= 1;
        } else {
            if (self.jump_index + 1 >= self.jump_list.items.len) return false;
            self.jump_index += 1;
        }
        return self.goToLocation(self.jump_list.items[self.jump_index], false);
    }

    fn recordChangeLocation(self: *Editor, location: Location) !void {
        if (self.change_index < self.change_list.items.len) self.change_list.items.len = self.change_index;
        if (self.change_list.items.len == 0 or !locationsEqual(self.change_list.items[self.change_list.items.len - 1], location)) {
            try self.change_list.append(self.allocator, location);
        }
        self.change_index = self.change_list.items.len;
    }

    fn changeListMove(self: *Editor, direction: i8) bool {
        if (self.change_list.items.len == 0) return false;
        if (direction < 0) {
            if (self.change_index == 0) return false;
            self.change_index -= 1;
        } else {
            if (self.change_index >= self.change_list.items.len) return false;
            self.change_index += 1;
            if (self.change_index >= self.change_list.items.len) return false;
        }
        return self.goToLocation(self.change_list.items[self.change_index], false);
    }

    fn jumpToMark(self: *Editor, index: usize, linewise: bool) bool {
        const destination = self.marks[index] orelse return false;
        const origin = self.currentLocation();
        if (!self.goToLocation(destination, linewise)) return false;
        self.recordJump(origin, self.currentLocation()) catch {};
        return true;
    }

    fn playMacro(self: *Editor, index: usize, count: usize) !void {
        if (self.macro_registers[index].items.len == 0) return;
        const keys = try self.allocator.dupe(Key, self.macro_registers[index].items);
        defer self.allocator.free(keys);
        self.replaying_macro = true;
        defer self.replaying_macro = false;
        for (0..count) |_| {
            for (keys) |macro_key| {
                _ = try self.handleKey(macro_key);
            }
        }
    }

    fn matchDelimiter(self: *Editor) bool {
        const destination = matchingDelimiterOffset(self.text(), self.cursor()) orelse return false;
        const origin = self.currentLocation();
        self.currentWindow().cursor = destination;
        self.recordJump(origin, self.currentLocation()) catch {};
        return true;
    }

    fn moveSentence(self: *Editor, forward: bool) void {
        self.currentWindow().cursor = sentenceBoundary(self.text(), self.cursor(), forward);
    }

    fn moveParagraph(self: *Editor, forward: bool) void {
        self.currentWindow().cursor = paragraphBoundary(self.text(), self.cursor(), forward);
    }

    fn blockGeometry(self: *const Editor) struct { first_line: usize, last_line: usize, left_column: usize, right_column: usize } {
        const anchor = self.visual_anchor orelse self.cursor();
        const a = positionForOffset(self.text(), anchor);
        const b = positionForOffset(self.text(), self.cursor());
        return .{
            .first_line = @min(a.line, b.line) - 1,
            .last_line = @max(a.line, b.line) - 1,
            .left_column = @min(a.column, b.column) - 1,
            .right_column = @max(a.column, b.column) - 1,
        };
    }

    fn collectBlockRanges(self: *const Editor, allocator: std.mem.Allocator) !std.ArrayList(Range) {
        const geometry = self.blockGeometry();
        var ranges: std.ArrayList(Range) = .empty;
        errdefer ranges.deinit(allocator);
        for (geometry.first_line..geometry.last_line + 1) |line| {
            const start = offsetForLineCodepointColumn(self.text(), line, geometry.left_column);
            const line_end = lineEnd(self.text(), start);
            if (start >= line_end) continue;
            const right = offsetForLineCodepointColumn(self.text(), line, geometry.right_column);
            const end = if (right < line_end) nextCodepointStart(self.text(), right) else line_end;
            try ranges.append(allocator, .{ .start = start, .end = @max(start, end), .kind = .blockwise });
        }
        return ranges;
    }

    fn applyVisualBlockOperator(self: *Editor, op: Operator) !void {
        var ranges = try self.collectBlockRanges(self.allocator);
        defer ranges.deinit(self.allocator);
        if (ranges.items.len == 0) return;

        var payload: std.ArrayList(u8) = .empty;
        defer payload.deinit(self.allocator);
        for (ranges.items, 0..) |range, index| {
            if (index != 0) try payload.append(self.allocator, '\n');
            try payload.appendSlice(self.allocator, self.text()[range.start..range.end]);
        }
        try self.writeRegisterBytes(payload.items, .blockwise, if (op == .yank) .yank else .delete);
        self.selected_register = null;

        if (op == .yank) {
            self.mode = .normal;
            self.visual_anchor = null;
            self.setStatus("yanked block", .{});
            return;
        }

        try self.ensureUndoSnapshot();
        var index = ranges.items.len;
        while (index > 0) {
            index -= 1;
            self.deleteRawRange(ranges.items[index]);
        }
        self.currentBuffer().markChanged();
        self.currentWindow().cursor = @min(ranges.items[0].start, self.text().len);
        const geometry = self.blockGeometry();
        self.visual_anchor = null;
        if (op == .change) {
            self.block_insert = .{ .first_line = geometry.first_line, .last_line = geometry.last_line, .column = geometry.left_column };
            self.block_insert_text.items.len = 0;
            self.mode = .insert;
        } else {
            self.mode = .normal;
            self.finishUndoGroup();
            if (self.recording_change) try self.finishChange();
        }
    }

    fn deleteRawRange(self: *Editor, range: Range) void {
        const buffer = self.currentBuffer();
        const start = @min(range.start, buffer.text.items.len);
        const end = @min(@max(range.end, start), buffer.text.items.len);
        if (start == end) return;
        const old_len = buffer.text.items.len;
        std.mem.copyForwards(u8, buffer.text.items[start .. old_len - (end - start)], buffer.text.items[end..old_len]);
        buffer.text.items.len = old_len - (end - start);
    }

    fn beginBlockInsert(self: *Editor, append_right: bool) !void {
        const geometry = self.blockGeometry();
        const column = geometry.left_column + (if (append_right) geometry.right_column - geometry.left_column + 1 else 0);
        self.block_insert = .{ .first_line = geometry.first_line, .last_line = geometry.last_line, .column = column };
        self.block_insert_text.items.len = 0;
        self.currentWindow().cursor = offsetForLineCodepointColumn(self.text(), geometry.first_line, column);
        self.visual_anchor = null;
        self.mode = .insert;
    }

    fn insertBlockBytes(self: *Editor, bytes: []const u8) !void {
        try self.insertBytes(bytes);
        try self.block_insert_text.appendSlice(self.allocator, bytes);
    }

    fn finishBlockInsert(self: *Editor) !void {
        const block = self.block_insert orelse return;
        self.block_insert = null;
        if (self.block_insert_text.items.len == 0) return;
        const payload = try self.allocator.dupe(u8, self.block_insert_text.items);
        defer self.allocator.free(payload);
        for (block.first_line + 1..block.last_line + 1) |line| {
            const insertion = offsetForLineCodepointColumn(self.text(), line, block.column);
            try insertSliceAt(self.currentBuffer(), self.allocator, insertion, payload);
        }
        self.currentBuffer().markChanged();
        self.block_insert_text.items.len = 0;
    }

    pub fn addManualFold(self: *Editor, start_line: usize, end_line: usize) !void {
        if (end_line <= start_line) return;
        try self.folds.append(self.allocator, .{
            .window_id = self.currentWindow().id,
            .start_line = start_line,
            .end_line = end_line,
            .closed = false,
            .source = .manual,
        });
    }

    pub fn replaceProviderFolds(self: *Editor, ranges: []const FoldRange) !void {
        const window_id = self.currentWindow().id;
        var write: usize = 0;
        for (self.folds.items) |fold| {
            if (!(fold.window_id == window_id and fold.source == .provider)) {
                self.folds.items[write] = fold;
                write += 1;
            }
        }
        self.folds.items.len = write;
        for (ranges) |range| {
            if (range.end_line <= range.start_line) continue;
            try self.folds.append(self.allocator, .{
                .window_id = window_id,
                .start_line = range.start_line,
                .end_line = range.end_line,
                .source = .provider,
            });
        }
    }

    pub fn lineHiddenByFold(self: *const Editor, window_id: WindowId, line: usize) bool {
        for (self.folds.items) |fold| {
            if (fold.window_id == window_id and fold.closed and line > fold.start_line and line <= fold.end_line) return true;
        }
        return false;
    }

    fn handleFoldCommand(self: *Editor, cp: u21) bool {
        const line = self.cursorPosition().line - 1;
        switch (cp) {
            'M' => {
                for (self.folds.items) |*fold| {
                    if (fold.window_id == self.currentWindow().id) fold.closed = true;
                }
                return true;
            },
            'R' => {
                for (self.folds.items) |*fold| {
                    if (fold.window_id == self.currentWindow().id) fold.closed = false;
                }
                return true;
            },
            'a', 'c', 'o' => {
                var best: ?*Fold = null;
                for (self.folds.items) |*fold| {
                    if (fold.window_id != self.currentWindow().id or line < fold.start_line or line > fold.end_line) continue;
                    if (best == null or (fold.end_line - fold.start_line) < (best.?.end_line - best.?.start_line)) best = fold;
                }
                const fold = best orelse return true;
                if (cp == 'a') fold.closed = !fold.closed else fold.closed = cp == 'c';
                return true;
            },
            else => return false,
        }
    }

    fn allocateBufferId(self: *Editor) BufferId {
        const id = self.next_buffer_id;
        self.next_buffer_id += 1;
        return id;
    }

    fn allocateWindowId(self: *Editor) WindowId {
        const id = self.next_window_id;
        self.next_window_id += 1;
        return id;
    }

    fn allocateTabId(self: *Editor) TabId {
        const id = self.next_tab_id;
        self.next_tab_id += 1;
        return id;
    }

    fn bufferIndexById(self: *const Editor, id: BufferId) ?usize {
        for (self.buffers.items, 0..) |buffer, index| if (buffer.id == id) return index;
        return null;
    }

    fn windowIndexById(self: *const Editor, id: WindowId) ?usize {
        for (self.windows.items, 0..) |window, index| if (window.id == id) return index;
        return null;
    }
};

fn insertSliceAt(buffer: *Buffer, allocator: std.mem.Allocator, index: usize, bytes: []const u8) !void {
    try buffer.insertBytesAt(allocator, index, bytes);
}

fn positionForOffset(bytes: []const u8, cursor: usize) Position {
    var line: usize = 1;
    var column: usize = 1;
    for (bytes[0..@min(cursor, bytes.len)]) |byte| {
        if (byte == '\n') {
            line += 1;
            column = 1;
        } else if (!isContinuation(byte)) {
            column += 1;
        }
    }
    return .{ .line = line, .column = column };
}

pub fn offsetForLineColumn(bytes: []const u8, line_index: usize, byte_column: usize) usize {
    var start: usize = 0;
    var line: usize = 0;
    while (line < line_index and start < bytes.len) : (line += 1) {
        const end = lineEnd(bytes, start);
        if (end >= bytes.len) return bytes.len;
        start = end + 1;
    }
    const end = lineEnd(bytes, start);
    var cursor = start + @min(byte_column, end - start);
    while (cursor > start and cursor < bytes.len and isContinuation(bytes[cursor])) cursor -= 1;
    return cursor;
}

pub fn lineStartAt(bytes: []const u8, index: usize) usize {
    var start = @min(index, bytes.len);
    while (start > 0 and bytes[start - 1] != '\n') start -= 1;
    return start;
}

pub fn lineEnd(bytes: []const u8, index: usize) usize {
    var end = @min(index, bytes.len);
    while (end < bytes.len and bytes[end] != '\n') end += 1;
    return end;
}

fn firstNonBlank(bytes: []const u8, start: usize) usize {
    const end = lineEnd(bytes, start);
    var index = start;
    while (index < end and (bytes[index] == ' ' or bytes[index] == '\t')) index += 1;
    return index;
}

fn previousCodepointStart(bytes: []const u8, cursor: usize) usize {
    var index = cursor - 1;
    while (index > 0 and isContinuation(bytes[index])) index -= 1;
    return index;
}

fn previousCodepointStartSafe(bytes: []const u8, cursor: usize) usize {
    if (cursor == 0) return 0;
    return previousCodepointStart(bytes, @min(cursor, bytes.len));
}

fn nextCodepointStart(bytes: []const u8, cursor: usize) usize {
    if (cursor >= bytes.len) return bytes.len;
    const sequence_len = std.unicode.utf8ByteSequenceLength(bytes[cursor]) catch 1;
    return @min(bytes.len, cursor + sequence_len);
}

fn isContinuation(byte: u8) bool {
    return byte & 0xc0 == 0x80;
}

fn isSpaceByte(byte: u8) bool {
    return byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r';
}

fn isWordByte(byte: u8) bool {
    return (byte >= 'a' and byte <= 'z') or
        (byte >= 'A' and byte <= 'Z') or
        (byte >= '0' and byte <= '9') or
        byte == '_' or byte >= 0x80;
}

fn nextWordStart(bytes: []const u8, cursor: usize) usize {
    var index = @min(cursor, bytes.len);
    if (index < bytes.len) {
        const current_word = isWordByte(bytes[index]);
        const current_space = isSpaceByte(bytes[index]);
        while (index < bytes.len) {
            if (current_word and !isWordByte(bytes[index])) break;
            if (!current_word and !current_space and (isWordByte(bytes[index]) or isSpaceByte(bytes[index]))) break;
            if (current_space and !isSpaceByte(bytes[index])) break;
            index = nextCodepointStart(bytes, index);
        }
    }
    while (index < bytes.len and isSpaceByte(bytes[index])) index = nextCodepointStart(bytes, index);
    return index;
}

fn previousWordStart(bytes: []const u8, cursor: usize) usize {
    if (cursor == 0) return 0;
    var index = previousCodepointStartSafe(bytes, cursor);
    while (index > 0 and isSpaceByte(bytes[index])) index = previousCodepointStartSafe(bytes, index);
    const word = isWordByte(bytes[index]);
    while (index > 0) {
        const previous = previousCodepointStartSafe(bytes, index);
        if (isWordByte(bytes[previous]) != word or isSpaceByte(bytes[previous])) break;
        index = previous;
    }
    return index;
}

fn wordEndOffset(bytes: []const u8, cursor: usize) usize {
    var index = @min(cursor, bytes.len);
    while (index < bytes.len and isSpaceByte(bytes[index])) index = nextCodepointStart(bytes, index);
    if (index >= bytes.len) return bytes.len;
    const word = isWordByte(bytes[index]);
    var last = index;
    while (index < bytes.len and !isSpaceByte(bytes[index]) and isWordByte(bytes[index]) == word) {
        last = index;
        index = nextCodepointStart(bytes, index);
    }
    return last;
}

fn nextWORDStart(bytes: []const u8, cursor: usize) usize {
    var index = @min(cursor, bytes.len);
    if (index < bytes.len and !isSpaceByte(bytes[index])) {
        while (index < bytes.len and !isSpaceByte(bytes[index])) index = nextCodepointStart(bytes, index);
    }
    while (index < bytes.len and isSpaceByte(bytes[index])) index = nextCodepointStart(bytes, index);
    return index;
}

fn previousWORDStart(bytes: []const u8, cursor: usize) usize {
    if (cursor == 0) return 0;
    var index = previousCodepointStartSafe(bytes, cursor);
    while (index > 0 and isSpaceByte(bytes[index])) index = previousCodepointStartSafe(bytes, index);
    while (index > 0) {
        const previous = previousCodepointStartSafe(bytes, index);
        if (isSpaceByte(bytes[previous])) break;
        index = previous;
    }
    return index;
}

fn WORDEndOffset(bytes: []const u8, cursor: usize) usize {
    var index = @min(cursor, bytes.len);
    if (index >= bytes.len) return bytes.len;
    if (!isSpaceByte(bytes[index])) {
        const next = nextCodepointStart(bytes, index);
        if (next < bytes.len and !isSpaceByte(bytes[next])) {
            var last = index;
            var scan = index;
            while (scan < bytes.len and !isSpaceByte(bytes[scan])) {
                last = scan;
                scan = nextCodepointStart(bytes, scan);
            }
            return last;
        }
        index = next;
    }
    while (index < bytes.len and isSpaceByte(bytes[index])) index = nextCodepointStart(bytes, index);
    if (index >= bytes.len) return bytes.len;
    var last = index;
    while (index < bytes.len and !isSpaceByte(bytes[index])) {
        last = index;
        index = nextCodepointStart(bytes, index);
    }
    return last;
}

fn previousWordEnd(bytes: []const u8, cursor: usize) usize {
    if (cursor == 0) return 0;
    var index = previousCodepointStartSafe(bytes, cursor);
    if (!isSpaceByte(bytes[index])) {
        const class = isWordByte(bytes[index]);
        var start = index;
        while (start > 0) {
            const previous = previousCodepointStartSafe(bytes, start);
            if (isSpaceByte(bytes[previous]) or isWordByte(bytes[previous]) != class) break;
            start = previous;
        }
        if (start == 0) return 0;
        index = previousCodepointStartSafe(bytes, start);
    }
    while (index > 0 and isSpaceByte(bytes[index])) index = previousCodepointStartSafe(bytes, index);
    return index;
}

fn previousWORDend(bytes: []const u8, cursor: usize) usize {
    if (cursor == 0) return 0;
    var index = previousCodepointStartSafe(bytes, cursor);
    if (!isSpaceByte(bytes[index])) {
        var start = index;
        while (start > 0) {
            const previous = previousCodepointStartSafe(bytes, start);
            if (isSpaceByte(bytes[previous])) break;
            start = previous;
        }
        if (start == 0) return 0;
        index = previousCodepointStartSafe(bytes, start);
    }
    while (index > 0 and isSpaceByte(bytes[index])) index = previousCodepointStartSafe(bytes, index);
    return index;
}

fn wordUnderCursor(bytes: []const u8, cursor: usize) ?Range {
    if (bytes.len == 0) return null;
    const at = @min(cursor, bytes.len - 1);
    if (!isWordByte(bytes[at])) return null;
    var start = at;
    while (start > 0) {
        const previous = previousCodepointStartSafe(bytes, start);
        if (!isWordByte(bytes[previous])) break;
        start = previous;
    }
    var end = nextCodepointStart(bytes, at);
    while (end < bytes.len and isWordByte(bytes[end])) end = nextCodepointStart(bytes, end);
    return .{ .start = start, .end = end };
}

fn letterIndex(cp: u21) ?usize {
    if (cp >= 'a' and cp <= 'z') return @intCast(cp - 'a');
    if (cp >= 'A' and cp <= 'Z') return @intCast(cp - 'A');
    return null;
}

fn isRegisterName(cp: u21) bool {
    return letterIndex(cp) != null or (cp >= '0' and cp <= '9') or cp == '-' or cp == '_';
}

fn offsetForLineCodepointColumn(bytes: []const u8, line_index: usize, column: usize) usize {
    const start = offsetForLineColumn(bytes, line_index, 0);
    return codepointOffset(bytes, start, lineEnd(bytes, start), column);
}

fn codepointOffset(bytes: []const u8, start: usize, end: usize, column: usize) usize {
    var cursor = start;
    var current: usize = 0;
    while (cursor < end and current < column) : (current += 1) cursor = nextCodepointStart(bytes, cursor);
    return cursor;
}

fn isBlankLine(bytes: []const u8, start: usize) bool {
    const end = lineEnd(bytes, start);
    for (bytes[start..end]) |byte| if (byte != ' ' and byte != '\t' and byte != '\r') return false;
    return true;
}

fn nextLineStart(bytes: []const u8, start: usize) usize {
    const end = lineEnd(bytes, start);
    return if (end < bytes.len) end + 1 else bytes.len;
}

fn paragraphBounds(bytes: []const u8, at: usize) ?Range {
    if (bytes.len == 0) return null;
    var line_start = lineStartAt(bytes, @min(at, bytes.len));
    while (line_start < bytes.len and isBlankLine(bytes, line_start)) line_start = nextLineStart(bytes, line_start);
    if (line_start >= bytes.len) return null;
    var start = line_start;
    while (start > 0) {
        const previous_end = start - 1;
        const previous_start = lineStartAt(bytes, previous_end);
        if (isBlankLine(bytes, previous_start)) break;
        start = previous_start;
    }
    var end = line_start;
    while (end < bytes.len and !isBlankLine(bytes, end)) end = nextLineStart(bytes, end);
    return .{ .start = start, .end = end, .kind = .linewise };
}

fn paragraphTextObject(bytes: []const u8, at: usize, scope: TextObjectScope, count: usize) ?Range {
    var current = paragraphBounds(bytes, at) orelse return null;
    var remaining = if (count == 0) 1 else count;
    while (remaining > 1) : (remaining -= 1) {
        var probe = current.end;
        while (probe < bytes.len and isBlankLine(bytes, probe)) probe = nextLineStart(bytes, probe);
        const next = paragraphBounds(bytes, probe) orelse break;
        current.end = next.end;
    }
    if (scope == .around) {
        var end = current.end;
        while (end < bytes.len and isBlankLine(bytes, end)) end = nextLineStart(bytes, end);
        if (end != current.end) current.end = end else {
            var start = current.start;
            while (start > 0) {
                const previous_start = lineStartAt(bytes, start - 1);
                if (!isBlankLine(bytes, previous_start)) break;
                start = previous_start;
            }
            current.start = start;
        }
    }
    return current;
}

fn isSentenceTerminator(byte: u8) bool {
    return byte == '.' or byte == '!' or byte == '?';
}

fn sentenceStart(bytes: []const u8, at: usize) usize {
    var index = @min(at, bytes.len);
    while (index > 0) {
        const previous = previousCodepointStartSafe(bytes, index);
        if (isSentenceTerminator(bytes[previous])) {
            var probe = nextCodepointStart(bytes, previous);
            if (probe >= bytes.len or isSpaceByte(bytes[probe])) {
                while (probe < bytes.len and isSpaceByte(bytes[probe])) probe = nextCodepointStart(bytes, probe);
                return probe;
            }
        }
        index = previous;
    }
    while (index < bytes.len and isSpaceByte(bytes[index])) index = nextCodepointStart(bytes, index);
    return index;
}

fn sentenceEnd(bytes: []const u8, start: usize) usize {
    var index = @min(start, bytes.len);
    while (index < bytes.len) {
        if (isSentenceTerminator(bytes[index])) return nextCodepointStart(bytes, index);
        index = nextCodepointStart(bytes, index);
    }
    return bytes.len;
}

fn sentenceTextObject(bytes: []const u8, at: usize, scope: TextObjectScope, count: usize) ?Range {
    if (bytes.len == 0) return null;
    const start = sentenceStart(bytes, at);
    if (start >= bytes.len) return null;
    var end = sentenceEnd(bytes, start);
    var remaining = if (count == 0) 1 else count;
    while (remaining > 1 and end < bytes.len) : (remaining -= 1) {
        var next = end;
        while (next < bytes.len and isSpaceByte(bytes[next])) next = nextCodepointStart(bytes, next);
        end = sentenceEnd(bytes, next);
    }
    if (scope == .around) {
        while (end < bytes.len and isSpaceByte(bytes[end])) {
            end = nextCodepointStart(bytes, end);
        }
    }
    return .{ .start = start, .end = end };
}

fn sentenceBoundary(bytes: []const u8, at: usize, forward: bool) usize {
    if (forward) {
        var end = sentenceEnd(bytes, @min(at +| 1, bytes.len));
        while (end < bytes.len and isSpaceByte(bytes[end])) end = nextCodepointStart(bytes, end);
        return end;
    }
    const start = sentenceStart(bytes, at);
    if (start == 0) return 0;
    return sentenceStart(bytes, previousCodepointStartSafe(bytes, start));
}

fn paragraphBoundary(bytes: []const u8, at: usize, forward: bool) usize {
    if (forward) {
        const current = paragraphBounds(bytes, at) orelse return bytes.len;
        var probe = current.end;
        while (probe < bytes.len and isBlankLine(bytes, probe)) probe = nextLineStart(bytes, probe);
        return probe;
    }
    const current = paragraphBounds(bytes, at) orelse return 0;
    if (current.start == 0) return 0;
    var probe = current.start;
    while (probe > 0) {
        const previous = lineStartAt(bytes, probe - 1);
        if (!isBlankLine(bytes, previous)) return paragraphBounds(bytes, previous).?.start;
        probe = previous;
    }
    return 0;
}

fn matchingDelimiterOffset(bytes: []const u8, at: usize) ?usize {
    if (bytes.len == 0) return null;
    var cursor = @min(at, bytes.len - 1);
    const line_end = lineEnd(bytes, cursor);
    while (cursor < line_end and std.mem.indexOfScalar(u8, "()[]{}", bytes[cursor]) == null) cursor += 1;
    if (cursor >= bytes.len or std.mem.indexOfScalar(u8, "()[]{}", bytes[cursor]) == null) return null;
    const ch = bytes[cursor];
    const pair: u8 = switch (ch) {
        '(' => ')',
        '[' => ']',
        '{' => '}',
        ')' => '(',
        ']' => '[',
        '}' => '{',
        else => return null,
    };
    const forward = ch == '(' or ch == '[' or ch == '{';
    var depth: usize = 1;
    var index = cursor;
    while (true) {
        if (forward) {
            if (index + 1 >= bytes.len) return null;
            index += 1;
        } else {
            if (index == 0) return null;
            index -= 1;
        }
        if (bytes[index] == ch) depth += 1 else if (bytes[index] == pair) {
            depth -= 1;
            if (depth == 0) return index;
        }
    }
}

const DelimiterPair = struct { open: u8, close: u8 };

fn delimiterPair(cp: u21) ?DelimiterPair {
    if (cp > 0x7f) return null;
    return switch (@as(u8, @intCast(cp))) {
        '"' => .{ .open = '"', .close = '"' },
        '\'' => .{ .open = '\'', .close = '\'' },
        '(' => .{ .open = '(', .close = ')' },
        ')' => .{ .open = '(', .close = ')' },
        '[' => .{ .open = '[', .close = ']' },
        ']' => .{ .open = '[', .close = ']' },
        '{' => .{ .open = '{', .close = '}' },
        '}' => .{ .open = '{', .close = '}' },
        else => null,
    };
}

test "editor initializes real buffer window and tab state" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, "src/main.zig");
    defer editor.deinit();
    try std.testing.expectEqual(Mode.normal, editor.mode);
    try std.testing.expectEqual(@as(usize, 1), editor.buffers.items.len);
    try std.testing.expectEqual(@as(usize, 1), editor.windows.items.len);
    try std.testing.expectEqual(@as(usize, 1), editor.tabs.items.len);
    try std.testing.expectEqualStrings("src/main.zig", editor.currentPath().?);
}

test "insert mode edits UTF-8 as one undo group" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    _ = try editor.handleKey(.{ .codepoint = 'i' });
    _ = try editor.handleKey(.{ .codepoint = 'λ' });
    _ = try editor.handleKey(.{ .codepoint = 'x' });
    _ = try editor.handleKey(.escape);
    try std.testing.expectEqualStrings("λx", editor.text());
    try std.testing.expectEqual(@as(usize, 1), editor.currentBuffer().undo.items.len);
    try std.testing.expect(try editor.undo());
    try std.testing.expectEqualStrings("", editor.text());
}

test "vim operator motion grammar composes dd dw and ciw" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("one two\nthree four\n");

    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'w' });
    try std.testing.expectEqualStrings("two\nthree four\n", editor.text());

    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    try std.testing.expectEqualStrings("three four\n", editor.text());

    editor.setCursorFromLineColumn(0, 2);
    _ = try editor.handleKey(.{ .codepoint = 'c' });
    _ = try editor.handleKey(.{ .codepoint = 'i' });
    _ = try editor.handleKey(.{ .codepoint = 'w' });
    try std.testing.expectEqual(Mode.insert, editor.mode);
    _ = try editor.handleKey(.{ .codepoint = 'X' });
    _ = try editor.handleKey(.escape);
    try std.testing.expectEqualStrings("X four\n", editor.text());
}

test "counts registers put and repeat last change work headlessly" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("one two three");
    _ = try editor.handleKey(.{ .codepoint = '2' });
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'w' });
    try std.testing.expectEqualStrings("three", editor.text());
    try std.testing.expectEqualStrings("one two ", editor.unnamed_register.bytes.items);
    _ = try editor.handleKey(.{ .codepoint = 'p' });
    try std.testing.expect(std.mem.indexOf(u8, editor.text(), "one two ") != null);
    _ = try editor.handleKey(.{ .codepoint = '.' });
    try std.testing.expect(editor.text().len > "threeone two ".len);
}

test "workflow: extract an eight-line script through the linewise register" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, "web/index.html");
    defer editor.deinit();
    const script = "import {run} from './lib.js';\ntry {\n  run({\n    id: 42,\n  });\n} catch (e) {\n  throw e;\n}\n";
    const opening = "<script type=\"module\">\n";
    const closing = "</script>\n";
    try editor.setText(opening ++ script ++ closing);
    for ("jV7j") |byte| try std.testing.expect((try editor.handleKey(.{ .codepoint = byte })).handled);
    const selection = editor.visualRange();
    try std.testing.expectEqualStrings(script, editor.text()[selection.start..selection.end]);
    _ = try editor.handleKey(.{ .codepoint = 'y' });
    try std.testing.expectEqual(Mode.normal, editor.mode);
    try std.testing.expectEqual(@as(usize, opening.len), editor.cursor());
    try std.testing.expectEqual(RegisterKind.linewise, editor.unnamed_register.kind);
    try std.testing.expectEqualStrings(script, editor.unnamed_register.bytes.items);
    try std.testing.expectEqualStrings("8 lines yanked", editor.status());

    try std.testing.expect(try editor.editPath("web/runtime.js"));
    _ = try editor.handleKey(.{ .codepoint = 'p' });
    try std.testing.expectEqualStrings("\n" ++ script, editor.text());
    try std.testing.expectEqual(@as(usize, 1), editor.cursor());
    try std.testing.expectEqualStrings("8 more lines", editor.status());
    for ("ggdd") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    try std.testing.expectEqualStrings(script, editor.text());
    editor.previousBuffer();
    for ("V7jd") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    try std.testing.expectEqualStrings(opening ++ closing, editor.text());
    try std.testing.expectEqual(@as(usize, opening.len), editor.cursor());
    try std.testing.expectEqualStrings("8 fewer lines", editor.status());
    try std.testing.expectEqualStrings(script, editor.numbered_registers[0].bytes.items);
    try std.testing.expectEqualStrings(script, editor.numbered_registers[1].bytes.items);
    for ("kgJhi src=\"runtime.js\"") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    _ = try editor.handleKey(.escape);
    try std.testing.expectEqualStrings("<script type=\"module\" src=\"runtime.js\"></script>\n", editor.text());
}

test "workflow: linewise counts preserve unterminated rows, indentation and undo" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("  last");
    for ("yy4p") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    try std.testing.expectEqualStrings("  last\n  last\n  last\n  last\n  last", editor.text());
    try std.testing.expectEqual(Position{ .line = 2, .column = 3 }, editor.cursorPosition());
    try std.testing.expect(try editor.undo());
    try std.testing.expectEqualStrings("  last", editor.text());
    _ = try editor.handleKey(.{ .codepoint = 'P' });
    try std.testing.expectEqualStrings("  last\n  last", editor.text());
    try std.testing.expectEqual(Position{ .line = 1, .column = 3 }, editor.cursorPosition());
    try editor.setText("a\nb\nc\n");
    for ("Vj2") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    _ = try editor.handleKey(.escape);
    try std.testing.expectEqual(@as(usize, 0), editor.count_prefix);
    for ("ggVjy2p") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    try std.testing.expectEqualStrings("a\na\nb\na\nb\nb\nc\n", editor.text());
}

test "workflow: split HTML tags and open JavaScript lines with local indentation" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, "index.html");
    defer editor.deinit();
    try editor.setText("<html><meta charset=\"utf-8\"><p>Hi</p></html>");
    for ([_][]const u8{ "f>a", "f>a", "2f>a" }) |keys| {
        for (keys) |byte| _ = try editor.handleKey(.{ .codepoint = byte });
        _ = try editor.handleKey(.enter);
        _ = try editor.handleKey(.escape);
    }
    try std.testing.expectEqualStrings("<html>\n  <meta charset=\"utf-8\">\n  <p>Hi</p>\n</html>", editor.text());
    try editor.currentBuffer().setPath(editor.allocator, "runtime.js");
    try editor.setText("if (ready) {\n}");
    for ("orun()") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    _ = try editor.handleKey(.escape);
    for ("O// setup") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    _ = try editor.handleKey(.escape);
    try std.testing.expectEqualStrings("if (ready) {\n  // setup\n  run()\n}", editor.text());
    try editor.currentBuffer().setPath(editor.allocator, "notes.txt");
    try editor.setText("  one\n    two\nthree\n");
    for ("3J") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    try std.testing.expectEqualStrings("  one two three\n", editor.text());
    for ("I#") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    _ = try editor.handleKey(.escape);
    for ("A!") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    _ = try editor.handleKey(.enter);
    _ = try editor.handleKey(.escape);
    try std.testing.expectEqualStrings("  #one two three!\n\n", editor.text());
}

test "visual line delete and search are editor-core behavior" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("alpha\nbeta\ngamma\n");
    _ = try editor.handleKey(.{ .codepoint = 'V' });
    _ = try editor.handleKey(.{ .codepoint = 'j' });
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    try std.testing.expectEqualStrings("gamma\n", editor.text());

    try editor.setText("alpha beta alpha");
    _ = try editor.handleKey(.{ .codepoint = '/' });
    for ("beta") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    _ = try editor.handleKey(.enter);
    try std.testing.expectEqual(@as(usize, 6), editor.cursor());
}

test "workspace supports buffers splits tabs and window cycling" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    const first_window = editor.currentWindow().id;
    const second_window = try editor.splitActive(.vertical);
    try std.testing.expect(first_window != second_window);
    try std.testing.expectEqual(@as(usize, 2), editor.activeTab().window_ids.items.len);
    editor.previousWindow();
    try std.testing.expectEqual(first_window, editor.currentWindow().id);
    _ = try editor.newTab();
    try std.testing.expectEqual(@as(usize, 2), editor.tabs.items.len);
    try std.testing.expectEqual(@as(usize, 2), editor.buffers.items.len);
}

test "single-key maps are configurable without a terminal dependency" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("abc");
    try editor.map(.normal, 'H', 'l');
    _ = try editor.handleKey(.{ .codepoint = 'H' });
    try std.testing.expectEqual(@as(usize, 1), editor.cursor());
}

test "classic paragraph sentence objects and operator counts compose" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("one two. Three four!\n\nalpha beta\ngamma\n\ndelta\n");
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'a' });
    _ = try editor.handleKey(.{ .codepoint = 's' });
    try std.testing.expect(std.mem.startsWith(u8, editor.text(), "Three four!"));
    try editor.setText("p1\n\np2\n\np3\n");
    _ = try editor.handleKey(.{ .codepoint = '2' });
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'a' });
    _ = try editor.handleKey(.{ .codepoint = 'p' });
    try std.testing.expectEqualStrings("p3\n", editor.text());
}

test "classic find repeat percent and operator post-counts behave like Vim" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("a,b,c,d,e (x[y]z) words here now");
    _ = try editor.handleKey(.{ .codepoint = '3' });
    _ = try editor.handleKey(.{ .codepoint = 'f' });
    _ = try editor.handleKey(.{ .codepoint = ',' });
    try std.testing.expectEqual(@as(usize, 5), editor.cursor());
    _ = try editor.handleKey(.{ .codepoint = ';' });
    try std.testing.expectEqual(@as(usize, 7), editor.cursor());
    _ = try editor.handleKey(.{ .codepoint = ',' });
    try std.testing.expectEqual(@as(usize, 5), editor.cursor());
    editor.setCursor(10);
    _ = try editor.handleKey(.{ .codepoint = '%' });
    try std.testing.expect(editor.cursor() > 10);
    editor.setCursor(editor.text().len - "words here now".len);
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = '2' });
    _ = try editor.handleKey(.{ .codepoint = 'w' });
    try std.testing.expect(std.mem.endsWith(u8, editor.text(), "now"));
}

test "v1 WORD ge viewport line and search motions are Vim-like" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("alpha.beta gamma\n  delta epsilon\nzeta eta theta\nlast line\n");
    editor.currentWindow().viewport_height = 3;

    _ = try editor.handleKey(.{ .codepoint = 'W' });
    try std.testing.expectEqualStrings("gamma", editor.text()[editor.cursor() .. editor.cursor() + 5]);
    _ = try editor.handleKey(.{ .codepoint = 'B' });
    try std.testing.expectEqual(@as(usize, 0), editor.cursor());
    _ = try editor.handleKey(.{ .codepoint = 'E' });
    try std.testing.expectEqual(@as(usize, "alpha.beta".len - 1), editor.cursor());

    editor.setCursor(std.mem.indexOf(u8, editor.text(), "epsilon") orelse unreachable);
    _ = try editor.handleKey(.{ .codepoint = 'g' });
    _ = try editor.handleKey(.{ .codepoint = 'e' });
    try std.testing.expect(editor.cursor() < (std.mem.indexOf(u8, editor.text(), "epsilon") orelse unreachable));

    editor.currentWindow().scroll_line = 1;
    _ = try editor.handleKey(.{ .codepoint = 'H' });
    try std.testing.expectEqual(@as(usize, 2), editor.cursorPosition().line);
    _ = try editor.handleKey(.{ .codepoint = 'L' });
    try std.testing.expectEqual(@as(usize, 4), editor.cursorPosition().line);

    editor.setCursor(0);
    _ = try editor.handleKey(.{ .codepoint = '+' });
    try std.testing.expectEqual(@as(usize, 2), editor.cursorPosition().line);
    _ = try editor.handleKey(.{ .codepoint = '3' });
    _ = try editor.handleKey(.{ .codepoint = '|' });
    try std.testing.expectEqual(@as(usize, 3), editor.cursorPosition().column);

    editor.setCursor(0);
    _ = try editor.handleKey(.{ .codepoint = '*' });
    try std.testing.expectEqual(@as(usize, 0), editor.cursor());
}

test "v1 uppercase edit shortcuts and WORD operators compose" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("one.two three four\nsecond line\n");

    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'W' });
    try std.testing.expect(std.mem.startsWith(u8, editor.text(), "three"));

    try editor.setText("one two three\n");
    editor.setCursor(std.mem.indexOf(u8, editor.text(), "three") orelse unreachable);
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'g' });
    _ = try editor.handleKey(.{ .codepoint = 'e' });
    try std.testing.expect(editor.text().len < "one two three\n".len);

    try editor.setText("abc\ndef\n");
    editor.setCursor(1);
    _ = try editor.handleKey(.{ .codepoint = 'X' });
    try std.testing.expectEqualStrings("bc\ndef\n", editor.text());
    _ = try editor.handleKey(.{ .codepoint = 'D' });
    try std.testing.expectEqualStrings("\ndef\n", editor.text());
}

test "v1 absolute G operators counts and Tab jump parity" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();

    try editor.setText("one\ntwo\nthree\nfour\n");
    _ = try editor.handleKey(.{ .codepoint = 'G' });
    try std.testing.expectEqual(@as(usize, 4), editor.cursorPosition().line);
    _ = try editor.handleKey(.{ .codepoint = '1' });
    _ = try editor.handleKey(.{ .codepoint = 'G' });
    try std.testing.expectEqual(@as(usize, 1), editor.cursorPosition().line);
    _ = try editor.handleKey(.{ .codepoint = '3' });
    _ = try editor.handleKey(.{ .codepoint = 'G' });
    try std.testing.expectEqual(@as(usize, 3), editor.cursorPosition().line);

    try editor.setText("one\ntwo\nthree\nfour\n");
    editor.setCursorFromLineColumn(1, 0);
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'G' });
    try std.testing.expectEqualStrings("one\n", editor.text());

    try editor.setText("one\ntwo\nthree\nfour\n");
    editor.setCursorFromLineColumn(2, 0);
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'g' });
    _ = try editor.handleKey(.{ .codepoint = 'g' });
    try std.testing.expectEqualStrings("four\n", editor.text());

    try editor.setText("one\ntwo\nthree\nfour\n");
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = '2' });
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    try std.testing.expectEqualStrings("three\nfour\n", editor.text());

    try editor.setText("alpha beta alpha");
    _ = try editor.handleKey(.{ .codepoint = '/' });
    for ("beta") |byte| _ = try editor.handleKey(.{ .codepoint = byte });
    _ = try editor.handleKey(.enter);
    try std.testing.expectEqual(@as(usize, 6), editor.cursor());
    _ = try editor.handleKey(.ctrl_o);
    try std.testing.expectEqual(@as(usize, 0), editor.cursor());
    _ = try editor.handleKey(.tab);
    try std.testing.expectEqual(@as(usize, 6), editor.cursor());
}

test "named numbered yank small-delete and black-hole registers are distinct" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("alpha beta\nsecond\n");
    _ = try editor.handleKey(.{ .codepoint = '"' });
    _ = try editor.handleKey(.{ .codepoint = 'a' });
    _ = try editor.handleKey(.{ .codepoint = 'y' });
    _ = try editor.handleKey(.{ .codepoint = 'i' });
    _ = try editor.handleKey(.{ .codepoint = 'w' });
    try std.testing.expectEqualStrings("alpha", editor.named_registers[0].bytes.items);
    try std.testing.expectEqualStrings("alpha", editor.numbered_registers[0].bytes.items);
    _ = try editor.handleKey(.{ .codepoint = 'x' });
    try std.testing.expect(editor.small_delete_register.bytes.items.len > 0);
    const unnamed_before = try std.testing.allocator.dupe(u8, editor.unnamed_register.bytes.items);
    defer std.testing.allocator.free(unnamed_before);
    _ = try editor.handleKey(.{ .codepoint = '"' });
    _ = try editor.handleKey(.{ .codepoint = '_' });
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    try std.testing.expectEqualStrings(unnamed_before, editor.unnamed_register.bytes.items);
}

test "macros marks jumplist and changelist provide familiar navigation" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("abc\ndef\nghi\n");
    _ = try editor.handleKey(.{ .codepoint = 'q' });
    _ = try editor.handleKey(.{ .codepoint = 'a' });
    _ = try editor.handleKey(.{ .codepoint = 'l' });
    _ = try editor.handleKey(.{ .codepoint = 'l' });
    _ = try editor.handleKey(.{ .codepoint = 'q' });
    editor.setCursor(0);
    _ = try editor.handleKey(.{ .codepoint = '@' });
    _ = try editor.handleKey(.{ .codepoint = 'a' });
    try std.testing.expectEqual(@as(usize, 2), editor.cursor());
    _ = try editor.handleKey(.{ .codepoint = 'm' });
    _ = try editor.handleKey(.{ .codepoint = 'a' });
    editor.setCursor(editor.text().len);
    _ = try editor.handleKey(.{ .codepoint = '`' });
    _ = try editor.handleKey(.{ .codepoint = 'a' });
    try std.testing.expectEqual(@as(usize, 2), editor.cursor());
    _ = try editor.handleKey(.ctrl_o);
    try std.testing.expect(editor.cursor() > 2);
    _ = try editor.handleKey(.ctrl_i);
    try std.testing.expectEqual(@as(usize, 2), editor.cursor());
}

test "visual block delete and insert are rectangular and UTF-8 safe" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("aλc\ndλf\ngλi\n");
    editor.setCursorFromLineColumn(0, 1);
    _ = try editor.handleKey(.ctrl_v);
    _ = try editor.handleKey(.{ .codepoint = 'j' });
    _ = try editor.handleKey(.{ .codepoint = 'j' });
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    try std.testing.expectEqualStrings("ac\ndf\ngi\n", editor.text());
    editor.setCursorFromLineColumn(0, 1);
    _ = try editor.handleKey(.ctrl_v);
    _ = try editor.handleKey(.{ .codepoint = 'j' });
    _ = try editor.handleKey(.{ .codepoint = 'j' });
    _ = try editor.handleKey(.{ .codepoint = 'I' });
    _ = try editor.handleKey(.{ .codepoint = 'X' });
    _ = try editor.handleKey(.escape);
    try std.testing.expectEqualStrings("aXc\ndXf\ngXi\n", editor.text());
}

test "fold commands own visibility independently of providers" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("one\ntwo\nthree\nfour\n");
    try editor.addManualFold(0, 2);
    _ = try editor.handleKey(.{ .codepoint = 'z' });
    _ = try editor.handleKey(.{ .codepoint = 'c' });
    try std.testing.expect(editor.lineHiddenByFold(editor.currentWindow().id, 1));
    _ = try editor.handleKey(.{ .codepoint = 'z' });
    _ = try editor.handleKey(.{ .codepoint = 'o' });
    try std.testing.expect(!editor.lineHiddenByFold(editor.currentWindow().id, 1));
    try editor.replaceProviderFolds(&.{.{ .start_line = 1, .end_line = 3 }});
    _ = try editor.handleKey(.{ .codepoint = 'z' });
    _ = try editor.handleKey(.{ .codepoint = 'M' });
    try std.testing.expect(editor.lineHiddenByFold(editor.currentWindow().id, 2));
    _ = try editor.handleKey(.{ .codepoint = 'z' });
    _ = try editor.handleKey(.{ .codepoint = 'R' });
    try std.testing.expect(!editor.lineHiddenByFold(editor.currentWindow().id, 2));
}

test "Tree-sitter augments the real editor without replacing Vim grammar" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, "integration.zig");
    defer editor.deinit();
    try editor.setText(
        \\const std = @import("std");
        \\fn alpha() i32 {
        \\    return 1;
        \\}
        \\fn beta(value: i32) i32 {
        \\    return value + 1;
        \\}
    );

    const buffer_id = editor.currentBufferConst().id;
    try std.testing.expect(editor.syntaxHighlightsForBuffer(buffer_id).len > 0);
    try std.testing.expect(editor.symbolsForBuffer(buffer_id).len >= 2);
    try std.testing.expect(editor.folds.items.len > 0);
    try std.testing.expectEqual(editor.currentBufferConst().revision, editor.languageRevision(buffer_id).?);

    editor.setCursor(0);
    _ = try editor.handleKey(.{ .codepoint = ']' });
    _ = try editor.handleKey(.{ .codepoint = 'f' });
    try std.testing.expect(editor.cursor() > 0);

    const inside_alpha = std.mem.indexOf(u8, editor.text(), "return 1") orelse return error.TestUnexpectedResult;
    editor.setCursor(inside_alpha);
    _ = try editor.handleKey(.{ .codepoint = 'd' });
    _ = try editor.handleKey(.{ .codepoint = 'i' });
    _ = try editor.handleKey(.{ .codepoint = 'f' });
    try std.testing.expect(std.mem.indexOf(u8, editor.text(), "return 1") == null);
    try std.testing.expectEqual(editor.currentBufferConst().revision, editor.languageRevision(buffer_id).?);
}

test "native LSP augments editor with diagnostics navigation semantic requests and workspace edits" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, "/tmp/demo.zig");
    defer editor.deinit();
    try editor.setText("const value = 1;\n");

    const initialize_id = try editor.lspBeginDetachedForCurrent();
    const initialize_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"capabilities\":{{}}}}}}", .{initialize_id});
    defer std.testing.allocator.free(initialize_response);
    try editor.lspHandleIncoming(initialize_response);
    try std.testing.expect(std.mem.indexOf(u8, editor.lsp_state.client.outbox.items, "textDocument/didOpen") != null);

    try editor.lspHandleIncoming(
        \\{"jsonrpc":"2.0","method":"textDocument/publishDiagnostics","params":{"uri":"file:///tmp/demo.zig","version":0,"diagnostics":[{"range":{"start":{"line":0,"character":6},"end":{"line":0,"character":11}},"severity":1,"message":"demo diagnostic"}]}}
    );
    editor.setCursor(0);
    try std.testing.expect(try editor.lspNextDiagnostic(true));
    try std.testing.expectEqual(@as(usize, 6), editor.cursor());

    const hover_id = try editor.lspRequestHover();
    const hover_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"contents\":{{\"kind\":\"plaintext\",\"value\":\"i32\"}}}}}}", .{hover_id});
    defer std.testing.allocator.free(hover_response);
    try editor.lspHandleIncoming(hover_response);
    try std.testing.expectEqualStrings("i32", editor.lspHoverText().?);

    const signature_id = try editor.lspRequestSignatureHelp();
    const signature_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"signatures\":[{{\"label\":\"demo(value: i32)\"}}]}}}}", .{signature_id});
    defer std.testing.allocator.free(signature_response);
    try editor.lspHandleIncoming(signature_response);
    try std.testing.expectEqualStrings("demo(value: i32)", editor.lspSignatureText().?);

    const definition_id = try editor.lspRequestDefinition();
    const definition_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"uri\":\"file:///tmp/demo.zig\",\"range\":{{\"start\":{{\"line\":0,\"character\":6}},\"end\":{{\"line\":0,\"character\":11}}}}}}}}", .{definition_id});
    defer std.testing.allocator.free(definition_response);
    try editor.lspHandleIncoming(definition_response);
    try std.testing.expectEqual(@as(usize, 1), editor.lspLocationCount());
    try std.testing.expect(try editor.lspJumpToFirstLocation());

    const references_id = try editor.lspRequestReferences();
    const references_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":[{{\"uri\":\"file:///tmp/demo.zig\",\"range\":{{\"start\":{{\"line\":0,\"character\":6}},\"end\":{{\"line\":0,\"character\":11}}}}}}]}}", .{references_id});
    defer std.testing.allocator.free(references_response);
    try editor.lspHandleIncoming(references_response);
    try std.testing.expectEqual(@as(usize, 1), editor.lspLocationCount());

    const symbols_id = try editor.lspRequestDocumentSymbols();
    const symbols_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":[{{\"name\":\"value\",\"kind\":13,\"range\":{{\"start\":{{\"line\":0,\"character\":6}},\"end\":{{\"line\":0,\"character\":11}}}}}}]}}", .{symbols_id});
    defer std.testing.allocator.free(symbols_response);
    try editor.lspHandleIncoming(symbols_response);
    try std.testing.expectEqual(@as(usize, 1), editor.lspSymbolCount());

    const workspace_symbols_id = try editor.lspRequestWorkspaceSymbols("value");
    const workspace_symbols_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":[{{\"name\":\"value\",\"kind\":13,\"location\":{{\"uri\":\"file:///tmp/demo.zig\",\"range\":{{\"start\":{{\"line\":0,\"character\":6}},\"end\":{{\"line\":0,\"character\":11}}}}}}}}]}}", .{workspace_symbols_id});
    defer std.testing.allocator.free(workspace_symbols_response);
    try editor.lspHandleIncoming(workspace_symbols_response);
    try std.testing.expectEqual(@as(usize, 1), editor.lspSymbolCount());

    editor.setCursor(6);
    const rename_id = try editor.lspRequestRename("renamed");
    const rename_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"changes\":{{\"file:///tmp/demo.zig\":[{{\"range\":{{\"start\":{{\"line\":0,\"character\":6}},\"end\":{{\"line\":0,\"character\":11}}}},\"newText\":\"renamed\"}}]}}}}}}", .{rename_id});
    defer std.testing.allocator.free(rename_response);
    try editor.lspHandleIncoming(rename_response);
    try std.testing.expectEqual(@as(usize, 1), try editor.lspApplyPendingWorkspaceEdit());
    try std.testing.expect(std.mem.indexOf(u8, editor.text(), "renamed") != null);

    const action_id = try editor.lspRequestCodeAction();
    const action_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":[{{\"title\":\"fix\",\"edit\":{{\"changes\":{{\"file:///tmp/demo.zig\":[{{\"range\":{{\"start\":{{\"line\":0,\"character\":6}},\"end\":{{\"line\":0,\"character\":13}}}},\"newText\":\"value\"}}]}}}}}}]}}", .{action_id});
    defer std.testing.allocator.free(action_response);
    try editor.lspHandleIncoming(action_response);
    try std.testing.expectEqual(@as(usize, 1), try editor.lspApplyPendingWorkspaceEdit());
    try std.testing.expect(std.mem.indexOf(u8, editor.text(), "value") != null);

    editor.setCursor(6);
    const completion_id = try editor.lspRequestCompletion();
    const completion_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"isIncomplete\":false,\"items\":[{{\"label\":\"value\",\"detail\":\"const\",\"insertText\":\"value\"}}]}}}}", .{completion_id});
    defer std.testing.allocator.free(completion_response);
    try editor.lspHandleIncoming(completion_response);
    try std.testing.expectEqual(@as(usize, 1), editor.lspCompletionCount());
    try std.testing.expectEqualStrings("value", editor.lspCompletionLabel(0).?);

    const formatting_id = try editor.lspRequestFormatting();
    const formatting_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":[{{\"range\":{{\"start\":{{\"line\":0,\"character\":0}},\"end\":{{\"line\":0,\"character\":0}}}},\"newText\":\"// formatted\\n\"}}]}}", .{formatting_id});
    defer std.testing.allocator.free(formatting_response);
    try editor.lspHandleIncoming(formatting_response);
    try std.testing.expectEqual(@as(usize, 1), try editor.lspApplyPendingWorkspaceEdit());
    try std.testing.expect(std.mem.startsWith(u8, editor.text(), "// formatted\n"));
}

test "extmarks survive native insert delete undo and redo" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("abc def");
    const ns = try editor.extmarkNamespaceCreate("test");
    const id = try editor.extmarkSet(editor.currentBuffer().id, ns, 4, .{});

    editor.setCursor(0);
    _ = try editor.handleKey(.{ .codepoint = 'i' });
    _ = try editor.handleKey(.{ .codepoint = 'X' });
    _ = try editor.handleKey(.escape);
    try std.testing.expectEqual(@as(usize, 5), editor.currentBuffer().extmarks.find(ns, id).?.start);

    try std.testing.expect(try editor.undo());
    try std.testing.expectEqual(@as(usize, 4), editor.currentBuffer().extmarks.find(ns, id).?.start);
    try std.testing.expect(try editor.redo());
    try std.testing.expectEqual(@as(usize, 5), editor.currentBuffer().extmarks.find(ns, id).?.start);

    editor.setCursor(0);
    _ = try editor.handleKey(.{ .codepoint = 'x' });
    try std.testing.expectEqual(@as(usize, 4), editor.currentBuffer().extmarks.find(ns, id).?.start);
}

test "LSP completion response opens native popup and acceptance inserts insertText" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, "/tmp/completion.zig");
    defer editor.deinit();
    try editor.setText("x");
    const initialize_id = try editor.lspBeginDetachedForCurrent();
    const initialize_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"capabilities\":{{}}}}}}", .{initialize_id});
    defer std.testing.allocator.free(initialize_response);
    try editor.lspHandleIncoming(initialize_response);
    const completion_id = try editor.lspRequestCompletion();
    const completion_response = try std.fmt.allocPrint(std.testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":[{{\"label\":\"value\",\"insertText\":\"value()\"}}]}}", .{completion_id});
    defer std.testing.allocator.free(completion_response);
    try editor.lspHandleIncoming(completion_response);
    try std.testing.expect(editor.popup.open);
    try std.testing.expectEqual(@import("plugin_ui.zig").Kind.completion, editor.popup.kind);
    _ = try editor.handleKey(.enter);
    try std.testing.expectEqualStrings("value()x", editor.text());
    try std.testing.expect(!editor.popup.open);
}

test "incremental smart-case search previews, cancels and commits one jump" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("reference compareReference reference");
    for ("/reference") |key| _ = try editor.handleKey(.{ .codepoint = key });
    try std.testing.expectEqual(17, editor.cursor());
    try std.testing.expectEqualStrings("[2/3]", editor.status());
    try std.testing.expectEqual(0, editor.jump_list.items.len);
    _ = try editor.handleKey(.{ .codepoint = 'X' });
    try std.testing.expectEqual(0, editor.cursor());
    _ = try editor.handleKey(.backspace);
    try std.testing.expectEqual(17, editor.cursor());
    _ = try editor.handleKey(.enter);
    try std.testing.expectEqual(17, editor.cursor());
    try std.testing.expectEqual(2, editor.jump_list.items.len);
    for ("?compare") |key| _ = try editor.handleKey(.{ .codepoint = key });
    try std.testing.expectEqual(10, editor.cursor());
    _ = try editor.handleKey(.escape);
    try std.testing.expectEqual(17, editor.cursor());
    try std.testing.expectEqualStrings("reference", editor.activeSearchPattern());
    _ = try editor.handleKey(.ctrl_o);
    try std.testing.expectEqual(0, editor.cursor());
    for ("?reference") |key| _ = try editor.handleKey(.{ .codepoint = key });
    _ = try editor.handleKey(.enter);
    try std.testing.expectEqual(27, editor.cursor());
    _ = try editor.handleKey(.{ .codepoint = 'n' });
    try std.testing.expectEqual(17, editor.cursor());
    _ = try editor.handleKey(.{ .codepoint = 'N' });
    try std.testing.expectEqual(27, editor.cursor());
    try editor.executeEx("noh");
    try std.testing.expectEqualStrings("", editor.activeSearchPattern());
    _ = try editor.handleKey(.{ .codepoint = 'n' });
    try std.testing.expectEqual(17, editor.cursor());
}

test "tree switches preserve hidden changes and never silently quit with another dirty buffer" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, "notes/first.md");
    defer editor.deinit();
    try editor.setText("first");
    for ("A!") |key| _ = try editor.handleKey(.{ .codepoint = key });
    _ = try editor.handleKey(.escape);
    const cursor = editor.cursor();
    try std.testing.expect(try editor.openTreePath("notes/other.md"));
    try std.testing.expectEqualStrings("notes", editor.pinProjectRoot());
    try editor.executeEx("q");
    try std.testing.expect(!editor.quit_requested);
    try editor.executeEx("x");
    try std.testing.expect(!editor.quit_requested);
    try editor.executeEx("b#");
    try std.testing.expectEqualStrings("first!", editor.text());
    try std.testing.expectEqual(cursor, editor.cursor());
    try std.testing.expect(editor.currentBuffer().modified);
    try std.testing.expect(try editor.openTreePath("./notes/first.md"));
    try std.testing.expectEqual(2, editor.buffers.items.len);
    try std.testing.expectEqual(cursor, editor.cursor());
    try std.testing.expect(try editor.undo());
    try std.testing.expectEqualStrings("first", editor.text());
}

test "vertical motion keeps UTF-8 intact in the next paragraph" {
    var editor = try Editor.init(std.testing.allocator, std.testing.io, null);
    defer editor.deinit();
    try editor.setText("ab\n猫x\nab");
    for ("lji!") |key| _ = try editor.handleKey(.{ .codepoint = key });
    try std.testing.expectEqualStrings("ab\n猫!x\nab", editor.text());
}
