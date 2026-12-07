//! UTF-8 decoding and encoding with explicit ill-formed input policy.
//!
//! Decoding follows the well-formed byte sequence table of the
//! Unicode Standard (Table 3-7). Ill-formed subsequences are
//! reported with the length of their maximal subpart, as defined by
//! the Unicode Standard's substitution policy: the longest prefix
//! of the ill-formed subsequence that could be the beginning of a
//! well-formed sequence.

const std = @import("std");

/// Result of decoding one code point from the front of a byte slice.
pub const DecodeResult = union(enum) {
    /// A well-formed sequence: code point and its byte length.
    ok: struct { cp: u21, len: u3 },
    /// An ill-formed subsequence; payload is the byte length of its
    /// maximal subpart (1 to 3).
    invalid: u3,
    /// The slice is a proper prefix of a well-formed sequence and
    /// more bytes are required to decide.
    incomplete,
};

/// Decode the first code point in `bytes`, which must be non-empty.
pub fn decode(bytes: []const u8) DecodeResult {
    std.debug.assert(bytes.len > 0);
    const b0 = bytes[0];
    if (b0 < 0x80) return .{ .ok = .{ .cp = b0, .len = 1 } };
    if (b0 < 0xC2) return .{ .invalid = 1 }; // 0x80..0xC1: continuation or overlong lead
    if (b0 < 0xE0) {
        // 2-byte sequence, second byte 0x80..0xBF.
        if (bytes.len < 2) return .incomplete;
        const b1 = bytes[1];
        if (b1 < 0x80 or b1 > 0xBF) return .{ .invalid = 1 };
        return .{ .ok = .{ .cp = (@as(u21, b0 & 0x1F) << 6) | (b1 & 0x3F), .len = 2 } };
    }
    if (b0 < 0xF0) {
        // 3-byte sequence with lead-dependent second-byte range.
        if (bytes.len < 2) return .incomplete;
        const b1 = bytes[1];
        const lo: u8 = if (b0 == 0xE0) 0xA0 else 0x80;
        const hi: u8 = if (b0 == 0xED) 0x9F else 0xBF;
        if (b1 < lo or b1 > hi) return .{ .invalid = 1 };
        if (bytes.len < 3) return .incomplete;
        const b2 = bytes[2];
        if (b2 < 0x80 or b2 > 0xBF) return .{ .invalid = 2 };
        return .{ .ok = .{ .cp = (@as(u21, b0 & 0x0F) << 12) | (@as(u21, b1 & 0x3F) << 6) | (b2 & 0x3F), .len = 3 } };
    }
    if (b0 <= 0xF4) {
        // 4-byte sequence with lead-dependent second-byte range.
        if (bytes.len < 2) return .incomplete;
        const b1 = bytes[1];
        const lo: u8 = if (b0 == 0xF0) 0x90 else 0x80;
        const hi: u8 = if (b0 == 0xF4) 0x8F else 0xBF;
        if (b1 < lo or b1 > hi) return .{ .invalid = 1 };
        if (bytes.len < 3) return .incomplete;
        const b2 = bytes[2];
        if (b2 < 0x80 or b2 > 0xBF) return .{ .invalid = 2 };
        if (bytes.len < 4) return .incomplete;
        const b3 = bytes[3];
        if (b3 < 0x80 or b3 > 0xBF) return .{ .invalid = 3 };
        return .{ .ok = .{ .cp = (@as(u21, b0 & 0x07) << 18) | (@as(u21, b1 & 0x3F) << 12) | (@as(u21, b2 & 0x3F) << 6) | (b3 & 0x3F), .len = 4 } };
    }
    return .{ .invalid = 1 }; // 0xF5..0xFF
}

/// Decode the last code point ending at `end` (exclusive) in
/// `bytes`. Returns null when `end` is 0. Used for backward
/// context scans; ill-formed trailing bytes decode as a single
/// byte with code point U+FFFD and `valid` false.
pub const BackwardResult = struct { cp: u21, start: usize, valid: bool };

pub fn decodeBackward(bytes: []const u8, end: usize) ?BackwardResult {
    if (end == 0) return null;
    var start = end - 1;
    // Walk back over at most 3 continuation bytes.
    var steps: usize = 0;
    while (start > 0 and steps < 3 and (bytes[start] & 0xC0) == 0x80) {
        start -= 1;
        steps += 1;
    }
    switch (decode(bytes[start..end])) {
        .ok => |ok| {
            if (start + ok.len == end) return .{ .cp = ok.cp, .start = start, .valid = true };
            return .{ .cp = 0xFFFD, .start = end - 1, .valid = false };
        },
        else => return .{ .cp = 0xFFFD, .start = end - 1, .valid = false },
    }
}

/// Encode `cp` as UTF-8 into `buf` (at least 4 bytes). Returns the
/// encoded length. `cp` must be a Unicode scalar value.
pub fn encode(cp: u21, buf: *[4]u8) u3 {
    std.debug.assert(cp <= 0x10FFFF and !(cp >= 0xD800 and cp <= 0xDFFF));
    if (cp < 0x80) {
        buf[0] = @intCast(cp);
        return 1;
    }
    if (cp < 0x800) {
        buf[0] = @intCast(0xC0 | (cp >> 6));
        buf[1] = @intCast(0x80 | (cp & 0x3F));
        return 2;
    }
    if (cp < 0x10000) {
        buf[0] = @intCast(0xE0 | (cp >> 12));
        buf[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        buf[2] = @intCast(0x80 | (cp & 0x3F));
        return 3;
    }
    buf[0] = @intCast(0xF0 | (cp >> 18));
    buf[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
    buf[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
    buf[3] = @intCast(0x80 | (cp & 0x3F));
    return 4;
}

/// End of the ASCII run starting at `start`: the first index
/// at or after `start` whose byte is not ASCII, or the slice
/// length. Scans eight bytes at a time.
pub fn asciiRunEnd(bytes: []const u8, start: usize) usize {
    var i = start;
    while (i + 8 <= bytes.len) {
        const w = std.mem.readInt(u64, bytes[i..][0..8], .little);
        if (w & 0x8080808080808080 != 0) break;
        i += 8;
    }
    while (i < bytes.len and bytes[i] < 0x80) i += 1;
    return i;
}

/// Encoded length of `cp` in UTF-8.
pub fn encodedLen(cp: u21) u3 {
    if (cp < 0x80) return 1;
    if (cp < 0x800) return 2;
    if (cp < 0x10000) return 3;
    return 4;
}

/// Returns true when `bytes` is well-formed UTF-8.
pub fn isValid(bytes: []const u8) bool {
    var i: usize = 0;
    while (i < bytes.len) {
        switch (decode(bytes[i..])) {
            .ok => |ok| i += ok.len,
            else => return false,
        }
    }
    return true;
}

/// Policy for ill-formed UTF-8 input.
pub const InvalidUtf8Policy = enum {
    /// Report error.InvalidUtf8.
    strict,
    /// Substitute U+FFFD for each maximal subpart of an ill-formed
    /// subsequence (the Unicode Standard's recommended policy).
    replace,
};

test "decode valid sequences" {
    const t = std.testing;
    try t.expectEqual(@as(u21, 'a'), decode("a").ok.cp);
    try t.expectEqual(@as(u21, 0xE9), decode("\xC3\xA9").ok.cp);
    try t.expectEqual(@as(u21, 0x20AC), decode("\xE2\x82\xAC").ok.cp);
    try t.expectEqual(@as(u21, 0x1F600), decode("\xF0\x9F\x98\x80").ok.cp);
    try t.expectEqual(@as(u21, 0x10FFFF), decode("\xF4\x8F\xBF\xBF").ok.cp);
    try t.expectEqual(@as(u21, 0x800), decode("\xE0\xA0\x80").ok.cp);
    try t.expectEqual(@as(u21, 0xD7FF), decode("\xED\x9F\xBF").ok.cp);
}

test "decode maximal subparts" {
    const t = std.testing;
    try t.expectEqual(@as(u3, 1), decode("\x80").invalid);
    try t.expectEqual(@as(u3, 1), decode("\xC0\xAF").invalid);
    try t.expectEqual(@as(u3, 1), decode("\xED\xA0\x80").invalid);
    try t.expectEqual(@as(u3, 2), decode("\xE2\x82\x41").invalid);
    try t.expectEqual(@as(u3, 3), decode("\xF0\x9F\x92\x41").invalid);
    try t.expectEqual(@as(u3, 1), decode("\xF5\x80").invalid);
    try t.expect(decode("\xE2\x82") == .incomplete);
    try t.expect(decode("\xF0\x9F") == .incomplete);
    try t.expect(decode("\xC3") == .incomplete);
}
