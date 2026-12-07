# Performance

This document substantiates the performance characteristics
stated for unorm 0.2.0. Each claim is paired with the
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
  generated from a fixed seed.
- Machine: AMD EPYC 9D25 (shared virtual CPU), Linux
  x86_64. Compiler: Zig 0.17.0.
- Reproduction: `zig build bench` in a checkout of the
  v0.2.0 tree. Absolute numbers vary with hardware; the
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

## Full results

One run of `zig build bench` on the machine above.
Rows for `isNormalized` whose checksum is 0 or small are
early-exit results: the input is rejected at the first
violating code point, so the figure measures time to
first violation, not full-scan throughput, and is not
comparable with the other rows.

| operation | corpus | MB/s |
|---|---|---|
| normalize nfc | ascii | 2065 |
| normalize nfc | european | 39.4 |
| normalize nfc | cjk | 51.0 |
| normalize nfc | combining | 28.5 |
| normalize nfd | ascii | 2062 |
| normalize nfd | european | 47.6 |
| normalize nfd | cjk | 61.5 |
| normalize nfd | combining | 45.6 |
| normalize nfkc | ascii | 2024 |
| normalize nfkc | european | 36.7 |
| normalize nfkc | cjk | 51.8 |
| normalize nfkc | combining | 27.9 |
| normalize nfkd | ascii | 2061 |
| normalize nfkd | european | 45.8 |
| normalize nfkd | cjk | 59.7 |
| normalize nfkd | combining | 42.8 |
| normalize nfc (into) | ascii | 2046 |
| normalize nfc (into) | european | 28.8 |
| normalize nfc (into) | cjk | 34.2 |
| normalize nfc (into) | combining | 21.9 |
| isNormalized nfc | ascii | 8030 |
| isNormalized nfc | european | 358 |
| isNormalized nfc | cjk | 382 |
| word segments | ascii | 92.4 |
| word segments | european | 127 |
| word segments | cjk | 133 |
| word segments | combining | 66.1 |
| sentence segments | ascii | 51.3 |
| sentence segments | european | 79.4 |
| sentence segments | cjk | 121 |
| sentence segments | combining | 62.3 |
| line segments | ascii | 50.3 |
| line segments | european | 43.6 |
| line segments | cjk | 50.8 |
| line segments | combining | 54.2 |
| case fold full | ascii | 201 |
| case fold full | european | 106 |
| case fold full | cjk | 103 |
| case fold full | combining | 63.8 |
| case upper | ascii | 202 |
| case upper | european | 98.1 |
| case upper | cjk | 99.9 |
| case upper | combining | 62.0 |
| case lower | ascii | 103 |
| case lower | european | 61.0 |
| case lower | cjk | 69.5 |
| case lower | combining | 51.3 |
| case title | ascii | 50.0 |
| case title | european | 51.6 |
| case title | cjk | 70.0 |
| case title | combining | 45.7 |

## Compile time

The generic reuse in 0.2.0 (segmentation shell, mapping
engine, two-stage tables, compile-time form pipeline)
was measured against 0.1.0 by wall time of a
clean-cache `zig build test`: 110.7 s for 0.1.0 and
115.7 s with the generic structure, on the machine
above. Test execution dominates both figures; the
compile-time cost of the generic structure is within
the noise of the test run.
