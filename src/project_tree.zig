const std = @import("std");
const GitStatus = @import("git_status.zig").GitStatus;
const Dir = std.Io.Dir;
const path = std.fs.path;
const Tree = @This();

const max_entries = 2048;

pub const Entry = struct {
    relative: []const u8,
    is_dir: bool,
    depth: usize,

    fn less(_: void, a: Entry, b: Entry) bool {
        if (a.is_dir != b.is_dir) return a.is_dir;
        return std.mem.lessThan(u8, a.relative, b.relative);
    }
};

allocator: std.mem.Allocator,
io: std.Io,
root: []const u8,
git: GitStatus = .{},
entries: std.ArrayList(Entry) = .empty,
expanded: std.StringHashMapUnmanaged(void) = .empty,
/// Row zero is the project root. Initially select the first child, if any.
row: usize = 1,
scroll: usize = 0,
show_hidden: bool = false,
hidden_count: usize = 0,

pub fn init(allocator: std.mem.Allocator, io: std.Io, root: []const u8) !Tree {
    return .{ .allocator = allocator, .io = io, .root = try allocator.dupe(u8, root) };
}

pub fn deinit(self: *Tree) void {
    self.allocator.free(self.root);
    self.git.deinit(self.allocator);
    self.clear(&self.entries);
    var keys = self.expanded.keyIterator();
    while (keys.next()) |key| self.allocator.free(key.*);
    self.expanded.deinit(self.allocator);
    self.* = undefined;
}

fn clear(self: *Tree, entries: *std.ArrayList(Entry)) void {
    for (entries.items) |entry| self.allocator.free(entry.relative);
    entries.deinit(self.allocator);
}

pub fn selected(self: *const Tree) ?Entry {
    if (self.row == 0 or self.row > self.entries.items.len) return null;
    return self.entries.items[self.row - 1];
}

fn withoutCurrentDir(value: []const u8) []const u8 {
    return if (value.len >= 2 and value[0] == '.' and path.isSep(value[1])) value[2..] else value;
}

pub fn relativePath(self: *const Tree, file: []const u8) ?[]const u8 {
    // The editor strips an initial ./ from paths before reusing an open
    // buffer. Match that spelling too, including for 'zim ./project/'.
    const root = withoutCurrentDir(self.root);
    const full = withoutCurrentDir(file);
    if (root.len == 0 or std.mem.eql(u8, root, ".")) return if (path.isAbsolute(full)) null else full;
    if (!std.mem.startsWith(u8, full, root)) return null;
    const rest = full[root.len..];
    if (rest.len == 0) return null;
    if (path.isSep(root[root.len - 1])) return rest;
    return if (path.isSep(rest[0])) rest[1..] else null;
}

pub fn filePath(self: *const Tree, relative: []const u8) ![]u8 {
    if (std.mem.eql(u8, self.root, ".")) return self.allocator.dupe(u8, relative);
    return path.join(self.allocator, &.{ self.root, relative });
}

fn expand(self: *Tree, relative: []const u8) !void {
    if (self.expanded.contains(relative)) return;
    const copy = try self.allocator.dupe(u8, relative);
    errdefer self.allocator.free(copy);
    try self.expanded.put(self.allocator, copy, {});
}

pub fn right(self: *Tree) !void {
    const entry = self.selected() orelse {
        self.row = @min(1, self.entries.items.len);
        return;
    };
    if (!entry.is_dir) return;
    if (!self.expanded.contains(entry.relative)) {
        try self.expand(entry.relative);
        try self.reload(null);
    } else if (self.row < self.entries.items.len and self.entries.items[self.row].depth > entry.depth) {
        self.row += 1;
    }
}

pub fn left(self: *Tree) !void {
    const entry = self.selected() orelse return;
    if (self.expanded.fetchRemove(entry.relative)) |removed| {
        self.allocator.free(removed.key);
        try self.reload(null);
        return;
    }
    while (self.row > 0) {
        self.row -= 1;
        if (self.selected()) |parent| if (parent.depth < entry.depth) break;
    }
}

/// A Git snapshot lasts across ordinary navigation. Refresh on mount, explicit
/// refresh, returning to the tree, or after creating an entry.
pub fn refresh(self: *Tree, active_file: ?[]const u8) !void {
    self.git.refresh(self.allocator, self.io, self.root);
    const reveal = if (active_file) |file| self.relativePath(file) else null;
    if (reveal) |relative| {
        try self.revealParents(relative);
    }
    try self.reload(reveal);
}

fn revealParents(self: *Tree, relative: []const u8) !void {
    var item = relative;
    while (item.len != 0) {
        if (std.mem.startsWith(u8, path.basename(item), ".") or self.git.lookup(item) == .ignored) self.show_hidden = true;
        item = path.dirname(item) orelse break;
        if (item.len == 0 or path.isAbsolute(item) or std.mem.eql(u8, item, "..")) break;
        try self.expand(item);
    }
}

/// Only enumerate expanded directories. Splice sorted siblings immediately
/// after the parent so j/k follow the exact visible order. Keep old paths
/// alive until the desired selection has been located in the new snapshot.
pub fn reload(self: *Tree, reveal: ?[]const u8) !void {
    var entries: std.ArrayList(Entry) = .empty;
    errdefer self.clear(&entries);
    var hidden: usize = 0;
    const root = try Dir.cwd().openDir(self.io, self.root, .{ .iterate = true });
    defer root.close(self.io);
    try self.readChildren(root, "", 0, &entries, &hidden);
    var index: usize = 0;
    while (index < entries.items.len and entries.items.len < max_entries) : (index += 1) {
        const entry = entries.items[index];
        if (!entry.is_dir or !self.expanded.contains(entry.relative)) continue;
        const dir = root.openDir(self.io, entry.relative, .{ .iterate = true, .follow_symlinks = false }) catch continue;
        defer dir.close(self.io);
        const old_len = entries.items.len;
        try self.readChildren(dir, entry.relative, entry.depth + 1, &entries, &hidden);
        std.mem.rotate(Entry, entries.items[index + 1 ..], old_len - index - 1);
    }

    const wanted = reveal orelse if (self.selected()) |entry| entry.relative else null;
    self.row = @min(self.row, entries.items.len);
    if (wanted) |relative| {
        for (entries.items, 1..) |entry, row| {
            if (std.mem.eql(u8, entry.relative, relative)) {
                self.row = row;
                break;
            }
        }
    }
    self.clear(&self.entries);
    self.entries = entries;
    self.hidden_count = hidden;
}

fn readChildren(self: *Tree, dir: Dir, parent: []const u8, depth: usize, entries: *std.ArrayList(Entry), hidden: *usize) !void {
    const first = entries.items.len;
    var iterator = dir.iterate();
    while (entries.items.len < max_entries) {
        const item = (try iterator.next(self.io)) orelse break;
        if (item.kind != .directory and item.kind != .file) continue;
        if (!displayableName(item.name)) continue;
        const relative = try path.join(self.allocator, &.{ parent, item.name });
        errdefer self.allocator.free(relative);
        if (!self.show_hidden and (item.name[0] == '.' or std.mem.endsWith(u8, item.name, ".zimundo") or self.git.lookup(relative) == .ignored)) {
            self.allocator.free(relative);
            hidden.* += 1;
            continue;
        }
        try entries.append(self.allocator, .{ .relative = relative, .is_dir = item.kind == .directory, .depth = depth });
    }
    std.mem.sort(Entry, entries.items[first..], {}, Entry.less);
}

fn displayableName(name: []const u8) bool {
    for (name) |byte| if (std.ascii.isControl(byte)) return false;
    return std.unicode.utf8ValidateSlice(name);
}

pub fn creationParent(self: *const Tree) []const u8 {
    const entry = self.selected() orelse return "";
    return if (entry.is_dir) entry.relative else path.dirname(entry.relative) orelse "";
}

/// The prompt accepts one new name. A trailing slash requests a directory.
/// Open every selected ancestor without following symlinks, including if a
/// directory was replaced between displaying the tree and pressing Enter.
pub fn add(self: *Tree, input: []const u8) !?[]u8 {
    const is_dir = std.mem.endsWith(u8, input, "/");
    const name = input[0 .. input.len - @as(usize, @intFromBool(is_dir))];
    if (!displayableName(name) or std.mem.trim(u8, name, " ").len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or
        std.mem.indexOfAny(u8, name, "/\\:") != null) return error.InvalidName;

    const parent = self.creationParent();
    const relative = try path.join(self.allocator, &.{ parent, name });
    defer self.allocator.free(relative);
    const target = try self.filePath(relative);
    errdefer self.allocator.free(target);

    var dir = try Dir.cwd().openDir(self.io, self.root, .{});
    defer dir.close(self.io);
    var components = std.mem.tokenizeScalar(u8, parent, path.sep);
    while (components.next()) |part| {
        const next = try dir.openDir(self.io, part, .{ .follow_symlinks = false });
        dir.close(self.io);
        dir = next;
    }
    if (is_dir) {
        try dir.createDir(self.io, name, .default_dir);
    } else {
        const file = try dir.createFile(self.io, name, .{ .exclusive = true, .truncate = false });
        file.close(self.io);
    }
    try self.refresh(target);
    if (!is_dir) return target;
    self.allocator.free(target);
    return null;
}

test "tree sorts visible siblings, expands only selected directories and restores selection" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "web", .default_dir);
    try tmp.dir.createDir(io, "src", .default_dir);
    try tmp.dir.createDir(io, ".config", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "web/z.js", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "web/a.js", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "app.txt", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "built.wasm", .data = "" });
    var root: [Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &root);
    var tree = try init(std.testing.allocator, io, root[0..len]);
    defer tree.deinit();
    try tree.git.paths.put(tree.allocator, "built.wasm", .ignored);
    try tree.reload(null);
    try std.testing.expectEqual(3, tree.entries.items.len);
    try std.testing.expectEqual(2, tree.hidden_count);
    try std.testing.expectEqualStrings("src", tree.selected().?.relative);
    tree.row = 2;
    try tree.right();
    try std.testing.expectEqual(5, tree.entries.items.len);
    try tree.right();
    const child = "web" ++ path.sep_str ++ "a.js";
    try std.testing.expectEqualStrings(child, tree.selected().?.relative);
    tree.show_hidden = true;
    try tree.reload(null);
    try std.testing.expectEqual(7, tree.entries.items.len);
    try std.testing.expectEqualStrings(child, tree.selected().?.relative);
    try tree.left();
    try std.testing.expectEqualStrings("web", tree.selected().?.relative);
    try tree.left();
    try std.testing.expectEqual(5, tree.entries.items.len);
    try tree.left();
    try std.testing.expect(tree.selected() == null);
    const target = try tree.filePath(child);
    defer tree.allocator.free(target);
    try tree.refresh(target);
    try std.testing.expectEqualStrings(child, tree.selected().?.relative);
}

test "empty project can create a dated note, directory and nested file without overwriting" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root: [Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &root);
    var tree = try init(std.testing.allocator, io, root[0..len]);
    defer tree.deinit();
    try tree.reload(null);
    try std.testing.expect(tree.selected() == null);
    const note = (try tree.add("20261221.md")).?;
    defer tree.allocator.free(note);
    try std.testing.expectEqualStrings("20261221.md", tree.selected().?.relative);
    try tmp.dir.writeFile(io, .{ .sub_path = "20261221.md", .data = "preserved" });
    try std.testing.expectError(error.PathAlreadyExists, tree.add("20261221.md"));
    var bytes: [32]u8 = undefined;
    try std.testing.expectEqualStrings("preserved", try tmp.dir.readFile(io, "20261221.md", &bytes));
    for ([_][]const u8{ "", "/", ".", "../", "../escape", "a/b", "a\\b", "/abs", "C:abs", "a//", "ctrl\n", "\xff" }) |name| {
        try std.testing.expectError(error.InvalidName, tree.add(name));
    }
    try std.testing.expect(try tree.add("web/") == null);
    try std.testing.expect(tree.selected().?.is_dir);
    const runtime = (try tree.add("runtime.js")).?;
    defer tree.allocator.free(runtime);
    try std.testing.expectEqualStrings("web" ++ path.sep_str ++ "runtime.js", tree.selected().?.relative);
    _ = try tmp.dir.statFile(io, "web/runtime.js", .{});
    const hidden = (try tree.add(".hidden")).?;
    defer tree.allocator.free(hidden);
    try std.testing.expect(tree.show_hidden);
    try std.testing.expectEqualStrings("web" ++ path.sep_str ++ ".hidden", tree.selected().?.relative);
}

test "creation does not follow a selected directory replaced by a symlink" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "web", .default_dir);
    var root: [Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &root);
    var tree = try init(std.testing.allocator, io, root[0..len]);
    defer tree.deinit();
    try tree.reload(null);
    try tmp.dir.deleteDir(io, "web");
    try tmp.dir.symLink(io, ".", "web", .{ .is_directory = true });
    if (tree.add("runtime.js")) |result| {
        if (result) |created| tree.allocator.free(created);
        return error.TestUnexpectedResult;
    } else |_| {}
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "runtime.js", .{}));
}

test "tree path matching accepts editor dot-prefix normalization and rejects unrelated directories" {
    var tree = try init(std.testing.allocator, std.testing.io, "./project/");
    defer tree.deinit();
    try std.testing.expectEqualStrings("note.md", tree.relativePath("project/note.md").?);
    try std.testing.expectEqualStrings("note.md", tree.relativePath("./project/note.md").?);
    try std.testing.expect(tree.relativePath("project-other/note.md") == null);
}
