# unorm API reference

Version 0.1.0. Unicode data: 16.0.0. All functions operate on
UTF-8 byte slices. Unless stated otherwise, functions do not
allocate except through an explicit allocator parameter, and do
not panic on any input.

## Types

### `Form`

```zig
pub const Form = enum { nfc, nfd, nfkc, nfkd };
```

Normalization form (Unicode Standard Annex #15, section 1).
The form is a compile-time parameter of the normalization
functions. `nfkc` and `nfkd` require the `nfkc` build option.

### `InvalidUtf8Policy`

```zig
pub const InvalidUtf8Policy = enum { strict, replace };
```

Handling of ill-formed UTF-8 (Unicode Standard section 3.9):

| Policy    | Behavior                                                       |
|-----------|----------------------------------------------------------------|
| `strict`  | the operation returns `error.InvalidUtf8`                      |
| `replace` | each maximal subpart of an ill-formed sequence is replaced by U+FFFD before further processing |

### `Error`

```zig
pub const Error = error{ InvalidUtf8, SegmentTooLong, InvalidState };
```

| Error             | Meaning                                                                 |
|-------------------|-------------------------------------------------------------------------|
| `InvalidUtf8`     | ill-formed input under the `strict` policy, or ill-formed input to a segmentation iterator |
| `SegmentTooLong`  | a streaming segment exceeded `max_segment_cps` code points              |
| `InvalidState`    | a streaming normalizer was used after an error without `reset`          |

### `Span`

```zig
pub const Span = struct {
    start: usize,
    end: usize,
    pub fn text(self: Span, input: []const u8) []const u8;
    pub fn len(self: Span) usize;
};
```

Byte range of one segment within the segmented input.

## Normalization

### `normalizeAlloc`

```zig
pub fn normalizeAlloc(
    allocator: std.mem.Allocator,
    comptime form: Form,
    input: []const u8,
    policy: InvalidUtf8Policy,
) (Error || std.mem.Allocator.Error)![]u8;
```

Returns `input` normalized to `form`. The result is owned by
the caller. Under `strict`, ill-formed input returns
`error.InvalidUtf8` and no allocation is retained.

### `isNormalized`

```zig
pub fn isNormalized(comptime form: Form, input: []const u8) bool;
```

Returns true if and only if `input` is well-formed UTF-8 and
equals its normalization to `form`. Ill-formed input returns
false. The check is allocation free.

### `Normalizer`

```zig
pub fn Normalizer(comptime form: Form, comptime options: Options) type;

pub const Options = struct {
    max_segment_cps: usize = 256,
    invalid_utf8: InvalidUtf8Policy = .strict,
};
```

Streaming normalizer. Memory use is bounded by
`max_segment_cps` code points plus fixed overhead, independent
of input length. Output is identical to `normalizeAlloc` for
every chunking of the input, including splits inside multi-byte
sequences and inside combining sequences.

Methods:

| Method | Signature | Contract |
|--------|-----------|----------|
| `init` | `fn () Normalizer` | creates a normalizer in the initial state |
| `reset` | `fn (*Normalizer) void` | returns to the initial state, clearing any error |
| `write` | `fn (*Normalizer, input: []const u8, output: []u8) Error!WriteResult` | consumes a prefix of `input`, writes normalized bytes to `output` |
| `flush` | `fn (*Normalizer, output: []u8) Error!usize` | emits the buffered final segment; call until `isFlushed` |
| `isFlushed` | `fn (*const Normalizer) bool` | true when no buffered output remains |

`WriteResult` is `struct { consumed: usize, written: usize }`.
`write` guarantees progress when `output` is non-empty and
`input` is non-empty, except that input bytes forming an
incomplete multi-byte sequence are consumed into the internal
pending buffer. Callers loop until `consumed` covers the chunk.

A segment is a starter together with its following non-starters
after decomposition (UAX #15 section 5), extended across
starter-starter composition (Hangul jamo and ccc=0 composition
pairs). If a segment exceeds `max_segment_cps` decomposed code
points, `write` returns `error.SegmentTooLong`; the normalizer
is then poisoned and further calls return `error.InvalidState`
until `reset`. The same poisoning applies after
`error.InvalidUtf8` under the `strict` policy. Under `replace`,
a trailing incomplete sequence is resolved by `flush`.

Usage:

```zig
var norm = unorm.Normalizer(.nfc, .{}).init();
var out_buffer: [4096]u8 = undefined;
var consumed: usize = 0;
while (consumed < chunk.len) {
    const result = try norm.write(chunk[consumed..], &out_buffer);
    consumed += result.consumed;
    try sink.writeAll(out_buffer[0..result.written]);
}
while (!norm.isFlushed()) {
    const written = try norm.flush(&out_buffer);
    try sink.writeAll(out_buffer[0..written]);
}
```

## Case folding

Case folding follows CaseFolding.txt. Full folding applies
status C and F mappings (one code point may map to several);
simple folding applies status C and S mappings (one code point
maps to one). Turkic mappings (status T) are not applied.
Folding is idempotent and does not depend on context.

### `foldFullAlloc`

```zig
pub fn foldFullAlloc(
    allocator: std.mem.Allocator,
    input: []const u8,
    policy: InvalidUtf8Policy,
) (Error || std.mem.Allocator.Error)![]u8;
```

### `foldSimpleAlloc`

```zig
pub fn foldSimpleAlloc(
    allocator: std.mem.Allocator,
    input: []const u8,
    policy: InvalidUtf8Policy,
) (Error || std.mem.Allocator.Error)![]u8;
```

### `foldFullCp` / `foldSimpleCp`

```zig
pub fn foldFullCp(cp: u21, buffer: *[3]u21) []const u21;
pub fn foldSimpleCp(cp: u21) u21;
```

Per-code-point folding without allocation. `foldFullCp` writes
the folded sequence (at most three code points) into `buffer`.

Caseless matching (Unicode Standard section 3.13) folds both
sides with full folding and normalizes to NFC:

```zig
const folded = try unorm.foldFullAlloc(allocator, text, .strict);
defer allocator.free(folded);
const key = try unorm.normalizeAlloc(allocator, .nfc, folded, .strict);
defer allocator.free(key);
```

## Segmentation

Segmentation implements the default boundary rules of Unicode
Standard Annex #29 for Unicode 16.0.0: word boundaries
(section 4) and sentence boundaries (section 5). Tailoring
parameters are not provided. Grapheme cluster segmentation is
out of scope.

### `WordIterator` / `SentenceIterator`

```zig
pub const WordIterator = struct {
    pub fn init(input: []const u8) WordIterator;
    pub fn next(self: *WordIterator) Error!?Span;
};
```

`next` returns successive non-empty spans that partition the
input, or null at end of input. Ill-formed input returns
`error.InvalidUtf8` when the ill-formed sequence is reached;
spans ending before it are yielded first. The iterator borrows
the input slice and allocates nothing.

```zig
var words = unorm.WordIterator.init(text);
while (try words.next()) |span| {
    const word = span.text(text);
    _ = word;
}
```

## UTF-8 utilities

### `isValidUtf8`

```zig
pub fn isValidUtf8(input: []const u8) bool;
```

Returns true if and only if `input` is well-formed UTF-8
(Unicode Standard Table 3-7): overlong forms, surrogate code
points, and values above U+10FFFF are rejected.

## Build options

| Option           | Default | Effect when false                                            |
|------------------|---------|--------------------------------------------------------------|
| `-Dnfkc`         | true    | `.nfkc`/`.nfkd` rejected at compile time; compatibility tables omitted |
| `-Dcase-folding` | true    | folding functions rejected at compile time; folding tables omitted |
| `-Dsegmentation` | true    | iterators rejected at compile time; class tables omitted     |

Canonical forms (NFC, NFD) are always available. Selecting an
excluded feature is a compile error naming the required option.

## Conformance

| Suite                  | Cases  | Result |
|------------------------|--------|--------|
| NormalizationTest.txt  | 19,965 | pass   |
| WordBreakTest.txt      | 1,826  | pass   |
| SentenceBreakTest.txt  | 512    | pass   |

Normalization conformance covers UAX #15 clauses C1-C5 for all
four forms (19,965 cases, 598,950 assertions including
quick-check agreement). Segmentation conformance covers the
UAX #29 default rules for the pinned Unicode version.

## Stability

Version 0.1.0. The API may change in 0.x releases; changes are
recorded in the changelog. Unicode data updates follow Unicode
version releases and do not change mappings for previously
assigned code points (Unicode stability policy).
