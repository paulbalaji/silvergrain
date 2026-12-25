// EOS 5D Mark IV primary mosaic. Measure optical black before
// removing the left margin, interpolate the active area before the crop.
const std = @import("std");
const noise = @import("cr2_noise.zig");
const bayer = @import("bayer.zig");
const Camera = [3]u16;
const white = 16383;

fn plane(x: usize, y: usize) usize {
    return ([_]usize{ 0, 1, 3, 2 })[(y & 1) * 2 + (x & 1)];
}

// Two guard columns on either side of the masked sensor strip.
pub fn blackLevels(raw: []const u16, stride: usize, left: usize) ![4]u16 {
    var sums: [4]u64 = @splat(0);
    for (0..raw.len / stride) |y| {
        for (2..left - 2) |x| sums[plane(x, y)] += raw[y * stride + x];
    }
    const count = (raw.len / stride / 2) * ((left - 4) / 2);
    var black: [4]u16 = undefined;
    for (&black, sums) |*out, sum| out.* = @intCast(sum / count);
    _ = try noise.commonBlack(black);
    return black;
}

fn validate(raw: []const u16, stride: usize, left: usize) !void {
    if (left < 6 or left % 2 != 0 or stride <= left or stride % 2 != 0 or
        raw.len % stride != 0 or raw.len / stride < 2 or raw.len / stride % 2 != 0)
        return error.InvalidDimensions;
}

pub fn developMono(detail: bool, allocator: std.mem.Allocator, raw: []u16, stride: usize, left: usize, rgb: []Camera, neutral: [3]f64) ![4]u16 {
    try validate(raw, stride, left);
    const width = stride - left;
    const height = raw.len / stride;
    const black = try blackLevels(raw, stride, left);
    // The low-pedestal control lost its Monochrome pass.
    if (std.mem.min(u16, &black) < 2047) return error.ExpectedHighPedestal;
    for (0..height) |y| {
        @memmove(raw[y * width ..][0..width], raw[y * stride + left ..][0..width]);
    }
    const active = raw[0 .. width * height];
    try noise.reconstruct(allocator, active, width, height, black, neutral, rgb);
    if (detail) {
        // Halve the blue gain in stops only during reconstruction. The
        // stronger signal near clipping keeps the original full balance.
        const reduced = try allocator.alloc(Camera, rgb.len);
        defer allocator.free(reduced);
        const balance = [3]f64{ neutral[0], 1, @sqrt(neutral[2]) };
        try noise.reconstruct(allocator, active, width, height, black, balance, reduced);
        for (rgb, reduced) |*pixel, dim| pixel.* = blendBlue(pixel.*, dim);
    }
    return black;
}

// Blend both estimates in camera space, using one weight for all
// channels. Either estimate can signal a highlight.
fn blendBlue(full: Camera, reduced: Camera) Camera {
    const peak = @max(std.mem.max(u16, &full), std.mem.max(u16, &reduced));
    if (peak < 16384) return reduced;
    if (peak >= 32768) return full;
    const weight = 4 * (@as(f64, @floatFromInt(peak)) / 65535.0) - 1;
    var result: Camera = undefined;
    for (full, reduced, &result) |a, b, *out| {
        const base: f64 = @floatFromInt(b);
        const delta: f64 = @floatFromInt(@as(i32, a) - b);
        out.* = @intFromFloat(@round(base + delta * weight));
    }
    return result;
}

pub fn develop(raw: []u16, stride: usize, left: usize, rgb: []Camera, neutral: [3]f64, relative: bool) ![4]u16 {
    try validate(raw, stride, left);
    const width = stride - left;
    const height = raw.len / stride;
    const black = try blackLevels(raw, stride, left);
    const common = std.mem.min(u16, &black);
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
    try interpolate(active, width, height, rgb, neutral, black, relative);
    return black;
}

/// The primary mosaic is already compacted and aligned to a common pedestal.
/// A second reconstruction can reuse those samples without decoding again.
pub fn interpolate(active: []const u16, width: usize, height: usize, rgb: []Camera, neutral: [3]f64, black: [4]u16, relative: bool) !void {
    const common = std.mem.min(u16, &black);
    switch (common) {
        inline 510, 511, 2047, 2048 => |level| if (relative)
            try bayer.canon5d4(level, true, active, width, height, rgb, neutral)
        else
            try bayer.canon5d4(level, false, active, width, height, rgb, neutral),
        else => unreachable,
    }
    // Preserve the measured sites with the probe's single precision
    // multiplier and truncation, including both green planes.
    const scale: f32 = 65535.0 / @as(f32, @floatFromInt(white - common));
    for (active, rgb, 0..) |code, *pixel, i| {
        const channel = (i & 1) + ((i / width) & 1);
        const pedestal = if (code == white) black[plane(i % width, i / width)] else common;
        pixel[channel] = @intFromFloat(@as(f32, @floatFromInt(code -| pedestal)) * scale);
    }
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

test "clipped red and blue centres preserve the measured scale and use the Bayer white fallback" {
    try checkClipped(510, 3, 2);
    try checkClipped(511, 2, 0);
    try checkClipped(2047, 3, 2);
}

fn checkClipped(comptime common: comptime_int, comptime pos: usize, comptime channel: usize) !void {
    const left = 8;
    const width = 6;
    const stride = left + width;
    const neutral = [3]f64{ 0.5, 1, 0.75 };
    var native: [stride * width]u16 = @splat(common);
    var aligned: [width * width]u16 = undefined;
    const centre = pos * width + pos;
    for (0..width) |y| {
        for (0..stride) |x| {
            const bias: u16 = @intFromBool(plane(x, y) == channel);
            if (x < left) {
                native[y * stride + x] += bias;
                continue;
            }
            const i = y * width + x - left;
            const value: u16 = if (i == centre) white else @intCast(common + 489 + i * 329);
            aligned[i] = value;
            native[y * stride + x] = @min(white, value + bias);
        }
    }
    inline for (.{ false, true }) |relative| {
        var rows = native;
        var expected: [width * width]Camera = undefined;
        var actual: [width * width]Camera = undefined;
        try bayer.canon5d4(common, relative, &aligned, width, width, &expected, neutral);
        _ = try develop(&rows, stride, left, &actual, neutral, relative);
        try std.testing.expectEqual(@as(u16, white), rows[centre]);
        try std.testing.expectEqual(@as(u16, 65530), actual[centre][channel]);
        for (expected, actual, 0..) |want, got, i| {
            const measured = (i % 2) + ((i / width) % 2);
            for (0..3) |c| {
                if (c != measured) try std.testing.expectEqual(want[c], got[c]);
            }
        }
    }
}

test "low pedestal maps native white through both measured black levels" {
    var rows = [_]u16{
        0, 0, 510, 510, 510, 510, 0, 0, 16383, 16383, 510, 510,
        0, 0, 510, 511, 510, 511, 0, 0, 16383, 16383, 510, 511,
    };
    const neutral = [3]f64{ 0.5, 1, 0.75 };
    var rgb: [8]Camera = undefined;
    try std.testing.expectError(error.ExpectedHighPedestal, developMono(true, std.testing.allocator, &rows, 12, 8, &rgb, neutral));
    const black = try develop(&rows, 12, 8, &rgb, neutral, false);
    try std.testing.expectEqual([4]u16{ 510, 510, 511, 510 }, black);
    for (rgb, [_]u16{ 65535, 65535, 0, 0, 65535, 65530, 0, 0 }, 0..) |pixel, code, i|
        try std.testing.expectEqual(code, pixel[i % 2 + i / 4]);
}

test "the high pedestal rescales all channels and preserves clipped blue" {
    const fixture = [_]u16{
        0, 0, 2047, 2047, 2047, 2047, 0, 0, 2046, 2048, 9215,  16383,
        0, 0, 2047, 2048, 2047, 2048, 0, 0, 2047, 2049, 16383, 16383,
    };
    inline for (.{ false, true }) |relative| {
        var raw = fixture;
        var rgb: [8]Camera = undefined;
        const black = try develop(&raw, 12, 8, &rgb, .{ 0.5, 1, 0.75 }, relative);
        try std.testing.expectEqual([4]u16{ 2047, 2047, 2048, 2047 }, black);
        for (rgb, [_]u16{ 0, 4, 32767, 65535, 0, 4, 65535, 65530 }, 0..) |pixel, code, i| {
            try std.testing.expectEqual(code, pixel[i % 2 + i / 4]);
        }
    }
    var bad = fixture;
    bad[15] += 2;
    try std.testing.expectError(error.UnsupportedBlack, blackLevels(&bad, 12, 8));
}

test "Monochrome uses the original high-pedestal mosaic including both green phases" {
    const alloc = std.testing.allocator;
    const neutral = [3]f64{ 0.5, 1, 0.75 };
    var rows: [4 * 14]u16 = @splat(2047);
    var active: [24]u16 = undefined;
    for (0..4) |y| {
        for (0..14) |x| {
            if (plane(x, y) == 3) rows[14 * y + x] += 1;
            if (x >= 8) {
                rows[14 * y + x] += @intCast(x * (y + 1));
                active[6 * y + x - 8] = rows[14 * y + x];
            }
        }
    }
    rows[22] = 2044;
    active[6] = 2044;
    var expected: [24]Camera = undefined;
    var actual: [24]Camera = undefined;
    const black = [4]u16{ 2047, 2047, 2047, 2048 };
    try noise.reconstruct(alloc, &active, 6, 4, black, neutral, &expected);
    try std.testing.expectEqual(black, try developMono(false, alloc, &rows, 14, 8, &actual, neutral));
    try std.testing.expectEqual(expected, actual);
    @memset(&rows, 511);
    try std.testing.expectError(error.ExpectedHighPedestal, developMono(false, alloc, &rows, 14, 8, &actual, neutral));
}

test "uniform 2048 pedestal uses the measured range on each plane" {
    const fixture = [_]u16{
        0, 0, 2048, 2048, 2048, 2048, 0, 0, 2047, 2048,  2049,  9215,
        0, 0, 2048, 2048, 2048, 2048, 0, 0, 9216, 16382, 16383, 2049,
    };
    inline for (.{ false, true }) |relative| {
        var raw = fixture;
        var rgb: [8]Camera = undefined;
        const black = try develop(&raw, 12, 8, &rgb, .{ 0.5, 1, 0.75 }, relative);
        try std.testing.expectEqual([4]u16{ 2048, 2048, 2048, 2048 }, black);
        for (rgb, [_]u16{ 0, 0, 4, 32765, 32769, 65530, 65535, 4 }, 0..) |pixel, code, i|
            try std.testing.expectEqual(code, pixel[(i % 2) + (i / 4)]);
    }
    var bad = fixture;
    bad[2] += 2;
    try std.testing.expectError(error.UnsupportedBlack, blackLevels(&bad, 12, 8));
}

test "uniform 2048 mask permits the signed Monochrome path" {
    var raw: [48]u16 = @splat(2048);
    for (0..4) |y| @memset(raw[y * 12 + 8 ..][0..4], 2049);
    var rgb: [16]Camera = undefined;
    const black = try developMono(false, std.testing.allocator, &raw, 12, 8, &rgb, .{ 1, 1, 1 });
    try std.testing.expectEqual([4]u16{ 2048, 2048, 2048, 2048 }, black);
    for (rgb) |pixel| try std.testing.expectEqual([3]u16{ 5, 5, 5 }, pixel);
}

test "Monochrome detail uses one highlight weight from either estimate" {
    try std.testing.expectEqual(Camera{ 150, 20, 30 }, blendBlue(.{ 16383, 8, 35 }, .{ 150, 20, 30 }));
    try std.testing.expectEqual(Camera{ 5, 8, 35 }, blendBlue(.{ 5, 8, 35 }, .{ 65535, 0, 0 }));
    try std.testing.expectEqual(Camera{ 32768, 8, 35 }, blendBlue(.{ 32768, 8, 35 }, .{ 1, 2, 3 }));
    try std.testing.expectEqual(Camera{ 12287, 60, 60 }, blendBlue(.{ 0, 100, 20 }, .{ 24576, 20, 100 }));
}

test "Monochrome detail halves only blue stops below the blend" {
    const alloc = std.testing.allocator;
    var rows: [48]u16 = @splat(2048);
    var active: [16]u16 = undefined;
    for (&active, 0..) |*p, i| {
        p.* = @intCast(2047 + i * i);
        rows[12 * (i / 4) + 8 + i % 4] = p.*;
    }
    var expected: [16]Camera = undefined;
    var actual: [16]Camera = undefined;
    try noise.reconstruct(alloc, &active, 4, 4, @splat(2048), .{ 0.5, 1, 0.5 }, &expected);
    _ = try developMono(true, alloc, &rows, 12, 8, &actual, .{ 0.5, 1, 0.25 });
    try std.testing.expectEqual(expected, actual);
    @memset(&rows, 511);
    try std.testing.expectError(error.ExpectedHighPedestal, developMono(true, alloc, &rows, 12, 8, &actual, .{ 1, 1, 1 }));
}
