// Colour cube for Core Image. KernelBench keeps the original Swift reference.
const std = @import("std");
const RGB = @Vector(3, f64);
const dimension = 33;
const last = dimension - 1;
const float_count = dimension * dimension * dimension * 4;
const mixer_hues = [_]f64{ 0, 30, 60, 120, 180, 240, 270, 300 };
const primary_hues = [_]f64{ 0, 120, 240 };

pub const Control = extern struct {
    hue: f64,
    saturation: f64,
    luminance: f64,

    fn vector(self: Control) RGB {
        return .{ self.hue, self.saturation, self.luminance };
    }
};

fn gray(v: f64) RGB {
    return @splat(v);
}

fn clamp(v: f64) f64 {
    return @min(1, @max(0, v));
}

fn smooth(v: f64) f64 {
    const t = clamp(v);
    return t * t * (3 - 2 * t);
}

fn hueVector(hue: f64) RGB {
    const h = @rem(hue + 360, 360) / 60;
    return .{ clamp(@abs(h - 3) - 1), clamp(2 - @abs(h - 2)), clamp(2 - @abs(h - 4)) };
}

fn interpolate(hue: f64, comptime positions: []const f64, values: *const [positions.len]Control) RGB {
    var right: usize = 1;
    while (right < positions.len and positions[right] <= hue) right += 1;
    const left = right - 1;
    const high = if (right == positions.len) 360 else positions[right];
    const t = smooth((hue - positions[left]) / (high - positions[left]));
    const a = values[left].vector();
    const b = values[if (right == positions.len) 0 else right].vector();
    return a * gray(1 - t) + b * gray(t);
}

// Before mixing, (max + min) / 2 has exactly 65 possible lightness values.
fn buildTints(zones: *const [4]Control, blending: f64, balance: f64, shadow_tint: f64) [2 * last + 1]RGB {
    var wheel: [4]RGB = undefined;
    for (zones, &wheel) |control, *result| {
        const tint = hueVector(control.hue);
        const mean = tint[0] * 0.2126 + tint[1] * 0.7152 + tint[2] * 0.0722;
        result.* = (tint - gray(mean)) * gray(control.saturation / 200) + gray(control.luminance / 200);
    }
    const width = 0.33 + blending * 0.004;
    var tints: [2 * last + 1]RGB = undefined;
    for (&tints, 0..) |*result, i| {
        const lightness = @as(f64, @floatFromInt(i)) / (2 * last);
        const position = clamp(lightness + balance * 0.014 * lightness * (1 - lightness));
        const dark = smooth(1 - position / width);
        const bright = smooth(1 - (1 - position) / width);
        const middle = smooth(1 - @abs(position - 0.5) / width);
        const tint = (wheel[0] * gray(dark) + wheel[1] * gray(middle) + wheel[2] * gray(bright)) /
            gray(dark + middle + bright);
        result.* = tint + wheel[3] + RGB{ 0.5, -0.5, 0.5 } * gray(shadow_tint * dark / 350);
    }
    return tints;
}

fn inRange(value: f64, low: f64, high: f64) bool {
    // Ordered comparisons reject both NaNs and infinities in strict mode.
    return value >= low and value <= high;
}

// Controls: 8 mixer bands, 3 primaries, then shadows, midtones, highlights and global.
// Counts are elements. Validate everything before touching the caller's RGBA buffer.
pub export fn sg_colour_cube(
    controls: ?[*]const Control,
    control_count: usize,
    mix: u32,
    blending: f64,
    balance: f64,
    shadow_tint: f64,
    out: ?[*]f32,
    out_count: usize,
) i32 {
    @setFloatMode(.strict);
    const settings = controls orelse return 1;
    const dest = out orelse return 1;
    if (control_count != 15 or out_count != float_count or mix > 1) return 1;
    const start = @intFromPtr(settings);
    const output = @intFromPtr(dest);
    const input_span = 15 * @sizeOf(Control);
    const output_span = float_count * @sizeOf(f32);
    if (start > std.math.maxInt(usize) - input_span or output > std.math.maxInt(usize) - output_span) return 1;
    if (start < output + output_span and output < start + input_span) return 1;
    if (!inRange(blending, 0, 100) or !inRange(balance, -100, 100) or !inRange(shadow_tint, -100, 100)) return 1;
    for (settings[0..15], 0..) |control, i| {
        if (!inRange(control.hue, if (i < 11) -100 else 0, if (i < 11) 100 else 360) or
            !inRange(control.saturation, if (i < 11) -100 else 0, 100) or
            !inRange(control.luminance, -100, 100)) return 1;
    }
    const tints = buildTints(settings[11..15], blending, balance, shadow_tint);
    var index: usize = 0;
    for (0..dimension) |blue| {
        for (0..dimension) |green| {
            for (0..dimension) |red| {
                const hi = @max(red, green, blue);
                const lo = @min(red, green, blue);
                var rgb = RGB{ @floatFromInt(red), @floatFromInt(green), @floatFromInt(blue) } / gray(last);
                if (mix == 1 and hi != lo) {
                    const chroma = @as(f64, @floatFromInt(hi - lo)) / last;
                    const lightness = @as(f64, @floatFromInt(hi + lo)) / (2 * last);
                    const hue = if (hi == red)
                        (rgb[1] - rgb[2]) / chroma * 60 + @as(f64, if (green < blue) 360 else 0)
                    else if (hi == green)
                        (rgb[2] - rgb[0]) / chroma * 60 + 120
                    else
                        (rgb[0] - rgb[1]) / chroma * 60 + 240;
                    const band = interpolate(hue, &mixer_hues, settings[0..8]);
                    const primary = interpolate(hue, &primary_hues, settings[8..11]);
                    const adjusted = hue + (band[0] + primary[0]) * 0.3;
                    const level = clamp(lightness + band[2] * chroma * 0.005);
                    const saturation = chroma / (1 - @abs(2 * lightness - 1));
                    const strength = clamp(saturation * (1 + band[1] / 100) * (1 + primary[1] / 100));
                    rgb = (hueVector(adjusted) - gray(0.5)) * gray(strength * (1 - @abs(2 * level - 1))) + gray(level);
                }
                rgb += tints[hi + lo];
                inline for (0..3) |i| dest[index + i] = @floatCast(clamp(rgb[i]));
                dest[index + 3] = 1;
                index += 4;
            }
        }
    }
    return 0;
}

const neutral: [15]Control = @splat(.{ .hue = 0, .saturation = 0, .luminance = 0 });

test "neutral cube spans all 33 levels in red-fastest order" {
    var cube: [float_count]f32 = undefined;
    try std.testing.expectEqual(0, sg_colour_cube(&neutral, neutral.len, 0, 50, 0, 0, &cube, cube.len));
    for (0..float_count / 4) |i| {
        try std.testing.expectEqual(@as(f32, @floatFromInt(i % dimension)) / last, cube[4 * i]);
        try std.testing.expectEqual(@as(f32, @floatFromInt(i / dimension % dimension)) / last, cube[4 * i + 1]);
        try std.testing.expectEqual(@as(f32, @floatFromInt(i / dimension / dimension)) / last, cube[4 * i + 2]);
        try std.testing.expectEqual(1, cube[4 * i + 3]);
    }
}

test "circular mixer interpolates magenta to red and applies primary saturation" {
    var controls = neutral;
    controls[0].hue = 100;
    controls[10].saturation = -100;
    var cube: [float_count]f32 = undefined;
    try std.testing.expectEqual(0, sg_colour_cube(&controls, controls.len, 1, 0, 0, 0, &cube, cube.len));
    const red = 4 * last;
    const blue = 4 * last * dimension * dimension;
    try std.testing.expectEqualSlices(f32, &.{ 1, 0.5, 0, 1 }, cube[red..][0..4]);
    try std.testing.expectEqualSlices(f32, &.{ 0.5, 0.5, 0.5, 1 }, cube[blue..][0..4]);
    // Mixer hue at 330 degrees is halfway from unchanged magenta to shifted red.
    controls[10].saturation = 0;
    try std.testing.expectEqual(0, sg_colour_cube(&controls, controls.len, 1, 100, 0, 0, &cube, cube.len));
    try std.testing.expectEqualSlices(f32, &.{ 1, 0, 0.25, 1 }, cube[red + blue / 2 ..][0..4]);
}

test "grading includes wheel endpoint and clips final output only" {
    var controls = neutral;
    controls[11] = .{ .hue = 360, .saturation = 100, .luminance = 0 };
    controls[12].luminance = 20;
    controls[13].luminance = -100;
    controls[14].luminance = 10;
    var cube: [float_count]f32 = undefined;
    try std.testing.expectEqual(0, sg_colour_cube(&controls, controls.len, 0, 0, 0, 0, &cube, cube.len));
    try std.testing.expectApproxEqAbs(@as(f32, 0.4437), cube[0], 0.000001);
    try std.testing.expectEqualSlices(f32, &.{ 0, 0, 1 }, cube[1..4]);
    const middle = (float_count - 4) / 2;
    try std.testing.expectEqualSlices(f32, &.{ 0.65, 0.65, 0.65, 1 }, cube[middle..][0..4]);
    try std.testing.expectEqualSlices(f32, &.{ 0.55, 0.55, 0.55, 1 }, cube[float_count - 4 ..]);
    try std.testing.expectEqual(0, sg_colour_cube(&controls, controls.len, 1, 100, -100, 100, &cube, cube.len));
    for (cube) |v| try std.testing.expect(v >= 0 and v <= 1);
}

test "bad arguments leave output untouched" {
    var controls = neutral;
    var cube: [float_count]f32 = undefined;
    @memset(&cube, -1);
    try std.testing.expectEqual(1, sg_colour_cube(null, 15, 0, 0, 0, 0, &cube, cube.len));
    try std.testing.expectEqual(1, sg_colour_cube(&controls, 15, 0, 0, 0, 0, null, cube.len));
    try std.testing.expectEqual(1, sg_colour_cube(&controls, 14, 0, 0, 0, 0, &cube, cube.len));
    try std.testing.expectEqual(1, sg_colour_cube(&controls, 15, 0, 0, 0, 0, &cube, cube.len - 1));
    try std.testing.expectEqual(1, sg_colour_cube(&controls, 15, 2, 0, 0, 0, &cube, cube.len));
    try std.testing.expectEqual(1, sg_colour_cube(&controls, 15, 0, 101, 0, 0, &cube, cube.len));
    try std.testing.expectEqual(1, sg_colour_cube(&controls, 15, 0, 0, std.math.nan(f64), 0, &cube, cube.len));
    try std.testing.expectEqual(1, sg_colour_cube(&controls, 15, 0, 0, 0, std.math.inf(f64), &cube, cube.len));
    controls[14].hue = 361;
    try std.testing.expectEqual(1, sg_colour_cube(&controls, 15, 0, 0, 0, 0, &cube, cube.len));
    controls[14].hue = std.math.nan(f64);
    try std.testing.expectEqual(1, sg_colour_cube(&controls, 15, 1, 0, 0, 0, &cube, cube.len));
    for (cube) |v| try std.testing.expectEqual(-1, v);
}
