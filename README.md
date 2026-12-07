# unorm

Unicode normalization, case folding, and word/sentence
segmentation for Zig. Pure Zig, no dependencies, no hidden
allocation.

unorm implements:

- Normalization forms NFC, NFD, NFKC, NFKD (Unicode Standard
  Annex #15), over whole slices and as a bounded-memory
  streaming transform whose output is invariant under input
  chunking.
- Full and simple case folding (CaseFolding.txt status C, F,
  and S mappings).
- Word boundaries and sentence boundaries (Unicode Standard
  Annex #29, default rules).
- Quick-check normalizedness tests (`isNormalized`) backed by
  the NFC_QC, NFD_QC, NFKC_QC, and NFKD_QC properties with an
  exact fallback.

Unicode data is pinned to Unicode 16.0.0. Tables are generated
at build time from the vendored UCD files under `data/ucd/`;
see `tools/gen_tables.zig` and `tools/fetch_ucd.sh`.

## Requirements

- Zig 0.17.0 or later.
- Input is UTF-8. Ill-formed input is handled under an explicit
  policy: `strict` returns `error.InvalidUtf8`; `replace`
  substitutes U+FFFD for each maximal subpart of an ill-formed
  sequence (Unicode Standard section 3.9).

## Usage

Add unorm as a package dependency:

```sh
zig fetch --save git+https://github.com/Reim-developer/unorm#v0.1.0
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

Segment text:

```zig
var words = unorm.WordIterator.init(text);
while (try words.next()) |span| {
    const word = span.text(text);
    _ = word;
}
```

Build options select the included features; excluded features
fail at compile time and their tables are not generated:

| Option           | Default | Effect                                      |
|------------------|---------|---------------------------------------------|
| `-Dnfkc`         | true    | NFKC/NFKD forms and compatibility tables    |
| `-Dcase-folding` | true    | case folding API and tables                 |
| `-Dsegmentation` | true    | word/sentence iterators and class tables    |

## Conformance

The test suite runs the official Unicode 16.0.0 conformance
files vendored under `data/conformance/`:

| Suite                  | Cases  | Result |
|------------------------|--------|--------|
| NormalizationTest.txt  | 19,965 | pass   |
| WordBreakTest.txt      | 1,826  | pass   |
| SentenceBreakTest.txt  | 512    | pass   |

Additional verification:

- Chunk-boundary invariance: streaming output equals one-shot
  output for every two-chunk split of every NormalizationTest
  input, in all four forms.
- Differential agreement with Python `unicodedata` on 20,000
  generated cases (normalization in all forms, case folding).
- Adversarial inputs: ill-formed UTF-8, combining-mark floods,
  Hangul jamo sequences, empty and large inputs.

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

```sh
zig build examples
```

## API reference

See [docs/api.md](docs/api.md).

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE);
redistribution must reproduce the attribution in NOTICE as
required by section 4(d) of the license.
