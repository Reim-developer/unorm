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
