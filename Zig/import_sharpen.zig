//! Offline untouched-import experiment for single-gamma ProPhoto RGB16.
//! Sharpen square-root luminance, preserving RGB ratios until clipping.
const std = @import("std");
const Pixel = [3]u16;

fn offsets(i: usize, size: usize) [5]usize {
    return .{ i -| 2, i -| 1, i, @min(i + 1, size - 1), @min(i + 2, size - 1) };
}

// B is the separable binomial blur [1,2,1]/4. For a raised DNG baseline,
// boost the middle band 2B(I-B)^2 but remove axial Nyquist response.
// Combine 2B^3 with the two transposed products of the fourth difference
// of the blur (I-Bx)^4 and the perpendicular blur By^2. Denominator 4096.
fn bandCorrection(plane: []const f64, row: usize, col: usize, width: usize) f64 {
    const low = [9]f64{ 0, 0, 1, 4, 6, 4, 1, 0, 0 };
    const third = [9]f64{ 0, 1, 6, 15, 20, 15, 6, 1, 0 };
    const high = [9]f64{ 1, -8, 28, -56, 70, -56, 28, -8, 1 };
    const height = plane.len / width;
    var sum: f64 = 0;
    for (0..9) |j| {
        const start = @min(height - 1, (row + j) -| 4) * width;
        for (0..9) |i| {
            const c = @min(width - 1, (col + i) -| 4);
            const weight = 2 * third[i] * third[j] - high[i] * low[j] - high[j] * low[i];
            sum += weight * @sqrt(plane[start + c]);
        }
    }
    return sum / 4096;
}

const Settings = struct {
    baseline: f64 = 1,
    strength: f64 = 0.8,
    floor: f64 = 0.004,
};

// The paired ZR interpolator smooths weak transitions. Recover them
// with a lower noise floor in sqrt(Y) while limiting strong-edge lift.
const zr_import: Settings = .{ .strength = 0.72, .floor = 0.00225 };

// B is a separable [1,2,1]/4 blur. B twice is [1,4,6,4,1]/16.
// Evaluate both on the same clamped 5x5 neighbourhood.
fn scale(luminance: []const f64, rows: [5]usize, col: usize, width: usize, settings: Settings) f64 {
    const sharpness = settings.baseline;
    const x = @sqrt(luminance[rows[2] + col]);
    const fade = std.math.clamp(8 * @min(x, 1 - x) - 0.5, 0, 1);
    if (fade == 0) return 1;
    const narrow = [5]f64{ 0, 1, 2, 1, 0 };
    const wide = [5]f64{ 1, 4, 6, 4, 1 };
    const cols = offsets(col, width);
    var low = x;
    var high = x;
    var small: f64 = 0;
    var large: f64 = 0;
    var square: f64 = 0;
    for (rows, 0..) |row, j| {
        for (cols, 0..) |c, i| {
            const y = luminance[row + c];
            const root = @sqrt(y);
            low = @min(low, root);
            high = @max(high, root);
            small += narrow[i] * narrow[j] * root;
            large += wide[i] * wide[j] * root;
            square += wide[i] * wide[j] * y;
        }
    }
    const mean = large / 256;
    const detail = if (sharpness > 1)
        x - mean + 2 * (small / 16 - 2 * mean) + bandCorrection(luminance, rows[2] / width, col, width)
    else
        x - mean + 0.4 * (small / 16 - mean);
    // Both filters use the same local halo and endpoint guards.
    const lift = (settings.strength * sharpness) * fade * detail / @sqrt(1 + 64 * detail * detail);
    const variance = @max(0, square / 256 - mean * mean);
    // Allow more contrast only at a peak or trough along a line.
    // On a monotonic edge at least one neighbour opposes the lift.
    const direction: f64 = if (detail > 0) 1 else -1;
    var prominence: f64 = 0;
    inline for (.{ .{ 1, 2 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 3 } }) |pair| {
        const i = pair[0];
        const j = pair[1];
        const a = @sqrt(luminance[rows[j] + cols[i]]);
        const b = @sqrt(luminance[rows[4 - j] + cols[4 - i]]);
        prominence = @max(prominence, @min(direction * (x - a), direction * (x - b)));
    }
    const tolerance = 0.008 + @min(0.024, 0.5 * prominence);
    // Roll off more steeply below the noise floor without suppressing
    // weak texture above it.
    const noise = settings.floor * settings.floor;
    const amount = variance * variance / (variance * variance + noise * noise);
    const target = std.math.clamp(x + lift * amount, low - tolerance, high + tolerance);
    // Square to get the linear RGB gain, then encode at gamma 461/256.
    return std.math.pow(f64, target / x, 512.0 / 461.0);
}

/// Counts are pixels. The linear Y plane covers the input strip, including
/// two rows of halo on each interior side, or four for a raised baseline.
/// Output starts at input row top.
pub export fn sg_import_sharpen(
    input: [*]const Pixel,
    luminance: [*]const f64,
    input_count: usize,
    output: [*]Pixel,
    output_count: usize,
    width: usize,
    top: usize,
    sharpness: f64,
) c_int {
    if (!(sharpness >= 1 and sharpness <= 4.0 / 3.0)) return 1;
    return sharpen(input, luminance, input_count, output, output_count, width, top, .{ .baseline = sharpness });
}

pub export fn sg_import_sharpen_zr(
    input: [*]const Pixel,
    luminance: [*]const f64,
    input_count: usize,
    output: [*]Pixel,
    output_count: usize,
    width: usize,
    top: usize,
) c_int {
    return sharpen(input, luminance, input_count, output, output_count, width, top, zr_import);
}

fn sharpen(
    input: [*]const Pixel,
    luminance: [*]const f64,
    input_count: usize,
    output: [*]Pixel,
    output_count: usize,
    width: usize,
    top: usize,
    settings: Settings,
) c_int {
    if (width == 0 or input_count == 0 or output_count == 0 or
        input_count > std.math.maxInt(usize) / @sizeOf(f64) or
        input_count % width != 0 or output_count % width != 0) return 1;
    const height = input_count / width;
    const count = output_count / width;
    if (top > height or count > height - top) return 1;
    const plane = luminance[0..input_count];
    for (plane) |y| if (!(y >= 0 and y <= 1 + 1e-12)) return 2;

    for (0..count) |j| {
        var rows = offsets(top + j, height);
        for (&rows) |*row| row.* *= width;
        for (0..width) |col| {
            const pixel = input[rows[2] + col];
            const channels: @Vector(3, u16) = pixel;
            const peak = @reduce(.Max, channels);
            if (@reduce(.Min, channels) == 0 or peak == 65535) {
                output[j * width + col] = pixel;
                continue;
            }
            // Leave half the available headroom. Keep every channel
            // strictly inside the endpoints when rounding back to RGB16.
            const ceiling = 1 + @as(f64, @floatFromInt((65535 - peak) / 2)) / @as(f64, @floatFromInt(peak));
            const gain = std.math.clamp(scale(plane, rows, col, width, settings), 0.5, ceiling);
            for (&output[j * width + col], pixel) |*dst, value| {
                const code = gain * @as(f64, @floatFromInt(value));
                dst.* = @intFromFloat(@round(code));
            }
        }
    }
    return 0;
}

const testing = std.testing;

test "flat colour and luminance endpoints are unchanged" {
    const input: [6]Pixel = @splat(.{ 1234, 22000, 54672 });
    const y: [6]f64 = @splat(0.17);
    var output: [6]Pixel = undefined;
    try testing.expectEqual(0, sg_import_sharpen(&input, &y, 6, &output, 6, 3, 0, 1));
    try testing.expectEqualSlices(Pixel, &input, &output);
    const extremes = [2]Pixel{ @splat(0), @splat(65535) };
    try testing.expectEqual(0, sg_import_sharpen(&extremes, &.{ 0, 1 + 1e-15 }, 2, &output, 2, 1, 0, 1));
    try testing.expectEqualSlices(Pixel, &extremes, output[0..2]);
}

test "bounded sharpening limits a neutral step to 0.008 beyond the local range" {
    // Square-root luminance 0.2 to 0.8 in a one-row strip.
    var input: [8]Pixel = undefined;
    var y: [8]f64 = undefined;
    for (&input, &y, 0..) |*pixel, *light, i| {
        pixel.* = @splat(if (i < 4) 10969 else 51150);
        light.* = if (i < 4) 0.04 else 0.64;
    }
    var output: [8]Pixel = undefined;
    try testing.expectEqual(0, sg_import_sharpen(&input, &y, 8, &output, 8, 8, 0, 1));
    const expected = [_]u16{ 10969, 10969, 10483, 10483, 51718, 51718, 51150, 51150 };
    for (output, expected) |pixel, code| try testing.expectEqual(@as(Pixel, @splat(code)), pixel);
}

test "low-variance noise gains less than ten percent contrast" {
    var input: [8]Pixel = undefined;
    var y: [8]f64 = undefined;
    for (&input, &y, 0..) |*pixel, *light, i| {
        pixel.* = @splat(if (i % 2 == 0) 17081 else 17336);
        const x: f64 = if (i % 2 == 0) 0.298 else 0.302;
        light.* = x * x;
    }
    var output: [8]Pixel = undefined;
    try testing.expectEqual(0, sg_import_sharpen(&input, &y, 8, &output, 8, 1, 0, 1));
    const contrast = output[3][0] - output[2][0];
    try testing.expect(contrast > 255 and contrast < 281);
}

test "reject malformed strips and invalid luminance including the halo" {
    const input: [3]Pixel = @splat(@splat(32000));
    const y = [_]f64{ 0.2, 0.3, 0.4 };
    var output: [3]Pixel = undefined;
    try testing.expectEqual(1, sg_import_sharpen(&input, &y, 3, &output, 1, 0, 0, 1));
    try testing.expectEqual(1, sg_import_sharpen(&input, &y, 3, &output, 2, 2, 0, 1));
    try testing.expectEqual(1, sg_import_sharpen(&input, &y, 3, &output, 1, 1, 3, 1));
    try testing.expectEqual(1, sg_import_sharpen(&input, &y, 3, &output, 0, 1, 0, 1));
    for ([_]f64{ -1e-10, 1.00001, std.math.nan(f64), std.math.inf(f64) }) |bad| {
        try testing.expectEqual(2, sg_import_sharpen(&input, &.{ bad, 0.3, 0.4 }, 3, &output, 1, 1, 1, 1));
    }
}

test "two or four rows of halo reproduce the complete frame through clamped edges" {
    const width = 7;
    const height = 9;
    var input: [height * width]Pixel = undefined;
    var light: [input.len]f64 = undefined;
    for (&input, &light, 0..) |*pixel, *y, i| {
        pixel.* = .{ 1234, @intCast(100 + i * 950), 32000 };
        y.* = @as(f64, @floatFromInt((i * 13) % 29)) / 30;
    }
    for ([_]f64{ 1, 1.33 }, [_]usize{ 2, 4 }) |amount, halo| {
        var frame: [input.len]Pixel = undefined;
        try testing.expectEqual(0, sg_import_sharpen(&input, &light, input.len, &frame, frame.len, width, 0, amount));
        try testing.expect(!std.mem.eql(u8, std.mem.asBytes(&input), std.mem.asBytes(&frame)));
        for (0..height) |row| {
            const first = row -| halo;
            const stop = @min(row + halo + 1, height);
            var strip: [width]Pixel = undefined;
            try testing.expectEqual(0, sg_import_sharpen(input[first * width ..].ptr, light[first * width ..].ptr, (stop - first) * width, &strip, width, width, row - first, amount));
            try testing.expectEqualSlices(Pixel, frame[row * width ..][0..width], &strip);
        }
    }
}

test "channel endpoints stay fixed and gain reserves highlight headroom" {
    const input = [_]Pixel{ .{ 0, 5000, 9000 }, .{ 65535, 7000, 6000 }, .{ 65531, 18000, 14000 }, .{ 2500, 3500, 1500 } };
    var output: [4]Pixel = undefined;
    try testing.expectEqual(0, sg_import_sharpen(&input, &.{ 0.03, 0.4, 0.5, 0.01 }, 4, &output, 4, 4, 0, 1));
    try testing.expectEqualSlices(Pixel, input[0..2], output[0..2]);
    try testing.expectEqual(65533, output[2][0]);
}

test "softened step keeps the halo limit while a two-sided peak gains contrast" {
    const levels = [_]f64{ 0.2, 0.2, 0.2, 0.38, 0.6, 0.6, 0.6, 0.6 };
    var light: [levels.len]f64 = undefined;
    for (&light, levels) |*y, root| y.* = root * root;
    const rows: [5]usize = @splat(0);
    for (levels, 0..) |x, i| {
        const result = x * std.math.pow(f64, scale(&light, rows, i, levels.len, .{}), 461.0 / 512.0);
        try testing.expect(result >= 0.192 - 1e-12 and result <= 0.608 + 1e-12);
    }
    const peak = [_]f64{ 0.04, 0.04, 0.36, 0.04, 0.04 };
    const raised = 0.6 * std.math.pow(f64, scale(&peak, rows, 2, peak.len, .{}), 461.0 / 512.0);
    try testing.expect(raised > 0.608 and raised <= 0.632 + 1e-12);
}

test "a diagonal trough needs both neighbours to exceed the edge limit" {
    const rows = [_]usize{ 0, 5, 10, 15, 20 };
    var light: [25]f64 = @splat(0.04);
    light[6] = 0.36;
    const edge = 0.2 * std.math.pow(f64, scale(&light, rows, 2, 5, .{}), 461.0 / 512.0);
    try testing.expectApproxEqAbs(0.192, edge, 1e-12);
    light[18] = 0.36;
    const trough = 0.2 * std.math.pow(f64, scale(&light, rows, 2, 5, .{}), 461.0 / 512.0);
    try testing.expect(trough >= 0.168 - 1e-12 and trough < 0.192);
}

test "DNG baseline sharpness lifts detail but keeps the monotone edge bound" {
    const input: [5]Pixel = @splat(@splat(28000));
    const light = [5]f64{ 0.16, 0.1849, 0.1849, 0.1849, 0.16 };
    var normal: [5]Pixel = undefined;
    var raised: [5]Pixel = undefined;
    try testing.expectEqual(0, sg_import_sharpen(&input, &light, 5, &normal, 5, 5, 0, 1));
    try testing.expectEqual(0, sg_import_sharpen(&input, &light, 5, &raised, 5, 5, 0, 1.33));
    try testing.expect(raised[2][0] > normal[2][0]);
    for ([_]f64{ 0, 0.9, 1.5, std.math.nan(f64), std.math.inf(f64) }) |invalid| {
        try testing.expectEqual(1, sg_import_sharpen(&input, &light, 5, &raised, 5, 5, 0, invalid));
    }
    const step = [_]f64{ 0.04, 0.04, 0.04, 0.64, 0.64 };
    const low = 0.2 * std.math.pow(f64, scale(&step, @splat(0), 2, 5, .{ .baseline = 1.33 }), 461.0 / 512.0);
    try testing.expectApproxEqAbs(0.192, low, 1e-12);
}

test "raised baseline leaves alternating rows and columns at Nyquist unchanged" {
    const width = 13;
    const input: [width * width]Pixel = @splat(@splat(28000));
    var output: [input.len]Pixel = undefined;
    var light: [input.len]f64 = undefined;
    for ([_]usize{ 1, width }) |stride| {
        for (&light, 0..) |*y, i| y.* = if ((if (stride == 1) i % width else i / width) % 2 == 0) 0.16 else 0.2025;
        try testing.expectEqual(0, sg_import_sharpen(&input, &light, input.len, &output, output.len, width, 0, 1.33));
        for (4..9) |j| {
            for (4..9) |i| {
                try testing.expectEqual(input[j * width + i], output[j * width + i]);
            }
        }
    }
}

test "ZR import recovers weak detail with less lift on stronger texture" {
    const rows = @as([5]usize, @splat(0));
    for ([_]f64{ 0.006, 0.06 }) |contrast| {
        const peak = 0.4 + contrast;
        const plane = [_]f64{ 0.16, 0.16, peak * peak, 0.16, 0.16 };
        const regular = scale(&plane, rows, 2, 5, .{});
        const zr = scale(&plane, rows, 2, 5, zr_import);
        try testing.expect(zr > 1);
        try testing.expect(if (contrast < 0.01) zr > regular else zr < regular);
    }
}
