// Adobe Digital Negative Specification 1.6, pp. 85–88, dual illuminants
// and the ForwardMatrix branch of CameraToXYZ_D50.
// https://paulbourke.org/dataformats/dng/dng_spec_1_6_0_0.pdf#page=85
const std = @import("std");
const finite = std.math.isFinite;

/// First illuminant's share, interpolated in reciprocal colour temperature.
pub fn weight(firstK: f64, secondK: f64, kelvin: f64) !f64 {
    for ([_]f64{ firstK, secondK, kelvin }) |k| {
        if (!finite(k) or k <= 0) return error.InvalidTemperature;
    }
    if (firstK == secondK) return error.InvalidTemperature;
    const low = @min(firstK, secondK);
    const high = @max(firstK, secondK);
    const k = std.math.clamp(kelvin, low, high);
    // (1/k - 1/high) / (1/low - 1/high), with bounded factors.
    const low_share = (low / k) * ((high - k) / (high - low));
    return if (firstK == low) low_share else 1 - low_share;
}

// D50 XYZ to linear ProPhoto RGB, W3C CSS Color 4 conversion matrices.
// https://www.w3.org/TR/css-color-4/#color-conversion-code
const prophoto = [9]f64{
    1.3457868816471583,  -0.25557208737979464, -0.05110186497554526,
    -0.5446307051249019, 1.5082477428451468,   0.02052744743642139,
    0,                   0,                    1.2119675456389452,
};

fn transform(matrix: [9]f64, input: [3]f64) [3]f64 {
    var output: [3]f64 = undefined;
    for (&output, 0..) |*channel, row| {
        const i = 3 * row;
        channel.* = matrix[i] * input[0] + matrix[i + 1] * input[1] + matrix[i + 2] * input[2];
    }
    return output;
}

/// Row-major ForwardMatrix1/2, identity CameraCalibration and unity AnalogBalance.
/// Camera samples are linear and unbalanced. Preserve signed values and headroom.
pub fn convert(first: [9]f64, second: [9]f64, weightFirst: f64, neutral: [3]f64, camera: [3]f64) ![3]f64 {
    if (!finite(weightFirst) or weightFirst < 0 or weightFirst > 1) return error.InvalidWeight;
    var forward: [9]f64 = undefined;
    for (&forward, first, second) |*coefficient, a, b| {
        if (!finite(a) or !finite(b)) return error.InvalidMatrix;
        coefficient.* = weightFirst * a + (1 - weightFirst) * b;
    }

    // With AB and CC both identity, the reference neutral is the camera
    // neutral. Scale its largest channel to one before inverting the diagonal.
    const peak = @max(neutral[0], neutral[1], neutral[2]);
    var balanced: [3]f64 = undefined;
    for (&balanced, camera, neutral) |*channel, sample, n| {
        if (!finite(n) or n <= 0) return error.InvalidNeutral;
        if (!finite(sample)) return error.InvalidSample;
        channel.* = sample * (peak / n);
    }
    const rgb = transform(prophoto, transform(forward, balanced));
    for (rgb) |channel| if (!finite(channel)) return error.InvalidSample;
    return rgb;
}

test "inverse temperature interpolation clamps and respects illuminant order" {
    const expect = std.testing.expectEqual;
    try expect(@as(f64, 1), try weight(3000, 6000, 2500));
    try expect(@as(f64, 0), try weight(3000, 6000, 7500));
    try expect(@as(f64, 0.5), try weight(3000, 6000, 4000));
    try std.testing.expectApproxEqAbs(@as(f64, 0.2), try weight(3000, 6000, 5000), 1e-14);
    try std.testing.expectApproxEqAbs(@as(f64, 0.8), try weight(6000, 3000, 5000), 1e-14);
    try std.testing.expectError(error.InvalidTemperature, weight(3000, 3000, 4000));
    try std.testing.expectError(error.InvalidTemperature, weight(0, 6000, 4000));
    try std.testing.expectError(error.InvalidTemperature, weight(3000, 6000, std.math.nan(f64)));
}

// Synthetic camera with ProPhoto primaries, using the W3C RGB to D50 XYZ matrix.
const fixture = [9]f64{
    0.7977666449006423, 0.13518129740053308, 0.0313477341283922,
    0.2880748288194013, 0.711835234241873,   0.00008993693872564,
    0,                  0,                   0.8251046025104602,
};

fn expectRgb(expected: [3]f64, actual: [3]f64) !void {
    for (expected, actual) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-12);
}

test "constant profile maps normalized neutral to white and preserves signed linear RGB" {
    const neutral = [3]f64{ 0.5, 1, 0.25 };
    try expectRgb(.{ 1, 1, 1 }, try convert(fixture, fixture, 0.75, neutral, neutral));
    try expectRgb(.{ -0.5, 0.25, 2 }, try convert(fixture, fixture, 0.25, .{ 2, 4, 1 }, .{ -0.25, 0.25, 0.5 }));
}

test "dual profile interpolates the columns of a red-blue swapped camera" {
    var swapped = fixture;
    for (0..3) |i| std.mem.swap(f64, &swapped[3 * i], &swapped[3 * i + 2]);
    const white = [3]f64{ 1, 1, 1 };
    const red = [3]f64{ 1, 0, 0 };
    try expectRgb(red, try convert(fixture, swapped, 1, white, red));
    try expectRgb(.{ 0, 0, 1 }, try convert(fixture, swapped, 0, white, red));
    try expectRgb(.{ 0.25, 0, 0.75 }, try convert(fixture, swapped, 0.25, white, red));
    try expectRgb(white, try convert(fixture, swapped, 0.25, white, white));
}

test "reject invalid weights, matrices, neutrals and samples" {
    const white = [3]f64{ 1, 1, 1 };
    var invalid = fixture;
    invalid[7] = std.math.nan(f64);
    try std.testing.expectError(error.InvalidMatrix, convert(fixture, invalid, 0.5, white, white));
    try std.testing.expectError(error.InvalidWeight, convert(fixture, fixture, 1.1, white, white));
    try std.testing.expectError(error.InvalidNeutral, convert(fixture, fixture, 0.5, .{ 0, 1, 1 }, white));
    try std.testing.expectError(error.InvalidSample, convert(fixture, fixture, 0.5, white, .{ 1, std.math.inf(f64), 1 }));
}
