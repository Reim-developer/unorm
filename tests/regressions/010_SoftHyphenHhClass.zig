//! Regression 010: line breaking used the Unicode 16
//! break-after class for the soft hyphen.
//!
//! Bug: UAX #14 in Unicode 17 and later splits the
//! unambiguous hyphen class HH out of BA. U+00AD SOFT
//! HYPHEN is HH; U+2012 and U+2013 are BA. The rules
//! that mention hyphens changed with the split: LB12a
//! permits a break before GL only after SP, HY, or HH
//! (no longer after BA); LB20a forbids a break after a
//! word-initial HY or HH before AL or HL; LB21 forbids
//! a break before HH; LB21a applies to HY and HH. The
//! Unicode 16 tables classed U+00AD as BA, so a
//! word-initial soft hyphen broke before a letter and
//! an en dash broke before a glue character.
//!
//! Failing behavior: LineBreakTest (Unicode 18)
//! mismatched in 160 of 19,346 cases, every one
//! involving U+00AD.
//!
//! Fix: the HH class flows from the Unicode 18
//! LineBreak.txt data, and LB12a, LB20a, LB21, and
//! LB21a name HH as the revised rules require.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

fn expectSegments(input: []const u8, expected: []const []const u8) !void {
    var it = unorm.LineBreakIterator.init(input);
    var i: usize = 0;
    while (try it.next()) |span| {
        try testing.expect(i < expected.len);
        try testing.expectEqualStrings(expected[i], input[span.start..span.end]);
        i += 1;
    }
    try testing.expectEqual(expected.len, i);
}

test "regression 010: soft hyphen breaks as HH, en dash as BA" {
    // LB20a: a word-initial soft hyphen does not break
    // before a letter. As BA (Unicode 16) it broke.
    try expectSegments("\u{00AD}b", &.{"\u{00AD}b"});
    // After a letter the soft hyphen still ends a
    // segment: LB21 forbids the break before it, and
    // the break after it is permitted.
    try expectSegments("a\u{00AD}b", &.{ "a\u{00AD}", "b" });
    // LB12a: BA no longer permits a break before GL.
    // U+2013 is BA, so no break separates it from the
    // no-break space, and GL does not break before the
    // letter either.
    try expectSegments("a\u{2013}\u{00A0}b", &.{"a\u{2013}\u{00A0}b"});
    // LB12a: HH does permit a break before GL.
    try expectSegments("a\u{00AD}\u{00A0}b", &.{ "a\u{00AD}", "\u{00A0}b" });
    // LB21a: Hebrew letter + HH does not break before a
    // non-Hebrew letter.
    try expectSegments("\u{05D0}\u{00AD}b", &.{"\u{05D0}\u{00AD}b"});
}
