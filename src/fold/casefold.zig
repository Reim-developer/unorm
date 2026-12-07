//! Unicode case folding (CaseFolding.txt): full folding (status
//! C and F mappings) and simple folding (status C and S
//! mappings). Turkic (status T) mappings are not applied.

const std = @import("std");
const Allocator = std.mem.Allocator;
const utf8 = @import("../utf8.zig");
const tables = @import("tables");
const build_options = @import("build_options");

/// Errors reported by case folding operations.
pub const Error = error{
    /// Input is ill-formed UTF-8 and the policy is .strict.
    InvalidUtf8,
    /// write was called after the stream was flushed.
    InvalidState,
};

fn requireEnabled() void {
    if (comptime !build_options.enable_case_folding) {
        @compileError("unorm: case folding used but the package was built with -Dcase-folding=false");
    }
}

/// Maximum length of a full case folding mapping.
pub const max_fold_len = 3;

/// Write the full case folding of `cp` into `buf` and return the
/// slice. Code points without a mapping fold to themselves.
pub fn foldFullCp(cp: u21, buf: *[max_fold_len]u21) []const u21 {
    requireEnabled();
    const entries = &tables.fold_full;
    var lo: usize = 0;
    var hi: usize = entries.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (entries[mid].cp < cp) {
            lo = mid + 1;
        } else if (entries[mid].cp > cp) {
            hi = mid;
        } else {
            const e = entries[mid];
            const seq = tables.fold_full_blob[e.offset..][0..e.len];
            @memcpy(buf[0..seq.len], seq);
            return buf[0..seq.len];
        }
    }
    buf[0] = cp;
    return buf[0..1];
}

/// Simple case folding of `cp` (a single code point).
pub fn foldSimpleCp(cp: u21) u21 {
    requireEnabled();
    const entries = &tables.fold_simple;
    var lo: usize = 0;
    var hi: usize = entries.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (entries[mid].cp < cp) {
            lo = mid + 1;
        } else if (entries[mid].cp > cp) {
            hi = mid;
        } else {
            return entries[mid].folded;
        }
    }
    return cp;
}

/// Fold `input` with full case folding, allocating the result.
/// The caller owns the returned slice.
pub fn foldFullAlloc(
    allocator: Allocator,
    input: []const u8,
    policy: utf8.InvalidUtf8Policy,
) (Error || Allocator.Error)![]u8 {
    return foldAllocImpl(allocator, input, policy, true);
}

/// Fold `input` with simple case folding, allocating the result.
/// The caller owns the returned slice.
pub fn foldSimpleAlloc(
    allocator: Allocator,
    input: []const u8,
    policy: utf8.InvalidUtf8Policy,
) (Error || Allocator.Error)![]u8 {
    return foldAllocImpl(allocator, input, policy, false);
}

fn foldAllocImpl(
    allocator: Allocator,
    input: []const u8,
    policy: utf8.InvalidUtf8Policy,
    full: bool,
) (Error || Allocator.Error)![]u8 {
    requireEnabled();
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(allocator);
    var fold_buf: [max_fold_len]u21 = undefined;
    var i: usize = 0;
    while (i < input.len) {
        switch (utf8.decode(input[i..])) {
            .ok => |ok| {
                const seq: []const u21 = if (full)
                    foldFullCp(ok.cp, &fold_buf)
                else
                    &.{foldSimpleCp(ok.cp)};
                for (seq) |cp| {
                    var enc: [4]u8 = undefined;
                    const len = utf8.encode(cp, &enc);
                    try result.appendSlice(allocator, enc[0..len]);
                }
                i += ok.len;
            },
            .invalid => |subpart| {
                if (policy == .strict) return error.InvalidUtf8;
                try result.appendSlice(allocator, "\xEF\xBF\xBD");
                i += subpart;
            },
            .incomplete => {
                if (policy == .strict) return error.InvalidUtf8;
                try result.appendSlice(allocator, "\xEF\xBF\xBD");
                i = input.len;
            },
        }
    }
    return result.toOwnedSlice(allocator);
}

/// Streaming full case folder. Feed input with `write`, supplying
/// an output buffer; loop while `consumed` is less than the input
/// length. Finish with `flush` until `isFlushed` is true.
pub const CaseFolder = struct {
    utf8_pending: [4]u8 = undefined,
    utf8_pending_len: usize = 0,
    out_pending: [12]u8 = undefined,
    out_pending_len: usize = 0,
    out_pending_pos: usize = 0,
    state: enum { open, flushing, flushed } = .open,
    poisoned: bool = false,

    /// Result of a `write` call.
    pub const WriteResult = struct {
        /// Input bytes consumed.
        consumed: usize,
        /// Output bytes written.
        written: usize,
    };

    /// Create a case folder in its initial state.
    pub fn init() CaseFolder {
        requireEnabled();
        return .{};
    }

    /// Return the case folder to its initial state.
    pub fn reset(self: *CaseFolder) void {
        self.* = .{};
    }

    /// True after `flush` has emitted all remaining output.
    pub fn isFlushed(self: *const CaseFolder) bool {
        return self.state == .flushed;
    }

    fn drainPending(self: *CaseFolder, out: []u8) usize {
        const avail = self.out_pending_len - self.out_pending_pos;
        const n = @min(out.len, avail);
        @memcpy(out[0..n], self.out_pending[self.out_pending_pos..][0..n]);
        self.out_pending_pos += n;
        if (self.out_pending_pos == self.out_pending_len) {
            self.out_pending_pos = 0;
            self.out_pending_len = 0;
        }
        return n;
    }

    fn emitCp(self: *CaseFolder, cp: u21) void {
        var fold_buf: [max_fold_len]u21 = undefined;
        for (foldFullCp(cp, &fold_buf)) |folded| {
            var enc: [4]u8 = undefined;
            const len = utf8.encode(folded, &enc);
            @memcpy(self.out_pending[self.out_pending_len..][0..len], enc[0..len]);
            self.out_pending_len += len;
        }
    }

    fn feedByte(self: *CaseFolder, byte: u8, policy: utf8.InvalidUtf8Policy) Error!void {
        self.utf8_pending[self.utf8_pending_len] = byte;
        self.utf8_pending_len += 1;
        const pending = self.utf8_pending[0..self.utf8_pending_len];
        switch (utf8.decode(pending)) {
            .ok => |ok| {
                self.utf8_pending_len = 0;
                self.emitCp(ok.cp);
            },
            .invalid => |subpart| {
                if (policy == .strict) {
                    self.poisoned = true;
                    return error.InvalidUtf8;
                }
                const rest = pending[subpart..];
                var rest_buf: [4]u8 = undefined;
                @memcpy(rest_buf[0..rest.len], rest);
                const rest_len = rest.len;
                self.utf8_pending_len = 0;
                self.emitCp(0xFFFD);
                for (rest_buf[0..rest_len]) |b| try self.feedByte(b, policy);
            },
            .incomplete => {},
        }
    }

    /// Consume input bytes and produce folded output.
    pub fn write(
        self: *CaseFolder,
        input: []const u8,
        out: []u8,
        policy: utf8.InvalidUtf8Policy,
    ) Error!WriteResult {
        if (self.poisoned) return error.InvalidState;
        if (self.state != .open) return error.InvalidState;
        var written = self.drainPending(out);
        var consumed: usize = 0;
        while (consumed < input.len) {
            if (self.out_pending_len > 0) break;
            try self.feedByte(input[consumed], policy);
            consumed += 1;
            written += self.drainPending(out[written..]);
        }
        return .{ .consumed = consumed, .written = written };
    }

    /// Emit all remaining output. Call repeatedly until it
    /// returns 0 and `isFlushed` is true.
    pub fn flush(self: *CaseFolder, out: []u8, policy: utf8.InvalidUtf8Policy) Error!usize {
        if (self.poisoned) return error.InvalidState;
        if (self.state == .flushed) return 0;
        if (self.state == .open) {
            self.state = .flushing;
            if (self.utf8_pending_len > 0) {
                if (policy == .strict) {
                    self.poisoned = true;
                    return error.InvalidUtf8;
                }
                self.utf8_pending_len = 0;
                self.emitCp(0xFFFD);
            }
        }
        const written = self.drainPending(out);
        if (self.out_pending_len == 0) self.state = .flushed;
        return written;
    }
};

test "case folding mappings" {
    const t = std.testing;
    var buf: [max_fold_len]u21 = undefined;
    try t.expectEqualSlices(u21, &.{ 's', 's' }, foldFullCp(0x00DF, &buf)); // ß -> ss
    try t.expectEqualSlices(u21, &.{0x03C3}, foldFullCp(0x03A3, &buf)); // Σ -> σ
    try t.expectEqualSlices(u21, &.{0x03C3}, foldFullCp(0x03C2, &buf)); // ς -> σ
    try t.expectEqual(@as(u21, 0x00DF), foldSimpleCp(0x00DF)); // ß simple-folds to itself
    try t.expectEqual(@as(u21, 'a'), foldSimpleCp('A'));
    try t.expectEqual(@as(u21, 'k'), foldSimpleCp(0x212A)); // Kelvin sign: common mapping
    try t.expectEqualSlices(u21, &.{'k'}, foldFullCp(0x212A, &buf));
}
