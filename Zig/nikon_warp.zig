//! Offline Nikon ZR inverse warp in linear camera RGB. The caller validates
//! NEFInfo and supplies the full, upright sensor plane including margins.
const std = @import("std");
const warp = @import("warp_probe.zig");
const zr = @import("zr_lens.zig");
const Lens = zr.Lens;

pub export fn sg_nikon_warp(
    camera: [*]const [3]u16,
    width: usize,
    height: usize,
    left: usize,
    top: usize,
    out: [*][3]f32,
    start: usize,
    rows: usize,
    lens: *const Lens,
    vignette: ?*const [5]f64, // quadratic through eighth power, then applied strength
) c_int {
    return warpRows(camera, width, height, left, top, out, start, rows, lens, vignette, .lossless);
}

pub const Compression = enum { lossless, he_star };

pub fn warpRows(
    camera: [*]const [3]u16,
    width: usize,
    height: usize,
    left: usize,
    top: usize,
    out: [*][3]f32,
    start: usize,
    rows: usize,
    lens: *const Lens,
    vignette: ?*const [5]f64, // quadratic through eighth power, then applied strength
    compression: Compression,
) c_int {
    if (width > std.math.maxInt(u32) or height > std.math.maxInt(u32) or
        left >= width / 2 or top >= height / 2 or width > std.math.maxInt(usize) / 6 / height) return 1;
    if (vignette) |v| {
        if (!(v[4] > 0 and v[4] <= 1)) return 3;
    }
    const w = width - 2 * left;
    const h = height - 2 * top;
    if (start >= h or rows == 0 or rows > h - start or
        w > std.math.maxInt(usize) / @sizeOf([3]f32) / rows) return 1;
    const fw: f64 = @floatFromInt(width);
    const fh: f64 = @floatFromInt(height);
    const cw: f64 = @floatFromInt(w);
    const ch: f64 = @floatFromInt(h);
    // The sampled fit can hide a negative native scale near a corner.
    // Bound the native polynomial on the full crop before using either
    // the fit or the squared green source radius for shading.
    const radius = std.math.hypot(cw, ch) / 2;
    const end = std.math.hypot(cw / 2 + @abs(lens.shift[0]), ch / 2 + @abs(lens.shift[1])) / radius;
    const k = lens.radial;
    const lower = @min(k[1], 0) + end * (@min(k[2], 0) + end * @min(k[3], 0));
    if (!(k[0] > 0 and 1 + end * end * lower > 0)) return 2;
    const map = zr.project(lens.*, fw, fh, cw, ch);
    const status = warp.sg_warp_camera(camera, width, height, out, left, top + start, w, rows, map.cx, map.cy, map.radius, &map.planes, true, false);
    if (status != 0) return status;

    // HE★ conversions normalise FixVignetteRadial and WarpRectilinear
    // at the same shifted full-sensor corner. Evaluate the gain at the
    // projected green source. Keep lossless on its native NEF coordinates.
    const v = vignette orelse return 0;
    // The HE★ shading polynomial dips slightly below unity near the centre.
    const minimum: f64 = if (compression == .he_star) 0.9999 else 1;
    const cx = if (compression == .he_star) map.cx else fw / 2 + lens.shift[0];
    const cy = if (compression == .he_star) map.cy else fh / 2 + lens.shift[1];
    for (start..start + rows) |y| {
        const dy = @as(f64, @floatFromInt(top + y)) - cy;
        for (0..w) |x| {
            const dx = @as(f64, @floatFromInt(left + x)) - cx;
            const u = if (compression == .he_star) projected: {
                const q = (dx * dx + dy * dy) / (map.radius * map.radius);
                const scale = zr.scale(map.planes[1], q);
                break :projected q * scale * scale;
            } else native: {
                const r = @sqrt(dx * dx + dy * dy) / radius;
                const scale = k[0] * (1 + r * r * (k[1] + r * (k[2] + r * k[3])));
                break :native (r * scale) * (r * scale);
            };
            const gain = 1 + v[4] * u * (v[0] + u * (v[1] + u * (v[2] + u * v[3])));
            if (!(gain >= minimum and gain <= 8)) return 3;
            for (&out[(y - start) * w + x]) |*channel| {
                // Preserve the reader's uint16 quantisation before gain.
                const sample = nearestEven(std.math.clamp(channel.*, 0, 65535));
                channel.* = @floatCast(nearestEven(@min(65535, sample * gain)));
            }
        }
    }
    return 0;
}

fn nearestEven(value: f64) f64 {
    const lower = @floor(value);
    return if (value - lower == 0.5) 2 * @round(value / 2) else @round(value);
}

test "ZR inverse warp preserves the optical centre and scales channels independently" {
    var input: [14 * 14][3]u16 = undefined;
    for (&input, 0..) |*pixel, i| pixel.* = @splat(@intCast(i % 14 * 100));
    var output: [8][3]f32 = undefined;
    var lens = Lens{ .shift = .{ 13.0 / 14.0, 0 }, .radial = .{ 1, 0, 0, 0 }, .red = .{ 0.25, 0, 0 }, .blue = .{ -0.25, 0, 0 } };
    try std.testing.expectEqual(0, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 4, 1, &lens, null));
    try std.testing.expectEqual([3]f32{ 800, 800, 800 }, output[5]);
    try std.testing.expectEqual([3]f32{ 300, 400, 500 }, output[1]);
    try std.testing.expectEqual(1, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 8, 1, &lens, null));
    // The packed input fits a 64-bit address space, the float output does not.
    const huge = 1_500_000_000;
    try std.testing.expectEqual(1, sg_nikon_warp(&input, huge, huge, 0, 0, &output, 0, huge, &lens, null));
    lens.radial[0] = 2;
    try std.testing.expectEqual(2, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 4, 1, &lens, null));
}

test "ZR rectilinear maps include the sensor margins and use absolute row indices" {
    var input: [14 * 14][3]u16 = undefined;
    for (&input, 0..) |*pixel, i| pixel.* = @splat(@intCast(i % 14 * 100));
    var output: [8][3]f32 = undefined;
    // With no shift the active and crop radius ratios cancel. At the
    // crop corner r = 1 and the quadratic term expands (3,3) to (2,2).
    const lens = Lens{ .shift = .{ 0, 0 }, .radial = .{ 1, 0.25, 0, 0 }, .red = @splat(0), .blue = @splat(0) };
    try std.testing.expectEqual(0, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 0, 1, &lens, null));
    try std.testing.expectEqual([3]f32{ 200, 200, 200 }, output[0]);

    for (&input, 0..) |*pixel, i| pixel.* = @splat(@intCast(i / 14 * 100));
    var full: [64][3]f32 = undefined;
    try std.testing.expectEqual(0, sg_nikon_warp(&input, 14, 14, 3, 3, &full, 0, 8, &lens, null));
    try std.testing.expectEqual(0, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 5, 1, &lens, null));
    try std.testing.expectEqual(full[40..48].*, output);
    try std.testing.expect(output[3][1] > full[3][1]);
}

test "ZR projection cannot conceal a native radial reversal" {
    const input: [14 * 14][3]u16 = @splat(.{ 100, 100, 100 });
    var output: [8][3]f32 = undefined;
    const lens = Lens{ .shift = @splat(0), .radial = .{ 1, 0, -1.0001, 0 }, .red = @splat(0), .blue = @splat(0) };
    const v = [5]f64{ 1, 0, 0, 0, 0.5 };
    try std.testing.expectEqual(2, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 0, 1, &lens, &v));
}

test "ZR vignette uses green source radius, recorded strength and clipped camera codes" {
    const input: [14 * 14][3]u16 = @splat(.{ 100, 102, 60000 });
    var output: [8][3]f32 = undefined;
    const lens = Lens{ .shift = .{ 0, 0 }, .radial = .{ 0.5, 0, 0, 0 }, .red = .{ 0.25, 0, 0 }, .blue = @splat(0) };
    var v = [5]f64{ 2, 0, 0, 0, 0.5 };
    // At the crop corner the green source radius is 1/2 and gain is 1.25.
    try std.testing.expectEqual(0, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 0, 1, &lens, &v));
    try std.testing.expectEqual([3]f32{ 125, 128, 65535 }, output[0]);
    try std.testing.expectEqual(0, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 4, 1, &lens, &v));
    try std.testing.expectEqual([3]f32{ 100, 102, 60000 }, output[4]);
    v[0] = -1;
    try std.testing.expectEqual(3, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 0, 1, &lens, &v));
}

test "only ZR HE star allows slight attenuation from native shading" {
    const input: [14 * 14][3]u16 = @splat(@splat(40000));
    var output: [8][3]f32 = undefined;
    const lens = Lens{ .shift = @splat(0), .radial = .{ 1, 0, 0, 0 }, .red = @splat(0), .blue = @splat(0) };
    // The first sample is at squared radius 32/98 in the full sensor.
    var v = [5]f64{ -0.0003, 0, 0, 0, 1 };
    try std.testing.expectEqual(3, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 0, 1, &lens, &v));
    try std.testing.expectEqual(0, warpRows(&input, 14, 14, 3, 3, &output, 0, 1, &lens, &v, .he_star));
    try std.testing.expectEqual([3]f32{ 39996, 39996, 39996 }, output[0]);
    v[0] = -0.00031;
    try std.testing.expectEqual(3, warpRows(&input, 14, 14, 3, 3, &output, 0, 1, &lens, &v, .he_star));
}
