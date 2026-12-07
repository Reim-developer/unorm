//! Official Unicode conformance suites (Unicode 16.0.0):
//! NormalizationTest.txt, WordBreakTest.txt, SentenceBreakTest.txt.
//! Every case must pass.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

const normalization_test = @embedFile("NormalizationTest.txt");
const word_break_test = @embedFile("WordBreakTest.txt");
const sentence_break_test = @embedFile("SentenceBreakTest.txt");
const line_break_test = @embedFile("LineBreakTest.txt");

fn parseCpList(allocator: std.mem.Allocator, s: []const u8, out: *std.ArrayList(u8)) !void {
    var it = std.mem.splitScalar(u8, std.mem.trim(u8, s, " \t"), ' ');
    while (it.next()) |tok| {
        if (tok.len == 0) continue;
        const cp = try std.fmt.parseInt(u21, tok, 16);
        var enc: [4]u8 = undefined;
        const len = encodeCp(cp, &enc);
        try out.appendSlice(allocator, enc[0..len]);
    }
}

fn encodeCp(cp: u21, buf: *[4]u8) u3 {
    if (cp < 0x80) {
        buf[0] = @intCast(cp);
        return 1;
    }
    if (cp < 0x800) {
        buf[0] = @intCast(0xC0 | (cp >> 6));
        buf[1] = @intCast(0x80 | (cp & 0x3F));
        return 2;
    }
    if (cp < 0x10000) {
        buf[0] = @intCast(0xE0 | (cp >> 12));
        buf[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        buf[2] = @intCast(0x80 | (cp & 0x3F));
        return 3;
    }
    buf[0] = @intCast(0xF0 | (cp >> 18));
    buf[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
    buf[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
    buf[3] = @intCast(0x80 | (cp & 0x3F));
    return 4;
}

fn expectIsNormalized(comptime form: unorm.Form, input: []const u8, expected: bool) !void {
    const got = unorm.isNormalized(form, input);
    if (got != expected) {
        std.debug.print("isNormalized mismatch: form={s} input={x} expected={} got={}\n", .{
            @tagName(form), input, expected, got,
        });
        return error.IsNormalizedMismatch;
    }
}

fn expectNormalized(comptime form: unorm.Form, input: []const u8, expected: []const u8) !void {
    const got = try unorm.normalizeAlloc(testing.allocator, form, input, .strict);
    defer testing.allocator.free(got);
    if (!std.mem.eql(u8, expected, got)) {
        std.debug.print("normalization mismatch: form={s} input={x} expected={x} got={x}\n", .{
            @tagName(form), input, expected, got,
        });
        return error.NormalizationMismatch;
    }
}

test "NormalizationTest.txt conformance" {
    var lines = std.mem.splitScalar(u8, normalization_test, '\n');
    var case_count: usize = 0;
    var assertion_count: usize = 0;
    var cols: [5]std.ArrayList(u8) = .{ .empty, .empty, .empty, .empty, .empty };
    defer for (&cols) |*c| c.deinit(testing.allocator);

    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == '@') continue;
        const data = if (std.mem.indexOfScalar(u8, line, '#')) |i| line[0..i] else line;
        var fields = std.mem.splitScalar(u8, data, ';');
        var f: usize = 0;
        while (fields.next()) |field| : (f += 1) {
            if (f >= 5) break;
            cols[f].clearRetainingCapacity();
            try parseCpList(testing.allocator, field, &cols[f]);
        }
        if (f < 5) continue;
        case_count += 1;
        const c1 = cols[0].items;
        const c2 = cols[1].items;
        const c3 = cols[2].items;
        const c4 = cols[3].items;
        const c5 = cols[4].items;

        // NFC invariants.
        try expectNormalized(.nfc, c1, c2);
        try expectNormalized(.nfc, c2, c2);
        try expectNormalized(.nfc, c3, c2);
        try expectNormalized(.nfc, c4, c4);
        try expectNormalized(.nfc, c5, c4);
        // NFD invariants.
        try expectNormalized(.nfd, c1, c3);
        try expectNormalized(.nfd, c2, c3);
        try expectNormalized(.nfd, c3, c3);
        try expectNormalized(.nfd, c4, c5);
        try expectNormalized(.nfd, c5, c5);
        // NFKC invariants.
        try expectNormalized(.nfkc, c1, c4);
        try expectNormalized(.nfkc, c2, c4);
        try expectNormalized(.nfkc, c3, c4);
        try expectNormalized(.nfkc, c4, c4);
        try expectNormalized(.nfkc, c5, c4);
        // NFKD invariants.
        try expectNormalized(.nfkd, c1, c5);
        try expectNormalized(.nfkd, c2, c5);
        try expectNormalized(.nfkd, c3, c5);
        try expectNormalized(.nfkd, c4, c5);
        try expectNormalized(.nfkd, c5, c5);
        assertion_count += 20;

        // isNormalized agreement.
        try expectIsNormalized(.nfc, c2, true);
        try expectIsNormalized(.nfc, c4, true);
        try expectIsNormalized(.nfd, c3, true);
        try expectIsNormalized(.nfd, c5, true);
        try expectIsNormalized(.nfkc, c4, true);
        try expectIsNormalized(.nfkd, c5, true);
        if (!std.mem.eql(u8, c1, c2)) try expectIsNormalized(.nfc, c1, false);
        if (!std.mem.eql(u8, c1, c3)) try expectIsNormalized(.nfd, c1, false);
        if (!std.mem.eql(u8, c1, c4)) try expectIsNormalized(.nfkc, c1, false);
        if (!std.mem.eql(u8, c1, c5)) try expectIsNormalized(.nfkd, c1, false);
        assertion_count += 10;
    }
    std.debug.print("NormalizationTest: {d} cases, {d} assertions, all passed\n", .{ case_count, assertion_count });
    try testing.expect(case_count > 19000);
}

fn runBreakTest(comptime kind: enum { word, sentence, line }, data: []const u8) !usize {
    var lines = std.mem.splitScalar(u8, data, '\n');
    var case_count: usize = 0;
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    var expected_bounds: std.ArrayList(usize) = .empty;
    defer expected_bounds.deinit(testing.allocator);
    var got_bounds: std.ArrayList(usize) = .empty;
    defer got_bounds.deinit(testing.allocator);

    var mismatches: usize = 0;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const body = if (std.mem.indexOfScalar(u8, line, '#')) |i| line[0..i] else line;
        input.clearRetainingCapacity();
        expected_bounds.clearRetainingCapacity();
        var tokens = std.mem.splitScalar(u8, std.mem.trim(u8, body, " \t"), ' ');
        var pending_break = false;
        while (tokens.next()) |tok| {
            if (tok.len == 0) continue;
            if (std.mem.eql(u8, tok, "\u{00F7}")) { // ÷
                pending_break = true;
            } else if (std.mem.eql(u8, tok, "\u{00D7}")) { // ×
                pending_break = false;
            } else {
                const cp = try std.fmt.parseInt(u21, tok, 16);
                if (pending_break) try expected_bounds.append(testing.allocator, input.items.len);
                var enc: [4]u8 = undefined;
                const len = encodeCp(cp, &enc);
                try input.appendSlice(testing.allocator, enc[0..len]);
                pending_break = false;
            }
        }
        if (pending_break) try expected_bounds.append(testing.allocator, input.items.len);
        if (expected_bounds.items.len == 0 or expected_bounds.items[0] != 0) {
            try expected_bounds.insert(testing.allocator, 0, 0);
        }
        case_count += 1;

        got_bounds.clearRetainingCapacity();
        try got_bounds.append(testing.allocator, 0);
        switch (kind) {
            .word => {
                var it = unorm.WordIterator.init(input.items);
                while (try it.next()) |span| {
                    try testing.expectEqual(got_bounds.getLast(), span.start);
                    try got_bounds.append(testing.allocator, span.end);
                }
            },
            .sentence => {
                var it = unorm.SentenceIterator.init(input.items);
                while (try it.next()) |span| {
                    try testing.expectEqual(got_bounds.getLast(), span.start);
                    try got_bounds.append(testing.allocator, span.end);
                }
            },
            .line => {
                var it = unorm.LineBreakIterator.init(input.items);
                while (try it.next()) |span| {
                    try testing.expectEqual(got_bounds.getLast(), span.start);
                    try got_bounds.append(testing.allocator, span.end);
                }
            },
        }
        if (!std.mem.eql(usize, expected_bounds.items, got_bounds.items)) {
            mismatches += 1;
            if (mismatches <= 20) {
                std.debug.print("break mismatch ({s}) case {d}: input {x}\n  expected {any}\n  got      {any}\n  line: {s}\n", .{
                    @tagName(kind), case_count, input.items, expected_bounds.items, got_bounds.items, line,
                });
            }
        }
    }
    if (mismatches > 0) {
        std.debug.print("break mismatches ({s}): {d} of {d} cases\n", .{ @tagName(kind), mismatches, case_count });
        return error.BreakMismatch;
    }
    return case_count;
}

test "WordBreakTest.txt conformance" {
    const n = try runBreakTest(.word, word_break_test);
    std.debug.print("WordBreakTest: {d} cases, all passed\n", .{n});
    try testing.expect(n > 1800);
}

test "SentenceBreakTest.txt conformance" {
    const n = try runBreakTest(.sentence, sentence_break_test);
    std.debug.print("SentenceBreakTest: {d} cases, all passed\n", .{n});
    try testing.expect(n > 500);
}

test "LineBreakTest.txt conformance" {
    const n = try runBreakTest(.line, line_break_test);
    std.debug.print("LineBreakTest: {d} cases, all passed\n", .{n});
    try testing.expect(n > 16000);
}
