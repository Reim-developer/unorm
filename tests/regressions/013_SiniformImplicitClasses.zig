//! Regression 013: implicit-weight classes were
//! hardcoded to the Unicode 16 @implicitweights set.
//!
//! Bug: the generator and the runtime named the
//! Tangut, Tangut Components, and Nushu classes
//! (FB00-FB02) with their range bases written out in
//! code. Unicode 18 adds Khitan Small Script (FB03),
//! Jurchen (FB04), and Seal (FB05) classes; under the
//! hardcoded derivation, characters of the new scripts
//! fell into the residual class and collated at FBC0
//! instead of their siniform weights, and the next
//! Unicode bump would have broken the same way.
//!
//! Failing behavior: U+18E00 (Jurchen) and U+3D000
//! (Seal) took residual implicit weights under the
//! Unicode 18 DUCET.
//!
//! Fix: implicit classes are derived from the
//! @implicitweights ranges in allkeys.txt. The
//! generator emits one class per distinct AAAA value
//! with base = the minimum range low bound, and the
//! runtime computes weights from the emitted
//! parameters. A generator test proves that a
//! synthetic new class flows through the derivation.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "regression 013: Jurchen and Seal take siniform implicit weights" {
    const a = testing.allocator;
    const primary = unorm.CollationOptions{ .strength = .primary, .alternate = .non_ignorable };
    // First primary weight of each script's first
    // character: Tangut FB00, Khitan FB03, Jurchen
    // FB04, Seal FB05.
    const cases = [_]struct { cp: []const u8, aaaa: [2]u8 }{
        .{ .cp = "\u{17000}", .aaaa = .{ 0xFB, 0x00 } },
        .{ .cp = "\u{18B00}", .aaaa = .{ 0xFB, 0x03 } },
        .{ .cp = "\u{18E00}", .aaaa = .{ 0xFB, 0x04 } },
        .{ .cp = "\u{3D000}", .aaaa = .{ 0xFB, 0x05 } },
    };
    for (cases) |case| {
        const key = try unorm.sortKeyAlloc(a, primary, case.cp);
        defer a.free(key);
        try testing.expectEqualSlices(u8, &case.aaaa, key[0..2]);
    }
    // Siniform order follows the AAAA values, and every
    // siniform class precedes the Han core class FB40.
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, primary, "\u{17000}", "\u{18B00}"));
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, primary, "\u{18B00}", "\u{18E00}"));
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, primary, "\u{18E00}", "\u{3D000}"));
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, primary, "\u{3D000}", "\u{4E2D}"));
    // Within the Jurchen class, order follows code
    // point order from the class base 0x18E00.
    try testing.expectEqual(std.math.Order.lt, try unorm.collateCompare(a, primary, "\u{18E00}", "\u{18E01}"));
    const key = try unorm.sortKeyAlloc(a, primary, "\u{18E01}");
    defer a.free(key);
    try testing.expectEqualSlices(u8, &.{ 0xFB, 0x04, 0x80, 0x01 }, key);
}

test "regression 013: new scripts normalize and segment" {
    const a = testing.allocator;
    // Jurchen, Seal, and Proto-Cuneiform characters are
    // stable under NFC and NFD (no decompositions).
    // Jurchen and Seal have Word_Break=Other and
    // segment character by character; Proto-Cuneiform
    // numeric signs are ALetter and form one word.
    const samples = [_]struct { text: []const u8, words: usize }{
        .{ .text = "\u{18E00}\u{18E01}", .words = 2 },
        .{ .text = "\u{3D000}\u{3D001}", .words = 2 },
        .{ .text = "\u{125A8}\u{125A9}", .words = 1 },
    };
    for (samples) |sample| {
        const nfc = try unorm.normalizeAlloc(a, .nfc, sample.text, .strict);
        defer a.free(nfc);
        try testing.expectEqualStrings(sample.text, nfc);
        const nfd = try unorm.normalizeAlloc(a, .nfd, sample.text, .strict);
        defer a.free(nfd);
        try testing.expectEqualStrings(sample.text, nfd);
        var words = unorm.WordIterator.init(sample.text);
        var pos: usize = 0;
        var count: usize = 0;
        while (try words.next()) |span| {
            try testing.expectEqual(pos, span.start);
            pos = span.end;
            count += 1;
        }
        try testing.expectEqual(sample.text.len, pos);
        try testing.expectEqual(sample.words, count);
    }
}
