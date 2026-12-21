const std = @import("std");
const Allocator = std.mem.Allocator;
const sep = std.fs.path.sep;

/// A snapshot for one tree root. The branch and all map keys borrow the same
/// NUL-delimited Git output. Looking up a row never runs a process.
pub const GitStatus = struct {
    pub const State = enum { clean, ignored, untracked, modified };

    branch: []const u8 = "",
    output: []u8 = &.{},
    root_state: State = .clean,
    paths: std.StringHashMapUnmanaged(State) = .empty,

    pub fn deinit(self: *GitStatus, allocator: Allocator) void {
        self.paths.deinit(allocator);
        allocator.free(self.output);
        self.* = .{};
    }

    /// Only called on tree refresh. Missing Git, a non-repository, or a slow
    /// or oversized response should never prevent browsing the filesystem.
    pub fn refresh(self: *GitStatus, allocator: Allocator, io: std.Io, root: []const u8) void {
        self.deinit(allocator);
        const timeout: std.Io.Timeout = .{ .deadline = .fromNow(io, .{
            .clock = .awake,
            .raw = .fromMilliseconds(500),
        }) };

        // Porcelain paths are relative to the worktree, even with -C and a
        // pathspec. Drop the prefix when opening a subdirectory as a project.
        const prefix = readGit(allocator, io, &.{
            "git", "--no-optional-locks", "-C", root, "rev-parse", "--show-prefix",
        }, 4096, timeout) orelse return;
        defer allocator.free(prefix);
        self.output = readGit(allocator, io, &.{
            "git",
            "--no-optional-locks",
            "--no-lazy-fetch",
            "-c",
            "core.fsmonitor=false",
            "-C",
            root,
            "status",
            "--porcelain=v2",
            "-z",
            "--branch",
            "--no-ahead-behind",
            "--no-renames",
            "--ignore-submodules=all",
            "--ignored=matching",
            "--untracked-files=normal",
            "--",
            ".",
        }, 256 * 1024, timeout) orelse return;
        self.parse(allocator, std.mem.trimEnd(u8, prefix, "\r\n")) catch self.deinit(allocator);
    }

    fn readGit(allocator: Allocator, io: std.Io, argv: []const []const u8, limit: usize, timeout: std.Io.Timeout) ?[]u8 {
        const result = std.process.run(allocator, io, .{
            .argv = argv,
            .timeout = timeout,
            .stdout_limit = .limited(limit),
            .stderr_limit = .limited(8192),
        }) catch return null;
        defer allocator.free(result.stderr);
        if (result.term == .exited and result.term.exited == 0) return result.stdout;
        allocator.free(result.stdout);
        return null;
    }

    fn parse(self: *GitStatus, allocator: Allocator, prefix: []const u8) !void {
        var records = std.mem.tokenizeScalar(u8, self.output, 0);
        while (records.next()) |record| {
            const head = "# branch.head ";
            if (std.mem.startsWith(u8, record, head)) {
                self.branch = record[head.len..];
                continue;
            }
            const state: State = switch (record[0]) {
                '1', 'u' => .modified,
                '?' => .untracked,
                '!' => .ignored,
                else => continue,
            };
            // Porcelain v2 uses eight fixed fields for ordinary changes and
            // ten for unmerged paths. Preserve every byte of the filename.
            var fields: usize = switch (record[0]) {
                '1' => 8,
                'u' => 10,
                else => 1,
            };
            var path = record;
            while (fields > 0) : (fields -= 1) {
                const pos = std.mem.indexOfScalar(u8, path, ' ') orelse break;
                path = path[pos + 1 ..];
            }
            if (fields != 0 or path.len == 0 or path.len > std.fs.max_path_bytes) continue;
            if (!std.mem.startsWith(u8, path, prefix)) continue;
            // Git can collapse an entirely untracked tree into the root itself.
            if (path.len == prefix.len) {
                self.root_state = state;
                continue;
            }
            path = path[prefix.len..];
            if (sep != '/') std.mem.replaceScalar(u8, @constCast(path), '/', sep);
            // Keep the trailing separator as a distinct key for collapsed
            // directories. Aggregate changes must not mark clean siblings.
            if (path[path.len - 1] == sep) {
                try self.paths.put(allocator, path, state);
                path = path[0 .. path.len - 1];
            }
            try self.paths.put(allocator, path, state);
            if (state == .ignored) continue;
            while (std.mem.lastIndexOfScalar(u8, path, sep)) |i| {
                path = path[0..i];
                const entry = try self.paths.getOrPut(allocator, path);
                if (entry.found_existing and (entry.value_ptr.* == .modified or entry.value_ptr.* == state)) break;
                entry.value_ptr.* = state;
            }
        }
    }

    pub fn lookup(self: *const GitStatus, relative_path: []const u8) State {
        if (self.paths.get(relative_path)) |state| return state;
        var path = relative_path;
        while (std.mem.lastIndexOfScalar(u8, path, sep)) |i| {
            if (self.paths.get(path[0 .. i + 1])) |state| return state;
            path = path[0..i];
        }
        return self.root_state;
    }
};

test "git tree snapshot handles subdirectories, collapsed folders and unusual names" {
    const allocator = std.testing.allocator;
    var status: GitStatus = .{};
    defer status.deinit(allocator);
    status.output = try allocator.dupe(u8, "# branch.head topic/demo\x00# branch.upstream origin/topic/demo\x00" ++
        "1 .M N... 100644 100644 100644 abc abc sub/src/file name.zig\x00" ++
        "u UU N... 100644 100644 100644 100644 abc abc abc sub/conflict\x00" ++
        "? sub/src/new.zig\x00? sub/new folder/\x00! sub/cache/\x00! sub/src/generated\x00? outside\x00");
    try status.parse(allocator, "sub/");
    try std.testing.expectEqualStrings("topic/demo", status.branch);
    try std.testing.expectEqual(.modified, status.lookup("src" ++ std.fs.path.sep_str ++ "file name.zig"));
    try std.testing.expectEqual(.modified, status.lookup("conflict"));
    try std.testing.expectEqual(.modified, status.lookup("src"));
    try std.testing.expectEqual(.clean, status.lookup("src" ++ std.fs.path.sep_str ++ "untouched"));
    try std.testing.expectEqual(.untracked, status.lookup("new folder" ++ std.fs.path.sep_str ++ "item"));
    try std.testing.expectEqual(.ignored, status.lookup("cache"));
    try std.testing.expectEqual(.ignored, status.lookup("cache" ++ std.fs.path.sep_str ++ "file"));
    try std.testing.expectEqual(.clean, status.lookup("outside"));
}

test "git tree snapshot drops stale data if the project disappears" {
    const allocator = std.testing.allocator;
    var status: GitStatus = .{};
    defer status.deinit(allocator);
    status.output = try allocator.dupe(u8, "# branch.head main\x00? new\x00");
    try status.parse(allocator, "");
    status.refresh(allocator, std.testing.io, "missing-project-for-zim-git-test");
    try std.testing.expectEqualStrings("", status.branch);
    try std.testing.expectEqual(.clean, status.lookup("new"));
}

test "git tree handles a collapsed project root with ignored children" {
    const allocator = std.testing.allocator;
    var status: GitStatus = .{};
    defer status.deinit(allocator);
    status.output = try allocator.dupe(u8, "? sub/\x00! sub/cache/\x00");
    try status.parse(allocator, "sub/");
    try std.testing.expectEqual(.untracked, status.lookup("new file"));
    try std.testing.expectEqual(.ignored, status.lookup("cache"));
}
