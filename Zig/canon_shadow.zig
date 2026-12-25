//! Upright ISO 100 EOS 5D Mark IV shadow reconstruction in camera space.
//! As Shot neutral is normalised to green. Keep the directional frame for
//! the scene measurements and for the final encoded endpoint check.
const std = @import("std");
const quantize = @import("warp_probe.zig").quantize;
const Camera = [3]u16;
const RGB = [3]f64;

fn resolved(a: Camera, b: Camera, neutral: RGB) bool {
    // Both sites must be below one eighth of balanced camera white.
    for (a, b, neutral) |x, y, n| {
        if (@as(f64, @floatFromInt(@max(x, y))) >= 8192 * n) return false;
    }
    // Require a three-sigma green step. In RGB16 the noise proxy has a
    // four-code floor and roughly four scaled codes per sensor count.
    const g: i64 = a[1];
    const h: i64 = b[1];
    return (g - h) * (g - h) > 9 * (16 + 4 * (g + h));
}

pub fn strength(camera: []const Camera, width: usize, neutral: RGB) f64 {
    // Use the black estimator's odd grid, starting at (8, 8). Leave a
    // neighbour on both axes so each direction has the same denominator.
    if (width < 10 or camera.len % width != 0) return 0;
    const height = camera.len / width;
    if (height < 10) return 0;
    const cols = 1 + (width - 10) / 17;
    const rows = 1 + (height - 10) / 17;
    var horizontal: usize = 0;
    var vertical: usize = 0;
    for (0..rows) |y| {
        const first = (8 + 17 * y) * width + 8;
        for (0..cols) |x| {
            const i = first + 17 * x;
            horizontal += @intFromBool(resolved(camera[i], camera[i + 1], neutral));
            vertical += @intFromBool(resolved(camera[i], camera[i + width], neutral));
        }
    }
    const sites: f64 = @floatFromInt(cols * rows);
    const fraction = (@as(f64, @floatFromInt(horizontal)) / sites + @as(f64, @floatFromInt(vertical)) / sites) / 2;
    // The measured transition runs from 2/32 to 3/32 of all pairs.
    return std.math.clamp(32 * fraction - 2, 0, 1);
}

pub fn combine(base: Camera, relative: Camera, neutral: RGB, mono: bool, weight: f64) Camera {
    const red = @as(f64, @floatFromInt(base[0])) / neutral[0];
    const green: f64 = @floatFromInt(base[1]);
    const blue = @as(f64, @floatFromInt(base[2])) / neutral[2];
    const peak = @max(red, green, blue);
    // Fade over one stop starting at quarter white, one stop earlier for
    // Monochrome. Both estimates retain the measured Bayer channel.
    const start: f64 = if (mono) 8192 else 16384;
    if (peak >= 2 * start or weight == 0) return base;
    const fade = @min(1, 2 - peak / start);
    // Damp saturation noise with 1/32 of camera white. Trust the relative
    // estimate from 3/8 on neutral detail up to 3/4 on saturated detail.
    const saturation = (peak - @min(red, green, blue)) / (peak + 2048);
    const mix = weight * ((0.375 + @min(0.375, saturation)) * fade);
    var out: Camera = undefined;
    for (base, relative, &out) |a, b, *v| {
        const delta: f64 = @floatFromInt(@as(i32, b) - a);
        v.* = quantize(@as(f64, @floatFromInt(a)) + mix * delta);
    }
    return out;
}

pub fn offset(floor: f64, ramp: f64, weight: f64) f64 {
    // Cap the exposed floor at 1/256. The measured quadratic attenuates
    // small floors by their ratio to 512 RGB16 codes. Return camera units.
    const codes = @min(floor, 1 / (256 * ramp)) * 65535;
    return weight * codes * codes / 512 / 65535;
}

pub fn adjust(src: RGB, neutral: RGB, bias: f64) RGB {
    if (bias <= 0) return src;
    const red = src[0] / neutral[0];
    const blue = src[2] / neutral[2];
    const peak = @max(red, src[1], blue);
    if (peak >= 0.25) return src;
    // Fade to zero with zero slope at quarter white. Retain at least
    // half the weakest balanced channel to avoid introducing a black clip.
    const fade = 1 - 4 * peak;
    const delta = @min(bias * fade * fade, 0.5 * @min(red, src[1], blue));
    var result = src;
    for (&result, neutral) |*v, white| v.* -= delta * white;
    return result;
}

// Keep directional endpoints. At +1 EV the neutral route can saturate
// before the Look. Allow recovery only with a spare stop on at least
// one camera plane and no new clipped channels. Fade the new shoulder
// in with the reconstruction to avoid a jump at the texture threshold.
pub fn finish(base: Camera, adjusted: Camera, sensor: Camera, recover: bool, weight: f64) Camera {
    const low = @min(base[0], base[1], base[2]);
    if (@min(low, adjusted[0], adjusted[1], adjusted[2]) == 0) return base;
    if (@max(adjusted[0], adjusted[1], adjusted[2]) == 65535 and low != 65535) return base;
    if (@max(base[0], base[1], base[2]) == 65535 and
        (!recover or @min(sensor[0], sensor[1], sensor[2]) >= 32768)) return base;
    if (weight == 1) return adjusted;
    var out: Camera = undefined;
    for (base, adjusted, &out) |a, b, *dst| {
        const delta: f64 = @floatFromInt(@as(i32, b) - a);
        dst.* = quantize(@as(f64, @floatFromInt(a)) + weight * delta);
    }
    return out;
}

const testing = std.testing;
const test_neutral = RGB{ 0.5, 1, 0.625 };

test "5D IV shadow strength counts both axes and excludes the last row and column" {
    // Eight by four grid origins, 64 pairs. The next origins on both
    // axes fall exactly on the final row or column and cannot be used.
    const w = 145;
    var pixels: [w * 77]Camera = @splat(.{ 0, 6, 0 });
    const first = 8 * w + 8;
    for (0..2) |x| {
        pixels[first + 17 * x + 1][1] = 55;
        pixels[first + 17 * x + w][1] = 55;
    }
    const i = first + 34;
    pixels[i + 1][1] = 54; // A step from 6 to 54 is exactly three sigma.
    try testing.expectEqual(0.0, strength(&pixels, w, test_neutral));
    pixels[i + 1][1] = 55;
    pixels[i + w] = .{ 4096, 55, 0 };
    try testing.expectEqual(0.5, strength(&pixels, w, test_neutral));
    pixels[i + w][0] -= 1;
    try testing.expectEqual(1.0, strength(&pixels, w, test_neutral));
    pixels[i][2] = 5120;
    try testing.expectEqual(0.0, strength(&pixels, w, test_neutral));
    try testing.expectEqual(0.0, strength(pixels[0 .. 9 * w], w, test_neutral));
}

test "5D IV shadow blend rounds ties to even and keeps measured sites" {
    try testing.expectEqual(Camera{ 102, 98, 100 }, combine(@splat(100), .{ 104, 96, 100 }, @splat(1), false, 1));
    try testing.expectEqual(Camera{ 4100, 4096, 3324 }, combine(.{ 4096, 4096, 3328 }, .{ 4104, 4096, 3320 }, @splat(1), false, 1));
    try testing.expectEqual(Camera{ 4102, 8192, 60 }, combine(.{ 4096, 8192, 0 }, .{ 4104, 8192, 80 }, test_neutral, true, 1));
    const base = Camera{ 6144, 12288, 7680 };
    const relative = Camera{ 6160, 12288, 7664 };
    try testing.expectEqual(Camera{ 6150, 12288, 7674 }, combine(base, relative, test_neutral, false, 1));
    try testing.expectEqual(Camera{ 6147, 12288, 7677 }, combine(base, relative, test_neutral, true, 1));
    try testing.expectEqual(base, combine(base, relative, test_neutral, false, 0));
    const bright = Camera{ 16384, 15000, 14000 };
    try testing.expectEqual(bright, combine(bright, relative, test_neutral, false, 1));
}

test "5D IV floor is quadratic below the exposure cap and preserves weak channels" {
    const cap = offset(1.0 / 512.0, 2, 1);
    try testing.expectEqual(cap, offset(0.1, 2, 1));
    try testing.expectEqual(cap / 4, offset(1.0 / 1024.0, 2, 1));
    try testing.expectEqual(cap / 2, offset(0.1, 2, 0.5));
    const mid = RGB{ 0.0625, 0.125, 0.078125 };
    try testing.expectEqual(RGB{ 0.05859375, 0.1171875, 0.0732421875 }, adjust(mid, test_neutral, 0.03125));
    const weak = RGB{ 0.0625, 0.125, 0.001220703125 };
    try testing.expectEqual(weak[2] / 2, adjust(weak, test_neutral, 0.03125)[2]);
    const zero = RGB{ 0.0625, 0.125, 0 };
    try testing.expectEqual(zero, adjust(zero, test_neutral, 0.03125));
    const high = RGB{ 0.125, 0.125, 0.078125 };
    try testing.expectEqual(high, adjust(high, test_neutral, 0.03125));
}

test "5D IV early shoulder keeps clips and fades in recovered neutral highlights" {
    const base = Camera{ 65535, 64000, 63000 };
    const alt = Camera{ 62111, 61412, 60230 };
    const low = Camera{ 41000, 32767, 60000 };
    try testing.expectEqual(base, finish(@splat(65535), base, low, true, 1));
    try testing.expectEqual(base, finish(base, .{ 61000, 65535, 61000 }, low, true, 1));
    try testing.expectEqual(base, finish(base, alt, low, false, 1));
    try testing.expectEqual(base, finish(base, alt, @splat(32768), true, 1));
    try testing.expectEqual(alt, finish(base, alt, low, true, 1));
    try testing.expectEqual(base, finish(base, alt, low, true, 0));
    try testing.expectEqual(Camera{ 63823, 62706, 61615 }, finish(base, alt, low, true, 0.5));
    try testing.expectEqual(base, finish(base, .{ 1, 2, 0 }, low, true, 1));
    try testing.expectEqual(alt, finish(alt, base, low, true, 1));
    try testing.expectEqual(Camera{ 2, 0, 2 }, finish(.{ 2, 0, 2 }, alt, low, true, 1));
}
