//! Offline Nikon ZR inverse warp in linear camera RGB. The caller validates
//! NEFInfo and supplies the full, upright sensor plane including margins.
const std = @import("std");
const sampleCubic = @import("warp_probe.zig").sampleCubic;

const Lens = extern struct {
    shift: [2]f64,
    radial: [4]f64, // scale, quadratic, cubic, quartic
    red: [3]f64, // constant, quadratic, cubic
    blue: [3]f64,
};

fn correction(c: [3]f64, r: f64) f64 {
    return 1 + c[0] + r * r * (c[1] + r * c[2]);
}

/// The ZR's crop is centred. Normalise by its half diagonal, then apply
/// optical centre shift in sensor pixels. NEFInfo uses odd powers too.
export fn sg_nikon_warp(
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
    if (width > std.math.maxInt(u32) or height > std.math.maxInt(u32) or
        left >= width / 2 or top >= height / 2 or width > std.math.maxInt(usize) / 6 / height) return 1;
    if (vignette) |v| {
        if (!(v[4] > 0 and v[4] <= 1)) return 3;
    }
    const w = width - 2 * left;
    const h = height - 2 * top;
    if (start >= h or rows == 0 or rows > h - start or
        w > std.math.maxInt(usize) / @sizeOf([3]f32) / rows) return 1;
    const cx = @as(f64, @floatFromInt(width)) / 2 + lens.shift[0];
    const cy = @as(f64, @floatFromInt(height)) / 2 + lens.shift[1];
    const radius = std.math.hypot(@as(f64, @floatFromInt(w)), @as(f64, @floatFromInt(h))) / 2;
    const k = lens.radial;
    for (start..start + rows) |y| {
        const dy = @as(f64, @floatFromInt(top + y)) - cy;
        for (0..w) |x| {
            const dx = @as(f64, @floatFromInt(left + x)) - cx;
            const r = @sqrt(dx * dx + dy * dy) / radius;
            const scale = k[0] * (1 + r * r * (k[1] + r * (k[2] + r * k[3])));
            const factors = [3]f64{ correction(lens.red, r), 1, correction(lens.blue, r) };
            for (factors, 0..) |factor, c| {
                const sx = cx + dx * (scale * factor);
                const sy = cy + dy * (scale * factor);
                if (!(scale > 0 and factor > 0 and sx >= 0 and sx < @as(f64, @floatFromInt(width)) and
                    sy >= 0 and sy < @as(f64, @floatFromInt(height)))) return 2;
                const tx = @floor((sx - @floor(sx)) * 32) / 32;
                const ty = @floor((sy - @floor(sy)) * 32) / 32;
                out[(y - start) * w + x][c] = @floatCast(sampleCubic(
                    camera,
                    width,
                    height,
                    c,
                    @intFromFloat(sx),
                    @intFromFloat(sy),
                    tx,
                    ty,
                ) orelse return 2);
            }
            if (vignette) |v| {
                // Apply the recorded fraction of the extra gain at the green
                // source radius, before white balance and colour filtering.
                const u = (r * scale) * (r * scale);
                const gain = 1 + v[4] * u * (v[0] + u * (v[1] + u * (v[2] + u * v[3])));
                if (!(gain >= 1 and gain <= 8)) return 3;
                for (&out[(y - start) * w + x]) |*channel| {
                    // Preserve the reader's uint16 quantisation before gain.
                    const sample = nearestEven(std.math.clamp(channel.*, 0, 65535));
                    channel.* = @floatCast(nearestEven(@min(65535, sample * gain)));
                }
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
    var lens = Lens{ .shift = .{ 1, 0 }, .radial = .{ 1, 0, 0, 0 }, .red = .{ 0.25, 0, 0 }, .blue = .{ -0.25, 0, 0 } };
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

test "ZR uses the half diagonal of the crop and reads its margins" {
    var input: [14 * 14][3]u16 = undefined;
    for (&input, 0..) |*pixel, i| pixel.* = @splat(@intCast(i % 14 * 100));
    var output: [8][3]f32 = undefined;
    // At the crop corner r = 1. The cubic term expands the radius by
    // one quarter, moving the sample from (3, 3) to (2, 2).
    const lens = Lens{ .shift = .{ 0, 0 }, .radial = .{ 1, 0, 0.25, 0 }, .red = @splat(0), .blue = @splat(0) };
    try std.testing.expectEqual(0, sg_nikon_warp(&input, 14, 14, 3, 3, &output, 0, 1, &lens, null));
    try std.testing.expectEqual([3]f32{ 200, 200, 200 }, output[0]);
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
