//! Source-only fallback for named JavaScript functions and one direct named
//! import. Never resolve packages, run code, infer types or walk the project.
const std = @import("std");
const eql = std.mem.eql;
const Editor = @import("editor.zig").Editor;
const max_bytes = 1024 * 1024;

fn isIdentifier(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '$';
}

// Return slices of the source so that definition locations are byte offsets.
// Keep strings atomic and skip comments, including multiline block comments.
const Tokens = struct {
    rest: []const u8,

    fn next(self: *Tokens) []const u8 {
        while (self.rest.len != 0) {
            const s = self.rest;
            var end: usize = 1;
            if (std.mem.startsWith(u8, s, "//")) {
                self.rest = s[std.mem.indexOfScalar(u8, s, '\n') orelse s.len ..];
                continue;
            }
            if (std.mem.startsWith(u8, s, "/*")) {
                const close = std.mem.indexOf(u8, s[2..], "*/") orelse return "";
                self.rest = s[close + 4 ..];
                continue;
            }
            if (std.ascii.isWhitespace(s[0])) {
                self.rest = s[1..];
                continue;
            }
            if (s[0] == '"' or s[0] == '\'' or s[0] == '`') {
                while (end < s.len and s[end] != s[0]) : (end += 1) {
                    if (s[end] == '\\') end += 1;
                }
                if (end >= s.len) return "";
                end += 1;
            } else if (isIdentifier(s[0])) {
                while (end < s.len and isIdentifier(s[end])) end += 1;
            }
            self.rest = s[end..];
            return s[0..end];
        }
        return "";
    }
};

fn symbolAt(source: []const u8, cursor: usize) ?[]const u8 {
    if (cursor >= source.len or !isIdentifier(source[cursor])) return null;
    var tokens = Tokens{ .rest = source };
    var property = false;
    while (true) {
        const token = tokens.next();
        if (token.len == 0) return null;
        const end = source.len - tokens.rest.len;
        if (end > cursor) {
            if (property or end - token.len > cursor or !isIdentifier(token[0])) return null;
            return token;
        }
        property = eql(u8, token, ".");
    }
}

const Import = struct { name: []const u8, file: []const u8 };
const Definition = struct { offset: usize, signature: []const u8 };

fn namedImport(tail: Tokens, symbol: []const u8) ?Import {
    var tokens = tail;
    if (!eql(u8, tokens.next(), "{")) return null;
    var match: ?[]const u8 = null;
    while (true) {
        const name = tokens.next();
        if (eql(u8, name, "}")) break;
        if (name.len == 0 or !isIdentifier(name[0])) return null;
        var local = name;
        var sep = tokens.next();
        if (eql(u8, sep, "as")) {
            local = tokens.next();
            sep = tokens.next();
        }
        if (eql(u8, local, symbol)) match = name;
        if (eql(u8, sep, "}")) break;
        if (!eql(u8, sep, ",")) return null;
    }
    if (match == null or !eql(u8, tokens.next(), "from")) return null;
    const spec = tokens.next();
    if (spec.len < 5 or (spec[0] != '"' and spec[0] != '\'') or !eql(u8, spec[1..3], "./")) return null;
    const file = spec[3 .. spec.len - 1];
    if (file.len > 255 or !isJs(file)) return null;
    for (file) |c| if (!isIdentifier(c) and c != '-' and c != '.') return null;
    return .{ .name = match.?, .file = file };
}

fn isJs(path: []const u8) bool {
    const ext = std.fs.path.extension(path);
    return eql(u8, ext, ".js") or eql(u8, ext, ".mjs");
}

const Result = union(enum) { definition: Definition, imported: Import };

fn find(source: []const u8, symbol: []const u8, require_export: bool) ?Result {
    if (source.len > max_bytes) return null;
    var tokens = Tokens{ .rest = source };
    var depth: usize = 0;
    while (true) {
        const token = tokens.next();
        if (token.len == 0) return null;
        if (eql(u8, token, "{")) depth += 1;
        if (eql(u8, token, "}")) depth -|= 1;
        if (depth != 0) continue;
        if (!require_export and eql(u8, token, "import")) {
            if (namedImport(tokens, symbol)) |imp| return .{ .imported = imp };
        }
        var look = tokens;
        var keyword = token;
        if (eql(u8, keyword, "export")) keyword = look.next() else if (require_export) continue;
        const start = source.len - look.rest.len - keyword.len;
        if (eql(u8, keyword, "async")) keyword = look.next();
        if (!eql(u8, keyword, "function") or !eql(u8, look.next(), symbol)) continue;
        const offset = source.len - look.rest.len - symbol.len;
        if (!eql(u8, look.next(), "(")) continue;
        // Restrict the fallback to short, single-line signature lists.
        const end = std.mem.indexOfScalar(u8, look.rest, ')') orelse return null;
        const signature = source[start .. source.len - look.rest.len + end + 1];
        if (signature.len > 256) return null;
        for (signature) |c| if (!std.ascii.isPrint(c)) return null;
        if (std.mem.indexOfAny(u8, look.rest[0..end], "({") != null) return null;
        return .{ .definition = .{ .offset = offset, .signature = signature } };
    }
}

fn show(editor: anytype, def: Definition, hover: bool, path: ?[]const u8) !bool {
    if (hover) {
        try editor.popup.show(.hover, "JavaScript", &.{def.signature});
    } else {
        if (path) |target| {
            const opened = editor.openTreePath(target) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => return false,
            };
            if (!opened) return false;
        }
        editor.setCursor(def.offset);
    }
    return true;
}

fn insideProject(io: std.Io, dir: std.Io.Dir, root: []const u8) bool {
    var a: [std.fs.max_path_bytes]u8 = undefined;
    var b: [std.fs.max_path_bytes]u8 = undefined;
    const project = a[0 .. std.Io.Dir.cwd().realPathFile(io, root, &a) catch return false];
    const parent = b[0 .. dir.realPath(io, &b) catch return false];
    return project.len > 0 and std.mem.startsWith(u8, parent, project) and
        (parent.len == project.len or std.fs.path.isSep(project[project.len - 1]) or std.fs.path.isSep(parent[project.len]));
}

pub fn navigate(editor: anytype, hover: bool) !bool {
    const current = editor.currentPath() orelse return false;
    const source = editor.text();
    if (!isJs(current) or source.len > max_bytes) return false;
    const symbol = symbolAt(source, editor.cursor()) orelse return false;
    const result = find(source, symbol, false) orelse return false;
    if (result == .definition) return show(editor, result.definition, hover, null);

    const imp = result.imported;
    const parent = std.fs.path.dirname(current) orelse ".";
    const path = try std.fs.path.join(editor.allocator, &.{ parent, imp.file });
    defer editor.allocator.free(path);
    const dir = std.Io.Dir.cwd().openDir(editor.io, parent, .{}) catch return false;
    defer dir.close(editor.io);
    if (!insideProject(editor.io, dir, editor.pinProjectRoot())) return false;
    for (editor.buffers.items) |*buf| {
        const other = buf.path orelse continue;
        if (!eql(u8, Editor.withoutDot(path), Editor.withoutDot(other))) continue;
        const target = find(buf.text.items, imp.name, true) orelse return false;
        return show(editor, target.definition, hover, other);
    }

    // Opening an editor buffer also loads its undo sidecar. Decline a
    // link or special file in either slot before following a source import.
    if (!hover) {
        var buf: [255 + ".zimundo".len]u8 = undefined;
        const undo = try std.fmt.bufPrint(&buf, "{s}.zimundo", .{imp.file});
        if (dir.statFile(editor.io, undo, .{ .follow_symlinks = false })) |info| {
            if (info.kind != .file) return false;
        } else |err| if (err != error.FileNotFound) return false;
    }
    const stat = dir.statFile(editor.io, imp.file, .{ .follow_symlinks = false }) catch return false;
    if (stat.kind != .file or stat.size > max_bytes) return false;
    var file = dir.openFile(editor.io, imp.file, .{ .follow_symlinks = false }) catch return false;
    defer file.close(editor.io);
    // Zig 0.16 opens Windows no-follow handles asynchronously but reports
    // them as synchronous. Use the reader that waits for pending I/O.
    if (@import("builtin").os.tag == .windows) file.flags.nonblocking = true;
    var reader = file.reader(editor.io, &.{});
    const bytes = reader.interface.allocRemaining(editor.allocator, .limited(max_bytes)) catch return false;
    defer editor.allocator.free(bytes);
    const target = find(bytes, imp.name, true) orelse return false;
    return show(editor, target.definition, hover, path);
}

test "JavaScript hover ignores comments, strings and property calls" {
    const source =
        \\/* function drawMenu(wrong) {} */
        \\const text = "function drawMenu(fake) {}";
        \\function drawMenu() {}
        \\menu.drawMenu();
        \\drawMenu();
    ;
    try std.testing.expect(symbolAt(source, std.mem.indexOf(u8, source, "drawMenu").?) == null);
    try std.testing.expect(symbolAt(source, std.mem.indexOf(u8, source, "drawMenu(fake)").?) == null);
    try std.testing.expect(symbolAt(source, std.mem.indexOf(u8, source, "menu.drawMenu").? + 6) == null);
    const symbol = symbolAt(source, std.mem.lastIndexOf(u8, source, "drawMenu").? + 3).?;
    const def = find(source, symbol, false).?.definition;
    try std.testing.expectEqualStrings("function drawMenu()", def.signature);
    try std.testing.expectEqual(std.mem.indexOf(u8, source, "drawMenu()").?, def.offset);
    try std.testing.expect(find(source, symbol, true) == null);
}

test "JavaScript navigation rejects package imports, paths and re-exports" {
    for ([_][]const u8{
        "import { f } from 'lib.js';",
        "import { f } from '../lib.js';",
        "import { f } from './dir/lib.js';",
        "import { f } from './dir\\lib.js';",
        "import { f } from './foo.json';",
        "import { f } from './foo.js",
        "import { f as g } from './lib.js';",
        "export { f } from './lib.js';",
    }) |source| try std.testing.expect(find(source, "f", false) == null);
    const imp = find("import { save, load as f } from './lib.js';", "f", false).?.imported;
    try std.testing.expectEqualStrings("load", imp.name);
    try std.testing.expectEqualStrings("lib.js", imp.file);
}

test "JavaScript import hover keeps current buffer and definition prefers live text" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const host = try std.fs.path.join(allocator, &.{ root, "host.js" });
    defer allocator.free(host);
    const scores = try std.fs.path.join(allocator, &.{ root, "scores.js" });
    defer allocator.free(scores);
    const disk = "const key = 'score';\nexport function loadBest(storage) { return 0; }";
    try tmp.dir.writeFile(io, .{ .sub_path = "scores.js", .data = disk });
    var editor = try Editor.init(allocator, io, host);
    defer editor.deinit();
    const source = "import { loadBest, saveBest } from './scores.js';\nloadBest(local);";
    try editor.setText(source);
    const start = std.mem.lastIndexOf(u8, source, "loadBest").? + 2;
    editor.setCursor(start);
    _ = try editor.handleKey(.{ .codepoint = 'K' });
    try std.testing.expectEqual(.hover, editor.popup.kind);
    try std.testing.expectEqualStrings("function loadBest(storage)", editor.popup.selectedLabel().?);
    try std.testing.expectEqual(start, editor.cursor());
    try std.testing.expectEqual(@as(usize, 1), editor.buffers.items.len);
    _ = try editor.handleKey(.escape);
    try std.testing.expect(!editor.popup.open);
    for ("gd") |key| _ = try editor.handleKey(.{ .codepoint = key });
    try std.testing.expectEqualStrings(scores, editor.currentPath().?);
    try std.testing.expectEqual(std.mem.indexOf(u8, disk, "loadBest").?, editor.cursor());
    const live = "export function loadBest(store, key) {}";
    try editor.setText(live);
    editor.currentBuffer().markChanged();
    _ = try editor.handleKey(.ctrl_o);
    try std.testing.expectEqualStrings(host, editor.currentPath().?);
    try std.testing.expectEqual(start, editor.cursor());
    try std.testing.expect(try navigate(&editor, true));
    try std.testing.expectEqualStrings("function loadBest(store, key)", editor.popup.selectedLabel().?);
    for ("gd") |key| _ = try editor.handleKey(.{ .codepoint = key });
    try std.testing.expect(!editor.popup.open);
    try std.testing.expectEqual(std.mem.indexOf(u8, live, "loadBest").?, editor.cursor());
    try std.testing.expect(editor.currentBuffer().modified);
}

test "JavaScript navigation does not open symlinks outside the project" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "project");
    try tmp.dir.writeFile(io, .{ .sub_path = "outside.js", .data = "export function f() {}" });
    try tmp.dir.symLink(io, "../outside.js", "project/linked.js", .{});
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const host = try std.fs.path.join(allocator, &.{ root, "project", "host.js" });
    defer allocator.free(host);
    var editor = try Editor.init(allocator, io, host);
    defer editor.deinit();
    const source = "import { f } from './linked.js'; f()";
    try editor.setText(source);
    editor.setCursor(source.len - 3);
    try std.testing.expect(!try navigate(&editor, true));
    try std.testing.expect(!try navigate(&editor, false));

    try tmp.dir.deleteFile(io, "project/linked.js");
    try tmp.dir.writeFile(io, .{ .sub_path = "project/linked.js", .data = "export function f() {}" });
    try tmp.dir.symLink(io, "../outside.js", "project/linked.js.zimundo", .{});
    try std.testing.expect(!try navigate(&editor, false));
    try std.testing.expectEqual(@as(usize, 1), editor.buffers.items.len);
}
