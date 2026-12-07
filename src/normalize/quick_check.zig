//! Normalizedness checking (UAX #15): quick-check scan with an
//! exact fallback for inputs containing quick-check "maybe" code
//! points.

const std = @import("std");
const utf8 = @import("../utf8.zig");
const ud = @import("../tables/unicode_data.zig");
const core = @import("normalize.zig");
const build_options = @import("build_options");

const Form = core.Form;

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
        // ASCII bytes are quick-check yes with ccc 0; skip
        // eight at a time.
        if (i + 8 <= input.len) {
            const w = std.mem.readInt(u64, input[i..][0..8], .little);
            if (w & 0x8080808080808080 == 0) {
                last_ccc = 0;
                i += 8;
                continue;
            }
        }
        const ok = switch (utf8.decode(input[i..])) {
            .ok => |ok| ok,
            else => return false,
        };
        if (ok.cp < 0x80) {
            last_ccc = 0;
            i += 1;
            continue;
        }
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

/// Returns true when `input` is in normalization form `form`,
/// where the form is selected at runtime. Dispatches to the
/// compile-time-form check. A compatibility form selected
/// when the package was built with -Dnfkc=false returns
/// false.
pub fn isNormalizedRuntime(form: Form, input: []const u8) bool {
    return switch (form) {
        .nfc => isNormalized(.nfc, input),
        .nfd => isNormalized(.nfd, input),
        .nfkc => if (comptime build_options.enable_nfkc) isNormalized(.nfkc, input) else false,
        .nfkd => if (comptime build_options.enable_nfkc) isNormalized(.nfkd, input) else false,
    };
}

/// Exact normalizedness check by segment comparison in
/// decomposed space. Segments are delimited over decomposed
/// code points, because decomposition can produce starters
/// that compose across input code point boundaries. Short
/// segments are materialized and processed directly; longer
/// segments fall back to the allocation-free generator.
fn isNormalizedExact(comptime form: Form, input: []const u8) bool {
    const Entry = core.Entry;
    var entries: [256]Entry = undefined;
    var seg_len: usize = 0;
    var seg_sub_count: usize = 0;
    var seg_d_start: usize = 0;
    var sub_index: usize = 0;
    var overflow = false;
    var seg_starter: ?u21 = null;
    var seg_has_nonstarter = false;
    var byte_cursor: usize = 0;
    var byte_pos: usize = 0;
    var decomp_buf: [ud.max_decomp_len]u21 = undefined;
    while (byte_pos < input.len) {
        const ok = utf8.decode(input[byte_pos..]).ok;
        byte_pos += ok.len;
        for (ud.decompose(form, ok.cp, &decomp_buf)) |sub| {
            const sub_ccc = ud.ccc(sub);
            if (sub_ccc == 0 and seg_sub_count > 0) {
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
                    if (!compareSegment(form, input, entries[0..seg_len], seg_d_start, seg_sub_count, overflow, &byte_cursor)) return false;
                    seg_len = 0;
                    seg_sub_count = 0;
                    seg_d_start = sub_index;
                    overflow = false;
                    seg_starter = sub;
                    seg_has_nonstarter = false;
                }
            } else if (sub_ccc == 0) {
                seg_starter = sub;
            } else {
                seg_has_nonstarter = true;
            }
            if (seg_len < entries.len) {
                entries[seg_len] = .{ .cp = sub, .ccc = sub_ccc };
                seg_len += 1;
            } else {
                overflow = true;
            }
            seg_sub_count += 1;
            sub_index += 1;
        }
    }
    if (seg_sub_count > 0) {
        if (!compareSegment(form, input, entries[0..seg_len], seg_d_start, seg_sub_count, overflow, &byte_cursor)) return false;
    }
    return byte_cursor == input.len;
}

/// Compare the normalized form of one segment against input
/// bytes at `byte_cursor`, advancing the cursor past the
/// matched bytes.
fn compareSegment(
    comptime form: Form,
    input: []const u8,
    entries: []core.Entry,
    d_start: usize,
    sub_count: usize,
    overflow: bool,
    byte_cursor: *usize,
) bool {
    if (!overflow) {
        var out: [256]u21 = undefined;
        const n = core.processSegment(form, entries, &out);
        for (out[0..n]) |cp| {
            if (!matchCp(input, cp, byte_cursor)) return false;
        }
        return true;
    }
    var gen = SegmentNormalizer(form).init(input, d_start, d_start + sub_count);
    while (gen.next()) |cp| {
        if (!matchCp(input, cp, byte_cursor)) return false;
    }
    return true;
}

fn matchCp(input: []const u8, cp: u21, byte_cursor: *usize) bool {
    var enc: [4]u8 = undefined;
    const len = utf8.encode(cp, &enc);
    if (byte_cursor.* + len > input.len) return false;
    if (!std.mem.eql(u8, input[byte_cursor.*..][0..len], enc[0..len])) return false;
    byte_cursor.* += len;
    return true;
}

/// Iterator over the decomposed code points of a segment, with
/// restart. Decomposition is recomputed on each pass.
fn VirtualSeq(comptime form: Form) type {
    return struct {
        bytes: []const u8,
        byte_pos: usize = 0,
        decomp: [ud.max_decomp_len]u21 = undefined,
        decomp_len: usize = 0,
        decomp_pos: usize = 0,
        index: usize = 0,

        fn next(self: *@This()) ?u21 {
            if (self.decomp_pos >= self.decomp_len) {
                if (self.byte_pos >= self.bytes.len) return null;
                const ok = utf8.decode(self.bytes[self.byte_pos..]).ok;
                self.byte_pos += ok.len;
                const seq = ud.decompose(form, ok.cp, &self.decomp);
                self.decomp_len = seq.len;
                self.decomp_pos = 0;
            }
            const cp = self.decomp[self.decomp_pos];
            self.decomp_pos += 1;
            self.index += 1;
            return cp;
        }

        fn restart(self: *@This()) void {
            self.byte_pos = 0;
            self.decomp_len = 0;
            self.decomp_pos = 0;
            self.index = 0;
        }

        fn count(self: *@This()) usize {
            self.restart();
            var n: usize = 0;
            while (self.next()) |_| n += 1;
            return n;
        }
    };
}

/// Normalized-form generator for one segment: yields the code
/// points of the segment's normalization one at a time, without
/// materializing it. Sub-segments (starter plus non-starter run)
/// are generated by level-selection over the run.
fn SegmentNormalizer(comptime form: Form) type {
    return struct {
        vs: VirtualSeq(form),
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

        fn init(input: []const u8, d_start: usize, d_end: usize) @This() {
            const vs = VirtualSeq(form){ .bytes = input };
            var self = @This(){ .vs = vs, .d_start = d_start, .total = d_end - d_start };
            self.loadSubSegment(0);
            return self;
        }

        fn cpAt(self: *@This(), index: usize) u21 {
            self.vs.restart();
            var i: usize = 0;
            while (self.vs.next()) |cp| : (i += 1) {
                if (i == self.d_start + index) return cp;
            }
            unreachable;
        }

        fn loadSubSegment(self: *@This(), start: usize) void {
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
            if (form.isComposed() and self.sub_starter != null) {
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

        fn runStart(self: *const @This()) usize {
            return self.sub_run_start;
        }

        /// Iterate the run's code points in canonical order (stable
        /// sort by ccc) via level selection. `cursor` holds the scan
        /// position; returns null at the end of the run.
        fn sortedRunNext(self: *@This(), level: *u16, cursor: *usize) ?u21 {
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

        fn computeFinalStarter(self: *@This()) u21 {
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

        fn next(self: *@This()) ?u21 {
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
                        if (form.isComposed() and self.sub_starter != null) {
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
}
