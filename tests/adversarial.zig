//! Adversarial inputs: ill-formed UTF-8, combining-mark floods,
//! Hangul edge cases, empty and large inputs. No input may panic;
//! ill-formed input follows the documented policy.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "runtime form dispatch agrees with compile-time forms" {
    const input = "cafe\u{0301} \u{212B} \u{AC01} \u{FB03}";
    const forms = [_]unorm.Form{ .nfc, .nfd, .nfkc, .nfkd };
    for (forms) |form| {
        const runtime = try unorm.normalizeAllocRuntime(testing.allocator, form, input, .strict);
        defer testing.allocator.free(runtime);
        const comptime_result = switch (form) {
            .nfc => try unorm.normalizeAlloc(testing.allocator, .nfc, input, .strict),
            .nfd => try unorm.normalizeAlloc(testing.allocator, .nfd, input, .strict),
            .nfkc => try unorm.normalizeAlloc(testing.allocator, .nfkc, input, .strict),
            .nfkd => try unorm.normalizeAlloc(testing.allocator, .nfkd, input, .strict),
        };
        defer testing.allocator.free(comptime_result);
        try testing.expectEqualSlices(u8, comptime_result, runtime);
        try testing.expect(unorm.isNormalizedRuntime(form, runtime));
        var out: [128]u8 = undefined;
        const n = try unorm.normalizeIntoRuntime(form, input, &out, .strict);
        try testing.expectEqualSlices(u8, runtime, out[0..n]);
    }
}

test "ill-formed UTF-8: strict policy reports errors" {
    const cases = [_][]const u8{
        "\x80", // lone continuation
        "\xC0\xAF", // overlong
        "\xED\xA0\x80", // surrogate U+D800 encoded
        "\xED\xBF\xBF", // surrogate U+DFFF encoded
        "\xF4\x90\x80\x80", // above U+10FFFF
        "\xE0\x80\x80", // overlong 3-byte
        "\xF0\x80\x80\x80", // overlong 4-byte
        "\xE2\x82", // truncated
        "\xF0\x9F\x92", // truncated
        "ok\xFFno", // invalid byte mid-string
        "\xC2", // truncated 2-byte
    };
    for (cases) |input| {
        try testing.expectError(error.InvalidUtf8, unorm.normalizeAlloc(testing.allocator, .nfc, input, .strict));
        try testing.expectError(error.InvalidUtf8, unorm.foldFullAlloc(testing.allocator, input, .strict));
        try testing.expect(!unorm.isNormalized(.nfc, input));
        try testing.expect(!unorm.isValidUtf8(input));
    }
}

test "ill-formed UTF-8: replacement uses maximal subparts" {
    const cases = [_]struct { input: []const u8, expected: []const u8 }{
        .{ .input = "\x80", .expected = "\u{FFFD}" },
        .{ .input = "\xC0\xAF", .expected = "\u{FFFD}\u{FFFD}" },
        .{ .input = "\xED\xA0\x80", .expected = "\u{FFFD}\u{FFFD}\u{FFFD}" },
        .{ .input = "\xE2\x82", .expected = "\u{FFFD}" },
        .{ .input = "\xF0\x9F\x92", .expected = "\u{FFFD}" },
        .{ .input = "\xE2\x82A", .expected = "\u{FFFD}A" },
        .{ .input = "\xF0\x9F\x92A", .expected = "\u{FFFD}A" },
        .{ .input = "a\xFFb", .expected = "a\u{FFFD}b" },
        .{ .input = "\xE0\xA0", .expected = "\u{FFFD}" },
        .{ .input = "\xED\x9F", .expected = "\u{FFFD}" },
        .{ .input = "\xF4\x8F\xBF", .expected = "\u{FFFD}" },
    };
    for (cases) |case| {
        const got = try unorm.normalizeAlloc(testing.allocator, .nfc, case.input, .replace);
        defer testing.allocator.free(got);
        try testing.expectEqualSlices(u8, case.expected, got);
    }
}

test "ill-formed UTF-8: streaming replacement is chunk-invariant" {
    const input = "a\xED\xA0\x80b\xE2\x82\xF0\x9F\x92c";
    const expected = try unorm.normalizeAlloc(testing.allocator, .nfc, input, .replace);
    defer testing.allocator.free(expected);
    var split: usize = 0;
    while (split <= input.len) : (split += 1) {
        var norm = unorm.Normalizer(.nfc, .{ .invalid_utf8 = .replace }).init();
        var got: std.ArrayList(u8) = .empty;
        defer got.deinit(testing.allocator);
        var out_buf: [16]u8 = undefined;
        for ([_][]const u8{ input[0..split], input[split..] }) |chunk| {
            var consumed: usize = 0;
            while (consumed < chunk.len) {
                const r = try norm.write(chunk[consumed..], &out_buf);
                consumed += r.consumed;
                try got.appendSlice(testing.allocator, out_buf[0..r.written]);
            }
        }
        while (!norm.isFlushed()) {
            const n = try norm.flush(&out_buf);
            try got.appendSlice(testing.allocator, out_buf[0..n]);
        }
        try testing.expectEqualSlices(u8, expected, got.items);
    }
}

test "streaming strict policy poisons on invalid input" {
    var norm = unorm.Normalizer(.nfc, .{}).init();
    var out_buf: [16]u8 = undefined;
    try testing.expectError(error.InvalidUtf8, norm.write("\xFF", &out_buf));
    try testing.expectError(error.InvalidState, norm.write("a", &out_buf));
    norm.reset();
    const r = try norm.write("a", &out_buf);
    try testing.expectEqual(@as(usize, 1), r.consumed);
}

test "combining-mark flood: one-shot sorts correctly" {
    // 5000 combining marks with pseudo-random combining classes
    // after one starter; output must be in canonical order and
    // match the streaming engine with a large segment capacity.
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    try input.appendSlice(testing.allocator, "a");
    var rng = std.Random.DefaultPrng.init(42);
    const random = rng.random();
    const marks = [_]u21{ 0x0300, 0x0301, 0x0327, 0x0342, 0x0313, 0x0314, 0x0345, 0x05B0, 0x064B, 0x0652 };
    for (0..5000) |_| {
        var enc: [4]u8 = undefined;
        const cp = marks[random.uintLessThan(usize, marks.len)];
        const len = encodeCp(cp, &enc);
        try input.appendSlice(testing.allocator, enc[0..len]);
    }
    const expected = try unorm.normalizeAlloc(testing.allocator, .nfd, input.items, .strict);
    defer testing.allocator.free(expected);
    // Canonical order: combining classes non-decreasing after the
    // starter. Verified indirectly: NFD output is a fixed point.
    const again = try unorm.normalizeAlloc(testing.allocator, .nfd, expected, .strict);
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, expected, again);
    try testing.expect(unorm.isNormalized(.nfd, expected));

    var norm = unorm.Normalizer(.nfd, .{ .max_segment_cps = 8192 }).init();
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    var out_buf: [256]u8 = undefined;
    var consumed: usize = 0;
    while (consumed < input.items.len) {
        const r = try norm.write(input.items[consumed..], &out_buf);
        consumed += r.consumed;
        try got.appendSlice(testing.allocator, out_buf[0..r.written]);
    }
    while (!norm.isFlushed()) {
        const n = try norm.flush(&out_buf);
        try got.appendSlice(testing.allocator, out_buf[0..n]);
    }
    try testing.expectEqualSlices(u8, expected, got.items);
}

test "combining-mark flood: default capacity fails closed" {
    var norm = unorm.Normalizer(.nfc, .{}).init();
    var out_buf: [64]u8 = undefined;
    _ = try norm.write("a", &out_buf);
    var failed = false;
    for (0..2000) |_| {
        _ = norm.write("\u{0301}", &out_buf) catch |err| {
            try testing.expectEqual(error.SegmentTooLong, err);
            failed = true;
            break;
        };
    }
    try testing.expect(failed);
}

test "hangul composition across chunk boundaries" {
    const cases = [_]struct { chunks: []const []const u8, expected: []const u8 }{
        .{ .chunks = &.{ "\u{1100}", "\u{1161}" }, .expected = "\u{AC00}" },
        .{ .chunks = &.{ "\u{1100}\u{1161}", "\u{11A8}" }, .expected = "\u{AC01}" },
        .{ .chunks = &.{ "\u{AC00}", "\u{11A8}" }, .expected = "\u{AC01}" },
        .{ .chunks = &.{ "\u{1100}", "\u{0301}", "\u{1161}" }, .expected = "\u{1100}\u{0301}\u{1161}" },
        .{ .chunks = &.{ "\u{1100}\u{1161}\u{11A8}\u{1100}", "\u{1161}" }, .expected = "\u{AC01}\u{AC00}" },
    };
    for (cases) |case| {
        var norm = unorm.Normalizer(.nfc, .{}).init();
        var got: std.ArrayList(u8) = .empty;
        defer got.deinit(testing.allocator);
        var out_buf: [32]u8 = undefined;
        for (case.chunks) |chunk| {
            var consumed: usize = 0;
            while (consumed < chunk.len) {
                const r = try norm.write(chunk[consumed..], &out_buf);
                consumed += r.consumed;
                try got.appendSlice(testing.allocator, out_buf[0..r.written]);
            }
        }
        while (!norm.isFlushed()) {
            const n = try norm.flush(&out_buf);
            try got.appendSlice(testing.allocator, out_buf[0..n]);
        }
        try testing.expectEqualSlices(u8, case.expected, got.items);
    }
}

test "empty input and empty chunks" {
    const got = try unorm.normalizeAlloc(testing.allocator, .nfc, "", .strict);
    defer testing.allocator.free(got);
    try testing.expectEqual(@as(usize, 0), got.len);
    try testing.expect(unorm.isNormalized(.nfc, ""));
    var norm = unorm.Normalizer(.nfkc, .{}).init();
    var out_buf: [8]u8 = undefined;
    const r = try norm.write("", &out_buf);
    try testing.expectEqual(@as(usize, 0), r.written);
    try testing.expectEqual(@as(usize, 0), try norm.flush(&out_buf));
    try testing.expect(norm.isFlushed());
    var words = unorm.WordIterator.init("");
    try testing.expect((try words.next()) == null);
    var sentences = unorm.SentenceIterator.init("");
    try testing.expect((try sentences.next()) == null);
    var lines = unorm.LineBreakIterator.init("");
    try testing.expect((try lines.next()) == null);
}

test "large ASCII input is a fixed point" {
    const input = try testing.allocator.alloc(u8, 1 << 20);
    defer testing.allocator.free(input);
    @memset(input, 'x');
    const got = try unorm.normalizeAlloc(testing.allocator, .nfkc, input, .strict);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, input, got);
    try testing.expect(unorm.isNormalized(.nfkc, input));
}

test "segmentation rejects ill-formed UTF-8" {
    var words = unorm.WordIterator.init("ok \xFF no");
    const first = (try words.next()).?;
    try testing.expectEqualStrings("ok", first.text("ok \xFF no"));
    try testing.expectError(error.InvalidUtf8, words.next());
    var sentences = unorm.SentenceIterator.init("\x80");
    try testing.expectError(error.InvalidUtf8, sentences.next());
    // The boundary after a hard break is decided by the
    // preceding code point alone, so the span before the
    // ill-formed sequence is yielded first.
    var lines = unorm.LineBreakIterator.init("ok\n\xFF");
    const l1 = (try lines.next()).?;
    try testing.expectEqualStrings("ok\n", l1.text("ok\n\xFF"));
    try testing.expectError(error.InvalidUtf8, lines.next());
}

test "line breaking of emoji flag and ZWJ sequences" {
    // LB30a: regional indicators pair up; no break inside a
    // pair, break between pairs.
    const flags = "\u{1F1FA}\u{1F1F8}\u{1F1E8}\u{1F1E6}";
    var it = unorm.LineBreakIterator.init(flags);
    const s1 = (try it.next()).?;
    try testing.expectEqualStrings("\u{1F1FA}\u{1F1F8}", s1.text(flags));
    const s2 = (try it.next()).?;
    try testing.expectEqualStrings("\u{1F1E8}\u{1F1E6}", s2.text(flags));
    try testing.expect((try it.next()) == null);

    // LB8a: no break after a zero width joiner, so a ZWJ
    // emoji sequence stays in one span.
    const family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}";
    var it2 = unorm.LineBreakIterator.init(family);
    const whole = (try it2.next()).?;
    try testing.expectEqualStrings(family, whole.text(family));
    try testing.expect((try it2.next()) == null);

    // LB30b: an emoji base does not break before an emoji
    // modifier.
    const thumb = "\u{1F44D}\u{1F3FD}";
    var it3 = unorm.LineBreakIterator.init(thumb);
    const t1 = (try it3.next()).?;
    try testing.expectEqualStrings(thumb, t1.text(thumb));
    try testing.expect((try it3.next()) == null);
}

test "line breaking under a combining-mark flood" {
    // A base followed by 1,000 combining marks is one line
    // span (LB9/LB10): no break before a combining mark.
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    try input.append(testing.allocator, 'a');
    for (0..1000) |_| try input.appendSlice(testing.allocator, "\u{0301}");
    try input.appendSlice(testing.allocator, " b");
    var it = unorm.LineBreakIterator.init(input.items);
    const s1 = (try it.next()).?;
    try testing.expectEqual(@as(usize, 1 + 2000 + 1), s1.len());
    const s2 = (try it.next()).?;
    try testing.expectEqualStrings("b", s2.text(input.items));
    try testing.expect((try it.next()) == null);
}

test "case mapping rejects ill-formed UTF-8 under strict" {
    try testing.expectError(
        error.InvalidUtf8,
        unorm.toUpperAlloc(testing.allocator, "a\xFF", .strict),
    );
    var mapper = unorm.CaseMapper(.lower, .{}).init();
    var out: [16]u8 = undefined;
    _ = try mapper.write("A", &out, .strict);
    try testing.expectError(error.InvalidUtf8, mapper.write("\xFF", &out, .strict));
    // Poisoned until reset.
    try testing.expectError(error.InvalidState, mapper.write("B", &out, .strict));
    mapper.reset();
    const r = try mapper.write("B", &out, .strict);
    try testing.expectEqualStrings("b", out[0..r.written]);
}

test "segmentation of emoji flag and ZWJ sequences" {
    const flag = "\u{1F1FA}\u{1F1F8}\u{1F1E8}\u{1F1E6}"; // US CA
    var it = unorm.WordIterator.init(flag);
    const s1 = (try it.next()).?;
    try testing.expectEqualStrings("\u{1F1FA}\u{1F1F8}", s1.text(flag));
    const s2 = (try it.next()).?;
    try testing.expectEqualStrings("\u{1F1E8}\u{1F1E6}", s2.text(flag));
    try testing.expect((try it.next()) == null);

    const family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}";
    var it2 = unorm.WordIterator.init(family);
    const whole = (try it2.next()).?;
    try testing.expectEqualStrings(family, whole.text(family));
    try testing.expect((try it2.next()) == null);
}

test "sentence segmentation with abbreviations and quotes" {
    // SB8: a full stop followed (after spaces) by a lowercase
    // letter does not end the sentence.
    const input = "etc. lowercase continues. Next sentence.";
    var it = unorm.SentenceIterator.init(input);
    const s1 = (try it.next()).?;
    try testing.expectEqualStrings("etc. lowercase continues. ", s1.text(input));
    const s2 = (try it.next()).?;
    try testing.expectEqualStrings("Next sentence.", s2.text(input));
    try testing.expect((try it.next()) == null);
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
