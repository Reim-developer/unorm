//! Regression 002: the streaming normalizer composed Hangul
//! jamo in decomposed forms (NFD/NFKD).
//!
//! Bug: Normalizer.feedCp merged an incoming starter into the
//! buffered segment starter whenever a composition pair existed,
//! without checking that the form composes. In NFD, the input
//! U+1100 U+1100 U+1161 U+11A8 produced U+1100 U+AC01 instead of
//! the unchanged jamo sequence.
//!
//! Failing behavior: streaming NFD output differed from one-shot
//! NFD output; the chunk-invariance property test over the
//! NormalizationTest corpus caught it.
//!
//! Fix: starter merging applies only to composed forms
//! (NFC/NFKC); decomposed forms finalize the segment at every
//! starter.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

fn streamAll(comptime form: unorm.Form, input: []const u8) ![]u8 {
    var norm = unorm.Normalizer(form, .{}).init();
    var got: std.ArrayList(u8) = .empty;
    errdefer got.deinit(testing.allocator);
    var out_buf: [32]u8 = undefined;
    var consumed: usize = 0;
    while (consumed < input.len) {
        const r = try norm.write(input[consumed..], &out_buf);
        consumed += r.consumed;
        try got.appendSlice(testing.allocator, out_buf[0..r.written]);
    }
    while (!norm.isFlushed()) {
        const n = try norm.flush(&out_buf);
        try got.appendSlice(testing.allocator, out_buf[0..n]);
    }
    return got.toOwnedSlice(testing.allocator);
}

test "regression 002: streaming NFD does not compose Hangul" {
    const input = "\u{1100}\u{1100}\u{1161}\u{11a8}";
    const nfd = try streamAll(.nfd, input);
    defer testing.allocator.free(nfd);
    try testing.expectEqualSlices(u8, input, nfd);
    const nfkd = try streamAll(.nfkd, input);
    defer testing.allocator.free(nfkd);
    try testing.expectEqualSlices(u8, input, nfkd);
    const nfc = try streamAll(.nfc, input);
    defer testing.allocator.free(nfc);
    try testing.expectEqualSlices(u8, "\u{1100}\u{ac01}", nfc);
}
