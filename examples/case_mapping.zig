//! Map text to upper, lower, and title case.
//!
//! The program applies the full case mappings to its argument
//! (or a built-in sample) and prints the three results. Full
//! mappings can change the length of the text: U+00DF (ß)
//! uppercases to "SS", and U+0130 (İ) lowercases to "i" plus
//! U+0307. Lowercasing applies the Final_Sigma rule: a capital
//! sigma preceded by a cased letter becomes U+03C2 (ς) at the
//! end of a word and U+03C3 (σ) elsewhere. Titlecasing
//! titlecases the first cased code point of each word and
//! lowercases the rest, where a word is a maximal run of
//! Cased and Case_Ignorable code points.
//!
//! The sample is also fed through a streaming CaseMapper in
//! three-byte chunks to show that chunked input produces the
//! same result as the one-shot mapping.
//!
//! Run: zig build examples -- case_mapping [text]

const std = @import("std");
const unorm = @import("unorm");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    const text = args.next() orelse "Straße ΟΔΟΣ İstanbul";

    var out_buffer: [1024]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);
    const w = &out.interface;

    const upper = try unorm.toUpperAlloc(allocator, text, .strict);
    defer allocator.free(upper);
    const lower = try unorm.toLowerAlloc(allocator, text, .strict);
    defer allocator.free(lower);
    const title = try unorm.toTitleAlloc(allocator, text, .strict);
    defer allocator.free(title);

    try w.print("input: {s}\nupper: {s}\nlower: {s}\ntitle: {s}\n", .{
        text, upper, lower, title,
    });

    // Stream the lowercase mapping in three-byte chunks.
    var mapper = unorm.CaseMapper(.lower, .{}).init();
    var streamed: std.ArrayList(u8) = .empty;
    defer streamed.deinit(allocator);
    var buf: [64]u8 = undefined;
    var i: usize = 0;
    while (i < text.len) {
        const end = @min(i + 3, text.len);
        var chunk = text[i..end];
        while (chunk.len > 0) {
            const r = try mapper.write(chunk, &buf, .strict);
            try streamed.appendSlice(allocator, buf[0..r.written]);
            chunk = chunk[r.consumed..];
            if (r.consumed == 0 and r.written == 0) break;
        }
        i = end;
    }
    while (!mapper.isFlushed()) {
        const n = try mapper.flush(&buf, .strict);
        try streamed.appendSlice(allocator, buf[0..n]);
    }
    try w.print("lower (streamed): {s}\n", .{streamed.items});
    try w.flush();
}
