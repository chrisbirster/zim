//! Lexical colors for common files without a registered Tree-sitter grammar.
//! Captures use the same byte coordinates and theme groups as the language service.
const std = @import("std");
const language = @import("language");
const mem = std.mem;

pub const Format = enum { markdown, html, javascript, json };

pub fn forExtension(ext: []const u8) ?Format {
    if (std.ascii.eqlIgnoreCase(ext, "md") or std.ascii.eqlIgnoreCase(ext, "markdown")) return .markdown;
    if (std.ascii.eqlIgnoreCase(ext, "html") or std.ascii.eqlIgnoreCase(ext, "htm")) return .html;
    if (std.ascii.eqlIgnoreCase(ext, "js") or std.ascii.eqlIgnoreCase(ext, "mjs") or std.ascii.eqlIgnoreCase(ext, "cjs")) return .javascript;
    if (std.ascii.eqlIgnoreCase(ext, "json")) return .json;
    return null;
}

pub fn scan(allocator: mem.Allocator, format: Format, text: []const u8) !language.HighlightList {
    var scanner = Scanner{ .allocator = allocator, .text = text };
    errdefer {
        for (scanner.spans.items) |span| allocator.free(span.capture);
        scanner.spans.deinit(allocator);
    }
    switch (format) {
        .markdown => try scanner.markdown(),
        .html => try scanner.html(),
        .javascript, .json => try scanner.script(0, text.len, format == .json),
    }
    return .{ .allocator = allocator, .items = try scanner.spans.toOwnedSlice(allocator) };
}

// Each capture is owned by HighlightList. Bound allocations on minified files.
const max_spans = 16 * 1024;
const whitespace = " \r\n\t";
const keywords = std.StaticStringMap(void).initComptime(.{
    .{"as"},     .{"async"},    .{"await"},      .{"break"},   .{"case"},   .{"catch"},    .{"class"},
    .{"const"},  .{"continue"}, .{"debugger"},   .{"default"}, .{"delete"}, .{"do"},       .{"else"},
    .{"export"}, .{"extends"},  .{"finally"},    .{"for"},     .{"from"},   .{"function"}, .{"if"},
    .{"import"}, .{"in"},       .{"instanceof"}, .{"let"},     .{"new"},    .{"of"},       .{"return"},
    .{"static"}, .{"super"},    .{"switch"},     .{"this"},    .{"throw"},  .{"try"},      .{"typeof"},
    .{"var"},    .{"void"},     .{"while"},      .{"with"},    .{"yield"},
});

const Scanner = struct {
    allocator: mem.Allocator,
    text: []const u8,
    spans: std.ArrayList(language.HighlightSpan) = .empty,
    offset: usize = 0,
    row: u32 = 0,
    line_start: usize = 0,

    // Spans are emitted in order, so even multi-line captures need only one pass.
    fn position(self: *Scanner, end: usize) language.Position {
        while (self.offset < end) : (self.offset += 1) {
            if (self.text[self.offset] == '\n') {
                self.row += 1;
                self.line_start = self.offset + 1;
            }
        }
        return .{ .row = self.row, .column = @intCast(end - self.line_start) };
    }

    fn add(self: *Scanner, start: usize, end: usize, capture: []const u8) !void {
        if (end == start or self.spans.items.len >= max_spans) return;
        std.debug.assert(start >= self.offset and start < end and end <= self.text.len);
        try self.spans.ensureUnusedCapacity(self.allocator, 1);
        const first = self.position(start);
        self.spans.appendAssumeCapacity(.{
            .range = .{
                .start_byte = @intCast(start),
                .end_byte = @intCast(end),
                .start_point = first,
                .end_point = self.position(end),
            },
            .capture = try self.allocator.dupe(u8, capture),
        });
    }

    fn markdown(self: *Scanner) !void {
        var metadata = false;
        var fenced = false;
        var start: usize = 0;
        var lines = mem.splitScalar(u8, self.text, '\n');
        while (lines.next()) |line| {
            if (self.spans.items.len >= max_spans) break;
            defer start += line.len + 1;
            const trimmed = mem.trim(u8, line, whitespace);
            const delimiter = mem.eql(u8, trimmed, "---");
            if (start == 0 and delimiter) metadata = true;
            if (metadata) {
                try self.add(start, start + line.len, "keyword");
                if (start != 0 and delimiter) metadata = false;
            } else if (mem.startsWith(u8, trimmed, "```")) {
                fenced = !fenced;
                try self.add(start, start + line.len, "string");
            } else if (fenced) {
                try self.add(start, start + line.len, "string");
            } else if (mem.startsWith(u8, trimmed, "#")) {
                try self.add(start, start + line.len, "keyword");
            } else {
                var i: usize = 0;
                while (mem.indexOfScalarPos(u8, line, i, '`')) |open| {
                    const close = mem.indexOfScalarPos(u8, line, open + 1, '`') orelse break;
                    i = close + 1;
                    try self.add(start + open, start + i, "string");
                }
            }
        }
    }

    fn html(self: *Scanner) !void {
        const t = self.text;
        var i: usize = 0;
        while (mem.indexOfScalarPos(u8, t, i, '<')) |start| {
            if (self.spans.items.len >= max_spans) break;
            if (mem.startsWith(u8, t[start..], "<!--")) {
                i = until(t, start + 4, "-->");
                try self.add(start, i, "comment");
                continue;
            }
            i = start + 1;
            if (i < t.len and t[i] == '/') i += 1;
            const tag = i;
            i = mem.indexOfAnyPos(u8, t, i, whitespace ++ "/>") orelse t.len;
            if (i == tag) continue;
            const embedded = tag == start + 1 and std.ascii.eqlIgnoreCase(t[tag..i], "script");
            try self.add(tag, i, "type");
            while (i < t.len and t[i] != '>') {
                const attr = i;
                switch (t[i]) {
                    '"', '\'' => {
                        i = quotedEnd(t, i, false);
                        try self.add(attr, i, "string");
                    },
                    ' ', '\t', '\r', '\n', '=', '/' => i += 1,
                    else => {
                        i = mem.indexOfAnyPos(u8, t, i, whitespace ++ "/>=\"'") orelse t.len;
                        try self.add(attr, i, "keyword");
                    },
                }
            }
            if (i < t.len) i += 1;
            if (embedded) {
                const end = std.ascii.findIgnoreCasePos(t, i, "</script") orelse t.len;
                try self.script(i, end, false);
                i = end;
            }
        }
    }

    fn script(self: *Scanner, start: usize, end: usize, json: bool) !void {
        const t = self.text[0..end];
        var i = start;
        while (i < end and self.spans.items.len < max_spans) {
            const from = i;
            const c = t[i];
            i += 1;
            if (!json and c == '/' and i < end and (t[i] == '/' or t[i] == '*')) {
                i = if (t[i] == '/') mem.indexOfScalarPos(u8, t, i + 1, '\n') orelse end else until(t, i + 1, "*/");
                try self.add(from, i, "comment");
            } else if (c == '"' or (!json and (c == '\'' or c == '`'))) {
                i = quotedEnd(t, from, true);
                const key = json and mem.startsWith(u8, mem.trimStart(u8, t[i..], whitespace), ":");
                try self.add(from, i, if (key) "type" else "string");
            } else if (std.ascii.isDigit(c) or ((c == '.' or (json and c == '-')) and i < end and std.ascii.isDigit(t[i]))) {
                while (i < end and (std.ascii.isAlphanumeric(t[i]) or t[i] == '.' or t[i] == '_')) : (i += 1) {
                    if ((t[i] == 'e' or t[i] == 'E') and i + 1 < end and (t[i + 1] == '+' or t[i + 1] == '-')) i += 1;
                }
                try self.add(from, i, "number");
            } else if (identifier(c)) {
                while (i < end and identifier(t[i])) i += 1;
                const word = t[from..i];
                if (mem.eql(u8, word, "true") or mem.eql(u8, word, "false") or mem.eql(u8, word, "null") or mem.eql(u8, word, "undefined")) {
                    try self.add(from, i, "constant");
                } else if (!json and keywords.has(word)) {
                    try self.add(from, i, "keyword");
                } else if (!json and mem.startsWith(u8, mem.trimStart(u8, t[i..], whitespace), "(")) {
                    try self.add(from, i, "function");
                }
            }
        }
    }
};

fn identifier(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '$' or c >= 128;
}

fn until(text: []const u8, start: usize, terminator: []const u8) usize {
    const pos = mem.indexOfPos(u8, text, start, terminator) orelse return text.len;
    return pos + terminator.len;
}

fn quotedEnd(text: []const u8, start: usize, script: bool) usize {
    var i = start + 1;
    while (i < text.len) : (i += 1) {
        if (text[i] == text[start]) return i + 1;
        if (script and text[i] == '\n' and text[start] != '`') break;
        if (script and text[i] == '\\' and i + 1 < text.len) i += 1;
    }
    return i;
}

test "basic highlights cover notes, embedded scripts, JavaScript and JSON" {
    const cases = [_]struct { format: Format, text: []const u8, captures: []const []const u8 }{
        .{ .format = .markdown, .text = "---\nType: Daily\n---\n\n# Plans\nText `ok`\n[] item", .captures = &.{ "keyword", "keyword", "keyword", "keyword", "string" } },
        .{ .format = .html, .text = "<script type='module'>await run(1);</script><!-- test -->", .captures = &.{ "type", "keyword", "string", "keyword", "function", "number", "type", "comment" } },
        .{ .format = .javascript, .text = "/* a\nb */ const x = 'it\\'s'; // hi\nload(`a\nb`);", .captures = &.{ "comment", "keyword", "string", "comment", "function", "string" } },
        .{ .format = .json, .text = "{\"clé\": [\"val\", -1.2e-7, true, null]}", .captures = &.{ "type", "string", "number", "constant", "constant" } },
    };
    for (cases) |case| {
        var list = try scan(std.testing.allocator, case.format, case.text);
        defer list.deinit();
        try std.testing.expectEqual(case.captures.len, list.items.len);
        var last: u32 = 0;
        for (list.items, case.captures) |span, expected| {
            try std.testing.expectEqualStrings(expected, span.capture);
            try std.testing.expect(last <= span.range.start_byte and span.range.len() != 0);
            last = span.range.end_byte;
            const prefix = case.text[0..last];
            const line = if (mem.lastIndexOfScalar(u8, prefix, '\n')) |break_at| break_at + 1 else 0;
            try std.testing.expectEqual(mem.countScalar(u8, prefix, '\n'), span.range.end_point.row);
            try std.testing.expectEqual(prefix.len - line, span.range.end_point.column);
        }
    }
}

test "basic highlights release partial results on allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(allocator: mem.Allocator) !void {
            var list = try scan(allocator, .html, "<script>import f from './lib.js';\nf(123); /* unfinished");
            defer list.deinit();
        }
    }.run, .{});
}
