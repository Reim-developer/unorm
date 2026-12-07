//! Internationalized Domain Names (UTS #46): mapping,
//! normalization, and validation of domain names, with
//! conversion between Unicode (U-label) and ASCII
//! (A-label) forms.
//!
//! Processing follows UTS #46 Section 4: each code point
//! is mapped through the IdnaMappingTable, the result is
//! normalized to NFC through the normalization pipeline,
//! split into labels, and each label is converted and
//! validated against the criteria of Section 4.1
//! (hyphen rules, leading combining marks, code point
//! status, the CONTEXTJ rules of RFC 5892 Appendix A, and
//! the bidi criteria of RFC 5893). A-labels are decoded
//! with Punycode (RFC 3492) and validated under
//! nontransitional processing.
//!
//! The detailed entry points always produce a converted
//! result and report every violation found, mirroring
//! UTS #46 Section 4.3. The strict entry points return
//! the first violation class as an error.

const std = @import("std");
const Allocator = std.mem.Allocator;
const utf8 = @import("../utf8.zig");
const ud = @import("../tables/unicode_data.zig");
const normalize_mod = @import("../normalize/normalize.zig");
const quick_check_mod = @import("../normalize/quick_check.zig");
const punycode = @import("punycode.zig");
const build_options = @import("build_options");

fn requireEnabled() void {
    if (comptime !build_options.enable_idna) {
        @compileError("unorm: IDNA used but the package was built with -Didna=false");
    }
}

/// IDNA processing options (UTS #46 Section 4 inputs).
pub const Options = struct {
    /// Transitional processing: deviation code points are
    /// mapped (U+00DF to "ss", U+03C2 to U+03C3, U+200C
    /// and U+200D removed) instead of kept. The UTS #46
    /// default is nontransitional.
    transitional: bool = false,
    /// Apply the STD3 ASCII rules: ASCII code points in a
    /// label must be letters, digits, or hyphen
    /// (Section 4.1 step 7.3).
    use_std3_ascii_rules: bool = false,
    /// Apply the hyphen rules of Section 4.1 steps 2
    /// and 3. When false, step 4 applies instead: a label
    /// must not begin with "xn--".
    check_hyphens: bool = true,
    /// Apply the bidi criteria of RFC 5893 to labels of
    /// a Bidi domain name (Section 4.1 step 9).
    check_bidi: bool = true,
    /// Apply the CONTEXTJ rules of RFC 5892 Appendix A
    /// (Section 4.1 step 8).
    check_joiners: bool = true,
    /// Apply the CONTEXTO rules of RFC 5892 Appendix A.
    /// UTS #46 validity criteria cover CONTEXTJ only;
    /// CONTEXTO is registry policy, so it is off by
    /// default.
    check_contexto: bool = false,
    /// Verify DNS length limits in toAscii: each A-label
    /// is 1..63 octets and the domain, excluding the root
    /// label and its dot, is 1..253 octets (Section 4.2
    /// step 4).
    verify_dns_length: bool = true,
    /// Suppress errors from failed Punycode decoding of
    /// A-labels (Section 4 step 4.2).
    ignore_invalid_punycode: bool = false,
};

/// The set of violations found during processing. Field
/// names correspond to the status codes of IdnaTestV2,
/// noted in each comment.
pub const Violations = struct {
    /// P4: an A-label contains non-ASCII, fails Punycode
    /// decoding, or decodes to an empty or all-ASCII
    /// label.
    punycode: bool = false,
    /// V1: a label is not in NFC.
    not_nfc: bool = false,
    /// V2: U+002D in both the third and fourth positions
    /// of a label.
    hyphen_positions_34: bool = false,
    /// V3: a label begins or ends with U+002D.
    hyphen_edge: bool = false,
    /// V4: a label begins with "xn--" where that is
    /// prohibited (decoded labels, and all labels when
    /// hyphen checking is off).
    xn_prefix: bool = false,
    /// V5: a label contains U+002E.
    dot_in_label: bool = false,
    /// V6: a label begins with a combining mark.
    leading_mark: bool = false,
    /// V7: a label contains a code point whose
    /// IdnaMappingTable status is not valid (or deviation
    /// under nontransitional processing).
    disallowed: bool = false,
    /// U1: a label contains an ASCII code point outside
    /// [a-z0-9-] under the STD3 rules.
    std3: bool = false,
    /// B1: the first code point of a label in a Bidi
    /// domain name is not L, R, or AL.
    bidi_1: bool = false,
    /// B2: an RTL label contains a code point outside
    /// {R, AL, AN, EN, ES, CS, ET, ON, BN, NSM}.
    bidi_2: bool = false,
    /// B3: an RTL label does not end with R, AL, EN, or
    /// AN followed by zero or more NSM.
    bidi_3: bool = false,
    /// B4: an RTL label contains both EN and AN.
    bidi_4: bool = false,
    /// B5: an LTR label contains a code point outside
    /// {L, EN, ES, CS, ET, ON, BN, NSM}.
    bidi_5: bool = false,
    /// B6: an LTR label does not end with L or EN
    /// followed by zero or more NSM.
    bidi_6: bool = false,
    /// C1: U+200C fails the CONTEXTJ rule (RFC 5892
    /// Appendix A.1).
    contextj_zwnj: bool = false,
    /// C2: U+200D fails the CONTEXTJ rule (Appendix A.2).
    contextj_zwj: bool = false,
    /// C3: U+00B7 fails the CONTEXTO rule (Appendix A.3).
    contexto_middle_dot: bool = false,
    /// C4: U+0375 fails the CONTEXTO rule (Appendix A.4).
    contexto_greek_numeral: bool = false,
    /// C5: U+05F3 fails the CONTEXTO rule (Appendix A.5).
    contexto_geresh: bool = false,
    /// C6: U+05F4 fails the CONTEXTO rule (Appendix A.6).
    contexto_gershayim: bool = false,
    /// C7: U+30FB fails the CONTEXTO rule (Appendix A.7).
    contexto_katakana_dot: bool = false,
    /// C8: an Arabic-Indic digit appears in a label with
    /// Extended Arabic-Indic digits (Appendix A.8).
    contexto_arabic_indic: bool = false,
    /// C9: an Extended Arabic-Indic digit appears in a
    /// label with Arabic-Indic digits (Appendix A.9).
    contexto_extended_arabic_indic: bool = false,
    /// A3: Punycode encoding of a label failed in
    /// toAscii.
    punycode_encode: bool = false,
    /// A4_1: the domain length excluding the root label
    /// and its dot is outside 1..253 octets.
    domain_length: bool = false,
    /// A4_2: a label length is outside 1..63 octets in
    /// toAscii.
    label_length: bool = false,
    /// X4_2: an empty label other than a trailing root
    /// label in toUnicode.
    empty_label: bool = false,

    pub fn any(self: Violations) bool {
        inline for (@typeInfo(Violations).@"struct".field_names) |name| {
            if (@field(self, name)) return true;
        }
        return false;
    }

    pub fn count(self: Violations) usize {
        var n: usize = 0;
        inline for (@typeInfo(Violations).@"struct".field_names) |name| {
            if (@field(self, name)) n += 1;
        }
        return n;
    }
};

pub const Error = error{
    /// Input is not well-formed UTF-8.
    InvalidUtf8,
    /// A code point argument exceeds U+10FFFF.
    InvalidCodePoint,
    /// An A-label failed Punycode processing, or Punycode
    /// encoding failed.
    PunycodeError,
    /// A label contains a disallowed code point.
    DisallowedCodePoint,
    /// A label violates the STD3 ASCII rules.
    Std3Violation,
    /// A label is not in NFC.
    NotNormalized,
    /// A label begins with a combining mark.
    LeadingCombiningMark,
    /// A label violates a hyphen rule or begins with
    /// "xn--" where prohibited.
    HyphenViolation,
    /// A label contains U+002E.
    DotInLabel,
    /// A label violates a CONTEXTJ or CONTEXTO rule.
    ContextViolation,
    /// A label violates a bidi criterion.
    BidiViolation,
    /// The domain contains an empty label other than a
    /// trailing root label.
    EmptyLabel,
    /// A label exceeds 63 octets (or is empty) in
    /// toAscii.
    LabelTooLong,
    /// The domain exceeds 253 octets excluding the root
    /// label and its dot (or is empty) in toAscii.
    DomainTooLong,
    /// The output buffer is too small.
    NoSpaceLeft,
};

/// The result of a detailed conversion: the converted
/// text and every violation found. The caller owns
/// `text`.
pub const DetailedResult = struct {
    text: []u8,
    violations: Violations,
};

/// The result of a detailed code point conversion. The
/// caller owns `code_points`.
pub const CodePointResult = struct {
    code_points: []u21,
    violations: Violations,
};

// ---------------------------------------------------------------------
// Processing internals
// ---------------------------------------------------------------------

const Label = struct {
    /// Label code points: a slice of the normalized
    /// string, or the owned decoded replacement.
    cps: []const u21,
    /// Owned decoded replacement, when the label came
    /// from A-label decoding.
    owned: ?[]u21 = null,
    /// False when A-label processing recorded an error
    /// and skipped validation (Section 4 steps 4.1-4.3).
    validated: bool = true,
    /// True when the label came from A-label decoding.
    decoded: bool = false,
};

const Processed = struct {
    labels: std.ArrayList(Label),
    /// The normalized string backing the label slices.
    nfc: []u21,
    violations: Violations,

    fn deinit(self: *Processed, allocator: Allocator) void {
        for (self.labels.items) |*label| {
            if (label.owned) |owned| allocator.free(owned);
        }
        self.labels.deinit(allocator);
        allocator.free(self.nfc);
    }
};

fn isSurrogate(cp: u21) bool {
    return cp >= 0xD800 and cp <= 0xDFFF;
}

/// NFC code points of `cps`. Surrogate code points pass
/// through as starters (they have combining class 0 and
/// no decomposition), which keeps the result identical to
/// normalizing the scalar runs around them.
fn nfcCodePoints(allocator: Allocator, cps: []const u21) Allocator.Error![]u21 {
    // ASCII fast path: ASCII is invariant under NFC.
    if (allAscii(cps)) return allocator.dupe(u21, cps);
    // Already-NFC fast path: the quick check accepts
    // most precomposed text without the full pipeline.
    {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(allocator);
        for (cps) |cp| {
            if (isSurrogate(cp)) break;
            var enc: [4]u8 = undefined;
            const len = utf8.encode(cp, &enc);
            try bytes.appendSlice(allocator, enc[0..len]);
        } else {
            if (quick_check_mod.isNormalized(.nfc, bytes.items)) {
                return allocator.dupe(u21, cps);
            }
        }
    }
    var out: std.ArrayList(u21) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < cps.len) {
        if (isSurrogate(cps[i])) {
            try out.append(allocator, cps[i]);
            i += 1;
            continue;
        }
        var j = i;
        while (j < cps.len and !isSurrogate(cps[j])) j += 1;
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(allocator);
        for (cps[i..j]) |cp| {
            var enc: [4]u8 = undefined;
            const len = utf8.encode(cp, &enc);
            try bytes.appendSlice(allocator, enc[0..len]);
        }
        const nfc = normalize_mod.normalizeAlloc(allocator, .nfc, bytes.items, .strict) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };
        defer allocator.free(nfc);
        var k: usize = 0;
        while (k < nfc.len) {
            const ok = utf8.decode(nfc[k..]).ok;
            try out.append(allocator, ok.cp);
            k += ok.len;
        }
        i = j;
    }
    return out.toOwnedSlice(allocator);
}

fn isNfc(allocator: Allocator, cps: []const u21) Allocator.Error!bool {
    const nfc = try nfcCodePoints(allocator, cps);
    defer allocator.free(nfc);
    return std.mem.eql(u21, nfc, cps);
}

/// Generic label iterator over a code point sequence:
/// yields the labels split at U+002E, including empty
/// labels and a trailing empty root label.
const LabelIterator = struct {
    cps: []const u21,
    pos: usize = 0,
    done: bool = false,

    fn next(self: *LabelIterator) ?[]const u21 {
        if (self.done) return null;
        const start = self.pos;
        while (self.pos < self.cps.len and self.cps[self.pos] != 0x2E) self.pos += 1;
        const label = self.cps[start..self.pos];
        if (self.pos < self.cps.len) {
            self.pos += 1; // consume the dot
        } else {
            self.done = true;
        }
        return label;
    }
};

fn startsWithXnPrefix(cps: []const u21) bool {
    if (cps.len < 4) return false;
    return cps[0] == 'x' and cps[1] == 'n' and cps[2] == '-' and cps[3] == '-';
}

fn startsWithXnPrefixFolded(cps: []const u21) bool {
    if (cps.len < 4) return false;
    const lower = struct {
        fn f(cp: u21) u21 {
            return if (cp >= 'A' and cp <= 'Z') cp + 32 else cp;
        }
    }.f;
    return lower(cps[0]) == 'x' and lower(cps[1]) == 'n' and cps[2] == '-' and cps[3] == '-';
}

fn allAscii(cps: []const u21) bool {
    for (cps) |cp| {
        if (cp >= 0x80) return false;
    }
    return true;
}

/// Section 4 step 1: map each code point through the
/// IdnaMappingTable.
fn mapCodePoints(allocator: Allocator, options: Options, input: []const u21) Allocator.Error![]u21 {
    // ASCII fast path: the only ASCII mapping is
    // uppercase to lowercase (every other ASCII code
    // point is valid in the mapping table).
    if (allAscii(input)) {
        const out = try allocator.alloc(u21, input.len);
        for (input, 0..) |cp, i| {
            out[i] = if (cp >= 'A' and cp <= 'Z') cp + 32 else cp;
        }
        return out;
    }
    var out: std.ArrayList(u21) = .empty;
    errdefer out.deinit(allocator);
    for (input) |cp| {
        // Section 4 step 1 transitional special case:
        // U+1E9E maps to "ss" (its table mapping to U+00DF
        // would otherwise stop at the deviation).
        if (options.transitional and cp == 0x1E9E) {
            try out.appendSlice(allocator, &.{ 's', 's' });
            continue;
        }
        switch (ud.idnaStatus(cp)) {
            .valid, .disallowed => try out.append(allocator, cp),
            .ignored => {},
            .mapped => {
                if (ud.idnaMapping(cp)) |mapping| {
                    try out.appendSlice(allocator, mapping);
                }
            },
            .deviation => {
                if (options.transitional) {
                    if (ud.idnaMapping(cp)) |mapping| {
                        try out.appendSlice(allocator, mapping);
                    }
                } else {
                    try out.append(allocator, cp);
                }
            },
        }
    }
    return out.toOwnedSlice(allocator);
}

/// CONTEXTJ and CONTEXTO checks (RFC 5892 Appendix A) for
/// one label.
fn checkContext(label: []const u21, options: Options, violations: *Violations) void {
    if (options.check_joiners) {
        for (label, 0..) |cp, i| {
            if (cp == 0x200C) {
                // A.1 ZWNJ.
                const virama_before = i > 0 and ud.ccc(label[i - 1]) == 9;
                if (!virama_before) {
                    var back_ok = false;
                    var j = i;
                    while (j > 0) {
                        j -= 1;
                        switch (ud.joiningType(label[j])) {
                            .t => continue,
                            .l, .d => back_ok = true,
                            else => {},
                        }
                        break;
                    }
                    var fwd_ok = false;
                    var k = i + 1;
                    while (k < label.len) : (k += 1) {
                        switch (ud.joiningType(label[k])) {
                            .t => continue,
                            .r, .d => fwd_ok = true,
                            else => {},
                        }
                        break;
                    }
                    if (!(back_ok and fwd_ok)) violations.contextj_zwnj = true;
                }
            } else if (cp == 0x200D) {
                // A.2 ZWJ.
                if (!(i > 0 and ud.ccc(label[i - 1]) == 9)) violations.contextj_zwj = true;
            }
        }
    }
    if (options.check_contexto) {
        var has_arabic_indic = false;
        var has_extended_arabic_indic = false;
        var has_japanese = false;
        for (label) |cp| {
            if (cp >= 0x0660 and cp <= 0x0669) has_arabic_indic = true;
            if (cp >= 0x06F0 and cp <= 0x06F9) has_extended_arabic_indic = true;
            switch (ud.scriptClass(cp)) {
                .hiragana, .katakana, .han => has_japanese = true,
                else => {},
            }
        }
        for (label, 0..) |cp, i| {
            switch (cp) {
                0x00B7 => {
                    // A.3: 'l' on both sides.
                    const ok = i > 0 and i + 1 < label.len and
                        label[i - 1] == 'l' and label[i + 1] == 'l';
                    if (!ok) violations.contexto_middle_dot = true;
                },
                0x0375 => {
                    // A.4: Greek after.
                    const ok = i + 1 < label.len and ud.scriptClass(label[i + 1]) == .greek;
                    if (!ok) violations.contexto_greek_numeral = true;
                },
                0x05F3 => {
                    // A.5: Hebrew before.
                    const ok = i > 0 and ud.scriptClass(label[i - 1]) == .hebrew;
                    if (!ok) violations.contexto_geresh = true;
                },
                0x05F4 => {
                    // A.6: Hebrew before.
                    const ok = i > 0 and ud.scriptClass(label[i - 1]) == .hebrew;
                    if (!ok) violations.contexto_gershayim = true;
                },
                0x30FB => {
                    // A.7: Hiragana, Katakana, or Han in label.
                    if (!has_japanese) violations.contexto_katakana_dot = true;
                },
                else => {
                    if (cp >= 0x0660 and cp <= 0x0669) {
                        // A.8.
                        if (has_extended_arabic_indic) violations.contexto_arabic_indic = true;
                    } else if (cp >= 0x06F0 and cp <= 0x06F9) {
                        // A.9.
                        if (has_arabic_indic) violations.contexto_extended_arabic_indic = true;
                    }
                },
            }
        }
    }
}

/// The Section 4.1 validity criteria other than the bidi
/// criteria (which need the whole domain).
fn validateLabel(
    allocator: Allocator,
    options: Options,
    label: []const u21,
    transitional_status: bool,
    was_decoded: bool,
    violations: *Violations,
) Allocator.Error!void {
    if (label.len == 0) return;
    // Step 1: NFC. Labels split from the normalized
    // string are NFC by construction ('.' is a starter,
    // so no segment crosses a label boundary); only
    // decoded labels need the check.
    if (was_decoded and !try isNfc(allocator, label)) violations.not_nfc = true;
    // Steps 2-4: hyphens.
    if (options.check_hyphens) {
        if (label.len >= 4 and label[2] == '-' and label[3] == '-') {
            violations.hyphen_positions_34 = true;
        }
        if (label[0] == '-' or label[label.len - 1] == '-') {
            violations.hyphen_edge = true;
        }
    }
    if ((was_decoded or !options.check_hyphens) and startsWithXnPrefixFolded(label)) {
        violations.xn_prefix = true;
    }
    // Step 5: no U+002E.
    for (label) |cp| {
        if (cp == 0x2E) violations.dot_in_label = true;
    }
    // Step 6: no leading combining mark.
    if (ud.isMark(label[0])) violations.leading_mark = true;
    // Step 7: code point status; step 7.3: STD3.
    for (label) |cp| {
        const status = ud.idnaStatus(cp);
        const ok = status == .valid or (!transitional_status and status == .deviation);
        if (!ok) violations.disallowed = true;
        if (options.use_std3_ascii_rules and cp < 0x80) {
            const std3_ok = (cp >= 'a' and cp <= 'z') or (cp >= '0' and cp <= '9') or cp == '-';
            if (!std3_ok) violations.std3 = true;
        }
    }
    // Step 8: CONTEXTJ (and CONTEXTO when enabled).
    checkContext(label, options, violations);
}

/// RFC 5893 bidi criteria for one label of a Bidi domain
/// name.
fn checkBidiLabel(label: []const u21, violations: *Violations) void {
    if (label.len == 0) return;
    const first = ud.bidiClass(label[0]);
    const rtl = switch (first) {
        .r, .al => true,
        .l => false,
        else => {
            violations.bidi_1 = true;
            return;
        },
    };
    // Last code point that is not NSM.
    var last: ud.BidiClass = first;
    var has_en = false;
    var has_an = false;
    for (label) |cp| {
        const bc = ud.bidiClass(cp);
        if (bc != .nsm) last = bc;
        if (bc == .en) has_en = true;
        if (bc == .an) has_an = true;
        if (rtl) {
            switch (bc) {
                .r, .al, .an, .en, .es, .cs, .et, .on, .bn, .nsm => {},
                else => violations.bidi_2 = true,
            }
        } else {
            switch (bc) {
                .l, .en, .es, .cs, .et, .on, .bn, .nsm => {},
                else => violations.bidi_5 = true,
            }
        }
    }
    if (rtl) {
        switch (last) {
            .r, .al, .en, .an => {},
            else => violations.bidi_3 = true,
        }
        if (has_en and has_an) violations.bidi_4 = true;
    } else {
        switch (last) {
            .l, .en => {},
            else => violations.bidi_6 = true,
        }
    }
}

fn isBidiDomain(labels: []const Label) bool {
    for (labels) |label| {
        for (label.cps) |cp| {
            switch (ud.bidiClass(cp)) {
                .r, .al, .an => return true,
                else => {},
            }
        }
    }
    return false;
}

/// UTS #46 Section 4 processing: map, normalize, split,
/// convert and validate each label. Mode-specific checks
/// (empty labels, lengths, encoding) are applied by the
/// callers.
fn processDomain(allocator: Allocator, options: Options, input: []const u21) (Error || Allocator.Error)!Processed {
    for (input) |cp| {
        if (cp > 0x10FFFF) return error.InvalidCodePoint;
    }
    var violations = Violations{};
    const mapped = try mapCodePoints(allocator, options, input);
    defer allocator.free(mapped);
    const nfc = try nfcCodePoints(allocator, mapped);
    errdefer allocator.free(nfc);

    var labels: std.ArrayList(Label) = .empty;
    errdefer {
        for (labels.items) |*label| {
            if (label.owned) |owned| allocator.free(owned);
        }
        labels.deinit(allocator);
    }
    var it = LabelIterator{ .cps = nfc };
    while (it.next()) |slice| {
        try labels.append(allocator, .{ .cps = slice });
    }

    // Step 4: convert and validate each label.
    for (labels.items) |*label| {
        if (startsWithXnPrefix(label.cps)) {
            // Step 4.1: non-ASCII in an A-label.
            if (!allAscii(label.cps)) {
                violations.punycode = true;
                label.validated = false;
                continue;
            }
            var bytes: std.ArrayList(u8) = .empty;
            defer bytes.deinit(allocator);
            for (label.cps[4..]) |cp| try bytes.append(allocator, @intCast(cp));
            const decoded = punycode.decodeAlloc(allocator, bytes.items) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    if (!options.ignore_invalid_punycode) violations.punycode = true;
                    label.validated = false;
                    continue;
                },
            };
            // Step 4.3: empty or all-ASCII decoded label.
            // The label is replaced by the decoded form and
            // an error recorded; validation is skipped.
            if (decoded.len == 0 or allAscii(decoded)) {
                label.owned = decoded;
                label.cps = decoded;
                violations.punycode = true;
                label.validated = false;
                label.decoded = true;
                continue;
            }
            label.owned = decoded;
            label.cps = decoded;
            label.decoded = true;
            // Step 4.4: validate under nontransitional
            // processing.
            try validateLabel(allocator, options, label.cps, false, true, &violations);
        } else {
            try validateLabel(allocator, options, label.cps, options.transitional, false, &violations);
        }
    }

    // Step 9 of Section 4.1: bidi criteria.
    if (options.check_bidi and isBidiDomain(labels.items)) {
        for (labels.items) |*label| {
            if (label.validated) checkBidiLabel(label.cps, &violations);
        }
    }

    return .{ .labels = labels, .nfc = nfc, .violations = violations };
}

fn joinLabels(allocator: Allocator, labels: []const Label) Allocator.Error![]u21 {
    var out: std.ArrayList(u21) = .empty;
    errdefer out.deinit(allocator);
    for (labels, 0..) |label, i| {
        if (i > 0) try out.append(allocator, 0x2E);
        try out.appendSlice(allocator, label.cps);
    }
    return out.toOwnedSlice(allocator);
}

/// Apply the toUnicode empty-label rule: an empty label
/// is a violation unless it is a trailing root label.
fn checkEmptyLabels(labels: []const Label, violations: *Violations) void {
    for (labels, 0..) |label, i| {
        if (label.cps.len == 0) {
            const is_root = i == labels.len - 1 and labels.len > 1;
            if (!is_root) violations.empty_label = true;
        }
    }
}

fn toUnicodeCodePoints(
    allocator: Allocator,
    options: Options,
    input: []const u21,
) (Error || Allocator.Error)!CodePointResult {
    var processed = try processDomain(allocator, options, input);
    defer processed.deinit(allocator);
    checkEmptyLabels(processed.labels.items, &processed.violations);
    const cps = try joinLabels(allocator, processed.labels.items);
    return .{ .code_points = cps, .violations = processed.violations };
}

fn toAsciiCodePoints(
    allocator: Allocator,
    options: Options,
    input: []const u21,
) (Error || Allocator.Error)!CodePointResult {
    var processed = try processDomain(allocator, options, input);
    defer processed.deinit(allocator);
    var violations = processed.violations;

    // Encode non-ASCII labels as A-labels, building the
    // output directly and recording label byte lengths
    // for VerifyDnsLength.
    var out: std.ArrayList(u21) = .empty;
    errdefer out.deinit(allocator);
    var label_lens: std.ArrayList(usize) = .empty;
    defer label_lens.deinit(allocator);
    try label_lens.ensureTotalCapacity(allocator, processed.labels.items.len);
    var total_len: usize = 0;
    for (processed.labels.items, 0..) |*label, i| {
        if (i > 0) {
            try out.append(allocator, 0x2E);
            total_len += 1;
        }
        const start = out.items.len;
        if (allAscii(label.cps)) {
            try out.appendSlice(allocator, label.cps);
        } else {
            const encoded = punycode.encodeAlloc(allocator, label.cps) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    violations.punycode_encode = true;
                    try out.appendSlice(allocator, label.cps);
                    const len = utf8ByteLen(out.items[start..]);
                    label_lens.appendAssumeCapacity(len);
                    total_len += len;
                    continue;
                },
            };
            defer allocator.free(encoded);
            try out.appendSlice(allocator, &.{ 'x', 'n', '-', '-' });
            for (encoded) |b| try out.append(allocator, b);
        }
        const len = utf8ByteLen(out.items[start..]);
        label_lens.appendAssumeCapacity(len);
        total_len += len;
    }

    // VerifyDnsLength.
    if (options.verify_dns_length) {
        for (label_lens.items) |len| {
            if (len < 1 or len > 63) violations.label_length = true;
        }
        // Exclude the root label and its dot.
        var domain_len = total_len;
        if (label_lens.items.len > 1 and label_lens.items[label_lens.items.len - 1] == 0) {
            domain_len -= 1;
        }
        if (domain_len < 1 or domain_len > 253) violations.domain_length = true;
    }

    return .{ .code_points = try out.toOwnedSlice(allocator), .violations = violations };
}

fn utf8ByteLen(cps: []const u21) usize {
    var n: usize = 0;
    for (cps) |cp| n += utf8.encodedLen(cp);
    return n;
}

// ---------------------------------------------------------------------
// UTF-8 front ends
// ---------------------------------------------------------------------

fn decodeUtf8Strict(allocator: Allocator, input: []const u8) (Error || Allocator.Error)![]u21 {
    var out: std.ArrayList(u21) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) {
        switch (utf8.decode(input[i..])) {
            .ok => |ok| {
                try out.append(allocator, ok.cp);
                i += ok.len;
            },
            else => return error.InvalidUtf8,
        }
    }
    return out.toOwnedSlice(allocator);
}

fn encodeUtf8(allocator: Allocator, cps: []const u21) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (cps) |cp| {
        var enc: [4]u8 = undefined;
        const len = utf8.encode(cp, &enc);
        try out.appendSlice(allocator, enc[0..len]);
    }
    return out.toOwnedSlice(allocator);
}

fn strictError(violations: Violations) ?Error {
    if (violations.punycode or violations.punycode_encode) return error.PunycodeError;
    if (violations.disallowed) return error.DisallowedCodePoint;
    if (violations.std3) return error.Std3Violation;
    if (violations.not_nfc) return error.NotNormalized;
    if (violations.leading_mark) return error.LeadingCombiningMark;
    if (violations.hyphen_positions_34 or violations.hyphen_edge or violations.xn_prefix) return error.HyphenViolation;
    if (violations.dot_in_label) return error.DotInLabel;
    if (violations.contextj_zwnj or violations.contextj_zwj or
        violations.contexto_middle_dot or violations.contexto_greek_numeral or
        violations.contexto_geresh or violations.contexto_gershayim or
        violations.contexto_katakana_dot or violations.contexto_arabic_indic or
        violations.contexto_extended_arabic_indic) return error.ContextViolation;
    if (violations.bidi_1 or violations.bidi_2 or violations.bidi_3 or
        violations.bidi_4 or violations.bidi_5 or violations.bidi_6) return error.BidiViolation;
    if (violations.empty_label) return error.EmptyLabel;
    if (violations.label_length) return error.LabelTooLong;
    if (violations.domain_length) return error.DomainTooLong;
    return null;
}

// ---------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------

/// Convert a domain name to its Unicode form (UTS #46
/// Section 4.3), reporting every violation found. The
/// conversion always produces a result; violations are
/// signaled in the returned set. `input` must be
/// well-formed UTF-8.
pub fn toUnicodeDetailedAlloc(
    allocator: Allocator,
    options: Options,
    input: []const u8,
) (Error || Allocator.Error)!DetailedResult {
    requireEnabled();
    const cps = try decodeUtf8Strict(allocator, input);
    defer allocator.free(cps);
    const result = try toUnicodeCodePoints(allocator, options, cps);
    defer allocator.free(result.code_points);
    return .{
        .text = try encodeUtf8(allocator, result.code_points),
        .violations = result.violations,
    };
}

/// Convert a domain name to its ASCII form (UTS #46
/// Section 4.2), reporting every violation found. The
/// conversion always produces a result; violations are
/// signaled in the returned set. `input` must be
/// well-formed UTF-8.
pub fn toAsciiDetailedAlloc(
    allocator: Allocator,
    options: Options,
    input: []const u8,
) (Error || Allocator.Error)!DetailedResult {
    requireEnabled();
    const cps = try decodeUtf8Strict(allocator, input);
    defer allocator.free(cps);
    const result = try toAsciiCodePoints(allocator, options, cps);
    defer allocator.free(result.code_points);
    return .{
        .text = try encodeUtf8(allocator, result.code_points),
        .violations = result.violations,
    };
}

/// Convert a domain name to its Unicode form, allocating
/// the result. Returns an error naming the first
/// violation class when the domain is not valid.
pub fn toUnicodeAlloc(
    allocator: Allocator,
    options: Options,
    input: []const u8,
) (Error || Allocator.Error)![]u8 {
    const result = try toUnicodeDetailedAlloc(allocator, options, input);
    if (strictError(result.violations)) |err| {
        allocator.free(result.text);
        return err;
    }
    return result.text;
}

/// Convert a domain name to its ASCII form, allocating
/// the result. Returns an error naming the first
/// violation class when the domain is not valid.
pub fn toAsciiAlloc(
    allocator: Allocator,
    options: Options,
    input: []const u8,
) (Error || Allocator.Error)![]u8 {
    const result = try toAsciiDetailedAlloc(allocator, options, input);
    if (strictError(result.violations)) |err| {
        allocator.free(result.text);
        return err;
    }
    return result.text;
}

/// Convert a domain name to its Unicode form into `buf`,
/// using `allocator` for scratch space. Returns the
/// written slice, or error.NoSpaceLeft when `buf` is too
/// small.
pub fn toUnicodeInto(
    allocator: Allocator,
    buf: []u8,
    options: Options,
    input: []const u8,
) (Error || Allocator.Error)![]u8 {
    const result = try toUnicodeAlloc(allocator, options, input);
    defer allocator.free(result);
    if (result.len > buf.len) return error.NoSpaceLeft;
    @memcpy(buf[0..result.len], result);
    return buf[0..result.len];
}

/// Convert a domain name to its ASCII form into `buf`,
/// using `allocator` for scratch space. Returns the
/// written slice, or error.NoSpaceLeft when `buf` is too
/// small.
pub fn toAsciiInto(
    allocator: Allocator,
    buf: []u8,
    options: Options,
    input: []const u8,
) (Error || Allocator.Error)![]u8 {
    const result = try toAsciiAlloc(allocator, options, input);
    defer allocator.free(result);
    if (result.len > buf.len) return error.NoSpaceLeft;
    @memcpy(buf[0..result.len], result);
    return buf[0..result.len];
}

/// Convert code points to the Unicode form, reporting
/// every violation found. Code points must not exceed
/// U+10FFFF; surrogate code points are processed as
/// disallowed code points.
pub fn toUnicodeCodePointsAlloc(
    allocator: Allocator,
    options: Options,
    input: []const u21,
) (Error || Allocator.Error)!CodePointResult {
    requireEnabled();
    return toUnicodeCodePoints(allocator, options, input);
}

/// Convert code points to the ASCII form, reporting
/// every violation found. Code points must not exceed
/// U+10FFFF; surrogate code points are processed as
/// disallowed code points and cannot be Punycode-encoded.
pub fn toAsciiCodePointsAlloc(
    allocator: Allocator,
    options: Options,
    input: []const u21,
) (Error || Allocator.Error)!CodePointResult {
    requireEnabled();
    return toAsciiCodePoints(allocator, options, input);
}

/// Validate a domain name under `options`, returning
/// every violation found. Validation applies the
/// Section 4 processing and validity criteria and, when
/// `verify_dns_length` is set, the DNS length limits on
/// the ASCII form.
pub fn validateDomain(
    allocator: Allocator,
    options: Options,
    input: []const u8,
) (Error || Allocator.Error)!Violations {
    requireEnabled();
    const cps = try decodeUtf8Strict(allocator, input);
    defer allocator.free(cps);
    var processed = try processDomain(allocator, options, cps);
    defer processed.deinit(allocator);
    var violations = processed.violations;
    checkEmptyLabels(processed.labels.items, &violations);
    if (options.verify_dns_length) {
        // Length limits apply to the ASCII form.
        const ascii = try toAsciiCodePoints(allocator, options, cps);
        defer allocator.free(ascii.code_points);
        if (ascii.violations.label_length) violations.label_length = true;
        if (ascii.violations.domain_length) violations.domain_length = true;
        if (ascii.violations.punycode_encode) violations.punycode_encode = true;
    }
    return violations;
}

// ---------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------

const t = std.testing;

test "toAscii and toUnicode basic conversions" {
    const a = t.allocator;
    const opts = Options{};
    const ascii = try toAsciiAlloc(a, opts, "bücher.example");
    defer a.free(ascii);
    try t.expectEqualSlices(u8, "xn--bcher-kva.example", ascii);
    const unicode = try toUnicodeAlloc(a, opts, "xn--bcher-kva.example");
    defer a.free(unicode);
    try t.expectEqualSlices(u8, "bücher.example", unicode);
    // Mapping: uppercase and fullwidth forms fold.
    const mapped = try toAsciiAlloc(a, opts, "BÜCHER.example");
    defer a.free(mapped);
    try t.expectEqualSlices(u8, "xn--bcher-kva.example", mapped);
}

test "deviation handling" {
    const a = t.allocator;
    // Nontransitional: ß stays, encodes as xn--zca.
    const nt = try toAsciiAlloc(a, .{}, "faß.example");
    defer a.free(nt);
    try t.expectEqualSlices(u8, "xn--fa-hia.example", nt);
    // Transitional: ß maps to ss.
    const tr = try toAsciiAlloc(a, .{ .transitional = true }, "faß.example");
    defer a.free(tr);
    try t.expectEqualSlices(u8, "fass.example", tr);
    // Capital sharp S: transitional maps to ss directly.
    const cap = try toAsciiAlloc(a, .{ .transitional = true }, "FA\u{1E9E}.example");
    defer a.free(cap);
    try t.expectEqualSlices(u8, "fass.example", cap);
}

test "validation errors" {
    const a = t.allocator;
    try t.expectError(error.LeadingCombiningMark, toAsciiAlloc(a, .{}, "\u{0301}abc.example"));
    try t.expectError(error.HyphenViolation, toAsciiAlloc(a, .{}, "-abc.example"));
    try t.expectError(error.HyphenViolation, toAsciiAlloc(a, .{}, "ab--cd.example"));
    try t.expectError(error.DisallowedCodePoint, toAsciiAlloc(a, .{}, "a\u{2488}.example"));
    try t.expectError(error.PunycodeError, toUnicodeAlloc(a, .{}, "xn--0.example"));
    try t.expectError(error.EmptyLabel, toUnicodeAlloc(a, .{}, "a..b"));
    try t.expectError(error.InvalidUtf8, toAsciiAlloc(a, .{}, "a\xFF.example"));
    // STD3 off by default: underscore is allowed by the
    // mapping table; STD3 on rejects it.
    const ok = try toAsciiAlloc(a, .{}, "a_b.example");
    defer a.free(ok);
    try t.expectError(error.Std3Violation, toAsciiAlloc(a, .{ .use_std3_ascii_rules = true }, "a_b.example"));
}

test "detailed results report violations and still convert" {
    const a = t.allocator;
    const result = try toUnicodeDetailedAlloc(a, .{}, "xn--a-\u{00C4}.example");
    defer a.free(result.text);
    try t.expect(result.violations.punycode);
    try t.expectEqualSlices(u8, "xn--a-\u{00E4}.example", result.text);
}

test "length limits" {
    const a = t.allocator;
    var buf: [300]u8 = undefined;
    // 64-char label.
    @memset(buf[0..64], 'a');
    try t.expectError(error.LabelTooLong, toAsciiAlloc(a, .{}, buf[0..64]));
    // 63-char label is fine.
    const ok = try toAsciiAlloc(a, .{}, buf[0..63]);
    defer a.free(ok);
    // Domain of 254 octets: 63+1+63+1+63+1+62 = 254.
    var domain: [254]u8 = undefined;
    var pos: usize = 0;
    for ([_]usize{ 63, 63, 63, 62 }) |n| {
        if (pos > 0) {
            domain[pos] = '.';
            pos += 1;
        }
        @memset(domain[pos..][0..n], 'a');
        pos += n;
    }
    try t.expectError(error.DomainTooLong, toAsciiAlloc(a, .{}, domain[0..pos]));
}

test "bidi and context rules" {
    const a = t.allocator;
    // LTR label containing an R code point in a Bidi
    // domain: B5 and B6.
    const v = try validateDomain(a, .{}, "a\u{05D0}.example");
    try t.expect(v.bidi_5 and v.bidi_6);
    // ZWJ without preceding virama: C2.
    const v2 = try validateDomain(a, .{}, "a\u{200D}b.example");
    try t.expect(v2.contextj_zwj);
    // ZWJ after virama (Devanagari ka + virama + ZWJ + ka).
    const ok = try toAsciiAlloc(a, .{}, "\u{0915}\u{094D}\u{200D}\u{0915}.example");
    defer a.free(ok);
    // Middle dot between l's is CONTEXTO-clean; elsewhere
    // it fails only with check_contexto.
    const v3 = try validateDomain(a, .{ .check_contexto = true }, "a\u{00B7}b.example");
    try t.expect(v3.contexto_middle_dot);
    const v4 = try validateDomain(a, .{ .check_contexto = true }, "l\u{00B7}l.example");
    try t.expect(!v4.any());
}
