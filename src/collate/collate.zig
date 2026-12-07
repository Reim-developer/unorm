//! Unicode Collation Algorithm (UTS #10) over the Default
//! Unicode Collation Element Table (DUCET).
//!
//! Collation operates on the NFD form of the input (UTS #10
//! step S1), produced by the normalization pipeline, which
//! makes comparison invariant under canonical equivalence.
//! Collation element generation (step S2) applies
//! contractions with the discontiguous extension of S2.1,
//! expansions, and the implicit weights of Section 10.1.3.
//! Variable weighting (Section 4) and sort key formation
//! (step S3) follow the selected options.
//!
//! Sort keys are sequences of 16-bit weights in big-endian
//! byte order, with the 0x0000 level separator of S3.2.
//! The identical level appends the NFD code points
//! (S3.10), each in three-byte big-endian form, so that
//! byte order equals code point order. (UTF-16 code unit
//! order would place supplementary code points, whose
//! lead surrogates span D800..DBFF, before BMP code
//! points in E000..FFFF, inverting the reference order.)
//! U+FFFE carries the minimal identical weight, below
//! every code point (Section 10.1.5), and separates
//! segments for backwards secondary comparison
//! (steps S3.6-S3.9).
//!
//! `compare` does not materialize sort keys: it generates
//! the weighted collation elements of both inputs once and
//! compares level by level, exiting at the first differing
//! weight.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Order = std.math.Order;
const utf8 = @import("../utf8.zig");
const ud = @import("../tables/unicode_data.zig");
const normalize_mod = @import("../normalize/normalize.zig");
const build_options = @import("build_options");

fn requireEnabled() void {
    if (comptime !build_options.enable_collation) {
        @compileError("unorm: collation used but the package was built with -Dcollation=false");
    }
}

/// Comparison strength: the deepest sort key level that
/// participates (UTS #10 Section 3.6). Higher levels are
/// truncated.
pub const Strength = enum {
    primary,
    secondary,
    tertiary,
    quaternary,
    identical,
};

/// Variable weighting (UTS #10 Section 4): how collation
/// elements with variable primary weights (punctuation and
/// symbols in the DUCET) participate in the sort key.
pub const Alternate = enum {
    /// Variable elements are used as they are.
    non_ignorable,
    /// Variable elements are moved to the quaternary level
    /// (Table 11 of UTS #10).
    shifted,
    /// Variable elements and following primary-ignorable
    /// elements are removed from all levels.
    blanked,
    /// Shifted, with trailing quaternary 0xFFFF weights
    /// trimmed.
    shift_trimmed,
};

/// Case ordering at the tertiary (or case) level.
pub const CaseFirst = enum {
    /// DUCET order: lowercase before uppercase.
    off,
    /// Lowercase before uppercase (the DUCET order, stated
    /// explicitly).
    lower,
    /// Uppercase before lowercase.
    upper,
};

/// Collation options.
pub const Options = struct {
    /// Deepest participating level. The UCA default is
    /// tertiary. Quaternary strength with the
    /// non-ignorable or blanked alternate adds no weights
    /// beyond tertiary strength (those alternates define
    /// no quaternary level).
    strength: Strength = .tertiary,
    /// Variable weighting. The UCA default is shifted.
    alternate: Alternate = .shifted,
    /// Reverse the secondary weight sequence (for French
    /// accent ordering; UTS #10 S3.6-S3.9).
    backwards_secondary: bool = false,
    /// Insert a case level between the secondary and
    /// tertiary levels, containing only case weights; the
    /// tertiary level then carries case distinctions
    /// removed. Effective at tertiary strength and above.
    case_level: bool = false,
    /// Case ordering within the tertiary or case level.
    case_first: CaseFirst = .off,
    /// Policy for ill-formed UTF-8 input (UTF-8 entry
    /// points only). Ill-formed subsequences are weighted
    /// as U+FFFD under .replace (UTS #10 Section 10.1.1).
    invalid_utf8: utf8.InvalidUtf8Policy = .strict,
};

/// Errors reported by collation operations.
pub const Error = error{
    /// Input is ill-formed UTF-8 and the policy is .strict.
    InvalidUtf8,
    /// A code point above U+10FFFF was supplied to a
    /// code point entry point.
    InvalidCodePoint,
    /// The output buffer of a sortKeyInto call is too small.
    NoSpaceLeft,
};

const CollationElement = ud.CollationElement;

/// A collation element after variable weighting and case
/// adjustment: the weights that enter the sort key levels.
/// A zero weight means the element does not participate in
/// that level. `case_weight` is zero for elements whose
/// original primary weight is zero.
const WeightedCe = struct {
    primary: u16,
    secondary: u16,
    tertiary: u16,
    quaternary: u16,
    case_weight: u16,
    /// True for the element of U+FFFE, the segment
    /// separator for backwards secondary comparison
    /// (UTS #10 steps S3.6-S3.9).
    fffe: bool = false,
};

const CaseBits = enum { none, lower, upper };

/// Case bits of a DUCET tertiary weight (UTS #10 Table 17):
/// lowercase weights 0x0002..0x0006, uppercase weights
/// 0x0008..0x000C and 0x001D.
fn caseBits(tertiary: u16) CaseBits {
    return switch (tertiary) {
        0x0002, 0x0003, 0x0004, 0x0005, 0x0006 => .lower,
        0x0008, 0x0009, 0x000A, 0x000B, 0x000C, 0x001D => .upper,
        else => .none,
    };
}

/// The lowercase counterpart of an uppercase tertiary
/// weight (case distinctions removed).
fn tertiaryWithoutCase(tertiary: u16) u16 {
    return switch (tertiary) {
        0x0008 => 0x0002,
        0x0009 => 0x0003,
        0x000A => 0x0004,
        0x000B => 0x0005,
        0x000C => 0x0006,
        0x001D => 0x001C,
        else => tertiary,
    };
}

/// The case-swapped tertiary weight: lowercase and uppercase
/// weights exchange.
fn tertiaryCaseSwapped(tertiary: u16) u16 {
    return switch (tertiary) {
        0x0002 => 0x0008,
        0x0003 => 0x0009,
        0x0004 => 0x000A,
        0x0005 => 0x000B,
        0x0006 => 0x000C,
        0x001C => 0x001D,
        else => tertiaryWithoutCase(tertiary),
    };
}

fn caseWeightOf(tertiary: u16, case_first: CaseFirst) u16 {
    const bits = caseBits(tertiary);
    if (case_first == .upper) {
        return switch (bits) {
            .upper => 0x0002,
            .lower => 0x0008,
            .none => 0x0002,
        };
    }
    return switch (bits) {
        .upper => 0x0008,
        .lower, .none => 0x0002,
    };
}

/// Variable weighting state (UTS #10 Section 4): converts
/// raw collation elements to weighted elements. The flag
/// records whether the last element with a nonzero primary
/// weight was variable; completely ignorable elements do
/// not clear it.
const Weighter = struct {
    options: Options,
    flag: bool = false,

    fn weight(self: *Weighter, ce: CollationElement) WeightedCe {
        const p = ce.primary;
        const s = ce.secondary;
        const t = ce.tertiary;
        const variable = ce.flags & ud.collation_flag_variable != 0;
        var wp: u16 = p;
        var ws: u16 = s;
        var wt: u16 = t;
        var wq: u16 = 0;
        switch (self.options.alternate) {
            .non_ignorable => {
                // No quaternary level: variable elements are
                // used as they are at levels 1-3.
            },
            .shifted, .shift_trimmed => {
                if (p == 0 and s == 0 and t == 0) {
                    // Completely ignorable: no weights, flag
                    // unchanged.
                } else if (variable) {
                    wp = 0;
                    ws = 0;
                    wt = 0;
                    wq = p;
                    self.flag = true;
                } else if (p == 0) {
                    if (self.flag) {
                        ws = 0;
                        wt = 0;
                    } else {
                        wq = 0xFFFF;
                    }
                } else {
                    // A primary-only element (secondary and
                    // tertiary both zero, as in the second
                    // element of an implicit weight pair)
                    // contributes no quaternary weight. An
                    // element with a quaternary override
                    // (U+FFFE) contributes the override
                    // instead of FFFF.
                    if (ce.quaternary != 0) {
                        wq = ce.quaternary;
                    } else if (t != 0) {
                        wq = 0xFFFF;
                    }
                    self.flag = false;
                }
            },
            .blanked => {
                if (p == 0 and s == 0 and t == 0) {
                    // Completely ignorable.
                } else if (variable) {
                    wp = 0;
                    ws = 0;
                    wt = 0;
                    self.flag = true;
                } else if (p == 0) {
                    if (self.flag) {
                        ws = 0;
                        wt = 0;
                    }
                } else {
                    self.flag = false;
                }
            },
        }
        // Case adjustment of the tertiary weight.
        if (self.options.case_level) {
            wt = tertiaryWithoutCase(wt);
        } else if (self.options.case_first == .upper) {
            wt = tertiaryCaseSwapped(wt);
        }
        return .{
            .primary = wp,
            .secondary = ws,
            .tertiary = wt,
            .quaternary = wq,
            .case_weight = if (p != 0) caseWeightOf(t, self.options.case_first) else 0,
            .fffe = ce.flags & ud.collation_flag_fffe != 0,
        };
    }
};

/// Collation element generator over NFD code points
/// (UTS #10 step S2). Contraction matching follows S2.1:
/// the longest contiguous match, extended by unblocked
/// non-starters; code points skipped by a discontiguous
/// match are processed after the match.
const CeGenerator = struct {
    cps: []const u21,
    removed: []bool,
    pos: usize = 0,
    pending: []const CollationElement = &.{},
    pending_index: usize = 0,
    implicit_buf: [2]CollationElement = undefined,

    fn next(self: *CeGenerator) ?CollationElement {
        if (self.pending_index < self.pending.len) {
            defer self.pending_index += 1;
            return self.pending[self.pending_index];
        }
        // Advance to the next code point not consumed by a
        // contraction.
        while (self.pos < self.cps.len and self.removed[self.pos]) self.pos += 1;
        if (self.pos >= self.cps.len) return null;
        self.matchAt(self.pos);
        return self.next();
    }

    /// Indices of the next `count` non-removed code points
    /// at or after `start`, or fewer at the end of input.
    fn nextIndices(self: *CeGenerator, start: usize, buf: *[3]usize) []const usize {
        var n: usize = 0;
        var i = start;
        while (i < self.cps.len and n < buf.len) : (i += 1) {
            if (self.removed[i]) continue;
            buf[n] = i;
            n += 1;
        }
        return buf[0..n];
    }

    fn matchAt(self: *CeGenerator, start: usize) void {
        const cp0 = self.cps[start];
        // Default: the single code point.
        var matched_len: usize = 1;
        var matched: [3]usize = .{ start, 0, 0 };
        var ces: []const CollationElement = undefined;
        if (ud.collationCes(cp0)) |single| {
            ces = single;
        } else {
            ces = ud.implicitCes(cp0, &self.implicit_buf);
        }
        if (ud.collationHasContraction(cp0)) {
            // S2.1: longest contiguous match (over the string
            // with consumed code points removed).
            var idx_buf: [3]usize = undefined;
            const idx = self.nextIndices(start, &idx_buf);
            if (idx.len >= 3) {
                const cand = [3]u21{ self.cps[idx[0]], self.cps[idx[1]], self.cps[idx[2]] };
                if (ud.collationContractionCes(&cand)) |found| {
                    matched_len = 3;
                    matched = .{ idx[0], idx[1], idx[2] };
                    ces = found;
                }
            }
            if (matched_len == 1 and idx.len >= 2) {
                const cand = [2]u21{ self.cps[idx[0]], self.cps[idx[1]] };
                if (ud.collationContractionCes(&cand)) |found| {
                    matched_len = 2;
                    matched = .{ idx[0], idx[1], 0 };
                    ces = found;
                }
            }
            // S2.1.1-S2.1.3: discontiguous extension by
            // unblocked non-starters.
            if (matched_len < 3) {
                var j = matched[matched_len - 1] + 1;
                var max_ccc_seen: u8 = 0;
                while (j < self.cps.len) : (j += 1) {
                    if (self.removed[j]) continue;
                    const cc = ud.ccc(self.cps[j]);
                    if (cc == 0) break; // a starter blocks all later candidates
                    if (cc > max_ccc_seen) {
                        var cand: [3]u21 = undefined;
                        for (0..matched_len) |k| cand[k] = self.cps[matched[k]];
                        cand[matched_len] = self.cps[j];
                        if (ud.collationContractionCes(cand[0 .. matched_len + 1])) |found| {
                            matched[matched_len] = j;
                            matched_len += 1;
                            ces = found;
                            self.removed[j] = true;
                            if (matched_len == 3) break;
                            continue;
                        }
                    }
                    if (cc > max_ccc_seen) max_ccc_seen = cc;
                }
            }
            // Consume the matched code points beyond the
            // first; the first is consumed by advancing pos.
            for (matched[1..matched_len]) |mi| self.removed[mi] = true;
        }
        self.pending = ces;
        self.pending_index = 0;
        self.pos = start + 1;
    }
};

/// A growable buffer with inline stack storage: values
/// stay on the stack until `stack_capacity` is exceeded,
/// then move to a heap list. Used for per-call scratch
/// space so short inputs allocate nothing.
fn SmallBuffer(comptime T: type, comptime stack_capacity: usize) type {
    return struct {
        const Self = @This();

        stack: [stack_capacity]T = undefined,
        heap: std.ArrayList(T) = .empty,
        len: usize = 0,

        fn append(self: *Self, allocator: Allocator, item: T) Allocator.Error!void {
            if (self.heap.items.len == 0 and self.len < stack_capacity) {
                self.stack[self.len] = item;
                self.len += 1;
                return;
            }
            if (self.heap.items.len == 0) {
                try self.heap.appendSlice(allocator, self.stack[0..self.len]);
            }
            try self.heap.append(allocator, item);
            self.len += 1;
        }

        fn appendSlice(self: *Self, allocator: Allocator, slice: []const T) Allocator.Error!void {
            for (slice) |item| try self.append(allocator, item);
        }

        fn resize(self: *Self, allocator: Allocator, new_len: usize) Allocator.Error!void {
            while (self.len < new_len) try self.append(allocator, undefined);
            self.len = new_len;
            if (self.heap.items.len > 0) self.heap.items.len = new_len;
        }

        fn items(self: *const Self) []const T {
            return if (self.heap.items.len > 0) self.heap.items else self.stack[0..self.len];
        }

        fn itemsMut(self: *Self) []T {
            return if (self.heap.items.len > 0) self.heap.items else self.stack[0..self.len];
        }

        fn deinit(self: *Self, allocator: Allocator) void {
            self.heap.deinit(allocator);
        }
    };
}

/// True when `cps` is already in NFD: no code point
/// decomposes canonically (Hangul syllables decompose
/// algorithmically) and non-starters are in canonical
/// order within each segment.
fn isNfd(cps: []const u21) bool {
    var decomp_buf: [ud.max_decomp_len]u21 = undefined;
    var last_ccc: u8 = 0;
    for (cps) |cp| {
        const seq = ud.decompose(.nfd, cp, &decomp_buf);
        if (seq.len != 1 or seq[0] != cp) return false;
        const cc = ud.ccc(cp);
        if (cc == 0) {
            last_ccc = 0;
        } else {
            if (cc < last_ccc) return false;
            last_ccc = cc;
        }
    }
    return true;
}

/// NFD code points of a code point sequence. Scalar runs go
/// through the normalization pipeline; surrogate code points
/// (accepted only by the code point entry points) have
/// canonical combining class 0 and no decomposition, so they
/// pass through as starters and are weighted as unassigned
/// code points (UTS #10 Section 10.1.1).
fn nfdCodePoints(
    allocator: Allocator,
    cps: []const u21,
    out: *SmallBuffer(u21, 128),
) (Error || Allocator.Error)!void {
    for (cps) |cp| {
        if (cp > 0x10FFFF) return error.InvalidCodePoint;
    }
    if (isNfd(cps)) {
        try out.appendSlice(allocator, cps);
        return;
    }
    var i: usize = 0;
    while (i < cps.len) {
        if (cps[i] >= 0xD800 and cps[i] <= 0xDFFF) {
            try out.append(allocator, cps[i]);
            i += 1;
            continue;
        }
        var j = i;
        while (j < cps.len and !(cps[j] >= 0xD800 and cps[j] <= 0xDFFF)) j += 1;
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(allocator);
        for (cps[i..j]) |cp| {
            var enc: [4]u8 = undefined;
            const len = utf8.encode(cp, &enc);
            try bytes.appendSlice(allocator, enc[0..len]);
        }
        const nfd = normalize_mod.normalizeAlloc(allocator, .nfd, bytes.items, .strict) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };
        defer allocator.free(nfd);
        var k: usize = 0;
        while (k < nfd.len) {
            const ok = utf8.decode(nfd[k..]).ok;
            try out.append(allocator, ok.cp);
            k += ok.len;
        }
        i = j;
    }
}

/// NFD code points of UTF-8 input.
fn nfdFromUtf8(
    allocator: Allocator,
    options: Options,
    input: []const u8,
    out: *SmallBuffer(u21, 128),
) (Error || Allocator.Error)!void {
    // Decode first (applying the ill-formed policy), then
    // skip the normalization pipeline when the result is
    // already in NFD. ASCII input is the common case.
    var i: usize = 0;
    while (i < input.len) {
        switch (utf8.decode(input[i..])) {
            .ok => |ok| {
                try out.append(allocator, ok.cp);
                i += ok.len;
            },
            .invalid => |subpart| {
                if (options.invalid_utf8 == .strict) return error.InvalidUtf8;
                try out.append(allocator, 0xFFFD);
                i += subpart;
            },
            .incomplete => {
                if (options.invalid_utf8 == .strict) return error.InvalidUtf8;
                try out.append(allocator, 0xFFFD);
                i = input.len;
            },
        }
    }
    if (isNfd(out.items())) return;
    // Full normalization of the decoded sequence (the
    // replacement code points are starters with no
    // decomposition, so this equals normalizing the
    // original input under the policy).
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(allocator);
    for (out.items()) |cp| {
        var enc: [4]u8 = undefined;
        const len = utf8.encode(cp, &enc);
        try bytes.appendSlice(allocator, enc[0..len]);
    }
    const nfd = normalize_mod.normalizeAlloc(allocator, .nfd, bytes.items, .strict) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
    defer allocator.free(nfd);
    out.len = 0;
    out.heap.clearRetainingCapacity();
    var k: usize = 0;
    while (k < nfd.len) {
        const ok = utf8.decode(nfd[k..]).ok;
        try out.append(allocator, ok.cp);
        k += ok.len;
    }
}

/// Weighted collation elements of NFD code points.
fn weightedCes(
    allocator: Allocator,
    options: Options,
    nfd_cps: []const u21,
    out: *SmallBuffer(WeightedCe, 192),
) Allocator.Error!void {
    var removed_buf = SmallBuffer(bool, 256){};
    defer removed_buf.deinit(allocator);
    try removed_buf.resize(allocator, nfd_cps.len);
    const removed = removed_buf.itemsMut();
    @memset(removed, false);
    var gen = CeGenerator{ .cps = nfd_cps, .removed = removed };
    var weighter = Weighter{ .options = options };
    while (gen.next()) |ce| {
        try out.append(allocator, weighter.weight(ce));
    }
}

const Level = enum { primary, secondary, case_level, tertiary, quaternary };

fn levelWeight(ce: WeightedCe, level: Level) u16 {
    return switch (level) {
        .primary => ce.primary,
        .secondary => ce.secondary,
        .case_level => ce.case_weight,
        .tertiary => ce.tertiary,
        .quaternary => ce.quaternary,
    };
}

/// Levels participating at `strength`, in key order. The
/// case level participates at tertiary strength and above
/// when enabled.
fn participatingLevels(options: Options, buf: *[5]Level) []const Level {
    var n: usize = 0;
    buf[n] = .primary;
    n += 1;
    if (options.strength == .primary) return buf[0..n];
    buf[n] = .secondary;
    n += 1;
    if (options.strength == .secondary) return buf[0..n];
    if (options.case_level) {
        buf[n] = .case_level;
        n += 1;
    }
    buf[n] = .tertiary;
    n += 1;
    if (options.strength == .tertiary) return buf[0..n];
    buf[n] = .quaternary;
    n += 1;
    return buf[0..n];
}

/// Effective length of a level's weight sequence: the
/// quaternary level of shift-trimmed weighting drops
/// trailing 0xFFFF weights.
fn levelEffectiveLen(ces: []const WeightedCe, level: Level, options: Options) usize {
    var count: usize = 0;
    var last_significant: usize = 0;
    for (ces) |ce| {
        const w = levelWeight(ce, level);
        if (w == 0) continue;
        count += 1;
        if (level != .quaternary or options.alternate != .shift_trimmed or w != 0xFFFF) {
            last_significant = count;
        }
    }
    return if (level == .quaternary and options.alternate == .shift_trimmed)
        last_significant
    else
        count;
}

/// Write one level's weights through `writer` (a type with
/// `writeWeight(u16) !void`). The secondary level is
/// written in reverse under backwards_secondary: segments
/// separated by U+FFFE keep forward segment order, and
/// the weights within each segment are reversed
/// (UTS #10 steps S3.6-S3.9); the separator's own weight is
/// written between its segments.
fn writeLevel(writer: anytype, ces: []const WeightedCe, level: Level, options: Options) !void {
    const effective = levelEffectiveLen(ces, level, options);
    if (level == .secondary and options.backwards_secondary) {
        var remaining = effective;
        var seg_start: usize = 0;
        var i: usize = 0;
        while (i <= ces.len and remaining > 0) : (i += 1) {
            if (i < ces.len and !ces[i].fffe) continue;
            // Segment ces[seg_start..i], reversed.
            var j = i;
            while (j > seg_start and remaining > 0) {
                j -= 1;
                const w = levelWeight(ces[j], level);
                if (w == 0) continue;
                try writer.writeWeight(w);
                remaining -= 1;
            }
            if (i < ces.len and remaining > 0) {
                const w = levelWeight(ces[i], level);
                if (w != 0) {
                    try writer.writeWeight(w);
                    remaining -= 1;
                }
                seg_start = i + 1;
            }
        }
        return;
    }
    var written: usize = 0;
    for (ces) |ce| {
        if (written >= effective) break;
        const w = levelWeight(ce, level);
        if (w == 0) continue;
        try writer.writeWeight(w);
        written += 1;
    }
}

/// Write a full sort key through `writer`.
fn writeKey(writer: anytype, options: Options, ces: []const WeightedCe, nfd_cps: []const u21) !void {
    var level_buf: [5]Level = undefined;
    const levels = participatingLevels(options, &level_buf);
    for (levels, 0..) |level, li| {
        if (li > 0) try writer.writeWeight(0);
        try writeLevel(writer, ces, level, options);
    }
    if (options.strength == .identical) {
        try writer.writeWeight(0);
        for (nfd_cps) |cp| {
            const w = identicalWeight(cp);
            try writer.writeBytes(&.{
                @intCast(w >> 16),
                @intCast((w >> 8) & 0xFF),
                @intCast(w & 0xFF),
            });
        }
    }
}

const CountingWriter = struct {
    len: usize = 0,
    pub fn writeWeight(self: *CountingWriter, _: u16) error{}!void {
        self.len += 2;
    }
    pub fn writeBytes(self: *CountingWriter, bytes: []const u8) error{}!void {
        self.len += bytes.len;
    }
};

const FixedWriter = struct {
    buf: []u8,
    pos: usize = 0,
    pub fn writeWeight(self: *FixedWriter, w: u16) Error!void {
        if (self.pos + 2 > self.buf.len) return error.NoSpaceLeft;
        std.mem.writeInt(u16, self.buf[self.pos..][0..2], w, .big);
        self.pos += 2;
    }
    pub fn writeBytes(self: *FixedWriter, bytes: []const u8) Error!void {
        if (self.pos + bytes.len > self.buf.len) return error.NoSpaceLeft;
        @memcpy(self.buf[self.pos..][0..bytes.len], bytes);
        self.pos += bytes.len;
    }
};

const AllocWriter = struct {
    allocator: Allocator,
    list: *std.ArrayList(u8),
    pub fn writeWeight(self: *AllocWriter, w: u16) Allocator.Error!void {
        var bytes: [2]u8 = undefined;
        std.mem.writeInt(u16, &bytes, w, .big);
        try self.list.appendSlice(self.allocator, &bytes);
    }
    pub fn writeBytes(self: *AllocWriter, bytes: []const u8) Allocator.Error!void {
        try self.list.appendSlice(self.allocator, bytes);
    }
};

fn sortKeyFromNfd(allocator: Allocator, options: Options, nfd_cps: []const u21) (Error || Allocator.Error)![]u8 {
    var ces_buf = SmallBuffer(WeightedCe, 192){};
    defer ces_buf.deinit(allocator);
    try weightedCes(allocator, options, nfd_cps, &ces_buf);
    const ces = ces_buf.items();
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);
    try list.ensureTotalCapacity(allocator, ces.len * 8 + nfd_cps.len * 3 + 16);
    var writer = AllocWriter{ .allocator = allocator, .list = &list };
    try writeKey(&writer, options, ces, nfd_cps);
    return list.toOwnedSlice(allocator);
}

fn sortKeyIntoFromNfd(allocator: Allocator, buf: []u8, options: Options, nfd_cps: []const u21) (Error || Allocator.Error)![]u8 {
    var ces_buf = SmallBuffer(WeightedCe, 192){};
    defer ces_buf.deinit(allocator);
    try weightedCes(allocator, options, nfd_cps, &ces_buf);
    const ces = ces_buf.items();
    var counter = CountingWriter{};
    try writeKey(&counter, options, ces, nfd_cps);
    if (counter.len > buf.len) return error.NoSpaceLeft;
    var writer = FixedWriter{ .buf = buf };
    try writeKey(&writer, options, ces, nfd_cps);
    return buf[0..writer.pos];
}

/// Compare one level of two weighted element sequences.
fn compareLevel(a: []const WeightedCe, b: []const WeightedCe, level: Level, options: Options) Order {
    const a_len = levelEffectiveLen(a, level, options);
    const b_len = levelEffectiveLen(b, level, options);
    if (level == .secondary and options.backwards_secondary) {
        var ac = BackwardsCursor.init(a, a_len);
        var bc = BackwardsCursor.init(b, b_len);
        while (true) {
            const aw = ac.next();
            const bw = bc.next();
            if (aw == null and bw == null) return .eq;
            if (aw == null) return .lt;
            if (bw == null) return .gt;
            if (aw.? != bw.?) return std.math.order(aw.?, bw.?);
        }
    }
    var ai: usize = 0;
    var bi: usize = 0;
    var a_seen: usize = 0;
    var b_seen: usize = 0;
    while (true) {
        const aw = nextLevelWeight(a, &ai, &a_seen, a_len, level);
        const bw = nextLevelWeight(b, &bi, &b_seen, b_len, level);
        if (aw == null and bw == null) return .eq;
        if (aw == null) return .lt;
        if (bw == null) return .gt;
        if (aw.? != bw.?) return std.math.order(aw.?, bw.?);
    }
}

/// Cursor over secondary weights in backwards order:
/// segments separated by U+FFFE keep forward segment
/// order, weights within a segment are read in reverse,
/// and each separator's own weight follows its segment
/// (UTS #10 steps S3.6-S3.9).
const BackwardsCursor = struct {
    ces: []const WeightedCe,
    effective_len: usize,
    seen: usize = 0,
    seg_start: usize = 0,
    seg_end: usize = 0,
    pos: usize = 0,
    sep_pending: bool = false,
    done: bool = false,

    fn init(ces: []const WeightedCe, effective_len: usize) BackwardsCursor {
        var c = BackwardsCursor{ .ces = ces, .effective_len = effective_len };
        c.seg_end = c.findSegEnd(0);
        c.pos = c.seg_end;
        c.sep_pending = c.seg_end < ces.len;
        return c;
    }

    fn findSegEnd(self: *const BackwardsCursor, from: usize) usize {
        var i = from;
        while (i < self.ces.len) : (i += 1) {
            if (self.ces[i].fffe) return i;
        }
        return self.ces.len;
    }

    fn next(self: *BackwardsCursor) ?u16 {
        if (self.seen >= self.effective_len) return null;
        while (!self.done) {
            while (self.pos > self.seg_start) {
                self.pos -= 1;
                const w = self.ces[self.pos].secondary;
                if (w != 0) {
                    self.seen += 1;
                    return w;
                }
            }
            if (self.sep_pending) {
                self.sep_pending = false;
                const w = self.ces[self.seg_end].secondary;
                self.seg_start = self.seg_end + 1;
                self.seg_end = self.findSegEnd(self.seg_start);
                self.pos = self.seg_end;
                self.sep_pending = self.seg_end < self.ces.len;
                if (w != 0) {
                    self.seen += 1;
                    return w;
                }
                continue;
            }
            self.done = true;
        }
        return null;
    }
};

/// Next weight of `level` in `ces`, honoring the effective
/// length. `index` and `seen` are cursor state.
fn nextLevelWeight(
    ces: []const WeightedCe,
    index: *usize,
    seen: *usize,
    effective_len: usize,
    level: Level,
) ?u16 {
    if (seen.* >= effective_len) return null;
    while (index.* < ces.len) {
        const w = levelWeight(ces[index.*], level);
        index.* += 1;
        if (w != 0) {
            seen.* += 1;
            return w;
        }
    }
    return null;
}

/// The identical-level weight of a code point (S3.10):
/// code point order, except that U+FFFE carries the
/// minimal weight, below every code point (UTS #10
/// Section 10.1.5). Other code points map to cp + 1 so
/// that the minimal weight stays unique.
fn identicalWeight(cp: u21) u32 {
    return if (cp == 0xFFFE) 0 else @as(u32, cp) + 1;
}

/// Compare the identical levels: the NFD code point
/// sequences compared by identical weight (S3.10).
/// Code point order is required: UTF-16 code unit order
/// inverts supplementary code points against BMP code
/// points in E000..FFFF.
fn compareIdentical(a: []const u21, b: []const u21) Order {
    const n = @min(a.len, b.len);
    for (a[0..n], b[0..n]) |x, y| {
        const wx = identicalWeight(x);
        const wy = identicalWeight(y);
        if (wx != wy) return std.math.order(wx, wy);
    }
    return std.math.order(a.len, b.len);
}

fn compareFromNfd(allocator: Allocator, options: Options, a_nfd: []const u21, b_nfd: []const u21) Allocator.Error!Order {
    var a_buf = SmallBuffer(WeightedCe, 192){};
    defer a_buf.deinit(allocator);
    try weightedCes(allocator, options, a_nfd, &a_buf);
    var b_buf = SmallBuffer(WeightedCe, 192){};
    defer b_buf.deinit(allocator);
    try weightedCes(allocator, options, b_nfd, &b_buf);
    const a_ces = a_buf.items();
    const b_ces = b_buf.items();
    var level_buf: [5]Level = undefined;
    for (participatingLevels(options, &level_buf)) |level| {
        const order = compareLevel(a_ces, b_ces, level, options);
        if (order != .eq) return order;
    }
    if (options.strength == .identical) {
        return compareIdentical(a_nfd, b_nfd);
    }
    return .eq;
}

/// Build the sort key of `input` under `options`,
/// allocating the result with `allocator`. The caller owns
/// the returned slice. Sort keys built under equal options
/// compare bytewise in collation order.
pub fn sortKeyAlloc(
    allocator: Allocator,
    options: Options,
    input: []const u8,
) (Error || Allocator.Error)![]u8 {
    requireEnabled();
    var nfd_buf = SmallBuffer(u21, 128){};
    defer nfd_buf.deinit(allocator);
    try nfdFromUtf8(allocator, options, input, &nfd_buf);
    return sortKeyFromNfd(allocator, options, nfd_buf.items());
}

/// Build the sort key of `input` under `options` into
/// `buf`, returning the written slice. Fails with
/// error.NoSpaceLeft when `buf` is too small; `allocator`
/// provides scratch space for normalization and element
/// generation.
pub fn sortKeyInto(
    allocator: Allocator,
    buf: []u8,
    options: Options,
    input: []const u8,
) (Error || Allocator.Error)![]u8 {
    requireEnabled();
    var nfd_buf = SmallBuffer(u21, 128){};
    defer nfd_buf.deinit(allocator);
    try nfdFromUtf8(allocator, options, input, &nfd_buf);
    return sortKeyIntoFromNfd(allocator, buf, options, nfd_buf.items());
}

/// Compare `a` and `b` under `options` without
/// materializing sort keys. `allocator` provides scratch
/// space.
pub fn compare(
    allocator: Allocator,
    options: Options,
    a: []const u8,
    b: []const u8,
) (Error || Allocator.Error)!Order {
    requireEnabled();
    var a_buf = SmallBuffer(u21, 128){};
    defer a_buf.deinit(allocator);
    try nfdFromUtf8(allocator, options, a, &a_buf);
    var b_buf = SmallBuffer(u21, 128){};
    defer b_buf.deinit(allocator);
    try nfdFromUtf8(allocator, options, b, &b_buf);
    return compareFromNfd(allocator, options, a_buf.items(), b_buf.items());
}

/// Build the sort key of a code point sequence under
/// `options`, allocating the result. Surrogate code points
/// are weighted as unassigned code points (UTS #10
/// Section 10.1.1); code points above U+10FFFF fail with
/// error.InvalidCodePoint.
pub fn sortKeyCodePointsAlloc(
    allocator: Allocator,
    options: Options,
    cps: []const u21,
) (Error || Allocator.Error)![]u8 {
    requireEnabled();
    var nfd_buf = SmallBuffer(u21, 128){};
    defer nfd_buf.deinit(allocator);
    try nfdCodePoints(allocator, cps, &nfd_buf);
    return sortKeyFromNfd(allocator, options, nfd_buf.items());
}

/// Build the sort key of a code point sequence into `buf`.
/// See `sortKeyCodePointsAlloc` for code point handling.
pub fn sortKeyCodePointsInto(
    allocator: Allocator,
    buf: []u8,
    options: Options,
    cps: []const u21,
) (Error || Allocator.Error)![]u8 {
    requireEnabled();
    var nfd_buf = SmallBuffer(u21, 128){};
    defer nfd_buf.deinit(allocator);
    try nfdCodePoints(allocator, cps, &nfd_buf);
    return sortKeyIntoFromNfd(allocator, buf, options, nfd_buf.items());
}

/// Compare two code point sequences under `options`
/// without materializing sort keys. See
/// `sortKeyCodePointsAlloc` for code point handling.
pub fn compareCodePoints(
    allocator: Allocator,
    options: Options,
    a: []const u21,
    b: []const u21,
) (Error || Allocator.Error)!Order {
    requireEnabled();
    var a_buf = SmallBuffer(u21, 128){};
    defer a_buf.deinit(allocator);
    try nfdCodePoints(allocator, a, &a_buf);
    var b_buf = SmallBuffer(u21, 128){};
    defer b_buf.deinit(allocator);
    try nfdCodePoints(allocator, b, &b_buf);
    return compareFromNfd(allocator, options, a_buf.items(), b_buf.items());
}

test "basic ordering" {
    const t = std.testing;
    const a = t.allocator;
    const opts = Options{};
    try t.expectEqual(Order.lt, try compare(a, opts, "a", "b"));
    try t.expectEqual(Order.gt, try compare(a, opts, "b", "a"));
    try t.expectEqual(Order.eq, try compare(a, opts, "a", "a"));
    // Canonical equivalence: precomposed and decomposed
    // forms compare equal even at identical strength.
    const identical = Options{ .strength = .identical, .alternate = .non_ignorable };
    try t.expectEqual(Order.eq, try compare(a, identical, "\u{00E5}", "a\u{030A}"));
    try t.expectEqual(Order.eq, try compare(a, identical, "\u{212B}", "\u{00C5}"));
    try t.expectEqual(Order.eq, try compare(a, identical, "\u{212B}", "A\u{030A}"));
    // Case: lowercase before uppercase at tertiary strength.
    try t.expectEqual(Order.lt, try compare(a, opts, "a", "A"));
    try t.expectEqual(Order.eq, try compare(a, .{ .strength = .secondary }, "a", "A"));
    const upper_first = Options{ .case_first = .upper };
    try t.expectEqual(Order.gt, try compare(a, upper_first, "a", "A"));
    // Accents at secondary strength.
    try t.expectEqual(Order.lt, try compare(a, opts, "resume", "résumé"));
    try t.expectEqual(Order.eq, try compare(a, .{ .strength = .primary }, "resume", "résumé"));
}

test "variable weighting" {
    const t = std.testing;
    const a = t.allocator;
    // Shifted quaternary weights are the variable primary
    // weights: space 0x0209, hyphen 0x020D, letters 0xFFFF.
    // Order: de luge < de-luge < deluge < deLuge.
    const shifted = Options{ .strength = .quaternary, .alternate = .shifted };
    try t.expectEqual(Order.lt, try compare(a, shifted, "de luge", "de-luge"));
    try t.expectEqual(Order.lt, try compare(a, shifted, "de-luge", "deluge"));
    try t.expectEqual(Order.lt, try compare(a, shifted, "deluge", "deLuge"));
    // At tertiary strength under shifted, the hyphen and
    // space variants tie with the plain form.
    const shifted3 = Options{ .strength = .tertiary, .alternate = .shifted };
    try t.expectEqual(Order.eq, try compare(a, shifted3, "de-luge", "deluge"));
    try t.expectEqual(Order.lt, try compare(a, shifted3, "deluge", "deLuge"));
    // Non-ignorable: the hyphen counts at primary level.
    const nonign = Options{ .alternate = .non_ignorable };
    try t.expectEqual(Order.lt, try compare(a, nonign, "de-luge", "deluge"));
    try t.expectEqual(Order.lt, try compare(a, .{ .strength = .primary, .alternate = .non_ignorable }, "de-luge", "deluge"));
    // Blanked: hyphen and space are fully ignored.
    const blanked = Options{ .strength = .identical, .alternate = .blanked };
    try t.expectEqual(Order.lt, try compare(a, blanked, "de-luge", "deluge")); // identical level decides
    try t.expectEqual(Order.eq, try compare(a, .{ .strength = .quaternary, .alternate = .blanked }, "de-luge", "deluge"));
}

test "sort key order matches compare" {
    const t = std.testing;
    const a = t.allocator;
    const words = [_][]const u8{ "banana", "Apple", "apple", "Äpfel", "apfel", "zebra", "ångström", "Angstrom" };
    const opts = Options{ .strength = .identical, .alternate = .non_ignorable };
    var keys: [words.len][]u8 = undefined;
    for (words, 0..) |w, i| keys[i] = try sortKeyAlloc(a, opts, w);
    defer for (keys) |k| a.free(k);
    for (words, 0..) |wa, i| {
        for (words, 0..) |wb, j| {
            const by_key = std.mem.order(u8, keys[i], keys[j]);
            const by_compare = try compare(a, opts, wa, wb);
            try t.expectEqual(by_key, by_compare);
        }
    }
    // sortKeyInto agrees with sortKeyAlloc.
    var buf: [256]u8 = undefined;
    const into = try sortKeyInto(a, &buf, opts, "Äpfel");
    try t.expectEqualSlices(u8, keys[3], into);
    var tiny: [4]u8 = undefined;
    try t.expectError(error.NoSpaceLeft, sortKeyInto(a, &tiny, opts, "Äpfel"));
}

test "contractions and expansions" {
    const t = std.testing;
    const a = t.allocator;
    const opts = Options{ .strength = .identical, .alternate = .non_ignorable };
    // æ expands to a + e with a secondary variant weight:
    // ae < æ < af.
    try t.expectEqual(Order.lt, try compare(a, opts, "ae", "æ"));
    try t.expectEqual(Order.lt, try compare(a, opts, "æ", "af"));
    // Contraction l + middle dot (Catalan ela geminada)
    // collates as a unit: "l·l" sorts after "l".
    try t.expectEqual(Order.gt, try compare(a, opts, "l\u{00B7}l", "l"));
    // Tibetan contractions: 0FB2 0F71 0F80 contracts to
    // primary 0x392F, the same weight as U+0F77 (whose
    // decomposition is compatibility-only, so NFD keeps
    // it). They tie through the quaternary level and
    // separate at the identical level.
    const quat = Options{ .strength = .quaternary, .alternate = .non_ignorable };
    try t.expectEqual(Order.eq, try compare(a, quat, "\u{0FB2}\u{0F71}\u{0F80}", "\u{0F77}"));
    try t.expectEqual(Order.lt, try compare(a, opts, "\u{0F77}", "\u{0FB2}\u{0F71}\u{0F80}"));
    // Discontiguous contraction (S2.1.2): in
    // 0F71 0F71 0F80 the first 0F71 contracts with 0F80
    // across the intervening 0F71 (ccc 129 < 130, so the
    // 0F80 is unblocked); the skipped 0F71 is weighted
    // after the contraction. The key therefore starts with
    // the contraction primary 0x392B, not the standalone
    // 0F71 primary.
    const dkey = try sortKeyAlloc(a, opts, "\u{0F71}\u{0F71}\u{0F80}");
    defer a.free(dkey);
    try t.expectEqual(@as(u8, 0x39), dkey[0]);
    try t.expectEqual(@as(u8, 0x2B), dkey[1]);
    try t.expectEqual(Order.gt, try compare(a, opts, "\u{0F71}\u{0F71}\u{0F80}", "\u{0F71}\u{0F71}"));
    // Canonical equivalence: 0F71 0F80 0F71 reorders to the
    // same NFD sequence.
    try t.expectEqual(Order.eq, try compare(a, opts, "\u{0F71}\u{0F71}\u{0F80}", "\u{0F71}\u{0F80}\u{0F71}"));
}

test "backwards secondary and case level" {
    const t = std.testing;
    const a = t.allocator;
    // French: côte < coté under backwards secondary
    // (accents compared from the end).
    const fr = Options{ .backwards_secondary = true, .alternate = .non_ignorable };
    try t.expectEqual(Order.lt, try compare(a, fr, "côte", "coté"));
    const fwd = Options{ .alternate = .non_ignorable };
    try t.expectEqual(Order.gt, try compare(a, fwd, "côte", "coté"));
    // Case level: ab < ａb < aB (case differences outweigh
    // width variants).
    const cl = Options{ .case_level = true, .alternate = .non_ignorable };
    try t.expectEqual(Order.lt, try compare(a, cl, "ab", "\u{FF41}b"));
    try t.expectEqual(Order.lt, try compare(a, cl, "\u{FF41}b", "aB"));
    // Without case level: ab < aB < ａb.
    try t.expectEqual(Order.lt, try compare(a, fwd, "ab", "aB"));
    try t.expectEqual(Order.lt, try compare(a, fwd, "aB", "\u{FF41}b"));
}

test "ill-formed input policies" {
    const t = std.testing;
    const a = t.allocator;
    try t.expectError(error.InvalidUtf8, compare(a, .{}, "a\xFF", "b"));
    const replace = Options{ .invalid_utf8 = .replace, .alternate = .non_ignorable };
    try t.expectEqual(Order.eq, try compare(a, replace, "a\xFF", "a\u{FFFD}"));
    try t.expectError(error.InvalidCodePoint, compareCodePoints(a, .{}, &.{0x110000}, &.{}));
    // Surrogates weight as unassigned code points: D800
    // sorts by its implicit weights, before U+FFFD.
    try t.expectEqual(Order.lt, try compareCodePoints(a, .{ .alternate = .non_ignorable }, &.{0xD800}, &.{0xFFFD}));
}
