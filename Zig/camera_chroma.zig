//! Experimental chroma smoothing on unbalanced linear camera samples.
const std = @import("std");
const Pixel = [3]u16;
const Sum = @Vector(3, u32);

fn column(input: []const Pixel, width: usize, x: usize, first: usize, end: usize) Sum {
    var sum: Sum = @splat(0);
    for (first..end) |y| sum += input[y * width + x];
    return sum;
}

fn luminance(rgb: [3]f64, neutral: [3]f64) f64 {
    return 0.25 * rgb[0] / neutral[0] + 0.5 * rgb[1] / neutral[1] + 0.25 * rgb[2] / neutral[2];
}

fn quantize(value: f64) u16 {
    if (value >= 65535) return 65535;
    const lower: u16 = @intFromFloat(value);
    const fraction = value - @as(f64, @floatFromInt(lower));
    // Match numpy.rint at half-integer ties.
    return lower + @as(u16, @intFromBool(fraction > 0.5 or (fraction == 0.5 and lower % 2 == 1)));
}

fn validate(input: []const Pixel, output: []Pixel, width: usize, top: usize, neutral: [3]f64) !void {
    if (width == 0 or input.len == 0 or input.len % width != 0 or output.len % width != 0)
        return error.InvalidDimensions;
    const height = input.len / width;
    const rows = output.len / width;
    if (top > height or rows > height - top) return error.InvalidDimensions;
    for (neutral) |n| if (!(n > 0 and n <= 1) or !std.math.isFinite(65535 / n)) return error.InvalidNeutral;
    if (@max(neutral[0], neutral[1], neutral[2]) != 1) return error.InvalidNeutral;
}

const Triplet = @Vector(3, f64);

/// Filter a warped strip with a one-row halo. The four axial neighbours
/// together contribute at most half the chroma. Subtracting the balanced
/// luma difference preserves brightness detail before clipping and rounding.
pub fn cross(input: []const Pixel, output: []Pixel, width: usize, top: usize, neutral: [3]f64) !void {
    try validate(input, output, width, top, neutral);
    const wb: Triplet = neutral;
    for (output, top * width..) |*dst, i| {
        const pixel = input[i];
        const centre: Triplet = @floatFromInt(@as(@Vector(3, u16), pixel));
        const level = luminance(centre, neutral);
        // A small floor keeps the edge threshold useful in deep shadows.
        const threshold = 128 + 0.3 * level;
        var total: f64 = 4;
        var sum: Triplet = @splat(0);
        const x = i % width;
        const neighbours = [_]usize{
            if (x > 0) i - 1 else i,
            if (x + 1 < width) i + 1 else i,
            if (i >= width) i - width else i,
            if (i + width < input.len) i + width else i,
        };
        for (neighbours) |index| {
            const other: Triplet = @floatFromInt(@as(@Vector(3, u16), input[index]));
            const delta = other - centre;
            const chroma = delta / wb - @as(Triplet, @splat(luminance(delta, neutral)));
            const distance = @reduce(.Max, @abs(chroma)) / threshold;
            const weight = 1 / (1 + distance * distance);
            sum += chroma * @as(Triplet, @splat(weight));
            total += weight;
        }
        // Fade out over the last 5% to preserve clipped sensor channels
        // without a discontinuity at the final code.
        const strength = @min(1, (65535 - @reduce(.Max, centre)) / (0.05 * 65535));
        const result = centre + sum * @as(Triplet, @splat(strength / total)) * wb;
        inline for (0..3) |j| dst[j] = quantize(@max(0, result[j]));
    }
}

/// Write whole rows beginning at input row top into a separate buffer.
/// Include two rows of input above and below the output wherever available.
/// At frame edges the 5x5 mean uses only the available samples.
pub fn smooth(input: []const Pixel, output: []Pixel, width: usize, top: usize, neutral: [3]f64) !void {
    try validate(input, output, width, top, neutral);
    const height = input.len / width;
    const rows = output.len / width;
    for (top..top + rows) |y| {
        const first = y -| 2;
        const end = @min(y + 3, height);
        var sum: Sum = @splat(0);
        for (0..@min(2, width)) |x| sum += column(input, width, x, first, end);
        for (0..width) |x| {
            if (x >= 3) sum -= column(input, width, x - 3, first, end);
            if (x + 2 < width) sum += column(input, width, x + 2, first, end);
            const count: f64 = @floatFromInt((end - first) * (@min(width, x + 3) - (x -| 2)));
            const centre = input[y * width + x];
            var mean: [3]f64 = undefined;
            var current: [3]f64 = undefined;
            inline for (0..3) |i| {
                mean[i] = @as(f64, @floatFromInt(sum[i])) / count;
                current[i] = @floatFromInt(centre[i]);
            }
            const gain = (luminance(current, neutral) + 32) / (luminance(mean, neutral) + 32);
            for (&output[(y - top) * width + x], mean) |*v, m| v.* = quantize(m * gain);
        }
    }
}

const testing = std.testing;
const unity: [3]f64 = @splat(1);

test "partial windows and near-black regularization" {
    const input = [_]Pixel{ .{ 0, 0, 0 }, .{ 64, 64, 64 } };
    var out: [2]Pixel = undefined;
    try smooth(&input, &out, 2, 0, unity);
    try testing.expectEqual(Pixel{ 16, 16, 16 }, out[0]);
    try testing.expectEqual(Pixel{ 48, 48, 48 }, out[1]);
    try smooth(&input, &out, 1, 0, unity);
    try testing.expectEqual(Pixel{ 16, 16, 16 }, out[0]);
    try testing.expectEqual(2, quantize(2.5));
    try testing.expectEqual(4, quantize(3.5));
}

test "neutral weights and channel saturation" {
    const input = [_]Pixel{ .{ 128, 0, 0 }, .{ 0, 128, 0 } };
    var out: [2]Pixel = undefined;
    try smooth(&input, &out, 2, 0, .{ 0.5, 1, 1 });
    try testing.expectEqual(Pixel{ 64, 64, 0 }, out[0]);
    try testing.expectEqual(out[0], out[1]);
    try smooth(&.{ .{ 65535, 65535, 65535 }, .{ 65535, 0, 0 } }, &out, 2, 0, unity);
    try testing.expectEqual(65535, out[0][0]);
}

test "strip halos agree with the full frame" {
    const w = 7;
    var input: [w * 9]Pixel = undefined;
    for (&input, 0..) |*v, i| v.* = .{ @intCast(500 * i), @intCast(300 * i), @intCast(65000 - i * 700) };
    var full: [input.len]Pixel = undefined;
    var strips: [input.len]Pixel = undefined;
    try smooth(&input, &full, w, 0, unity);
    try smooth(input[0 .. 5 * w], strips[0 .. 3 * w], w, 0, unity);
    try smooth(input[w .. 8 * w], strips[3 * w .. 6 * w], w, 2, unity);
    try smooth(input[4 * w ..], strips[6 * w ..], w, 2, unity);
    try testing.expectEqualSlices(Pixel, &full, &strips);
}

test "reject invalid shape and camera neutral" {
    const input = [_]Pixel{.{ 0, 0, 0 }};
    var out: [1]Pixel = undefined;
    try testing.expectError(error.InvalidDimensions, smooth(&input, &out, 0, 0, unity));
    try testing.expectError(error.InvalidDimensions, smooth(&input, &out, 1, 1, unity));
    try testing.expectError(error.InvalidNeutral, smooth(&input, &out, 1, 0, .{ 1, 0, 1 }));
}

test "a constant-luminance impulse has a clipped 5x5 footprint" {
    var input: [36]Pixel = @splat(.{ 0, 5000, 0 });
    input[0] = .{ 10000, 0, 0 };
    var out: [36]Pixel = undefined;
    try smooth(&input, &out, 6, 0, unity);
    try testing.expectEqual(Pixel{ 1111, 4444, 0 }, out[0]); // 3x3
    try testing.expectEqual(Pixel{ 400, 4800, 0 }, out[2 * 6 + 2]);
    try testing.expectEqual(Pixel{ 0, 5000, 0 }, out[2 * 6 + 3]);
    try testing.expectEqual(Pixel{ 0, 5000, 0 }, out[35]);
}

test "cross preserves balanced brightness detail and the sensor ceiling" {
    const input = [_]Pixel{ .{ 0, 0, 0 }, .{ 100, 200, 150 }, .{ 200, 400, 300 } };
    var out: [3]Pixel = undefined;
    try cross(&input, &out, 1, 0, .{ 0.5, 1, 0.75 });
    try testing.expectEqualSlices(Pixel, &input, &out);
    const clipped = [_]Pixel{ .{ 65535, 64000, 60000 }, .{ 64000, 64000, 64000 }, .{ 65534, 64000, 60000 } };
    try cross(&clipped, &out, 3, 0, unity);
    try testing.expectEqual(clipped[0], out[0]);
    try testing.expectEqual(clipped[2], out[2]);
}

test "cross uses axial neighbours and respects coloured edges" {
    var input: [9]Pixel = @splat(.{ 1000, 1000, 1000 });
    input[0] = .{ 3000, 0, 0 };
    input[4] = .{ 1100, 950, 1000 };
    var out: [9]Pixel = undefined;
    try cross(&input, &out, 3, 0, unity);
    try testing.expectEqual(Pixel{ 1051, 974, 1000 }, out[4]);
    input[4] = .{ 3000, 0, 1000 };
    try cross(&input, &out, 3, 0, unity);
    try testing.expect(out[4][0] > 2900);
    var strip: [3]Pixel = undefined;
    try cross(input[0..6], &strip, 3, 0, unity);
    try testing.expectEqualSlices(Pixel, out[0..3], &strip);
    try cross(input[3..], &strip, 3, 1, unity);
    try testing.expectEqualSlices(Pixel, out[6..], &strip);
}
