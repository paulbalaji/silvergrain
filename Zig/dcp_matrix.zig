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

// Inverse of the DNG SDK's ProPhoto matrix after SetMatrixToPCS scales
// each row to D50 (x=0.3457, y=0.3585). The rounded SDK primaries differ
// from CSS Color 4. See dng_color_space.cpp:205 and :993, revision de700ad4.
const prophoto = [9]f64{
    1.3457530095537378,  -0.2556031200444401, -0.051024668244744435,
    -0.5444259962796411, 1.5080962193746295,  0.02047184674802992,
    0,                   0,                   1.2119675456389452,
};

fn transform(matrix: [9]f64, input: [3]f64) [3]f64 {
    var output: [3]f64 = undefined;
    for (&output, 0..) |*channel, row| {
        const i = 3 * row;
        channel.* = matrix[i] * input[0] + matrix[i + 1] * input[1] + matrix[i + 2] * input[2];
    }
    return output;
}

/// Match dng_color_spec::SetWhiteXY. Use the same bounded camera white
/// for sensor clipping and diagonal inversion.
pub fn cameraWhite(neutral: [3]f64) ![3]f64 {
    for (neutral) |n| if (!finite(n) or n <= 0) return error.InvalidNeutral;
    const peak = @max(neutral[0], neutral[1], neutral[2]);
    var white: [3]f64 = undefined;
    for (&white, neutral) |*channel, n| channel.* = @max(0.001, n / peak);
    return white;
}

/// Row-major ForwardMatrix1/2, identity CameraCalibration and unity AnalogBalance.
/// Camera samples are linear and unbalanced. Preserve signed values and headroom.
pub fn convert(first: [9]f64, second: [9]f64, weightFirst: f64, neutral: [3]f64, camera: [3]f64) ![3]f64 {
    const forward = try interpolateForward(first, second, weightFirst);
    return applyForward(forward, try cameraWhite(neutral), camera);
}

pub fn interpolateForward(first: [9]f64, second: [9]f64, weightFirst: f64) ![9]f64 {
    if (!finite(weightFirst) or weightFirst < 0 or weightFirst > 1) return error.InvalidWeight;
    var forward: [9]f64 = undefined;
    for (&forward, first, second) |*coefficient, a, b| {
        if (!finite(a) or !finite(b)) return error.InvalidMatrix;
        coefficient.* = weightFirst * a + (1 - weightFirst) * b;
    }
    return forward;
}

/// Use the frame's interpolated matrix and bounded cameraWhite result.
/// Keep the division and both matrix products in their original order.
pub fn applyForward(forward: [9]f64, white: [3]f64, camera: [3]f64) ![3]f64 {
    var balanced: [3]f64 = undefined;
    for (&balanced, camera, white) |*channel, sample, n| {
        if (!finite(sample)) return error.InvalidSample;
        channel.* = sample / n;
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

// Synthetic camera using the SDK’s D50-normalised ProPhoto primaries.
const fixture = [9]f64{
    0.7977791548308091, 0.13521341573664958, 0.03130310586210897,
    0.288,              0.7119,              0.0001,
    0,                  0,                   0.8251046025104602,
};

fn expectRgb(expected: [3]f64, actual: [3]f64) !void {
    for (expected, actual) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-12);
}

test "constant profile maps normalised neutral to white and preserves signed linear RGB" {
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

test "asymmetric dual ForwardMatrix matches an independent PCS solve" {
    // DNG SDK de700ad4, dng_color_spec.cpp:324, :564 and :594.
    // NumPy solve(ProPhotoToPCS, interpolatedForward @ balancedCamera).
    // Both forward matrices are already normalised to PCS white.
    const first = [9]f64{
        0.6830427708042771,    0.2410739191073919,  0.04017898651789865,
        0.13,                  0.93,                -0.06,
        -0.020124502500255128, 0.11068476375140321, 0.7345443412593121,
    };
    const second = [9]f64{
        0.8538034635053464,  0.14062645281264533,  -0.03013423988842399,
        0.26,                0.78,                 -0.04,
        0.04970509653677471, -0.11929223168825931, 0.8946917376619448,
    };
    const share = try weight(2856, 6504, 4700);
    const expected = [3]f64{ 0.7555638637012801, 0.19254727490806786, 0.3956562883673551 };
    try expectRgb(expected, try convert(first, second, share, .{ 0.55, 1, 0.34 }, .{ 0.4125, 0.25, 0.1275 }));
    // Extreme WB still uses at most 1000x gain after normalising the peak.
    const neutral = [3]f64{ 0.0002, 2, 1 };
    try expectRgb(.{ 0.001, 1, 0.5 }, try cameraWhite(neutral));
    try expectRgb(expected, try convert(first, second, share, neutral, .{ 0.00075, 0.25, 0.1875 }));
}
