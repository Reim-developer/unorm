//! Build a caseless search key.
//!
//! Caseless matching (Unicode Standard section 3.13) folds both
//! the indexed text and the query with full case folding, then
//! normalizes to NFC. The program folds its argument (or a
//! built-in sample containing "STRASSE" variants) and prints
//! the resulting key. Full folding maps U+00DF to "ss", so
//! "Straße" and "STRASSE" produce the same key.
//!
//! Run: zig build examples -- search_key [text]

const std = @import("std");
const unorm = @import("unorm");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    const text = args.next() orelse "Straße";

    const folded = try unorm.foldFullAlloc(allocator, text, .strict);
    defer allocator.free(folded);
    const key = try unorm.normalizeAlloc(allocator, .nfc, folded, .strict);
    defer allocator.free(key);

    var out_buffer: [256]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);
    try out.interface.print("input: {s}\nkey:   {s}\n", .{ text, key });
    try out.interface.flush();
}
