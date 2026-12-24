const std = @import("std");

const side = 33;
const last = side - 1;
const count = side * side * side * 4;

// The eight bands overlap in display RGB. Interpolate across the red seam
// just as we do between the other bands. The final centre repeats red.
const centers = [_]f64{ -5, 24, 54, 118, 165, 225, 303, 335, 355 };

fn amount(values: [8]f64, angle: f64) f64 {
    const hue = if (angle >= centers[8]) angle - 360 else angle;
    var i: usize = 0;
    while (hue > centers[i + 1]) i += 1;
    const t = (hue - centers[i]) / (centers[i + 1] - centers[i]);
    const w = t * t * (3 - 2 * t);
    return (values[i] * (1 - w) + values[(i + 1) % 8] * w) / 50;
}

fn shift(values: [8]f64, r: f64, g: f64, b: f64) f64 {
    const hi = @max(r, g, b);
    const chroma = hi - @min(r, g, b);
    // Keep the whole interpolation cell along the gray diagonal unchanged.
    if (chroma <= 1.0 / @as(f64, last)) return 0;
    const hue = if (hi == r)
        (g - b) * 60 / chroma + @as(f64, if (g < b) 360 else 0)
    else if (hi == g)
        (b - r) * 60 / chroma + 120
    else
        (r - g) * 60 / chroma + 240;
    // Cyan patches reach the sRGB gamut edge early. Attenuate
    // smoothly to avoid over-darkening saturated greens and blues.
    const cyan = @max(0, 1 - @abs(hue - 170) / 50);
    const a = chroma * amount(values, hue) * (1 - 0.45 * cyan);
    // Synthetic patch sweeps at +/-50: less headroom for brightening
    // highlights, with a steeper response to negative than positive edits.
    const y = @sqrt(0.2126 * r * r + 0.7152 * g * g + 0.0722 * b * b);
    const slope = (1 - y) * (0.56 + 0.26 * y);
    const delta = if (a > 0) a * slope / (1 + 0.75 * a) else a * (slope - a * (0.16 + 0.20 * y));
    return delta / @max(0.10, y);
}

pub export fn sg_gray_mix_cube(
    controls: ?[*]const f64,
    control_count: usize,
    output: ?[*]f32,
    output_count: usize,
) i32 {
    @setFloatMode(.strict);
    if (control_count != 8 or output_count != count) return 1;
    const values = (controls orelse return 1)[0..8].*;
    const dest = output orelse return 1;
    for (values) |v| if (!(v >= -100 and v <= 100)) return 1;
    var offset: usize = 0;
    for (0..side) |blue| {
        for (0..side) |green| {
            for (0..side) |red| {
                const rgb = @Vector(3, f64){
                    @floatFromInt(red), @floatFromInt(green), @floatFromInt(blue),
                } / @as(@Vector(3, f64), @splat(last));
                // Keep unity exact even when Core Image quantizes the cube.
                // Red and green encode increases and decreases separately.
                const gain = @max(0, @min(2, 1 + shift(values, rgb[0], rgb[1], rgb[2])));
                const delta = gain * gain - 1;
                dest[offset] = @floatCast(@max(0, delta / 3));
                dest[offset + 1] = @floatCast(@max(0, -delta));
                dest[offset + 2] = 1;
                dest[offset + 3] = 1;
                offset += 4;
            }
        }
    }
    return 0;
}

test "gray mix is signed, cyclic and leaves neutrals and other hues intact" {
    const red = [8]f64{ 50, 0, 0, 0, 0, 0, 0, 0 };
    try std.testing.expect(shift(red, 0.7, 0.2, 0.2) > 0);
    try std.testing.expectEqual(0, shift(red, 0.2, 0.2, 0.7));
    try std.testing.expectEqual(0, shift(red, 0.4, 0.4, 0.4));
    try std.testing.expectApproxEqAbs(amount(red, 0), amount(red, 360 - 1e-6), 1e-6);
    for (centers[0..8], 0..) |angle, i| {
        var bands: [8]f64 = @splat(0);
        bands[i] = -50;
        try std.testing.expectEqual(-1, amount(bands, angle));
    }
}

test "gray mix rejects malformed controls before writing the cube" {
    var values: [8]f64 = @splat(0);
    var output: [count]f32 = undefined;
    output[0] = -1;
    try std.testing.expectEqual(1, sg_gray_mix_cube(&values, 7, &output, count));
    try std.testing.expectEqual(1, sg_gray_mix_cube(&values, 8, &output, count - 1));
    values[5] = std.math.nan(f64);
    try std.testing.expectEqual(1, sg_gray_mix_cube(&values, 8, &output, count));
    try std.testing.expectEqual(-1, output[0]);
    values[5] = 50;
    try std.testing.expectEqual(0, sg_gray_mix_cube(&values, values.len, &output, count));
    const blue = (last * side * side) * 4;
    try std.testing.expect(output[blue] > 0);
    try std.testing.expectEqual(0, output[blue + 1]);
    try std.testing.expectEqual(1, output[blue + 3]);
    try std.testing.expectEqual(0, output[4 * last]);
    try std.testing.expectEqual(0, output[count - 4]);
    try std.testing.expectEqual(0, output[count - 3]);
    try std.testing.expectEqual(1, output[count - 2]);
}
