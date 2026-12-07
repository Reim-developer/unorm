//! Generates src tables from pinned Unicode Character Database files.
//!
//! Usage: gen_tables <ucd-dir> <output.zig> [--nfkc|--no-nfkc]
//!        [--segmentation|--no-segmentation]
//!        [--case-folding|--no-case-folding]
//!
//! Input files (Unicode 16.0.0):
//!   UnicodeData.txt, CompositionExclusions.txt,
//!   DerivedNormalizationProps.txt, CaseFolding.txt,
//!   SpecialCasing.txt, DerivedCoreProperties.txt,
//!   WordBreakProperty.txt, SentenceBreakProperty.txt,
//!   LineBreak.txt, EastAsianWidth.txt, emoji-data.txt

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
};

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
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--no-nfkc")) enable_nfkc = false;
        if (std.mem.eql(u8, arg, "--no-segmentation")) enable_segmentation = false;
        if (std.mem.eql(u8, arg, "--no-case-folding")) enable_case_folding = false;
        if (std.mem.eql(u8, arg, "--no-case-mapping")) enable_case_mapping = false;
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

    var out_alloc: std.Io.Writer.Allocating = .init(allocator);
    defer out_alloc.deinit();
    const w = &out_alloc.writer;

    try w.writeAll(
        \\//! Unicode data tables generated from the Unicode Character
        \\//! Database 16.0.0 by tools/gen_tables.zig. Do not edit.
        \\//! Source files: UnicodeData.txt, DerivedNormalizationProps.txt,
        \\//! CaseFolding.txt, SpecialCasing.txt, DerivedCoreProperties.txt,
        \\//! WordBreakProperty.txt, SentenceBreakProperty.txt,
        \\//! LineBreak.txt, EastAsianWidth.txt, emoji-data.txt.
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

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = out_alloc.written() });
}
