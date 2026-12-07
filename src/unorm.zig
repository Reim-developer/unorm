//! unorm: Unicode normalization, case folding, and text
//! segmentation for Zig.
//!
//! Normalization implements UAX #15 for all four forms (NFC,
//! NFD, NFKC, NFKD) with a streaming engine whose output is
//! invariant under input chunking. Case folding implements the
//! full and simple mappings of CaseFolding.txt. Segmentation
//! implements UAX #29 word and sentence boundaries. All data is
//! generated at build time from the pinned Unicode Character
//! Database 16.0.0.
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
const normalize_mod = @import("normalize.zig");
const casefold_mod = @import("casefold.zig");
const segment_mod = @import("segment.zig");

/// The pinned Unicode version of the generated data tables.
pub const unicode_version = "16.0.0";

/// Normalization forms (UAX #15).
pub const Form = normalize_mod.Form;

/// Policy for ill-formed UTF-8 input.
pub const InvalidUtf8Policy = utf8_mod.InvalidUtf8Policy;

/// Errors reported by normalization operations.
pub const NormalizeError = normalize_mod.Error;

/// Normalize `input` to `form`, allocating the result with
/// `allocator`. The caller owns the returned slice.
pub const normalizeAlloc = normalize_mod.normalizeAlloc;

/// Normalize `input` to `form` into `out`, returning the number
/// of bytes written. Fails with error.NoSpaceLeft when `out` is
/// too small.
pub const normalizeInto = normalize_mod.normalizeInto;

/// Returns true when `input` is in normalization form `form`.
/// Ill-formed UTF-8 input returns false.
pub const isNormalized = normalize_mod.isNormalized;

/// Options for the streaming normalizer.
pub const NormalizerOptions = normalize_mod.NormalizerOptions;

/// Streaming normalizer for one normalization form. See
/// `NormalizerOptions` for capacity and UTF-8 policy.
pub const Normalizer = normalize_mod.Normalizer;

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

/// A byte span of segmented input.
pub const Span = segment_mod.Span;

/// Iterator over UAX #29 word segments.
pub const WordIterator = segment_mod.WordIterator;

/// Iterator over UAX #29 sentence segments.
pub const SentenceIterator = segment_mod.SentenceIterator;

/// True when the segment is word-like (letters, numbers, or
/// Katakana), as opposed to whitespace or punctuation.
pub const isWordSegment = segment_mod.isWordSegment;

/// Returns true when `bytes` is well-formed UTF-8.
pub const isValidUtf8 = utf8_mod.isValid;

test {
    std.testing.refAllDecls(@This());
    _ = utf8_mod;
    _ = normalize_mod;
    _ = casefold_mod;
    _ = segment_mod;
}
