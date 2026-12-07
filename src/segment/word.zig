//! Word boundaries (UAX #29 Section 4.1.1).

const std = @import("std");
const shell = @import("shell.zig");
const ud = @import("../tables/unicode_data.zig");
const build_options = @import("build_options");

const Error = shell.Error;
const Span = shell.Span;
const CpInfo = shell.CpInfo;
const decodeAt = shell.decodeAt;
const prevCp = shell.prevCp;
const requireEnabled = shell.requireEnabled;

const WbClass = ud.WbClass;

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
        .class = ud.wbClass(info.cp),
        .ext_pict = ud.isExtendedPictographic(info.cp),
    };
}

fn wbPrev(input: []const u8, pos: usize) Error!?WbInfo {
    const back = (try prevCp(input, pos)) orelse return null;
    return .{
        .info = back,
        .class = ud.wbClass(back.cp),
        .ext_pict = ud.isExtendedPictographic(back.cp),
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

const EnabledWordIterator = struct {
    input: []const u8,
    pos: usize = 0,

    /// Create an iterator over `input`.
    pub fn init(input: []const u8) EnabledWordIterator {
        requireEnabled();
        return .{ .input = input };
    }

    /// Next segment, or null at end of input.
    pub fn next(self: *EnabledWordIterator) Error!?Span {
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
        const class = ud.wbClass(info.cp);
        if (wbIgnored(class)) {
            pos = info.end;
            continue;
        }
        return isAhLetter(class) or class == .numeric or class == .katakana;
    }
    return false;
}

/// Iterator over word segments (UAX #29 word boundaries).
/// Segments include whitespace and punctuation segments; use
/// `isWordSegment` to identify word-like segments. When the
/// segmentation build option is false, initialization is a
/// compile error naming the option.
pub const WordIterator = if (build_options.enable_segmentation) EnabledWordIterator else DisabledWordIterator;

const DisabledWordIterator = struct {
    pub fn init(_: []const u8) DisabledWordIterator {
        @compileError("unorm: segmentation used but the package was built with -Dsegmentation=false");
    }

    pub fn next(_: *DisabledWordIterator) Error!?Span {
        unreachable;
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
