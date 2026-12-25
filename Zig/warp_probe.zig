//! Offline WarpRectilinear probe. The caller resolves the active area,
//! crop and orientation, and rejects tangential terms before calling.
const std = @import("std");
const RGBA = [4]f32;
const RGB = [3]f32;
const Camera = [3]u16;
const Radial = [3][4]f64;

// np.rint rounds ties to even. Input is in [0, 65535].
pub fn quantize(code: f64) u16 {
    const lower = @floor(code);
    const whole: u16 = @intFromFloat(lower);
    const fraction = code - lower;
    return whole + @as(u16, @intFromBool(fraction > 0.5 or (fraction == 0.5 and whole & 1 == 1)));
}

fn mix(a: f64, b: f64, t: f64) f64 {
    return (1 - t) * a + t * b;
}

// Fit to neutral sinusoid sweeps with and without a 0.999 radial scale.
// Mitchell-Netravali family with B = 0.4, C = 0.9. Unlike Keys, even the
// zero phase has nonzero neighbours. Require the full source footprint.
fn inner(t: f64) f64 {
    return (5.2 + t * t * (3 * t - 7.8)) / 6;
}

fn outer(t: f64) f64 {
    return t * t * (t / 15 - 0.9 * (1 - t));
}

fn cubic(t: f64) [4]f64 {
    return .{ outer(1 - t), inner(t), inner(1 - t), outer(t) };
}

// Rotated camera rows round up and can reach phase 32.
const phases = blk: {
    var weights: [33][4]f64 = undefined;
    for (&weights, 0..) |*row, i| row.* = cubic(@as(f64, @floatFromInt(i)) / 32);
    break :blk weights;
};

pub fn sampleCubic(input: [*]const Camera, width: usize, height: usize, c: usize, i: usize, j: usize, u: f64, v: f64) ?f64 {
    return sample4x4(input, width, height, c, i, j, cubic(u), cubic(v));
}

pub fn sample4x4(input: [*]const Camera, width: usize, height: usize, c: usize, i: usize, j: usize, wx: [4]f64, wy: [4]f64) ?f64 {
    return sample4x4Strided(input, width, height, width, c, i, j, wx, wy);
}

fn sample4x4Strided(input: [*]const Camera, width: usize, height: usize, stride: usize, c: usize, i: usize, j: usize, wx: [4]f64, wy: [4]f64) ?f64 {
    if (i == 0 or i + 2 >= width or j == 0 or j + 2 >= height) return null;
    var value: f64 = 0;
    for (wy, 0..) |weight, y| {
        if (weight == 0) continue;
        const row = (j + y - 1) * stride;
        var line: f64 = 0;
        for (wx, 0..) |w, x| {
            if (w != 0) line += w * @as(f64, @floatFromInt(input[row + i + x - 1][c]));
        }
        value += line * weight;
    }
    return value;
}

/// Inverse map upright destination pixel indices to the source. Input is a
/// full, tightly packed linear RGBAf frame (may be memory mapped). Output is
/// a separate rows × width RGBf strip starting at absolute destination row
/// top. The centre and radius are in pixels, coefficients in RGB order.
/// Coordinates exactly on the last row or column use that sample alone.
/// No extrapolation or RGB clipping. Discard output on any nonzero status:
/// 1 invalid arguments, 2 outside source, 3 nonfinite or nonopaque samples.
pub export fn sg_warp_rectilinear(
    rgba: ?[*]const RGBA,
    width: usize,
    height: usize,
    rgb_out: ?[*]RGB,
    top: usize,
    rows: usize,
    cx: f64,
    cy: f64,
    radius: f64,
    k: ?*const Radial,
) c_int {
    return warp(RGBA, rgba, width, height, width, rgb_out, 0, top, width, rows, cx, cy, radius, k, false, false);
}

/// Camera RGB16 includes active margins. Crop and centre use the same
/// upright active coordinates. Return floating codes, including overshoot.
pub export fn sg_warp_camera(
    camera: ?[*]const Camera,
    width: usize,
    height: usize,
    rgb_out: ?[*]RGB,
    left: usize,
    top: usize,
    columns: usize,
    rows: usize,
    cx: f64,
    cy: f64,
    radius: f64,
    k: ?*const Radial,
    bicubic: bool,
    rotated: bool,
) c_int {
    return warp(Camera, camera, width, height, width, rgb_out, left, top, columns, rows, cx, cy, radius, k, bicubic, rotated);
}

/// Upright bicubic camera warp. The source starts at the active origin.
/// Stride counts camera pixels, including columns outside the active area.
pub fn warpCameraStrided(
    camera: [*]const Camera,
    width: usize,
    height: usize,
    stride: usize,
    rgb_out: [*]RGB,
    left: usize,
    top: usize,
    columns: usize,
    rows: usize,
    cx: f64,
    cy: f64,
    radius: f64,
    k: *const Radial,
) c_int {
    return warp(Camera, camera, width, height, stride, rgb_out, left, top, columns, rows, cx, cy, radius, k, true, false);
}

fn warp(
    comptime Pixel: type,
    source: ?[*]const Pixel,
    width: usize,
    height: usize,
    stride: usize,
    rgb_out: ?[*]RGB,
    left: usize,
    top: usize,
    columns: usize,
    rows: usize,
    cx: f64,
    cy: f64,
    radius: f64,
    k: ?*const Radial,
    bicubic: bool,
    rotated: bool,
) c_int {
    const input = source orelse return 1;
    const output = rgb_out orelse return 1;
    const coeffs = k orelse return 1;
    if (columns == 0 or left >= width or columns > width - left or rows == 0 or top >= height or rows > height - top or
        width > std.math.maxInt(u32) or height > std.math.maxInt(u32) or
        stride < width or stride > std.math.maxInt(usize) / @sizeOf(RGBA) / height) return 1;
    const r2 = radius * radius;
    if (!std.math.isFinite(cx) or !std.math.isFinite(cy) or radius <= 0 or
        !std.math.isFinite(r2) or r2 == 0) return 1;
    for (coeffs) |plane| {
        if (plane[0] <= 0) return 1;
        for (plane) |v| if (!std.math.isFinite(v)) return 1;
    }

    const last_x: f64 = @floatFromInt(width - 1);
    const last_y: f64 = @floatFromInt(height - 1);
    for (top..top + rows) |y| {
        const fy: f64 = @floatFromInt(y);
        const dy = fy - cy;
        for (left..left + columns) |x| {
            const fx: f64 = @floatFromInt(x);
            const dx = fx - cx;
            const r = (dx * dx + dy * dy) / r2;
            const dst = &output[(y - top) * columns + x - left];
            for (coeffs, 0..) |p, c| {
                // A plane with no correction bypasses the filter entirely.
                // A nonidentity polynomial can still map a pixel exactly
                // onto the grid and must use its phase-zero neighbours.
                if (Pixel == Camera and bicubic and p[0] == 1 and p[1] == 0 and p[2] == 0 and p[3] == 0) {
                    dst[c] = @floatFromInt(input[y * stride + x][c]);
                    continue;
                }
                const scale = p[0] + r * (p[1] + r * (p[2] + r * p[3]));
                if (!(scale > 0) or !std.math.isFinite(scale)) return 1;
                // Express displacement relative to the destination so an
                // identity warp stays exact even with a fractional centre.
                const sx = fx + dx * (scale - 1);
                const sy = fy + dy * (scale - 1);
                if (!(sx >= 0 and sx <= last_x and sy >= 0 and sy <= last_y)) return 2;
                const i: usize = @intFromFloat(sx);
                const j: usize = @intFromFloat(sy);
                const u = sx - @as(f64, @floatFromInt(i));
                const v = sy - @as(f64, @floatFromInt(j));
                if (Pixel == Camera and bicubic) {
                    // Quantise in sensor coordinates. Orientation 8 reverses
                    // upright y, so flooring the sensor phase rounds y up.
                    const tx: usize = @intFromFloat(@floor(u * 32));
                    const ty: usize = @intFromFloat(if (rotated) @ceil(v * 32) else @floor(v * 32));
                    dst[c] = @floatCast(sample4x4Strided(input, width, height, stride, c, i, j, phases[tx], phases[ty]) orelse return 2);
                    continue;
                }
                const right = i + @as(usize, @intFromBool(u != 0));
                const bottom = j + @as(usize, @intFromBool(v != 0));
                const a = input[j * stride + i];
                const b = input[j * stride + right];
                const d = input[bottom * stride + i];
                const e = input[bottom * stride + right];
                if (Pixel == RGBA and (a[3] != 1 or b[3] != 1 or d[3] != 1 or e[3] != 1)) return 3;
                const value = if (Pixel == RGBA)
                    mix(mix(a[c], b[c], u), mix(d[c], e[c], u), v)
                else
                    mix(mix(@floatFromInt(a[c]), @floatFromInt(b[c]), u), mix(@floatFromInt(d[c]), @floatFromInt(e[c]), u), v);
                if (!std.math.isFinite(value)) return 3;
                dst[c] = @floatCast(value);
            }
        }
    }
    return 0;
}

const testing = std.testing;
const identity: Radial = @splat(.{ 1, 0, 0, 0 });

test "camera phase table matches the cubic polynomial bit for bit" {
    for (phases, 0..) |weights, i| {
        const expected = cubic(@as(f64, @floatFromInt(i)) / 32);
        try testing.expectEqualSlices(u8, std.mem.asBytes(&expected), std.mem.asBytes(&weights));
    }
}

test "upright and rotated camera phases match direct cubic samples" {
    var input: [6 * 6]Camera = undefined;
    for (&input, 0..) |*p, i| p.* = @splat(@intCast(i * i * 137 % 65536));
    const planes: Radial = .{ .{ 1.5, 0, 0, 0 }, identity[1], identity[2] };
    // Moving the centre by twice the requested fraction places (2,2)
    // at exactly (2+u,2+v). Visit boundaries and midpoints of all bins.
    for (0..64) |x| {
        const u = @as(f64, @floatFromInt(x)) / 64;
        for (0..64) |y| {
            const v = @as(f64, @floatFromInt(y)) / 64;
            for ([_]bool{ false, true }) |rotated| {
                var out: [1]RGB = undefined;
                try testing.expectEqual(0, sg_warp_camera(&input, 6, 6, &out, 2, 2, 1, 1, 2 - 2 * u, 2 - 2 * v, 4, &planes, true, rotated));
                const tx = @floor(u * 32) / 32;
                const ty = (if (rotated) @ceil(v * 32) else @floor(v * 32)) / 32;
                const expected: f32 = @floatCast(sampleCubic(&input, 6, 6, 0, 2, 2, tx, ty).?);
                try testing.expectEqual(expected, out[0][0]);
            }
        }
    }
}

test "camera warp uses active margins and rejects unsupported footprints" {
    var input: [8 * 6]Camera = undefined;
    for (&input, 0..) |*pixel, i| pixel.* = @splat(@intCast(i));
    var out: [5]RGB = undefined;
    var k = identity;
    k[0][0] = 1.25;
    k[2][1] = -0.5;
    const radius = @sqrt(@as(f64, 45));
    try testing.expectEqual(0, sg_warp_camera(&input, 8, 6, &out, 2, 3, 5, 1, 2, 3, radius, &k, false, false));
    try testing.expectEqual(@as(f32, 28.7), out[3][2]);
    try testing.expectEqual(@as(f32, 31), out[4][0]);
    try testing.expectEqual(@as(f32, 30), out[4][1]);
    k[0][0] = 1.3;
    try testing.expectEqual(2, sg_warp_camera(&input, 8, 6, &out, 2, 3, 5, 1, 2, 3, radius, &k, false, false));
    k[0][0] = 1.1;
    try testing.expectEqual(2, sg_warp_camera(&input, 8, 6, &out, 2, 3, 5, 1, 2, 3, radius, &k, true, false));
    try testing.expectEqual(1, sg_warp_camera(&input, 8, 6, &out, 4, 0, 5, 1, 2, 3, radius, &k, false, false));
}

test "strided camera warp skips the four extra columns and excludes them from the footprint" {
    var tight: [8 * 6]Camera = undefined;
    var padded: [12 * 6]Camera = @splat(@splat(65535));
    const active = padded[4..];
    for (&tight, 0..) |*pixel, i| {
        pixel.* = @splat(@intCast(i * i));
        active[i / 8 * 12 + i % 8] = pixel.*;
    }
    var k = identity;
    k[0][0] = 1.125;
    var expected: [6]RGB = undefined;
    var actual: [6]RGB = undefined;
    try testing.expectEqual(0, sg_warp_camera(&tight, 8, 6, &expected, 2, 2, 3, 2, 3, 2.5, 5, &k, true, false));
    try testing.expectEqual(0, warpCameraStrided(active, 8, 6, 12, &actual, 2, 2, 3, 2, 3, 2.5, 5, &k));
    try testing.expectEqual(expected, actual);
    try testing.expectEqual(2, warpCameraStrided(active, 8, 6, 12, &actual, 6, 2, 1, 1, 3, 2.5, 5, &k));
    try testing.expectEqual(1, warpCameraStrided(active, 8, 6, 7, &actual, 2, 2, 1, 1, 3, 2.5, 5, &k));
}

test "camera cubic uses neighbours even at phase zero and returns signed overshoot" {
    const row = [_]Camera{ .{ 0, 48, 0 }, .{ 48, 0, 15 }, .{ 48, 0, 0 }, .{ 0, 48, 0 } };
    var input: [16]Camera = undefined;
    for (&input, 0..) |*pixel, i| pixel.* = row[i % 4];
    var out: [1]RGB = undefined;
    try testing.expectEqual(0, sg_warp_camera(&input, 4, 4, &out, 0, 1, 1, 1, 0, 1, 2, &identity, true, false));
    try testing.expectEqual(RGB{ 0, 48, 0 }, out[0]);
    var near = identity;
    near[2][0] = 0.999999;
    try testing.expectEqual(2, sg_warp_camera(&input, 4, 4, &out, 0, 1, 1, 1, 0, 1, 2, &near, true, false));
    try testing.expectEqual(0, sg_warp_camera(&input, 4, 4, &out, 1, 1, 1, 1, 1, 1, 2, &near, true, false));
    try testing.expectEqual(RGB{ 48, 0, 13 }, out[0]);
    const k: Radial = .{ .{ 1.5, 0, 0, 0 }, .{ 1.5, 0, 0, 0 }, .{ 1, 0, 0, 0 } };
    try testing.expectEqual(0, sg_warp_camera(&input, 4, 4, &out, 1, 1, 1, 1, 0, 1, 2, &k, true, false));
    try testing.expectEqual(RGB{ 58, -10, 15 }, out[0]);
}

test "identity preserves extended linear values at exact edges including one-column frames" {
    const input = [_]RGBA{ .{ -1, 3, 0, 1 }, .{ 2, 0.5, -0.125, 1 } };
    var out: [2]RGB = undefined;
    for (1..3) |w| {
        try testing.expectEqual(0, sg_warp_rectilinear(&input, w, 2 / w, &out, 0, 2 / w, 0.3, 0.7, 2, &identity));
        for (out, input) |actual, source| try testing.expectEqualSlices(f32, source[0..3], &actual);
    }
}

test "three plane coefficients use active radius and bilinear samples" {
    var input: [25]RGBA = undefined;
    for (&input, 0..) |*pixel, index| {
        const x: f32 = @floatFromInt(index % 5);
        const y: f32 = @floatFromInt(index / 5);
        pixel.* = .{ x + y + x * y, x - y, x + 2 * y, 1 };
    }
    const radial: Radial = .{
        .{ 0.5, 0.125, 0.25, 0.5 },
        .{ 1, 0, 0, 0 },
        .{ 0.5, 0, 0, 0 },
    };
    var out: [25]RGB = undefined;
    try testing.expectEqual(0, sg_warp_rectilinear(&input, 5, 5, &out, 0, 5, 2, 2, 4, &radial));
    // Corner r² = 1/2, red scale 11/16. Red samples at (5/8, 5/8).
    try testing.expectEqual(RGB{ 1.640625, 0, 3 }, out[0]);
    try testing.expectEqual(RGB{ 6.109375, 4, 5 }, out[4]);
    try testing.expectEqual(RGB{ 8, 0, 6 }, out[12]);
    try testing.expectEqual(RGB{ 6.109375, -4, 7 }, out[20]);
}

test "unequal strips use absolute positions and can read beyond strip boundaries" {
    var input: [35]RGBA = undefined;
    for (&input, 0..) |*pixel, i| {
        const f: f32 = @floatFromInt(i);
        pixel.* = .{ f, -f, 2 * f, 1 };
    }
    const radial: Radial = @splat(.{ 0.5, 0, 0, 0 });
    var full: [35]RGB = undefined;
    var strips: [35]RGB = undefined;
    try testing.expectEqual(0, sg_warp_rectilinear(&input, 5, 7, &full, 0, 7, 1.5, 4, 8, &radial));
    try testing.expectEqual(RGB{ 10.75, -10.75, 21.5 }, full[0]);
    for ([_]usize{ 0, 2, 6 }, [_]usize{ 2, 4, 1 }) |top, rows| {
        try testing.expectEqual(0, sg_warp_rectilinear(&input, 5, 7, strips[top * 5 ..].ptr, top, rows, 1.5, 4, 8, &radial));
    }
    try testing.expectEqualSlices(RGB, &full, &strips);
}

test "reject malformed dimensions, radial parameters and samples without clamping coordinates" {
    var input: [4]RGBA = @splat(.{ 0, 0, 0, 1 });
    var out: [4]RGB = undefined;
    const max = std.math.maxInt(usize);
    try testing.expectEqual(1, sg_warp_rectilinear(&input, max, 2, &out, 0, 2, 1, 1, 2, &identity));
    try testing.expectEqual(1, sg_warp_rectilinear(&input, 2, 2, &out, 1, max, 1, 1, 2, &identity));
    try testing.expectEqual(1, sg_warp_rectilinear(&input, 2, 2, &out, 0, 2, 1, 1, 0, &identity));
    var radial = identity;
    radial[1][2] = std.math.nan(f64);
    try testing.expectEqual(1, sg_warp_rectilinear(&input, 2, 2, &out, 0, 2, 1, 1, 2, &radial));
    radial[1][2] = 0.0001;
    try testing.expectEqual(2, sg_warp_rectilinear(&input, 2, 2, &out, 0, 2, 1, 1, 2, &radial));
    input[3][3] = 0;
    try testing.expectEqual(3, sg_warp_rectilinear(&input, 2, 2, &out, 0, 2, 1, 1, 2, &identity));
    input[3] = .{ 1, 1, std.math.inf(f32), 1 };
    try testing.expectEqual(3, sg_warp_rectilinear(&input, 2, 2, &out, 0, 2, 1, 1, 2, &identity));
}
