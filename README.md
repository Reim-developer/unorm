# unorm

unorm is a Zig library implementing Unicode normalization,
case folding and case mapping, word, sentence, and line
segmentation, collation, and IDNA processing.

The library implements:

- Normalization forms NFC, NFD, NFKC, and NFKD as specified
  by Unicode Standard Annex #15, over whole slices and as a
  streaming transform with bounded memory. Streaming output
  is invariant under input chunking.
- Full and simple case folding (CaseFolding.txt status C, F,
  and S mappings).
- Full and simple case mapping to upper, lower, and title
  case (UnicodeData.txt simple mappings and the unconditional
  mappings of SpecialCasing.txt), including the Final_Sigma
  context rule. Language-specific conditional mappings
  (Lithuanian, Turkish, Azerbaijani) are out of scope.
- Word boundaries and sentence boundaries as specified by
  Unicode Standard Annex #29 (default rules).
- Line break opportunities as specified by Unicode Standard
  Annex #14 (default, non-tailored behavior, including the
  LB1 class-resolution rules).
- Normalizedness tests (`isNormalized`) using the NFC_QC,
  NFD_QC, NFKC_QC, and NFKD_QC properties with an exact
  fallback.
- Collation as specified by Unicode Technical Standard #10
  over the Default Unicode Collation Element Table (DUCET):
  sort keys at strengths primary through identical, the
  non-ignorable, shifted, blanked, and shift-trimmed
  variable-weighting alternates, backwards secondary
  ordering, case level, and caseFirst ordering. Comparison
  is invariant under canonical equivalence.
- IDNA processing as specified by Unicode Technical
  Standard #46: mapping through the IdnaMappingTable,
  NFC normalization, A-label conversion with Punycode
  (RFC 3492), and the IDNA2008 validity criteria (hyphen
  rules, CONTEXTJ, RFC 5893 bidi criteria, DNS length
  limits). Conversions report every violation found or,
  in the strict entry points, the first violation class
  as an error.

Unicode data is pinned to Unicode 18.0.0. Tables are
generated at build time from the UCD files vendored under
`data/ucd/` by `tools/gen_tables.zig`. The vendored files
are fetched and checksummed by `scripts/fetch_ucd.py`.

## Requirements

- Zig 0.17.0 or later.
- Input is UTF-8. Ill-formed input is handled under an
  explicit policy: `strict` returns `error.InvalidUtf8`;
  `replace` substitutes U+FFFD for each maximal subpart of
  an ill-formed sequence (Unicode Standard section 3.9).

## Usage

Add unorm as a package dependency:

```sh
zig fetch --save git+https://github.com/Reim-developer/unorm#v0.4.0
```

```zig
// build.zig
const unorm = b.dependency("unorm", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("unorm", unorm.module("unorm"));
```

Normalize a slice:

```zig
const std = @import("std");
const unorm = @import("unorm");

const canonical = try unorm.normalizeAlloc(allocator, .nfc, input, .strict);
defer allocator.free(canonical);
```

Stream input of unknown length with bounded memory:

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

Pipe output through a normalizer with the `std.Io.Writer`
adapter:

```zig
var norm = unorm.Normalizer(.nfc, .{}).init();
var wbuf: [64]u8 = undefined;
var adapter = norm.writer(&sink, &wbuf);
try adapter.interface.writeAll(chunk);
try adapter.finish();
```

Segment text:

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

Map case:

```zig
const upper = try unorm.toUpperAlloc(allocator, "straße", .strict);
defer allocator.free(upper); // "STRASSE"

const lower = try unorm.toLowerAlloc(allocator, "ΟΔΟΣ", .strict);
defer allocator.free(lower); // "οδος" (Final_Sigma)

const title = try unorm.toTitleAlloc(allocator, "hello world", .strict);
defer allocator.free(title); // "Hello World"
```

The normalization form is a compile-time parameter of
`normalizeAlloc`, `normalizeInto`, and `isNormalized`.
Runtime-selected forms are served by
`normalizeAllocRuntime`, `normalizeIntoRuntime`, and
`isNormalizedRuntime`. Under `-Dnfkc=false`, a runtime
request for a compatibility form returns
`error.FormDisabled` (or `false` from
`isNormalizedRuntime`).

Compare and sort strings under the UCA:

```zig
const order = try unorm.collateCompare(allocator, .{}, "résumé", "resume");
// order == .gt (the accent decides at the secondary level)

const key = try unorm.sortKeyAlloc(allocator, .{ .strength = .identical }, "résumé");
defer allocator.free(key);
// Sort keys built under equal options compare bytewise
// in collation order.
```

Convert domain names between Unicode and ASCII forms:

```zig
const ascii = try unorm.toAsciiAlloc(allocator, .{}, "bücher.example");
defer allocator.free(ascii); // "xn--bcher-kva.example"

const unicode = try unorm.toUnicodeAlloc(allocator, .{}, ascii);
defer allocator.free(unicode); // "bücher.example"

const violations = try unorm.validateDomain(allocator, .{}, "-bad.example");
// violations.hyphen_edge == true
```

## Build options

Build options select the included features. Excluded
features fail at compile time and their tables are not
generated.

| Option           | Default | Effect                                      |
|------------------|---------|---------------------------------------------|
| `-Dnfkc`         | true    | NFKC/NFKD forms and compatibility tables    |
| `-Dcase-folding` | true    | case folding API and tables                 |
| `-Dcase-mapping` | true    | case mapping API and tables                 |
| `-Dsegmentation` | true    | word/sentence/line iterators and tables     |
| `-Dcollation`    | true    | collation API and DUCET tables              |
| `-Didna`         | true    | IDNA API and mapping/property tables        |

## Conformance

The test suite runs the official Unicode 18.0.0 conformance
files vendored under `data/conformance/`:

| Suite                            | Cases   | Result |
|----------------------------------|---------|--------|
| NormalizationTest.txt            | 20,171  | pass   |
| WordBreakTest.txt                | 1,944   | pass   |
| SentenceBreakTest.txt            | 512     | pass   |
| LineBreakTest.txt                | 19,346  | pass   |
| CollationTest_NON_IGNORABLE.txt  | 212,066 | pass   |
| CollationTest_SHIFTED.txt        | 212,066 | pass   |
| IdnaTestV2.txt                   | 6,396   | pass   |

CollationTest cases are checked both for ordering (each
line at or after its predecessor at identical strength)
and for exact sort-key levels against the bracketed keys
in the file. IdnaTestV2 cases are checked for exact
toUnicode, toAsciiN, and toAsciiT strings and status
code sets, with the STD3 rules on and off.

The suite also checks:

- Chunk-boundary invariance: streaming output equals
  one-shot output for every two-chunk split of every
  NormalizationTest input, in all four forms.
- Differential agreement with Python `unicodedata` on
  20,000 generated cases (normalization in all forms, case
  folding, and upper/lower/titlecase mapping). The corpus
  is generated by `scripts/differential.py`. The oracle is
  Python's Unicode 15.0.0 data; the corpus is restricted to
  code points assigned in Unicode 15.0.0, whose
  normalization and case mappings are stable across
  versions, so the expected values hold for Unicode
  18.0.0. Behavior of characters assigned after Unicode
  15.0.0 is covered by the official conformance suites
  above, not by the differential corpus.
- Collation invariance: sort keys of every differential
  corpus input equal the keys of its NFC and NFD forms;
  sort-key order agrees with comparison order over
  randomized strings and option sets.
- IDNA idempotence and round trips over randomized
  domains in both transitional modes.
- Adversarial inputs: ill-formed UTF-8, combining-mark
  floods, Hangul jamo sequences, empty and large inputs,
  Punycode overflow and expansion inputs, bidi and
  CONTEXTJ violations, overlong labels.

Run the suite with:

```sh
zig build test
```

## Examples

| Example               | Shows                                          |
|-----------------------|------------------------------------------------|
| `filename_canonical`  | NFC canonicalization of a filename             |
| `search_key`          | caseless search key via folding + NFC          |
| `word_count`          | word and sentence segmentation                 |
| `line_wrap`           | text wrapping at line-break opportunities      |
| `case_mapping`        | upper/lower/title mapping, one-shot + streamed |
| `collation_sort`      | UCA sorting by sort keys under option sets     |
| `idna_convert`        | domain round trip, transitional mode, violations |

```sh
zig build examples
```

## API reference

See [docs/api.md](docs/api.md).

## Performance

Measured throughput and the method behind it are recorded
in [docs/performance.md](docs/performance.md). Reproduce
with `zig build bench`.

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE);
redistribution must reproduce the attribution in NOTICE as
required by section 4(d) of the license.
