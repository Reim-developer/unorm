//! Official Unicode conformance suites (Unicode 16.0.0):
//! NormalizationTest.txt, WordBreakTest.txt,
//! SentenceBreakTest.txt, LineBreakTest.txt,
//! CollationTest_NON_IGNORABLE.txt, CollationTest_SHIFTED.txt,
//! IdnaTestV2.txt. Every case must pass.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

const normalization_test = @embedFile("NormalizationTest.txt");
const word_break_test = @embedFile("WordBreakTest.txt");
const sentence_break_test = @embedFile("SentenceBreakTest.txt");
const line_break_test = @embedFile("LineBreakTest.txt");
const collation_test_non_ignorable = @embedFile("CollationTest_NON_IGNORABLE.txt");
const collation_test_shifted = @embedFile("CollationTest_SHIFTED.txt");
const idna_test = @embedFile("IdnaTestV2.txt");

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

// ---------------------------------------------------------------------
// CollationTest (UTS #10): each line must order greater than
// or equal to the previous line at identical strength. The
// bracketed sort key in each line comment is also checked
// level by level.
// ---------------------------------------------------------------------

fn parseCpSequence(s: []const u8, out: *std.ArrayList(u21)) !void {
    var it = std.mem.splitScalar(u8, std.mem.trim(u8, s, " \t"), ' ');
    while (it.next()) |tok| {
        if (tok.len == 0) continue;
        try out.append(testing.allocator, try std.fmt.parseInt(u21, tok, 16));
    }
}

/// Parse the bracketed sort key of a CollationTest comment
/// into per-level weight lists. Returns the level count.
fn parseBracketLevels(comment: []const u8, levels: *[4]std.ArrayList(u16)) !usize {
    // The sort key bracket ends the line; character names
    // earlier in the comment may contain '[' (U+005B).
    const open = std.mem.lastIndexOfScalar(u8, comment, '[') orelse return 0;
    const close = std.mem.indexOfScalar(u8, comment[open..], ']') orelse return 0;
    const inner = comment[open + 1 .. open + close];
    var segs = std.mem.splitScalar(u8, inner, '|');
    var count: usize = 0;
    while (segs.next()) |seg| {
        const trimmed = std.mem.trim(u8, seg, " \t");
        if (count >= 4) break;
        // The segment after the final bar is empty and does
        // not start a level.
        if (trimmed.len == 0 and segs.peek() == null) break;
        var toks = std.mem.splitScalar(u8, trimmed, ' ');
        while (toks.next()) |tok| {
            if (tok.len == 0) continue;
            try levels[count].append(testing.allocator, try std.fmt.parseInt(u16, tok, 16));
        }
        count += 1;
    }
    return count;
}

/// Split a sort key into level weight lists (the identical
/// level, when present, is the fifth list and is not
/// returned).
fn keyLevels(key: []const u8, levels: *[4]std.ArrayList(u16)) !usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i + 2 <= key.len) : (i += 2) {
        const w = std.mem.readInt(u16, key[i..][0..2], .big);
        if (w == 0) {
            count += 1;
            if (count >= 4) return 4;
            continue;
        }
        try levels[count].append(testing.allocator, w);
    }
    return count + 1;
}

fn runCollationTest(data: []const u8, alternate: unorm.CollationAlternate) !usize {
    const options = unorm.CollationOptions{ .strength = .identical, .alternate = alternate };
    var lines = std.mem.splitScalar(u8, data, '\n');
    var case_count: usize = 0;
    var comparisons: usize = 0;
    var mismatches: usize = 0;
    var prev: std.ArrayList(u21) = .empty;
    defer prev.deinit(testing.allocator);
    var cur: std.ArrayList(u21) = .empty;
    defer cur.deinit(testing.allocator);
    var have_prev = false;
    var expected_levels: [4]std.ArrayList(u16) = .{ .empty, .empty, .empty, .empty };
    defer for (&expected_levels) |*l| l.deinit(testing.allocator);
    var got_levels: [4]std.ArrayList(u16) = .{ .empty, .empty, .empty, .empty };
    defer for (&got_levels) |*l| l.deinit(testing.allocator);

    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const semi = std.mem.indexOfScalar(u8, line, ';') orelse continue;
        cur.clearRetainingCapacity();
        try parseCpSequence(line[0..semi], &cur);
        case_count += 1;

        // Ordering against the previous line.
        if (have_prev) {
            comparisons += 1;
            const order = try unorm.collateCompareCodePoints(testing.allocator, options, prev.items, cur.items);
            if (order == .gt) {
                mismatches += 1;
                if (mismatches <= 20) {
                    std.debug.print("collation order mismatch ({s}) case {d}: prev {any} > cur {any}\n  line: {s}\n", .{
                        @tagName(alternate), case_count, prev.items, cur.items, line,
                    });
                }
            }
        }

        // Bracketed sort key levels.
        const comment = if (std.mem.indexOfScalar(u8, line, '#')) |i| line[i..] else "";
        for (&expected_levels) |*l| l.clearRetainingCapacity();
        for (&got_levels) |*l| l.clearRetainingCapacity();
        const expected_count = try parseBracketLevels(comment, &expected_levels);
        if (expected_count > 0) {
            const key = try unorm.sortKeyCodePointsAlloc(testing.allocator, options, cur.items);
            defer testing.allocator.free(key);
            _ = try keyLevels(key, &got_levels);
            var levels_match = true;
            for (0..expected_count) |li| {
                if (!std.mem.eql(u16, expected_levels[li].items, got_levels[li].items)) {
                    levels_match = false;
                    break;
                }
            }
            if (!levels_match) {
                mismatches += 1;
                if (mismatches <= 20) {
                    std.debug.print("collation key mismatch ({s}) case {d}: cps {any}\n  line: {s}\n", .{
                        @tagName(alternate), case_count, cur.items, line,
                    });
                    for (0..expected_count) |li| {
                        std.debug.print("  level {d} expected {any}\n  level {d} got      {any}\n", .{
                            li + 1, expected_levels[li].items, li + 1, got_levels[li].items,
                        });
                    }
                }
            }
        }

        std.mem.swap(std.ArrayList(u21), &prev, &cur);
        have_prev = true;
    }
    if (mismatches > 0) {
        std.debug.print("collation mismatches ({s}): {d} of {d} cases\n", .{ @tagName(alternate), mismatches, case_count });
        return error.CollationMismatch;
    }
    std.debug.print("CollationTest ({s}): {d} cases, {d} comparisons, all passed\n", .{
        @tagName(alternate), case_count, comparisons,
    });
    return case_count;
}

test "CollationTest_NON_IGNORABLE.txt conformance" {
    const n = try runCollationTest(collation_test_non_ignorable, .non_ignorable);
    try testing.expect(n > 200000);
}

test "CollationTest_SHIFTED.txt conformance" {
    const n = try runCollationTest(collation_test_shifted, .shifted);
    try testing.expect(n > 200000);
}

// ---------------------------------------------------------------------
// IdnaTestV2 (UTS #46): toUnicode, toAsciiN, and toAsciiT
// results and status codes must match exactly.
// ---------------------------------------------------------------------

/// Parse one IdnaTestV2 string field into code points.
/// `""` denotes the empty string; `\uXXXX` escapes are
/// resolved (surrogate values are kept as code points).
fn parseIdnaString(field: []const u8, out: *std.ArrayList(u21)) !void {
    const trimmed = std.mem.trim(u8, field, " \t");
    if (std.mem.eql(u8, trimmed, "\"\"")) return;
    var i: usize = 0;
    while (i < trimmed.len) {
        if (trimmed[i] == '\\' and i + 1 < trimmed.len and trimmed[i + 1] == 'u') {
            const cp = try std.fmt.parseInt(u21, trimmed[i + 2 .. i + 6], 16);
            try out.append(testing.allocator, cp);
            i += 6;
        } else if (trimmed[i] == '\\' and i + 2 < trimmed.len and trimmed[i + 1] == 'x' and trimmed[i + 2] == '{') {
            const close = std.mem.indexOfScalar(u8, trimmed[i..], '}') orelse return error.BadEscape;
            const cp = try std.fmt.parseInt(u21, trimmed[i + 3 .. i + close], 16);
            try out.append(testing.allocator, cp);
            i += close + 1;
        } else {
            const len = std.unicode.utf8ByteSequenceLength(trimmed[i]) catch return error.BadUtf8;
            const cp = std.unicode.utf8Decode(trimmed[i .. i + len]) catch return error.BadUtf8;
            try out.append(testing.allocator, cp);
            i += len;
        }
    }
}

/// Parse an IdnaTestV2 status field into a Violations set.
fn parseIdnaStatus(field: []const u8) !unorm.IdnaViolations {
    var v = unorm.IdnaViolations{};
    const trimmed = std.mem.trim(u8, field, " \t");
    if (trimmed.len == 0) return v;
    const inner = std.mem.trim(u8, trimmed[1 .. trimmed.len - 1], " \t");
    if (inner.len == 0) return v;
    var it = std.mem.splitScalar(u8, inner, ',');
    while (it.next()) |raw| {
        const code = std.mem.trim(u8, raw, " \t");
        if (std.mem.eql(u8, code, "P4")) {
            v.punycode = true;
        } else if (std.mem.eql(u8, code, "V1")) {
            v.not_nfc = true;
        } else if (std.mem.eql(u8, code, "V2")) {
            v.hyphen_positions_34 = true;
        } else if (std.mem.eql(u8, code, "V3")) {
            v.hyphen_edge = true;
        } else if (std.mem.eql(u8, code, "V4")) {
            v.xn_prefix = true;
        } else if (std.mem.eql(u8, code, "V5")) {
            v.dot_in_label = true;
        } else if (std.mem.eql(u8, code, "V6")) {
            v.leading_mark = true;
        } else if (std.mem.eql(u8, code, "V7")) {
            v.disallowed = true;
        } else if (std.mem.eql(u8, code, "U1")) {
            v.std3 = true;
        } else if (std.mem.eql(u8, code, "B1")) {
            v.bidi_1 = true;
        } else if (std.mem.eql(u8, code, "B2")) {
            v.bidi_2 = true;
        } else if (std.mem.eql(u8, code, "B3")) {
            v.bidi_3 = true;
        } else if (std.mem.eql(u8, code, "B4")) {
            v.bidi_4 = true;
        } else if (std.mem.eql(u8, code, "B5")) {
            v.bidi_5 = true;
        } else if (std.mem.eql(u8, code, "B6")) {
            v.bidi_6 = true;
        } else if (std.mem.eql(u8, code, "C1")) {
            v.contextj_zwnj = true;
        } else if (std.mem.eql(u8, code, "C2")) {
            v.contextj_zwj = true;
        } else if (std.mem.eql(u8, code, "A3")) {
            v.punycode_encode = true;
        } else if (std.mem.eql(u8, code, "A4_1")) {
            v.domain_length = true;
        } else if (std.mem.eql(u8, code, "A4_2")) {
            v.label_length = true;
        } else if (std.mem.eql(u8, code, "X4_2")) {
            v.empty_label = true;
        } else {
            std.debug.print("unknown IdnaTestV2 status code: {s}\n", .{code});
            return error.UnknownStatusCode;
        }
    }
    return v;
}

fn violationsEql(a: unorm.IdnaViolations, b: unorm.IdnaViolations) bool {
    inline for (@typeInfo(unorm.IdnaViolations).@"struct".field_names) |name| {
        if (@field(a, name) != @field(b, name)) return false;
    }
    return true;
}

fn printViolations(v: unorm.IdnaViolations) void {
    inline for (@typeInfo(unorm.IdnaViolations).@"struct".field_names) |name| {
        if (@field(v, name)) std.debug.print("{s} ", .{name});
    }
}

const IdnaPass = enum { std3, no_std3, contexto };

fn runIdnaTest(pass: IdnaPass) !usize {
    const base_options = unorm.IdnaOptions{
        .use_std3_ascii_rules = pass != .no_std3,
        .check_contexto = pass == .contexto,
    };
    var lines = std.mem.splitScalar(u8, idna_test, '\n');
    var case_count: usize = 0;
    var mismatches: usize = 0;
    var contexto_extra: usize = 0;
    var src: std.ArrayList(u21) = .empty;
    defer src.deinit(testing.allocator);
    var expected_unicode: std.ArrayList(u21) = .empty;
    defer expected_unicode.deinit(testing.allocator);
    var expected_ascii_n: std.ArrayList(u21) = .empty;
    defer expected_ascii_n.deinit(testing.allocator);
    var expected_ascii_t: std.ArrayList(u21) = .empty;
    defer expected_ascii_t.deinit(testing.allocator);

    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const body = if (std.mem.indexOfScalar(u8, line, '#')) |i| line[0..i] else line;
        var fields: [7][]const u8 = .{ "", "", "", "", "", "", "" };
        var fit = std.mem.splitScalar(u8, body, ';');
        var fi: usize = 0;
        while (fit.next()) |f| : (fi += 1) {
            if (fi < 7) fields[fi] = f;
        }
        if (fi < 7) continue;
        case_count += 1;

        src.clearRetainingCapacity();
        try parseIdnaString(fields[0], &src);
        expected_unicode.clearRetainingCapacity();
        if (std.mem.trim(u8, fields[1], " \t").len == 0) {
            try expected_unicode.appendSlice(testing.allocator, src.items);
        } else {
            try parseIdnaString(fields[1], &expected_unicode);
        }
        const unicode_status = try parseIdnaStatus(fields[2]);
        expected_ascii_n.clearRetainingCapacity();
        if (std.mem.trim(u8, fields[3], " \t").len == 0) {
            try expected_ascii_n.appendSlice(testing.allocator, expected_unicode.items);
        } else {
            try parseIdnaString(fields[3], &expected_ascii_n);
        }
        const ascii_n_status = if (std.mem.trim(u8, fields[4], " \t").len == 0)
            unicode_status
        else
            try parseIdnaStatus(fields[4]);
        expected_ascii_t.clearRetainingCapacity();
        if (std.mem.trim(u8, fields[5], " \t").len == 0) {
            try expected_ascii_t.appendSlice(testing.allocator, expected_ascii_n.items);
        } else {
            try parseIdnaString(fields[5], &expected_ascii_t);
        }
        const ascii_t_status = if (std.mem.trim(u8, fields[6], " \t").len == 0)
            ascii_n_status
        else
            try parseIdnaStatus(fields[6]);

        const checks = [_]struct {
            name: []const u8,
            ascii: bool,
            transitional: bool,
            expected: []const u21,
            status: unorm.IdnaViolations,
        }{
            .{ .name = "toUnicode", .ascii = false, .transitional = false, .expected = expected_unicode.items, .status = unicode_status },
            .{ .name = "toAsciiN", .ascii = true, .transitional = false, .expected = expected_ascii_n.items, .status = ascii_n_status },
            .{ .name = "toAsciiT", .ascii = true, .transitional = true, .expected = expected_ascii_t.items, .status = ascii_t_status },
        };
        for (checks) |check| {
            var options = base_options;
            options.transitional = check.transitional;
            const result = if (check.ascii)
                try unorm.toAsciiCodePointsAlloc(testing.allocator, options, src.items)
            else
                try unorm.toUnicodeCodePointsAlloc(testing.allocator, options, src.items);
            defer testing.allocator.free(result.code_points);
            var expected_status = check.status;
            if (pass == .no_std3) expected_status.std3 = false;
            var status_ok = violationsEql(expected_status, result.violations);
            if (pass == .contexto) {
                // CONTEXTO is not tested by IdnaTestV2: the
                // non-CONTEXTO codes must match exactly, and
                // CONTEXTO codes are counted as evidence.
                var masked = result.violations;
                if (masked.contexto_middle_dot or masked.contexto_greek_numeral or
                    masked.contexto_geresh or masked.contexto_gershayim or
                    masked.contexto_katakana_dot or masked.contexto_arabic_indic or
                    masked.contexto_extended_arabic_indic) contexto_extra += 1;
                masked.contexto_middle_dot = false;
                masked.contexto_greek_numeral = false;
                masked.contexto_geresh = false;
                masked.contexto_gershayim = false;
                masked.contexto_katakana_dot = false;
                masked.contexto_arabic_indic = false;
                masked.contexto_extended_arabic_indic = false;
                status_ok = violationsEql(expected_status, masked);
            }
            const string_ok = std.mem.eql(u21, check.expected, result.code_points);
            if (!string_ok or !status_ok) {
                mismatches += 1;
                if (mismatches <= 20) {
                    std.debug.print("idna mismatch ({s}, {s}) case {d}: src {any}\n  line: {s}\n", .{
                        @tagName(pass), check.name, case_count, src.items, line,
                    });
                    if (!string_ok) {
                        std.debug.print("  expected string {any}\n  got string      {any}\n", .{
                            check.expected, result.code_points,
                        });
                    }
                    if (!status_ok) {
                        std.debug.print("  expected status: ", .{});
                        printViolations(expected_status);
                        std.debug.print("\n  got status:      ", .{});
                        printViolations(result.violations);
                        std.debug.print("\n", .{});
                    }
                }
            }
        }
    }
    if (mismatches > 0) {
        std.debug.print("idna mismatches ({s}): {d} of {d} cases\n", .{ @tagName(pass), mismatches, case_count });
        return error.IdnaMismatch;
    }
    std.debug.print("IdnaTestV2 ({s}): {d} cases, all passed (contexto extra: {d})\n", .{
        @tagName(pass), case_count, contexto_extra,
    });
    return case_count;
}

test "IdnaTestV2.txt conformance" {
    const n = try runIdnaTest(.std3);
    try testing.expect(n > 6000);
    _ = try runIdnaTest(.no_std3);
    _ = try runIdnaTest(.contexto);
}
