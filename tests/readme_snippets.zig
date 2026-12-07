const std = @import("std");
const unorm = @import("unorm");
const testing = std.testing;

test "README collation snippet" {
    const allocator = testing.allocator;
    const order = try unorm.collateCompare(allocator, .{}, "résumé", "resume");
    try testing.expectEqual(std.math.Order.gt, order);
    const key = try unorm.sortKeyAlloc(allocator, .{ .strength = .identical }, "résumé");
    defer allocator.free(key);
    try testing.expect(key.len > 0);
}

test "README IDNA snippet" {
    const allocator = testing.allocator;
    const ascii = try unorm.toAsciiAlloc(allocator, .{}, "bücher.example");
    defer allocator.free(ascii);
    try testing.expectEqualSlices(u8, "xn--bcher-kva.example", ascii);
    const unicode = try unorm.toUnicodeAlloc(allocator, .{}, ascii);
    defer allocator.free(unicode);
    try testing.expectEqualSlices(u8, "bücher.example", unicode);
    const violations = try unorm.validateDomain(allocator, .{}, "-bad.example");
    try testing.expect(violations.hyphen_edge);
}
