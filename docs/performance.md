# Performance

This document substantiates the performance characteristics
stated for unorm 0.4.0. Each claim is paired with the
measurement that supports it. No comparison with other
libraries is made.

## Method

- Harness: `bench/bench.zig`, run with `zig build bench`
  (ReleaseFast). Each operation is warmed up once, then
  timed over repeated runs totalling at least 150 ms per
  measurement round; the best of three rounds is reported
  as megabytes of input per second. Output checksums are
  accumulated so the measured work cannot be optimized
  away. The figures below are the best of three harness
  runs.
- Corpora: generated deterministically at startup,
  approximately 1 MiB each. `ascii` is English prose with
  digits and punctuation. `european` mixes precomposed and
  decomposed Latin accents, Greek, and Cyrillic. `cjk` is
  Japanese, Chinese, and Korean text. `combining` is base
  letters followed by zero to four combining marks,
  generated from a fixed seed. Collation operations split
  each corpus into tokens of at most about 24 bytes at code
  point boundaries, split at spaces and newlines; key
  generation processes every token, and comparison compares
  consecutive tokens. IDNA operations use domain corpora
  (`domains ascii`, `domains european`, `domains cjk`,
  `domains bidi`): lists of valid domain names repeated to
  about 1 MiB, one per line. toUnicode is measured on the
  A-label forms of the same corpora, derived at startup.
- Machine: AMD EPYC 9D25 (shared virtual CPU), Linux
  x86_64. Compiler: Zig 0.17.0.
- Reproduction: `zig build bench` in a checkout of the
  v0.4.0 tree. Absolute numbers vary with hardware; the
  ratios between rows are the load-bearing content.

## Claim: ASCII input normalizes at bulk-copy speed

ASCII text is invariant under all four normalization
forms and normalizes at about 2 GB/s; non-ASCII corpora
normalize at 22-61 MB/s depending on form and content.

| operation | corpus | MB/s |
|---|---|---|
| normalize nfc | ascii | 2082 |
| normalize nfc | european | 39.5 |
| normalize nfc | cjk | 52.2 |
| normalize nfc | combining | 28.4 |
| normalize nfd | ascii | 2060 |
| normalize nfd | european | 48.7 |
| normalize nfd | cjk | 61.3 |
| normalize nfd | combining | 44.8 |
| normalize nfkc | ascii | 2012 |
| normalize nfkc | european | 39.7 |
| normalize nfkc | cjk | 52.4 |
| normalize nfkc | combining | 28.4 |
| normalize nfkd | ascii | 2010 |
| normalize nfkd | european | 46.1 |
| normalize nfkd | cjk | 59.3 |
| normalize nfkd | combining | 43.4 |
| normalize nfc (into) | ascii | 2021 |
| normalize nfc (into) | european | 29.2 |
| normalize nfc (into) | cjk | 33.8 |
| normalize nfc (into) | combining | 21.8 |

## Claim: the normalizedness check scans ASCII at memory speed

`isNormalized` scans ASCII input at about 7 GB/s and
non-ASCII input at 356-396 MB/s on the corpora below.
Rows whose input is rejected at the first violating code
point measure time to first violation, not full-scan
throughput; those rows are omitted here. The
`isNormalized nfc` figure for the `european` corpus is
such a row in part: the corpus contains decomposed text,
and the figure reflects the scan up to the violations it
contains.

| operation | corpus | MB/s |
|---|---|---|
| isNormalized nfc | ascii | 7117 |
| isNormalized nfc | european | 356 |
| isNormalized nfc | cjk | 396 |
| isNormalized nfkd | ascii | 7059 |

## Claim: segmentation and case operations run at 45-131 MB/s

Word, sentence, and line segmentation and case folding
and mapping process the benchmark corpora at the rates
below; ASCII input is fastest for case operations, and
segmentation rates are comparable across corpora.

| operation | corpus | MB/s |
|---|---|---|
| word segments | ascii | 93.5 |
| word segments | european | 127 |
| word segments | cjk | 131 |
| word segments | combining | 67.0 |
| sentence segments | ascii | 51.5 |
| sentence segments | european | 77.8 |
| sentence segments | cjk | 121 |
| sentence segments | combining | 61.7 |
| line segments | ascii | 52.2 |
| line segments | european | 44.7 |
| line segments | cjk | 50.3 |
| line segments | combining | 54.3 |
| case fold full | ascii | 202 |
| case fold full | european | 100 |
| case fold full | cjk | 110 |
| case fold full | combining | 62.0 |
| case upper | ascii | 200 |
| case upper | european | 97.8 |
| case upper | cjk | 109 |
| case upper | combining | 61.4 |
| case lower | ascii | 102 |
| case lower | european | 61.1 |
| case lower | cjk | 68.9 |
| case lower | combining | 49.9 |
| case title | ascii | 49.5 |
| case title | european | 51.3 |
| case title | cjk | 68.0 |
| case title | combining | 45.9 |

## Claim: collation is allocation-free for short inputs

Sort-key generation and comparison allocate no scratch
space for inputs that fit the internal small buffers;
longer inputs allocate once per operation. Key generation
runs at 10-19 MB/s and comparison at 8-12 MB/s on the
token corpora.

| operation | corpus | MB/s |
|---|---|---|
| collation key tertiary | ascii | 15.1 |
| collation key tertiary | european | 12.6 |
| collation key tertiary | cjk | 18.3 |
| collation key tertiary | combining | 12.0 |
| collation key identical | ascii | 15.0 |
| collation key identical | european | 10.3 |
| collation key identical | cjk | 18.9 |
| collation key identical | combining | 12.3 |
| collation compare tertiary | ascii | 11.3 |
| collation compare tertiary | european | 7.8 |
| collation compare tertiary | cjk | 11.4 |
| collation compare tertiary | combining | 7.7 |
| collation compare identical | ascii | 11.5 |
| collation compare identical | european | 7.9 |
| collation compare identical | cjk | 11.8 |
| collation compare identical | combining | 7.8 |

## Claim: one comparison costs about one sort key

`collateCompare` generates weighted elements for both
inputs and compares level by level, exiting at the first
differing weight; it does not materialize sort keys. On
the token corpora (tokens of about 24 bytes), one
comparison costs about 1.4 times one key generation:
15.1 MB/s for key generation against 11.3 MB/s for
comparison on the `ascii` corpus, where each comparison
processes two tokens. Sorting many strings therefore
amortizes better with precomputed keys (one generation
per string, then bytewise key comparison) than with
repeated `collateCompare` calls, which regenerate
elements on every comparison. `collateCompare` is the
right tool for single comparisons and for inputs whose
keys would not be reused.

## Claim: IDNA conversion runs at 17-31 MB/s

`toAscii` and `toUnicode` process the domain corpora at
the rates below; ASCII domains are fastest.

| operation | corpus | MB/s |
|---|---|---|
| idna toAscii | domains ascii | 26.1 |
| idna toAscii | domains european | 17.2 |
| idna toAscii | domains cjk | 18.3 |
| idna toAscii | domains bidi | 18.1 |
| idna toUnicode | domains ascii | 30.9 |
| idna toUnicode | domains european | 25.0 |
| idna toUnicode | domains cjk | 24.8 |
| idna toUnicode | domains bidi | 22.8 |

## Claim: table size

A ReleaseFast program that uses normalization, collation,
IDNA, and segmentation with all build options enabled
measures 2,115,204 bytes of text+data on the measurement
machine (`size` on an x86_64 Linux binary whose `main`
calls `normalizeAlloc`, `sortKeyAlloc`, `toAsciiAlloc`,
`WordIterator`, and `LineBreakIterator`). Disabling a
build option removes that subsystem's tables from the
binary.

## Claim: build time

A clean-cache `zig build test` (Debug) on the measurement
machine completes in 3 minutes 50 seconds. Test
execution dominates the figure.
