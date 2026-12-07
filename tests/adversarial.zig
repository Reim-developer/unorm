//! Adversarial inputs: ill-formed UTF-8, combining-mark floods,
//! Hangul edge cases, empty and large inputs. No input may panic;
//! ill-formed input follows the documented policy. Collation and
//! IDNA hostile inputs (Punycode bombs, bidi and CONTEXTJ edges,
//! overlong labels) are covered at the end of this file.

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

// ---------------------------------------------------------------------
// Collation adversarial inputs
// ---------------------------------------------------------------------

test "collation of ill-formed UTF-8 under both policies" {
    const a = testing.allocator;
    const strict = unorm.CollationOptions{ .invalid_utf8 = .strict };
    try testing.expectError(error.InvalidUtf8, unorm.sortKeyAlloc(a, strict, "a\xFFb"));
    try testing.expectError(error.InvalidUtf8, unorm.collateCompare(a, strict, "\xC3", "a"));
    // Replacement: ill-formed subsequences are weighted as
    // U+FFFD per maximal subpart (UTS #10 Section 10.1.1).
    const replace = unorm.CollationOptions{ .invalid_utf8 = .replace };
    const key_bad = try unorm.sortKeyAlloc(a, replace, "a\xFFb");
    defer a.free(key_bad);
    const key_fffd = try unorm.sortKeyAlloc(a, replace, "a\u{FFFD}b");
    defer a.free(key_fffd);
    try testing.expectEqualSlices(u8, key_fffd, key_bad);
    // Truncated sequence at end of input.
    const key_trunc = try unorm.sortKeyAlloc(a, replace, "a\xE2\x82");
    defer a.free(key_trunc);
    const key_trunc_ref = try unorm.sortKeyAlloc(a, replace, "a\u{FFFD}");
    defer a.free(key_trunc_ref);
    try testing.expectEqualSlices(u8, key_trunc_ref, key_trunc);
}

test "collation under a combining-mark flood" {
    const a = testing.allocator;
    // 100,000 combining marks after one starter: CE
    // generation and key writing stay linear and correct.
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(a);
    try input.append(a, 'a');
    for (0..100_000) |_| try input.appendSlice(a, "\u{0301}");
    const opts = unorm.CollationOptions{ .strength = .identical, .alternate = .shifted };
    const key = try unorm.sortKeyAlloc(a, opts, input.items);
    defer a.free(key);
    // Each mark contributes one weight at levels 2, 3,
    // and 4 and three identical-level bytes; the key is
    // bounded by a small multiple of the input size.
    try testing.expect(key.len < input.items.len * 6);
    try testing.expectEqual(
        std.math.Order.eq,
        try unorm.collateCompare(a, opts, input.items, input.items),
    );
    // A flood of marks with descending ccc reorders in NFD;
    // the key equals the key of the reordered form.
    var descending: std.ArrayList(u8) = .empty;
    defer descending.deinit(a);
    try descending.append(a, 'a');
    for (0..10_000) |_| try descending.appendSlice(a, "\u{0315}\u{0300}");
    var ascending: std.ArrayList(u8) = .empty;
    defer ascending.deinit(a);
    try ascending.append(a, 'a');
    for (0..10_000) |_| try ascending.appendSlice(a, "\u{0300}");
    for (0..10_000) |_| try ascending.appendSlice(a, "\u{0315}");
    try testing.expectEqual(
        std.math.Order.eq,
        try unorm.collateCompare(a, opts, descending.items, ascending.items),
    );
}

test "collation of empty and 1 MiB inputs" {
    const a = testing.allocator;
    const opts = unorm.CollationOptions{ .strength = .identical };
    const empty_key = try unorm.sortKeyAlloc(a, opts, "");
    defer a.free(empty_key);
    // Empty input: level separators only.
    for (empty_key) |b| try testing.expectEqual(@as(u8, 0), b);
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, opts, "", "a"));
    try testing.expectEqual(std.math.Order.eq, try unorm.collateCompare(a, opts, "", ""));
    // Marks-only input has an empty primary level and
    // sorts before any primary-bearing string.
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, opts, "\u{0301}\u{0300}", "a"));

    var big: std.ArrayList(u8) = .empty;
    defer big.deinit(a);
    while (big.items.len < 1024 * 1024) try big.appendSlice(a, "The quick brown fox 0123456789. ");
    const key = try unorm.sortKeyAlloc(a, opts, big.items);
    defer a.free(key);
    try testing.expectEqual(std.math.Order.eq, try unorm.collateCompare(a, opts, big.items, big.items));
    // A prefix sorts before its extension.
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, opts, big.items[0 .. big.items.len - 1], big.items));
}

test "collation code point entry points reject out-of-range input" {
    const a = testing.allocator;
    try testing.expectError(
        error.InvalidCodePoint,
        unorm.sortKeyCodePointsAlloc(a, .{}, &.{ 0x61, 0x110000 }),
    );
    // Surrogates are weighted as unassigned code points:
    // U+D800 sorts before U+E000 by implicit weight.
    try testing.expectEqual(
        std.math.Order.lt,
        try unorm.collateCompareCodePoints(a, .{ .strength = .identical }, &.{0xD800}, &.{0xE000}),
    );
    // sortKeyInto reports NoSpaceLeft and writes nothing
    // beyond the buffer.
    var tiny: [4]u8 = undefined;
    try testing.expectError(error.NoSpaceLeft, unorm.sortKeyInto(a, &tiny, .{}, "hello"));
    var exact: [256]u8 = undefined;
    const written = try unorm.sortKeyInto(a, &exact, .{}, "hello");
    const alloc_key = try unorm.sortKeyAlloc(a, .{}, "hello");
    defer a.free(alloc_key);
    try testing.expectEqualSlices(u8, alloc_key, written);
}

// ---------------------------------------------------------------------
// IDNA adversarial inputs
// ---------------------------------------------------------------------

test "IDNA overlong labels and domains fail closed" {
    const a = testing.allocator;
    // 10,000-character label.
    var long_label: std.ArrayList(u8) = .empty;
    defer long_label.deinit(a);
    try long_label.appendNTimes(a, 'a', 10_000);
    try testing.expectError(error.LabelTooLong, unorm.toAsciiAlloc(a, .{}, long_label.items));
    const detailed = try unorm.toAsciiDetailedAlloc(a, .{}, long_label.items);
    defer a.free(detailed.text);
    try testing.expect(detailed.violations.label_length);
    try testing.expect(detailed.violations.domain_length);
    // A label that fits in Unicode form but not after
    // Punycode encoding: 57 U-label chars -> 67 A-label
    // octets.
    var wide: std.ArrayList(u8) = .empty;
    defer wide.deinit(a);
    try wide.appendSlice(a, "1234567890");
    for (0..47) |_| try wide.appendSlice(a, "\u{00E4}");
    const wide_result = try unorm.toAsciiDetailedAlloc(a, .{}, wide.items);
    defer a.free(wide_result.text);
    try testing.expect(wide_result.violations.label_length);
    try testing.expect(!wide_result.violations.domain_length);
    // 1 MiB of well-formed labels: the domain length
    // limit fires.
    var many: std.ArrayList(u8) = .empty;
    defer many.deinit(a);
    while (many.items.len < 1024 * 1024) try many.appendSlice(a, "abc.");
    try many.appendSlice(a, "abc");
    try testing.expectError(error.DomainTooLong, unorm.toAsciiAlloc(a, .{}, many.items));
}

test "IDNA embedded controls and NUL" {
    const a = testing.allocator;
    // U+0000 is valid in the mapping table; the STD3
    // rules reject it, and the strict conversion reports
    // the STD3 class.
    try testing.expectError(
        error.Std3Violation,
        unorm.toAsciiAlloc(a, .{ .use_std3_ascii_rules = true }, "a\x00b.example"),
    );
    const detailed = try unorm.toAsciiDetailedAlloc(a, .{ .use_std3_ascii_rules = true }, "a\x00b.example");
    defer a.free(detailed.text);
    try testing.expect(detailed.violations.std3);
    try testing.expect(!detailed.violations.disallowed);
    // C1 controls are disallowed by the mapping table.
    try testing.expectError(error.DisallowedCodePoint, unorm.toAsciiAlloc(a, .{}, "a\u{0085}b.example"));
    // Ill-formed UTF-8 is rejected outright.
    try testing.expectError(error.InvalidUtf8, unorm.toAsciiAlloc(a, .{}, "a\xFF.example"));
    try testing.expectError(error.InvalidUtf8, unorm.toUnicodeAlloc(a, .{}, "xn--\xC3\x28"));
}

test "IDNA bidi rule violations" {
    const a = testing.allocator;
    // RTL label with both EN and AN: B4.
    var v = try unorm.validateDomain(a, .{}, "\u{05D0}0\u{0660}\u{05D0}.example");
    try testing.expect(v.bidi_4);
    // LTR label ending with ON in a Bidi domain: B6.
    v = try unorm.validateDomain(a, .{}, "a!\u{05D0}.example");
    try testing.expect(v.bidi_6);
    // Label starting with EN in a Bidi domain: B1.
    v = try unorm.validateDomain(a, .{}, "0a.\u{05D0}");
    try testing.expect(v.bidi_1);
    // RTL label containing an L code point: B2.
    v = try unorm.validateDomain(a, .{}, "\u{05D0}a\u{05D0}.example");
    try testing.expect(v.bidi_2);
    // RTL label ending with ET: B3.
    v = try unorm.validateDomain(a, .{}, "\u{05D0}!.\u{05D0}");
    try testing.expect(v.bidi_3);
    // No bidi checks outside a Bidi domain.
    v = try unorm.validateDomain(a, .{}, "0a.example");
    try testing.expect(!v.bidi_1 and !v.any());
    // check_bidi=false suppresses the criteria.
    v = try unorm.validateDomain(a, .{ .check_bidi = false }, "0a.\u{05D0}");
    try testing.expect(!v.bidi_1);
}

test "IDNA CONTEXTJ edge cases" {
    const a = testing.allocator;
    // ZWNJ at label start: C1.
    var v = try unorm.validateDomain(a, .{}, "\u{200C}abc.example");
    try testing.expect(v.contextj_zwnj);
    // ZWNJ between joining types L and R (Arabic beh +
    // ZWNJ + beh): valid.
    v = try unorm.validateDomain(a, .{}, "\u{0628}\u{200C}\u{0628}.example");
    try testing.expect(!v.contextj_zwnj);
    // ZWNJ after a transparent mark only: the backward
    // scan skips T and finds no L/D: C1.
    v = try unorm.validateDomain(a, .{}, "a\u{064B}\u{200C}\u{0628}.example");
    try testing.expect(v.contextj_zwnj);
    // ZWNJ after virama: valid without the joining scan.
    v = try unorm.validateDomain(a, .{}, "\u{0915}\u{094D}\u{200C}\u{0915}.example");
    try testing.expect(!v.contextj_zwnj);
    // ZWJ after a non-virama mark: C2.
    v = try unorm.validateDomain(a, .{}, "\u{0915}\u{0939}\u{200D}\u{0915}.example");
    try testing.expect(v.contextj_zwj);
    // check_joiners=false suppresses CONTEXTJ.
    v = try unorm.validateDomain(a, .{ .check_joiners = false }, "\u{200C}abc.example");
    try testing.expect(!v.contextj_zwnj);
}

test "IDNA CONTEXTO edge cases" {
    const a = testing.allocator;
    const opts = unorm.IdnaOptions{ .check_contexto = true };
    // Katakana middle dot without Japanese script: C7.
    var v = try unorm.validateDomain(a, opts, "a\u{30FB}b.example");
    try testing.expect(v.contexto_katakana_dot);
    v = try unorm.validateDomain(a, opts, "\u{30A2}\u{30FB}\u{30A2}.example");
    try testing.expect(!v.contexto_katakana_dot);
    // Arabic-Indic and Extended Arabic-Indic mixing: C8/C9.
    v = try unorm.validateDomain(a, opts, "\u{0627}\u{0660}\u{06F0}.example");
    try testing.expect(v.contexto_arabic_indic and v.contexto_extended_arabic_indic);
    // Greek lower numeral sign not followed by Greek: C4.
    v = try unorm.validateDomain(a, opts, "\u{0375}a.example");
    try testing.expect(v.contexto_greek_numeral);
    v = try unorm.validateDomain(a, opts, "\u{0375}\u{03B1}.example");
    try testing.expect(!v.contexto_greek_numeral);
    // Geresh not preceded by Hebrew: C5.
    v = try unorm.validateDomain(a, opts, "a\u{05F3}.example");
    try testing.expect(v.contexto_geresh);
    v = try unorm.validateDomain(a, opts, "\u{05D0}\u{05F3}\u{05EA}.example");
    try testing.expect(!v.contexto_geresh);
}

test "IDNA Punycode bombs fail safely" {
    const a = testing.allocator;
    // Overflow bomb: long run of the largest digit.
    var bomb: std.ArrayList(u8) = .empty;
    defer bomb.deinit(a);
    try bomb.appendSlice(a, "xn--");
    try bomb.appendNTimes(a, '9', 10_000);
    try testing.expectError(error.PunycodeError, unorm.toUnicodeAlloc(a, .{}, bomb.items));
    // Expansion bomb: each 'a' inserts one code point;
    // output stays proportional to input and the label
    // length check fires.
    var expand: std.ArrayList(u8) = .empty;
    defer expand.deinit(a);
    try expand.appendSlice(a, "xn--");
    try expand.appendNTimes(a, 'a', 100_000);
    const result = try unorm.toUnicodeDetailedAlloc(a, .{}, expand.items);
    defer a.free(result.text);
    try testing.expect(result.text.len > 100_000);
    const ascii = try unorm.toAsciiDetailedAlloc(a, .{}, expand.items);
    defer a.free(ascii.text);
    try testing.expect(ascii.violations.label_length);
    // Non-ASCII inside an A-label: P4, label unchanged.
    const non_ascii = try unorm.toUnicodeDetailedAlloc(a, .{}, "xn--a-\u{00E4}.example");
    defer a.free(non_ascii.text);
    try testing.expect(non_ascii.violations.punycode);
    try testing.expectEqualSlices(u8, "xn--a-\u{00E4}.example", non_ascii.text);
    // Surrogate code points cannot be encoded: A3.
    const surrogate = try unorm.toAsciiCodePointsAlloc(a, .{}, &.{ 'a', 0xD900, 'z' });
    defer a.free(surrogate.code_points);
    try testing.expect(surrogate.violations.punycode_encode);
    try testing.expect(surrogate.violations.disallowed);
}

test "IDNA empty inputs and root labels" {
    const a = testing.allocator;
    try testing.expectError(error.EmptyLabel, unorm.toUnicodeAlloc(a, .{}, ""));
    try testing.expectError(error.LabelTooLong, unorm.toAsciiAlloc(a, .{}, ""));
    // Trailing root label: fine for toUnicode, an empty
    // label for toAscii length verification.
    const uni = try unorm.toUnicodeAlloc(a, .{}, "example.com.");
    defer a.free(uni);
    try testing.expectEqualSlices(u8, "example.com.", uni);
    try testing.expectError(error.LabelTooLong, unorm.toAsciiAlloc(a, .{}, "example.com."));
    const relaxed = try unorm.toAsciiAlloc(a, .{ .verify_dns_length = false }, "example.com.");
    defer a.free(relaxed);
    try testing.expectEqualSlices(u8, "example.com.", relaxed);
    // Into-buffer variants report NoSpaceLeft.
    var tiny: [4]u8 = undefined;
    try testing.expectError(error.NoSpaceLeft, unorm.toAsciiInto(a, &tiny, .{}, "bücher.example"));
    var buf: [64]u8 = undefined;
    const written = try unorm.toAsciiInto(a, &buf, .{}, "bücher.example");
    try testing.expectEqualSlices(u8, "xn--bcher-kva.example", written);
}

// ---------------------------------------------------------------------
// Unicode 18 adversarial inputs
// ---------------------------------------------------------------------

test "line breaking under a soft-hyphen flood" {
    const a = testing.allocator;
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(a);
    // a SHY a SHY ... b: LB21 forbids the break before
    // each soft hyphen; the break after it is permitted
    // (LB20a applies only at word start).
    for (0..5000) |_| try input.appendSlice(a, "a\u{00AD}");
    try input.appendSlice(a, "b");
    var it = unorm.LineBreakIterator.init(input.items);
    var count: usize = 0;
    var pos: usize = 0;
    while (try it.next()) |span| {
        try testing.expectEqual(pos, span.start);
        pos = span.end;
        count += 1;
    }
    try testing.expectEqual(input.items.len, pos);
    try testing.expectEqual(@as(usize, 5001), count);

    // A word-initial run of soft hyphens: no break
    // before HH (LB21), and only the first HH is
    // word-initial, so the run forms one segment.
    input.clearRetainingCapacity();
    for (0..1000) |_| try input.appendSlice(a, "\u{00AD}");
    try input.appendSlice(a, "b");
    var it2 = unorm.LineBreakIterator.init(input.items);
    const first = (try it2.next()).?;
    try testing.expectEqual(@as(usize, 0), first.start);
    try testing.expectEqual(input.items.len - 1, first.end);
    const second = (try it2.next()).?;
    try testing.expectEqualStrings("b", input.items[second.start..second.end]);
    try testing.expectEqual(@as(?unorm.Span, null), try it2.next());
}

test "collation with FFFE segment floods under backwards secondary" {
    const a = testing.allocator;
    const opts = unorm.CollationOptions{
        .strength = .identical,
        .alternate = .non_ignorable,
        .backwards_secondary = true,
    };
    var x: std.ArrayList(u8) = .empty;
    defer x.deinit(a);
    var y: std.ArrayList(u8) = .empty;
    defer y.deinit(a);
    try x.appendSlice(a, "e\u{0301}");
    try y.appendSlice(a, "e");
    for (0..500) |_| {
        try x.appendSlice(a, "\u{FFFE}");
        try y.appendSlice(a, "\u{FFFE}");
    }
    try x.appendSlice(a, "e");
    try y.appendSlice(a, "e\u{0301}");
    // The accent sits in the first segment of x and the
    // last segment of y; segment-wise backwards
    // comparison decides on the first segment.
    try testing.expectEqual(std.math.Order.gt, try unorm.collateCompare(a, opts, x.items, y.items));
    const kx = try unorm.sortKeyAlloc(a, opts, x.items);
    defer a.free(kx);
    const ky = try unorm.sortKeyAlloc(a, opts, y.items);
    defer a.free(ky);
    try testing.expectEqual(std.math.Order.gt, std.mem.order(u8, kx, ky));
    // U+0001 interleaved with U+FFFE at identical
    // strength: levels 1-3 tie, identical weights
    // decide, and sort keys agree.
    const p = "\u{0001}\u{FFFE}\u{0001}\u{FFFE}a";
    const q = "\u{FFFE}\u{FFFE}a";
    try testing.expectEqual(std.math.Order.gt, try unorm.collateCompare(a, opts, p, q));
    const kp = try unorm.sortKeyAlloc(a, opts, p);
    defer a.free(kp);
    const kq = try unorm.sortKeyAlloc(a, opts, q);
    defer a.free(kq);
    try testing.expectEqual(std.math.Order.gt, std.mem.order(u8, kp, kq));
}

test "new scripts at 1 MiB: normalize, segment, collate" {
    const a = testing.allocator;
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(a);
    // Jurchen, Seal, Proto-Cuneiform, Tangut, Khitan.
    const unit = "\u{18E00}\u{18E01}\u{3D000}\u{3D001}\u{125A8}\u{125A9}\u{17000}\u{18B00}";
    while (input.items.len < 1024 * 1024) try input.appendSlice(a, unit);
    // No decompositions: NFC and NFD are the identity.
    const nfc = try unorm.normalizeAlloc(a, .nfc, input.items, .strict);
    defer a.free(nfc);
    try testing.expectEqualSlices(u8, input.items, nfc);
    const nfd = try unorm.normalizeAlloc(a, .nfd, input.items, .strict);
    defer a.free(nfd);
    try testing.expectEqualSlices(u8, input.items, nfd);
    // Word segmentation covers the input exactly.
    var words = unorm.WordIterator.init(input.items);
    var pos: usize = 0;
    while (try words.next()) |span| {
        try testing.expectEqual(pos, span.start);
        pos = span.end;
    }
    try testing.expectEqual(input.items.len, pos);
    // Line breaking covers the input exactly.
    var lines = unorm.LineBreakIterator.init(input.items);
    pos = 0;
    while (try lines.next()) |span| {
        try testing.expectEqual(pos, span.start);
        pos = span.end;
    }
    try testing.expectEqual(input.items.len, pos);
    // Collation: self-equality and prefix order.
    const opts = unorm.CollationOptions{ .strength = .identical };
    try testing.expectEqual(std.math.Order.eq, try unorm.collateCompare(a, opts, input.items, input.items));
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, opts, input.items[0 .. input.items.len - unit.len], input.items));
}

test "IDNA with Unicode 18 scripts" {
    const a = testing.allocator;
    // Jurchen and Seal labels are valid and round-trip.
    const jurchen = try unorm.toAsciiAlloc(a, .{}, "\u{18E00}\u{18E01}\u{18E02}.example");
    defer a.free(jurchen);
    try testing.expect(std.mem.startsWith(u8, jurchen, "xn--"));
    const back = try unorm.toUnicodeAlloc(a, .{}, jurchen);
    defer a.free(back);
    try testing.expectEqualStrings("\u{18E00}\u{18E01}\u{18E02}.example", back);
    const seal = try unorm.toAsciiAlloc(a, .{}, "\u{3D000}\u{3D001}.example");
    defer a.free(seal);
    const seal_back = try unorm.toUnicodeAlloc(a, .{}, seal);
    defer a.free(seal_back);
    try testing.expectEqualStrings("\u{3D000}\u{3D001}.example", seal_back);
    // A label of many distinct Seal characters expands
    // past the 63-octet A-label limit and fails closed.
    var label: std.ArrayList(u8) = .empty;
    defer label.deinit(a);
    var cp: u21 = 0x3D000;
    while (cp < 0x3D000 + 64) : (cp += 1) {
        var enc: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(cp, &enc) catch unreachable;
        try label.appendSlice(a, enc[0..len]);
    }
    try label.appendSlice(a, ".example");
    try testing.expectError(error.LabelTooLong, unorm.toAsciiAlloc(a, .{}, label.items));
}
