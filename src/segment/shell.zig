//! Text segmentation (UAX #29): word boundaries and sentence
//! boundaries over UTF-8 input.
//!
//! Boundaries are decided by the ordered rules of UAX #29
//! (Unicode 16.0.0, revision 45) applied at each code point
//! boundary, with the Ignore rules (WB4, SB5) implemented by
//! their replacement form (UAX #29 Section 6.2): ignored code
//! points attach to the preceding segment, except after start of
//! text and paragraph/newline separators.
//!
//! Input must be well-formed UTF-8; ill-formed input reports
//! error.InvalidUtf8. Grapheme cluster segmentation is out of
//! scope.

const std = @import("std");
const utf8 = @import("../utf8.zig");
const tables = @import("tables");
const build_options = @import("build_options");

/// Errors reported by segmentation iterators.
pub const Error = error{
    /// Input is ill-formed UTF-8.
    InvalidUtf8,
};

/// A byte span of the input: one segment.
pub const Span = struct {
    /// Byte offset of the first byte.
    start: usize,
    /// Byte offset one past the last byte.
    end: usize,

    /// The segment's bytes.
    pub fn text(self: Span, input: []const u8) []const u8 {
        return input[self.start..self.end];
    }
};

pub fn requireEnabled() void {
    if (comptime !build_options.enable_segmentation) {
        @compileError("unorm: segmentation used but the package was built with -Dsegmentation=false");
    }
}

pub const CpInfo = struct {
    cp: u21,
    start: usize,
    end: usize,
};

pub fn decodeAt(input: []const u8, pos: usize) Error!CpInfo {
    return switch (utf8.decode(input[pos..])) {
        .ok => |ok| .{ .cp = ok.cp, .start = pos, .end = pos + ok.len },
        else => error.InvalidUtf8,
    };
}

pub fn prevCp(input: []const u8, pos: usize) Error!?CpInfo {
    const back = utf8.decodeBackward(input, pos) orelse return null;
    if (!back.valid) return error.InvalidUtf8;
    return .{ .cp = back.cp, .start = back.start, .end = pos };
}
