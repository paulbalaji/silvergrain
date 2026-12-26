//! Import detail at ISO 100 to 500 on the full-size Leica Q3.
//! Both inputs include the Look. Only the native image has noise
//! reduction and lightness sharpening. Work in D50 Lab with two halo rows.
const std = @import("std");
const Sample = @import("import_scene.zig").DetailSample;
const Vec = @Vector(3, f64);
// Each worker retains three rows. Store three doubles without
// the fourth lane of padding and use vectors for arithmetic only.
pub const Blur = struct { lab: [3]f64, delta: f64, power: f64, square: f64 };

// Project camera R+2G+B into linear ProPhoto. Each transformed basis
// vector gives one row of Mᵀ. Beyond the matrix stage this is a proxy
// because the shoulder, profile tables and black adjustment are nonlinear.
pub fn sensorWeights(forward: [9]f64, neutral: [3]f64) ![3]f64 {
    var transpose: [9]f64 = undefined;
    for (0..3) |i| {
        var basis: [3]f64 = @splat(0);
        basis[i] = 1;
        transpose[i * 3 ..][0..3].* = try @import("dcp_matrix.zig").applyForward(forward, neutral, basis);
    }
    const w = try @import("dcp_neutral.zig").solveLinear(transpose, .{ 0.25, 0.5, 0.25 });
    const total = w[0] + w[1] + w[2];
    if (!std.math.isFinite(total) or @min(w[0], w[1], w[2]) <= 0) return error.InvalidMatrix;
    return .{ w[0] / total, w[1] / total, w[2] / total };
}

test "Q3 projected brightness follows camera samples before white balance" {
    const forward = [9]f64{ 0.68, 0.24, 0.04, 0.13, 0.93, -0.06, -0.02, 0.11, 0.73 };
    const neutral = [3]f64{ 0.55, 1, 0.34 };
    const w = try sensorWeights(forward, neutral);
    try std.testing.expectApproxEqAbs(1.0, w[0] + w[1] + w[2], 1e-14);
    const matrix = @import("dcp_matrix.zig");
    const camera = [3]f64{ 0.4125, 0.25, 0.1275 };
    const scene = try matrix.applyForward(forward, neutral, camera);
    const white = try matrix.applyForward(forward, neutral, neutral);
    const ratio = (scene[0] * w[0] + scene[1] * w[1] + scene[2] * w[2]) / (white[0] * w[0] + white[1] * w[1] + white[2] * w[2]);
    try std.testing.expectApproxEqAbs((0.4125 + 2 * 0.25 + 0.1275) / (0.55 + 2 + 0.34), ratio, 1e-14);
    try std.testing.expectError(error.InvalidMatrix, sensorWeights(@splat(0), neutral));
}

fn scale(a: Vec, b: f64) Vec {
    return a * @as(Vec, @splat(b));
}

fn indices(i: usize, w: usize, n: usize) [9]usize {
    const x = i % w;
    const top = if (i < w) i else i - w;
    const bottom = if (i + w >= n) i else i + w;
    const l: usize = @intFromBool(x > 0);
    const r: usize = @intFromBool(x + 1 < w);
    return .{ top - l, top, top + r, i - l, i, i + r, bottom - l, bottom, bottom + r };
}

const weights = [_]f64{ 1, 2, 1, 2, 4, 2, 1, 2, 1 };

fn shadowGuard(low: f64, high: f64) f64 {
    // Widen the shadow protection alongside bright edges. A dark site
    // near a highlight can be much brighter here than in the reference.
    const floor = (1 + std.math.clamp(16 * (high - low) - 1, 0, 1)) / 64;
    return std.math.clamp(192 * (low - floor), 0, 1);
}

pub const Plain = struct { rgb: [3]f64, y: f64, light: f64 };

// Use unfiltered Look contrast so the colour correction cannot feed
// back into its own weight. Only shadows suppress the edge response.
pub fn sensorTransfer(window: [3][]const Plain, x: usize) f64 {
    const columns = [3]usize{ x -| 1, x, @min(x + 1, window[1].len - 1) };
    var low: f64 = 1;
    var high: f64 = 0;
    var mean: f64 = 0;
    var square: f64 = 0;
    inline for (weights, 0..) |c, tap| {
        const p = window[tap / 3][columns[tap % 3]];
        low = @min(low, p.y);
        high = @max(high, p.y);
        mean += p.light * c / 16;
        square += p.light * p.light * c / 16;
    }
    const variance = @max(0, square - mean * mean);
    return shadowGuard(low, high) * (variance / (8 + variance));
}

test "Q3 sensor transfer tracks plain contrast and protects dark neighbours" {
    var line: [3]Plain = @splat(.{ .rgb = undefined, .y = 0.2, .light = 48 });
    const window = [3][]const Plain{ &line, &line, &line };
    try std.testing.expectEqual(0.0, sensorTransfer(window, 1));
    line[1].light = 56;
    try std.testing.expectApproxEqAbs(2.0 / 3.0, sensorTransfer(window, 1), 1e-14);
    line[2].y = 1;
    try std.testing.expectApproxEqAbs(2.0 / 3.0, sensorTransfer(window, 1), 1e-14);
    line[0].y = 1.0 / 32.0 + 1.0 / 384.0;
    try std.testing.expectApproxEqAbs(1.0 / 3.0, sensorTransfer(window, 1), 1e-14);
    line[0].y = 1.0 / 32.0;
    try std.testing.expectEqual(0.0, sensorTransfer(window, 1));
}

// First separable [1 2 1]/4 blur. The second pass below estimates
// contrast over 5x5 and chroma detail energy over 3x3.
fn smoothRow(input: []const Sample, w: usize, y: usize, out: []Blur) void {
    for (input[y * w ..][0..w], out, y * w..) |centre, *pixel, i| {
        var mean: Vec = @splat(0);
        var delta: f64 = 0;
        var square: f64 = 0;
        for (indices(i, w, input.len), weights) |j, c| {
            const a = input[j];
            mean += scale(a.lab, c / 16);
            delta += a.delta[0] * c / 16;
            square += a.lab[0] * a.lab[0] * c / 16;
        }
        const e = @as(Vec, centre.lab) - mean;
        pixel.* = .{ .lab = mean, .delta = delta, .power = e[1] * e[1] + e[2] * e[2], .square = square };
    }
}

const Rows = [3][]const Blur;

fn slot(scratch: []Blur, w: usize, y: usize) []Blur {
    return scratch[(y % 3) * w ..][0..w];
}

// Advance once per output row, including rows with only clipped pixels.
// The first output row can start inside a strip with a two-row halo.
pub fn rows(input: []const Sample, scratch: []Blur, w: usize, y: usize, first: bool) Rows {
    const above = y -| 1;
    const below = @min(y + 1, input.len / w - 1);
    if (first) {
        if (above != y) smoothRow(input, w, above, slot(scratch, w, above));
        smoothRow(input, w, y, slot(scratch, w, y));
    }
    if (below != y) smoothRow(input, w, below, slot(scratch, w, below));
    return .{ slot(scratch, w, above), slot(scratch, w, y), slot(scratch, w, below) };
}

// Approximate a small inward shift in L* at the edges of the Q3 frame.
// The fitted shift is 1/32 pixel at the long edge midpoint and decays
// with the seventh power of radius. Use pixel centres in the whole image.
fn radialLight(x: usize, y: usize, w: usize, h: usize, dx: f64, dy: f64) f64 {
    const radius = @as(f64, @floatFromInt(@max(w, h))) * 0.5;
    const rx = (@as(f64, @floatFromInt(x)) + 0.5 - @as(f64, @floatFromInt(w)) * 0.5) / radius;
    const ry = (@as(f64, @floatFromInt(y)) + 0.5 - @as(f64, @floatFromInt(h)) * 0.5) / radius;
    const r2 = rx * rx + ry * ry;
    return (dx * rx + dy * ry) * 0.5 * (r2 * r2 * r2) / 32;
}

pub fn adjust(input: []const Sample, blurred: Rows, w: usize, i: usize, y: usize, h: usize) [3]f64 {
    const centre = input[i];
    const lab: Vec = centre.lab;
    const dl, const da, const db = centre.delta;
    var mean: Vec = @splat(0);
    var wide_delta: f64 = 0;
    var power: f64 = 0;
    var square: f64 = 0;
    var low: f64 = 1;
    var high: f64 = 0;
    const neighbours = indices(i, w, input.len);
    const x = i % w;
    const columns = [3]usize{ x -| 1, x, @min(x + 1, w - 1) };
    inline for (0..9) |tap| {
        const j = neighbours[tap];
        const c = weights[tap];
        const a = blurred[tap / 3][columns[tap % 3]];
        mean += scale(a.lab, c / 16);
        wide_delta += a.delta * c / 16;
        power += a.power * c / 16;
        square += a.square * c / 16;
        low = @min(low, input[j].y);
        high = @max(high, input[j].y);
    }
    const shadow = shadowGuard(low, high);
    if (shadow == 0 or high >= 0.9375) return lab;
    const guard = shadow * @min(1, 8 * (0.9375 - high));
    const narrow: Vec = blurred[1][x].lab;
    const local_delta = blurred[1][x].delta;
    const edge = lab - narrow;
    const band = narrow - mean;
    const fine = edge - band;

    // Recover fine lightness detail while discounting the sharpening
    // already applied. The two colour differences account for the shift
    // in lightness associated with colour noise reduction.
    const light = (12 * edge[0] - 6 * dl - 12 * (dl - local_delta) + 8 * (local_delta - wide_delta) + 4 * db - da) / 32;
    const flat = 8 / (8 + @max(0, square - mean[0] * mean[0]));
    const amount = power / (power + 0.21875);

    // Alternate the axial second differences on the rendered grid.
    // A quarter turn reverses row parity. All strips start on even rows.
    const dx = lab - scale(@as(Vec, input[neighbours[3]].lab) + @as(Vec, input[neighbours[5]].lab), 0.5);
    const dy = lab - scale(@as(Vec, input[neighbours[1]].lab) + @as(Vec, input[neighbours[7]].lab), 0.5);
    const phase = (if (i % w % 2 == 0) dx else -dx) + (if ((y % 2 == 0) != (w < h)) dy else -dy);
    var result = lab;
    result[0] += guard * light / @sqrt(1 + light * light / 9);
    const across = input[neighbours[5]].lab[0] - input[neighbours[3]].lab[0];
    const down = input[neighbours[7]].lab[0] - input[neighbours[1]].lab[0];
    result[0] -= guard * radialLight(x, y, w, h, across, down);
    inline for (1..3) |c| {
        // Scale the colour band by local contrast. In flat regions
        // carry part of the lightness change into chroma instead.
        const colour = amount * (phase[c] / 8 - fine[c] * 0.1875) + (1 - flat) * band[c] / 8;
        result[c] += guard * (colour + 0.125 * flat * lab[c] * light / (lab[0] + 16));
    }
    return result;
}

test "Q3 detail blur fits six doubles per pixel" {
    try std.testing.expect(@sizeOf(Blur) <= 6 * @sizeOf(f64));
}

test "Q3 detail preserves flat colour and protects shadow and highlight neighbourhoods" {
    const flat = Sample{ .lab = .{ 48, 2, -3 }, .y = 0.2, .delta = @splat(0) };
    var samples: [25]Sample = @splat(flat);
    var scratch: [3 * 5]Blur = undefined;
    for (0..5) |y| {
        const blur = rows(&samples, &scratch, 5, y, y == 0);
        for (y * 5..(y + 1) * 5) |i| try std.testing.expectEqual(flat.lab, adjust(&samples, blur, 5, i, y, 5));
    }
    samples[12] = .{ .lab = .{ 54, 6, -7 }, .y = 0.25, .delta = .{ 0.5, -1, 2 } };
    const changed = rows(&samples, &scratch, 5, 2, true);
    const original = samples[12].lab;
    const result = adjust(&samples, changed, 5, 12, 2, 5);
    // The impulse has centre weights 1/4 and 36/256 in the two blurs.
    const expected = [3]f64{ 55.510353796351275, 6.528197455126374, -7.530219391441028 };
    for (expected, result) |target, actual| try std.testing.expectApproxEqAbs(target, actual, 1e-10);
    for ([_]f64{ 0.015625, 0.03125, 0.9375 }) |y| {
        for (indices(12, 5, samples.len)) |i| {
            const previous = samples[i].y;
            samples[i].y = y;
            try std.testing.expectEqual(original, adjust(&samples, changed, 5, 12, 2, 5));
            samples[i].y = previous;
        }
    }
}

test "Q3 detail follows orientation 8 at every alignment and the clamped borders" {
    const w = 10;
    const h = 8;
    var source: [w * h]Sample = undefined;
    var rotated: [w * h]Sample = undefined;
    for (&source, 0..) |*p, i| {
        const a: f64 = @floatFromInt((i * 7) % 11);
        const b: f64 = @floatFromInt((i * i + 3) % 17);
        p.* = .{ .lab = .{ 50 + a, b - 8, a - 5 }, .delta = .{ a / 8, 1 - b / 8, a / 4 - 1 }, .y = 0.18 + a / 128 };
        rotated[(w - 1 - i % w) * h + i / w] = p.*;
    }
    var scratch: [3 * w]Blur = undefined;
    var expected: [w * h][3]f64 = undefined;
    for (0..h) |y| {
        const row = rows(&source, &scratch, w, y, y == 0);
        for (y * w..(y + 1) * w) |i| expected[i] = adjust(&source, row, w, i, y, h);
    }
    for (0..w) |y| {
        const row = rows(&rotated, &scratch, h, y, y == 0);
        for (0..h) |x| {
            const actual = adjust(&rotated, row, h, y * h + x, y, w);
            for (expected[x * w + w - 1 - y], actual) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-10);
        }
    }
}

test "Q3 blur rows clamp at frame edges and restart inside the strip halo" {
    const w = 4;
    var source: [9 * w]Sample = undefined;
    for (&source, 0..) |*p, i| {
        const v: f64 = @floatFromInt(i);
        p.* = .{ .lab = .{ v, -v, v * v }, .delta = .{ v / 8, 0, 0 }, .y = 0.2 };
    }
    for ([_]usize{ 1, 2, 3, 9 }) |h| {
        const input = source[0 .. h * w];
        var expected: [9][w]Blur = undefined;
        for (0..h) |y| smoothRow(input, w, y, &expected[y]);
        const start: usize = if (h > 3) 2 else 0;
        var scratch: [3 * w]Blur = undefined;
        for (start..h) |y| {
            const row = rows(input, &scratch, w, y, y == start);
            try std.testing.expectEqualSlices(Blur, &expected[y -| 1], row[0]);
            try std.testing.expectEqualSlices(Blur, &expected[y], row[1]);
            try std.testing.expectEqualSlices(Blur, &expected[@min(y + 1, h - 1)], row[2]);
        }
    }
}

test "Q3 lightness follows the radial gradient in full frame coordinates" {
    try std.testing.expectEqual(0.0, radialLight(4, 2, 9, 5, 2, 4));
    try std.testing.expectEqual(0.0, radialLight(8, 2, 9, 5, 0, 4));
    const shift = radialLight(7, 2, 10, 5, 2, 0);
    try std.testing.expectEqual(1.0 / 4096.0, shift);
    try std.testing.expectEqual(-shift, radialLight(2, 2, 10, 5, 2, 0));
    try std.testing.expectEqual(shift, radialLight(2, 7, 5, 10, 0, 2));
}
