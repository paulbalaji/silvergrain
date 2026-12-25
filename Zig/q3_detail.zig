//! Import detail at ISO 100 to 500 on the full-size Leica Q3.
//! Both inputs include the Look. Only the native image has noise
//! reduction and lightness sharpening. Work in D50 Lab with two halo rows.
const std = @import("std");
const Sample = @import("import_scene.zig").DetailSample;
const Vec = @Vector(3, f64);
// Each worker retains a strip of these. Store three doubles without
// the fourth lane of padding and use vectors for arithmetic only.
const Blur = struct { lab: [3]f64, delta: f64, power: f64, square: f64 };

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

// First separable [1 2 1]/4 blur. The second pass below estimates
// contrast over 5x5 and chroma detail energy over 3x3.
pub fn smooth(allocator: std.mem.Allocator, input: []const Sample, w: usize) ![]Blur {
    const blurred = try allocator.alloc(Blur, input.len);
    for (input, 0..) |centre, i| {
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
        blurred[i] = .{ .lab = mean, .delta = delta, .power = e[1] * e[1] + e[2] * e[2], .square = square };
    }
    return blurred;
}

pub fn adjust(input: []const Sample, blurred: []const Blur, w: usize, i: usize, rotated: bool) [3]f64 {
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
    for (neighbours, weights) |j, c| {
        const a = blurred[j];
        mean += scale(a.lab, c / 16);
        wide_delta += a.delta * c / 16;
        power += a.power * c / 16;
        square += a.square * c / 16;
        low = @min(low, input[j].y);
        high = @max(high, input[j].y);
    }
    // Widen the shadow protection alongside bright edges. A dark site
    // near a highlight can be much brighter here than in the reference.
    const floor = (1 + std.math.clamp(16 * (high - low) - 1, 0, 1)) / 64;
    if (low <= floor or high >= 0.9375) return lab;
    const guard = @min(1, 192 * (low - floor)) * @min(1, 8 * (0.9375 - high));
    const narrow: Vec = blurred[i].lab;
    const local_delta = blurred[i].delta;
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
    const phase = (if (i % w % 2 == 0) dx else -dx) + (if ((i / w % 2 == 0) != rotated) dy else -dy);
    var result = lab;
    result[0] += guard * light / @sqrt(1 + light * light / 9);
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
    const allocator = std.testing.allocator;
    const flat = Sample{ .lab = .{ 48, 2, -3 }, .y = 0.2, .delta = @splat(0) };
    var samples: [25]Sample = @splat(flat);
    const blur = try smooth(allocator, &samples, 5);
    defer allocator.free(blur);
    for (0..samples.len) |i| try std.testing.expectEqual(flat.lab, adjust(&samples, blur, 5, i, false));
    samples[12] = .{ .lab = .{ 54, 6, -7 }, .y = 0.25, .delta = .{ 0.5, -1, 2 } };
    const changed = try smooth(allocator, &samples, 5);
    defer allocator.free(changed);
    const original = samples[12].lab;
    const result = adjust(&samples, changed, 5, 12, false);
    // The impulse has centre weights 1/4 and 36/256 in the two blurs.
    const expected = [3]f64{ 55.510353796351275, 6.528197455126374, -7.530219391441028 };
    for (expected, result) |target, actual| try std.testing.expectApproxEqAbs(target, actual, 1e-10);
    for ([_]f64{ 0.015625, 0.03125, 0.9375 }) |y| {
        for (indices(12, 5, samples.len)) |i| {
            const previous = samples[i].y;
            samples[i].y = y;
            try std.testing.expectEqual(original, adjust(&samples, changed, 5, 12, false));
            samples[i].y = previous;
        }
    }
}

test "Q3 detail follows orientation 8 at every alignment and the clamped borders" {
    const allocator = std.testing.allocator;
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
    const before = try smooth(allocator, &source, w);
    defer allocator.free(before);
    const after = try smooth(allocator, &rotated, h);
    defer allocator.free(after);
    for (0..source.len) |i| {
        const expected = adjust(&source, before, w, i, false);
        const actual = adjust(&rotated, after, h, (w - 1 - i % w) * h + i / w, true);
        for (expected, actual) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-10);
    }
}
