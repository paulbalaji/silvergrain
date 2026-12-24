//! Offline lateral CA correction from the Sony ARW red and blue tables.
const std = @import("std");
const sample4x4 = @import("warp_probe.zig").sample4x4;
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
fn factor(table: [16]i16, radius: f64) f64 {
    const t = @max(0, radius * 15 - 0.5);
    const i: usize = @intFromFloat(t);
    const f = t - @floor(t);
    const a: f64 = @floatFromInt(table[i]);
    const b: f64 = @floatFromInt(table[i + 1]);
    return 1 + ((1 - f) * a + f * b) / (1 << 21);
}

/// Input includes all DHT margins. Output covers rows of the default crop.
/// The green plane, and any region with zero correction, stay bit-exact.
export fn sg_sony_ca(
    camera: [*]const Pixel,
    width: usize,
    height: usize,
    crop: *const [4]u32,
    out: [*]Pixel,
    start: usize,
    rows: usize,
    tables: *const Tables,
) c_int {
    const left: usize = crop[0];
    const top: usize = crop[1];
    const w: usize = crop[2];
    const h: usize = crop[3];
    if (width > std.math.maxInt(u32) or height > std.math.maxInt(u32) or
        left >= width or top >= height or width > std.math.maxInt(usize) / @sizeOf(Pixel) / height or
        w == 0 or w > width - left or h > height - top or start >= h or rows == 0 or rows > h - start) return 1;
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
            for (tables, 0..) |table, k| {
                const scale = factor(table, r);
                if (scale == 1) continue;
                const sx = cx + dx * scale;
                const sy = cy + dy * scale;
                if (sx < 0 or sy < 0) return 2;
                const c = 2 * k;
                const wx = weights(sx - @floor(sx));
                const wy = weights(sy - @floor(sy));
                const value = sample4x4(camera, width, height, c, @intFromFloat(sx), @intFromFloat(sy), wx, wy) orelse return 2;
                dst[c] = @intFromFloat(std.math.clamp(@round(value), 0, 65535));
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
    try std.testing.expectEqual(0, sg_sony_ca(&input, 16, 12, &.{ 4, 2, 8, 8 }, &output, 4, 1, &tables));
    try std.testing.expect(output[0][0] < 4000 and output[0][2] > 4000);
    for (output, 0..) |p, x| try std.testing.expectEqual((4 + x) * 1000, p[1]);
    try std.testing.expectEqual(input[6 * 16 + 8], output[4]);
    try std.testing.expectEqual(2, sg_sony_ca(&input, 16, 12, &.{ 0, 2, 8, 8 }, &output, 4, 1, &tables));
    try std.testing.expectEqual(1, sg_sony_ca(&input, 16, 12, &.{ 4, 2, 8, 8 }, &output, 8, 1, &tables));
}
