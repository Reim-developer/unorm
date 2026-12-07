//! Regression 008: an A-label decoding to an empty or
//! all-ASCII label was left unconverted.
//!
//! Bug: UTS #46 Section 4 step 4.3 (decoded label empty
//! or all-ASCII) kept the original A-label and recorded
//! the error. The reference processing replaces the label
//! with the decoded form, records the error, and skips
//! validation of the label.
//!
//! Failing behavior: toUnicode("xn--") returned "xn--"
//! with only the P4 violation instead of "" with P4 and
//! X4_2; toUnicode("xn--ASCII-") returned "xn--ascii-"
//! instead of "ascii" (IdnaTestV2 cases 436, 438, 440).
//!
//! Fix: step 4.3 replaces the label with the decoded
//! code points before recording the error.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "regression 008: A-label decoding to ASCII is replaced" {
    const a = testing.allocator;
    const result = try unorm.toUnicodeDetailedAlloc(a, .{}, "xn--ASCII-");
    defer a.free(result.text);
    try testing.expectEqualSlices(u8, "ascii", result.text);
    try testing.expect(result.violations.punycode);
    try testing.expectEqual(@as(usize, 1), result.violations.count());

    const empty = try unorm.toUnicodeDetailedAlloc(a, .{}, "xn--");
    defer a.free(empty.text);
    try testing.expectEqualSlices(u8, "", empty.text);
    try testing.expect(empty.violations.punycode);
    try testing.expect(empty.violations.empty_label);
}
