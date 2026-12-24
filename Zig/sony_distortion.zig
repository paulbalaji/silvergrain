//! Optional common-plane distortion for upright ILCE-7M4 imports.
const std = @import("std");
const arw = @import("arw2_input.zig");
const radial = @import("radial.zig");
const Polynomial = radial.Polynomial;
const q15: f64 = 32768;
const q30 = q15 * q15;

fn value(p: Polynomial, t: f64) f64 {
    return p[0] + t * (p[1] + t * (p[2] + t * p[3]));
}

// The maximum scale across the frame boundary can lie between a side
// and a corner. Of the two roots of P'(t), only the one with negative
// curvature can limit the fit. The 50 mm prime has this interior peak.
fn maximum(p: Polynomial, lo: f64, hi: f64) f64 {
    const end = @max(value(p, lo), value(p, hi));
    if (lo == hi) return end;
    const b, const c, const d = p[1..4].*;
    const disc = c * c - 3 * d * b;
    if (disc <= 0 or (d == 0 and c >= 0)) return end;
    const peak = if (d == 0) -b / (2 * c) else (-c - @sqrt(disc)) / (3 * d);
    return if (peak > lo and peak < hi) @max(end, value(p, peak)) else end;
}

fn fits(p: Polynomial, near: f64, far: f64, s: f64) bool {
    const a = s * near;
    const b = s * far;
    return s * maximum(p, a * a, b * b) <= 1;
}

// Largest Q15 s such that s P((s r)^2) <= 1 at all limiting radii.
// Bound the derivative of the source radius from below before searching.
fn fit(p: Polynomial, near: f64, far: f64) !Polynomial {
    if (!(near > 0 and near <= far and far <= 1) or
        p[0] + 3 * @min(p[1], 0) + 5 * @min(p[2], 0) + 7 * @min(p[3], 0) <= 0 or
        fits(p, near, far, 1 / near)) return error.InvalidLensCorrection;
    var low: u32 = 0;
    var high: u32 = @intFromFloat(@ceil(q15 / near));
    while (low + 1 < high) {
        const mid = (low + high) / 2;
        if (fits(p, near, far, @as(f64, @floatFromInt(mid)) / q15)) low = mid else high = mid;
    }
    const s = @as(f64, @floatFromInt(low)) / q15;
    var result = p;
    var power = s;
    for (&result) |*term| {
        term.* *= power;
        power *= s * s;
    }
    return result;
}

fn project(knots: [16]i16, optics: arw.Optics, zoom: bool) !Polynomial {
    // As for lateral CA, the displacement is zero at the first knot.
    // The common-plane knots use Q14 instead of the lateral scale.
    var p = radial.fromKnots(knots, 16384);
    p = try fit(p, (optics.cy - 1) / optics.radius, 1);

    // Match the conversion's fixed-point precision before fitting the
    // default crop. Only the expanding zoom uses an unsigned Q15 centre.
    for (&p, 0..) |*term, i| {
        const unit = if (i == 0 and zoom and term.* > 1) q15 else q30;
        term.* = @round(term.* * unit) / unit;
        if (@abs(term.*) >= 2) return error.InvalidLensCorrection;
    }
    if (!(p[0] > 0) or p[0] == 1 or (!zoom and p[0] > 1)) return error.InvalidLensCorrection;
    return p;
}

fn crop(p: Polynomial, optics: arw.Optics) !Polynomial {
    const cx = optics.cx - @as(f64, @floatFromInt(arw.crop[0]));
    const cy = optics.cy - @as(f64, @floatFromInt(arw.crop[1]));
    const right = @as(f64, @floatFromInt(arw.crop[2])) - cx;
    const bottom = @as(f64, @floatFromInt(arw.crop[3])) - cy;
    // Reserve one sample at the nearest side for barrel distortion.
    // Pincushion distortion reaches the farthest corner first.
    const edge = if (p[0] > 1)
        @min(cx, cy, right, bottom) - 1
    else
        std.math.hypot(@max(cx, right), @max(cy, bottom));
    const r = edge / optics.radius;
    return fit(p, r, r);
}

pub fn polynomial(input: *const arw.Input) !Polynomial {
    const optics = input.optics();
    const zoom = input.layout == .lossless;
    const p = try project(try input.distortion(), optics, zoom);
    return if (zoom) crop(p, optics) else p;
}

// Synthetic Q14 samples. Reference coefficients use independent
// least-squares projection and an exhaustive search over Q15 scales.
test "compressed prime fits the interior maximum and preserves Q30 precision" {
    const optics = arw.Optics{ .cx = 3520, .cy = 2344, .radius = @sqrt(3520.0 * 3520 + 2344.0 * 2344) };
    const knots = [16]i16{ 0, 1, 3, 7, 13, 20, 28, 36, 45, 54, 62, 69, 75, 78, 78, 75 };
    const p = try project(knots, optics, false);
    try std.testing.expectEqual(Polynomial{ 1068584320 / q30, 12510910 / q30, -7801653 / q30, 214958 / q30 }, p);
    try std.testing.expectError(error.InvalidLensCorrection, project(@splat(0), optics, false));
}

test "lossless zoom preserves mixed precision and fits opposite crop limits" {
    const optics = arw.Optics{ .cx = 3519, .cy = 2343, .radius = @sqrt(3519.0 * 3519 + 2343.0 * 2343) };
    const barrel = [16]i16{ 0, -6, -25, -57, -100, -154, -217, -290, -369, -453, -540, -628, -714, -796, -870, -934 };
    const pincushion = [16]i16{ 0, 1, 3, 7, 12, 21, 32, 46, 65, 90, 120, 158, 204, 261, 329, 411 };
    const wide = try project(barrel, optics, true);
    const long = try project(pincushion, optics, true);
    try std.testing.expectEqual(Polynomial{ 33614 / q15, -102159192 / q30, 38468752 / q30, -540005 / q30 }, wide);
    try std.testing.expectEqual(Polynomial{ 1049274612 / q30, 9912779 / q30, 14072565 / q30, 462216 / q30 }, long);
    for ([_]Polynomial{ wide, long }, [_]f64{ 32763 / q15, 32775 / q15 }) |p, s| {
        const adjusted = try crop(p, optics);
        for (adjusted, p, 0..) |term, original, i|
            try std.testing.expectApproxEqAbs(original * std.math.pow(f64, s, @floatFromInt(2 * i + 1)), term, 1e-14);
    }
    try std.testing.expectError(error.InvalidLensCorrection, project(barrel, optics, false));
    try std.testing.expectError(error.InvalidLensCorrection, crop(.{ 0.8, 0, 0, 0 }, optics));
    try std.testing.expectError(error.InvalidLensCorrection, crop(.{ 0.7, -0.5, 0, 0 }, optics));
}
