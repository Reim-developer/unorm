//! Property and differential tests:
//! - streaming output is invariant under input chunking
//!   (exhaustive two-chunk splits over the conformance corpus,
//!   randomized splits over the differential corpus),
//! - streaming and one-shot normalization agree,
//! - differential agreement with Python unicodedata (Unicode
//!   15.0.0 oracle; corpus restricted to code points assigned in
//!   15.0.0, whose mappings are stable across versions),
//! - idempotence and quick-check soundness properties.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

const normalization_test = @embedFile("NormalizationTest.txt");
const differential_data = @embedFile("differential.txt");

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

fn parseCpList(s: []const u8, out: *std.ArrayList(u8)) !void {
    var it = std.mem.splitScalar(u8, std.mem.trim(u8, s, " \t"), ' ');
    while (it.next()) |tok| {
        if (tok.len == 0) continue;
        const cp = try std.fmt.parseInt(u21, tok, 16);
        var enc: [4]u8 = undefined;
        const len = encodeCp(cp, &enc);
        try out.appendSlice(testing.allocator, enc[0..len]);
    }
}

/// Run the streaming normalizer over `chunks` and compare with
/// the one-shot result.
fn expectStreamingEquals(
    comptime form: unorm.Form,
    chunks: []const []const u8,
    expected: []const u8,
) !void {
    var norm = unorm.Normalizer(form, .{}).init();
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    var out_buf: [64]u8 = undefined;
    for (chunks) |chunk| {
        var consumed: usize = 0;
        while (consumed < chunk.len) {
            const r = try norm.write(chunk[consumed..], &out_buf);
            consumed += r.consumed;
            try got.appendSlice(testing.allocator, out_buf[0..r.written]);
            if (r.consumed == 0 and r.written == 0) return error.StreamStalled;
        }
    }
    while (!norm.isFlushed()) {
        const n = try norm.flush(&out_buf);
        try got.appendSlice(testing.allocator, out_buf[0..n]);
    }
    if (!std.mem.eql(u8, expected, got.items)) {
        std.debug.print("streaming mismatch: form={s} expected={x} got={x}\n", .{
            @tagName(form), expected, got.items,
        });
        return error.StreamingMismatch;
    }
}

fn checkAllSplits(comptime form: unorm.Form, input: []const u8) !void {
    const expected = try unorm.normalizeAlloc(testing.allocator, form, input, .strict);
    defer testing.allocator.free(expected);
    // Single chunk.
    try expectStreamingEquals(form, &.{input}, expected);
    // Every two-chunk split.
    var split: usize = 0;
    while (split <= input.len) : (split += 1) {
        try expectStreamingEquals(form, &.{ input[0..split], input[split..] }, expected);
    }
    // Byte-at-a-time.
    {
        var chunks: [512][]const u8 = undefined;
        if (input.len <= chunks.len) {
            for (0..input.len) |i| chunks[i] = input[i..][0..1];
            try expectStreamingEquals(form, chunks[0..input.len], expected);
        }
    }
}

test "chunk-boundary invariance over NormalizationTest corpus" {
    var lines = std.mem.splitScalar(u8, normalization_test, '\n');
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    var case_count: usize = 0;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == '@') continue;
        const data = if (std.mem.indexOfScalar(u8, line, '#')) |i| line[0..i] else line;
        var fields = std.mem.splitScalar(u8, data, ';');
        const first = fields.next() orelse continue;
        input.clearRetainingCapacity();
        try parseCpList(first, &input);
        case_count += 1;
        try checkAllSplits(.nfc, input.items);
        try checkAllSplits(.nfd, input.items);
        try checkAllSplits(.nfkc, input.items);
        try checkAllSplits(.nfkd, input.items);
    }
    std.debug.print("chunk invariance: {d} conformance inputs x 4 forms, all splits passed\n", .{case_count});
}

fn expectMapperEquals(
    comptime kind: unorm.CaseKind,
    input: []const u8,
    expected: []const u8,
    random: std.Random,
) !void {
    var mapper = unorm.CaseMapper(kind, .{}).init();
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(testing.allocator);
    var out: [8]u8 = undefined;
    var pos: usize = 0;
    while (pos < input.len) {
        const step = random.intRangeAtMost(usize, 1, 5);
        const end = @min(input.len, pos + step);
        var chunk = input[pos..end];
        while (chunk.len > 0) {
            const r = try mapper.write(chunk, &out, .strict);
            try result.appendSlice(testing.allocator, out[0..r.written]);
            chunk = chunk[r.consumed..];
            if (r.consumed == 0 and r.written == 0) return error.NoProgress;
        }
        pos = end;
    }
    while (!mapper.isFlushed()) {
        const n = try mapper.flush(&out, .strict);
        try result.appendSlice(testing.allocator, out[0..n]);
    }
    try testing.expectEqualSlices(u8, expected, result.items);
}

test "differential agreement with Python unicodedata" {
    var lines = std.mem.splitScalar(u8, differential_data, '\n');
    var cols: [9]std.ArrayList(u8) = .{ .empty, .empty, .empty, .empty, .empty, .empty, .empty, .empty, .empty };
    defer for (&cols) |*c| c.deinit(testing.allocator);
    var case_count: usize = 0;
    var rng = std.Random.DefaultPrng.init(0x5EED);
    const random = rng.random();

    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        var fields = std.mem.splitScalar(u8, line, ';');
        var f: usize = 0;
        while (fields.next()) |field| : (f += 1) {
            if (f >= 9) break;
            cols[f].clearRetainingCapacity();
            try parseCpList(field, &cols[f]);
        }
        if (f < 9) continue;
        case_count += 1;
        const input = cols[0].items;

        const forms = [_]unorm.Form{ .nfc, .nfd, .nfkc, .nfkd };
        inline for (forms, 1..) |form, ci| {
            const got = unorm.normalizeAlloc(testing.allocator, form, input, .strict) catch |err| {
                std.debug.print("normalize error case {d}: form={s} input={x} err={s}\n", .{ case_count, @tagName(form), input, @errorName(err) });
                return err;
            };
            defer testing.allocator.free(got);
            if (!std.mem.eql(u8, cols[ci].items, got)) {
                std.debug.print("differential mismatch: form={s} input={x} expected={x} got={x}\n", .{
                    @tagName(form), input, cols[ci].items, got,
                });
                return error.DifferentialMismatch;
            }
            // isNormalized agrees with the oracle result.
            try testing.expectEqual(std.mem.eql(u8, input, got), unorm.isNormalized(form, input));
            // Randomized chunk splits agree with one-shot.
            var chunks: [16][]const u8 = undefined;
            var chunk_count: usize = 0;
            var pos: usize = 0;
            while (pos < input.len and chunk_count < chunks.len - 1) {
                const step = random.intRangeAtMost(usize, 1, 7);
                const end = @min(input.len, pos + step);
                chunks[chunk_count] = input[pos..end];
                chunk_count += 1;
                pos = end;
            }
            if (pos < input.len) {
                chunks[chunk_count] = input[pos..];
                chunk_count += 1;
            }
            switch (form) {
                .nfc => try expectStreamingEquals(.nfc, chunks[0..chunk_count], got),
                .nfd => try expectStreamingEquals(.nfd, chunks[0..chunk_count], got),
                .nfkc => try expectStreamingEquals(.nfkc, chunks[0..chunk_count], got),
                .nfkd => try expectStreamingEquals(.nfkd, chunks[0..chunk_count], got),
            }
        }

        // Case folding agreement and idempotence.
        const folded = try unorm.foldFullAlloc(testing.allocator, input, .strict);
        defer testing.allocator.free(folded);
        if (!std.mem.eql(u8, cols[5].items, folded)) {
            std.debug.print("casefold mismatch: input={x} expected={x} got={x}\n", .{
                input, cols[5].items, folded,
            });
            return error.CasefoldMismatch;
        }
        const refolded = try unorm.foldFullAlloc(testing.allocator, folded, .strict);
        defer testing.allocator.free(refolded);
        try testing.expectEqualSlices(u8, folded, refolded);

        // Case mapping agreement (whole-string upper/lower,
        // per-code-point titlecase), idempotence, and
        // streaming chunk invariance.
        const upper = try unorm.toUpperAlloc(testing.allocator, input, .strict);
        defer testing.allocator.free(upper);
        if (!std.mem.eql(u8, cols[6].items, upper)) {
            std.debug.print("upper mismatch: input={x} expected={x} got={x}\n", .{
                input, cols[6].items, upper,
            });
            return error.UpperMismatch;
        }
        const lower = try unorm.toLowerAlloc(testing.allocator, input, .strict);
        defer testing.allocator.free(lower);
        if (!std.mem.eql(u8, cols[7].items, lower)) {
            std.debug.print("lower mismatch: input={x} expected={x} got={x}\n", .{
                input, cols[7].items, lower,
            });
            return error.LowerMismatch;
        }
        var title_cps: std.ArrayList(u8) = .empty;
        defer title_cps.deinit(testing.allocator);
        {
            var view = std.unicode.Utf8View.initUnchecked(input);
            var it = view.iterator();
            while (it.nextCodepoint()) |cp| {
                var buf: [3]u21 = undefined;
                for (unorm.titleCp(cp, &buf)) |mapped| {
                    var enc: [4]u8 = undefined;
                    const len = encodeCp(mapped, &enc);
                    try title_cps.appendSlice(testing.allocator, enc[0..len]);
                }
            }
        }
        if (!std.mem.eql(u8, cols[8].items, title_cps.items)) {
            std.debug.print("titleCp mismatch: input={x} expected={x} got={x}\n", .{
                input, cols[8].items, title_cps.items,
            });
            return error.TitleMismatch;
        }
        const reupper = try unorm.toUpperAlloc(testing.allocator, upper, .strict);
        defer testing.allocator.free(reupper);
        try testing.expectEqualSlices(u8, upper, reupper);
        const relower = try unorm.toLowerAlloc(testing.allocator, lower, .strict);
        defer testing.allocator.free(relower);
        try testing.expectEqualSlices(u8, lower, relower);
        const title = try unorm.toTitleAlloc(testing.allocator, input, .strict);
        defer testing.allocator.free(title);
        const retitle = try unorm.toTitleAlloc(testing.allocator, title, .strict);
        defer testing.allocator.free(retitle);
        try testing.expectEqualSlices(u8, title, retitle);
        try expectMapperEquals(.lower, input, lower, random);
        try expectMapperEquals(.title, input, title, random);

        // Idempotence and cross-form identities.
        const nfc = try unorm.normalizeAlloc(testing.allocator, .nfc, input, .strict);
        defer testing.allocator.free(nfc);
        const nfc2 = try unorm.normalizeAlloc(testing.allocator, .nfc, nfc, .strict);
        defer testing.allocator.free(nfc2);
        try testing.expectEqualSlices(u8, nfc, nfc2);
        const nfd = try unorm.normalizeAlloc(testing.allocator, .nfd, input, .strict);
        defer testing.allocator.free(nfd);
        const nfc_of_nfd = try unorm.normalizeAlloc(testing.allocator, .nfc, nfd, .strict);
        defer testing.allocator.free(nfc_of_nfd);
        try testing.expectEqualSlices(u8, nfc, nfc_of_nfd);
    }
    std.debug.print("differential: {d} cases passed (normalize x4, casefold, case mapping, streaming splits, properties)\n", .{case_count});
    try testing.expectEqual(@as(usize, 20000), case_count);
}

// ---------------------------------------------------------------------
// Collation and IDNA properties
// ---------------------------------------------------------------------

test "collation is invariant under canonical equivalence" {
    // Over the differential corpus: collate(x) ==
    // collate(NFC(x)) == collate(NFD(x)) at identical
    // strength under both alternates.
    var lines = std.mem.splitScalar(u8, differential_data, '\n');
    var cols: [3]std.ArrayList(u8) = .{ .empty, .empty, .empty };
    defer for (&cols) |*c| c.deinit(testing.allocator);
    var case_count: usize = 0;
    const option_sets = [_]unorm.CollationOptions{
        .{ .strength = .identical, .alternate = .non_ignorable },
        .{ .strength = .identical, .alternate = .shifted },
        .{ .strength = .identical, .alternate = .blanked },
        .{ .strength = .identical, .alternate = .shift_trimmed },
    };
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        var fields = std.mem.splitScalar(u8, line, ';');
        var f: usize = 0;
        while (fields.next()) |field| : (f += 1) {
            if (f >= 3) break;
            cols[f].clearRetainingCapacity();
            try parseCpList(field, &cols[f]);
        }
        if (f < 3) continue;
        case_count += 1;
        for (option_sets) |options| {
            const key_input = try unorm.sortKeyAlloc(testing.allocator, options, cols[0].items);
            defer testing.allocator.free(key_input);
            const key_nfc = try unorm.sortKeyAlloc(testing.allocator, options, cols[1].items);
            defer testing.allocator.free(key_nfc);
            const key_nfd = try unorm.sortKeyAlloc(testing.allocator, options, cols[2].items);
            defer testing.allocator.free(key_nfd);
            if (!std.mem.eql(u8, key_input, key_nfc) or !std.mem.eql(u8, key_input, key_nfd)) {
                std.debug.print("collation invariance mismatch case {d}: input={x} nfc={x} nfd={x}\n", .{
                    case_count, cols[0].items, cols[1].items, cols[2].items,
                });
                return error.CollationInvarianceMismatch;
            }
            try testing.expectEqual(
                std.math.Order.eq,
                try unorm.collateCompare(testing.allocator, options, cols[0].items, cols[1].items),
            );
        }
    }
    std.debug.print("collation invariance: {d} cases x {d} option sets passed\n", .{ case_count, option_sets.len });
    try testing.expectEqual(@as(usize, 20000), case_count);
}

const collation_pool = [_]u21{
    'a',    'b',    'e',    'z',    'A',    'B',     'Z',    '0',    '9',     ' ',      '-',    '_',    '.',
    0x00E0, 0x00E9, 0x00FC, 0x00C4, 0x00DF, 0x00E6,  0x0153, 0x0300, 0x0301,  0x0308,   0x0327, 0x034F, 0x0391,
    0x03B1, 0x03C3, 0x03C2, 0x0416, 0x0436, 0x05D0,  0x0627, 0x0915, 0x0939,  0x0F71,   0x0F80, 0x4E2D, 0x6587,
    0x65E5, 0x672C, 0xAC00, 0xD55C, 0xFF21, 0x1F600, 0x200D, 0xFE0F, 0xE0001, 0x10FFFF, 0x034F, 0x00AD, 0xFFFB,
};

fn randomCollationString(rand: std.Random, buf: []u21) []u21 {
    const len = rand.uintLessThan(usize, 12);
    for (buf[0..len]) |*cp| {
        cp.* = collation_pool[rand.uintLessThan(usize, collation_pool.len)];
    }
    return buf[0..len];
}

test "sort key order agrees with compare order" {
    var rng = std.Random.DefaultPrng.init(0xC011A7E);
    const rand = rng.random();
    const option_sets = [_]unorm.CollationOptions{
        .{ .strength = .primary, .alternate = .non_ignorable },
        .{ .strength = .secondary, .alternate = .shifted },
        .{ .strength = .tertiary, .alternate = .non_ignorable },
        .{ .strength = .quaternary, .alternate = .shifted },
        .{ .strength = .identical, .alternate = .shifted },
        .{ .strength = .identical, .alternate = .blanked },
        .{ .strength = .identical, .alternate = .shift_trimmed },
        .{ .strength = .tertiary, .alternate = .non_ignorable, .backwards_secondary = true },
        .{ .strength = .quaternary, .alternate = .shifted, .case_level = true },
        .{ .strength = .tertiary, .alternate = .non_ignorable, .case_first = .upper },
    };
    var buf_a: [12]u21 = undefined;
    var buf_b: [12]u21 = undefined;
    var buf_c: [12]u21 = undefined;
    for (option_sets) |options| {
        for (0..3000) |_| {
            const a = randomCollationString(rand, &buf_a);
            const b = randomCollationString(rand, &buf_b);
            const c = randomCollationString(rand, &buf_c);
            const key_a = try unorm.sortKeyCodePointsAlloc(testing.allocator, options, a);
            defer testing.allocator.free(key_a);
            const key_b = try unorm.sortKeyCodePointsAlloc(testing.allocator, options, b);
            defer testing.allocator.free(key_b);
            const key_c = try unorm.sortKeyCodePointsAlloc(testing.allocator, options, c);
            defer testing.allocator.free(key_c);
            const key_order = std.mem.order(u8, key_a, key_b);
            const cmp = try unorm.collateCompareCodePoints(testing.allocator, options, a, b);
            if (key_order != cmp) {
                std.debug.print("key/compare disagreement: a={any} b={any} key={} cmp={}\n", .{ a, b, key_order, cmp });
                return error.KeyCompareDisagreement;
            }
            // Antisymmetry.
            const cmp_ba = try unorm.collateCompareCodePoints(testing.allocator, options, b, a);
            try testing.expectEqual(cmp.invert(), cmp_ba);
            // Transitivity through keys.
            const ab = std.mem.order(u8, key_a, key_b);
            const bc = std.mem.order(u8, key_b, key_c);
            const ac = std.mem.order(u8, key_a, key_c);
            if (ab != .gt and bc != .gt) try testing.expect(ac != .gt);
            if (ab == .eq and bc == .eq) try testing.expect(ac == .eq);
        }
    }
    std.debug.print("sort key/compare agreement: {d} option sets x 3000 triples passed\n", .{option_sets.len});
}

const idna_pool = [_]u21{
    'a',    'b',    'z',    'A',    'Z',    '0',    '9',    '-',    '_',    0x00E0, 0x00E9, 0x00FC,
    0x00DF, 0x00E6, 0x03B1, 0x03C3, 0x03C2, 0x05D0, 0x0627, 0x0644, 0x4E2D, 0x6587, 0x65E5, 0x0301,
    0x0308, 0x200C, 0x200D, 0x00B7, 0x30FB, 0x30A2, 0x0660, 0x06F0, 0x2488, 0x00AD, 0xFF21, 0x3002,
};

fn randomDomain(rand: std.Random, buf: []u21) []u21 {
    var len: usize = 0;
    const labels = 1 + rand.uintLessThan(usize, 3);
    for (0..labels) |li| {
        if (li > 0) {
            buf[len] = '.';
            len += 1;
        }
        const n = rand.uintLessThan(usize, 8);
        for (0..n) |_| {
            buf[len] = idna_pool[rand.uintLessThan(usize, idna_pool.len)];
            len += 1;
        }
    }
    return buf[0..len];
}

test "IDNA processing is idempotent and round-trips" {
    var rng = std.Random.DefaultPrng.init(0x1D4A);
    const rand = rng.random();
    var buf: [32]u21 = undefined;
    for (0..5000) |_| {
        const domain = randomDomain(rand, &buf);
        for ([_]bool{ false, true }) |transitional| {
            const options = unorm.IdnaOptions{ .transitional = transitional };
            const uni = try unorm.toUnicodeCodePointsAlloc(testing.allocator, options, domain);
            defer testing.allocator.free(uni.code_points);
            // toUnicode is idempotent.
            const uni2 = try unorm.toUnicodeCodePointsAlloc(testing.allocator, options, uni.code_points);
            defer testing.allocator.free(uni2.code_points);
            if (!std.mem.eql(u21, uni.code_points, uni2.code_points)) {
                std.debug.print("toUnicode not idempotent: in={any} once={any} twice={any}\n", .{
                    domain, uni.code_points, uni2.code_points,
                });
                return error.IdnaNotIdempotent;
            }
            // toAscii of the Unicode form is a fixed point
            // under toAscii . toUnicode.
            const ascii = try unorm.toAsciiCodePointsAlloc(testing.allocator, options, domain);
            defer testing.allocator.free(ascii.code_points);
            const back = try unorm.toUnicodeCodePointsAlloc(testing.allocator, options, ascii.code_points);
            defer testing.allocator.free(back.code_points);
            const ascii2 = try unorm.toAsciiCodePointsAlloc(testing.allocator, options, back.code_points);
            defer testing.allocator.free(ascii2.code_points);
            if (!std.mem.eql(u21, ascii.code_points, ascii2.code_points)) {
                std.debug.print("IDNA round trip mismatch: in={any} ascii={any} back={any} ascii2={any}\n", .{
                    domain, ascii.code_points, back.code_points, ascii2.code_points,
                });
                return error.IdnaRoundTripMismatch;
            }
            // A violation-free ASCII form round-trips
            // exactly through Unicode.
            if (!ascii.violations.any()) {
                try testing.expect(!back.violations.any());
                const ascii3 = try unorm.toAsciiCodePointsAlloc(testing.allocator, options, back.code_points);
                defer testing.allocator.free(ascii3.code_points);
                try testing.expectEqualSlices(u21, ascii.code_points, ascii3.code_points);
            }
        }
    }
    std.debug.print("IDNA idempotence/round-trip: 5000 domains x 2 modes passed\n", .{});
}
