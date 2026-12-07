//! Word boundaries (UAX #29 Section 4.1.1).
//!
//! Boundaries are decided by the ordered rules WB1-WB999
//! (Unicode 16.0.0, revision 45) applied at each code point
//! boundary, with the Ignore rule WB4 implemented by its
//! replacement form (UAX #29 Section 6.2) through the shared
//! significant-code-point scanner.

const std = @import("std");
const shell = @import("shell.zig");
const ud = @import("../tables/unicode_data.zig");
const build_options = @import("build_options");

const Error = shell.Error;
const Span = shell.Span;
const CpInfo = shell.CpInfo;

const WbClass = ud.WbClass;

const WbInfo = struct {
    info: CpInfo,
    class: WbClass,
    ext_pict: bool,
};

fn wbIgnored(class: WbClass) bool {
    return class == .extend or class == .format or class == .zwj;
}

fn wbException(class: WbClass) bool {
    return class == .cr or class == .lf or class == .newline;
}

fn isAhLetter(class: WbClass) bool {
    return class == .aletter or class == .hebrew_letter;
}

fn isMidNumLetQ(class: WbClass) bool {
    return class == .mid_num_let or class == .single_quote;
}

const ascii_wb_class: [128]WbClass = blk: {
    @setEvalBranchQuota(100_000);
    var a: [128]WbClass = undefined;
    for (0..128) |i| a[i] = ud.wbClass(@intCast(i));
    break :blk a;
};

const ascii_ext_pict: [128]bool = blk: {
    @setEvalBranchQuota(100_000);
    var a: [128]bool = undefined;
    for (0..128) |i| a[i] = ud.isExtendedPictographic(@intCast(i));
    break :blk a;
};

fn classify(info: CpInfo) WbInfo {
    if (info.cp < 0x80) {
        return .{
            .info = info,
            .class = ascii_wb_class[info.cp],
            .ext_pict = ascii_ext_pict[info.cp],
        };
    }
    return .{
        .info = info,
        .class = ud.wbClass(info.cp),
        .ext_pict = ud.isExtendedPictographic(info.cp),
    };
}

const WordRules = struct {
    pub const Info = WbInfo;

    pub fn infoAt(input: []const u8, pos: usize) Error!Info {
        return classify(try shell.decodeAt(input, pos));
    }

    pub fn prevInfo(input: []const u8, pos: usize) Error!?Info {
        const back = (try shell.prevCp(input, pos)) orelse return null;
        return classify(back);
    }

    pub fn isIgnored(info: Info) bool {
        return wbIgnored(info.class);
    }

    pub fn isException(info: Info) bool {
        return wbException(info.class);
    }

    pub fn breakAt(cursor: *shell.Cursor(WordRules)) Error!bool {
        const input = cursor.input;
        const pos = cursor.pos;
        const prev_raw = (try cursor.prev()).?;

        // WB3a for LF and Newline is decided by the preceding
        // code point alone; the boundary code point is decoded
        // only when a rule needs it.
        if (prev_raw.class == .lf or prev_raw.class == .newline) return true;
        const curr = try cursor.curr();
        // WB3: CR × LF.
        if (prev_raw.class == .cr and curr.class == .lf) return false;
        // WB3a: break after newlines.
        if (prev_raw.class == .cr) return true;
        // WB3b: break before newlines.
        if (wbException(curr.class)) return true;
        // WB3c: ZWJ × Extended_Pictographic.
        if (prev_raw.class == .zwj and curr.ext_pict) return false;
        // WB3d: WSegSpace × WSegSpace.
        if (prev_raw.class == .wseg_space and curr.class == .wseg_space) return false;
        // WB4 (replacement): no break before ignored code points.
        if (wbIgnored(curr.class)) return false;

        // The previous significant code point is the
        // preceding code point itself unless it is ignored.
        const p = if (!wbIgnored(prev_raw.class)) prev_raw else
            (try WordScanner.prevSignificant(input, pos)) orelse return true;
        // p2 (the significant code point before p) is computed
        // only by the rules that need it.
        var p2_cache: ?WbInfo = null;
        var p2_computed = false;
        const pc = p.class;
        const cc = curr.class;

        // WB5.
        if (isAhLetter(pc) and isAhLetter(cc)) return false;
        // WB6. The forward lookahead is evaluated only when a
        // rule needs it, so ill-formed bytes beyond the boundary
        // do not mask a span that ends at the boundary.
        if (isAhLetter(pc) and (cc == .mid_letter or isMidNumLetQ(cc))) {
            if (try WordScanner.nextSignificant(input, curr.info.end)) |next| {
                if (isAhLetter(next.class)) return false;
            }
        }
        // WB7.
        if ((pc == .mid_letter or isMidNumLetQ(pc)) and isAhLetter(cc)) {
            if (!p2_computed) {
                p2_cache = try WordScanner.prevSignificant(input, p.info.start);
                p2_computed = true;
            }
            if (p2_cache) |prev2| {
                if (isAhLetter(prev2.class)) return false;
            }
        }
        // WB7a.
        if (pc == .hebrew_letter and cc == .single_quote) return false;
        // WB7b.
        if (pc == .hebrew_letter and cc == .double_quote) {
            if (try WordScanner.nextSignificant(input, curr.info.end)) |next| {
                if (next.class == .hebrew_letter) return false;
            }
        }
        // WB7c.
        if (pc == .double_quote and cc == .hebrew_letter) {
            if (!p2_computed) {
                p2_cache = try WordScanner.prevSignificant(input, p.info.start);
                p2_computed = true;
            }
            if (p2_cache) |prev2| {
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
            if (!p2_computed) {
                p2_cache = try WordScanner.prevSignificant(input, p.info.start);
                p2_computed = true;
            }
            if (p2_cache) |prev2| {
                if (prev2.class == .numeric) return false;
            }
        }
        // WB12.
        if (pc == .numeric and (cc == .mid_num or isMidNumLetQ(cc))) {
            if (try WordScanner.nextSignificant(input, curr.info.end)) |next| {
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
            var scan: ?WbInfo = p;
            while (scan) |c| {
                if (c.class != .regional_indicator) break;
                count += 1;
                scan = try WordScanner.prevSignificant(input, c.info.start);
            }
            if (count % 2 == 1) return false;
        }
        // WB999.
        return true;
    }
};

const WordScanner = shell.Scanner(WordRules);

const EnabledWordIterator = shell.BreakIterator(WordRules);

/// True when the segment's first significant code point is a
/// letter, number, or Katakana character (a word-like segment).
pub fn isWordSegment(input: []const u8, span: Span) bool {
    if (comptime !build_options.enable_segmentation) {
        @compileError("unorm: segmentation used but the package was built with -Dsegmentation=false");
    }
    var pos = span.start;
    while (pos < span.end) {
        const info = shell.decodeAt(input, pos) catch return false;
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
