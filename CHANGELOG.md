# Changelog

## 0.1.0 — 2026-12-07

Initial release.

- Normalization forms NFC, NFD, NFKC, NFKD (UAX #15) with
  whole-slice and streaming APIs. Streaming memory is bounded
  by a configurable segment capacity; output is invariant
  under input chunking.
- `isNormalized` quick-check with exact fallback.
- Full and simple case folding (CaseFolding.txt C/F/S
  mappings).
- Word and sentence segmentation (UAX #29 default rules).
- Ill-formed UTF-8 policies: strict (error) and replace
  (maximal-subpart U+FFFD substitution).
- Unicode 16.0.0 data, tables generated at build time from
  vendored UCD files. Build options select NFKC/NFKD, case
  folding, and segmentation table sets.
- Conformance: NormalizationTest.txt (19,965 cases),
  WordBreakTest.txt (1,826 cases), SentenceBreakTest.txt
  (512 cases) pass in full.
- Requires Zig 0.17.0 or later.
