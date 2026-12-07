//! Regression 005: segmentation iterators masked spans ending
//! at newline boundaries before ill-formed bytes.
//!
//! Bug: wbBreakAt and sbBreakAt decoded the code point at the
//! candidate boundary before evaluating any rule. For input
//! "ok\n\xFF", the boundary after the newline is decided by
//! WB3a (break after newlines) from the preceding code point
//! alone, but the eager decode of the ill-formed byte
//! returned error.InvalidUtf8 instead of yielding the span
//! "ok\n". This is the same masking class as regression 003,
//! one decode earlier.
//!
//! Failing behavior: the second WordIterator.next() call on
//! "ok\n\xFF" returned error.InvalidUtf8 instead of yielding
//! the span "\n"; likewise SentenceIterator on "Hi.\n\xFF"
//! returned error.InvalidUtf8 instead of yielding "Hi.\n".
//!
//! Fix: the shared break-iterator shell decodes the boundary
//! code point lazily through a cursor; rules that decide from
//! the preceding code point alone (WB3a, SB4) run before the
//! boundary code point is decoded.

const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "regression 005: word span ending at newline before ill-formed byte" {
    // WB3b breaks before the newline and WB3a after it, so the
    // spans are "ok" and "\n"; the second span ends at a
    // boundary decided by WB3a from the newline alone.
    const input = "ok\n\xFF";
    var words = unorm.WordIterator.init(input);
    const first = (try words.next()).?;
    try testing.expectEqualStrings("ok", first.text(input));
    const second = (try words.next()).?;
    try testing.expectEqualStrings("\n", second.text(input));
    try testing.expectError(error.InvalidUtf8, words.next());
}

test "regression 005: sentence span ending at newline before ill-formed byte" {
    const input = "Hi.\n\xFF";
    var sentences = unorm.SentenceIterator.init(input);
    const first = (try sentences.next()).?;
    try testing.expectEqualStrings("Hi.\n", first.text(input));
    try testing.expectError(error.InvalidUtf8, sentences.next());
}

test "regression 005: boundary needing the ill-formed code point still errors" {
    // The boundary after the space cannot be decided without
    // the following code point (WB3b), so the error surfaces
    // on the first call that reaches it.
    const input = "ok \xFF";
    var words = unorm.WordIterator.init(input);
    const first = (try words.next()).?;
    try testing.expectEqualStrings("ok", first.text(input));
    try testing.expectError(error.InvalidUtf8, words.next());
}
