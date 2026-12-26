// DNG 1.7.1 ch. 6, pp. 101–102. Three-channel cameras with identity
// CameraCalibration. The iPhone linear DNG path accounts for AnalogBalance.
const std = @import("std");
const dcp = @import("dcp.zig");
const matrix = @import("dcp_matrix.zig");
const Matrix = [9]f64;
const Vector = [3]f64;
const XY = struct { x: f64, y: f64 };
const pcs_white = Vector{ 0.9642956764295676, 1, 0.8251046025104602 };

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

// Match the DNG SDK's ColorMatrix normalisation before interpolating.
// Scaling each calibration separately can change the interpolated white.
fn normalized(input: Matrix) !Matrix {
    var peak: f64 = 0;
    for (multiply(input, pcs_white)) |d50| {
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

pub fn solveLinear(m: Matrix, rhs: Vector) !Vector {
    const x: Vector = .{ m[0], m[3], m[6] };
    const y: Vector = .{ m[1], m[4], m[7] };
    const z: Vector = .{ m[2], m[5], m[8] };
    const det = determinant(x, y, z);
    if (!std.math.isFinite(det) or @abs(det) < 1e-12) return error.InvalidMatrix;
    return .{ determinant(rhs, y, z) / det, determinant(x, rhs, z) / det, determinant(x, y, rhs) / det };
}

// Solve ColorMatrix * XYZ = camera neutral, then normalise XYZ to xy.
fn solve(m: Matrix, neutral: Vector) !XY {
    const xyz = try solveLinear(m, neutral);
    for (xyz) |v| if (!std.math.isFinite(v) or v <= 0) return error.InvalidNeutral;
    const sum = xyz[0] + xyz[1] + xyz[2];
    return .{ .x = xyz[0] / sum, .y = xyz[1] / sum };
}

fn interpolate(first: Matrix, second: Matrix, share: f64) Matrix {
    var m: Matrix = undefined;
    for (&m, first, second) |*v, a, b| v.* = share * a + (1 - share) * b;
    return m;
}

pub fn infer(p: dcp.Profile, neutral: Vector) !f64 {
    for (neutral) |v| if (!std.math.isFinite(v) or v <= 0) return error.InvalidNeutral;
    const first = try normalized(p.matrix1 orelse return error.InvalidMatrix);
    const second = if (p.matrix2) |m| try normalized(m) else return correlated(try solve(first, neutral));
    return dualTemperature(p, neutral, first, second);
}

fn dualTemperature(p: dcp.Profile, neutral: Vector, first: Matrix, second: Matrix) !f64 {
    var white = XY{ .x = 0.3457, .y = 0.3585 }; // D50
    for (0..30) |_| {
        const share = try weight(p, try correlated(white));
        const next = try solve(interpolate(first, second, share), neutral);
        if (@abs(next.x - white.x) + @abs(next.y - white.y) < 1e-7) return correlated(next);
        white = next;
    }
    return error.UnstableWhitePoint;
}

const bradford_matrix = Matrix{
    0.8951,  0.2664,  -0.1614,
    -0.7502, 1.7135,  0.0367,
    0.0389,  -0.0685, 1.0296,
};

fn multiply(m: Matrix, v: Vector) Vector {
    var result: Vector = undefined;
    for (&result, 0..) |*c, i| c.* = m[3 * i] * v[0] + m[3 * i + 1] * v[1] + m[3 * i + 2] * v[2];
    return result;
}

// Validate both endpoints even when the inferred white selects just one.
fn calibration(input: ?Matrix) !Matrix {
    const original = input orelse return error.InvalidMatrix;
    const m = try normalized(original);
    // Quantising a singular matrix can make the rounded result invertible.
    for ([_]Matrix{ original, m }) |coefficients| {
        const det = determinant(coefficients[0..3].*, coefficients[3..6].*, coefficients[6..9].*);
        if (!std.math.isFinite(det) or @abs(det) < 1e-12) return error.InvalidMatrix;
    }
    for (multiply(m, pcs_white)) |v| if (!std.math.isFinite(v) or v <= 0) return error.InvalidMatrix;
    return m;
}

pub const iphone_models = [_][:0]const u8{
    "iPhone19,2 back camera",
    "iPhone19,2 back ultra wide camera",
    "iPhone19,2 back telephoto camera",
};

pub fn iphoneNeutral(p: dcp.Profile, model: []const u8, a: Matrix, d65: Matrix, analog: Vector) ![4]f64 {
    return iphoneWhite(p, model, a, d65, analog, false);
}

// Reconstruct the controlled SDR white from the embedded As Shot reading.
pub fn iphoneRoundedNeutral(p: dcp.Profile, model: []const u8, a: Matrix, d65: Matrix, analog: Vector) ![4]f64 {
    return iphoneWhite(p, model, a, d65, analog, true);
}

const Isotherm = struct { u: f64, v: f64, du: f64, dv: f64 };

// Interpolate the locus and the unit line directions in reciprocal temperature.
fn isotherm(kelvin: f64) !Isotherm {
    const mired = 1e6 / kelvin;
    for (lines[0 .. lines.len - 1], lines[1..]) |a, b| {
        if (mired < a[0] or mired > b[0]) continue;
        const t = (mired - a[0]) / (b[0] - a[0]);
        const left = (1 - t) / @sqrt(1 + a[3] * a[3]);
        const right = t / @sqrt(1 + b[3] * b[3]);
        const du = left + right;
        const dv = left * a[3] + right * b[3];
        const length = @sqrt(du * du + dv * dv);
        return .{
            .u = (1 - t) * a[1] + t * b[1],
            .v = (1 - t) * a[2] + t * b[2],
            .du = du / length,
            .dv = dv / length,
        };
    }
    return error.InvalidTemperature;
}

fn signedTint(kelvin: f64, xyz: Vector) !f64 {
    const line = try isotherm(kelvin);
    const denominator = xyz[0] + 15 * xyz[1] + 3 * xyz[2];
    const du = 4 * xyz[0] / denominator - line.u;
    const dv = 6 * xyz[1] / denominator - line.v;
    return -3000 * (du * line.du + dv * line.dv);
}

pub fn asShot(p: dcp.Profile, neutral: Vector) ![2]f64 {
    const kelvin = try infer(p, neutral);
    const target = try calibrationAt(p, kelvin);
    return .{ kelvin, try signedTint(kelvin, try solveLinear(target, neutral)) };
}

fn calibrationAt(p: dcp.Profile, kelvin: f64) !Matrix {
    const first = try calibration(p.matrix1);
    const second = if (p.matrix2) |m| try calibration(m) else first;
    return interpolate(first, second, try weight(p, kelvin));
}

fn whiteXYZ(kelvin: f64, tint: f64) !Vector {
    const line = try isotherm(kelvin);
    const u = line.u - tint / 3000 * line.du;
    const v = line.v - tint / 3000 * line.dv;
    return .{ 1.5 * u / v, 1, 2 / v - 0.5 * u / v - 5 };
}

pub fn sliderPosition(k: f64, tint: f64) [2]f64 {
    return .{ std.math.clamp(k, 2000, 50000), std.math.clamp(tint, -150, 150) };
}

// A warm isotherm can cross Z = 0. Keep moving along the edge at the
// requested X/Y instead of freezing every channel at the crossing.
fn sliderXYZ(kelvin: f64, tint: f64) !Vector {
    if (!(kelvin >= 2000 and kelvin <= 50000 and @abs(tint) <= 150)) return error.InvalidTemperature;
    var xyz = try whiteXYZ(kelvin, tint);
    xyz[2] = @max(0, xyz[2]);
    return xyz;
}

// Set each channel's gain limit relative to its own As Shot response.
// The knee ends at or below that response, even for very warm captures.
fn boundedResponse(response: Vector, capture: Vector) !Vector {
    const peak = @max(response[0], response[1], response[2]);
    const capture_peak = @max(capture[0], capture[1], capture[2]);
    if (peak <= 0) return error.InvalidNeutral;
    var result = response;
    for (&result, capture) |*v, channel| {
        if (!std.math.isFinite(v.*) or !std.math.isFinite(channel) or channel <= 0) return error.InvalidNeutral;
        // Compare before rounding the knee down to its floor and back up.
        const end = @min(1.25 / 16.0, channel / capture_peak);
        if (v.* / peak >= end) continue;
        const floor = peak * (end / 1.25);
        const width = floor / 2;
        const offset = @max(0, v.* - (floor - width / 2));
        v.* = floor + offset * offset / (2 * width);
    }
    return result;
}

pub fn custom(p: dcp.Profile, selected: [2]f64, analog: Vector, capture: Vector) !Vector {
    const kelvin, const tint = selected;
    const xyz = try sliderXYZ(kelvin, tint);
    var camera = multiply(try calibrationAt(p, kelvin), xyz);
    // Restore AnalogBalance after normalisation, as for the camera profile.
    if (@min(camera[0], camera[1], camera[2]) > 0) camera = try matrix.cameraWhite(camera);
    for (&camera, analog) |*v, gain| v.* *= gain;
    return matrix.cameraWhite(try boundedResponse(camera, capture));
}

test "custom RAW white round trips dual illuminants and signed tint" {
    for ([_]f64{ 2856, 4000, 6504 }) |k| {
        const neutral = try custom(dual_fixture, .{ k, 0 }, @splat(1), @splat(1));
        try std.testing.expectApproxEqAbs(k, try infer(dual_fixture, neutral), 1);
        const green = try custom(dual_fixture, .{ k, -20 }, @splat(1), @splat(1));
        const magenta = try custom(dual_fixture, .{ k, 20 }, @splat(1), @splat(1));
        try std.testing.expect(green[0] / green[1] > magenta[0] / magenta[1]);
    }
    // Even beyond Z = 0 the red/green balance should keep moving.
    const warm = try custom(dual_fixture, .{ 2000, 50 }, @splat(1), @splat(1));
    const end = try custom(dual_fixture, .{ 2000, 150 }, @splat(1), @splat(1));
    try std.testing.expect(warm[0] / warm[1] > end[0] / end[1]);
    try std.testing.expectError(error.InvalidTemperature, custom(dual_fixture, .{ 5000, std.math.nan(f64) }, @splat(1), @splat(1)));
}

fn iphoneWhite(p: dcp.Profile, model: []const u8, a: Matrix, d65: Matrix, analog: Vector, comptime rounded: bool) ![4]f64 {
    if (!std.mem.eql(u8, p.model, model)) return error.WrongModel;
    for (iphone_models) |expected| {
        if (std.mem.eql(u8, model, expected)) break;
    } else return error.WrongModel;
    if (!std.mem.eql(u8, p.name, "Adobe Standard") or p.illuminant1 != 17 or p.illuminant2 != 21 or
        p.matrix2 == null) return error.UnsupportedProfile;

    // These linear DNGs have a unity AsShotNeutral. Undo AnalogBalance to
    // find the scene white in the embedded ColorMatrix calibration.
    var white: Vector = undefined;
    for (&white, analog) |*v, gain| {
        if (!std.math.isFinite(gain) or gain <= 0) return error.InvalidNeutral;
        v.* = 1 / gain;
    }
    const first = try calibration(a);
    const second = try calibration(d65);
    var kelvin = try dualTemperature(p, white, first, second);
    var xyz = try solveLinear(interpolate(first, second, try weight(p, kelvin)), white);
    for (xyz) |v| if (!std.math.isFinite(v) or v <= 0) return error.InvalidNeutral;

    // A valid embedded white just inside the last line can snap to 1650 K.
    // Retain its exact temperature, XYZ and interpolation weight in that case.
    const snapped_kelvin = 50 * @round(kelvin / 50);
    if (rounded and 1e6 / snapped_kelvin <= lines[lines.len - 1][0]) {
        // Measure signed tint in CIE 1960 uv at the unrounded temperature.
        const tint = @round(try signedTint(kelvin, xyz));

        // Rebuild XYZ at the rounded settings and update the DCP weight too.
        kelvin = snapped_kelvin;
        xyz = try whiteXYZ(kelvin, tint);
        for (xyz) |v| if (!std.math.isFinite(v) or v <= 0) return error.InvalidNeutral;
    }

    // Project that same white through the DCP before restoring AnalogBalance.
    var neutral = multiply(try calibrationAt(p, kelvin), xyz);
    for (&neutral, analog) |*v, gain| {
        v.* *= gain;
        if (!std.math.isFinite(v.*) or v.* <= 0) return error.InvalidNeutral;
    }
    const green = neutral[1];
    for (&neutral) |*v| {
        v.* /= green;
        if (!std.math.isFinite(v.*) or v.* <= 0) return error.InvalidNeutral;
    }
    return .{ kelvin, neutral[0], 1, neutral[2] };
}

/// DNG tags 50721 and 50722 are row-major 3x3 matrices, 50727 is AnalogBalance.
/// Returns kelvin and the DCP camera neutral relative to green on success.
pub fn sg_iphone_neutral(
    profile_bytes: [*]const u8,
    length: usize,
    model: [*:0]const u8,
    a: [*]const f64,
    d65: [*]const f64,
    analog: *const [3]f64,
    result: *[4]f64,
) callconv(.c) c_int {
    const p = dcp.parse(profile_bytes[0..length]) catch return 1;
    result.* = iphoneNeutral(p, std.mem.span(model), a[0..9].*, d65[0..9].*, analog.*) catch |err|
        return if (err == error.WrongModel) 2 else 3;
    return 0;
}

// Round the DNG baseline alone, before adding the slider and profile offset.
pub fn iphoneBaseline(baseline: f64) f64 {
    // Compare in EV. Multiplication alone can put the exact DNG
    // midpoint 803/200 just below the halfway mark in hundredths.
    const magnitude = @abs(baseline);
    const low = @floor(magnitude * 100);
    const closest = if (magnitude >= (low + 0.5) / 100) low + 1 else low;
    return if (baseline < 0) -closest / 100 else closest / 100;
}

/// Offline SDR controls. Return kelvin, RGB neutral and the applied baseline.
/// Monochrome uses the exact embedded solve and DNG exposure.
pub fn sg_iphone_controlled(
    profile_bytes: [*]const u8,
    length: usize,
    model: [*:0]const u8,
    a: [*]const f64,
    d65: [*]const f64,
    analog: *const [3]f64,
    baseline: f64,
    rounded: bool,
    result: *[5]f64,
) callconv(.c) c_int {
    const p = dcp.parse(profile_bytes[0..length]) catch return 1;
    if (!std.math.isFinite(baseline) or @abs(baseline) > 32) return 3;
    const white = (if (rounded)
        iphoneRoundedNeutral(p, std.mem.span(model), a[0..9].*, d65[0..9].*, analog.*)
    else
        iphoneNeutral(p, std.mem.span(model), a[0..9].*, d65[0..9].*, analog.*)) catch |err|
        return if (err == error.WrongModel) 2 else 3;
    result.* = white ++ [1]f64{if (rounded) iphoneBaseline(baseline) else baseline};
    return 0;
}

/// Dual ColorMatrix path for identity CameraCalibration and unity AnalogBalance.
/// Multiply unbalanced linear camera RGB by this row-major matrix exactly once.
/// The result is signed linear ProPhoto RGB, with no exposure or tone adjustment.
pub fn cameraToProPhoto(p: dcp.Profile, neutral: Vector) !Matrix {
    if (p.forward1 != null or p.forward2 != null) return error.UnsupportedProfile;
    const first = try calibration(p.matrix1);
    const second = try calibration(p.matrix2);
    const white = try matrix.cameraWhite(neutral);
    const kelvin = try dualTemperature(p, white, first, second);
    const m = interpolate(first, second, try weight(p, kelvin));
    const xyz = try solveLinear(m, white);
    for (xyz) |v| if (!std.math.isFinite(v) or v <= 0) return error.InvalidNeutral;
    const source = multiply(bradford_matrix, xyz);
    for (source) |v| if (!std.math.isFinite(v) or v <= 0) return error.InvalidNeutral;
    return adaptWhite(m, white, source);
}

// Use the requested temperature directly. Re-inferring it from a bounded
// camera white can move the illuminant or leave the Robertson table.
pub fn customToProPhoto(p: dcp.Profile, capture: Vector, selected: [2]f64) !Matrix {
    const kelvin, const tint = selected;
    const xyz = try sliderXYZ(kelvin, tint);
    const m = try calibrationAt(p, kelvin);
    var camera = multiply(m, xyz);
    const peak = @max(camera[0], camera[1], camera[2]);
    if (peak <= 0) return error.InvalidNeutral;
    for (&camera) |*v| v.* /= peak;
    // Keep the original solve order, before limiting either response.
    const cone = multiply(bradford_matrix, try solveLinear(m, camera));
    const shot = try calibrationAt(p, try infer(p, capture));
    const original = multiply(bradford_matrix, try solveLinear(shot, capture));
    const source = try boundedResponse(cone, original);
    const white = try boundedResponse(camera, capture);
    return adaptWhite(m, white, source);
}

fn adaptWhite(m: Matrix, white: Vector, source: Vector) !Matrix {
    const target = multiply(bradford_matrix, pcs_white);

    // Adapt inverse ColorMatrix to D50 in Bradford cone space. Scaling each
    // column by camera white cancels the white division in applyForward.
    var forward: Matrix = undefined;
    for (0..3) |col| {
        var camera = Vector{ 0, 0, 0 };
        camera[col] = white[col];
        var cone = multiply(bradford_matrix, try solveLinear(m, camera));
        for (&cone, source, target) |*c, from, to| c.* *= to / from;
        const adapted = try solveLinear(bradford_matrix, cone);
        for (adapted, 0..) |v, row| forward[3 * row + col] = v;
    }
    var result: Matrix = undefined;
    for (0..3) |col| {
        var unit = Vector{ 0, 0, 0 };
        unit[col] = 1;
        const rgb = try matrix.applyForward(forward, white, unit);
        for (rgb, 0..) |v, row| result[3 * row + col] = v;
    }
    return result;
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

const dual_fixture = dcp.Profile{
    .matrix1 = .{ 0.8, 0.1, 0, 0, 1, 0, 0, -0.1, 0.9 },
    .matrix2 = .{ 0.76, 0.1, 0.01, -0.1, 1.05, 0.06, 0.02, -0.07, 0.9 },
    .illuminant1 = 17,
    .illuminant2 = 21,
};

test "iPhone linear neutral projects the embedded 4000 K white through the matching DCP" {
    const a = dual_fixture.matrix1.?;
    const d65 = dual_fixture.matrix2.?;
    // Reciprocal of the synthetic 250 mired camera white below. DCP A is
    // identity and D65 scales red by 1/2 and blue by 3/4 before balance.
    const analog = Vector{ 1.0 / 0.8961515711721773, 1, 1.0 / 0.5087875681266146 };
    for (iphone_models) |model| {
        var p = dual_fixture;
        p.model = model;
        p.name = "Adobe Standard";
        const same = try iphoneNeutral(p, model, a, d65, analog);
        for (same[1..]) |v| try std.testing.expectApproxEqAbs(@as(f64, 1), v, 1e-12);
        p.matrix1 = .{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
        p.matrix2 = .{ 0.5, 0, 0, 0, 1, 0, 0, 0, 0.75 };
        const out = try iphoneNeutral(p, model, a, d65, analog);
        try std.testing.expectApproxEqAbs(@as(f64, 4000), out[0], 0.02);
        try std.testing.expectApproxEqAbs(@as(f64, 0.83952650), out[1], 1e-7);
        try std.testing.expectEqual(@as(f64, 1), out[2]);
        try std.testing.expectApproxEqAbs(@as(f64, 1.10515788), out[3], 1e-7);
    }
}

test "iPhone rounds embedded temperature and signed tint before DCP interpolation" {
    const identity = Matrix{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    var p = dual_fixture;
    p.model = iphone_models[0];
    p.name = "Adobe Standard";
    p.matrix1 = identity;
    p.matrix2 = .{ 0.5, 0, 0, 0, 1, 0, 0, 0, 0.75 };
    // Synthetic 4882 K / +8.65 and 4730 K / -9.4. With identity embedded
    // matrices AnalogBalance is reciprocal XYZ. Reproject at +9 and -9.
    const cases = [_]struct { analog: Vector, expected: [4]f64 }{
        .{
            .analog = .{ 1.0325368204988192, 1, 1.241827775750786 },
            .expected = .{ 4900, 0.6274791667172758, 1, 0.8163220395752289 },
        },
        .{
            .analog = .{ 0.9959474183187075, 1, 1.18031223511183 },
            .expected = .{ 4750, 0.6438104798142961, 1, 0.824637025894999 },
        },
    };
    for (cases) |case| {
        const white = try iphoneRoundedNeutral(p, p.model, identity, identity, case.analog);
        for (white, case.expected) |v, expected| try std.testing.expectApproxEqAbs(expected, v, 1e-12);
    }
    try std.testing.expectError(error.InvalidTemperature, isotherm(1650));
    try std.testing.expectError(error.InvalidNeutral, iphoneRoundedNeutral(p, p.model, identity, identity, .{ 1, 0, 1 }));
}

test "iPhone retains the embedded white when snapping would leave the Robertson table" {
    const identity = Matrix{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    var p = dual_fixture;
    p.model = iphone_models[0];
    p.name = "Adobe Standard";
    p.matrix1 = identity;
    p.matrix2 = identity;
    // A point between the last two locus entries, near 1670 K.
    const u = 0.3368;
    const v = 0.3605;
    const analog = Vector{ v / (1.5 * u), 1, v / (2 - 0.5 * u - 5 * v) };
    const exact = try iphoneNeutral(p, p.model, identity, identity, analog);
    try std.testing.expect(exact[0] > 1e6 / 600.0 and exact[0] < 1675);
    try std.testing.expectEqual(exact, try iphoneRoundedNeutral(p, p.model, identity, identity, analog));
}

test "iPhone baseline rounds half a hundredth away from zero before exposure" {
    try std.testing.expectEqual(@as(f64, 4.13), iphoneBaseline(4.125));
    try std.testing.expectEqual(@as(f64, -4.13), iphoneBaseline(-4.125));
    try std.testing.expectEqual(@as(f64, 4.12), iphoneBaseline(4.1249));
    try std.testing.expectEqual(@as(f64, 4.02), iphoneBaseline(803.0 / 200.0));
    try std.testing.expectEqual(@as(f64, -4.02), iphoneBaseline(-803.0 / 200.0));
    try std.testing.expectEqual(@as(f64, 4.01), iphoneBaseline(4.015 - 1e-12));
    try std.testing.expectEqual(@as(f64, 4.02), iphoneBaseline(4.015 + 1e-12));
}

test "iPhone neutral rejects other modules, incompatible lights and invalid numbers" {
    const a = dual_fixture.matrix1.?;
    const d65 = dual_fixture.matrix2.?;
    const analog = Vector{ 1.0 / 0.8961515711721773, 1, 1.0 / 0.5087875681266146 };
    var p = dual_fixture;
    p.model = "iPhone19,2 front camera";
    try std.testing.expectError(error.WrongModel, iphoneNeutral(p, p.model, a, d65, analog));
    p.model = iphone_models[0];
    try std.testing.expectError(error.WrongModel, iphoneNeutral(p, iphone_models[1], a, d65, analog));
    p.name = "Adobe Standard v2";
    try std.testing.expectError(error.UnsupportedProfile, iphoneNeutral(p, p.model, a, d65, analog));
    p.name = "Adobe Standard";
    p.illuminant2 = 23;
    try std.testing.expectError(error.UnsupportedProfile, iphoneNeutral(p, p.model, a, d65, analog));
    p.illuminant2 = 21;
    for ([_]f64{ 0, -1, std.math.inf(f64), std.math.nan(f64) }) |bad| {
        try std.testing.expectError(error.InvalidNeutral, iphoneNeutral(p, p.model, a, d65, .{ 1, bad, 1 }));
    }
    try std.testing.expectError(error.InvalidMatrix, iphoneNeutral(p, p.model, @splat(0), d65, analog));
    var broken = d65;
    broken[8] = std.math.nan(f64);
    try std.testing.expectError(error.InvalidMatrix, iphoneNeutral(p, p.model, a, broken, analog));
    p.matrix1 = .{ -1, 1, 0, 0, 1, 0, 0, 0, 1 };
    p.matrix2 = p.matrix1;
    try std.testing.expectError(error.InvalidNeutral, iphoneNeutral(p, p.model, a, d65, analog));

    var out: [4]f64 = @splat(0);
    try std.testing.expectEqual(1, sg_iphone_neutral("", 0, iphone_models[0].ptr, &a, &d65, &analog, &out));
    try std.testing.expectEqual([4]f64{ 0, 0, 0, 0 }, out);
}

test "dual calibration recovers a 4000 K neutral, independent of scale and order" {
    // Forward projection of the 250 mired white (XYZ 1.00979395, 1, 0.64444212)
    // through the two synthetic cameras with weights 0.49009210526 and 0.50990789474.
    const p = dual_fixture;
    const neutral = Vector{ 0.8961515711721773, 1, 0.5087875681266146 };
    const k = try infer(p, neutral);
    try std.testing.expectApproxEqAbs(@as(f64, 4000), k, 0.02);
    var reversed = p;
    std.mem.swap(?Matrix, &reversed.matrix1, &reversed.matrix2);
    std.mem.swap(?u16, &reversed.illuminant1, &reversed.illuminant2);
    for (&reversed.matrix2.?) |*c| c.* *= 2;
    const scaled = Vector{ neutral[0] * 2, 2, neutral[2] * 2 };
    try std.testing.expectApproxEqAbs(k, try infer(reversed, scaled), 1e-8);
    const direct = try cameraToProPhoto(p, neutral);
    const swapped = try cameraToProPhoto(reversed, scaled);
    for (direct, swapped) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-12);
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

test "inverse ColorMatrix adapts both endpoints and interpolated white to ProPhoto" {
    // Project Robertson 400, 250 and 125 mired whites through the fixture.
    // NumPy reference: solve(ProPhotoToPCS, solve(B, diag(D50cones / whiteCones)
    // @ B @ inv(ColorMatrix))) @ sample, with no camera gain on the sample.
    const cases = [_]struct { neutral: Vector, expected: Vector }{
        .{
            .neutral = .{ 1, 0.9780317825110558, 0.13478977854998175 },
            .expected = .{ 0.15000362887215082, 0.5006247391191353, 0.6852954499050092 },
        },
        .{
            .neutral = .{ 0.8961515711721773, 1, 0.5087875681266145 },
            .expected = .{ 0.1662602127065383, 0.4231488456583866, 0.25848414109342727 },
        },
        .{
            .neutral = .{ 0.7510336225510604, 0.9125921061781448, 1 },
            .expected = .{ 0.24069786236204616, 0.4549593790157304, 0.1440029748157698 },
        },
    };
    for (cases, [_]f64{ 2500, 4000, 8000 }) |case, k| {
        const m = try cameraToProPhoto(dual_fixture, case.neutral);
        for (multiply(m, case.neutral)) |v| try std.testing.expectApproxEqAbs(@as(f64, 1), v, 1e-12);
        const rgb = multiply(m, .{ 0.2, 0.35, 0.125 });
        for (rgb, case.expected) |actual, expected| try std.testing.expectApproxEqAbs(expected, actual, 1e-8);

        // The same patch must stay grey when the selected white lies
        // four temperature steps from a different capture.
        const capture = try custom(dual_fixture, .{ k + 100, 0 }, @splat(1), @splat(1));
        const selected = [2]f64{ k, 0 };
        const white = try custom(dual_fixture, selected, @splat(1), capture);
        for (white, case.neutral) |v, n| try std.testing.expectApproxEqAbs(n, v, 1e-12);
        const manual = try customToProPhoto(dual_fixture, capture, selected);
        for (multiply(manual, case.neutral)) |v| try std.testing.expectApproxEqAbs(@as(f64, 1), v, 1e-12);
    }
}

test "inverse ColorMatrix rejects invalid endpoints and camera white" {
    const neutral = Vector{ 0.9, 1, 0.5 };
    var p = dual_fixture;
    p.matrix2 = null;
    try std.testing.expectError(error.InvalidMatrix, cameraToProPhoto(p, neutral));
    p.matrix2 = .{ 1, 0, 0, 0, 1, 0, 0, 1, 0 };
    try std.testing.expectError(error.InvalidMatrix, cameraToProPhoto(p, neutral));
    p.matrix2 = .{ 1, 0, 0, 0, 1, 0, 0, 0, -1 };
    try std.testing.expectError(error.InvalidMatrix, cameraToProPhoto(p, neutral));
    p = dual_fixture;
    p.matrix1.?[3] = std.math.nan(f64);
    try std.testing.expectError(error.InvalidMatrix, cameraToProPhoto(p, neutral));
    p = dual_fixture;
    p.illuminant2 = p.illuminant1;
    try std.testing.expectError(error.InvalidTemperature, cameraToProPhoto(p, neutral));
    p.illuminant2 = null;
    try std.testing.expectError(error.MissingLight, cameraToProPhoto(p, neutral));
    p = dual_fixture;
    p.matrix1 = .{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    p.matrix2 = p.matrix1;
    // Positive XYZ with a negative Bradford blue response.
    try std.testing.expectError(error.InvalidNeutral, cameraToProPhoto(p, .{ 1, 1, 0.01 }));
    p.forward1 = p.matrix1;
    try std.testing.expectError(error.UnsupportedProfile, cameraToProPhoto(p, neutral));
    for ([_]f64{ 0, -1, std.math.inf(f64), std.math.nan(f64) }) |bad| {
        try std.testing.expectError(error.InvalidNeutral, cameraToProPhoto(dual_fixture, .{ 1, bad, 1 }));
    }
}

test "iPhone rejects singular calibration before normalisation rounds the rows" {
    try std.testing.expectError(error.InvalidMatrix, calibration(.{ 1, 0, 0, 0, 1, 0.2, 0.5, 0.5, 0.1 }));
}

fn patchDistance(a: Vector, b: Vector) f64 {
    var squared: f64 = 0;
    for (a, b) |x, y| squared += (x - y) * (x - y);
    return @sqrt(squared);
}

test "the first white balance step from a warm capture keeps grey continuous" {
    // Public tungsten capture, expressed in the test camera's calibration.
    const k = 2318.165;
    const capture = try matrix.cameraWhite(multiply(try calibrationAt(dual_fixture, k), try whiteXYZ(k, 0.011)));
    const kelvin, const tint = try asShot(dual_fixture, capture);
    const grey = multiply(try cameraToProPhoto(dual_fixture, capture), capture);
    for ([_][2]f64{ .{ -25, 0 }, .{ 25, 0 }, .{ 0, -1 }, .{ 0, 1 } }) |step| {
        const dk, const dt = step;
        const first = try customToProPhoto(dual_fixture, capture, .{ kelvin + dk, tint + dt });
        const second = try customToProPhoto(dual_fixture, capture, .{ kelvin + 2 * dk, tint + 2 * dt });
        const next = multiply(first, capture);
        const change = patchDistance(grey, next);
        try std.testing.expect(change > 0 and change <= 2 * patchDistance(next, multiply(second, capture)));
    }
}

test "adjacent RAW white balance steps keep grey continuous across the Bradford limit" {
    const identity = Matrix{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    var p = dual_fixture;
    p.matrix1 = identity;
    p.matrix2 = identity;
    // Selecting the capture white again must preserve even a weak blue cone.
    for (33..51) |t| {
        const tint: f64 = @floatFromInt(t);
        const capture = try matrix.cameraWhite(try whiteXYZ(2500, tint));
        try std.testing.expectEqual(try cameraToProPhoto(p, capture), try customToProPhoto(p, capture, .{ 2500, tint }));
    }
    // A manual white above the knee must still neutralise its own patch,
    // even at the slider boundary or next to a weak blue capture response.
    for ([_][4]f64{
        .{ 2100, 0, 2000, 0 },
        .{ 2000, 15, 2000, 14 },
        .{ 2500, 33, 2500, 32 },
        .{ 2694, 50, 2719, 50 },
    }) |pair| {
        const capture = try matrix.cameraWhite(try whiteXYZ(pair[0], pair[1]));
        const patch = try whiteXYZ(pair[2], pair[3]);
        const selected = pair[2..4].*;
        try std.testing.expectEqual(try matrix.cameraWhite(patch), try custom(p, selected, @splat(1), capture));
        const m = try customToProPhoto(p, capture, selected);
        const rgb = multiply(m, patch);
        for (rgb) |v| try std.testing.expectApproxEqAbs(rgb[1], v, 1e-12);
    }

    const temperatures = [_]f64{ 2000, 2500, 3000, 6500, 50000 };
    const tints = [_]f64{ -150, 0, 150 };
    for (0..temperatures.len + tints.len) |i| {
        const vary_tint = i < temperatures.len;
        const count: usize = if (vary_tint) 301 else 1921;
        var previous: Vector = undefined;
        var before: f64 = 0;
        var last: f64 = 0;
        for (0..count) |step| {
            const k = if (vary_tint) temperatures[i] else @as(f64, @floatFromInt(2000 + step * 25));
            const tint = if (vary_tint) @as(f64, @floatFromInt(step)) - 150 else tints[i - temperatures.len];
            const m = try customToProPhoto(p, @splat(1), .{ k, tint });
            const patch = multiply(m, @splat(998.0 / 65535.0));
            if (step > 0) {
                const distance = patchDistance(patch, previous);
                if (step >= 3) try std.testing.expect(last <= 2 * @max(before, distance));
                before = last;
                last = distance;
            }
            previous = patch;
        }
    }
}
