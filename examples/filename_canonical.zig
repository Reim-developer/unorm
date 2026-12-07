//! Canonicalize a filename for storage or comparison.
//!
//! Two visually identical names can differ in bytes: "café" can
//! be stored with a precomposed U+00E9 or with U+0065 U+0301.
//! NFC maps both to the same bytes. The program canonicalizes
//! its argument (or a built-in sample) and reports whether the
//! input was already in NFC.
//!
//! Run: zig build examples -- filename_canonical [name]

const std = @import("std");
const unorm = @import("unorm");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    const name = args.next() orelse "cafe\u{301}.txt";

    const canonical = try unorm.normalizeAlloc(allocator, .nfc, name, .strict);
    defer allocator.free(canonical);

    var out_buffer: [256]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);
    try out.interface.print("input:     {s}\ncanonical: {s}\nalready NFC: {}\n", .{
        name,
        canonical,
        unorm.isNormalized(.nfc, name),
    });
    try out.interface.flush();
}
