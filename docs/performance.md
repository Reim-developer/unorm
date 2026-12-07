# Performance

This document substantiates the performance characteristics
stated for unorm 0.3.0. Each claim is paired with the
measurement that supports it. No comparison with other
libraries is made.

## Method

- Harness: `bench/bench.zig`, run with `zig build bench`
  (ReleaseFast). Each operation is warmed up once, then
  timed over repeated runs totalling at least 150 ms per
  measurement round; the best of three rounds is reported
  as megabytes of input per second. Output checksums are
  accumulated so the measured work cannot be optimized
  away.
- Corpora: generated deterministically at startup,
  approximately 1 MiB each. `ascii` is English prose with
  digits and punctuation. `european` mixes precomposed and
  decomposed Latin accents, Greek, and Cyrillic. `cjk` is
  Japanese, Chinese, and Korean text. `combining` is
  base letters followed by zero to four combining marks,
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
  v0.3.0 tree. Absolute numbers vary with hardware; the
  ratios between rows are the load-bearing content.

## Claim: ASCII input normalizes at bulk-copy speed

ASCII code points are invariant under all four
normalization forms, have combining class 0, and never
participate in composition as the second element. The
normalizer therefore copies ASCII runs directly, holding
only the last byte of a run as a segment starter so that
following non-starters can compose with it. Measured
effect on the `ascii` corpus, before and after the fast
path (same harness, same machine):

| operation | before (MB/s) | after (MB/s) |
|---|---|---|
| normalize nfc | 19.4 | 2065 |
| normalize nfd | 20.3 | 2062 |
| normalize nfkc | 19.3 | 2024 |
| normalize nfkd | 19.5 | 2061 |
| normalize nfc (into) | 17.4 | 2046 |
| isNormalized nfc | 277 | 8030 |
| isNormalized nfkd | 353 | 9308 |

## Claim: the exact normalizedness check is linear in practice

`isNormalized` first applies the quick-check scan. Input
containing quick-check "maybe" code points falls back to
an exact segment comparison. The exact check materializes
segments of up to 256 decomposed code points and processes
them directly; longer segments use an allocation-free
generator. On the `european` corpus, which is
maybe-heavy, `isNormalized nfc` improved from 33.3 MB/s
to 358 MB/s.

## Claim: segmentation and case mapping have ASCII fast paths

Segmentation class lookups for ASCII use compile-time
tables; the word and sentence engines avoid lookback
scans whose outcome is already determined by the
preceding code point; the line engine treats an ASCII
preceding code point as its own LB9 unit (except the C0
controls, which have class CM) and scans the LB25
numeric context over ASCII bytes directly. Case folding
and case mapping use compile-time ASCII tables (ASCII
mappings are one-to-one, asserted at compile time).
Measured effect:

| operation | corpus | before (MB/s) | after (MB/s) |
|---|---|---|---|
| word segments | ascii | 30.0 | 92.4 |
| word segments | european | 38.9 | 127 |
| sentence segments | ascii | 19.6 | 51.3 |
| sentence segments | european | 28.4 | 79.4 |
| line segments | ascii | 29.8 | 50.3 |
| line segments | european | 38.8 | 43.6 |
| case fold full | ascii | 36.8 | 201 |
| case fold full | european | 56.9 | 106 |
| case upper | ascii | 42.9 | 202 |
| case upper | european | 59.3 | 98.1 |
| case lower | ascii | 30.0 | 103 |
| case lower | european | 42.5 | 61.0 |
| case title | ascii | 29.0 | 50.0 |
| case title | european | 44.3 | 51.6 |

## Claim: collation scratch space is allocation-free for short inputs

Sort-key generation and comparison need three pieces of
scratch space per input: the NFD code points, the weighted
collation elements, and the contraction-removal flags.
These use a small-buffer type with inline stack storage
(128 code points, 192 elements, 256 flags); only inputs
exceeding the stack capacity allocate. Input that is
already in NFD — no code point decomposes canonically and
non-starters are in canonical order — skips the
normalization pipeline after a single scan, which covers
ASCII and CJK text. Measured effect (same harness, same
machine; the combining corpus is dominated by mark
weighting and is unchanged within noise):

| operation | corpus | before (MB/s) | after (MB/s) |
|---|---|---|---|
| collation key tertiary | ascii | 10.3 | 15.8 |
| collation key tertiary | european | 11.3 | 12.3 |
| collation key tertiary | cjk | 16.8 | 17.8 |
| collation compare tertiary | ascii | 6.4 | 11.3 |
| collation compare tertiary | european | 6.5 | 7.7 |
| collation compare tertiary | cjk | 10.0 | 11.4 |

## Claim: one comparison costs about one sort key

`collateCompare` generates weighted elements for both
inputs and compares level by level, exiting at the first
differing weight; it does not materialize sort keys. On
the token corpora (tokens of about 24 bytes), one
comparison costs about 1.4 times one key generation:
15.8 MB/s for key generation against 11.3 MB/s for
comparison on the `ascii` corpus, where each comparison
processes two tokens. Sorting many strings therefore
amortizes better with precomputed keys (one generation
per string, then bytewise key comparison) than with
repeated `collateCompare` calls, which regenerate
elements on every comparison. `collateCompare` is the
right tool for single comparisons and for inputs whose
keys would not be reused.

## Claim: IDNA conversion skips the pipeline for ASCII and already-NFC input

IDNA processing maps code points, normalizes to NFC, and
validates labels. For all-ASCII input the mapping step is
a lowercase-only copy and NFC is the identity. For
non-ASCII input the NFC quick check accepts already-NFC
text (precomposed European, CJK, and Bidi domains in the
corpora) without the full pipeline. Labels are slices of
the normalized string, so splitting allocates nothing per
label, and the NFC validity check runs only for decoded
A-labels (labels split from an NFC string are NFC, since
U+002E is a starter). Measured effect:

| operation | corpus | before (MB/s) | after (MB/s) |
|---|---|---|---|
| idna toAscii | domains ascii | 8.0 | 26.3 |
| idna toAscii | domains european | 6.2 | 18.5 |
| idna toAscii | domains cjk | 6.5 | 19.2 |
| idna toAscii | domains bidi | 6.1 | 18.6 |
| idna toUnicode | domains ascii | 8.9 | 29.6 |
| idna toUnicode | domains european | 9.4 | 23.9 |
| idna toUnicode | domains cjk | 9.6 | 24.4 |
| idna toUnicode | domains bidi | 8.4 | 21.6 |

## Full results

One run of `zig build bench` on the machine above.
Rows for `isNormalized` whose checksum is 0 or small are
early-exit results: the input is rejected at the first
violating code point, so the figure measures time to
first violation, not full-scan throughput, and is not
comparable with the other rows.

| operation | corpus | MB/s |
|---|---|---|
| normalize nfc | ascii | 2011 |
| normalize nfc | european | 38.8 |
| normalize nfc | cjk | 51.3 |
| normalize nfc | combining | 28.3 |
| normalize nfd | ascii | 2062 |
| normalize nfd | european | 47.7 |
| normalize nfd | cjk | 61.5 |
| normalize nfd | combining | 44.6 |
| normalize nfkc | ascii | 2000 |
| normalize nfkc | european | 39.8 |
| normalize nfkc | cjk | 52.1 |
| normalize nfkc | combining | 27.6 |
| normalize nfkd | ascii | 2092 |
| normalize nfkd | european | 46.2 |
| normalize nfkd | cjk | 59.5 |
| normalize nfkd | combining | 43.1 |
| normalize nfc (into) | ascii | 2093 |
| normalize nfc (into) | european | 29.5 |
| normalize nfc (into) | cjk | 32.8 |
| normalize nfc (into) | combining | 22.1 |
| isNormalized nfc | ascii | 9293 |
| isNormalized nfc | european | 349 |
| isNormalized nfc | cjk | 393 |
| word segments | ascii | 94.2 |
| word segments | european | 126 |
| word segments | cjk | 134 |
| word segments | combining | 64.0 |
| sentence segments | ascii | 51.4 |
| sentence segments | european | 80.3 |
| sentence segments | cjk | 118 |
| sentence segments | combining | 62.7 |
| line segments | ascii | 49.1 |
| line segments | european | 44.8 |
| line segments | cjk | 50.9 |
| line segments | combining | 55.0 |
| case fold full | ascii | 197 |
| case fold full | european | 95.8 |
| case fold full | cjk | 98.6 |
| case fold full | combining | 61.7 |
| case upper | ascii | 196 |
| case upper | european | 97.8 |
| case upper | cjk | 103 |
| case upper | combining | 64.4 |
| case lower | ascii | 100 |
| case lower | european | 58.6 |
| case lower | cjk | 69.1 |
| case lower | combining | 49.8 |
| case title | ascii | 49.2 |
| case title | european | 51.3 |
| case title | cjk | 68.8 |
| case title | combining | 45.7 |
| collation key tertiary | ascii | 15.8 |
| collation key tertiary | european | 12.3 |
| collation key tertiary | cjk | 17.8 |
| collation key tertiary | combining | 10.6 |
| collation key identical | ascii | 16.1 |
| collation key identical | european | 9.9 |
| collation key identical | cjk | 18.3 |
| collation key identical | combining | 11.8 |
| collation compare tertiary | ascii | 11.3 |
| collation compare tertiary | european | 7.7 |
| collation compare tertiary | cjk | 11.4 |
| collation compare tertiary | combining | 7.3 |
| collation compare identical | ascii | 11.6 |
| collation compare identical | european | 7.7 |
| collation compare identical | cjk | 11.8 |
| collation compare identical | combining | 7.6 |
| idna toAscii | domains ascii | 26.3 |
| idna toAscii | domains european | 18.5 |
| idna toAscii | domains cjk | 19.2 |
| idna toAscii | domains bidi | 18.6 |
| idna toUnicode | domains ascii | 29.6 |
| idna toUnicode | domains european | 23.9 |
| idna toUnicode | domains cjk | 24.4 |
| idna toUnicode | domains bidi | 21.6 |

## Compile time

The generic reuse in 0.2.0 (segmentation shell, mapping
engine, two-stage tables, compile-time form pipeline)
was measured against 0.1.0 by wall time of a
clean-cache `zig build test`: 110.7 s for 0.1.0 and
113.6 s for the 0.2.0 tree, on the machine above. The
0.3.0 tree, which adds collation and IDNA (DUCET and
IDNA tables through the same two-stage machinery, the
normalization pipeline reused for NFD/NFC front ends, a
generic label iterator and sort-key writer), measured
113.5 s by the same method. Test execution dominates
all three figures; the compile-time cost of the added
subsystems is within the noise of the test run.
