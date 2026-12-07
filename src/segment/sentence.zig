//! Sentence boundaries (UAX #29 Section 5.1.1).
//!
//! Boundaries are decided by the ordered rules SB1-SB998
//! (Unicode 16.0.0, revision 45) applied at each code point
//! boundary, with the Ignore rule SB5 implemented by its
//! replacement form (UAX #29 Section 6.2) through the shared
//! significant-code-point scanner.

const std = @import("std");
const shell = @import("shell.zig");
const ud = @import("../tables/unicode_data.zig");
const build_options = @import("build_options");

const Error = shell.Error;
const Span = shell.Span;
const CpInfo = shell.CpInfo;

const SbClass = ud.SbClass;

const SbInfo = struct {
    info: CpInfo,
    class: SbClass,
};

fn sbIgnored(class: SbClass) bool {
    return class == .extend or class == .format;
}

fn sbParaSep(class: SbClass) bool {
    return class == .sep or class == .cr or class == .lf;
}

fn sbSaTerm(class: SbClass) bool {
    return class == .sterm or class == .aterm;
}

const ascii_sb_class: [128]SbClass = blk: {
    @setEvalBranchQuota(100_000);
    var a: [128]SbClass = undefined;
    for (0..128) |i| a[i] = ud.sbClass(@intCast(i));
    break :blk a;
};

fn classify(info: CpInfo) SbInfo {
    const class = if (info.cp < 0x80) ascii_sb_class[info.cp] else ud.sbClass(info.cp);
    return .{ .info = info, .class = class };
}

const SentenceRules = struct {
    pub const Info = SbInfo;

    pub fn infoAt(input: []const u8, pos: usize) Error!Info {
        return classify(try shell.decodeAt(input, pos));
    }

    pub fn prevInfo(input: []const u8, pos: usize) Error!?Info {
        const back = (try shell.prevCp(input, pos)) orelse return null;
        return classify(back);
    }

    pub fn isIgnored(info: Info) bool {
        return sbIgnored(info.class);
    }

    pub fn isException(info: Info) bool {
        return sbParaSep(info.class);
    }

    pub fn breakAt(cursor: *shell.Cursor(SentenceRules)) Error!bool {
        const input = cursor.input;
        const pos = cursor.pos;
        const prev_raw = (try cursor.prev()).?;

        // SB4 for Sep and LF is decided by the preceding code
        // point alone; the boundary code point is decoded only
        // when a rule needs it.
        if (prev_raw.class == .sep or prev_raw.class == .lf) return true;
        const curr = try cursor.curr();
        // SB3: CR × LF.
        if (prev_raw.class == .cr and curr.class == .lf) return false;
        // SB4: break after paragraph separators.
        if (prev_raw.class == .cr) return true;
        // SB5 (replacement): no break before Extend/Format.
        if (sbIgnored(curr.class)) return false;

        const p = if (!sbIgnored(prev_raw.class)) prev_raw else (try SentenceScanner.prevSignificant(input, pos)) orelse return true;
        const cc = curr.class;
        // The Close/Sp lookbacks (SB8-SB10) can only fire
        // when the significant code point before the run is
        // ATerm or STerm; skip the scans otherwise.
        const term_lookback = p.class == .aterm or p.class == .sterm or
            p.class == .close or p.class == .sp;

        // SB6: ATerm × Numeric.
        if (p.class == .aterm and cc == .numeric) return false;
        // SB7: (Upper | Lower) ATerm × Upper.
        if (p.class == .aterm and cc == .upper) {
            if (try SentenceScanner.prevSignificant(input, p.info.start)) |p2| {
                if (p2.class == .upper or p2.class == .lower) return false;
            }
        }
        // SB8: ATerm Close* Sp* × (¬(OLetter | Upper | Lower |
        // ParaSep | SATerm))* Lower.
        if (term_lookback) {
            if (try scanBackCloseSp(input, pos)) |before| {
                if (before.class == .aterm) {
                    var j = pos;
                    while (j < input.len) {
                        const fwd = try SentenceRules.infoAt(input, j);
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
        }
        // SB8a: SATerm Close* Sp* × (SContinue | SATerm).
        if ((cc == .scontinue or sbSaTerm(cc)) and term_lookback) {
            if (try scanBackCloseSp(input, pos)) |before| {
                if (sbSaTerm(before.class)) return false;
            }
        }
        // SB9: SATerm Close* × (Close | Sp | ParaSep).
        if ((cc == .close or cc == .sp or sbParaSep(cc)) and term_lookback) {
            if (try scanBackClose(input, pos)) |before| {
                if (sbSaTerm(before.class)) return false;
            }
        }
        // SB10: SATerm Close* Sp* × (Sp | ParaSep).
        if ((cc == .sp or sbParaSep(cc)) and term_lookback) {
            if (try scanBackCloseSp(input, pos)) |before| {
                if (sbSaTerm(before.class)) return false;
            }
        }
        // SB11: SATerm Close* Sp* ParaSep? ÷.
        {
            var q = p;
            if (sbParaSep(q.class)) {
                q = (try SentenceScanner.prevSignificant(input, q.info.start)) orelse return false;
            }
            while (q.class == .sp) {
                q = (try SentenceScanner.prevSignificant(input, q.info.start)) orelse return false;
            }
            while (q.class == .close) {
                q = (try SentenceScanner.prevSignificant(input, q.info.start)) orelse return false;
            }
            if (sbSaTerm(q.class)) return true;
        }
        // SB998: otherwise, do not break.
        return false;
    }
};

const SentenceScanner = shell.Scanner(SentenceRules);

/// Scan back over Close* from `pos`; return the first
/// significant code point that is not Close.
fn scanBackClose(input: []const u8, pos: usize) Error!?SbInfo {
    var p = (try SentenceScanner.prevSignificant(input, pos)) orelse return null;
    while (p.class == .close) {
        p = (try SentenceScanner.prevSignificant(input, p.info.start)) orelse return null;
    }
    return p;
}

/// Scan back over Close* Sp* from `pos` (Sp run first, then
/// Close run, reading backward); return the first significant
/// code point before both runs.
fn scanBackCloseSp(input: []const u8, pos: usize) Error!?SbInfo {
    var p = (try SentenceScanner.prevSignificant(input, pos)) orelse return null;
    while (p.class == .sp) {
        p = (try SentenceScanner.prevSignificant(input, p.info.start)) orelse return null;
    }
    while (p.class == .close) {
        p = (try SentenceScanner.prevSignificant(input, p.info.start)) orelse return null;
    }
    return p;
}

const EnabledSentenceIterator = shell.BreakIterator(SentenceRules);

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
    // UAX #29 has no abbreviation dictionary: "Mr." ends a
    // sentence before the uppercase "Smith" (SB11), while
    // "e.g. this" continues across the period (SB8).
    const input = "Mr. Smith went home. He slept.";
    var it = SentenceIterator.init(input);
    const s1 = (try it.next()).?;
    try t.expectEqualStrings("Mr. ", s1.text(input));
    const s2 = (try it.next()).?;
    try t.expectEqualStrings("Smith went home. ", s2.text(input));
    const s3 = (try it.next()).?;
    try t.expectEqualStrings("He slept.", s3.text(input));
    try t.expect((try it.next()) == null);

    var it2 = SentenceIterator.init("Use e.g. this one. Done.");
    const t1 = (try it2.next()).?;
    try t.expectEqualStrings("Use e.g. this one. ", t1.text("Use e.g. this one. Done."));
}
