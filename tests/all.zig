const std = @import("std");

test {
    std.testing.refAllDecls(@import("unorm"));
    _ = @import("conformance.zig");
    _ = @import("properties.zig");
    _ = @import("adversarial.zig");
    _ = @import("regressions.zig");
}
