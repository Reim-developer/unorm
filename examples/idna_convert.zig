//! Convert domain names between Unicode and ASCII forms.
//!
//! The program converts its argument (or a built-in
//! sample) with UTS #46 processing: the Unicode form is
//! mapped, normalized, and validated, then encoded as
//! A-labels with Punycode; the result is converted back
//! to Unicode form to show the round trip. A second
//! conversion with transitional processing shows the
//! deviation handling of ß: nontransitional processing
//! encodes it (xn--fa-hia), transitional processing maps
//! it to "ss".
//!
//! Invalid input reports the violation class as an error.
//! The detailed entry points, used for the last sample,
//! always produce a converted result and report every
//! violation found.
//!
//! Run: zig build examples -- idna_convert [domain]

const std = @import("std");
const unorm = @import("unorm");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    const domain = args.next() orelse "bücher.example";

    var out_buffer: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);
    const w = &out.interface;

    const ascii = unorm.toAsciiAlloc(allocator, .{}, domain) catch |err| {
        try w.print("{s}: invalid domain ({s})\n", .{ domain, @errorName(err) });
        try w.flush();
        return;
    };
    defer allocator.free(ascii);
    try w.print("toAscii:   {s} -> {s}\n", .{ domain, ascii });

    const back = try unorm.toUnicodeAlloc(allocator, .{}, ascii);
    defer allocator.free(back);
    try w.print("toUnicode: {s} -> {s}\n", .{ ascii, back });

    const transitional = try unorm.toAsciiAlloc(allocator, .{ .transitional = true }, domain);
    defer allocator.free(transitional);
    try w.print("toAscii (transitional): {s} -> {s}\n", .{ domain, transitional });

    // Detailed conversion of a domain with several
    // violations: a leading hyphen and a disallowed
    // code point.
    const detailed = try unorm.toAsciiDetailedAlloc(allocator, .{}, "-bad\u{2488}.example");
    defer allocator.free(detailed.text);
    try w.print("detailed: -bad\u{2488}.example -> {s} (violations: hyphen_edge={}, disallowed={})\n", .{
        detailed.text, detailed.violations.hyphen_edge, detailed.violations.disallowed,
    });
    try w.flush();
}
