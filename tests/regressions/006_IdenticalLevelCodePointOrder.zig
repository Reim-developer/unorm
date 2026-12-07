//! Regression 006: the identical collation level ordered
//! supplementary code points before high BMP code points.
//!
//! Bug: the identical level (UTS #10 S3.10) was compared
//! and encoded as UTF-16 code units of the NFD string.
//! UTF-16 unit order places supplementary code points
//! (lead surrogates D800..DBFF) before BMP code points in
//! E000..FFFF, while the reference order compares code
//! points, under which every BMP code point precedes every
//! supplementary code point.
//!
//! Failing behavior: at identical strength,
//! {U+FE2F, U+0334} compared greater than
//! {U+0334, U+102E0} (CollationTest_NON_IGNORABLE cases
//! 362, 2443, 4114 and CollationTest_SHIFTED cases 630,
//! 1616), inverting the reference order; sort keys
//! disagreed with the reference ordering the same way.
//!
//! Fix: the identical level compares NFD code points
//! directly, and sort keys encode each code point in
//! three-byte big-endian form so byte order equals code
//! point order.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "regression 006: identical level uses code point order" {
    const a = testing.allocator;
    const opts = unorm.CollationOptions{ .strength = .identical, .alternate = .non_ignorable };

    // Both strings have empty primary level and equal
    // secondary/tertiary levels, so the identical level
    // decides: U+FE2F < U+102E0 as code points.
    const prev = [_]u21{ 0xFE2F, 0x0334 };
    const cur = [_]u21{ 0x0334, 0x102E0 };
    try testing.expectEqual(
        std.math.Order.lt,
        try unorm.collateCompareCodePoints(a, opts, &prev, &cur),
    );

    // Sort keys must agree with compare.
    const kp = try unorm.sortKeyCodePointsAlloc(a, opts, &prev);
    defer a.free(kp);
    const kc = try unorm.sortKeyCodePointsAlloc(a, opts, &cur);
    defer a.free(kc);
    try testing.expectEqual(std.math.Order.lt, std.mem.order(u8, kp, kc));

    // Same inversion class with a variable element: the
    // completely ignorable U+FFFB contributes no weights,
    // so U+FFFB U+0021 and U+102E0 U+0021 differ only at
    // the identical level, where U+FFFB < U+102E0.
    const prev2 = [_]u21{ 0xFFFB, 0x0021 };
    const cur2 = [_]u21{ 0x102E0, 0x0021 };
    try testing.expectEqual(
        std.math.Order.lt,
        try unorm.collateCompareCodePoints(a, opts, &prev2, &cur2),
    );
}
