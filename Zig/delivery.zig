const std = @import("std");

pub export fn sg_delivery_sequence(start: i64, index: usize, padded: bool, output: ?[*]u8, capacity: usize) usize {
    const out = output orelse return 0;
    if (start < 1) return 0;
    const first: u64 = @intCast(start);
    if (index > std.math.maxInt(i64) - first) return 0;
    const value = first + @as(u64, index);

    // Stage the longest possible sequence so a short buffer stays untouched.
    var bytes: [19]u8 = undefined;
    const digits = if (padded)
        std.fmt.bufPrint(&bytes, "{d:0>4}", .{value}) catch return 0
    else
        std.fmt.bufPrint(&bytes, "{d}", .{value}) catch return 0;
    if (digits.len > capacity) return 0;
    @memcpy(out[0..digits.len], digits);
    return digits.len;
}

test "sequences start at the requested number and padding never truncates" {
    var out: [20]u8 = @splat('!');
    try std.testing.expectEqual(4, sg_delivery_sequence(1, 0, true, &out, 4));
    try std.testing.expectEqualStrings("0001!", out[0..5]);
    try std.testing.expectEqual(2, sg_delivery_sequence(9, 1, false, &out, 2));
    try std.testing.expectEqualStrings("10", out[0..2]);
    try std.testing.expectEqual(5, sg_delivery_sequence(9999, 1, true, &out, out.len));
    try std.testing.expectEqualStrings("10000", out[0..5]);
    try std.testing.expectEqual(19, sg_delivery_sequence(std.math.maxInt(i64) - 1, 1, true, &out, 19));
    try std.testing.expectEqualStrings("9223372036854775807!", &out);
}

test "invalid, overflowing and undersized sequences write nothing" {
    const expected: [19]u8 = @splat('!');
    var out = expected;
    try std.testing.expectEqual(0, sg_delivery_sequence(1, 0, false, null, 19));
    try std.testing.expectEqual(0, sg_delivery_sequence(0, 1, false, &out, 19));
    try std.testing.expectEqual(0, sg_delivery_sequence(-1, 2, true, &out, 19));
    try std.testing.expectEqual(0, sg_delivery_sequence(std.math.maxInt(i64), 1, false, &out, 19));
    try std.testing.expectEqual(0, sg_delivery_sequence(1, std.math.maxInt(usize), false, &out, 19));
    try std.testing.expectEqual(0, sg_delivery_sequence(1, 0, true, &out, 3));
    try std.testing.expectEqual(0, sg_delivery_sequence(1, 0, false, &out, 0));
    try std.testing.expectEqualStrings(&expected, &out);
}
