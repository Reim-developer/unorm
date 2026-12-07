//! Regression 009: Punycode decoding consumed a leading
//! delimiter.
//!
//! Bug: the decoder treated a leading '-' as the
//! basic/extended delimiter with an empty basic segment,
//! so decode("-") succeeded with empty output. RFC 3492
//! Section 6.2 consumes the delimiter only when the basic
//! segment is non-empty (b > 0); a leading delimiter is
//! an invalid digit and decoding must fail.
//!
//! Failing behavior: toUnicode("xn---") produced "" with
//! P4 and X4_2 (the label was treated as decoding to the
//! empty string) instead of leaving "xn---" unchanged
//! with P4 only (IdnaTestV2 case 437).
//!
//! Fix: the basic segment is consumed only when a
//! delimiter exists at a position greater than zero;
//! otherwise decoding starts at the first byte and '-'
//! fails digit decoding.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "regression 009: A-label with leading punycode delimiter is unchanged" {
    const a = testing.allocator;
    const result = try unorm.toUnicodeDetailedAlloc(a, .{}, "xn---");
    defer a.free(result.text);
    try testing.expectEqualSlices(u8, "xn---", result.text);
    try testing.expect(result.violations.punycode);
    try testing.expectEqual(@as(usize, 1), result.violations.count());

    // The strict entry point reports the punycode failure.
    try testing.expectError(
        error.PunycodeError,
        unorm.toUnicodeAlloc(a, .{}, "xn---"),
    );
}
