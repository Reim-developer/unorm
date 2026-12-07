//! Regression 011: U+FFFE collated as an ordinary
//! variable element below the primary range.
//!
//! Bug: U+FFFE has the DUCET element [.0200.0020.0002]
//! without the variable marker. Its primary weight sits
//! below the variable band (0201..221F in Unicode 18),
//! on a reserved primary weight (UTS #10 Section
//! 10.1.5). The weighting derivation treated every
//! primary weight up to maxvariable as variable, so
//! U+FFFE lost its primary weight under the shifted
//! alternate and took quaternary weight 0200. Two
//! further U+FFFE rules were missing: its identical
//! weight is minimal, below every code point, and it
//! separates segments for backwards secondary
//! comparison (steps S3.6-S3.9).
//!
//! Failing behavior: CollationTest_SHIFTED mismatched
//! in 69 of 212,066 cases (every case containing
//! U+FFFE); at identical strength
//! {006C FFFE 1D165 0066 0032 0061} compared greater
//! than {006C 0001 FFFE 0066 0032 0061}, inverting the
//! reference order.
//!
//! Fix: variability comes from the per-element flag
//! emitted from the DUCET `*` marker; an unmarked
//! element on a reserved primary weight below the band
//! keeps levels 1-3 under shifted handling and carries
//! quaternary weight 0001. The identical weight of
//! U+FFFE is 0 (other code points map to cp + 1), and
//! backwards secondary comparison reverses within
//! U+FFFE-separated segments in forward segment order.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "regression 011: FFFE shifted key keeps primary, quaternary 0001" {
    const a = testing.allocator;
    const opts = unorm.CollationOptions{ .strength = .quaternary, .alternate = .shifted };
    const key = try unorm.sortKeyAlloc(a, opts, "\u{FFFE}");
    defer a.free(key);
    // L1 [0200], L2 [0020], L3 [0002], L4 [0001].
    const expected = [_]u8{
        0x02, 0x00, 0x00, 0x00,
        0x00, 0x20, 0x00, 0x00,
        0x00, 0x02, 0x00, 0x00,
        0x00, 0x01,
    };
    try testing.expectEqualSlices(u8, &expected, key);
}

test "regression 011: FFFE identical weight is minimal" {
    const a = testing.allocator;
    const opts = unorm.CollationOptions{ .strength = .identical, .alternate = .non_ignorable };
    // The CollationTest pair: levels 1-3 tie, and the
    // identical level decides by the minimal FFFE
    // weight, not by code point order (0001 < FFFE).
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(
        a,
        opts,
        "\u{006C}\u{FFFE}\u{1D165}\u{0066}\u{0032}\u{0061}",
        "\u{006C}\u{0001}\u{FFFE}\u{0066}\u{0032}\u{0061}",
    ));
    // The minimal weight decides only when levels 1-3
    // tie, which requires U+FFFE on both sides: here
    // U+0001 is ignorable at levels 1-3, and at the
    // identical level [97+1, 0] precedes [97+1, 2, 0].
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(
        a,
        opts,
        "a\u{FFFE}",
        "a\u{0001}\u{FFFE}",
    ));
    // Sort keys agree with compare at identical
    // strength.
    const ka = try unorm.sortKeyAlloc(a, opts, "a\u{FFFE}");
    defer a.free(ka);
    const kb = try unorm.sortKeyAlloc(a, opts, "a\u{0001}\u{FFFE}");
    defer a.free(kb);
    try testing.expectEqual(std.math.Order.lt, std.mem.order(u8, ka, kb));
}

test "regression 011: backwards secondary reverses within FFFE segments" {
    const a = testing.allocator;
    const opts = unorm.CollationOptions{
        .strength = .secondary,
        .alternate = .non_ignorable,
        .backwards_secondary = true,
    };
    // Secondary weights: e 0020, U+0301 0024, FFFE 0020.
    // Segment-wise: [0024 0020] 0020 [0020] against
    // [0020] 0020 [0024 0020]; the first weight decides,
    // 0024 > 0020. Reversing the whole string instead
    // would invert the result.
    try testing.expectEqual(std.math.Order.gt, try unorm.collateCompare(
        a,
        opts,
        "e\u{0301}\u{FFFE}e",
        "e\u{FFFE}e\u{0301}",
    ));
    // Sort keys agree with compare.
    const ka = try unorm.sortKeyAlloc(a, opts, "e\u{0301}\u{FFFE}e");
    defer a.free(ka);
    const kb = try unorm.sortKeyAlloc(a, opts, "e\u{FFFE}e\u{0301}");
    defer a.free(kb);
    try testing.expectEqual(std.math.Order.gt, std.mem.order(u8, ka, kb));
}
