//! Offline stage-three DNG shading in demosaiced camera coordinates.
//! The reader accepts a single dense, full-area RGB GainMap.
const std = @import("std");

const Axis = struct {
    lo: usize,
    hi: usize,
    fraction: f64,

    fn at(position: usize, size: usize, points: usize, spacing: f64, origin: f64) Axis {
        const center = (@as(f64, @floatFromInt(position)) + 0.5) / @as(f64, @floatFromInt(size));
        const index = std.math.clamp((center - origin) / spacing, 0, @as(f64, @floatFromInt(points - 1)));
        const lo: usize = @intFromFloat(index);
        return .{ .lo = lo, .hi = @min(lo + 1, points - 1), .fraction = index - @as(f64, @floatFromInt(lo)) };
    }

    fn mix(self: Axis, a: f64, b: f64) f64 {
        return a * (1 - self.fraction) + b * self.fraction;
    }
};

export fn sg_dng_gain_map(
    pixels: [*][3]u16,
    width: usize,
    height: usize,
    gains: [*]const [3]f32,
    cols: usize,
    rows: usize,
    spacing_x: f64,
    spacing_y: f64,
    origin_x: f64,
    origin_y: f64,
) c_int {
    if (width == 0 or height == 0 or width > std.math.maxInt(usize) / 6 / height or
        cols == 0 or rows == 0 or cols > std.math.maxInt(usize) / 12 / rows) return 1;
    if (!std.math.isFinite(origin_x) or !std.math.isFinite(origin_y) or
        !std.math.isFinite(spacing_x) or !std.math.isFinite(spacing_y) or spacing_x <= 0 or spacing_y <= 0) return 1;
    for (gains[0 .. rows * cols]) |gain| {
        for (gain) |v| if (!std.math.isFinite(v) or v <= 0) return 1;
    }
    for (0..height) |y| {
        const v = Axis.at(y, height, rows, spacing_y, origin_y);
        const upper = gains + v.lo * cols;
        const lower = gains + v.hi * cols;
        for (0..width) |x| {
            const u = Axis.at(x, width, cols, spacing_x, origin_x);
            for (&pixels[y * width + x], 0..) |*channel, c| {
                const left = v.mix(upper[u.lo][c], lower[u.lo][c]);
                const right = v.mix(upper[u.hi][c], lower[u.hi][c]);
                const value = @min(65535, @as(f64, @floatFromInt(channel.*)) * u.mix(left, right));
                // Round ties to even, as in the RGB16 warp reader.
                channel.* = @intFromFloat(if (value - @floor(value) == 0.5) 2 * @round(value / 2) else @round(value));
            }
        }
    }
    return 0;
}

test "map validation precedes any gain and single-point grids clamp" {
    const original: [2][3]u16 = @splat(.{ 5, 7, 32768 });
    var pixels = original;
    const gains = [_][3]f32{ .{ 0.5, 0.5, 2 }, .{ 1, 1, std.math.nan(f32) } };
    try std.testing.expectEqual(1, sg_dng_gain_map(&pixels, 2, 1, &gains, 2, 1, 1, 1, 0, 0));
    try std.testing.expectEqualDeep(original, pixels);
    try std.testing.expectEqual(0, sg_dng_gain_map(&pixels, 2, 1, &gains, 1, 1, 1, 1, 0, 0));
    try std.testing.expectEqualDeep(@as([2][3]u16, @splat(.{ 2, 4, 65535 })), pixels);
}
