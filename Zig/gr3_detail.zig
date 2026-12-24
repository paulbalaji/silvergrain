//! Fine detail transfer for measured GR III ISO 500 imports.
//! Work on immutable D50 Lab strips with a two-pixel halo.
const std = @import("std");
const Vec = @Vector(3, f64);

pub fn supported(iso: u16, black: u16, white: u16) bool {
    return iso == 500 and ((black == 256 and white == 15867) or
        (black == 512 and white == 15355));
}

pub const Sample = struct {
    lab: [3]f64,
    // Difference between native import and controlled Color at the same site.
    delta: [3]f64,
    y: f64,
};

fn wide(i: usize, size: usize) [5]f64 {
    // Two passes of [1 2 1]/4, replicating the edge at each pass.
    if (i == 0) return .{ 0, 0, 10, 5, 1 };
    if (i == size - 1) return .{ 1, 5, 10, 0, 0 };
    return .{ 1, 4, 6, 4, 1 };
}

pub fn adjust(input: []const Sample, w: usize, index: usize, rotated: bool) [3]f64 {
    const centre = input[index];
    if (centre.y <= 0.020 or centre.y >= 0.9375) return centre.lab;
    const h = input.len / w;
    const x = index % w;
    const y = index / w;
    const k = [5]f64{ 0, 1, 2, 1, 0 };
    const wx = wide(x, w);
    const wy = wide(y, h);
    var small: Vec = @splat(0);
    var large: Vec = @splat(0);
    var delta: Vec = @splat(0);
    var square: f64 = 0;
    var low: f64 = 1;
    for (0..5) |j| {
        const row = @min(h - 1, (y + j) -| 2) * w;
        for (0..5) |i| {
            const p = input[row + @min(w - 1, (x + i) -| 2)];
            if (p.y <= 0.020) return centre.lab;
            low = @min(low, p.y);
            const a = k[i] * k[j] / 16;
            const b = wx[i] * wy[j] / 256;
            small += @as(Vec, p.lab) * @as(Vec, @splat(a));
            large += @as(Vec, p.lab) * @as(Vec, @splat(b));
            delta += @as(Vec, p.delta) * @as(Vec, @splat(b));
            square += p.lab[0] * p.lab[0] * b;
        }
    }

    // Subtracting the narrow blur twice isolates the finest band.
    const edge = @as(Vec, centre.lab) - small;
    const fine = edge - small + large;
    // Undo the quarter turn before identifying the measured RGGB site.
    // The crop and the first row of every halo are even in sensor space.
    const phase = if (rotated) (x & 1) + 1 - (y & 1) else (x & 1) + (y & 1);
    const dl, const da, const db = centre.delta;
    // Transfer the colour detail lost to noise reduction back to lightness.
    // The three measured channels need different gains on this sensor.
    const lift = switch (phase) {
        0 => edge[0] / 4 + db / 16 - da / 8,
        1 => 3 * (fine[0] + db) / 16 + da / 32,
        else => (fine[0] + db) / 4 - da / 16,
    };
    const light = lift - @max(0, 1 - 16 * centre.y) * dl;
    const variance = @max(0, square - large[0] * large[0]);
    // Suppress very fine colour variation while preserving broader
    // colour transitions across high-contrast edges.
    const flat = 8 / (8 + variance);
    const weight = @min(1, 192 * (low - 0.020)) * @min(1, 8 * (0.9375 - centre.y));
    var lab = centre.lab;
    lab[0] += weight * light / @sqrt(1 + light * light / 9);
    inline for (1..3) |c| {
        const chroma = -0.375 * (1 - 0.5 * flat) * fine[c] + (0.375 * flat - 0.25) * delta[c];
        lab[c] += weight * chroma;
    }
    return lab;
}

test "GR III detail requires both the recorded sensitivity and a measured level pair" {
    try std.testing.expect(supported(500, 256, 15867));
    try std.testing.expect(supported(500, 512, 15355));
    try std.testing.expect(!supported(400, 256, 15867));
    try std.testing.expect(!supported(500, 512, 15867));
    try std.testing.expect(!supported(500, 128, 16249));
    try std.testing.expect(!supported(0, 512, 15355));
}

test "GR III detail keeps flat colour, two-pixel shadow margins and highlights exact" {
    const flat = Sample{ .lab = .{ 52, 6, -4 }, .delta = @splat(0), .y = 0.2 };
    var samples: [25]Sample = @splat(flat);
    for (0..samples.len) |i| try std.testing.expectEqual(flat.lab, adjust(&samples, 5, i, false));

    samples[12] = .{ .lab = .{ 53, 7, -5 }, .delta = .{ 1, 1, -1 }, .y = 0.21 };
    const original = samples[12].lab;
    const changed = adjust(&samples, 5, 12, false);
    try std.testing.expect(!std.mem.eql(f64, &original, &changed));
    for ([_]usize{ 2, 10, 14, 22, 0, 24 }) |i| {
        samples[i].y = 0.02;
        try std.testing.expectEqual(original, adjust(&samples, 5, 12, false));
        samples[i] = flat;
    }
    samples[12].y = 0.9375;
    try std.testing.expectEqual(original, adjust(&samples, 5, 12, false));
}

test "GR III detail follows sensor phase through orientation 8 including clamped edges" {
    const w = 8;
    const h = 6;
    var source: [w * h]Sample = undefined;
    var upright: [h * w]Sample = undefined;
    for (&source, 0..) |*p, i| {
        const a: f64 = @floatFromInt((i * 7) % 11);
        const b: f64 = @floatFromInt((i * i + 3) % 17);
        p.* = .{ .lab = .{ 50 + a, b - 8, a - 5 }, .delta = .{ a / 8, 1 - b / 8, a / 4 - 1 }, .y = 0.18 + a / 128 };
        upright[(w - 1 - i % w) * h + i / w] = p.*;
    }
    for (0..source.len) |i| {
        const expected = adjust(&source, w, i, false);
        const actual = adjust(&upright, h, (w - 1 - i % w) * h + i / w, true);
        for (expected, actual) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-10);
    }
}
