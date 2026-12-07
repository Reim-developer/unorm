//! Count words and sentences with UAX #29 segmentation.
//!
//! The program segments its argument (or a built-in sample)
//! into word segments and sentence segments, printing each
//! segment and the totals. Word segments that contain no letter
//! or digit (spaces, punctuation) are counted separately from
//! words.
//!
//! Run: zig build examples -- word_count [text]

const std = @import("std");
const unorm = @import("unorm");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    const text = args.next() orelse "Hello, world! It's a fine day. Really?";

    var out_buffer: [1024]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);

    var words: usize = 0;
    var word_it = unorm.WordIterator.init(text);
    while (try word_it.next()) |span| {
        try out.interface.print("word segment: [{s}]\n", .{span.text(text)});
        if (containsAlphanumeric(span.text(text))) words += 1;
    }

    var sentences: usize = 0;
    var sentence_it = unorm.SentenceIterator.init(text);
    while (try sentence_it.next()) |span| {
        try out.interface.print("sentence: [{s}]\n", .{span.text(text)});
        sentences += 1;
    }

    try out.interface.print("words: {d}, sentences: {d}\n", .{ words, sentences });
    try out.interface.flush();
}

fn containsAlphanumeric(s: []const u8) bool {
    for (s) |byte| {
        if (std.ascii.isAlphanumeric(byte)) return true;
        if (byte >= 0x80) return true;
    }
    return false;
}
