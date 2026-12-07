//! Regression 003: WordIterator reported InvalidUtf8 for a span
//! that ends before the ill-formed byte.
//!
//! Bug: wbBreakAt computed the next significant code point
//! eagerly at every candidate boundary. For input "ok \xFF no",
//! evaluating the boundary after "ok" decoded the ill-formed
//! byte at offset 3 and returned error.InvalidUtf8 instead of
//! yielding the span "ok".
//!
//! Failing behavior: the first WordIterator.next() call on
//! "ok \xFF no" returned error.InvalidUtf8.
//!
//! Fix: the forward lookahead is evaluated only inside the
//! rules that need it (WB6, WB11, WB12).

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "regression 003: word span before ill-formed byte is yielded" {
    const input = "ok \xFF no";
    var words = unorm.WordIterator.init(input);
    const first = (try words.next()).?;
    try testing.expectEqualStrings("ok", first.text(input));
    try testing.expectError(error.InvalidUtf8, words.next());
}
