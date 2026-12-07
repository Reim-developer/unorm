//! Generates src tables from pinned Unicode Character Database files.
//!
//! Usage: gen_tables <ucd-dir> <output.zig> [--nfkc|--no-nfkc]
//!        [--segmentation|--no-segmentation]
//!        [--case-folding|--no-case-folding]
//!
//! Input files (Unicode 16.0.0):
//!   UnicodeData.txt, CompositionExclusions.txt,
//!   DerivedNormalizationProps.txt, CaseFolding.txt,
//!   WordBreakProperty.txt, SentenceBreakProperty.txt, emoji-data.txt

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
    canon_direct: std.AutoHashMap(u21, []const u21),
    compat_direct: std.AutoHashMap(u21, []const u21),
    full_composition_exclusion: std.AutoHashMap(u21, void),
    /// Packed quick-check: 2 bits per form (NFC, NFD, NFKC, NFKD);
    /// 0 = Yes, 1 = No, 2 = Maybe.
    quick_check: [max_cp]u8 = @splat(0),
    fold_full: std.AutoHashMap(u21, []const u21),
    fold_simple: std.AutoHashMap(u21, u21),
    wb_class: [max_cp]u8 = @splat(0),
    sb_class: [max_cp]u8 = @splat(0),
    ext_pict: [max_cp]bool = @splat(false),
    wb_values: std.ArrayList([]const u8) = .empty,
    sb_values: std.ArrayList([]const u8) = .empty,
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
        if (std.mem.endsWith(u8, name, ", First>")) {
            pending_first = cp;
            ucd.ccc[cp] = ccc;
            continue;
        }
        if (std.mem.endsWith(u8, name, ", Last>")) {
            const first = pending_first orelse return error.UnmatchedRange;
            var i = first;
            while (i <= cp) : (i += 1) ucd.ccc[i] = ccc;
            pending_first = null;
            continue;
        }
        ucd.ccc[cp] = ccc;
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

fn emitTwoStage(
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
    try writer.print(
        \\pub inline fn {s}(cp: u21) u8 {{
        \\    return {s}_stage2[{s}_stage1[cp >> 8]][cp & 0xFF];
        \\}}
        \\
    , .{ name, name, name });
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
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--no-nfkc")) enable_nfkc = false;
        if (std.mem.eql(u8, arg, "--no-segmentation")) enable_segmentation = false;
        if (std.mem.eql(u8, arg, "--no-case-folding")) enable_case_folding = false;
    }

    var ucd = Ucd{
        .canon_direct = std.AutoHashMap(u21, []const u21).init(allocator),
        .compat_direct = std.AutoHashMap(u21, []const u21).init(allocator),
        .full_composition_exclusion = std.AutoHashMap(u21, void).init(allocator),
        .fold_full = std.AutoHashMap(u21, []const u21).init(allocator),
        .fold_simple = std.AutoHashMap(u21, u21).init(allocator),
    };

    try parseUnicodeData(allocator, &ucd, try readUcdFile(allocator, io, ucd_dir, "UnicodeData.txt"));
    try parseDerivedNormalizationProps(allocator, &ucd, try readUcdFile(allocator, io, ucd_dir, "DerivedNormalizationProps.txt"));
    if (enable_case_folding) {
        try parseCaseFolding(allocator, &ucd, try readUcdFile(allocator, io, ucd_dir, "CaseFolding.txt"));
    }
    if (enable_segmentation) {
        try parseBreakProperty(allocator, try readUcdFile(allocator, io, ucd_dir, "WordBreakProperty.txt"), &ucd.wb_class, &ucd.wb_values);
        try parseBreakProperty(allocator, try readUcdFile(allocator, io, ucd_dir, "SentenceBreakProperty.txt"), &ucd.sb_class, &ucd.sb_values);
        try parseEmojiData(allocator, &ucd, try readUcdFile(allocator, io, ucd_dir, "emoji-data.txt"));
    }

    var out_alloc: std.Io.Writer.Allocating = .init(allocator);
    defer out_alloc.deinit();
    const w = &out_alloc.writer;

    try w.writeAll(
        \\//! Unicode data tables generated from the Unicode Character
        \\//! Database 16.0.0 by tools/gen_tables.zig. Do not edit.
        \\//! Source files: UnicodeData.txt, DerivedNormalizationProps.txt,
        \\//! CaseFolding.txt, WordBreakProperty.txt,
        \\//! SentenceBreakProperty.txt, emoji-data.txt.
        \\
        \\pub const unicode_version = "16.0.0";
        \\
        \\
    );

    try emitTwoStage(w, allocator, "ccc", &ucd.ccc);
    try emitTwoStage(w, allocator, "quick_check", &ucd.quick_check);

    // Canonical decomposition (fully expanded).
    {
        var entries: std.ArrayList(DecompEntry) = .empty;
        defer entries.deinit(allocator);
        var blob: std.ArrayList(u21) = .empty;
        defer blob.deinit(allocator);
        try buildDecompTable(allocator, &ucd, false, &entries, &blob);
        try w.writeAll("pub const DecompEntry = struct { cp: u21, offset: u32, len: u8 };\n");
        try w.writeAll("pub const canon_decomp = [_]DecompEntry{\n");
        for (entries.items) |e| {
            try w.print("    .{{ .cp = 0x{X}, .offset = {d}, .len = {d} }},\n", .{ e.cp, e.offset, e.len });
        }
        try w.writeAll("};\n");
        try w.writeAll("pub const canon_decomp_blob = [_]u21{");
        for (blob.items, 0..) |v, i| {
            if (i % 12 == 0) try w.writeAll("\n    ");
            try w.print("0x{X}, ", .{v});
        }
        try w.writeAll("\n};\n");
    }

    if (enable_nfkc) {
        var entries: std.ArrayList(DecompEntry) = .empty;
        defer entries.deinit(allocator);
        var blob: std.ArrayList(u21) = .empty;
        defer blob.deinit(allocator);
        try buildDecompTable(allocator, &ucd, true, &entries, &blob);
        try w.writeAll("pub const compat_decomp = [_]DecompEntry{\n");
        for (entries.items) |e| {
            try w.print("    .{{ .cp = 0x{X}, .offset = {d}, .len = {d} }},\n", .{ e.cp, e.offset, e.len });
        }
        try w.writeAll("};\n");
        try w.writeAll("pub const compat_decomp_blob = [_]u21{");
        for (blob.items, 0..) |v, i| {
            if (i % 12 == 0) try w.writeAll("\n    ");
            try w.print("0x{X}, ", .{v});
        }
        try w.writeAll("\n};\n");
    }

    // Composition pairs.
    {
        const Pair = struct { key: u64, composite: u21 };
        var pairs: std.ArrayList(Pair) = .empty;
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
                .composite = cp,
            });
        }
        std.sort.block(Pair, pairs.items, {}, struct {
            fn lt(_: void, a: Pair, b: Pair) bool {
                return a.key < b.key;
            }
        }.lt);
        try w.writeAll("pub const CompositionPair = struct { key: u64, composite: u21 };\n");
        try w.writeAll("pub const composition_pairs = [_]CompositionPair{\n");
        for (pairs.items) |p| {
            try w.print("    .{{ .key = 0x{X}, .composite = 0x{X} }},\n", .{ p.key, p.composite });
        }
        try w.writeAll("};\n");
    }

    if (enable_case_folding) {
        // Full folding.
        var entries: std.ArrayList(DecompEntry) = .empty;
        defer entries.deinit(allocator);
        var blob: std.ArrayList(u21) = .empty;
        defer blob.deinit(allocator);
        var it = ucd.fold_full.iterator();
        while (it.next()) |entry| {
            try entries.append(allocator, .{
                .cp = entry.key_ptr.*,
                .offset = @intCast(blob.items.len),
                .len = @intCast(entry.value_ptr.*.len),
            });
            try blob.appendSlice(allocator, entry.value_ptr.*);
        }
        std.sort.block(DecompEntry, entries.items, {}, struct {
            fn lt(_: void, a: DecompEntry, b: DecompEntry) bool {
                return a.cp < b.cp;
            }
        }.lt);
        // Rebuild blob in sorted order.
        blob.clearRetainingCapacity();
        for (entries.items) |*e| {
            e.offset = @intCast(blob.items.len);
            try blob.appendSlice(allocator, ucd.fold_full.get(e.cp).?);
        }
        try w.writeAll("pub const fold_full = [_]DecompEntry{\n");
        for (entries.items) |e| {
            try w.print("    .{{ .cp = 0x{X}, .offset = {d}, .len = {d} }},\n", .{ e.cp, e.offset, e.len });
        }
        try w.writeAll("};\n");
        try w.writeAll("pub const fold_full_blob = [_]u21{");
        for (blob.items, 0..) |v, i| {
            if (i % 12 == 0) try w.writeAll("\n    ");
            try w.print("0x{X}, ", .{v});
        }
        try w.writeAll("\n};\n");

        // Simple folding.
        const SimplePair = struct { cp: u21, folded: u21 };
        var simple: std.ArrayList(SimplePair) = .empty;
        defer simple.deinit(allocator);
        var sit = ucd.fold_simple.iterator();
        while (sit.next()) |entry| {
            try simple.append(allocator, .{ .cp = entry.key_ptr.*, .folded = entry.value_ptr.* });
        }
        std.sort.block(SimplePair, simple.items, {}, struct {
            fn lt(_: void, a: SimplePair, b: SimplePair) bool {
                return a.cp < b.cp;
            }
        }.lt);
        try w.writeAll("pub const SimpleFold = struct { cp: u21, folded: u21 };\n");
        try w.writeAll("pub const fold_simple = [_]SimpleFold{\n");
        for (simple.items) |p| {
            try w.print("    .{{ .cp = 0x{X}, .folded = 0x{X} }},\n", .{ p.cp, p.folded });
        }
        try w.writeAll("};\n");
    }

    if (enable_segmentation) {
        try emitClassEnum(w, allocator, "WbClass", ucd.wb_values.items);
        try emitTwoStage(w, allocator, "wb_class_raw", &ucd.wb_class);
        try w.writeAll(
            \\pub inline fn wbClass(cp: u21) WbClass {
            \\    return @enumFromInt(wb_class_raw(cp));
            \\}
            \\
        );
        try emitClassEnum(w, allocator, "SbClass", ucd.sb_values.items);
        try emitTwoStage(w, allocator, "sb_class_raw", &ucd.sb_class);
        try w.writeAll(
            \\pub inline fn sbClass(cp: u21) SbClass {
            \\    return @enumFromInt(sb_class_raw(cp));
            \\}
            \\
        );
        var pict_table: [max_cp]u8 = @splat(0);
        for (0..max_cp) |i| pict_table[i] = if (ucd.ext_pict[i]) 1 else 0;
        try emitTwoStage(w, allocator, "ext_pict_raw", &pict_table);
        try w.writeAll(
            \\pub inline fn isExtendedPictographic(cp: u21) bool {
            \\    return ext_pict_raw(cp) != 0;
            \\}
            \\
        );
    }

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = out_alloc.written() });
}
