//! Unicode normalization (UAX #15): one-shot normalization,
//! streaming normalization with bounded state, and exact
//! normalizedness checking.
//!
//! The streaming normalizer processes input in arbitrary chunks.
//! Its internal state is one segment (a starter and its following
//! non-starters, after decomposition) plus a bounded output queue;
//! canonical reordering and composition are applied when a segment
//! is complete, so output is identical for every chunking of the
//! same input.

const std = @import("std");
const Allocator = std.mem.Allocator;
const utf8 = @import("utf8.zig");
const ud = @import("unicode_data.zig");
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
};

const Entry = struct { cp: u21, ccc: u8 };

fn entryLessThan(_: void, a: Entry, b: Entry) bool {
    return a.ccc < b.ccc;
}

/// Apply canonical ordering and (for composed forms) composition
/// to one segment in place, writing the resulting code points to
/// `out`. A segment is a starter followed by non-starters, or a
/// leading run of non-starters. Returns the output count.
fn processSegment(form: Form, segment: []Entry, out: []u21) usize {
    // Canonical ordering: stable sort of the non-starter run.
    // segment[0] may be a starter (ccc 0) or a non-starter (leading
    // run). Sort entries after any leading starter; a leading run
    // sorts as a whole.
    const run_start: usize = if (segment.len > 0 and segment[0].ccc == 0) 1 else 0;
    std.sort.block(Entry, segment[run_start..], {}, entryLessThan);

    if (!form.isComposed()) {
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

/// True when starter `next` merges into `segment` instead of
/// starting a new segment: the segment is a lone starter that
/// composes with `next` (Hangul jamo composition, and any
/// composition pair whose second element is a starter).
fn canMergeStarter(segment: []const Entry, next: u21) bool {
    if (segment.len != 1) return false;
    if (segment[0].ccc != 0) return false;
    return ud.compose(segment[0].cp, next) != null;
}

/// Options for the streaming normalizer.
pub const NormalizerOptions = struct {
    /// Maximum number of decomposed code points held in one
    /// segment. Longer segments report error.SegmentTooLong.
    max_segment_cps: usize = 256,
    /// Policy for ill-formed UTF-8 input.
    invalid_utf8: InvalidUtf8Policy = .strict,
};

/// Streaming normalizer for one normalization form.
///
/// Feed input with `write`, supplying an output buffer; loop
/// while `consumed` is less than the input length. Finish with
/// `flush` until it returns 0 and `isFlushed` is true. After any
/// error the stream is poisoned; call `reset` to reuse it.
pub fn Normalizer(comptime form: Form, comptime opts: NormalizerOptions) type {
    if (comptime form.isCompatibility() and !build_options.enable_nfkc) {
        @compileError("unorm: NFKC/NFKD used but the package was built with -Dnfkc=false");
    }
    const cap = opts.max_segment_cps;
    return struct {
        const Self = @This();

        segment: [cap]Entry = undefined,
        segment_len: usize = 0,
        out_queue: [cap * 4 + 4]u8 = undefined,
        out_start: usize = 0,
        out_len: usize = 0,
        utf8_pending: [4]u8 = undefined,
        utf8_pending_len: usize = 0,
        state: enum { open, flushing, flushed } = .open,
        poisoned: bool = false,

        /// Result of a `write` call.
        pub const WriteResult = struct {
            /// Input bytes consumed.
            consumed: usize,
            /// Output bytes written.
            written: usize,
        };

        /// Create a normalizer in its initial state.
        pub fn init() Self {
            return .{};
        }

        /// Return the normalizer to its initial state.
        pub fn reset(self: *Self) void {
            self.* = .{};
        }

        /// True after `flush` has emitted all remaining output.
        pub fn isFlushed(self: *const Self) bool {
            return self.state == .flushed;
        }

        fn drainQueue(self: *Self, out: []u8) usize {
            const n = @min(out.len, self.out_len);
            @memcpy(out[0..n], self.out_queue[self.out_start..][0..n]);
            self.out_start += n;
            self.out_len -= n;
            if (self.out_len == 0) self.out_start = 0;
            return n;
        }

        fn finalizeSegment(self: *Self) void {
            if (self.segment_len == 0) return;
            var cps: [cap]u21 = undefined;
            const n = processSegment(form, self.segment[0..self.segment_len], &cps);
            self.segment_len = 0;
            // Compact the queue before appending; the queue holds at
            // most one segment of output by construction.
            if (self.out_start > 0) {
                std.mem.copyForwards(u8, &self.out_queue, self.out_queue[self.out_start..][0..self.out_len]);
                self.out_start = 0;
            }
            for (cps[0..n]) |cp| {
                var enc: [4]u8 = undefined;
                const len = utf8.encode(cp, &enc);
                @memcpy(self.out_queue[self.out_len..][0..len], enc[0..len]);
                self.out_len += len;
            }
        }

        fn feedCp(self: *Self, cp: u21) Error!void {
            var decomp_buf: [ud.max_decomp_len]u21 = undefined;
            for (ud.decompose(form, cp, &decomp_buf)) |sub| {
                const sub_ccc = ud.ccc(sub);
                if (sub_ccc == 0 and self.segment_len > 0) {
                    if (comptime form.isComposed()) {
                        if (canMergeStarter(self.segment[0..self.segment_len], sub)) {
                            self.segment[0].cp = ud.compose(self.segment[0].cp, sub).?;
                            continue;
                        }
                    }
                    self.finalizeSegment();
                }
                if (self.segment_len == cap) {
                    self.poisoned = true;
                    return error.SegmentTooLong;
                }
                self.segment[self.segment_len] = .{ .cp = sub, .ccc = sub_ccc };
                self.segment_len += 1;
            }
        }

        fn feedByte(self: *Self, byte: u8) Error!void {
            self.utf8_pending[self.utf8_pending_len] = byte;
            self.utf8_pending_len += 1;
            const pending = self.utf8_pending[0..self.utf8_pending_len];
            switch (utf8.decode(pending)) {
                .ok => |ok| {
                    self.utf8_pending_len = 0;
                    try self.feedCp(ok.cp);
                },
                .invalid => |subpart| {
                    if (opts.invalid_utf8 == .strict) {
                        self.poisoned = true;
                        return error.InvalidUtf8;
                    }
                    // Consume the maximal subpart as one replacement;
                    // retain any remaining bytes for re-decoding.
                    const rest = pending[subpart..];
                    var rest_buf: [4]u8 = undefined;
                    @memcpy(rest_buf[0..rest.len], rest);
                    const rest_len = rest.len;
                    self.utf8_pending_len = 0;
                    try self.feedCp(0xFFFD);
                    for (rest_buf[0..rest_len]) |b| try self.feedByte(b);
                },
                .incomplete => {},
            }
        }

        /// Consume input bytes and produce normalized output.
        /// `out` must be non-empty when input remains.
        pub fn write(self: *Self, input: []const u8, out: []u8) Error!WriteResult {
            if (self.poisoned) return error.InvalidState;
            if (self.state != .open) return error.InvalidState;
            var written = self.drainQueue(out);
            var consumed: usize = 0;
            while (consumed < input.len) {
                if (self.out_len > 0) break; // output buffer full
                try self.feedByte(input[consumed]);
                consumed += 1;
                written += self.drainQueue(out[written..]);
            }
            return .{ .consumed = consumed, .written = written };
        }

        /// Emit all remaining output. Call repeatedly until it
        /// returns 0 and `isFlushed` is true.
        pub fn flush(self: *Self, out: []u8) Error!usize {
            if (self.poisoned) return error.InvalidState;
            if (self.state == .flushed) return 0;
            if (self.state == .open) {
                self.state = .flushing;
                if (self.utf8_pending_len > 0) {
                    if (opts.invalid_utf8 == .strict) {
                        self.poisoned = true;
                        return error.InvalidUtf8;
                    }
                    self.utf8_pending_len = 0;
                    try self.feedCp(0xFFFD);
                }
                self.finalizeSegment();
            }
            const written = self.drainQueue(out);
            if (self.out_len == 0) self.state = .flushed;
            return written;
        }
    };
}

/// Convenience: normalize `input` through a streaming normalizer
/// into `out`, returning the total bytes written. Fails when `out`
/// is too small.
pub fn normalizeInto(
    comptime form: Form,
    input: []const u8,
    out: []u8,
    policy: InvalidUtf8Policy,
) (Error || error{NoSpaceLeft})!usize {
    // The streaming normalizer takes its policy at compile time;
    // dispatch on the runtime policy value.
    return switch (policy) {
        .strict => normalizeIntoImpl(form, input, out, .strict),
        .replace => normalizeIntoImpl(form, input, out, .replace),
    };
}

fn normalizeIntoImpl(
    comptime form: Form,
    input: []const u8,
    out: []u8,
    comptime policy: InvalidUtf8Policy,
) (Error || error{NoSpaceLeft})!usize {
    var norm = Normalizer(form, .{ .invalid_utf8 = policy }).init();
    var written: usize = 0;
    var consumed: usize = 0;
    while (consumed < input.len) {
        if (written >= out.len) return error.NoSpaceLeft;
        const r = try norm.write(input[consumed..], out[written..]);
        consumed += r.consumed;
        written += r.written;
        if (r.consumed == 0 and r.written == 0) return error.NoSpaceLeft;
    }
    while (!norm.isFlushed()) {
        if (written >= out.len) return error.NoSpaceLeft;
        written += try norm.flush(out[written..]);
    }
    return written;
}

/// Returns true when `input` is in normalization form `form`.
/// Ill-formed UTF-8 input returns false. Exact for all inputs:
/// a quick-check scan decides most inputs, and inputs containing
/// quick-check "maybe" code points are decided by an exact
/// segment comparison.
pub fn isNormalized(comptime form: Form, input: []const u8) bool {
    if (comptime form.isCompatibility() and !build_options.enable_nfkc) {
        @compileError("unorm: NFKC/NFKD used but the package was built with -Dnfkc=false");
    }
    var i: usize = 0;
    var last_ccc: u8 = 0;
    var saw_maybe = false;
    while (i < input.len) {
        const ok = switch (utf8.decode(input[i..])) {
            .ok => |ok| ok,
            else => return false,
        };
        switch (ud.quickCheck(form, ok.cp)) {
            .no => return false,
            .maybe => saw_maybe = true,
            .yes => {},
        }
        const c = ud.ccc(ok.cp);
        if (c != 0 and c < last_ccc) return false;
        last_ccc = c;
        i += ok.len;
    }
    if (!saw_maybe) return true;
    return isNormalizedExact(form, input);
}

/// Exact normalizedness check by segment comparison in
/// decomposed space. Allocation free; re-scans each segment's
/// decomposed form. Segments are delimited over decomposed code
/// points, because decomposition can produce starters that
/// compose across input code point boundaries.
fn isNormalizedExact(form: Form, input: []const u8) bool {
    // First pass: segment boundaries as decomposed index ranges.
    var byte_cursor: usize = 0;
    var seg_start: usize = 0;
    var seg_starter: ?u21 = null;
    var seg_has_nonstarter = false;
    var index: usize = 0;
    var byte_pos: usize = 0;
    var decomp_buf: [ud.max_decomp_len]u21 = undefined;
    while (byte_pos < input.len) {
        const ok = utf8.decode(input[byte_pos..]).ok;
        byte_pos += ok.len;
        for (ud.decompose(form, ok.cp, &decomp_buf)) |sub| {
            if (ud.ccc(sub) == 0 and index > seg_start) {
                var merged = false;
                if (seg_starter) |starter| {
                    if (!seg_has_nonstarter) {
                        if (ud.compose(starter, sub)) |composite| {
                            seg_starter = composite;
                            merged = true;
                        }
                    }
                }
                if (!merged) {
                    if (!segmentCompare(form, input, seg_start, index, &byte_cursor)) return false;
                    seg_start = index;
                    seg_starter = sub;
                    seg_has_nonstarter = false;
                }
            } else if (ud.ccc(sub) == 0) {
                seg_starter = sub;
            } else {
                seg_has_nonstarter = true;
            }
            index += 1;
        }
    }
    if (seg_start < index) {
        if (!segmentCompare(form, input, seg_start, index, &byte_cursor)) return false;
    }
    return byte_cursor == input.len;
}

/// Compare the normalized form of decomposed segment
/// [d_start, d_end) against input bytes at `byte_cursor`,
/// advancing the cursor past the matched bytes.
fn segmentCompare(form: Form, input: []const u8, d_start: usize, d_end: usize, byte_cursor: *usize) bool {
    var gen = SegmentNormalizer.init(form, input, d_start, d_end);
    while (gen.next()) |cp| {
        var enc: [4]u8 = undefined;
        const len = utf8.encode(cp, &enc);
        if (byte_cursor.* + len > input.len) return false;
        if (!std.mem.eql(u8, input[byte_cursor.*..][0..len], enc[0..len])) return false;
        byte_cursor.* += len;
    }
    return true;
}

/// Iterator over the decomposed code points of a segment, with
/// restart. Decomposition is recomputed on each pass.
const VirtualSeq = struct {
    form: Form,
    bytes: []const u8,
    byte_pos: usize = 0,
    decomp: [ud.max_decomp_len]u21 = undefined,
    decomp_len: usize = 0,
    decomp_pos: usize = 0,
    index: usize = 0,

    fn next(self: *VirtualSeq) ?u21 {
        if (self.decomp_pos >= self.decomp_len) {
            if (self.byte_pos >= self.bytes.len) return null;
            const ok = utf8.decode(self.bytes[self.byte_pos..]).ok;
            self.byte_pos += ok.len;
            const seq = ud.decompose(self.form, ok.cp, &self.decomp);
            self.decomp_len = seq.len;
            self.decomp_pos = 0;
        }
        const cp = self.decomp[self.decomp_pos];
        self.decomp_pos += 1;
        self.index += 1;
        return cp;
    }

    fn restart(self: *VirtualSeq) void {
        self.byte_pos = 0;
        self.decomp_len = 0;
        self.decomp_pos = 0;
        self.index = 0;
    }

    fn count(self: *VirtualSeq) usize {
        self.restart();
        var n: usize = 0;
        while (self.next()) |_| n += 1;
        return n;
    }
};

/// Normalized-form generator for one segment: yields the code
/// points of the segment's normalization one at a time, without
/// materializing it. Sub-segments (starter plus non-starter run)
/// are generated by level-selection over the run.
const SegmentNormalizer = struct {
    form: Form,
    vs: VirtualSeq,
    d_start: usize,
    total: usize,
    // Current sub-segment: virtual index range [sub_start, sub_end).
    sub_start: usize = 0,
    sub_end: usize = 0,
    sub_run_start: usize = 0,
    sub_starter: ?u21 = null,
    // Generation phase within a sub-segment.
    phase: enum { starter, survivors, done } = .done,
    final_starter: u21 = 0,
    // Survivor generation state: level selection cursor.
    level: u16 = 0,
    scan_index: usize = 0,
    sim_starter: u21 = 0,
    sim_last_ccc: u8 = 0,
    sim_started: bool = false,

    fn init(form: Form, input: []const u8, d_start: usize, d_end: usize) SegmentNormalizer {
        const vs = VirtualSeq{ .form = form, .bytes = input };
        var self = SegmentNormalizer{ .form = form, .vs = vs, .d_start = d_start, .total = d_end - d_start };
        self.loadSubSegment(0);
        return self;
    }

    fn cpAt(self: *SegmentNormalizer, index: usize) u21 {
        self.vs.restart();
        var i: usize = 0;
        while (self.vs.next()) |cp| : (i += 1) {
            if (i == self.d_start + index) return cp;
        }
        unreachable;
    }

    fn loadSubSegment(self: *SegmentNormalizer, start: usize) void {
        if (start >= self.total) {
            self.phase = .done;
            return;
        }
        self.sub_start = start;
        self.vs.restart();
        var i: usize = 0;
        var starter: ?u21 = null;
        var end = self.total;
        while (self.vs.next()) |cp| : (i += 1) {
            if (i < self.d_start + start) continue;
            const local = i - self.d_start;
            if (local == start) {
                if (ud.ccc(cp) == 0) starter = cp;
                continue;
            }
            if (ud.ccc(cp) == 0) {
                end = local;
                break;
            }
        }
        self.sub_end = end;
        self.sub_starter = starter;
        self.sub_run_start = if (starter != null) start + 1 else start;
        // Merge with following sub-segments while this sub-segment
        // has an empty run and its starter composes with the next
        // starter (Hangul jamo composition).
        while (self.sub_starter != null and self.sub_run_start == self.sub_end and self.sub_end < self.total) {
            const next_starter = self.cpAt(self.sub_end);
            if (ud.ccc(next_starter) != 0) break;
            const composite = ud.compose(self.sub_starter.?, next_starter) orelse break;
            self.sub_starter = composite;
            self.sub_run_start = self.sub_end + 1;
            // Extend sub_end over the next starter's run.
            var j = self.sub_end + 1;
            while (j < self.total and ud.ccc(self.cpAt(j)) != 0) j += 1;
            self.sub_end = j;
        }
        if (self.form.isComposed() and self.sub_starter != null) {
            self.final_starter = self.computeFinalStarter();
            self.phase = .starter;
        } else if (self.sub_starter != null) {
            self.final_starter = self.sub_starter.?;
            self.phase = .starter;
        } else {
            self.phase = .survivors;
        }
        self.level = 0;
        self.scan_index = self.runStart();
        self.sim_started = false;
    }

    fn runStart(self: *const SegmentNormalizer) usize {
        return self.sub_run_start;
    }

    /// Iterate the run's code points in canonical order (stable
    /// sort by ccc) via level selection. `cursor` holds the scan
    /// position; returns null at the end of the run.
    fn sortedRunNext(self: *SegmentNormalizer, level: *u16, cursor: *usize) ?u21 {
        while (level.* <= 255) {
            var i = cursor.*;
            while (i < self.sub_end) : (i += 1) {
                const cp = self.cpAt(i);
                if (ud.ccc(cp) == level.*) {
                    cursor.* = i + 1;
                    return cp;
                }
            }
            level.* += 1;
            cursor.* = self.runStart();
        }
        return null;
    }

    fn computeFinalStarter(self: *SegmentNormalizer) u21 {
        var starter = self.sub_starter.?;
        var last_ccc: u8 = 0;
        var level: u16 = 0;
        var cursor: usize = self.runStart();
        while (self.sortedRunNext(&level, &cursor)) |cp| {
            const c = ud.ccc(cp);
            if (last_ccc < c or last_ccc == 0) {
                if (ud.compose(starter, cp)) |composite| {
                    starter = composite;
                    continue;
                }
            }
            last_ccc = c;
        }
        return starter;
    }

    fn next(self: *SegmentNormalizer) ?u21 {
        while (true) {
            switch (self.phase) {
                .done => return null,
                .starter => {
                    self.phase = .survivors;
                    self.level = 0;
                    self.scan_index = self.runStart();
                    self.sim_starter = self.sub_starter.?;
                    self.sim_last_ccc = 0;
                    self.sim_started = true;
                    return self.final_starter;
                },
                .survivors => {
                    const cp = self.sortedRunNext(&self.level, &self.scan_index) orelse {
                        self.loadSubSegment(self.sub_end);
                        continue;
                    };
                    if (self.form.isComposed() and self.sub_starter != null) {
                        const c = ud.ccc(cp);
                        if (self.sim_last_ccc < c or self.sim_last_ccc == 0) {
                            if (ud.compose(self.sim_starter, cp)) |composite| {
                                self.sim_starter = composite;
                                continue;
                            }
                        }
                        self.sim_last_ccc = c;
                    }
                    return cp;
                },
            }
        }
    }
};
