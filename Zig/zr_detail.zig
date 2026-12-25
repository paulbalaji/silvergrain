const std = @import("std");
const Lab = [3]f64;
const V = @Vector(3, f64);

fn half(value: V) V {
    return value * @as(V, @splat(0.5));
}

fn square(value: f64) f64 {
    return value * value;
}

// The upright ZR grid retains alternating horizontal and vertical colour
// errors after lightness sharpening. Keep the phase anchored to the image,
// even when a worker receives an odd number of rows above its strip.
pub fn adjust(lab: []const Lab, width: usize, i: usize, first_row: usize) Lab {
    const x = i % width;
    const y = i / width;
    const height = lab.len / width;
    const u = if (y > 0) i - width else i;
    const d = if (y + 1 < height) i + width else i;
    const l: usize = @intFromBool(x > 0);
    const r: usize = @intFromBool(x + 1 < width);
    const center: V = lab[i];
    const up: V = lab[u];
    const down: V = lab[d];
    const left: V = lab[i - l];
    const right: V = lab[i + r];

    // Fade away from dark edges and highlights. Suppress the alternating
    // correction on nearly uniform surfaces with little lightness contrast.
    const light = center[0];
    const low = @min(light, up[0], down[0], left[0], right[0]);
    if (low <= 50 or light >= 92) return lab[i];
    const energy = square(light - up[0]) + square(light - down[0]) + square(light - left[0]) + square(light - right[0]);
    const weight = @min(1, (low - 50) / 6) * @min(1, (92 - light) / 10) * @min(1, energy * 4);

    const dx = center - half(left + right);
    const dy = center - half(up + down);
    const phase = (if (x % 2 == 0) dx else -dx) + (if ((first_row + y) % 2 == 0) dy else -dy);

    // Reduce one-pixel overshoot while retaining wider detail.
    const near = (dx[0] + dy[0]) / 2;
    const diagonal = light - (lab[u - l][0] + lab[u + r][0] + lab[d - l][0] + lab[d + r][0]) / 4;
    const far = light - (lab[i - @min(x, 2)][0] + lab[i + @min(width - 1 - x, 2)][0] +
        lab[i - @min(y, 2) * width][0] + lab[i + @min(height - 1 - y, 2) * width][0]) / 4;
    return .{
        light + weight * (-32 * near + 7 * diagonal + 6 * far) * (3.0 / 2048.0),
        center[1] + weight * phase[1] / 8,
        center[2] + weight * phase[2] / 8,
    };
}

test "ZR detail respects both axes and the original row phase" {
    var pixels: [25]Lab = @splat(.{ 60, 0, 0 });
    pixels[12] = .{ 68, 4, 2 };
    try std.testing.expectEqual(Lab{ 68 - 57.0 / 256.0, 5, 2.5 }, adjust(&pixels, 5, 12, 0));
    try std.testing.expectEqual(Lab{ 68 - 57.0 / 256.0, 4, 2 }, adjust(&pixels, 5, 12, 1));
}

test "ZR detail preserves flat colour, shadow edges and highlights" {
    var pixels: [9]Lab = @splat(.{ 60, 0, 0 });
    pixels[0] = .{ 60, 8, -8 };
    try std.testing.expectEqual(pixels[0], adjust(&pixels, 3, 0, 0));
    pixels[1][0] = 50;
    try std.testing.expectEqual(pixels[0], adjust(&pixels, 3, 0, 0));
    pixels[8][0] = 92;
    try std.testing.expectEqual(pixels[8], adjust(&pixels, 3, 8, 0));
}
