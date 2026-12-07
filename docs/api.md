# unorm API reference

Version 0.4.0. Unicode data: 18.0.0. All functions operate on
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
pub const Error = error{ InvalidUtf8, SegmentTooLong, InvalidState, FormDisabled };
```

| Error             | Meaning                                                                 |
|-------------------|-------------------------------------------------------------------------|
| `InvalidUtf8`     | ill-formed input under the `strict` policy, or ill-formed input to a segmentation iterator |
| `SegmentTooLong`  | a streaming segment exceeded `max_segment_cps` code points              |
| `InvalidState`    | a streaming normalizer was used after an error without `reset`          |
| `FormDisabled`    | a runtime-selected compatibility form was requested under `-Dnfkc=false` |

Case folding and case mapping report a separate error set:

```zig
pub const MappingError = error{ InvalidUtf8, InvalidState, PendingTooLong };
```

| Error            | Meaning                                                                 |
|------------------|-------------------------------------------------------------------------|
| `InvalidUtf8`    | ill-formed input under the `strict` policy                              |
| `InvalidState`   | a streaming mapper was used after an error or after `flush` without `reset` |
| `PendingTooLong` | a Final_Sigma context run exceeded `max_pending_cps` code points        |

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

### `normalizeAllocRuntime` / `isNormalizedRuntime`

```zig
pub fn normalizeAllocRuntime(
    allocator: std.mem.Allocator,
    form: Form,
    input: []const u8,
    policy: InvalidUtf8Policy,
) (Error || std.mem.Allocator.Error)![]u8;

pub fn isNormalizedRuntime(form: Form, input: []const u8) bool;
```

Runtime-selected-form counterparts of `normalizeAlloc` and
`isNormalized`. Under `-Dnfkc=false`, a compatibility form
returns `error.FormDisabled` from `normalizeAllocRuntime`
and `false` from `isNormalizedRuntime`.

### `normalizeInto` / `normalizeIntoRuntime`

```zig
pub fn normalizeInto(
    comptime form: Form,
    input: []const u8,
    out: []u8,
    policy: InvalidUtf8Policy,
) (Error || error{NoSpaceLeft})!usize;

pub fn normalizeIntoRuntime(
    form: Form,
    input: []const u8,
    out: []u8,
    policy: InvalidUtf8Policy,
) (Error || error{NoSpaceLeft})!usize;
```

Normalize `input` into the caller-supplied buffer `out` and
return the number of bytes written. Returns
`error.NoSpaceLeft` when `out` is too small. The buffer is
not required to be larger than the input; compatibility
forms can expand the text.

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

### Writer adapter

```zig
pub fn writer(self: *Normalizer, sink: *std.Io.Writer, buffer: []u8) Writer;
```

`Normalizer.writer` returns an adapter exposing the
normalizer as a `std.Io.Writer`: bytes written to
`adapter.interface` are normalized and forwarded to
`sink`. `buffer` is the adapter's write buffer. The
adapter borrows the normalizer.

- `adapter.interface.flush()` forwards completed segments
  and flushes the sink; the stream remains open.
- `adapter.finish()` emits the final segment, flushes the
  sink, and ends the stream. Writing after `finish` fails
  with `error.WriteFailed`.
- A normalization failure surfaces as
  `error.WriteFailed` with the specific error in
  `adapter.writer_error`; a sink failure surfaces as
  `error.WriteFailed` with `writer_error` null.

```zig
var norm = unorm.Normalizer(.nfc, .{}).init();
var wbuf: [64]u8 = undefined;
var adapter = norm.writer(&sink, &wbuf);
try adapter.interface.writeAll(chunk);
try adapter.finish();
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

### `CaseFolder`

```zig
pub const CaseFolder = StreamingMapper(FoldFullEngine);
```

Streaming full case folding with the same contract as
`CaseMapper` below: `write` consumes input and produces
folded output, `flush` emits the remainder, and output is
invariant under input chunking.

## Case mapping

Case mapping follows UnicodeData.txt (simple mappings) and
SpecialCasing.txt (full mappings). Full mappings apply the
unconditional SpecialCasing entries, falling back to the
simple mapping; a full mapping may produce several code
points (for example U+00DF uppercases to "SS"). The
titlecase mapping uses the SpecialCasing titlecase column
where present; the simple titlecase mapping falls back to
the simple uppercase mapping. Language-specific
conditional mappings (Lithuanian, Turkish, Azerbaijani)
are not applied.

Lowercasing applies the Final_Sigma context rule (Unicode
Standard section 3.13): U+03A3 preceded by a cased letter
maps to U+03C2 when no cased letter follows (ignoring
Case_Ignorable code points), and to U+03C3 otherwise.
Titlecasing titlecases the first cased code point of each
word and lowercases the rest, where a word is a maximal
run of Cased and Case_Ignorable code points. Case mapping
requires the `case-mapping` build option.

### `toUpperAlloc` / `toLowerAlloc` / `toTitleAlloc`

```zig
pub fn toUpperAlloc(
    allocator: std.mem.Allocator,
    input: []const u8,
    policy: InvalidUtf8Policy,
) (MappingError || std.mem.Allocator.Error)![]u8;

pub fn toLowerAlloc(...) (MappingError || std.mem.Allocator.Error)![]u8;
pub fn toTitleAlloc(...) (MappingError || std.mem.Allocator.Error)![]u8;
```

Return the mapped text; the result is owned by the caller.

```zig
const upper = try unorm.toUpperAlloc(allocator, "straße", .strict);
defer allocator.free(upper); // "STRASSE"

const lower = try unorm.toLowerAlloc(allocator, "ΟΔΟΣ", .strict);
defer allocator.free(lower); // "οδος" (Final_Sigma)

const title = try unorm.toTitleAlloc(allocator, "hello world", .strict);
defer allocator.free(title); // "Hello World"
```

### Per-code-point mappings

```zig
pub fn upperCp(cp: u21, buf: *[max_upper_len]u21) []const u21;
pub fn lowerCp(cp: u21, buf: *[max_lower_len]u21) []const u21;
pub fn titleCp(cp: u21, buf: *[max_title_len]u21) []const u21;
pub fn upperSimpleCp(cp: u21) u21;
pub fn lowerSimpleCp(cp: u21) u21;
pub fn titleSimpleCp(cp: u21) u21;
```

Full mappings write the mapped sequence into `buf` and
return it; code points without a mapping map to
themselves. `max_upper_len`, `max_lower_len`, and
`max_title_len` are the maximum full-mapping lengths
(3, 2, and 3 for Unicode 18.0.0). `lowerCp` is
context-free: U+03A3 maps to U+03C3; the Final_Sigma
rule applies only to the string operations. Simple
mappings map one code point to one.

### `CaseMapper`

```zig
pub const CaseKind = enum { upper, lower, title };

pub const CaseMapperOptions = struct {
    max_pending_cps: usize = 256,
};

pub fn CaseMapper(comptime kind: CaseKind, comptime opts: CaseMapperOptions) type;
```

Streaming case mapper. Methods:

| Method | Signature | Contract |
|--------|-----------|----------|
| `init` | `fn () CaseMapper` | creates a mapper in the initial state |
| `reset` | `fn (*CaseMapper) void` | returns to the initial state, clearing any error |
| `write` | `fn (*CaseMapper, input: []const u8, out: []u8, policy: InvalidUtf8Policy) MappingError!WriteResult` | consumes a prefix of `input`, writes mapped bytes to `out` |
| `flush` | `fn (*CaseMapper, out: []u8, policy: InvalidUtf8Policy) MappingError!usize` | emits remaining output; call until `isFlushed` |
| `isFlushed` | `fn (*const CaseMapper) bool` | true when no buffered output remains |

Output is identical to the one-shot mapping for every
chunking of the input. The lowercase and titlecase
mappers hold a capital sigma and following
Case_Ignorable code points while the Final_Sigma context
is unresolved; a run longer than `max_pending_cps` code
points returns `error.PendingTooLong` and poisons the
stream until `reset`. The uppercase mapper holds no
context and ignores `max_pending_cps`.

## Segmentation

Segmentation implements the default boundary rules of
Unicode Standard Annex #29 for Unicode 18.0.0 (word
boundaries, section 4; sentence boundaries, section 5)
and the line-breaking rules of Unicode Standard Annex
#14. Tailoring parameters are not provided. Grapheme
cluster segmentation is out of scope.

### `WordIterator` / `SentenceIterator` / `LineBreakIterator`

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

`LineBreakIterator` yields spans ending at line-break
opportunities under the UAX #14 rules LB1-LB31 with
default (non-tailored) behavior: ambiguous (AI), complex
context (SA), and unassigned (XX) classes resolve to AL,
contingent breaks (CB) break before and after, and
Japanese small kana (CJ) resolve to NS, per LB1. Spans
include any trailing spaces (LB18) and end after hard
breaks (BK, CR, LF, NL). Line breaking is included with
the `segmentation` build option.

```zig
var words = unorm.WordIterator.init(text);
while (try words.next()) |span| {
    const word = span.text(text);
    _ = word;
}

var lines = unorm.LineBreakIterator.init(text);
while (try lines.next()) |span| {
    const line = span.text(text);
    _ = line;
}
```

## Collation

Collation implements the Unicode Collation Algorithm
(Unicode Technical Standard #10) over the Default Unicode
Collation Element Table (DUCET) for Unicode 18.0.0.
Comparison is invariant under canonical equivalence:
inputs are converted to NFD before collation elements are
generated. Contractions are matched with the discontiguous
extension of UTS #10 S2.1; unassigned and CJK code points
receive the implicit weights of UTS #10 section 10.1.3,
including the Tangut, Tangut Components, Nushu, Khitan
Small Script, Jurchen, and Seal ranges and the
core-Han/other-Han split. U+FFFE carries the lowest
primary weight 0200, is not variable, and takes the
minimal identical weight; it separates segments for
backwards secondary comparison (UTS #10 section
10.1.5). Collation requires the
`collation` build option.

### `CollationOptions`

```zig
pub const CollationStrength = enum { primary, secondary, tertiary, quaternary, identical };
pub const CollationAlternate = enum { non_ignorable, shifted, blanked, shift_trimmed };
pub const CollationCaseFirst = enum { off, lower, upper };

pub const CollationOptions = struct {
    strength: CollationStrength = .tertiary,
    alternate: CollationAlternate = .shifted,
    backwards_secondary: bool = false,
    case_level: bool = false,
    case_first: CollationCaseFirst = .off,
    invalid_utf8: InvalidUtf8Policy = .strict,
};
```

| Field                | Meaning                                                                 |
|----------------------|-------------------------------------------------------------------------|
| `strength`           | deepest participating level; the UCA default is tertiary                |
| `alternate`          | variable weighting (UTS #10 section 4); the UCA default is shifted      |
| `backwards_secondary`| compare the secondary level from last weight to first (UTS #10 S3.6-S3.9) |
| `case_level`         | insert a case level between the secondary and tertiary levels; participates at tertiary strength and above |
| `case_first`         | case ordering at the tertiary level (or at the case level when enabled); `lower` gives the DUCET default order |
| `invalid_utf8`       | ill-formed input policy; under `replace`, ill-formed subsequences are weighted as U+FFFD |

Variable elements are those whose primary weight is in
$1 \dots \mathrm{maxvariable}$ (0x2129 in the DUCET). Under
`shifted`, a variable element contributes its primary
weight at the quaternary level and nothing at levels 1-3;
primary-ignorable elements following a variable element
contribute nothing. A primary-only element (secondary and
tertiary weights zero, as in the second element of an
implicit weight pair) contributes no quaternary weight.
Under `blanked`, variable elements and following
primary-ignorable elements contribute nothing at any level.
`shift_trimmed` is `shifted` with trailing quaternary
0xFFFF weights removed. The non-ignorable and blanked
alternates define no quaternary level: quaternary strength
then orders as tertiary strength.

The identical level appends the NFD code points, compared
code point by code point. In sort keys each code point is
encoded in three-byte big-endian form, so byte order
equals code point order.

Case weights are derived from the DUCET tertiary weights:
the uppercase tertiary weights (0x0008-0x000C and 0x001D)
map to case weight 8 and their lowercase counterparts to
2; other elements have case weight 2. With
`case_first = .upper` the pairs are swapped. With
`case_level`, uppercase tertiary weights are replaced by
their lowercase counterparts at the tertiary level and the
distinction moves to the case level.

### `sortKeyAlloc` / `sortKeyInto`

```zig
pub fn sortKeyAlloc(allocator: Allocator, options: CollationOptions, input: []const u8) (CollationError || Allocator.Error)![]u8;
pub fn sortKeyInto(allocator: Allocator, buf: []u8, options: CollationOptions, input: []const u8) (CollationError || Allocator.Error)![]u8;
```

Build the sort key of `input` under `options`. Sort keys
built under equal options compare bytewise in collation
order. `sortKeyInto` writes into `buf` and returns the
written slice, or `error.NoSpaceLeft` when `buf` is too
small; `allocator` provides scratch space.

### `collateCompare`

```zig
pub fn collateCompare(allocator: Allocator, options: CollationOptions, a: []const u8, b: []const u8) (CollationError || Allocator.Error)!std.math.Order;
```

Compare `a` and `b` under `options` without materializing
sort keys: weighted collation elements are generated once
per input and compared level by level, exiting at the
first differing weight. The result equals the bytewise
order of the two sort keys. For repeated comparisons of
the same strings, precomputed sort keys avoid regenerating
elements.

### Code point entry points

```zig
pub fn sortKeyCodePointsAlloc(allocator: Allocator, options: CollationOptions, cps: []const u21) (CollationError || Allocator.Error)![]u8;
pub fn sortKeyCodePointsInto(allocator: Allocator, buf: []u8, options: CollationOptions, cps: []const u21) (CollationError || Allocator.Error)![]u8;
pub fn collateCompareCodePoints(allocator: Allocator, options: CollationOptions, a: []const u21, b: []const u21) (CollationError || Allocator.Error)!std.math.Order;
```

Code point forms of the collation functions. Surrogate
code points (U+D800-U+DFFF) are weighted as unassigned
code points (UTS #10 section 10.1.1). Code points above
U+10FFFF fail with `error.InvalidCodePoint`.

### `CollationError`

```zig
pub const CollationError = error{ InvalidUtf8, InvalidCodePoint, NoSpaceLeft };
```

## IDNA

IDNA processing implements Unicode Technical Standard #46
with the IDNA2008 validity criteria. Processing maps each
code point through the IdnaMappingTable (including the
transitional U+1E9E special case), normalizes to NFC,
splits the domain into labels, decodes A-labels with
Punycode (RFC 3492), and validates each label against
UTS #46 section 4.1: the hyphen rules, the leading
combining mark prohibition, code point status, the
CONTEXTJ rules of RFC 5892 Appendix A, and the bidi
criteria of RFC 5893. Decoded labels are validated under
nontransitional processing. IDNA requires the `idna`
build option.

### `IdnaOptions`

```zig
pub const IdnaOptions = struct {
    transitional: bool = false,
    use_std3_ascii_rules: bool = false,
    check_hyphens: bool = true,
    check_bidi: bool = true,
    check_joiners: bool = true,
    check_contexto: bool = false,
    verify_dns_length: bool = true,
    ignore_invalid_punycode: bool = false,
};
```

| Field                    | Meaning                                                                 |
|--------------------------|-------------------------------------------------------------------------|
| `transitional`           | map deviation code points (U+00DF to "ss", U+03C2 to U+03C3, U+200C/U+200D removed) instead of keeping them |
| `use_std3_ascii_rules`   | ASCII code points in a label must be in `[a-z0-9-]` (section 4.1 step 7.3) |
| `check_hyphens`          | apply the hyphen rules (steps 2-3); when false, step 4 applies: a label must not begin with "xn--" |
| `check_bidi`             | apply the RFC 5893 bidi criteria to labels of a Bidi domain name (step 9) |
| `check_joiners`          | apply the CONTEXTJ rules for U+200C and U+200D (step 8)                |
| `check_contexto`         | apply the CONTEXTO rules of RFC 5892 Appendix A (registry policy; not part of the UTS #46 criteria) |
| `verify_dns_length`      | in toAscii, each A-label is 1-63 octets and the domain excluding the root label and its dot is 1-253 octets (section 4.2 step 4) |
| `ignore_invalid_punycode`| suppress errors from failed Punycode decoding of A-labels              |

### `IdnaViolations`

The set of violations found during processing. Field names
correspond to the status codes of IdnaTestV2:

| Field                            | Code  | Condition                                              |
|----------------------------------|-------|--------------------------------------------------------|
| `punycode`                       | P4    | A-label contains non-ASCII, fails decoding, or decodes to an empty or all-ASCII label |
| `not_nfc`                        | V1    | label is not in NFC                                    |
| `hyphen_positions_34`            | V2    | U+002D in both the third and fourth positions          |
| `hyphen_edge`                    | V3    | label begins or ends with U+002D                       |
| `xn_prefix`                      | V4    | label begins with "xn--" where prohibited              |
| `dot_in_label`                   | V5    | label contains U+002E                                  |
| `leading_mark`                   | V6    | label begins with a combining mark                     |
| `disallowed`                     | V7    | label contains a code point whose status is not valid (or deviation under nontransitional processing) |
| `std3`                           | U1    | ASCII code point outside `[a-z0-9-]` under the STD3 rules |
| `bidi_1` - `bidi_6`              | B1-B6 | RFC 5893 criteria 1-6                                  |
| `contextj_zwnj` / `contextj_zwj` | C1/C2 | RFC 5892 Appendix A.1 / A.2                            |
| `contexto_*`                     | C3-C9 | RFC 5892 Appendix A.3-A.9 (only with `check_contexto`) |
| `punycode_encode`                | A3    | Punycode encoding failed in toAscii                    |
| `domain_length`                  | A4_1  | domain length outside 1-253 octets                     |
| `label_length`                   | A4_2  | label length outside 1-63 octets in toAscii            |
| `empty_label`                    | X4_2  | empty label other than a trailing root label in toUnicode |

`IdnaViolations.any()` returns true when any field is set;
`count()` returns the number of set fields.

### `toAsciiAlloc` / `toUnicodeAlloc`

```zig
pub fn toAsciiAlloc(allocator: Allocator, options: IdnaOptions, input: []const u8) (IdnaError || Allocator.Error)![]u8;
pub fn toUnicodeAlloc(allocator: Allocator, options: IdnaOptions, input: []const u8) (IdnaError || Allocator.Error)![]u8;
pub fn toAsciiInto(allocator: Allocator, buf: []u8, options: IdnaOptions, input: []const u8) (IdnaError || Allocator.Error)![]u8;
pub fn toUnicodeInto(allocator: Allocator, buf: []u8, options: IdnaOptions, input: []const u8) (IdnaError || Allocator.Error)![]u8;
```

Convert a domain name to its ASCII form (A-labels) or
Unicode form (U-labels). Input must be well-formed UTF-8.
The strict entry points return an error naming the first
violation class when the domain is not valid, in this
priority order: `PunycodeError`, `DisallowedCodePoint`,
`Std3Violation`, `NotNormalized`, `LeadingCombiningMark`,
`HyphenViolation`, `DotInLabel`, `ContextViolation`,
`BidiViolation`, `EmptyLabel`, `LabelTooLong`,
`DomainTooLong`. The `Into` forms write into `buf` and
fail with `error.NoSpaceLeft` when it is too small.

### Detailed conversion

```zig
pub const IdnaDetailedResult = struct { text: []u8, violations: IdnaViolations };
pub const IdnaCodePointResult = struct { code_points: []u21, violations: IdnaViolations };

pub fn toAsciiDetailedAlloc(allocator: Allocator, options: IdnaOptions, input: []const u8) (IdnaError || Allocator.Error)!IdnaDetailedResult;
pub fn toUnicodeDetailedAlloc(allocator: Allocator, options: IdnaOptions, input: []const u8) (IdnaError || Allocator.Error)!IdnaDetailedResult;
pub fn toAsciiCodePointsAlloc(allocator: Allocator, options: IdnaOptions, input: []const u21) (IdnaError || Allocator.Error)!IdnaCodePointResult;
pub fn toUnicodeCodePointsAlloc(allocator: Allocator, options: IdnaOptions, input: []const u21) (IdnaError || Allocator.Error)!IdnaCodePointResult;
```

Detailed entry points always produce a converted result
and report every violation found (UTS #46 section 4.3).
A label that fails Punycode encoding is left unencoded in
the output. The code point forms accept surrogate code
points, which are processed as disallowed code points and
cannot be Punycode-encoded; code points above U+10FFFF
fail with `error.InvalidCodePoint`. The caller owns the
returned text or code points.

### `validateDomain`

```zig
pub fn validateDomain(allocator: Allocator, options: IdnaOptions, input: []const u8) (IdnaError || Allocator.Error)!IdnaViolations;
```

Validate a domain name under `options`, returning every
violation found. Validation applies the section 4
processing and validity criteria and, when
`verify_dns_length` is set, the DNS length limits on the
ASCII form.

### `IdnaError`

```zig
pub const IdnaError = error{
    InvalidUtf8, InvalidCodePoint, PunycodeError,
    DisallowedCodePoint, Std3Violation, NotNormalized,
    LeadingCombiningMark, HyphenViolation, DotInLabel,
    ContextViolation, BidiViolation, EmptyLabel,
    LabelTooLong, DomainTooLong, NoSpaceLeft,
};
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
| `-Dcase-mapping` | true    | mapping functions rejected at compile time; mapping tables omitted |
| `-Dsegmentation` | true    | iterators rejected at compile time; class tables omitted     |
| `-Dcollation`    | true    | collation functions rejected at compile time; DUCET tables omitted |
| `-Didna`         | true    | IDNA functions rejected at compile time; mapping/property tables omitted |

Canonical forms (NFC, NFD) are always available. Selecting an
excluded feature is a compile error naming the required option.

## Conformance

| Suite                            | Cases   | Result |
|----------------------------------|---------|--------|
| NormalizationTest.txt            | 19,965  | pass   |
| WordBreakTest.txt                | 1,826   | pass   |
| SentenceBreakTest.txt            | 512     | pass   |
| LineBreakTest.txt                | 16,672  | pass   |
| CollationTest_NON_IGNORABLE.txt  | 206,316 | pass   |
| CollationTest_SHIFTED.txt        | 227,831 | pass   |
| IdnaTestV2.txt                   | 6,389   | pass   |

Normalization conformance covers UAX #15 clauses C1-C5 for all
four forms (19,965 cases, 598,950 assertions including
quick-check agreement). Segmentation conformance covers the
UAX #29 default rules and the UAX #14 line-breaking rules
for the pinned Unicode version. Collation conformance checks
each CollationTest line for ordering against its predecessor
at identical strength and for exact sort-key levels against
the bracketed keys in the file. IDNA conformance checks exact
toUnicode, toAsciiN, and toAsciiT strings and status code
sets for every IdnaTestV2 case, with the STD3 rules on and
off; a third pass enables CONTEXTO and verifies that strings
and non-CONTEXTO codes still match.

## Stability

Version 0.4.0. The API may change in 0.x releases; changes are
recorded in the changelog. Unicode data updates follow Unicode
version releases and do not change mappings for previously
assigned code points (Unicode stability policy).
