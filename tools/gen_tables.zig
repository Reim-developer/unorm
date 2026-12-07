//! Generates src tables from pinned Unicode Character Database files.
//!
//! Usage: gen_tables <ucd-dir> <output.zig> [--nfkc|--no-nfkc]
//!        [--segmentation|--no-segmentation]
//!        [--case-folding|--no-case-folding]
//!        [--case-mapping|--no-case-mapping]
//!        [--collation|--no-collation] [--idna|--no-idna]
//!
//! Input files (Unicode 16.0.0):
//!   UnicodeData.txt, CompositionExclusions.txt,
//!   DerivedNormalizationProps.txt, CaseFolding.txt,
//!   SpecialCasing.txt, DerivedCoreProperties.txt,
//!   WordBreakProperty.txt, SentenceBreakProperty.txt,
//!   LineBreak.txt, EastAsianWidth.txt, emoji-data.txt,
//!   allkeys.txt, IdnaMappingTable.txt,
//!   DerivedJoiningType.txt, DerivedBidiClass.txt,
//!   Scripts.txt, PropList.txt

const std = @import("std");
const Allocator = std.mem.Allocator;

const max_cp: u32 = 0x110000;

const Range = struct { lo: u32, hi: u32 };

fn parseRange(s_raw: []const u8) !Range {
    const s = std.mem.trim(u8, s_raw, " \t");
    if (std.mem.indexOf(u8, s, "..")) |i| {
        return .{
            .lo = try std.fmt.parseInt(u32, s[0..i], 16),
            .hi = try std.fmt.parseInt(u32, s[i + 2 ..], 16),
        };
    }
    const v = try std.fmt.parseInt(u32, s, 16);
    return .{ .lo = v, .hi = v };
}

fn stripComment(line: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, line, '#')) |i| return line[0..i];
    return line;
}

fn splitFields(allocator: Allocator, line: []const u8) ![][]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, line, ';');
    while (it.next()) |f| {
        try list.append(allocator, std.mem.trim(u8, f, " \t\r"));
    }
    return list.toOwnedSlice(allocator);
}

fn parseCpList(allocator: Allocator, s: []const u8) ![]u21 {
    var list: std.ArrayList(u21) = .empty;
    var it = std.mem.splitScalar(u8, s, ' ');
    while (it.next()) |tok| {
        if (tok.len == 0) continue;
        try list.append(allocator, try std.fmt.parseInt(u21, tok, 16));
    }
    return list.toOwnedSlice(allocator);
}

const Ucd = struct {
    ccc: [max_cp]u8 = @splat(0),
    /// General_Category index per code point; index 0 is Cn
    /// (unassigned), the default for code points without a
    /// UnicodeData entry.
    gc: [max_cp]u8 = @splat(0),
    gc_values: std.ArrayList([]const u8) = .empty,
    canon_direct: std.AutoHashMap(u21, []const u21),
    compat_direct: std.AutoHashMap(u21, []const u21),
    full_composition_exclusion: std.AutoHashMap(u21, void),
    /// Packed quick-check: 2 bits per form (NFC, NFD, NFKC, NFKD);
    /// 0 = Yes, 1 = No, 2 = Maybe.
    quick_check: [max_cp]u8 = @splat(0),
    fold_full: std.AutoHashMap(u21, []const u21),
    fold_simple: std.AutoHashMap(u21, u21),
    simple_upper: std.AutoHashMap(u21, u21),
    simple_lower: std.AutoHashMap(u21, u21),
    simple_title: std.AutoHashMap(u21, u21),
    special_upper: std.AutoHashMap(u21, []const u21),
    special_lower: std.AutoHashMap(u21, []const u21),
    special_title: std.AutoHashMap(u21, []const u21),
    cased: [max_cp]bool = @splat(false),
    case_ignorable: [max_cp]bool = @splat(false),
    wb_class: [max_cp]u8 = @splat(0),
    sb_class: [max_cp]u8 = @splat(0),
    lb_class: [max_cp]u8 = @splat(0),
    eaw: [max_cp]u8 = @splat(0),
    ext_pict: [max_cp]bool = @splat(false),
    wb_values: std.ArrayList([]const u8) = .empty,
    sb_values: std.ArrayList([]const u8) = .empty,
    lb_values: std.ArrayList([]const u8) = .empty,
    eaw_values: std.ArrayList([]const u8) = .empty,
    // Collation (UTS #10 DUCET).
    ce_single: std.AutoHashMap(u21, []Ce),
    ce_contractions: std.ArrayList(Contraction) = .empty,
    implicit_ranges: std.ArrayList(ImplicitRange) = .empty,
    unified_ideograph: [max_cp]bool = @splat(false),
    max_variable: u16 = 0,
    // IDNA (UTS #46).
    idna_status: [max_cp]u8 = @splat(0),
    idna_mappings: std.AutoHashMap(u21, []const u21),
    joining_type: [max_cp]u8 = @splat(0),
    joining_values: std.ArrayList([]const u8) = .empty,
    bidi_class: [max_cp]u8 = @splat(0),
    bidi_values: std.ArrayList([]const u8) = .empty,
    script_class: [max_cp]u8 = @splat(0),
    script_values: std.ArrayList([]const u8) = .empty,
};

/// One collation element as parsed from allkeys.txt.
/// `variable` records the DUCET `*` marker; `quaternary`
/// is a shifted-alternate quaternary weight override
/// (0 = derive from the element kind), resolved after
/// parsing by resolveVariableWeights.
const Ce = struct {
    primary: u16,
    secondary: u16,
    tertiary: u16,
    variable: bool,
    quaternary: u16 = 0,
    fffe: bool = false,
};

/// One DUCET contraction: a code point sequence of length 2
/// or 3 mapping to a collation element sequence.
const Contraction = struct { cps: [3]u21, len: u8, ces: []Ce };

/// One @implicitweights range of allkeys.txt: code points in
/// the range take first implicit primary weight `aaaa` with
/// second weight (cp - base) | 0x8000.
const ImplicitRange = struct { lo: u32, hi: u32, aaaa: u16, base: u32 };

fn readUcdFile(allocator: Allocator, io: std.Io, dir_path: []const u8, name: []const u8) ![]u8 {
    const path = try std.fs.path.join(allocator, &.{ dir_path, name });
    defer allocator.free(path);
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(64 * 1024 * 1024));
}

fn parseUnicodeData(allocator: Allocator, ucd: *Ucd, data: []const u8) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    var pending_first: ?u32 = null;
    while (lines.next()) |raw_line| {
        const line = stripComment(raw_line);
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const fields = try splitFields(allocator, line);
        defer allocator.free(fields);
        if (fields.len < 6) continue;
        const cp = try std.fmt.parseInt(u32, fields[0], 16);
        const name = fields[1];
        const ccc = try std.fmt.parseInt(u8, fields[3], 10);
        const gc = try valueIndex(allocator, &ucd.gc_values, fields[2]);
        if (std.mem.endsWith(u8, name, ", First>")) {
            pending_first = cp;
            ucd.ccc[cp] = ccc;
            ucd.gc[cp] = gc;
            continue;
        }
        if (std.mem.endsWith(u8, name, ", Last>")) {
            const first = pending_first orelse return error.UnmatchedRange;
            var i = first;
            while (i <= cp) : (i += 1) {
                ucd.ccc[i] = ccc;
                ucd.gc[i] = gc;
            }
            pending_first = null;
            continue;
        }
        ucd.ccc[cp] = ccc;
        ucd.gc[cp] = gc;
        if (fields.len >= 15) {
            if (fields[12].len > 0) try ucd.simple_upper.put(@intCast(cp), try std.fmt.parseInt(u21, fields[12], 16));
            if (fields[13].len > 0) try ucd.simple_lower.put(@intCast(cp), try std.fmt.parseInt(u21, fields[13], 16));
            if (fields[14].len > 0) try ucd.simple_title.put(@intCast(cp), try std.fmt.parseInt(u21, fields[14], 16));
        }
        const decomp = fields[5];
        if (decomp.len == 0) continue;
        if (decomp[0] == '<') {
            const end = std.mem.indexOfScalar(u8, decomp, '>') orelse return error.BadDecomp;
            const cps = try parseCpList(allocator, std.mem.trim(u8, decomp[end + 1 ..], " "));
            try ucd.compat_direct.put(@intCast(cp), cps);
        } else {
            const cps = try parseCpList(allocator, decomp);
            try ucd.canon_direct.put(@intCast(cp), cps);
        }
    }
}

fn parseDerivedNormalizationProps(allocator: Allocator, ucd: *Ucd, data: []const u8) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = stripComment(raw_line);
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const fields = try splitFields(allocator, line);
        defer allocator.free(fields);
        if (fields.len < 2) continue;
        const range = try parseRange(fields[0]);
        const prop = fields[1];
        if (std.mem.eql(u8, prop, "Full_Composition_Exclusion")) {
            var i = range.lo;
            while (i <= range.hi) : (i += 1) try ucd.full_composition_exclusion.put(@intCast(i), {});
            continue;
        }
        const form_index: ?u3 = if (std.mem.eql(u8, prop, "NFC_QC"))
            0
        else if (std.mem.eql(u8, prop, "NFD_QC"))
            1
        else if (std.mem.eql(u8, prop, "NFKC_QC"))
            2
        else if (std.mem.eql(u8, prop, "NFKD_QC"))
            3
        else
            null;
        if (form_index) |fi| {
            if (fields.len < 3) continue;
            const v: u8 = if (std.mem.eql(u8, fields[2], "N")) 1 else if (std.mem.eql(u8, fields[2], "M")) 2 else 0;
            var i = range.lo;
            while (i <= range.hi) : (i += 1) {
                ucd.quick_check[i] |= v << (fi * 2);
            }
        }
    }
}

fn parseCaseFolding(allocator: Allocator, ucd: *Ucd, data: []const u8) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = stripComment(raw_line);
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const fields = try splitFields(allocator, line);
        defer allocator.free(fields);
        if (fields.len < 3) continue;
        const cp = try std.fmt.parseInt(u21, fields[0], 16);
        const status = fields[1];
        const mapping = try parseCpList(allocator, fields[2]);
        if (std.mem.eql(u8, status, "C") or std.mem.eql(u8, status, "F")) {
            try ucd.fold_full.put(cp, mapping);
        }
        if (std.mem.eql(u8, status, "C") or std.mem.eql(u8, status, "S")) {
            std.debug.assert(mapping.len == 1);
            try ucd.fold_simple.put(cp, mapping[0]);
            if (std.mem.eql(u8, status, "S")) allocator.free(mapping);
        }
    }
}

fn valueIndex(allocator: Allocator, values: *std.ArrayList([]const u8), v: []const u8) !u8 {
    for (values.items, 0..) |existing, i| {
        if (std.mem.eql(u8, existing, v)) return @intCast(i);
    }
    try values.append(allocator, try allocator.dupe(u8, v));
    return @intCast(values.items.len - 1);
}

fn parseBreakProperty(
    allocator: Allocator,
    data: []const u8,
    table: *[max_cp]u8,
    values: *std.ArrayList([]const u8),
) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        if (std.mem.indexOf(u8, raw_line, "@missing:")) |mi| {
            const rest = raw_line[mi + "@missing:".len ..];
            const fields = try splitFields(allocator, stripComment(rest));
            defer allocator.free(fields);
            if (fields.len >= 2) {
                const idx = try valueIndex(allocator, values, fields[1]);
                @memset(table, idx);
            }
            continue;
        }
        const line = stripComment(raw_line);
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const fields = try splitFields(allocator, line);
        defer allocator.free(fields);
        if (fields.len < 2) continue;
        const range = try parseRange(fields[0]);
        const idx = try valueIndex(allocator, values, fields[1]);
        var i = range.lo;
        while (i <= range.hi) : (i += 1) table[i] = idx;
    }
}

fn parseEmojiData(allocator: Allocator, ucd: *Ucd, data: []const u8) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = stripComment(raw_line);
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const fields = try splitFields(allocator, line);
        defer allocator.free(fields);
        if (fields.len < 2) continue;
        if (!std.mem.eql(u8, fields[1], "Extended_Pictographic")) continue;
        const range = try parseRange(fields[0]);
        var i = range.lo;
        while (i <= range.hi) : (i += 1) ucd.ext_pict[i] = true;
    }
}

/// Parse SpecialCasing.txt unconditional full case mappings.
/// Conditional mappings (language-specific lt/tr/az and the
/// Final_Sigma context rule) are not stored: language-specific
/// mappings are out of scope, and Final_Sigma is implemented
/// by the lowercase engine.
fn parseSpecialCasing(allocator: Allocator, ucd: *Ucd, data: []const u8) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = stripComment(raw_line);
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const fields = try splitFields(allocator, line);
        defer allocator.free(fields);
        if (fields.len < 4) continue;
        const condition = if (fields.len > 4) fields[4] else "";
        if (condition.len > 0) continue;
        const cp = try std.fmt.parseInt(u21, fields[0], 16);
        if (fields[1].len > 0) try ucd.special_lower.put(cp, try parseCpList(allocator, fields[1]));
        if (fields[2].len > 0) try ucd.special_title.put(cp, try parseCpList(allocator, fields[2]));
        if (fields[3].len > 0) try ucd.special_upper.put(cp, try parseCpList(allocator, fields[3]));
    }
}

/// Parse the Cased and Case_Ignorable properties from
/// DerivedCoreProperties.txt.
fn parseDerivedCoreProperties(allocator: Allocator, ucd: *Ucd, data: []const u8) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = stripComment(raw_line);
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const fields = try splitFields(allocator, line);
        defer allocator.free(fields);
        if (fields.len < 2) continue;
        const is_cased = std.mem.eql(u8, fields[1], "Cased");
        const is_ignorable = std.mem.eql(u8, fields[1], "Case_Ignorable");
        if (!is_cased and !is_ignorable) continue;
        const range = try parseRange(fields[0]);
        var i = range.lo;
        while (i <= range.hi) : (i += 1) {
            if (is_cased) ucd.cased[i] = true;
            if (is_ignorable) ucd.case_ignorable[i] = true;
        }
    }
}

fn findValue(values: []const []const u8, v: []const u8) ?u8 {
    for (values, 0..) |existing, i| {
        if (std.mem.eql(u8, existing, v)) return @intCast(i);
    }
    return null;
}

/// Parse allkeys.txt (the DUCET): single-code-point entries,
/// contractions, and @implicitweights ranges. Verifies the
/// UTS #10 well-formedness conditions the runtime relies on:
/// WF1 (no zero secondary weight with a nonzero tertiary
/// weight) and the variable-weight resolution of
/// resolveVariableWeights.
fn parseAllKeys(allocator: Allocator, ucd: *Ucd, data: []const u8) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = stripComment(raw_line);
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;
        if (std.mem.startsWith(u8, trimmed, "@implicitweights")) {
            const rest = std.mem.trim(u8, trimmed["@implicitweights".len..], " \t");
            const fields = try splitFields(allocator, rest);
            defer allocator.free(fields);
            if (fields.len < 2) return error.BadImplicitWeights;
            const range = try parseRange(fields[0]);
            const aaaa = try std.fmt.parseInt(u16, fields[1], 16);
            try ucd.implicit_ranges.append(allocator, .{
                .lo = range.lo,
                .hi = range.hi,
                .aaaa = aaaa,
                .base = 0, // resolved by buildImplicitClasses
            });
            continue;
        }
        if (trimmed[0] == '@') continue;
        const fields = try splitFields(allocator, trimmed);
        defer allocator.free(fields);
        if (fields.len < 2) continue;
        const cps = try parseCpList(allocator, fields[0]);
        defer allocator.free(cps);
        var ces: std.ArrayList(Ce) = .empty;
        errdefer ces.deinit(allocator);
        var rest = fields[1];
        while (std.mem.indexOfScalar(u8, rest, '[')) |open| {
            const close = std.mem.indexOfScalar(u8, rest[open..], ']') orelse return error.BadCe;
            const tok = rest[open + 1 .. open + close];
            // tok: [.PPPP.SSSS.TTTT] or [*PPPP.SSSS.TTTT]
            if (tok.len != 15) return error.BadCe;
            const variable = tok[0] == '*';
            if (!variable and tok[0] != '.') return error.BadCe;
            const ce = Ce{
                .primary = try std.fmt.parseInt(u16, tok[1..5], 16),
                .secondary = try std.fmt.parseInt(u16, tok[6..10], 16),
                .tertiary = try std.fmt.parseInt(u16, tok[11..15], 16),
                .variable = variable,
            };
            if (ce.secondary == 0 and ce.tertiary != 0) return error.Wf1Violation;
            if (variable and ce.primary > ucd.max_variable) ucd.max_variable = ce.primary;
            try ces.append(allocator, ce);
            rest = rest[open + close + 1 ..];
        }
        if (ces.items.len == 0) return error.BadCe;
        const owned = try ces.toOwnedSlice(allocator);
        if (cps.len == 1) {
            // U+FFFE is the collation segment separator
            // (UTS #10 Section 10.1.5): mark its
            // elements so backwards secondary comparison
            // can segment on them.
            if (cps[0] == 0xFFFE) {
                for (owned) |*ce| ce.fffe = true;
            }
            try ucd.ce_single.put(cps[0], owned);
        } else {
            if (cps.len > 3) return error.ContractionTooLong;
            var key: [3]u21 = .{ 0, 0, 0 };
            @memcpy(key[0..cps.len], cps);
            try ucd.ce_contractions.append(allocator, .{
                .cps = key,
                .len = @intCast(cps.len),
                .ces = owned,
            });
        }
    }
    try resolveVariableWeights(ucd);
}

/// Resolve per-element variable flags and quaternary
/// overrides (UTS #10 Sections 4 and 10.1.5). An element
/// is variable when the DUCET marks it with `*`.
/// Elements whose primary weight lies in 1..maxvariable
/// without the marker sit on a reserved primary weight
/// below the primary weight range (U+FFFE at 0200): they
/// keep their weights at levels 1-3 under shifted
/// alternate handling but carry the quaternary weight
/// 0001 instead of FFFF. The guard below rejects an
/// unmarked in-range element at or above the smallest
/// marked primary weight: such data would need a spec
/// review rather than silent reclassification.
fn resolveVariableWeights(ucd: *Ucd) !void {
    var min_marked: u16 = std.math.maxInt(u16);
    var it = ucd.ce_single.valueIterator();
    while (it.next()) |seq| {
        for (seq.*) |ce| {
            if (ce.variable and ce.primary < min_marked) min_marked = ce.primary;
        }
    }
    for (ucd.ce_contractions.items) |contraction| {
        for (contraction.ces) |ce| {
            if (ce.variable and ce.primary < min_marked) min_marked = ce.primary;
        }
    }
    const resolve = struct {
        fn one(ce: *Ce, max_variable: u16, min_marked_: u16) !void {
            if (ce.variable) return;
            if (ce.primary >= 1 and ce.primary <= max_variable) {
                if (ce.primary >= min_marked_) return error.UnmarkedVariableWeight;
                ce.quaternary = 0x0001;
            }
        }
    }.one;
    var it2 = ucd.ce_single.valueIterator();
    while (it2.next()) |seq| {
        for (seq.*) |*ce| try resolve(ce, ucd.max_variable, min_marked);
    }
    for (ucd.ce_contractions.items) |contraction| {
        for (contraction.ces) |*ce| try resolve(ce, ucd.max_variable, min_marked);
    }
}

/// Parse the Unified_Ideograph property from PropList.txt
/// (used for the UTS #10 implicit-weight Han split).
fn parsePropList(allocator: Allocator, ucd: *Ucd, data: []const u8) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = stripComment(raw_line);
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const fields = try splitFields(allocator, line);
        defer allocator.free(fields);
        if (fields.len < 2) continue;
        if (!std.mem.eql(u8, fields[1], "Unified_Ideograph")) continue;
        const range = try parseRange(fields[0]);
        var i = range.lo;
        while (i <= range.hi) : (i += 1) ucd.unified_ideograph[i] = true;
    }
}

/// IdnaStatus indices of the generated table; index 0
/// (disallowed) is the default for code points the mapping
/// table does not list.
const idna_status_values = [_][]const u8{ "disallowed", "valid", "ignored", "mapped", "deviation" };

/// Parse IdnaMappingTable.txt (UTS #46 Section 5): per-code
/// point status and the mapping for mapped and deviation
/// code points.
fn parseIdnaMappingTable(allocator: Allocator, ucd: *Ucd, data: []const u8) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = stripComment(raw_line);
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const fields = try splitFields(allocator, line);
        defer allocator.free(fields);
        if (fields.len < 2) continue;
        const range = try parseRange(fields[0]);
        const status = findValue(&idna_status_values, fields[1]) orelse return error.BadIdnaStatus;
        var i = range.lo;
        while (i <= range.hi) : (i += 1) ucd.idna_status[i] = status;
        if (status == 3 or status == 4) { // mapped or deviation
            const mapping = if (fields.len >= 3)
                try parseCpList(allocator, fields[2])
            else
                try allocator.alloc(u21, 0);
            var j = range.lo;
            while (j <= range.hi) : (j += 1) try ucd.idna_mappings.put(@intCast(j), mapping);
        }
    }
}

/// Parse DerivedBidiClass.txt. Unlike the break property
/// files, its @missing lines carry explicit ranges, and the
/// @missing values use long property value names while data
/// lines use short aliases; both are collected for the
/// fixed-enum remap in emitFixedClassTable.
fn parseDerivedBidiClass(allocator: Allocator, ucd: *Ucd, data: []const u8) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        if (std.mem.indexOf(u8, raw_line, "@missing:")) |mi| {
            const rest = raw_line[mi + "@missing:".len ..];
            const fields = try splitFields(allocator, stripComment(rest));
            defer allocator.free(fields);
            if (fields.len >= 2) {
                const range = try parseRange(fields[0]);
                const idx = try valueIndex(allocator, &ucd.bidi_values, fields[1]);
                var i = range.lo;
                while (i <= range.hi) : (i += 1) ucd.bidi_class[i] = idx;
            }
            continue;
        }
        const line = stripComment(raw_line);
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const fields = try splitFields(allocator, line);
        defer allocator.free(fields);
        if (fields.len < 2) continue;
        const range = try parseRange(fields[0]);
        const idx = try valueIndex(allocator, &ucd.bidi_values, fields[1]);
        var i = range.lo;
        while (i <= range.hi) : (i += 1) ucd.bidi_class[i] = idx;
    }
}

/// Apply the UAX #14 LB1 default class resolutions to the
/// parsed Line_Break table: AI, SG, and XX resolve to AL; CJ
/// resolves to NS; SA resolves to CM for General_Category Mn
/// and Mc and to AL otherwise. CB is left unresolved (LB20).
/// Unused values are dropped and the table is remapped.
fn resolveLineBreakClasses(allocator: Allocator, ucd: *Ucd) !void {
    const values = ucd.lb_values.items;
    const al = findValue(values, "AL") orelse return error.MissingLbClass;
    const cm = findValue(values, "CM") orelse return error.MissingLbClass;
    const ns = findValue(values, "NS") orelse return error.MissingLbClass;
    const gc_mn = findValue(ucd.gc_values.items, "Mn") orelse return error.MissingGc;
    const gc_mc = findValue(ucd.gc_values.items, "Mc") orelse return error.MissingGc;
    for (0..max_cp) |cp| {
        const cls = values[ucd.lb_class[cp]];
        if (std.mem.eql(u8, cls, "AI") or std.mem.eql(u8, cls, "SG") or std.mem.eql(u8, cls, "XX")) {
            ucd.lb_class[cp] = al;
        } else if (std.mem.eql(u8, cls, "CJ")) {
            ucd.lb_class[cp] = ns;
        } else if (std.mem.eql(u8, cls, "SA")) {
            ucd.lb_class[cp] = if (ucd.gc[cp] == gc_mn or ucd.gc[cp] == gc_mc) cm else al;
        }
    }
    // Drop values no code point resolves to, remapping indices.
    var used: [256]bool = @splat(false);
    for (0..max_cp) |cp| used[ucd.lb_class[cp]] = true;
    var remap: [256]u8 = undefined;
    var kept: std.ArrayList([]const u8) = .empty;
    for (values, 0..) |v, i| {
        if (!used[i]) continue;
        remap[i] = @intCast(kept.items.len);
        try kept.append(allocator, v);
    }
    for (0..max_cp) |cp| ucd.lb_class[cp] = remap[ucd.lb_class[cp]];
    ucd.lb_values = kept;
}

const SBase: u32 = 0xAC00;
const LCount: u32 = 19;
const VCount: u32 = 21;
const TCount: u32 = 28;
const NCount: u32 = VCount * TCount;
const SCount: u32 = LCount * NCount;

fn hangulDecompose(cp: u32, out: *std.ArrayList(u21), allocator: Allocator) !bool {
    if (cp < SBase or cp >= SBase + SCount) return false;
    const s_index = cp - SBase;
    const l: u21 = @intCast(0x1100 + s_index / NCount);
    const v: u21 = @intCast(0x1161 + (s_index % NCount) / TCount);
    const t = s_index % TCount;
    try out.append(allocator, l);
    try out.append(allocator, v);
    if (t > 0) try out.append(allocator, @intCast(0x11A7 + t));
    return true;
}

fn expandCanon(allocator: Allocator, ucd: *const Ucd, cp: u21, out: *std.ArrayList(u21), depth: u32) !void {
    std.debug.assert(depth < 32);
    if (try hangulDecompose(cp, out, allocator)) return;
    if (ucd.canon_direct.get(cp)) |direct| {
        for (direct) |sub| try expandCanon(allocator, ucd, sub, out, depth + 1);
        return;
    }
    try out.append(allocator, cp);
}

fn expandCompat(allocator: Allocator, ucd: *const Ucd, cp: u21, out: *std.ArrayList(u21), depth: u32) !void {
    std.debug.assert(depth < 32);
    if (try hangulDecompose(cp, out, allocator)) return;
    if (ucd.compat_direct.get(cp)) |direct| {
        for (direct) |sub| try expandCompat(allocator, ucd, sub, out, depth + 1);
        return;
    }
    if (ucd.canon_direct.get(cp)) |direct| {
        for (direct) |sub| try expandCompat(allocator, ucd, sub, out, depth + 1);
        return;
    }
    try out.append(allocator, cp);
}

const DecompEntry = struct { cp: u21, offset: u32, len: u8 };

fn buildDecompTable(
    allocator: Allocator,
    ucd: *const Ucd,
    compat: bool,
    entries: *std.ArrayList(DecompEntry),
    blob: *std.ArrayList(u21),
) !void {
    var cp: u32 = 0;
    while (cp < max_cp) : (cp += 1) {
        const c: u21 = @intCast(cp);
        var expanded: std.ArrayList(u21) = .empty;
        defer expanded.deinit(allocator);
        if (compat) {
            try expandCompat(allocator, ucd, c, &expanded, 0);
        } else {
            try expandCanon(allocator, ucd, c, &expanded, 0);
        }
        if (expanded.items.len == 1 and expanded.items[0] == c) continue;
        // Hangul syllables decompose algorithmically; exclude from table.
        if (cp >= SBase and cp < SBase + SCount) continue;
        try entries.append(allocator, .{
            .cp = c,
            .offset = @intCast(blob.items.len),
            .len = @intCast(expanded.items.len),
        });
        try blob.appendSlice(allocator, expanded.items);
    }
}

/// Emit the two stage arrays of a two-stage property table.
/// The lookup itself is the generic TwoStage/ClassTable/
/// BoolTable in src/tables/unicode_data.zig; the generator
/// emits data only.
fn emitStageArrays(
    writer: *std.Io.Writer,
    allocator: Allocator,
    name: []const u8,
    table: *const [max_cp]u8,
) !void {
    const block_size = 256;
    const block_count = max_cp / block_size;
    var blocks: std.ArrayList([block_size]u8) = .empty;
    defer blocks.deinit(allocator);
    var stage1: [block_count]u16 = undefined;
    for (0..block_count) |b| {
        var block: [block_size]u8 = undefined;
        @memcpy(&block, table[b * block_size ..][0..block_size]);
        var found: ?usize = null;
        for (blocks.items, 0..) |existing, i| {
            if (std.mem.eql(u8, &existing, &block)) {
                found = i;
                break;
            }
        }
        if (found) |i| {
            stage1[b] = @intCast(i);
        } else {
            stage1[b] = @intCast(blocks.items.len);
            try blocks.append(allocator, block);
        }
    }
    try writer.print("pub const {s}_stage1 = [_]u16{{", .{name});
    for (stage1, 0..) |v, i| {
        if (i % 16 == 0) try writer.writeAll("\n    ");
        try writer.print("{d}, ", .{v});
    }
    try writer.writeAll("\n};\n");
    try writer.print("pub const {s}_stage2 = [_][256]u8{{\n", .{name});
    for (blocks.items) |block| {
        try writer.writeAll("    .{");
        for (block, 0..) |v, i| {
            if (i % 16 == 0) try writer.writeAll("\n        ");
            try writer.print("{d}, ", .{v});
        }
        try writer.writeAll("\n    },\n");
    }
    try writer.writeAll("};\n");
}

fn snakeCase(allocator: Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s, 0..) |ch, i| {
        if (std.ascii.isUpper(ch)) {
            if (i > 0 and (std.ascii.isLower(s[i - 1]) or std.ascii.isDigit(s[i - 1]))) try out.append(allocator, '_');
            try out.append(allocator, std.ascii.toLower(ch));
        } else if (ch == '_') {
            try out.append(allocator, '_');
        } else {
            try out.append(allocator, ch);
        }
    }
    return out.toOwnedSlice(allocator);
}

/// Emit stage arrays for a boolean property table.
fn emitBoolStageArrays(
    writer: *std.Io.Writer,
    allocator: Allocator,
    name: []const u8,
    table: []const bool,
) !void {
    const bytes = try allocator.alloc(u8, max_cp);
    defer allocator.free(bytes);
    for (0..max_cp) |i| bytes[i] = if (table[i]) 1 else 0;
    try emitStageArrays(writer, allocator, name, @ptrCast(bytes.ptr));
}

/// Emit the two stage arrays of a two-stage table with
/// 16-bit values (the collation code point to entry index
/// table). The lookup is TwoStageU16 in
/// src/tables/unicode_data.zig.
fn emitStageArraysU16(
    writer: *std.Io.Writer,
    allocator: Allocator,
    name: []const u8,
    table: *const [max_cp]u16,
) !void {
    const block_size = 256;
    const block_count = max_cp / block_size;
    var blocks: std.ArrayList([block_size]u16) = .empty;
    defer blocks.deinit(allocator);
    var stage1: [block_count]u16 = undefined;
    for (0..block_count) |b| {
        var block: [block_size]u16 = undefined;
        @memcpy(&block, table[b * block_size ..][0..block_size]);
        var found: ?usize = null;
        for (blocks.items, 0..) |existing, i| {
            if (std.mem.eql(u16, &existing, &block)) {
                found = i;
                break;
            }
        }
        if (found) |i| {
            stage1[b] = @intCast(i);
        } else {
            stage1[b] = @intCast(blocks.items.len);
            try blocks.append(allocator, block);
        }
    }
    try writer.print("pub const {s}_stage1 = [_]u16{{", .{name});
    for (stage1, 0..) |v, i| {
        if (i % 16 == 0) try writer.writeAll("\n    ");
        try writer.print("{d}, ", .{v});
    }
    try writer.writeAll("\n};\n");
    try writer.print("pub const {s}_stage2 = [_][256]u16{{\n", .{name});
    for (blocks.items) |block| {
        try writer.writeAll("    .{");
        for (block, 0..) |v, i| {
            if (i % 16 == 0) try writer.writeAll("\n        ");
            try writer.print("{d}, ", .{v});
        }
        try writer.writeAll("\n    },\n");
    }
    try writer.writeAll("};\n");
}

/// One fixed-enum class of emitFixedClassTable: the enum tag
/// and the source property value names (short or long) that
/// map to it. Source values matching no class take the
/// first class (index 0), which callers use as the catch-all.
const FixedClass = struct { tag: []const u8, names: []const []const u8 };

/// Emit a class enum with fixed tags plus stage arrays for a
/// table parsed into collected source values: source values
/// are remapped to the fixed classes by name.
/// Emit the stage arrays of a fixed class table (the enum
/// type is emitted separately by emitFixedClassEnum).
fn emitFixedClassArrays(
    writer: *std.Io.Writer,
    allocator: Allocator,
    table_name: []const u8,
    table: *const [max_cp]u8,
    values: []const []const u8,
    classes: []const FixedClass,
) !void {
    var remap: [256]u8 = @splat(0);
    for (values, 0..) |v, i| {
        for (classes, 0..) |class, ci| {
            for (class.names) |name| {
                if (std.mem.eql(u8, v, name)) remap[i] = @intCast(ci);
            }
        }
    }
    const remapped = try allocator.alloc(u8, max_cp);
    defer allocator.free(remapped);
    for (0..max_cp) |cp| remapped[cp] = remap[table[cp]];
    try emitStageArrays(writer, allocator, table_name, @ptrCast(remapped.ptr));
}

/// Fixed class lists for the IDNA property tables: the
/// emitted enum tags and the UCD value names mapping to
/// each tag (index 0 is the catch-all class).
const joining_classes = [_]FixedClass{
    .{ .tag = "u", .names = &.{ "U", "Non_Joining" } },
    .{ .tag = "r", .names = &.{"R"} },
    .{ .tag = "l", .names = &.{"L"} },
    .{ .tag = "d", .names = &.{"D"} },
    .{ .tag = "c", .names = &.{"C"} },
    .{ .tag = "t", .names = &.{"T"} },
};

const bidi_classes = [_]FixedClass{
    .{ .tag = "other", .names = &.{} },
    .{ .tag = "l", .names = &.{ "L", "Left_To_Right" } },
    .{ .tag = "r", .names = &.{ "R", "Right_To_Left" } },
    .{ .tag = "al", .names = &.{ "AL", "Arabic_Letter" } },
    .{ .tag = "an", .names = &.{ "AN", "Arabic_Number" } },
    .{ .tag = "en", .names = &.{ "EN", "European_Number" } },
    .{ .tag = "es", .names = &.{ "ES", "European_Separator" } },
    .{ .tag = "cs", .names = &.{ "CS", "Common_Separator" } },
    .{ .tag = "et", .names = &.{ "ET", "European_Terminator" } },
    .{ .tag = "on", .names = &.{ "ON", "Other_Neutral" } },
    .{ .tag = "bn", .names = &.{ "BN", "Boundary_Neutral" } },
    .{ .tag = "nsm", .names = &.{ "NSM", "Nonspacing_Mark" } },
};

const script_classes = [_]FixedClass{
    .{ .tag = "other", .names = &.{} },
    .{ .tag = "greek", .names = &.{"Greek"} },
    .{ .tag = "hebrew", .names = &.{"Hebrew"} },
    .{ .tag = "hiragana", .names = &.{"Hiragana"} },
    .{ .tag = "katakana", .names = &.{"Katakana"} },
    .{ .tag = "han", .names = &.{"Han"} },
};

/// Emit only the enum type of a fixed class table. Type
/// declarations are emitted unconditionally so that disabled
/// features still resolve their type aliases; only the data
/// arrays are gated by the feature options.
fn emitFixedClassEnum(
    writer: *std.Io.Writer,
    enum_name: []const u8,
    classes: []const FixedClass,
) !void {
    try writer.print("pub const {s} = enum(u8) {{\n", .{enum_name});
    for (classes, 0..) |class, ci| {
        try writer.print("    {s} = {d},\n", .{ class.tag, ci });
    }
    try writer.writeAll("};\n");
}

/// One implicit-weight class (UTS #10 Table 16): code
/// points of the class take first implicit primary weight
/// `aaaa + ((cp - base) >> 15)` and second weight
/// `((cp - base) & 0x7FFF) | 0x8000`.
const ImplicitClassDef = struct { aaaa: u16, base: u32 };

/// Build the implicit-weight class list from the parsed
/// @implicitweights ranges: class 0 is the residual class
/// (AAAA base FBC0), then one class per distinct AAAA in
/// ascending order with base = the smallest range start
/// for that AAAA, then the core and other Han classes
/// (FB40, FB80). The list is derived entirely from
/// allkeys.txt, so a Unicode version that adds an
/// implicit class needs no generator change. A range
/// spanning 0x8000 or more code points from its class
/// base would carry into the next AAAA value and is
/// rejected.
fn buildImplicitClasses(allocator: Allocator, ucd: *const Ucd) ![]ImplicitClassDef {
    return implicitClassesFromRanges(allocator, ucd.implicit_ranges.items);
}

/// Derive the implicit-weight classes from the
/// @implicitweights ranges: the residual class first,
/// then one class per distinct AAAA value in ascending
/// order with base = the minimum range low bound, then
/// the two Han classes. A class whose ranges span
/// 0x8000 or more code points from its base cannot be
/// represented by the two-element implicit weight form
/// and is rejected.
fn implicitClassesFromRanges(allocator: Allocator, ranges: []const ImplicitRange) ![]ImplicitClassDef {
    var aaaas: std.ArrayList(u16) = .empty;
    defer aaaas.deinit(allocator);
    for (ranges) |range| {
        if (std.mem.indexOfScalar(u16, aaaas.items, range.aaaa) == null) {
            try aaaas.append(allocator, range.aaaa);
        }
    }
    std.sort.block(u16, aaaas.items, {}, std.sort.asc(u16));
    var classes: std.ArrayList(ImplicitClassDef) = .empty;
    errdefer classes.deinit(allocator);
    try classes.append(allocator, .{ .aaaa = 0xFBC0, .base = 0 });
    for (aaaas.items) |aaaa| {
        var base: u32 = std.math.maxInt(u32);
        for (ranges) |range| {
            if (range.aaaa == aaaa and range.lo < base) base = range.lo;
        }
        for (ranges) |range| {
            if (range.aaaa == aaaa and range.hi - base >= 0x8000) {
                return error.ImplicitRangeTooWide;
            }
        }
        try classes.append(allocator, .{ .aaaa = aaaa, .base = base });
    }
    try classes.append(allocator, .{ .aaaa = 0xFB40, .base = 0 });
    try classes.append(allocator, .{ .aaaa = 0xFB80, .base = 0 });
    return classes.toOwnedSlice(allocator);
}

fn implicitClassOf(ucd: *const Ucd, classes: []const ImplicitClassDef, cp: u32) u8 {
    if (ucd.ce_single.contains(@intCast(cp))) return 0;
    if (ucd.gc[cp] != 0) {
        for (ucd.implicit_ranges.items) |range| {
            if (cp >= range.lo and cp <= range.hi) {
                for (classes, 0..) |class, i| {
                    if (class.aaaa == range.aaaa and i != 0) return @intCast(i);
                }
                unreachable;
            }
        }
    }
    if (ucd.unified_ideograph[cp]) {
        const core = (cp >= 0x4E00 and cp <= 0x9FFF) or (cp >= 0xF900 and cp <= 0xFAFF);
        return @intCast(if (core) classes.len - 2 else classes.len - 1);
    }
    return 0;
}

/// Emit the collation type declarations. Emitted
/// unconditionally so that a disabled collation build
/// still resolves the type aliases in unicode_data.zig.
fn emitCollationTypes(writer: *std.Io.Writer, classes: []const ImplicitClassDef) !void {
    try writer.writeAll("pub const CollationElement = struct { primary: u16, secondary: u16, tertiary: u16, quaternary: u16 = 0, flags: u8 = 0 };\n");
    try writer.writeAll("pub const collation_flag_variable: u8 = 1;\n");
    try writer.writeAll("pub const collation_flag_fffe: u8 = 2;\n");
    try writer.writeAll("pub const ImplicitClass = enum(u8) {\n");
    try writer.writeAll("    other = 0,\n");
    for (classes[1 .. classes.len - 2], 1..) |class, i| {
        try writer.print("    implicit_{x:0>4} = {d},\n", .{ class.aaaa, i });
    }
    try writer.print("    han_core = {d},\n", .{classes.len - 2});
    try writer.print("    han_other = {d},\n", .{classes.len - 1});
    try writer.writeAll("};\n");
    try writer.writeAll("pub const ImplicitParams = struct { aaaa: u16, base: u32 };\n");
    try writer.writeAll("pub const collation_implicit_params = [_]ImplicitParams{\n");
    for (classes) |class| {
        try writer.print("    .{{ .aaaa = 0x{X}, .base = 0x{X} }},\n", .{ class.aaaa, class.base });
    }
    try writer.writeAll("};\n");
}

/// Emit the DUCET collation tables: the collation element
/// blob, per-entry slices, the code point to entry index
/// table, the contraction table, the has-contraction table,
/// and the implicit-weight class table.
fn ceFlags(ce: Ce) u8 {
    var flags: u8 = 0;
    if (ce.variable) flags |= 1;
    if (ce.fffe) flags |= 2;
    return flags;
}

fn emitCollationTables(writer: *std.Io.Writer, allocator: Allocator, ucd: *const Ucd) !void {
    // Entry 0 is the empty entry (no explicit mapping).
    var entries: std.ArrayList(struct { offset: u32, len: u8 }) = .empty;
    defer entries.deinit(allocator);
    try entries.append(allocator, .{ .offset = 0, .len = 0 });
    var blob: std.ArrayList(Ce) = .empty;
    defer blob.deinit(allocator);
    var cp_entry: [max_cp]u16 = @splat(0);
    var has_contraction: [max_cp]bool = @splat(false);
    // Single-code-point entries in code point order.
    var cp: u32 = 0;
    while (cp < max_cp) : (cp += 1) {
        const seq = ucd.ce_single.get(@intCast(cp)) orelse continue;
        cp_entry[cp] = @intCast(entries.items.len);
        try entries.append(allocator, .{
            .offset = @intCast(blob.items.len),
            .len = @intCast(seq.len),
        });
        try blob.appendSlice(allocator, seq);
    }
    // Contractions, sorted by packed key (cp0, cp1, cp2).
    const ContractionItem = struct { key: u64, len: u8, entry: u16 };
    var contraction_items: std.ArrayList(ContractionItem) = .empty;
    defer contraction_items.deinit(allocator);
    for (ucd.ce_contractions.items) |contraction| {
        const entry_index: u16 = @intCast(entries.items.len);
        try entries.append(allocator, .{
            .offset = @intCast(blob.items.len),
            .len = @intCast(contraction.ces.len),
        });
        try blob.appendSlice(allocator, contraction.ces);
        has_contraction[contraction.cps[0]] = true;
        try contraction_items.append(allocator, .{
            .key = (@as(u64, contraction.cps[0]) << 42) |
                (@as(u64, contraction.cps[1]) << 21) |
                @as(u64, contraction.cps[2]),
            .len = contraction.len,
            .entry = entry_index,
        });
    }
    std.sort.block(ContractionItem, contraction_items.items, {}, struct {
        fn lt(_: void, a: ContractionItem, b: ContractionItem) bool {
            return a.key < b.key;
        }
    }.lt);

    const implicit_classes = try buildImplicitClasses(allocator, ucd);
    defer allocator.free(implicit_classes);
    try writer.print("pub const collation_max_variable: u16 = 0x{X};\n", .{ucd.max_variable});
    try emitCollationTypes(writer, implicit_classes);
    try writer.writeAll("pub const collation_ce_blob = [_]CollationElement{\n");
    for (blob.items) |ce| {
        try writer.print(
            "    .{{ .primary = 0x{X}, .secondary = 0x{X}, .tertiary = 0x{X}, .quaternary = 0x{X}, .flags = {d} }},\n",
            .{ ce.primary, ce.secondary, ce.tertiary, ce.quaternary, ceFlags(ce) },
        );
    }
    try writer.writeAll("};\n");
    try writer.writeAll("pub const CollationEntry = struct { offset: u32, len: u8 };\n");
    try writer.writeAll("pub const collation_ce_entries = [_]CollationEntry{\n");
    for (entries.items) |e| {
        try writer.print("    .{{ .offset = {d}, .len = {d} }},\n", .{ e.offset, e.len });
    }
    try writer.writeAll("};\n");
    try emitStageArraysU16(writer, allocator, "collation_cp_entry", &cp_entry);
    try writer.writeAll("pub const CollationContraction = struct { key: u64, len: u8, entry: u16 };\n");
    try writer.writeAll("pub const collation_contractions = [_]CollationContraction{\n");
    for (contraction_items.items) |item| {
        try writer.print(
            "    .{{ .key = 0x{X}, .len = {d}, .entry = {d} }},\n",
            .{ item.key, item.len, item.entry },
        );
    }
    try writer.writeAll("};\n");
    try emitBoolStageArrays(writer, allocator, "collation_has_contraction", &has_contraction);
    const implicit = try allocator.alloc(u8, max_cp);
    defer allocator.free(implicit);
    for (0..max_cp) |i| implicit[i] = implicitClassOf(ucd, implicit_classes, @intCast(i));
    try emitStageArrays(writer, allocator, "collation_implicit", @ptrCast(implicit.ptr));
}

/// Build a full case mapping table: SpecialCasing
/// unconditional mappings take precedence, then the simple
/// mapping, then the fallback simple mapping (titlecase
/// falls back to uppercase). Identity mappings are omitted.
fn buildFullCaseMap(
    allocator: Allocator,
    special: *const std.AutoHashMap(u21, []const u21),
    simple: *const std.AutoHashMap(u21, u21),
    fallback: ?*const std.AutoHashMap(u21, u21),
) !std.AutoHashMap(u21, []const u21) {
    var full = std.AutoHashMap(u21, []const u21).init(allocator);
    var cp: u32 = 0;
    while (cp < max_cp) : (cp += 1) {
        const c: u21 = @intCast(cp);
        if (special.get(c)) |seq| {
            if (seq.len == 1 and seq[0] == c) continue;
            try full.put(c, seq);
            continue;
        }
        const s = simple.get(c) orelse if (fallback) |f| f.get(c) else null;
        if (s) |v| {
            if (v == c) continue;
            const seq = try allocator.alloc(u21, 1);
            seq[0] = v;
            try full.put(c, seq);
        }
    }
    return full;
}

fn maxSeqLen(map: *const std.AutoHashMap(u21, []const u21)) usize {
    var max: usize = 1;
    var it = map.valueIterator();
    while (it.next()) |seq| {
        if (seq.len > max) max = seq.len;
    }
    return max;
}

/// Emit a simple (one-to-one) case mapping pair table.
fn emitSimpleCaseTable(
    writer: *std.Io.Writer,
    allocator: Allocator,
    type_name: []const u8,
    table_name: []const u8,
    map: *const std.AutoHashMap(u21, u21),
) !void {
    var items: std.ArrayList(PairItem) = .empty;
    defer items.deinit(allocator);
    var it = map.iterator();
    while (it.next()) |entry| {
        if (entry.key_ptr.* == entry.value_ptr.*) continue;
        try items.append(allocator, .{ .key = entry.key_ptr.*, .value = entry.value_ptr.* });
    }
    std.sort.block(PairItem, items.items, {}, struct {
        fn lt(_: void, a: PairItem, b: PairItem) bool {
            return a.key < b.key;
        }
    }.lt);
    try emitPairTable(writer, type_name, table_name, "cp", "u21", "mapped", items.items);
}

fn emitClassEnum(
    writer: *std.Io.Writer,
    allocator: Allocator,
    enum_name: []const u8,
    values: []const []const u8,
) !void {
    try writer.print("pub const {s} = enum(u8) {{\n", .{enum_name});
    for (values, 0..) |v, i| {
        const tag = try snakeCase(allocator, v);
        defer allocator.free(tag);
        try writer.print("    {s} = {d},\n", .{ tag, i });
    }
    try writer.writeAll("};\n");
}

/// Emit a one-to-many mapping table: sorted DecompEntry array
/// plus code point blob. Entries must be sorted by code point
/// with blob offsets already assigned.
fn emitSeqTable(
    writer: *std.Io.Writer,
    name: []const u8,
    entries: []const DecompEntry,
    blob: []const u21,
) !void {
    try writer.print("pub const {s} = [_]DecompEntry{{\n", .{name});
    for (entries) |e| {
        try writer.print("    .{{ .cp = 0x{X}, .offset = {d}, .len = {d} }},\n", .{ e.cp, e.offset, e.len });
    }
    try writer.writeAll("};\n");
    try writer.print("pub const {s}_blob = [_]u21{{", .{name});
    for (blob, 0..) |v, i| {
        if (i % 12 == 0) try writer.writeAll("\n    ");
        try writer.print("0x{X}, ", .{v});
    }
    try writer.writeAll("\n};\n");
}

/// Emit a one-to-many mapping table from a code point to
/// sequence map, sorted by code point.
fn emitSeqTableFromMap(
    writer: *std.Io.Writer,
    allocator: Allocator,
    name: []const u8,
    map: *const std.AutoHashMap(u21, []const u21),
) !void {
    var entries: std.ArrayList(DecompEntry) = .empty;
    defer entries.deinit(allocator);
    var it = map.iterator();
    while (it.next()) |entry| {
        try entries.append(allocator, .{
            .cp = entry.key_ptr.*,
            .offset = 0,
            .len = @intCast(entry.value_ptr.*.len),
        });
    }
    std.sort.block(DecompEntry, entries.items, {}, struct {
        fn lt(_: void, a: DecompEntry, b: DecompEntry) bool {
            return a.cp < b.cp;
        }
    }.lt);
    var blob: std.ArrayList(u21) = .empty;
    defer blob.deinit(allocator);
    for (entries.items) |*e| {
        e.offset = @intCast(blob.items.len);
        try blob.appendSlice(allocator, map.get(e.cp).?);
    }
    try emitSeqTable(writer, name, entries.items, blob.items);
}

const PairItem = struct { key: u64, value: u21 };

/// Emit a sorted key-to-code-point pair table with its entry
/// type. Items must be sorted by key.
fn emitPairTable(
    writer: *std.Io.Writer,
    type_name: []const u8,
    table_name: []const u8,
    key_field: []const u8,
    key_type: []const u8,
    value_field: []const u8,
    items: []const PairItem,
) !void {
    try writer.print("pub const {s} = struct {{ {s}: {s}, {s}: u21 }};\n", .{ type_name, key_field, key_type, value_field });
    try writer.print("pub const {s} = [_]{s}{{\n", .{ table_name, type_name });
    for (items) |p| {
        try writer.print("    .{{ .{s} = 0x{X}, .{s} = 0x{X} }},\n", .{ key_field, p.key, value_field, p.value });
    }
    try writer.writeAll("};\n");
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.next(); // program name
    const ucd_dir = args.next() orelse return error.MissingUcdDir;
    const out_path = args.next() orelse return error.MissingOutput;
    var enable_nfkc = true;
    var enable_segmentation = true;
    var enable_case_folding = true;
    var enable_case_mapping = true;
    var enable_collation = true;
    var enable_idna = true;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--no-nfkc")) enable_nfkc = false;
        if (std.mem.eql(u8, arg, "--no-segmentation")) enable_segmentation = false;
        if (std.mem.eql(u8, arg, "--no-case-folding")) enable_case_folding = false;
        if (std.mem.eql(u8, arg, "--no-case-mapping")) enable_case_mapping = false;
        if (std.mem.eql(u8, arg, "--no-collation")) enable_collation = false;
        if (std.mem.eql(u8, arg, "--no-idna")) enable_idna = false;
    }

    // The Ucd state holds several per-code-point tables and
    // exceeds a safe stack allocation; keep it on the heap.
    const ucd = try allocator.create(Ucd);
    ucd.* = .{
        .canon_direct = std.AutoHashMap(u21, []const u21).init(allocator),
        .compat_direct = std.AutoHashMap(u21, []const u21).init(allocator),
        .full_composition_exclusion = std.AutoHashMap(u21, void).init(allocator),
        .fold_full = std.AutoHashMap(u21, []const u21).init(allocator),
        .fold_simple = std.AutoHashMap(u21, u21).init(allocator),
        .simple_upper = std.AutoHashMap(u21, u21).init(allocator),
        .simple_lower = std.AutoHashMap(u21, u21).init(allocator),
        .simple_title = std.AutoHashMap(u21, u21).init(allocator),
        .special_upper = std.AutoHashMap(u21, []const u21).init(allocator),
        .special_lower = std.AutoHashMap(u21, []const u21).init(allocator),
        .special_title = std.AutoHashMap(u21, []const u21).init(allocator),
        .ce_single = std.AutoHashMap(u21, []Ce).init(allocator),
        .idna_mappings = std.AutoHashMap(u21, []const u21).init(allocator),
    };
    // General_Category index 0 is Cn (unassigned).
    try ucd.gc_values.append(allocator, "Cn");

    try parseUnicodeData(allocator, ucd, try readUcdFile(allocator, io, ucd_dir, "UnicodeData.txt"));
    try parseDerivedNormalizationProps(allocator, ucd, try readUcdFile(allocator, io, ucd_dir, "DerivedNormalizationProps.txt"));
    if (enable_case_folding) {
        try parseCaseFolding(allocator, ucd, try readUcdFile(allocator, io, ucd_dir, "CaseFolding.txt"));
    }
    if (enable_case_mapping) {
        try parseSpecialCasing(allocator, ucd, try readUcdFile(allocator, io, ucd_dir, "SpecialCasing.txt"));
        try parseDerivedCoreProperties(allocator, ucd, try readUcdFile(allocator, io, ucd_dir, "DerivedCoreProperties.txt"));
    }
    if (enable_segmentation) {
        try parseBreakProperty(allocator, try readUcdFile(allocator, io, ucd_dir, "WordBreakProperty.txt"), &ucd.wb_class, &ucd.wb_values);
        try parseBreakProperty(allocator, try readUcdFile(allocator, io, ucd_dir, "SentenceBreakProperty.txt"), &ucd.sb_class, &ucd.sb_values);
        try parseBreakProperty(allocator, try readUcdFile(allocator, io, ucd_dir, "LineBreak.txt"), &ucd.lb_class, &ucd.lb_values);
        try resolveLineBreakClasses(allocator, ucd);
        try parseBreakProperty(allocator, try readUcdFile(allocator, io, ucd_dir, "EastAsianWidth.txt"), &ucd.eaw, &ucd.eaw_values);
        try parseEmojiData(allocator, ucd, try readUcdFile(allocator, io, ucd_dir, "emoji-data.txt"));
    }
    if (enable_collation) {
        try parseAllKeys(allocator, ucd, try readUcdFile(allocator, io, ucd_dir, "allkeys.txt"));
        try parsePropList(allocator, ucd, try readUcdFile(allocator, io, ucd_dir, "PropList.txt"));
    }
    if (enable_idna) {
        try parseIdnaMappingTable(allocator, ucd, try readUcdFile(allocator, io, ucd_dir, "IdnaMappingTable.txt"));
        try parseBreakProperty(allocator, try readUcdFile(allocator, io, ucd_dir, "DerivedJoiningType.txt"), &ucd.joining_type, &ucd.joining_values);
        try parseDerivedBidiClass(allocator, ucd, try readUcdFile(allocator, io, ucd_dir, "DerivedBidiClass.txt"));
        try parseBreakProperty(allocator, try readUcdFile(allocator, io, ucd_dir, "Scripts.txt"), &ucd.script_class, &ucd.script_values);
    }

    var out_alloc: std.Io.Writer.Allocating = .init(allocator);
    defer out_alloc.deinit();
    const w = &out_alloc.writer;

    try w.writeAll(
        \\//! Unicode data tables generated from the Unicode Character
        \\//! Database 16.0.0 by tools/gen_tables.zig. Do not edit.
        \\//! Source files: UnicodeData.txt, DerivedNormalizationProps.txt,
        \\//! CaseFolding.txt, SpecialCasing.txt, DerivedCoreProperties.txt,
        \\//! WordBreakProperty.txt, SentenceBreakProperty.txt,
        \\//! LineBreak.txt, EastAsianWidth.txt, emoji-data.txt,
        \\//! allkeys.txt, PropList.txt, IdnaMappingTable.txt,
        \\//! DerivedJoiningType.txt, DerivedBidiClass.txt, Scripts.txt.
        \\
        \\pub const unicode_version = "16.0.0";
        \\
        \\
    );

    try emitStageArrays(w, allocator, "ccc", &ucd.ccc);
    try emitStageArrays(w, allocator, "quick_check", &ucd.quick_check);

    // Canonical decomposition (fully expanded).
    try w.writeAll("pub const DecompEntry = struct { cp: u21, offset: u32, len: u8 };\n");
    {
        var entries: std.ArrayList(DecompEntry) = .empty;
        defer entries.deinit(allocator);
        var blob: std.ArrayList(u21) = .empty;
        defer blob.deinit(allocator);
        try buildDecompTable(allocator, ucd, false, &entries, &blob);
        try emitSeqTable(w, "canon_decomp", entries.items, blob.items);
    }

    if (enable_nfkc) {
        var entries: std.ArrayList(DecompEntry) = .empty;
        defer entries.deinit(allocator);
        var blob: std.ArrayList(u21) = .empty;
        defer blob.deinit(allocator);
        try buildDecompTable(allocator, ucd, true, &entries, &blob);
        try emitSeqTable(w, "compat_decomp", entries.items, blob.items);
    }

    // Composition pairs.
    {
        var pairs: std.ArrayList(PairItem) = .empty;
        defer pairs.deinit(allocator);
        var it = ucd.canon_direct.iterator();
        while (it.next()) |entry| {
            const cp = entry.key_ptr.*;
            const direct = entry.value_ptr.*;
            if (direct.len != 2) continue;
            if (ucd.ccc[direct[0]] != 0) continue;
            if (ucd.full_composition_exclusion.contains(cp)) continue;
            try pairs.append(allocator, .{
                .key = (@as(u64, direct[0]) << 21) | direct[1],
                .value = cp,
            });
        }
        std.sort.block(PairItem, pairs.items, {}, struct {
            fn lt(_: void, a: PairItem, b: PairItem) bool {
                return a.key < b.key;
            }
        }.lt);
        try emitPairTable(w, "CompositionPair", "composition_pairs", "key", "u64", "composite", pairs.items);
    }

    if (enable_case_folding) {
        try emitSeqTableFromMap(w, allocator, "fold_full", &ucd.fold_full);
        var simple: std.ArrayList(PairItem) = .empty;
        defer simple.deinit(allocator);
        var sit = ucd.fold_simple.iterator();
        while (sit.next()) |entry| {
            try simple.append(allocator, .{ .key = entry.key_ptr.*, .value = entry.value_ptr.* });
        }
        std.sort.block(PairItem, simple.items, {}, struct {
            fn lt(_: void, a: PairItem, b: PairItem) bool {
                return a.key < b.key;
            }
        }.lt);
        try emitPairTable(w, "SimpleFold", "fold_simple", "cp", "u21", "folded", simple.items);
    }

    if (enable_case_mapping) {
        var upper_full = try buildFullCaseMap(allocator, &ucd.special_upper, &ucd.simple_upper, null);
        defer upper_full.deinit();
        var lower_full = try buildFullCaseMap(allocator, &ucd.special_lower, &ucd.simple_lower, null);
        defer lower_full.deinit();
        var title_full = try buildFullCaseMap(allocator, &ucd.special_title, &ucd.simple_title, &ucd.simple_upper);
        defer title_full.deinit();
        try w.print("pub const max_upper_len: usize = {d};\n", .{maxSeqLen(&upper_full)});
        try w.print("pub const max_lower_len: usize = {d};\n", .{maxSeqLen(&lower_full)});
        try w.print("pub const max_title_len: usize = {d};\n", .{maxSeqLen(&title_full)});
        try emitSeqTableFromMap(w, allocator, "upper_full", &upper_full);
        try emitSeqTableFromMap(w, allocator, "lower_full", &lower_full);
        try emitSeqTableFromMap(w, allocator, "title_full", &title_full);
        try emitSimpleCaseTable(w, allocator, "SimpleUpper", "upper_simple", &ucd.simple_upper);
        try emitSimpleCaseTable(w, allocator, "SimpleLower", "lower_simple", &ucd.simple_lower);
        // Simple titlecase: field 14, falling back to the
        // simple uppercase mapping.
        var title_simple = std.AutoHashMap(u21, u21).init(allocator);
        defer title_simple.deinit();
        var uit = ucd.simple_upper.iterator();
        while (uit.next()) |entry| try title_simple.put(entry.key_ptr.*, entry.value_ptr.*);
        var tit = ucd.simple_title.iterator();
        while (tit.next()) |entry| try title_simple.put(entry.key_ptr.*, entry.value_ptr.*);
        try emitSimpleCaseTable(w, allocator, "SimpleTitle", "title_simple", &title_simple);
        try emitBoolStageArrays(w, allocator, "cased", &ucd.cased);
        try emitBoolStageArrays(w, allocator, "case_ignorable", &ucd.case_ignorable);
    }

    if (enable_segmentation) {
        try emitClassEnum(w, allocator, "WbClass", ucd.wb_values.items);
        try emitStageArrays(w, allocator, "wb", &ucd.wb_class);
        try emitClassEnum(w, allocator, "SbClass", ucd.sb_values.items);
        try emitStageArrays(w, allocator, "sb", &ucd.sb_class);
        try emitClassEnum(w, allocator, "LbClass", ucd.lb_values.items);
        try emitStageArrays(w, allocator, "lb", &ucd.lb_class);
        try emitClassEnum(w, allocator, "EawClass", ucd.eaw_values.items);
        try emitStageArrays(w, allocator, "eaw", &ucd.eaw);
        try emitBoolStageArrays(w, allocator, "ext_pict", &ucd.ext_pict);
        // LB15a/LB15b quote tables: QU class split by
        // General_Category Pi (initial) and Pf (final).
        // LB30b base: Extended_Pictographic unassigned code
        // points (potential future emoji).
        const lb_qu = findValue(ucd.lb_values.items, "QU") orelse return error.MissingLbClass;
        const gc_pi = findValue(ucd.gc_values.items, "Pi") orelse return error.MissingGc;
        const gc_pf = findValue(ucd.gc_values.items, "Pf") orelse return error.MissingGc;
        const initial_quote = try allocator.alloc(bool, max_cp);
        defer allocator.free(initial_quote);
        @memset(initial_quote, false);
        const final_quote = try allocator.alloc(bool, max_cp);
        defer allocator.free(final_quote);
        @memset(final_quote, false);
        const lb30b_base = try allocator.alloc(bool, max_cp);
        defer allocator.free(lb30b_base);
        @memset(lb30b_base, false);
        for (0..max_cp) |cp| {
            if (ucd.lb_class[cp] == lb_qu) {
                if (ucd.gc[cp] == gc_pi) initial_quote[cp] = true;
                if (ucd.gc[cp] == gc_pf) final_quote[cp] = true;
            }
            if (ucd.ext_pict[cp] and ucd.gc[cp] == 0) lb30b_base[cp] = true;
        }
        try emitBoolStageArrays(w, allocator, "initial_quote", initial_quote);
        try emitBoolStageArrays(w, allocator, "final_quote", final_quote);
        try emitBoolStageArrays(w, allocator, "lb30b_base", lb30b_base);
    }

    if (enable_collation) {
        try emitCollationTables(w, allocator, ucd);
    } else {
        // Type declarations only: the residual and Han
        // classes keep the aliases in unicode_data.zig
        // resolvable without parsing allkeys.txt.
        const stub_classes = [_]ImplicitClassDef{
            .{ .aaaa = 0xFBC0, .base = 0 },
            .{ .aaaa = 0xFB40, .base = 0 },
            .{ .aaaa = 0xFB80, .base = 0 },
        };
        try emitCollationTypes(w, &stub_classes);
    }

    // IDNA type declarations are emitted unconditionally so
    // that a disabled IDNA build still resolves the type
    // aliases in unicode_data.zig; only data arrays are gated.
    try emitClassEnum(w, allocator, "IdnaStatus", &idna_status_values);
    try emitFixedClassEnum(w, "JoiningType", &joining_classes);
    try emitFixedClassEnum(w, "BidiClass", &bidi_classes);
    try emitFixedClassEnum(w, "ScriptClass", &script_classes);

    if (enable_idna) {
        try emitStageArrays(w, allocator, "idna_status", &ucd.idna_status);
        try emitSeqTableFromMap(w, allocator, "idna_mapping", &ucd.idna_mappings);
        try emitFixedClassArrays(w, allocator, "joining_type", &ucd.joining_type, ucd.joining_values.items, &joining_classes);
        try emitFixedClassArrays(w, allocator, "bidi_class", &ucd.bidi_class, ucd.bidi_values.items, &bidi_classes);
        try emitFixedClassArrays(w, allocator, "script_class", &ucd.script_class, ucd.script_values.items, &script_classes);
        // General_Category=Mark (Mn, Mc, Me), for the IDNA
        // leading-combining-mark criterion.
        const gc_mn = findValue(ucd.gc_values.items, "Mn") orelse return error.MissingGc;
        const gc_mc = findValue(ucd.gc_values.items, "Mc") orelse return error.MissingGc;
        const gc_me = findValue(ucd.gc_values.items, "Me") orelse return error.MissingGc;
        const is_mark = try allocator.alloc(bool, max_cp);
        defer allocator.free(is_mark);
        for (0..max_cp) |cp| {
            is_mark[cp] = ucd.gc[cp] == gc_mn or ucd.gc[cp] == gc_mc or ucd.gc[cp] == gc_me;
        }
        try emitBoolStageArrays(w, allocator, "is_mark", is_mark);
    }

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = out_alloc.written() });
}

test "implicit classes derive from ranges, including unseen AAAA values" {
    const a = std.testing.allocator;
    // A synthetic @implicitweights set: the Unicode 18
    // classes plus a hypothetical FB06 class with two
    // disjoint ranges, listed out of order. The class
    // derivation must not depend on the AAAA values
    // being known in advance.
    const ranges = [_]ImplicitRange{
        .{ .lo = 0x3D000, .hi = 0x3FC3F, .aaaa = 0xFB05, .base = 0 },
        .{ .lo = 0x1B170, .hi = 0x1B2FF, .aaaa = 0xFB02, .base = 0 },
        .{ .lo = 0x20000, .hi = 0x20FFF, .aaaa = 0xFB06, .base = 0 },
        .{ .lo = 0x17000, .hi = 0x187FF, .aaaa = 0xFB00, .base = 0 },
        .{ .lo = 0x18D00, .hi = 0x18D7F, .aaaa = 0xFB00, .base = 0 },
        .{ .lo = 0x21000, .hi = 0x210FF, .aaaa = 0xFB06, .base = 0 },
    };
    const classes = try implicitClassesFromRanges(a, &ranges);
    defer a.free(classes);
    try std.testing.expectEqualSlices(ImplicitClassDef, &.{
        .{ .aaaa = 0xFBC0, .base = 0 },
        .{ .aaaa = 0xFB00, .base = 0x17000 },
        .{ .aaaa = 0xFB02, .base = 0x1B170 },
        .{ .aaaa = 0xFB05, .base = 0x3D000 },
        .{ .aaaa = 0xFB06, .base = 0x20000 },
        .{ .aaaa = 0xFB40, .base = 0 },
        .{ .aaaa = 0xFB80, .base = 0 },
    }, classes);
    // The synthetic class's farthest code point stays
    // representable: rel < 0x8000, so the two-element
    // form (aaaa + rel>>15, (rel & 0x7FFF) | 0x8000)
    // round-trips the offset.
    const rel = 0x210FF - classes[4].base;
    try std.testing.expect(rel < 0x8000);
}

test "implicit class wider than the two-element form is rejected" {
    const a = std.testing.allocator;
    const ranges = [_]ImplicitRange{
        .{ .lo = 0x10000, .hi = 0x18000, .aaaa = 0xFB07, .base = 0 },
    };
    try std.testing.expectError(
        error.ImplicitRangeTooWide,
        implicitClassesFromRanges(a, &ranges),
    );
}
