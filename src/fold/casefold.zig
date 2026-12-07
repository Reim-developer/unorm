//! Unicode case folding (CaseFolding.txt): full folding
//! (status C and F mappings) and simple folding (status C and
//! S mappings), implemented as engines over the generic
//! mapping engine in mapping.zig. Turkic (status T) mappings
//! are not applied.

const std = @import("std");
const Allocator = std.mem.Allocator;
const utf8 = @import("../utf8.zig");
const ud = @import("../tables/unicode_data.zig");
const mapping = @import("mapping.zig");

const ascii_fold_full: [128]u21 = blk: {
    @setEvalBranchQuota(100_000);
    var a: [128]u21 = undefined;
    for (0..128) |i| {
        const cp: u21 = @intCast(i);
        a[i] = cp;
        if (build_options.enable_case_folding) {
            if (ud.foldFullSeq(cp)) |seq| {
                if (seq.len != 1) @compileError("ASCII fold is not one-to-one");
                a[i] = seq[0];
            }
        }
    }
    break :blk a;
};

const ascii_fold_simple: [128]u21 = blk: {
    @setEvalBranchQuota(100_000);
    var a: [128]u21 = undefined;
    for (0..128) |i| {
        const cp: u21 = @intCast(i);
        a[i] = if (build_options.enable_case_folding)
            ud.foldSimpleValue(cp) orelse cp
        else
            cp;
    }
    break :blk a;
};
const build_options = @import("build_options");

/// Errors reported by case folding operations.
pub const Error = mapping.Error;

fn requireEnabled() void {
    if (comptime !build_options.enable_case_folding) {
        @compileError("unorm: case folding used but the package was built with -Dcase-folding=false");
    }
}

/// Maximum length of a full case folding mapping.
pub const max_fold_len = 3;

/// Full case folding engine (status C and F mappings).
pub const FoldFullEngine = struct {
    pub const State = struct {};
    pub const max_out = max_fold_len;

    pub fn initState() State {
        return .{};
    }

    pub fn requireEnabled() void {
        if (comptime !build_options.enable_case_folding) {
            @compileError("unorm: case folding used but the package was built with -Dcase-folding=false");
        }
    }

    pub fn feedCp(_: *State, cp: u21, out: []u21) Error![]const u21 {
        if (cp < 0x80) {
            out[0] = ascii_fold_full[cp];
            return out[0..1];
        }
        if (ud.foldFullSeq(cp)) |seq| {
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

/// Simple case folding engine (status C and S mappings).
pub const FoldSimpleEngine = struct {
    pub const State = struct {};
    pub const max_out = 1;

    pub fn initState() State {
        return .{};
    }

    pub fn requireEnabled() void {
        if (comptime !build_options.enable_case_folding) {
            @compileError("unorm: case folding used but the package was built with -Dcase-folding=false");
        }
    }

    pub fn feedCp(_: *State, cp: u21, out: []u21) Error![]const u21 {
        if (cp < 0x80) {
            out[0] = ascii_fold_simple[cp];
            return out[0..1];
        }
        out[0] = ud.foldSimpleValue(cp) orelse cp;
        return out[0..1];
    }

    pub fn finish(_: *State, _: []u21) Error![]const u21 {
        return &.{};
    }
};

/// Write the full case folding of `cp` into `buf` and return
/// the slice. Code points without a mapping fold to
/// themselves.
pub fn foldFullCp(cp: u21, buf: *[max_fold_len]u21) []const u21 {
    requireEnabled();
    var state = FoldFullEngine.initState();
    return FoldFullEngine.feedCp(&state, cp, buf) catch unreachable;
}

/// Simple case folding of `cp` (a single code point).
pub fn foldSimpleCp(cp: u21) u21 {
    requireEnabled();
    return ud.foldSimpleValue(cp) orelse cp;
}

/// Fold `input` with full case folding, allocating the
/// result. The caller owns the returned slice.
pub fn foldFullAlloc(
    allocator: Allocator,
    input: []const u8,
    policy: utf8.InvalidUtf8Policy,
) (Error || Allocator.Error)![]u8 {
    return mapping.mapAlloc(FoldFullEngine, allocator, input, policy);
}

/// Fold `input` with simple case folding, allocating the
/// result. The caller owns the returned slice.
pub fn foldSimpleAlloc(
    allocator: Allocator,
    input: []const u8,
    policy: utf8.InvalidUtf8Policy,
) (Error || Allocator.Error)![]u8 {
    return mapping.mapAlloc(FoldSimpleEngine, allocator, input, policy);
}

/// Streaming full case folder. Feed input with `write`,
/// supplying an output buffer; loop while `consumed` is less
/// than the input length. Finish with `flush` until
/// `isFlushed` is true.
pub const CaseFolder = mapping.StreamingMapper(FoldFullEngine);

test "case folding mappings" {
    const t = std.testing;
    var buf: [max_fold_len]u21 = undefined;
    try t.expectEqualSlices(u21, &.{ 's', 's' }, foldFullCp(0x00DF, &buf)); // ß -> ss
    try t.expectEqualSlices(u21, &.{0x03C3}, foldFullCp(0x03A3, &buf)); // Σ -> σ
    try t.expectEqualSlices(u21, &.{0x03C3}, foldFullCp(0x03C2, &buf)); // ς -> σ
    try t.expectEqual(@as(u21, 0x00DF), foldSimpleCp(0x00DF)); // ß simple-folds to itself
    try t.expectEqual(@as(u21, 'a'), foldSimpleCp('A'));
    try t.expectEqual(@as(u21, 'k'), foldSimpleCp(0x212A)); // Kelvin sign: common mapping
    try t.expectEqualSlices(u21, &.{'k'}, foldFullCp(0x212A, &buf));
}
