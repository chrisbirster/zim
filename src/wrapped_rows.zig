//! Window-local screen rows. Source offsets always refer to the original buffer.
//! A continuation consumes neither a newline nor a new logical line number.
const std = @import("std");
const hondo = @import("hondo");
const uucode = @import("uucode");

pub const Row = struct {
    line: usize,
    line_start: usize,
    start: usize,
    end: usize,
    last: bool,

    pub fn contains(self: Row, offset: usize) bool {
        return self.start <= offset and (offset < self.end or (self.last and offset == self.end));
    }

    pub fn offsetAt(self: Row, text: []const u8, column: usize) usize {
        return self.start + fit(text[self.start..self.end], column).bytes;
    }

    // Core motions step through code points. If the cursor lands inside a
    // grapheme, keep the block on its lead cell, including at a wrap boundary.
    pub fn columnAt(self: Row, text: []const u8, offset: usize) usize {
        const bytes = text[self.start..self.end];
        var iter = uucode.grapheme.utf8Iterator(bytes);
        var cells: usize = 0;
        while (iter.nextGrapheme()) |glyph| {
            if (self.start + glyph.end > offset) break;
            cells += hondo.cell_grid.graphemeDisplayWidth(bytes[glyph.start..glyph.end]);
        }
        return cells;
    }
};

const Fit = struct { bytes: usize, cells: usize };

fn fit(text: []const u8, width: usize) Fit {
    // Inspect the byte after the boundary too. A combining mark there might
    // belong to the final ASCII character of the prefix.
    const limit = @min(text.len, width);
    var ascii = true;
    for (text[0..@min(text.len, limit + 1)]) |byte| {
        if (!std.ascii.isPrint(byte)) {
            ascii = false;
            break;
        }
    }
    if (ascii) return .{ .bytes = limit, .cells = limit };

    var iter = uucode.grapheme.utf8Iterator(text);
    var cells: usize = 0;
    while (iter.nextGrapheme()) |glyph| {
        const size = hondo.cell_grid.graphemeDisplayWidth(text[glyph.start..glyph.end]);
        if (cells + size > width) return .{ .bytes = glyph.start, .cells = cells };
        cells += size;
    }
    return .{ .bytes = text.len, .cells = cells };
}

pub const Rows = struct {
    text: []const u8,
    width: usize,
    cursor: usize,
    line: usize,
    line_start: usize,
    line_end: usize,
    start: usize,

    pub fn init(text: []const u8, width: usize, cursor: usize, line: usize, start: usize) Rows {
        return .{
            .text = text,
            .width = width,
            .cursor = cursor,
            .line = line,
            .line_start = start,
            .line_end = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len,
            .start = start,
        };
    }

    pub fn next(self: *Rows) ?Row {
        if (self.start > self.text.len or self.width == 0) return null;
        const bytes = self.text[self.start..self.line_end];
        const part = fit(bytes, self.width);
        var end = self.start + part.bytes;
        if (part.bytes == 0 and bytes.len != 0) {
            // A one-cell split cannot display a wide glyph. Still make progress.
            var it = uucode.grapheme.utf8Iterator(bytes);
            end += it.nextGrapheme().?.end;
        }
        // Reserve the insertion cell at an exact-width end of line only while
        // it actually holds the cursor. All other full rows use no extra space.
        const last = end == self.line_end and !(part.cells == self.width and self.cursor == end);
        const row = Row{
            .line = self.line,
            .line_start = self.line_start,
            .start = self.start,
            .end = end,
            .last = last,
        };
        self.start = end;
        if (last) {
            self.line += 1;
            self.start += 1;
            self.line_start = self.start;
            if (self.start <= self.text.len)
                self.line_end = std.mem.indexOfScalarPos(u8, self.text, self.start, '\n') orelse self.text.len;
        }
        return row;
    }
};

test "wrap respects graphemes, mouse columns, newlines, and trailing empty lines" {
    const text = "abe\u{301}界x\n\n";
    var rows = Rows.init(text, 3, 1, 0, 0);
    const first = rows.next().?;
    try std.testing.expectEqualStrings("abe\u{301}", text[first.start..first.end]);
    try std.testing.expectEqual(2, first.columnAt(text, 3));
    try std.testing.expect(!first.contains(first.end));
    const second = rows.next().?;
    try std.testing.expectEqualStrings("界x", text[second.start..second.end]);
    try std.testing.expectEqual(first.end, second.offsetAt(text, 1));
    try std.testing.expectEqual(first.end + "界".len, second.offsetAt(text, 2));
    try std.testing.expectEqual(1, rows.next().?.line);
    try std.testing.expectEqual(2, rows.next().?.line);
    try std.testing.expect(rows.next() == null);
}

test "wrap keeps emoji clusters whole, including inside a one-cell viewport" {
    const text = "a👩🏽‍🚀b";
    var rows = Rows.init(text, 2, 0, 0, 0);
    try std.testing.expectEqual(1, rows.next().?.end);
    const emoji = rows.next().?;
    try std.testing.expectEqualStrings("👩🏽‍🚀", text[emoji.start..emoji.end]);
    try std.testing.expectEqual(0, emoji.columnAt(text, "a👩🏽".len));
    var narrow = Rows.init(text, 1, 0, 0, 0);
    _ = narrow.next();
    try std.testing.expectEqual(emoji.end, narrow.next().?.end);
    try std.testing.expectEqual(text.len, narrow.next().?.end);
    try std.testing.expect(narrow.next() == null);
}
