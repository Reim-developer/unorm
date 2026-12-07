# Changelog

## 0.3.0 — 2026-12-07

- Collation (UTS #10): `sortKeyAlloc`, `sortKeyInto`,
  `collateCompare`, and code point variants over the
  DUCET. Sort keys at strengths primary through identical;
  variable weighting alternates non-ignorable, shifted,
  blanked, and shift-trimmed; backwards secondary ordering;
  case level and caseFirst ordering. Contractions use the
  discontiguous extension of S2.1; unassigned and CJK code
  points receive the implicit weights of section 10.1.3
  (Tangut, Nushu, Khitan, core-Han/other-Han split).
  Comparison is invariant under canonical equivalence.
  Conformance: CollationTest_NON_IGNORABLE.txt (206,316
  cases) and CollationTest_SHIFTED.txt (227,831 cases)
  pass in full, including exact sort-key levels. New build
  option `-Dcollation` (default true).
- IDNA (UTS #46): `toAsciiAlloc`, `toUnicodeAlloc`,
  `Into` variants, detailed entry points reporting an
  `IdnaViolations` set, code point variants, and
  `validateDomain`. Processing covers IdnaMappingTable
  mapping (with the transitional U+1E9E special case), NFC
  normalization, Punycode (RFC 3492) A-label conversion,
  and the IDNA2008 validity criteria: hyphen rules,
  leading combining marks, code point status, STD3 rules,
  CONTEXTJ, optional CONTEXTO, RFC 5893 bidi criteria, and
  DNS length limits. Conformance: IdnaTestV2.txt (6,389
  cases) passes in full for toUnicode, toAsciiN, and
  toAsciiT strings and status codes, with the STD3 rules
  on and off. New build option `-Didna` (default true).
- Performance: collation scratch space uses stack-backed
  small buffers and already-NFD input skips the
  normalization pipeline; IDNA mapping and NFC have ASCII
  and already-NFC fast paths and labels are slices of the
  normalized string. `zig build bench` covers collation
  key generation and comparison and IDNA conversion;
  measurements are recorded in docs/performance.md.
- Examples: `collation_sort` and `idna_convert`.
- Regressions 006-009: identical-level code point order,
  shifted quaternary weight of primary-only elements,
  A-labels decoding to empty or all-ASCII labels, and
  Punycode leading-delimiter decoding.

## 0.2.0 — 2026-12-07

- Line breaking (UAX #14): `LineBreakIterator` yields spans
  ending at line-break opportunities, with default
  (non-tailored) behavior including the LB1
  class-resolution rules, LB25 numeric contexts, and the
  LB30a/LB30b regional-indicator and emoji rules.
  Conformance: LineBreakTest.txt (16,672 cases) passes in
  full. Line breaking is included with `-Dsegmentation`.
- Case mapping: `toUpperAlloc`, `toLowerAlloc`, and
  `toTitleAlloc` (full mappings; lowercase applies the
  Final_Sigma rule; titlecase titlecases the first cased
  code point of each word and lowercases the rest),
  per-code-point full and simple mappings (`upperCp`,
  `lowerCp`, `titleCp`, `upperSimpleCp`, `lowerSimpleCp`,
  `titleSimpleCp`), and the streaming `CaseMapper`.
  Language-specific conditional mappings (Lithuanian,
  Turkish, Azerbaijani) are out of scope. New build
  option `-Dcase-mapping` (default true).
- Writer adapter: `Normalizer.writer` exposes the
  streaming normalizer as a `std.Io.Writer`; `finish`
  ends the stream, and `writer_error` reports the
  normalization error behind a `WriteFailed`.
- Runtime form dispatch: `normalizeAllocRuntime`,
  `normalizeIntoRuntime`, and `isNormalizedRuntime`
  accept a runtime-selected form. Under `-Dnfkc=false` a
  compatibility form returns `error.FormDisabled` (or
  `false` from `isNormalizedRuntime`).
- `normalizeInto` normalizes into a caller-supplied buffer
  and returns `error.NoSpaceLeft` when it is too small.
- Source layout regrouped by subsystem (`src/normalize/`,
  `src/fold/`, `src/segment/`, `src/tables/`); no behavior
  change.
- Performance: ASCII fast paths for normalization,
  normalizedness checks, segmentation, and case
  folding/mapping, plus a materializing exact
  normalizedness check. Measured results and method are
  in docs/performance.md (`zig build bench`).
- Fixed: `normalizeInto` with a runtime ill-formed-input
  policy did not compile (regression 004). Segmentation
  spans adjacent to a newline could be masked by eager
  lookahead decoding (regression 005).
- Examples: `line_wrap` (wrapping at line-break
  opportunities) and `case_mapping`.
- Differential corpus extended to case mapping (20,000
  cases, nine columns).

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
