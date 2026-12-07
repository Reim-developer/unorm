//! Regression 012: implicit weights for unassigned
//! code points did not follow UTS #10 Section 10.1.3.
//!
//! Bug: a code point with no explicit DUCET entry
//! takes the two-element implicit weight
//! [AAAA.0020.0002][BBBB.0000.0000], where for the
//! residual class AAAA = FBC0 + (cp >> 15) and
//! BBBB = (cp & 0x7FFF) | 0x8000. The derivation must
//! hold for every code point without an entry,
//! including controls and unassigned code points, so
//! that implicit order follows code point order across
//! the 0x8000 boundary. Combined with the U+FFFE
//! identical-weight rule (regression 011), this places
//! a U+0001-bearing string after the same string
//! without it at identical strength, even though
//! U+0001 is completely ignorable at levels 1-3.
//!
//! Failing behavior: CollationTest cases pairing
//! U+0001 with U+FFFE inverted (4 cases in each of
//! CollationTest_NON_IGNORABLE and
//! CollationTest_SHIFTED at Unicode 18).
//!
//! Fix: implicit weights are computed from the
//! emitted per-class parameters (AAAA and base) with
//! the Section 10.1.3 formula; the residual class has
//! base 0, which yields the formula above.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "regression 012: implicit weights follow code point order" {
    const a = testing.allocator;
    const primary = unorm.CollationOptions{ .strength = .primary, .alternate = .non_ignorable };
    // U+0378 is unassigned: residual class, AAAA FBC0,
    // BBBB (0x0378 & 0x7FFF) | 0x8000 = 0x8378.
    const key = try unorm.sortKeyAlloc(a, primary, "\u{0378}");
    defer a.free(key);
    try testing.expectEqualSlices(u8, &.{ 0xFB, 0xC0, 0x83, 0x78 }, key);
    // Across the 0x8000 boundary and into the
    // supplementary planes, implicit order is code
    // point order.
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, primary, "\u{0378}", "\u{0379}"));
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, primary, "\u{0379}", "\u{1FFFE}"));
    // U+0001 is completely ignorable at levels 1-3, so
    // it ties with the empty string below identical
    // strength and separates only at the identical
    // level, after U+FFFE.
    const tertiary = unorm.CollationOptions{ .strength = .tertiary, .alternate = .non_ignorable };
    try testing.expectEqual(std.math.Order.eq, try unorm.collateCompare(a, tertiary, "\u{0001}", ""));
    const identical = unorm.CollationOptions{ .strength = .identical, .alternate = .non_ignorable };
    try testing.expectEqual(std.math.Order.gt, try unorm.collateCompare(a, identical, "\u{0001}", ""));
    // With U+FFFE on both sides levels 1-3 tie, and
    // the identical level places the U+0001-bearing
    // string after: [2, 0] against [0].
    try testing.expectEqual(std.math.Order.gt, try unorm.collateCompare(a, identical, "\u{0001}\u{FFFE}", "\u{FFFE}"));
}
