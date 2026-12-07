//! unorm: Unicode normalization, case folding, text
//! segmentation, collation, and IDNA processing for Zig.
//!
//! Normalization implements UAX #15 for all four forms (NFC,
//! NFD, NFKC, NFKD) with a streaming engine whose output is
//! invariant under input chunking. Case folding implements the
//! full and simple mappings of CaseFolding.txt; case mapping
//! implements uppercase, lowercase (with Final_Sigma), and
//! titlecase conversion. Segmentation implements UAX #29 word
//! and sentence boundaries and UAX #14 line breaking.
//! Collation implements the Unicode Collation Algorithm
//! (UTS #10) over the DUCET. IDNA processing implements
//! UTS #46 with the IDNA2008 validity criteria. All data
//! is generated at build time from the pinned Unicode
//! Character Database 18.0.0.
//!
//! Quick start:
//!
//! ```zig
//! const unorm = @import("unorm");
//! const nfc = try unorm.normalizeAlloc(allocator, .nfc, input, .strict);
//! defer allocator.free(nfc);
//! ```

const std = @import("std");

const utf8_mod = @import("utf8.zig");
const normalize_mod = @import("normalize/normalize.zig");
const streaming_mod = @import("normalize/streaming.zig");
const quick_check_mod = @import("normalize/quick_check.zig");
const casefold_mod = @import("fold/casefold.zig");
const case_mapping_mod = @import("fold/case_mapping.zig");
const mapping_mod = @import("fold/mapping.zig");
const segment_shell = @import("segment/shell.zig");
const word_mod = @import("segment/word.zig");
const sentence_mod = @import("segment/sentence.zig");
const line_mod = @import("segment/line.zig");
const collate_mod = @import("collate/collate.zig");
const idna_mod = @import("idna/idna.zig");
const punycode_mod = @import("idna/punycode.zig");

/// The pinned Unicode version of the generated data tables.
pub const unicode_version = "18.0.0";

/// Normalization forms (UAX #15).
pub const Form = normalize_mod.Form;

/// Policy for ill-formed UTF-8 input.
pub const InvalidUtf8Policy = utf8_mod.InvalidUtf8Policy;

/// Errors reported by normalization operations.
pub const NormalizeError = normalize_mod.Error;

/// Errors reported by case folding and case mapping.
pub const MappingError = case_mapping_mod.Error;

/// Normalize `input` to `form`, allocating the result with
/// `allocator`. The caller owns the returned slice.
pub const normalizeAlloc = normalize_mod.normalizeAlloc;

/// Normalize `input` to a runtime-selected `form`, allocating
/// the result. A compatibility form selected when the package
/// was built with -Dnfkc=false returns error.FormDisabled.
pub const normalizeAllocRuntime = normalize_mod.normalizeAllocRuntime;

/// Normalize `input` to `form` into `out`, returning the number
/// of bytes written. Fails with error.NoSpaceLeft when `out` is
/// too small.
pub const normalizeInto = streaming_mod.normalizeInto;

/// Normalize `input` to a runtime-selected `form` into `out`.
pub const normalizeIntoRuntime = streaming_mod.normalizeIntoRuntime;

/// Returns true when `input` is in normalization form `form`.
/// Ill-formed UTF-8 input returns false.
pub const isNormalized = quick_check_mod.isNormalized;

/// Returns true when `input` is in a runtime-selected
/// normalization form.
pub const isNormalizedRuntime = quick_check_mod.isNormalizedRuntime;

/// Options for the streaming normalizer.
pub const NormalizerOptions = streaming_mod.NormalizerOptions;

/// Streaming normalizer for one normalization form. See
/// `NormalizerOptions` for capacity and UTF-8 policy.
pub const Normalizer = streaming_mod.Normalizer;

/// Fold `input` with full case folding (CaseFolding.txt status
/// C and F mappings), allocating the result.
pub const foldFullAlloc = casefold_mod.foldFullAlloc;

/// Fold `input` with simple case folding (status C and S
/// mappings), allocating the result.
pub const foldSimpleAlloc = casefold_mod.foldSimpleAlloc;

/// Full case folding of one code point into `buf`.
pub const foldFullCp = casefold_mod.foldFullCp;

/// Simple case folding of one code point.
pub const foldSimpleCp = casefold_mod.foldSimpleCp;

/// Streaming full case folder.
pub const CaseFolder = casefold_mod.CaseFolder;

/// Case mapping kinds (upper, lower, title).
pub const CaseKind = case_mapping_mod.CaseKind;

/// Uppercase `input`, allocating the result.
pub const toUpperAlloc = case_mapping_mod.toUpperAlloc;

/// Lowercase `input` (with the Final_Sigma rule),
/// allocating the result.
pub const toLowerAlloc = case_mapping_mod.toLowerAlloc;

/// Titlecase `input`, allocating the result.
pub const toTitleAlloc = case_mapping_mod.toTitleAlloc;

/// Full uppercase mapping of one code point into `buf`.
pub const upperCp = case_mapping_mod.upperCp;

/// Full lowercase mapping of one code point into `buf`
/// (context-free; Final_Sigma applies only to strings).
pub const lowerCp = case_mapping_mod.lowerCp;

/// Full titlecase mapping of one code point into `buf`.
pub const titleCp = case_mapping_mod.titleCp;

/// Simple uppercase mapping of one code point.
pub const upperSimpleCp = case_mapping_mod.upperSimpleCp;

/// Simple lowercase mapping of one code point.
pub const lowerSimpleCp = case_mapping_mod.lowerSimpleCp;

/// Simple titlecase mapping of one code point.
pub const titleSimpleCp = case_mapping_mod.titleSimpleCp;

/// Options for the streaming case mapper.
pub const CaseMapperOptions = case_mapping_mod.CaseMapperOptions;

/// Streaming case mapper for one mapping kind.
pub const CaseMapper = case_mapping_mod.CaseMapper;

/// Maximum length of a full uppercase mapping.
pub const max_upper_len = case_mapping_mod.max_upper_len;

/// Maximum length of a full lowercase mapping.
pub const max_lower_len = case_mapping_mod.max_lower_len;

/// Maximum length of a full titlecase mapping.
pub const max_title_len = case_mapping_mod.max_title_len;

/// Maximum length of a full case folding.
pub const max_fold_len = casefold_mod.max_fold_len;

/// A byte span of segmented input.
pub const Span = segment_shell.Span;

/// Iterator over UAX #29 word segments.
pub const WordIterator = word_mod.WordIterator;

/// Iterator over UAX #29 sentence segments.
pub const SentenceIterator = sentence_mod.SentenceIterator;

/// Iterator over line segments (UAX #14 line break
/// opportunities).
pub const LineBreakIterator = line_mod.LineBreakIterator;

/// True when the segment is word-like (letters, numbers, or
/// Katakana), as opposed to whitespace or punctuation.
pub const isWordSegment = word_mod.isWordSegment;

/// Collation strength (UTS #10).
pub const CollationStrength = collate_mod.Strength;

/// Collation variable weighting (UTS #10 Section 4).
pub const CollationAlternate = collate_mod.Alternate;

/// Collation case ordering.
pub const CollationCaseFirst = collate_mod.CaseFirst;

/// Collation options.
pub const CollationOptions = collate_mod.Options;

/// Errors reported by collation operations.
pub const CollationError = collate_mod.Error;

/// Build the UCA sort key of `input` under `options`,
/// allocating the result. Sort keys built under equal
/// options compare bytewise in collation order.
pub const sortKeyAlloc = collate_mod.sortKeyAlloc;

/// Build the UCA sort key of `input` under `options` into
/// `buf`.
pub const sortKeyInto = collate_mod.sortKeyInto;

/// Compare two strings under the UCA without materializing
/// sort keys.
pub const collateCompare = collate_mod.compare;

/// Build the UCA sort key of a code point sequence,
/// allocating the result.
pub const sortKeyCodePointsAlloc = collate_mod.sortKeyCodePointsAlloc;

/// Build the UCA sort key of a code point sequence into
/// `buf`.
pub const sortKeyCodePointsInto = collate_mod.sortKeyCodePointsInto;

/// Compare two code point sequences under the UCA without
/// materializing sort keys.
pub const collateCompareCodePoints = collate_mod.compareCodePoints;

/// IDNA processing options (UTS #46).
pub const IdnaOptions = idna_mod.Options;

/// IDNA violations found during processing.
pub const IdnaViolations = idna_mod.Violations;

/// Errors reported by IDNA operations.
pub const IdnaError = idna_mod.Error;

/// IDNA detailed conversion result (text and violations).
pub const IdnaDetailedResult = idna_mod.DetailedResult;

/// IDNA detailed code point conversion result.
pub const IdnaCodePointResult = idna_mod.CodePointResult;

/// Convert a domain name to its Unicode form (UTS #46),
/// allocating the result.
pub const toUnicodeAlloc = idna_mod.toUnicodeAlloc;

/// Convert a domain name to its ASCII form (UTS #46),
/// allocating the result.
pub const toAsciiAlloc = idna_mod.toAsciiAlloc;

/// Convert a domain name to its Unicode form into `buf`.
pub const toUnicodeInto = idna_mod.toUnicodeInto;

/// Convert a domain name to its ASCII form into `buf`.
pub const toAsciiInto = idna_mod.toAsciiInto;

/// Convert a domain name to its Unicode form, reporting
/// every violation found.
pub const toUnicodeDetailedAlloc = idna_mod.toUnicodeDetailedAlloc;

/// Convert a domain name to its ASCII form, reporting
/// every violation found.
pub const toAsciiDetailedAlloc = idna_mod.toAsciiDetailedAlloc;

/// Convert a code point sequence to its Unicode form,
/// reporting every violation found.
pub const toUnicodeCodePointsAlloc = idna_mod.toUnicodeCodePointsAlloc;

/// Convert a code point sequence to its ASCII form,
/// reporting every violation found.
pub const toAsciiCodePointsAlloc = idna_mod.toAsciiCodePointsAlloc;

/// Validate a domain name, returning every violation
/// found.
pub const validateDomain = idna_mod.validateDomain;

/// Returns true when `bytes` is well-formed UTF-8.
pub const isValidUtf8 = utf8_mod.isValid;

test {
    std.testing.refAllDecls(@This());
    _ = utf8_mod;
    _ = normalize_mod;
    _ = streaming_mod;
    _ = quick_check_mod;
    _ = casefold_mod;
    _ = case_mapping_mod;
    _ = mapping_mod;
    _ = segment_shell;
    _ = word_mod;
    _ = sentence_mod;
    _ = line_mod;
    _ = collate_mod;
    _ = idna_mod;
    _ = punycode_mod;
}
