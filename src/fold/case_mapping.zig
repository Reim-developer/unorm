//! Unicode case mapping: uppercase, lowercase, and titlecase
//! conversion (Unicode Standard, Section 3.13), implemented
//! as engines over the generic mapping engine in mapping.zig.
//!
//! Full mappings combine the unconditional mappings of
//! SpecialCasing.txt with the simple mappings of
//! UnicodeData.txt. The context-sensitive Final_Sigma rule
//! for lowercase is applied by the engine. Language-specific
//! conditional mappings (Lithuanian, Turkish, Azerbaijani)
//! are not applied.
//!
//! Titlecase conversion title-cases the first cased code
//! point of each word and lowercases the rest, where a word
//! is a maximal run of Cased and Case_Ignorable code points.
//! Digits and other non-cased, non-ignorable code points end
//! a word, so "abc123def" titlecases to "Abc123Def".

const std = @import("std");
const Allocator = std.mem.Allocator;
const utf8 = @import("../utf8.zig");
const ud = @import("../tables/unicode_data.zig");
const mapping = @import("mapping.zig");
const build_options = @import("build_options");

/// Errors reported by case mapping operations.
pub const Error = mapping.Error;

/// Case mapping kinds.
pub const CaseKind = enum {
    upper,
    lower,
    title,
};

fn requireEnabled() void {
    if (comptime !build_options.enable_case_mapping) {
        @compileError("unorm: case mapping used but the package was built with -Dcase-mapping=false");
    }
}

/// Maximum length of a full uppercase mapping.
pub const max_upper_len = ud.max_upper_len;

/// Maximum length of a full lowercase mapping.
pub const max_lower_len = ud.max_lower_len;

/// Maximum length of a full titlecase mapping.
pub const max_title_len = ud.max_title_len;

fn asciiMap(comptime kind: CaseKind) [128]u21 {
    @setEvalBranchQuota(100_000);
    var a: [128]u21 = undefined;
    for (0..128) |i| {
        const cp: u21 = @intCast(i);
        a[i] = cp;
        if (build_options.enable_case_mapping) {
            const seq = switch (kind) {
                .upper => ud.upperSeq(cp),
                .lower => ud.lowerSeq(cp),
                .title => ud.titleSeq(cp),
            };
            if (seq) |s| {
                if (s.len != 1) @compileError("ASCII mapping is not one-to-one");
                a[i] = s[0];
            }
        }
    }
    return a;
}

const ascii_upper: [128]u21 = asciiMap(.upper);
const ascii_lower: [128]u21 = asciiMap(.lower);
const ascii_title: [128]u21 = asciiMap(.title);

const ascii_cased: [128]bool = blk: {
    @setEvalBranchQuota(100_000);
    var a: [128]bool = undefined;
    for (0..128) |i| {
        a[i] = if (build_options.enable_case_mapping)
            ud.isCased(@intCast(i))
        else
            false;
    }
    break :blk a;
};

const ascii_case_ignorable: [128]bool = blk: {
    @setEvalBranchQuota(100_000);
    var a: [128]bool = undefined;
    for (0..128) |i| {
        a[i] = if (build_options.enable_case_mapping)
            ud.isCaseIgnorable(@intCast(i))
        else
            false;
    }
    break :blk a;
};

const capital_sigma: u21 = 0x03A3;
const small_sigma: u21 = 0x03C3;
const small_final_sigma: u21 = 0x03C2;

/// Context state for the Final_Sigma rule: a capital sigma
/// preceded by a cased letter is held, with any following
/// Case_Ignorable code points, until the next significant
/// code point decides between sigma and final sigma.
fn SigmaState(comptime max_pending: usize) type {
    return struct {
        const Self = @This();

        /// The last non-Case_Ignorable code point seen was
        /// Cased.
        last_significant_cased: bool = false,
        /// Held code points: a capital sigma followed by
        /// Case_Ignorable code points.
        pending: [max_pending]u21 = undefined,
        pending_len: usize = 0,

        fn emitPending(self: *Self, out: []u21, final: bool) []const u21 {
            var n: usize = 0;
            out[n] = if (final) small_final_sigma else small_sigma;
            n += 1;
            for (self.pending[1..self.pending_len]) |cp| {
                if (ud.lowerSeq(cp)) |seq| {
                    @memcpy(out[n..][0..seq.len], seq);
                    n += seq.len;
                } else {
                    out[n] = cp;
                    n += 1;
                }
            }
            self.pending_len = 0;
            return out[0..n];
        }

        /// Lowercase one code point with Final_Sigma context.
        fn feedLower(self: *Self, cp: u21, out: []u21) Error![]const u21 {
            if (cp < 0x80) {
                var n: usize = 0;
                if (self.pending_len > 0) {
                    if (ascii_case_ignorable[cp]) {
                        if (self.pending_len == max_pending)
                            return error.PendingTooLong;
                        self.pending[self.pending_len] = cp;
                        self.pending_len += 1;
                        return out[0..0];
                    }
                    n = self.emitPending(out, !ascii_cased[cp]).len;
                }
                if (!ascii_case_ignorable[cp])
                    self.last_significant_cased = ascii_cased[cp];
                out[n] = ascii_lower[cp];
                return out[0 .. n + 1];
            }
            return self.feedLowerKnown(cp, ud.isCased(cp), ud.isCaseIgnorable(cp), out);
        }

        /// Lowercase with precomputed Cased/Case_Ignorable
        /// flags, so callers that already classified `cp` do
        /// not repeat the table lookups.
        fn feedLowerKnown(self: *Self, cp: u21, cased: bool, case_ignorable: bool, out: []u21) Error![]const u21 {
            var n: usize = 0;
            if (self.pending_len > 0) {
                if (case_ignorable) {
                    if (self.pending_len == max_pending)
                        return error.PendingTooLong;
                    self.pending[self.pending_len] = cp;
                    self.pending_len += 1;
                    return out[0..0];
                }
                n = self.emitPending(out, !cased).len;
            }
            if (cp == capital_sigma) {
                // Preceded by a cased letter when the last
                // significant code point was cased, or when a
                // pending sigma was just resolved (n > 0):
                // that sigma is itself cased.
                const preceded = self.last_significant_cased or n > 0;
                self.last_significant_cased = true;
                if (preceded) {
                    self.pending[0] = cp;
                    self.pending_len = 1;
                    return out[0..n];
                }
                out[n] = small_sigma;
                return out[0 .. n + 1];
            }
            if (!case_ignorable)
                self.last_significant_cased = cased;
            if (ud.lowerSeq(cp)) |seq| {
                @memcpy(out[n..][0..seq.len], seq);
                return out[0 .. n + seq.len];
            }
            out[n] = cp;
            return out[0 .. n + 1];
        }

        fn finishLower(self: *Self, out: []u21) []const u21 {
            if (self.pending_len == 0) return &.{};
            return self.emitPending(out, true);
        }
    };
}

/// Full uppercase engine.
pub const UpperEngine = struct {
    pub const State = struct {};
    pub const max_out = max_upper_len;

    pub fn initState() State {
        return .{};
    }

    pub fn requireEnabled() void {
        if (comptime !build_options.enable_case_mapping) {
            @compileError("unorm: case mapping used but the package was built with -Dcase-mapping=false");
        }
    }

    pub fn feedCp(_: *State, cp: u21, out: []u21) Error![]const u21 {
        if (cp < 0x80) {
            out[0] = ascii_upper[cp];
            return out[0..1];
        }
        if (ud.upperSeq(cp)) |seq| {
            @memcpy(out[0..seq.len], seq);
            return out[0..seq.len];
        }
        out[0] = cp;
        return out[0..1];
    }

    pub fn finish(_: *State, _: []u21) Error![]const u21 {
        return &.{};
    }
};

/// Full lowercase engine with the Final_Sigma rule. Holds at
/// most `max_pending` code points (a sigma and following
/// Case_Ignorable code points) awaiting context.
pub fn LowerEngine(comptime max_pending: usize) type {
    return struct {
        pub const State = SigmaState(max_pending);
        pub const max_out = max_pending * max_lower_len + max_lower_len;

        pub fn initState() State {
            return .{};
        }

        pub fn requireEnabled() void {
            if (comptime !build_options.enable_case_mapping) {
                @compileError("unorm: case mapping used but the package was built with -Dcase-mapping=false");
            }
        }

        pub fn feedCp(state: *State, cp: u21, out: []u21) Error![]const u21 {
            return state.feedLower(cp, out);
        }

        pub fn finish(state: *State, out: []u21) Error![]const u21 {
            return state.finishLower(out);
        }
    };
}

/// Titlecase engine: the first cased code point of each word
/// is titlecased, the rest lowercased (with Final_Sigma).
pub fn TitleEngine(comptime max_pending: usize) type {
    return struct {
        pub const State = struct {
            sigma: SigmaState(max_pending) = .{},
            seen_cased_in_word: bool = false,
        };
        pub const max_out = max_pending * max_lower_len + max_title_len;

        pub fn initState() State {
            return .{};
        }

        pub fn requireEnabled() void {
            if (comptime !build_options.enable_case_mapping) {
                @compileError("unorm: case mapping used but the package was built with -Dcase-mapping=false");
            }
        }

        pub fn feedCp(state: *State, cp: u21, out: []u21) Error![]const u21 {
            if (cp < 0x80) {
                if (ascii_cased[cp] and !state.seen_cased_in_word) {
                    state.seen_cased_in_word = true;
                    state.sigma.last_significant_cased = true;
                    out[0] = ascii_title[cp];
                    return out[0..1];
                }
                if (!ascii_cased[cp] and !ascii_case_ignorable[cp])
                    state.seen_cased_in_word = false;
                return state.sigma.feedLower(cp, out);
            }
            const cased = ud.isCased(cp);
            const case_ignorable = ud.isCaseIgnorable(cp);
            if (cased and !state.seen_cased_in_word) {
                state.seen_cased_in_word = true;
                state.sigma.last_significant_cased = true;
                if (ud.titleSeq(cp)) |seq| {
                    @memcpy(out[0..seq.len], seq);
                    return out[0..seq.len];
                }
                out[0] = cp;
                return out[0..1];
            }
            if (!cased and !case_ignorable)
                state.seen_cased_in_word = false;
            return state.sigma.feedLowerKnown(cp, cased, case_ignorable, out);
        }

        pub fn finish(state: *State, out: []u21) Error![]const u21 {
            return state.sigma.finishLower(out);
        }
    };
}

/// Write the full uppercase mapping of `cp` into `buf` and
/// return the slice. Code points without a mapping map to
/// themselves.
pub fn upperCp(cp: u21, buf: *[max_upper_len]u21) []const u21 {
    requireEnabled();
    if (ud.upperSeq(cp)) |seq| {
        @memcpy(buf[0..seq.len], seq);
        return buf[0..seq.len];
    }
    buf[0] = cp;
    return buf[0..1];
}

/// Write the full lowercase mapping of `cp` into `buf` and
/// return the slice. This is the context-free mapping: a
/// capital sigma maps to sigma; the Final_Sigma rule is
/// applied only by the string operations.
pub fn lowerCp(cp: u21, buf: *[max_lower_len]u21) []const u21 {
    requireEnabled();
    if (ud.lowerSeq(cp)) |seq| {
        @memcpy(buf[0..seq.len], seq);
        return buf[0..seq.len];
    }
    buf[0] = cp;
    return buf[0..1];
}

/// Write the full titlecase mapping of `cp` into `buf` and
/// return the slice. Code points without a mapping map to
/// themselves.
pub fn titleCp(cp: u21, buf: *[max_title_len]u21) []const u21 {
    requireEnabled();
    if (ud.titleSeq(cp)) |seq| {
        @memcpy(buf[0..seq.len], seq);
        return buf[0..seq.len];
    }
    buf[0] = cp;
    return buf[0..1];
}

/// Simple uppercase mapping of `cp` (a single code point).
pub fn upperSimpleCp(cp: u21) u21 {
    requireEnabled();
    return ud.upperSimpleValue(cp) orelse cp;
}

/// Simple lowercase mapping of `cp` (a single code point).
pub fn lowerSimpleCp(cp: u21) u21 {
    requireEnabled();
    return ud.lowerSimpleValue(cp) orelse cp;
}

/// Simple titlecase mapping of `cp` (a single code point).
pub fn titleSimpleCp(cp: u21) u21 {
    requireEnabled();
    return ud.titleSimpleValue(cp) orelse cp;
}

/// Default number of code points held for Final_Sigma
/// context by the allocating and streaming operations.
pub const default_max_pending_cps = 256;

/// Uppercase `input`, allocating the result. The caller owns
/// the returned slice.
pub fn toUpperAlloc(
    allocator: Allocator,
    input: []const u8,
    policy: utf8.InvalidUtf8Policy,
) (Error || Allocator.Error)![]u8 {
    return mapping.mapAlloc(UpperEngine, allocator, input, policy);
}

/// Lowercase `input` (with the Final_Sigma rule),
/// allocating the result. The caller owns the returned
/// slice.
pub fn toLowerAlloc(
    allocator: Allocator,
    input: []const u8,
    policy: utf8.InvalidUtf8Policy,
) (Error || Allocator.Error)![]u8 {
    return mapping.mapAlloc(LowerEngine(default_max_pending_cps), allocator, input, policy);
}

/// Titlecase `input`, allocating the result. The caller
/// owns the returned slice.
pub fn toTitleAlloc(
    allocator: Allocator,
    input: []const u8,
    policy: utf8.InvalidUtf8Policy,
) (Error || Allocator.Error)![]u8 {
    return mapping.mapAlloc(TitleEngine(default_max_pending_cps), allocator, input, policy);
}

/// Options for the streaming case mapper.
pub const CaseMapperOptions = struct {
    /// Maximum code points held for Final_Sigma context (a
    /// sigma plus following Case_Ignorable code points).
    /// Longer runs fail with error.PendingTooLong. Ignored
    /// by the uppercase mapper, which holds no context.
    max_pending_cps: usize = default_max_pending_cps,
};

fn EngineFor(comptime kind: CaseKind, comptime max_pending: usize) type {
    return switch (kind) {
        .upper => UpperEngine,
        .lower => LowerEngine(max_pending),
        .title => TitleEngine(max_pending),
    };
}

/// Streaming case mapper for one mapping kind. Feed input
/// with `write`, supplying an output buffer; loop while
/// `consumed` is less than the input length. Finish with
/// `flush` until `isFlushed` is true.
pub fn CaseMapper(comptime kind: CaseKind, comptime opts: CaseMapperOptions) type {
    return mapping.StreamingMapper(EngineFor(kind, opts.max_pending_cps));
}

test "case mapping per code point" {
    const t = std.testing;
    var ubuf: [max_upper_len]u21 = undefined;
    var lbuf: [max_lower_len]u21 = undefined;
    var tbuf: [max_title_len]u21 = undefined;
    try t.expectEqualSlices(u21, &.{ 'S', 'S' }, upperCp(0x00DF, &ubuf)); // ß -> SS
    try t.expectEqualSlices(u21, &.{ 'S', 's' }, titleCp(0x00DF, &tbuf)); // ß -> Ss
    try t.expectEqualSlices(u21, &.{ 0x0069, 0x0307 }, lowerCp(0x0130, &lbuf)); // İ -> i̇
    try t.expectEqualSlices(u21, &.{0x03C3}, lowerCp(0x03A3, &lbuf)); // Σ -> σ (context-free)
    try t.expectEqual(@as(u21, 0x01C5), titleSimpleCp(0x01C6)); // ǆ -> ǅ
    try t.expectEqual(@as(u21, 0x01C4), upperSimpleCp(0x01C6)); // ǆ -> Ǆ
    try t.expectEqual(@as(u21, 0x01C6), lowerSimpleCp(0x01C5)); // ǅ -> ǆ
    try t.expectEqual(@as(u21, 0x00DF), upperSimpleCp(0x00DF)); // ß simple-uppercases to itself
}

test "case mapping strings" {
    const t = std.testing;
    const a = t.allocator;
    const upper = try toUpperAlloc(a, "straße", .strict);
    defer a.free(upper);
    try t.expectEqualStrings("STRASSE", upper);
    const lower = try toLowerAlloc(a, "ΑΣ ΑΣΑ ΑΣΣ Σ", .strict);
    defer a.free(lower);
    try t.expectEqualStrings("ας ασα ασς σ", lower);
    const title = try toTitleAlloc(a, "they're abc123def e.g. ΟΣ", .strict);
    defer a.free(title);
    try t.expectEqualStrings("They're Abc123Def E.g. Ος", title);
}

test "case mapping streaming sigma across chunks" {
    const t = std.testing;
    var mapper = CaseMapper(.lower, .{}).init();
    var out: [64]u8 = undefined;
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(t.allocator);
    // Feed one byte at a time; the sigma context crosses
    // chunk boundaries.
    for ("ΑΣΑ") |byte| {
        const r = try mapper.write(&.{byte}, &out, .strict);
        try result.appendSlice(t.allocator, out[0..r.written]);
    }
    while (!mapper.isFlushed()) {
        const n = try mapper.flush(&out, .strict);
        try result.appendSlice(t.allocator, out[0..n]);
    }
    try t.expectEqualStrings("ασα", result.items);
}

test "case mapping pending limit" {
    const t = std.testing;
    var mapper = CaseMapper(.lower, .{ .max_pending_cps = 4 }).init();
    var out: [64]u8 = undefined;
    // Α Σ followed by five combining marks: the fifth held
    // code point exceeds the capacity of 4.
    try t.expectError(error.PendingTooLong, mapper.write("ΑΣ\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}", &out, .strict));
}
