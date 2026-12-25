//! Weak bright transitions after the EOS 5D Mark IV +1 EV early shoulder.
const std = @import("std");
const quantize = @import("warp_probe.zig").quantize;
const RGB = [3]u16;

fn light(rgb: RGB) f64 {
    // Use the red and green weights from the Canon highlight blend.
    const sum: f64 = @floatFromInt(rgb[0] + 3 * @as(u32, rgb[1]));
    return sum / 4;
}

// A 16-code step contributes at most eight codes. Larger differences
// taper back to zero at 32, independently for each neighbour.
fn detail(d: f64) f64 {
    return d * @max(0, 1 - @abs(d) / 32);
}

fn shifted(rgb: RGB, shift: f64) RGB {
    const magnitude: i32 = quantize(@abs(shift));
    if (magnitude == 0) return rgb;
    const delta = if (shift < 0) -magnitude else magnitude;
    var result: RGB = undefined;
    for (rgb, &result) |code, *out| {
        const value = @as(i32, code) + delta;
        if (code == 0 or code == 65535 or value <= 0 or value >= 65535) return rgb;
        out.* = @intCast(value);
    }
    return result;
}

/// After the endpoint fallback, reuse one row of the directional buffer.
/// Keep the crop border unchanged and read all four original neighbours.
/// Each write saves the centre for the next column and the next row.
pub fn finish(pixels: [][4]u16, previous: []RGB, strength: f64) void {
    const width = previous.len;
    std.debug.assert(width > 0 and pixels.len % width == 0);
    const height = pixels.len / width;
    if (width < 3 or height < 3) return;
    for (previous, pixels[0..width]) |*above, pixel| above.* = pixel[0..3].*;
    for (1..height - 1) |y| {
        const row = pixels[y * width ..][0..width];
        const below = pixels[(y + 1) * width ..][0..width];
        var left = light(row[0][0..3].*);
        for (1..width - 1) |x| {
            const rgb = row[x][0..3].*;
            const centre = light(rgb);
            if (centre > 32768 and centre < 64512) {
                const top = light(previous[x]);
                const bottom = light(below[x][0..3].*);
                const right = light(row[x + 1][0..3].*);
                const sum = detail(centre - top) + detail(centre - bottom) + detail(centre - left) + detail(centre - right);
                const weight = @min(1, (centre - 32768) / 8192, (64512 - centre) / 4096);
                row[x][0..3].* = shifted(rgb, strength * weight * sum / 4);
            }
            previous[x] = rgb;
            left = centre;
        }
    }
}

const testing = std.testing;

test "5D IV +1 bright detail reads the original cross and moves RGB together" {
    var previous: [5]RGB = undefined;
    var pixels: [25][4]u16 = @splat(.{ 49152, 49152, 30000, 1234 });
    pixels[12][0] += 64;
    finish(&pixels, &previous, 1);
    try testing.expectEqual([4]u16{ 49224, 49160, 30008, 1234 }, pixels[12]);
    for ([_]usize{ 7, 11, 13, 17 }) |i|
        try testing.expectEqual([4]u16{ 49150, 49150, 29998, 1234 }, pixels[i]);
    for ([_]usize{ 0, 6, 8, 16, 18, 24 }) |i|
        try testing.expectEqual([4]u16{ 49152, 49152, 30000, 1234 }, pixels[i]);
}

test "5D IV +1 detail fades at both ends and rounds the displacement to even" {
    var previous: [3]RGB = undefined;
    for ([_]u16{ 32768, 33280, 34304, 35328, 36864, 40960, 60416, 62464, 64512 }, [_]u16{ 0, 0, 2, 2, 4, 8, 8, 4, 0 }) |v, delta| {
        var pixels: [9][4]u16 = @splat(.{ v - 16, v - 16, v - 16, 65535 });
        pixels[4] = .{ v, v, v, 65535 };
        finish(&pixels, &previous, 1);
        try testing.expectEqual(v + delta, pixels[4][0]);
    }
    try testing.expectEqual(0.0, detail(32));
    try testing.expectEqual(0.0, detail(-65535));
}

test "5D IV +1 detail leaves the border and single-channel endpoints intact" {
    var previous: [3]RGB = undefined;
    var pixels: [9][4]u16 = @splat(.{ 49152, 49152, 49152, 65535 });
    pixels[1] = .{ 49168, 49168, 49168, 65535 };
    finish(&pixels, &previous, 1);
    try testing.expectEqual([4]u16{ 49168, 49168, 49168, 65535 }, pixels[1]);
    try testing.expectEqual([4]u16{ 49150, 49150, 49150, 65535 }, pixels[4]);
    for ([_]u16{ 0, 8, 65527, 65535 }, [_]f64{ 8, -8, 8, -8 }) |blue, step| {
        const rgb = RGB{ 49152, 49152, blue };
        try testing.expectEqual(rgb, shifted(rgb, step));
    }
}

test "5D IV bright detail follows the shadow transition" {
    var previous: [3]RGB = undefined;
    var pixels: [9][4]u16 = @splat(.{ 49152, 49152, 49152, 65535 });
    pixels[4] = .{ 49168, 49168, 49168, 65535 };
    const original = pixels;
    finish(&pixels, &previous, 0);
    try testing.expectEqual(original, pixels);
    finish(&pixels, &previous, 0.5);
    try testing.expectEqual(@as(u16, 49172), pixels[4][0]);
}
