//! Sort names with the Unicode Collation Algorithm.
//!
//! The program sorts a built-in list of names three ways
//! and prints each result:
//!
//! - tertiary strength with the shifted alternate (the
//!   UCA defaults): accents and case break ties, and
//!   punctuation is ignored until the quaternary level,
//! - primary strength: only base letters matter, so
//!   accented and case variants compare equal,
//! - tertiary strength with caseFirst upper: uppercase
//!   sorts before lowercase at the tertiary level.
//!
//! Sorting uses sort keys: each name's key is computed
//! once and the keys are compared bytewise, which is the
//! efficient pattern when many comparisons share the same
//! strings. A final check confirms that key order agrees
//! with `collateCompare` on every adjacent pair.
//!
//! Run: zig build examples -- collation_sort

const std = @import("std");
const unorm = @import("unorm");

const names = [_][]const u8{
    "Zürich",
    "zurich",
    "Ångström",
    "angstrom",
    "Æsop",
    "aesop",
    "résumé",
    "resume",
    "de luge",
    "de-luge",
    "deluge",
    "DeLuge",
    "北京",
    "東京",
    "Москва",
    "Αθήνα",
    "apple",
    "Apple",
    "APPLE",
    "banana",
};

const Keyed = struct {
    name: []const u8,
    key: []u8,

    fn lessThan(_: void, a: Keyed, b: Keyed) bool {
        return std.mem.order(u8, a.key, b.key) == .lt;
    }
};

fn printSorted(
    allocator: std.mem.Allocator,
    w: *std.Io.Writer,
    title: []const u8,
    options: unorm.CollationOptions,
) !void {
    var keyed: [names.len]Keyed = undefined;
    for (names, 0..) |name, i| {
        keyed[i] = .{ .name = name, .key = try unorm.sortKeyAlloc(allocator, options, name) };
    }
    defer for (&keyed) |*k| allocator.free(k.key);
    std.mem.sort(Keyed, &keyed, {}, Keyed.lessThan);

    try w.print("{s}:\n", .{title});
    for (keyed) |k| try w.print("  {s}\n", .{k.name});

    // Key order and compare order agree on adjacent pairs.
    for (keyed[0 .. keyed.len - 1], keyed[1..]) |a, b| {
        const order = try unorm.collateCompare(allocator, options, a.name, b.name);
        if (order == .gt) return error.KeyCompareDisagreement;
    }
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var out_buffer: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);
    const w = &out.interface;

    try printSorted(allocator, w, "tertiary, shifted (UCA defaults)", .{});
    try printSorted(allocator, w, "primary", .{ .strength = .primary });
    try printSorted(allocator, w, "tertiary, caseFirst upper", .{ .case_first = .upper });
    try w.flush();
}
