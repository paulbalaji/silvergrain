//! Offline Sony ARW lateral CA and common-plane lens corrections for Sony and Canon.
const std = @import("std");
const warp = @import("warp_probe.zig");
const Pixel = [3]u16;
const Tables = [2][16]i16;

// Keys a = -0.75 gives exact passthrough at phase zero. Use the full
// phase since the measured shifts can be a small fraction of a pixel.
fn weights(t: f64) [4]f64 {
    const u = 1 - t;
    return .{ -0.75 * t * u * u, 1 - t * t * (2.25 - 1.25 * t), 1 - u * u * (2.25 - 1.25 * u), -0.75 * u * t * t };
}

// ARW 0x7035. Test the 16-knot convention from RawTherapee 19241791,
// rtengine/lensmetadata.cc, SonyMetadataLensCorrection.
fn knot(table: [16]i16, radius: f64) f64 {
    const t = @max(0, radius * 15 - 0.5);
    const i: usize = @intFromFloat(t);
    const f = t - @floor(t);
    const a: f64 = @floatFromInt(table[i]);
    const b: f64 = @floatFromInt(table[i + 1]);
    return (1 - f) * a + f * b;
}

fn factor(table: [16]i16, radius: f64) f64 {
    return 1 + knot(table, radius) / (1 << 21);
}

fn shade(dst: *Pixel, u: f64, v: *const [4]f64) bool {
    const illumination = 1 + u * (v[1] + u * (v[2] + u * v[3]));
    return brighten(dst, illumination);
}

fn brighten(dst: *Pixel, illumination: f64) bool {
    if (!(illumination >= 0.125 and illumination <= 2)) return false;
    for (dst) |*value| {
        const corrected = @as(f64, @floatFromInt(value.*)) / illumination;
        value.* = @intFromFloat(@min(65535, @round(corrected)));
    }
    return true;
}

// Canon XMP stores relative illumination against radius, not radius squared.
// The caller normalizes the knot radii to the same units as the distortion.
const Point = [2]f64;

fn piecewise(points: []const Point, r: f64) f64 {
    for (points[1..], points[0 .. points.len - 1]) |b, a| {
        if (r <= b[0]) return a[1] + (b[1] - a[1]) * ((r - a[0]) / (b[0] - a[0]));
    }
    return 0; // Outside the calibration. Do not extrapolate.
}

/// Optional common-plane lens profile. The camera buffer contains
/// the already CA-corrected crop with two real samples on each side.
/// Unlike WarpRectilinear, this pass measures radii at pixel centres.
pub export fn sg_lens_profile(
    camera: [*]const Pixel,
    w: usize,
    h: usize,
    out: [*]Pixel,
    start: usize,
    rows: usize,
    cx: f64,
    cy: f64,
    radius: f64,
    p: *const [4]f64,
    shading: ?*const [4]f64,
    points: ?[*]const Point,
    count: usize,
) c_int {
    if (w == 0 or h == 0 or w > std.math.maxInt(u32) or h > std.math.maxInt(u32) or
        w + 4 > std.math.maxInt(usize) / @sizeOf(Pixel) / (h + 4) or
        start >= h or rows == 0 or rows > h - start) return 1;
    const width: f64 = @floatFromInt(w);
    const height: f64 = @floatFromInt(h);
    const r2 = radius * radius;
    if (!(cx >= 0 and cx <= width and cy >= 0 and cy <= height and radius > 0 and
        r2 > 0 and std.math.isFinite(r2))) return 1;
    // Bound the derivative of r * g(r²) from below over [0, 1].
    // A positive scale alone can still fold the outside of the frame.
    for (p) |term| if (!std.math.isFinite(term)) return 1;
    if (!(p[0] + 3 * @min(0, p[1]) + 5 * @min(0, p[2]) + 7 * @min(0, p[3]) > 0)) return 1;
    if (shading) |v| {
        if (!(v[0] > 0)) return 1;
        for (v) |term| if (!std.math.isFinite(term)) return 1;
    }
    if (points) |data| {
        if (shading != null or count < 2 or count > 64 or data[0][0] != 0 or data[0][1] != 1) return 1;
        for (1..count) |i| {
            const r, const light = data[i];
            if (!std.math.isFinite(r) or !(r > data[i - 1][0] and light >= 0.125 and light <= data[i - 1][1])) return 1;
        }
    } else if (count != 0) return 1;
    for (start..start + rows) |y| {
        const fy: f64 = @floatFromInt(y);
        const dy = fy + 0.5 - cy;
        for (0..w) |x| {
            const fx: f64 = @floatFromInt(x);
            const dx = fx + 0.5 - cx;
            const rr = dx * dx + dy * dy;
            const t = rr / r2;
            const g = p[0] + t * (p[1] + t * (p[2] + t * p[3]));
            // At 24 mm the centre expands before the edges turn inward.
            // Keep every sample centre within the original crop boundaries.
            if (!(t <= 1 and g > 0)) return 2;
            const sx = fx + 2 + dx * (g - 1);
            const sy = fy + 2 + dy * (g - 1);
            if (g > 1 and !(p[0] > 1 and p[1] < 0 and sx >= 1.5 and sx < width + 1.5 and
                sy >= 1.5 and sy < height + 1.5)) return 2;
            const u = @floor((sx - @floor(sx)) * 32) / 32;
            const v = @floor((sy - @floor(sy)) * 32) / 32;
            const dst = &out[(y - start) * w + x];
            for (dst, 0..) |*channel, c| {
                const value = warp.sampleCubic(camera, w + 4, h + 4, c, @intFromFloat(sx), @intFromFloat(sy), u, v) orelse return 2;
                channel.* = @intFromFloat(std.math.clamp(@round(value), 0, 65535));
            }
            if (shading) |lens| {
                const k = g / (width * lens[0]);
                if (!shade(dst, rr * (k * k), lens)) return 3;
            } else if (points) |data| {
                if (!brighten(dst, piecewise(data[0..count], @sqrt(t) * g))) return 3;
            }
        }
    }
    return 0;
}

/// Input includes all active margins. Output covers rows of the default crop.
/// With only lateral CA, green stays bit-exact. The optional 0x7037
/// correction uses the same radii, with a 14-bit scale normalized to
/// the outer knot. Only inward, monotone correction has been tested.
export fn sg_sony_ca(
    camera: [*]const Pixel,
    width: usize,
    height: usize,
    crop: *const [4]u32,
    out: [*]Pixel,
    start: usize,
    rows: usize,
    tables: *const Tables,
    distortion: ?*const [16]i16,
    shading: ?*const [4]f64,
    directional: bool,
) c_int {
    const left: usize = crop[0];
    const top: usize = crop[1];
    const w: usize = crop[2];
    const h: usize = crop[3];
    if (width > std.math.maxInt(u32) or height > std.math.maxInt(u32) or
        left >= width or top >= height or width > std.math.maxInt(usize) / @sizeOf(Pixel) / height or
        w == 0 or w > width - left or h > height - top or start >= h or rows == 0 or rows > h - start) return 1;
    if (distortion) |table| {
        if (table[0] <= -16384) return 1;
        for (table[1..], table[0..15]) |next, prev| if (next < prev) return 1;
    }
    // Focal length in frame widths, then three relative illumination terms.
    if (shading) |v| {
        if (distortion == null or !(v[0] > 0)) return 1;
        for (v) |term| if (!std.math.isFinite(term)) return 1;
    }
    // A zero knot inside a corrected plane still gets the zero-phase
    // footprint. Only a wholly unwarped channel bypasses resampling.
    // The combined radial and shading path uses the existing Keys filter.
    const plane_filter = directional and distortion == null;
    const active = [3]bool{
        !std.mem.allEqual(i16, &tables[0], 0),
        false,
        !std.mem.allEqual(i16, &tables[1], 0),
    };
    const half_w = @as(f64, @floatFromInt(w)) / 2;
    const half_h = @as(f64, @floatFromInt(h)) / 2;
    const radius = @sqrt(half_w * half_w + half_h * half_h);
    const cx = @as(f64, @floatFromInt(left)) + half_w;
    const cy = @as(f64, @floatFromInt(top)) + half_h;
    for (start..start + rows) |y| {
        const dy = @as(f64, @floatFromInt(y)) - half_h;
        for (0..w) |x| {
            const dx = @as(f64, @floatFromInt(x)) - half_w;
            const r = @sqrt(dx * dx + dy * dy) / radius;
            const dst = &out[(y - start) * w + x];
            dst.* = camera[(y + top) * width + x + left];
            // Correct distortion first. Look up lateral CA at that source
            // radius and compose both offsets before resampling once.
            const radial = if (distortion) |table|
                (16384 + knot(table.*, r)) / (16384 + @as(f64, @floatFromInt(table[15])))
            else
                1;
            for (0..3) |c| {
                const scale = if (c == 1) radial else radial * factor(tables[c / 2], r * radial);
                if (if (plane_filter) !active[c] else scale == 1) continue;
                const sx = cx + dx * scale;
                const sy = cy + dy * scale;
                if (sx < 0 or sy < 0) return 2;
                const u = sx - @floor(sx);
                const v = sy - @floor(sy);
                const i: usize = @intFromFloat(sx);
                const j: usize = @intFromFloat(sy);
                const value = (if (plane_filter)
                    warp.sampleCubic(camera, width, height, c, i, j, @floor(u * 32) / 32, @floor(v * 32) / 32)
                else
                    warp.sample4x4(camera, width, height, c, i, j, weights(u), weights(v))) orelse return 2;
                dst[c] = @intFromFloat(std.math.clamp(@round(value), 0, 65535));
            }
            if (shading) |v| {
                // Use the green source position for all three channels. Apply
                // the inverse falloff before white balance and the profile.
                const k = radial / (2 * half_w * v[0]);
                const u = (dx * dx + dy * dy) * (k * k);
                if (!shade(dst, u, v)) return 3;
            }
        }
    }
    return 0;
}

test "ARW knots begin at half a step and interpolate signed samples" {
    var table: [16]i16 = @splat(0);
    table[0] = -128;
    table[1] = 128;
    table[15] = 256;
    try std.testing.expectEqual(1.0 - 1.0 / 16384.0, factor(table, 0));
    try std.testing.expectEqual(1, factor(table, 1.0 / 15.0));
    try std.testing.expectEqual(1.0 + 1.0 / 16384.0, factor(table, 1));
}

test "Sony CA shifts only red and blue and rejects missing margins" {
    var input: [16 * 12]Pixel = undefined;
    for (&input, 0..) |*p, i| p.* = @splat(@intCast(i % 16 * 1000));
    var output: [8]Pixel = undefined;
    const tables = Tables{ @splat(16384), @splat(-16384) };
    try std.testing.expectEqual(0, sg_sony_ca(&input, 16, 12, &.{ 4, 2, 8, 8 }, &output, 4, 1, &tables, null, null, false));
    try std.testing.expect(output[0][0] < 4000 and output[0][2] > 4000);
    for (output, 0..) |p, x| try std.testing.expectEqual((4 + x) * 1000, p[1]);
    try std.testing.expectEqual(input[6 * 16 + 8], output[4]);
    try std.testing.expectEqual(2, sg_sony_ca(&input, 16, 12, &.{ 0, 2, 8, 8 }, &output, 4, 1, &tables, null, null, false));
    try std.testing.expectEqual(1, sg_sony_ca(&input, 16, 12, &.{ 4, 2, 8, 8 }, &output, 8, 1, &tables, null, null, false));
}

test "Sony radial distortion moves all planes and samples CA at the warped radius" {
    var input: [16 * 12]Pixel = undefined;
    for (&input, 0..) |*p, i| p.* = @splat(@intCast(i % 16 * 1000));
    var output: [8]Pixel = undefined;
    var tables: Tables = @splat(@splat(0));
    // At x=4 and y=6, halve the centre offset from -4 to -2.
    // The corrected radius lies between knots 4 and 5, not 10 and 11.
    var distortion: [16]i16 = @splat(-8192);
    distortion[15] = 0;
    tables[0][4] = 16384;
    tables[0][5] = 16384;
    try std.testing.expectEqual(0, sg_sony_ca(&input, 16, 12, &.{ 4, 2, 8, 8 }, &output, 4, 1, &tables, &distortion, null, false));
    try std.testing.expect(output[0][0] < 6000);
    try std.testing.expectEqual(6000, output[0][1]);
    try std.testing.expectEqual(6000, output[0][2]);
    try std.testing.expectEqual(input[6 * 16 + 8], output[4]);
}

test "Sony distortion rejects nonpositive or decreasing radial scales" {
    const input = [_]Pixel{.{ 100, 100, 100 }};
    var output: [1]Pixel = undefined;
    const tables: Tables = @splat(@splat(0));
    var distortion: [16]i16 = @splat(-16384);
    try std.testing.expectEqual(1, sg_sony_ca(&input, 1, 1, &.{ 0, 0, 1, 1 }, &output, 0, 1, &tables, &distortion, null, false));
    distortion = @splat(0);
    distortion[15] = -1;
    try std.testing.expectEqual(1, sg_sony_ca(&input, 1, 1, &.{ 0, 0, 1, 1 }, &output, 0, 1, &tables, &distortion, null, false));
}

test "Sony lens shading follows green source radius and preserves the centre" {
    const input: [16 * 12]Pixel = @splat(.{ 1500, 3000, 65000 });
    var output: [8]Pixel = undefined;
    const crop = [4]u32{ 4, 2, 8, 8 };
    const tables: Tables = @splat(@splat(0));
    var distortion: [16]i16 = @splat(-8192);
    distortion[15] = 0;
    // At the left edge the offset goes from -4 to -2, giving u = 1/16.
    const shading = [4]f64{ 1, -1, 0, 0 };
    try std.testing.expectEqual(0, sg_sony_ca(&input, 16, 12, &crop, &output, 4, 1, &tables, &distortion, &shading, false));
    try std.testing.expectEqual(Pixel{ 1600, 3200, 65535 }, output[0]);
    try std.testing.expectEqual(input[0], output[4]);
    try std.testing.expectEqual(1, sg_sony_ca(&input, 16, 12, &crop, &output, 4, 1, &tables, null, &shading, false));
    try std.testing.expectEqual(1, sg_sony_ca(&input, 16, 12, &crop, &output, 4, 1, &tables, &distortion, &.{ 0, 0, 0, 0 }, false));
    try std.testing.expectEqual(3, sg_sony_ca(&input, 16, 12, &crop, &output, 4, 1, &tables, &distortion, &.{ 1, -16, 0, 0 }, false));
}

test "directional CA samples a zero-shift knot without blurring identity planes" {
    var input: [16 * 12]Pixel = @splat(@splat(0));
    input[6 * 16 + 8] = @splat(45000);
    var output: [8]Pixel = undefined;
    var tables: Tables = @splat(@splat(0));
    tables[0][15] = 128;
    const crop = [4]u32{ 4, 2, 8, 8 };
    try std.testing.expectEqual(0, sg_sony_ca(&input, 16, 12, &crop, &output, 4, 1, &tables, null, null, true));
    // Phase zero uses a centre weight of 13/15 on each axis.
    try std.testing.expectEqual(Pixel{ 33800, 45000, 45000 }, output[4]);
    try std.testing.expectEqual(Pixel{ 2600, 0, 0 }, output[3]);
    try std.testing.expectEqual(0, sg_sony_ca(&input, 16, 12, &crop, &output, 4, 1, &tables, null, null, false));
    try std.testing.expectEqual(input[6 * 16 + 8], output[4]);
}

test "Sony profile samples at pixel centres and retains a true two-pixel border" {
    // Cropped pixel (0, 0) is stored at (2, 2). A half scale about
    // (1.5, .5) moves the first sample right by exactly half a pixel.
    var input: [8 * 6]Pixel = undefined;
    for (&input, 0..) |*pixel, i| pixel.* = @splat(@intCast((i % 8) * 1000));
    const p = [4]f64{ 0.5, 0, 0, 0 };
    var out: [8]Pixel = undefined;
    try std.testing.expectEqual(0, sg_lens_profile(&input, 4, 2, &out, 0, 2, 1.5, 0.5, 4, &p, null, null, 0));
    try std.testing.expectEqual(Pixel{ 2500, 2500, 2500 }, out[0]);
    try std.testing.expectEqual(Pixel{ 3000, 3000, 3000 }, out[1]);
    var strip: [4]Pixel = undefined;
    try std.testing.expectEqual(0, sg_lens_profile(&input, 4, 2, &strip, 1, 1, 1.5, 0.5, 4, &p, null, null, 0));
    try std.testing.expectEqualSlices(Pixel, out[4..], &strip);
    // A source offset of 1/2 with a focal length of two pixels.
    const shading = [4]f64{ 0.5, -1, 0, 0 };
    try std.testing.expectEqual(0, sg_lens_profile(&input, 4, 2, &strip, 0, 1, 1.5, 0.5, 4, &p, &shading, null, 0));
    try std.testing.expectEqual(Pixel{ 2667, 2667, 2667 }, strip[0]);
    try std.testing.expectEqual(out[1], strip[1]);
    @memset(&input, @splat(0));
    input[2 * 8 + 1] = @splat(45000);
    try std.testing.expectEqual(0, sg_lens_profile(&input, 4, 2, &strip, 0, 1, 0.5, 0.5, 4, &p, null, null, 0));
    try std.testing.expectEqual(Pixel{ 2600, 2600, 2600 }, strip[0]);
}

test "Sony profile rejects folded scales, expanding corners and invalid inputs" {
    const input: [8 * 6]Pixel = @splat(@splat(1000));
    var out: [4]Pixel = undefined;
    const p = [4]f64{ 0.98, 0, 0, 0 };
    try std.testing.expectEqual(1, sg_lens_profile(&input, 4, 2, &out, 2, 1, 2, 1, 3, &p, null, null, 0));
    try std.testing.expectEqual(1, sg_lens_profile(&input, 4, 2, &out, 0, 1, 2, 1, 0, &p, null, null, 0));
    try std.testing.expectEqual(1, sg_lens_profile(&input, 4, 2, &out, 0, 1, 2, 1, 3, &.{ 0.75, -0.5, 0, 0 }, null, null, 0));
    try std.testing.expectEqual(2, sg_lens_profile(&input, 4, 2, &out, 0, 1, 2, 1, 3, &.{ 0.99, 0.2, 0, 0 }, null, null, 0));
    try std.testing.expectEqual(3, sg_lens_profile(&input, 4, 2, &out, 0, 1, 2, 1, 3, &p, &.{ 1, -10, 0, 0 }, null, 0));
}

test "embedded shading uses source radius and requires calibrated coverage" {
    const input: [8 * 6]Pixel = @splat(.{ 5000, 9000, 65535 });
    var out: [4]Pixel = undefined;
    const p = [4]f64{ 0.5, 0, 0, 0 };
    const points = [_]Point{ .{ 0, 1 }, .{ 0.125, 0.75 }, .{ 0.5, 0.5 } };
    try std.testing.expectEqual(0, sg_lens_profile(&input, 4, 2, &out, 0, 1, 1.5, 0.5, 4, &p, null, &points, 3));
    try std.testing.expectEqual(Pixel{ 6667, 12000, 65535 }, out[0]);
    try std.testing.expectEqual(input[0], out[1]);
    try std.testing.expectEqual(Pixel{ 7500, 13500, 65535 }, out[3]);
    try std.testing.expectEqual(3, sg_lens_profile(&input, 4, 2, &out, 0, 1, 1.5, 0.5, 4, &p, null, &points, 2));
    const invalid = [_]Point{ .{ 0, 1 }, .{ 0, 0.5 } };
    try std.testing.expectEqual(1, sg_lens_profile(&input, 4, 2, &out, 0, 1, 1.5, 0.5, 4, &p, null, &invalid, 2));
}

test "Sony wide zoom permits centre expansion with full cubic support" {
    const camera: [12 * 10]Pixel = @splat(.{ 1000, 2000, 3000 });
    var out: [8 * 6]Pixel = undefined;
    const barrel = [4]f64{ 1.03, -0.1, 0.05, -0.01 };
    try std.testing.expectEqual(0, sg_lens_profile(&camera, 8, 6, &out, 0, 6, 4, 3, 5, &barrel, null, null, 0));
    for (out) |p| try std.testing.expectEqual(camera[0], p);
    const excessive = [4]f64{ 1.25, -0.05, 0, 0 };
    try std.testing.expectEqual(2, sg_lens_profile(&camera, 8, 6, &out, 0, 6, 4, 3, 5, &excessive, null, null, 0));
}
