const std = @import("std");
const channels = 3;
const levels = 256;
const count = channels * levels;

pub export fn sg_histogram(rgba: ?[*]const u8, byte_count: usize, bins: ?[*]u32, bin_count: usize) i32 {
    const pixels = rgba orelse return 1;
    const result = bins orelse return 1;
    if (bin_count != count or byte_count == 0 or byte_count % 4 != 0 or byte_count / 4 > std.math.maxInt(u32)) return 1;
    const start = @intFromPtr(pixels);
    const output = @intFromPtr(result);
    const span = count * @sizeOf(u32);
    if (start > std.math.maxInt(usize) - byte_count or output > std.math.maxInt(usize) - span) return 1;
    if (start < output + span and output < start + byte_count) return 1;

    @memset(result[0..count], 0);
    var offset: usize = 0;
    while (offset < byte_count) : (offset += 4) {
        inline for (0..channels) |channel| {
            result[channel * levels + pixels[offset + channel]] += 1;
        }
    }
    return 0;
}

test "histogram separates channels, includes endpoints and ignores alpha" {
    const pixels = [_]u8{ 0, 128, 255, 255, 0, 255, 128, 127, 255, 128, 128, 0 };
    var result: [count]u32 = @splat(42);
    var expected: [count]u32 = @splat(0);
    expected[0] = 2;
    expected[255] = 1;
    expected[256 + 128] = 2;
    expected[256 + 255] = 1;
    expected[512 + 128] = 2;
    expected[512 + 255] = 1;
    try std.testing.expectEqual(0, sg_histogram(&pixels, pixels.len, &result, result.len));
    try std.testing.expectEqualSlices(u32, &expected, &result);
}

test "histogram clears reused output and counts a solid preview beyond 16 bits" {
    const pixels: [512 * 341][4]u8 = @splat(.{ 255, 0, 70, 255 });
    const bytes = std.mem.asBytes(&pixels);
    var result: [count]u32 = @splat(99);
    try std.testing.expectEqual(0, sg_histogram(bytes, bytes.len, &result, result.len));
    for (result, 0..) |value, index| {
        const expected: u32 = if (index == 255 or index == 256 or index == 512 + 70) 512 * 341 else 0;
        try std.testing.expectEqual(expected, value);
    }
}

test "histogram rejects short, oversized, null and overlapping buffers without writing" {
    const pixel = [_]u8{ 7, 8, 9, 10 };
    var result: [count]u32 = @splat(42);
    try std.testing.expectEqual(1, sg_histogram(null, 4, &result, count));
    try std.testing.expectEqual(1, sg_histogram(&pixel, 4, null, count));
    for ([_]usize{ 0, 3, 5, 4 * (1 + @as(usize, std.math.maxInt(u32))) }) |invalid| {
        try std.testing.expectEqual(1, sg_histogram(&pixel, invalid, &result, count));
    }
    try std.testing.expectEqual(1, sg_histogram(&pixel, 4, &result, count - 1));
    try std.testing.expectEqual(1, sg_histogram(@ptrCast(&result[1]), 4, &result, count));
    for (result) |value| try std.testing.expectEqual(42, value);
}
