//! The 9x9 Lab surround for the high-ISO 5D Mark IV Adobe Color correction.
const std = @import("std");
const Vec = @Vector(3, f64);

pub const Stats = struct {
    mean: [3]f64,
    amount: f64,
};

const Row = struct {
    sum: [3]f64,
    square: [3]f64,
    horizontal: f64,
};

fn distance(a: [3]f64, b: [3]f64) f64 {
    const da = b[1] - a[1];
    const db = b[2] - a[2];
    return @sqrt(da * da + db * db);
}

fn horizontal(src: []const [3]f64, steps: []f64, out: []Row) void {
    for (src[1..], 0..) |p, x| steps[x] = distance(src[x], p);
    for (out, 0..) |*dst, x| {
        var sum: Vec = src[x];
        var square = sum * sum;
        var total: f64 = 0;
        inline for (0..8) |j| {
            const p: Vec = src[x + j + 1];
            sum += p;
            square += p * p;
            total += steps[x + j];
        }
        dst.* = .{ .sum = sum, .square = square, .horizontal = total / 8 };
    }
}

fn strength(src: []const [3]f64, stride: usize, i: usize, variance: Vec, variation: f64) f64 {
    const l = src[i][0];
    const step = @max(
        @abs(l - src[i + 1][0]),
        @abs(l - src[i - 1][0]),
        @abs(l - src[i + stride][0]),
        @abs(l - src[i - stride][0]),
    );
    // Preserve isolated lightness jumps and clean colour boundaries.
    const amount = std.math.clamp((64 - variance[0]) / 48, 0, 1) * std.math.clamp((20 - step) / 8, 0, 1);
    const ratio = (1 + variation * variation) / (1 + (variance[1] + variance[2]));
    return amount * std.math.clamp((ratio - 0.10) / 0.10, 0, 1);
}

/// The input includes a reflected four-pixel halo on all sides.
/// Keep the summation order of _mean and _variation at 474ee39.
/// Each pair distance is computed once, along its own axis first.
pub fn measure(allocator: std.mem.Allocator, src: []const [3]f64, stride: usize, out: []Stats, perturbed: bool) !void {
    if (stride < 9 or src.len % stride != 0 or src.len / stride < 9) return error.InvalidDimensions;
    const width = stride - 8;
    const height = src.len / stride;
    if (out.len != width * (height - 8)) return error.InvalidDimensions;

    const moments = try allocator.alloc(Row, 9 * width);
    defer allocator.free(moments);
    const pairs = try allocator.alloc(f64, 9 * stride);
    defer allocator.free(pairs);
    // Eight rows of vertical differences. The last row holds horizontal
    // differences, then the mean vertical distance for each column.
    const work = pairs[8 * stride ..];
    for (0..height) |r| {
        const line = src[r * stride ..][0..stride];
        horizontal(line, work, moments[r % 9 * width ..][0..width]);
        if (r > 0) {
            const above = src[(r - 1) * stride ..][0..stride];
            const vertical = pairs[(r - 1) % 8 * stride ..][0..stride];
            for (vertical, above, line) |*v, a, b| v.* = distance(a, b);
        }
        if (r < 8) continue;
        const y = r - 8;
        var edges: [8][]const f64 = undefined;
        for (&edges, 0..) |*row, j| row.* = pairs[(y + j) % 8 * stride ..][0..stride];
        for (work, 0..) |*v, x| {
            var total: f64 = 0;
            inline for (edges) |row| total += row[x];
            v.* = total / 8;
        }

        var rows: [9][]const Row = undefined;
        for (&rows, 0..) |*row, j| row.* = moments[(y + j) % 9 * width ..][0..width];
        for (out[y * width ..][0..width], 0..) |*dst, x| {
            var sum: Vec = @splat(0);
            var square: Vec = @splat(0);
            var across: f64 = 0;
            var down: f64 = 0;
            inline for (rows, 0..) |row, j| {
                sum += @as(Vec, row[x].sum);
                square += @as(Vec, row[x].square);
                across += row[x].horizontal;
                down += work[x + j];
            }
            const mean = sum / @as(Vec, @splat(81));
            var variance = square / @as(Vec, @splat(81)) - mean * mean;
            // At +1 EV allow twice the local lightness deviation before
            // backing off. The isolated-step and chroma guards stay fixed.
            if (perturbed) variance[0] *= 0.25;
            const variation = (down / 9 + across / 9) / 2;
            const i = (y + 4) * stride + x + 4;
            dst.* = .{ .mean = mean, .amount = strength(src, stride, i, variance, variation) };
        }
    }
}

test "Canon colour windows protect lightness impulses and equal-lightness colour edges" {
    const flat = [3]f64{ 50, -12, 11 };
    var src: [81][3]f64 = @splat(flat);
    var out: [1]Stats = undefined;
    try measure(std.testing.allocator, &src, 9, &out, false);
    try std.testing.expectEqual(flat, out[0].mean);
    try std.testing.expectEqual(1.0, out[0].amount);
    for ([_]usize{ 39, 41, 31, 49 }) |i| {
        src[i][0] += 16;
        try measure(std.testing.allocator, &src, 9, &out, false);
        try std.testing.expectEqual(0.5, out[0].amount);
        src[i] = flat;
    }
    for (&src, 0..) |*p, i| {
        if (i % 9 >= 4) p[2] += 32;
    }
    try measure(std.testing.allocator, &src, 9, &out, false);
    try std.testing.expectEqual(0.0, out[0].amount);
    try std.testing.expectError(error.InvalidDimensions, measure(std.testing.allocator, src[1..], 9, &out, false));
    try std.testing.expectError(error.InvalidDimensions, measure(std.testing.allocator, &src, 9, out[0..0], false));
}

test "Canon colour statistics match NumPy across both rolling buffers and strip boundaries" {
    var src: [20 * 13][3]f64 = undefined;
    for (&src, 0..) |*p, i| {
        const x = i % 13;
        const y = i / 13;
        const xf: f64 = @floatFromInt(x);
        const yf: f64 = @floatFromInt(y);
        p.* = .{
            @as(f64, @floatFromInt(40 + (3 * x + 7 * y) % 21)) + (xf + yf) / 10,
            xf - 4 + @as(f64, @floatFromInt((x + 2 * y) % 3)) / 5,
            0.8 * yf - 7 + @as(f64, @floatFromInt((2 * x + y) % 5)) / 10,
        };
    }
    var out: [12 * 5]Stats = undefined;
    try measure(std.testing.allocator, &src, 13, &out, false);
    // _color_strip with a partially attenuated colour boundary.
    const expected = [_]Stats{
        .{ .mean = .{ 50.46666666666667, 0.2, -3.6 }, .amount = 0.08457921226279178 },
        .{ .mean = .{ 51.333333333333336, 1.2, -2.802469135802469 }, .amount = 0.32869021666888515 },
        .{ .mean = .{ 52.03333333333333, 1.2, 2.8 }, .amount = 0.24993934826030323 },
        .{ .mean = .{ 52.3, 4.2, 5.1987654320987655 }, .amount = 0.24943366087559282 },
    };
    for ([_]usize{ 0, 6, 41, 59 }, expected) |i, ref| {
        for (ref.mean, out[i].mean) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-12);
        try std.testing.expectApproxEqAbs(ref.amount, out[i].amount, 1e-12);
    }
    var last: [5]Stats = undefined;
    try measure(std.testing.allocator, src[11 * 13 ..], 13, &last, false);
    try std.testing.expectEqualSlices(Stats, out[11 * 5 ..], &last);
}

test "5D IV Color allows more lightness variation at one stop without admitting a hard step" {
    var src: [81][3]f64 = undefined;
    for (&src, 0..) |*pixel, i| pixel.* = .{ if (i < 27) 28 else if (i < 54) 40 else 52, 0, 0 };
    var out: [1]Stats = undefined;
    try measure(std.testing.allocator, &src, 9, &out, false);
    try std.testing.expectEqual(0.0, out[0].amount);
    try measure(std.testing.allocator, &src, 9, &out, true);
    try std.testing.expectApproxEqAbs(5.0 / 6.0, out[0].amount, 1e-12);
    src[39][0] = 60;
    try measure(std.testing.allocator, &src, 9, &out, true);
    try std.testing.expectEqual(0.0, out[0].amount);
}
