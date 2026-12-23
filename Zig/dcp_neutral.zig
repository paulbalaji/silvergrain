// DNG 1.7.1 ch. 6, pp. 101–102. Only three-channel cameras with identity
// CameraCalibration and unity AnalogBalance are supported by the probe.
const std = @import("std");
const dcp = @import("dcp.zig");
const matrix = @import("dcp_matrix.zig");
const Matrix = [9]f64;
const Vector = [3]f64;
const XY = struct { x: f64, y: f64 };

fn temperature(code: ?u16) !f64 {
    return switch (code orelse return error.MissingLight) {
        17 => 2856, // Standard A
        20 => 5503, // D55
        21 => 6504, // D65
        22 => 7504, // D75
        23 => 5003, // D50
        else => error.UnsupportedLight,
    };
}

pub fn weight(p: dcp.Profile, kelvin: f64) !f64 {
    if (p.matrix2 == null) return 1;
    return matrix.weight(try temperature(p.illuminant1), try temperature(p.illuminant2), kelvin);
}

// Robertson (1968) method, Wyszecki & Stiles tabulation. Reciprocal megakelvin,
// CIE 1960 u, v and isotemperature line slope. Retain the published
// 325-mired u value used by the DNG SDK, before the later correction.
const lines = [_][4]f64{
    .{ 0, 0.18006, 0.26352, -0.24341 },
    .{ 10, 0.18066, 0.26589, -0.25479 },
    .{ 20, 0.18133, 0.26846, -0.26876 },
    .{ 30, 0.18208, 0.27119, -0.28539 },
    .{ 40, 0.18293, 0.27407, -0.30470 },
    .{ 50, 0.18388, 0.27709, -0.32675 },
    .{ 60, 0.18494, 0.28021, -0.35156 },
    .{ 70, 0.18611, 0.28342, -0.37915 },
    .{ 80, 0.18740, 0.28668, -0.40955 },
    .{ 90, 0.18880, 0.28997, -0.44278 },
    .{ 100, 0.19032, 0.29326, -0.47888 },
    .{ 125, 0.19462, 0.30141, -0.58204 },
    .{ 150, 0.19962, 0.30921, -0.70471 },
    .{ 175, 0.20525, 0.31647, -0.84901 },
    .{ 200, 0.21142, 0.32312, -1.0182 },
    .{ 225, 0.21807, 0.32909, -1.2168 },
    .{ 250, 0.22511, 0.33439, -1.4512 },
    .{ 275, 0.23247, 0.33904, -1.7298 },
    .{ 300, 0.24010, 0.34308, -2.0637 },
    .{ 325, 0.24702, 0.34655, -2.4681 },
    .{ 350, 0.25591, 0.34951, -2.9641 },
    .{ 375, 0.26400, 0.35200, -3.5814 },
    .{ 400, 0.27218, 0.35407, -4.3633 },
    .{ 425, 0.28039, 0.35577, -5.3762 },
    .{ 450, 0.28863, 0.35714, -6.7262 },
    .{ 475, 0.29685, 0.35823, -8.5955 },
    .{ 500, 0.30505, 0.35907, -11.324 },
    .{ 525, 0.31320, 0.35968, -15.628 },
    .{ 550, 0.32129, 0.36011, -23.325 },
    .{ 575, 0.32931, 0.36038, -40.770 },
    .{ 600, 0.33724, 0.36051, -116.45 },
};

fn correlated(xy: XY) !f64 {
    const denominator = 3 - 2 * xy.x + 12 * xy.y;
    const u = 4 * xy.x / denominator;
    const v = 6 * xy.y / denominator;
    var previous: f64 = 0;
    for (lines, 0..) |line, i| {
        const mired, const x, const y, const slope = line;
        const distance = ((v - y) - slope * (u - x)) / @sqrt(1 + slope * slope);
        if (distance <= 0) {
            if (i == 0) return error.InvalidTemperature;
            const start = lines[i - 1][0];
            return 1e6 / (start + (mired - start) * previous / (previous - distance));
        }
        previous = distance;
    }
    return error.InvalidTemperature;
}

// Match the DNG SDK's ColorMatrix normalization before interpolating.
// Scaling each calibration separately can change the interpolated white.
fn normalized(input: Matrix) !Matrix {
    var peak: f64 = 0;
    for (0..3) |row| {
        const i = row * 3;
        const d50 = input[i] * 0.9642956764295676 + input[i + 1] + input[i + 2] * 0.8251046025104602;
        if (!std.math.isFinite(d50)) return error.InvalidMatrix;
        peak = @max(peak, d50);
    }
    if (peak <= 0) return error.InvalidMatrix;
    const scale = if (peak < 0.99 or peak > 1.01) 1 / peak else 1;
    var out: Matrix = undefined;
    for (&out, input) |*c, v| c.* = @round(v * scale * 10000) / 10000;
    return out;
}

fn determinant(a: Vector, b: Vector, c: Vector) f64 {
    return a[0] * (b[1] * c[2] - b[2] * c[1]) +
        a[1] * (b[2] * c[0] - b[0] * c[2]) +
        a[2] * (b[0] * c[1] - b[1] * c[0]);
}

// Solve ColorMatrix * XYZ = camera neutral, then normalize XYZ to xy.
fn solve(m: Matrix, neutral: Vector) !XY {
    const x: Vector = .{ m[0], m[3], m[6] };
    const y: Vector = .{ m[1], m[4], m[7] };
    const z: Vector = .{ m[2], m[5], m[8] };
    const det = determinant(x, y, z);
    if (!std.math.isFinite(det) or @abs(det) < 1e-12) return error.InvalidMatrix;
    const xyz = Vector{ determinant(neutral, y, z) / det, determinant(x, neutral, z) / det, determinant(x, y, neutral) / det };
    for (xyz) |v| if (!std.math.isFinite(v) or v <= 0) return error.InvalidNeutral;
    const sum = xyz[0] + xyz[1] + xyz[2];
    return .{ .x = xyz[0] / sum, .y = xyz[1] / sum };
}

pub fn infer(p: dcp.Profile, neutral: Vector) !f64 {
    for (neutral) |v| if (!std.math.isFinite(v) or v <= 0) return error.InvalidNeutral;
    const first = try normalized(p.matrix1 orelse return error.InvalidMatrix);
    const second = if (p.matrix2) |m| try normalized(m) else return correlated(try solve(first, neutral));
    var white = XY{ .x = 0.3457, .y = 0.3585 }; // D50
    for (0..30) |_| {
        const share = try weight(p, try correlated(white));
        var m: Matrix = undefined;
        for (&m, first, second) |*v, a, b| v.* = share * a + (1 - share) * b;
        const next = try solve(m, neutral);
        if (@abs(next.x - white.x) + @abs(next.y - white.y) < 1e-7) return correlated(next);
        white = next;
    }
    return error.UnstableWhitePoint;
}

test "Robertson reference off the locus and nominal CIE whites" {
    // Colour 0.4.7 uv_to_CCT_Robertson1968 published example, Duv +0.00833333.
    const u = 0.193741375998230;
    const v = 0.315221043940594;
    const d = 2 * u - 8 * v + 4;
    const off_locus = XY{ .x = 3 * u / d, .y = 2 * v / d };
    try std.testing.expectApproxEqAbs(@as(f64, 6500.0162), try correlated(off_locus), 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 5003), try correlated(.{ .x = 0.3457, .y = 0.3585 }), 5);
    try std.testing.expectApproxEqAbs(@as(f64, 6504), try correlated(.{ .x = 0.3127, .y = 0.3290 }), 5);
    try std.testing.expectApproxEqAbs(@as(f64, 2856), try correlated(.{ .x = 0.44757, .y = 0.40745 }), 5);
}

test "dual calibration recovers a 4000 K neutral, independent of scale and order" {
    // Forward projection of the 250 mired white (XYZ 1.00979395, 1, 0.64444212)
    // through the two synthetic cameras with weights 0.49009210526 and 0.50990789474.
    const p = dcp.Profile{
        .matrix1 = .{ 0.8, 0.1, 0, 0, 1, 0, 0, -0.1, 0.9 },
        .matrix2 = .{ 0.76, 0.1, 0.01, -0.1, 1.05, 0.06, 0.02, -0.07, 0.9 },
        .illuminant1 = 17,
        .illuminant2 = 21,
    };
    const neutral = Vector{ 0.8961515711721773, 1, 0.5087875681266146 };
    const k = try infer(p, neutral);
    try std.testing.expectApproxEqAbs(@as(f64, 4000), k, 0.02);
    var reversed = p;
    std.mem.swap(?Matrix, &reversed.matrix1, &reversed.matrix2);
    std.mem.swap(?u16, &reversed.illuminant1, &reversed.illuminant2);
    for (&reversed.matrix2.?) |*c| c.* *= 2;
    try std.testing.expectApproxEqAbs(k, try infer(reversed, .{ neutral[0] * 2, 2, neutral[2] * 2 }), 1e-8);
}

test "singular calibration and unusable white points fail closed" {
    const p = dcp.Profile{ .matrix1 = .{ 1, 0, 0, 0, 1, 0, 0, 0, 1 } };
    try std.testing.expectError(error.InvalidNeutral, infer(p, .{ 1, 0, 1 }));
    try std.testing.expectError(error.InvalidNeutral, infer(p, .{ 1, 1, std.math.nan(f64) }));
    try std.testing.expectError(error.InvalidTemperature, infer(p, .{ 1, 1, 100 }));
    const singular = dcp.Profile{ .matrix1 = .{ 1, 0, 0, 0, 1, 0, 0, 1, 0 } };
    try std.testing.expectError(error.InvalidMatrix, infer(singular, .{ 1, 1, 1 }));
}

test "oscillating calibration is rejected instead of returning an arbitrary endpoint" {
    const p = dcp.Profile{
        .matrix1 = .{ 0.8, 0.1, 0, 0, 1, 0, 0, -0.1, 0.9 },
        .matrix2 = .{ 0.45, 0.15, 0.15, -0.1, 1.05, 0.06, 0.1, 0.1, 0.85 },
        .illuminant1 = 17,
        .illuminant2 = 21,
    };
    try std.testing.expectError(error.UnstableWhitePoint, infer(p, .{ 0.80747549, 1, 0.62093788 }));
}
