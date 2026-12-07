//! Throughput benchmarks for unorm operations.
//!
//! Corpora are generated deterministically at startup (fixed
//! seed, approximately 1 MiB each): ASCII prose, European text
//! with precomposed and decomposed accents, CJK text, and
//! combining-mark-heavy text. Each operation is warmed up once,
//! then timed over repeated runs totalling at least 150 ms per
//! measurement round; the best of three rounds is reported as
//! megabytes per second of input. Output checksums are printed
//! so the measured work cannot be optimized away.
//!
//! Run: zig build bench

const std = @import("std");
const unorm = @import("unorm");

const Corpus = struct {
    name: []const u8,
    data: []u8,
};

fn buildCorpus(allocator: std.mem.Allocator, unit: []const u8) ![]u8 {
    const target = 1 << 20;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    while (out.items.len < target) try out.appendSlice(allocator, unit);
    return out.toOwnedSlice(allocator);
}

fn buildCombiningCorpus(allocator: std.mem.Allocator) ![]u8 {
    const target = 1 << 20;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var rng = std.Random.DefaultPrng.init(0xBE57);
    const random = rng.random();
    const bases = [_][]const u8{ "a", "e", "i", "o", "u", "y", "\u{03B1}", "\u{03B2}", "\u{03C9}" };
    const marks = [_][]const u8{
        "\u{0300}", "\u{0301}", "\u{0302}", "\u{0303}", "\u{0304}",
        "\u{0306}", "\u{0307}", "\u{0308}", "\u{030A}", "\u{0327}",
        "\u{0328}", "\u{0342}", "\u{0313}", "\u{0314}", "\u{0345}",
    };
    while (out.items.len < target) {
        try out.appendSlice(allocator, bases[random.uintLessThan(usize, bases.len)]);
        const n = random.uintLessThan(usize, 5);
        for (0..n) |_| {
            try out.appendSlice(allocator, marks[random.uintLessThan(usize, marks.len)]);
        }
        if (random.uintLessThan(usize, 8) == 0) try out.append(allocator, ' ');
    }
    return out.toOwnedSlice(allocator);
}

const ascii_unit =
    "The quick brown fox jumps over the lazy dog. " ++
    "Pack my box with five dozen liquor jugs! " ++
    "How vexingly quick daft zebras jump; " ++
    "sphinx of black quartz, judge my vow. " ++
    "Prices rose 3.14 percent in Q3 (see figure 12) - " ++
    "don't count $1,234.56 before 10:30 a.m. " ++
    "\"Quoted text\" and (parenthetical remarks) follow. " ++
    "Email user@example.com or visit https://example.com/a/b?x=1&y=2. " ++
    "Version 0.2.0 ships on 2026-12-07; item 42 of 100 costs 9.99 EUR. ";

const european_unit =
    "café résumé naïve Straße Æsop œuvre señor façade piñata " ++
    "Łódź ğüşöçı ğüşıöç àèìòù áéíóú âêîôû äëïöü " ++
    "cafe\u{0301} re\u{0301}sume\u{0301} nai\u{0308}ve " ++
    "Αλφα βήτα γάμμα Δέλτα Σίσυφος ΟΔΟΣ " ++
    "Привет мир, здравствуйте! " ++
    "François Mitterrand, Zürich, São Paulo, Montréal. ";

const cjk_unit =
    "日本語のテキスト漢字中文测试한국어시험" ++
    "東京は日本の首都です。北京是中国的首都。" ++
    "カタカナとひらがな、漢字の混じった文章。" ++
    "한국어 문장입니다. 서울은 대한민국의 수도입니다. " ++
    "（全角括弧）「引用符」『二重引用符』、。";

const OpResult = struct {
    checksum: usize,
};

fn opNormalize(comptime form: unorm.Form) fn (std.mem.Allocator, []const u8) usize {
    return struct {
        fn run(allocator: std.mem.Allocator, input: []const u8) usize {
            const out = unorm.normalizeAlloc(allocator, form, input, .strict) catch unreachable;
            defer allocator.free(out);
            return out.len + out[0];
        }
    }.run;
}

fn opNormalizeInto(comptime form: unorm.Form) fn (std.mem.Allocator, []const u8) usize {
    return struct {
        fn run(allocator: std.mem.Allocator, input: []const u8) usize {
            const buf = allocator.alloc(u8, input.len * 3) catch unreachable;
            defer allocator.free(buf);
            const n = unorm.normalizeInto(form, input, buf, .strict) catch unreachable;
            return n + buf[0];
        }
    }.run;
}

fn opIsNormalized(comptime form: unorm.Form) fn (std.mem.Allocator, []const u8) usize {
    return struct {
        fn run(_: std.mem.Allocator, input: []const u8) usize {
            return if (unorm.isNormalized(form, input)) 1 else 0;
        }
    }.run;
}

fn opWords(_: std.mem.Allocator, input: []const u8) usize {
    var it = unorm.WordIterator.init(input);
    var total: usize = 0;
    while (it.next() catch unreachable) |span| {
        total += span.end - span.start + 1;
    }
    return total;
}

fn opSentences(_: std.mem.Allocator, input: []const u8) usize {
    var it = unorm.SentenceIterator.init(input);
    var total: usize = 0;
    while (it.next() catch unreachable) |span| {
        total += span.end - span.start + 1;
    }
    return total;
}

fn opFoldFull(allocator: std.mem.Allocator, input: []const u8) usize {
    const out = unorm.foldFullAlloc(allocator, input, .strict) catch unreachable;
    defer allocator.free(out);
    return out.len + out[0];
}

fn opLines(_: std.mem.Allocator, input: []const u8) usize {
    var it = unorm.LineBreakIterator.init(input);
    var total: usize = 0;
    while (it.next() catch unreachable) |span| {
        total += span.end - span.start + 1;
    }
    return total;
}

fn opCaseMap(comptime kind: unorm.CaseKind) fn (std.mem.Allocator, []const u8) usize {
    return struct {
        fn run(allocator: std.mem.Allocator, input: []const u8) usize {
            const out = switch (kind) {
                .upper => unorm.toUpperAlloc(allocator, input, .strict),
                .lower => unorm.toLowerAlloc(allocator, input, .strict),
                .title => unorm.toTitleAlloc(allocator, input, .strict),
            } catch unreachable;
            defer allocator.free(out);
            return out.len + out[0];
        }
    }.run;
}

const Op = struct {
    name: []const u8,
    run: *const fn (std.mem.Allocator, []const u8) usize,
};

const ops = [_]Op{
    .{ .name = "normalize nfc", .run = opNormalize(.nfc) },
    .{ .name = "normalize nfd", .run = opNormalize(.nfd) },
    .{ .name = "normalize nfkc", .run = opNormalize(.nfkc) },
    .{ .name = "normalize nfkd", .run = opNormalize(.nfkd) },
    .{ .name = "normalize nfc (into)", .run = opNormalizeInto(.nfc) },
    .{ .name = "isNormalized nfc", .run = opIsNormalized(.nfc) },
    .{ .name = "isNormalized nfkd", .run = opIsNormalized(.nfkd) },
    .{ .name = "word segments", .run = opWords },
    .{ .name = "sentence segments", .run = opSentences },
    .{ .name = "line segments", .run = opLines },
    .{ .name = "case fold full", .run = opFoldFull },
    .{ .name = "case upper", .run = opCaseMap(.upper) },
    .{ .name = "case lower", .run = opCaseMap(.lower) },
    .{ .name = "case title", .run = opCaseMap(.title) },
};

fn measure(io: std.Io, allocator: std.mem.Allocator, op: Op, input: []const u8) struct { mb_per_s: f64, checksum: usize } {
    var checksum: usize = 0;
    // Warmup.
    checksum +%= op.run(allocator, input);
    var best_ns: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        const start = std.Io.Clock.now(.awake, io);
        var reps: usize = 0;
        var elapsed_ns: u64 = 0;
        while (true) {
            checksum +%= op.run(allocator, input);
            reps += 1;
            const now = std.Io.Clock.now(.awake, io);
            elapsed_ns = @intCast(start.durationTo(now).toNanoseconds());
            if (elapsed_ns >= 150 * std.time.ns_per_ms) break;
        }
        const per_rep = elapsed_ns / reps;
        if (per_rep < best_ns) best_ns = per_rep;
    }
    const mb = @as(f64, @floatFromInt(input.len)) / (1024.0 * 1024.0);
    const seconds = @as(f64, @floatFromInt(best_ns)) / 1e9;
    return .{ .mb_per_s = mb / seconds, .checksum = checksum };
}

pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.smp_allocator;
    const io = init.io;

    const corpora = [_]Corpus{
        .{ .name = "ascii", .data = try buildCorpus(allocator, ascii_unit) },
        .{ .name = "european", .data = try buildCorpus(allocator, european_unit) },
        .{ .name = "cjk", .data = try buildCorpus(allocator, cjk_unit) },
        .{ .name = "combining", .data = try buildCombiningCorpus(allocator) },
    };

    var out_buffer: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writer(io, &out_buffer);
    const w = &out.interface;

    try w.print("unorm bench: zig {s}, optimize ReleaseFast\n", .{@import("builtin").zig_version_string});
    try w.writeAll("| operation | corpus | MB/s | checksum |\n");
    try w.writeAll("|---|---|---|---|\n");
    for (ops) |op| {
        for (corpora) |corpus| {
            const r = measure(io, allocator, op, corpus.data);
            try w.print("| {s} | {s} | {d:.1} | {d} |\n", .{ op.name, corpus.name, r.mb_per_s, r.checksum });
            try w.flush();
        }
    }
}
