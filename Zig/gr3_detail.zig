//! Fine detail transfer for GR III imports at ISO 100 to 500.
//! Each pass reads an immutable D50 Lab strip with a two-pixel halo.
const std = @import("std");
const Vec = @Vector(3, f64);

pub fn supported(iso: u16, black: u16, white: u16) bool {
    return iso == 500 and ((black == 256 and white == 15867) or
        (black == 512 and white == 15355));
}

const Sample = @import("import_scene.zig").DetailSample;

fn wide(i: usize, size: usize) [5]f64 {
    // Two passes of [1 2 1]/4, replicating the edge at each pass.
    if (i == 0) return .{ 0, 0, 10, 5, 1 };
    if (i == size - 1) return .{ 1, 5, 10, 0, 0 };
    return .{ 1, 4, 6, 4, 1 };
}

pub const Chroma = enum { local, adaptive, balanced };

pub fn adjust(input: []const Sample, w: usize, index: usize, rotated: bool, mode: Chroma) [3]f64 {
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
            if (mode == .adaptive) {
                delta += @as(Vec, p.delta) * @as(Vec, @splat(b));
                square += p.lab[0] * p.lab[0] * b;
            }
        }
    }

    // Subtracting the narrow blur twice isolates the finest band.
    const edge = @as(Vec, centre.lab) - small;
    const fine = edge - small + large;
    // Undo the quarter turn before identifying the measured RGGB site.
    // The crop and the first row of every halo are even in sensor space.
    const phase = if (rotated) (x & 1) + 1 - (y & 1) else (x & 1) + (y & 1);
    const dl, const raw_a, const db = centre.delta;
    // The red-site green correction already carries some red-green detail.
    const da = if (mode == .balanced) raw_a / 2 else raw_a;
    // Transfer the colour detail lost to noise reduction back to lightness.
    // The three measured channels need different gains on this sensor.
    const lift = switch (phase) {
        0 => edge[0] / 4 + db / 16 - da / 8,
        1 => 3 * (fine[0] + db) / 16 + da / 32,
        else => (fine[0] + db) / 4 - da / 16,
    };
    const light = lift - @max(0, 1 - 16 * centre.y) * dl;
    const variance = @max(0, square - large[0] * large[0]);
    // Use the narrow blur for colour on ordinary imports. Only the
    // ISO 500 detail option uses the wider contrast and colour estimates.
    const flat = 8 / (8 + variance);
    const weight = @min(1, 192 * (low - 0.020)) * @min(1, 8 * (0.9375 - centre.y));
    var lab = centre.lab;
    lab[0] += weight * light / @sqrt(1 + light * light / 9);
    inline for (1..3) |c| {
        const chroma = switch (mode) {
            .local, .balanced => -0.5 * edge[c],
            .adaptive => -0.375 * (1 - 0.5 * flat) * fine[c] + (0.375 * flat - 0.25) * delta[c],
        };
        lab[c] += weight * chroma;
    }
    return lab;
}

// The site correction recovers very fine texture, but misses some
// lightness variation one scale up. Transfer only that band of the
// correction, not the scene contrast. Use the first pass's colours to
// distinguish weak colour boundaries from isolated speckles.
pub fn refine(input: []const Sample, w: usize, index: usize) [3]f64 {
    const centre = input[index];
    if (centre.y <= 0.04 or centre.y >= 0.9375) return centre.lab;
    const h = input.len / w;
    const x = index % w;
    const y = index / w;
    const k = [5]f64{ 0, 1, 2, 1, 0 };
    const wx = wide(x, w);
    const wy = wide(y, h);
    var small: Vec = @splat(0);
    var large: Vec = @splat(0);
    var neighbours: Vec = @splat(0);
    var low = centre.y;
    for (0..5) |j| {
        const row = @min(h - 1, (y + j) -| 2) * w;
        for (0..5) |i| {
            const p = input[row + @min(w - 1, (x + i) -| 2)];
            if (p.y <= 0.04) return centre.lab;
            low = @min(low, p.y);
            const band: Vec = .{ p.delta[0], p.lab[1], p.lab[2] };
            small += band * @as(Vec, @splat(k[i] * k[j] / 16));
            large += band * @as(Vec, @splat(wx[i] * wy[j] / 256));
            // The four axial neighbours each have weight 2/16.
            if (k[i] * k[j] == 2) {
                const d = @as(Vec, p.lab) - @as(Vec, centre.lab);
                const distance = 1 + (d[1] * d[1] + d[2] * d[2]) / (0.3125 * 0.3125);
                neighbours += d / @as(Vec, @splat(distance * distance));
            }
        }
    }
    const weight = @min(1, 16 * (low - 0.04)) * @min(1, 8 * (0.9375 - centre.y));
    var lab = centre.lab;
    // Fade out weak detail that would otherwise amplify noise.
    const lift = small[0] - large[0];
    const power = lift * lift;
    lab[0] += 0.625 * lift * weight * power / (power + 0.125 * 0.125);
    const exposure = centre.y * 6;
    const colour = weight / (1 + exposure * exposure);
    // Keep a small contribution from the unfiltered Look where
    // noise reduction has made only a small colour change.
    _, const da, const db = centre.delta;
    const shift = da * da + db * db;
    const restore = shift / (96 * (0.25 + shift) * (1 + shift));
    inline for (1..3) |c| {
        const edge = centre.lab[c] - small[c];
        const fine = edge - small[c] + large[c];
        lab[c] -= colour * (fine / 4 + edge / 8 + neighbours[c] / 4 + restore * centre.delta[c]);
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
    for ([_]Chroma{ .local, .adaptive, .balanced }) |mode| {
        const flat = Sample{ .lab = .{ 52, 6, -4 }, .delta = @splat(0), .y = 0.2 };
        var samples: [25]Sample = @splat(flat);
        for (0..samples.len) |i| try std.testing.expectEqual(flat.lab, adjust(&samples, 5, i, false, mode));

        samples[12] = .{ .lab = .{ 53, 7, -5 }, .delta = .{ 1, 1, -1 }, .y = 0.21 };
        const original = samples[12].lab;
        const changed = adjust(&samples, 5, 12, false, mode);
        try std.testing.expect(!std.mem.eql(f64, &original, &changed));
        for ([_]usize{ 2, 10, 14, 22, 0, 24 }) |i| {
            samples[i].y = 0.02;
            try std.testing.expectEqual(original, adjust(&samples, 5, 12, false, mode));
            samples[i] = flat;
        }
        samples[12].y = 0.9375;
        try std.testing.expectEqual(original, adjust(&samples, 5, 12, false, mode));
    }
}

test "GR III detail follows sensor phase through orientation 8 including clamped edges" {
    for ([_]Chroma{ .local, .adaptive, .balanced }) |mode| {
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
            const expected = adjust(&source, w, i, false, mode);
            const actual = adjust(&upright, h, (w - 1 - i % w) * h + i / w, true, mode);
            for (expected, actual) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-10);
            if (mode == .local) {
                const rotated = refine(&upright, h, (w - 1 - i % w) * h + i / w);
                for (refine(&source, w, i), rotated) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-10);
            }
        }
    }
}

test "default GR III colour uses the three by three mean and shares the detail lightness" {
    const flat = Sample{ .lab = .{ 50, 0, 0 }, .delta = @splat(0), .y = 0.25 };
    var pixels: [25]Sample = @splat(flat);
    pixels[12].lab = .{ 54, 8, -16 };
    const local = adjust(&pixels, 5, 12, false, .local);
    const adaptive = adjust(&pixels, 5, 12, false, .adaptive);
    try std.testing.expectEqual(adaptive[0], local[0]);
    try std.testing.expectEqual(@as(f64, 5.0), local[1]);
    try std.testing.expectEqual(@as(f64, -10.0), local[2]);
}

test "GR III second pass transfers only corrected lightness and protects shadow margins" {
    const flat = Sample{ .lab = .{ 52, 6, -4 }, .delta = @splat(0), .y = 0.2 };
    var samples: [25]Sample = @splat(flat);
    samples[12].lab[0] += 2;
    for (samples, 0..) |sample, i| try std.testing.expectEqual(sample.lab, refine(&samples, 5, i));

    samples[12].delta[0] = 1;
    try std.testing.expectEqual([3]f64{ 54 + 0.625 * (7.0 / 64.0) * (49.0 / 113.0), 6, -4 }, refine(&samples, 5, 12));
    samples[12].delta[1] = 1;
    try std.testing.expect(refine(&samples, 5, 12)[1] < 6);
    samples[12].lab[1] += 2;
    const corrected = refine(&samples, 5, 12);
    try std.testing.expect(corrected[1] < 8 and corrected[1] > 6);
    try std.testing.expectEqual(@as(f64, -4), corrected[2]);
    for (0..samples.len) |i| {
        samples[i].y = 0.04;
        try std.testing.expectEqual(samples[12].lab, refine(&samples, 5, 12));
        samples[i].y = flat.y;
    }
    samples[12].y = 0.9375;
    try std.testing.expectEqual(samples[12].lab, refine(&samples, 5, 12));
}

test "GR III balanced import halves the red-green contribution to the lightness lift" {
    const flat = Sample{ .lab = .{ 52, 6, -4 }, .delta = .{ 0, 4, 1 }, .y = 0.2 };
    var samples: [36]Sample = @splat(flat);
    const full = samples;
    for (&samples) |*p| p.delta[1] /= 2;
    for (0..samples.len) |i| {
        const expected = adjust(&samples, 6, i, false, .local);
        try std.testing.expectEqual(expected, adjust(&full, 6, i, false, .balanced));
        try std.testing.expect(expected[0] != adjust(&full, 6, i, false, .local)[0]);
    }
}
