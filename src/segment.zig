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
const utf8 = @import("utf8.zig");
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

fn requireEnabled() void {
    if (comptime !build_options.enable_segmentation) {
        @compileError("unorm: segmentation used but the package was built with -Dsegmentation=false");
    }
}

const CpInfo = struct {
    cp: u21,
    start: usize,
    end: usize,
};

fn decodeAt(input: []const u8, pos: usize) Error!CpInfo {
    return switch (utf8.decode(input[pos..])) {
        .ok => |ok| .{ .cp = ok.cp, .start = pos, .end = pos + ok.len },
        else => error.InvalidUtf8,
    };
}

fn prevCp(input: []const u8, pos: usize) Error!?CpInfo {
    const back = utf8.decodeBackward(input, pos) orelse return null;
    if (!back.valid) return error.InvalidUtf8;
    return .{ .cp = back.cp, .start = back.start, .end = pos };
}

// ---------------------------------------------------------------------
// Word boundaries (UAX #29 Section 4.1.1)
// ---------------------------------------------------------------------

const WbClass = tables.WbClass;

fn wbIgnored(class: WbClass) bool {
    return class == .extend or class == .format or class == .zwj;
}

fn wbException(class: WbClass) bool {
    return class == .cr or class == .lf or class == .newline;
}

const WbInfo = struct {
    info: CpInfo,
    class: WbClass,
    ext_pict: bool,
};

fn wbInfo(input: []const u8, pos: usize) Error!WbInfo {
    const info = try decodeAt(input, pos);
    return .{
        .info = info,
        .class = tables.wbClass(info.cp),
        .ext_pict = tables.isExtendedPictographic(info.cp),
    };
}

fn wbPrev(input: []const u8, pos: usize) Error!?WbInfo {
    const back = (try prevCp(input, pos)) orelse return null;
    return .{
        .info = back,
        .class = tables.wbClass(back.cp),
        .ext_pict = tables.isExtendedPictographic(back.cp),
    };
}

/// Previous significant code point before `pos`: skips ignored
/// code points, except that an ignored run preceded by start of
/// text or a newline separator yields the run's first code point
/// as significant (WB4 replacement semantics).
fn wbPrevSignificant(input: []const u8, pos: usize) Error!?WbInfo {
    var j = pos;
    while (true) {
        const cp = (try wbPrev(input, j)) orelse return null;
        if (!wbIgnored(cp.class)) return cp;
        if (cp.info.start == 0) return cp;
        const before = (try wbPrev(input, cp.info.start)) orelse return cp;
        if (wbException(before.class)) return cp;
        j = cp.info.start;
    }
}

/// First significant code point at or after `pos`.
fn wbNextSignificant(input: []const u8, pos: usize) Error!?WbInfo {
    var j = pos;
    while (j < input.len) {
        const cp = try wbInfo(input, j);
        if (!wbIgnored(cp.class)) return cp;
        j = cp.info.end;
    }
    return null;
}

fn isAhLetter(class: WbClass) bool {
    return class == .aletter or class == .hebrew_letter;
}

fn isMidNumLetQ(class: WbClass) bool {
    return class == .mid_num_let or class == .single_quote;
}

fn wbBreakAt(input: []const u8, pos: usize) Error!bool {
    const curr = try wbInfo(input, pos);
    const prev_raw = (try wbPrev(input, pos)).?;

    // WB3: CR × LF.
    if (prev_raw.class == .cr and curr.class == .lf) return false;
    // WB3a: break after newlines.
    if (wbException(prev_raw.class)) return true;
    // WB3b: break before newlines.
    if (wbException(curr.class)) return true;
    // WB3c: ZWJ × Extended_Pictographic.
    if (prev_raw.class == .zwj and curr.ext_pict) return false;
    // WB3d: WSegSpace × WSegSpace.
    if (prev_raw.class == .wseg_space and curr.class == .wseg_space) return false;
    // WB4 (replacement): no break before ignored code points.
    if (wbIgnored(curr.class)) return false;

    const p = (try wbPrevSignificant(input, pos)) orelse return true;
    const p2 = try wbPrevSignificant(input, p.info.start);
    const pc = p.class;
    const cc = curr.class;

    // WB5.
    if (isAhLetter(pc) and isAhLetter(cc)) return false;
    // WB6. The forward lookahead is evaluated only when a rule
    // needs it, so ill-formed bytes beyond the boundary do not
    // mask a span that ends at the boundary.
    if (isAhLetter(pc) and (cc == .mid_letter or isMidNumLetQ(cc))) {
        if (try wbNextSignificant(input, curr.info.end)) |next| {
            if (isAhLetter(next.class)) return false;
        }
    }
    // WB7.
    if ((pc == .mid_letter or isMidNumLetQ(pc)) and isAhLetter(cc)) {
        if (p2) |prev2| {
            if (isAhLetter(prev2.class)) return false;
        }
    }
    // WB7a.
    if (pc == .hebrew_letter and cc == .single_quote) return false;
    // WB7b.
    if (pc == .hebrew_letter and cc == .double_quote) {
        if (try wbNextSignificant(input, curr.info.end)) |next| {
            if (next.class == .hebrew_letter) return false;
        }
    }
    // WB7c.
    if (pc == .double_quote and cc == .hebrew_letter) {
        if (p2) |prev2| {
            if (prev2.class == .hebrew_letter) return false;
        }
    }
    // WB8.
    if (pc == .numeric and cc == .numeric) return false;
    // WB9.
    if (isAhLetter(pc) and cc == .numeric) return false;
    // WB10.
    if (pc == .numeric and isAhLetter(cc)) return false;
    // WB11.
    if ((pc == .mid_num or isMidNumLetQ(pc)) and cc == .numeric) {
        if (p2) |prev2| {
            if (prev2.class == .numeric) return false;
        }
    }
    // WB12.
    if (pc == .numeric and (cc == .mid_num or isMidNumLetQ(cc))) {
        if (try wbNextSignificant(input, curr.info.end)) |next| {
            if (next.class == .numeric) return false;
        }
    }
    // WB13.
    if (pc == .katakana and cc == .katakana) return false;
    // WB13a.
    if ((isAhLetter(pc) or pc == .numeric or pc == .katakana or pc == .extend_num_let) and cc == .extend_num_let) return false;
    // WB13b.
    if (pc == .extend_num_let and (isAhLetter(cc) or cc == .numeric or cc == .katakana)) return false;
    // WB15, WB16: do not break within emoji flag sequences.
    if (pc == .regional_indicator and cc == .regional_indicator) {
        var count: usize = 0;
        var cursor: ?WbInfo = p;
        while (cursor) |c| {
            if (c.class != .regional_indicator) break;
            count += 1;
            cursor = try wbPrevSignificant(input, c.info.start);
        }
        if (count % 2 == 1) return false;
    }
    // WB999.
    return true;
}

/// Iterator over word segments (UAX #29 word boundaries).
/// Segments include whitespace and punctuation segments; use
/// `isWordSegment` to identify word-like segments.
pub const WordIterator = struct {
    input: []const u8,
    pos: usize = 0,

    /// Create an iterator over `input`.
    pub fn init(input: []const u8) WordIterator {
        requireEnabled();
        return .{ .input = input };
    }

    /// Next segment, or null at end of input.
    pub fn next(self: *WordIterator) Error!?Span {
        if (self.pos >= self.input.len) return null;
        const start = self.pos;
        self.pos = (try decodeAt(self.input, self.pos)).end;
        while (self.pos < self.input.len) {
            if (try wbBreakAt(self.input, self.pos)) break;
            self.pos = (try decodeAt(self.input, self.pos)).end;
        }
        return .{ .start = start, .end = self.pos };
    }
};

/// True when the segment's first significant code point is a
/// letter, number, or Katakana character (a word-like segment).
pub fn isWordSegment(input: []const u8, span: Span) bool {
    requireEnabled();
    var pos = span.start;
    while (pos < span.end) {
        const info = decodeAt(input, pos) catch return false;
        const class = tables.wbClass(info.cp);
        if (wbIgnored(class)) {
            pos = info.end;
            continue;
        }
        return isAhLetter(class) or class == .numeric or class == .katakana;
    }
    return false;
}

// ---------------------------------------------------------------------
// Sentence boundaries (UAX #29 Section 5.1.1)
// ---------------------------------------------------------------------

const SbClass = tables.SbClass;

fn sbIgnored(class: SbClass) bool {
    return class == .extend or class == .format;
}

fn sbParaSep(class: SbClass) bool {
    return class == .sep or class == .cr or class == .lf;
}

fn sbSaTerm(class: SbClass) bool {
    return class == .sterm or class == .aterm;
}

const SbInfo = struct {
    info: CpInfo,
    class: SbClass,
};

fn sbInfo(input: []const u8, pos: usize) Error!SbInfo {
    const info = try decodeAt(input, pos);
    return .{ .info = info, .class = tables.sbClass(info.cp) };
}

fn sbPrev(input: []const u8, pos: usize) Error!?SbInfo {
    const back = (try prevCp(input, pos)) orelse return null;
    return .{ .info = back, .class = tables.sbClass(back.cp) };
}

fn sbPrevSignificant(input: []const u8, pos: usize) Error!?SbInfo {
    var j = pos;
    while (true) {
        const cp = (try sbPrev(input, j)) orelse return null;
        if (!sbIgnored(cp.class)) return cp;
        if (cp.info.start == 0) return cp;
        const before = (try sbPrev(input, cp.info.start)) orelse return cp;
        if (sbParaSep(before.class)) return cp;
        j = cp.info.start;
    }
}

/// Scan back over Close* from `pos`; return the first significant
/// code point that is not Close.
fn sbScanBackClose(input: []const u8, pos: usize) Error!?SbInfo {
    var p = (try sbPrevSignificant(input, pos)) orelse return null;
    while (p.class == .close) {
        p = (try sbPrevSignificant(input, p.info.start)) orelse return null;
    }
    return p;
}

/// Scan back over Close* Sp* from `pos` (Sp run first, then Close
/// run, reading backward); return the first significant code
/// point before both runs.
fn sbScanBackCloseSp(input: []const u8, pos: usize) Error!?SbInfo {
    var p = (try sbPrevSignificant(input, pos)) orelse return null;
    while (p.class == .sp) {
        p = (try sbPrevSignificant(input, p.info.start)) orelse return null;
    }
    while (p.class == .close) {
        p = (try sbPrevSignificant(input, p.info.start)) orelse return null;
    }
    return p;
}

fn sbBreakAt(input: []const u8, pos: usize) Error!bool {
    const curr = try sbInfo(input, pos);
    const prev_raw = (try sbPrev(input, pos)).?;

    // SB3: CR × LF.
    if (prev_raw.class == .cr and curr.class == .lf) return false;
    // SB4: break after paragraph separators.
    if (sbParaSep(prev_raw.class)) return true;
    // SB5 (replacement): no break before Extend/Format.
    if (sbIgnored(curr.class)) return false;

    const p = (try sbPrevSignificant(input, pos)) orelse return true;
    const cc = curr.class;

    // SB6: ATerm × Numeric.
    if (p.class == .aterm and cc == .numeric) return false;
    // SB7: (Upper | Lower) ATerm × Upper.
    if (p.class == .aterm and cc == .upper) {
        if (try sbPrevSignificant(input, p.info.start)) |p2| {
            if (p2.class == .upper or p2.class == .lower) return false;
        }
    }
    // SB8: ATerm Close* Sp* × (¬(OLetter | Upper | Lower |
    // ParaSep | SATerm))* Lower.
    if (try sbScanBackCloseSp(input, pos)) |before| {
        if (before.class == .aterm) {
            var j = pos;
            while (j < input.len) {
                const fwd = try sbInfo(input, j);
                if (sbIgnored(fwd.class)) {
                    j = fwd.info.end;
                    continue;
                }
                if (fwd.class == .lower) return false;
                if (fwd.class == .oletter or fwd.class == .upper or
                    sbParaSep(fwd.class) or sbSaTerm(fwd.class)) break;
                j = fwd.info.end;
            }
        }
    }
    // SB8a: SATerm Close* Sp* × (SContinue | SATerm).
    if (cc == .scontinue or sbSaTerm(cc)) {
        if (try sbScanBackCloseSp(input, pos)) |before| {
            if (sbSaTerm(before.class)) return false;
        }
    }
    // SB9: SATerm Close* × (Close | Sp | ParaSep).
    if (cc == .close or cc == .sp or sbParaSep(cc)) {
        if (try sbScanBackClose(input, pos)) |before| {
            if (sbSaTerm(before.class)) return false;
        }
    }
    // SB10: SATerm Close* Sp* × (Sp | ParaSep).
    if (cc == .sp or sbParaSep(cc)) {
        if (try sbScanBackCloseSp(input, pos)) |before| {
            if (sbSaTerm(before.class)) return false;
        }
    }
    // SB11: SATerm Close* Sp* ParaSep? ÷.
    {
        var q = p;
        if (sbParaSep(q.class)) {
            q = (try sbPrevSignificant(input, q.info.start)) orelse return false;
        }
        while (q.class == .sp) {
            q = (try sbPrevSignificant(input, q.info.start)) orelse return false;
        }
        while (q.class == .close) {
            q = (try sbPrevSignificant(input, q.info.start)) orelse return false;
        }
        if (sbSaTerm(q.class)) return true;
    }
    // SB998: otherwise, do not break.
    return false;
}

/// Iterator over sentence segments (UAX #29 sentence boundaries).
pub const SentenceIterator = struct {
    input: []const u8,
    pos: usize = 0,

    /// Create an iterator over `input`.
    pub fn init(input: []const u8) SentenceIterator {
        requireEnabled();
        return .{ .input = input };
    }

    /// Next segment, or null at end of input.
    pub fn next(self: *SentenceIterator) Error!?Span {
        if (self.pos >= self.input.len) return null;
        const start = self.pos;
        self.pos = (try decodeAt(self.input, self.pos)).end;
        while (self.pos < self.input.len) {
            if (try sbBreakAt(self.input, self.pos)) break;
            self.pos = (try decodeAt(self.input, self.pos)).end;
        }
        return .{ .start = start, .end = self.pos };
    }
};

test "word segmentation basics" {
    const t = std.testing;
    var it = WordIterator.init("Hello, world!");
    const expected = [_][]const u8{ "Hello", ",", " ", "world", "!" };
    for (expected) |exp| {
        const span = (try it.next()).?;
        try t.expectEqualStrings(exp, span.text("Hello, world!"));
    }
    try t.expect((try it.next()) == null);
}

test "word segmentation apostrophe and numbers" {
    const t = std.testing;
    var it = WordIterator.init("can't 3.14 e.g.");
    const expected = [_][]const u8{ "can't", " ", "3.14", " ", "e.g", "." };
    for (expected) |exp| {
        const span = (try it.next()).?;
        try t.expectEqualStrings(exp, span.text("can't 3.14 e.g."));
    }
    try t.expect((try it.next()) == null);
}

test "sentence segmentation basics" {
    const t = std.testing;
    const input = "Mr. Smith went home. He slept.";
    var it = SentenceIterator.init(input);
    const s1 = (try it.next()).?;
    try t.expectEqualStrings("Mr. Smith went home. ", s1.text(input));
    const s2 = (try it.next()).?;
    try t.expectEqualStrings("He slept.", s2.text(input));
    try t.expect((try it.next()) == null);
}
