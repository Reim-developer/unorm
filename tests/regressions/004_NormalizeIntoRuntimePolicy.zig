//! Regression 004: normalizeInto rejected runtime policy values.
//!
//! Bug: normalizeInto passed its runtime `policy` parameter
//! into the compile-time NormalizerOptions of Normalizer. The
//! function therefore only compiled at call sites where the
//! policy argument was compile-time known; a policy held in a
//! variable or received as a parameter failed to compile with
//! "argument to comptime parameter must be comptime-known".
//! The v0.1.0 test suite never called normalizeInto, so lazy
//! analysis did not surface the error.
//!
//! Failing behavior: calling normalizeInto through a helper
//! that receives the policy as a runtime parameter did not
//! compile.
//!
//! Fix: normalizeInto dispatches on the runtime policy to a
//! compile-time-policy implementation.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

fn normalizeWithRuntimePolicy(policy: unorm.InvalidUtf8Policy, input: []const u8, out: []u8) !usize {
    return unorm.normalizeInto(.nfc, input, out, policy);
}

test "regression 004: normalizeInto accepts a runtime policy" {
    var out: [64]u8 = undefined;
    const n = try normalizeWithRuntimePolicy(.strict, "cafe\u{0301}", &out);
    try testing.expectEqualStrings("caf\u{00E9}", out[0..n]);
    const m = try normalizeWithRuntimePolicy(.replace, "a\xFFb", &out);
    try testing.expectEqualStrings("a\u{FFFD}b", out[0..m]);
    try testing.expectError(
        error.InvalidUtf8,
        normalizeWithRuntimePolicy(.strict, "a\xFFb", &out),
    );
}
