//! Regression 007: shifted weighting gave primary-only
//! collation elements a quaternary weight.
//!
//! Bug: under the shifted alternate, every non-variable
//! element with a nonzero primary weight received the
//! quaternary weight 0xFFFF. Primary-only elements
//! (primary nonzero, secondary and tertiary zero), which
//! occur as the second element of implicit weight pairs
//! and in expansions such as U+3358, contribute no
//! quaternary weight in the reference weighting.
//!
//! Failing behavior: the shifted sort key of
//! "\u{3358}\u{0021}" had quaternary level
//! [FFFF FFFF FFFF 0269] instead of [FFFF FFFF 0269]
//! (CollationTest_SHIFTED case 27558; 9,789 cases in
//! total).
//!
//! Fix: a non-variable element with a nonzero primary
//! weight receives quaternary 0xFFFF only when its
//! tertiary weight is nonzero.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "regression 007: primary-only elements have no quaternary weight" {
    const a = testing.allocator;
    const opts = unorm.CollationOptions{ .strength = .quaternary, .alternate = .shifted };
    // U+3358 expands to [.2278.0020.0004][.FB40.0020.0004]
    // [.F0B9.0000.0000]; U+0021 is variable ([*0269...]).
    // Levels: L1 [2278 FB40 F0B9], L2 [0020 0020],
    // L3 [0004 0004], L4 [FFFF FFFF 0269]. (Primary
    // weights renumbered in Unicode 18.0.0; the guarded
    // behavior is unchanged.)
    const key = try unorm.sortKeyAlloc(a, opts, "\u{3358}\u{0021}");
    defer a.free(key);
    const expected = [_]u8{
        0x22, 0x78, 0xFB, 0x40, 0xF0, 0xB9, 0x00, 0x00,
        0x00, 0x20, 0x00, 0x20, 0x00, 0x00, 0x00, 0x04,
        0x00, 0x04, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF,
        0x02, 0x69,
    };
    try testing.expectEqualSlices(u8, &expected, key);
}
