//! Offline Sony ARW lateral CA with optional radial distortion and lens shading.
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
                const illumination = 1 + u * (v[1] + u * (v[2] + u * v[3]));
                if (!(illumination >= 0.125 and illumination <= 2)) return 3;
                for (dst) |*value| {
                    const corrected = @as(f64, @floatFromInt(value.*)) / illumination;
                    value.* = @intFromFloat(@min(65535, @round(corrected)));
                }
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
