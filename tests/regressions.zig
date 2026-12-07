//! Regression tests, one file per fixed bug under
//! tests/regressions/. Each file's header names the bug, the
//! failing behavior, and the fix.

test {
    _ = @import("regressions/001_IsNormalizedDecomposedStarterComposition.zig");
    _ = @import("regressions/002_StreamingDecomposedFormComposition.zig");
    _ = @import("regressions/003_WordLookaheadIllFormedMasking.zig");
    _ = @import("regressions/004_NormalizeIntoRuntimePolicy.zig");
    _ = @import("regressions/005_SpanBeforeIllFormedAfterNewline.zig");
    _ = @import("regressions/006_IdenticalLevelCodePointOrder.zig");
    _ = @import("regressions/007_ShiftedPrimaryOnlyQuaternary.zig");
    _ = @import("regressions/008_IdnaAsciiDecodedLabel.zig");
    _ = @import("regressions/009_PunycodeLeadingDelimiter.zig");
    _ = @import("regressions/010_SoftHyphenHhClass.zig");
    _ = @import("regressions/011_FffeReservedPrimary.zig");
    _ = @import("regressions/012_ImplicitWeightOrder.zig");
    _ = @import("regressions/013_SiniformImplicitClasses.zig");
}
