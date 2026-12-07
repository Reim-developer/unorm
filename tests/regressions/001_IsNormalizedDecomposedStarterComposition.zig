//! Regression 001: isNormalized reported true for text whose
//! normalization composes across a decomposition boundary.
//!
//! Bug: isNormalizedExact delimited segments over input code
//! points. Decomposition can produce starters that compose with
//! the preceding segment (Gurung Khema vowel signs U+1611E and
//! U+16123, both ccc=0: NFC of the pair is the single code point
//! U+16126, via decomposition of U+16123 to U+1611E U+1611F and
//! two composition steps). Segmenting before decomposition
//! missed the composition and returned true.
//!
//! Failing behavior: isNormalized(.nfc, "\u{1611e}\u{16123}")
//! returned true; NormalizationTest.txt line for
//! 1611E 16123 (NFC = 16126) caught it.
//!
//! Fix: isNormalizedExact delimits segments in decomposed
//! space and compares generated output against the input byte
//! stream.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "regression 001: composition across decomposition boundary" {
    try testing.expect(!unorm.isNormalized(.nfc, "\u{1611e}\u{16123}"));
    try testing.expect(unorm.isNormalized(.nfc, "\u{16126}"));
    const got = try unorm.normalizeAlloc(testing.allocator, .nfc, "\u{1611e}\u{16123}", .strict);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, "\u{16126}", got);
    // Hangul jamo composition is the same shape.
    try testing.expect(!unorm.isNormalized(.nfc, "\u{1100}\u{1161}"));
    try testing.expect(!unorm.isNormalized(.nfc, "\u{1100}\u{1161}\u{11a8}"));
    try testing.expect(unorm.isNormalized(.nfc, "\u{ac01}"));
}
