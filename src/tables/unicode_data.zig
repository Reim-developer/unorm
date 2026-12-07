//! Lookups over the generated Unicode data tables: canonical
//! combining class, decomposition, composition, quick-check
//! values, segmentation classes, case folding mappings, and
//! Hangul syllable arithmetic (UAX #15 Section 3).
//!
//! All property tables share one shape: a two-stage table with
//! 256-entry blocks, generated as stage arrays by
//! tools/gen_tables.zig and read through the generic TwoStage,
//! ClassTable, and BoolTable lookups below. Sorted mapping
//! tables (decompositions, foldings) are read through the
//! generic seqLookup and pairLookup binary searches.

const std = @import("std");
const tables = @import("tables");
const build_options = @import("build_options");

// ---------------------------------------------------------------------
// Generic table lookups
// ---------------------------------------------------------------------

/// Two-stage property table lookup: stage1 maps each 256-code
/// point block to a deduplicated stage2 block.
pub fn TwoStage(comptime stage1: []const u16, comptime stage2: []const [256]u8) type {
    return struct {
        pub inline fn get(cp: u21) u8 {
            return stage2[stage1[cp >> 8]][cp & 0xFF];
        }
    };
}

/// Two-stage lookup returning a class enum value.
pub fn ClassTable(comptime Class: type, comptime stage1: []const u16, comptime stage2: []const [256]u8) type {
    return struct {
        pub inline fn get(cp: u21) Class {
            return @fromBackingInt(@intCast(stage2[stage1[cp >> 8]][cp & 0xFF]));
        }
    };
}

/// Two-stage lookup returning a boolean property value.
pub fn BoolTable(comptime stage1: []const u16, comptime stage2: []const [256]u8) type {
    return struct {
        pub inline fn get(cp: u21) bool {
            return stage2[stage1[cp >> 8]][cp & 0xFF] != 0;
        }
    };
}

/// Binary search in a sorted one-to-many mapping table. Returns
/// the mapped sequence, or null when `cp` has no entry.
pub fn seqLookup(entries: []const tables.DecompEntry, blob: []const u21, cp: u21) ?[]const u21 {
    var lo: usize = 0;
    var hi: usize = entries.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (entries[mid].cp < cp) {
            lo = mid + 1;
        } else if (entries[mid].cp > cp) {
            hi = mid;
        } else {
            const e = entries[mid];
            return blob[e.offset..][0..e.len];
        }
    }
    return null;
}

/// Binary search in a sorted pair table by key. Returns the
/// matching entry, or null when `key` has no entry.
pub fn pairLookup(
    comptime Entry: type,
    entries: []const Entry,
    key: u64,
    comptime keyFn: fn (Entry) u64,
) ?Entry {
    var lo: usize = 0;
    var hi: usize = entries.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const mid_key = keyFn(entries[mid]);
        if (mid_key < key) {
            lo = mid + 1;
        } else if (mid_key > key) {
            hi = mid;
        } else {
            return entries[mid];
        }
    }
    return null;
}

// ---------------------------------------------------------------------
// Normalization data
// ---------------------------------------------------------------------

const ccc_table = TwoStage(&tables.ccc_stage1, &tables.ccc_stage2);

/// Canonical combining class of a code point (0 for starters).
pub inline fn ccc(cp: u21) u8 {
    if (cp < 0x80) return 0;
    return ccc_table.get(cp);
}

/// Quick-check value of a code point for one normalization form.
pub const QuickCheck = enum(u2) { yes = 0, no = 1, maybe = 2 };

/// Normalization forms (UAX #15).
pub const Form = enum {
    nfc,
    nfd,
    nfkc,
    nfkd,

    /// True for the composed forms (NFC, NFKC).
    pub fn isComposed(self: Form) bool {
        return self == .nfc or self == .nfkc;
    }

    /// True for the compatibility forms (NFKC, NFKD).
    pub fn isCompatibility(self: Form) bool {
        return self == .nfkc or self == .nfkd;
    }
};

const quick_check_table = TwoStage(&tables.quick_check_stage1, &tables.quick_check_stage2);

/// Quick-check value of `cp` for `form`.
pub inline fn quickCheck(form: Form, cp: u21) QuickCheck {
    if (cp < 0x80) return .yes;
    const shift: u3 = switch (form) {
        .nfc => 0,
        .nfd => 2,
        .nfkc => 4,
        .nfkd => 6,
    };
    return @fromBackingInt(@intCast(@as(u2, @truncate(quick_check_table.get(cp) >> shift))));
}

// Hangul syllable constants (Unicode Standard, Section 3.12).
const s_base: u32 = 0xAC00;
const l_base: u32 = 0x1100;
const v_base: u32 = 0x1161;
const t_base: u32 = 0x11A7;
const l_count: u32 = 19;
const v_count: u32 = 21;
const t_count: u32 = 28;
const n_count: u32 = v_count * t_count;
const s_count: u32 = l_count * n_count;

/// Maximum length of a fully expanded decomposition. The longest
/// compatibility expansion in Unicode 16.0.0 is 18 code points;
/// 32 provides margin.
pub const max_decomp_len = 32;

/// Write the full decomposition of `cp` for `form` into `buf` and
/// return the slice. Code points without a decomposition map to
/// themselves.
pub fn decompose(comptime form: Form, cp: u21, buf: *[max_decomp_len]u21) []const u21 {
    if (cp < 0x80) {
        buf[0] = cp;
        return buf[0..1];
    }
    if (cp >= s_base and cp < s_base + s_count) {
        const s_index = cp - s_base;
        buf[0] = @intCast(l_base + s_index / n_count);
        buf[1] = @intCast(v_base + (s_index % n_count) / t_count);
        const t = s_index % t_count;
        if (t == 0) return buf[0..2];
        buf[2] = @intCast(t_base + t);
        return buf[0..3];
    }
    if (comptime form.isCompatibility()) {
        // Callers guarantee the form is enabled: public entry
        // points reject compatibility forms at compile time
        // when the nfkc build option is false.
        if (comptime build_options.enable_nfkc) {
            if (seqLookup(&tables.compat_decomp, &tables.compat_decomp_blob, cp)) |seq| {
                @memcpy(buf[0..seq.len], seq);
                return buf[0..seq.len];
            }
        } else unreachable;
    } else {
        if (seqLookup(&tables.canon_decomp, &tables.canon_decomp_blob, cp)) |seq| {
            @memcpy(buf[0..seq.len], seq);
            return buf[0..seq.len];
        }
    }
    buf[0] = cp;
    return buf[0..1];
}

/// Compose a starter and a following code point into their primary
/// composite, if one exists. Applies Hangul composition
/// algorithmically and the composition mapping table otherwise.
pub fn compose(starter: u21, second: u21) ?u21 {
    // No composition pair has an ASCII second element (the
    // smallest second element is U+0300; Hangul seconds are
    // jamo), so ASCII never composes as a second element.
    if (second < 0x80) return null;
    // Hangul L + V.
    if (starter >= l_base and starter < l_base + l_count and
        second >= v_base and second < v_base + v_count)
    {
        const l_index = starter - l_base;
        const v_index = second - v_base;
        return @intCast(s_base + (l_index * v_count + v_index) * t_count);
    }
    // Hangul LV + T.
    if (starter >= s_base and starter < s_base + s_count and
        (starter - s_base) % t_count == 0 and
        second > t_base and second < t_base + t_count)
    {
        return @intCast(@as(u32, starter) + (second - t_base));
    }
    const key = (@as(u64, starter) << 21) | second;
    const pair = pairLookup(tables.CompositionPair, &tables.composition_pairs, key, struct {
        fn keyOf(e: tables.CompositionPair) u64 {
            return e.key;
        }
    }.keyOf) orelse return null;
    return pair.composite;
}

// ---------------------------------------------------------------------
// Case folding data
// ---------------------------------------------------------------------

/// Full case folding sequence of `cp`, or null when `cp` folds
/// to itself.
pub fn foldFullSeq(cp: u21) ?[]const u21 {
    if (comptime !build_options.enable_case_folding) unreachable;
    return seqLookup(&tables.fold_full, &tables.fold_full_blob, cp);
}

/// Simple case folding of `cp`, or null when `cp` folds to
/// itself.
pub fn foldSimpleValue(cp: u21) ?u21 {
    if (comptime !build_options.enable_case_folding) unreachable;
    const pair = pairLookup(tables.SimpleFold, &tables.fold_simple, cp, struct {
        fn keyOf(e: tables.SimpleFold) u64 {
            return e.cp;
        }
    }.keyOf) orelse return null;
    return pair.folded;
}

// ---------------------------------------------------------------------
// Segmentation data
// ---------------------------------------------------------------------

/// Word_Break property values (UAX #29).
pub const WbClass = tables.WbClass;

/// Sentence_Break property values (UAX #29).
pub const SbClass = tables.SbClass;

/// Line_Break property values after the LB1 default resolutions
/// of UAX #14 (AI, SG, and XX resolve to AL; CJ to NS; SA to CM
/// or AL by general category), so the unresolved values do not
/// occur.
pub const LbClass = tables.LbClass;

/// East_Asian_Width property values (UAX #11), used by LB30.
pub const EawClass = tables.EawClass;

const wb_table = ClassTable(WbClass, &tables.wb_stage1, &tables.wb_stage2);
const sb_table = ClassTable(SbClass, &tables.sb_stage1, &tables.sb_stage2);
const lb_table = ClassTable(LbClass, &tables.lb_stage1, &tables.lb_stage2);
const eaw_table = ClassTable(EawClass, &tables.eaw_stage1, &tables.eaw_stage2);
const ext_pict_table = BoolTable(&tables.ext_pict_stage1, &tables.ext_pict_stage2);
const initial_quote_table = BoolTable(&tables.initial_quote_stage1, &tables.initial_quote_stage2);
const final_quote_table = BoolTable(&tables.final_quote_stage1, &tables.final_quote_stage2);
const lb30b_base_table = BoolTable(&tables.lb30b_base_stage1, &tables.lb30b_base_stage2);

/// Word_Break class of `cp`.
pub inline fn wbClass(cp: u21) WbClass {
    return wb_table.get(cp);
}

/// Sentence_Break class of `cp`.
pub inline fn sbClass(cp: u21) SbClass {
    return sb_table.get(cp);
}

/// True when `cp` has the Extended_Pictographic property.
pub inline fn isExtendedPictographic(cp: u21) bool {
    return ext_pict_table.get(cp);
}

/// Line_Break class of `cp`, with LB1 defaults applied.
pub inline fn lbClass(cp: u21) LbClass {
    return lb_table.get(cp);
}

/// East_Asian_Width class of `cp`.
pub inline fn eaw(cp: u21) EawClass {
    return eaw_table.get(cp);
}

/// True when `cp` is a quotation mark with the Initial_Punctuation
/// general category (the Pi side of LB15a).
pub inline fn isInitialQuote(cp: u21) bool {
    return initial_quote_table.get(cp);
}

/// True when `cp` is a quotation mark with the Final_Punctuation
/// general category (the Pf side of LB15b).
pub inline fn isFinalQuote(cp: u21) bool {
    return final_quote_table.get(cp);
}

/// True when `cp` is an unassigned code point with the
/// Extended_Pictographic property (the second LB30b base form).
pub inline fn isLb30bBase(cp: u21) bool {
    return lb30b_base_table.get(cp);
}

// ---------------------------------------------------------------------
// Case mapping data
// ---------------------------------------------------------------------

/// Maximum length of a full uppercase mapping.
pub const max_upper_len = if (build_options.enable_case_mapping) tables.max_upper_len else 0;

/// Maximum length of a full lowercase mapping.
pub const max_lower_len = if (build_options.enable_case_mapping) tables.max_lower_len else 0;

/// Maximum length of a full titlecase mapping.
pub const max_title_len = if (build_options.enable_case_mapping) tables.max_title_len else 0;

/// Full uppercase sequence of `cp`, or null when `cp` maps to
/// itself.
pub fn upperSeq(cp: u21) ?[]const u21 {
    if (comptime !build_options.enable_case_mapping) unreachable;
    return seqLookup(&tables.upper_full, &tables.upper_full_blob, cp);
}

/// Full lowercase sequence of `cp`, or null when `cp` maps to
/// itself. The context-sensitive Final_Sigma rule is not part of
/// this table; it is applied by the case-mapping engine.
pub fn lowerSeq(cp: u21) ?[]const u21 {
    if (comptime !build_options.enable_case_mapping) unreachable;
    return seqLookup(&tables.lower_full, &tables.lower_full_blob, cp);
}

/// Full titlecase sequence of `cp`, or null when `cp` maps to
/// itself.
pub fn titleSeq(cp: u21) ?[]const u21 {
    if (comptime !build_options.enable_case_mapping) unreachable;
    return seqLookup(&tables.title_full, &tables.title_full_blob, cp);
}

/// Simple uppercase mapping of `cp`, or null when `cp` maps to
/// itself.
pub fn upperSimpleValue(cp: u21) ?u21 {
    if (comptime !build_options.enable_case_mapping) unreachable;
    const pair = pairLookup(tables.SimpleUpper, &tables.upper_simple, cp, struct {
        fn keyOf(e: tables.SimpleUpper) u64 {
            return e.cp;
        }
    }.keyOf) orelse return null;
    return pair.mapped;
}

/// Simple lowercase mapping of `cp`, or null when `cp` maps to
/// itself.
pub fn lowerSimpleValue(cp: u21) ?u21 {
    if (comptime !build_options.enable_case_mapping) unreachable;
    const pair = pairLookup(tables.SimpleLower, &tables.lower_simple, cp, struct {
        fn keyOf(e: tables.SimpleLower) u64 {
            return e.cp;
        }
    }.keyOf) orelse return null;
    return pair.mapped;
}

/// Simple titlecase mapping of `cp`, or null when `cp` maps to
/// itself.
pub fn titleSimpleValue(cp: u21) ?u21 {
    if (comptime !build_options.enable_case_mapping) unreachable;
    const pair = pairLookup(tables.SimpleTitle, &tables.title_simple, cp, struct {
        fn keyOf(e: tables.SimpleTitle) u64 {
            return e.cp;
        }
    }.keyOf) orelse return null;
    return pair.mapped;
}

const empty_stage1: [4352]u16 = @splat(0);
const empty_stage2: [1][256]u8 = @splat(@splat(0));

const cased_table = BoolTable(
    if (build_options.enable_case_mapping) &tables.cased_stage1 else &empty_stage1,
    if (build_options.enable_case_mapping) &tables.cased_stage2 else &empty_stage2,
);
const case_ignorable_table = BoolTable(
    if (build_options.enable_case_mapping) &tables.case_ignorable_stage1 else &empty_stage1,
    if (build_options.enable_case_mapping) &tables.case_ignorable_stage2 else &empty_stage2,
);

/// True when `cp` has the Cased property.
pub inline fn isCased(cp: u21) bool {
    return cased_table.get(cp);
}

/// True when `cp` has the Case_Ignorable property.
pub inline fn isCaseIgnorable(cp: u21) bool {
    return case_ignorable_table.get(cp);
}

test "hangul decompose and compose" {
    const t = std.testing;
    var buf: [max_decomp_len]u21 = undefined;
    // U+AC01 = U+1100 U+1161 U+11A8
    try t.expectEqualSlices(u21, &.{ 0x1100, 0x1161, 0x11A8 }, decompose(.nfd, 0xAC01, &buf));
    try t.expectEqualSlices(u21, &.{ 0x1100, 0x1161 }, decompose(.nfd, 0xAC00, &buf));
    try t.expectEqual(@as(?u21, 0xAC00), compose(0x1100, 0x1161));
    try t.expectEqual(@as(?u21, 0xAC01), compose(0xAC00, 0x11A8));
    try t.expectEqual(@as(?u21, null), compose(0xAC01, 0x11A8));
}

test "table decompose and compose" {
    const t = std.testing;
    var buf: [max_decomp_len]u21 = undefined;
    try t.expectEqualSlices(u21, &.{ 0x0041, 0x030A }, decompose(.nfd, 0x00C5, &buf));
    try t.expectEqual(@as(?u21, 0x00C5), compose(0x0041, 0x030A));
    // U+212B ANGSTROM SIGN decomposes canonically to U+00C5, then to
    // 0041 030A; it is a composition exclusion and never composes.
    try t.expectEqualSlices(u21, &.{ 0x0041, 0x030A }, decompose(.nfd, 0x212B, &buf));
    // U+0344: excluded composite of 0308 0301.
    try t.expectEqual(@as(?u21, null), compose(0x0308, 0x0301));
    try t.expectEqual(@as(u8, 230), ccc(0x0301));
    try t.expectEqual(@as(u8, 0), ccc(0x0041));
}

test "line break and case mapping tables" {
    const t = std.testing;
    try t.expectEqual(LbClass.ba, lbClass(0x0009));
    try t.expectEqual(LbClass.lf, lbClass(0x000A));
    try t.expectEqual(LbClass.sp, lbClass(0x0020));
    // U+0E31 THAI CHARACTER MAI HAN-AKAT: class SA in
    // LineBreak.txt, resolved to CM by LB1 (general category Mn).
    try t.expectEqual(LbClass.cm, lbClass(0x0E31));
    try t.expectEqual(LbClass.al, lbClass(0x0E01));
    try t.expectEqual(EawClass.w, eaw(0x4E2D));
    try t.expect(isInitialQuote(0x00AB));
    try t.expect(isFinalQuote(0x00BB));
    try t.expect(isLb30bBase(0x1F0FF));
    try t.expect(!isLb30bBase(0x1F600));
    try t.expectEqualSlices(u21, &.{ 0x0053, 0x0053 }, upperSeq(0x00DF).?);
    try t.expectEqualSlices(u21, &.{ 0x0053, 0x0073 }, titleSeq(0x00DF).?);
    try t.expectEqualSlices(u21, &.{ 0x0069, 0x0307 }, lowerSeq(0x0130).?);
    try t.expectEqual(@as(?u21, 0x01C5), titleSimpleValue(0x01C6));
    try t.expectEqual(@as(?u21, 0x01C4), upperSimpleValue(0x01C6));
    try t.expect(isCased(0x0041));
    try t.expect(!isCased(0x0030));
    try t.expect(isCaseIgnorable(0x0027));
    try t.expect(!isCaseIgnorable(0x0041));
}
