//! Common-plane correction from the R6 Mark III CTMD lens table.
const std = @import("std");

pub const Lens = struct {
    radial: [4]f64,
    points: [23][2]f64,
    count: usize,
};

// Empirical mm per table unit from the converted illumination radii.
const pitch = 0.00531275545;
const crop = std.math.hypot(@as(f64, 3480), 2320);
const active = std.math.hypot(@as(f64, 3492), 2332);

fn float(n: u16) f64 {
    return @floatFromInt(n);
}

// The conversion stores both distortion and illumination in focal-length
// units at six decimal places. Round before changing to crop coordinates.
fn rounded(value: f64) f64 {
    return @round(value * 1e6) / 1e6;
}

fn distortion(lens: []align(1) const u16, focal: f64, corner: f64) ![4]f64 {
    const n: usize = lens[245];
    if (lens[568] != 0 or lens[545] != 16384 or lens[568 + n - 1] < 4000) return error.InvalidTable;

    // Least squares on displacement at the recorded, nonuniform radii.
    // The origin contributes zero to all four odd powers.
    var rows: [4][5]f64 = @splat(@splat(0));
    for (1..n) |i| {
        const radius = lens[568 + i];
        const delta = float(lens[545 + i]) - 16384;
        if (radius <= lens[567 + i] or radius > 4600 or @abs(delta) > 4096) return error.InvalidTable;
        const x = float(radius) * pitch / focal * crop / active;
        var basis: [5]f64 = undefined;
        basis[0] = x;
        for (1..4) |j| basis[j] = basis[j - 1] * x * x;
        basis[4] = x * delta / (16383 * 1.25);
        for (&rows, basis[0..4]) |*row, weight| {
            for (row, basis) |*v, b| v.* += b * weight;
        }
    }
    for (0..4) |i| {
        const pivot = rows[i][i];
        if (pivot < 1e-8) return error.InvalidTable;
        for (rows[i][i..]) |*v| v.* /= pivot;
        for (&rows, 0..) |*row, j| {
            if (i == j) continue;
            const factor = row[i];
            for (row[i..], rows[i][i..]) |*v, b| v.* -= factor * b;
        }
    }

    var scale = 1 + rows[0][4];
    if (!(scale > 0)) return error.InvalidTable;
    var p: [4]f64 = undefined;
    for (1..4) |j| p[j] = rows[j][4] / scale;
    const t = corner * corner;
    const limit = 1 / (1 + t * (p[1] + t * (p[2] + t * p[3])));
    if (!(limit > 0)) return error.InvalidTable;
    // Pincushion distortion (RF50) requires an extra reduction. Rescale
    // the polynomial argument as well as the overall magnification.
    if (limit < scale) {
        const ratio = limit / scale;
        var power = ratio * ratio;
        for (p[1..]) |*v| {
            v.* *= power;
            power *= ratio * ratio;
        }
        scale = limit;
    }
    p[0] = rounded(scale);
    if (!(p[0] > 0 and p[0] <= 1)) return error.InvalidTable;
    var power = t;
    for (p[1..]) |*v| {
        v.* = rounded(v.*) * (p[0] * power);
        power *= t;
    }
    return p;
}

/// The caller has already verified the body, RF lens ID and CTMD layout.
pub fn fit(lens: []align(1) const u16) !Lens {
    if (lens.len != 750) return error.InvalidTable;
    const n: usize = switch (lens[598]) {
        20 => 12,
        45 => 23,
        50 => 17,
        else => return error.UnsupportedLens,
    };
    const samples: usize = if (lens[598] == 20) 14 else n;
    if (lens[244] != n or lens[245] != samples or lens[361] != 0 or lens[246] != 8191)
        return error.InvalidTable;

    const focal = float(lens[598]);
    const fpx = focal * 6982 / 36;
    const p = try distortion(lens, focal, crop / fpx);
    const corner = p[0] + p[1] + p[2] + p[3];
    if (!(corner > 0 and corner <= 1)) return error.InvalidTable;

    // Validate even the outer samples. Keep the segment enclosing the
    // farthest source radius. Beyond it illumination can fall below 1/8.
    var result = Lens{ .radial = p, .points = @splat(@splat(0)), .count = 0 };
    var minimum: u16 = 8191;
    for (0..n) |i| {
        const radius = lens[361 + i];
        const light = lens[246 + i];
        if (radius > 4600 or (i > 0 and radius <= lens[360 + i]) or light == 0 or light > 8191)
            return error.InvalidTable;
        minimum = @min(minimum, light);
        const r = rounded(float(radius) * pitch / focal) * (fpx / crop);
        if (result.count == 0) {
            const value = rounded(float(minimum) / 8191);
            if (value < 0.125) return error.InvalidTable;
            result.points[i] = .{ r, value };
            if (r >= corner) result.count = i + 1;
        }
    }
    if (result.count < 2) return error.InvalidTable;
    return result;
}

fn example(wide: bool) [750]u16 {
    var lens: [750]u16 = @splat(0);
    lens[598] = if (wide) 20 else 50;
    lens[244] = if (wide) 12 else 17;
    lens[245] = if (wide) 14 else 17;
    for (0..lens[245]) |i| {
        lens[568 + i] = @intCast(i * (4500 / (lens[245] - 1)));
        const sample = if (wide) 16384 - 15 * i * i else 16384 + i * i;
        lens[545 + i] = @intCast(sample - 3 * (i % 4));
    }
    for (0..lens[244]) |i| {
        lens[361 + i] = @intCast(i * (4500 / (lens[244] - 1)));
        lens[246 + i] = @intCast(8191 - 300 * i);
    }
    lens[248] = 8000; // Local rise must retain the preceding minimum.
    return lens;
}

test "R6 distortion rounds the focal model before crop scaling and rescales pincushion" {
    // Independent least squares on the two synthetic tables.
    const expected = [2][4]f64{
        .{ 0.999778, -0.10146533572892942, -0.0005365168754673368, 0.0004085177017014925 },
        .{ 0.989683, 0.011626101225189967, -0.0031754368955013474, 0.0016595464251436313 },
    };
    for ([_]bool{ true, false }, expected, [_]usize{ 10, 16 }) |wide, radial, count| {
        const result = try fit(&example(wide));
        for (result.radial, radial) |actual, want| try std.testing.expectApproxEqAbs(want, actual, 1e-13);
        try std.testing.expectEqual(count, result.count);
        try std.testing.expectEqual(@as(f64, 0.963374), result.points[2][1]);
    }
}

test "R6 validates the full illumination table but limits gain only over the crop" {
    var lens = example(true);
    lens[256] = 819;
    const result = try fit(&lens);
    try std.testing.expectApproxEqAbs(@as(f64, 0.9068458730046866), result.points[9][0], 1e-13);
    lens[255] = 819;
    try std.testing.expectError(error.InvalidTable, fit(&lens));
    lens[255] = 5000;
    lens[372] = lens[371];
    try std.testing.expectError(error.InvalidTable, fit(&lens));
    lens = example(true);
    lens[569] = 0;
    try std.testing.expectError(error.InvalidTable, fit(&lens));
    lens = example(true);
    lens[245] = 13;
    try std.testing.expectError(error.InvalidTable, fit(&lens));
    lens = example(true);
    try std.testing.expectError(error.InvalidTable, fit(lens[0..598]));
}

test "R6 retains the complete RF45 interpolation segment enclosing the mapped corner" {
    var lens: [750]u16 = @splat(0);
    lens[598] = 45;
    lens[244] = 23;
    lens[245] = 23;
    for (0..23) |i| {
        lens[568 + i] = @intCast(i * 204);
        lens[545 + i] = 16384;
        lens[361 + i] = @intCast(i * 204);
        lens[246 + i] = if (i > 20) 900 else 8191;
    }
    const result = try fit(&lens);
    try std.testing.expectEqual([4]f64{ 1, 0, 0, 0 }, result.radial);
    try std.testing.expectEqual(21, result.count);
    try std.testing.expect(result.points[19][0] < 1 and result.points[20][0] >= 1);
    lens[246 + 20] = 900;
    try std.testing.expectError(error.InvalidTable, fit(&lens));
}
