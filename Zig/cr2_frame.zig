// Upright EOS 5D Mark IV primary mosaic. Measure optical black before
// removing the left margin, interpolate the active area before the crop.
const std = @import("std");
const bayer = @import("bayer.zig");
const Camera = [3]u16;
const common = 511;
const white = 16383;

fn plane(x: usize, y: usize) usize {
    return ([_]usize{ 0, 1, 3, 2 })[(y & 1) * 2 + (x & 1)];
}

// Two guard columns on either side of the masked sensor strip.
fn blackLevels(raw: []const u16, stride: usize, left: usize) ![4]u16 {
    var sums: [4]u64 = @splat(0);
    for (0..raw.len / stride) |y| {
        for (2..left - 2) |x| sums[plane(x, y)] += raw[y * stride + x];
    }
    const count = (raw.len / stride / 2) * ((left - 4) / 2);
    var black: [4]u16 = undefined;
    for (&black, sums) |*out, sum| out.* = @intCast(sum / count);
    // Only the one-code spread and common pedestal seen in the
    // two full-resolution controls have been compared with the probe.
    if (std.mem.min(u16, &black) != common or std.mem.max(u16, &black) > common + 1)
        return error.UnsupportedBlack;
    return black;
}

pub fn develop(raw: []u16, stride: usize, left: usize, rgb: []Camera, neutral: [3]f64, relative: bool) ![4]u16 {
    if (left < 6 or left % 2 != 0 or stride <= left or stride % 2 != 0 or
        raw.len % stride != 0 or raw.len / stride < 2 or raw.len / stride % 2 != 0)
        return error.InvalidDimensions;
    const width = stride - left;
    const height = raw.len / stride;
    const black = try blackLevels(raw, stride, left);
    // Compact the active area forward. Keep the common pedestal until
    // the Bayer kernel has reconstructed the missing neighbours.
    for (0..height) |y| {
        for (0..width) |x| {
            const value = raw[y * stride + left + x];
            if (value > white) return error.InvalidSample;
            // All native white sites must trigger the clipped-centre
            // fallback even when their optical black is one code higher.
            raw[y * width + x] = if (value == white) white else value -| (black[plane(x, y)] - common);
        }
    }
    const active = raw[0 .. width * height];
    if (relative)
        try bayer.canon5d4(true, active, width, height, rgb, neutral)
    else
        try bayer.canon5d4(false, active, width, height, rgb, neutral);
    // Preserve the measured sites with the probe's single precision
    // multiplier and truncation, including both green planes.
    const scale: f32 = 65535.0 / @as(f32, white - common);
    for (active, rgb, 0..) |code, *pixel, i| {
        const channel = (i & 1) + ((i / width) & 1);
        const pedestal = if (code == white) black[plane(i % width, i / width)] else common;
        pixel[channel] = @intFromFloat(@as(f32, @floatFromInt(code -| pedestal)) * scale);
    }
    return black;
}

test "masked RGBG averages ignore the guard columns and preserve both green planes" {
    const width = 4;
    const left = 8;
    const stride = left + width;
    const fixture = [_]u16{
        0, 0, 512, 511, 513, 512, 0, 0, 513, 512, 16383, 16383,
        0, 0, 512, 511, 512, 511, 0, 0, 513, 512, 16383, 16383,
    };
    inline for (.{ false, true }) |relative| {
        var raw = fixture;
        var rgb: [width * 2]Camera = undefined;
        const black = try develop(&raw, stride, left, &rgb, .{ 0.5, 1, 0.75 }, relative);
        try std.testing.expectEqual([4]u16{ 512, 511, 511, 512 }, black);
        for (rgb, [_]u16{ 4, 4, 65530, 65535, 4, 4, 65530, 65535 }, 0..) |pixel, code, i| {
            try std.testing.expectEqual(code, pixel[(i % 2) + (i / width)]);
        }
    }
    var bad = fixture;
    bad[2] = 0;
    try std.testing.expectError(error.UnsupportedBlack, blackLevels(&bad, stride, left));
    bad[2] = 525;
    try std.testing.expectError(error.UnsupportedBlack, blackLevels(&bad, stride, left));
}

test "a clipped red centre uses the Bayer white fallback but preserves its measured scale" {
    const left = 8;
    const width = 6;
    const stride = left + width;
    const neutral = [3]f64{ 0.5, 1, 0.75 };
    var native: [stride * width]u16 = @splat(511);
    var aligned: [width * width]u16 = undefined;
    const centre = 2 * width + 2;
    for (0..width) |y| {
        for (0..stride) |x| {
            const bias: u16 = @intFromBool(plane(x, y) == 0);
            if (x < left) {
                native[y * stride + x] += bias;
                continue;
            }
            const i = y * width + x - left;
            const value: u16 = if (i == centre) white else @intCast(1000 + i * 329);
            aligned[i] = value;
            native[y * stride + x] = @min(white, value + bias);
        }
    }
    inline for (.{ false, true }) |relative| {
        var rows = native;
        var expected: [width * width]Camera = undefined;
        var actual: [width * width]Camera = undefined;
        try bayer.canon5d4(relative, &aligned, width, width, &expected, neutral);
        _ = try develop(&rows, stride, left, &actual, neutral, relative);
        try std.testing.expectEqual(@as(u16, white), rows[centre]);
        try std.testing.expectEqual(@as(u16, 65530), actual[centre][0]);
        try std.testing.expectEqualSlices(u16, expected[centre][1..], actual[centre][1..]);
    }
}
