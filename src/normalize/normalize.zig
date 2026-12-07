//! Unicode normalization (UAX #15): the segment processing core
//! and one-shot normalization. Streaming normalization is in
//! streaming.zig; normalizedness checking is in quick_check.zig.
//!
//! Normalization processes one segment at a time: a starter and
//! its following non-starters, after decomposition. Canonical
//! reordering and composition are applied per segment.

const std = @import("std");
const Allocator = std.mem.Allocator;
const utf8 = @import("../utf8.zig");
const ud = @import("../tables/unicode_data.zig");
const build_options = @import("build_options");

/// Normalization forms (UAX #15).
pub const Form = ud.Form;

/// Policy for ill-formed UTF-8 input.
pub const InvalidUtf8Policy = utf8.InvalidUtf8Policy;

/// Errors reported by normalization operations.
pub const Error = error{
    /// Input is ill-formed UTF-8 and the policy is .strict.
    InvalidUtf8,
    /// A segment exceeded the streaming normalizer's configured
    /// capacity. The stream is poisoned until reset.
    SegmentTooLong,
    /// write or flush was called after the stream was flushed.
    InvalidState,
    /// A runtime-selected compatibility form was requested but
    /// the package was built with -Dnfkc=false.
    FormDisabled,
};

pub const Entry = struct { cp: u21, ccc: u8 };

fn entryLessThan(_: void, a: Entry, b: Entry) bool {
    return a.ccc < b.ccc;
}

/// Apply canonical ordering and (for composed forms) composition
/// to one segment in place, writing the resulting code points to
/// `out`. A segment is a starter followed by non-starters, or a
/// leading run of non-starters. Returns the output count.
pub fn processSegment(comptime form: Form, segment: []Entry, out: []u21) usize {
    // Canonical ordering: stable sort of the non-starter run.
    // segment[0] may be a starter (ccc 0) or a non-starter (leading
    // run). Sort entries after any leading starter; a leading run
    // sorts as a whole.
    const run_start: usize = if (segment.len > 0 and segment[0].ccc == 0) 1 else 0;
    std.sort.block(Entry, segment[run_start..], {}, entryLessThan);

    if (comptime !form.isComposed()) {
        for (segment, 0..) |e, i| out[i] = e.cp;
        return segment.len;
    }
    // Composition (UAX #15): a code point composes with the last
    // starter when it is not blocked from it.
    var out_len: usize = 0;
    var starter_index: ?usize = null;
    var last_ccc: u8 = 0;
    for (segment) |e| {
        if (starter_index) |si| {
            if (last_ccc < e.ccc or last_ccc == 0) {
                if (ud.compose(out[si], e.cp)) |composite| {
                    out[si] = composite;
                    continue;
                }
            }
        }
        if (e.ccc == 0) starter_index = out_len;
        out[out_len] = e.cp;
        out_len += 1;
        last_ccc = e.ccc;
    }
    return out_len;
}

/// Normalize `input` to `form`, allocating the result with
/// `allocator`. The caller owns the returned slice.
pub fn normalizeAlloc(
    allocator: Allocator,
    comptime form: Form,
    input: []const u8,
    policy: InvalidUtf8Policy,
) (Error || Allocator.Error)![]u8 {
    if (comptime form.isCompatibility() and !build_options.enable_nfkc) {
        @compileError("unorm: NFKC/NFKD used but the package was built with -Dnfkc=false");
    }
    var entries: std.ArrayList(Entry) = .empty;
    defer entries.deinit(allocator);
    var decomp_buf: [ud.max_decomp_len]u21 = undefined;

    var i: usize = 0;
    while (i < input.len) {
        switch (utf8.decode(input[i..])) {
            .ok => |ok| {
                for (ud.decompose(form, ok.cp, &decomp_buf)) |sub| {
                    try entries.append(allocator, .{ .cp = sub, .ccc = ud.ccc(sub) });
                }
                i += ok.len;
            },
            .invalid => |subpart| {
                if (policy == .strict) return error.InvalidUtf8;
                try entries.append(allocator, .{ .cp = 0xFFFD, .ccc = 0 });
                i += subpart;
            },
            .incomplete => {
                if (policy == .strict) return error.InvalidUtf8;
                try entries.append(allocator, .{ .cp = 0xFFFD, .ccc = 0 });
                i = input.len;
            },
        }
    }

    // Process segment by segment. A segment is a starter (with
    // any chain of starters that compose into it, as in Hangul
    // jamo sequences) followed by non-starters, or a leading run
    // of non-starters.
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(allocator);
    var seg_out: std.ArrayList(u21) = .empty;
    defer seg_out.deinit(allocator);

    var seg_start: usize = 0;
    var seg_starter: ?u21 = null;
    var seg_has_nonstarter = false;
    var idx: usize = 0;
    while (idx <= entries.items.len) : (idx += 1) {
        var finalize = idx == entries.items.len;
        if (!finalize and entries.items[idx].ccc == 0 and idx > seg_start) {
            const next_cp = entries.items[idx].cp;
            if (seg_starter) |starter| {
                if (!seg_has_nonstarter) {
                    if (ud.compose(starter, next_cp)) |composite| {
                        seg_starter = composite;
                    } else {
                        finalize = true;
                    }
                } else {
                    finalize = true;
                }
            } else {
                finalize = true;
            }
            if (finalize) {
                seg_starter = next_cp;
                seg_has_nonstarter = false;
            }
        } else if (!finalize) {
            if (entries.items[idx].ccc == 0) {
                seg_starter = entries.items[idx].cp;
            } else {
                seg_has_nonstarter = true;
            }
        }
        if (finalize and idx > seg_start) {
            const segment = entries.items[seg_start..idx];
            try seg_out.resize(allocator, segment.len);
            const n = processSegment(form, segment, seg_out.items);
            for (seg_out.items[0..n]) |cp| {
                var enc: [4]u8 = undefined;
                const len = utf8.encode(cp, &enc);
                try result.appendSlice(allocator, enc[0..len]);
            }
            seg_start = idx;
            if (idx < entries.items.len) {
                seg_starter = entries.items[idx].cp;
                seg_has_nonstarter = false;
            }
        }
    }
    return result.toOwnedSlice(allocator);
}

/// Normalize `input` to `form`, where the form is selected at
/// runtime. Dispatches to the compile-time-form pipeline.
pub fn normalizeAllocRuntime(
    allocator: Allocator,
    form: Form,
    input: []const u8,
    policy: InvalidUtf8Policy,
) (Error || Allocator.Error)![]u8 {
    return switch (form) {
        .nfc => normalizeAlloc(allocator, .nfc, input, policy),
        .nfd => normalizeAlloc(allocator, .nfd, input, policy),
        .nfkc => if (comptime build_options.enable_nfkc) normalizeAlloc(allocator, .nfkc, input, policy) else error.FormDisabled,
        .nfkd => if (comptime build_options.enable_nfkc) normalizeAlloc(allocator, .nfkd, input, policy) else error.FormDisabled,
    };
}

/// True when starter `next` merges into `segment` instead of
/// starting a new segment: the segment is a lone starter that
/// composes with `next` (Hangul jamo composition, and any
/// composition pair whose second element is a starter).
pub fn canMergeStarter(segment: []const Entry, next: u21) bool {
    if (segment.len != 1) return false;
    if (segment[0].ccc != 0) return false;
    return ud.compose(segment[0].cp, next) != null;
}
