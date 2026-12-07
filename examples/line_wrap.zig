//! Wrap text to a column width at line-break opportunities.
//!
//! The program splits its input with LineBreakIterator
//! (UAX #14), which yields spans ending at legal break
//! opportunities, and packs the spans greedily into lines of
//! at most `width` columns. Width is measured in code points;
//! a production wrapper would substitute a display-width
//! function (for example wcwidth) for the code point count.
//! Mandatory breaks in the input (newlines and other hard
//! breaks) end the current line. Spaces at a wrap point are
//! not printed.
//!
//! Run: zig build examples -- line_wrap [width] [text]

const std = @import("std");
const unorm = @import("unorm");

fn codePointCount(text: []const u8) usize {
    var n: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |_| n += 1;
    return n;
}

fn isHardBreak(cp: u21) bool {
    return switch (cp) {
        0x000A, 0x000B, 0x000C, 0x000D, 0x0085, 0x2028, 0x2029 => true,
        else => false,
    };
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    const width_arg = args.next();
    const width = if (width_arg) |w|
        std.fmt.parseInt(usize, w, 10) catch 40
    else
        40;
    const text = args.next() orelse
        "Unicode line breaking (UAX #14) finds the positions " ++
            "where a line may be split without violating the " ++
            "rules for spaces, punctuation, numbers, and emoji " ++
            "sequences. A greedy wrapper packs the resulting " ++
            "spans into lines of bounded width.";

    var out_buffer: [1024]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);
    const w = &out.interface;

    var line_width: usize = 0;
    // Trailing spaces of the last span on the line; they are
    // printed only when another span follows on the same line.
    var pending_spaces: usize = 0;
    var it = unorm.LineBreakIterator.init(text);
    while (try it.next()) |span| {
        var chunk = text[span.start..span.end];
        // A mandatory break ends the line; the break code
        // point itself is not printed.
        var hard_break = false;
        var rev = std.unicode.Utf8View.initUnchecked(chunk).iterator();
        var last: ?u21 = null;
        while (rev.nextCodepoint()) |cp| last = cp;
        if (last) |cp| {
            if (isHardBreak(cp)) {
                hard_break = true;
                const view = std.unicode.Utf8View.initUnchecked(chunk);
                var fwd = view.iterator();
                var end: usize = 0;
                while (fwd.nextCodepoint()) |c| {
                    if (isHardBreak(c)) break;
                    end = fwd.i;
                }
                chunk = chunk[0..end];
            }
        }
        const trimmed = std.mem.trimEnd(u8, chunk, " ");
        const trailing_spaces = chunk.len - trimmed.len;
        var visible = trimmed;
        if (line_width == 0) visible = std.mem.trimStart(u8, visible, " ");
        const visible_width = codePointCount(visible);
        if (line_width > 0 and line_width + pending_spaces + visible_width > width) {
            try w.writeAll("\n");
            line_width = 0;
            pending_spaces = 0;
            visible = std.mem.trimStart(u8, visible, " ");
        }
        if (line_width > 0) {
            try w.splatByteAll(' ', pending_spaces);
            line_width += pending_spaces;
        }
        try w.writeAll(visible);
        line_width += visible_width;
        pending_spaces = trailing_spaces;
        if (hard_break) {
            try w.writeAll("\n");
            line_width = 0;
            pending_spaces = 0;
        }
    }
    if (line_width > 0) try w.writeAll("\n");
    try w.flush();
}
