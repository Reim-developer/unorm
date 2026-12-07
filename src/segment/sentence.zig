//! Sentence boundaries (UAX #29 Section 5.1.1).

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

const SbClass = ud.SbClass;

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
    return .{ .info = info, .class = ud.sbClass(info.cp) };
}

fn sbPrev(input: []const u8, pos: usize) Error!?SbInfo {
    const back = (try prevCp(input, pos)) orelse return null;
    return .{ .info = back, .class = ud.sbClass(back.cp) };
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

const EnabledSentenceIterator = struct {
    input: []const u8,
    pos: usize = 0,

    /// Create an iterator over `input`.
    pub fn init(input: []const u8) EnabledSentenceIterator {
        requireEnabled();
        return .{ .input = input };
    }

    /// Next segment, or null at end of input.
    pub fn next(self: *EnabledSentenceIterator) Error!?Span {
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

/// Iterator over sentence segments (UAX #29 sentence
/// boundaries). When the segmentation build option is false,
/// initialization is a compile error naming the option.
pub const SentenceIterator = if (build_options.enable_segmentation) EnabledSentenceIterator else DisabledSentenceIterator;

const DisabledSentenceIterator = struct {
    pub fn init(_: []const u8) DisabledSentenceIterator {
        @compileError("unorm: segmentation used but the package was built with -Dsegmentation=false");
    }

    pub fn next(_: *DisabledSentenceIterator) Error!?Span {
        unreachable;
    }
};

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
