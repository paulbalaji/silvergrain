//! Convert ZR NEFInfo lens polynomials to a three-plane rectilinear map.
//! The two sample grids reproduce the measured lossless DNG conversions.
//! They are independent of the image, lens coefficients and scene content.
const std = @import("std");
const Polynomial = [4]f64;

pub const Lens = extern struct {
    shift: [2]f64,
    radial: [4]f64, // scale, quadratic, cubic, quartic
    red: [3]f64, // constant offset, quadratic, cubic
    blue: [3]f64,
};

pub const Map = struct {
    cx: f64,
    cy: f64,
    radius: f64,
    planes: [3]Polynomial,
};

// Project radial displacement, not scale. At r = i/n the basis for
// displacement is (r, r^3, r^5, r^7). The origin contributes zero.
// Orthogonalise these four columns once, keeping each polynomial in
// the original basis as well. Fold the extra r on the input into the
// weights so callers can work directly with scale samples.
fn weights(comptime n: usize) [n]Polynomial {
    @setEvalBranchQuota(50000);
    var columns: [4][n]comptime_float = undefined;
    var basis: [4][4]comptime_float = @splat(@splat(0));
    var norm: [4]comptime_float = @splat(0);
    for (0..4) |i| {
        basis[i][i] = 1;
        for (0..n) |j| {
            const r = @as(comptime_float, j + 1) / @as(comptime_float, n);
            columns[i][j] = r;
            for (0..i) |_| columns[i][j] *= r * r;
        }
        for (0..i) |k| {
            var dot: comptime_float = 0;
            for (0..n) |j| dot += columns[i][j] * columns[k][j];
            const a = dot / norm[k];
            for (0..n) |j| columns[i][j] -= a * columns[k][j];
            for (0..4) |j| basis[i][j] -= a * basis[k][j];
        }
        for (columns[i]) |x| norm[i] += x * x;
    }
    var result: [n]Polynomial = undefined;
    for (0..n) |j| {
        const r = @as(comptime_float, j + 1) / @as(comptime_float, n);
        for (0..4) |i| {
            var w: comptime_float = 0;
            for (0..4) |k| w += columns[k][j] * basis[k][i] / norm[k];
            result[j][i] = r * w;
        }
    }
    return result;
}

// Constant, quadratic and quartic terms already belong to the basis.
// Only r^3 needs projecting on the 20-point grid.
const cubic: Polynomial = blk: {
    var p: Polynomial = @splat(0);
    for (weights(19), 1..) |row, i| {
        const r = @as(f64, @floatFromInt(i)) / 19;
        for (&p, row) |*v, w| v.* += w * r * r * r;
    }
    break :blk p;
};

fn even(a: f64, b: f64, c: f64, d: f64) Polynomial {
    return .{ a + c * cubic[0], b + c * cubic[1], d + c * cubic[2], c * cubic[3] };
}

pub fn scale(p: Polynomial, squared: f64) f64 {
    return p[0] + squared * (p[1] + squared * (p[2] + squared * p[3]));
}

fn compose(green: Polynomial, ca: [3]f64) Polynomial {
    // Keep exact grid coordinates exact for constant colour offsets.
    // Even rounding below an integer can change the 1/32 sampling phase.
    if (ca[1] == 0 and ca[2] == 0) {
        var p = green;
        for (&p) |*v| v.* *= 1 + ca[0];
        return p;
    }
    const colour = even(1 + ca[0], ca[1], ca[2], 0);
    var p = green;
    // Sample the colour correction at the green source radius. Project
    // just the residual to avoid losing precision in small CA offsets.
    const rows = comptime weights(32);
    for (rows, 1..) |row, i| {
        const r = @as(f64, @floatFromInt(i)) / 32;
        const g = scale(green, r * r);
        const source = r * g;
        const correction = g * (scale(colour, source * source) - 1);
        for (&p, row) |*v, w| v.* += w * correction;
    }
    return p;
}

/// Centre and radius are in active pixel coordinates. The shift spans
/// pixel centres, whereas the DNG centre is a fraction of the full extent.
pub fn project(lens: Lens, width: f64, height: f64, w: f64, h: f64) Map {
    const cx = width / 2 + lens.shift[0] * width / (width - 1);
    const cy = height / 2 + lens.shift[1] * height / (height - 1);
    const k = lens.radial;
    var green = even(1, k[1], k[2], k[3]);
    for (&green) |*v| v.* *= k[0];
    var planes = [3]Polynomial{ compose(green, lens.red), green, compose(green, lens.blue) };
    // Coefficients use the ratio of diagonals. Only evaluation uses
    // the distance to the farthest corner from the shifted centre.
    const ratio = (width * width + height * height) / (w * w + h * h);
    for (&planes) |*p| {
        p[1] *= ratio;
        p[2] *= ratio * ratio;
        p[3] *= ratio * ratio * ratio;
    }
    return .{ .cx = cx, .cy = cy, .radius = std.math.hypot(@max(cx, width - cx), @max(cy, height - cy)), .planes = planes };
}

test "project NEF radial and lateral terms against an independent least squares calculation" {
    const lens = Lens{
        .shift = .{ -0.5, 0.25 },
        .radial = .{ 32.0 / 31.0, -12.0 / 64.0, 6.0 / 64.0, -1.0 / 64.0 },
        .red = .{ 3.0 / 65536.0, 2.0 / 65536.0, 1.0 / 65536.0 },
        .blue = .{ 6.0 / 65536.0, 5.0 / 65536.0, 4.0 / 65536.0 },
    };
    const map = project(lens, 6064, 4040, 6048, 4032);
    try std.testing.expectApproxEqAbs(3031.499917532575, map.cx, 1e-10);
    try std.testing.expectApproxEqAbs(2020.250061896509, map.cy, 1e-10);
    try std.testing.expectApproxEqAbs(std.math.hypot(6064 - map.cx, map.cy), map.radius, 1e-10);
    // SVD solution for sampled source radii at i/19, then i/32.
    const expected = [3]Polynomial{
        .{ 1.03125857275280, -0.16095964846466, 0.06813607020265, -0.01946444861664 },
        .{ 1.03121153983034, -0.16099186770880, 0.06813727794747, -0.01946323602250 },
        .{ 1.03130516443355, -0.16089725151044, 0.06814396853703, -0.01947067863698 },
    };
    for (map.planes, expected) |plane, values| {
        for (plane, values) |actual, target| try std.testing.expectApproxEqAbs(target, actual, 1e-12);
    }
}

test "radial projection preserves even terms and keeps uncorrected planes exact" {
    const lens = Lens{
        .shift = @splat(0),
        .radial = .{ 1, -0.125, 0, 0.0625 },
        .red = @splat(0),
        .blue = @splat(0),
    };
    const map = project(lens, 16, 12, 8, 6);
    for (map.planes) |plane| try std.testing.expectEqual(Polynomial{ 1, -0.5, 1, 0 }, plane);
}
