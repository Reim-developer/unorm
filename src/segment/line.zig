//! Line breaking (UAX #14, Unicode 16.0.0, revision 52).
//!
//! Boundaries are decided by the ordered rules LB1-LB31 (with
//! LB15a-LB15d, LB19a, LB20a, LB21a, LB21b, LB23a, LB28a,
//! LB30a, and LB30b) applied
//! at each code point boundary, with the default (non-tailored)
//! behavior: LB1 class resolutions are applied by the table
//! generator, and unresolved contingent breaks (CB) break before
//! and after per LB20. Rules LB9 and LB10 are implemented by
//! resolving each combining sequence to the class of its base
//! character before the pair rules run; rules with SP* contexts
//! (LB8, LB14-LB18) resolve through the space run preceding the
//! boundary.
//!
//! Segments are maximal runs between break opportunities; a
//! segment ends at a mandatory break (after BK, CR, LF, or NL)
//! or at an opportunity where a line may end. Breaks after
//! spaces belong to the preceding segment.

const std = @import("std");
const shell = @import("shell.zig");
const ud = @import("../tables/unicode_data.zig");
const build_options = @import("build_options");

const Error = shell.Error;
const Span = shell.Span;
const CpInfo = shell.CpInfo;

const LbClass = ud.LbClass;

const LbInfo = struct {
    info: CpInfo,
    class: LbClass,
    eaw: ud.EawClass,
    initial_quote: bool,
    final_quote: bool,
    lb30b_base: bool,
};

/// A resolved line-breaking unit: a base code point with any
/// following combining marks or ZWJ, per LB9/LB10. `class` is
/// the effective class; `info` is the base code point (or the
/// combining mark itself when LB10 assigns AL).
const Unit = struct {
    class: LbClass,
    info: LbInfo,
    /// East_Asian_Width in {F, W, H} for the base code point;
    /// false for LB10 units, whose properties are those of
    /// U+0041.
    east_asian: bool,
};

fn isEastAsian(eaw: ud.EawClass) bool {
    return eaw == .f or eaw == .w or eaw == .h;
}

fn isHardBreak(class: LbClass) bool {
    return class == .bk or class == .cr or class == .lf or class == .nl;
}

fn isCmOrZwj(class: LbClass) bool {
    return class == .cm or class == .zwj;
}

/// Classes that cannot serve as a combining-sequence base
/// (LB9); a combining sequence after one of these, or at start
/// of text, is treated as AL (LB10).
fn isExcludedBase(class: LbClass) bool {
    return isHardBreak(class) or class == .sp or class == .zw;
}

const ascii_lb_class: [128]LbClass = blk: {
    @setEvalBranchQuota(100_000);
    var a: [128]LbClass = undefined;
    for (0..128) |i| a[i] = ud.lbClass(@intCast(i));
    break :blk a;
};

fn classify(info: CpInfo) LbInfo {
    if (info.cp < 0x80) {
        // ASCII is never East Asian wide/full/halfwidth and
        // has no initial/final punctuation quotation marks.
        return .{
            .info = info,
            .class = ascii_lb_class[info.cp],
            .eaw = .na,
            .initial_quote = false,
            .final_quote = false,
            .lb30b_base = false,
        };
    }
    return .{
        .info = info,
        .class = ud.lbClass(info.cp),
        .eaw = ud.eaw(info.cp),
        .initial_quote = ud.isInitialQuote(info.cp),
        .final_quote = ud.isFinalQuote(info.cp),
        .lb30b_base = ud.isLb30bBase(info.cp),
    };
}

const LineRules = struct {
    pub const Info = LbInfo;

    pub fn infoAt(input: []const u8, pos: usize) Error!Info {
        return classify(try shell.decodeAt(input, pos));
    }

    pub fn prevInfo(input: []const u8, pos: usize) Error!?Info {
        const back = (try shell.prevCp(input, pos)) orelse return null;
        return classify(back);
    }

    /// Unit ending at `pos`, or null at start of text. Combining
    /// marks and ZWJ resolve to their base (LB9), or to AL when
    /// the base is excluded or absent (LB10).
    fn prevUnit(input: []const u8, pos: usize) Error!?Unit {
        const p = (try prevInfo(input, pos)) orelse return null;
        if (!isCmOrZwj(p.class))
            return .{ .class = p.class, .info = p, .east_asian = isEastAsian(p.eaw) };
        var j = p.info.start;
        while (true) {
            const base = (try prevInfo(input, j)) orelse
                return .{ .class = .al, .info = p, .east_asian = false };
            if (isCmOrZwj(base.class)) {
                j = base.info.start;
                continue;
            }
            if (isExcludedBase(base.class))
                return .{ .class = .al, .info = p, .east_asian = false };
            return .{ .class = base.class, .info = base, .east_asian = isEastAsian(base.eaw) };
        }
    }

    /// Unit before the space run ending at `pos` (the LB8 and
    /// LB14-LB17 lookback), or null when only spaces precede.
    fn unitBeforeSpaces(input: []const u8, pos: usize) Error!?Unit {
        var j = pos;
        while (true) {
            const p = (try prevInfo(input, j)) orelse return null;
            if (p.class != .sp) break;
            j = p.info.start;
        }
        return prevUnit(input, j);
    }

    /// LB15a context: the unit before an initial quotation mark
    /// is start of text or one of BK, CR, LF, NL, OP, QU, GL,
    /// SP, ZW.
    fn lb15aContext(input: []const u8, quote: Unit) Error!bool {
        const ctx = (try prevUnit(input, quote.info.info.start)) orelse return true;
        return switch (ctx.class) {
            .bk, .cr, .lf, .nl, .op, .qu, .gl, .sp, .zw => true,
            else => false,
        };
    }

    /// Effective class of the code point at a boundary following
    /// spaces: a combining mark or ZWJ after spaces has no base
    /// and is treated as AL (LB10).
    fn classAfterSpaces(curr: LbInfo) LbClass {
        return if (isCmOrZwj(curr.class)) .al else curr.class;
    }

    /// Unit following `curr`'s unit: combining marks and ZWJ
    /// attach to `curr` (LB9), so the following unit starts
    /// after them. Null at end of text.
    fn nextUnit(input: []const u8, curr: LbInfo) Error!?Unit {
        var j = curr.info.end;
        while (j < input.len) {
            const next = try infoAt(input, j);
            if (!isCmOrZwj(next.class))
                return .{ .class = next.class, .info = next, .east_asian = isEastAsian(next.eaw) };
            j = next.info.end;
        }
        return null;
    }

    /// Class of the unit following `curr`'s unit, or null at
    /// end of text.
    fn nextUnitClass(input: []const u8, curr: LbInfo) Error!?LbClass {
        const next = (try nextUnit(input, curr)) orelse return null;
        return next.class;
    }

    /// True when the units before `unit` end in a numeric run
    /// NU (NU|SY|IS)*, the context LB25 requires before CL
    /// and CP.
    fn numericContextBefore(input: []const u8, unit: Unit) Error!bool {
        // ASCII fast path: scan bytes while they are ASCII
        // numeric-run members; a non-ASCII byte falls back to
        // the unit scan.
        if (unit.info.info.cp < 0x80) {
            var saw_nu_ascii = false;
            var j = unit.info.info.start;
            var ascii_run = true;
            while (j > 0) {
                const b = input[j - 1];
                if (b >= 0x80) {
                    ascii_run = false;
                    break;
                }
                switch (ascii_lb_class[b]) {
                    .nu => saw_nu_ascii = true,
                    // CM attaches to the preceding unit; the
                    // scan continues through it.
                    .sy, .is, .cm => {},
                    else => break,
                }
                j -= 1;
            }
            if (ascii_run) return saw_nu_ascii;
        }
        var saw_nu = false;
        var scan = try prevUnit(input, unit.info.info.start);
        while (scan) |u| {
            switch (u.class) {
                .nu => saw_nu = true,
                .sy, .is => {},
                else => break,
            }
            scan = try prevUnit(input, u.info.info.start);
        }
        return saw_nu;
    }

    /// Boundary decision when the preceding code point is SP:
    /// LB6 and LB7 first, then the SP* rules LB8, LB14, LB15a,
    /// LB16, LB17, and otherwise LB18.
    fn breakAfterSpace(cursor: *shell.Cursor(LineRules)) Error!bool {
        const input = cursor.input;
        const curr = try cursor.curr();
        // LB6: no break before hard breaks.
        if (isHardBreak(curr.class)) return false;
        // LB7: no break before spaces or zero-width space.
        if (curr.class == .sp or curr.class == .zw) return false;
        const before = try unitBeforeSpaces(input, cursor.pos);
        // LB8: break after zero-width space, even when spaces
        // intervene.
        if (before) |b| {
            if (b.class == .zw) return true;
        }
        // LB11: no break before WJ.
        if (curr.class == .wj) return false;
        // LB13: no break before CL, CP, EX, SY. (IS is
        // decided by LB15c and LB15d below.)
        if (curr.class == .cl or curr.class == .cp or curr.class == .ex or
            curr.class == .sy) return false;
        if (before) |b| {
            // LB14: no break after opening punctuation.
            if (b.class == .op) return false;
            // LB15a: no break after an initial quotation mark
            // in context.
            if (b.class == .qu and b.info.initial_quote and
                try lb15aContext(input, b)) return false;
        }
        // LB15b: no break before a final quotation mark that
        // lies before a space, a prohibited break, another
        // quotation mark, a hard break, or end of text.
        if (curr.class == .qu and curr.final_quote) {
            const next = try nextUnitClass(input, curr);
            if (next == null) return false;
            switch (next.?) {
                .sp, .gl, .wj, .cl, .qu, .cp, .ex, .is, .sy,
                .bk, .cr, .lf, .nl, .zw => return false,
                else => {},
            }
        }
        // LB15c: break before a decimal mark after a space.
        // LB15d: otherwise no break before IS.
        if (curr.class == .is) {
            const next = try nextUnitClass(input, curr);
            return next != null and next.? == .nu;
        }
        if (before) |b| {
            // LB16: no break between closing punctuation and a
            // nonstarter.
            if ((b.class == .cl or b.class == .cp) and
                classAfterSpaces(curr) == .ns) return false;
            // LB17: no break within solidus pairs.
            if (b.class == .b2 and classAfterSpaces(curr) == .b2) return false;
        }
        // LB18: break after spaces.
        return true;
    }

    fn isAlOrHl(class: LbClass) bool {
        return class == .al or class == .hl;
    }

    fn isKorean(class: LbClass) bool {
        return class == .jl or class == .jv or class == .jt or
            class == .h2 or class == .h3;
    }

    /// AK, AS, or U+25CC DOTTED CIRCLE (LB28a). The dotted
    /// circle has class AL; the rule references the code point.
    fn isAkGroup(unit: Unit) bool {
        return unit.class == .ak or unit.class == .as or
            unit.info.info.cp == 0x25CC;
    }

    fn isAkOrDotted(unit: Unit) bool {
        return unit.class == .ak or unit.info.info.cp == 0x25CC;
    }

    pub fn breakAt(cursor: *shell.Cursor(LineRules)) Error!bool {
        const input = cursor.input;
        const pos = cursor.pos;
        const prev_raw = (try cursor.prev()).?;

        // LB4 and LB5 for BK, LF, and NL are decided by the
        // preceding code point alone; the boundary code point
        // is decoded only when a rule needs it.
        if (prev_raw.class == .bk or prev_raw.class == .lf or
            prev_raw.class == .nl) return true;
        // LB8: break after zero-width space, except before a
        // hard break, space, or zero-width space (LB6 and LB7
        // precede LB8).
        if (prev_raw.class == .zw) {
            const curr = try cursor.curr();
            return !isHardBreak(curr.class) and curr.class != .sp and
                curr.class != .zw;
        }
        // LB5: break after CR, except CR × LF.
        if (prev_raw.class == .cr) {
            const curr = try cursor.curr();
            return curr.class != .lf;
        }
        // Boundaries after spaces resolve through the SP*
        // rules.
        if (prev_raw.class == .sp) return breakAfterSpace(cursor);

        const curr = try cursor.curr();
        // LB6: no break before hard breaks.
        if (isHardBreak(curr.class)) return false;
        // LB7: no break before spaces or zero-width space.
        if (curr.class == .sp or curr.class == .zw) return false;
        // LB8a: no break after ZWJ.
        if (prev_raw.class == .zwj) return false;
        // LB9/LB10: no break before a combining mark or ZWJ;
        // it belongs to the preceding unit (the excluded-base
        // cases are decided by LB4, LB5, LB8, and LB18 above).
        if (isCmOrZwj(curr.class)) return false;

        // An ASCII preceding code point is its own unit,
        // except the C0 controls, which have class CM.
        const pe = if (prev_raw.info.cp < 0x80 and !isCmOrZwj(prev_raw.class))
            Unit{ .class = prev_raw.class, .info = prev_raw, .east_asian = false }
        else
            (try prevUnit(input, pos)).?;
        const pc = pe.class;
        const cc = curr.class;

        // LB11: no break before or after WJ.
        if (pc == .wj or cc == .wj) return false;
        // LB12: no break after GL.
        if (pc == .gl) return false;
        // LB12a: no break before GL except after SP, BA, HY.
        if (cc == .gl and pc != .ba and pc != .hy) return false;
        // LB13: no break before CL, CP, EX, IS, SY.
        if (cc == .cl or cc == .cp or cc == .ex or cc == .is or
            cc == .sy) return false;
        // LB14: no break after OP (the SP* form is handled in
        // breakAfterSpace).
        if (pc == .op) return false;
        // LB15a: no break after an initial quotation mark in
        // context.
        if (pc == .qu and pe.info.initial_quote and
            try lb15aContext(input, pe)) return false;
        // LB15b: no break before a final quotation mark that
        // lies before a space, a prohibited break, another
        // quotation mark, a hard break, or end of text.
        if (cc == .qu and curr.final_quote) {
            const next = try nextUnitClass(input, curr);
            if (next == null) return false;
            switch (next.?) {
                .sp, .gl, .wj, .cl, .qu, .cp, .ex, .is, .sy,
                .bk, .cr, .lf, .nl, .zw => return false,
                else => {},
            }
        }
        // LB16: no break between closing punctuation and a
        // nonstarter.
        if ((pc == .cl or pc == .cp) and cc == .ns) return false;
        // LB17: no break within solidus pairs.
        if (pc == .b2 and cc == .b2) return false;
        // LB19: no break before non-initial quotation marks
        // or after non-final quotation marks. LB19a: unless
        // surrounded by East Asian characters, no break on
        // either side of a quotation mark.
        if (cc == .qu) {
            if (!curr.initial_quote) return false;
            if (!pe.east_asian) return false;
            const next = try nextUnit(input, curr);
            if (next == null or !next.?.east_asian) return false;
        }
        if (pc == .qu) {
            if (!pe.info.final_quote) return false;
            if (!isEastAsian(curr.eaw)) return false;
            const before = try prevUnit(input, pe.info.info.start);
            if (before == null or !before.?.east_asian) return false;
        }
        // LB20: break before and after unresolved CB.
        if (pc == .cb or cc == .cb) return true;
        // LB20a: no break after a word-initial hyphen (HY or
        // U+2010) before AL.
        if ((pc == .hy or pe.info.info.cp == 0x2010) and cc == .al) {
            const before = try prevUnit(input, pe.info.info.start);
            if (before == null) return false;
            switch (before.?.class) {
                .bk, .cr, .lf, .nl, .sp, .zw, .cb, .gl => return false,
                else => {},
            }
        }
        // LB21: no break before BA, HY, NS, or after BB.
        if (cc == .ba or cc == .hy or cc == .ns or pc == .bb) return false;
        // LB21a: no break after Hebrew letter + hyphen before
        // a non-Hebrew letter; the BA form excludes East Asian
        // break-after characters.
        if ((pc == .hy or (pc == .ba and !pe.east_asian)) and cc != .hl) {
            if (try prevUnit(input, pe.info.info.start)) |before| {
                if (before.class == .hl) return false;
            }
        }
        // LB21b: no break between solidus and Hebrew letters.
        if (pc == .sy and cc == .hl) return false;
        // LB22: no break before IN.
        if (cc == .in) return false;
        // LB23: no break between letters and digits.
        if (isAlOrHl(pc) and cc == .nu) return false;
        if (pc == .nu and isAlOrHl(cc)) return false;
        // LB23a: no break between numeric prefixes and
        // ideographs or emoji, or between ideographs or emoji
        // and numeric postfixes.
        if (pc == .pr and (cc == .id or cc == .eb or cc == .em)) return false;
        if ((pc == .id or pc == .eb or pc == .em) and cc == .po) return false;
        // LB24: no break between numeric prefix/postfix and
        // letters.
        if ((pc == .pr or pc == .po) and isAlOrHl(cc)) return false;
        if (isAlOrHl(pc) and (cc == .pr or cc == .po)) return false;
        // LB25: no break between the numeric pairs. The
        // CL/CP pairs and the SY/IS pairs before PO, PR, and
        // NU require a preceding numeric run NU (SY|IS)*;
        // the PO/PR pairs before OP require a following NU
        // or IS NU; the remaining pairs are unconditional.
        if ((pc == .cl or pc == .cp) and (cc == .po or cc == .pr)) {
            if (try numericContextBefore(input, pe)) return false;
        }
        if ((pc == .sy or pc == .is) and
            (cc == .po or cc == .pr or cc == .nu))
        {
            if (pc == .is and cc == .nu) return false;
            if (try numericContextBefore(input, pe)) return false;
        }
        if (pc == .nu and (cc == .po or cc == .pr or cc == .nu)) return false;
        if ((pc == .po or pc == .pr) and cc == .nu) return false;
        if ((pc == .po or pc == .pr) and cc == .op) {
            if (try nextUnit(input, curr)) |next| {
                if (next.class == .nu) return false;
                if (next.class == .is) {
                    if (try nextUnit(input, next.info)) |after| {
                        if (after.class == .nu) return false;
                    }
                }
            }
        }
        if (pc == .hy and cc == .nu) return false;
        // LB26: no break within a Korean syllable block.
        if (pc == .jl and (cc == .jl or cc == .jv or cc == .h2 or cc == .h3)) return false;
        if ((pc == .jv or pc == .h2) and (cc == .jv or cc == .jt)) return false;
        if ((pc == .jt or pc == .h3) and cc == .jt) return false;
        // LB27: Korean syllable blocks behave as ID for
        // numeric prefix/postfix.
        if (isKorean(pc) and cc == .po) return false;
        if (pc == .pr and isKorean(cc)) return false;
        // LB28: no break between alphabetics.
        if (isAlOrHl(pc) and isAlOrHl(cc)) return false;
        // LB28a: no break inside Brahmic orthographic
        // syllables.
        if (pc == .ap and isAkGroup(.{ .class = cc, .info = curr, .east_asian = isEastAsian(curr.eaw) })) return false;
        if (isAkGroup(pe) and (cc == .vf or cc == .vi)) return false;
        if (pc == .vi and isAkOrDotted(.{ .class = cc, .info = curr, .east_asian = isEastAsian(curr.eaw) })) {
            if (try prevUnit(input, pe.info.info.start)) |before| {
                if (isAkGroup(before)) return false;
            }
        }
        if (isAkGroup(pe) and isAkGroup(.{ .class = cc, .info = curr, .east_asian = isEastAsian(curr.eaw) })) {
            if (try nextUnitClass(input, curr)) |next| {
                if (next == .vf) return false;
            }
        }
        // LB29: no break between numeric punctuation and
        // alphabetics.
        if (pc == .is and isAlOrHl(cc)) return false;
        // LB30: no break between letters, numbers, or ordinary
        // symbols and opening or closing parentheses, except
        // East Asian (F, W, H) parentheses.
        if ((isAlOrHl(pc) or pc == .nu) and cc == .op and
            !isEastAsian(curr.eaw)) return false;
        if (pc == .cp and !pe.east_asian and
            (isAlOrHl(cc) or cc == .nu)) return false;
        // LB30a: break between regional indicators only when
        // an even number precede the boundary.
        if (pc == .ri and cc == .ri) {
            var count: usize = 1;
            var scan = try prevUnit(input, pe.info.info.start);
            while (scan) |unit| {
                if (unit.class != .ri) break;
                count += 1;
                scan = try prevUnit(input, unit.info.info.start);
            }
            if (count % 2 == 1) return false;
        }
        // LB30b: no break between an emoji base (or an
        // unassigned Extended_Pictographic code point) and an
        // emoji modifier.
        if ((pc == .eb or pe.info.lb30b_base) and cc == .em) return false;
        // LB31: break everywhere else.
        return true;
    }
};

const EnabledLineBreakIterator = shell.BreakIterator(LineRules);

/// Iterator over line segments (UAX #14 line break
/// opportunities). Each segment ends at a mandatory break or
/// at a position where a line may end; trailing spaces belong
/// to the segment they follow. When the segmentation build
/// option is false, initialization is a compile error naming
/// the option.
pub const LineBreakIterator = if (build_options.enable_segmentation) EnabledLineBreakIterator else DisabledLineBreakIterator;

const DisabledLineBreakIterator = struct {
    pub fn init(_: []const u8) DisabledLineBreakIterator {
        @compileError("unorm: segmentation used but the package was built with -Dsegmentation=false");
    }

    pub fn next(_: *DisabledLineBreakIterator) Error!?Span {
        unreachable;
    }
};

fn expectSegments(input: []const u8, expected: []const []const u8) !void {
    const t = std.testing;
    var it = LineBreakIterator.init(input);
    for (expected) |exp| {
        const span = (try it.next()).?;
        try t.expectEqualStrings(exp, span.text(input));
    }
    try t.expect((try it.next()) == null);
}

test "line breaking basics" {
    try expectSegments("Hello world", &.{ "Hello ", "world" });
    try expectSegments("a\nb", &.{ "a\n", "b" });
    try expectSegments("a\r\nb", &.{ "a\r\n", "b" });
    try expectSegments("a\u{200B}b", &.{ "a\u{200B}", "b" });
    try expectSegments("", &.{});
}

test "line breaking numbers and quotes" {
    try expectSegments("(12.35)", &.{"(12.35)"});
    try expectSegments("$9.99", &.{"$9.99"});
    try expectSegments("\u{00AB}bonjour\u{00BB}", &.{"\u{00AB}bonjour\u{00BB}"});
    try expectSegments("\u{00AB} bonjour \u{00BB}", &.{"\u{00AB} bonjour \u{00BB}"});
    try expectSegments("\u{00AB} bonjour \u{00BB} x", &.{ "\u{00AB} bonjour \u{00BB} ", "x" });
}

test "line breaking emoji and flags" {
    try expectSegments("\u{1F468}\u{200D}\u{1F469}", &.{"\u{1F468}\u{200D}\u{1F469}"});
    try expectSegments("\u{1F44D}\u{1F3FD}", &.{"\u{1F44D}\u{1F3FD}"});
    try expectSegments("\u{1F1E6}\u{1F1E7}\u{1F1E8}\u{1F1E9}", &.{
        "\u{1F1E6}\u{1F1E7}",
        "\u{1F1E8}\u{1F1E9}",
    });
}

test "line breaking combining and jamo" {
    try expectSegments("e\u{0301}x", &.{"e\u{0301}x"});
    try expectSegments("\u{1100}\u{1161}\u{11A8}", &.{"\u{1100}\u{1161}\u{11A8}"});
    try expectSegments("\u{05D0}-a", &.{"\u{05D0}-a"});
    try expectSegments("\u{05D0}-\u{05D0}", &.{ "\u{05D0}-", "\u{05D0}" });
}

test "line breaking ill-formed input" {
    const t = std.testing;
    var it = LineBreakIterator.init("ok\n\xFF");
    const span = (try it.next()).?;
    try t.expectEqualStrings("ok\n", span.text("ok\n\xFF"));
    try t.expectError(error.InvalidUtf8, it.next());
    var it2 = LineBreakIterator.init("ok \xFF");
    try t.expectError(error.InvalidUtf8, it2.next());
}
