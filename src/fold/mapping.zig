//! Generic one-to-many code point mapping engine.
//!
//! A mapping engine transforms code points to code point
//! sequences, possibly with bounded context state (for example
//! the Greek final-sigma rule). Engines supply:
//!
//! - `State` and `initState`: the context state type and its
//!   initial value,
//! - `max_out`: the maximum number of code points one
//!   `feedCp` call can emit,
//! - `feedCp(state, cp, out)`: map one code point, writing the
//!   emitted sequence into `out` (length `max_out`) and
//!   returning it; may hold code points in the state instead of
//!   emitting them,
//! - `finish(state, out)`: emit any held code points at end of
//!   input,
//! - optionally `requireEnabled()`: a compile-time feature
//!   gate invoked by the drivers.
//!
//! The drivers own UTF-8 decoding, the ill-formed input
//! policy, output encoding, and (for streaming) chunk
//! handling, so every mapping shares identical input handling.

const std = @import("std");
const Allocator = std.mem.Allocator;
const utf8 = @import("../utf8.zig");

/// Errors reported by mapping operations.
pub const Error = error{
    /// Input is ill-formed UTF-8 and the policy is .strict.
    InvalidUtf8,
    /// write or flush was called after the stream was flushed
    /// or after an error.
    InvalidState,
    /// A context-dependent mapping held more code points than
    /// its configured pending capacity.
    PendingTooLong,
};

/// Policy for ill-formed UTF-8 input.
pub const InvalidUtf8Policy = utf8.InvalidUtf8Policy;

fn requireEngine(comptime Engine: type) void {
    if (@hasDecl(Engine, "requireEnabled")) Engine.requireEnabled();
}

/// Map `input` through `Engine`, allocating the result. The
/// caller owns the returned slice.
pub fn mapAlloc(
    comptime Engine: type,
    allocator: Allocator,
    input: []const u8,
    policy: InvalidUtf8Policy,
) (Error || Allocator.Error)![]u8 {
    requireEngine(Engine);
    var state = Engine.initState();
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(allocator);
    var out_cps: [Engine.max_out]u21 = undefined;

    var i: usize = 0;
    while (i < input.len) {
        if (input[i] < 0x80) {
            const mapped = try Engine.feedCp(&state, input[i], &out_cps);
            try appendCps(allocator, &result, mapped);
            i += 1;
            continue;
        }
        switch (utf8.decode(input[i..])) {
            .ok => |ok| {
                const mapped = try Engine.feedCp(&state, ok.cp, &out_cps);
                try appendCps(allocator, &result, mapped);
                i += ok.len;
            },
            .invalid => |subpart| {
                if (policy == .strict) return error.InvalidUtf8;
                const mapped = try Engine.feedCp(&state, 0xFFFD, &out_cps);
                try appendCps(allocator, &result, mapped);
                i += subpart;
            },
            .incomplete => {
                if (policy == .strict) return error.InvalidUtf8;
                const mapped = try Engine.feedCp(&state, 0xFFFD, &out_cps);
                try appendCps(allocator, &result, mapped);
                i = input.len;
            },
        }
    }
    const tail = try Engine.finish(&state, &out_cps);
    try appendCps(allocator, &result, tail);
    return result.toOwnedSlice(allocator);
}

fn appendCps(allocator: Allocator, result: *std.ArrayList(u8), cps: []const u21) Allocator.Error!void {
    for (cps) |cp| {
        if (cp < 0x80) {
            try result.append(allocator, @intCast(cp));
            continue;
        }
        var enc: [4]u8 = undefined;
        const len = utf8.encode(cp, &enc);
        try result.appendSlice(allocator, enc[0..len]);
    }
}

/// Streaming mapper for one engine. Feed input with `write`,
/// supplying an output buffer; loop while `consumed` is less
/// than the input length. Finish with `flush` until
/// `isFlushed` is true. After any error the stream is
/// poisoned; call `reset` to reuse it.
pub fn StreamingMapper(comptime Engine: type) type {
    return struct {
        const Self = @This();

        state: Engine.State = Engine.initState(),
        utf8_pending: [4]u8 = undefined,
        utf8_pending_len: usize = 0,
        out_pending: [Engine.max_out * 4]u8 = undefined,
        out_pending_len: usize = 0,
        out_pending_pos: usize = 0,
        stream_state: enum { open, flushing, flushed } = .open,
        poisoned: bool = false,

        /// Result of a `write` call.
        pub const WriteResult = struct {
            /// Input bytes consumed.
            consumed: usize,
            /// Output bytes written.
            written: usize,
        };

        /// Create a mapper in its initial state.
        pub fn init() Self {
            requireEngine(Engine);
            return .{};
        }

        /// Return the mapper to its initial state.
        pub fn reset(self: *Self) void {
            self.* = .{};
        }

        /// True after `flush` has emitted all remaining output.
        pub fn isFlushed(self: *const Self) bool {
            return self.stream_state == .flushed;
        }

        fn drainPending(self: *Self, out: []u8) usize {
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

        fn emitCps(self: *Self, cps: []const u21) void {
            for (cps) |cp| {
                var enc: [4]u8 = undefined;
                const len = utf8.encode(cp, &enc);
                @memcpy(self.out_pending[self.out_pending_len..][0..len], enc[0..len]);
                self.out_pending_len += len;
            }
        }

        fn feedCp(self: *Self, cp: u21) Error!void {
            var out_cps: [Engine.max_out]u21 = undefined;
            const mapped = Engine.feedCp(&self.state, cp, &out_cps) catch |err| {
                self.poisoned = true;
                return err;
            };
            self.emitCps(mapped);
        }

        fn feedByte(self: *Self, byte: u8, policy: InvalidUtf8Policy) Error!void {
            self.utf8_pending[self.utf8_pending_len] = byte;
            self.utf8_pending_len += 1;
            const pending = self.utf8_pending[0..self.utf8_pending_len];
            switch (utf8.decode(pending)) {
                .ok => |ok| {
                    self.utf8_pending_len = 0;
                    try self.feedCp(ok.cp);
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
                    try self.feedCp(0xFFFD);
                    for (rest_buf[0..rest_len]) |b| try self.feedByte(b, policy);
                },
                .incomplete => {},
            }
        }

        /// Consume input bytes and produce mapped output.
        pub fn write(
            self: *Self,
            input: []const u8,
            out: []u8,
            policy: InvalidUtf8Policy,
        ) Error!WriteResult {
            if (self.poisoned) return error.InvalidState;
            if (self.stream_state != .open) return error.InvalidState;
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
        pub fn flush(self: *Self, out: []u8, policy: InvalidUtf8Policy) Error!usize {
            if (self.poisoned) return error.InvalidState;
            if (self.stream_state == .flushed) return 0;
            if (self.stream_state == .open) {
                self.stream_state = .flushing;
                if (self.utf8_pending_len > 0) {
                    if (policy == .strict) {
                        self.poisoned = true;
                        return error.InvalidUtf8;
                    }
                    self.utf8_pending_len = 0;
                    try self.feedCp(0xFFFD);
                }
                var out_cps: [Engine.max_out]u21 = undefined;
                const tail = Engine.finish(&self.state, &out_cps) catch |err| {
                    self.poisoned = true;
                    return err;
                };
                self.emitCps(tail);
            }
            const written = self.drainPending(out);
            if (self.out_pending_len == 0) self.stream_state = .flushed;
            return written;
        }
    };
}
