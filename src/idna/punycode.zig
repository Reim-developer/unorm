//! Punycode (RFC 3492): the Bootstring encoding used for
//! IDNA A-labels.
//!
//! Decoding is overflow-safe: every arithmetic step uses
//! checked arithmetic, and inputs that would overflow the
//! algorithm state or produce a non-scalar code point are
//! rejected with an error. Output length is bounded by
//! input length, so hostile inputs cannot amplify.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{
    /// Input contains a byte at or above 0x80, a character
    /// that is not a Punycode digit, or a basic segment
    /// that is not basic.
    InvalidCharacter,
    /// A code point to encode, or a decoded code point, is
    /// not a Unicode scalar value.
    InvalidCodePoint,
    /// The Bootstring state overflowed.
    Overflow,
};

const base: u64 = 36;
const tmin: u64 = 1;
const tmax: u64 = 26;
const skew: u64 = 38;
const damp: u64 = 700;
const initial_bias: u64 = 72;
const initial_n: u64 = 128;
const delimiter: u8 = '-';

fn isScalar(cp: u21) bool {
    return cp <= 0x10FFFF and !(cp >= 0xD800 and cp <= 0xDFFF);
}

fn adapt(delta: u64, num_points: u64, first_time: bool) u64 {
    var d = if (first_time) delta / damp else delta / 2;
    d += d / num_points;
    var k: u64 = 0;
    while (d > ((base - tmin) * tmax) / 2) {
        d /= base - tmin;
        k += base;
    }
    return k + ((base - tmin + 1) * d) / (d + skew);
}

fn encodeDigit(d: u64) u8 {
    // 0..25 -> 'a'..'z', 26..35 -> '0'..'9'.
    return if (d < 26) @intCast('a' + d) else @intCast('0' + (d - 26));
}

fn decodeDigit(c: u8) Error!u64 {
    return switch (c) {
        'a'...'z' => c - 'a',
        'A'...'Z' => c - 'A',
        '0'...'9' => c - '0' + 26,
        else => error.InvalidCharacter,
    };
}

/// Encode `input` code points as Punycode, allocating the
/// result with `allocator`. Every code point must be a
/// Unicode scalar value.
pub fn encodeAlloc(allocator: Allocator, input: []const u21) (Error || Allocator.Error)![]u8 {
    for (input) |cp| {
        if (!isScalar(cp)) return error.InvalidCodePoint;
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    // Copy basic code points, then the delimiter.
    var basic_count: u64 = 0;
    for (input) |cp| {
        if (cp < 0x80) {
            try out.append(allocator, @intCast(cp));
            basic_count += 1;
        }
    }
    const b = basic_count;
    if (b > 0) try out.append(allocator, delimiter);

    var n: u64 = initial_n;
    var delta: u64 = 0;
    var bias: u64 = initial_bias;
    var handled: u64 = b;
    while (handled < input.len) {
        // Find the smallest code point >= n.
        var m: u64 = std.math.maxInt(u64);
        for (input) |cp| {
            if (cp >= n and cp < m) m = cp;
        }
        // delta += (m - n) * (handled + 1), checked.
        const dm = m - n;
        const prod = std.math.mul(u64, dm, handled + 1) catch return error.Overflow;
        delta = std.math.add(u64, delta, prod) catch return error.Overflow;
        n = m;
        for (input) |cp| {
            if (cp < n) {
                delta = std.math.add(u64, delta, 1) catch return error.Overflow;
            } else if (cp == n) {
                var q = delta;
                var k: u64 = base;
                while (true) {
                    const threshold = if (k <= bias) tmin else if (k >= bias + tmax) tmax else k - bias;
                    if (q < threshold) break;
                    try out.append(allocator, encodeDigit(threshold + (q - threshold) % (base - threshold)));
                    q = (q - threshold) / (base - threshold);
                    k += base;
                }
                try out.append(allocator, encodeDigit(q));
                bias = adapt(delta, handled + 1, handled == b);
                delta = 0;
                handled += 1;
            }
        }
        delta = std.math.add(u64, delta, 1) catch return error.Overflow;
        n = std.math.add(u64, n, 1) catch return error.Overflow;
    }
    return out.toOwnedSlice(allocator);
}

/// Decode Punycode `input` to code points, allocating the
/// result with `allocator`. The input must be ASCII; the
/// result contains only scalar values.
pub fn decodeAlloc(allocator: Allocator, input: []const u8) (Error || Allocator.Error)![]u21 {
    for (input) |c| {
        if (c >= 0x80) return error.InvalidCharacter;
    }
    var out: std.ArrayList(u21) = .empty;
    errdefer out.deinit(allocator);

    // The basic segment precedes the last delimiter, and
    // the delimiter is consumed only when the basic
    // segment is non-empty (RFC 3492 Section 6.2: the
    // delimiter is consumed when b > 0). A leading
    // delimiter therefore reaches the digit loop and is
    // rejected.
    var rest: []const u8 = input;
    if (std.mem.lastIndexOfScalar(u8, input, delimiter)) |d| {
        if (d > 0) {
            for (input[0..d]) |c| {
                // Basic code points were checked ASCII above.
                try out.append(allocator, c);
            }
            rest = input[d + 1 ..];
        }
    }

    var n: u64 = initial_n;
    var i: u64 = 0;
    var bias: u64 = initial_bias;
    var idx: usize = 0;
    while (idx < rest.len) {
        const old_i = i;
        var w: u64 = 1;
        var k: u64 = base;
        while (true) {
            if (idx >= rest.len) return error.InvalidCharacter;
            const digit = try decodeDigit(rest[idx]);
            idx += 1;
            const prod = std.math.mul(u64, digit, w) catch return error.Overflow;
            i = std.math.add(u64, i, prod) catch return error.Overflow;
            const threshold = if (k <= bias) tmin else if (k >= bias + tmax) tmax else k - bias;
            if (digit < threshold) break;
            w = std.math.mul(u64, w, base - threshold) catch return error.Overflow;
            k += base;
        }
        const out_len_plus_1: u64 = @intCast(out.items.len + 1);
        bias = adapt(i - old_i, out_len_plus_1, old_i == 0);
        const dn = i / out_len_plus_1;
        n = std.math.add(u64, n, dn) catch return error.Overflow;
        if (n > 0x10FFFF or (n >= 0xD800 and n <= 0xDFFF)) return error.InvalidCodePoint;
        i = i % out_len_plus_1;
        try out.insert(allocator, @intCast(i), @intCast(n));
        i += 1;
    }
    return out.toOwnedSlice(allocator);
}

// ---------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------

const t = std.testing;

test "punycode RFC 3492 samples" {
    // Samples from RFC 3492 Section 7 (subset).
    const cases = [_]struct { unicode: []const u21, puny: []const u8 }{
        .{ .unicode = &.{ 0x0644, 0x064A, 0x0647, 0x0645, 0x0627, 0x0628, 0x062A, 0x0643, 0x0644, 0x0645, 0x0648, 0x0634, 0x0639, 0x0631, 0x0628, 0x064A, 0x061F }, .puny = "egbpdaj6bu4bxfgehfvwxn" },
        .{ .unicode = &.{ 0x4ED6, 0x4EEC, 0x4E3A, 0x4EC0, 0x4E48, 0x4E0D, 0x8BF4, 0x4E2D, 0x6587 }, .puny = "ihqwcrb4cv8a8dqg056pqjye" },
        .{ .unicode = &.{ 'b', 0x00FC, 'c', 'h', 'e', 'r' }, .puny = "bcher-kva" },
        .{ .unicode = &.{ 0x65E5, 0x672C, 0x8A9E }, .puny = "wgv71a119e" },
        .{ .unicode = &.{ 'M', 0x00FC, 'n', 'c', 'h', 'e', 'n' }, .puny = "Mnchen-3ya" },
        .{ .unicode = &.{ 0x00E4 }, .puny = "4ca" },
        .{ .unicode = &.{}, .puny = "" },
        .{ .unicode = &.{ 'a', 'b', 'c' }, .puny = "abc-" },
    };
    for (cases) |case| {
        const enc = try encodeAlloc(t.allocator, case.unicode);
        defer t.allocator.free(enc);
        try t.expectEqualSlices(u8, case.puny, enc);
        const dec = try decodeAlloc(t.allocator, case.puny);
        defer t.allocator.free(dec);
        try t.expectEqualSlices(u21, case.unicode, dec);
    }
}

test "punycode rejects hostile input" {
    // Non-ASCII byte.
    try t.expectError(error.InvalidCharacter, decodeAlloc(t.allocator, "b\xC3\xBCcher"));
    // Invalid digit character.
    try t.expectError(error.InvalidCharacter, decodeAlloc(t.allocator, "abc!"));
    // Truncated extended segment.
    try t.expectError(error.InvalidCharacter, decodeAlloc(t.allocator, "bcher-kv"));
    // Leading delimiter: no basic segment, so the
    // delimiter is not consumed and is not a digit.
    try t.expectError(error.InvalidCharacter, decodeAlloc(t.allocator, "-"));
    try t.expectError(error.InvalidCharacter, decodeAlloc(t.allocator, "-a"));
    // Overflow: long runs of the largest digit.
    try t.expectError(error.Overflow, decodeAlloc(t.allocator, "999999999999999999999999999999"));
    // Decodes beyond U+10FFFF.
    try t.expectError(error.InvalidCodePoint, decodeAlloc(t.allocator, "999999a"));
    // Surrogate on encode.
    try t.expectError(error.InvalidCodePoint, encodeAlloc(t.allocator, &.{ 'a', 0xD900, 'z' }));
    // Out-of-range on encode.
    try t.expectError(error.InvalidCodePoint, encodeAlloc(t.allocator, &.{0x110000}));
}

test "punycode round trip over random scalar strings" {
    var prng = std.Random.DefaultPrng.init(0x5EED);
    const rand = prng.random();
    for (0..2000) |_| {
        var buf: [24]u21 = undefined;
        const len = rand.uintLessThan(usize, buf.len);
        for (buf[0..len]) |*cp| {
            while (true) {
                const v = rand.uintLessThan(u21, 0x110000);
                if (v >= 0xD800 and v <= 0xDFFF) continue;
                cp.* = v;
                break;
            }
        }
        const enc = try encodeAlloc(t.allocator, buf[0..len]);
        defer t.allocator.free(enc);
        const dec = try decodeAlloc(t.allocator, enc);
        defer t.allocator.free(dec);
        try t.expectEqualSlices(u21, buf[0..len], dec);
    }
}
