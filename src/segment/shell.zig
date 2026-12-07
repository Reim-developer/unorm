//! Shared segmentation shell: UTF-8 decoding, span emission,
//! and the generic break iterator instantiated by each boundary
//! algorithm (word, sentence, line).
//!
//! A rule set supplies an Info type (a decoded code point with
//! its algorithm-specific classification), forward and backward
//! info decoders, and a breakAt function over a Cursor. The
//! shell owns iteration state: it decodes each code point once,
//! caches the preceding code point for the next boundary, and
//! decodes the code point at a candidate boundary only when a
//! rule asks for it, so spans ending before ill-formed input
//! are yielded before the error surfaces.
//!
//! Input must be well-formed UTF-8; ill-formed input reports
//! error.InvalidUtf8 when the ill-formed sequence is reached.

const std = @import("std");
const utf8 = @import("../utf8.zig");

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

    /// The segment's length in bytes.
    pub fn len(self: Span) usize {
        return self.end - self.start;
    }
};

/// A decoded code point with its byte range.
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

/// A view of one candidate boundary for a rule set. The code
/// point at the boundary (`curr`) and the code point before it
/// (`prev`) are decoded on first request and cached; the shell
/// supplies `prev` from its iteration state when available.
pub fn Cursor(comptime Rules: type) type {
    return struct {
        const Self = @This();

        input: []const u8,
        /// Byte offset of the candidate boundary.
        pos: usize,
        prev_cache: ?Rules.Info = null,
        prev_decoded: bool = false,
        curr_cache: ?Rules.Info = null,

        /// Info of the code point starting at the boundary.
        pub fn curr(self: *Self) Error!Rules.Info {
            if (self.curr_cache == null) {
                self.curr_cache = try Rules.infoAt(self.input, self.pos);
            }
            return self.curr_cache.?;
        }

        /// Info of the code point ending at the boundary, or
        /// null at start of text.
        pub fn prev(self: *Self) Error!?Rules.Info {
            if (!self.prev_decoded) {
                self.prev_cache = try Rules.prevInfo(self.input, self.pos);
                self.prev_decoded = true;
            }
            return self.prev_cache;
        }

        /// Info of the code point starting at `pos`.
        pub fn infoAt(self: *const Self, pos: usize) Error!Rules.Info {
            return Rules.infoAt(self.input, pos);
        }

        /// Info of the code point ending at `pos`, or null at
        /// start of text.
        pub fn prevInfo(self: *const Self, pos: usize) Error!?Rules.Info {
            return Rules.prevInfo(self.input, pos);
        }
    };
}

/// Significant-code-point scans shared by rule sets with an
/// Ignore rule (UAX #29 WB4/SB5 replacement form): ignored code
/// points attach to the preceding segment, except after start
/// of text and paragraph/newline separators. `Rules` supplies
/// `isIgnored` and `isException` predicates over its Info type.
pub fn Scanner(comptime Rules: type) type {
    return struct {
        /// Previous significant code point before `pos`: skips
        /// ignored code points, except that an ignored run
        /// preceded by start of text or an exception separator
        /// yields the run's first code point as significant.
        pub fn prevSignificant(input: []const u8, pos: usize) Error!?Rules.Info {
            var j = pos;
            while (true) {
                const cp = (try Rules.prevInfo(input, j)) orelse return null;
                if (!Rules.isIgnored(cp)) return cp;
                if (cp.info.start == 0) return cp;
                const before = (try Rules.prevInfo(input, cp.info.start)) orelse return cp;
                if (Rules.isException(before)) return cp;
                j = cp.info.start;
            }
        }

        /// First significant code point at or after `pos`.
        pub fn nextSignificant(input: []const u8, pos: usize) Error!?Rules.Info {
            var j = pos;
            while (j < input.len) {
                const cp = try Rules.infoAt(input, j);
                if (!Rules.isIgnored(cp)) return cp;
                j = cp.info.end;
            }
            return null;
        }
    };
}

/// Iterator over segments decided by `Rules.breakAt`. Segments
/// are non-empty spans partitioning the input. `Rules` supplies
/// Info, infoAt, prevInfo, and breakAt declarations.
pub fn BreakIterator(comptime Rules: type) type {
    return struct {
        const Self = @This();

        input: []const u8,
        pos: usize = 0,
        prev_info: ?Rules.Info = null,

        /// Create an iterator over `input`.
        pub fn init(input: []const u8) Self {
            return .{ .input = input };
        }

        /// Next segment, or null at end of input.
        pub fn next(self: *Self) Error!?Span {
            if (self.pos >= self.input.len) return null;
            const start = self.pos;
            const first = try Rules.infoAt(self.input, self.pos);
            self.pos = first.info.end;
            self.prev_info = first;
            while (self.pos < self.input.len) {
                var cursor = Cursor(Rules){
                    .input = self.input,
                    .pos = self.pos,
                    .prev_cache = self.prev_info,
                    .prev_decoded = true,
                };
                if (try Rules.breakAt(&cursor)) break;
                const c = try cursor.curr();
                self.pos = c.info.end;
                self.prev_info = c;
            }
            return .{ .start = start, .end = self.pos };
        }
    };
}
