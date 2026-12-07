//! Streaming normalization (UAX #15) with bounded state.
//!
//! The streaming normalizer processes input in arbitrary chunks.
//! Its internal state is one segment (a starter and its following
//! non-starters, after decomposition) plus a bounded output queue;
//! canonical reordering and composition are applied when a segment
//! is complete, so output is identical for every chunking of the
//! same input.

const std = @import("std");
const utf8 = @import("../utf8.zig");
const ud = @import("../tables/unicode_data.zig");
const core = @import("normalize.zig");
const build_options = @import("build_options");

const Form = core.Form;
const InvalidUtf8Policy = core.InvalidUtf8Policy;
const Error = core.Error;
const Entry = core.Entry;
const processSegment = core.processSegment;
const canMergeStarter = core.canMergeStarter;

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
                // ASCII fast path: with no open segment and no
                // partial sequence, an ASCII run normalizes to
                // itself. Copy all but the last byte; the last
                // byte opens a segment so following
                // non-starters can compose with it.
                if (self.segment_len == 0 and self.utf8_pending_len == 0 and
                    input[consumed] < 0x80 and written < out.len)
                {
                    const run_end = utf8.asciiRunEnd(input, consumed);
                    const bulk = run_end - 1 - consumed;
                    const n = @min(bulk, out.len - written);
                    @memcpy(out[written..][0..n], input[consumed..][0..n]);
                    written += n;
                    consumed += n;
                    if (n == bulk) {
                        try self.feedByte(input[consumed]);
                        consumed += 1;
                        written += self.drainQueue(out[written..]);
                    }
                    continue;
                }
                try self.feedByte(input[consumed]);
                consumed += 1;
                written += self.drainQueue(out[written..]);
            }
            return .{ .consumed = consumed, .written = written };
        }

        /// A `std.Io.Writer` adapter: bytes written to the
        /// adapter are normalized and forwarded to a sink
        /// writer. `flush` on the adapter forwards completed
        /// segments and flushes the sink without ending the
        /// stream; `finish` ends the stream (the final
        /// segment is emitted and the sink flushed). A
        /// normalization failure surfaces as
        /// error.WriteFailed with the specific error in
        /// `writer_error`; sink failures surface as
        /// error.WriteFailed with `writer_error` null.
        pub const Writer = struct {
            interface: std.Io.Writer,
            norm: *Self,
            sink: *std.Io.Writer,
            /// The normalization error behind a WriteFailed,
            /// when the failure came from normalization.
            writer_error: ?Error = null,
            scratch: [1024]u8 = undefined,

            const vtable: std.Io.Writer.VTable = .{
                .drain = drain,
                .flush = flushWriter,
            };

            /// End the stream: emit the final segment to the
            /// sink and flush the sink. Writing after `finish`
            /// fails with error.WriteFailed.
            pub fn finish(self: *Writer) std.Io.Writer.Error!void {
                // Flush buffered input through the normalizer
                // first (drain with empty data).
                _ = try drain(&self.interface, &.{""}, 1);
                while (!self.norm.isFlushed()) {
                    const n = self.norm.flush(&self.scratch) catch |err| {
                        self.writer_error = err;
                        return error.WriteFailed;
                    };
                    if (n > 0) try self.sink.writeAll(self.scratch[0..n]);
                }
                try self.sink.flush();
            }

            fn pump(self: *Writer, bytes: []const u8) std.Io.Writer.Error!void {
                var consumed: usize = 0;
                while (consumed < bytes.len) {
                    const r = self.norm.write(bytes[consumed..], &self.scratch) catch |err| {
                        self.writer_error = err;
                        return error.WriteFailed;
                    };
                    consumed += r.consumed;
                    if (r.written > 0)
                        try self.sink.writeAll(self.scratch[0..r.written]);
                    std.debug.assert(r.consumed > 0 or r.written > 0);
                }
            }

            fn drainQueued(self: *Writer) std.Io.Writer.Error!void {
                while (true) {
                    const r = self.norm.write("", &self.scratch) catch |err| {
                        self.writer_error = err;
                        return error.WriteFailed;
                    };
                    if (r.written == 0) break;
                    try self.sink.writeAll(self.scratch[0..r.written]);
                }
            }

            fn drain(
                w: *std.Io.Writer,
                data: []const []const u8,
                splat: usize,
            ) std.Io.Writer.Error!usize {
                const self: *Writer = @fieldParentPtr("interface", w);
                const buffered = w.buffer[0..w.end];
                w.end = 0;
                try self.pump(buffered);
                var consumed: usize = 0;
                for (data[0 .. data.len - 1]) |slice| {
                    try self.pump(slice);
                    consumed += slice.len;
                }
                if (splat > 0) {
                    const last = data[data.len - 1];
                    for (0..splat) |_| try self.pump(last);
                    consumed += last.len * splat;
                }
                return consumed;
            }

            fn flushWriter(w: *std.Io.Writer) std.Io.Writer.Error!void {
                const self: *Writer = @fieldParentPtr("interface", w);
                _ = try drain(w, &.{""}, 1);
                try self.drainQueued();
                try self.sink.flush();
            }
        };

        /// Create a `std.Io.Writer` adapter forwarding
        /// normalized output to `sink`. `buffer` is the
        /// adapter's write buffer. The adapter borrows this
        /// normalizer; call `finish` on the adapter to end
        /// the stream.
        pub fn writer(self: *Self, sink: *std.Io.Writer, buffer: []u8) Writer {
            return .{
                .interface = .{ .vtable = &Writer.vtable, .buffer = buffer },
                .norm = self,
                .sink = sink,
            };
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

/// Normalize `input` to `form` into `out`, where the form is
/// selected at runtime. Dispatches to the compile-time-form
/// pipeline.
pub fn normalizeIntoRuntime(
    form: Form,
    input: []const u8,
    out: []u8,
    policy: InvalidUtf8Policy,
) (Error || error{NoSpaceLeft})!usize {
    return switch (form) {
        .nfc => normalizeInto(.nfc, input, out, policy),
        .nfd => normalizeInto(.nfd, input, out, policy),
        .nfkc => if (comptime build_options.enable_nfkc) normalizeInto(.nfkc, input, out, policy) else error.FormDisabled,
        .nfkd => if (comptime build_options.enable_nfkc) normalizeInto(.nfkd, input, out, policy) else error.FormDisabled,
    };
}

test "writer adapter equals one-shot" {
    const t = std.testing;
    const inputs = [_][]const u8{
        "Hello, world!",
        "e\u{0301}cole \u{00C5}ngstr\u{00F6}m \u{AC01}\u{1100}\u{1161}",
        "\u{1F600} flags \u{1F1E6}\u{1F1E7}",
        "",
    };
    for (inputs) |input| {
        const expected = try core.normalizeAlloc(t.allocator, .nfc, input, .strict);
        defer t.allocator.free(expected);
        for ([_]usize{ 1, 3, 16, 256 }) |buf_len| {
            var sink_buf: [4096]u8 = undefined;
            var sink = std.Io.Writer.fixed(&sink_buf);
            var norm = Normalizer(.nfc, .{}).init();
            var wbuf: [256]u8 = undefined;
            var w = norm.writer(&sink, wbuf[0..buf_len]);
            try w.interface.writeAll(input);
            try w.interface.flush();
            try w.finish();
            try t.expectEqualStrings(expected, sink.buffered());
        }
    }
}

test "writer adapter surfaces normalization errors" {
    const t = std.testing;
    var sink_buf: [256]u8 = undefined;
    var sink = std.Io.Writer.fixed(&sink_buf);
    var norm = Normalizer(.nfc, .{}).init();
    var wbuf: [16]u8 = undefined;
    var w = norm.writer(&sink, &wbuf);
    try w.interface.writeAll("ok\xFF");
    try t.expectError(error.WriteFailed, w.interface.flush());
    try t.expectEqual(@as(?Error, error.InvalidUtf8), w.writer_error);
}
