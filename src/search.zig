const std = @import("std");

/// Literal search. An uppercase ASCII letter makes the pattern case-sensitive.
pub const Pattern = struct {
    bytes: []const u8,
    exact: bool,

    pub fn init(bytes: []const u8) Pattern {
        for (bytes) |byte| {
            if (std.ascii.isUpper(byte)) return .{ .bytes = bytes, .exact = true };
        }
        return .{ .bytes = bytes, .exact = false };
    }

    pub fn find(self: Pattern, bytes: []const u8, from: usize) ?usize {
        if (self.bytes.len == 0 or from > bytes.len or bytes.len - from < self.bytes.len) return null;
        if (self.exact) return std.mem.indexOfPos(u8, bytes, from, self.bytes);
        return std.ascii.findIgnoreCasePos(bytes, from, self.bytes);
    }

    pub const Match = struct {
        offset: usize,
        ordinal: usize,
        total: usize,
    };

    /// The preview and committed search use the same origin and wrap once.
    pub fn select(self: Pattern, bytes: []const u8, origin: usize, forward: bool) ?Match {
        var first: ?usize = null;
        var last: usize = 0;
        var total: usize = 0;
        var selected: ?usize = null;
        var ordinal: usize = 0;
        var from: usize = 0;
        while (self.find(bytes, from)) |index| {
            if (first == null) first = index;
            last = index;
            total += 1;
            if (if (forward) selected == null and index > origin else index < origin) {
                selected = index;
                ordinal = total;
            }
            from = index + self.bytes.len;
        }
        const start = first orelse return null;
        return .{
            .offset = selected orelse if (forward) start else last,
            .ordinal = if (selected != null) ordinal else if (forward) 1 else total,
            .total = total,
        };
    }
};

test "smart case counts non-overlapping hits and wraps both ways" {
    const bytes = "reference compareReference reference";
    const pattern = Pattern.init("reference");
    try std.testing.expectEqual(Pattern.Match{ .offset = 17, .ordinal = 2, .total = 3 }, pattern.select(bytes, 0, true).?);
    try std.testing.expectEqual(@as(usize, 3), pattern.select(bytes, 0, false).?.ordinal);
    try std.testing.expectEqual(@as(usize, 0), pattern.select(bytes, bytes.len, true).?.offset);
    try std.testing.expectEqual(@as(usize, 1), Pattern.init("Reference").select(bytes, 0, true).?.total);
    try std.testing.expect(Pattern.init("").select(bytes, 0, true) == null);
    try std.testing.expect(Pattern.init("aaa").select("aa", 0, true) == null);
}
