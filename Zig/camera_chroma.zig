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

/// Write whole rows beginning at input row top into a separate buffer.
/// Include two rows of input above and below the output wherever available.
/// At frame edges the 5x5 mean uses only the available samples.
pub fn smooth(input: []const Pixel, output: []Pixel, width: usize, top: usize, neutral: [3]f64) !void {
    if (width == 0 or input.len == 0 or input.len % width != 0 or output.len % width != 0)
        return error.InvalidDimensions;
    const height = input.len / width;
    const rows = output.len / width;
    if (top > height or rows > height - top) return error.InvalidDimensions;
    for (neutral) |n| if (!(n > 0 and n <= 1) or !std.math.isFinite(65535 / n)) return error.InvalidNeutral;
    if (@max(neutral[0], neutral[1], neutral[2]) != 1) return error.InvalidNeutral;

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
